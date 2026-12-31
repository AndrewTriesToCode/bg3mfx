// Frame.mm : draws BG3's frames with Metal 4. BG3's threads still record its command lists. This encodes each list on a worker
// into Metal 4 command buffers and commits the frame to one Metal 4 queue, in BG3's order. README.md describes the parts.
#import <AppKit/AppKit.h>
#import <Metal/Metal.h>
#import <MetalFX/MetalFX.h>
#import <QuartzCore/CAMetalLayer.h>
#include <algorithm>
#include <array>
#include <atomic>
#include <bitset>
#include <cmath>
#include <map>
#include <memory>
#include <mutex>
#include <objc/runtime.h>
#include <optional>
#include <pthread.h>
#include <set>
#include <shared_mutex>
#include <string>
#include <time.h>
#include <unordered_map>
#include <unordered_set>
#include <vector>
#include "common/Notice.h"
#include "common/ScreenTiming.h"
#include "common/native/CodePatch.h"
#include "common/native/SupportedBuild.h"
#include "features/metal4-renderer/CommandList.h"
#include "features/metal4-renderer/Count.h"
#include "features/metal4-renderer/Granite.h"
#include "features/metal4-renderer/Pacing.h"
#include "features/metal4-renderer/Queue.h"
#include "features/metal4-renderer/RendererInternal.h"
#include "features/metal4-renderer/Wait.h"
#include "features/metal4-renderer/metalfx/Presenter.h"
using namespace BG3MFXCommandList;
namespace At = BG3MFXBuild::Metal4Renderer;
#include "features/metal4-renderer/Memory.h"
#include "features/metal4-renderer/Targets.h"
#include "features/metal4-renderer/Plan.h"
#include "features/metal4-renderer/List.h"
#include "features/metal4-renderer/Window.h"
#include "features/metal4-renderer/Commit.h"
#include "features/metal4-renderer/Stages.h"
namespace {
// ---- Hooks
[[maybe_unused]] void shadowKernel(void *object) { // on a worker, right after BG3 recorded this list
    game<void(void *)>(At::ShadowKernel)(object);
    encoding++;
    auto *job = (const uint8_t *)object - 0x20;
    const void *stage = plan.shadowStage.load(); // counted first, so that a change of the stage can wait for this
    if (plan.active.load(std::memory_order_acquire) && at<void *>(job, 0x2140) == stage) {
        int i = indexOf(stage, job);
        auto *rcb = job + 0x30;
        if (i >= 0 && rcb[Layout::Recorded] && lists[i].encodedFrame != plan.frame) {
            lists[i].rcb = rcb;
            lists[i].full = plan.strict || waitRows[rowOf[i]].everything;
            lists[i].encode();
        }
    }
    encoding--;
}
void waitJobs() { // the CPU work that BG3 waits for once every view is handed over, before it commits
    auto *views = at<const uint8_t *const *>(window.frame, 0x42f0);
    for (int v = 0, m = at<int>(window.frame, 0x42fc); v < m; v++) {
        auto *w = views[v];
        if (!drawn(w)) continue;
        auto *b = at<void *const *>(w, 0x38);
        for (int i = 0; i < 17; i++) waitBatch(b[i]);
    }
    if (!at<int>(window.frame, 0x38)) // the main frame's alone
        if (void *last = at<void *>((void *)global(At::LastFrameBatch), 0)) waitBatch(last);
}
void takeFrame(void *r, void (^lists)()) {
    if (!plan.active.load()) return;
    window.open = true;
    window.renderer = r;
    lists();
    window.ours = closeWindow();
    if (!window.ours && broken) window.left = true;
    if (fx.on && plan.main && !window.ours) fxDone(false);
}
bool setup(void *renderer, id<MTLCommandBuffer> bg3);
void planNext();
void windowDone() { // the frame is ours, or BG3 draws it
    if (plan.active.load() && !window.ours && !window.left) failedFrame("the frame was not handed over", 0, "window");
    if (plan.active.load() && window.ours)
        oursFrames++;
    else
        bg3Frames++;
    plan.active.store(false);
    frameOpen = false;
}
void nextFrame() { // another render frame in the same frame buffer. BG3 commits after each offscreen frame, so it is not
                   // expected, but it would be a window of its own
    windowDone();
    planNext();
}
bool isSetUp;
const uint8_t *theMainFrame;
bool ringsThere(const void *r) { // the buffers that setup() pins
    auto *m = at<const void *>(r, 0x2d40);
    auto *d = m ? at<const void *>(m, 0) : nullptr;
    if (!d || !at<const void *>(r, 0x2d50)) return false;
    if (!at<uint8_t>((void *)global(At::UnifiedMemory), 0)) return at<void *>(d, 0x878) != nullptr;
    for (int i = 0; i < 4; i++)
        if (!at<void *>(d, 0x858 + 8 * i)) return false;
    return true;
}
bool resting, given, cooled; // our renderer is off; BG3 has its queue; what we held is gone
id<MTLSharedEvent> handed;   // signalled by our queue behind all its work, Metal 3 waits for it
uint64_t handedValue;
bool handBack(void *r) { // false: not now
    if (!handed) handed = [queue.device newSharedEvent];
    const uint64_t n = handedValue + 1;
    if (queueStandIn()) {
        if (!queueGive(r, handed, n)) return false;
    } else {
        std::lock_guard<std::mutex> hold(graniteLock());
        [queue signalEvent:handed value:n];
    }
    handedValue = n;
#ifndef BG3MFX_METAL4_TEST
    graniteGiveFound(slide, handed, n);
#endif
    queueSince = -1;
    ourDrawable = nullptr;
    id<MTLSharedEvent> e = handed;
    // Metal 4 gives up a wait 4 s after it was enqueued, without an error, and runs what is behind it; a Metal 3 command buffer
    // fails 5 s after it began to wait (measured)
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 4500 * NSEC_PER_MSEC), dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0),
                   ^{
                     if (e.signaledValue < n) e.signaledValue = n;
                     queueAbandon();
                   });
    return true;
}
bool coolDown() { // lets go of BG3's textures and buffers, and of the scalers
    if (event.signaledValue < value || !queueCool() || !graniteCool()) return false;
    for (auto &u : upscalers) retire(u.second);
    upscalers.clear();
    if (interpolator) retire(interpolator), interpolator = nil;
    for (auto &t : genOut) t = nil;
    sweep();
    tick += Idle + 1;
    releaseIdle(Slots, 1 << 30);
    return true;
}
void rest(void *r) { // on the render thread, with no frame open
    if (!resting) {
        resting = true;
        given = cooled = window.ours = false;
        failed = true;
        plan.active.store(false);
        while (encoding.load()) sched_yield();
        presentRest();
    }
    static bool released;
    if (!given && !released) released = !rendererRelease || rendererRelease();
    if (!isSetUp || !queue || !event || !r || r != mainRenderer) return;
    if (!given)
        given = released && handBack(r);
    else if (!cooled)
        cooled = coolDown();
}
// BG3 finishes a view. The first one of a render frame opens the frame: every list of every view is taken there. BG3 then
// finishes each view and stage, and finds their lists empty.
void viewFinish(void *view) {
    if (frameOpen && at<const uint8_t *>(view, 8) != window.frame) nextFrame();
    if (!frameOpen) {
        auto *frame = at<const uint8_t *>(view, 8);
        void *r = at<void *>((char *)view + 0x50, Layout::Renderer);
        void *buffer = r ? at<void *>(r, 0x28) : nullptr;
        id<MTLCommandBuffer> bg3 = obj(buffer);
        renderThread = pthread_self();
        const bool on = !broken;
        if (on && fxStartup) fxStartup();
        if (!on) rest(r);
        if (on && !isSetUp && bg3 && ringsThere(r)) {
            isSetUp = true;
            mainRenderer = r;
            if (setup(r, bg3)) {
                failed = false;
                planNext();
            } else
                fatal("Setup failed.");
        }
        if (static int waited; on && !isSetUp && bg3 && ++waited > 1200)
            fatal("BG3 has had no constants buffer for 1200 views, so our renderer could not start.");
#ifndef BG3MFX_METAL4_TEST
        if (on && !failed && isSetUp && oursFrames) { // after our first frame, which waits for BG3's frame buffer
            graniteFind(slide);
            if (r && r == mainRenderer && !queueStandIn()) {
                bool untouched;
                {
                    std::lock_guard<std::mutex> hold(workLock);
                    untouched = !working.count(buffer);
                }
                if (queueFind(slide, r, untouched)) {
                    queueSince = 0;
                    if (rendererTook) rendererTook();
                } else if (static int tries; ++tries > 1200 && !broken)
                    fatal("BG3's queue could not be taken in 1200 views: BG3 was never between two pieces of work.");
            }
        }
#endif
        if (!failed && !broken) {
            mainRenderer = r;
            frameOpen = true;
            window = {};
            window.frame = frame;
            plan.main = !at<int>(frame, 0x38);
            if (plan.main) theMainFrame = frame, plan.scene++;
            auto *scene = sceneView(frame);
            const void *first = scene ? firstShadow(scene) : nullptr;
            plan.view = scene;
            if (first != plan.shadowStage.load()) {
                plan.shadowStage = first;
                while (encoding.load()) sched_yield();
            } // lists that a worker encoded for another stage are encoded anew by add()
            if (plan.active.load()) takeFrame(r, ^{ takeViews(frame); });
        }
    }
    game<void(void *)>(At::FinishView)(view);
}
void planNext() { // on the render thread, between frames
    if (broken) {
        plan.active.store(false);
        return;
    }
    const bool counted = plan.main;
    releaseIdle();
    plan.frame++;
    plan.slot = plan.frame % Frames;
    plan.previous = lastSlot;
    plan.main = true;
    if (theMainFrame) {
        auto *v = sceneView(theMainFrame);
        plan.shadowStage = v ? firstShadow(v) : nullptr;
    } // a guess, for the workers that encode shadow lists while BG3 still records; viewFinish() corrects it
    // a frame's slot is free once the GPU is done with the frame four before it
    if (event.signaledValue < slotValue[plan.slot] && !gpuReached(event, slotValue[plan.slot], 5000)) {
        fatal("The GPU has not finished a frame for 5 seconds.");
        if (broken) return;
    }
    if (counted) tick++;
    plan.active.store(true, std::memory_order_release);
}
void frameEnd() { // on the render thread, just before BG3 commits the frame
    fxChoose();
    windowDone();
    if (!failed) planNext();
}
[[maybe_unused]] bool hookSlot(uintptr_t address, uintptr_t expected, void *replacement) {
    bool restored = false;
    void **slot = (void **)(address + slide);
    return *slot == (void *)(expected + slide) && BG3MFXPatchPointer(slot, replacement, &restored);
}
IMP presentPlain;
void presentNow(id<MTLCommandBuffer> self, SEL how, id<MTLDrawable> d, CFTimeInterval least);
bool leftOver(id<MTLCommandBuffer> b, id<MTLDrawable> d) { // BG3 drew it on Metal 3
    if (ourDrawable == (__bridge void *)d || !presentStandIn(d)) return false;
    [b addCompletedHandler:^(id<MTLCommandBuffer>) { [d present]; }];
    return true;
}
void presentPlainNow(id<MTLCommandBuffer> self, SEL how, id<MTLDrawable> d) { // BG3 asks for no time on screen
    if (ourDrawable == (__bridge void *)d)
        presentNow(self, @selector(presentDrawable:afterMinimumDuration:), d, 0);
    else if (!leftOver(self, d))
        ((void (*)(id, SEL, id))presentPlain)(self, how, d);
}
BG3MFXScreenTiming (*screenNow)();
bool (*snapNow)();
double onScreen(double asked) { // the shortest time on screen for this image, from the one that BG3 asks for
    if (asked <= 0 || !screenNow || !snapNow) return asked;
    Pacing::Settings g;
    auto *settings = *(const uint8_t *const *)global(At::Settings);
    if (settings) {
        const int n = at<int32_t>(settings, 0x18), d = at<int32_t>(settings, 0x1c);
        if (n > 0 && d > 0) g.refresh = double(n) / d;
        if (settings[0x5b]) g.cap = at<uint16_t>(settings, 0x5c);
    }
    return Pacing::onScreen(asked, screenNow(), g, snapNow());
}
IMP presentOriginal;
void presentNow(id<MTLCommandBuffer> self, SEL how, id<MTLDrawable> d, CFTimeInterval least) {
    if (leftOver(self, d)) return;
    if (ourDrawable == (__bridge void *)d) {
        ourDrawable = nullptr;
        least = onScreen(least);
        if (standInDrawable)
            standInMinimum = least;
        else if (least > 0)
            [d presentAfterMinimumDuration:least];
        else
            [d present];
    } else
        ((void (*)(id, SEL, id, CFTimeInterval))presentOriginal)(self, how, d, least);
}
void hookMetal3(Class c) { // every Metal 3 command buffer of the device has this class
    commitOriginal = class_getMethodImplementation(c, @selector(commit));
    method_setImplementation(class_getInstanceMethod(c, @selector(commit)), (IMP)commitNow);
    presentOriginal =
        method_setImplementation(class_getInstanceMethod(c, @selector(presentDrawable:afterMinimumDuration:)), (IMP)presentNow);
    presentPlain = method_setImplementation(class_getInstanceMethod(c, @selector(presentDrawable:)), (IMP)presentPlainNow);
    int n = 0;
    auto watch = [&](SEL s, IMP with) {
        if (Method m = class_getInstanceMethod(c, s)) {
            encoders[n++] = {s, method_getImplementation(m)};
            method_setImplementation(m, with);
        }
    };
    for (SEL s : { @selector(blitCommandEncoder), @selector(computeCommandEncoder) }) watch(s, (IMP)encoder0);
    for (SEL s : {
             @selector(renderCommandEncoderWithDescriptor:), @selector(parallelRenderCommandEncoderWithDescriptor:),
                 @selector(computeCommandEncoderWithDescriptor:), @selector(computeCommandEncoderWithDispatchType:),
                 @selector(blitCommandEncoderWithDescriptor:)
         })
        watch(s, (IMP)encoder1);
}
void queueCommitting(id b) { // BG3 commits a stand-in. Its frame buffer: as commitNow() for the Metal 3 one
    if (mainRenderer && pthread_equal(pthread_self(), renderThread) && at<void *>(mainRenderer, 0x28) == (__bridge void *)b) {
        if (queueSince >= 0) queueSince++;
        if (frameOpen) {
            frameEnd();
            fxPresent();
            window.alone = false;
        }
    }
}
PresentStandIn *behind; // a frame BG3 drew, shown when the buffer that draws it is on the queue
__unsafe_unretained id behindBuffer;
double behindLeast;
void queueCommitted(id b) {
    if (!pthread_equal(pthread_self(), renderThread) || !behind || b != behindBuffer) return;
    PresentStandIn *d = behind;
    behind = nil;
    [d submitGenerated:nil interval:0 minimum:behindLeast];
}
bool queuePresent(id b, id<MTLDrawable> d, double least) { // BG3 presents with a stand-in, in MetalRenderFrame::FlipBuffers
    if (ourDrawable == (__bridge void *)d) {
        presentNow(b, @selector(presentDrawable:afterMinimumDuration:), d, least < 0 ? 0 : least);
        return true;
    } // a frame of ours: its image is on our queue already
    if (presentStandIn(d)) {
        behind = (id)d, behindBuffer = b, behindLeast = least;
        return true;
    } // a frame BG3 drew, Frame Generation on
    return false;
} // a frame BG3 drew into the layer's drawable: the stand-in presents it with this buffer
bool setup(void *renderer, id<MTLCommandBuffer> bg3) {
    id<MTLDevice> device = bg3.device;
    NSError *error = nil;
    queue = [device newMTL4CommandQueue];
    event = [device newSharedEvent];
    committed = [device newSharedEvent];
    set = [device newResidencySetWithDescriptor:[MTLResidencySetDescriptor new] error:&error];
    if (!queue || !event || !committed || !set) return false;
    [queue addResidencySet:set];
    for (int f = 0; f < Frames; f++) firstAlloc[f] = [device newCommandAllocator], firstBuffer[f] = [device newCommandBuffer];
    standIn = [device newBufferWithLength:8 << 20 options:MTLResourceStorageModeShared];
    if (!startWaits() || !kindsHaveRows()) return false;
    for (int i = 0; i < FixedLists; i++)
        if (!ready(lists[i], i)) return false;
    addKnown((__bridge void *)standIn, false);
    if (!fxSetup(device)) return false;
    presentStart({queue, &graniteLock(), chosenGeneration, fatal});
    auto *d = at<const void *>(at<const void *>(renderer, 0x2d40), 0);
    if (at<uint8_t>((void *)global(At::UnifiedMemory), 0))
        for (int i = 0; i < 4; i++) addKnown(at<void *>(d, 0x858 + 8 * i), false);
    else
        addKnown(at<void *>(d, 0x878), false);
    for (size_t i = 0; i < Slots; i++) known[i].pinned = known[i].key.load() != nullptr;
    [set commit];
    group = dispatch_group_create();
    workers = dispatch_queue_create(
        "bg3mfx.metal4", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_CONCURRENT, QOS_CLASS_USER_INTERACTIVE, 0));
    frameQueue = at<void *>(renderer, 0x20);
    if ((__bridge void *)bg3.commandQueue != frameQueue) return false;
    for (int f = 0; f < Frames; f++)
        skinFence[f] = [device newFence], frameDraw[f] = [device newFence], frameCompute[f] = [device newFence],
        lights[f] = [device newFence];
    { // what BG3 committed before this is waited for as well
        id<MTLCommandBuffer> b = [bg3.commandQueue commandBuffer];
        hookMetal3(object_getClass(bg3));
        [b commit];
    }
    graniteStart({queue, fatal, waitForCommits});
    queueStart({queue, fatal, waitForCommits, &graniteLock(), queueCommitting, queuePresent,
                [](const void *x, bool ordered) { return heldHere(x) || (ordered && granite::g.held.count((void *)x)); },
                queueCommitted});
    return !error;
}
#ifndef BG3MFX_METAL4_TEST
void connect() { // to Shaders.mm and the screen. The tests set what they need
    screenNow = BG3MFXScreenTimingCurrent;
    bq::versionFor = versionFor;
    versionsOf = BG3MFXRendererVersionsOf;
    drawChanges = BG3MFXRendererDrawChanges;
    rendererTook = BG3MFXRendererTook;
    rendererStopped = BG3MFXRendererHasStopped;
    rendererRelease = BG3MFXRendererRelease;
}
#endif
}
#ifndef BG3MFX_METAL4_TEST
bool BG3MFXStartRenderer(intptr_t s) { // before BG3's first frame: its views and shadow workers call ours from here on
    connect();
    slide = s;
    if (hookSlot(At::FinishViewSlot, At::FinishView, (void *)viewFinish) && hookSlot(At::FinishGameViewSlot, At::FinishView, (void *)viewFinish) &&
        hookSlot(At::ShadowKernelSlot, At::ShadowKernel, (void *)shadowKernel))
        return true;
    broken = true; // a hook that is in place already does nothing
    return false;
}
void BG3MFXRendererUseMetalFX(const BG3MFXRendererMetalFX &use) {
    chosenMode = use.mode;
    chosenGeneration = use.frameGeneration;
    fxStartup = use.beforeFrame;
    fxStopped = use.stopped;
}
void BG3MFXRendererUseSnap(bool (*on)()) { snapNow = on; }
#endif

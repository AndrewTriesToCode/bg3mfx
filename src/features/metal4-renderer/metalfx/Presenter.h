// Presenter.h : Frame Generation's two images reach the screen through Metal 4 (BG3 4.1.1.7854485).
// While Frame Generation is on BG3 gets stand-in drawables, and each frame is shown as a generated and a real image, copied to
// real drawables by a thread of ours: MTL4 command buffers on a second MTL4 queue. The frame's own queue signals when the copies
// may run. How BG3 gets here: presentStart() puts itself in front of two methods of CAMetalLayer. nextDrawable hands out a
// stand-in while the menu's checkbox is on, and the layer then holds three drawables (two images a frame need them);
// setMaximumDrawableCount: keeps what BG3 asks for meanwhile, which limits the stand-ins, and which the layer gets back when
// Frame Generation goes off. The thread takes real drawables from the method behind ours. All that BG3 or the renderer does with
// a stand-in goes to the stand-in itself. Order:
// closeWindow() calls presentOrdered() right after the frame's commits; that signals an event on the frame's queue, and the
// copies wait for it on theirs. BG3's command buffer is not used. Only a frame that BG3 drew itself is ordered by its own buffer.
// Why a second queue: a wait for a drawable or for the frame holds up everything behind it on its queue, and a copy committed
// after the next frame would run behind that frame's work. Measured with a loaded GPU: with about 30 ms of GPU work a frame the generated image's copy was done 11 to 19 ms after
// its frame on a second queue and 33 ms after it on the frame's queue (vsync on), 0.1 ms against 10 to 29 ms (vsync off); two
// copies a frame on a second queue cost the renderer nothing that could be measured. The Metal HUD draws into images presented
// this way; it does not draw into Metal 3 presents once the process has presented with Metal 4. Any failure is fatal().
#pragma once
#import <AppKit/AppKit.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#include "features/metal4-renderer/Count.h"
#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <condition_variable>
#include <cstdio>
#include <deque>
#include <mach/mach_time.h>
#include <memory>
#include <mutex>
#include <objc/runtime.h>
#include <pthread.h>
#include <string>
#include <thread>
#include <unordered_map>
#include <vector>

struct PresentHost {
    id<MTL4CommandQueue> renderer;      /* the frame's queue */
    bool (*wanted)();                   /* is Frame Generation on? Null: never, nothing to do */
    void (*fatal)(const std::string &); /* reports */
};
[[maybe_unused]] static void
presentStart(const PresentHost &host); // once, when the queue is there: from here on the layer's drawables go through us
[[maybe_unused]] static void
presentOrdered(id drawable); // render thread, with the queue's lock held, right after the commits of a frame of ours drawn into
                             // this stand-in: its copies wait for all of them
[[maybe_unused]] static bool presentStandIn(id drawable); // one of ours
[[maybe_unused]] static void
presentRest(); // after an error: BG3 gets the layer's own drawables again. What ours still holds is shown, and its thread ends

namespace present {
struct Pool;
}
@interface PresentStandIn : NSObject <CAMetalDrawable> {
@public
    id<MTLTexture> image;
    CAMetalLayer *on;
    std::shared_ptr<present::Pool> pool;
    NSUInteger number;
    uint64_t order;               /* presentOrdered()'s value: 0 for a frame that is not ours */
    id<MTLSharedEvent> orderedBy; /* the event it is a value of */
    std::mutex lock;
    bool submitted;
    NSMutableArray *handlers;
    std::atomic<double> shown;
}
- (void)orderedBy:(id<MTLSharedEvent>)event value:(uint64_t)value;
- (id<MTLTexture>)generatedTargetLike:
    (id<MTLTexture>)texture; // for the frame's generated image, on loan until it is submitted or dropped
- (void)dropGenerated:(id<MTLTexture>)texture;
- (void)submitGenerated:(id<MTLTexture>)generated
            afterBuffer:(id)buffer
               interval:(double)interval
                minimum:(double)minimum; // the frame is drawn: show it, the generated image first when there is one
- (NSArray *)take;                       // hands the texture and its slot to the thread exactly once: the handlers BG3 added
@end

namespace present {
// Vsync on. Each image is presented with a minimum duration, which the screen rounds up to whole steps (refreshes; on ProMotion
// its 4.167 ms update granularity). The frame's whole steps are split between the generated image (the smaller half) and the real
// one, each minimum half a step under its count. A frame spans BG3's interval rounded down with a margin (so a pair never takes a
// whole frame and BG3 can always speed up), or BG3's own minimum (Snap to Native FPS paces by it) rounded up as the screen shows
// it, whichever is longer, and at least two refreshes. The feature's measurements: without BG3's minimum, Snap's 40 fps on
// ProMotion (exactly six steps) rounded down to five: uneven pairs. Half the interval instead rounded up past the frame time
// between 30 and 60 fps: the presenter fell behind, every buffer filled, BG3 was dragged to 31 fps with 110 ms from commit to
// display.
struct Split {
    int steps;
    double generated, real;
};
static Split split(double interval, double minimum, double refresh, double step) {
    if (!(step > 0) || step > refresh) step = refresh;
    const int refreshSteps = std::max(1, (int)lround(refresh / step));
    int steps = std::max(2 * refreshSteps, (int)floor(interval / step - 0.05));
    if (minimum > 0) steps = std::max(steps, (int)ceil(minimum / step - 1e-3));
    return {steps, (steps / 2 - 0.5) * step, (steps - steps / 2 - 0.5) * step};
}

// Textures for stand-ins or for generated images. One on loan belongs to its borrower, who keeps the pool alive; it comes back
// when the GPU is done with it, so nothing here is ever in use on the GPU when a pool is let go (a resize, leaving Frame
// Generation). Metal 4 command buffers retain nothing.
static void resident(id<MTLResidencySet> set, bool add);     // on the copies' queue, or off it
static void grow(id<MTLResidencySet> set, id<MTLTexture> t); // not while the copies' queue commits
struct Pool {
    id<MTL4CommandQueue> queue;
    size_t w, h;
    MTLPixelFormat format;
    id<MTLResidencySet> set;
    std::mutex m;
    std::vector<id<MTLTexture>> idle;
    Pool(id<MTL4CommandQueue> q, size_t w, size_t h, MTLPixelFormat f) : queue(q), w(w), h(h), format(f) {
        set = [q.device newResidencySetWithDescriptor:[MTLResidencySetDescriptor new] error:nil];
        resident(set, true);
    } // the queue that copies from them
    ~Pool() { resident(set, false); }
    id<MTLTexture> take() {
        std::lock_guard<std::mutex> hold(m);
        if (!idle.empty()) {
            id<MTLTexture> t = idle.back();
            idle.pop_back();
            return t;
        }
        if (!set) return nil;
        auto *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:w height:h mipmapped:NO];
        d.storageMode = MTLStorageModePrivate;
        d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
        id<MTLTexture> t = [queue.device newTextureWithDescriptor:d];
        if (t) {
            grow(set, t);
        }
        return t;
    }
    void give(id<MTLTexture> t) {
        std::lock_guard<std::mutex> hold(m);
        idle.push_back(t);
    }
};
// Bounds the stand-ins in flight. Its limit can change with every request: one for BG3's double-buffered vsync, otherwise two.
struct Gate {
    std::mutex m;
    std::condition_variable c;
    size_t inFlight = 0;
    bool acquire(size_t limit, double seconds) {
        std::unique_lock<std::mutex> hold(m);
        if (!c.wait_for(hold, std::chrono::duration<double>(seconds), [&] { return inFlight < limit; })) return false;
        inFlight++;
        return true;
    }
    void release() {
        std::lock_guard<std::mutex> hold(m);
        if (inFlight) inFlight--;
        c.notify_all();
    }
};
struct Task {
    id<MTLTexture> real, generated;
    std::shared_ptr<Pool> realPool, generatedPool;
    CAMetalLayer *layer;
    id<MTLSharedEvent> event;
    uint64_t value;  /* the copies wait for it; no event: no order */
    double interval; /* BG3's work time: its interval less the waits for a stand-in */
    double cadence;  /* BG3's interval between frames */
    double minimum;  /* BG3's own minimum duration, negative: none */
    NSArray *handlers;
    __weak PresentStandIn *standIn;
};
struct Cmd {
    id<MTL4CommandAllocator> allocator;
    id<MTL4CommandBuffer> buffer;
};
struct Unused {
    id<MTLTexture> texture;
    std::shared_ptr<Pool> pool;
    std::shared_ptr<std::atomic<bool>> back;
}; // a generated image that was not used
struct State {
    PresentHost host;
    id<MTL4CommandQueue> queue;      /* the copies' */
    id<MTLSharedEvent> ours, theirs; /* signalled by the frame's queue; by a Metal 3 buffer of a frame that BG3 drew */
    uint64_t oursValue = 0;
    std::atomic<uint64_t> theirsValue{0};
    MTLSharedEventListener *listener;
    std::mutex m, own; /* own: around every call to the copies' queue; taken after m */
    std::condition_variable wake;
    std::deque<Task> tasks;
    bool running = false, on = false; /* BG3 gets stand-ins */
    std::shared_ptr<Pool> standIns, generated;
    std::unordered_map<void *, std::shared_ptr<Pool>> lent; /* generated images out */
    std::vector<Unused> unstamped;
    Gate gate;
    std::atomic<NSUInteger> ids{0};
    std::atomic<double> waited{0};
    std::vector<Cmd> cmds; /* idle ones */
    id<MTL4ArgumentTable> table;
    std::unordered_map<NSUInteger, id<MTLRenderPipelineState>> draws;
    __weak CAMetalLayer *layer;
    id<MTLResidencySet> layerSet; // the thread's
    Count pairs, singles, copied, drawn, skipped, dropped, unshown, starved, overdue;
    struct Held {
        id<MTLTexture> target;
        std::shared_ptr<std::atomic<int>> pending;
    };
    std::vector<Held> held;
    id<MTLResidencySet> heldSet; /* the drawables' textures, resident and alive until the copies into them are done, whatever the
                                    layer does with a presented drawable. The thread's */
};
static std::atomic<bool> resting{false};
static State &p = *new State;   // never destroyed: the thread is detached and may still present while the process exits
static IMP nextReal, countReal; // CAMetalLayer's own
static id<CAMetalDrawable> realNext(CAMetalLayer *layer) { return ((id (*)(id, SEL))nextReal)(layer, @selector(nextDrawable)); }
static void fatal(const std::string &what) { p.host.fatal(what); }
static void resident(id<MTLResidencySet> set, bool add) {
    if (!set) return;
    std::lock_guard<std::mutex> held(p.own);
    if (add)
        [p.queue addResidencySet:set];
    else
        [p.queue removeResidencySet:set];
}
static void grow(id<MTLResidencySet> set, id<MTLTexture> t) {
    std::lock_guard<std::mutex> held(p.own);
    [set addAllocation:t];
    [set commit];
}

static NSView *viewFor(NSView *view, CAMetalLayer *layer) {
    if (view.layer == layer) return view;
    for (NSView *child in view.subviews)
        if (NSView *match = viewFor(child, layer)) return match;
    return nil;
}
static NSScreen *screenFor(CAMetalLayer *layer) {
    id delegate = layer.delegate;
    NSWindow *window = [delegate isKindOfClass:NSView.class] ? ((NSView *)delegate).window : nil;
    if (!window)
        for (NSWindow *candidate in NSApp.windows)
            if (viewFor(candidate.contentView, layer)) {
                window = candidate;
                break;
            }
    if (!window) window = NSApp.keyWindow ?: NSApp.mainWindow;
    return window.screen ?: NSScreen.mainScreen;
}
static void waitUntilMediaTime(CFTimeInterval target) {
    static mach_timebase_info_data_t info;
    if (!info.denom) mach_timebase_info(&info);
    double delay = target - CACurrentMediaTime();
    if (delay > 0) mach_wait_until(mach_absolute_time() + (uint64_t)(delay * 1e9 * info.denom / info.numer));
} // both use the host clock

// One image into a real drawable, on the thread: after the drawable is free and the frame is done. A copy where the two match; a
// draw into a drawable that only takes draws (framebufferOnly) or that has another size or format (the window was resized after
// BG3 took the stand-in).
static id<MTLRenderPipelineState> drawFor(MTLPixelFormat format) {
    auto &state = p.draws[format];
    if (state) return state;
    NSError *error = nil;
    id<MTLDevice> device = p.queue.device;
    id<MTLLibrary> library =
        [device newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal;\n"
                                      "struct V{float4 p [[position]];float2 uv;};vertex V Vertex(uint i [[vertex_id]]){float2 "
                                      "u=float2((i<<1)&2,i&2);return {float4(u*float2(2,-2)+float2(-1,1),0,1),u};}\n"
                                      "fragment float4 Fragment(V v [[stage_in]],texture2d<float> t [[texture(0)]]){constexpr "
                                      "sampler s(filter::nearest);return t.sample(s,v.uv);}"
                             options:nil
                               error:&error];
    auto *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = [library newFunctionWithName:@"Vertex"];
    d.fragmentFunction = [library newFunctionWithName:@"Fragment"];
    d.colorAttachments[0].pixelFormat = format;
    if (library) state = [device newRenderPipelineStateWithDescriptor:d error:&error];
    if (!state)
        fatal(std::string("Frame Generation: no pipeline to draw into the drawable: ") +
              (error.localizedDescription.UTF8String ?: ""));
    return state;
}
static bool put(id<MTLTexture> from, id<CAMetalDrawable> to, const Task &task, void (^done)()) {
    constexpr MTLStages All = MTLStageVertex | MTLStageFragment | MTLStageDispatch | MTLStageBlit;
    id<MTLDevice> device = p.queue.device;
    id<MTLTexture> target = to.texture;
    Cmd c{};
    {
        std::lock_guard<std::mutex> hold(p.m);
        if (!p.cmds.empty()) c = p.cmds.back(), p.cmds.pop_back();
    }
    if (!c.buffer) c = {[device newCommandAllocator], [device newCommandBuffer]};
    if (!c.allocator || !c.buffer) {
        fatal("Frame Generation: no command buffer for a copy.");
        return false;
    }
    [c.allocator reset];
    [c.buffer beginCommandBufferWithAllocator:c.allocator];
    c.buffer.label = @"Frame Generation image";
    if (!target.framebufferOnly && target.pixelFormat == from.pixelFormat && target.width == from.width &&
        target.height == from.height) {
        id<MTL4ComputeCommandEncoder> k = [c.buffer computeCommandEncoder];
        [k barrierAfterQueueStages:All beforeStages:MTLStageBlit visibilityOptions:MTL4VisibilityOptionDevice];
        [k copyFromTexture:from
                 sourceSlice:0
                 sourceLevel:0
                   toTexture:target
            destinationSlice:0
            destinationLevel:0
                  sliceCount:1
                  levelCount:1];
        [k endEncoding];
        p.copied++;
    } else {
        id<MTLRenderPipelineState> state = drawFor(target.pixelFormat);
        if (!p.table) {
            auto *ad = [MTL4ArgumentTableDescriptor new];
            ad.maxTextureBindCount = 1;
            p.table = [device newArgumentTableWithDescriptor:ad error:nil];
        }
        if (!state || !p.table) {
            if (state) fatal("Frame Generation: no argument table.");
            [c.buffer endCommandBuffer];
            return false;
        }
        auto *pass = [MTL4RenderPassDescriptor new];
        pass.colorAttachments[0].texture = target;
        pass.colorAttachments[0].loadAction = MTLLoadActionDontCare;
        pass.colorAttachments[0].storeAction = MTLStoreActionStore;
        id<MTL4RenderCommandEncoder> e = [c.buffer renderCommandEncoderWithDescriptor:pass];
        [e barrierAfterQueueStages:All beforeStages:MTLStageFragment visibilityOptions:MTL4VisibilityOptionDevice];
        [p.table setTexture:from.gpuResourceID atIndex:0];
        [e setArgumentTable:p.table atStages:MTLRenderStageFragment];
        [e setRenderPipelineState:state];
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        [e endEncoding];
        p.drawn++;
    }
    [c.buffer endCommandBuffer];
    std::shared_ptr<std::atomic<int>> pending;
    if (!p.heldSet) {
        p.heldSet = [device newResidencySetWithDescriptor:[MTLResidencySetDescriptor new] error:nil];
        if (!p.heldSet) {
            fatal("Frame Generation: no residency set for the drawables.");
            return false;
        }
        resident(p.heldSet, true);
    }
    {
        std::lock_guard<std::mutex> changing(p.own);
        bool changed = false;
        for (auto &x : p.held)
            if (x.target == target) pending = x.pending;
        if (!pending) {
            pending = std::make_shared<std::atomic<int>>(0);
            p.held.push_back({target, pending});
            [p.heldSet addAllocation:target];
            changed = true;
        }
        ++*pending;
        for (size_t i = 0; i < p.held.size() && p.held.size() > 4;) {
            auto &x = p.held[i];
            if (*x.pending) {
                i++;
                continue;
            }
            [p.heldSet removeAllocation:x.target];
            p.held.erase(p.held.begin() + i);
            changed = true;
        } /* a layer has three at most: more are from before a resize */
        if (changed) [p.heldSet commit];
    }
    auto *options = [MTL4CommitOptions new];
    [options addFeedbackHandler:^(id<MTL4CommitFeedback> f) {
      {
          std::lock_guard<std::mutex> hold(p.m);
          p.cmds.push_back(c);
      }
      (void)to;
      (void)target;
      --*pending;
      done();
      if (f.error)
          fatal(std::string("Frame Generation: GPU error in a copy: ") + (f.error.localizedDescription.UTF8String ?: ""));
    }];
    std::lock_guard<std::mutex> held(p.own);
    id<MTL4CommandBuffer> b = c.buffer;
    [p.queue waitForDrawable:to];
    if (task.event)
        [p.queue waitForEvent:task.event value:task.value]; /* one queue runs in commit order */
    [p.queue commit:&b count:1 options:options];
    [p.queue signalDrawable:to];
    return true;
}

static void run() {
    pthread_setname_np("BG3 Frame Generation Present (Metal 4)");
    // Each rendered frame yields a generated and a real image that finish on the GPU at about the same time. To look smooth they
    // must reach the display about half a frame interval apart, generated first. Vsync on: minimum durations, see split().
    // Standalone at 120 Hz, two presents every 50 ms with display sync off: 118 of 120 shown, every gap exactly 25 ms (plain
    // presents: 59 of 120 shown); live at about 20 rendered fps this was much smoother than plain presents, which dropped 20-28%
    // of the generated images.
    // Vsync off, at any rate: timed presents composite a window, and the minimum durations would cap a faster BG3's frame rate
    // (standalone at 125 pairs/s: exactly 120 images/s, falling behind); presenting both images at once shows the generated one
    // for a sliver at most (live: very jittery). So the generated image is presented when its copy is done, and the real one half
    // an interval later, tearing as vsync off does without Frame Generation. The wait is skipped when BG3's next frame is already
    // queued, so this thread never falls behind. Switching between timed and plain presents near half the refresh rate flipped
    // the window between composited and direct (live, windowed), so vsync off is always plain. BG3's buffering sets the stand-ins
    // in flight on every path, less the drawable on screen as without Frame Generation: one when double-buffered, for lower
    // latency, otherwise two (live at 32 fps, triple-buffered: 47 ms from commit to display with one stand-in, 107 ms with three;
    // one cost frames with vsync off, where BG3 always asks for three, and held BG3 at about 40 fps: it waited on this thread's
    // spacing). Both copies are committed at once, and the stand-in is released when the real copy completes, before any wait:
    // BG3 never waits for this thread's pacing. (Designs that waited for the display held stand-ins and slowed BG3 to about 13
    // fps.)
    double smoothedCadence = 0;
    auto refresh = std::make_shared<std::atomic<double>>(1.0 / 60), granularity = std::make_shared<std::atomic<double>>(0);
    unsigned refreshCheck = 0; // the display's, read on the main thread now and then: the window can move
    for (;;) @autoreleasepool {
            Task task;
            {
                std::unique_lock<std::mutex> hold(p.m);
                p.wake.wait(hold, [] { return !p.on || !p.tasks.empty(); });
                if (p.tasks.empty()) {
                    resident(p.layerSet, false);
                    p.layerSet = nil;
                    p.layer = nil;
                    p.running = false;
                    return;
                } // Frame Generation is off and what was queued is shown. This thread owns nothing that a release could free: it
                  // never joins
                task = std::move(p.tasks.front());
                p.tasks.pop_front();
            }
            if (task.cadence > 0) {
                double sample = fmin(fmax(task.cadence, 1.0 / 240), 0.1);
                smoothedCadence = smoothedCadence > 0 ? smoothedCadence * 0.75 + sample * 0.25 : sample;
            }
            const double interval =
                smoothedCadence > 0 ? smoothedCadence : 1.0 / 60; // presentation follows BG3's actual frame interval
            if (refreshCheck++ % 30 == 0) {
                CAMetalLayer *layer = task.layer;
                dispatch_async(dispatch_get_main_queue(), ^{
                  NSScreen *screen = screenFor(layer);
                  NSInteger fps = screen.maximumFramesPerSecond;
                  if (fps > 0) {
                      refresh->store(1.0 / fps);
                      granularity->store(fmax(screen.displayUpdateGranularity, 0));
                  }
                });
            }
            if (task.layer != p.layer) {
                resident(p.layerSet, false);
                p.layer = task.layer;
                p.layerSet = task.layer.residencySet;
                resident(p.layerSet, true);
            } // on the queue that writes its drawables
            const bool spaced = !task.layer.displaySyncEnabled;
            const Split s = split(interval, task.minimum, refresh->load(), granularity->load());
            dispatch_semaphore_t generatedReady = spaced ? dispatch_semaphore_create(0) : nil,
                                 realReady = spaced ? dispatch_semaphore_create(0) : nil;
            id<CAMetalDrawable> generatedDrawable = nil;
            if (task.generated) {
                generatedDrawable = realNext(task.layer);
                auto pool = task.generatedPool;
                id<MTLTexture> generated = task.generated;
                if (generatedDrawable) {
                    if (!put(generated, generatedDrawable, task, ^{
                          if (pool) pool->give(generated);
                          if (generatedReady) dispatch_semaphore_signal(generatedReady);
                        }))
                        return;
                    if (!spaced) [generatedDrawable presentAfterMinimumDuration:s.generated];
                } else {
                    if (pool) pool->give(generated);
                    p.skipped++;
                }
            } // BG3 may hold the remaining drawables briefly (while leaving Frame Generation): the frame goes without its
              // generated image
            const dispatch_time_t limit = dispatch_time(DISPATCH_TIME_NOW, (int64_t)((interval + 0.2) * NSEC_PER_SEC));
            id<CAMetalDrawable> drawable = realNext(task.layer);
            auto pool = task.realPool;
            id<MTLTexture> real = task.real;
            if (!drawable) {
                pool->give(real);
                p.gate.release();
                p.dropped++;
                if (spaced && generatedDrawable && !dispatch_semaphore_wait(generatedReady, limit)) [generatedDrawable present];
                continue;
            } // dropping one frame is recoverable; never end the game for it
            NSArray *handlers = task.handlers;
            __weak PresentStandIn *standIn = task.standIn;
            [drawable addPresentedHandler:^(id<MTLDrawable> d) {
              PresentStandIn *owner = standIn;
              if (owner) owner->shown = d.presentedTime;
              for (MTLDrawablePresentedHandler h in handlers) h(owner ?: d);
            }];
            if (!put(real, drawable, task, ^{
                  pool->give(real);
                  p.gate.release();
                  if (realReady) dispatch_semaphore_signal(realReady);
                }))
                return;
            if (!spaced) {
                if (generatedDrawable)
                    [drawable presentAfterMinimumDuration:s.real];
                else
                    [drawable present];
            } // a frame without a generated image (menus, loading) shows at once
            else {
                auto backlog = [] {
                    std::lock_guard<std::mutex> hold(p.m);
                    return !p.tasks.empty();
                };
                CFTimeInterval realAt = 0;
                if (generatedDrawable) {
                    if (!dispatch_semaphore_wait(generatedReady, limit)) {
                        [generatedDrawable present];
                        realAt = CACurrentMediaTime() + interval * 0.5;
                    } else
                        p.overdue++;
                }
                if (!dispatch_semaphore_wait(realReady, limit)) {
                    if (realAt > 0 && !backlog()) waitUntilMediaTime(realAt);
                    [drawable present];
                } else
                    p.overdue++;
            }
            if (generatedDrawable)
                p.pairs++;
            else
                p.singles++;
        }
}

// ---- what BG3 and the renderer ask for
static std::shared_ptr<Pool> poolFor(std::shared_ptr<Pool> State::*which, size_t w, size_t h, MTLPixelFormat format) {
    std::lock_guard<std::mutex> hold(p.m);
    auto &pool = p.*which;
    if (!pool || pool->w != w || pool->h != h || pool->format != format) pool = std::make_shared<Pool>(p.queue, w, h, format);
    return pool;
} // a resize replaces the pool; textures in flight keep the old one alive
// Like -[CAMetalLayer nextDrawable]: blocks (up to one second) while BG3's buffering (clamped to 2...3, less one for the drawable
// on screen) is in flight, then returns nil.
static id next(CAMetalLayer *layer, NSUInteger limit) {
    const size_t w = (size_t)layer.drawableSize.width, h = (size_t)layer.drawableSize.height;
    const MTLPixelFormat format = layer.pixelFormat;
    if (!w || !h) return nil;
    if (layer.device != p.queue.device) {
        fatal("Frame Generation: the layer is on another device than our queue.");
        return nil;
    }
    {
        std::lock_guard<std::mutex> hold(p.m);
        p.on = true;
        if (!p.running) {
            p.running = true;
            std::thread(run).detach();
        }
    }
    const double start = CACurrentMediaTime();
    const bool acquired = p.gate.acquire(std::min<size_t>(std::max<size_t>(limit, 2), 3) - 1, 1);
    p.waited.fetch_add(CACurrentMediaTime() - start);
    if (!acquired) {
        p.starved++;
        return nil;
    }
    auto pool = poolFor(&State::standIns, w, h, format);
    id<MTLTexture> texture = pool->take();
    if (!texture) {
        p.gate.release();
        fatal("Frame Generation: no texture for a stand-in drawable.");
        return nil;
    }
    PresentStandIn *d = [PresentStandIn new];
    d->image = texture;
    d->on = layer;
    d->pool = pool;
    d->number = ++p.ids;
    d->handlers = [NSMutableArray array];
    return d;
}
static id<MTLTexture> target(id<MTLTexture> like) {
    auto pool = poolFor(&State::generated, like.width, like.height, like.pixelFormat);
    id<MTLTexture> t = pool->take();
    if (!t) {
        fatal("Frame Generation: no texture for the generated image.");
        return nil;
    }
    std::lock_guard<std::mutex> hold(p.m);
    p.lent[(__bridge void *)t] = pool;
    return t;
}
static void back(const Unused &x) {
    if (!x.back->exchange(true)) x.pool->give(x.texture);
}
// A generated image that no frame shows. It returns to its pool when the GPU is past the frame that may have drawn into it:
// presentOrdered() says when for a frame of ours, the next one at the latest.
static void discard(id<MTLTexture> texture) {
    Unused x{texture, nullptr, std::make_shared<std::atomic<bool>>(false)};
    {
        std::lock_guard<std::mutex> hold(p.m);
        auto i = p.lent.find((__bridge void *)texture);
        if (i != p.lent.end()) {
            x.pool = i->second;
            p.lent.erase(i);
            p.unstamped.push_back(x);
        }
    }
}
// The stand-in is done on the CPU: BG3 commits its frame buffer, or presented the drawable itself. `generated` is shown first
// when there is one.
static void submit(PresentStandIn *standIn, id<MTLTexture> generated, id buffer, double interval, double minimum) {
    NSArray *handlers = [standIn take];
    if (!handlers) return;
    const double waited = p.waited.exchange(0), cadence = interval;
    if (interval > 0) interval = fmax(interval - waited, 1.0 / 240); // time blocked on a stand-in is not BG3's work
    Task task{standIn->image, generated, standIn->pool, nullptr,  standIn->on, nil, 0,
              interval,       cadence,   minimum,       handlers, standIn};
    if (standIn->order)
        task.event = standIn->orderedBy, task.value = standIn->order; // a frame of ours: BG3's buffer plays no part
    else if (buffer) {
        if (![buffer respondsToSelector:@selector(encodeSignalEvent:value:)]) {
            fatal("Frame Generation: a frame that is not ours came with a buffer that cannot signal.");
            return;
        }
        task.event = p.theirs;
        task.value = ++p.theirsValue;
        [(id<MTLCommandBuffer>)buffer encodeSignalEvent:p.theirs value:task.value];
    } // BG3 drew it: behind that buffer
    std::lock_guard<std::mutex> hold(p.m);
    if (generated) {
        auto i = p.lent.find((__bridge void *)generated);
        if (i != p.lent.end()) task.generatedPool = i->second, p.lent.erase(i);
    }
    p.tasks.push_back(std::move(task));
    if (!p.running) {
        p.running = true;
        std::thread(run).detach();
    }
    p.wake.notify_all();
}
// Frame Generation is off: the pools go, and the thread when it has shown what was queued.
static void leave() {
    {
        std::lock_guard<std::mutex> hold(p.m);
        if (!p.on) return;
        p.on = false;
        p.standIns = nullptr;
        p.generated = nullptr;
    }
    p.wake.notify_all();
}
// ---- CAMetalLayer's two methods.
static const void *bg3Count() {
    return sel_registerName("bg3mfxDrawableCountOfBG3");
} // of the layer, while Frame Generation holds it at three: BG3's own number
static void realCount(CAMetalLayer *layer, NSUInteger n) {
    ((void (*)(id, SEL, NSUInteger))countReal)(layer, @selector(setMaximumDrawableCount:), n);
}
static void layerCount(CAMetalLayer *layer, SEL, NSUInteger n) {
    if (objc_getAssociatedObject(layer, bg3Count()))
        objc_setAssociatedObject(layer, bg3Count(), @(n), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    else
        realCount(layer, n);
}
static id layerNext(CAMetalLayer *layer, SEL) {
    NSNumber *asked = objc_getAssociatedObject(layer, bg3Count());
    if (resting || !p.host.wanted()) {
        leave();
        if (asked) {
            objc_setAssociatedObject(layer, bg3Count(), nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            realCount(layer, asked.unsignedIntegerValue);
        }
        return realNext(layer);
    }
    if (!asked)
        objc_setAssociatedObject(layer, bg3Count(), asked = @(layer.maximumDrawableCount), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (layer.maximumDrawableCount != 3) realCount(layer, 3);
    return next(layer, asked.unsignedIntegerValue);
}
static bool hookLayer() {
    Class c = CAMetalLayer.class;
    Method n = class_getInstanceMethod(c, @selector(nextDrawable)),
           m = class_getInstanceMethod(c, @selector(setMaximumDrawableCount:));
    if (!n || !m) return false;
    nextReal = method_getImplementation(n);
    countReal = method_getImplementation(m);
    method_setImplementation(m, (IMP)layerCount);
    method_setImplementation(n, (IMP)layerNext);
    return true;
}
}

@implementation PresentStandIn
- (id<MTLTexture>)texture {
    return image;
}
- (CAMetalLayer *)layer {
    return on;
}
- (NSUInteger)drawableID {
    return number;
}
- (void)orderedBy:(id<MTLSharedEvent>)event value:(uint64_t)value {
    orderedBy = event;
    order = value;
}
- (CFTimeInterval)presentedTime {
    return shown;
}
- (void)addPresentedHandler:(MTLDrawablePresentedHandler)block {
    std::lock_guard<std::mutex> hold(lock);
    if (block) [handlers addObject:[block copy]];
}
- (NSArray *)take {
    std::lock_guard<std::mutex> hold(lock);
    if (submitted) return nil;
    submitted = true;
    return [handlers copy];
}
- (void)dealloc {
    if (!submitted) {
        pool->give(image);
        present::p.gate.release();
        present::p.unshown++;
    }
} // BG3 dropped it without presenting: no frame of ours was committed into it
- (id<MTLTexture>)generatedTargetLike:(id<MTLTexture>)texture {
    return present::target(texture);
}
- (void)dropGenerated:(id<MTLTexture>)texture {
    present::discard(texture);
}
- (void)submitGenerated:(id<MTLTexture>)generated afterBuffer:(id)buffer interval:(double)interval minimum:(double)minimum {
    present::submit(self, generated, buffer, interval, minimum);
}
- (void)present {
    present::submit(self, nil, nil, 0, -1);
} // without a command buffer: no order
- (void)presentAtTime:(CFTimeInterval)time {
    [self present];
}
- (void)presentAfterMinimumDuration:(CFTimeInterval)duration {
    [self present];
}
@end

static void presentStart(const PresentHost &host) {
    using namespace present;
    p.host = host;
    if (!host.wanted) return;
    id<MTLDevice> device = host.renderer.device;
    auto *d = [MTL4CommandQueueDescriptor new];
    d.label = @"BG3 Frame Generation presentation (Metal 4)";
    p.queue = [device newMTL4CommandQueueWithDescriptor:d error:nil];
    p.ours = [device newSharedEvent];
    p.theirs = [device newSharedEvent];
    p.listener = [[MTLSharedEventListener alloc]
        initWithDispatchQueue:dispatch_queue_create("bg3mfx.metal4.present", DISPATCH_QUEUE_SERIAL)];
    if (!p.queue || !p.ours || !p.theirs || !p.listener) {
        fatal("Frame Generation: no queue or event for presenting.");
        return;
    }
    if (!hookLayer()) fatal("Frame Generation: the layer has not the methods that we know.");
}
static bool presentStandIn(id drawable) {
    return [drawable respondsToSelector:@selector(submitGenerated:afterBuffer:interval:minimum:)];
}
static void presentRest() { present::resting = true; }
static void presentOrdered(id drawable) {
    using namespace present;
    const uint64_t n = ++p.oursValue;
    [p.host.renderer signalEvent:p.ours value:n];
    [(PresentStandIn *)drawable orderedBy:p.ours value:n];
    std::vector<Unused> unused;
    {
        std::lock_guard<std::mutex> hold(p.m);
        unused.swap(p.unstamped);
    }
    for (size_t i = 0; i < unused.size(); i++) {
        const Unused x = unused[i]; /* a copy: a block keeps a reference as a reference */
        if (!x.back->load()) [p.ours notifyListener:p.listener atValue:n block:^(id<MTLSharedEvent>, uint64_t) { back(x); }];
    }
}

// Presenter.h : Frame Generation's two images reach the screen through Metal 4 (BG3 4.1.1.7854485).
// While Frame Generation is on BG3 gets stand-in drawables, and each frame is shown as a generated and a real image, copied to
// real drawables on the frame's own queue. How BG3 gets here: presentStart() puts itself in front of two methods of CAMetalLayer.
// nextDrawable hands out a stand-in while the menu's checkbox is on, and the layer then holds three drawables (two images a frame
// need them); setMaximumDrawableCount: keeps what BG3 asks for meanwhile, which limits the stand-ins, and which the layer gets
// back when Frame Generation goes off. The real drawables come from the method behind ours. All that BG3 or the renderer does
// with a stand-in goes to the stand-in itself. Order: a stand-in is submitted right after the commit of the work that drew it, so
// its copies follow that work on the same queue, behind a barrier. No event is waited for: Metal 4 gives up such a wait after 4 s,
// says nothing, and would copy an image that is not drawn yet.
// Presenting does not block, but a drawable has to be free: nextDrawable holds the render thread and waitForDrawable the queue
// until the screen lets one go. Measured offline (small window, 120 Hz, vsync on) against a thread with a queue of its own: as
// many frames or more at every load, and without a frame cap 49 to 83 ms from a frame's start to its real image instead of 72 to
// 145; little difference at a cap of 30 fps. The Metal HUD draws into images presented this way; it does not draw into Metal 3
// presents once the process has presented with Metal 4. Any failure is fatal().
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
#include <memory>
#include <mutex>
#include <objc/runtime.h>
#include <string>
#include <unordered_map>
#include <vector>

struct PresentHost {
    id<MTL4CommandQueue> queue;         /* the renderer's */
    std::mutex *order;                  /* held around every call to it */
    bool (*wanted)();                   /* is Frame Generation on? Null: never, nothing to do */
    void (*fatal)(const std::string &); /* reports */
};
[[maybe_unused]] static void
presentStart(const PresentHost &host); // once, when the queue is there: from here on the layer's drawables go through us
[[maybe_unused]] static void
presentCommitted(); // render thread, with the queue's lock held, right after the commits of a frame of ours: generated images
                    // that no frame shows are free again when the GPU is past them
[[maybe_unused]] static bool presentStandIn(id drawable); // one of ours
[[maybe_unused]] static void
presentRest(); // after an error: BG3 gets the layer's own drawables again. A stand-in that BG3 still holds is shown

namespace present {
struct Pool;
}
@interface PresentStandIn : NSObject <CAMetalDrawable> {
@public
    id<MTLTexture> image;
    CAMetalLayer *on;
    std::shared_ptr<present::Pool> pool;
    NSUInteger number;
    std::mutex lock;
    bool submitted;
    NSMutableArray *handlers;
    std::atomic<double> shown;
}
- (id<MTLTexture>)generatedTargetLike:
    (id<MTLTexture>)texture; // for the frame's generated image, on loan until it is submitted or dropped
- (void)dropGenerated:(id<MTLTexture>)texture;
- (void)submitGenerated:(id<MTLTexture>)generated
               interval:(double)interval
                minimum:(double)minimum; // all work that draws the frame is committed to the queue, or done: show it, the
                                         // generated image first when there is one
- (NSArray *)take;                       // hands over the texture and its slot exactly once: the handlers BG3 added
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
struct Pool {
    id<MTLDevice> device;
    size_t w, h;
    MTLPixelFormat format;
    size_t made = 0;
    std::mutex m;
    std::vector<id<MTLTexture>> idle;
    Pool(id<MTLDevice> d, size_t w, size_t h, MTLPixelFormat f) : device(d), w(w), h(h), format(f) {}
    id<MTLTexture> take() {
        std::lock_guard<std::mutex> hold(m);
        if (!idle.empty()) {
            id<MTLTexture> t = idle.back();
            idle.pop_back();
            return t;
        }
        auto *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:w height:h mipmapped:NO];
        d.storageMode = MTLStorageModePrivate;
        d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
        id<MTLTexture> t = [device newTextureWithDescriptor:d];
        if (t) made++;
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
    double interval; /* between BG3's frames */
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
    id<MTLSharedEvent> past; /* signalled on the queue behind frames with an unused generated image */
    uint64_t pastValue = 0;
    MTLSharedEventListener *listener;
    std::mutex showing, m; /* showing: around one frame's two presents, taken first. Never m around the queue's lock: the renderer
                              takes m with that lock held */
    dispatch_queue_t late; /* shows what is presented without a place on the queue */
    bool on = false; /* BG3 gets stand-ins */
    std::shared_ptr<Pool> standIns, generated;
    std::unordered_map<void *, std::shared_ptr<Pool>> lent; /* generated images out */
    std::vector<Unused> unstamped;
    Gate gate;
    std::atomic<NSUInteger> ids{0};
    std::vector<Cmd> cmds; /* idle ones */
    id<MTL4ArgumentTable> table;
    std::unordered_map<NSUInteger, id<MTLRenderPipelineState>> draws;
    double cadence = 0; /* BG3's interval between frames, smoothed */
    std::atomic<double> refresh{1.0 / 60}, granularity{0}; /* the display's */
    unsigned refreshCheck = 0;
    Count pairs, singles, copied, drawn, skipped, dropped, unshown, starved;
    struct Held {
        id<MTLTexture> target;
        std::shared_ptr<std::atomic<int>> pending;
        uint64_t last;
    };
    std::vector<Held> held;
    uint64_t puts = 0;
    id<MTLResidencySet> heldSet; /* on the queue: the images and the drawables' textures, resident and alive until the copies are
                                    done, whatever the layer does with a presented drawable */
};
static std::atomic<bool> resting{false};
static State &p = *new State;   // never destroyed: the GPU's handlers may still run while the process exits
static IMP nextReal, countReal; // CAMetalLayer's own
static id<CAMetalDrawable> realNext(CAMetalLayer *layer) { return ((id (*)(id, SEL))nextReal)(layer, @selector(nextDrawable)); }
static void fatal(const std::string &what) { p.host.fatal(what); }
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
// One image into a real drawable, behind all that is on the queue and when the drawable is free. A copy where the two match; a
// draw into a drawable that only takes draws (framebufferOnly) or that has another size or format (the window was resized after
// BG3 took the stand-in).
static id<MTLRenderPipelineState> drawFor(MTLPixelFormat format) {
    auto &state = p.draws[format];
    if (state) return state;
    NSError *error = nil;
    id<MTLDevice> device = p.host.queue.device;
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
static bool letGo(uint64_t unused) { // with 'showing' and the queue's lock: of textures that no copy uses, nor used lately
    const size_t n = p.held.size();
    std::erase_if(p.held, [&](auto &x) {
        if (*x.pending || p.puts - x.last < unused) return false;
        [p.heldSet removeAllocation:x.target];
        return true;
    });
    return p.held.size() != n;
}
static bool put(id<MTLTexture> from, id<CAMetalDrawable> to, void (^done)()) {
    constexpr MTLStages All = MTLStageVertex | MTLStageFragment | MTLStageDispatch | MTLStageBlit;
    id<MTLDevice> device = p.host.queue.device;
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
    auto *options = [MTL4CommitOptions new];
    std::lock_guard<std::mutex> ordered(*p.host.order);
    std::vector<std::shared_ptr<std::atomic<int>>> pending;
    bool changed = false;
    p.puts++;
    for (id<MTLTexture> t : {from, target}) {
        auto x = std::find_if(p.held.begin(), p.held.end(), [&](auto &h) { return h.target == t; });
        if (x == p.held.end()) {
            p.held.push_back({t, std::make_shared<std::atomic<int>>(0), 0});
            [p.heldSet addAllocation:t];
            changed = true;
            x = p.held.end() - 1;
        }
        x->last = p.puts;
        ++*x->pending;
        pending.push_back(x->pending);
    }
    changed |= letGo(16); /* what is not used any more is from before a resize */
    if (changed) [p.heldSet commit];
    [options addFeedbackHandler:^(id<MTL4CommitFeedback> f) {
      {
          std::lock_guard<std::mutex> hold(p.m);
          p.cmds.push_back(c);
      }
      (void)to;
      for (auto &x : pending) --*x;
      done();
      if (f.error)
          fatal(std::string("Frame Generation: GPU error in a copy: ") + (f.error.localizedDescription.UTF8String ?: ""));
    }];
    id<MTL4CommandBuffer> b = c.buffer;
    [p.host.queue waitForDrawable:to];
    [p.host.queue commit:&b count:1 options:options];
    [p.host.queue signalDrawable:to];
    return true;
}

// Each rendered frame yields a generated and a real image. To look smooth they must be on screen about half a frame interval
// apart, generated first: by minimum durations, see split(). Frame Generation needs BG3's vsync. BG3's buffering sets the
// stand-ins in flight, less the drawable on screen as without Frame Generation; one is released when its real copy completes.
static void show(const Task &task) {
    std::lock_guard<std::mutex> alone(p.showing);
    if (task.interval > 0) {
        const double sample = fmin(fmax(task.interval, 1.0 / 240), 0.1);
        p.cadence = p.cadence > 0 ? p.cadence * 0.75 + sample * 0.25 : sample;
    }
    if (p.refreshCheck++ % 30 == 0) { // the window can move to another screen
        CAMetalLayer *layer = task.layer;
        dispatch_async(dispatch_get_main_queue(), ^{
          NSScreen *screen = screenFor(layer);
          NSInteger fps = screen.maximumFramesPerSecond;
          if (fps > 0) {
              p.refresh.store(1.0 / fps);
              p.granularity.store(fmax(screen.displayUpdateGranularity, 0));
          }
        });
    }
    const Split s = split(p.cadence > 0 ? p.cadence : 1.0 / 60, task.minimum, p.refresh.load(), p.granularity.load());
    bool pair = false, none = false;
    if (task.generated) {
        auto pool = task.generatedPool;
        id<MTLTexture> generated = task.generated;
        const double start = CACurrentMediaTime();
        id<CAMetalDrawable> drawable = realNext(task.layer);
        void (^done)() = ^{
          if (pool) pool->give(generated);
        };
        if (!drawable) {
            done();
            p.skipped++;
            none = CACurrentMediaTime() - start > 0.5; // the screen takes nothing now (it is off): BG3 is not held up twice
        } else if (put(generated, drawable, done)) {
            [drawable presentAfterMinimumDuration:s.generated];
            pair = true;
        }
    } // without a drawable the frame goes without its generated image
    auto pool = task.realPool;
    id<MTLTexture> real = task.real;
    void (^done)() = ^{
      pool->give(real);
      p.gate.release();
    };
    id<CAMetalDrawable> drawable = none ? nil : realNext(task.layer);
    if (!drawable) {
        done();
        p.dropped++;
        return;
    } // dropping one frame is recoverable; never end the game for it
    NSArray *handlers = task.handlers;
    __weak PresentStandIn *standIn = task.standIn;
    [drawable addPresentedHandler:^(id<MTLDrawable> d) {
      PresentStandIn *owner = standIn;
      if (owner) owner->shown = d.presentedTime;
      for (MTLDrawablePresentedHandler h in handlers) h(owner ?: d);
    }];
    if (!put(real, drawable, done)) {
        done();
        return;
    }
    if (pair)
        [drawable presentAfterMinimumDuration:s.real], p.pairs++;
    else
        [drawable present], p.singles++; // a frame without a generated image (menus, loading) shows at once
}

// ---- what BG3 and the renderer ask for
static std::shared_ptr<Pool> poolFor(std::shared_ptr<Pool> State::*which, size_t w, size_t h, MTLPixelFormat format) {
    std::lock_guard<std::mutex> hold(p.m);
    auto &pool = p.*which;
    if (!pool || pool->w != w || pool->h != h || pool->format != format)
        pool = std::make_shared<Pool>(p.host.queue.device, w, h, format);
    return pool;
} // a resize replaces the pool; textures in flight keep the old one alive
// Like -[CAMetalLayer nextDrawable]: blocks (up to one second) while BG3's buffering (clamped to 2...3, less one for the drawable
// on screen) is in flight, then returns nil.
static id next(CAMetalLayer *layer, NSUInteger limit) {
    const size_t w = (size_t)layer.drawableSize.width, h = (size_t)layer.drawableSize.height;
    const MTLPixelFormat format = layer.pixelFormat;
    if (!w || !h) return nil;
    if (layer.device != p.host.queue.device) {
        fatal("Frame Generation: the layer is on another device than our queue.");
        return nil;
    }
    {
        std::lock_guard<std::mutex> hold(p.m);
        p.on = true;
    }
    const bool acquired = p.gate.acquire(std::min<size_t>(std::max<size_t>(limit, 2), 3) - 1, 1);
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
// presentCommitted() says when.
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
static void submit(PresentStandIn *standIn, id<MTLTexture> generated, double interval, double minimum) {
    NSArray *handlers = [standIn take];
    if (!handlers) return;
    Task task{standIn->image, generated, standIn->pool, nullptr, standIn->on, interval, minimum, handlers, standIn};
    if (generated) {
        std::lock_guard<std::mutex> hold(p.m);
        auto i = p.lent.find((__bridge void *)generated);
        if (i != p.lent.end()) task.generatedPool = i->second, p.lent.erase(i);
    }
    @autoreleasepool {
        show(task);
    } // the layer gets its drawables back at once
}
// Frame Generation is off: the pools go, and what the copies held, when they are done.
static void leave() {
    std::shared_ptr<Pool> a, b;
    {
        std::lock_guard<std::mutex> hold(p.m);
        p.on = false;
        a.swap(p.standIns);
        b.swap(p.generated);
    }
    std::unique_lock<std::mutex> alone(p.showing, std::try_to_lock);
    if (!alone || p.held.empty()) return;
    std::lock_guard<std::mutex> ordered(*p.host.order);
    if (letGo(0)) [p.heldSet commit];
    p.cadence = 0;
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
- (void)submitGenerated:(id<MTLTexture>)generated interval:(double)interval minimum:(double)minimum {
    present::submit(self, generated, interval, minimum);
}
- (void)present {
    dispatch_async(present::p.late, ^{ present::submit(self, nil, 0, -1); });
} // from a completion handler, of a frame BG3 drew on Metal 3: its work is done. The wait for a drawable is not the handler's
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
    id<MTLDevice> device = host.queue.device;
    p.past = [device newSharedEvent];
    p.heldSet = [device newResidencySetWithDescriptor:[MTLResidencySetDescriptor new] error:nil];
    p.late = dispatch_queue_create("bg3mfx.metal4.present", DISPATCH_QUEUE_SERIAL);
    p.listener = [[MTLSharedEventListener alloc] initWithDispatchQueue:p.late];
    if (!p.past || !p.heldSet || !p.listener) {
        fatal("Frame Generation: no event or residency set for presenting.");
        return;
    }
    {
        std::lock_guard<std::mutex> ordered(*host.order);
        [host.queue addResidencySet:p.heldSet];
    }
    if (!hookLayer()) fatal("Frame Generation: the layer has not the methods that we know.");
}
static bool presentStandIn(id drawable) {
    return [drawable respondsToSelector:@selector(submitGenerated:interval:minimum:)];
}
static void presentRest() { present::resting = true; }
static void presentCommitted() {
    using namespace present;
    std::vector<Unused> unused;
    {
        std::lock_guard<std::mutex> hold(p.m);
        unused.swap(p.unstamped);
    }
    if (unused.empty()) return;
    const uint64_t n = ++p.pastValue;
    [p.host.queue signalEvent:p.past value:n];
    for (size_t i = 0; i < unused.size(); i++) {
        const Unused x = unused[i]; /* a copy: a block keeps a reference as a reference */
        [p.past notifyListener:p.listener atValue:n block:^(id<MTLSharedEvent>, uint64_t) { back(x); }];
    }
}

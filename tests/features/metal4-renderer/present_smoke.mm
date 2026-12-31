// Presenter.h on made-up frames, in a small window that does not take the focus. A made-up renderer draws two flat colours on
// its own queue, sometimes late on purpose, and hands them over as Encoding.h does. The real drawables that the presenting thread
// takes and every present it makes are recorded, and the images are read back: their colour says which frame was copied, pixels
// of another colour are the Metal HUD. "rgba16float" as an argument: the same with Improved Display's drawable format.
#define BG3MFX_METAL4_TEST 1
#import <AppKit/AppKit.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#include "features/metal4-renderer/metalfx/Presenter.h"
#include <sched.h>
#include <set>
#include <unistd.h>

static id<MTLDevice> dev;
static CAMetalLayer *layer;
static id<MTL4CommandQueue> rq; /* the renderer's */
static id<MTLCommandQueue> m3;  /* reading back; the frames "BG3 drew" */
static id<MTLResidencySet> rset;
static id<MTLSharedEvent> gate;
static uint64_t gateValue;
static std::mutex sharedLock;
static int failures;
static std::string said;
static void expect(bool ok, const char *what) {
    printf("%s %s\n", ok ? "ok    " : "FAILED", what);
    fflush(stdout);
    failures += !ok;
}
static double now() { return CACurrentMediaTime(); }
static void nap(double ms) {
    const double until = now() + ms / 1e3;
    while (now() < until) sched_yield();
} // exact: the timers of an app that is not in front can be 100 ms late (Low Power Mode), and this window never takes the focus

// ---- the layer's own methods, as Presenter.h finds them
struct Present {
    void *drawable;
    double at, least; /* -1: a plain present */
    bool thread;
    double done; /* when the call came back: a plain present of a window that the system composites can block for a long time */
};
static std::mutex recLock;
static std::vector<Present> presents;
static NSMutableArray *taken;                /* real drawables the thread took, in order */
static std::vector<double> shownAt;          /* their presentedTime, in the order they were taken; 0: never on screen */
static void (*ordered)(id) = presentOrdered; /* the call closeWindow() makes */
static bool generation;
static bool wanted() { return generation; }
static void buffering(NSUInteger n) { layer.maximumDrawableCount = n; } // as BG3 does
static bool onThread() {
    char n[64] = "";
    pthread_getname_np(pthread_self(), n, sizeof n);
    return !strncmp(n, "BG3 Frame Gen", 13);
}
static std::atomic<int> starve{0};
static bool keep = true, timing = false;
static IMP nextWas, presentWas, presentLeastWas;
static void presentRec(id self, SEL s) {
    size_t i;
    {
        std::lock_guard<std::mutex> hold(recLock);
        i = presents.size();
        presents.push_back({(__bridge void *)self, now(), -1, onThread(), 0});
    }
    ((void (*)(id, SEL))presentWas)(self, s);
    std::lock_guard<std::mutex> hold(recLock);
    if (i < presents.size() && presents[i].drawable == (__bridge void *)self) presents[i].done = now();
}
static void presentLeastRec(id self, SEL s, CFTimeInterval least) {
    {
        std::lock_guard<std::mutex> hold(recLock);
        presents.push_back({(__bridge void *)self, now(), least, onThread(), 0});
    }
    ((void (*)(id, SEL, CFTimeInterval))presentLeastWas)(self, s, least);
}
static id layerNext(CAMetalLayer *self, SEL s) {
    if (onThread()) {
        if (starve > 0) {
            starve--;
            return nil;
        }
        id<CAMetalDrawable> d = ((id (*)(id, SEL))nextWas)(self, s);
        if (!d) return nil;
        if (!presentWas) {
            Class c = object_getClass(d);
            presentWas = method_setImplementation(class_getInstanceMethod(c, @selector(present)), (IMP)presentRec);
            presentLeastWas = method_setImplementation(class_getInstanceMethod(c, @selector(presentAfterMinimumDuration:)),
                                                       (IMP)presentLeastRec);
        }
        if (timing) {
            size_t i;
            {
                std::lock_guard<std::mutex> hold(recLock);
                i = shownAt.size();
                shownAt.push_back(-1);
            }
            [d addPresentedHandler:^(id<MTLDrawable> x) {
              std::lock_guard<std::mutex> hold(recLock);
              if (i < shownAt.size()) shownAt[i] = x.presentedTime;
            }];
        }
        std::lock_guard<std::mutex> hold(recLock);
        if (keep) [taken addObject:d];
        return d;
    }
    return ((id (*)(id, SEL))nextWas)(self, s);
}
static void leaveGeneration() {
    generation = false;
    @autoreleasepool {
        [layer nextDrawable];
    }
} // the box is unchecked: the next frame sees it

// ---- the made-up renderer
static id<MTL4CommandBuffer> begin() {
    static id<MTL4CommandAllocator> al[32];
    static id<MTL4CommandBuffer> cb[32];
    static int s;
    s = (s + 1) % 32;
    if (!al[s]) al[s] = [dev newCommandAllocator], cb[s] = [dev newCommandBuffer];
    [al[s] reset];
    [cb[s] beginCommandBufferWithAllocator:al[s]];
    return cb[s];
}
static void fill(id<MTL4CommandBuffer> cb, id<MTLTexture> t, double g) {
    auto *p = [MTL4RenderPassDescriptor new];
    p.colorAttachments[0].texture = t;
    p.colorAttachments[0].loadAction = MTLLoadActionClear;
    p.colorAttachments[0].storeAction = MTLStoreActionStore;
    p.colorAttachments[0].clearColor = {0, g, 0, 1};
    [[cb renderCommandEncoderWithDescriptor:p] endEncoding];
}
static void known(id<MTLTexture> t) {
    static std::set<void *> seen;
    if (t && seen.insert((__bridge void *)t).second) {
        [rset addAllocation:t];
        [rset commit];
    }
} // as addKnown() does for the frame's queue
struct Image {
    int green;
    double other;
}; // the colour at the bottom left; the share of pixels of another colour
static bool halfFloat;
static Image read(id<MTLTexture> t) {
    const NSUInteger w = t.width, h = t.height, bytes = halfFloat ? 8 : 4;
    id<MTLBuffer> b = [dev newBufferWithLength:w * h * bytes options:0];
    auto cb = [m3 commandBuffer];
    auto e = [cb blitCommandEncoder];
    [e copyFromTexture:t
                     sourceSlice:0
                     sourceLevel:0
                    sourceOrigin:{0, 0, 0}
                      sourceSize:{w, h, 1}
                        toBuffer:b
               destinationOffset:0
          destinationBytesPerRow:w * bytes
        destinationBytesPerImage:w * h * bytes];
    [e endEncoding];
    [cb commit];
    [cb waitUntilCompleted];
    const char *p = (const char *)b.contents, *corner = p + w * (h - 1) * bytes;
    size_t n = 0;
    for (size_t i = 0; i < w * h; i++) n += memcmp(p + i * bytes, corner, bytes) != 0;
    if (halfFloat) return {int(lround(float(((const __fp16 *)corner)[1]) * 255)), 100.0 * n / (w * h)};
    return {int(uint8_t(corner[1])), 100.0 * n / (w * h)};
}
static int byte(double g) { return int(lround(g * 255)); }
static bool near(int a, double g) { return abs(a - byte(g)) <= 1; }

struct Opt {
    double real = .2, generated = .4;
    bool withGenerated = true, discard = false; /* the generated image is drawn but not shown, as dropGenerated() */
    int late = 0;                               /* ms: the frame's GPU work waits that long */
    bool ordered = true;
    double interval = .04, minimum = -1;
    bool drop = false; /* BG3 lets go of the stand-in at once */
    CGSize resize = {0, 0};
};
struct Shot {
    dispatch_semaphore_t shown = dispatch_semaphore_create(0);
    void *arg = nullptr;
    bool argReal = false; /* what BG3's handler got */
    id<CAMetalDrawable> standIn;
    double submitted = 0;
};
// One frame, handed over as Encoding.h does: the stand-in from the layer, a target for the generated image, the work committed on the
// renderer's queue, presentOrdered(), then the stand-in's submit
static std::shared_ptr<Shot> frame(const Opt &o) {
    auto shot = std::make_shared<Shot>();
    @autoreleasepool {
        id<CAMetalDrawable> d = [layer nextDrawable];
        if (!d) return nullptr;
        PresentStandIn *presenter = (id)d;
        if (o.resize.width) layer.drawableSize = o.resize;
        id<MTLTexture> g = o.withGenerated ? [presenter generatedTargetLike:d.texture] : nil;
        known(d.texture);
        known(g);
        std::weak_ptr<Shot> mine = shot; /* no cycle through the stand-in's handlers */
        [d addPresentedHandler:^(id<MTLDrawable> x) {
          auto shot = mine.lock();
          if (!shot) return;
          shot->arg = (__bridge void *)x;
          shot->argReal = ![x isKindOfClass:PresentStandIn.class] && [x conformsToProtocol:@protocol(CAMetalDrawable)];
          dispatch_semaphore_signal(shot->shown);
        }];
        id<MTL4CommandBuffer> cb = begin();
        fill(cb, d.texture, o.real);
        if (g) fill(cb, g, o.generated);
        [cb endCommandBuffer];
        {
            std::lock_guard<std::mutex> hold(sharedLock);
            if (o.late) {
                uint64_t v = ++gateValue;
                [rq waitForEvent:gate value:v];
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, o.late * NSEC_PER_MSEC),
                               dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ gate.signaledValue = v; });
            }
            if (g && o.discard) {
                [presenter dropGenerated:g];
                g = nil;
            }
            [rq commit:&cb count:1];
            if (o.ordered) ordered(d);
        }
        shot->submitted = now();
        [presenter submitGenerated:g afterBuffer:nil interval:g ? o.interval : 0 minimum:o.minimum];
        if (!o.drop) shot->standIn = d;
    }
    return shot;
}
static bool wait(const std::shared_ptr<Shot> &s, int ms = 2000) {
    return s && !dispatch_semaphore_wait(s->shown, dispatch_time(DISPATCH_TIME_NOW, ms * NSEC_PER_MSEC));
}
struct Seen {
    std::vector<Image> images;
    std::vector<Present> presents;
    std::vector<id> drawables;
};
static Seen collect(bool readBack = true) {
    nap(30);
    Seen r;
    @autoreleasepool {
        NSArray *ds;
        {
            std::lock_guard<std::mutex> hold(recLock);
            ds = [taken copy];
            [taken removeAllObjects];
            r.presents = presents;
            presents.clear();
        }
        for (id<CAMetalDrawable> d in ds) {
            r.drawables.push_back(d);
            if (readBack) r.images.push_back(read(d.texture));
        }
    }
    return r;
}
static void wake() {
    for (int i = 0; i < 3; i++) {
        auto s = frame({});
        wait(s, 300);
        collect(false);
        if (s) s->standIn = nil;
    }
} // after a second without a present (a slow step on a busy machine) the screen shows an image only with the one after it
static Image ordinary(double g) {
    @autoreleasepool {
        id<CAMetalDrawable> d = [layer nextDrawable];
        if (!d) return {-1, 0};
        id<MTL4CommandBuffer> cb = begin();
        fill(cb, d.texture, g);
        [cb endCommandBuffer];
        {
            std::lock_guard<std::mutex> hold(sharedLock);
            [rq waitForDrawable:d];
            [rq commit:&cb count:1];
            [rq signalDrawable:d];
        }
        [d present];
        nap(30);
        return read(d.texture);
    }
} // as closeWindow() and BG3 do without Frame Generation
static Image metal3(double g) {
    @autoreleasepool {
        id<CAMetalDrawable> d = [layer nextDrawable];
        if (!d) return {-1, 0};
        auto cb = [m3 commandBuffer];
        auto *p = [MTLRenderPassDescriptor new];
        p.colorAttachments[0].texture = d.texture;
        p.colorAttachments[0].loadAction = MTLLoadActionClear;
        p.colorAttachments[0].storeAction = MTLStoreActionStore;
        p.colorAttachments[0].clearColor = {0, g, 0, 1};
        [[cb renderCommandEncoderWithDescriptor:p] endEncoding];
        [cb presentDrawable:d afterMinimumDuration:0.006];
        [cb commit];
        nap(30);
        return read(d.texture);
    }
} // as BG3 does by itself
static bool about(double a, double b) { return fabs(a - b) < 1e-6; }

static void tests() {
    const size_t W = 960, H = 600;
    using present::p;
    __block double refresh = 0, step = 0;
    dispatch_sync(dispatch_get_main_queue(), ^{
      NSScreen *sc = NSApp.windows.firstObject.screen ?: NSScreen.mainScreen;
      refresh = 1.0 / sc.maximumFramesPerSecond;
      step = fmax(sc.displayUpdateGranularity, 0);
    });
    printf("screen: refresh %.3f ms, update step %.3f ms; HUD %s\n", refresh * 1e3, step * 1e3,
           getenv("MTL_HUD_ENABLED") ? "on" : "OFF (set MTL_HUD_ENABLED=1)");
    PresentHost host{rq, wanted, [](const std::string &what) {
                         said = what;
                         printf("fatal: %s\n", what.c_str());
                     }};
    presentStart(host);

    printf("-- the layer's two methods are ours\n");
    @autoreleasepool {
        id<CAMetalDrawable> d = [layer nextDrawable];
        expect(d && !presentStandIn(d) && !p.running && layer.maximumDrawableCount == 3,
               "Frame Generation is off: BG3 gets the layer's own drawable, and no thread runs");
        d = nil;
        buffering(2);
        expect(layer.maximumDrawableCount == 2, "BG3 sets the layer's number of drawables itself");
        generation = true;
        d = [layer nextDrawable];
        expect(presentStandIn(d) && layer.maximumDrawableCount == 3,
               "on, with BG3 at two: a stand-in, and the layer has the three that two images a frame need");
        d = nil;
        buffering(3);
        buffering(2);
        expect(layer.maximumDrawableCount == 3, "what BG3 sets meanwhile is kept, not done");
        leaveGeneration();
        expect(layer.maximumDrawableCount == 2 && !p.on, "off again: the layer has BG3's last number");
        buffering(3);
        for (int i = 0; i < 100 && p.running; i++) nap(5);
        expect(!p.running && said.empty(), "and the thread has ended");
    }
    generation = true;
    @autoreleasepool {
        uint64_t unshown = p.unshown;
        id<CAMetalDrawable> d = [layer nextDrawable];
        id<MTLTexture> t = d.texture;
        expect([d isKindOfClass:PresentStandIn.class] && t.width == W && t.height == H && t.pixelFormat == layer.pixelFormat &&
                   d.layer == layer,
               "BG3 gets a stand-in of ours, like the layer's drawables");
        d = nil;
        double t0 = now();
        d = [layer nextDrawable];
        expect(d.texture == t && now() - t0 < .05 && p.unshown == unshown + 1,
               "one that BG3 lets go without presenting is free again at once, texture and slot");
        d = nil;
    }
    @autoreleasepool {
        using present::split;
        const double r = 1 / 120.0, s = 1 / 240.0;
        auto a = split(.025, .025, r, s), b = split(.025, -1, r, s), c = split(1 / 200.0, -1, r, s),
             d = split(1 / 200.0, -1, 1 / 60.0, 0), e = split(.050, -1, 1 / 60.0, 0), f = split(.052, -1, 1 / 60.0, 0),
             g = split(.052, -1, 1 / 60.0, 1.0);
        expect(a.steps == 6 && about(a.generated, 2.5 * s) && about(a.real, 2.5 * s) && b.steps == 5 &&
                   about(b.generated, 1.5 * s) && about(b.real, 2.5 * s),
               "vsync on: Snap's 40 fps on ProMotion is six steps, three each, by BG3's own minimum (five without it)");
        expect(c.steps == 4 && d.steps == 2 && about(d.generated, .5 / 60) && about(d.real, .5 / 60) && e.steps == 2 &&
                   f.steps == 3 && about(f.generated, .5 / 60) && about(f.real, 1.5 / 60) && g.steps == 3,
               "a frame is at least two refreshes; BG3's interval is rounded down, the generated image gets the smaller half");
    }

    printf("-- order: the copies wait for the frame's queue\n");
    @autoreleasepool {
        for (int i = 0; i < 3; i++) {
            auto s = frame({});
            wait(s);
            collect(false);
        } // the thread reads the screen's refresh after its first frame
        auto s = frame({.real = .2, .generated = .4});
        bool shown = wait(s);
        auto r = collect();
        expect(shown && r.images.size() == 2 && near(r.images[0].green, .4) && near(r.images[1].green, .2),
               "a frame's generated image is copied to the first drawable, its real image to the second");
        expect(s->arg == (__bridge void *)s->standIn && s->standIn.presentedTime > 0 && s->standIn.drawableID > 0,
               "BG3's handler gets its stand-in, with the time the real image was shown");
        s->standIn = nil;
        s = frame({.real = .6, .generated = .8, .late = 150});
        shown = wait(s);
        double took = now() - s->submitted;
        r = collect();
        expect(shown && took > .14 && r.images.size() == 2 && near(r.images[0].green, .8) && near(r.images[1].green, .6),
               "work that is 150 ms late on the renderer's queue: both copies wait for it");
        s->standIn = nil;
        s = frame({.real = 1, .generated = .9, .late = 150, .ordered = false});
        shown = wait(s);
        took = now() - s->submitted;
        r = collect();
        expect(shown && took < .1 && r.images.size() == 2 && !near(r.images[0].green, .9) && !near(r.images[1].green, 1),
               "(control) without the signal from our queue the same frame is shown too early, with old images");
        s->standIn = nil;
        nap(200);
        s = frame({.real = .5, .generated = .3, .late = 80, .drop = true});
        shown = wait(s);
        r = collect();
        expect(shown && s->arg && s->argReal && r.images.size() == 2 && near(r.images[1].green, .5),
               "a stand-in that BG3 let go after presenting is still shown; its handler gets the real drawable");
        // a frame that BG3 drew itself on Metal 3: handed over with BG3's buffer
        id<CAMetalDrawable> d = [layer nextDrawable];
        auto cb = [m3 commandBuffer];
        auto *pass = [MTLRenderPassDescriptor new];
        pass.colorAttachments[0].texture = d.texture;
        pass.colorAttachments[0].loadAction = MTLLoadActionClear;
        pass.colorAttachments[0].storeAction = MTLStoreActionStore;
        pass.colorAttachments[0].clearColor = {0, .55, 0, 1};
        [[cb renderCommandEncoderWithDescriptor:pass] endEncoding];
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        [d addPresentedHandler:^(id<MTLDrawable>) { dispatch_semaphore_signal(done); }];
        [(PresentStandIn *)d submitGenerated:nil afterBuffer:cb interval:0 minimum:-1];
        d = nil;
        nap(100);
        [cb commit];
        shown = !dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC));
        r = collect();
        expect(shown && r.images.size() == 1 && near(r.images[0].green, .55),
               "a frame that BG3 drew on Metal 3, committed 100 ms after it was handed over: the copy waits for that buffer");
    }

    printf("-- vsync on: minimum durations\n");
    @autoreleasepool {
        auto s = frame({.real = .3, .generated = .7});
        bool shown = wait(s);
        auto r = collect();
        auto x = present::split(.04, -1, refresh, step);
        s->standIn = nil;
        expect(shown && r.presents.size() == 2 && r.presents[0].thread &&
                   r.presents[0].drawable == (__bridge void *)r.drawables[0] && about(r.presents[0].least, x.generated) &&
                   r.presents[1].drawable == (__bridge void *)r.drawables[1] && about(r.presents[1].least, x.real) &&
                   near(r.images[0].green, .7),
               "a pair at 25 fps: the generated image first, the frame's whole screen steps split between the two");
        printf("       (%d steps: %.2f and %.2f ms)\n", x.steps, x.generated * 1e3, x.real * 1e3);
        s = frame({.real = .3, .generated = .7, .minimum = .075});
        shown = wait(s);
        r = collect();
        x = present::split(.04, .075, refresh, step);
        s->standIn = nil;
        expect(shown && r.presents.size() == 2 && about(r.presents[0].least, x.generated) && about(r.presents[1].least, x.real) &&
                   x.steps == (int)ceil(.075 / (step > 0 && step < refresh ? step : refresh) - 1e-3),
               "BG3's own minimum of 75 ms sets the steps when it is longer than the frame");
        s = frame({.real = .45, .withGenerated = false});
        shown = wait(s);
        r = collect();
        s->standIn = nil;
        expect(shown && r.presents.size() == 1 && r.presents[0].least == -1 && r.images.size() == 1 &&
                   near(r.images[0].green, .45) && p.singles >= 1,
               "a frame without a generated image (menus) is presented at once, plainly");
    }

    printf("-- dropped drawables\n");
    @autoreleasepool {
        uint64_t skipped = p.skipped, dropped = p.dropped;
        starve = 1;
        auto s = frame({.real = .35, .generated = .75});
        bool shown = wait(s);
        auto r = collect();
        s->standIn = nil;
        expect(shown && p.skipped == skipped + 1 && r.images.size() == 1 && near(r.images[0].green, .35) &&
                   r.presents.size() == 1 && r.presents[0].least == -1,
               "no drawable for the generated image: the frame goes without it");
        buffering(2);
        starve = 2;
        s = frame({.real = .35, .generated = .75});
        shown = wait(s, 300);
        double t0 = now();
        id<CAMetalDrawable> d = [layer nextDrawable];
        double took = now() - t0;
        r = collect();
        s->standIn = nil;
        expect(!shown && p.dropped == dropped + 1 && d && took < .05 && r.presents.empty() && said.empty(),
               "no drawable at all: the frame is dropped, its slot is free, nothing fails");
        d = nil;
        buffering(3);
        s = frame({});
        wait(s);
        collect(false);
        s->standIn = nil;
    }

    printf("-- buffering\n");
    @autoreleasepool {
        buffering(2);
        auto s = frame({.late = 150});
        double t0 = now();
        id<CAMetalDrawable> d = [layer nextDrawable];
        double took = now() - t0;
        expect(d && took > .1 && took < .4,
               "double-buffered: one stand-in in flight, BG3 waits for the real copy of the frame before");
        d = nil;
        wait(s);
        collect(false);
        s->standIn = nil;
        buffering(3);
        s = frame({.late = 150});
        t0 = now();
        d = [layer nextDrawable];
        took = now() - t0;
        t0 = now();
        id<CAMetalDrawable> d2 = [layer nextDrawable];
        double took2 = now() - t0;
        expect(d && d2 && took < .05 && took2 > .08 && took2 < .4, "otherwise two");
        d = d2 = nil;
        wait(s);
        collect(false);
        s->standIn = nil;
        buffering(2);
        uint64_t starved = p.starved;
        s = frame({.late = 1150});
        t0 = now();
        d = [layer nextDrawable];
        took = now() - t0;
        expect(!d && took > .95 && took < 1.1 && p.starved == starved + 1,
               "after one second without a free slot BG3 gets no drawable");
        for (int i = 0; i < 300 && p.gate.inFlight; i++) nap(5);
        auto r = collect(false);
        s->standIn = nil;
        buffering(3);
        expect(!p.gate.inFlight && r.presents.size() == 2, "and the late frame is presented all the same");
        for (int i = 0; i < 3; i++) {
            s = frame({});
            wait(s, 500);
            collect(false);
            s->standIn = nil;
        }
    } // after a second without a present the screen shows the next image only with the one after it (any window, Metal 3 too)

    printf("-- vsync off: the real image half an interval after the generated one\n");
    @autoreleasepool {
        layer.displaySyncEnabled = NO;
        auto s = frame({.real = .25, .generated = .65});
        bool shown = wait(s);
        auto r = collect();
        s->standIn = nil;
        double gap = r.presents.size() == 2 ? r.presents[1].at - r.presents[0].done : -1;
        expect(shown && r.presents.size() == 2 && r.presents[0].least == -1 && r.presents[1].least == -1 &&
                   r.presents[0].drawable == (__bridge void *)r.drawables[0] && gap > .017 && gap < .13 &&
                   near(r.images[0].green, .65) && near(r.images[1].green, .25),
               "plain presents: the real image 20 ms after the generated one at 25 fps");
        printf("       (%.1f ms; the thread's timer is exact only in an app that is in front)\n", gap * 1e3);
        keep = false;
        auto a = frame({.late = 40}), b = frame({});
        shown = wait(a) && wait(b);
        r = collect(false);
        a->standIn = b->standIn = nil;
        keep = true;
        double g1 = r.presents.size() == 4 ? r.presents[1].at - r.presents[0].done : -1,
               g2 = r.presents.size() == 4 ? r.presents[3].at - r.presents[2].done : -1;
        expect(shown && r.presents.size() == 4 && g1 >= 0 && g1 < .008 && g2 > .017 && g2 < .13,
               "with BG3's next frame already queued the wait is skipped; the last one waits again");
        printf("       (%.1f and %.1f ms)\n", g1 * 1e3, g2 * 1e3);
        layer.displaySyncEnabled = YES;
    }

    printf("-- pools, a resize, a layer that only takes draws\n");
    @autoreleasepool {
        expect(p.standIns && p.standIns->set.allocationCount <= 2 && p.generated && p.generated->set.allocationCount <= 3 && p.copied > 30 && p.drawn == 0,
               "all of that came from two stand-in textures and at most three for generated images, by copies");
        printf("       (%lu and %lu textures, %llu copies)\n", p.standIns->set.allocationCount, p.generated->set.allocationCount, p.copied.load());
        std::weak_ptr<present::Pool> before = p.standIns;
        auto s = frame({.real = .15, .generated = .85, .late = 60, .resize = {800, 500}});
        bool shown = wait(s);
        auto r = collect();
        s->standIn = nil;
        expect(shown && p.drawn == 2 && r.images.size() == 2 && [r.drawables[0] texture].width == 800 &&
                   near(r.images[0].green, .85) && near(r.images[1].green, .15),
               "the window is resized while a frame is in flight: its images are drawn into drawables of the new size");
        s = frame({.real = .15, .generated = .85});
        id<MTLTexture> t = s->standIn.texture;
        shown = wait(s);
        r = collect();
        s->standIn = nil;
        expect(shown && t.width == 800 && t.height == 500 && p.standIns->w == 800 && before.expired() && p.drawn == 2 &&
                   near(r.images[1].green, .15),
               "the next stand-in has the new size, from a new pool; the old pool is gone once its last texture is back");
        {
            auto idle = [&] {
                std::lock_guard<std::mutex> hold(p.generated->m);
                return p.generated->idle.size();
            };
            size_t before = idle();
            auto s = frame({.discard = true, .late = 150});
            size_t during = idle();
            nap(60);
            size_t still = idle();
            bool shown = wait(s);
            for (int i = 0; i < 40 && idle() == still; i++) nap(5);
            auto r = collect(false);
            s->standIn = nil;
            expect(shown && before >= 1 && during == before - 1 && still == during && idle() == before &&
                       r.presents.size() == 1 && p.lent.empty(),
                   "a generated image that is drawn but not shown is back in its pool only when the GPU is past its frame");
        }
        layer.framebufferOnly = YES;
        uint64_t drawn = p.drawn;
        s = frame({});
        shown = wait(s);
        collect(false);
        s->standIn = nil;
        layer.framebufferOnly = NO;
        expect(shown && p.drawn == drawn + 2 && said.empty(), "a framebufferOnly drawable takes no copy: the images are drawn");
        s = frame({});
        wait(s);
        collect(false);
        s->standIn = nil;
    }

    printf("-- leaving and entering Frame Generation; the Metal HUD\n");
    @autoreleasepool {
        auto idle = [] {
            for (int i = 0; i < 100 && p.running; i++) nap(5);
            return !p.running;
        };
        leaveGeneration();
        expect(idle() && !p.standIns && !p.generated, "the box is unchecked: the thread ends by itself and the pools are freed");
        int with = 0, n = 0;
        for (int i = 0; i < 12; i++) {
            Image x = ordinary(.5);
            if (i >= 6) n++, with += x.other > .5 && near(x.green, .5);
        }
        expect(with == n, "ordinary Metal 4 presents from the renderer's queue have the HUD");
        printf("       (%d of %d)\n", with, n);
        auto pairs = [&](int count, int skip) {
            int with = 0, n = 0;
            for (int i = 0; i < count; i++) {
                auto s = frame({.real = .5, .generated = .6});
                wait(s);
                auto r = collect();
                s->standIn = nil;
                if (i >= skip)
                    for (auto &x : r.images) n++, with += x.other > .5;
            }
            printf("       (%d of %d)\n", with, n);
            return n == 2 * (count - skip) && with == n;
        };
        generation = true;
        expect(pairs(8, 2) && p.running,
               "Frame Generation again, a new thread: the HUD is in every generated and every real image");
        leaveGeneration();
        idle();
        with = n = 0;
        for (int i = 0; i < 6; i++) {
            Image x = ordinary(.5);
            n++, with += x.other > .5;
        }
        expect(with == n, "back to ordinary presents: still there");
        with = n = 0;
        for (int i = 0; i < 6; i++) {
            Image x = metal3(.5);
            if (i >= 2) n++, with += x.other > .5;
        }
        expect(with == 0, "(control) images presented with Metal 3 have no HUD now");
        printf("       (%d of %d)\n", with, n);
        for (int i = 0; i < 3; i++) ordinary(.5);
        generation = true;
        expect(pairs(6, 2), "and in both images of every pair once more");
    }

    printf("-- the switch to Metal 3 while Frame Generation is on\n");
    @autoreleasepool {
        leaveGeneration();
        for (int i = 0; i < 100 && p.running; i++) nap(5);
        buffering(2);
        generation = true;
        present::p.gate.inFlight = 0; /* the made-up error above kept its slot */
        for (int i = 0; i < 2; i++) {
            auto s = frame({});
            wait(s);
            collect(false);
            s->standIn = nil;
        }
        buffering(3);
        wake();
        auto a = frame({.real = .3, .generated = .7, .late = 120});
        id<CAMetalDrawable> held = [layer nextDrawable];
        const bool ours = presentStandIn(held);
        presentRest(); // a pair is on its way, BG3 holds another stand-in, the box stays checked
        id<CAMetalDrawable> d = [layer nextDrawable];
        expect(ours && d && !presentStandIn(d) && layer.maximumDrawableCount == 3,
               "BG3 gets the layer's own drawables from the next frame on, and its own number of them");
        d = nil;
        const bool shown = wait(a);
        auto r = collect();
        a->standIn = nil;
        expect(shown && r.presents.size() == 2, "the pair that was on its way is still shown");
        if (r.images.size() >= 2)
            expect(near(r.images[r.images.size() - 2].green, .7) && near(r.images[r.images.size() - 1].green, .3),
                   "with the right images, in order");
        auto cb = [m3 commandBuffer];
        auto *pass = [MTLRenderPassDescriptor new];
        pass.colorAttachments[0].texture = held.texture;
        pass.colorAttachments[0].loadAction = MTLLoadActionClear;
        pass.colorAttachments[0].storeAction = MTLStoreActionStore;
        pass.colorAttachments[0].clearColor = {0, .45, 0, 1};
        [[cb renderCommandEncoderWithDescriptor:pass] endEncoding];
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        [held addPresentedHandler:^(id<MTLDrawable>) { dispatch_semaphore_signal(done); }];
        [cb addCompletedHandler:^(id<MTLCommandBuffer>) { [held present]; }];
        [cb commit];
        const bool last = !dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC));
        r = collect();
        expect(last && r.images.size() == 1 && near(r.images[0].green, .45),
               "the stand-in that BG3 still held, drawn on Metal 3, is shown when its buffer is done");
        held = nil;
        for (int i = 0; i < 100 && p.running; i++) nap(5);
        expect(!p.running && !p.standIns && said.empty(), "then the thread has ended and the pools are gone");
        Image x = metal3(.5);
        expect(near(x.green, .5) && layer.maximumDrawableCount == 3, "BG3's Metal 3 frames reach the layer as before us");
    }
    printf(failures ? "%d FAILED\n" : "all passed\n", failures);
    fflush(stdout);
}

int main(int argc, char **argv) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        static id awake;
        (void)awake;
        awake = [NSProcessInfo.processInfo beginActivityWithOptions:NSActivityUserInitiated | NSActivityLatencyCritical
                                                             reason:@"timing"]; /* no App Nap: timers stay exact */
        halfFloat = argc > 1 && !strcmp(argv[1], "rgba16float"); // Improved Display's drawables
        dev = MTLCreateSystemDefaultDevice();
        rq = [dev newMTL4CommandQueue];
        m3 = [dev newCommandQueue];
        gate = [dev newSharedEvent];
        rset = [dev newResidencySetWithDescriptor:[MTLResidencySetDescriptor new] error:nil];
        [rq addResidencySet:rset];
        taken = [NSMutableArray new];
        NSWindow *w = [[NSWindow alloc] initWithContentRect:{
            {40, 40},
            {480, 300}
        }
                                                  styleMask:NSWindowStyleMaskBorderless
                                                    backing:NSBackingStoreBuffered
                                                      defer:NO];
        NSView *v = w.contentView;
        layer = [CAMetalLayer layer];
        layer.device = dev;
        layer.framebufferOnly = NO;
        layer.displaySyncEnabled = YES;
        layer.maximumDrawableCount = 3;
        layer.drawableSize = {960, 600};
        layer.frame = v.bounds;
        if (halfFloat) {
            layer.pixelFormat = MTLPixelFormatRGBA16Float;
            layer.wantsExtendedDynamicRangeContent = YES;
            CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceExtendedLinearITUR_2020);
            layer.colorspace = space;
            CGColorSpaceRelease(space);
        }
        v.layer = layer;
        v.wantsLayer = YES;
        [w orderFrontRegardless];
        [rq addResidencySet:layer.residencySet];
        nextWas = method_setImplementation(class_getInstanceMethod(CAMetalLayer.class, @selector(nextDrawable)), (IMP)layerNext);
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
          tests();
          exit(failures ? 1 : 0);
        });
        [NSApp run];
    }
}

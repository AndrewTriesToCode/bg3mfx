// Queue.h : BG3's own Metal 3 command queue (GPUDevice + 0x850, copies in the context + 0x10 and in both renderers
// + 0x20) is a stand-in, so every command buffer BG3 makes (uploads, clears, its frame buffer, what it replays itself) is encoded
// with Metal 4 and committed to our queue. The stand-in, its command buffers and its encoders answer exactly the selectors BG3
// sends (every objc_msgSend stub call in the binary was listed), plus the few the host and the frame generation presenter send to
// BG3's frame buffer. None of BG3's code is patched. Order: one Metal 4 queue runs in commit order, and a stand-in is committed
// where BG3 commits it. Every pass of a stand-in starts with a barrier after all earlier work and ends with one before all later
// work, so it runs as on a serial Metal 3 queue whatever the passes around it wait for. Inside a blit encoder two copies that
// touch the same texture level or buffer keep BG3's order, as Metal 3's hazard tracking kept it; a serial compute encoder's
// dispatches too. Lifetime: a Metal 4 command buffer retains nothing, and BG3 frees staging buffers in completion handlers and
// keeps bare pointers to command buffers and encoders. So what a command names is held and resident until the GPU has run it,
// handlers run after that, and a stand-in lives by itself. No CPU wait is added: only BG3's own waitUntilCompleted waits.
#pragma once
#import <Metal/Metal.h>
#include "features/metal4-renderer/Count.h"
#include "features/metal4-renderer/Wait.h"
#include <algorithm>
#include <atomic>
#include <bitset>
#include <chrono>
#include <condition_variable>
#include <cstdio>
#include <memory>
#include <mutex>
#include <objc/runtime.h>
#include <string>
#include <unordered_map>
#include <unordered_set>
#include <vector>

// What the host gives
struct QueueHost {
    id<MTL4CommandQueue> queue;
    void (*fatal)(const std::string &); /* reports */
    void (*waitForMetal3)();            /* our queue waits for every Metal 3 commit so far */
    std::mutex *order;                  // held around every commit to the queue, the host's own too
    void (*committing)(id buffer); // BG3 commits this stand-in: the host's end of frame, when it is the frame buffer. May add
                                   // handlers and signals
    bool (*present)(id buffer, id<MTLDrawable> drawable,
                    double least); // BG3 presents with it (least < 0: no time asked for). True: the host has seen to it
    bool (*used)(const void *allocation, bool ordered) =
        nullptr; // whether the host's own work names it, or may. From any thread; ordered: the order lock is held, and all that
                 // was committed counts. Without it every upload waits
    void (*committed)(id buffer) = nullptr; // the stand-in is on the queue, and no lock is held
};
// Sent by the host to a stand-in
@protocol BqCalls
@optional
- (void)bqSplit; // a command buffer: what BG3 has encoded so far is committed now, the rest when BG3 commits. For the frame
                 // buffer, ahead of our frame
@end
[[maybe_unused]] static void queueStart(const QueueHost &host);   // once, when our queue is there
[[maybe_unused]] static bool queueTake(void ***slots, int count); // every place that holds BG3's queue: all get the stand-in
[[maybe_unused]] static bool
queueFind(intptr_t slide, void *renderer,
          bool untouched); // BG3's places, from its main renderer, after a check of its code. On the render thread, when BG3 has
                           // encoded nothing into its frame buffer ('untouched'): that buffer is replaced as well, so no frame is
                           // half on Metal 3. False, and nothing said: not now
[[maybe_unused]] static bool queueIs(id object, const char *kind = "BqBuffer") {
    return object && !strcmp(object_getClassName(object), kind);
}                                          // a stand-in
[[maybe_unused]] static id queueStandIn(); // the queue BG3 has now, nil before it is taken
[[maybe_unused]] static bool
queueGive(void *renderer, id<MTLSharedEvent> event,
          uint64_t value); // the way back: BG3's places get its Metal 3 queue again, whose work waits for 'value', which our
                           // queue signals behind all it was given. Same thread and conditions as queueFind(). False: not now
[[maybe_unused]] static bool
queueCool(); // after that: lets go of all that the stand-in kept alive. False: the GPU is not done with it yet

@interface BqObject : NSObject <BqCalls>
@end
@interface BqQueue : BqObject
@end
@class BqBuffer;
namespace bq {
static const void *(*versionFor)(const void *pipeline,
                                 MTLPixelFormat target) = nullptr; // a feature's version of a pipeline (Renderer.h)
constexpr NSUInteger Buffers = 31, Textures = 128, Samplers = 16;
constexpr size_t Chunk = 256 << 10;
constexpr uint64_t Grace = 64;
constexpr uint32_t Whole = ~0u;
constexpr MTLStages Every = MTLStageVertex | MTLStageFragment | MTLStageDispatch | MTLStageBlit;
constexpr MTL4VisibilityOptions Dev = MTL4VisibilityOptionDevice;
enum Kind { Blit, Compute, Render };
enum { V, F, C };
struct Slot {
    id<MTL4CommandBuffer> cb;
    id<MTL4CommandAllocator> alloc;
    id<MTL4ArgumentTable> table[3];
}; // vertex, fragment, compute: made when first needed
// One Metal 4 command buffer of a stand-in: all of it, or the part up to a split
struct Flight {
    Slot slot;
    uint64_t number = 0;
    bool any = false;
    std::vector<id<MTLBuffer>> chunks;
    size_t used = Chunk;
    std::unordered_set<void *> uses;
    std::vector<void *> fresh; /* what its copies took for unused, and so did not wait */
};
struct Held {
    id object;
    bool inSet = false;
    int pins = 0, users = 0;
    uint64_t last = 0;
}; // pins: flights not yet committed that name it. last: the latest commit that does
struct Touch {
    void *what;
    uint32_t level, slice;
    bool write;
};
struct State {
    QueueHost host{};
    std::mutex lock;
    std::condition_variable ended; /* a command buffer's handlers have run */
    id<MTLDevice> device;
    id<MTLResidencySet> set;
    id<MTLSharedEvent> done;
    BqQueue *queue;
    id real;
    bool setChanged = false;
    std::atomic<bool> given{false};
    id<MTLCommandBuffer> last3; /* BG3 keeps the bare pointer */
    uint64_t committed = 0,
             finished =
                 0; // our commits are numbered, and 'done' is signalled with the number; all up to 'finished' have left the GPU
    std::vector<Slot> spare;
    std::vector<id<MTLBuffer>> chunks;
    std::vector<id> adds;
    std::vector<void *> check; // the set is read by every commit to the queue, so it changes only under the host's order lock
    std::vector<std::shared_ptr<Flight>> flying;
    std::vector<BqBuffer *> all;
    std::unordered_map<void *, Held> held;
    std::atomic<bool> taken{false};
    Count buffers, splits, empty, copies, passes, draws, dispatches, waits, released, ordered, loose, caught;
    id<MTLSharedEvent> gate;
    uint64_t gates = 0;
    uint32_t limitMs = 5000; // how long BG3's own wait for the GPU may take
};
static State g;
static void fail(const std::string &what) {
    if (g.host.fatal) g.host.fatal("BG3's queue: " + what);
}
// What a command names stays alive and resident until the GPU is done with it: BG3 frees buffers and textures right after the
// commit. What several command buffers name (targets, the constants ring) stays for Grace more commits, so that the residency set
// is not changed in every frame.
static void hold(Flight *f, id x, bool allocation) {
    if (!x) return;
    void *key = (__bridge void *)x;
    if (!f->uses.insert(key).second) return;
    std::lock_guard<std::mutex> hold(g.lock);
    Held &h = g.held[key];
    if (!h.object) {
        h.object = x;
        h.inSet = allocation;
        if (allocation) g.adds.push_back(x);
    }
    h.pins++;
    h.users++;
} // in the set before the commit that names it: settle()
static id<MTLTexture> rootOf(id<MTLTexture> t) {
    while (t.parentTexture) t = t.parentTexture;
    return t;
}
static void use(Flight *f, id<MTLBuffer> x) {
    if (!x) return;
    hold(f, x, true);
    if (id<MTLHeap> h = x.heap) hold(f, h, true);
}
static void use(Flight *f, id<MTLTexture> t) {
    if (!t) return;
    id<MTLTexture> root = rootOf(t);
    if (root != t) hold(f, t, false);
    if (id<MTLBuffer> under = root.buffer) {
        use(f, under);
        return;
    }
    hold(f, root, true);
    if (id<MTLHeap> h = root.heap) hold(f, h, true);
}
static bool drop(std::unordered_map<void *, Held>::iterator i) {
    Held &h = i->second;
    if (h.pins || h.last > g.finished || (h.users > 1 && h.last + Grace > g.committed)) return false;
    if (h.inSet) {
        [g.set removeAllocation:h.object];
        g.setChanged = true;
    }
    g.released++;
    return true;
}
static void collect() { // with the lock: what the GPU has finished goes back
    g.finished = std::max<uint64_t>(g.finished, g.done.signaledValue);
    while (!g.flying.empty() && g.flying.front()->number <= g.finished) {
        auto f = g.flying.front();
        g.flying.erase(g.flying.begin());
        [f->slot.alloc reset];
        g.spare.push_back(f->slot);
        f->slot = {};
        for (auto &c : f->chunks) g.chunks.push_back(c);
        f->chunks.clear();
        g.check.insert(g.check.end(), f->uses.begin(), f->uses.end());
        f->uses.clear();
    }
}
static void settle() { // with the order lock and the lock, before a commit: new allocations enter the set, and what the GPU is
                       // done with leaves it and is let go
    for (id x : g.adds) [g.set addAllocation:x];
    g.setChanged |= !g.adds.empty();
    g.adds.clear();
    collect();
    for (void *key : g.check)
        if (auto i = g.held.find(key); i != g.held.end() && drop(i)) g.held.erase(i);
    g.check.clear();
    if (g.committed % 16 == 0)
        for (auto i = g.held.begin(); i != g.held.end();) {
            if (drop(i))
                i = g.held.erase(i);
            else
                ++i;
        }
    if (g.setChanged) {
        [g.set commit];
        g.setChanged = false;
    }
}
static MTLGPUAddress constants(
    Flight *f, const void *p,
    size_t n) { // setBytes has no Metal 4 form: the bytes go to a buffer that stays until the GPU has run the command buffer
    const size_t size = (n + 63) & ~size_t(63);
    if (!n || !p) {
        fail("constants of no bytes.");
        return 0;
    }
    if (size > Chunk) {
        id<MTLBuffer> own = [g.device newBufferWithBytes:p length:n options:MTLResourceStorageModeShared];
        if (!own) {
            fail("no buffer for constants.");
            return 0;
        }
        use(f, own);
        return own.gpuAddress;
    }
    if (f->used + size > Chunk) {
        id<MTLBuffer> c;
        {
            std::lock_guard<std::mutex> hold(g.lock);
            if (!g.chunks.empty()) {
                c = g.chunks.back();
                g.chunks.pop_back();
            }
        }
        if (!c) {
            c = [g.device newBufferWithLength:Chunk options:MTLResourceStorageModeShared];
            if (!c) {
                fail("no buffer for constants.");
                return 0;
            }
            std::lock_guard<std::mutex> hold(g.lock);
            g.adds.push_back(c);
        } // in the set for good
        f->chunks.push_back(c);
        f->used = 0;
    }
    id<MTLBuffer> c = f->chunks.back();
    memcpy((char *)c.contents + f->used, p, n);
    f->used += size;
    return c.gpuAddress + f->used - size;
}
// The same in every supported build.
constexpr struct {
    uintptr_t address;
    size_t words;
    uint64_t hash;
} Code[] = {                                 // FNV-1a of the code that the stand-in relies on
    {0x106446aec, 5, 0xcf8b4a6352cd3f9cull}, // MetalAPI::Init: the new queue goes to the device + 0x850 and to the context + 0x10
    {0x106446ba8, 3, 0x0df3bfb66ef08c23ull}, // ... and from there to the main renderer + 0x20
    {0x1064474ac, 5, 0x6c01e7881807cd8eull}, // ... and to the second renderer (renderer + 0x2d48), for immediate lists
    {0x10645da68, 3, 0x96719cdb5512e344ull}, // MetalRenderer::BeginFrame: [queue commandBufferWithUnretainedReferences] to
                                             // renderer + 0x28, a bare pointer
    {0x10645d8e4, 5, 0x57ffb3a85248b929ull}, // CommitCommandBuffer: commit, and waitUntilCompleted when asked
    {0x10641c858, 3, 0x8e1c1a0b899eb9eaull}, // RenderFrame::EndFrame: a new frame buffer right after the commit
    {0x1060dd5c0, 6, 0x4b77615be9ceb387ull}, // RenderThread::Update: the handler that frees a frame's place, then the commit
    {0x1064556c0, 4, 0x9397c1c96a79c840ull}, // GPUDevice::CreateBufferInternal: [queue commandBuffer], blitCommandEncoder
    {0x10644c89c, 2, 0xb9c80b618de2bdafull}}; // MetalRenderFrame::FlipBuffers presents with the renderer's frame buffer
static uint64_t hashOf(const void *p, size_t n) {
    uint64_t h = 0xcbf29ce484222325ull;
    for (size_t i = 0; i < n; i++) h = (h ^ ((const uint8_t *)p)[i]) * 0x100000001b3ull;
    return h;
}
}

@interface BqEncoder : BqObject {
@public
    __unsafe_unretained BqBuffer *of;
    bq::Flight *f;
    bq::Kind kind;
    id<MTL4ComputeCommandEncoder> k;
    id<MTL4RenderCommandEncoder> r;
    MTLDispatchType type;
    bool dispatched, drew, waited;
    MTLPixelFormat target;
    std::vector<bq::Touch> touched;
    std::unordered_set<void *> fresh;
    __unsafe_unretained id<MTLBuffer> bound[3][bq::Buffers];
    uint32_t dirtyA[3];
    uint16_t dirtyS[3];
    std::bitset<bq::Textures> dirtyT[3];
}
@end
@interface BqBuffer : BqObject {
@public
    std::shared_ptr<bq::Flight> f;
    bool committed, finished, enqueued;
    std::once_flag ran;
    uint64_t number;
    BqEncoder *open;
    NSMutableArray *encoders, *handlers;
    std::vector<std::pair<id<MTLEvent>, uint64_t>> signals;
    id<MTLDrawable> drawable;
    double least;
    NSError *failure;
    CFTimeInterval started, ended;
}
- (void)completed;
- (void)abandon; // its work is not awaited any longer
@end

static id queueStandIn() {
    using namespace bq;
    if (g.given) return nil;
    return g.taken ? (id)g.queue : nil;
}
static void queueStart(const QueueHost &host) {
    using namespace bq;
    g.host = host;
    g.device = host.queue.device;
    NSError *error = nil;
    g.set = [g.device newResidencySetWithDescriptor:[MTLResidencySetDescriptor new] error:&error];
    g.done = [g.device newSharedEvent];
    g.gate = [g.device newSharedEvent];
    g.queue = [BqQueue new];
    if (!g.set || !g.done || !g.gate) {
        fail("setup failed.");
        return;
    }
    [host.queue addResidencySet:g.set];
}
static bool queueTake(void ***slots, int count) {
    using namespace bq;
    if (!g.queue || g.taken) {
        fail(g.taken ? "taken twice." : "not started.");
        return false;
    }
    void *old = count > 0 ? *slots[0] : nullptr;
    for (int i = 0; i < count; i++)
        if (*slots[i] != old) {
            fail("BG3 keeps different queues in its " + std::to_string(count) + " places.");
            return false;
        }
    if (!old || ![(__bridge id)old conformsToProtocol:@protocol(MTLCommandQueue)] || queueIs((__bridge id)old, "BqQueue")) {
        fail("there is no Metal 3 queue where BG3 keeps one.");
        return false;
    }
    g.real = (__bridge id)old; // kept for good: buffers on it may be in flight, and some thread may be about to ask it for one
                               // more. The host signals their commits, and ours wait
    for (int i = 0; i < count; i++) __atomic_store_n(slots[i], (__bridge void *)g.queue, __ATOMIC_RELEASE);
    g.taken = true;
    return true;
}
static bool queueGive(void *renderer, id<MTLSharedEvent> event, uint64_t value) {
    using namespace bq;
    auto *r = (uint8_t *)renderer, *m = *(uint8_t **)(r + 0x2d40), *d = *(uint8_t **)m, *r2 = *(uint8_t **)(r + 0x2d48);
    if (!g.real || g.given) return false;
    for (size_t o : {0x30, 0x38, 0x58, 0x68})
        if (*(void **)(r + o)) return false;
    if (*(void **)(r2 + 0x28) || *(void **)(r2 + 0x58)) return false;
    id b = (__bridge id) * (void **)(r + 0x28);
    if (b && (!queueIs(b) || ((BqBuffer *)b)->f || ((BqBuffer *)b)->committed || ((BqBuffer *)b)->handlers.count ||
              ((BqBuffer *)b)->drawable || !((BqBuffer *)b)->signals.empty()))
        return false; // BG3 has put something into it
    id<MTLCommandQueue> real = g.real;
    std::lock_guard<std::mutex> ordered(
        *g.host.order); // whoever commits a stand-in from here on finds 'given' set, and waits for the GPU itself: see commit
    [g.host.queue signalEvent:event value:value];
    id<MTLCommandBuffer> first = [real commandBuffer];
    [first encodeWaitForEvent:event value:value];
    [first commit]; // ahead of all that anyone commits to the Metal 3 queue once it is back in its places
    g.given = true;
    void **slots[4] = {(void **)(d + 0x850), (void **)(m + 0x10), (void **)(r + 0x20), (void **)(r2 + 0x20)};
    for (auto **s : slots) __atomic_store_n(s, (__bridge void *)real, __ATOMIC_RELEASE);
    if (b) {
        ((BqBuffer *)b)->finished = true;
        g.last3 = [real commandBufferWithUnretainedReferences];
        *(void **)(r + 0x28) = (__bridge void *)g.last3;
    }
    return true;
}
[[maybe_unused]] static int queueAbandon() {
    using namespace bq;
    std::vector<BqBuffer *> late;
    {
        std::lock_guard<std::mutex> hold(g.lock);
        for (BqBuffer *b : g.all)
            if (b->committed && !b->finished) late.push_back(b);
    }
    for (BqBuffer *b : late) [b abandon];
    return int(late.size());
} // after the hand-back, when our queue is given up: BG3 must not wait for what will not be reported
static bool queueCool() {
    using namespace bq;
    if (!g.given) return true;
    std::vector<id> going;
    std::lock_guard<std::mutex> ordered(*g.host.order);
    std::lock_guard<std::mutex> hold(g.lock);
    collect();
    if (g.finished < g.committed) return false;
    for (id x : g.adds) [g.set addAllocation:x];
    g.adds.clear();
    g.check.clear();
    for (auto i = g.held.begin(); i != g.held.end();)
        if (i->second.pins)
            ++i;
        else {
            if (i->second.inSet) [g.set removeAllocation:i->second.object];
            going.push_back(i->second.object);
            g.released++;
            i = g.held.erase(i);
        }
    [g.set commit];
    g.setChanged = false;
    return true;
}
static bool queueFind(intptr_t slide, void *renderer, bool untouched) {
    using namespace bq;
    auto at = [&](uintptr_t a) { return (uint8_t *)(a + slide); };
    auto *r = (uint8_t *)renderer, *m = r ? *(uint8_t **)(r + 0x2d40) : nullptr, *d = m ? *(uint8_t **)m : nullptr,
         *r2 = r ? *(uint8_t **)(r + 0x2d48) : nullptr;
    if (!m || !d || !r2 || *(uint8_t **)(d + 0x350) != m || *(uint8_t **)(r2 + 0x2d40) != m) {
        fail("BG3's renderer does not lead to its device and its second renderer.");
        return false;
    }
    for (auto &c : Code)
        if (hashOf(at(c.address), c.words * 4) != c.hash) {
            char where[32];
            snprintf(where, sizeof where, "%lx", c.address);
            fail(std::string("the code at ") + where + " is not the supported build's.");
            return false;
        }
    // open encoders (+ 0x30 render, + 0x38 compute, + 0x68 blit), the renderer's own upload buffer (+ 0x58) or a buffer of the
    // second renderer: BG3 is in the middle of something
    for (size_t o : {0x30, 0x38, 0x58, 0x68})
        if (*(void **)(r + o)) return false;
    if (!untouched || *(void **)(r2 + 0x28) || *(void **)(r2 + 0x58)) return false;
    void **slots[4] = {(void **)(d + 0x850), (void **)(m + 0x10), (void **)(r + 0x20), (void **)(r2 + 0x20)};
    if (!queueTake(slots, 4)) return false;
    if (*(void **)(r + 0x28))
        *(void **)(r + 0x28) = (__bridge void *)[(id<MTLCommandQueue>)g.queue commandBufferWithUnretainedReferences];
    return true;
} // the Metal 3 one is never committed, and goes with BG3's autorelease pool

@implementation BqObject // any other selector is an error with its name
- (NSMethodSignature *)methodSignatureForSelector:(SEL)s {
    return [NSMethodSignature signatureWithObjCTypes:"@@:"];
}
- (void)forwardInvocation:(NSInvocation *)i {
    bq::fail(std::string("a call that the stand-in ") + class_getName(object_getClass(self)) +
             " does not know: " + sel_getName(i.selector) + ".");
    id none = nil;
    [i setReturnValue:&none];
}
@end
@implementation BqQueue
- (id)make {
    using namespace bq;
    BqBuffer *b = [BqBuffer new];
    b->encoders = [NSMutableArray array];
    b->handlers = [NSMutableArray array];
    b->least = -1;
    g.buffers++;
    std::lock_guard<std::mutex> hold(g.lock);
    // BG3 keeps bare pointers (renderer + 0x28, + 0x58) and still waits on a buffer after its commit, so a stand-in lives until
    // many more have been made
    if (g.all.size() >= 256)
        g.all.erase(std::remove_if(g.all.begin(), g.all.begin() + 128, [](BqBuffer *x) { return x->finished; }),
                    g.all.begin() + 128);
    g.all.push_back(b);
    return b;
}
- (id)commandBuffer {
    return [self make];
} // Metal 3 would retain what this one names; ours hold everything in both
- (id)commandBufferWithUnretainedReferences {
    return [self make];
}
- (id<MTLDevice>)device {
    return bq::g.device;
}
- (NSString *)label {
    return @"BG3's queue on Metal 4";
}
@end

@implementation BqBuffer
- (bool)begin {
    using namespace bq;
    if (f) return true;
    auto n = std::make_shared<Flight>(); // a slot of its own: command buffers of several threads are encoded at once
    {
        std::lock_guard<std::mutex> hold(g.lock);
        collect();
        if (!g.spare.empty()) {
            n->slot = g.spare.back();
            g.spare.pop_back();
        }
    }
    if (!n->slot.cb) {
        n->slot.cb = [g.device newCommandBuffer];
        n->slot.alloc = [g.device newCommandAllocator];
        if (!n->slot.cb || !n->slot.alloc) {
            fail("no Metal 4 command buffer.");
            return false;
        }
    }
    [n->slot.cb beginCommandBufferWithAllocator:n->slot.alloc];
    f = n;
    return true;
}
- (id<MTL4ArgumentTable>)table:(int)i {
    using namespace bq;
    id<MTL4ArgumentTable> __strong &t = f->slot.table[i];
    if (t) return t;
    MTL4ArgumentTableDescriptor *d = [MTL4ArgumentTableDescriptor new];
    d.maxBufferBindCount = Buffers;
    d.maxTextureBindCount = Textures;
    d.maxSamplerStateBindCount = Samplers;
    d.initializeBindings = YES;
    NSError *error = nil;
    t = [g.device newArgumentTableWithDescriptor:d error:&error];
    if (!t) fail("no argument table.");
    return t;
}
- (id)encoder:(bq::Kind)kind pass:(MTLRenderPassDescriptor *)pass {
    using namespace bq;
    if (committed || open) {
        fail(committed ? "an encoder for a command buffer that was committed." : "an encoder while another is open.");
        return nil;
    }
    if (![self begin]) return nil;
    BqEncoder *e = [BqEncoder new];
    e->of = self;
    e->f = f.get();
    e->kind = kind;
    if (kind == Render) {
        MTL4RenderPassDescriptor *p = [MTL4RenderPassDescriptor new];
        bool any = false; // the same attachments, load and store actions and clear values
        for (NSUInteger i = 0; i < 8; i++)
            if (MTLRenderPassColorAttachmentDescriptor *a = pass.colorAttachments[i]; a.texture) {
                use(f.get(), a.texture);
                if (a.resolveTexture) use(f.get(), a.resolveTexture);
                p.colorAttachments[i] = a;
                any = true;
                if (!i) e->target = a.texture.pixelFormat;
            }
        if (pass.depthAttachment.texture) {
            use(f.get(), pass.depthAttachment.texture);
            p.depthAttachment = pass.depthAttachment;
            any = true;
        }
        if (pass.stencilAttachment.texture) {
            use(f.get(), pass.stencilAttachment.texture);
            p.stencilAttachment = pass.stencilAttachment;
            any = true;
        }
        if (!any) {
            fail("a render pass without a target.");
            return nil;
        }
        p.renderTargetArrayLength = pass.renderTargetArrayLength;
        if (pass.visibilityResultBuffer || pass.rasterizationRateMap) {
            fail("a render pass with a visibility buffer or a rate map.");
            return nil;
        }
        id<MTL4ArgumentTable> v = [self table:V], t = [self table:F];
        e->r = v && t ? [f->slot.cb renderCommandEncoderWithDescriptor:p] : nil;
        if (!e->r) {
            fail("no render encoder.");
            return nil;
        }
        [e->r setArgumentTable:v atStages:MTLRenderStageVertex];
        [e->r setArgumentTable:t atStages:MTLRenderStageFragment];
        [e->r barrierAfterQueueStages:Every beforeStages:MTLStageVertex | MTLStageFragment visibilityOptions:Dev];
        g.passes++;
    } else {
        e->k = [f->slot.cb computeCommandEncoder];
        if (!e->k) {
            fail("no encoder.");
            return nil;
        }
        if (kind == Compute) {
            id<MTL4ArgumentTable> t = [self table:C];
            if (!t) return nil;
            [e->k setArgumentTable:t];
        }
        if (kind == Compute)
            [e->k barrierAfterQueueStages:Every beforeStages:MTLStageDispatch | MTLStageBlit visibilityOptions:Dev];
    } // after everything committed or encoded before. Copies: see fresh
    f->any = true;
    [encoders addObject:e];
    open = e;
    return e;
}
- (id)blitCommandEncoder {
    return [self encoder:bq::Blit pass:nil];
}
- (id)computeCommandEncoderWithDispatchType:(MTLDispatchType)type {
    BqEncoder *e = [self encoder:bq::Compute pass:nil];
    if (e) e->type = type;
    return e;
} // a concurrent one is encoded serially as well
- (id)renderCommandEncoderWithDescriptor:(MTLRenderPassDescriptor *)pass {
    if (!pass) {
        bq::fail("a render pass without a descriptor.");
        return nil;
    }
    return [self encoder:bq::Render pass:pass];
}
- (void)addCompletedHandler:(void (^)(id))handler {
    if (committed) {
        bq::fail("a handler for a command buffer that was committed.");
        return;
    }
    @synchronized(handlers) {
        [handlers addObject:[handler copy]];
    }
} // BG3's are stack blocks
- (void)encodeSignalEvent:(id<MTLEvent>)event value:(uint64_t)value {
    if (committed || !event) {
        bq::fail("an event for a command buffer that was committed.");
        return;
    }
    signals.push_back({event, value});
} // the presenter's: signalled on our queue behind this buffer
- (void)enqueue {
    enqueued = true;
} // BG3 commits right after it (0x10645d80c, on Macs without unified memory), which is where the place in the queue is taken
- (void)completed {
    std::call_once(ran, [&] {
        NSArray *all;
        @synchronized(handlers) {
            all = [handlers copy];
            [handlers removeAllObjects];
        }
        for (void (^h)(id) in all) h(self);
    });
} // a second caller returns when they have run
- (void)flush:(bool)last {
    using namespace bq;
    if (committed) {
        fail("a second commit of a command buffer.");
        return;
    }
    if (open) {
        fail("a commit with an encoder still open.");
        [(id<MTLCommandEncoder>)open endEncoding];
    } // goes out all the same: BG3 waits for its handlers
    if (![self begin]) return;
    std::shared_ptr<Flight> flight = f;
    f = nullptr;
    BqBuffer *me = self;
    if (!flight->any) g.empty++; // nothing encoded: committed all the same, in its place, for its handlers and its wait
    [flight->slot.cb endCommandBuffer];
    MTL4CommitOptions *o = [MTL4CommitOptions new];
    for (;;) {
        std::mutex *order;
        {
            std::lock_guard<std::mutex> hold(g.lock);
            order = g.host.order;
        }
        std::lock_guard<std::mutex> ordered(*order);
        uint64_t n;
        id<MTL4CommandQueue> queue;
        bool late = false;
        {
            std::lock_guard<std::mutex> hold(g.lock);
            if (order != g.host.order) continue; /* adopted meanwhile */
            queue = g.host.queue;
            n = flight->number = ++g.committed;
            if (last) committed = true, number = n;
            for (void *key : flight->fresh) late |= g.held[key].users > 1 || !g.host.used || g.host.used(key, true);
            for (void *key : flight->uses) {
                Held &h = g.held[key];
                h.pins--;
                h.last = n;
            }
            settle();
            g.flying.push_back(flight);
        }
        [o addFeedbackHandler:^(id<MTL4CommitFeedback> b) {
          if (b.error) fail(std::string("GPU error: ") + b.error.localizedDescription.UTF8String);
          {
              std::lock_guard<std::mutex> hold(g.lock);
              g.finished = std::max(g.finished, n);
              collect();
          }
          if (!last) return;
          me->failure = b.error;
          me->started = b.GPUStartTime;
          me->ended = b.GPUEndTime;
          [me completed];
          {
              std::lock_guard<std::mutex> hold(g.lock);
              me->finished = true;
          }
          g.ended.notify_all();
        }];
        g.host.waitForMetal3();
        if (late) {
            g.caught++;
            [queue signalEvent:g.gate value:++g.gates];
            [queue waitForEvent:g.gate value:g.gates];
        } /* used meanwhile by something committed first: all of it ends before this starts */
        id<MTL4CommandBuffer> cb = flight->slot.cb;
        if (last && drawable) [queue waitForDrawable:drawable];
        [queue commit:&cb count:1 options:o];
        if (last) {
            for (auto &s : signals) [queue signalEvent:s.first value:s.second];
            if (drawable) {
                [queue signalDrawable:drawable];
                if (least > 0)
                    [drawable presentAfterMinimumDuration:least];
                else
                    [drawable present];
            }
        }
        [queue signalEvent:g.done value:n];
        return;
    }
}
- (void)commit {
    if (bq::g.host.committing && !committed) bq::g.host.committing(self);
    const bool again = committed;
    [self flush:true];
    if (!again && !committed) [self abandon];
    if (!again && bq::g.host.committed) bq::g.host.committed(self);
    if (bq::g.given && committed) [bq::g.done waitUntilSignaledValue:number timeoutMS:bq::g.limitMs];
} // begun before BG3 got its Metal 3 queue back: what follows it there does not wait for ours, so it is done when this returns
// BG3 has three places for frames in flight, and only the handler of a frame's command buffer frees one: BeginFrame waits for it
// without a limit. So every buffer that BG3 commits runs its handlers, whatever became of its work.
- (void)abandon {
    using namespace bq;
    {
        std::lock_guard<std::mutex> hold(g.lock);
        if (!committed) committed = true, number = g.committed;
    }
    [self completed];
    {
        std::lock_guard<std::mutex> hold(g.lock);
        finished = true;
    }
    g.ended.notify_all();
}
- (void)bqSplit {
    if (committed || !f) return;
    bq::g.splits++;
    [self flush:false];
} // only when BG3 has encoded something
- (void)waitUntilCompleted {
    using namespace bq;
    if (!committed) {
        fail("a wait for a command buffer that was not committed.");
        return;
    }
    if (!gpuReached(g.done, number, g.limitMs)) {
        fail("the GPU has not finished a command buffer BG3 waits for in " + std::to_string(g.limitMs) + " ms.");
        return;
    }
    g.waits++; // the handlers run from the feedback, which has the GPU's times and its error: as on Metal 3, the wait returns
               // after them
    std::unique_lock<std::mutex> hold(g.lock);
    const uint64_t since = awakeMs();
    bool told;
    while (!(told = g.ended.wait_for(hold, std::chrono::milliseconds(g.limitMs), [&] { return finished; })) &&
           awakeMs() - since < g.limitMs) {}
    if (!told) {
        hold.unlock();
        fail("no feedback for a command buffer that the GPU has finished.");
    }
}
- (bool)show:(id<MTLDrawable>)d least:(double)t {
    using namespace bq;
    if (committed || !d) {
        fail("a present with a command buffer that was committed.");
        return false;
    }
    if (g.host.present && g.host.present(self, d, t)) return true;
    if (drawable) {
        fail("two drawables presented with one command buffer.");
        return false;
    }
    drawable = d;
    least = t;
    return true;
} // BG3 drew it through this queue: shown when this buffer is committed
- (void)presentDrawable:(id<MTLDrawable>)d {
    [self show:d least:-1];
}
- (void)presentDrawable:(id<MTLDrawable>)d afterMinimumDuration:(CFTimeInterval)t {
    [self show:d least:t];
}
- (id<MTLDevice>)device {
    return bq::g.device;
}
- (id)commandQueue {
    return bq::g.queue;
}
- (NSError *)error {
    return failure;
}
- (CFTimeInterval)GPUStartTime {
    return started;
}
- (CFTimeInterval)GPUEndTime {
    return ended;
}
@end

@implementation BqEncoder
- (bool)wrong:(bq::Kind)wanted what:(const char *)what {
    if (kind == wanted && (k || r)) return false;
    bq::fail(std::string(what) + (kind == wanted ? " on an encoder that has ended." : " on an encoder of another kind."));
    return true;
}
- (id<MTL4ArgumentTable>)table:(int)i {
    return f->slot.table[i];
}
- (bool)index:(NSUInteger)i limit:(NSUInteger)limit {
    if (i < limit) return false;
    bq::fail("a binding at index " + std::to_string(i) + ".");
    return true;
}
- (void)setLabel:(NSString *)label {
    if (k)
        k.label = label;
    else if (r)
        r.label = label;
    else
        bq::fail("a label on an encoder that has ended.");
}
- (MTLDispatchType)dispatchType {
    return type;
} // BeginComputePass (0x106460914) keeps an encoder of the type it wants
// ---- bindings: one table for each stage, empty when the encoder starts, as in Metal 3
- (void)buffer:(id<MTLBuffer>)b offset:(NSUInteger)o at:(NSUInteger)i stage:(int)s {
    using namespace bq;
    if ([self index:i limit:Buffers]) return;
    if (b && o > b.length) {
        fail("a buffer bound past its end.");
        return;
    } /* right at its end: nothing to read, as on Metal 3 */
    use(f, b);
    bound[s][i] = b;
    dirtyA[s] |= 1u << i;
    [[self table:s] setAddress:b ? b.gpuAddress + o : 0 atIndex:i];
}
- (void)offset:(NSUInteger)o at:(NSUInteger)i stage:(int)s {
    using namespace bq;
    if ([self index:i limit:Buffers]) return;
    id<MTLBuffer> b = bound[s][i];
    if (!b || o > b.length) {
        fail("an offset for a buffer that is not bound, or past its end.");
        return;
    }
    [[self table:s] setAddress:b.gpuAddress + o atIndex:i];
}
- (void)bytes:(const void *)p length:(NSUInteger)n at:(NSUInteger)i stage:(int)s {
    using namespace bq;
    if ([self index:i limit:Buffers]) return;
    bound[s][i] = nil;
    dirtyA[s] |= 1u << i;
    [[self table:s] setAddress:constants(f, p, n) atIndex:i];
}
- (void)textures:(const id<MTLTexture> __unsafe_unretained[])t range:(NSRange)range stage:(int)s {
    using namespace bq;
    if (range.length && [self index:range.location + range.length - 1 limit:Textures]) return;
    for (NSUInteger n = 0; n < range.length; n++) {
        id<MTLTexture> x = t[n];
        use(f, x);
        dirtyT[s].set(range.location + n);
        [[self table:s] setTexture:x ? x.gpuResourceID : MTLResourceID{0} atIndex:range.location + n];
    }
}
- (void)samplers:(const id<MTLSamplerState> __unsafe_unretained[])t range:(NSRange)range stage:(int)s {
    using namespace bq;
    if (range.length && [self index:range.location + range.length - 1 limit:Samplers]) return;
    for (NSUInteger n = 0; n < range.length; n++) {
        id<MTLSamplerState> x = t[n];
        hold(f, x, false);
        dirtyS[s] |= 1u << (range.location + n);
        [[self table:s] setSamplerState:x ? x.gpuResourceID : MTLResourceID{0} atIndex:range.location + n];
    }
}
- (void)clean {
    using namespace bq;
    for (int s = 0; s < 3; s++) {
        id<MTL4ArgumentTable> t = [self table:s];
        if (!t) continue;
        for (NSUInteger i = 0; i < Buffers; i++)
            if (dirtyA[s] >> i & 1) [t setAddress:0 atIndex:i];
        for (NSUInteger i = 0; i < Samplers; i++)
            if (dirtyS[s] >> i & 1) [t setSamplerState:MTLResourceID{0} atIndex:i];
        if (dirtyT[s].any())
            for (NSUInteger i = 0; i < Textures; i++)
                if (dirtyT[s][i]) [t setTexture:MTLResourceID{0} atIndex:i];
    }
}
// ---- a render pass
- (void)setRenderPipelineState:(id<MTLRenderPipelineState>)state {
    if ([self wrong:bq::Render what:"a pipeline"]) return;
    if (!state) {
        bq::fail("a null pipeline.");
        return;
    }
    bq::hold(f, state, false);
    [r setRenderPipelineState:bq::versionFor ? (__bridge id<MTLRenderPipelineState>)bq::versionFor((__bridge void *)state, target)
                                             : state];
}
- (void)setDepthStencilState:(id<MTLDepthStencilState>)state {
    if ([self wrong:bq::Render what:"a depth state"]) return;
    bq::hold(f, state, false);
    [r setDepthStencilState:state];
}
- (void)setViewport:(MTLViewport)v {
    if (![self wrong:bq::Render what:"a viewport"]) [r setViewport:v];
}
- (void)setScissorRect:(MTLScissorRect)s {
    if (![self wrong:bq::Render what:"a scissor"]) [r setScissorRect:s];
}
- (void)setCullMode:(MTLCullMode)m {
    if (![self wrong:bq::Render what:"a cull mode"]) [r setCullMode:m];
}
- (void)setTriangleFillMode:(MTLTriangleFillMode)m {
    if (![self wrong:bq::Render what:"a fill mode"]) [r setTriangleFillMode:m];
}
- (void)setDepthClipMode:(MTLDepthClipMode)m {
    if (![self wrong:bq::Render what:"a clip mode"]) [r setDepthClipMode:m];
}
- (void)setDepthBias:(float)bias slopeScale:(float)slope clamp:(float)clamp {
    if (![self wrong:bq::Render what:"a depth bias"]) [r setDepthBias:bias slopeScale:slope clamp:clamp];
}
- (void)setStencilReferenceValue:(uint32_t)v {
    if (![self wrong:bq::Render what:"a stencil value"]) [r setStencilReferenceValue:v];
}
- (void)setVertexBuffer:(id<MTLBuffer>)b offset:(NSUInteger)o atIndex:(NSUInteger)i {
    if (![self wrong:bq::Render what:"a vertex buffer"]) [self buffer:b offset:o at:i stage:bq::V];
}
- (void)setFragmentBuffer:(id<MTLBuffer>)b offset:(NSUInteger)o atIndex:(NSUInteger)i {
    if (![self wrong:bq::Render what:"a fragment buffer"]) [self buffer:b offset:o at:i stage:bq::F];
}
- (void)setVertexBufferOffset:(NSUInteger)o atIndex:(NSUInteger)i {
    if (![self wrong:bq::Render what:"a vertex buffer offset"]) [self offset:o at:i stage:bq::V];
}
- (void)setFragmentBufferOffset:(NSUInteger)o atIndex:(NSUInteger)i {
    if (![self wrong:bq::Render what:"a fragment buffer offset"]) [self offset:o at:i stage:bq::F];
}
- (void)setVertexBytes:(const void *)p length:(NSUInteger)n atIndex:(NSUInteger)i {
    if (![self wrong:bq::Render what:"vertex bytes"]) [self bytes:p length:n at:i stage:bq::V];
}
- (void)setFragmentBytes:(const void *)p length:(NSUInteger)n atIndex:(NSUInteger)i {
    if (![self wrong:bq::Render what:"fragment bytes"]) [self bytes:p length:n at:i stage:bq::F];
}
- (void)setVertexTextures:(const id<MTLTexture> __unsafe_unretained[])t withRange:(NSRange)range {
    if (![self wrong:bq::Render what:"vertex textures"]) [self textures:t range:range stage:bq::V];
}
- (void)setFragmentTextures:(const id<MTLTexture> __unsafe_unretained[])t withRange:(NSRange)range {
    if (![self wrong:bq::Render what:"fragment textures"]) [self textures:t range:range stage:bq::F];
}
- (void)setVertexSamplerStates:(const id<MTLSamplerState> __unsafe_unretained[])t withRange:(NSRange)range {
    if (![self wrong:bq::Render what:"vertex samplers"]) [self samplers:t range:range stage:bq::V];
}
- (void)setFragmentSamplerStates:(const id<MTLSamplerState> __unsafe_unretained[])t withRange:(NSRange)range {
    if (![self wrong:bq::Render what:"fragment samplers"]) [self samplers:t range:range stage:bq::F];
}
- (void)drawPrimitives:(MTLPrimitiveType)t vertexStart:(NSUInteger)start vertexCount:(NSUInteger)count {
    if ([self wrong:bq::Render what:"a draw"]) return;
    drew = true;
    bq::g.draws++;
    [r drawPrimitives:t vertexStart:start vertexCount:count];
}
- (bool)indices:(id<MTLBuffer>)b offset:(NSUInteger)o {
    if ([self wrong:bq::Render what:"a draw"]) return false;
    if (!b || o >= b.length) {
        bq::fail("a draw without an index buffer, or past its end.");
        return false;
    }
    bq::use(f, b);
    drew = true;
    bq::g.draws++;
    return true;
}
- (void)drawIndexedPrimitives:(MTLPrimitiveType)t
                   indexCount:(NSUInteger)count
                    indexType:(MTLIndexType)width
                  indexBuffer:(id<MTLBuffer>)b
            indexBufferOffset:(NSUInteger)o {
    if ([self indices:b offset:o])
        [r drawIndexedPrimitives:t indexCount:count indexType:width indexBuffer:b.gpuAddress + o indexBufferLength:b.length - o];
}
- (void)drawIndexedPrimitives:(MTLPrimitiveType)t
                   indexCount:(NSUInteger)count
                    indexType:(MTLIndexType)width
                  indexBuffer:(id<MTLBuffer>)b
            indexBufferOffset:(NSUInteger)o
                instanceCount:(NSUInteger)instances
                   baseVertex:(NSInteger)base
                 baseInstance:(NSUInteger)first {
    if ([self indices:b offset:o])
        [r drawIndexedPrimitives:t
                      indexCount:count
                       indexType:width
                     indexBuffer:b.gpuAddress + o
               indexBufferLength:b.length - o
                   instanceCount:instances
                      baseVertex:base
                    baseInstance:first];
}
// Metal 3's residency and hazard hints: here everything named is made resident, and the pass waits for all earlier work
- (void)useResources:(const id<MTLResource> __unsafe_unretained[])x count:(NSUInteger)n usage:(MTLResourceUsage)usage {
    if (!k && !r) {
        bq::fail("resources on an encoder that has ended.");
        return;
    }
    for (NSUInteger i = 0; i < n; i++) {
        id y = x[i];
        if ([y conformsToProtocol:@protocol(MTLTexture)])
            bq::use(f, (id<MTLTexture>)y);
        else if ([y conformsToProtocol:@protocol(MTLBuffer)])
            bq::use(f, (id<MTLBuffer>)y);
        else
            bq::hold(f, y, true);
    }
}
- (void)useResources:(const id<MTLResource> __unsafe_unretained[])x
               count:(NSUInteger)n
               usage:(MTLResourceUsage)usage
              stages:(MTLRenderStages)stages {
    [self useResources:x count:n usage:usage];
}
// ---- a compute pass
- (void)setComputePipelineState:(id<MTLComputePipelineState>)state {
    if ([self wrong:bq::Compute what:"a pipeline"]) return;
    if (!state) {
        bq::fail("a null pipeline.");
        return;
    }
    bq::hold(f, state, false);
    [k setComputePipelineState:state];
}
- (void)setBuffer:(id<MTLBuffer>)b offset:(NSUInteger)o atIndex:(NSUInteger)i {
    if (![self wrong:bq::Compute what:"a buffer"]) [self buffer:b offset:o at:i stage:bq::C];
}
- (void)setBytes:(const void *)p length:(NSUInteger)n atIndex:(NSUInteger)i {
    if (![self wrong:bq::Compute what:"bytes"]) [self bytes:p length:n at:i stage:bq::C];
}
- (void)setTextures:(const id<MTLTexture> __unsafe_unretained[])t withRange:(NSRange)range {
    if (![self wrong:bq::Compute what:"textures"]) [self textures:t range:range stage:bq::C];
}
- (void)setSamplerStates:(const id<MTLSamplerState> __unsafe_unretained[])t withRange:(NSRange)range {
    if (![self wrong:bq::Compute what:"samplers"]) [self samplers:t range:range stage:bq::C];
}
- (bool)dispatch {
    using namespace bq;
    if ([self wrong:Compute what:"a dispatch"]) return false;
    if (dispatched) [k barrierAfterEncoderStages:MTLStageDispatch beforeEncoderStages:MTLStageDispatch visibilityOptions:Dev];
    dispatched = true;
    g.dispatches++;
    return true;
} // Metal 3 runs a serial encoder's dispatches in order
- (void)dispatchThreadgroups:(MTLSize)groups threadsPerThreadgroup:(MTLSize)threads {
    if ([self dispatch]) [k dispatchThreadgroups:groups threadsPerThreadgroup:threads];
}
- (void)dispatchThreads:(MTLSize)grid threadsPerThreadgroup:(MTLSize)threads {
    if ([self dispatch]) [k dispatchThreads:grid threadsPerThreadgroup:threads];
}
- (void)dispatchThreadgroupsWithIndirectBuffer:(id<MTLBuffer>)b
                          indirectBufferOffset:(NSUInteger)o
                         threadsPerThreadgroup:(MTLSize)threads {
    if (!b || o + 12 > b.length) {
        bq::fail("an indirect dispatch without its buffer.");
        return;
    }
    if ([self dispatch]) {
        bq::use(f, b);
        [k dispatchThreadgroupsWithIndirectBuffer:b.gpuAddress + o threadsPerThreadgroup:threads];
    }
}
// ---- a blit pass. Metal 3 runs an encoder's copies in order where they touch the same thing; Metal 4 runs them in any order, so
// those wait for the ones before Whether nothing on the queue has used x: not another command buffer of BG3's, not an earlier
// pass of this one, not the host. Copies between such things need not wait for the GPU work before them. BG3 fills most of what
// it creates this way, and each wait lets the whole GPU run empty. A thing in a heap shares its memory: it always waits. Asked
// again at the commit (flush:), when the order is settled.
- (bool)fresh:(id)x {
    using namespace bq;
    if (!x) return true;
    if (!g.host.used) return false;
    id a = x;
    if ([x conformsToProtocol:@protocol(MTLTexture)]) {
        id<MTLTexture> t = rootOf(x);
        a = t.buffer ? (id)t.buffer : (id)t;
    }
    if ([(id<MTLResource>)a heap]) return false;
    void *key = (__bridge void *)a;
    if (fresh.count(key)) return true;
    if (f->uses.count(key)) return false;
    {
        std::lock_guard<std::mutex> hold(g.lock);
        if (g.held.count(key)) return false;
    }
    if (g.host.used(key, false)) return false;
    fresh.insert(key);
    f->fresh.push_back(key);
    return true;
}
- (bool)blit:(id)from level:(uint32_t)fl slice:(uint32_t)fs to:(id)to level:(uint32_t)tl slice:(uint32_t)ts {
    using namespace bq;
    if ([self wrong:Blit what:"a copy"]) return false;
    if (!to) {
        fail("a copy to nothing.");
        return false;
    }
    if (!waited) {
        const bool a = [self fresh:from], b = [self fresh:to];
        if (!a || !b) {
            waited = true;
            [k barrierAfterQueueStages:Every beforeStages:MTLStageBlit visibilityOptions:Dev];
        }
    }
    for (int n = 0; n < 2; n++) {
        id x = n ? to : from;
        if (!x) continue;
        if ([x conformsToProtocol:@protocol(MTLTexture)])
            use(f, (id<MTLTexture>)x);
        else
            use(f, (id<MTLBuffer>)x);
    }
    auto key = [](id x) { return (__bridge void *)([x conformsToProtocol:@protocol(MTLTexture)] ? (id)rootOf(x) : x); };
    Touch a{from ? key(from) : nullptr, fl, fs, false}, b{key(to), tl, ts, true};
    bool clash = false;
    for (auto &t : touched)
        for (auto *x : {&a, &b})
            clash |= x->what && t.what == x->what && (t.write || x->write) &&
                     (t.level == Whole || x->level == Whole ||
                      (t.level == x->level && (t.slice == Whole || x->slice == Whole || t.slice == x->slice)));
    if (clash) {
        [k barrierAfterEncoderStages:[k stages] ?: MTLStageBlit beforeEncoderStages:MTLStageBlit visibilityOptions:Dev];
        touched.clear();
        g.ordered++;
    }
    if (a.what) touched.push_back(a);
    touched.push_back(b);
    g.copies++;
    return true;
}
- (void)copyFromBuffer:(id<MTLBuffer>)from
          sourceOffset:(NSUInteger)so
              toBuffer:(id<MTLBuffer>)to
     destinationOffset:(NSUInteger)d
                  size:(NSUInteger)size {
    if (!from || !to || so + size > from.length || d + size > to.length) {
        bq::fail("a buffer copy without a buffer, or past its end.");
        return;
    }
    if ([self blit:from level:bq::Whole slice:bq::Whole to:to level:bq::Whole slice:bq::Whole])
        [k copyFromBuffer:from sourceOffset:so toBuffer:to destinationOffset:d size:size];
}
- (void)copyFromBuffer:(id<MTLBuffer>)from
           sourceOffset:(NSUInteger)so
      sourceBytesPerRow:(NSUInteger)row
    sourceBytesPerImage:(NSUInteger)image
             sourceSize:(MTLSize)size
              toTexture:(id<MTLTexture>)to
       destinationSlice:(NSUInteger)slice
       destinationLevel:(NSUInteger)level
      destinationOrigin:(MTLOrigin)origin {
    if (!from || !to) {
        bq::fail("an upload without its buffer or its texture.");
        return;
    }
    if ([self blit:from level:bq::Whole slice:bq::Whole to:to level:uint32_t(level) slice:uint32_t(slice)])
        [k copyFromBuffer:from
                   sourceOffset:so
              sourceBytesPerRow:row
            sourceBytesPerImage:image
                     sourceSize:size
                      toTexture:to
               destinationSlice:slice
               destinationLevel:level
              destinationOrigin:origin];
}
- (void)copyFromTexture:(id<MTLTexture>)from toTexture:(id<MTLTexture>)to {
    if (!from || !to) {
        bq::fail("a texture copy without a texture.");
        return;
    }
    if ([self blit:from level:bq::Whole slice:bq::Whole to:to level:bq::Whole slice:bq::Whole])
        [k copyFromTexture:from toTexture:to];
}
- (void)copyFromTexture:(id<MTLTexture>)from
            sourceSlice:(NSUInteger)ss
            sourceLevel:(NSUInteger)sl
              toTexture:(id<MTLTexture>)to
       destinationSlice:(NSUInteger)ds
       destinationLevel:(NSUInteger)dl
             sliceCount:(NSUInteger)slices
             levelCount:(NSUInteger)levels {
    if (!from || !to) {
        bq::fail("a texture copy without a texture.");
        return;
    }
    const bool one = slices == 1 && levels == 1;
    if ([self blit:from
             level:one ? uint32_t(sl) : bq::Whole
             slice:one ? uint32_t(ss) : bq::Whole
                to:to
             level:one ? uint32_t(dl) : bq::Whole
             slice:one ? uint32_t(ds) : bq::Whole])
        [k copyFromTexture:from
                 sourceSlice:ss
                 sourceLevel:sl
                   toTexture:to
            destinationSlice:ds
            destinationLevel:dl
                  sliceCount:slices
                  levelCount:levels];
}
- (void)copyFromTexture:(id<MTLTexture>)from
            sourceSlice:(NSUInteger)ss
            sourceLevel:(NSUInteger)sl
           sourceOrigin:(MTLOrigin)so
             sourceSize:(MTLSize)size
              toTexture:(id<MTLTexture>)to
       destinationSlice:(NSUInteger)ds
       destinationLevel:(NSUInteger)dl
      destinationOrigin:(MTLOrigin)d {
    if (!from || !to) {
        bq::fail("a texture copy without a texture.");
        return;
    }
    if ([self blit:from level:uint32_t(sl) slice:uint32_t(ss) to:to level:uint32_t(dl) slice:uint32_t(ds)])
        [k copyFromTexture:from
                  sourceSlice:ss
                  sourceLevel:sl
                 sourceOrigin:so
                   sourceSize:size
                    toTexture:to
             destinationSlice:ds
             destinationLevel:dl
            destinationOrigin:d];
}
- (void)copyFromTexture:(id<MTLTexture>)from
                 sourceSlice:(NSUInteger)ss
                 sourceLevel:(NSUInteger)sl
                sourceOrigin:(MTLOrigin)so
                  sourceSize:(MTLSize)size
                    toBuffer:(id<MTLBuffer>)to
           destinationOffset:(NSUInteger)d
      destinationBytesPerRow:(NSUInteger)row
    destinationBytesPerImage:(NSUInteger)image {
    if (!from || !to) {
        bq::fail("a read-back without its texture or its buffer.");
        return;
    }
    if ([self blit:from level:uint32_t(sl) slice:uint32_t(ss) to:to level:bq::Whole slice:bq::Whole])
        [k copyFromTexture:from
                         sourceSlice:ss
                         sourceLevel:sl
                        sourceOrigin:so
                          sourceSize:size
                            toBuffer:to
                   destinationOffset:d
              destinationBytesPerRow:row
            destinationBytesPerImage:image];
}
- (void)fillBuffer:(id<MTLBuffer>)b range:(NSRange)range value:(uint8_t)value {
    if (!b || range.location + range.length > b.length) {
        bq::fail("a fill without a buffer, or past its end.");
        return;
    }
    if ([self blit:nil level:0 slice:0 to:b level:bq::Whole slice:bq::Whole]) [k fillBuffer:b range:range value:value];
}
- (void)generateMipmapsForTexture:(id<MTLTexture>)t {
    if (!t) {
        bq::fail("mipmaps for no texture.");
        return;
    }
    if ([self blit:nil level:0 slice:0 to:t level:bq::Whole slice:bq::Whole]) [k generateMipmapsForTexture:t];
}
- (void)endEncoding {
    using namespace bq;
    if (!k && !r) {
        fail("endEncoding on an encoder that has ended.");
        return;
    }
    [self clean]; // the next encoder of this command buffer starts with nothing bound
    if (r) {
        [r barrierAfterStages:drew ? MTLStageVertex | MTLStageFragment : MTLStageFragment
            beforeQueueStages:Every
            visibilityOptions:Dev];
        [r endEncoding];
        r = nil;
    } else {
        if (MTLStages s = [k stages]) [k barrierAfterStages:s beforeQueueStages:Every visibilityOptions:Dev];
        [k endEncoding];
        if (kind == Blit && !waited && !fresh.empty()) g.loose++;
        k = nil;
    }
    of->open = nil;
    f = nullptr;
}
@end

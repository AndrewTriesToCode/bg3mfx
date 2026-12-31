// Granite.h : the Metal calls of Graphine's Granite (virtual textures) go to our Metal 4 queue.
// Granite takes every command buffer from the queue pointer at its MTLDevice + 0x10. A stand-in is stored there. It, its command
// buffers and its encoders answer exactly the selectors Granite sends, encode them with Metal 4 and commit to our queue. None of
// Granite's code is patched. Order: one queue runs in commit order. Each of Granite's passes starts with a barrier after all
// earlier work and ends with one before all later work, so the frame committed after a Granite buffer is the first to sample what
// it wrote. Before it is taken, Granite's work is on its own Metal 3 queue as in the stock game; the host signals those commits,
// and every commit here waits for them.
#pragma once
#import <Metal/Metal.h>
#include "features/metal4-renderer/Count.h"
#include "features/metal4-renderer/Wait.h"
#include "common/native/SupportedBuild.h"
#include <algorithm>
#include <atomic>
#include <cstdio>
#include <functional>
#include <mutex>
#include <objc/runtime.h>
#include <string>
#include <unordered_map>
#include <unordered_set>
#include <vector>

struct GraniteHost {
    id<MTL4CommandQueue> queue;
    void (*fatal)(const std::string &); /* reports */
    void (*waitForMetal3)();            /* our queue waits for every Metal 3 commit so far */
};
[[maybe_unused]] static void graniteStart(const GraniteHost &host); // once, when the queue is there
[[maybe_unused]] static void graniteFind(
    intptr_t slide); // on the render thread, every frame: takes the queue of vt::GraniteManager's device when there is one
[[maybe_unused]] static void
graniteTake(void **queueSlot); // Granite's MTLDevice + 0x10. What it committed on its own queue is waited for by all of ours
[[maybe_unused]] static bool
graniteWas(void *metal3Queue); // a queue taken from Granite: the host passes its commits to graniteCommitOld()
[[maybe_unused]] static void
graniteCommitOld(id<MTLCommandBuffer> buffer,
                 const std::function<void()> &commit); // a commit on such a queue, with a signal of its own: that queue is idle
                                                       // while BG3's is not, so the two cannot share an event
[[maybe_unused]] static void graniteWaitOld();         // our queue waits for all of those: part of the host's waitForMetal3
[[maybe_unused]] static void graniteBehind(); // with the lock held: from here on our queue waits for BG3's frame buffer, which
                                              // the render thread commits later. No CPU wait for later work can end before
[[maybe_unused]] static void graniteAhead();  // that frame buffer has been committed
[[maybe_unused]] static std::mutex &
graniteLock();                                // every call to the queue here holds it; the host holds it around a frame's commits
[[maybe_unused]] static void graniteFinish(); // CPU wait for Granite's commits, but for those behind BG3's frame buffer: before a
                                              // frame that BG3 drew itself is committed on Metal 3
[[maybe_unused]] static void graniteGiveFound(intptr_t slide, id<MTLSharedEvent> event,
                                              uint64_t value); // the way back, for the device that graniteFind() would take
[[maybe_unused]] static void graniteGive(void **slot, id<MTLSharedEvent> event,
                                         uint64_t value); // its Metal 3 queue goes back, and first waits for 'value', which our
                                                          // queue has been told to signal behind all of Granite's work
[[maybe_unused]] static bool
graniteCool(); // after that: lets go of all that was kept alive. False: the GPU is not done with it yet

@interface GraniteObject : NSObject
@end
@interface GraniteQueue : GraniteObject
@end
@class GraniteBuffer;
@interface GraniteEncoder : GraniteObject {
@public
    __unsafe_unretained GraniteBuffer *of;
    id<MTL4ComputeCommandEncoder> k;
    bool compute, dispatched, copied;
}
@end
namespace granite {
constexpr NSUInteger Bindings = 4;
constexpr size_t BytesSize = 4 << 20;
constexpr uint64_t Grace = 64, None = ~0ull;
struct Slot {
    id<MTL4CommandBuffer> cb;
    id<MTL4CommandAllocator> alloc;
    id<MTL4ArgumentTable> table;
};
}
@interface GraniteBuffer : GraniteObject {
@public
    granite::Slot slot;
    bool begun, committed, finished;
    std::once_flag ran;
    uint64_t number, bytesStart;
    GraniteEncoder *open;
    NSMutableArray *encoders, *keep, *handlers;
    std::unordered_set<void *> uses;
}
- (void)completed;
@end

namespace granite {
struct Held {
    id object;
    bool inSet = false;
    int pins = 0;
    uint64_t last = 0;
}; // pins: command buffers not yet committed that name it. last: the latest commit that does
struct State {
    GraniteHost host{};
    std::mutex lock;
    id<MTLDevice> device;
    id<MTLResidencySet> set;
    id<MTLSharedEvent> done;
    id<MTLBuffer> bytes;
    GraniteQueue *queue;
    bool setChanged = false;
    std::atomic<bool> given{false};
    uint64_t committed = 0,
             finished =
                 0; // our commits are numbered, and 'done' is signalled with the number; all up to 'finished' have left the GPU
    uint64_t bytesHead = 0; // constants (setBytes, and buffers the CPU can write): a ring, counted without wrapping
    std::vector<Slot> spare;
    std::vector<GraniteBuffer *> flying, all;
    std::unordered_map<void *, Held> held;
    std::mutex oldLock;
    id<MTLSharedEvent> oldDone;
    uint64_t oldCommitted = 0;
    std::atomic<uint64_t> behind{None};
    std::atomic<void *> old[8]{};
    void **slots[8]{}; // the Metal 3 queues taken, and where from
    Count taken, copies, dispatches, snapshots, waits, released;
    uint32_t limitMs = 5000; // how long a CPU wait for the GPU may take
};
static State g;
static void fail(const std::string &what) { g.host.fatal("Granite: " + what); }
// What a command names stays alive and resident until the GPU is done with it and Grace more commits have gone by: Granite and
// BG3 free textures and buffers right after the commit, and a Metal 4 command buffer retains nothing.
static void hold(GraniteBuffer *b, id x, bool allocation) {
    void *key = (__bridge void *)x;
    Held &h = g.held[key];
    if (!h.object) {
        h.object = x;
        h.inSet = allocation;
        if (allocation) {
            [g.set addAllocation:x];
            g.setChanged = true;
        }
    }
    if (b->uses.insert(key).second) h.pins++;
}
static void use(GraniteBuffer *b, id<MTLBuffer> x) {
    hold(b, x, true);
    if (id<MTLHeap> h = x.heap) hold(b, h, true);
}
static void use(GraniteBuffer *b, id<MTLTexture> t) {
    id<MTLTexture> root = t;
    while (root.parentTexture) root = root.parentTexture;
    if (root != t) hold(b, t, false);
    if (id<MTLBuffer> under = root.buffer) {
        use(b, under);
        return;
    }
    hold(b, root, true);
    if (id<MTLHeap> h = root.heap) hold(b, h, true);
}
static void sweep() {
    for (auto i = g.held.begin(); i != g.held.end();) {
        Held &h = i->second;
        if (h.pins || h.last > g.finished || h.last + Grace > g.committed) {
            ++i;
            continue;
        }
        if (h.inSet) {
            [g.set removeAllocation:h.object];
            g.setChanged = true;
        }
        g.released++;
        i = g.held.erase(i);
    }
}
static void collect() { // with the lock: what the GPU has finished goes back
    g.finished = std::max<uint64_t>(g.finished, g.done.signaledValue);
    while (!g.flying.empty() && g.flying.front()->number <= g.finished) {
        GraniteBuffer *b = g.flying.front();
        g.flying.erase(g.flying.begin());
        if (b->begun) {
            [b->slot.alloc reset];
            g.spare.push_back(b->slot);
            b->slot = {};
        }
        [b->keep removeAllObjects];
        b->finished = true;
    }
}
static bool waitFor(uint64_t number, const char *what) {
    if (number > g.behind) {
        fail(std::string("the CPU would wait for ") + what +
             " while our queue waits for BG3's frame buffer, which is not committed yet.");
        return false;
    }
    if (gpuReached(g.done, number, g.limitMs)) return true;
    fail(std::string("the GPU has not finished ") + what + " for " + std::to_string(g.limitMs) + " ms.");
    return false;
}
static MTLGPUAddress
constants(std::unique_lock<std::mutex> &hold, GraniteBuffer *b, const void *p,
          size_t n) { // setBytes has no Metal 4 form: the bytes go to a ring, and stay until the GPU has run the command buffer
    const size_t size = (n + 15) & ~size_t(15);
    if (!n || size > BytesSize) {
        fail("constants of " + std::to_string(n) + " bytes.");
        return g.bytes.gpuAddress;
    }
    for (;;) {
        const size_t at = g.bytesHead % BytesSize;
        const uint64_t head = at + size > BytesSize ? g.bytesHead + BytesSize - at : g.bytesHead;
        uint64_t tail = head;
        for (GraniteBuffer *x : g.all)
            if (!x->finished && x->bytesStart != None) tail = std::min(tail, x->bytesStart);
        if (head + size - tail <= BytesSize) {
            if (b->bytesStart == None) b->bytesStart = head;
            g.bytesHead = head + size;
            memcpy((char *)g.bytes.contents + head % BytesSize, p, n);
            return g.bytes.gpuAddress + head % BytesSize;
        }
        if (g.flying.empty()) {
            fail("one command buffer sets more constants than the ring holds.");
            return g.bytes.gpuAddress;
        }
        const uint64_t oldest = g.flying.front()->number;
        hold.unlock();
        const bool ok = waitFor(oldest, "the work that holds the constants ring");
        hold.lock();
        if (!ok) return g.bytes.gpuAddress;
        g.waits++;
        collect();
    }
}
static id make() {
    std::lock_guard<std::mutex> hold(g.lock);
    collect();
    GraniteBuffer *b = [GraniteBuffer new];
    b->bytesStart = None;
    b->encoders = [NSMutableArray array];
    b->keep = [NSMutableArray array];
    b->handlers = [NSMutableArray array];
    // Granite keeps no reference and still waits on a buffer after its commit, so a stand-in lives until many more have been made
    if (g.all.size() >= 128)
        g.all.erase(std::remove_if(g.all.begin(), g.all.begin() + 64, [](GraniteBuffer *x) { return x->finished; }),
                    g.all.begin() + 64);
    g.all.push_back(b);
    return b;
}
static uint64_t hashOf(const void *p, size_t n) {
    uint64_t h = 0xcbf29ce484222325ull;
    for (size_t i = 0; i < n; i++) h = (h ^ ((const uint8_t *)p)[i]) * 0x100000001b3ull;
    return h;
}
}

static std::mutex &graniteLock() { return granite::g.lock; }
static bool graniteWas(void *q) {
    for (auto &o : granite::g.old)
        if (o.load(std::memory_order_acquire) == q) return q != nullptr;
    return false;
}
static void graniteCommitOld(id<MTLCommandBuffer> b, const std::function<void()> &commit) {
    using namespace granite;
    std::lock_guard<std::mutex> hold(g.oldLock);
    [b encodeSignalEvent:g.oldDone value:++g.oldCommitted];
    commit();
}
static void graniteWaitOld() {
    using namespace granite;
    std::lock_guard<std::mutex> hold(g.oldLock);
    if (g.oldCommitted) [g.host.queue waitForEvent:g.oldDone value:g.oldCommitted];
}
static void graniteBehind() {
    using namespace granite;
    if (g.behind == None) g.behind = g.committed;
}
static void graniteAhead() { granite::g.behind = granite::None; }
static void graniteFinish() {
    using namespace granite;
    uint64_t last;
    {
        std::lock_guard<std::mutex> hold(g.lock);
        collect();
        if (g.flying.empty()) return;
        last = std::min<uint64_t>(g.flying.back()->number, g.behind);
        if (last <= g.finished) return;
    }
    if (waitFor(last, "Granite's work, which a frame drawn by BG3 samples,")) g.waits++;
}
static void graniteStart(const GraniteHost &host) {
    using namespace granite;
    g.host = host;
    g.device = host.queue.device;
    NSError *error = nil;
    g.set = [g.device newResidencySetWithDescriptor:[MTLResidencySetDescriptor new] error:&error];
    g.done = [g.device newSharedEvent];
    g.oldDone = [g.device newSharedEvent];
    g.bytes = [g.device newBufferWithLength:BytesSize options:MTLResourceStorageModeShared];
    g.queue = [GraniteQueue new];
    if (!g.set || !g.done || !g.oldDone || !g.bytes) {
        fail("setup failed.");
        return;
    }
    [g.set addAllocation:g.bytes];
    [g.set commit];
    [host.queue addResidencySet:g.set];
}
static void graniteTake(void **slot) {
    using namespace granite;
    id old = (__bridge id) * slot;
    if (!g.queue || ![old conformsToProtocol:@protocol(MTLCommandQueue)]) {
        fail("there is no Metal 3 queue where its device keeps one.");
        return;
    }
    int i = 0;
    while (i < 8 && g.old[i].load()) i++;
    if (i == 8) {
        fail("a ninth device.");
        return;
    }
    g.slots[i] = slot;
    g.old[i].store(
        (void *)CFBridgingRetain(old),
        std::memory_order_release); // kept for good: buffers on it may be in flight, and one may still be open in the device
    __atomic_store_n(slot, (__bridge void *)g.queue, __ATOMIC_RELEASE);
    [[(id<MTLCommandQueue>)old commandBuffer] commit];
    g.taken++;
} // signalled by the host, as is the open one when Granite commits it: ours wait for all of them
static void graniteFind(intptr_t slide) {
    using namespace granite;
    auto at = [&](uintptr_t a) { return (uint8_t *)(a + slide); };
    auto *root = *(uint8_t **)at(BG3MFXBuild::Metal4Renderer::RendererInstance);
    auto *manager = root ? *(uint8_t **)(root + 0x1d8) : nullptr;
    if (!manager) return;
    if (*(uint8_t **)manager != at(BG3MFXBuild::Metal4Renderer::GraniteManagerVTable)) {
        fail("the virtual texture manager is not vt::GraniteManager.");
        return;
    }
    auto *device = *(uint8_t **)(manager + 0xc0);
    if (!device || *(void **)(device + 0x10) == (__bridge void *)g.queue) return;
    if (*(uint8_t **)device != at(BG3MFXBuild::Metal4Renderer::GraniteDeviceVTable)) {
        fail("its device is not Graphine::Granite::Metal::MTLDevice.");
        return;
    }
    for (auto &c : BG3MFXBuild::Active().Metal4Renderer.Granite)
        if (hashOf(at(c.address), c.words * 4) != c.hash) {
            char where[32];
            snprintf(where, sizeof where, "%lx", c.address);
            fail(std::string("the code at ") + where + " is not the supported build's.");
            return;
        }
    graniteTake((void **)(device + 0x10));
}

static void graniteGive(void **slot, id<MTLSharedEvent> event, uint64_t value) {
    using namespace granite;
    std::lock_guard<std::mutex> hold(g.lock);
    if (*slot != (__bridge void *)g.queue) return;
    for (int i = 7; i >= 0; i--)
        if (void *old = g.old[i].load(); old && g.slots[i] == slot) {
            id<MTLCommandBuffer> first = [(__bridge id<MTLCommandQueue>)old commandBuffer];
            [first encodeWaitForEvent:event value:value];
            [first commit];
            g.given = true;
            __atomic_store_n(slot, old, __ATOMIC_RELEASE);
            return;
        }
}
static void graniteGiveFound(intptr_t slide, id<MTLSharedEvent> event, uint64_t value) {
    auto *root = *(uint8_t **)(BG3MFXBuild::Metal4Renderer::RendererInstance + slide);
    auto *manager = root ? *(uint8_t **)(root + 0x1d8) : nullptr;
    auto *device = manager ? *(uint8_t **)(manager + 0xc0) : nullptr;
    if (device && *(uint8_t **)manager == (uint8_t *)(BG3MFXBuild::Metal4Renderer::GraniteManagerVTable + slide) &&
        *(uint8_t **)device == (uint8_t *)(BG3MFXBuild::Metal4Renderer::GraniteDeviceVTable + slide))
        graniteGive((void **)(device + 0x10), event, value);
    granite::g.given = true;
}
static bool graniteCool() {
    using namespace granite;
    std::vector<id> going;
    std::lock_guard<std::mutex> hold(g.lock);
    if (!g.given) return true;
    collect();
    if (!g.flying.empty()) return false;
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

@implementation GraniteObject // any other selector is an error with its name
- (NSMethodSignature *)methodSignatureForSelector:(SEL)s {
    return [NSMethodSignature signatureWithObjCTypes:"@@:"];
}
- (void)forwardInvocation:(NSInvocation *)i {
    granite::fail(std::string("a call that the stand-in ") + class_getName(object_getClass(self)) +
                  " does not know: " + sel_getName(i.selector) + ".");
    id none = nil;
    [i setReturnValue:&none];
}
@end
@implementation GraniteQueue
- (id)commandBuffer {
    return granite::make();
} // Metal 3 would retain what this one names; ours hold everything in both
- (id)commandBufferWithUnretainedReferences {
    return granite::make();
}
@end
@implementation GraniteBuffer
- (bool)begin {
    using namespace granite;
    if (begun) return true; // with the lock
    if (g.spare.empty()) {
        MTL4ArgumentTableDescriptor *d = [MTL4ArgumentTableDescriptor new];
        d.maxBufferBindCount = Bindings;
        d.maxTextureBindCount = Bindings;
        d.initializeBindings = YES;
        NSError *error = nil;
        slot = {[g.device newCommandBuffer],
                [g.device newCommandAllocator],
                [g.device newArgumentTableWithDescriptor:d error:&error]};
        if (!slot.cb || !slot.alloc || !slot.table) {
            fail("no Metal 4 command buffer.");
            return false;
        }
    } else {
        slot = g.spare.back();
        g.spare.pop_back();
    }
    [slot.cb beginCommandBufferWithAllocator:slot.alloc];
    return begun = true;
}
- (id)encoder:(bool)compute {
    using namespace granite;
    std::lock_guard<std::mutex> hold(g.lock);
    if (committed || open) {
        fail(committed ? "an encoder for a command buffer that was committed."
                       : "an encoder while another is open: two threads are in Granite's device at once.");
        return nil;
    }
    if (![self begin]) return nil;
    GraniteEncoder *e = [GraniteEncoder new];
    e->of = self;
    e->compute = compute;
    e->k = [slot.cb computeCommandEncoder];
    if (compute) {
        for (NSUInteger i = 0; i < Bindings; i++)
            [slot.table setAddress:0 atIndex:i], [slot.table setTexture:MTLResourceID{0} atIndex:i];
        [e->k setArgumentTable:slot.table];
    } // as in Metal 3, a new encoder has nothing bound
    [e->k barrierAfterQueueStages:MTLStageVertex | MTLStageFragment | MTLStageDispatch | MTLStageBlit
                     beforeStages:MTLStageDispatch | MTLStageBlit
                visibilityOptions:MTL4VisibilityOptionDevice]; // after everything committed or encoded before
    [encoders addObject:e];
    open = e;
    return e;
}
- (id)blitCommandEncoder {
    return [self encoder:false];
}
- (id)computeCommandEncoderWithDispatchType:(MTLDispatchType)type {
    if (type != MTLDispatchTypeSerial) {
        granite::fail("a concurrent dispatch.");
        return nil;
    }
    return [self encoder:true];
}
- (void)addCompletedHandler:(void (^)(id))handler {
    std::lock_guard<std::mutex> hold(granite::g.lock);
    if (committed) {
        granite::fail("a handler for a command buffer that was committed.");
        return;
    }
    [handlers addObject:[handler copy]];
} // Granite's is a stack block
- (void)completed {
    std::call_once(ran, [&] {
        for (void (^h)(id) in handlers) h(self);
    });
} // a second caller returns when they have run
- (void)commit {
    const bool again = committed;
    [self hand];
    if (!again && !committed) {
        {
            std::lock_guard<std::mutex> hold(granite::g.lock);
            committed = true;
            number = granite::g.committed;
            finished = true;
        }
        [self completed];
    }
    if (granite::g.given && committed) [granite::g.done waitUntilSignaledValue:number timeoutMS:granite::g.limitMs];
} // left open in the device when Granite got its Metal 3 queue back: done when this returns, since nothing there waits for it
- (void)hand {
    using namespace granite;
    std::lock_guard<std::mutex> hold(g.lock);
    if (committed) {
        fail("a second commit of a command buffer.");
        return;
    }
    if (open) {
        fail("a commit with an encoder still open: two threads are in Granite's device at once.");
        [open->k endEncoding];
        open->k = nil;
        open = nil;
    }                          // goes out all the same: its handlers are waited for
    if (![self begin]) return; // nothing encoded: committed all the same, for its handlers
    committed = true;
    number = ++g.committed;
    for (void *key : uses) {
        Held &h = g.held[key];
        h.pins--;
        h.last = number;
    }
    collect();
    sweep();
    if (g.setChanged) {
        [g.set commit];
        g.setChanged = false;
    }
    [slot.cb endCommandBuffer];
    g.host.waitForMetal3();
    MTL4CommitOptions *o = [MTL4CommitOptions new];
    GraniteBuffer *me = self;
    const uint64_t n = number;
    [o addFeedbackHandler:^(id<MTL4CommitFeedback> f) {
      if (f.error) fail(std::string("GPU error: ") + f.error.localizedDescription.UTF8String);
      [me completed];
      std::lock_guard<std::mutex> hold(g.lock);
      g.finished = std::max(g.finished, n);
      collect();
    }];
    id<MTL4CommandBuffer> b = slot.cb;
    [g.host.queue commit:&b count:1 options:o];
    [g.host.queue signalEvent:g.done value:number];
    g.flying.push_back(self);
}
- (void)waitUntilCompleted {
    using namespace granite;
    uint64_t n;
    {
        std::lock_guard<std::mutex> hold(g.lock);
        if (!committed) {
            fail("a wait for a command buffer that was not committed.");
            return;
        }
        n = number;
    }
    if (!waitFor(n, "Granite's uploads (its ring is full)")) return;
    g.waits++;
    [self completed];
}
@end
@implementation GraniteEncoder
- (bool)closed:(const char *)what {
    if (k && !of->committed) return false;
    granite::fail(std::string(what) + " on an encoder that has ended.");
    return true;
}
- (void)copyFromBuffer:(id<MTLBuffer>)buffer
           sourceOffset:(NSUInteger)offset
      sourceBytesPerRow:(NSUInteger)row
    sourceBytesPerImage:(NSUInteger)image
             sourceSize:(MTLSize)size
              toTexture:(id<MTLTexture>)texture
       destinationSlice:(NSUInteger)slice
       destinationLevel:(NSUInteger)level
      destinationOrigin:(MTLOrigin)origin {
    using namespace granite;
    std::lock_guard<std::mutex> hold(g.lock);
    if ([self closed:"a copy"]) return;
    use(of, buffer);
    use(of, texture);
    if (copied)
        [k barrierAfterEncoderStages:MTLStageBlit beforeEncoderStages:MTLStageBlit visibilityOptions:MTL4VisibilityOptionDevice];
    copied = true;
    g.copies++; // in Metal 3's order, should two rectangles overlap
    [k copyFromBuffer:buffer
               sourceOffset:offset
          sourceBytesPerRow:row
        sourceBytesPerImage:image
                 sourceSize:size
                  toTexture:texture
           destinationSlice:slice
           destinationLevel:level
          destinationOrigin:origin];
}
- (void)setComputePipelineState:(id<MTLComputePipelineState>)state {
    using namespace granite;
    std::lock_guard<std::mutex> hold(g.lock);
    if ([self closed:"a pipeline"] || !state) return;
    [of->keep addObject:state];
    [k setComputePipelineState:state];
}
- (bool)bound:(NSUInteger)index {
    if (compute && index < granite::Bindings) return false;
    granite::fail("a binding at index " + std::to_string(index) + ".");
    return true;
}
- (void)setBytes:(const void *)bytes length:(NSUInteger)length atIndex:(NSUInteger)index {
    using namespace granite;
    std::unique_lock<std::mutex> hold(g.lock);
    if ([self closed:"setBytes"] || [self bound:index]) return;
    [of->slot.table setAddress:constants(hold, of, bytes, length) atIndex:index];
}
// Granite fills one of six small buffers on the CPU for each table update and takes the next one three updates later, with
// nothing that waits for the GPU. On its own queue that work ran at once; behind our frames it can be later than that. So a
// buffer the CPU can write is bound as a copy of what it holds now.
- (void)setBuffer:(id<MTLBuffer>)buffer offset:(NSUInteger)offset atIndex:(NSUInteger)index {
    using namespace granite;
    std::unique_lock<std::mutex> hold(g.lock);
    if ([self closed:"setBuffer"] || [self bound:index]) return;
    if (!buffer || offset >= buffer.length) {
        fail("a buffer bound past its end.");
        return;
    }
    if (buffer.storageMode == MTLStorageModePrivate) {
        use(of, buffer);
        [of->slot.table setAddress:buffer.gpuAddress + offset atIndex:index];
        return;
    }
    g.snapshots++;
    [of->slot.table setAddress:constants(hold, of, (const char *)buffer.contents + offset, buffer.length - offset) atIndex:index];
}
- (void)setTexture:(id<MTLTexture>)texture atIndex:(NSUInteger)index {
    using namespace granite;
    std::lock_guard<std::mutex> hold(g.lock);
    if ([self closed:"setTexture"] || [self bound:index]) return;
    if (!texture) {
        fail("a null texture.");
        return;
    }
    use(of, texture);
    [of->slot.table setTexture:texture.gpuResourceID atIndex:index];
}
- (void)dispatchThreadgroups:(MTLSize)groups threadsPerThreadgroup:(MTLSize)threads {
    using namespace granite;
    std::lock_guard<std::mutex> hold(g.lock);
    if ([self closed:"a dispatch"]) return;
    if (dispatched)
        [k barrierAfterEncoderStages:MTLStageDispatch
                 beforeEncoderStages:MTLStageDispatch
                   visibilityOptions:MTL4VisibilityOptionDevice];
    dispatched = true;
    g.dispatches++; // Metal 3 runs a serial encoder's dispatches in order
    [k dispatchThreadgroups:groups threadsPerThreadgroup:threads];
}
- (void)endEncoding {
    using namespace granite;
    std::lock_guard<std::mutex> hold(g.lock);
    if ([self closed:"endEncoding"]) return;
    if (MTLStages did = (copied ? MTLStageBlit : 0) | (dispatched ? MTLStageDispatch : 0))
        [k barrierAfterStages:did
            beforeQueueStages:MTLStageVertex | MTLStageFragment | MTLStageDispatch | MTLStageBlit
            visibilityOptions:MTL4VisibilityOptionDevice]; /* the frame's passes wait only for what Waits.h names */
    [k endEncoding];
    k = nil;
    of->open = nil;
}
@end

// Granite.h on made-up data. A small copy of Granite's Metal backend (the device, the ring uploader, the translation table
// generator, texture creation) sends the messages that Granite sends, in its order: once to a Metal 3 queue, where a frame on
// the same queue samples the result, and once through graniteFind() to our Metal 4 queue. The bytes are compared. The shaders
// are made up; only their bindings are Granite's.
#define BG3MFX_METAL4_TEST 1
#import <Metal/Metal.h>
#include "features/metal4-renderer/Granite.h"
#include <condition_variable>
#include <fcntl.h>
#include <sys/mman.h>
#include <thread>
#include <unistd.h>

static NSString *const Source = @R"(
#include <metal_stdlib>
using namespace metal;
struct Entry { uint index, value; }; struct Params { uint count, a, b, c; }; struct Level { uint add; uint pad[203]; };
kernel void Replace(device uint *table [[buffer(0)]], const device Entry *entries [[buffer(1)]], constant Params &p [[buffer(2)]], uint3 id [[thread_position_in_grid]]) {
    if (id.x < p.count) table[entries[id.x].index] = entries[id.x].value; }
kernel void Upsample(texture2d<uint, access::write> out [[texture(0)]], texture2d<uint, access::read> lookup [[texture(1)]], const device uint *table [[buffer(0)]], constant Level &l [[buffer(1)]], uint3 id [[thread_position_in_grid]]) {
    if (id.x >= out.get_width() || id.y >= out.get_height()) return; uint i = lookup.read(uint2(id.x % lookup.get_width(), id.y % lookup.get_height())).x; out.write(uint4(table[i] + l.add + l.pad[202], 0, 0, 0), id.xy); }
kernel void Sample(texture2d_array<float, access::read> cache [[texture(0)]], texture2d<uint, access::read> table [[texture(1)]], const device uint *a [[buffer(0)]], device uint *out [[buffer(1)]], uint3 id [[thread_position_in_grid]]) {
    uint i = id.x; float4 c = cache.read(uint2((i * 53) % 256, (i * 29) % 256), i % 3); uint4 b = uint4(c * 255 + 0.5);
    out[i] = a[i] * 2654435761u + table.read(uint2(i % 64, (i / 64) % 64), 0).x * 40503u + table.read(uint2(i % 32, (i / 32) % 32), 1).x * 7u + (b.x | b.y << 8 | b.z << 16 | b.w << 24); }
struct V { float4 p [[position]]; };
vertex V Full(uint v [[vertex_id]]) { V o; o.p = float4(float((v << 1) & 2) * 2 - 1, float(v & 2) * 2 - 1, 0, 1); return o; }
fragment float4 Show(V in [[stage_in]], texture2d_array<float> cache [[texture(0)]]) { return cache.read(uint2(in.p.xy), uint(in.p.x) % 3, 0); }
)";
constexpr int Entries = 4096, Tile = 64, Cache = 256, MaxFrames = 160;
constexpr size_t Ring = 256 << 10, TileBytes = Tile * Tile * 4, OutBytes = Entries * 4, ShownBytes = Cache * Cache * 4;
static id<MTLDevice> dev;
static id<MTLComputePipelineState> replaceState, upsampleState, sampleState;
static id<MTLRenderPipelineState> showState;
static int failures;
static void expect(bool ok, const std::string &what) {
    printf("%s  %s\n", ok ? "ok  " : "FAIL", what.c_str());
    failures += !ok;
}
static std::mutex saidLock;
static std::vector<std::string> said;
static void fatal(const std::string &what) {
    std::lock_guard<std::mutex> hold(saidLock);
    said.push_back(what);
}
static bool error(const char *part) {
    std::lock_guard<std::mutex> hold(saidLock);
    bool found = false;
    for (auto &s : said) found |= s.find(part) != s.npos;
    if (!found)
        for (auto &s : said) printf("      said: %s\n", s.c_str());
    said.clear();
    return found;
}
static bool quiet() {
    std::lock_guard<std::mutex> hold(saidLock);
    for (auto &s : said) printf("      ERROR: %s\n", s.c_str());
    return said.empty();
}

// ---- The host, as Frame.mm is: our queue, and a signal after every Metal 3 commit on BG3's queue and on a queue taken from
// Granite
static id<MTL4CommandQueue> queue4;
static id<MTLResidencySet> hostSet;
static id<MTLSharedEvent> committed;
static uint64_t committedValue;
static std::mutex commitLock;
static void *bg3Queue;
static IMP commitOriginal;
static std::atomic<int> onGranites{0}, oursCommitted{0};
static void commitNow(id<MTLCommandBuffer> self, SEL c) {
    void *q = (__bridge void *)self.commandQueue;
    const bool granites = graniteWas(q);
    if (q != bg3Queue && !granites) {
        ((void (*)(id, SEL))commitOriginal)(self, c);
        return;
    }
    onGranites += granites;
    if (graniteWas(q)) {
        graniteCommitOld(self, [&] { ((void (*)(id, SEL))commitOriginal)(self, c); });
        return;
    }
    std::lock_guard<std::mutex> hold(commitLock);
    [self encodeSignalEvent:committed value:++committedValue];
    ((void (*)(id, SEL))commitOriginal)(self, c);
}
static void waitForCommits() {
    std::lock_guard<std::mutex> hold(commitLock);
    [queue4 waitForEvent:committed value:committedValue];
    graniteWaitOld();
}
static NSMutableArray *kept; // the host's Metal 4 command buffers and allocators
static void commit4(id<MTL4CommandBuffer> cb) {
    MTL4CommitOptions *o = [MTL4CommitOptions new];
    [o addFeedbackHandler:^(id<MTL4CommitFeedback> f) {
      if (f.error) fatal(std::string("frame: ") + f.error.localizedDescription.UTF8String);
    }];
    waitForCommits();
    [queue4 commit:&cb count:1 options:o];
    oursCommitted++;
}
static bool drain4() {
    static id<MTLSharedEvent> e = [dev newSharedEvent];
    static uint64_t n;
    {
        std::lock_guard<std::mutex> hold(graniteLock());
        [queue4 signalEvent:e value:++n];
    }
    return [e waitUntilSignaledValue:n timeoutMS:30000];
}

// ---- Granite, as its code reads (build 4.1.1.7854485)
static bool reference; // the Metal 3 run
struct Device {
    void *vtable, *metal, *queue, *buffer;
};
static_assert(offsetof(Device, queue) == 0x10 && offsetof(Device, buffer) == 0x18, "");
// Granite is not compiled with ARC: what Metal returns sits in an autorelease pool, and Granite keeps the bare pointer. Here
// 'kept' is that pool, for Metal's objects only: a stand-in must live by itself.
static void *bare(id x) {
    if (![x isKindOfClass:GraniteObject.class]) {
        @synchronized(kept) {
            [kept addObject:x];
        }
    }
    return (__bridge void *)x;
}
static id<MTLCommandBuffer> createOrGet(Device *d) {
    if (!d->buffer) d->buffer = bare([(__bridge id<MTLCommandQueue>)d->queue commandBufferWithUnretainedReferences]);
    return (__bridge id)d->buffer;
}
static void submit(Device *d) {
    if (d->buffer) [(__bridge id<MTLCommandBuffer>)d->buffer commit];
    d->buffer = nullptr;
}
// The reference is Granite's work in sequence: each commit has run before the CPU goes on (Granite writes its update buffers
// again three updates later, whether or not the GPU has read them).
static void submitted(Device *d) {
    id<MTLCommandBuffer> b = (__bridge id)d->buffer;
    submit(d);
    if (reference && b) [b waitUntilCompleted];
}
struct Uploader {
    Device *d;
    void *buffer, *blit;
    id<MTLBuffer> ring;
    size_t capacity, head, tail;
    std::shared_ptr<std::atomic<int>> pending = std::make_shared<std::atomic<int>>(0);
    int stuck;
};
struct Tiled {
    id<MTLTexture> to;
    unsigned slice, level, x, y, w, h;
    const void *data;
};
static void open(Uploader *u) {
    id<MTLCommandBuffer> b = createOrGet(u->d);
    u->buffer = (__bridge void *)b;
    auto pending = u->pending;
    [b addCompletedHandler:^(id<MTLCommandBuffer>) { (*pending)--; }];
    u->blit = bare([b blitCommandEncoder]);
    if (!*u->pending) u->head = u->tail = 0;
    (*u->pending)++;
}
static void startUploading(Uploader *u) { open(u); }
static void reserve(Uploader *u, size_t size) {
    if (u->tail == u->head) {
        u->head = u->tail = 0;
        return;
    }
    if (u->tail > u->head) {
        if (u->tail - u->head > size) return;
    } else {
        if (u->capacity - u->head >= size) return;
        if (u->tail) {
            u->head = 0;
            reserve(u, size);
            return;
        }
    }
    u->stuck++;
    [(__bridge id<MTLBlitCommandEncoder>)u->blit endEncoding];
    submit(u->d);
    [(__bridge id<MTLCommandBuffer>)u->buffer waitUntilCompleted];
    open(u);
    u->head = u->tail = 0;
    reserve(u, size);
}
static void uploadRectangle(Uploader *u, const Tiled &r) {
    const size_t bytes = r.w * r.h * 4, size = (bytes + 15) & ~size_t(15);
    reserve(u, size);
    const size_t at = u->head;
    u->head += size;
    memcpy((char *)u->ring.contents + at, r.data, bytes);
    [(__bridge id<MTLBlitCommandEncoder>)u->blit copyFromBuffer:u->ring
                                                   sourceOffset:at
                                              sourceBytesPerRow:r.w * 4
                                            sourceBytesPerImage:bytes
                                                     sourceSize:MTLSizeMake(r.w, r.h, 1)
                                                      toTexture:r.to
                                               destinationSlice:r.slice
                                               destinationLevel:r.level
                                              destinationOrigin:MTLOriginMake(r.x, r.y, 0)];
}
static void uploadTiledRectangles(Uploader *u, const std::vector<Tiled> &rects) {
    startUploading(u);
    for (auto &r : rects) uploadRectangle(u, r);
    [(__bridge id<MTLBlitCommandEncoder>)u->blit endEncoding];
}
static id<MTLTexture> createTextureInternal(
    Device *d, MTLTextureDescriptor *td,
    const uint32_t *data) { // with data: its own command buffer, temporary buffers released once encoded, no wait
    td.resourceOptions = MTLResourceStorageModePrivate;
    id<MTLTexture> t = [dev newTextureWithDescriptor:td];
    if (!data) return t;
    @autoreleasepool {
        id<MTLCommandBuffer> b = [(__bridge id<MTLCommandQueue>)d->queue commandBuffer];
        id<MTLBlitCommandEncoder> blit = [b blitCommandEncoder];
        for (NSUInteger slice = 0; slice < td.arrayLength; slice++)
            for (NSUInteger mip = 0; mip < td.mipmapLevelCount; mip++) {
                const NSUInteger w = td.width >> mip, h = td.height >> mip;
                id<MTLBuffer> bytes = [dev newBufferWithBytes:data length:w * h * 4 options:0];
                [blit copyFromBuffer:bytes
                           sourceOffset:0
                      sourceBytesPerRow:w * 4
                    sourceBytesPerImage:w * h * 4
                             sourceSize:MTLSizeMake(w, h, 1)
                              toTexture:t
                       destinationSlice:slice
                       destinationLevel:mip
                      destinationOrigin:MTLOriginMake(0, 0, 0)];
                bytes = nil;
                data += w * h;
            }
        [blit endEncoding];
        [b commit];
    }
    return t;
}
struct Generator {
    id<MTLBuffer> a, update[6];
    id<MTLTexture> table, lookup, view[2];
    int index;
};
static void initialize(Generator &g, Device *d, uint32_t seed) {
    auto *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR32Uint width:64 height:64 mipmapped:NO];
    td.mipmapLevelCount = 2;
    td.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite | MTLTextureUsagePixelFormatView;
    g.table = createTextureInternal(d, td, nullptr);
    for (int i = 0; i < 2; i++)
        g.view[i] = [g.table newTextureViewWithPixelFormat:MTLPixelFormatR32Uint
                                               textureType:MTLTextureType2D
                                                    levels:NSMakeRange(i, 1)
                                                    slices:NSMakeRange(0, 1)];
    // buffer A: BG3's CreateBufferInternal. A private buffer, filled from a staging buffer on BG3's own Metal 3 queue, with no
    // wait
    g.a = [dev newBufferWithLength:Entries * 4 options:MTLResourceStorageModePrivate];
    id<MTLBuffer> staging = [dev newBufferWithLength:Entries * 4 options:MTLResourceStorageModeShared];
    memset(staging.contents, 0xff, Entries * 4);
    id<MTLCommandBuffer> b = [(__bridge id<MTLCommandQueue>)bg3Queue commandBuffer];
    id<MTLBlitCommandEncoder> blit = [b blitCommandEncoder];
    [blit copyFromBuffer:staging sourceOffset:0 toBuffer:g.a destinationOffset:0 size:Entries * 4];
    [blit endEncoding];
    [b commit];
    if (reference) [b waitUntilCompleted]; // two Metal 3 queues have no order: the reference is made to have ours
    std::vector<uint32_t> look(64 * 64);
    for (auto &x : look) x = (seed = seed * 1664525 + 1013904223) >> 8 & (Entries - 1);
    td.mipmapLevelCount = 1;
    td.usage = MTLTextureUsageShaderRead | MTLTextureUsagePixelFormatView;
    g.lookup = createTextureInternal(d, td, look.data());
    for (auto &u : g.update) u = [dev newBufferWithLength:0x4000 options:0x11];
    g.index = 0;
}
static void gpuReplace(Generator &g, id<MTLComputeCommandEncoder> k, const std::vector<uint32_t> &pairs) {
    if (pairs.empty()) return;
    uint32_t params[4] = {uint32_t(pairs.size() / 2)};
    [k setComputePipelineState:replaceState];
    [k setBytes:params length:16 atIndex:2];
    memcpy(g.update[g.index].contents, pairs.data(), pairs.size() * 4);
    [g.update[g.index] didModifyRange:NSMakeRange(0, pairs.size() * 4)];
    [k setBuffer:g.update[g.index] offset:0 atIndex:1];
    [k setBuffer:g.a offset:0 atIndex:0];
    [k dispatchThreadgroups:MTLSizeMake((params[0] + 255) >> 8, 1, 1) threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];
}
static void gpuUpsample(Generator &g, id<MTLComputeCommandEncoder> k, uint32_t add) {
    for (int level = 1; level >= 0; level--) {
        uint32_t data[204] = {add + level};
        data[203] = add * 3;
        [k setComputePipelineState:upsampleState];
        [k setTexture:g.lookup atIndex:1];
        [k setBytes:data length:0x330 atIndex:1];
        [k setBuffer:g.a offset:0 atIndex:0];
        [k setTexture:g.view[level] atIndex:0];
        const NSUInteger n = ((64u >> level) + 31) / 32;
        [k dispatchThreadgroups:MTLSizeMake(n, n, 1) threadsPerThreadgroup:MTLSizeMake(32, 32, 1)];
    }
}
static void update(Generator &g, Device *d, const std::vector<std::vector<uint32_t>> &evicted, const std::vector<uint32_t> &added,
                   uint32_t add) {
    id<MTLComputeCommandEncoder> k = [createOrGet(d) computeCommandEncoderWithDispatchType:MTLDispatchTypeSerial];
    for (auto &e : evicted) gpuReplace(g, k, e);
    g.index = (g.index + 1) % 6;
    gpuReplace(g, k, added);
    g.index = (g.index + 1) % 6;
    gpuUpsample(g, k, add);
    [k endEncoding];
}

// ---- One run
struct World {
    Device *d;
    Uploader up{};
    Generator g{};
    id<MTLTexture> cache, target;
    id<MTLBuffer> out, shown;
    id<MTL4ArgumentTable> ft, ct;
    uint32_t seed = 12345;
    int frames = 0, round = 0;
    std::vector<std::vector<uint8_t>> tiles;
    uint32_t rnd() { return (seed = seed * 1664525 + 1013904223) >> 8; }
};
static const void *tile(World &w) {
    w.tiles.emplace_back(TileBytes);
    for (auto &b : w.tiles.back()) b = uint8_t(w.rnd());
    return w.tiles.back().data();
}
static void make(World &w, Device *d) {
    w.d = d;
    w.up.d = d;
    w.up.ring = [dev newBufferWithLength:Ring options:0];
    w.up.capacity = Ring;
    auto *cd = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                  width:Cache
                                                                 height:Cache
                                                              mipmapped:NO];
    cd.textureType = MTLTextureType2DArray;
    cd.arrayLength = 3;
    cd.usage = MTLTextureUsageShaderRead | MTLTextureUsagePixelFormatView;
    w.cache = createTextureInternal(d, cd, nullptr);
    auto *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                  width:Cache
                                                                 height:Cache
                                                              mipmapped:NO];
    td.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    td.storageMode = MTLStorageModePrivate;
    w.target = [dev newTextureWithDescriptor:td];
    w.out = [dev newBufferWithLength:OutBytes * MaxFrames options:MTLResourceStorageModeShared];
    w.shown = [dev newBufferWithLength:ShownBytes * MaxFrames options:MTLResourceStorageModeShared];
}
// The frame: a pass that draws from the cache and a compute pass that reads cache, table and buffer A, committed right after
// Granite's commit, with no CPU wait.
static void frame3(World &w) {
    const int n = w.frames++;
    id<MTLCommandBuffer> b = [(__bridge id<MTLCommandQueue>)w.d->queue commandBuffer];
    auto *rd = [MTLRenderPassDescriptor new];
    rd.colorAttachments[0].texture = w.target;
    rd.colorAttachments[0].loadAction = MTLLoadActionDontCare;
    rd.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLRenderCommandEncoder> e = [b renderCommandEncoderWithDescriptor:rd];
    [e setRenderPipelineState:showState];
    [e setFragmentTexture:w.cache atIndex:0];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [e endEncoding];
    id<MTLComputeCommandEncoder> k = [b computeCommandEncoder];
    [k setComputePipelineState:sampleState];
    [k setTexture:w.cache atIndex:0];
    [k setTexture:w.g.table atIndex:1];
    [k setBuffer:w.g.a offset:0 atIndex:0];
    [k setBuffer:w.out offset:n * OutBytes atIndex:1];
    [k dispatchThreadgroups:MTLSizeMake(Entries / 256, 1, 1) threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];
    [k endEncoding];
    id<MTLBlitCommandEncoder> blit = [b blitCommandEncoder];
    [blit copyFromTexture:w.target
                     sourceSlice:0
                     sourceLevel:0
                    sourceOrigin:MTLOriginMake(0, 0, 0)
                      sourceSize:MTLSizeMake(Cache, Cache, 1)
                        toBuffer:w.shown
               destinationOffset:n * ShownBytes
          destinationBytesPerRow:Cache * 4
        destinationBytesPerImage:ShownBytes];
    [blit endEncoding];
    [b commit];
}
static void frame4(World &w) {
    const int n = w.frames++;
    const MTLStages All = MTLStageFragment | MTLStageDispatch | MTLStageBlit,
                    Work = MTLStageDispatch | MTLStageBlit; // the masks of Frame.mm's strict order
    std::lock_guard<std::mutex> hold(graniteLock());
    id<MTL4CommandBuffer> b = [dev newCommandBuffer];
    id<MTL4CommandAllocator> a = [dev newCommandAllocator];
    @synchronized(kept) {
        [kept addObject:b];
        [kept addObject:a];
    }
    [b beginCommandBufferWithAllocator:a];
    auto *rd = [MTL4RenderPassDescriptor new];
    rd.colorAttachments[0].texture = w.target;
    rd.colorAttachments[0].loadAction = MTLLoadActionDontCare;
    rd.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTL4RenderCommandEncoder> e = [b renderCommandEncoderWithDescriptor:rd];
    [e barrierAfterQueueStages:All beforeStages:MTLStageVertex | MTLStageFragment visibilityOptions:MTL4VisibilityOptionDevice];
    [e setViewport:MTLViewport{0, 0, Cache, Cache, 0, 1}];
    [e setScissorRect:MTLScissorRect{0, 0, Cache, Cache}];
    [e setRenderPipelineState:showState];
    [w.ft setTexture:w.cache.gpuResourceID atIndex:0];
    [e setArgumentTable:w.ft atStages:MTLRenderStageFragment];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [e endEncoding];
    id<MTL4ComputeCommandEncoder> k = [b computeCommandEncoder];
    [k barrierAfterQueueStages:All | MTLStageVertex beforeStages:Work visibilityOptions:MTL4VisibilityOptionDevice];
    [k setComputePipelineState:sampleState];
    [w.ct setTexture:w.cache.gpuResourceID atIndex:0];
    [w.ct setTexture:w.g.table.gpuResourceID atIndex:1];
    [w.ct setAddress:w.g.a.gpuAddress atIndex:0];
    [w.ct setAddress:w.out.gpuAddress + n * OutBytes atIndex:1];
    [k setArgumentTable:w.ct];
    [k dispatchThreadgroups:MTLSizeMake(Entries / 256, 1, 1) threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];
    [k copyFromTexture:w.target
                     sourceSlice:0
                     sourceLevel:0
                    sourceOrigin:MTLOriginMake(0, 0, 0)
                      sourceSize:MTLSizeMake(Cache, Cache, 1)
                        toBuffer:w.shown
               destinationOffset:n * ShownBytes
          destinationBytesPerRow:Cache * 4
        destinationBytesPerImage:ShownBytes];
    [k endEncoding];
    [b endCommandBuffer];
    commit4(b);
}
static void frame(World &w) {
    if (reference)
        frame3(w);
    else
        frame4(w);
}
// What Granite does in one Tick: tiles to the cache (now and then two to one place), evicted and added table entries (the same
// entries, so the order of the dispatches shows), the upsample.
static void work(World &w, int tiles) {
    const int i = w.round++;
    std::vector<Tiled> rects;
    for (int t = 0; t < tiles; t++) {
        const uint32_t r = w.rnd();
        rects.push_back({w.cache, r % 3, 0, (r >> 2 & 3) * Tile, (r >> 4 & 3) * Tile, Tile, Tile, tile(w)});
        if (i % 3 == 0 && t == 1) rects.back().slice = rects[0].slice, rects.back().x = rects[0].x, rects.back().y = rects[0].y;
    }
    uploadTiledRectangles(&w.up, rects);
    const uint32_t start = w.rnd() % Entries, step = (w.rnd() % 64) * 2 + 1, count = 100 + w.rnd() % 400;
    auto pairs = [&](uint32_t n, bool evict) {
        std::vector<uint32_t> p;
        for (uint32_t j = 0; j < n; j++)
            p.push_back((start + j * step) % Entries), p.push_back(evict ? 0xffffffffu : uint32_t(i) << 16 | j);
        return p;
    };
    update(w.g, w.d, {pairs(count, true)}, pairs(count, false), i * 8);
}
static std::vector<uint8_t> readBack(World &w) {
    id<MTLCommandQueue> q = [dev newCommandQueue];
    id<MTLCommandBuffer> b = [q commandBuffer];
    id<MTLBlitCommandEncoder> blit = [b blitCommandEncoder];
    std::vector<id<MTLBuffer>> parts{w.out, w.shown};
    auto texture = [&](id<MTLTexture> t, NSUInteger slice, NSUInteger level) {
        const NSUInteger x = t.width >> level, y = t.height >> level;
        id<MTLBuffer> to = [dev newBufferWithLength:x * y * 4 options:MTLResourceStorageModeShared];
        [blit copyFromTexture:t
                         sourceSlice:slice
                         sourceLevel:level
                        sourceOrigin:MTLOriginMake(0, 0, 0)
                          sourceSize:MTLSizeMake(x, y, 1)
                            toBuffer:to
                   destinationOffset:0
              destinationBytesPerRow:x * 4
            destinationBytesPerImage:x * y * 4];
        parts.push_back(to);
    };
    id<MTLBuffer> a = [dev newBufferWithLength:Entries * 4 options:MTLResourceStorageModeShared];
    [blit copyFromBuffer:w.g.a sourceOffset:0 toBuffer:a destinationOffset:0 size:Entries * 4];
    parts.push_back(a);
    for (int s = 0; s < 3; s++) texture(w.cache, s, 0);
    texture(w.g.table, 0, 0);
    texture(w.g.table, 0, 1);
    texture(w.g.lookup, 0, 0);
    [blit endEncoding];
    [b commit];
    [b waitUntilCompleted];
    std::vector<uint8_t> v;
    for (id<MTLBuffer> p : parts) v.insert(v.end(), (uint8_t *)p.contents, (uint8_t *)p.contents + p.length);
    return v;
}

@interface Gone : NSObject {
@public
    std::atomic<int> *count;
}
@end
@implementation Gone
- (void)dealloc {
    (*count)++;
}
@end
static void watch(id x, std::atomic<int> *count) {
    Gone *g = [Gone new];
    g->count = count;
    static char key;
    objc_setAssociatedObject(x, &key, g, OBJC_ASSOCIATION_RETAIN);
}

struct Result {
    std::vector<uint8_t> bytes;
    int stuck = 0, frames = 0;
};
// 'take' is called where our renderer sets itself up: after Granite has committed work on its own queue and while it holds an
// open command buffer.
static Result run(Device *d, void (^take)(void), std::atomic<int> *gone) {
    Result r;
    World w;
    @autoreleasepool {
        make(w, d);
        if (!reference) {
            for (id<MTLAllocation> x : std::vector<id<MTLAllocation>>{w.cache, w.target, w.out, w.shown})
                [hostSet addAllocation:x];
            auto *ad = [MTL4ArgumentTableDescriptor new];
            ad.maxBufferBindCount = 2;
            ad.maxTextureBindCount = 2;
            ad.initializeBindings = YES;
            w.ft = [dev newArgumentTableWithDescriptor:ad error:nil];
            w.ct = [dev newArgumentTableWithDescriptor:ad error:nil];
        }
        // 1. Before setup: a tile set is opened and prefetched on Granite's Metal 3 queue, and more work is left in the device's
        // buffer
        initialize(w.g, d, 99);
        if (!reference) {
            [hostSet addAllocation:w.g.table];
            [hostSet addAllocation:w.g.a];
            [hostSet commit];
            id<MTLCommandBuffer> fill = [(__bridge id<MTLCommandQueue>)bg3Queue commandBuffer];
            [fill commit];
            [fill waitUntilCompleted];
        }
        work(w, 4);
        submitted(d);
        work(w, 3);
        take();
        {
            id<MTLCommandBuffer> open = (__bridge id)d->buffer;
            submitted(d);
            [open waitUntilCompleted];
        }
        frame(w);
        // 2. Frames: Tick, SubmitCommandBuffer, and the frame that first samples what was written
        for (int i = 0; i < 24; i++) {
            work(w, 3 + i % 4);
            submitted(d);
            frame(w);
        }
        // 2b. The GPU falls behind by six frames (ours: the queue is held back): Granite has written its update buffers twice
        // over before the GPU reads them
        {
            id<MTLSharedEvent> gate = [dev newSharedEvent];
            if (!reference) {
                expect(drain4(), "the queue is idle before it is held back");
                std::lock_guard<std::mutex> hold(graniteLock());
                [queue4 waitForEvent:gate value:1];
            }
            for (int i = 0; i < 6; i++) {
                work(w, 2);
                submitted(d);
                frame(w);
            }
            gate.signaledValue = 1;
        }
        // 3. More tiles in one flush than the ring holds: Reserve commits, waits for the GPU and writes the ring anew
        const int before = w.up.stuck;
        work(w, 40);
        submitted(d);
        frame(w);
        r.stuck = w.up.stuck - before;
        // 4. A second tile set: textures made with data, used once, and destroyed while their command buffer is in flight
        {
            Generator g2{};
            initialize(g2, d, 7);
            auto *cd = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                          width:Tile
                                                                         height:Tile
                                                                      mipmapped:NO];
            cd.usage = MTLTextureUsageShaderRead | MTLTextureUsagePixelFormatView;
            id<MTLTexture> small = createTextureInternal(d, cd, nullptr);
            uploadTiledRectangles(&w.up, {{small, 0, 0, 0, 0, Tile, Tile, tile(w)}});
            std::vector<uint32_t> p;
            for (uint32_t j = 0; j < 300; j++) p.push_back(j * 5 % Entries), p.push_back(j);
            update(g2, d, {p}, p, 1);
            for (id x : std::vector<id>{g2.a, g2.table, g2.lookup, g2.view[0], g2.view[1], small}) watch(x, gone);
            submitted(d);
            if (reference) {
                @synchronized(kept) {
                    for (id x : std::vector<id>{g2.a, g2.table, g2.lookup, g2.view[0], g2.view[1], small}) [kept addObject:x];
                }
            }
        } // Metal 3 keeps nothing alive for an unretained buffer; the reference holds them itself
        const int goneAtOnce = gone->load();
        if (!reference)
            expect(goneAtOnce == 0, "what Granite destroys right after its commit stays alive (6 textures, views and buffers "
                                    "watched; update buffers are bound as copies and need not)");
        frame(w);
        // 5. Two threads: the render thread ticks, submits and draws; a loader prefetches and either submits
        // (OpenVirtualTextureFile) or leaves its work in the device's
        //    buffer for the next submit (PrefetchOneImmediately). Granite's critical section is the turn. A third thread commits
        //    frames of its own to our queue all the while.
        {
            std::mutex m;
            std::condition_variable cv;
            int turn = 0;
            std::atomic<bool> stop{false};
            auto thread = [&](int me) {
                for (int n = 0; n < 40; n++) {
                    std::unique_lock<std::mutex> hold(m);
                    cv.wait(hold, [&] { return turn % 2 == me; });
                    @autoreleasepool {
                        if (me == 0) {
                            work(w, 2);
                            submitted(d);
                            frame(w);
                        } else {
                            work(w, 1 + n % 3);
                            if (n % 3) submitted(d);
                        }
                    }
                    turn++;
                    cv.notify_all();
                }
            };
            std::thread noise([&] {
                while (!reference && !stop) {
                    @autoreleasepool {
                        std::lock_guard<std::mutex> hold(graniteLock());
                        id<MTL4CommandBuffer> b = [dev newCommandBuffer];
                        id<MTL4CommandAllocator> a = [dev newCommandAllocator];
                        @synchronized(kept) {
                            [kept addObject:b];
                            [kept addObject:a];
                        }
                        [b beginCommandBufferWithAllocator:a];
                        id<MTL4ComputeCommandEncoder> k = [b computeCommandEncoder];
                        [k barrierAfterQueueStages:MTLStageFragment | MTLStageDispatch | MTLStageBlit | MTLStageVertex
                                      beforeStages:MTLStageDispatch | MTLStageBlit
                                 visibilityOptions:MTL4VisibilityOptionDevice];
                        [k endEncoding];
                        [b endCommandBuffer];
                        commit4(b);
                    }
                    usleep(300);
                }
            });
            std::thread render(thread, 0), loader(thread, 1);
            render.join();
            loader.join();
            stop = true;
            noise.join();
            submitted(d);
            frame(w);
        }
        if (reference) {
            id<MTLCommandBuffer> b = [(__bridge id<MTLCommandQueue>)d->queue commandBuffer];
            [b commit];
            [b waitUntilCompleted];
        } else
            expect(drain4(), "the queue finishes all of it");
        r.frames = w.frames;
        r.stuck += 0;
        r.bytes = readBack(w);
        printf("      %s: %d Granite ticks, %d frames, ring stuck %d times in all (%d in the full flush)\n",
               reference ? "Metal 3" : "Metal 4", w.round, w.frames, w.up.stuck, r.stuck);
    }
    return r;
}

int main() {
    @autoreleasepool {
        setvbuf(stdout, nullptr, _IOLBF, 0);
        dev = MTLCreateSystemDefaultDevice();
        kept = [NSMutableArray array];
        NSError *e = nil;
        id<MTLLibrary> lib = [dev newLibraryWithSource:Source options:nil error:&e];
        if (!lib) {
            printf("%s\n", e.description.UTF8String);
            return 1;
        }
        replaceState = [dev newComputePipelineStateWithFunction:[lib newFunctionWithName:@"Replace"] error:&e];
        upsampleState = [dev newComputePipelineStateWithFunction:[lib newFunctionWithName:@"Upsample"] error:&e];
        sampleState = [dev newComputePipelineStateWithFunction:[lib newFunctionWithName:@"Sample"] error:&e];
        auto *pd = [MTLRenderPipelineDescriptor new];
        pd.vertexFunction = [lib newFunctionWithName:@"Full"];
        pd.fragmentFunction = [lib newFunctionWithName:@"Show"];
        pd.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
        showState = [dev newRenderPipelineStateWithDescriptor:pd error:&e];
        if (!replaceState || !upsampleState || !sampleState || !showState) {
            printf("pipelines: %s\n", e.description.UTF8String);
            return 1;
        }
        id<MTLCommandQueue> bg3 = [dev newCommandQueue];
        bg3Queue = (__bridge void *)bg3;
        queue4 = [dev newMTL4CommandQueue];
        committed = [dev newSharedEvent];
        hostSet = [dev newResidencySetWithDescriptor:[MTLResidencySetDescriptor new] error:&e];
        [queue4 addResidencySet:hostSet];
        {
            Class c = object_getClass([bg3 commandBuffer]);
            Method m = class_getInstanceMethod(c, @selector(commit));
            commitOriginal = method_getImplementation(m);
            method_setImplementation(m, (IMP)commitNow);
        } // as Frame.mm's hookMetal3

        printf("-- the same messages on a Metal 3 queue\n");
        reference = true;
        id<MTLCommandQueue> q3 = [dev newCommandQueueWithMaxCommandBufferCount:512];
        Device d3{nullptr, (__bridge void *)dev, (__bridge void *)q3, nullptr};
        std::atomic<int> gone3{0};
        Result r3 = run(&d3, ^{}, &gone3);
        @synchronized(kept) {
            [kept removeAllObjects];
        }
        reference = false;

        printf("-- through graniteFind() to our Metal 4 queue\n");
        // Memory laid out as the game's image is where graniteFind() looks: the manager behind [0x108af4120] + 0x1d8, its device
        // at + 0xc0, and the code it checks, read from the build's executable.
        const uintptr_t lo = 0x100000000, hi = 0x108b00000;
        uint8_t *image = (uint8_t *)mmap(nullptr, hi - lo, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0);
        const intptr_t slide = intptr_t(image) - intptr_t(lo);
        auto at = [&](uintptr_t a) { return (uint8_t *)(a + slide); };
        // The code that the check reads: BG3's own, from a local copy of the arm64 executable if there is one.
        const char *binary = getenv("BG3MFX_TEST_EXECUTABLE") ?: "build/analysis/bg3-7854485-diff/new.arm64";
        int file = open(binary, O_RDONLY);
        bool code = file >= 0;
        BG3MFXBuild::Select(BG3MFXBuild::Builds[0]);
        for (auto &c : BG3MFXBuild::Active().Metal4Renderer.Granite)
            code = code && pread(file, at(c.address), c.words * 4, c.address - lo) == ssize_t(c.words * 4);
        if (file >= 0) close(file);
        static uint8_t root[0x200], manager[0x100];
        id<MTLCommandQueue> granites = [dev newCommandQueueWithMaxCommandBufferCount:512];
        static Device d4{at(0x1085dc150), (__bridge void *)dev, (__bridge void *)granites, nullptr};
        *(void **)manager = at(0x1087b9960);
        graniteStart({queue4, fatal, waitForCommits});
        std::atomic<int> gone4{0};
        __block bool found = false;
        const int oursBefore = oursCommitted;
        Result r4 = run(
            &d4,
            ^{ // our renderer's setup, in the middle of Granite's work
              if (!code) {
                  printf("      %s is not there: the code check is not run, and graniteTake() is called directly\n", binary);
                  graniteTake(&d4.queue);
                  found = true;
                  return;
              }
              graniteFind(slide);
              bool none = d4.queue == (__bridge void *)granites && quiet();
              *(void **)at(0x108af4120) = root;
              graniteFind(slide);
              none = none && d4.queue == (__bridge void *)granites && quiet();
              expect(none, "graniteFind() does nothing while there is no manager");
              *(void **)(root + 0x1d8) = manager;
              graniteFind(slide);
              expect(d4.queue == (__bridge void *)granites && quiet(), "nor while the manager has no device");
              *(void **)(manager + 0xc0) = &d4;
              at(0x1001659e0)[0] ^= 4;
              graniteFind(slide);
              expect(d4.queue == (__bridge void *)granites && error("the code at 1001659bc is not the supported build"),
                     "one changed bit in CreateOrGetCommandBuffer is an error, and the queue is left alone");
              at(0x1001659e0)[0] ^= 4;
              d4.vtable = at(0x1085dc158);
              graniteFind(slide);
              expect(d4.queue == (__bridge void *)granites && error("is not Graphine::Granite::Metal::MTLDevice"),
                     "so is a device of another class");
              d4.vtable = at(0x1085dc150);
              void *open = d4.buffer;
              graniteFind(slide);
              found = d4.queue == (__bridge void *)granite::g.queue && d4.buffer == open && open && granite::g.taken == 1;
              graniteFind(slide);
              expect(
                  found && granite::g.taken == 1 && quiet(),
                  "with the build's own code bytes the queue is taken, once; the open Metal 3 command buffer stays the device's");
            },
            &gone4);
        expect(quiet(), "no error in the whole run");
        size_t different = 0;
        for (size_t i = 0; i < std::min(r3.bytes.size(), r4.bytes.size()); i++) different += r3.bytes[i] != r4.bytes[i];
        uint32_t sum = 0;
        for (auto b : r3.bytes) sum = sum * 31 + b;
        size_t marks = 0;
        for (size_t i = 0; i + 4 <= r3.bytes.size(); i += 4) marks += r3.bytes[i] || r3.bytes[i + 1];
        printf("      %zu bytes compared, %zu differ, checksum %08x, %zu of %zu words not zero\n", r3.bytes.size(), different,
               sum, marks, r3.bytes.size() / 4);
        expect(r3.bytes.size() == r4.bytes.size() && !different && marks > r3.bytes.size() / 32,
               "every frame's samples (" + std::to_string(r4.frames) +
                   " frames: a draw from the cache, a compute pass over cache, table and buffer A), the cache, buffer A and the "
                   "table are the same bytes as on Metal 3");
        expect(r3.stuck >= 2 && r4.stuck >= 2 && granite::g.waits >= uint64_t(r4.stuck),
               "the full ring made Granite wait for the GPU, through our event (" + std::to_string(granite::g.waits.load()) +
                   " waits)");
        expect(onGranites == 2, "Granite's own queue carried the empty buffer of the take and the one that was open, both "
                                "signalled, and nothing after (" +
                                    std::to_string(onGranites.load()) + " commits)");
        expect(oursCommitted - oursBefore > r4.frames, "frames from a third thread went to the queue in between (" +
                                                           std::to_string(oursCommitted - oursBefore - r4.frames) + ")");
        {
            std::lock_guard<std::mutex> hold(graniteLock());
            granite::collect();
        }
        expect(granite::g.flying.empty() && granite::g.spare.size() >= 1 && granite::g.spare.size() <= 8,
               "command buffers and allocators went back to the pool (" + std::to_string(granite::g.spare.size()) + " in it)");
        expect(gone4 == 6 && granite::g.released >= 6, "and what Granite destroyed was let go once the GPU was done and " +
                                                           std::to_string(granite::Grace) + " more commits had gone by (" +
                                                           std::to_string(gone4.load()) + " of 6; " +
                                                           std::to_string(granite::g.released.load()) + " released, " +
                                                           std::to_string(granite::g.held.size()) + " held)");

        printf("-- errors\n");
        World w;
        make(w, &d4);
        id q = (__bridge id)d4.queue;
        {
            __block int ran = 0;
            id<MTLCommandBuffer> b = [q commandBuffer];
            [b addCompletedHandler:^(id<MTLCommandBuffer>) { ran++; }];
            [b blitCommandEncoder];
            [b commit];
            const bool told = error("a commit with an encoder still open");
            [b waitUntilCompleted];
            expect(told && ran == 1 && quiet(), "a commit with an encoder open is an error, but its handler runs");
        }
        {
            [q commandBufferWithDescriptor:[MTLCommandBufferDescriptor new]];
            expect(error("GraniteQueue does not know: commandBufferWithDescriptor:"),
                   "a selector the queue stand-in does not know");
            id<MTLCommandBuffer> b = createOrGet(&d4);
            [b presentDrawable:(id)b];
            expect(error("GraniteBuffer does not know: presentDrawable:"), "one the command buffer does not know");
            id<MTLBlitCommandEncoder> blit = [b blitCommandEncoder];
            [blit generateMipmapsForTexture:w.cache];
            expect(error("GraniteEncoder does not know: generateMipmapsForTexture:"), "one the encoder does not know");
            id other = [b computeCommandEncoderWithDispatchType:MTLDispatchTypeSerial];
            expect(!other && error("an encoder while another is open"), "a second encoder while one is open");
            [b waitUntilCompleted];
            expect(error("a wait for a command buffer that was not committed"), "a wait for a buffer that was not committed");
            [(id<MTLComputeCommandEncoder>)blit setBuffer:w.out offset:0 atIndex:0];
            expect(error("a binding at index 0"), "a binding on a blit encoder");
            [blit endEncoding];
            id<MTLComputeCommandEncoder> k = [b computeCommandEncoderWithDispatchType:MTLDispatchTypeSerial];
            [k setBuffer:w.out offset:0 atIndex:4];
            expect(error("a binding at index 4"), "a binding past the table");
            [k endEncoding];
            [k endEncoding];
            expect(error("endEncoding on an encoder that has ended"), "a call to an encoder that has ended");
            __block int ran = 0;
            [b addCompletedHandler:^(id<MTLCommandBuffer>) { ran++; }];
            submit(&d4);
            [b waitUntilCompleted];
            [b commit];
            expect(ran == 1 && error("a second commit"),
                   "a second commit; the handler of the first ran once, before the wait returned");
            id<MTLCommandBuffer> empty = createOrGet(&d4);
            [empty addCompletedHandler:^(id<MTLCommandBuffer>) { ran++; }];
            submit(&d4);
            [empty waitUntilCompleted];
            expect(ran == 2 && quiet(), "a command buffer with nothing encoded is committed and completes");
        }
        { // the GPU does not finish: the wait in Reserve ends in an error after the time limit
            id<MTLSharedEvent> gate = [dev newSharedEvent];
            {
                std::lock_guard<std::mutex> hold(graniteLock());
                [queue4 waitForEvent:gate value:1];
            }
            granite::g.limitMs = 300;
            const uint64_t waits = granite::g.waits;
            std::vector<Tiled> rects;
            for (int t = 0; t < 20; t++) rects.push_back({w.cache, 0, 0, 0, 0, Tile, Tile, tile(w)});
            const double t0 = CFAbsoluteTimeGetCurrent();
            uploadTiledRectangles(&w.up, rects);
            const double took = CFAbsoluteTimeGetCurrent() - t0;
            submit(&d4);
            expect(w.up.stuck == 1 && took > 0.25 && took < 3 &&
                       error("the GPU has not finished Granite's uploads (its ring is full) for 300 ms"),
                   "a GPU that does not finish is an error after the time limit (300 ms here, 5000 in the game)");
            gate.signaledValue = 1;
            granite::g.limitMs = 5000;
            expect(drain4() && granite::g.waits == waits && quiet(), "and the queue runs on once it does");
        }
        { // constants: more than the ring holds while the GPU is busy waits; more than it holds in one command buffer is an error
            id<MTLSharedEvent> gate = [dev newSharedEvent];
            {
                std::lock_guard<std::mutex> hold(graniteLock());
                [queue4 waitForEvent:gate value:1];
            }
            std::thread later([&] {
                usleep(150000);
                gate.signaledValue = 1;
            });
            const uint64_t waits = granite::g.waits;
            uint32_t data[204] = {};
            for (int n = 0; n < 6; n++) {
                id<MTLComputeCommandEncoder> k = [createOrGet(&d4) computeCommandEncoderWithDispatchType:MTLDispatchTypeSerial];
                [k setComputePipelineState:upsampleState];
                for (int i = 0; i < 1200; i++) [k setBytes:data length:0x330 atIndex:1];
                [k endEncoding];
                submit(&d4);
            }
            later.join();
            expect(quiet() && granite::g.waits > waits,
                   "a full constants ring waits for the GPU, which is held back for 150 ms (" +
                       std::to_string(granite::g.waits - waits) + " waits for 6 buffers of 1200 blocks)");
            id<MTLComputeCommandEncoder> k = [createOrGet(&d4) computeCommandEncoderWithDispatchType:MTLDispatchTypeSerial];
            for (int i = 0; i < 5200; i++) [k setBytes:data length:0x330 atIndex:1];
            expect(error("one command buffer sets more constants than the ring holds"),
                   "one command buffer with more constants than the ring is an error");
            [k endEncoding];
            submit(&d4);
        }
        { // BG3's own Metal 3 queue is behind: buffer A's first contents, which BG3 uploads there, still reach the GPU before
          // Granite's dispatch that writes into it
            id<MTLSharedEvent> gate = [dev newSharedEvent];
            id<MTLCommandBuffer> b = [(__bridge id<MTLCommandQueue>)bg3Queue commandBuffer];
            [b encodeWaitForEvent:gate value:1];
            [b commit];
            Generator g{};
            initialize(g, &d4, 5);
            std::vector<uint32_t> p;
            for (uint32_t j = 0; j < 500; j++) p.push_back(j * 3), p.push_back(j + 1);
            update(g, &d4, {}, p, 0);
            submit(&d4);
            usleep(100000);
            gate.signaledValue = 1;
            bool done = drain4();
            id<MTLBuffer> a = [dev newBufferWithLength:Entries * 4 options:MTLResourceStorageModeShared];
            id<MTLCommandBuffer> r = [[dev newCommandQueue] commandBuffer];
            id<MTLBlitCommandEncoder> blit = [r blitCommandEncoder];
            [blit copyFromBuffer:g.a sourceOffset:0 toBuffer:a destinationOffset:0 size:Entries * 4];
            [blit endEncoding];
            [r commit];
            [r waitUntilCompleted];
            int wrong = 0;
            for (uint32_t i = 0; i < Entries; i++)
                wrong += ((uint32_t *)a.contents)[i] != (i % 3 == 0 && i < 1500 ? i / 3 + 1 : 0xffffffffu);
            expect(done && !wrong && quiet(),
                   "Granite's commit waits for what BG3 committed on its Metal 3 queue, here held back for 100 ms (" +
                       std::to_string(wrong) + " wrong entries of buffer A)");
        }
        { // a frame that BG3 draws itself, on Metal 3: the host waits for Granite's work first
            id<MTLSharedEvent> gate = [dev newSharedEvent];
            {
                std::lock_guard<std::mutex> hold(graniteLock());
                [queue4 waitForEvent:gate value:1];
            }
            World v;
            make(v, &d4);
            uploadTiledRectangles(&v.up, {{v.cache, 1, 0, 0, 0, Tile, Tile, tile(v)}});
            submit(&d4);
            std::thread later([&] {
                usleep(100000);
                gate.signaledValue = 1;
            });
            const double t0 = CFAbsoluteTimeGetCurrent();
            graniteFinish();
            const double took = CFAbsoluteTimeGetCurrent() - t0;
            bool empty;
            {
                std::lock_guard<std::mutex> hold(graniteLock());
                granite::collect();
                empty = granite::g.flying.empty();
            }
            later.join();
            const double t1 = CFAbsoluteTimeGetCurrent();
            graniteFinish();
            expect(took > 0.08 && empty && CFAbsoluteTimeGetCurrent() - t1 < 0.05 && quiet(),
                   "graniteFinish() returns when the GPU has run Granite's commits (held back for 100 ms), and at once when "
                   "there are none");
        }
        { // our queue waits for BG3's frame buffer, which the render thread commits later (a frame that is not alone)
            id<MTLSharedEvent> gate = [dev newSharedEvent];
            World v;
            make(v, &d4);
            auto one = [&] {
                uploadTiledRectangles(&v.up, {{v.cache, 1, 0, 0, 0, Tile, Tile, tile(v)}});
                submit(&d4);
            };
            one();
            const uint64_t ahead = granite::g.committed;
            {
                std::lock_guard<std::mutex> hold(graniteLock());
                [queue4 waitForEvent:gate value:1];
                graniteBehind();
            }
            one();
            double t0 = CFAbsoluteTimeGetCurrent();
            graniteFinish();
            expect(CFAbsoluteTimeGetCurrent() - t0 < 1 && granite::g.done.signaledValue == ahead && quiet(),
                   "graniteFinish() waits for what is ahead of BG3's frame buffer, and not for what is behind it");
            std::vector<Tiled> rects;
            for (int t = 0; t < 20; t++) rects.push_back({v.cache, 0, 0, 0, 0, Tile, Tile, tile(v)});
            t0 = CFAbsoluteTimeGetCurrent();
            uploadTiledRectangles(&v.up, rects);
            submit(&d4);
            expect(CFAbsoluteTimeGetCurrent() - t0 < 1 && error("while our queue waits for BG3's frame buffer"),
                   "a full ring there is an error at once, with its reason");
            gate.signaledValue = 1;
            graniteAhead();
            graniteFinish();
            expect(granite::g.done.signaledValue == granite::g.committed && quiet(),
                   "once that buffer is committed all of it is waited for");
        }
        { // a commit on Granite's old queue does not stand for BG3's earlier ones
            id<MTLSharedEvent> gate = [dev newSharedEvent], ran = [dev newSharedEvent];
            id<MTLCommandBuffer> b = [(__bridge id<MTLCommandQueue>)bg3Queue commandBuffer];
            [b encodeWaitForEvent:gate value:1];
            [b commit];
            id<MTLCommandBuffer> old = [granites commandBuffer];
            [old commit];
            [old waitUntilCompleted];
            {
                std::lock_guard<std::mutex> hold(graniteLock());
                waitForCommits();
                [queue4 signalEvent:ran value:1];
            }
            const bool early = [ran waitUntilSignaledValue:1 timeoutMS:200];
            gate.signaledValue = 1;
            expect(!early && [ran waitUntilSignaledValue:1 timeoutMS:5000] && onGranites == 3,
                   "our queue still waits for BG3's earlier commit after a later one on Granite's old queue has run");
        }
        { // two batches in one loop of Update go through the same update buffer: with ours each dispatch has the entries it was
          // given (Metal 3 would run both with the second batch's)
            Generator g{};
            initialize(g, &d4, 5);
            std::vector<uint32_t> one, two;
            for (uint32_t j = 0; j < 300; j++)
                one.push_back(j), one.push_back(100 + j), two.push_back(2000 + j), two.push_back(7);
            update(g, &d4, {one, two}, {}, 0);
            submit(&d4);
            bool done = drain4();
            id<MTLBuffer> a = [dev newBufferWithLength:Entries * 4 options:MTLResourceStorageModeShared];
            id<MTLCommandBuffer> r = [[dev newCommandQueue] commandBuffer];
            id<MTLBlitCommandEncoder> blit = [r blitCommandEncoder];
            [blit copyFromBuffer:g.a sourceOffset:0 toBuffer:a destinationOffset:0 size:Entries * 4];
            [blit endEncoding];
            [r commit];
            [r waitUntilCompleted];
            int wrong = 0;
            for (uint32_t i = 0; i < Entries; i++)
                wrong += ((uint32_t *)a.contents)[i] != (i < 300 ? 100 + i : i >= 2000 && i < 2300 ? 7 : 0xffffffffu);
            expect(done && !wrong && quiet(),
                   "two batches through one update buffer each arrive (" + std::to_string(wrong) + " wrong entries)");
        }
        { // Granite is shut down and started again: another device, with a queue of its own
            id<MTLCommandQueue> q5 = [dev newCommandQueueWithMaxCommandBufferCount:512];
            Device d5{at(0x1085dc150), (__bridge void *)dev, (__bridge void *)q5, nullptr};
            *(void **)(manager + 0xc0) = &d5;
            if (code)
                graniteFind(slide);
            else
                graniteTake(&d5.queue);
            World v;
            make(v, &d5);
            uploadTiledRectangles(&v.up, {{v.cache, 1, 0, 0, 0, Tile, Tile, tile(v)}});
            submit(&d5);
            expect(drain4() && quiet() && granite::g.taken == 2 && graniteWas((__bridge void *)q5) &&
                       graniteWas((__bridge void *)granites) && onGranites == 4,
                   "a new device's queue is taken as well");
        }
        {
            printf("-- Granite gets its Metal 3 queue back, with work on ours and a command buffer open\n");
            id<MTLCommandQueue> q7 = [dev newCommandQueueWithMaxCommandBufferCount:512];
            static Device d7;
            d7 = Device{nullptr, (__bridge void *)dev, (__bridge void *)q7, nullptr};
            static std::atomic<int> gone7{0};
            __block bool ordered = false;
            const int onOld = onGranites;
            graniteTake(&d7.queue);
            const bool ours7 = d7.queue != (__bridge void *)q7;
            Result r7 = run(
                &d7,
                ^{
                  id<MTLSharedEvent> gate = [dev newSharedEvent], e = [dev newSharedEvent];
                  {
                      std::lock_guard<std::mutex> hold(graniteLock());
                      [queue4 waitForEvent:gate value:1];
                      [queue4 signalEvent:e value:1];
                  }
                  graniteGive(&d7.queue, e, 1);
                  id<MTLCommandBuffer> next = [q7 commandBuffer];
                  [next commit];
                  usleep(50000);
                  ordered = d7.queue == (__bridge void *)q7 && next.status < MTLCommandBufferStatusCompleted;
                  gate.signaledValue = 1;
                  [next waitUntilCompleted];
                  ordered = ordered && e.signaledValue == 1 && drain4();
                  reference = true;
                },
                &gone7);
            reference = false;
            (void)onOld;
            size_t d = 0;
            for (size_t i = 0; i < std::min(r3.bytes.size(), r7.bytes.size()); i++) d += r3.bytes[i] != r7.bytes[i];
            expect(ours7 && ordered, "its Metal 3 queue is back in the device, and waits for all that Granite had on ours");
            expect(r7.bytes.size() == r3.bytes.size() && !d,
                   "the tiles, the table and every frame's samples are the same bytes as on Metal 3 alone (" + std::to_string(d) +
                       " differ)");
            expect(graniteCool() && quiet(), "then the stand-in lets go of Granite's objects");
        }
        expect(drain4() && quiet(), "nothing left");
        printf("%s\n", failures ? "FAILED" : "all passed");
        return failures != 0;
    }
}

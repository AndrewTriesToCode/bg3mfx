// Queue.h on made-up data. A small model of what BG3 does with its command queue (the places that hold it, uploads with staging
// buffers freed in completion handlers, mipmaps, clears, the frame buffer, BG3's own replay of blit, compute and render
// commands, the screenshot's wait) sends the same messages twice: to a Metal 3 queue, and through queueFind() to our Metal 4
// queue. The bytes are compared. The shaders are made up; the messages, their order and the lifetimes are BG3's.
#define BG3MFX_METAL4_TEST 1
#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>
#include "features/metal4-renderer/Queue.h"
#include <condition_variable>
#include <fcntl.h>
#include <sys/mman.h>
#include <thread>
#include <unistd.h>

static NSString *const Source = @R"(
#include <metal_stdlib>
using namespace metal;
struct P { uint mul, add, count, pad; };
kernel void Step(device uint *a [[buffer(0)]], constant P &p [[buffer(1)]], uint3 id [[thread_position_in_grid]]) { if (id.x < p.count) a[id.x] = a[id.x] * p.mul + p.add; }
kernel void Sample(texture2d<float> t [[texture(0)]], texture2d_array<float> arr [[texture(2)]], sampler s [[sampler(1)]], const device uint *a [[buffer(0)]], constant P &p [[buffer(1)]], device uint *out [[buffer(3)]], uint3 id [[thread_position_in_grid]]) {
    uint i = id.y * 64 + id.x; if (id.x >= 64 || i >= p.count) return; float4 c = t.sample(s, (float2(id.xy) + 0.5) / 64.0, level(float(i % 7))), d = arr.read(uint2(id.xy) >> (i % 3), i % 2, i % 3);
    uint4 x = uint4(c * 255 + 0.5), y = uint4(d * 255 + 0.5); out[i] = a[i] * 2654435761u + (x.x | x.y << 8 | x.z << 16 | x.w << 24) * 31u + (y.x | y.y << 8 | y.z << 16 | y.w << 24) + p.add; }
struct V { float4 p [[position]]; float2 uv; };
vertex V Vert(uint v [[vertex_id]], uint inst [[instance_id]], const device packed_float2 *pos [[buffer(0)]], constant float4 &so [[buffer(1)]]) { V o; o.p = float4(float2(pos[v]) * so.xy + so.zw + float(inst) * 0.25, 0.5, 1); o.uv = float2(pos[v]) * 0.5 + 0.5; return o; }
fragment float4 Frag(V in [[stage_in]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]], constant float4 &tint [[buffer(0)]], const device float4 *more [[buffer(2)]]) { return t.sample(s, in.uv) * tint + more[0]; }
)";
constexpr int N = 4096, Side = 64, MaxFrames = 64;
constexpr size_t OutBytes = N * 4, ShownBytes = Side * Side * 4;
static id<MTLDevice> dev;
static id<MTLComputePipelineState> stepState, sampleState;
static id<MTLRenderPipelineState> drawState;
static id<MTLDepthStencilState> depthState;
static id<MTLSamplerState> linear, nearest;
static id<MTL4CommandQueue> queue4;
static id<MTLSharedEvent> committed;
static id<MTLResidencySet> hostSet;
static NSMutableArray *kept;
static bool reference;
static void *bg3Queue;
static int failures;
static void expect(bool ok, const std::string &what) {
    printf("  %s  %s\n", ok ? "ok  " : "FAIL", what.c_str());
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
    if (!found && said.empty()) printf("      said nothing\n");
    said.clear();
    return found;
}
static bool quiet() {
    std::lock_guard<std::mutex> hold(saidLock);
    for (auto &s : said) printf("      ERROR: %s\n", s.c_str());
    bool none = said.empty();
    said.clear();
    return none;
}

// ---- The host, as Frame.mm is one: Metal 3 commits on BG3's real queue are signalled and our queue waits for them; one lock
// orders all commits
static std::mutex commitLock, orderLock;
static uint64_t committedValue;
static IMP commitOriginal;
static std::atomic<int> onReal{0}, oursCommitted{0}, committing{0}, presented{0};
static void commitNow(id<MTLCommandBuffer> self, SEL c) {
    if ((__bridge void *)self.commandQueue != bg3Queue) {
        ((void (*)(id, SEL))commitOriginal)(self, c);
        return;
    }
    std::lock_guard<std::mutex> hold(commitLock);
    [self encodeSignalEvent:committed value:++committedValue];
    onReal++;
    ((void (*)(id, SEL))commitOriginal)(self, c);
}
static void waitForCommits() {
    std::lock_guard<std::mutex> hold(commitLock);
    [queue4 waitForEvent:committed value:committedValue];
}
static void commit4(id<MTL4CommandBuffer> cb) {
    MTL4CommitOptions *o = [MTL4CommitOptions new];
    [o addFeedbackHandler:^(id<MTL4CommitFeedback> f) {
      if (f.error) fatal(std::string("frame: ") + f.error.localizedDescription.UTF8String);
    }];
    std::lock_guard<std::mutex> hold(orderLock);
    waitForCommits();
    [queue4 commit:&cb count:1 options:o];
    oursCommitted++;
}
static bool drain4(id<MTL4CommandQueue> q = queue4) {
    static id<MTLSharedEvent> e = [dev newSharedEvent];
    static std::atomic<uint64_t> n;
    const uint64_t v = ++n;
    {
        std::lock_guard<std::mutex> hold(orderLock);
        [q signalEvent:e value:v];
    }
    return [e waitUntilSignaledValue:v timeoutMS:30000];
}
static id frameBuffer, ourDrawable;
static id<MTLSharedEvent> endEvent;
static std::atomic<int> endRan{0};
static double endTime;
static NSError *endError;
static void hostCommitting(id b) {
    committing++;
    if (b != frameBuffer) return;
    frameBuffer = nil; // the frame buffer's end: what Frame.mm's frameEnd and the presenter ask of it
    static uint64_t ends;
    [b encodeSignalEvent:endEvent value:++ends];
    __unsafe_unretained id bare = b;
    [b addCompletedHandler:^(id<MTLCommandBuffer>) {
      id<MTLCommandBuffer> x = bare;
      endTime = x.GPUEndTime - x.GPUStartTime;
      endError = x.error;
      endRan++;
    }];
}
static bool hostPresent(id b, id<MTLDrawable> d, double least) {
    if ((id)d != ourDrawable) return false;
    presented++;
    return true;
}
static std::atomic<uint32_t> toldCommitted{0}, toldEarly{0}; /* told while the buffer is not on the queue */
static void hostCommitted(id b) {
    std::lock_guard<std::mutex> hold(orderLock); /* as the presenter does: hangs if the commit still held it */
    toldCommitted++;
    toldEarly += !((BqBuffer *)b)->committed;
}
static QueueHost host() {
    return {queue4, fatal, waitForCommits, &orderLock, hostCommitting, hostPresent, nullptr, hostCommitted};
}

// ---- BG3: the places that hold its queue, and what it does with it
struct Game {
    uint8_t r[0x2d58]{}, r2[0x2d58]{}, m[0x18]{}, d[0x858]{};
    dispatch_semaphore_t places = dispatch_semaphore_create(3);
    std::atomic<int> handlers{0}, commits{0}, plain{0};
    uint32_t seed = 2024;
    int frames = 0;
    bool stuck = false;
    id<MTLBuffer> a, out, shown, quad, indices, more, indirect, fill;
    id<MTLTexture> t, arr, copy, target, depth;
    std::vector<id<MTLTexture>> mips;
    std::mutex lock;
    Game(id<MTLCommandQueue> q) {
        void *p = (__bridge void *)q;
        *(void **)(d + 0x850) = p;
        *(void **)(d + 0x350) = m;
        *(void **)m = d;
        *(void **)(m + 8) = (__bridge void *)dev;
        *(void **)(m + 0x10) = p;
        *(void **)(r + 0x20) = p;
        *(void **)(r + 0x2d40) = m;
        *(void **)(r + 0x2d48) = r2;
        *(void **)(r2 + 0x20) = p;
        *(void **)(r2 + 0x2d40) = m;
    }
    id<MTLCommandQueue> device() { return (__bridge id) * (void **)(d + 0x850); }
    id<MTLCommandQueue> renderer() { return (__bridge id) * (void **)(r + 0x20); }
    id<MTLCommandBuffer> buffer() { return (__bridge id) * (void **)(r + 0x28); }
    uint32_t rnd() { return (seed = seed * 1664525 + 1013904223) >> 8; }
};
static void keep(id x) {
    if (reference || !queueIs(x)) @synchronized(kept) {
            [kept addObject:x];
        }
} // Metal 3 keeps nothing alive for an unretained buffer: the reference holds it itself
// GPUDevice::CreateBufferInternal (0x106455638): a staging buffer, a copy on the device's queue, the staging buffer emptied in
// the handler and released at once
static void upload(Game &g, id<MTLBuffer> to, size_t at, const void *data, size_t n) {
    @autoreleasepool {
        id<MTLBuffer> staging = [dev newBufferWithBytes:data length:n options:MTLResourceStorageModeShared];
        id<MTLCommandBuffer> b = [g.device() commandBuffer];
        id<MTLBlitCommandEncoder> blit = [b blitCommandEncoder];
        [blit copyFromBuffer:staging sourceOffset:0 toBuffer:to destinationOffset:at size:n];
        [blit endEncoding];
        auto *count = &g.handlers;
        [b addCompletedHandler:^(id<MTLCommandBuffer>) {
          [staging setPurgeableState:MTLPurgeableStateEmpty];
          (*count)++;
        }];
        [b commit];
        g.commits++;
        staging = nil;
    }
}
static id<MTLBuffer> createBuffer(Game &g, const void *data, size_t n) {
    id<MTLBuffer> b = [dev newBufferWithLength:n options:MTLResourceStorageModePrivate];
    upload(g, b, 0, data, n);
    return b;
}
static size_t pixel(MTLPixelFormat f) {
    return f == MTLPixelFormatRGBA16Float ? 8 : f == MTLPixelFormatR8Unorm ? 1 : f == MTLPixelFormatR16Float ? 2 : 4;
}
// GPUDevice::CreateTexture (0x106456c88): one staging buffer around the caller's bytes, a copy for each slice and level, and when
// asked a second command buffer that makes the mipmaps
static id<MTLTexture> createTexture(Game &g, MTLTextureDescriptor *td, uint32_t seed, bool generate) {
    td.storageMode = MTLStorageModePrivate;
    id<MTLTexture> t = [dev newTextureWithDescriptor:td];
    const size_t bpp = pixel(td.pixelFormat);
    @autoreleasepool {
        size_t total = 0;
        const NSUInteger levels = generate ? 1 : td.mipmapLevelCount;
        for (NSUInteger l = 0; l < levels; l++) total += (td.width >> l) * (td.height >> l) * bpp * td.arrayLength;
        const size_t size = (total + 16383) & ~size_t(16383);
        void *bytes = nullptr;
        posix_memalign(&bytes, 16384, size);
        for (size_t i = 0; i < total; i++)
            ((uint8_t *)bytes)[i] = uint8_t((seed = seed * 1664525 + 1013904223) >> 16) &
                                    (td.pixelFormat == MTLPixelFormatRGBA16Float || td.pixelFormat == MTLPixelFormatR16Float
                                         ? 0x3b
                                         : 0xff); // halves stay finite
        id<MTLCommandBuffer> b = [g.device() commandBuffer];
        id<MTLBlitCommandEncoder> blit = [b blitCommandEncoder];
        id<MTLBuffer> staging = [dev newBufferWithBytesNoCopy:bytes
                                                       length:size
                                                      options:MTLResourceStorageModeShared
                                                  deallocator:^(void *p, NSUInteger) { free(p); }];
        size_t at = 0;
        for (NSUInteger l = 0; l < levels; l++)
            for (NSUInteger s = 0; s < td.arrayLength; s++) {
                const NSUInteger w = td.width >> l, h = td.height >> l;
                [blit copyFromBuffer:staging
                           sourceOffset:at
                      sourceBytesPerRow:w * bpp
                    sourceBytesPerImage:w * h * bpp
                             sourceSize:MTLSizeMake(w, h, 1)
                              toTexture:t
                       destinationSlice:s
                       destinationLevel:l
                      destinationOrigin:MTLOriginMake(0, 0, 0)];
                at += w * h * bpp;
            }
        [blit endEncoding];
        auto *count = &g.handlers;
        [b addCompletedHandler:^(id<MTLCommandBuffer>) {
          [staging setPurgeableState:MTLPurgeableStateEmpty];
          (*count)++;
        }];
        [b commit];
        g.commits++;
        staging = nil;
        if (generate) {
            id<MTLCommandBuffer> b2 = [g.device() commandBuffer];
            id<MTLBlitCommandEncoder> blit2 = [b2 blitCommandEncoder];
            [blit2 generateMipmapsForTexture:t];
            [blit2 endEncoding];
            [b2 commit];
            g.commits++;
            g.plain++;
        }
    }
    return t;
}
// MetalRenderer::SetTexture (0x10645e814): a pass that only clears, in a command buffer of its own
static void clear(Game &g, id<MTLTexture> t, double value, bool depth) {
    @autoreleasepool {
        id<MTLCommandBuffer> b = [g.device() commandBuffer];
        auto *rd = [MTLRenderPassDescriptor new];
        if (depth) {
            rd.depthAttachment.texture = t;
            rd.depthAttachment.loadAction = MTLLoadActionClear;
            rd.depthAttachment.storeAction = MTLStoreActionStore;
            rd.depthAttachment.clearDepth = value;
        } else {
            rd.colorAttachments[0].texture = t;
            rd.colorAttachments[0].loadAction = MTLLoadActionClear;
            rd.colorAttachments[0].storeAction = MTLStoreActionStore;
            rd.colorAttachments[0].clearColor = MTLClearColorMake(value, value / 2, value / 4, 1);
        }
        [[b renderCommandEncoderWithDescriptor:rd] endEncoding];
        [b commit];
        g.commits++;
        g.plain++;
    }
}
static void make(Game &g) {
    std::vector<uint32_t> first(N);
    for (auto &x : first) x = g.rnd();
    g.a = createBuffer(g, first.data(), N * 4);
    g.out = [dev newBufferWithLength:OutBytes * MaxFrames options:MTLResourceStorageModeShared];
    g.shown = [dev newBufferWithLength:ShownBytes * MaxFrames options:MTLResourceStorageModeShared];
    const float quad[] = {-1, -1, 1, -1, -1, 1, 1, 1, 9, 9, -1, -1, 1, -1, 0, 1};
    g.quad = createBuffer(g, quad, sizeof quad);
    const uint16_t index[] = {7, 7, 0, 1, 2, 2, 1, 3};
    g.indices = createBuffer(g, index, sizeof index);
    const float more[] = {0.5, 0.5, 0.5, 0.5, 0.0625, 0.125, 0.25, 0, 0.125, 0, 0.0625, 0};
    g.more = createBuffer(g, more, sizeof more);
    const uint32_t groups[] = {7, 7, 7, 2, 64, 1};
    g.indirect = createBuffer(g, groups, sizeof groups);
    g.fill = [dev newBufferWithLength:256 options:MTLResourceStorageModePrivate];
    auto *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                  width:Side
                                                                 height:Side
                                                              mipmapped:YES];
    g.t = createTexture(g, td, 11, true);
    td.usage = MTLTextureUsageShaderRead;
    g.copy = createTexture(g, td, 12, false);
    td.textureType = MTLTextureType2DArray;
    td.arrayLength = 2;
    td.mipmapLevelCount = 3;
    g.arr = createTexture(g, td, 13, false);
    for (MTLPixelFormat f : {MTLPixelFormatRGBA8Unorm, MTLPixelFormatRGBA16Float, MTLPixelFormatR8Unorm,
                             MTLPixelFormatBGRA8Unorm_sRGB, MTLPixelFormatRG11B10Float, MTLPixelFormatR16Float}) {
        auto *md = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:f width:32 height:32 mipmapped:YES];
        g.mips.push_back(createTexture(g, md, 20 + uint32_t(f), true));
    }
    auto *rt = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                  width:Side
                                                                 height:Side
                                                              mipmapped:NO];
    rt.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    rt.storageMode = MTLStorageModePrivate;
    g.target = [dev newTextureWithDescriptor:rt];
    rt.pixelFormat = MTLPixelFormatDepth32Float;
    rt.usage = MTLTextureUsageRenderTarget;
    g.depth = [dev newTextureWithDescriptor:rt];
    clear(g, g.target, 0.5, false);
    clear(g, g.depth, 1, true);
}
// MetalRenderer::BeginFrame (0x10645da1c): a place for the frame, then the frame buffer, of which BG3 keeps the bare pointer
static void beginFrame(Game &g) {
    if (dispatch_semaphore_wait(g.places, dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC))) {
        g.stuck = true;
        return;
    }
    @autoreleasepool {
        id b = [g.renderer() commandBufferWithUnretainedReferences];
        keep(b);
        *(void **)(g.r + 0x28) = (__bridge void *)b;
    }
}
// CommitCommandBuffer (0x10645d788)
static void commit(Game &g, bool wait) {
    id<MTLCommandBuffer> b = g.buffer();
    [b commit];
    if (wait) [b waitUntilCompleted];
}
// What BG3 replays into its frame buffer itself (RendererCommandBuffer::Submit, 0x106429f40): blits, a compute pass, a clear, a
// pass with draws
static void replay(Game &g, int n) {
    id<MTLCommandBuffer> b = g.buffer();
    const id<MTLTexture> __unsafe_unretained none = nil;
    {
        id<MTLBlitCommandEncoder> blit = [b blitCommandEncoder];
        [blit fillBuffer:g.fill range:NSMakeRange(0, 256) value:uint8_t(n)];
        [blit fillBuffer:g.fill range:NSMakeRange(64, 64) value:uint8_t(n * 3 + 1)];
        [blit copyFromBuffer:g.fill
                 sourceOffset:32
                     toBuffer:g.a
            destinationOffset:(n % 16) * 64
                         size:64]; // the second fill and the copy each need the one before
        [blit copyFromTexture:g.t
                  sourceSlice:0
                  sourceLevel:1
                 sourceOrigin:MTLOriginMake(n % 8, 0, 0)
                   sourceSize:MTLSizeMake(16, 16, 1)
                    toTexture:g.copy
             destinationSlice:0
             destinationLevel:0
            destinationOrigin:MTLOriginMake(8, 8, 0)];
        [blit copyFromTexture:g.arr
                  sourceSlice:n % 2
                  sourceLevel:0
                 sourceOrigin:MTLOriginMake(0, 0, 0)
                   sourceSize:MTLSizeMake(16, 16, 1)
                    toTexture:g.copy
             destinationSlice:0
             destinationLevel:0
            destinationOrigin:MTLOriginMake(12, 12, 0)]; // over part of the last copy: this one wins
        if (n % 5 == 4) [blit copyFromTexture:g.t toTexture:g.copy];
        if (n % 5 == 2)
            [blit copyFromTexture:g.arr
                      sourceSlice:1
                      sourceLevel:1
                        toTexture:g.copy
                 destinationSlice:0
                 destinationLevel:1
                       sliceCount:1
                       levelCount:2];
        [blit endEncoding];
    }
    {
        id<MTLComputeCommandEncoder> k = [b computeCommandEncoderWithDispatchType:MTLDispatchTypeSerial];
        if (k.dispatchType != MTLDispatchTypeSerial) fatal("model: the dispatch type");
        [k setComputePipelineState:stepState];
        [k setBuffer:g.a offset:0 atIndex:0];
        for (uint32_t i = 0; i < 3; i++) {
            uint32_t p[4] = {3 + i * 2, uint32_t(n) + i, N, 0};
            [k setBytes:p length:16 atIndex:1];
            if (i == 1)
                [k dispatchThreads:MTLSizeMake(N, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
            else
                [k dispatchThreadgroups:MTLSizeMake(N / 64, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
        }
        const id<MTLResource> __unsafe_unretained used[] = {g.t, g.out};
        [k useResources:used count:2 usage:MTLResourceUsageRead];
        [k setComputePipelineState:sampleState];
        const id<MTLTexture> __unsafe_unretained tex[] = {g.t, none, g.arr};
        [k setTextures:tex withRange:NSMakeRange(0, 3)];
        const id<MTLSamplerState> __unsafe_unretained smp[] = {n % 2 ? linear : nearest};
        [k setSamplerStates:smp withRange:NSMakeRange(1, 1)];
        uint32_t p[4] = {0, uint32_t(n) * 77, N, 0};
        [k setBytes:p length:16 atIndex:1];
        [k setBuffer:g.out offset:n * OutBytes atIndex:3];
        [k dispatchThreadgroupsWithIndirectBuffer:g.indirect indirectBufferOffset:12 threadsPerThreadgroup:MTLSizeMake(32, 1, 1)];
        [k endEncoding];
    }
    {
        auto *rd = [MTLRenderPassDescriptor new];
        rd.colorAttachments[0].texture = g.target;
        rd.colorAttachments[0].loadAction = MTLLoadActionClear;
        rd.colorAttachments[0].storeAction = MTLStoreActionStore;
        rd.colorAttachments[0].clearColor = MTLClearColorMake(0.25, n / 255.0, 0, 1);
        id<MTLRenderCommandEncoder> e = [b renderCommandEncoderWithDescriptor:rd];
        [e setLabel:@"ClearTextures"];
        [e endEncoding];
    } // MetalRenderer::ClearTextures (0x10645e5e4)
    {
        auto *rd = [MTLRenderPassDescriptor new];
        rd.colorAttachments[0].texture = g.target;
        rd.colorAttachments[0].loadAction = MTLLoadActionLoad;
        rd.colorAttachments[0].storeAction = MTLStoreActionStore;
        rd.depthAttachment.texture = g.depth;
        rd.depthAttachment.loadAction = MTLLoadActionClear;
        rd.depthAttachment.clearDepth = 1;
        rd.depthAttachment.storeAction = MTLStoreActionDontCare;
        id<MTLRenderCommandEncoder> e = [b renderCommandEncoderWithDescriptor:rd];
        [e setViewport:MTLViewport{0, 0, Side, Side, 0, 1}];
        [e setScissorRect:MTLScissorRect{2, 2, Side - 4, Side - 4}];
        [e setRenderPipelineState:drawState];
        [e setDepthStencilState:depthState];
        [e setStencilReferenceValue:1];
        [e setCullMode:MTLCullModeNone];
        [e setTriangleFillMode:MTLTriangleFillModeFill];
        [e setDepthBias:0.01f slopeScale:1 clamp:0.1f];
        [e setDepthClipMode:MTLDepthClipModeClip];
        const id<MTLResource> __unsafe_unretained used[] = {g.t, g.copy};
        [e useResources:used count:2 usage:MTLResourceUsageRead stages:MTLRenderStageFragment];
        [e setVertexBuffer:g.quad offset:0 atIndex:0];
        float so[4] = {0.5f, 0.5f, -0.4f + n * 0.01f, -0.4f};
        [e setVertexBytes:so length:16 atIndex:1];
        float tint[4] = {1, 0.5f, 0.25f, 1};
        [e setFragmentBytes:tint length:16 atIndex:0];
        [e setFragmentBuffer:g.more offset:0 atIndex:2];
        [e setFragmentBufferOffset:16 atIndex:2];
        const id<MTLTexture> __unsafe_unretained tex[] = {g.t};
        [e setFragmentTextures:tex withRange:NSMakeRange(0, 1)];
        const id<MTLSamplerState> __unsafe_unretained smp[] = {linear};
        [e setFragmentSamplerStates:smp withRange:NSMakeRange(0, 1)];
        [e setVertexTextures:tex withRange:NSMakeRange(3, 1)];
        [e setVertexSamplerStates:smp withRange:NSMakeRange(2, 1)];
        [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
        const id<MTLTexture> __unsafe_unretained tex2[] = {g.copy};
        [e setFragmentTextures:tex2 withRange:NSMakeRange(0, 1)];
        [e setFragmentBufferOffset:32 atIndex:2];
        so[2] = 0.3f;
        so[0] = 0.25f;
        [e setVertexBytes:so length:16 atIndex:1];
        [e drawIndexedPrimitives:MTLPrimitiveTypeTriangle
                      indexCount:6
                       indexType:MTLIndexTypeUInt16
                     indexBuffer:g.indices
               indexBufferOffset:4];
        [e setVertexBufferOffset:40 atIndex:0];
        tint[0] = 0.5f;
        [e setFragmentBytes:tint length:16 atIndex:0];
        [e drawIndexedPrimitives:MTLPrimitiveTypeTriangle
                      indexCount:3
                       indexType:MTLIndexTypeUInt16
                     indexBuffer:g.indices
               indexBufferOffset:4
                   instanceCount:2
                      baseVertex:0
                    baseInstance:1];
        [e endEncoding];
    }
    {
        id<MTLBlitCommandEncoder> blit = [b blitCommandEncoder];
        [blit copyFromTexture:g.target
                         sourceSlice:0
                         sourceLevel:0
                        sourceOrigin:MTLOriginMake(0, 0, 0)
                          sourceSize:MTLSizeMake(Side, Side, 1)
                            toBuffer:g.shown
                   destinationOffset:n * ShownBytes
              destinationBytesPerRow:Side * 4
            destinationBytesPerImage:ShownBytes];
        [blit endEncoding];
    }
}
// One frame as the render thread makes it: RenderFrame::EndFrame (0x10641c5fc) commits the frame and makes the next buffer;
// RenderThread::Update (0x1060dd5c8) presents with that one, gives it the handler that frees the frame's place, and commits it.
// 'screenshot': RenderScreenshots (0x1060d5298) reads the target back and waits for the GPU.
static uint32_t frame(Game &g, bool screenshot = false, id<MTLDrawable> drawable = nil, bool begun = false) {
    const int n = g.frames++;
    uint32_t seen = 0;
    if (!begun) beginFrame(g);
    if (g.stuck) return 0;
    @autoreleasepool {
        uint32_t fresh[16];
        for (auto &x : fresh) x = g.rnd();
        upload(g, g.a, (n % 60) * 64, fresh, 64);
        replay(g, n);
        if (screenshot) {
            id<MTLBuffer> shot = [dev newBufferWithLength:ShownBytes options:MTLResourceStorageModeShared];
            id<MTLBlitCommandEncoder> blit = [g.buffer() blitCommandEncoder];
            [blit copyFromTexture:g.target
                             sourceSlice:0
                             sourceLevel:0
                            sourceOrigin:MTLOriginMake(0, 0, 0)
                              sourceSize:MTLSizeMake(Side, Side, 1)
                                toBuffer:shot
                       destinationOffset:0
                  destinationBytesPerRow:Side * 4
                destinationBytesPerImage:ShownBytes];
            [blit endEncoding];
            commit(g, true);
            for (size_t i = 0; i < ShownBytes; i++) seen = seen * 31 + ((uint8_t *)shot.contents)[i];
        } else
            commit(g, false);
        {
            id b = [g.renderer() commandBufferWithUnretainedReferences];
            keep(b);
            *(void **)(g.r + 0x28) = (__bridge void *)b;
        }
        if (drawable) {
            if (n % 2)
                [g.buffer() presentDrawable:drawable];
            else
                [g.buffer() presentDrawable:drawable afterMinimumDuration:0.001];
        } // MetalRenderFrame::FlipBuffers (0x10644c858)
        dispatch_semaphore_t places = g.places;
        [g.buffer() addCompletedHandler:^(id<MTLCommandBuffer>) { dispatch_semaphore_signal(places); }];
        if (!reference) frameBuffer = g.buffer();
        commit(g, false);
        *(void **)(g.r + 0x28) = nullptr;
    }
    return seen;
}
static bool finish(Game &g) {
    if (!reference) return drain4();
    id<MTLCommandBuffer> b = [g.device() commandBuffer];
    [b commit];
    [b waitUntilCompleted];
    return true;
}
static void read(id<MTLBlitCommandEncoder> blit, id<MTLTexture> t, std::vector<id<MTLBuffer>> &parts) {
    const size_t bpp = pixel(t.pixelFormat);
    for (NSUInteger s = 0; s < t.arrayLength; s++)
        for (NSUInteger l = 0; l < t.mipmapLevelCount; l++) {
            const NSUInteger w = t.width >> l, h = t.height >> l;
            id<MTLBuffer> to = [dev newBufferWithLength:w * h * bpp options:MTLResourceStorageModeShared];
            [blit copyFromTexture:t
                             sourceSlice:s
                             sourceLevel:l
                            sourceOrigin:MTLOriginMake(0, 0, 0)
                              sourceSize:MTLSizeMake(w, h, 1)
                                toBuffer:to
                       destinationOffset:0
                  destinationBytesPerRow:w * bpp
                destinationBytesPerImage:w * h * bpp];
            parts.push_back(to);
        }
}
static std::vector<uint8_t> bytesOf(std::vector<id<MTLBuffer>> buffers, std::vector<id<MTLTexture>> textures) {
    static id<MTLCommandQueue> q = [dev newCommandQueue];
    id<MTLCommandBuffer> b = [q commandBuffer];
    id<MTLBlitCommandEncoder> blit = [b blitCommandEncoder];
    std::vector<id<MTLBuffer>> parts;
    for (id<MTLBuffer> x : buffers) {
        if (x.storageMode == MTLStorageModeShared) {
            parts.push_back(x);
            continue;
        }
        id<MTLBuffer> to = [dev newBufferWithLength:x.length options:MTLResourceStorageModeShared];
        [blit copyFromBuffer:x sourceOffset:0 toBuffer:to destinationOffset:0 size:x.length];
        parts.push_back(to);
    }
    for (id<MTLTexture> t : textures) read(blit, t, parts);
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
    std::vector<uint8_t> bytes, mips;
    uint32_t shot = 0;
    int frames = 0, handlers = 0, commits = 0, loaded = 0, wrong = 0;
    bool stuck = false;
};
// 'take' is called where our renderer takes the queue: between two frames, on the render thread, while uploads of other threads
// are under way
static Result run(Game &g, void (^take)(void)) {
    Result r;
    @autoreleasepool {
        make(g);
        // 1. frames before the take, on Metal 3 in both runs
        for (int i = 0; i < 3; i++) frame(g);
        // 2. the take, with loader threads at work: each makes buffers and textures of its own, as DataLoader and the texture
        // streamer do, and frees nothing itself
        struct Loaded {
            id<MTLBuffer> b;
            std::vector<uint32_t> data;
            id<MTLTexture> t;
        };
        std::vector<Loaded> loaded[3];
        std::atomic<bool> go{false};
        std::vector<std::thread> loaders;
        for (int me = 0; me < 3; me++)
            loaders.emplace_back([&, me] {
                uint32_t s = 100 + me;
                while (!go) usleep(100);
                for (int n = 0; n < 24; n++) {
                    @autoreleasepool {
                        Loaded l;
                        l.data.resize(64 + (n % 5) * 100);
                        for (auto &x : l.data) x = (s = s * 1664525 + 1013904223);
                        l.b = createBuffer(g, l.data.data(), l.data.size() * 4);
                        if (n % 4 == 0) {
                            auto *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                          width:16
                                                                                         height:16
                                                                                      mipmapped:YES];
                            l.t = createTexture(g, td, s, n % 8 == 0);
                        }
                        loaded[me].push_back(l);
                    }
                    usleep(500);
                }
            });
        go = true;
        frame(g);
        // a Metal 3 command buffer of BG3's that is still on its way when the queue is taken (held back 150 ms): what follows on
        // Metal 4 waits for it
        {
            id<MTLSharedEvent> gate = [dev newSharedEvent];
            id<MTLCommandBuffer> late = [g.device() commandBuffer];
            keep(late);
            if (![(id)late isKindOfClass:BqBuffer.class]) [late encodeWaitForEvent:gate value:1];
            uint32_t ones[64];
            for (auto &x : ones) x = 0x11111111;
            id<MTLBuffer> s = [dev newBufferWithBytes:ones length:256 options:0];
            id<MTLBlitCommandEncoder> blit = [late blitCommandEncoder];
            [blit copyFromBuffer:s sourceOffset:0 toBuffer:g.a destinationOffset:61 * 64 size:256];
            [blit endEncoding];
            [late commit];
            std::thread([gate] {
                usleep(150000);
                gate.signaledValue = 1;
            }).detach();
        }
        beginFrame(g);
        take();
        frame(g, false, nil, true);
        for (int i = 0; i < 20; i++) {
            frame(g);
            if (i == 9) r.shot = frame(g, true);
        }
        for (auto &t : loaders) t.join();
        frame(g);
        bool done = finish(g);
        if (!reference) expect(done, "the queue finishes all of it");
        for (auto &list : loaded)
            for (auto &l : list) {
                r.loaded++;
                auto v = bytesOf({l.b}, {});
                r.wrong += v.size() != l.data.size() * 4 || memcmp(v.data(), l.data.data(), v.size());
                if (l.t) {
                    auto m = bytesOf({}, {l.t});
                    r.mips.insert(r.mips.end(), m.begin(), m.end());
                }
            }
        std::vector<id<MTLTexture>> all{g.t, g.arr, g.copy, g.target};
        r.bytes = bytesOf({g.a, g.out, g.shown, g.fill}, all);
        auto m = bytesOf({}, g.mips);
        r.mips.insert(r.mips.end(), m.begin(), m.end());
        r.frames = g.frames;
        r.handlers = g.handlers;
        r.commits = g.commits;
        r.stuck = g.stuck;
        printf("      %s: %d frames, %d uploads and clears, %d of their handlers ran, %d buffers of 3 loader threads\n",
               reference ? "Metal 3" : "Metal 4", r.frames, r.commits, r.handlers, r.loaded);
    }
    return r;
}

// Passes of ours, as Frame.mm encodes them: strict order, BG3's pipeline states, our own argument table
static id<MTL4CommandBuffer> ours(void (^encode)(id<MTL4ComputeCommandEncoder>, id<MTL4ArgumentTable>)) {
    id<MTL4CommandBuffer> b = [dev newCommandBuffer];
    id<MTL4CommandAllocator> a = [dev newCommandAllocator];
    auto *ad = [MTL4ArgumentTableDescriptor new];
    ad.maxBufferBindCount = 4;
    ad.initializeBindings = YES;
    id<MTL4ArgumentTable> t = [dev newArgumentTableWithDescriptor:ad error:nil];
    @synchronized(kept) {
        [kept addObject:b];
        [kept addObject:a];
        [kept addObject:t];
    }
    [b beginCommandBufferWithAllocator:a];
    id<MTL4ComputeCommandEncoder> k = [b computeCommandEncoder];
    [k barrierAfterQueueStages:MTLStageVertex | MTLStageFragment | MTLStageDispatch | MTLStageBlit
                  beforeStages:MTLStageDispatch | MTLStageBlit
             visibilityOptions:MTL4VisibilityOptionDevice];
    [k setArgumentTable:t];
    encode(k, t);
    [k endEncoding];
    [b endCommandBuffer];
    return b;
}
static void step(id<MTL4ComputeCommandEncoder> k, id<MTL4ArgumentTable> t, id<MTLBuffer> x, id<MTLBuffer> params,
                 uint32_t count) {
    [k setComputePipelineState:stepState];
    [t setAddress:x.gpuAddress atIndex:0];
    [t setAddress:params.gpuAddress atIndex:1];
    [k dispatchThreadgroups:MTLSizeMake((count + 63) / 64, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
}
static id<MTLBuffer> shared(size_t n, const void *data = nullptr) {
    id<MTLBuffer> b = data ? [dev newBufferWithBytes:data length:n options:MTLResourceStorageModeShared]
                           : [dev newBufferWithLength:n options:MTLResourceStorageModeShared];
    [hostSet addAllocation:b];
    [hostSet commit];
    return b;
}
static id<MTLBuffer> hidden(size_t n) {
    id<MTLBuffer> b = [dev newBufferWithLength:n options:MTLResourceStorageModePrivate];
    [hostSet addAllocation:b];
    [hostSet commit];
    return b;
}
static int wrongIn(id<MTLBuffer> b, uint32_t value, size_t count = 256) {
    int wrong = 0;
    for (size_t i = 0; i < count; i++) wrong += ((uint32_t *)b.contents)[i] != value;
    return wrong;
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
        stepState = [dev newComputePipelineStateWithFunction:[lib newFunctionWithName:@"Step"] error:&e];
        sampleState = [dev newComputePipelineStateWithFunction:[lib newFunctionWithName:@"Sample"] error:&e];
        auto *pd = [MTLRenderPipelineDescriptor new];
        pd.vertexFunction = [lib newFunctionWithName:@"Vert"];
        pd.fragmentFunction = [lib newFunctionWithName:@"Frag"];
        pd.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
        pd.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
        drawState = [dev newRenderPipelineStateWithDescriptor:pd error:&e];
        if (!stepState || !sampleState || !drawState) {
            printf("pipelines: %s\n", e.description.UTF8String);
            return 1;
        }
        auto *dd = [MTLDepthStencilDescriptor new];
        dd.depthCompareFunction = MTLCompareFunctionLessEqual;
        dd.depthWriteEnabled = YES;
        depthState = [dev newDepthStencilStateWithDescriptor:dd];
        auto *sd = [MTLSamplerDescriptor new];
        nearest = [dev newSamplerStateWithDescriptor:sd];
        sd.minFilter = sd.magFilter = MTLSamplerMinMagFilterLinear;
        sd.mipFilter = MTLSamplerMipFilterNearest;
        linear = [dev newSamplerStateWithDescriptor:sd];
        queue4 = [dev newMTL4CommandQueue];
        committed = [dev newSharedEvent];
        endEvent = [dev newSharedEvent];
        hostSet = [dev newResidencySetWithDescriptor:[MTLResidencySetDescriptor new] error:&e];
        [queue4 addResidencySet:hostSet];

        printf("-- the same messages on a Metal 3 queue\n");
        reference = true;
        id<MTLCommandQueue> q3 = [dev newCommandQueueWithMaxCommandBufferCount:512];
        static Game g3(q3);
        Result r3 = run(g3, ^{});
        @synchronized(kept) {
            [kept removeAllObjects];
        }
        reference = false;
        expect(!r3.stuck && r3.handlers == r3.commits - g3.plain && !r3.wrong,
               "the model runs on Metal 3: no frame is stuck, every upload's handler ran, the loaders' buffers hold their data");

        printf("-- through queueFind() to our Metal 4 queue\n"); // memory laid out as the game's image is where queueFind()
                                                                 // checks BG3's code, read from the build's executable
        const uintptr_t lo = 0x100000000, hi = 0x108b00000;
        uint8_t *image = (uint8_t *)mmap(nullptr, hi - lo, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0);
        const intptr_t slide = intptr_t(image) - intptr_t(lo);
        auto at = [&](uintptr_t a) { return (uint8_t *)(a + slide); };
        // The code that the check reads: BG3's own, from a local copy of the arm64 executable if there is one.
        const char *binary = getenv("BG3MFX_TEST_EXECUTABLE") ?: "build/analysis/bg3-7854485-diff/new.arm64";
        int file = open(binary, O_RDONLY);
        bool code = file >= 0;
        for (auto &c : bq::Code) code = code && pread(file, at(c.address), c.words * 4, c.address - lo) == ssize_t(c.words * 4);
        if (file >= 0) close(file);
        id<MTLCommandQueue> real = [dev newCommandQueueWithMaxCommandBufferCount:512];
        bg3Queue = (__bridge void *)real;
        static Game g4(real);
        Game &g = g4;
        void *was = (__bridge void *)real;
        {
            Class c = object_getClass([real commandBuffer]);
            Method m = class_getInstanceMethod(c, @selector(commit));
            commitOriginal = method_getImplementation(m);
            method_setImplementation(m, (IMP)commitNow);
        } // as Frame.mm's hookMetal3
        queueStart(host());
        __block bool found = false;
        Result r4 = run(g, ^{
          auto same = [&] {
              return *(void **)(g.d + 0x850) == was && *(void **)(g.m + 0x10) == was && *(void **)(g.r + 0x20) == was &&
                     *(void **)(g.r2 + 0x20) == was && !bq::g.taken;
          };
          if (!code) {
              printf("      %s is not there: the code check is not run, and queueTake() is called directly\n", binary);
              void **slots[4] = {(void **)(g.d + 0x850), (void **)(g.m + 0x10), (void **)(g.r + 0x20), (void **)(g.r2 + 0x20)};
              found = queueTake(slots, 4);
              *(void **)(g.r + 0x28) = (__bridge void *)[queueStandIn() commandBufferWithUnretainedReferences];
              return;
          }
          at(0x10645da68)[1] ^= 4;
          queueFind(slide, g.r, true);
          expect(same() && error("the code at 10645da68 is not the supported build"),
                 "one changed bit in MetalRenderer::BeginFrame is an error, and the queue is left alone");
          at(0x10645da68)[1] ^= 4;
          void *m = *(void **)(g.r + 0x2d40);
          *(void **)(g.r + 0x2d40) = nullptr;
          queueFind(slide, g.r, true);
          expect(same() && error("does not lead to its device"), "so is a renderer without its context");
          *(void **)(g.r + 0x2d40) = m;
          *(void **)(g.r2 + 0x20) = (__bridge void *)q3;
          queueFind(slide, g.r, true);
          expect(same() + 0 == 0 && *(void **)(g.d + 0x850) == was && error("different queues"),
                 "and a second renderer with another queue");
          *(void **)(g.r2 + 0x20) = was;
          void *metal3 = *(void **)(g.r + 0x28);
          *(void **)(g.r + 0x68) = g.r;
          bool busy = !queueFind(slide, g.r, true) && same();
          *(void **)(g.r + 0x68) = nullptr;
          busy = busy && !queueFind(slide, g.r, false) && same();
          expect(busy && quiet(), "while BG3 has an encoder open, or has encoded into its frame buffer, the queue is not taken, "
                                  "and that is no error");
          found = queueFind(slide, g.r, true);
          void *fresh = *(void **)(g.r + 0x28);
          found = found && metal3 && fresh != metal3 && queueIs((__bridge id)fresh);
          void *now = (__bridge void *)queueStandIn();
          found = found && now && now != was && *(void **)(g.d + 0x850) == now && *(void **)(g.m + 0x10) == now &&
                  *(void **)(g.r + 0x20) == now && *(void **)(g.r2 + 0x20) == now && bq::g.real == real;
          expect(found && quiet(), "with the build's own code bytes all four places get the stand-in, and the frame buffer that "
                                   "BG3 has not used yet is replaced by one");
          queueFind(slide, g.r, true);
          expect(error("taken twice"), "a second take is an error");
        });
        expect(quiet(), "no error in the whole run");
        expect(toldCommitted == committing && !toldEarly, "the host hears of every commit once, when the buffer is on the queue");
        const int realCommits = onReal;
        size_t different = 0;
        for (size_t i = 0; i < std::min(r3.bytes.size(), r4.bytes.size()); i++) different += r3.bytes[i] != r4.bytes[i];
        size_t marks = 0;
        for (auto b : r3.bytes) marks += b != 0;
        uint32_t sum = 0;
        for (auto b : r3.bytes) sum = sum * 31 + b;
        printf("      %zu bytes compared, %zu differ, checksum %08x, %zu not zero\n", r3.bytes.size(), different, sum, marks);
        expect(r3.bytes.size() == r4.bytes.size() && !different && marks > r3.bytes.size() / 4,
               "buffer A after " + std::to_string(r4.frames) +
                   " frames of copies, fills and three dispatches in order, every frame's samples and its drawn target, and the "
                   "textures are the same bytes as on Metal 3");
        size_t mipsDifferent = 0;
        for (size_t i = 0; i < std::min(r3.mips.size(), r4.mips.size()); i++) mipsDifferent += r3.mips[i] != r4.mips[i];
        expect(r3.mips.size() == r4.mips.size() && !mipsDifferent,
               "mipmaps made for 6 formats (RGBA8, RGBA16Float, R8, BGRA8 sRGB, RG11B10Float, R16Float) and the loaders' "
               "textures are the same bytes (" +
                   std::to_string(r4.mips.size()) + ")");
        expect(r4.shot == r3.shot && r3.shot,
               "the screenshot's wait returns when the GPU has drawn the frame: the CPU reads the same picture");
        expect(!r4.stuck && !r3.stuck, "no frame waited for a place: the frame buffer's handler ran every time");
        expect(r4.handlers == r3.handlers && r4.loaded == 72 && !r4.wrong,
               "every upload's handler ran (" + std::to_string(r4.handlers) +
                   "), and the buffers of three loader threads hold their data (" + std::to_string(r4.loaded) + ")");
        {
            id<MTLCommandBuffer> b = [real commandBuffer];
            [b commit];
            [b waitUntilCompleted];
        }
        expect(onReal - realCommits == 1 && bq::g.buffers > 40 /* how many depends on how far the loaders were */,
               "after the take nothing went to the Metal 3 queue (" + std::to_string(bq::g.buffers.load()) +
                   " command buffers through the stand-in)");
        expect(endRan >= 22 && endEvent.signaledValue == uint64_t(endRan.load()) && !endError && endTime >= 0,
               "the host's end of frame: its handler ran for each frame buffer with the GPU's times, and its event was signalled "
               "behind it (" +
                   std::to_string(endRan.load()) + ")");
        {
            std::lock_guard<std::mutex> hold(bq::g.lock);
            bq::collect();
        }
        expect(bq::g.flying.empty() && bq::g.spare.size() >= 1 && bq::g.spare.size() <= 200,
               "command buffers and allocators went back to the pool; BG3's late Metal 3 buffer held many back at once (" +
                   std::to_string(bq::g.spare.size()) + " in it)");

        printf("-- order\n");
        { // BG3's frame buffer holds work when our frame is closed: that part runs before our passes, the rest after them
            uint32_t ones[256], p1[4] = {3, 1, 256, 0}, p2[4] = {5, 2, 256, 0};
            for (auto &x : ones) x = 1;
            id<MTLBuffer> x = hidden(1024), y = shared(1024), z = shared(1024), params = shared(16, p1);
            beginFrame(g);
            id<MTLCommandBuffer> b = g.buffer();
            id<MTLBuffer> s = [dev newBufferWithBytes:ones length:1024 options:0];
            id<MTLBlitCommandEncoder> blit = [b blitCommandEncoder];
            [blit copyFromBuffer:s sourceOffset:0 toBuffer:x destinationOffset:0 size:1024];
            [blit endEncoding];
            s = nil;
            const uint64_t before = bq::g.committed;
            [(id)b bqSplit];
            expect(bq::g.committed == before + 1 && bq::g.splits == 1, "bqSplit commits what BG3 has encoded so far");
            commit4(ours(
                ^(id<MTL4ComputeCommandEncoder> k, id<MTL4ArgumentTable> t) { step(k, t, x, params, 256); })); // x = 1 * 3 + 1
            blit = [b blitCommandEncoder];
            [blit copyFromBuffer:x sourceOffset:0 toBuffer:y destinationOffset:0 size:1024];
            [blit endEncoding];
            id<MTLComputeCommandEncoder> k = [b computeCommandEncoderWithDispatchType:MTLDispatchTypeSerial];
            [k setComputePipelineState:stepState];
            [k setBuffer:x offset:0 atIndex:0];
            [k setBytes:p2 length:16 atIndex:1];
            [k dispatchThreadgroups:MTLSizeMake(4, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
            [k endEncoding];
            blit = [b blitCommandEncoder];
            [blit copyFromBuffer:x sourceOffset:0 toBuffer:z destinationOffset:0 size:1024];
            [blit endEncoding];
            dispatch_semaphore_t places = g.places;
            [b addCompletedHandler:^(id<MTLCommandBuffer>) { dispatch_semaphore_signal(places); }];
            commit(g, true);
            *(void **)(g.r + 0x28) = nullptr;
            expect(!wrongIn(y, 4) && !wrongIn(z, 22) && quiet(),
                   "the upload ahead of our pass, our pass, then BG3's copy and dispatch behind it: 1, 4, 22 (" +
                       std::to_string(wrongIn(y, 4)) + " and " + std::to_string(wrongIn(z, 22)) + " wrong)");
            beginFrame(g);
            const uint64_t n = bq::g.committed;
            [(id)g.buffer() bqSplit];
            expect(bq::g.committed == n && bq::g.splits == 1, "a frame buffer with nothing encoded is not split");
            [g.buffer() addCompletedHandler:^(id<MTLCommandBuffer>) { dispatch_semaphore_signal(places); }];
            commit(g, false);
            *(void **)(g.r + 0x28) = nullptr;
        }
        { // late work: the GPU is held back while BG3 uploads, a frame of ours reads, BG3 uploads to the same buffer again and
          // frees its staging buffer, and a second frame reads
            id<MTLSharedEvent> gate = [dev newSharedEvent];
            {
                std::lock_guard<std::mutex> hold(orderLock);
                [queue4 waitForEvent:gate value:1];
            }
            id<MTLBuffer> x = hidden(1024), seen[6];
            std::atomic<int> gone{0};
            const int handlers = g.handlers;
            for (int i = 0; i < 6; i++) {
                uint32_t v[256];
                for (auto &w : v) w = 1000 + i;
                @autoreleasepool {
                    id<MTLBuffer> staging = [dev newBufferWithBytes:v length:1024 options:0];
                    watch(staging, &gone);
                    id<MTLCommandBuffer> b = [g.device() commandBuffer];
                    id<MTLBlitCommandEncoder> blit = [b blitCommandEncoder];
                    [blit copyFromBuffer:staging sourceOffset:0 toBuffer:x destinationOffset:0 size:1024];
                    [blit endEncoding];
                    auto *count = &g.handlers;
                    [b addCompletedHandler:^(id<MTLCommandBuffer>) {
                      [staging setPurgeableState:MTLPurgeableStateEmpty];
                      (*count)++;
                    }];
                    [b commit];
                    staging = nil;
                }
                seen[i] = shared(1024);
                id<MTLBuffer> to = seen[i];
                commit4(ours(^(id<MTL4ComputeCommandEncoder> k, id<MTL4ArgumentTable>) {
                  [k copyFromBuffer:x sourceOffset:0 toBuffer:to destinationOffset:0 size:1024];
                }));
            }
            usleep(100000);
            expect(gone == 0 && g.handlers == handlers,
                   "while the GPU is held back, the staging buffers BG3 released stay alive and no handler has run");
            gate.signaledValue = 1;
            bool done = drain4();
            int wrong = 0;
            for (int i = 0; i < 6; i++) wrong += wrongIn(seen[i], 1000 + i);
            for (int i = 0; i < 200 && gone < 6; i++) {
                usleep(5000);
                @autoreleasepool {
                    [[g.device() commandBuffer] commit];
                }
            } /* let go at a later commit */
            expect(done && !wrong && g.handlers == handlers + 6 && gone == 6 && quiet(),
                   "then each frame of ours read the upload committed just before it, each handler ran, and the staging buffers "
                   "were let go (" +
                       std::to_string(wrong) + " wrong, " + std::to_string(gone.load()) + " of 6 gone)");
        }
        { // the same from two threads: a loader uploads and the render thread reads in turn, with a third thread committing
          // frames of its own all the while
            std::mutex m;
            std::condition_variable cv;
            int turn = 0;
            std::atomic<bool> stop{false};
            id<MTLBuffer> x = hidden(1024), seen[30];
            for (auto &s : seen) s = shared(1024);
            auto thread = [&](int me) {
                for (int n = 0; n < 30; n++) {
                    std::unique_lock<std::mutex> hold(m);
                    cv.wait(hold, [&] { return turn % 2 == me; });
                    @autoreleasepool {
                        if (me == 0) {
                            uint32_t v[256];
                            for (auto &w : v) w = 5000 + n;
                            upload(g, x, 0, v, 1024);
                        } else {
                            id<MTLBuffer> to = seen[n];
                            commit4(ours(^(id<MTL4ComputeCommandEncoder> k, id<MTL4ArgumentTable>) {
                              [k copyFromBuffer:x sourceOffset:0 toBuffer:to destinationOffset:0 size:1024];
                            }));
                        }
                    }
                    turn++;
                    cv.notify_all();
                }
            };
            std::thread noise([&] {
                while (!stop) {
                    @autoreleasepool {
                        commit4(ours(^(id<MTL4ComputeCommandEncoder>, id<MTL4ArgumentTable>){}));
                    }
                    usleep(300);
                }
            });
            std::thread loader(thread, 0), render(thread, 1);
            loader.join();
            render.join();
            stop = true;
            noise.join();
            bool done = drain4();
            int wrong = 0;
            for (int n = 0; n < 30; n++) wrong += wrongIn(seen[n], 5000 + n);
            expect(done && !wrong && quiet(),
                   "30 uploads of a loader thread and 30 reads of the render thread in turn: each read sees its upload (" +
                       std::to_string(wrong) + " wrong)");
        }
        { // BG3's wait: it returns when the GPU is done and the handlers have run, not before
            id<MTLSharedEvent> gate = [dev newSharedEvent];
            {
                std::lock_guard<std::mutex> hold(orderLock);
                [queue4 waitForEvent:gate value:1];
            }
            __block int ran = 0;
            id<MTLCommandBuffer> b = [g.device() commandBuffer];
            [b addCompletedHandler:^(id<MTLCommandBuffer>) { ran++; }];
            [b commit];
            std::thread later([&] {
                usleep(120000);
                gate.signaledValue = 1;
            });
            const double t0 = CFAbsoluteTimeGetCurrent();
            const uint64_t waits = bq::g.waits;
            [b waitUntilCompleted];
            const double took = CFAbsoluteTimeGetCurrent() - t0;
            later.join();
            expect(took > 0.1 && ran == 1 && bq::g.waits == waits + 1 && quiet(),
                   "waitUntilCompleted on a command buffer with nothing encoded waits for the GPU (held back 120 ms) and returns "
                   "after its handler ran, once");
            [b waitUntilCompleted];
            expect(ran == 1 && quiet(), "a second wait returns at once");
        }
        { // lifetime: what BG3 frees right after the commit, and the stand-ins themselves
            id<MTLSharedEvent> gate = [dev newSharedEvent];
            {
                std::lock_guard<std::mutex> hold(orderLock);
                [queue4 waitForEvent:gate value:1];
            }
            std::atomic<int> gone{0}, buffers{0};
            __unsafe_unretained id<MTLCommandBuffer> bare = nil;
            id<MTLBuffer> to = shared(256 * 4 * 4);
            @autoreleasepool {
                auto *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                              width:16
                                                                             height:16
                                                                          mipmapped:NO];
                id<MTLTexture> t = createTexture(g, td, 77, false),
                               view = [t newTextureViewWithPixelFormat:MTLPixelFormatRGBA8Unorm_sRGB];
                watch(t, &gone);
                watch(view, &gone);
                id<MTLCommandBuffer> b = [g.renderer() commandBufferWithUnretainedReferences];
                bare = b;
                watch(b, &buffers);
                id<MTLBlitCommandEncoder> blit = [b blitCommandEncoder];
                watch(blit, &buffers);
                [blit copyFromTexture:view
                                 sourceSlice:0
                                 sourceLevel:0
                                sourceOrigin:MTLOriginMake(0, 0, 0)
                                  sourceSize:MTLSizeMake(16, 16, 1)
                                    toBuffer:to
                           destinationOffset:0
                      destinationBytesPerRow:64
                    destinationBytesPerImage:1024];
                [blit endEncoding];
                [b commit];
            }
            usleep(50000);
            expect(gone == 0 && buffers == 0, "a texture and its view that BG3 released after the commit stay while the GPU is "
                                              "held back, and so does the command buffer BG3 holds a bare pointer to");
            gate.signaledValue = 1;
            [bare waitUntilCompleted];
            for (int i = 0; i < 300; i++) @autoreleasepool {
                    [[g.device() commandBuffer] commit];
                }
            bool done = drain4();
            for (int i = 0; i < 200 && (gone < 2 || buffers < 2); i++) {
                usleep(5000);
                @autoreleasepool {
                    [[g.device() commandBuffer] commit];
                }
            }
            uint32_t s = 77;
            int wrong = 0;
            for (int i = 0; i < 1024; i++) wrong += ((uint8_t *)to.contents)[i] != uint8_t((s = s * 1664525 + 1013904223) >> 16);
            expect(done && gone == 2 && buffers == 2 && !wrong && quiet(),
                   "all of them are let go later, and the texture was read first (" + std::to_string(gone.load()) + " and " +
                       std::to_string(buffers.load()) + " of 2, " + std::to_string(wrong) + " wrong bytes)");
        }
        { // present. A drawable of ours goes to the host; any other is shown by the stand-in when its command buffer is committed
            CAMetalLayer *layer = [CAMetalLayer layer];
            layer.device = dev;
            layer.pixelFormat = MTLPixelFormatBGRA8Unorm;
            layer.drawableSize = CGSizeMake(64, 64);
            layer.framebufferOnly = YES;
            id<CAMetalDrawable> d1 = [layer nextDrawable], d2 = [layer nextDrawable];
            if (!d1 || !d2)
                expect(false, "a layer without a window gives drawables");
            else {
                ourDrawable = d1;
                const int before = presented;
                frame(g, false, d1);
                frame(g, false, d1);
                expect(presented - before == 2 && quiet(),
                       "presentDrawable: and presentDrawable:afterMinimumDuration: with our drawable go to the host");
                __block int shown = 0;
                [d2 addPresentedHandler:^(id<MTLDrawable>) { shown++; }];
                beginFrame(g);
                auto *rd = [MTLRenderPassDescriptor new];
                rd.colorAttachments[0].texture = d2.texture;
                rd.colorAttachments[0].loadAction = MTLLoadActionClear;
                rd.colorAttachments[0].storeAction = MTLStoreActionStore;
                id<MTLRenderCommandEncoder> enc = [g.buffer() renderCommandEncoderWithDescriptor:rd];
                [enc endEncoding];
                [g.buffer() presentDrawable:d2];
                dispatch_semaphore_t places = g.places;
                [g.buffer() addCompletedHandler:^(id<MTLCommandBuffer>) { dispatch_semaphore_signal(places); }];
                commit(g, true);
                *(void **)(g.r + 0x28) = nullptr;
                expect(presented - before == 2 && quiet(), "a drawable BG3 drew to itself is presented by the stand-in with its "
                                                           "command buffer (presented handler ran: " +
                                                               std::to_string(shown) + ")");
            }
            ourDrawable = nil;
        }

        printf("-- errors\n");
        id q = queueStandIn();
        {
            [q commandBufferWithDescriptor:[MTLCommandBufferDescriptor new]];
            expect(error("BqQueue does not know: commandBufferWithDescriptor:"), "a selector the queue stand-in does not know");
            id<MTLCommandBuffer> b = [q commandBuffer];
            [b pushDebugGroup:@"x"];
            expect(error("BqBuffer does not know: pushDebugGroup:"), "one the command buffer does not know");
            [b encodeWaitForEvent:endEvent value:1];
            expect(error("BqBuffer does not know: encodeWaitForEvent:value:"), "a wait for an event, which BG3 never encodes");
            id<MTLBlitCommandEncoder> blit = [b blitCommandEncoder];
            [blit synchronizeResource:g.out];
            expect(error("BqEncoder does not know: synchronizeResource:"), "one the encoder does not know");
            id other = [b computeCommandEncoderWithDispatchType:MTLDispatchTypeSerial];
            expect(!other && error("an encoder while another is open"), "a second encoder while one is open");
            [b waitUntilCompleted];
            expect(error("a wait for a command buffer that was not committed"), "a wait for a buffer that was not committed");
            [(id<MTLComputeCommandEncoder>)blit setBuffer:g.out offset:0 atIndex:0];
            expect(error("a buffer on an encoder of another kind"), "a binding on a blit encoder");
            [(id<MTLRenderCommandEncoder>)blit drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
            expect(error("a draw on an encoder of another kind"), "a draw on a blit encoder");
            [blit copyFromBuffer:g.out sourceOffset:0 toBuffer:g.fill destinationOffset:0 size:4096];
            expect(error("past its end"), "a copy past the end of a buffer");
            [blit endEncoding];
            id<MTLComputeCommandEncoder> k = [b computeCommandEncoderWithDispatchType:MTLDispatchTypeConcurrent];
            [k setBuffer:g.out offset:0 atIndex:31];
            expect(error("a binding at index 31"), "a binding past the table");
            [(id<MTLBlitCommandEncoder>)k fillBuffer:g.fill range:NSMakeRange(0, 4) value:1];
            expect(error("a copy on an encoder of another kind"), "a fill on a compute encoder");
            [k endEncoding];
            [k endEncoding];
            expect(error("endEncoding on an encoder that has ended"), "a call to an encoder that has ended");
            [k setBuffer:g.out offset:0 atIndex:0];
            expect(error("on an encoder that has ended"), "a binding after the end");
            id none = [b renderCommandEncoderWithDescriptor:[MTLRenderPassDescriptor new]];
            expect(!none && error("a render pass without a target"), "a render pass without a target");
            __block int ran = 0;
            [b addCompletedHandler:^(id<MTLCommandBuffer>) { ran++; }];
            [b commit];
            [b waitUntilCompleted];
            [b commit];
            expect(ran == 1 && error("a second commit"),
                   "a second commit; the handler of the first ran once, before the wait returned");
            [b addCompletedHandler:^(id<MTLCommandBuffer>) { ran++; }];
            expect(error("a handler for a command buffer that was committed"), "a handler after the commit");
            [b blitCommandEncoder];
            expect(error("an encoder for a command buffer that was committed"), "an encoder after the commit");
        }
        { // whatever becomes of a command buffer, its handlers run once: BG3's next frames wait for them without a limit
            __block int ran = 0;
            id<MTLBuffer> x = shared(1024);
            id<MTLCommandBuffer> b = [q commandBuffer];
            [b addCompletedHandler:^(id<MTLCommandBuffer>) { ran++; }];
            id<MTLBlitCommandEncoder> blit = [b blitCommandEncoder];
            [blit fillBuffer:x range:NSMakeRange(0, 1024) value:7];
            [b commit];
            const bool told = error("a commit with an encoder still open");
            [b waitUntilCompleted];
            expect(told && ran == 1 && !wrongIn(x, 0x07070707),
                   "a commit with an encoder open is an error, but its work is done and its handler runs");
            std::vector<bq::Slot> spare;
            id<MTLDevice> device = bq::g.device;
            [b = [q commandBuffer] addCompletedHandler:^(id<MTLCommandBuffer>) { ran++; }];
            drain4();
            {
                std::lock_guard<std::mutex> hold(bq::g.lock);
                spare.swap(bq::g.spare);
                bq::g.device = nil;
            }
            [b commit];
            {
                std::lock_guard<std::mutex> hold(bq::g.lock);
                spare.swap(bq::g.spare);
                bq::g.device = device;
            }
            expect(error("no Metal 4 command buffer") && ran == 2, "so it does when there is no command buffer to be had");
            [b waitUntilCompleted];
            expect(quiet(), "and BG3's wait for it returns");
            id<MTLSharedEvent> gate = [dev newSharedEvent];
            {
                std::lock_guard<std::mutex> hold(orderLock);
                [queue4 waitForEvent:gate value:1];
            }
            [b = [q commandBuffer] addCompletedHandler:^(id<MTLCommandBuffer>) { ran++; }];
            [b commit];
            const int before = ran, late = queueAbandon(), after = ran;
            gate.signaledValue = 1;
            drain4();
            usleep(50000);
            expect(before == 2 && late == 1 && after == 3 && ran == 3 && quiet(),
                   "when our queue is given up, the handlers it still owes run at once, and not again when the GPU reports after "
                   "all");
        }
        { // the GPU does not finish: BG3's wait ends in an error after the time limit
            id<MTLSharedEvent> gate = [dev newSharedEvent];
            {
                std::lock_guard<std::mutex> hold(orderLock);
                [queue4 waitForEvent:gate value:1];
            }
            bq::g.limitMs = 300;
            id<MTLCommandBuffer> b = [q commandBuffer];
            [b commit];
            const double t0 = CFAbsoluteTimeGetCurrent();
            [b waitUntilCompleted];
            const double took = CFAbsoluteTimeGetCurrent() - t0;
            expect(took > 0.25 && took < 3 && error("the GPU has not finished a command buffer BG3 waits for in 300 ms"),
                   "a GPU that does not finish is an error after the time limit (300 ms here, 5000 in the game)");
            gate.signaledValue = 1;
            bq::g.limitMs = 5000;
            expect(drain4() && quiet(), "and the queue runs on once it does");
        }
        { // constants: many in one pass, and one block larger than a chunk
            id<MTLBuffer> x = hidden(1024), y = shared(1024);
            uint32_t zero[256] = {};
            upload(g, x, 0, zero, 1024);
            id<MTLCommandBuffer> b = [q commandBuffer];
            id<MTLComputeCommandEncoder> k = [b computeCommandEncoderWithDispatchType:MTLDispatchTypeSerial];
            [k setComputePipelineState:stepState];
            [k setBuffer:x offset:0 atIndex:0];
            std::vector<uint32_t> big(100000, 0);
            uint32_t expected = 0;
            for (uint32_t i = 0; i < 40; i++) {
                big[0] = 3;
                big[1] = i;
                big[2] = 256;
                [k setBytes:big.data() length:i % 8 == 7 ? 400000 : 0x4000 atIndex:1];
                [k dispatchThreadgroups:MTLSizeMake(4, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
                expected = expected * 3 + i;
            }
            [k endEncoding];
            id<MTLBlitCommandEncoder> blit = [b blitCommandEncoder];
            [blit copyFromBuffer:x sourceOffset:0 toBuffer:y destinationOffset:0 size:1024];
            [blit endEncoding];
            [b commit];
            [b waitUntilCompleted];
            expect(!wrongIn(y, expected) && quiet(), "40 dispatches of one pass, each with constants of its own (16 KB, some 400 "
                                                     "KB), ran in order with their own bytes (" +
                                                         std::to_string(wrongIn(y, expected)) + " wrong)");
        }
        {
            printf("-- BG3 gets its Metal 3 queue back in the middle of its frames, with three loader threads at work\n");
            static Game g5((id<MTLCommandQueue>)queueStandIn());
            Game &h = g5;
            __block bool gave = false, busy = false;
            id<MTLSharedEvent> e = [dev newSharedEvent], gate = [dev newSharedEvent];
            __block id<MTLCommandBuffer> open;
            __block int before = 0;
            id<MTLBuffer> x = shared(1024);
            id<MTLCommandBuffer> __block tail;
            Result r5 = run(h, ^{
              *(void **)(h.r + 0x68) = h.r;
              busy = !queueGive(h.r, e, 1);
              *(void **)(h.r + 0x68) = nullptr;
              open = [h.device() commandBuffer];
              id<MTLBlitCommandEncoder> blit = [open blitCommandEncoder];
              [blit fillBuffer:x range:NSMakeRange(0, 1024) value:9];
              [blit endEncoding];
              {
                  std::lock_guard<std::mutex> hold(orderLock);
                  [queue4 waitForEvent:gate value:1];
              }
              std::thread([gate] {
                  usleep(150000);
                  gate.signaledValue = 1;
              }).detach();
              gave = queueGive(h.r, e, 1);
              before = onReal;
              const bool early = e.signaledValue >= 1;
              gave = gave && !early && !queueStandIn() && *(void **)(h.d + 0x850) == was && *(void **)(h.m + 0x10) == was &&
                     *(void **)(h.r + 0x20) == was && *(void **)(h.r2 + 0x20) == was &&
                     !queueIs((__bridge id) * (void **)(h.r + 0x28));
              [open commit];
              gave = gave && !wrongIn(x, 0x09090909);
            });
            {
                id<MTLCommandBuffer> b = [real commandBuffer];
                [b commit];
                [b waitUntilCompleted];
            }
            size_t d5 = 0;
            auto last = bytesOf({h.a, h.out, h.shown, h.fill}, {h.t, h.arr, h.copy, h.target});
            for (size_t i = 0; i < std::min(r3.bytes.size(), last.size()); i++) d5 += r3.bytes[i] != last[i];
            expect(busy && gave, "not while BG3 has an encoder open; then all four places and the frame buffer are Metal 3 "
                                 "again, and a command buffer begun before is done when its commit returns");
            expect(last.size() == r3.bytes.size() && !d5 && !r5.stuck && !r5.wrong && r5.handlers == r3.handlers &&
                       onReal > before + 20,
                   "every frame's result is the same bytes as on Metal 3 alone, though our queue was held back 150 ms at the "
                   "switch (" +
                       std::to_string(d5) + " differ)");
            const bool cool = queueCool();
            size_t pinned = 0;
            {
                std::lock_guard<std::mutex> hold(bq::g.lock);
                for (auto &i : bq::g.held) pinned += i.second.pins != 0;
                pinned = bq::g.held.size() - pinned;
            }
            expect(cool && !pinned && quiet(), "then the stand-in lets go of BG3's buffers and textures");
        }
        {
            id<MTLCommandBuffer> b = [q commandBuffer];
            [b commit];
            [b waitUntilCompleted];
        }
        expect(quiet(), "nothing left");
        printf("%s\n", failures ? "FAILED" : "all passed");
        return failures != 0;
    }
}

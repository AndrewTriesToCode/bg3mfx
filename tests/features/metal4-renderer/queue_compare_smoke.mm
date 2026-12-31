// The stand-in for BG3's queue (Queue.h) against Metal 3: texture formats and shapes, draws, late work and threads, compared
// byte for byte.
#define BG3MFX_METAL4_TEST 1
#import <Metal/Metal.h>
#include "features/metal4-renderer/Queue.h"
#include <thread>
#include <functional>
#include <atomic>
#import <QuartzCore/QuartzCore.h>
static NSString *const Source = @R"(
#include <metal_stdlib>
using namespace metal;
kernel void Slow(device uint *x [[buffer(0)]], device uint *y [[buffer(1)]], constant uint &rounds [[buffer(2)]], uint3 id [[thread_position_in_grid]]) {
    uint a = id.x; for (uint i = 0; i < rounds; i++) a = a * 1664525u + x[1 + (a >> 13)] + 1013904223u; y[id.x] = x[0] + x[1 + (a >> 13)]; } // x is zero but for x[0], which the compiler cannot know: the loop stays, and x[0] is read last
struct VIn { float2 p [[attribute(0)]]; float2 uv [[attribute(1)]]; };
struct V { float4 p [[position]]; float2 uv; };
vertex V Vert(VIn in [[stage_in]], uint inst [[instance_id]]) { V o; o.p = float4(in.p.x + float(inst) * 0.5, in.p.y, 0.5, 1); o.uv = in.uv; return o; }
fragment float4 Frag(V in [[stage_in]], constant float4 &tint [[buffer(0)]]) { return float4(in.uv, 0.25, 1) * tint; }
)";
static id<MTLDevice> dev;
static id<MTLCommandQueue> q3;
static id<MTL4CommandQueue> q4;
static id<MTLComputePipelineState> slow;
static id<MTLRenderPipelineState> draw;
static id<MTLDepthStencilState> stencilEqual;
static int failures;
static void expect(bool ok, const std::string &what) {
    printf("  %s  %s\n", ok ? "ok  " : "FAIL", what.c_str());
    failures += !ok;
}
static std::mutex saidLock, orderLock;
static std::vector<std::string> said;
static void fatal(const std::string &what) {
    std::lock_guard<std::mutex> hold(saidLock);
    said.push_back(what);
}
static bool quiet() {
    std::lock_guard<std::mutex> hold(saidLock);
    for (auto &s : said) printf("      ERROR: %s\n", s.c_str());
    bool none = said.empty();
    said.clear();
    return none;
}
static std::string firstSaid() {
    std::lock_guard<std::mutex> hold(saidLock);
    std::string s = said.empty() ? "" : said[0];
    said.clear();
    return s;
}
typedef std::vector<uint8_t> Bytes;
static void fill(id<MTLBuffer> b, uint32_t seed) {
    auto *p = (uint8_t *)b.contents;
    for (NSUInteger i = 0; i < b.length; i++) {
        seed = seed * 1664525u + 1013904223u;
        p[i] = seed >> 24;
    }
}
static void add(Bytes &out, id<MTLBuffer> b, size_t n) {
    out.insert(out.end(), (uint8_t *)b.contents, (uint8_t *)b.contents + n);
}
static void run(id q, void (^body)(id<MTLBlitCommandEncoder>)) {
    id<MTLCommandBuffer> cb = [q commandBuffer];
    id<MTLBlitCommandEncoder> e = [cb blitCommandEncoder];
    body(e);
    [e endEncoding];
    [cb commit];
    [cb waitUntilCompleted];
}
struct Level {
    NSUInteger w, h, row, bytes;
};
static Level levelOf(NSUInteger side, NSUInteger level, NSUInteger block, NSUInteger blockBytes) {
    NSUInteger w = MAX(side >> level, 1), h = w, bw = (w + block - 1) / block;
    return {w, h, bw * blockBytes, bw * bw * blockBytes};
}

// C1: compressed and plain formats, a whole mip chain uploaded from one staging buffer as GPUDevice::CreateTexture does, each
// level read back
static Bytes formats(id q) {
    Bytes out;
    struct F {
        MTLPixelFormat f;
        NSUInteger block, bytes;
        const char *name;
    } all[] = {{MTLPixelFormatBC1_RGBA, 4, 8, "BC1"},         {MTLPixelFormatBC3_RGBA_sRGB, 4, 16, "BC3 sRGB"},
               {MTLPixelFormatBC5_RGUnorm, 4, 16, "BC5"},     {MTLPixelFormatBC7_RGBAUnorm, 4, 16, "BC7"},
               {MTLPixelFormatBC6H_RGBUfloat, 4, 16, "BC6H"}, {MTLPixelFormatBC4_RUnorm, 4, 8, "BC4"},
               {MTLPixelFormatRGBA8Unorm, 1, 4, "RGBA8"},     {MTLPixelFormatR32Float, 1, 4, "R32F"},
               {MTLPixelFormatRGBA32Float, 1, 16, "RGBA32F"}, {MTLPixelFormatRG16Unorm, 1, 4, "RG16"},
               {MTLPixelFormatR8Unorm, 1, 1, "R8"},           {MTLPixelFormatRGB10A2Unorm, 1, 4, "RGB10A2"}};
    uint32_t seed = 7;
    for (auto &f : all) {
        MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:f.f width:64 height:64 mipmapped:YES];
        td.storageMode = MTLStorageModePrivate;
        td.usage = MTLTextureUsageShaderRead;
        id<MTLTexture> t = [dev newTextureWithDescriptor:td], t2 = [dev newTextureWithDescriptor:td];
        NSUInteger total = 0;
        for (NSUInteger l = 0; l < t.mipmapLevelCount; l++) total += levelOf(64, l, f.block, f.bytes).bytes;
        id<MTLBuffer> staging = [dev newBufferWithLength:total options:MTLResourceStorageModeShared],
                      back = [dev newBufferWithLength:total options:MTLResourceStorageModeShared];
        fill(staging, seed++);
        run(q, ^(id<MTLBlitCommandEncoder> e) {
          NSUInteger at = 0;
          for (NSUInteger l = 0; l < t.mipmapLevelCount; l++) {
              Level v = levelOf(64, l, f.block, f.bytes);
              [e copyFromBuffer:staging
                         sourceOffset:at
                    sourceBytesPerRow:v.row
                  sourceBytesPerImage:v.bytes
                           sourceSize:MTLSizeMake(v.w, v.h, 1)
                            toTexture:t
                     destinationSlice:0
                     destinationLevel:l
                    destinationOrigin:MTLOriginMake(0, 0, 0)];
              at += v.bytes;
          }
        });
        run(q,
            ^(id<MTLBlitCommandEncoder> e) { [e copyFromTexture:t toTexture:t2]; }); // the whole texture, as BG3's two sites do
        run(q, ^(id<MTLBlitCommandEncoder> e) {
          NSUInteger at = 0;
          for (NSUInteger l = 0; l < t.mipmapLevelCount; l++) {
              Level v = levelOf(64, l, f.block, f.bytes);
              [e copyFromTexture:t2
                               sourceSlice:0
                               sourceLevel:l
                              sourceOrigin:MTLOriginMake(0, 0, 0)
                                sourceSize:MTLSizeMake(v.w, v.h, 1)
                                  toBuffer:back
                         destinationOffset:at
                    destinationBytesPerRow:v.row
                  destinationBytesPerImage:v.bytes];
              at += v.bytes;
          }
        });
        if (memcmp(staging.contents, back.contents, total))
            printf("      %s: read back differs from what was uploaded (%s)\n", f.name, q == (id)q3 ? "Metal 3" : "stand-in");
        add(out, back, total);
    }
    return out;
}
// C2: arrays, cubes and volumes; copies of several slices and levels at once (the texture streamer's call); a view as the
// destination
static Bytes shapes(id q) {
    Bytes out;
    uint32_t seed = 99;
    {
        MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBC7_RGBAUnorm
                                                                                      width:32
                                                                                     height:32
                                                                                  mipmapped:YES];
        td.textureType = MTLTextureType2DArray;
        td.arrayLength = 3;
        td.storageMode = MTLStorageModePrivate;
        id<MTLTexture> a = [dev newTextureWithDescriptor:td];
        td.arrayLength = 5;
        id<MTLTexture> b = [dev newTextureWithDescriptor:td];
        NSUInteger per = 0;
        for (NSUInteger l = 0; l < 6; l++) per += levelOf(32, l, 4, 16).bytes;
        id<MTLBuffer> staging = [dev newBufferWithLength:per * 3 options:MTLResourceStorageModeShared],
                      back = [dev newBufferWithLength:per * 5 options:MTLResourceStorageModeShared];
        fill(staging, seed++);
        memset(back.contents, 0, back.length);
        run(q, ^(id<MTLBlitCommandEncoder> e) {
          [e fillBuffer:back range:NSMakeRange(0, back.length) value:0];
          NSUInteger at = 0;
          for (NSUInteger s = 0; s < 3; s++)
              for (NSUInteger l = 0; l < 6; l++) {
                  Level v = levelOf(32, l, 4, 16);
                  [e copyFromBuffer:staging
                             sourceOffset:at
                        sourceBytesPerRow:v.row
                      sourceBytesPerImage:v.bytes
                               sourceSize:MTLSizeMake(v.w, v.h, 1)
                                toTexture:a
                         destinationSlice:s
                         destinationLevel:l
                        destinationOrigin:MTLOriginMake(0, 0, 0)];
                  at += v.bytes;
              }
          [e copyFromTexture:a
                   sourceSlice:0
                   sourceLevel:0
                     toTexture:b
              destinationSlice:2
              destinationLevel:0
                    sliceCount:3
                    levelCount:6]; // reads what the same encoder just wrote
          [e copyFromTexture:b
                   sourceSlice:3
                   sourceLevel:1
                     toTexture:b
              destinationSlice:0
              destinationLevel:1
                    sliceCount:2
                    levelCount:5]; // and again, within one texture
          at = 0;
          for (NSUInteger s = 0; s < 5; s++)
              for (NSUInteger l = 0; l < 6; l++) {
                  Level v = levelOf(32, l, 4, 16);
                  if (s >= 2 || l >= 1)
                      [e copyFromTexture:b
                                       sourceSlice:s
                                       sourceLevel:l
                                      sourceOrigin:MTLOriginMake(0, 0, 0)
                                        sourceSize:MTLSizeMake(v.w, v.h, 1)
                                          toBuffer:back
                                 destinationOffset:at
                            destinationBytesPerRow:v.row
                          destinationBytesPerImage:v.bytes];
                  at += v.bytes;
              }
        });
        add(out, back, back.length);
    }
    {
        MTLTextureDescriptor *td = [MTLTextureDescriptor textureCubeDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                         size:16
                                                                                    mipmapped:NO];
        td.storageMode = MTLStorageModePrivate;
        id<MTLTexture> cube = [dev newTextureWithDescriptor:td];
        id<MTLTexture> face = [cube newTextureViewWithPixelFormat:MTLPixelFormatRGBA8Unorm_sRGB
                                                      textureType:MTLTextureType2D
                                                           levels:NSMakeRange(0, 1)
                                                           slices:NSMakeRange(4, 1)];
        id<MTLBuffer> staging = [dev newBufferWithLength:16 * 16 * 4 * 7 options:MTLResourceStorageModeShared],
                      back = [dev newBufferWithLength:16 * 16 * 4 * 6 options:MTLResourceStorageModeShared];
        fill(staging, seed++);
        run(q, ^(id<MTLBlitCommandEncoder> e) {
          for (NSUInteger s = 0; s < 6; s++)
              [e copyFromBuffer:staging
                         sourceOffset:s * 1024
                    sourceBytesPerRow:64
                  sourceBytesPerImage:1024
                           sourceSize:MTLSizeMake(16, 16, 1)
                            toTexture:cube
                     destinationSlice:s
                     destinationLevel:0
                    destinationOrigin:MTLOriginMake(0, 0, 0)];
          [e copyFromBuffer:staging
                     sourceOffset:6 * 1024
                sourceBytesPerRow:64
              sourceBytesPerImage:1024
                       sourceSize:MTLSizeMake(16, 16, 1)
                        toTexture:face
                 destinationSlice:0
                 destinationLevel:0
                destinationOrigin:MTLOriginMake(0, 0, 0)]; // through a view: the same face 4, later, so it must win
          for (NSUInteger s = 0; s < 6; s++)
              [e copyFromTexture:cube
                               sourceSlice:s
                               sourceLevel:0
                              sourceOrigin:MTLOriginMake(0, 0, 0)
                                sourceSize:MTLSizeMake(16, 16, 1)
                                  toBuffer:back
                         destinationOffset:s * 1024
                    destinationBytesPerRow:64
                  destinationBytesPerImage:1024];
        });
        if (memcmp((char *)back.contents + 4 * 1024, (char *)staging.contents + 6 * 1024, 1024))
            printf("      cube: face 4 is not what the later copy through a view wrote (%s)\n",
                   q == (id)q3 ? "Metal 3" : "stand-in");
        add(out, back, back.length);
    }
    {
        MTLTextureDescriptor *td = [MTLTextureDescriptor new];
        td.textureType = MTLTextureType3D;
        td.pixelFormat = MTLPixelFormatRGBA8Unorm;
        td.width = td.height = td.depth = 16;
        td.storageMode = MTLStorageModePrivate;
        id<MTLTexture> vol = [dev newTextureWithDescriptor:td];
        id<MTLBuffer> staging = [dev newBufferWithLength:16 * 16 * 16 * 4 options:MTLResourceStorageModeShared],
                      back = [dev newBufferWithLength:16 * 16 * 16 * 4 options:MTLResourceStorageModeShared];
        fill(staging, seed++);
        run(q, ^(id<MTLBlitCommandEncoder> e) {
          [e copyFromBuffer:staging
                     sourceOffset:0
                sourceBytesPerRow:64
              sourceBytesPerImage:1024
                       sourceSize:MTLSizeMake(16, 16, 16)
                        toTexture:vol
                 destinationSlice:0
                 destinationLevel:0
                destinationOrigin:MTLOriginMake(0, 0, 0)];
          [e copyFromTexture:vol
                           sourceSlice:0
                           sourceLevel:0
                          sourceOrigin:MTLOriginMake(0, 0, 0)
                            sourceSize:MTLSizeMake(16, 16, 16)
                              toBuffer:back
                     destinationOffset:0
                destinationBytesPerRow:64
              destinationBytesPerImage:1024];
        });
        add(out, back, back.length);
    }
    {
        MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatDepth32Float
                                                                                      width:32
                                                                                     height:32
                                                                                  mipmapped:NO];
        td.storageMode = MTLStorageModePrivate;
        td.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget;
        id<MTLTexture> depth = [dev newTextureWithDescriptor:td];
        id<MTLBuffer> staging = [dev newBufferWithLength:32 * 32 * 4 options:MTLResourceStorageModeShared],
                      back = [dev newBufferWithLength:32 * 32 * 4 options:MTLResourceStorageModeShared];
        auto *p = (float *)staging.contents;
        for (int i = 0; i < 1024; i++) p[i] = (i % 97) / 97.0f;
        run(q, ^(id<MTLBlitCommandEncoder> e) {
          [e copyFromBuffer:staging
                     sourceOffset:0
                sourceBytesPerRow:128
              sourceBytesPerImage:4096
                       sourceSize:MTLSizeMake(32, 32, 1)
                        toTexture:depth
                 destinationSlice:0
                 destinationLevel:0
                destinationOrigin:MTLOriginMake(0, 0, 0)];
          [e copyFromTexture:depth
                           sourceSlice:0
                           sourceLevel:0
                          sourceOrigin:MTLOriginMake(0, 0, 0)
                            sourceSize:MTLSizeMake(32, 32, 1)
                              toBuffer:back
                     destinationOffset:0
                destinationBytesPerRow:128
              destinationBytesPerImage:4096];
        });
        add(out, back, back.length);
    }
    return out;
}
// C3: a render pass as BG3's pipelines are: vertex descriptor, 16-bit indices with an offset, base vertex, instances, a buffer
// offset changed between draws, stencil test with a reference value, scissor
static Bytes render(id q) {
    Bytes out;
    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                  width:64
                                                                                 height:64
                                                                              mipmapped:NO];
    td.storageMode = MTLStorageModePrivate;
    td.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    id<MTLTexture> color = [dev newTextureWithDescriptor:td];
    td.pixelFormat = MTLPixelFormatDepth32Float_Stencil8;
    id<MTLTexture> ds = [dev newTextureWithDescriptor:td];
    id<MTLBuffer> back = [dev newBufferWithLength:64 * 64 * 4 options:MTLResourceStorageModeShared];
    float quad[2][4][4] = {{{-1, -1, 0, 0}, {-0.5f, -1, 1, 0}, {-1, 1, 0, 1}, {-0.5f, 1, 1, 1}},
                           {{0, -1, 0.5f, 0.5f}, {0.5f, -1, 1, 0.5f}, {0, 0, 0.5f, 1}, {0.5f, 0, 1, 1}}};
    uint16_t idx[] = {9, 9, 9, 0, 1, 2, 2, 1, 3};
    id<MTLBuffer> vb = [dev newBufferWithLength:256 options:MTLResourceStorageModeShared],
                  ib = [dev newBufferWithBytes:idx length:sizeof idx options:MTLResourceStorageModeShared];
    memset(vb.contents, 0, 256);
    memcpy((char *)vb.contents + 32, quad, sizeof quad); // quad 0 at 32, quad 1 at 96
    id<MTLCommandBuffer> cb = [q commandBufferWithUnretainedReferences];
    MTLRenderPassDescriptor *clear = [MTLRenderPassDescriptor new];
    clear.depthAttachment.texture = ds;
    clear.depthAttachment.loadAction = MTLLoadActionClear;
    clear.depthAttachment.clearDepth = 1;
    clear.depthAttachment.storeAction = MTLStoreActionStore;
    clear.stencilAttachment.texture = ds;
    clear.stencilAttachment.loadAction = MTLLoadActionClear;
    clear.stencilAttachment.clearStencil = 5;
    clear.stencilAttachment.storeAction = MTLStoreActionStore;
    {
        id<MTLRenderCommandEncoder> e = [cb renderCommandEncoderWithDescriptor:clear];
        [e setLabel:@"clear"];
        [e endEncoding];
    } // ClearTextures: a pass of depth and stencil only
    MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor new];
    p.colorAttachments[0].texture = color;
    p.colorAttachments[0].loadAction = MTLLoadActionClear;
    p.colorAttachments[0].clearColor = MTLClearColorMake(0.1, 0.2, 0.3, 1);
    p.colorAttachments[0].storeAction = MTLStoreActionStore;
    p.depthAttachment.texture = ds;
    p.depthAttachment.loadAction = MTLLoadActionLoad;
    p.depthAttachment.storeAction = MTLStoreActionStore;
    p.stencilAttachment.texture = ds;
    p.stencilAttachment.loadAction = MTLLoadActionLoad;
    p.stencilAttachment.storeAction = MTLStoreActionStore;
    id<MTLRenderCommandEncoder> e = [cb renderCommandEncoderWithDescriptor:p];
    [e setRenderPipelineState:draw];
    [e setDepthStencilState:stencilEqual];
    [e setCullMode:MTLCullModeNone];
    [e setViewport:(MTLViewport){0, 0, 64, 64, 0, 1}];
    [e setScissorRect:(MTLScissorRect){0, 4, 64, 56}];
    float tint[4] = {1, 1, 1, 1}, half[4] = {0.5f, 0.5f, 0.5f, 1};
    [e setVertexBuffer:vb offset:32 atIndex:3];
    [e setFragmentBytes:tint length:16 atIndex:0];
    [e setStencilReferenceValue:5];
    [e drawIndexedPrimitives:MTLPrimitiveTypeTriangle
                  indexCount:6
                   indexType:MTLIndexTypeUInt16
                 indexBuffer:ib
           indexBufferOffset:6
               instanceCount:2
                  baseVertex:0
                baseInstance:0]; // passes the stencil test: two instances
    [e setFragmentBytes:half length:16 atIndex:0];
    [e drawIndexedPrimitives:MTLPrimitiveTypeTriangle
                  indexCount:6
                   indexType:MTLIndexTypeUInt16
                 indexBuffer:ib
           indexBufferOffset:6
               instanceCount:1
                  baseVertex:4
                baseInstance:0]; // base vertex 4: the second quad
    [e setStencilReferenceValue:3];
    [e setVertexBufferOffset:96 atIndex:3];
    [e setFragmentBytes:tint length:16 atIndex:0];
    [e drawIndexedPrimitives:MTLPrimitiveTypeTriangle
                  indexCount:6
                   indexType:MTLIndexTypeUInt16
                 indexBuffer:ib
           indexBufferOffset:6]; // fails the stencil test: must leave no trace
    [e setStencilReferenceValue:5];
    [e setDepthBias:0.01f slopeScale:1 clamp:0.1f];
    [e setTriangleFillMode:MTLTriangleFillModeFill];
    [e setDepthClipMode:MTLDepthClipModeClamp];
    [e drawPrimitives:MTLPrimitiveTypeTriangleStrip
          vertexStart:0
          vertexCount:4]; // the bound offset 96: quad 1 again, same pixels
    [e endEncoding];
    id<MTLBlitCommandEncoder> b = [cb blitCommandEncoder];
    [b copyFromTexture:color
                     sourceSlice:0
                     sourceLevel:0
                    sourceOrigin:MTLOriginMake(0, 0, 0)
                      sourceSize:MTLSizeMake(64, 64, 1)
                        toBuffer:back
               destinationOffset:0
          destinationBytesPerRow:256
        destinationBytesPerImage:64 * 256];
    [b endEncoding];
    [cb commit];
    [cb waitUntilCompleted];
    add(out, back, back.length);
    return out;
}
static void compare(const char *what, Bytes (*f)(id), id standIn) {
    Bytes a = f(q3), b = f(standIn);
    size_t differ = 0, nonzero = 0;
    for (size_t i = 0; i < a.size() && i < b.size(); i++) differ += a[i] != b[i], nonzero += a[i] != 0;
    expect(quiet() && a.size() == b.size() && !differ && nonzero > a.size() / 8,
           std::string(what) + ": " + std::to_string(a.size()) + " bytes, " + std::to_string(differ) + " differ from Metal 3");
}

int main() {
    @autoreleasepool {
        dev = MTLCreateSystemDefaultDevice();
        q3 = [dev newCommandQueue];
        q4 = [dev newMTL4CommandQueue];
        NSError *error = nil;
        id<MTLLibrary> lib = [dev newLibraryWithSource:Source options:nil error:&error];
        if (!lib) {
            printf("no library: %s\n", error.description.UTF8String);
            return 1;
        }
        slow = [dev newComputePipelineStateWithFunction:[lib newFunctionWithName:@"Slow"] error:&error];
        MTLRenderPipelineDescriptor *pd = [MTLRenderPipelineDescriptor new];
        pd.vertexFunction = [lib newFunctionWithName:@"Vert"];
        pd.fragmentFunction = [lib newFunctionWithName:@"Frag"];
        pd.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
        pd.depthAttachmentPixelFormat = pd.stencilAttachmentPixelFormat = MTLPixelFormatDepth32Float_Stencil8;
        MTLVertexDescriptor *vd = [MTLVertexDescriptor new];
        vd.attributes[0].format = MTLVertexFormatFloat2;
        vd.attributes[0].bufferIndex = 3;
        vd.attributes[1].format = MTLVertexFormatFloat2;
        vd.attributes[1].offset = 8;
        vd.attributes[1].bufferIndex = 3;
        vd.layouts[3].stride = 16;
        pd.vertexDescriptor = vd;
        draw = [dev newRenderPipelineStateWithDescriptor:pd error:&error];
        MTLDepthStencilDescriptor *dd = [MTLDepthStencilDescriptor new];
        dd.depthCompareFunction = MTLCompareFunctionAlways;
        MTLStencilDescriptor *sd = [MTLStencilDescriptor new];
        sd.stencilCompareFunction = MTLCompareFunctionEqual;
        dd.frontFaceStencil = dd.backFaceStencil = sd;
        stencilEqual = [dev newDepthStencilStateWithDescriptor:dd];
        if (!slow || !draw) {
            printf("no pipeline: %s\n", error.description.UTF8String);
            return 1;
        }
        queueStart({q4, fatal, [] {}, &orderLock, nullptr, nullptr});
        id standIn = bq::g.queue;
        expect(quiet() && standIn, "the stand-in starts");
        printf("-- the same blits and draws on Metal 3 and through the stand-in\n");
        compare(
            "12 formats, 6 of them compressed: a mip chain from one staging buffer, a whole-texture copy, each level read back",
            formats, standIn);
        compare("array, cube, volume and depth textures; copies of several slices and levels in one encoder that read what it "
                "just wrote; a view as destination",
                shapes, standIn);
        compare("a pass with a vertex descriptor, indices at an offset, base vertex, instances, a changed buffer offset, a "
                "stencil test and a clear-only pass before it",
                render, standIn);

        printf("-- late on purpose: a slow pass of ours that reads a buffer, then BG3's write to it, committed right behind\n");
        {
            const uint32_t Rounds = 100000;
            id<MTLBuffer> x = [dev newBufferWithLength:4 << 20 options:MTLResourceStorageModeShared],
                          y = [dev newBufferWithLength:4096 * 4 options:MTLResourceStorageModeShared],
                          rounds = [dev newBufferWithBytes:&Rounds length:4 options:MTLResourceStorageModeShared],
                          fresh = [dev newBufferWithLength:4 options:MTLResourceStorageModeShared];
            id<MTLResidencySet> set = [dev newResidencySetWithDescriptor:[MTLResidencySetDescriptor new] error:&error];
            for (id b in @[ x, y, rounds ]) [set addAllocation:b];
            [set commit];
            [q4 addResidencySet:set];
            MTL4ArgumentTableDescriptor *ad = [MTL4ArgumentTableDescriptor new];
            ad.maxBufferBindCount = 3;
            id<MTL4ArgumentTable> table = [dev newArgumentTableWithDescriptor:ad error:&error];
            id<MTL4CommandAllocator> alloc = [dev newCommandAllocator];
            id<MTL4CommandBuffer> ours = [dev newCommandBuffer];
            int wrong = 0, runs = 6;
            for (int n = 0; n < runs; n++) {
                memset(x.contents, 0, x.length);
                *(uint32_t *)x.contents = 1;
                memset(y.contents, 0, y.length);
                *(uint32_t *)fresh.contents = 2;
                [alloc reset];
                [ours beginCommandBufferWithAllocator:alloc];
                id<MTL4ComputeCommandEncoder> k = [ours computeCommandEncoder];
                [k barrierAfterQueueStages:MTLStageDispatch | MTLStageBlit
                              beforeStages:MTLStageDispatch
                         visibilityOptions:MTL4VisibilityOptionDevice];
                [k setComputePipelineState:slow];
                [table setAddress:x.gpuAddress atIndex:0];
                [table setAddress:y.gpuAddress atIndex:1];
                [table setAddress:rounds.gpuAddress atIndex:2];
                [k setArgumentTable:table];
                [k dispatchThreads:MTLSizeMake(4096, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
                [k endEncoding];
                [ours endCommandBuffer]; // our pass ends with no barrier towards later work: the later work has to wait by itself
                id<MTLCommandBuffer> cb = [standIn commandBuffer];
                id<MTLBlitCommandEncoder> e = [cb blitCommandEncoder];
                [e copyFromBuffer:fresh sourceOffset:0 toBuffer:x destinationOffset:0 size:4];
                [e endEncoding];
                {
                    std::lock_guard<std::mutex> hold(orderLock);
                    [q4 commit:&ours count:1];
                }
                [cb commit];
                [cb waitUntilCompleted];
                auto *r = (uint32_t *)y.contents;
                int bad = 0;
                for (int i = 0; i < 4096; i++) bad += r[i] != 1;
                wrong += bad != 0;
                if (bad) printf("      run %d: %d of 4096 threads of our earlier pass read BG3's later write\n", n, bad);
            }
            expect(quiet() && !wrong, "our earlier pass reads the old value in " + std::to_string(runs) +
                                          " runs, though it ends later than BG3's copy could start (" + std::to_string(wrong) +
                                          " wrong)");
        }

        printf("-- late on purpose, the other way round: a slow dispatch of BG3's, then a pass of ours that has no barrier of "
               "its own\n");
        {
            const uint32_t Rounds = 100000;
            id<MTLBuffer> x = [dev newBufferWithLength:4 << 20 options:MTLResourceStorageModeShared],
                          y = [dev newBufferWithLength:4 << 20 options:MTLResourceStorageModeShared],
                          z = [dev newBufferWithLength:4096 * 4 options:MTLResourceStorageModeShared],
                          w = [dev newBufferWithLength:4096 * 4 options:MTLResourceStorageModeShared],
                          one = [dev newBufferWithBytes:(uint32_t[]){1} length:4 options:MTLResourceStorageModeShared];
            id<MTLResidencySet> set = [dev newResidencySetWithDescriptor:[MTLResidencySetDescriptor new] error:&error];
            for (id b in @[ x, y, z, w, one ]) [set addAllocation:b];
            [set commit];
            [q4 addResidencySet:set];
            MTL4ArgumentTableDescriptor *ad = [MTL4ArgumentTableDescriptor new];
            ad.maxBufferBindCount = 3;
            id<MTL4ArgumentTable> table = [dev newArgumentTableWithDescriptor:ad error:&error];
            id<MTL4CommandAllocator> alloc = [dev newCommandAllocator];
            id<MTL4CommandBuffer> ours = [dev newCommandBuffer];
            int wrongCopy = 0, wrongRead = 0, runs = 6;
            for (int n = 0; n < runs; n++) {
                memset(x.contents, 0, x.length);
                *(uint32_t *)x.contents = 7 + n;
                memset(y.contents, 0, y.length);
                memset(z.contents, 0, z.length);
                memset(w.contents, 0, w.length);
                id<MTLCommandBuffer> cb = [standIn commandBufferWithUnretainedReferences];
                id<MTLComputeCommandEncoder> e = [cb computeCommandEncoderWithDispatchType:MTLDispatchTypeSerial];
                [e setComputePipelineState:slow];
                [e setBuffer:x offset:0 atIndex:0];
                [e setBuffer:y offset:0 atIndex:1];
                [e setBytes:&Rounds length:4 atIndex:2];
                [e dispatchThreads:MTLSizeMake(4096, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
                [e endEncoding]; // BG3's compute pass in its frame buffer, ahead of our frame: y = 7 + n, late
                [alloc reset];
                [ours beginCommandBufferWithAllocator:alloc];
                id<MTL4ComputeCommandEncoder> k = [ours computeCommandEncoder];
                [k copyFromBuffer:y sourceOffset:0 toBuffer:z destinationOffset:0 size:4096 * 4]; // ours: a copy of y ...
                [k setComputePipelineState:slow];
                [table setAddress:y.gpuAddress atIndex:0];
                [table setAddress:w.gpuAddress atIndex:1];
                [table setAddress:one.gpuAddress atIndex:2];
                [k setArgumentTable:table];
                [k dispatchThreads:MTLSizeMake(4096, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
                [k endEncoding];
                [ours endCommandBuffer]; // ... and a dispatch that reads y[0]
                [cb commit];
                {
                    std::lock_guard<std::mutex> hold(orderLock);
                    [q4 commit:&ours count:1];
                }
                id<MTLCommandBuffer> last = [standIn commandBuffer];
                [last commit];
                [last waitUntilCompleted];
                int badCopy = 0, badRead = 0;
                auto *Y = (uint32_t *)y.contents;
                for (uint32_t i = 0; i < 4096; i++) {
                    uint32_t a = i * 1664525u + Y[1 + (i >> 13)] + 1013904223u;
                    badCopy += ((uint32_t *)z.contents)[i] != uint32_t(7 + n) || Y[i] != uint32_t(7 + n);
                    badRead += ((uint32_t *)w.contents)[i] != Y[0] + Y[1 + (a >> 13)];
                }
                wrongCopy += badCopy != 0;
                wrongRead += badRead != 0;
                if (badCopy || badRead)
                    printf("      run %d: our copy saw %d stale values, our dispatch %d\n", n, badCopy, badRead);
            }
            expect(quiet() && !wrongCopy && !wrongRead, "our pass, committed behind BG3's slow dispatch and without a barrier of "
                                                        "its own, sees what BG3 wrote, in a copy and in a dispatch (" +
                                                            std::to_string(wrongCopy) + " and " + std::to_string(wrongRead) +
                                                            " of " + std::to_string(runs) + " runs wrong)");
        }

        printf("-- threads: 8 loaders share a target buffer and a source texture, each command buffer with a staging buffer of "
               "its own that the loader lets go at once\n");
        {
            const int Threads = 8, Each = 150, Piece = 256;
            id<MTLBuffer> target = [dev newBufferWithLength:Threads * Each * Piece options:MTLResourceStorageModePrivate],
                          back = [dev newBufferWithLength:Threads * Each * Piece options:MTLResourceStorageModeShared];
            MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                          width:8
                                                                                         height:8
                                                                                      mipmapped:NO];
            td.storageMode = MTLStorageModePrivate;
            id<MTLTexture> shared = [dev newTextureWithDescriptor:td];
            id<MTLBuffer> texel = [dev newBufferWithLength:256 options:MTLResourceStorageModeShared];
            fill(texel, 5);
            run(standIn, ^(id<MTLBlitCommandEncoder> e) {
              [e copyFromBuffer:texel
                         sourceOffset:0
                    sourceBytesPerRow:32
                  sourceBytesPerImage:256
                           sourceSize:MTLSizeMake(8, 8, 1)
                            toTexture:shared
                     destinationSlice:0
                     destinationLevel:0
                    destinationOrigin:MTLOriginMake(0, 0, 0)];
            });
            static std::atomic<int> handlers{0}, texWrong{0};
            std::vector<std::thread> pool;
            NSMutableArray *reads = [NSMutableArray array];
            for (int t = 0; t < Threads; t++)
                [reads addObject:[dev newBufferWithLength:256 options:MTLResourceStorageModeShared]];
            for (int t = 0; t < Threads; t++)
                pool.emplace_back([&, t] {
                    for (int i = 0; i < Each; i++) @autoreleasepool {
                            id<MTLBuffer> staging = [dev newBufferWithLength:Piece options:MTLResourceStorageModeShared];
                            memset(staging.contents, 1 + (t * Each + i) % 251, Piece);
                            __weak id<MTLBuffer> gone = staging;
                            (void)gone;
                            id<MTLCommandBuffer> cb = [standIn commandBuffer];
                            id<MTLBlitCommandEncoder> e = [cb blitCommandEncoder];
                            [e copyFromBuffer:staging
                                     sourceOffset:0
                                         toBuffer:target
                                destinationOffset:(t * Each + i) * Piece
                                             size:Piece];
                            if (i % 10 == 0)
                                [e copyFromTexture:shared
                                                 sourceSlice:0
                                                 sourceLevel:0
                                                sourceOrigin:MTLOriginMake(0, 0, 0)
                                                  sourceSize:MTLSizeMake(8, 8, 1)
                                                    toBuffer:reads[t]
                                           destinationOffset:0
                                      destinationBytesPerRow:32
                                    destinationBytesPerImage:256];
                            [e endEncoding];
                            [cb addCompletedHandler:^(id<MTLCommandBuffer> b) {
                              [staging setPurgeableState:MTLPurgeableStateEmpty];
                              handlers++;
                            }];
                            [cb commit];
                            if (i % 50 == 49) {
                                [cb waitUntilCompleted];
                                texWrong += memcmp(((id<MTLBuffer>)reads[t]).contents, texel.contents, 256) != 0;
                            }
                        }
                });
            for (auto &t : pool) t.join();
            run(standIn, ^(id<MTLBlitCommandEncoder> e) {
              [e copyFromBuffer:target sourceOffset:0 toBuffer:back destinationOffset:0 size:target.length];
            });
            for (int i = 0; i < 200 && handlers < Threads * Each; i++) [NSThread sleepForTimeInterval:0.005];
            size_t wrong = 0;
            auto *p = (uint8_t *)back.contents;
            for (int n = 0; n < Threads * Each; n++)
                for (int k = 0; k < Piece; k += 85) wrong += p[n * Piece + k] != 1 + n % 251;
            expect(quiet() && !wrong && !texWrong && handlers == Threads * Each,
                   std::to_string(Threads * Each) + " uploads of 8 threads arrived (" + std::to_string(wrong) + " wrong bytes, " +
                       std::to_string(texWrong.load()) + " wrong texture reads), and each handler ran once (" +
                       std::to_string(handlers.load()) + ")");
        }

        printf("-- lifetime: BG3's bare pointer to a command buffer it committed\n");
        for (int n = 0; n < 2; n++) {
            id q = n ? standIn : (id)q3;
            const char *name = n ? "stand-in" : "Metal 3";
            __weak id weakFrame;
            void *bare;
            @autoreleasepool {
                id<MTLCommandBuffer> frame = [q commandBufferWithUnretainedReferences];
                weakFrame = frame;
                bare = (__bridge void *)frame;
                for (int i = 0; i < 300; i++) @autoreleasepool {
                        id<MTLCommandBuffer> up = [q commandBuffer];
                        [up commit];
                    } // a burst of uploads during the frame
                [(__bridge id<MTLCommandBuffer>)bare commit];
                @autoreleasepool {
                    id<MTLCommandBuffer> other = [q commandBuffer];
                    [other commit];
                    [other waitUntilCompleted];
                }
                [NSThread sleepForTimeInterval:0.05];
                @autoreleasepool {
                    for (int i = 0; i < 4; i++) [q commandBuffer];
                }
                expect(weakFrame != nil,
                       std::string(name) + ": inside the pool BG3 made it in, a committed and finished frame buffer is still "
                                           "there after 300 uploads, so BG3's waitUntilCompleted (0x10645d8f4) is safe");
                if (weakFrame) [(__bridge id<MTLCommandBuffer>)bare waitUntilCompleted];
            }
            @autoreleasepool {
                [q commandBuffer];
            }
            printf("      %s: after that pool is gone the buffer is %s\n", name, weakFrame ? "still alive" : "freed");
            quiet();
        }

        printf("-- a handler must not run while earlier work is still on the GPU: BG3's frame semaphore counts on it\n");
        {
            const uint32_t Rounds = 30000;
            id<MTLBuffer> x = [dev newBufferWithLength:4 << 20 options:MTLResourceStorageModeShared],
                          y = [dev newBufferWithLength:65536 * 4 options:MTLResourceStorageModeShared],
                          rounds = [dev newBufferWithBytes:&Rounds length:4 options:MTLResourceStorageModeShared];
            id<MTLResidencySet> set = [dev newResidencySetWithDescriptor:[MTLResidencySetDescriptor new] error:&error];
            for (id b in @[ x, y, rounds ]) [set addAllocation:b];
            [set commit];
            [q4 addResidencySet:set];
            MTL4ArgumentTableDescriptor *ad = [MTL4ArgumentTableDescriptor new];
            ad.maxBufferBindCount = 3;
            id<MTL4ArgumentTable> table = [dev newArgumentTableWithDescriptor:ad error:&error];
            id<MTL4CommandAllocator> alloc = [dev newCommandAllocator];
            id<MTL4CommandBuffer> ours = [dev newCommandBuffer];
            id<MTLSharedEvent> after = [dev newSharedEvent];
            int early[2] = {0, 0};
            const int runs = 4;
            for (int kind = 0; kind < 2; kind++)
                for (int n = 0; n < runs; n++) {
                    const uint64_t v = kind * 100 + n + 1;
                    memset(x.contents, 0, x.length);
                    [alloc reset];
                    [ours beginCommandBufferWithAllocator:alloc];
                    id<MTL4ComputeCommandEncoder> k = [ours computeCommandEncoder];
                    [k setComputePipelineState:slow];
                    [table setAddress:x.gpuAddress atIndex:0];
                    [table setAddress:y.gpuAddress atIndex:1];
                    [table setAddress:rounds.gpuAddress atIndex:2];
                    [k setArgumentTable:table];
                    [k dispatchThreads:MTLSizeMake(65536, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
                    [k endEncoding];
                    [ours endCommandBuffer]; // our frame: slow
                    id<MTLCommandBuffer> cb = [standIn commandBufferWithUnretainedReferences];
                    __block int ranEarly = -1;
                    __block double ranAt = 0;
                    id<MTLBuffer> small = [dev newBufferWithLength:64 options:MTLResourceStorageModePrivate];
                    if (kind) {
                        id<MTLBlitCommandEncoder> e = [cb blitCommandEncoder];
                        [e fillBuffer:small range:NSMakeRange(0, 64) value:1];
                        [e endEncoding];
                    } // kind 0: BG3's frame buffer with nothing in it, as in most frames of ours
                    [cb addCompletedHandler:^(id<MTLCommandBuffer> b) {
                      ranEarly = after.signaledValue < v;
                      ranAt = CACurrentMediaTime();
                    }];
                    double t0 = CACurrentMediaTime();
                    {
                        std::lock_guard<std::mutex> hold(orderLock);
                        [q4 commit:&ours count:1];
                        [q4 signalEvent:after value:v];
                    }
                    [cb commit];
                    [after waitUntilSignaledValue:v timeoutMS:5000];
                    double t1 = CACurrentMediaTime();
                    for (int i = 0; i < 200 && ranEarly < 0; i++) [NSThread sleepForTimeInterval:0.005];
                    early[kind] += ranEarly == 1;
                    printf("      %s: our pass took %.0f ms on the GPU; the handler ran %s (%.0f ms after the commit)\n",
                           kind ? "with a fill " : "empty buffer", (t1 - t0) * 1e3,
                           ranEarly == 1   ? "BEFORE it had finished"
                           : ranEarly == 0 ? "after it"
                                           : "never",
                           (ranAt - t0) * 1e3);
                }
            expect(quiet() && !early[0],
                   "the handler of a frame buffer with nothing encoded waits for our frame committed before it (" +
                       std::to_string(early[0]) + " of " + std::to_string(runs) + " ran early)");
            expect(!early[1], "so does the handler of a buffer with a fill (" + std::to_string(early[1]) + " of " +
                                  std::to_string(runs) + " ran early)");
        }

        printf("-- what a handler reads when BG3 waits\n");
        {
            __block double took3 = -1, took4 = -1;
            for (int n = 0; n < 2; n++) {
                id q = n ? standIn : (id)q3;
                id<MTLBuffer> a = [dev newBufferWithLength:1 << 20 options:MTLResourceStorageModePrivate];
                id<MTLCommandBuffer> cb = [q commandBuffer];
                id<MTLBlitCommandEncoder> e = [cb blitCommandEncoder];
                [e fillBuffer:a range:NSMakeRange(0, 1 << 20) value:3];
                [e endEncoding];
                [cb addCompletedHandler:^(id<MTLCommandBuffer> b) {
                  (n ? took4 : took3) = b.GPUEndTime > 0 && b.GPUEndTime >= b.GPUStartTime ? 1 : 0;
                }];
                [cb commit];
                [cb waitUntilCompleted];
            }
            expect(took3 == 1, "Metal 3: the handler sees the GPU's times");
            expect(quiet() && took4 == 1, "stand-in: the handler that runs from waitUntilCompleted sees the GPU's times too (the "
                                          "host's frameEnd() adds them up)");
        }

        printf("-- calls Metal 3 accepts without its debug layer\n");
        {
            id<MTLBuffer> a = [dev newBufferWithLength:64 options:MTLResourceStorageModeShared];
            MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                          width:8
                                                                                         height:8
                                                                                      mipmapped:NO];
            td.usage = MTLTextureUsageRenderTarget;
            id<MTLTexture> t = [dev newTextureWithDescriptor:td];
            MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor new];
            p.colorAttachments[0].texture = t;
            p.colorAttachments[0].loadAction = MTLLoadActionClear;
            p.colorAttachments[0].storeAction = MTLStoreActionStore;
            id<MTLCommandBuffer> cb = [standIn commandBuffer];
            id<MTLRenderCommandEncoder> e = [cb renderCommandEncoderWithDescriptor:p];
            [e setVertexBuffer:nil offset:0 atIndex:2];
            std::string s1 = firstSaid();
            [e setVertexBuffer:a offset:64 atIndex:2];
            std::string s2 = firstSaid();
            float z = 0;
            [e setFragmentBytes:&z length:0 atIndex:1];
            std::string s3 = firstSaid();
            [e endEncoding];
            [cb commit];
            [cb waitUntilCompleted];
            quiet();
            printf("      unbinding a buffer (nil): %s\n      a buffer bound at its very end (offset == length): %s\n      "
                   "setFragmentBytes of length 0: %s\n",
                   s1.empty() ? "accepted" : s1.c_str(), s2.empty() ? "accepted" : s2.c_str(),
                   s3.empty() ? "accepted" : s3.c_str());
        }
        printf("%s\n", failures ? "FAILED" : "all passed");
        return failures != 0;
    }
}

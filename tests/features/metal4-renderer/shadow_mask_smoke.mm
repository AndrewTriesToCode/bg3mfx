// Improved Shadows' sun shadow mask shader, drawn by the renderer from a made-up list.
#include "features/improved-shadows/ImprovedShadowsShader.h"
#include "FrameFixture.inc"
        // ---- The sun shadow mask fix: BG3MFX's fragment function in a BG3 program, with the G-buffer normal at slot 6, recorded
        // ahead of everything the stage records
        {
            onFatal = [](const char *x) { printf("  fatal: %s\n", x); };
            id<MTLLibrary>
                ml = [dev newLibraryWithSource:@(BG3MFXImprovedShadowsSource) options:nil error:&err],
                vl = [dev
                    newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal; struct Out { float4 position "
                                         @"[[position]]; float3 frustumOffset; }; vertex Out m(uint id [[vertex_id]], constant "
                                         @"float3 &frustum [[buffer(0)]]) { float2 ndc = float2((id << 1) & 2, id & 2) * 2 - 1; "
                                         @"return {float4(ndc, 0, 1), float3(ndc * frustum.xy, 1) * frustum.z}; }"
                                 options:nil
                                   error:&err];
            if (!ml || !vl) {
                NSLog(@"%@", err);
                return 1;
            }
            constexpr int Map = 1024, Square = 64, N = 64;
            enum { Transparent, Up, Tilted };
            struct Shapes {
                float frame[4];
                simd_float4x4 m[3];
                float nearDepth, depthScale;
            } camera{};
            struct {
                float light[3], p0, v1[3], p1, v2[3], p2;
                simd_float4x4 viewToWorld;
            } view{};
            struct {
                int a, b, c;
                float d;
                simd_float4x4 x, y;
            } params{};
            struct {
                float f0, f1, f2, f3, softness, f5, edgeFade;
                simd_float4 depthRange, texelWorld;
                simd_float4x4 cascade[4];
                simd_float4 depthFade, constantBias, minimumRadius;
            } light{};
            struct {
                simd_float4x4 m0, m1, m2;
                float nearDepth, depthScale;
            } cam{};
            (void)camera;
            const float half2 = 0.7f, far = 100;
            cam.nearDepth = 1;
            cam.depthScale = far;
            view.light[1] = 1;
            view.viewToWorld = matrix_identity_float4x4;
            light.softness = 0.1f;
            light.edgeFade = 20;
            light.depthRange = simd_make_float4(10, 10, 10, 10);
            light.texelWorld = simd_make_float4(8.f / Map, 8.f / Map, 8.f / Map, 8.f / Map);
            for (auto &c : light.cascade)
                c = simd_matrix(simd_make_float4(1.f / 8, 0, 0, 0), simd_make_float4(0, 0, 0.01f, 0),
                                simd_make_float4(0, 1.f / 16, 0, 0), simd_make_float4(0.5f, 0, 0.51f, 1));
            light.depthFade = simd_make_float4(100, 100, 100, 100);
            light.constantBias = simd_make_float4(0.01f, 0.01f, 0.01f, 0.01f);
            light.minimumRadius = simd_make_float4(0.0005f, 0.0005f, 0.0005f, 0.0005f);
            simd_float3 frustum = simd_make_float3(half2, half2, far);
            char zero[256]{};
            struct Constant {
                const void *p;
                size_t n;
                int v, f;
                uint64_t at;
            } cs[] = {{&frustum, sizeof frustum, 0, -1, 0},
                      {&params, sizeof params, -1, 0, 0},
                      {&light, sizeof light, -1, 7, 0},
                      {&cam, sizeof cam, -1, 11, 0},
                      {&view, sizeof view, -1, 12, 0},
                      {zero, 16, -1, 13, 0},
                      {zero, 64, -1, 14, 0}};
            uint64_t top = 32768;
            for (auto &c : cs) {
                c.at = top;
                memcpy((char *)ring.contents + top, c.p, c.n);
                top += (c.n + 255) & ~255ull;
            }
            auto image = [&](MTLPixelFormat f, int size, const void *bytes, size_t row, MTLTextureUsage u) {
                auto *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:f width:size height:size mipmapped:NO];
                t.usage = u;
                t.storageMode = MTLStorageModeShared;
                id<MTLTexture> x = [dev newTextureWithDescriptor:t];
                if (bytes) [x replaceRegion:MTLRegionMake2D(0, 0, size, size) mipmapLevel:0 withBytes:bytes bytesPerRow:row];
                return x;
            };
            std::vector<float> depthPx(N * N), map(Map * Map);
            std::vector<uint8_t> noisePx(64 * 64);
            std::vector<uint32_t> zeros(N * N);
            std::vector<_Float16> up(N * N * 2), tilted(N * N * 2);
            for (int i = 0; i < 64 * 64; i++) noisePx[i] = uint8_t((i * 7919u) % 251);
            for (int y = 0; y < Map; y++)
                for (int x = 0; x < Map; x++) map[y * Map + x] = ((x / Square + y / Square) & 1) ? 0.9f : 0;
            for (int y = 0; y < N; y++)
                for (int x = 0; x < N; x++) {
                    float ny = 1 - (y + 0.5f) / N * 2;
                    int i = y * N + x;
                    depthPx[i] = ny < 0 ? -1 / (ny * half2 * far) : 1;
                    up[2 * i] = 0.5f;
                    up[2 * i + 1] = 2.7777778f / 3.5555556f;
                    tilted[2 * i] = 0.8f;
                    tilted[2 * i + 1] = 0.5f;
                }
            const uint32_t nothing = 0;
            auto *sdm = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatDepth32Float
                                                                           width:Map
                                                                          height:Map
                                                                       mipmapped:NO];
            sdm.textureType = MTLTextureType2DArray;
            sdm.arrayLength = 4;
            sdm.usage = MTLTextureUsageShaderRead;
            sdm.storageMode = MTLStorageModePrivate;
            id<MTLTexture> shadowMap = [dev newTextureWithDescriptor:sdm];
            id<MTLBuffer> mapBytes = [dev newBufferWithBytes:map.data() length:map.size() * 4 options:0];
            {
                id<MTLCommandBuffer> c = [q3 commandBuffer];
                id<MTLBlitCommandEncoder> bl = [c blitCommandEncoder];
                for (int s = 0; s < 4; s++)
                    [bl copyFromBuffer:mapBytes
                               sourceOffset:0
                          sourceBytesPerRow:Map * 4
                        sourceBytesPerImage:Map * Map * 4
                                 sourceSize:MTLSizeMake(Map, Map, 1)
                                  toTexture:shadowMap
                           destinationSlice:s
                           destinationLevel:0
                          destinationOrigin:MTLOriginMake(0, 0, 0)];
                [bl endEncoding];
                [c commit];
                [c waitUntilCompleted];
            }
            const auto Read = MTLTextureUsageShaderRead;
            id<MTLTexture> depthT = image(MTLPixelFormatR32Float, N, depthPx.data(), N * 4, Read),
                           g2 = image(MTLPixelFormatRGBA8Unorm, N, zeros.data(), N * 4, Read),
                           g3 = image(MTLPixelFormatRGBA8Unorm, N, zeros.data(), N * 4, Read),
                           noiseT = image(MTLPixelFormatR8Unorm, 64, noisePx.data(), 64, Read),
                           normals[3] = {image(MTLPixelFormatRGBA8Unorm, 1, &nothing, 4, Read),
                                         image(MTLPixelFormatRG16Float, N, up.data(), N * 4, Read),
                                         image(MTLPixelFormatRG16Float, N, tilted.data(), N * 4, Read)},
                           target = image(MTLPixelFormatR32Float, N, nullptr, 0, MTLTextureUsageRenderTarget | Read);
            auto linked = [&](id<MTLTexture> x, uint32_t flags) {
                auto *t = tex(MTLPixelFormatRGBA8Unorm, flags, false);
                keep.push_back(x);
                w(t, 0x38, (__bridge void *)x);
                w(t, 0x10, int(x.width));
                w(t, 0x14, int(x.height));
                const size_t n = texs.size();
                keys.w(8 * (n - 1), t);
                next.w(4 * (n - 2), int(n - 1)).w(4 * (n - 1), -1);
                return t;
            };
            auto *oDepth = linked(depthT, 8), *o2 = linked(g2, 8), *o3 = linked(g3, 8), *oNoise = linked(noiseT, 0),
                 *oShadow = linked(shadowMap, 0x40), *oTarget = linked(target, 8);
            uint8_t *oNormal[3] = {nullptr, linked(normals[1], 8), linked(normals[2], 8)};
            auto *oldDefault = defaultTex;
            defaultTex = (void *)linked(normals[0], 0);
            auto *q = [MTLSamplerDescriptor new];
            q.supportArgumentBuffers = YES;
            id<MTLSamplerState> point = [dev newSamplerStateWithDescriptor:q];
            q.minFilter = q.magFilter = MTLSamplerMinMagFilterLinear;
            q.compareFunction = MTLCompareFunctionGreaterEqual;
            id<MTLSamplerState> compare = [dev newSamplerStateWithDescriptor:q];
            auto *chunk = at<uint8_t *>(at<void *>(d.p(), 0x158), 0);
            w(chunk + 16, 0, (__bridge void *)point);
            w(chunk + 32, 0, (__bridge void *)compare);
            static uint8_t *program;
            program = (uint8_t *)entry(d.p(), 8, 0x50, H(4));
            auto &mt = blob(8);
            w(program, 0x38, mt.p());
            w(program, 0x40, 1u);
            static id<MTLFunction> vertexF;
            vertexF = [vl newFunctionWithName:@"m"];
            static id<MTLRenderPipelineState> state;
            static id<MTLDevice> dev2;
            dev2 = dev;
            static uint8_t *nodeOf;
            auto &mn = blob(24);
            nodeOf = mn.p();
            static int builds;
            auto old = createPipeline;
            createPipeline = [](const void *, const void *) -> void * {
                auto *p = [MTLRenderPipelineDescriptor new];
                p.vertexFunction = vertexF;
                p.fragmentFunction = (__bridge id<MTLFunction>)at<void *>(program, 0x20);
                p.colorAttachments[0].pixelFormat = MTLPixelFormatR32Float;
                NSError *e = nil;
                state = [dev2 newRenderPipelineStateWithDescriptor:p error:&e];
                if (!state) NSLog(@"%@", e);
                w(nodeOf, 8, uint64_t(77));
                w(nodeOf, 16, (__bridge void *)state);
                memcpy(at<void *>(program, 0x38), &nodeOf, 8);
                builds++;
                return nullptr;
            }; // as BG3's: from the functions in the program's entry
            auto *fMask = fbuf({oTarget});
            static std::deque<Rec> lists2;
            auto record = [&](int normal, int first) {
                auto &R = lists2.emplace_back();
                auto normalBind = [&] {
                    auto *c = R.add(0x28, 31);
                    bind(c + 1, -1, 6, -1);
                    w(c, 0x10, normal == Transparent ? nullptr : oNormal[normal]);
                    if (normal == Transparent) w(c, 0x10, defaultTex);
                    w(c, 0x18, int16_t(-1));
                };
                if (first == 1) normalBind();
                R.add(8, 3, 8);
                beginPass(R, rpB.p(), fMask, 0);
                setTex(R, oDepth, 0, -1);
                setTex(R, o2, 1, -1);
                setTex(R, oShadow, 2, -1);
                setTex(R, oShadow, 3, -1); /* the vista maps: bound, not read with params.b 0 */
                setTex(R, oNoise, 4, -1);
                setTex(R, o3, 5, -1);
                setTex(R, oShadow, 36, -1);
                if (first == 2) normalBind();
                for (int i = 0; i < 2; i++) {
                    auto *c = R.add(0x20, 38);
                    w(c, 8, H(1 + i));
                    bind(c + 0x10, -1, i ? 9 : 0, -1);
                }
                for (auto &c : cs) ringBind(R, c.at, c.v, c.f);
                prepare(R, 4, nullptr);
                {
                    auto *c = R.add(0xc, 46);
                    w(c, 8, 3u);
                }
                R.add(1, 18, 1);
                return listOf(R);
            };
            auto pixels = [&] {
                std::vector<float> o(N * N);
                [target getBytes:o.data() bytesPerRow:N * 4 fromRegion:MTLRegionMake2D(0, 0, N, N) mipmapLevel:0];
                return o;
            };
            auto wipe = [&] {
                std::vector<float> o(N * N, -5.f);
                [target replaceRegion:MTLRegionMake2D(0, 0, N, N) mipmapLevel:0 withBytes:o.data() bytesPerRow:N * 4];
            };
            static uint64_t v2 = 9000;
            auto ours = [&](uint8_t *rcb) {
                wipe();
                plan.strict = true;
                frame();
                addNamed(rcb, "shadow mask");
                wait();
                bool ok = !window.why && window.encoded.size() == 1;
                if (ok) ok = buildMissing(window.encoded);
                if (ok) {
                    List &l = *window.encoded[0];
                    ok = !l.why && l.draws == 1;
                    if (l.why) printf("  %s\n", l.why);
                    for (auto &x : l.fresh) addKnown(x.first, x.second);
                    [set commit];
                    id<MTL4CommandBuffer> one = l.cb;
                    [queue commit:&one count:1];
                    [queue signalEvent:doneEvent value:++v2];
                    ok &= [doneEvent waitUntilSignaledValue:v2 timeoutMS:5000];
                }
                plan.strict = false;
                return ok ? pixels() : std::vector<float>();
            };
            auto metal3Way = [&](int normal) {
                wipe();
                auto *rp = [MTLRenderPassDescriptor renderPassDescriptor];
                rp.colorAttachments[0].texture = target;
                rp.colorAttachments[0].loadAction = MTLLoadActionDontCare;
                rp.colorAttachments[0].storeAction = MTLStoreActionStore;
                id<MTLCommandBuffer> c = [q3 commandBuffer];
                id<MTLRenderCommandEncoder> e = [c renderCommandEncoderWithDescriptor:rp];
                [e setRenderPipelineState:state];
                id<MTLTexture> t[] = {depthT, g2, shadowMap, shadowMap, noiseT, g3, normals[normal]};
                for (int i = 0; i < 7; i++)
                    if (t[i]) [e setFragmentTexture:t[i] atIndex:i];
                [e setFragmentTexture:shadowMap atIndex:36];
                [e setFragmentSamplerState:point atIndex:0];
                [e setFragmentSamplerState:compare atIndex:9];
                for (auto &x : cs)
                    if (x.v >= 0)
                        [e setVertexBuffer:ring offset:x.at atIndex:x.v];
                    else
                        [e setFragmentBuffer:ring offset:x.at atIndex:x.f];
                [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
                [e endEncoding];
                [c commit];
                [c waitUntilCompleted];
                return pixels();
            };
            auto differ = [](const std::vector<float> &a, const std::vector<float> &b) {
                if (a.size() != b.size() || a.empty()) return -1;
                int n = 0;
                for (size_t i = 0; i < a.size(); i++) n += a[i] != b[i];
                return n;
            };
            for (int pcss = 1; pcss >= 0; pcss--)
                for (int count : {1, 4}) {
                    auto *k = [MTLFunctionConstantValues new];
                    float size = Map;
                    bool soft = pcss;
                    [k setConstantValue:&count type:MTLDataTypeInt atIndex:0];
                    [k setConstantValue:&size type:MTLDataTypeFloat atIndex:1];
                    [k setConstantValue:&soft type:MTLDataTypeBool atIndex:2];
                    static id<MTLFunction> f;
                    f = [ml newFunctionWithName:@"BG3MFXImprovedShadows" constantValues:k error:&err];
                    if (!f) NSLog(@"%@", err);
                    w(program, 0x20, (__bridge void *)f);
                    mt.w(0, (void *)nullptr);
                    builds = 0;
                    std::vector<float> out[3];
                    bool same = true;
                    for (int n : {Transparent, Up, Tilted}) {
                        out[n] = ours(record(n, 1));
                        auto ref = metal3Way(n);
                        const int x = differ(out[n], ref);
                        same &= !x;
                        if (x) printf("  normal %d: %d pixels differ from Metal 3\n", n, x);
                    }
                    int shadowed = 0, lit = 0;
                    for (float x : out[Up]) shadowed += x < 0.1f, lit += x > 0.9f;
                    const int a = differ(out[Up], out[Transparent]), b = differ(out[Up], out[Tilted]),
                              c = differ(out[Up], ours(record(Up, 2)));
                    char what[200];
                    snprintf(what, sizeof what,
                             "%s, %d cascades: the same picture as Metal 3 with a normal, a tilted one and BG3's default "
                             "texture; built once (%d), %d shadowed, %d lit",
                             pcss ? "PCSS" : "PCF", count, builds, shadowed, lit);
                    expect(same && builds == 1 && shadowed > 100 && lit > 100, what);
                    snprintf(what, sizeof what,
                             "the normal bound ahead of the pass reaches the shader: %d and %d pixels change with it, %d with a "
                             "bind inside the pass",
                             a, b, c);
                    expect(a > 0 && b > 0 && !c, what);
                }
            { // the order check: drawn by the G-buffer list, read by the mask, both draws
                auto *key = at<const void *>(oNormal[Up], 0x38);
                auto *mask = record(Up, 1), *before = listOf(none);
                frame();
                addNamed(before, "G-buffer");
                addNamed(mask, "shadow mask");
                wait();
                List &g = lists[slots.at(before)], &m2 = lists[slots.at(mask)];
                g.touch(key, DrawWrites);
                int how = 0;
                for (auto &x : m2.uses)
                    if (x.first == key) how |= x.second;
                for (auto &x : m2.quiet)
                    if (x.first == key) how |= x.second;
                firstWrites(window.encoded);
                expect((how & DrawReads) && !m2.full && !order(window.encoded),
                       "the check sees the normal being read, and the table lacks no wait for it");
                g.touch(key, ComputeWrites);
                expect(order(window.encoded), "were it computed, the missing wait would be found");
            }
            createPipeline = old;
            defaultTex = oldDefault;
            onFatal = nullptr;
        }
        printf("%d failed\n", bad);
        return bad;
    }
}

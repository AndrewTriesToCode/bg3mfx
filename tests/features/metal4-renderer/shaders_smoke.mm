// Shader replacement (Shaders.mm) and the point light shadow fix, on made-up lists.
#import "features/improved-shadows/PointLightShadowFix.h"
#import "features/metal4-renderer/RendererInternal.h"
#include "FrameFixture.inc"
        // ---- Renderer.h: pipelines with versions, and draws that a feature changes. The features are the real Shaders.mm and
        // PointLight.mm
        {
            onFatal = [](const char *x) { printf("  fatal: %s\n", x); };
            NSError *er = nil;
            fx.setup(dev);
            expect(!BG3MFXRendererChangeShaders({}, &er) && er, "without the renderer a feature cannot register");
            expect(BG3MFXInstallRendererShaders() && BG3MFXInstallRendererShaders(), "the pipeline hooks are installed");
            versionsOf = BG3MFXRendererVersionsOf;
            drawChanges = BG3MFXRendererDrawChanges;
            expect(BG3MFXInstallPointLightShadowFix(&er) && !BG3MFXInstallPointLightShadowFix(&er) && er,
                   "one feature changes the draws of a kind of list, a second is refused");
            static id<MTLLibrary> ml;
            ml = [dev
                newLibraryWithSource:
                    @"#include <metal_stdlib>\nusing namespace metal; struct Cam { float4x4 a, b, c; float n, f; float2 p; "
                    @"packed_float3 w; int face; }; float4 all(uint i) { return float4(float2(i & 1, i >> 1) * 4 - 1, 0, 1); }\n"
                     "vertex float4 CasterVS(uint i [[vertex_id]], constant Cam &c [[buffer(11)]]) { float4 p = all(i); p.z = "
                     "c.n; return p; } vertex float4 FullVS(uint i [[vertex_id]]) { return all(i); }\n"
                     "fragment float4 White() { return 1; } struct L { float2 k, o; uint ortho; float pad; }; fragment float "
                     "LinearizeDepth(float4 p [[position]], texture2d<float> t [[texture(0)]], constant L &l [[buffer(0)]]) { "
                     "float d = t.read(uint2(p.xy - l.o)).x; return d == 0 ? 1 : (d - l.k.y) / l.k.x; }\n"
                     "constant float mark [[function_constant(0)]]; fragment float4 CombineUI(float4 p [[position]], "
                     "texture2d<float> t [[texture(0)]]) { return float4(t.read(uint2(p.xy)).rgb, "
                     "is_function_constant_defined(mark) ? mark : 0); }"
                             options:nil
                               error:&er];
            if (!ml) NSLog(@"%@", er);
            auto image = [&](MTLPixelFormat f, int size, MTLStorageMode m) {
                auto *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:f width:size height:size mipmapped:NO];
                t.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
                t.storageMode = m;
                return [dev newTextureWithDescriptor:t];
            };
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
            static uint64_t v3 = 20000;
            auto run = [&](List &l) {
                if (l.why) {
                    printf("  %s\n", l.why);
                    return false;
                }
                for (auto &x : l.fresh) addKnown(x.first, x.second);
                [set commit];
                id<MTL4CommandBuffer> one = l.cb;
                [queue commit:&one count:1];
                [queue signalEvent:doneEvent value:++v3];
                return bool([doneEvent waitUntilSignaledValue:v3 timeoutMS:5000]);
            };
            static std::deque<Rec> made;
            auto noScissor = blob(8).p(), withScissor = blob(8).w(3, uint8_t(1)).p();
            auto draw3 = [&](Rec &R, uint32_t sh, id<MTLRenderPipelineState> p, uint8_t *rs) {
                prepare(R, sh, (__bridge void *)p);
                {
                    auto *c = R.add(0x10, SetRasterizer);
                    w(c, 8, rs);
                }
                auto *c = R.add(0xc, Draw);
                w(c, 8, 3u);
            };
            { // a light: four faces into a tile of the depth target, then the copy into the atlas
                constexpr int N = 512;
                auto pipeline = [&](NSString *v, NSString *f, MTLPixelFormat color, MTLPixelFormat z) {
                    auto *p = [MTLRenderPipelineDescriptor new];
                    p.vertexFunction = [ml newFunctionWithName:v];
                    if (f) p.fragmentFunction = [ml newFunctionWithName:f];
                    p.colorAttachments[0].pixelFormat = color;
                    p.depthAttachmentPixelFormat = z;
                    NSError *e = nil;
                    id<MTLRenderPipelineState> s = [dev newRenderPipelineStateWithDescriptor:p error:&e];
                    if (!s) NSLog(@"%@", e);
                    return s;
                };
                id<MTLRenderPipelineState> caster = pipeline(@"CasterVS", nil, MTLPixelFormatInvalid, MTLPixelFormatDepth32Float),
                                           atlas = pipeline(@"FullVS", @"LinearizeDepth", MTLPixelFormatR16Unorm,
                                                            MTLPixelFormatInvalid),
                                           other = pipeline(@"FullVS", @"LinearizeDepth", MTLPixelFormatR32Float,
                                                            MTLPixelFormatInvalid);
                auto *vs = BG3MFXRendererVersionsOf((__bridge void *)atlas);
                expect(vs && vs->count == 2 && !vs->choose && vs->list[0] == (__bridge void *)atlas &&
                           !BG3MFXRendererVersionsOf((__bridge void *)other) && !BG3MFXRendererVersionsOf((__bridge void *)caster),
                       "only the copy into the atlas has a version, and it is not chosen by itself");
                id<MTLTexture> dt = image(MTLPixelFormatDepth32Float, N, MTLStorageModePrivate),
                               at0 = image(MTLPixelFormatR16Unorm, N, MTLStorageModeShared);
                auto *oD = linked(dt, 0x40), *oA = linked(at0, 8);
                auto &aD = blob(0x2c);
                att(aD.p(), true, 1, 3);
                auto &sD = blob(0x28);
                sD.w(0, ciB).w(0xc, 0).w(0x10, 0);
                auto &rpD = blob(0x30);
                rpD.w(0, aD.p()).w(0xc, 1).w(0x10, sD.p()).w(0x1c, 1);
                auto *fD = fbuf({oD}), *fT0 = fbuf({oA});
                struct Light {
                    int x, y, size;
                    bool faces, scissor;
                    int first = 0;
                };
                uint64_t top = 50000 & ~255ull;
                struct {
                    float k[2], o[2];
                    uint32_t ortho;
                    float pad;
                } line = {{-1, 1}, {0, 0}, 1, 0};
                const uint64_t lineAt = top;
                memcpy((char *)ring.contents + top, &line, sizeof line);
                top += 256;
                uint64_t cams[2][4];
                for (int m = 0; m < 2; m++)
                    for (int f = 0; f < 4; f++) {
                        BG3MFXShadowCamera c{};
                        c.nearPlane = 0.2f * (f + 1);
                        c.tetrahedronFaceIndex = m ? -1 : f;
                        cams[m][f] = top;
                        memcpy((char *)ring.contents + top, &c, sizeof c);
                        top += 256;
                    }
                auto port = [](const Light &l, int f) {
                    const double s = l.size, h = s / 2, x = l.x, y = l.y;
                    return f == 0   ? MTLViewport{x, y + h, s, h, 0, 1}
                           : f == 1 ? MTLViewport{x + h, y, h, s, 0, 1}
                           : f == 2 ? MTLViewport{x, y, s, h, 0, 1}
                                    : MTLViewport{x, y, h, s, 0, 1};
                };
                auto record = [&](std::vector<Light> ls, int copies) {
                    auto &R = made.emplace_back();
                    R.add(8, 3, 8);
                    for (auto &l : ls) {
                        {
                            auto *c = R.add(16 + 0x2f, BeginRenderPass);
                            w(c, 8, rpD.p());
                            w(c, 0x10, fD);
                            w(c, 0x18, 1);
                            R.add(8, BeginSubPass, 8);
                        }
                        for (int f = l.first; f < 4; f++) {
                            auto v = port(l, f);
                            auto *c = R.add(0x14, SetViewport);
                            w(c, 4, int(v.width));
                            w(c, 8, int(v.height));
                            w(c, 0xc, int(v.originX));
                            w(c, 0x10, int(v.originY));
                            if (l.scissor) {
                                c = R.add(0x14, SetScissor);
                                w(c, 4, 0);
                                w(c, 8, 0);
                                w(c, 0xc, N);
                                w(c, 0x10, N);
                            }
                            ringBind(R, cams[!l.faces][f], 11, 11);
                            draw3(R, 0, caster, l.scissor ? withScissor : noScissor);
                        }
                        R.add(1, EndPass, 1);
                        for (int n = 0; n < copies; n++) {
                            beginPass(R, rpB.p(), fT0, 0);
                            setTex(R, oD, 0, -1);
                            ringBind(R, lineAt, -1, 0);
                            draw3(R, 5, atlas, noScissor);
                            R.add(1, EndPass, 1);
                        }
                    }
                    return listOf(R);
                };
                auto pixels = [&] {
                    std::vector<uint16_t> o(N * N);
                    [at0 getBytes:o.data() bytesPerRow:N * 2 fromRegion:MTLRegionMake2D(0, 0, N, N) mipmapLevel:0];
                    return o;
                };
                auto wipe = [&] {
                    std::vector<uint16_t> o(N * N, 7);
                    [at0 replaceRegion:MTLRegionMake2D(0, 0, N, N) mipmapLevel:0 withBytes:o.data() bytesPerRow:N * 2];
                };
                auto ours = [&](std::vector<Light> ls, const char *name, int copies = 1) {
                    wipe();
                    frame();
                    addNamed(record(ls, copies), name);
                    wait();
                    bool ok = !window.why && window.encoded.size() == 1;
                    if (window.why) printf("  %s\n", window.why);
                    if (ok) {
                        List &l = *window.encoded[0];
                        unsigned want = 0;
                        for (auto &x : ls) want += 4 - x.first + copies;
                        ok = l.draws == want && run(l);
                    }
                    return ok ? pixels() : std::vector<uint16_t>();
                };
                auto metal3Way = [&](const Light &l, bool moved, bool tiled) {
                    wipe();
                    id<MTLCommandBuffer> c = [q3 commandBuffer];
                    auto *rp = [MTLRenderPassDescriptor renderPassDescriptor];
                    rp.depthAttachment.texture = dt;
                    rp.depthAttachment.loadAction = MTLLoadActionClear;
                    rp.depthAttachment.clearDepth = 0;
                    rp.depthAttachment.storeAction = MTLStoreActionStore;
                    id<MTLRenderCommandEncoder> x = [c renderCommandEncoderWithDescriptor:rp];
                    [x setRenderPipelineState:caster];
                    [x setDepthStencilState:ds];
                    BG3MFXShadowTile tile{};
                    for (int f = 0; f < 4; f++) {
                        auto v = port(l, f);
                        if (moved) {
                            BG3MFXShadowFaceTile(f, v, N, N, &tile);
                            v = BG3MFXShadowFaceViewport(f, v, tile);
                        }
                        [x setViewport:v];
                        [x setVertexBuffer:ring offset:cams[0][f] atIndex:11];
                        [x drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
                    }
                    [x endEncoding];
                    rp = [MTLRenderPassDescriptor renderPassDescriptor];
                    rp.colorAttachments[0].texture = at0;
                    rp.colorAttachments[0].storeAction = MTLStoreActionStore;
                    x = [c renderCommandEncoderWithDescriptor:rp];
                    [x setRenderPipelineState:tiled ? (id<MTLRenderPipelineState>)obj(vs->list[1]) : atlas];
                    [x setFragmentTexture:dt atIndex:0];
                    [x setFragmentBuffer:ring offset:lineAt atIndex:0];
                    if (tiled) [x setFragmentBytes:&tile length:sizeof tile atIndex:30];
                    [x drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
                    [x endEncoding];
                    [c commit];
                    [c waitUntilCompleted];
                    return pixels();
                };
                const char *Local = "local light shadows";
                const Light a{0, 0, 256, true, false}, b{256, 256, 256, true, false};
                Light spot = a, cut = a;
                spot.faces = false;
                cut.scissor = true;
                auto same = [](const std::vector<uint16_t> &p, const std::vector<uint16_t> &q) { return !p.empty() && p == q; };
                auto refA = metal3Way(a, true, true), refB = metal3Way(b, true, true), bg3A = metal3Way(a, false, false),
                     used = metal3Way(a, true, false);
                int owned[4]{};
                for (int y = 0; y < 256; y++)
                    for (int x = 0; x < 256; x++) {
                        int f = BG3MFXShadowTileFace(x + 0.5f, y + 0.5f, 256);
                        owned[f] += abs(int(refA[y * N + x]) - int(lround((1 - 0.2 * (f + 1)) * 65535))) < 20;
                    }
                expect(refA != bg3A && owned[0] + owned[1] + owned[2] + owned[3] > 65000,
                       "the reference: each texel holds the depth of the face that owns it, which BG3's way does not give");
                expect(same(ours({a}, Local), refA), "a point light: the same atlas as Metal 3 with the fix");
                expect(same(ours({b}, Local), refB), "one whose faces only fit at half size");
                expect(same(ours({b, a}, Local), refA) && same(ours({a, b}, Local), refB),
                       "two lights in one list, one after the other");
                expect(same(ours({spot, a}, Local), refA), "one behind a spot light");
                expect(same(ours({a}, Local, 2), used), "a second copy of the same light is BG3's own again");
                expect(same(ours({spot}, Local), bg3A), "a spot light stays as BG3 draws it");
                expect(same(ours({cut}, Local), bg3A), "faces under a scissor stay as BG3 draws them");
                expect(same(ours({a}, "unlit"), bg3A), "in another list nothing changes");
                std::vector<Light> many70(70, a);
                for (int i = 0; i < 69; i++) many70[i].first = 3;
                expect(same(ours(many70, Local), refA) && made.back().at < sizeof made.back().mem,
                       "70 lights: more constants than one buffer holds");
                {
                    List &l = *window.encoded[0];
                    const int slot = plan.slot;
                    expect(l.room[slot].size() == 2 && l.roomAt == 70, "a second buffer was made for them");
                    l.encode();
                    expect(!l.why && l.room[slot].size() == 2 && l.roomAt == 70, "encoded again, the list uses the same two");
                }
            }
            { // pipelines with versions, like Improved Display's
                static int pick;
                static int built;
                built = 0;
                auto versions = [](id<MTLDevice> v, MTLRenderPipelineDescriptor *p) -> NSArray<id<MTLRenderPipelineState>> * {
                    if (![p.fragmentFunction.name isEqualToString:@"CombineUI"] ||
                        p.colorAttachments[0].pixelFormat != MTLPixelFormatRGBA8Unorm)
                        return nil;
                    NSMutableArray *a = [NSMutableArray array];
                    for (float m : {0.25f, 0.5f}) {
                        auto *k = [MTLFunctionConstantValues new];
                        [k setConstantValue:&m type:MTLDataTypeFloat atIndex:0];
                        MTLRenderPipelineDescriptor *q = [p copy];
                        q.fragmentFunction = [ml newFunctionWithName:@"CombineUI" constantValues:k error:nil];
                        q.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA16Float;
                        [a addObject:BG3MFXRendererMakePipeline(v, q, nil)];
                        built++;
                    }
                    return a;
                };
                expect(BG3MFXRendererChangeShaders(
                           {versions, [](int n, MTLPixelFormat f) { return n == 3 && f == MTLPixelFormatRGBA16Float ? pick : 0; },
                            nullptr, nullptr},
                           &er),
                       "a second feature registers as well");
                static id<MTLFunction> combine;
                combine = [ml newFunctionWithName:@"CombineUI" constantValues:[MTLFunctionConstantValues new] error:&er];
                auto *p = [MTLRenderPipelineDescriptor new];
                p.vertexFunction = [ml newFunctionWithName:@"FullVS"];
                p.fragmentFunction = combine;
                p.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
                id<MTLRenderPipelineState> one = [dev newRenderPipelineStateWithDescriptor:p error:&er],
                                           two = [dev newRenderPipelineStateWithDescriptor:p
                                                                                   options:MTLPipelineOptionNone
                                                                                reflection:nil
                                                                                     error:&er];
                if (!one) NSLog(@"%@", er);
                auto *v1 = BG3MFXRendererVersionsOf((__bridge void *)one), *v2 = BG3MFXRendererVersionsOf((__bridge void *)two);
                expect(v1 && v2 && v1->count == 3 && v2->count == 3 && built == 4 &&
                           p.colorAttachments[0].pixelFormat == MTLPixelFormatRGBA8Unorm,
                       "both ways to make a pipeline give BG3 its own, and versions beside it");
                constexpr int N = 64;
                id<MTLTexture> to = image(MTLPixelFormatRGBA16Float, N, MTLStorageModeShared),
                               gen = image(MTLPixelFormatRGBA16Float, N, MTLStorageModeShared),
                               scene = image(MTLPixelFormatRGB10A2Unorm, N, MTLStorageModeShared),
                               between = image(MTLPixelFormatRGB10A2Unorm, N, MTLStorageModeShared);
                std::vector<uint32_t> px(N * N, 1023u | 3u << 30);
                [scene replaceRegion:MTLRegionMake2D(0, 0, N, N) mipmapLevel:0 withBytes:px.data() bytesPerRow:N * 4];
                std::fill(px.begin(), px.end(), 1023u << 10 | 3u << 30);
                [between replaceRegion:MTLRegionMake2D(0, 0, N, N) mipmapLevel:0 withBytes:px.data() bytesPerRow:N * 4];
                id<MTLTexture> small = image(MTLPixelFormatRGBA8Unorm, N, MTLStorageModeShared);
                auto *oSmall = linked(small, 8);
                auto *fSmall = fbuf({oSmall});
                auto pixel8 = [&] {
                    std::array<uint8_t, 4> x;
                    [small getBytes:x.data() bytesPerRow:4 fromRegion:MTLRegionMake2D(5, 5, 1, 1) mipmapLevel:0];
                    return x;
                };
                auto *oTo = linked(to, 8), *oScene = linked(scene, 8);
                auto *fTo = fbuf({oTo});
                auto *program = (uint8_t *)entry(d.p(), 8, 0x50, H(5));
                void *was = at<void *>(program, 0x20);
                w(program, 0x20, (__bridge void *)combine);
                auto pixel = [&](id<MTLTexture> t) {
                    _Float16 x[4];
                    [t getBytes:x bytesPerRow:8 fromRegion:MTLRegionMake2D(5, 5, 1, 1) mipmapLevel:0];
                    return std::array<float, 4>{float(x[0]), float(x[1]), float(x[2]), float(x[3])};
                };
                auto record = [&](uint8_t *where = nullptr) {
                    auto &R = made.emplace_back();
                    R.add(8, 3, 8);
                    beginPass(R, rpB.p(), where ?: fTo, 0);
                    setTex(R, oScene, 0, -1);
                    draw3(R, 5, one, noScissor);
                    R.add(1, EndPass, 1);
                    return listOf(R);
                };
                for (int k : {1, 2, 1}) {
                    pick = k;
                    frame();
                    addNamed(record(), "unlit");
                    wait();
                    bool ok = !window.why && run(*window.encoded[0]);
                    auto x = pixel(to);
                    char what[80];
                    snprintf(what, sizeof what, "version %d is drawn when it is chosen", k);
                    expect(ok && x[0] == 1 && x[1] == 0 && x[3] == k * 0.25f, what);
                }
                for (int k : {2, 9}) {
                    pick = k;
                    frame();
                    addNamed(record(fSmall), "unlit");
                    wait();
                    bool ok = !window.why && run(*window.encoded[0]);
                    auto x = pixel8();
                    expect(ok && x[0] == 255 && x[1] == 0 && x[3] == 0, "a target with BG3's format: BG3's own pipeline");
                }
                bq::versionFor = versionFor;
                {
                    auto on = [&](id<MTLTexture> t) { return bq::versionFor((__bridge void *)one, t.pixelFormat); };
                    pick = 2;
                    expect(on(to) == v1->list[2] && on(small) == (__bridge void *)one,
                           "BG3's own encoders on our queue choose the same way");
                    pick = 9;
                    expect(on(to) == (__bridge void *)one, "and a choice out of range is BG3's pipeline");
                    bq::versionFor = nullptr;
                }
                // Frame Generation's second final image: the same version with the generated scene
                pick = 2;
                frame();
                fx.on = true;
                plan.main = true;
                std::unordered_map<const void *, Scene> chain;
                Scene sc;
                sc.depth = (__bridge void *)scene;
                sc.camera = std::make_shared<Block>();
                chain[(__bridge void *)scene] = sc;
                compose = {};
                compose.wanted = true;
                compose.chain = &chain;
                compose.output = ^(size_t, size_t) { return between; };
                compose.target = ^(id<MTLTexture>) { return gen; };
                auto *rcb = record();
                const int n = slotOf(rcb, "combine UI");
                combineList = n;
                List &l = lists[n];
                l.rcb = rcb;
                l.full = true;
                l.encode();
                bool ok = compose.done && run(l);
                auto x = pixel(to), y = pixel(gen);
                expect(ok && x[0] == 1 && x[1] == 0 && x[3] == 0.5f, "the real image has the chosen version");
                expect(ok && y[0] == 0 && y[1] == 1 && y[3] == 0.5f,
                       "the generated image has the generated scene and the same version");
                l.full = false;
                compose = {};
                combineList = -1;
                fx.on = false;
                w(program, 0x20, was);
            }
            { // the renderer's own errors
                static int how;
                expect(BG3MFXRendererChangeShaders({nullptr, nullptr, "emissive",
                                                    [](const BG3MFXRendererDraw &x, void *memory, BG3MFXRendererDrawChange &y) {
                                                        static_cast<char *>(memory)[0]++;
                                                        if (how == 1) y.version = 5;
                                                        if (how == 2) y.bytes = 65;
                                                        if (how == 3) y.version = 0;
                                                        if (how == 4) y.slot = 31, y.bytes = 16;
                                                    }},
                                                   &er),
                       "a feature that changes draws alone registers");
                auto &R = made.emplace_back();
                R.add(8, 3, 8);
                auto *q = [MTLRenderPipelineDescriptor new];
                q.vertexFunction = [ml newFunctionWithName:@"FullVS"];
                q.fragmentFunction = [ml newFunctionWithName:@"White"];
                q.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
                static id<MTLRenderPipelineState> white;
                white = [dev newRenderPipelineStateWithDescriptor:q error:&er];
                beginPass(R, rpB.p(), fB, 0);
                draw3(R, 5, white, noScissor);
                R.add(1, EndPass, 1);
                auto *list = listOf(R);
                const char *what[] = {"", "a version that is not there is an error", "too many constants are an error",
                                      "version 0 is always there", "a slot that is not there is an error"};
                for (how = 1; how < 5; how++) {
                    frame();
                    addNamed(list, "emissive");
                    wait();
                    expect((window.encoded[0]->why != nullptr) == (how != 3), what[how]);
                }
            }
            { // constants added for one draw: the next one has BG3's again. Generated image: the viewport that a feature set
                static int nth;
                static id<MTLRenderPipelineState> show;
                {
                    id<MTLLibrary> cl =
                        [dev newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal; vertex float4 V(uint i "
                                                  @"[[vertex_id]]) { return float4(float2(i & 1, i >> 1) * 4 - 1, 0, 1); } "
                                                  @"fragment float4 F(constant float4 &c [[buffer(0)]]) { return c; }"
                                          options:nil
                                            error:&er];
                    auto *q = [MTLRenderPipelineDescriptor new];
                    q.vertexFunction = [cl newFunctionWithName:@"V"];
                    q.fragmentFunction = [cl newFunctionWithName:@"F"];
                    q.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
                    show = [dev newRenderPipelineStateWithDescriptor:q error:&er];
                }
                expect(BG3MFXRendererChangeShaders({nullptr, nullptr, "alpha",
                                                    [](const BG3MFXRendererDraw &, void *, BG3MFXRendererDrawChange &y) {
                                                        if (nth++) return;
                                                        const float red[] = {1, 0, 0, 1};
                                                        memcpy(y.data, red, 16);
                                                        y.bytes = 16;
                                                        y.slot = 0;
                                                    }},
                                                   &er),
                       "a feature that adds constants registers");
                const float green[] = {0, 1, 0, 1};
                const uint64_t at = 40960;
                memcpy((char *)ring.contents + at, green, 16);
                id<MTLTexture> out = image(MTLPixelFormatRGBA8Unorm, 64, MTLStorageModeShared);
                auto *fOut = fbuf({linked(out, 8)});
                auto px = [&] {
                    std::array<uint8_t, 4> x;
                    [out getBytes:x.data() bytesPerRow:4 fromRegion:MTLRegionMake2D(5, 5, 1, 1) mipmapLevel:0];
                    return x;
                };
                for (int draws = 1; draws < 3; draws++) {
                    nth = 0;
                    auto &R = made.emplace_back();
                    R.add(8, 3, 8);
                    beginPass(R, rpB.p(), fOut, 0);
                    ringBind(R, at, -1, 0);
                    for (int i = 0; i < draws; i++) draw3(R, 5, show, noScissor);
                    R.add(1, EndPass, 1);
                    frame();
                    addNamed(listOf(R), "alpha");
                    wait();
                    bool ok = !window.why && run(*window.encoded[0]);
                    auto x = px();
                    expect(ok && x[0] == (draws == 1 ? 255 : 0) && x[1] == (draws == 1 ? 0 : 255),
                           draws == 1 ? "the changed draw has the feature's constants" : "the draw after it has BG3's again");
                }
            }
            { // a failure
                static int asked;
                static bool ready;
                BG3MFXRendererOnRelease([] {
                    asked++;
                    return ready;
                });
                BG3MFXRendererOnRelease([] { return true; });
                expect(!BG3MFXRendererDraws() && !BG3MFXRendererStopped(), "neither drawing nor stopped at first");
                BG3MFXRendererTook();
                expect(BG3MFXRendererDraws(), "drawing");
                BG3MFXRendererHasStopped();
                BG3MFXRendererTook();
                expect(!BG3MFXRendererDraws() && BG3MFXRendererStopped(), "a failure is for the rest of the session");
                bool early = BG3MFXRendererRelease() || BG3MFXRendererRelease();
                ready = true;
                bool late = BG3MFXRendererRelease();
                BG3MFXRendererRelease();
                expect(!early && late && asked == 3, "each feature is asked until it has let go, and then no more");
            }
            versionsOf = nullptr;
            drawChanges = nullptr;
            onFatal = nullptr;
        }
        printf("%d failed\n", bad);
        return bad;
    }
}

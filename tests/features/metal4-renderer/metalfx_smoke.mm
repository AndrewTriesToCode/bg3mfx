// MetalFX upscaling inside the renderer, on made-up frames, against a scaler that runs alone.
#include <deque>
#include <functional>
// MetalFX in the renderer, on made-up lists in this process: BG3's pass names, formats and order, but our own simple shaders. No
// game involved.
#define BG3MFX_METAL4_TEST 1
#include "features/metal4-renderer/Frame.mm"
struct Blob {
    std::vector<uint8_t> b;
    Blob(size_t n) : b(n) {}
    template <class T> Blob &w(size_t o, T v) {
        memcpy(&b[o], &v, sizeof v);
        return *this;
    }
    uint8_t *p() { return b.data(); }
};
std::vector<std::unique_ptr<Blob>> all;
Blob &blob(size_t n = 0x100) {
    all.push_back(std::make_unique<Blob>(n));
    return *all.back();
}
struct Page4 {
    const uint8_t *d;
    uint32_t cap, used, count, r;
    void *next;
};
struct Rec {
    alignas(64) uint8_t mem[65536]{};
    size_t at = 0;
    uint32_t n = 0;
    uint8_t *add(size_t size, uint8_t op, size_t al = 16) {
        mem[at] = al;
        size_t c = at + al - (uintptr_t(mem + at) % al);
        memset(mem + c, 0, size);
        mem[c] = op;
        at = c + size;
        n++;
        return mem + c;
    }
};
template <class T> void w(uint8_t *c, size_t o, T v) { memcpy(c + o, &v, sizeof v); }
void nop(void *) {}
uint8_t srgb(uint8_t) { return 255; }
uint64_t hash1(void *) { return 77; }
int theMode = 3;
int modeNow() { return theMode; }
bool genNow() { return false; }
int main() {
    @autoreleasepool {
        settle = 0;
        plan.strict = false;
        setvbuf(stdout, nullptr, _IONBF, 0);
        id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
        NSError *err = nil;
        static uint8_t one = 1;
        static void *defaultTex;
        int bad = 0;
        auto expect = [&](bool ok, const char *what) {
            printf("%s: %s\n", ok ? "pass" : "FAIL", what);
            bad += !ok;
        };
        stubs = {{0x108af4128, &one},        {0x108af42b8, &defaultTex},  {0x106535eec, (void *)nop},
                 {0x10653613c, (void *)nop}, {0x106497fec, (void *)srgb}, {0x10645bf48, (void *)hash1}};
        id<MTLLibrary> lib = [dev newLibraryWithSource:@R"(#include <metal_stdlib>
using namespace metal; struct V { float4 p [[position]]; };
vertex V v(uint i [[vertex_id]]) { float2 u = float2((i << 1) & 2, i & 2); return {float4(u * 2 - 1, 0.5, 1)}; }
struct SO { float4 c [[color(0)]]; float d [[depth(any)]]; };
fragment SO Scene(V i [[stage_in]], constant float4 *k [[buffer(8)]]) { float2 q = i.p.xy + k[13].xy * float2(-1, 1); float s = step(0.5, fract((q.x + q.y * 0.6) / 23)); float slow = 0; for (int j = 0; j < 400; j++) slow += sin(q.x * j + q.y); return {float4(s * 3 + 0.1, q.x / 640, q.y / 360, 1) + slow * 1e-9, 0.3 + 0.2 * s}; }
fragment float LinearizeDepth(V i [[stage_in]], depth2d<float> t [[texture(0)]]) { return t.read(uint2(i.p.xy)); }
fragment float2 VelocityBufferCamera_PS(V i [[stage_in]], constant float4 *k [[buffer(11)]]) { return k[1].xy; }
fragment float4 PPTAA_PS(V i [[stage_in]], texture2d<float> a [[texture(0)]], texture2d<float> m [[texture(2)]], constant float4 *k [[buffer(8)]], constant float4 *vp [[buffer(9)]]) { return float4(a.read(uint2(i.p.xy)).rgb * vp[0].x, 1) + 9; }
fragment float4 PPBloomUpsampleBlurAndCombine_PS(V i [[stage_in]], texture2d<float> a [[texture(0)]]) { return a.read(uint2(i.p.xy)) * 1.5; }
fragment float4 FSR_Tonemap(V i [[stage_in]], texture2d<float> a [[texture(0)]]) { float4 c = a.read(uint2(i.p.xy)); return c / (1 + max3(c.r, c.g, c.b)); }
fragment float4 PPToneMap_LUT(V i [[stage_in]], texture2d<float> a [[texture(0)]]) { return a.read(uint2(i.p.xy)) / 8; }
kernel void FSR(texture2d<float> s [[texture(0)]], texture2d<float, access::write> d [[texture(1)]], uint2 p [[thread_position_in_grid]]) { d.write(s.read(p / 2), p); }
kernel void FSR_RCAS(texture2d<float> s [[texture(0)]], texture2d<float, access::write> d [[texture(2)]], uint2 p [[thread_position_in_grid]]) { d.write(s.read(p), p); }
kernel void CAS(texture2d<float> s [[texture(0)]], texture2d<float, access::write> d [[texture(1)]], texture2d<float> h [[texture(2)]], constant uint *vp [[buffer(9)]], uint2 p [[thread_position_in_grid]]) { uint2 q = p / 8; bool in = q.x >= vp[32] && q.y >= vp[33] && q.x <= vp[34] && q.y <= vp[35]; d.write(in && h.read(q).r < 0.5 ? s.read(p) : float4(50), p); })" options:nil error:&err];
        if (!lib) {
            printf("%s\n", err.description.UTF8String);
            return 1;
        }
        const uint32_t W = 640, H = 360, OW = 1280, OH = 720;
        id<MTLBuffer> ring = [dev newBufferWithLength:65536 options:0];
        memset(ring.contents, 0, 65536);
        auto &d = blob(0x900);
        auto &m = blob(8);
        auto &frameIndex = blob(8);
        auto &r = blob(0x3000);
        m.w(0, d.p());
        r.w(0x2d40, m.p()).w(0x2d50, frameIndex.p());
        for (int i = 0; i < 4; i++) d.w(0x858 + 8 * i, (__bridge void *)ring);
        r.w(0x2b80, -1);
        std::vector<Tex *> texs;
        std::vector<id<MTLTexture>> keep;
        auto tex_ = [&](MTLPixelFormat f, uint32_t tw, uint32_t th, uint32_t flags, bool write) {
            auto *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:f width:tw height:th mipmapped:NO];
            td.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead | (write ? MTLTextureUsageShaderWrite : 0);
            td.storageMode = MTLStorageModePrivate;
            id<MTLTexture> t = [dev newTextureWithDescriptor:td];
            keep.push_back(t);
            auto &b = blob(0x80);
            b.w(0x10, int(tw)).w(0x14, int(th)).w(0x24, flags).w(0x38, (__bridge void *)t);
            texs.push_back(b.p());
            return b.p();
        };
        constexpr auto Hdr = MTLPixelFormatRG11B10Float;
        auto *colour = tex_(Hdr, W, H, 8, 1), *depth = tex_(MTLPixelFormatDepth32Float_Stencil8, W, H, 0x40, 0),
             *linear = tex_(MTLPixelFormatR32Float, W, H, 8, 0), *motion = tex_(MTLPixelFormatRG16Float, W, H, 8, 0),
             *taa = tex_(Hdr, W, H, 8, 1), *bloom = tex_(Hdr, W, H, 8, 1), *tone = tex_(Hdr, W, H, 8, 1),
             *scaled = tex_(Hdr, OW, OH, 0x100, 1), *sharp = tex_(Hdr, OW, OH, 0x100, 1), *cas = tex_(Hdr, OW, OH, 0x100, 1),
             *hair = tex_(MTLPixelFormatR8Unorm, W / 8, H / 8, 8, 0), *ldr = tex_(MTLPixelFormatRGB10A2Unorm, OW, OH, 8, 0),
             *noMotion = tex_(MTLPixelFormatRGBA8Unorm, 16, 16, 8, 0);
        defaultTex = (void *)colour;
        auto &bucket = blob(4);
        bucket.w(0, 0);
        auto &next = blob(256);
        auto &keys = blob(256);
        for (size_t i = 0; i < texs.size(); i++) next.w(4 * i, i + 1 < texs.size() ? int(i + 1) : -1), keys.w(8 * i, texs[i]);
        d.w(0x310, 1).w(0x308, bucket.p()).w(0x318, next.p()).w(0x328, keys.p());
        // Shaders: a record each, with its function; draws bring their pipeline.
        struct Shader {
            NSString *name;
            MTLPixelFormat target;
            bool compute;
            id<MTLFunction> f;
            id pso;
        };
        static std::vector<Shader> sh;
        for (auto &x : std::vector<std::tuple<NSString *, MTLPixelFormat, bool>>{
                 {@"Scene", Hdr, false},
                 {@"LinearizeDepth", MTLPixelFormatR32Float, false},
                 {@"VelocityBufferCamera_PS", MTLPixelFormatRG16Float, false},
                 {@"PPTAA_PS", Hdr, false},
                 {@"PPBloomUpsampleBlurAndCombine_PS", Hdr, false},
                 {@"FSR_Tonemap", Hdr, false},
                 {@"PPToneMap_LUT", MTLPixelFormatRGB10A2Unorm, false},
                 {@"FSR", Hdr, true},
                 {@"FSR_RCAS", Hdr, true},
                 {@"CAS", Hdr, true}}) {
            Shader s{std::get<0>(x), std::get<1>(x), std::get<2>(x)};
            s.f = [lib newFunctionWithName:s.name];
            if (s.compute)
                s.pso = [dev newComputePipelineStateWithFunction:s.f error:&err];
            else {
                auto *pd = [MTLRenderPipelineDescriptor new];
                pd.vertexFunction = [lib newFunctionWithName:@"v"];
                pd.fragmentFunction = s.f;
                pd.colorAttachments[0].pixelFormat = s.target;
                if (sh.empty())
                    pd.depthAttachmentPixelFormat = pd.stencilAttachmentPixelFormat = MTLPixelFormatDepth32Float_Stencil8;
                s.pso = [dev newRenderPipelineStateWithDescriptor:pd error:&err];
            }
            if (!s.pso) {
                printf("%s\n", err.description.UTF8String);
                return 1;
            }
            sh.push_back(s);
        }
        auto pool = [&](size_t at, size_t stride, size_t n, std::function<void(uint8_t *, size_t)> fill) {
            auto &chunk = blob(stride * 16), &chunks = blob(8), &gens = blob(64), &gen = blob(8);
            chunks.w(0, chunk.p());
            gen.w(0, gens.p());
            for (int i = 0; i < 16; i++) gens.w(4 * i, 5u);
            for (size_t i = 0; i < n; i++) fill(chunk.p() + stride * i, i);
            d.w(at, chunks.p()).w(at + 8, gen.p()).w(at + 0x10, 16u);
        };
        auto handle = [](uint32_t i) { return uint64_t(5) << 32 | i; };
        pool(8, 0x50, sh.size(), [&](uint8_t *s, size_t i) {
            w(s, 0, 8u);
            w(s, 4, 8u);
            w(s, 8, 1u);
            w(s, sh[i].compute ? 0x28 : 0x20, (__bridge void *)sh[i].f);
        });
        auto *dd = [MTLDepthStencilDescriptor new];
        dd.depthCompareFunction = MTLCompareFunctionAlways;
        dd.depthWriteEnabled = YES;
        static id<MTLDepthStencilState> ds;
        ds = [dev newDepthStencilStateWithDescriptor:dd];
        pool(0x278, 16, 1, [&](uint8_t *s, size_t) { w(s, 0, (__bridge void *)ds); });
        auto &raster = blob(8);
        auto bind = [](uint8_t *b, int v, int f, int c) {
            memset(b, 0xff, 9);
            b[1] = v;
            b[5] = f;
            b[6] = c;
        };
        auto indexOf_ = [&](NSString *n) {
            for (size_t i = 0; i < sh.size(); i++)
                if ([sh[i].name isEqualToString:n]) return uint32_t(i);
            return 99u;
        };
        auto pass = [&](Rec &R, NSString *shader, uint8_t *target, uint8_t *z, std::vector<std::pair<int, uint8_t *>> reads,
                        std::vector<std::pair<int, uint64_t>> blocks) {
            auto &att = blob(0x2c * 2);
            w(att.p(), 0xc, 0);
            w(att.p(), 0x10, 3);
            if (z) {
                w(att.p() + 0x2c, 0x14, 0);
                w(att.p() + 0x2c, 0x18, 3);
                w(att.p() + 0x2c, 0x1c, 0);
                w(att.p() + 0x2c, 0x20, 3);
                att.p()[0x2c + 0x28] = 1;
            }
            static int first[] = {0};
            auto &sub_ = blob(0x28);
            sub_.w(0, first).w(0xc, 1).w(0x10, z ? 1 : -1);
            auto &rp = blob(0x30);
            rp.w(0, att.p()).w(0xc, z ? 2 : 1).w(0x10, sub_.p()).w(0x1c, 1);
            auto &ent = blob(0x30);
            ent.w(0, target).w(8, int16_t(-1)).w(0x10, -1);
            if (z) ent.w(0x18, z).w(0x20, int16_t(-1)).w(0x28, -1);
            auto &fb = blob(0x10);
            fb.w(0, ent.p()).w(0xc, z ? 2 : 1);
            auto *c = R.add(0x2f, 15);
            w(c, 8, rp.p());
            w(c, 0x10, fb.p());
            R.add(8, 17, 8);
            for (auto &x : reads) {
                c = R.add(0x28, 31);
                bind(c + 1, -1, x.first, -1);
                w(c, 0x10, x.second);
                w(c, 0x18, int16_t(-1));
            }
            for (auto &x : blocks) {
                c = R.add(0x28, 7);
                w(c, 0x10, x.second);
                bind(c + 0x18, -1, x.first, -1);
            }
            uint32_t i = indexOf_(shader);
            c = R.add(0x88, 43);
            w(c, 8, handle(i));
            w(c, 0x10, z ? handle(0) : Invalid);
            w(c, 0x20, raster.p());
            w(c, 0x28, uint64_t(1));
            c[0x7c] = 1;
            w(c, 0x80, (__bridge void *)sh[i].pso);
            c = R.add(0xc, 46);
            w(c, 8, 3u);
            R.add(1, 18, 1);
        };
        auto compute = [&](Rec &R, NSString *shader, std::vector<std::pair<int, uint8_t *>> t,
                           std::vector<std::pair<int, uint64_t>> blocks, bool begin) {
            uint8_t *c;
            if (begin) R.add(2, 16, 2);
            uint32_t i = indexOf_(shader);
            c = R.add(0x10, 24);
            w(c, 8, handle(i));
            for (auto &x : t) {
                c = R.add(0x28, 31);
                bind(c + 1, -1, -1, x.first);
                w(c, 0x10, x.second);
                w(c, 0x18, int16_t(-1));
            }
            for (auto &x : blocks) {
                c = R.add(0x28, 7);
                w(c, 0x10, x.second);
                bind(c + 0x18, -1, -1, x.first);
            }
            static std::deque<void *> ps;
            ps.push_back((__bridge void *)sh[i].pso);
            c = R.add(0x20, 49);
            w(c, 8, &ps.back());
            w(c, 0x10, (OW + 7) / 8);
            w(c, 0x14, (OH + 7) / 8);
            w(c, 0x18, 1u);
        };
        constexpr uint64_t Temporal = 0x1000, Viewport = 0x2000, Camera = 0x3000;
        auto *cam = (float *)((char *)ring.contents + Camera), *tmp = (float *)((char *)ring.contents + Temporal);
        auto *vp = (char *)ring.contents + Viewport;
        cam[21] = 1.7f;
        cam[48] = 0.1f;
        cam[49] = 1000;
        cam[30] = 0.1f * 1000 / (1000 - 0.1f);
        cam[26] = 1 - cam[30] / 0.1f;
        cam[4] = 2;
        cam[5] = -1;
        ((float *)vp)[0] = ((float *)vp)[1] = 1;
        ((uint32_t *)vp)[4] = W;
        ((uint32_t *)vp)[5] = H;
        {
            uint32_t b[] = {0, 0, W / 8 - 1, H / 8 - 1};
            memcpy(vp + 128, b, 16);
        }
        static Rec first, second, reset;
        pass(first, @"Scene", colour, depth, {}, {{8, Temporal}});
        pass(first, @"LinearizeDepth", linear, nullptr, {{0, depth}}, {});
        pass(first, @"VelocityBufferCamera_PS", motion, nullptr, {}, {{11, Camera}});
        auto post = [&](Rec &R, uint8_t *mv) {
            pass(R, @"PPTAA_PS", taa, nullptr, {{0, colour}, {2, mv}}, {{8, Temporal}, {9, Viewport}});
            pass(R, @"PPBloomUpsampleBlurAndCombine_PS", bloom, nullptr, {{0, taa}}, {});
            pass(R, @"FSR_Tonemap", tone, nullptr, {{0, bloom}}, {});
            compute(R, @"FSR", {{0, tone}, {1, scaled}}, {}, true);
            compute(R, @"FSR_RCAS", {{0, scaled}, {2, sharp}}, {}, false);
            compute(R, @"CAS", {{0, sharp}, {1, cas}, {2, hair}}, {{9, Viewport}}, false);
            pass(R, @"PPToneMap_LUT", ldr, nullptr, {{0, cas}}, {});
        };
        post(second, motion);
        post(reset, noMotion);
        auto listOf = [&](Rec &R) {
            auto &g = blob(sizeof(Page4));
            Page4 q = {R.mem, sizeof R.mem, uint32_t(R.at), R.n, 0, nullptr};
            memcpy(g.p(), &q, sizeof q);
            auto &x = blob(0x90);
            x.w(8, g.p()).w(0x38, r.p());
            x.p()[0x81] = 1;
            return x.p();
        };
        uint8_t *L1 = listOf(first), *L2 = listOf(second), *L3 = listOf(reset);
        queue = [dev newMTL4CommandQueue];
        set = [dev newResidencySetWithDescriptor:[MTLResidencySetDescriptor new] error:&err];
        [queue addResidencySet:set];
        standIn = [dev newBufferWithLength:8 << 20 options:0];
        addKnown((__bridge void *)standIn, false);
        addKnown((__bridge void *)ring, false);
        expect(fxSetup(dev), "setup");
        chosenMode = modeNow;
        chosenGeneration = genNow;
        for (int f = 0; f < Frames; f++)
            skinFence[f] = [dev newFence], frameDraw[f] = [dev newFence], frameCompute[f] = [dev newFence],
            lights[f] = [dev newFence];
        for (int i = 0; i < FixedLists; i++) ready(lists[i], i);
        [set commit];
        id<MTLSharedEvent> ev = [dev newSharedEvent];
        __block int gpuErrors = 0;
        uint64_t n = 0;
        const char *resolved = nullptr;
        auto *co = [MTL4CommitOptions new];
        [co addFeedbackHandler:^(id<MTL4CommitFeedback> f) {
          if (f.error) {
              gpuErrors++;
              printf("GPU: %s\n", f.error.description.UTF8String);
          }
        }];
        // A frame as closeWindow() puts it together. Returns the reason it would fail.
        auto frame = [&](uint8_t *post, float jx, float jy) -> const char * {
            fxChoose();
            tick++;
            plan.previous = plan.slot;
            plan.frame++;
            plan.scene++;
            plan.slot = plan.frame % Frames;
            bornIn = plan.frame;
            tmp[52] = jx;
            tmp[53] = jy;
            List &a = lists[20], &b = lists[21];
            a.pre = b.pre = 0;
            a.rcb = L1;
            b.rcb = post;
            std::vector<List *> of = {&a, &b};
            for (auto *l : of) {
                l->full = false;
                l->vertexDraws = l->vertexCompute = false;
                l->forDraws.reset();
                l->forComputes.reset();
                l->forVertex.reset();
                if (l == &b) l->forDraws.set(20), l->forComputes.set(20);
                l->encode();
                if (l->why) return l->why;
                for (auto &x : l->fresh) addKnown(x.first, x.second);
                for (auto &p : l->passes)
                    for (int i = 0; i < p.colors; i++) l->touch(p.color[i].tex, DrawWrites);
                if (l->passes[0].depth.tex) l->touch(l->passes[0].depth.tex, DrawWrites);
            }
            fileMarks(of);
            firstWrites(of);
            if ((resolved = fxResolve(of))) return resolved;
            if (order(of)) return "missing wait";
            [set commit];
            for (auto &u : ups)
                if (auto *w = fxUpscale(u)) return w;
            std::vector<id<MTL4CommandBuffer>> bs;
            for (auto *l : of) {
                if (l->cut) {
                    bs.push_back(l->head);
                    bs.push_back(upBuffer[plan.slot]);
                }
                bs.push_back(l->cb);
            }
            [queue commit:bs.data() count:bs.size() options:co];
            fxDone(true);
            [queue signalEvent:ev value:++n];
            event = ev;
            value = n;
            if (n >= Frames) [ev waitUntilSignaledValue:n - Frames + 2 timeoutMS:5000];
            return nullptr;
        };
        firstAlloc[0] = [dev newCommandAllocator];
        firstBuffer[0] = [dev newCommandBuffer];
        id<MTLCommandQueue> q3 = [dev newCommandQueue];
        auto drain = [&] { [ev waitUntilSignaledValue:n timeoutMS:20000]; };
        auto readBack = [&](id<MTLTexture> t) {
            drain();
            id<MTLBuffer> x = [dev newBufferWithLength:t.width * t.height * 4 options:0];
            id<MTLCommandBuffer> cb = [q3 commandBuffer];
            id<MTLBlitCommandEncoder> b = [cb blitCommandEncoder];
            [b copyFromTexture:t
                             sourceSlice:0
                             sourceLevel:0
                            sourceOrigin:{0, 0, 0}
                              sourceSize:{t.width, t.height, 1}
                                toBuffer:x
                       destinationOffset:0
                  destinationBytesPerRow:t.width * 4
                destinationBytesPerImage:t.width * t.height * 4];
            [b endEncoding];
            [cb commit];
            [cb waitUntilCompleted];
            return x;
        };
        auto metal = [&](uint8_t *t) { return (id<MTLTexture>)obj(at<void *>(t, 0x38)); };
        {
            id<MTLCommandBuffer> cb = [q3 commandBuffer];
            auto *rd = [MTLRenderPassDescriptor new];
            rd.colorAttachments[0].texture = metal(hair);
            rd.colorAttachments[0].loadAction = MTLLoadActionClear;
            rd.colorAttachments[0].storeAction = MTLStoreActionStore;
            [[cb renderCommandEncoderWithDescriptor:rd] endEncoding];
            [cb commit];
            [cb waitUntilCompleted];
        }
        // The reference: a scaler of its own, fed the same images one frame at a time, everything finished in between.
        auto *sd = [MTLFXTemporalScalerDescriptor new];
        sd.inputWidth = W;
        sd.inputHeight = H;
        sd.outputWidth = OW;
        sd.outputHeight = OH;
        sd.colorTextureFormat = sd.outputTextureFormat = Hdr;
        sd.depthTextureFormat = MTLPixelFormatDepth32Float_Stencil8;
        sd.motionTextureFormat = MTLPixelFormatRG16Float;
        sd.requiresSynchronousInitialization = YES;
        id<MTL4FXTemporalScaler> ref = [sd newTemporalScalerWithDevice:dev compiler:fxCompiler];
        auto *rt = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:Hdr width:OW height:OH mipmapped:NO];
        rt.storageMode = MTLStorageModePrivate;
        rt.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
        id<MTLTexture> refOut = [dev newTextureWithDescriptor:rt];
        id<MTLResidencySet> rs = [dev newResidencySetWithDescriptor:[MTLResidencySetDescriptor new] error:&err];
        for (id<MTLTexture> t : {refOut, metal(colour), metal(bloom), metal(depth), metal(motion)}) [rs addAllocation:t];
        [rs commit];
        id<MTL4CommandQueue> rq = [dev newMTL4CommandQueue];
        [rq addResidencySet:rs];
        id<MTL4CommandAllocator> ra = [dev newCommandAllocator];
        id<MTL4CommandBuffer> rb = [dev newCommandBuffer];
        id<MTLSharedEvent> re = [dev newSharedEvent];
        uint64_t rn = 0;
        auto reference = [&](float jx, float jy, bool rst) {
            drain();
            auto metal = [&](uint8_t *t) {
                auto *p = at<void *>(t, 0x38);
                return (id<MTLTexture>)obj(p);
            };
            [ra reset];
            [rb beginCommandBufferWithAllocator:ra];
            ref.colorTexture = metal(bloom);
            ref.depthTexture = metal(depth);
            ref.motionTexture = metal(motion);
            ref.outputTexture = refOut;
            ref.jitterOffsetX = -jx;
            ref.jitterOffsetY = jy;
            ref.motionVectorScaleX = ref.motionVectorScaleY = -1;
            ref.depthReversed = YES;
            ref.preExposure = 1;
            ref.reset = rst;
            [ref encodeToCommandBuffer:rb];
            [rb endCommandBuffer];
            [rq commit:&rb count:1];
            [rq signalEvent:re value:++rn];
            [re waitUntilSignaledValue:rn timeoutMS:20000];
        };
        auto same = [&](id<MTLTexture> a, id<MTLTexture> b) {
            auto x = readBack(a), y = readBack(b);
            size_t diff = 0;
            for (size_t i = 0; i < x.length / 4; i++) diff += ((uint32_t *)x.contents)[i] != ((uint32_t *)y.contents)[i];
            if (diff) printf("   %zu of %lu pixels differ\n", diff, (unsigned long)x.length / 4);
            return !diff;
        };
        auto halton = [](int i, int b) {
            float f = 1, r = 0;
            for (; i; i /= b) f /= b, r += f * (i % b);
            return r - 0.5f;
        };
        const char *why = frame(L2, 0.1f, 0.2f);
        printf("first frame: %s\n", why ?: "ours");
        expect(!why || !strcmp(why, "MetalFX: scene inputs"),
               "the first frame is ours, unless MetalFX has still to see its inputs");
        for (int i = 0; i < 3; i++)
            if (auto *x = frame(L2, 0, 0)) printf("  %s\n", x);
        expect(fx.has(fx.taa, at<void *>(taa, 0x38)), "TAA's target is known after an upscale");
        int ours = 0;
        bool equal = true, passes = true;
        for (int i = 0; i < 42; i++) {
            float jx = halton(i % 8 + 1, 2), jy = halton(i % 8 + 1, 3);
            if (i == 0) upFrame = 0;
            const char *x = frame(L2, jx, jy);
            if (x) {
                printf("frame %d: %s\n", i, x);
                passes = false;
                upFrame = 0;
                continue;
            }
            ours++;
            reference(jx, jy, i == 0);
            if (i % 6 == 0 || i > 30) equal &= same(refOut, metal(sharp));
        }
        expect(!lists[21].full, "list 21 waits for the one list alone");
        expect(passes, "every frame after that is ours");
        expect(equal, "Temporal: the same image as a scaler that runs alone, over a history of frames, also with precise waits");
        expect(same(metal(colour), metal(taa)), "TAA is left out: its output is its input");
        expect(same(metal(sharp), metal(cas)), "CAS reaches the whole image with the widened hair mask");
        {
            drain();
            auto x = readBack(metal(sharp));
            auto *p = (uint32_t *)x.contents;
            std::set<uint32_t> v(p, p + x.length / 4);
            expect(v.size() > 1000, "and it is a picture");
        }
        // As fast as it goes, four frames in flight, then the same without a pause for the last image
        for (int i = 0; i < 40; i++) frame(L2, halton(i % 8 + 1, 2), halton(i % 8 + 1, 3));
        auto quick = readBack(metal(sharp));
        upFrame = 0;
        for (int i = 0; i < 1; i++) frame(L2, 0.25f, -0.25f);
        reference(0.25f, -0.25f, true);
        expect(same(refOut, metal(sharp)), "history starts anew after a gap");
        {
            for (int i = 0; i < 3; i++) frame(L2, 0.1f, 0.1f);
            int resets = fxResets;
            const char *x = frame(L3, 0.2f, -0.1f);
            id<MTLTexture> still = ups.empty() ? nil : tex(ups[0].motion);
            printf("anew: %s\n", x ?: "ours"); // BG3 hands TAA a 16x16 texture for the motion vectors
            expect(
                !x && ups.size() == 1 && ups[0].reset && fxResets == resets + 1 && still.width == W && still.height == H &&
                    still != metal(noMotion),
                "a frame that BG3 starts anew is ours: the scaler starts anew too, with motion vectors that say nothing moves");
            bool cut = false;
            for (auto &c : chain) cut |= c.second.cut;
            expect(cut, "and no frame is generated across it");
            reference(0.2f, -0.1f, true);
            bool equal = same(refOut, metal(sharp));
            if (!equal) printf("   (the reference has the real motion vectors)\n");
            auto a = readBack(metal(sharp));
            auto *p = (uint32_t *)a.contents;
            std::set<uint32_t> v(p, p + a.length / 4);
            expect(v.size() > 1000, "and it is a picture");
            resets = fxResets;
            x = frame(L2, 0, 0);
            expect(!x && fxResets == resets + 1, "the frame after it starts anew once more, as after a warm-up");
            x = frame(L2, 0, 0);
            expect(!x && fxResets == resets + 1, "and then the history runs on");
        }
        {
            plan.main = false;
            plan.scene--;
            const char *x = frame(L2, 0, 0);
            expect(!x && ups.empty() && lists[21].sightings.empty() && !lists[21].cut,
                   "a window that is not the main frame's is left alone by MetalFX");
            plan.main = true;
        }
        theMode = 2;
        {
            const char *x = frame(L2, 0, 0);
            printf("spatial: %s\n", x ?: "ours");
            expect(!x && ups.size() == 1, "Spatial: the scaler is made in the frame that first needs it");
            x = frame(L2, 0, 0);
            expect(!x, "Spatial");
            auto a = readBack(metal(sharp));
            auto *p = (uint32_t *)a.contents;
            std::set<uint32_t> v(p, p + a.length / 4);
            expect(v.size() > 100, "Spatial gives a picture");
        }
        theMode = 3;
        settle = .3;
        {
            drain();
            upscalers.clear();
            auto kinds = [] {
                int k = 0;
                for (auto &u : upscalers) k |= 1 << u.first[0];
                return k;
            };
            const char *x = frame(L2, 0, 0);
            for (int i = 0; i < 3 && x; i++) x = frame(L2, 0, 0);
            expect(!x && ups.size() == 1 && kinds() == 4, "a size that has just changed is scaled by Spatial, and is ours");
            auto a = readBack(metal(sharp));
            auto *p = (uint32_t *)a.contents;
            std::set<uint32_t> v(p, p + a.length / 4);
            expect(v.size() > 100, "and is a picture");
            usleep(320000);
            int resets = fxResets;
            x = frame(L2, 0.1f, 0.1f);
            reference(0.1f, 0.1f, true);
            expect(!x && (kinds() & 8) && fxResets == resets + 1 && same(refOut, metal(sharp)),
                   "once it holds Temporal takes over, with a new history");
            settle = 0;
        }
        theMode = 1;
        {
            const char *x = nullptr;
            for (int i = 0; i < 5; i++)
                if (!(x = frame(L2, 0, 0)))
                    break;
                else
                    printf("  fsr: %s\n", x);
            expect(!x && ups.empty() && !lists[21].cut, "FSR stays BG3's own");
        }
        theMode = 0;
        {
            chosenMode = modeNow;
            const char *x = nullptr;
            for (int i = 0; i < 5; i++)
                if (!(x = frame(L2, 0, 0))) break;
            expect(!x && lists[21].sightings.empty(), "Off: nothing is watched");
        }
        { // ---- What the scaler reads is known to the check, which runs once the scaler is known: whole frames through
          // viewFinish() and closeWindow()
            drain();
            theMode = 3;
            settle = 0;
            static void *noBatch, *batches[17];
            stubs[0x1065512d4] = (void *)+[](void *, bool) {};
            stubs[0x105f7d304] = (void *)nop;
            stubs[0x108ac8048] = &noBatch;
            static std::string said;
            onFatal = [](const char *x) {
                if (said.empty()) said = x;
            };
            expect(startWaits() && kindsHaveRows(), "the table is sound");
            group = dispatch_group_create();
            workers = dispatch_queue_create("offline", DISPATCH_QUEUE_CONCURRENT);
            event = [dev newSharedEvent];
            value = 0;
            committed = [dev newSharedEvent];
            committedValue = 0;
            for (int f = 0; f < Frames; f++) {
                slotValue[f] = 0;
                firstAlloc[f] = [dev newCommandAllocator];
                firstBuffer[f] = [dev newCommandBuffer];
            }
            for (size_t i = 0; i < Slots; i++) known[i].pinned = known[i].key.load() != nullptr;
            auto &viewVT = blob(0x80);
            viewVT.w(0x70, (void *)+[](const void *) { return 1; }).w(0x28, (void *)viewFinish);
            static Rec none;
            none.add(1, 18, 1);
            auto put90 = [&](uint8_t *to, Rec *R) {
                memcpy(to, listOf(R ? *R : none), 0x90);
                to[0x81] = R != nullptr;
            };
            constexpr uintptr_t Deferred = 0x10885dbf8, LocalLights = 0x108869ec8, Alpha = 0x10885b118, Post = 0x10886b590;
            id<MTLCommandBuffer> bg3 = [q3 commandBuffer];
            hookMetal3(object_getClass(bg3));
            frameQueue = (__bridge void *)q3;
            isSetUp = true;
            failed = false;
            frameOpen = false;
            mainRenderer = r.p();
            renderThread = pthread_self();
            plan.strict = false;
            plan.main = true;
            planNext();
            auto run = [&](uintptr_t last, Rec *behind) {
                said.clear();
                bg3 = [q3 commandBuffer];
                r.w(0x28, (__bridge void *)bg3);
                struct {
                    uintptr_t vt;
                    Rec *R;
                } stages[] = {{Deferred, &first}, {Post, &second}, {last, behind}};
                auto &v = blob(0x2200), &f = blob(0x4400), &list = blob(24), &views = blob(8);
                int n = 0;
                for (auto &x : stages) {
                    auto &s = blob(0x4400);
                    s.w(0, x.vt + 0x10).w(8, v.p());
                    s.p()[0x18] = 1;
                    if (x.vt == Deferred)
                        put90(s.p() + 0x2160, nullptr), put90(s.p() + 0x4280, x.R);
                    else
                        put90(s.p() + 0x30, x.R);
                    list.w(8 * n++, s.p());
                }
                v.w(0, viewVT.p()).w(8, f.p()).w(0x20, list.p()).w(0x2c, n).w(0x38, batches);
                v.p()[0x2158] = 1;
                put90(v.p() + 0x50, nullptr);
                views.w(0, v.p());
                f.w(0x42f0, views.p()).w(0x42fc, 1);
                f.p()[0x4300] = 1;
                viewFinish(v.p());
                const bool ours = window.ours;
                const std::string why = said;
                [bg3 commit];
                [event waitUntilSignaledValue:value timeoutMS:20000];
                failed = false;
                if (!plan.active.load()) planNext();
                return ours ? std::string("ours") : why;
            };
            static Rec overColour, overDepth, overMotion, elsewhere;
            auto *otherDepth = tex_(MTLPixelFormatDepth32Float_Stencil8, W, H, 0x40, 0), *otherColour = tex_(Hdr, W, H, 8, 1);
            pass(overColour, @"Scene", bloom, otherDepth, {}, {{8, Temporal}});
            pass(overMotion, @"VelocityBufferCamera_PS", motion, nullptr, {}, {{11, Camera}});
            pass(overDepth, @"Scene", otherColour, depth, {}, {{8, Temporal}});
            static uint8_t *spareTex;
            spareTex = tex_(MTLPixelFormatRG16Float, W, H, 8, 0);
            pass(elsewhere, @"VelocityBufferCamera_PS", spareTex, nullptr, {}, {{11, Camera}});
            auto kinds = [] {
                int k = 0;
                for (auto &u : upscalers) k |= 1 << u.first[0];
                return k;
            };
            auto temporal = [&] { return ups.size() == 1 && kinds() & 8; };
            std::string x;
            for (int i = 0; i < 4; i++) x = run(LocalLights, &elsewhere);
            if (x != "ours") printf("  %s\n", x.c_str());
            expect(x == "ours" && temporal(),
                   "a whole frame with Temporal in it is ours, with a list behind it that has no wait for post-process");
            struct {
                Rec *R;
                const char *what;
            } over[] = {{&overColour, "colour"}, {&overDepth, "depth"}, {&overMotion, "motion"}};
            for (auto &o : over) {
                const std::string bad1 = run(LocalLights, o.R);
                const bool scaled = ups.size() == 1;
                std::string good;
                for (int i = 0; i < 3; i++) good = run(Alpha, o.R);
                printf("  %s: %s / %s\n", o.what, bad1.c_str(), good.c_str());
                expect(scaled && bad1.find("missing wait") != bad1.npos &&
                           bad1.find("local light shadows: compute in post-process") != bad1.npos,
                       (std::string("a later list that draws over the scaler's ") + o.what +
                        " without a wait for post-process is found")
                           .c_str());
                expect(good == "ours", "and one that has the wait in its row is fine");
            }
            theMode = 2;
            for (int i = 0; i < 3; i++) x = run(LocalLights, &elsewhere);
            expect(x == "ours" && ups.size() == 1, "a whole frame with Spatial in it is ours as well");
            for (auto *R : {&overDepth, &overMotion})
                x = run(LocalLights, R), expect(x == "ours", "Spatial reads neither depth nor motion: no wait is asked for");
            x = run(LocalLights, &overColour);
            expect(x.find("compute in post-process") != x.npos, "and a later list that draws over its input is found");
            {
                theMode = 3;
                for (int i = 0; i < 3; i++) x = run(LocalLights, &elsewhere);
                const bool before = x == "ours" && ups.size() == 1;
                x = run(Alpha, &second);
                expect(before && !window.ours && x.empty() && window.left,
                       "two upscaled views in one frame (split-screen): BG3 draws it, and it is no error");
                for (int i = 0; i < 2; i++) x = run(Alpha, &second);
                expect(x == "ours" && ups.empty() && !fx.on, "the next ones are ours, with BG3's own FSR");
                tick = fxRestTo;
                for (int i = 0; i < 4; i++) x = run(LocalLights, &elsewhere);
                expect(x == "ours" && ups.size() == 1, "and MetalFX is back once there is one view again");
            }
            [event waitUntilSignaledValue:value timeoutMS:20000];
            onFatal = nullptr;
        }
        drain();
        expect(!gpuErrors, "no GPU errors");
        printf("%s\n", bad ? "FAILED" : "all passed");
        return bad;
    }
}

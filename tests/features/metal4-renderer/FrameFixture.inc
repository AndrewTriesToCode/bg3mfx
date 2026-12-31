// The start of the frame, shaders and shadow mask tests, up to the middle of their main(): a made-up renderer of BG3's
// with two recorded lists, encoded by Frame.mm and run on the GPU. No BG3 code or assets.
#include <deque>
#include <functional>
#include <objc/runtime.h>
#include <simd/simd.h>
#define BG3MFX_METAL4_TEST 1
#include "features/metal4-renderer/Frame.mm"
struct Blob {
    std::vector<uint8_t> b;
    Blob(size_t n = 0x3000) : b(n) {}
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
@interface LeftOver : NSObject {
@public
    std::atomic<int> shown;
}
@end
@implementation LeftOver
- (void)present {
    shown++;
}
- (void)submitGenerated:(id)g afterBuffer:(id)b interval:(double)i minimum:(double)m {
}
@end
@interface FakeImage : NSObject {
@public
    int plain, timed;
    double least;
}
@end
@implementation FakeImage
- (void)present {
    plain++;
}
- (void)presentAfterMinimumDuration:(CFTimeInterval)d {
    timed++;
    least = d;
}
@end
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
void BG3MFXFail(NSString *, NSString *, NSString *) {}
int main() {
    @autoreleasepool {
        plan.strict = false;
        id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
        NSError *err = nil;
        static uint8_t one = 1;
        static void *defaultTex;
        stubs = {{0x108af4128, &one},        {0x108af42b8, &defaultTex},  {0x106535eec, (void *)nop},
                 {0x10653613c, (void *)nop}, {0x106497fec, (void *)srgb}, {0x10645bf48, (void *)hash1}};
        id<MTLLibrary> lib =
            [dev newLibraryWithSource:
                     @"#include <metal_stdlib>\nusing namespace metal; struct V { float4 p [[position]]; }; vertex V v(uint i "
                     @"[[vertex_id]], constant float4 &o [[buffer(6)]]) { return {float4(float2(i & 1, i >> 1) * 4 - 1, o.x, "
                     @"1)}; } struct O { float4 a [[color(0)]]; float2 b [[color(1)]]; }; fragment O f(constant float4 &c "
                     @"[[buffer(7)]]) { return {c, c.xy}; } fragment float4 g(V i [[stage_in]], texture2d<float> t "
                     @"[[texture(3)]], depth2d<float> z [[texture(4)]], sampler s [[sampler(2)]]) { return t.read(uint2(i.p.xy)) "
                     @"* 0.5 + z.sample(s, float2(0.5)); } kernel void k(texture2d<float> t [[texture(0)]], device float4 *o "
                     @"[[buffer(3)]], uint2 p [[thread_position_in_grid]]) { if (all(p < 4)) o[p.y * 4 + p.x] += t.read(p); }"
                              options:nil
                                error:&err];
        if (!lib) {
            NSLog(@"%@", err);
            return 1;
        }
        auto pso = [&](NSString *f, MTLPixelFormat a, MTLPixelFormat b, MTLPixelFormat z) {
            auto *d = [MTLRenderPipelineDescriptor new];
            d.vertexFunction = [lib newFunctionWithName:@"v"];
            d.fragmentFunction = [lib newFunctionWithName:f];
            d.colorAttachments[0].pixelFormat = a;
            d.colorAttachments[1].pixelFormat = b;
            d.depthAttachmentPixelFormat = z;
            if (z == MTLPixelFormatDepth32Float_Stencil8) d.stencilAttachmentPixelFormat = z;
            NSError *e = nil;
            id<MTLRenderPipelineState> p = [dev newRenderPipelineStateWithDescriptor:d error:&e];
            if (!p) NSLog(@"%@", e);
            return p;
        };
        static id<MTLFunction> kernelFunction;
        kernelFunction = [lib newFunctionWithName:@"k"];
        id<MTLRenderPipelineState> p1 = pso(@"f", MTLPixelFormatRGBA8Unorm, MTLPixelFormatRG16Float,
                                            MTLPixelFormatDepth32Float_Stencil8),
                                   p2 = pso(@"g", MTLPixelFormatRGBA8Unorm, MTLPixelFormatInvalid, MTLPixelFormatInvalid);
        id<MTLComputePipelineState> pk = [dev newComputePipelineStateWithFunction:[lib newFunctionWithName:@"k"] error:&err];
        id<MTLBuffer> ring = [dev newBufferWithLength:65536 options:0], result = [dev newBufferWithLength:4096 options:0],
                      index = [dev newBufferWithLength:64 options:0];
        float c1[] = {0.5, 0, 0, 0, 1, 0.5, 0.25, 1};
        memcpy(ring.contents, c1, 32);
        uint16_t ix[] = {0, 1, 2};
        memcpy(index.contents, ix, 6);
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
        auto tex = [&](MTLPixelFormat f, uint32_t flags, bool pend) {
            auto *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:f width:64 height:32 mipmapped:NO];
            td.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
            td.storageMode = MTLStorageModePrivate;
            id<MTLTexture> t = [dev newTextureWithDescriptor:td];
            keep.push_back(t);
            auto &b = blob(0x80);
            b.w(0x10, 64).w(0x14, 32).w(0x24, flags).w(0x38, (__bridge void *)t).w(0x58, uint8_t(pend));
            b.w(0x60, 0.25f);
            b.w(0x70, uint8_t(2));
            texs.push_back(b.p());
            return b.p();
        };
        auto *color = tex(MTLPixelFormatRGBA8Unorm, 8, false), *motion = tex(MTLPixelFormatRG16Float, 8, true),
             *depth = tex(MTLPixelFormatDepth32Float_Stencil8, 0x40, false), *last = tex(MTLPixelFormatRGBA8Unorm, 8, false),
             *sampledPending = tex(MTLPixelFormatRGBA8Unorm, 8, true), *copied = tex(MTLPixelFormatRGBA8Unorm, 8, false),
             *cleared = tex(MTLPixelFormatRGBA8Unorm, 8, false), *pendingNow = tex(MTLPixelFormatRGBA8Unorm, 8, true);
        defaultTex = (void *)last;
        auto &bucket = blob(4);
        bucket.w(0, 0);
        auto &next = blob(256);
        auto &keys = blob(256);
        for (size_t i = 0; i < texs.size(); i++) next.w(4 * i, i + 1 < texs.size() ? int(i + 1) : -1), keys.w(8 * i, texs[i]);
        d.w(0x310, 1).w(0x308, bucket.p()).w(0x318, next.p()).w(0x328, keys.p());
        auto pool = [&](size_t at, size_t stride, std::vector<std::function<void(uint8_t *)>> fill) {
            auto &chunk = blob(stride * 8), &chunks = blob(8), &gens = blob(32), &gen = blob(8);
            chunks.w(0, chunk.p());
            gen.w(0, gens.p());
            for (int i = 0; i < 8; i++) gens.w(4 * i, 5u);
            for (size_t i = 0; i < fill.size(); i++) fill[i](chunk.p() + stride * i);
            d.w(at, chunks.p()).w(at + 8, gen.p()).w(at + 0x10, 8u);
        };
        auto H = [](uint32_t i) { return uint64_t(5) << 32 | i; };
        auto &table = blob(8), &node = blob(24);
        table.w(0, node.p());
        node.w(8, uint64_t(77)).w(16, (__bridge void *)p2);
        pool(8, 0x50,
             {[&](uint8_t *) {},
              [&](uint8_t *s) {
                  w(s, 0x38, table.p());
                  w(s, 0x40, 1u);
              },
              [&](uint8_t *s) {
                  w(s, 0, 8u);
                  w(s, 4, 8u);
                  w(s, 8, 1u);
                  w(s, 0x28, (__bridge void *)kernelFunction);
              }});
        auto *sd = [MTLSamplerDescriptor new];
        sd.supportArgumentBuffers = YES;
        id<MTLSamplerState> samp = [dev newSamplerStateWithDescriptor:sd];
        pool(0x158, 16, {[&](uint8_t *s) { w(s, 0, (__bridge void *)samp); }});
        auto *dd = [MTLDepthStencilDescriptor new];
        dd.depthCompareFunction = MTLCompareFunctionGreaterEqual;
        dd.depthWriteEnabled = YES;
        id<MTLDepthStencilState> ds = [dev newDepthStencilStateWithDescriptor:dd];
        pool(0x278, 16, {[&](uint8_t *s) { w(s, 0, (__bridge void *)ds); }});
        // Pass A: attachment 0 depth, 1 and 2 colour, like the G-buffer. Pass B: one colour.
        auto att = [&](uint8_t *a, bool z, int load, int store) {
            if (z) {
                w(a, 0x14, load);
                w(a, 0x18, store);
                w(a, 0x1c, load);
                w(a, 0x20, store);
                a[0x28] = 1;
            } else {
                w(a, 0xc, load);
                w(a, 0x10, store);
            }
        };
        auto &aA = blob(0x2c * 3);
        att(aA.p(), true, 1, 3);
        att(aA.p() + 0x2c, false, 1, 3);
        att(aA.p() + 0x58, false, 2, 3);
        static int ciA[] = {1, 2}, ciB[] = {0};
        auto &sA = blob(0x28);
        sA.w(0, ciA).w(0xc, 2).w(0x10, 0);
        auto &rpA = blob(0x30);
        rpA.w(0, aA.p()).w(0xc, 3).w(0x10, sA.p()).w(0x1c, 1);
        auto fbuf = [&](std::vector<uint8_t *> t) {
            auto &e = blob(0x18 * t.size());
            for (size_t i = 0; i < t.size(); i++) e.w(0x18 * i, t[i]).w(0x18 * i + 8, int16_t(-1)).w(0x18 * i + 0x10, -1);
            auto &f = blob(0x10);
            f.w(0, e.p()).w(0xc, int(t.size()));
            return f.p();
        };
        auto *fA = fbuf({depth, color, motion}), *fB = fbuf({last});
        auto &aB = blob(0x2c);
        att(aB.p(), false, 0, 3);
        auto &sB = blob(0x28);
        sB.w(0, ciB).w(0xc, 1).w(0x10, -1);
        auto &rpB = blob(0x30);
        rpB.w(0, aB.p()).w(0xc, 1).w(0x10, sB.p()).w(0x1c, 1);
        static Rec R1, R2;
        auto bind = [](uint8_t *b, int v, int f, int c) {
            memset(b, 0xff, 9);
            b[1] = v;
            b[5] = f;
            b[6] = c;
        };
        auto &raster = blob(8);
        raster.w(3, uint8_t(1));
        auto &ib = blob(0x28);
        ib.w(4, uint8_t(2)).w(0x20, (__bridge void *)index);
        auto beginPass = [&](Rec &R, uint8_t *rp, uint8_t *fb, int n) {
            auto *c = R.add(n * 16 + 0x2f, 15);
            w(c, 8, rp);
            w(c, 0x10, fb);
            w(c, 0x18, n);
            if (n) {
                auto *v = (float *)((uintptr_t(c) + 0x2f) & ~15ull);
                v[2] = 0;
                v[3] = 3;
                v[4] = 1;
                v[7] = 1;
            }
            R.add(8, 17, 8);
        };
        auto prepare = [&](Rec &R, uint32_t sh, void *p) {
            auto *c = R.add(0x88, 43);
            w(c, 8, H(sh));
            w(c, 0x10, sh ? Invalid : H(0));
            c[0x18] = 3;
            w(c, 0x20, raster.p());
            w(c, 0x28, uint64_t(1));
            w(c, 0x70, ib.p());
            c[0x7c] = 1;
            w(c, 0x80, p);
        };
        auto ringBind = [&](Rec &R, uint64_t off, int v, int f) {
            auto *c = R.add(0x28, 7);
            w(c, 0x10, off);
            bind(c + 0x18, v, f, -1);
        };
        R1.add(8, 3, 8);
        beginPass(R1, rpA.p(), fA, 3);
        ringBind(R1, 0, 6, -1);
        ringBind(R1, 16, -1, 7);
        prepare(R1, 0, (__bridge void *)p1);
        {
            auto *c = R1.add(0x14, 41);
            w(c, 4, 0);
            w(c, 8, 0);
            w(c, 0xc, 32);
            w(c, 0x10, 32);
        }
        {
            auto *c = R1.add(0x10, 47);
            w(c, 8, 3u);
        }
        R1.add(1, 18, 1);
        R2.add(8, 3, 8);
        auto setTex = [&](Rec &R, void *t, int f, int c0) {
            auto *c = R.add(0x28, 31);
            bind(c + 1, -1, f, c0);
            w(c, 0x10, t);
            w(c, 0x18, int16_t(-1));
        };
        setTex(R2, color, 3, 0);
        setTex(R2, depth, 4, -1);
        setTex(R2, sampledPending, 5, -1);
        {
            auto *c = R2.add(0x20, 38);
            w(c, 8, H(0));
            bind(c + 0x10, -1, 2, -1);
        }
        {
            R2.add(2, 16, 2);
            auto *s = R2.add(0x10, 24);
            w(s, 8, H(2));
            auto &buf = blob(0x20);
            buf.w(0, (__bridge void *)result).w(0x18, 4096u);
            auto *c = R2.add(0x20, 34);
            w(c, 8, buf.p());
            bind(c + 0x10, -1, -1, 3);
            static void *pkp = (__bridge void *)pk;
            for (int i = 0; i < 2; i++) {
                auto *g = R2.add(0x20, 49);
                w(g, 8, &pkp);
                w(g, 0x10, 8u);
                w(g, 0x14, 4u);
                w(g, 0x18, 1u);
            }
        }
        {
            static Tex *one1[] = {cleared};
            static float col[] = {1, 0, 0, 1};
            auto *c = R2.add(0x28, 13);
            w(c, 8, one1);
            w(c, 0x10, 1);
            w(c, 0x14, 1);
            w(c, 0x18, col);
            c = R2.add(0x18, 10);
            w(c, 8, pendingNow);
        }
        auto &fill = blob(0x20);
        id<MTLBuffer> filled = [dev newBufferWithLength:256 options:0];
        fill.w(0, (__bridge void *)filled).w(0x18, 256u);
        {
            auto *c = R2.add(0x18, 14);
            w(c, 8, fill.p());
            w(c, 0x10, 7u);
        }
        beginPass(R2, rpB.p(), fB, 0);
        ringBind(R2, 0, 6, -1);
        prepare(R2, 1, nullptr);
        {
            auto *c = R2.add(0x18, 21);
            w(c, 8, uint64_t(9));
        }
        {
            auto *c = R2.add(0xc, 46);
            w(c, 8, 3u);
        }
        R2.add(1, 18, 1);
        {
            static uint8_t region[0x34];
            auto *c = R2.add(0x48, 58);
            w(c, 8, at<void *>(last, 0x38));
            w(c, 0x10, at<void *>(copied, 0x38));
            w(c, 0x18, last);
            w(c, 0x28, copied);
            w(c, 0x38, region);
            w(c, 0x44, 1);
        }
        Rec *recs[] = {&R1, &R2};
        uint8_t *rcbs[2];
        Page4 pages[2];
        for (int i = 0; i < 2; i++) {
            pages[i] = {recs[i]->mem, sizeof recs[i]->mem, uint32_t(recs[i]->at), recs[i]->n, 0, nullptr};
            auto &x = blob(0x90);
            x.w(8, &pages[i]).w(0x38, r.p());
            x.p()[0x81] = 1;
            rcbs[i] = x.p();
        }
        // The parts of setup() that don't touch BG3's code.
        queue = [dev newMTL4CommandQueue];
        set = [dev newResidencySetWithDescriptor:[MTLResidencySetDescriptor new] error:&err];
        [queue addResidencySet:set];
        auto *ad = [MTL4ArgumentTableDescriptor new];
        ad.maxBufferBindCount = 31;
        ad.maxTextureBindCount = 128;
        ad.maxSamplerStateBindCount = 16;
        ad.initializeBindings = YES;
        standIn = [dev newBufferWithLength:8 << 20 options:0];
        addKnown((__bridge void *)standIn, false);
        addKnown((__bridge void *)ring, false);
        for (int i = 0; i < 2; i++) {
            List &l = lists[9 + i];
            l.index = 9 + i;
            l.vt = [dev newArgumentTableWithDescriptor:ad error:&err];
            l.ft = [dev newArgumentTableWithDescriptor:ad error:&err];
            l.ct = [dev newArgumentTableWithDescriptor:ad error:&err];
            l.drawFence = [dev newFence];
            l.computeFence = [dev newFence];
            l.asideFence = [dev newFence];
            l.alloc[0] = [dev newCommandAllocator];
            l.buffers[0] = [dev newCommandBuffer];
        }
        id<MTLSharedEvent> doneEvent = [dev newSharedEvent];
        id<MTLCommandQueue> q3 = [dev newCommandQueue];
        int bad = 0;
        auto expect = [&](bool ok, const char *what) {
            printf("%s: %s\n", ok ? "pass" : "FAIL", what);
            bad += !ok;
        };
        for (int f = 0; f < Frames; f++)
            skinFence[f] = [dev newFence], frameDraw[f] = [dev newFence], frameCompute[f] = [dev newFence],
            lights[f] = [dev newFence];
        for (int n = 0; n < 2; n++) {
            plan.frame++;
            for (int i = 0; i < 2; i++) {
                List &l = lists[9 + i];
                l.rcb = rcbs[i];
                l.encode();
                for (auto &x : l.fresh) addKnown(x.first, x.second);
                bad += l.why != nullptr;
            }
        }
        auto drew = [&] {
            for (auto *t : {color, motion, depth}) lists[9].touch(at<void *>(t, 0x38), DrawWrites);
            lists[10].touch(at<void *>(last, 0x38), DrawWrites);
        };
        expect(startWaits(), "the table is sound");
        lists[10].forDraws.set(9);
        lists[10].vertexCompute = lists[10].forVertex[10] = true;
        for (int n = 0; n < 6; n++) {
            plan.frame++;
            bornIn = plan.frame;
            for (int i = 0; i < 2; i++) {
                List &l = lists[9 + i];
                l.encode();
                [set commit];
                id<MTL4CommandBuffer> one = l.cb;
                [queue commit:&one count:1];
                for (auto &x : l.fresh) addKnown(x.first, x.second);
            }
            [set commit];
            [queue signalEvent:doneEvent value:n + 1];
            [doneEvent waitUntilSignaledValue:n + 1 timeoutMS:5000];
            drew();
            firstWrites({&lists[9], &lists[10]});
            expect(!order({&lists[9], &lists[10]}), "no wait is missing");
        }
        lists[10].forDraws.reset();
        expect(order({&lists[9], &lists[10]}), "compute that lacks its wait for drawing is found");
        lists[10].forDraws.set(9);
        memset(result.contents, 0, 4096);
        {
            plan.frame++;
            id<MTL4CommandBuffer> two[2];
            for (int i = 0; i < 2; i++) {
                List &l = lists[9 + i];
                l.rcb = rcbs[i];
                l.encode();
                two[i] = l.cb;
                for (auto &x : l.fresh) addKnown(x.first, x.second);
                bad += l.why != nullptr;
            }
            [set commit];
            [queue commit:two count:2];
            [queue signalEvent:doneEvent value:100];
            if (![doneEvent waitUntilSignaledValue:100 timeoutMS:5000]) {
                printf("GPU timeout\n");
                return 1;
            }
        }
        // ---- Slots, views and dependencies
        group = dispatch_group_create();
        workers = dispatch_queue_create("offline", DISPATCH_QUEUE_CONCURRENT);
        auto wait = [] { dispatch_group_wait(group, DISPATCH_TIME_FOREVER); };
        auto frame = [&] {
            wait();
            window = {};
            plan.frame++;
            plan.slot = 0;
        };
        for (int i = 0; i < FixedLists; i++) ready(lists[i], i);
        auto listOf = [&](Rec &R, bool recorded = true) {
            auto &g = blob(sizeof(Page4));
            Page4 q = {R.mem, sizeof R.mem, uint32_t(R.at), R.n, 0, nullptr};
            memcpy(g.p(), &q, sizeof q);
            auto &x = blob(0x90);
            x.w(8, g.p()).w(0x38, r.p());
            x.p()[0x81] = recorded;
            return x.p();
        };
        static Rec none;
        none.add(1, 18, 1);
        std::vector<uint8_t *> many;
        for (int i = 0; i < 2 * Lists; i++) many.push_back(listOf(none));
        const int room = Lists - FixedLists;
        frame();
        for (int i = 0; i < room; i++) addNamed(many[i], "view");
        expect(!window.why && int(window.encoded.size()) == room, "every slot is used once");
        int first = slots[many[0]];
        addNamed(listOf(none, false), "debug world");
        expect(!window.why, "an empty list needs no slot");
        addNamed(many[room], "region room");
        expect(window.why && !strcmp(window.where, "region room"), "one list too many stops the window");
        frame();
        addNamed(many[0], "view");
        expect(slots[many[0]] == first, "a list keeps its slot");
        for (int i = 1; i < room; i++) addNamed(many[room + i], "alpha");
        expect(!window.why && slots[many[0]] == first && !slots.count(many[1]) && int(slots.size()) == room,
               "unused slots go to new lists, used ones stay");
        frame();
        addKind(14, many[0], true);
        addKind(14, many[1], true);
        addKind(14, many[2], false);
        wait();
        expect(!window.why && window.encoded.size() == 3 && lists[14].rcb == many[0] && window.encoded[1]->index >= FixedLists &&
                   window.encoded[2]->index >= FixedLists && window.encoded[1] != window.encoded[2] &&
                   !strcmp(names[window.encoded[2]->index], "decal"),
               "a second list of a kind, or of a second view, has its own slot");
        add(14, many[3]);
        expect(window.why != nullptr, "a slot is not taken twice");
        frame();
        addNamed(many[0], "outline");
        addNamed(many[0], "unlit");
        expect(window.why != nullptr, "a list is not drawn twice");

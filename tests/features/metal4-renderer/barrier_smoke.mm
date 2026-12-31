// Whether the waits that the renderer encodes really order the GPU's work, at each level of the frame order. Whole made-up
// frames go through viewFinish() and closeWindow(). In each test one pass is slow on purpose and another uses its result. Every
// test also runs as a mutation, with the one wait under test taken out as it is encoded: wrong values must then show, or the
// test would prove nothing.
#define BG3MFX_METAL4_TEST 1
#include <deque>
#include <functional>
#include <objc/runtime.h>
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
    alignas(64) uint8_t mem[8192]{};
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

// ---- Mutations: every fence wait and queue barrier passes through here
enum What { Wait, Consumer, Producer };
std::function<bool(What, id fence, MTLStages after, MTLStages before)> drop;
std::atomic<int> dropped;
void watch(Class c) { // the class of a command encoder, with or without Metal's validation layer
    auto swap = [&](SEL s, auto make) {
        Method m = class_getInstanceMethod(c, s);
        IMP was = method_getImplementation(m);
        class_replaceMethod(c, s, imp_implementationWithBlock(make(was, s)), method_getTypeEncoding(m));
    };
    swap(@selector(waitForFence:beforeEncoderStages:), [](IMP was, SEL s) {
        return ^(id me, id<MTLFence> f, MTLStages b) {
          if (drop && drop(Wait, f, 0, b)) {
              dropped++;
              return;
          }
          ((void (*)(id, SEL, id, MTLStages))was)(me, s, f, b);
        };
    });
    swap(@selector(barrierAfterQueueStages:beforeStages:visibilityOptions:), [](IMP was, SEL s) {
        return ^(id me, MTLStages a, MTLStages b, MTL4VisibilityOptions v) {
          if (drop && drop(Consumer, nil, a, b)) {
              dropped++;
              return;
          }
          ((void (*)(id, SEL, MTLStages, MTLStages, MTL4VisibilityOptions))was)(me, s, a, b, v);
        };
    });
    swap(@selector(barrierAfterStages:beforeQueueStages:visibilityOptions:), [](IMP was, SEL s) {
        return ^(id me, MTLStages a, MTLStages b, MTL4VisibilityOptions v) {
          if (drop && drop(Producer, nil, a, b)) {
              dropped++;
              return;
          }
          ((void (*)(id, SEL, MTLStages, MTLStages, MTL4VisibilityOptions))was)(me, s, a, b, v);
        };
    });
}

int main() {
    @autoreleasepool {
        setvbuf(stdout, nullptr, _IOLBF, 0);
        id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
        NSError *err = nil;
        static uint8_t one = 1;
        static void *none0;
        stubs = {{0x108af4128, &one},
                 {0x108af42b8, &none0},
                 {0x106535eec, (void *)nop},
                 {0x10653613c, (void *)nop},
                 {0x106497fec, (void *)srgb},
                 {0x10645bf48, (void *)hash1},
                 {0x1065512d4, (void *)+[](void *, bool) {}},
                 {0x105f7d304, (void *)nop},
                 {0x108ac8048, &none0}};
        static std::string said;
        onFatal = [](const char *x) {
            if (said.empty()) said = x;
        };
        id<MTLLibrary> lib = [dev newLibraryWithSource:@R"(#include <metal_stdlib>
using namespace metal; struct C { uint v, loops, at, pad; };
uint spin(uint v, uint loops) { uint x = v | 1; for (uint i = 0; i < loops; i++) { x ^= x << 13; x ^= x >> 17; x ^= x << 5; } return x == 0 ? 1 : 0; } // xorshift never gets to 0, which the compiler cannot know
struct V { float4 p [[position]]; uint x [[flat]]; }; constexpr constant float2 P[3] = {{-1, -1}, {3, -1}, {-1, 3}};
vertex V v0(uint i [[vertex_id]]) { return {float4(P[i], 0, 1), 0}; }
vertex V vb(uint i [[vertex_id]], const device uint *in [[buffer(8)]]) { return {float4(P[i], 0, 1), in[0]}; }
vertex V vx(uint i [[vertex_id]], texture2d<uint> t [[texture(5)]]) { return {float4(P[i], 0, 1), t.read(uint2(0)).x}; }
fragment uint fw(V i [[stage_in]], constant C &c [[buffer(10)]]) { bool first = all(uint2(i.p.xy) == 0); return c.v + spin(c.v, first ? c.loops : 0); }
fragment uint fb(V i [[stage_in]], constant C &c [[buffer(10)]], const device uint *in [[buffer(7)]], device uint *res [[buffer(9)]]) { if (all(uint2(i.p.xy) == 0)) res[c.at] = in[0]; return 0; }
fragment uint ft(V i [[stage_in]], constant C &c [[buffer(10)]], texture2d<uint> t [[texture(3)]], device uint *res [[buffer(9)]]) { if (all(uint2(i.p.xy) == 0)) res[c.at] = t.read(uint2(0)).x; return 0; }
fragment uint fv(V i [[stage_in]], constant C &c [[buffer(10)]], device uint *res [[buffer(9)]]) { if (all(uint2(i.p.xy) == 0)) res[c.at] = i.x; return 0; }
kernel void kw(constant C &c [[buffer(10)]], device uint *o [[buffer(3)]]) { uint z = spin(c.v, c.loops); for (uint i = 0; i < 64; i++) o[i] = c.v + z; }
kernel void kb(constant C &c [[buffer(10)]], const device uint *in [[buffer(4)]], device uint *res [[buffer(3)]]) { res[c.at] = in[0]; }
kernel void kt(constant C &c [[buffer(10)]], texture2d<uint> t [[texture(0)]], device uint *res [[buffer(3)]]) { res[c.at] = t.read(uint2(0)).x; }
kernel void gw(constant C &c [[buffer(0)]], device uint *o [[buffer(1)]]) { uint z = spin(c.v, c.loops); for (uint i = 0; i < 64; i++) o[i] = c.v + z; })" options:nil error:&err];
        if (!lib) {
            NSLog(@"%@", err);
            return 1;
        }
        auto draws = [&](NSString *v, NSString *f) {
            auto *d = [MTLRenderPipelineDescriptor new];
            d.vertexFunction = [lib newFunctionWithName:v];
            d.fragmentFunction = [lib newFunctionWithName:f];
            d.colorAttachments[0].pixelFormat = MTLPixelFormatR32Uint;
            NSError *e = nil;
            id<MTLRenderPipelineState> p = [dev newRenderPipelineStateWithDescriptor:d error:&e];
            if (!p) NSLog(@"%@", e);
            return p;
        };
        static id<MTLRenderPipelineState> dw, db, dt, dv, dx;
        dx = draws(@"vx", @"fv");
        dw = draws(@"v0", @"fw");
        db = draws(@"v0", @"fb");
        dt = draws(@"v0", @"ft");
        dv = draws(@"vb", @"fv");
        static id<MTLFunction> kf[3];
        static id<MTLComputePipelineState> kp[4];
        NSString *kn[] = {@"kw", @"kb", @"kt", @"gw"};
        for (int i = 0; i < 4; i++) {
            id<MTLFunction> f = [lib newFunctionWithName:kn[i]];
            if (i < 3) kf[i] = f;
            kp[i] = [dev newComputePipelineStateWithFunction:f error:&err];
        }
        struct C4 {
            uint32_t v, loops, at, pad;
        };

        // ---- BG3's renderer, made up
        id<MTLBuffer> ring = [dev newBufferWithLength:1 << 20 options:0];
        size_t ringAt = 0;
        auto &d = blob(0x900), &m = blob(8), &frameIndex = blob(8), &r = blob(0x3000);
        m.w(0, d.p());
        r.w(0x2d40, m.p()).w(0x2d50, frameIndex.p()).w(0x2b80, -1);
        for (int i = 0; i < 4; i++) d.w(0x858 + 8 * i, (__bridge void *)ring);
        {
            auto &chunk = blob(0x50 * 8), &chunks = blob(8), &gens = blob(32), &gen = blob(8);
            chunks.w(0, chunk.p());
            gen.w(0, gens.p());
            for (int i = 0; i < 8; i++) gens.w(4 * i, 5u);
            for (int i = 0; i < 3; i++) {
                auto *s = chunk.p() + 0x50 * i;
                w(s, 0, 1u);
                w(s, 4, 1u);
                w(s, 8, 1u);
                w(s, 0x28, (__bridge void *)kf[i]);
            }
            d.w(8, chunks.p()).w(16, gen.p()).w(24, 8u);
            d.w(0x278, chunks.p()).w(0x280, gen.p()).w(0x288, 8u);
        }
        auto H = [](uint32_t i) { return uint64_t(5) << 32 | i; };
        std::vector<uint8_t *> texs;
        std::deque<id<MTLTexture>> keepT;
        std::deque<id<MTLBuffer>> keepB;
        auto &bucket = blob(4), &next = blob(4096), &keys = blob(8192);
        d.w(0x310, 1).w(0x308, bucket.p()).w(0x318, next.p()).w(0x328, keys.p());
        auto tex = [&] {
            auto *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR32Uint
                                                                          width:4
                                                                         height:4
                                                                      mipmapped:NO];
            td.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
            td.storageMode = MTLStorageModePrivate;
            id<MTLTexture> t = [dev newTextureWithDescriptor:td];
            keepT.push_back(t);
            auto &b = blob(0x80);
            b.w(0x10, 4).w(0x14, 4).w(0x24, 8u).w(0x38, (__bridge void *)t).w(0x70, uint8_t(2));
            int n = int(texs.size());
            texs.push_back(b.p());
            keys.w(8 * n, b.p());
            next.w(4 * n, -1);
            if (n) next.w(4 * (n - 1), n);
            return b.p();
        };
        auto metal = [](const uint8_t *t) { return (id<MTLTexture>)obj(at<void *>(t, 0x38)); };
        auto buffer = [&](bool readOnly) {
            id<MTLBuffer> b = [dev newBufferWithLength:4096 options:0];
            keepB.push_back(b);
            auto &x = blob(0x28);
            x.w(0, (__bridge void *)b).w(0x18, 4096u).w(0x20, (__bridge void *)b);
            if (readOnly) x.p()[0x1d] = 1;
            return x.p();
        };
        auto alias = [&](const uint8_t *b) {
            auto &x = blob(0x28);
            memcpy(x.p(), b, 0x28);
            x.p()[0x1d] = 1;
            return x.p();
        }; // the same Metal buffer, bound to be read only
        auto metalB = [](const uint8_t *b) { return (id<MTLBuffer>)obj(at<void *>(b, 0)); };
        // recording
        static int ci[] = {0};
        std::deque<Rec> recs;
        auto bindTo = [](uint8_t *b, int v, int f, int c) {
            memset(b, 0xff, 9);
            b[1] = v;
            b[5] = f;
            b[6] = c;
        };
        auto &raster = blob(8);
        auto rec = [&]() -> Rec & { return recs.emplace_back(); };
        auto constants = [&](Rec &R, C4 c) {
            memcpy((char *)ring.contents + ringAt, &c, 16);
            auto *x = R.add(0x28, 7);
            w(x, 0x10, uint64_t(ringAt));
            bindTo(x + 0x18, 10, 10, 10);
            ringAt += 256;
        };
        auto setBuf = [&](Rec &R, const uint8_t *b, int v, int f, int c) {
            auto *x = R.add(0x20, 34);
            w(x, 8, b);
            bindTo(x + 0x10, v, f, c);
        };
        auto setTex = [&](Rec &R, const uint8_t *t, int f, int c) {
            auto *x = R.add(0x28, 31);
            bindTo(x + 1, -1, f, c);
            w(x, 0x10, t);
            w(x, 0x18, int16_t(-1));
        };
        auto draw = [&](Rec &R, const uint8_t *to, id<MTLRenderPipelineState> p, C4 c,
                        std::function<void()> binds) { // one pass, one draw
            auto &a = blob(0x2c), &s = blob(0x28), &rp = blob(0x30), &e = blob(0x18), &f = blob(0x10);
            a.w(0xc, 1).w(0x10, 3);
            s.w(0, ci).w(0xc, 1).w(0x10, -1);
            rp.w(0, a.p()).w(0xc, 1).w(0x10, s.p()).w(0x1c, 1);
            e.w(0, to).w(8, int16_t(-1)).w(0x10, -1);
            f.w(0, e.p()).w(0xc, 1);
            a.w(0xc, 0);
            auto *x = R.add(0x2f, 15);
            w(x, 8, rp.p());
            w(x, 0x10, f.p());
            w(x, 0x18, 0);
            R.add(8, 17, 8);
            constants(R, c);
            if (binds) binds();
            x = R.add(0x88, 43);
            w(x, 8, H(0));
            w(x, 0x10, Invalid);
            w(x, 0x20, raster.p());
            w(x, 0x28, uint64_t(1));
            x[0x7c] = 1;
            w(x, 0x80, (__bridge void *)p);
            x = R.add(0xc, 46);
            w(x, 8, 3u);
            R.add(1, 18, 1);
        };
        auto dispatch = [&](Rec &R, int kernel, C4 c, std::function<void()> binds, uint8_t type = 0) {
            auto *x = R.add(2, 16, 2);
            x[1] = type;
            x = R.add(0x10, 24);
            w(x, 8, H(kernel));
            constants(R, c);
            binds();
            static void *ps[3];
            ps[kernel] = (__bridge void *)kp[kernel];
            x = R.add(0x20, 49);
            w(x, 8, &ps[kernel]);
            w(x, 0x10, 1u);
            w(x, 0x14, 1u);
            w(x, 0x18, 1u);
        };

        // ---- What setup() does without BG3's code, with BG3's queue on ours, as in the game
        id<MTLCommandQueue> q3 = [dev newCommandQueue];
        static void *batches[17];
        queue = [dev newMTL4CommandQueue];
        set = [dev newResidencySetWithDescriptor:[MTLResidencySetDescriptor new] error:&err];
        [queue addResidencySet:set];
        event = [dev newSharedEvent];
        committed = [dev newSharedEvent];
        standIn = [dev newBufferWithLength:8 << 20 options:0];
        for (int f = 0; f < Frames; f++)
            skinFence[f] = [dev newFence], frameDraw[f] = [dev newFence], frameCompute[f] = [dev newFence],
            lights[f] = [dev newFence], firstAlloc[f] = [dev newCommandAllocator], firstBuffer[f] = [dev newCommandBuffer];
        if (!startWaits() || !kindsHaveRows()) return 1;
        for (int i = 0; i < FixedLists; i++) ready(lists[i], i);
        addKnown((__bridge void *)standIn, false);
        addKnown((__bridge void *)ring, false);
        for (size_t i = 0; i < Slots; i++) known[i].pinned = known[i].key.load() != nullptr;
        [set commit];
        group = dispatch_group_create();
        workers = dispatch_queue_create("offline", DISPATCH_QUEUE_CONCURRENT);
        frameQueue = (__bridge void *)q3;
        isSetUp = true;
        failed = false;
        mainRenderer = r.p();
        renderThread = pthread_self();
        graniteStart({queue, [](const std::string &x) { fatal(x); }, waitForCommits});
        queueStart({queue, [](const std::string &x) { fatal(x); }, waitForCommits, &graniteLock(),
                    queueCommitting, queuePresent});
        static void *slotB, *slotG;
        id<MTLCommandQueue> qG = [dev newCommandQueue];
        slotB = (__bridge void *)q3;
        slotG = (__bridge void *)qG;
        void **where[] = {&slotB};
        queueTake(where, 1);
        graniteTake(&slotG);
        id<MTLCommandQueue> bq3 = obj(slotB), granite4 = obj(slotG);
        {
            id<MTL4CommandAllocator> a = [dev newCommandAllocator];
            id<MTL4CommandBuffer> b = [dev newCommandBuffer];
            [b beginCommandBufferWithAllocator:a];
            auto *rd = [MTL4RenderPassDescriptor new];
            rd.colorAttachments[0].texture = metal(tex());
            id<MTL4RenderCommandEncoder> e = [b renderCommandEncoderWithDescriptor:rd];
            Class x = object_getClass(e);
            [e endEncoding];
            id<MTL4ComputeCommandEncoder> k = [b computeCommandEncoder];
            Class y = object_getClass(k);
            [k endEncoding];
            [b endCommandBuffer];
            watch(x);
            if (y != x) watch(y);
        }

        // ---- Frames
        auto &viewVT = blob(0x80);
        viewVT.w(0x70, (void *)+[](const void *) { return 1; }).w(0x28, (void *)viewFinish);
        static Rec none;
        none.add(1, 18, 1);
        auto put90 = [&](uint8_t *to, Rec *R) {
            auto &g = blob(sizeof(Page4));
            Rec &x = R ? *R : none;
            Page4 q = {x.mem, sizeof x.mem, uint32_t(x.at), x.n, 0, nullptr};
            memcpy(g.p(), &q, sizeof q);
            memset(to, 0, 0x90);
            w(to, 8, g.p());
            w(to, 0x38, r.p());
            to[0x81] = R != nullptr;
        };
        constexpr uintptr_t Deferred = 0x10885dbf8, Skinning = 0x108876ff8, Clusters = 0x10885cca8, Mesh = 0x1087aab98,
                            DecalS = 0x10885d9d0, Lighting = 0x108869178, Alpha = 0x10885b118, Post = 0x10886b590,
                            Resolve = 0x108877810, CombineUI = 0x10885ce98, ShadowsS = 0x10885c798;
        struct Stage {
            uintptr_t vt;
            Rec *a, *b;
        }; // Deferred: prepass, G-buffer. Shadows: shadow 0, shadow after
        id<MTLCommandBuffer> bg3;
        auto begin = [&] {
            bg3 = [bq3 commandBufferWithUnretainedReferences];
            r.w(0x28, (__bridge void *)bg3);
        };
        auto run = [&](std::vector<Stage> stages, int type = 0) {
            auto &v = blob(0x2200), &f = blob(0x4400), &list = blob(8 * stages.size()), &views = blob(8);
            size_t n = 0;
            for (auto &x : stages) {
                auto &s = blob(0x4400);
                s.w(0, x.vt + 0x10).w(8, v.p());
                s.p()[0x18] = 1;
                if (x.vt == Deferred)
                    put90(s.p() + 0x2160, x.a), put90(s.p() + 0x4280, x.b);
                else if (x.vt == ShadowsS) {
                    put90(s.p() + 0x30, nullptr);
                    put90(s.p() + 0x2670, x.b);
                    s.w(0x2668, 1);
                    for (int i = 0; i < 9; i++) {
                        auto &j = blob(0x2200);
                        put90(j.p() + 0x30, i ? nullptr : x.a);
                        j.w(0x2140, s.p()).w(0x2188, i);
                        s.w(i < 8 ? 0x2140 + 8 * i : 0x21a0, j.p());
                    }
                } else
                    put90(s.p() + 0x30, x.a);
                list.w(8 * n++, s.p());
            }
            v.w(0, viewVT.p()).w(8, f.p()).w(0x20, list.p()).w(0x2c, int(n)).w(0x38, batches);
            v.p()[0x2158] = 1;
            put90(v.p() + 0x50, nullptr);
            views.w(0, v.p());
            f.w(0x38, type).w(0x42f0, views.p()).w(0x42fc, 1);
            f.p()[0x4300] = 1;
            if (!bg3) begin();
            viewFinish(v.p());
            [bg3 commit];
            bg3 = nil;
            return window.ours;
        };
        auto finish = [&] { return bool([event waitUntilSignaledValue:value timeoutMS:20000]); };
        // how many rounds the slow passes take for about 8 ms
        uint32_t loops = 200000;
        {
            id<MTLBuffer> x = [dev newBufferWithLength:256 options:0];
            for (int n = 0; n < 3; n++) {
                C4 c{1, loops, 0, 0};
                id<MTLCommandBuffer> b = [qG commandBuffer];
                id<MTLComputeCommandEncoder> k = [b computeCommandEncoder];
                [k setComputePipelineState:kp[3]];
                [k setBytes:&c length:16 atIndex:0];
                [k setBuffer:x offset:0 atIndex:1];
                [k dispatchThreadgroups:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(1, 1, 1)];
                [k endEncoding];
                [b commit];
                [b waitUntilCompleted];
                double ms = (b.GPUEndTime - b.GPUStartTime) * 1e3;
                if (ms > 0) loops = uint32_t(std::clamp(loops * 8 / ms, 1e4, 2e7));
            }
            printf("slow passes: %u rounds\n", loops);
        }

        int bad = 0;
        uint32_t serialNo = 1000;
        planNext();
        // one test: five frames without a CPU wait between them, all values checked; then the same with the wait taken out
        struct Frame5 {
            int n;
            uint32_t v;
            uint8_t *res;
        };
        using Body = std::function<uint32_t(Frame5)>; // the value that result n has to hold; 0: not checked
        uint8_t *T = nullptr, *T2 = nullptr, *X = nullptr,
                *Y = nullptr; // new ones for every run: what one test leaves in Frame.mm's books must not decide the next
        constexpr int Rounds = 5;
        auto go = [&](int level, const Body &body, std::vector<int> levels = {}) {
            uint8_t *res = buffer(false);
            uint32_t want[Rounds]{}, *got = (uint32_t *)metalB(res).contents;
            said.clear();
            ringAt = 0;
            T = tex();
            T2 = tex();
            X = buffer(false);
            Y = buffer(false);
            bool ours = true;
            serialNo += 100;
            for (int n = 0; n < Rounds; n++) {
                const int order = levels.empty() ? level : levels[n % levels.size()];
                plan.strict = !order;
                plan.together = order >= 2;
                plan.early = order >= 3;
                want[n] = body({n, serialNo + n, res});
                ours &= window.ours;
            }
            bool done = finish();
            int wrong = 0;
            for (int n = 1; n < Rounds; n++) wrong += want[n] && got[n] != want[n];
            if (!ours || !done || !said.empty()) {
                printf("    ours %d, done %d, %s\n", ours, done, said.c_str());
                return -1;
            }
            return wrong;
        };
        using Mutation = decltype(drop);
        auto test = [&](const char *what, const Body &body, const Mutation &without, bool known = false) {
            for (int level = 1; level <= 3; level++) {
                drop = nullptr;
                int right = go(level, body);
                int seen = 0;
                dropped = 0;
                if (without) {
                    drop = without;
                    seen = go(level, body);
                    drop = nullptr;
                }
                const bool ok = !right && (!without || (seen > 0 && dropped));
                bad += !ok;
                printf("%s: order %d: %s: %d wrong of %d%s", ok ? "pass" : "FAIL", level, what, right, Rounds - 1,
                       without ? "" : "\n");
                if (without) printf("; without the wait %d wrong (%d taken out)\n", seen, dropped.load());
                if (right < 0) {
                    failed = false;
                    frameOpen = false;
                }
            }
        };
        auto slowDraw = [&](const uint8_t *t, uint32_t v) {
            auto &R = rec();
            draw(R, t, dw, {v, loops, 0, 0}, nullptr);
            return &R;
        };
        auto slowCompute = [&](const uint8_t *b, uint32_t v, uint8_t type = 0) {
            auto &R = rec();
            dispatch(R, 0, {v, loops, 0, 0}, [&] { setBuf(R, b, -1, -1, 3); }, type);
            return &R;
        };
        auto readTexC = [&](const uint8_t *t, Frame5 f) {
            auto &R = rec();
            dispatch(R, 2, {0, 0, uint32_t(f.n), 0}, [&] {
                setTex(R, t, -1, 0);
                setBuf(R, f.res, -1, -1, 3);
            });
            return &R;
        };
        auto readBufC = [&](const uint8_t *b, Frame5 f) {
            auto &R = rec();
            dispatch(R, 1, {0, 0, uint32_t(f.n), 0}, [&] {
                setBuf(R, b, -1, -1, 4);
                setBuf(R, f.res, -1, -1, 3);
            });
            return &R;
        };
        static uint8_t *dummy[4];
        for (auto &x : dummy) x = tex();
        auto readD = [&](id<MTLRenderPipelineState> p, const uint8_t *x, Frame5 f, int to = 0) {
            auto &R = rec();
            draw(R, dummy[to], p, {0, 0, uint32_t(f.n), 0}, [&] {
                if (p == dt)
                    setTex(R, x, 3, -1);
                else if (p == dv)
                    setBuf(R, alias(x), 8, -1, -1);
                else
                    setBuf(R, alias(x), -1, 7, -1);
                setBuf(R, f.res, -1, 9, -1);
            });
            return &R;
        };
        auto quick = [&](int to) {
            auto &R = rec();
            draw(R, dummy[to], dw, {1, 0, 0, 0}, nullptr);
            return &R;
        };
        auto fence = [](std::function<id()> of) -> Mutation {
            return [of](What w, id f, MTLStages, MTLStages) { return w == Wait && f == of(); };
        };
    auto quickCompute = [&](const uint8_t *b) { auto &R = rec(); dispatch(R, 0, {1, 0, 0, 0}, [&] { setBuf(R, b, -1, -1, 3); }); return &R; };
    auto among = [](id<MTLFence> const __strong *of) -> Mutation { return [of](What w, id f, MTLStages, MTLStages) { return w == Wait && std::find(of, of + Frames, f) != of + Frames; }; };
    // ---- In one frame
    test("drawing, then compute that reads it (G-buffer, surface mesh)", [&](Frame5 f) { run({{Deferred, nullptr, slowDraw(T, f.v)}, {Mesh, readTexC(T, f)}}); return f.v; }, fence([] { return lists[10].drawFence; }));
    test("compute, then drawing that reads it (surface mesh, alpha)", [&](Frame5 f) { run({{Deferred, nullptr, quick(1)}, {Mesh, slowCompute(X, f.v)}, {Alpha, readD(db, X, f)}}); return f.v; }, fence([] { return lists[13].computeFence; }));
    test("compute, then vertex work that reads it (surface mesh, decal)", [&](Frame5 f) { run({{Deferred, nullptr, quick(1)}, {Mesh, slowCompute(X, f.v)}, {DecalS, readD(dv, X, f)}}); return f.v; }, fence([] { return lists[13].computeFence; }));
    test("skinning, then vertex work (prepass)", [&](Frame5 f) { run({{Skinning, slowCompute(X, f.v, 1)}, {Deferred, readD(dv, X, f), nullptr}}); return f.v; }, among(skinFence));
    test("one list: drawing, then compute (post-process)", [&](Frame5 f) { auto *R = slowDraw(T, f.v); dispatch(*R, 2, {0, 0, uint32_t(f.n), 0}, [&] { setTex(*R, T, -1, 0); setBuf(*R, f.res, -1, -1, 3); }); run({{Deferred, nullptr, quick(1)}, {Post, R}}); return f.v; }, [](What w, id f, MTLStages, MTLStages) { if (w != Wait) return false; for (auto &each : lists) if (auto *l = &each; f == l->drawFence && !strcmp(names[l->index], "post-process")) return true; return false; });
    test("a slow and a quick pass update one fence", [&](Frame5 f) { auto *R = slowDraw(T, f.v); draw(*R, dummy[1], dw, {1, 0, 0, 0}, nullptr); run({{Deferred, nullptr, R}, {Mesh, readTexC(T, f)}}); return f.v; }, fence([] { return lists[10].drawFence; }));
    // ---- The shadows, handed over ahead of the surface mesh in order 3
    int ahead = 0, behind = 0; test("shadows, then lighting compute", [&](Frame5 f) { run({{Deferred, nullptr, quick(1)}, {Mesh, quickCompute(X)}, {ShadowsS, slowDraw(T, f.v), nullptr}, {Lighting, readTexC(T, f)}}); auto place = [](int i) { for (size_t n = 0; n < window.encoded.size(); n++) if (window.encoded[n]->index == i) return int(n); return -1; }; if (f.n) (place(0) < place(13) ? ahead : behind)++; return f.v; }, fence([] { return lists[0].drawFence; }));
    printf("    the shadows were handed over ahead of the surface mesh %d times, behind it %d times\n", ahead, behind); if (ahead != 8 || behind != 16) bad++, printf("FAIL: they should move in order 3 only\n");
    // ---- From one frame to the next
    test("the frame before's compute, then drawing", [&](Frame5 f) { run({{Resolve, slowCompute(X, f.v)}}, 2); run({{Deferred, readD(db, X, f), nullptr}}); return f.v; }, among(frameCompute));
    test("the frame before's drawing, then compute", [&](Frame5 f) { run({{Clusters, readTexC(T, f)}, {Alpha, slowDraw(T, f.v)}}); return f.n ? f.v - 1 : 0; }, among(frameDraw));
    test("compute two frames ago, with a frame between that only draws", [&](Frame5 f) { run({{Deferred, nullptr, nullptr}, {Resolve, slowCompute(X, f.v)}}, 2); run({{Alpha, quick(1)}}, 2); run({{Deferred, readD(db, X, f), nullptr}}); return f.v; }, nullptr);
    test("drawing two frames ago, with a frame between that only computes", [&](Frame5 f) { run({{Alpha, slowDraw(T, f.v)}}, 2); run({{Mesh, readBufC(Y, {60, 0, X})}}, 2); run({{Clusters, readTexC(T, f)}}); return f.v; }, nullptr);
    test("compute two frames ago, with an empty frame between", [&](Frame5 f) { run({{Resolve, slowCompute(X, f.v)}}, 2); run({{Alpha, nullptr}}, 2); run({{Deferred, readD(db, X, f), nullptr}}); return f.v; }, among(frameCompute));
    test("drawing two frames ago, with an empty frame between", [&](Frame5 f) { run({{Alpha, slowDraw(T, f.v)}}, 2); run({{Alpha, nullptr}}, 2); run({{Clusters, readTexC(T, f)}}); return f.v; }, among(frameDraw));
    test("the frame before's skinning, in a frame without skinning", [&](Frame5 f) { run({{Skinning, slowCompute(X, f.v, 1)}, {Deferred, nullptr, nullptr}}); run({{Deferred, readD(dv, X, f), nullptr}}); return f.v; }, among(skinFence));
    // ---- Copies that BG3 submits ahead of the frame (commands 55 and 57). In front of each a slow pass that the copy waits for and the readers do not
    { constexpr uintptr_t Effects = 0x1088609d8; constexpr MTLStages Every4 = MTLStageVertex | MTLStageFragment | MTLStageDispatch | MTLStageBlit; std::deque<id<MTLBuffer>> kept; uint8_t *P = nullptr, *Q = nullptr; auto object = [&](id<MTLBuffer> b) { kept.push_back(b); auto &x = blob(0x28); x.w(0, (__bridge void *)b).w(0x18, uint32_t(b.length)).w(0x20, (__bridge void *)b); return x.p(); };
      auto fresh = [&](uint32_t v, bool shared = true) { id<MTLBuffer> b = [dev newBufferWithLength:4096 options:shared ? MTLResourceStorageModeShared : MTLResourceStorageModePrivate]; if (shared) for (int i = 0; i < 1024; i++) ((uint32_t *)b.contents)[i] = v; return object(b); };
      auto copyB = [](Rec &R, const uint8_t *a, const uint8_t *b) { auto *c = R.add(0x28, 55); w(c, 8, a ? at<void *>(a, 0) : nullptr); w(c, 0x10, b ? at<void *>(b, 0) : nullptr); }; auto copyT = [](Rec &R, const uint8_t *a, const uint8_t *b) { auto *c = R.add(0x30, 57); w(c, 8, at<void *>(a, 0x38)); w(c, 0x18, at<void *>(b, 0x38)); w(c, 0x28, 1); w(c, 0x2c, 1); };
      auto slowFirst = [&](Frame5 f) { if (!f.n) P = fresh(0, false), Q = fresh(0); run({{Resolve, slowCompute(Y, 1)}}, 2); }; auto blit = [](What w, id, MTLStages a, MTLStages) { return w == Producer && a & MTLStageBlit; };
      auto bufferCopy = [&](Frame5 f, Stage reader) { slowFirst(f); auto &R = rec(); copyB(R, fresh(f.v), P); run({{Effects, &R}, reader}); return f.v; };
      test("a copy ahead of the frame, then vertex work that reads the buffer", [&](Frame5 f) { if (!f.n) P = fresh(0, false); return bufferCopy(f, {Deferred, readD(dv, P, f), nullptr}); }, blit);
      test("a copy ahead of the frame, then drawing that reads the buffer", [&](Frame5 f) { if (!f.n) P = fresh(0, false); return bufferCopy(f, {Deferred, readD(db, P, f), nullptr}); }, nullptr);
      test("a copy ahead of the frame, then compute that reads the buffer", [&](Frame5 f) { if (!f.n) P = fresh(0, false); return bufferCopy(f, {Mesh, readBufC(P, f)}); }, nullptr);
      test("a copy out of private memory, then compute that reads it", [&](Frame5 f) { run({{Resolve, slowCompute(X, f.v)}}, 2); if (!f.n) P = fresh(0, false), Q = fresh(0); { auto &R = rec(); copyB(R, X, P); run({{Effects, &R}}, 2); } auto &R = rec(); copyB(R, P, Q); run({{Effects, &R}, {Mesh, readBufC(Q, f)}}); return f.v; }, nullptr);
      auto vertexTexture = [&](const uint8_t *t, Frame5 f) { auto &R = rec(); draw(R, dummy[0], dx, {0, 0, uint32_t(f.n), 0}, [&] { auto *x = R.add(0x28, 31); bindTo(x + 1, 5, -1, -1); w(x, 0x10, t); w(x, 0x18, int16_t(-1)); setBuf(R, f.res, -1, 9, -1); }); return &R; };
      auto textureCopy = [&](Frame5 f, int how) { slowFirst(f); auto &from = rec(); draw(from, T2, dw, {f.v, 0, 0, 0}, nullptr); run({{Alpha, &from}}, 2); auto &R = rec(); copyT(R, T2, T); run({{Effects, &R}, how ? how == 1 ? Stage{Deferred, readD(dt, T, f), nullptr} : Stage{Mesh, readTexC(T, f)} : Stage{Deferred, vertexTexture(T, f), nullptr}}); return f.v; };
      test("a texture copy ahead of the frame, then vertex work that reads it", [&](Frame5 f) { return textureCopy(f, 0); }, blit); test("a texture copy ahead of the frame, then drawing that samples it", [&](Frame5 f) { return textureCopy(f, 1); }, nullptr); test("a texture copy ahead of the frame, then compute that reads it", [&](Frame5 f) { return textureCopy(f, 2); }, nullptr);
      // the encoder for them holds up the whole queue: only a frame with a real copy may open it
      std::atomic<int> opened{0}; auto count = [&](const char *what, int each, const Body &body) { opened = 0; drop = [&](What w, id, MTLStages a, MTLStages b) { if (w == Consumer && a == Every4 && b == MTLStageBlit) opened++; return false; }; const int wrong = go(1, body); drop = nullptr; const bool ok = !wrong && opened == each * Rounds; bad += !ok; printf("%s: %s: %d encoders in %d frames, %d wrong\n", ok ? "pass" : "FAIL", what, opened.load(), Rounds, wrong); };
      auto skip = [&](Rec &R) { copyB(R, fresh(7), Q); copyB(R, nullptr, P); copyB(R, fresh(7), nullptr); };
      count("copies that BG3 leaves out (between shared buffers, or without one) open no encoder", 0, [&](Frame5 f) { if (!f.n) P = fresh(0, false), Q = fresh(f.v + 1000); auto &R = rec(); skip(R); run({{Effects, &R}, {Mesh, readBufC(Q, f)}}); return serialNo + 1000; });
      count("a frame without early copies opens none", 0, [&](Frame5) { run({{Deferred, nullptr, quick(1)}}); return 0u; });
      count("a real one among them opens one, and lands", 1, [&](Frame5 f) { if (!f.n) P = fresh(0, false), Q = fresh(0); auto &R = rec(); skip(R); copyB(R, fresh(f.v), P); skip(R); run({{Effects, &R}, {Mesh, readBufC(P, f)}}); return f.v; });
      count("a texture copy opens one", 1, [&](Frame5 f) { auto &from = rec(); draw(from, T2, dw, {f.v, 0, 0, 0}, nullptr); run({{Alpha, &from}}, 2); auto &R = rec(); skip(R); copyT(R, T2, T); run({{Effects, &R}, {Mesh, readTexC(T, f)}}); return f.v; });
      // ---- A texture that waits for its clear, first sampled by vertex work. The clear waits for the slow drawing in front, the vertex work does not
      test("a clear ahead of the frame, then vertex work that samples the texture", [&](Frame5 f) { run({{Alpha, slowDraw(T2, 1)}}, 2); w(T, 0x58, uint8_t(1)); w(T, 0x60, float(f.v)); run({{Deferred, vertexTexture(T, f), nullptr}}); return f.v; }, [](What w, id, MTLStages a, MTLStages b) { return w == Producer && a == MTLStageFragment && b & MTLStageVertex; });
      test("a clear ahead of the frame, then drawing and compute that sample it", [&](Frame5 f) { run({{Alpha, slowDraw(T2, 1)}}, 2); w(T, 0x58, uint8_t(1)); w(T, 0x60, float(f.v)); run({{Deferred, f.n & 1 ? readD(dt, T, f) : nullptr, nullptr}, {Mesh, f.n & 1 ? nullptr : readTexC(T, f)}}); return f.v; }, nullptr); }
    // ---- Granite's work and BG3's own, ahead of a frame
    auto producer = [](What w, id, MTLStages, MTLStages) { return w == Producer; }; id<MTLBuffer> S = [dev newBufferWithLength:4096 options:MTLResourceStorageModePrivate]; const MTLSize one1 = MTLSizeMake(1, 1, 1);
    auto upload = [&](id<MTLCommandQueue> q, uint32_t v) { id<MTLCommandBuffer> b = [q commandBuffer]; id<MTLComputeCommandEncoder> k = [b computeCommandEncoderWithDispatchType:MTLDispatchTypeSerial]; C4 c{v, loops, 0, 0}; [k setComputePipelineState:kp[3]]; [k setBytes:&c length:16 atIndex:0]; [k setBuffer:S offset:0 atIndex:1]; [k dispatchThreadgroups:one1 threadsPerThreadgroup:one1]; [k endEncoding]; // slow, then the copy that counts
        id<MTLBlitCommandEncoder> e = [b blitCommandEncoder]; [e copyFromBuffer:S sourceOffset:0 sourceBytesPerRow:16 sourceBytesPerImage:64 sourceSize:MTLSizeMake(4, 4, 1) toTexture:metal(T2) destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(0, 0, 0)]; if (q == bq3) [e copyFromBuffer:S sourceOffset:0 toBuffer:metalB(Y) destinationOffset:0 size:64]; [e endEncoding]; [b commit]; };
    test("Granite's copy, then drawing that samples it", [&](Frame5 f) { upload(granite4, f.v); run({{Deferred, readD(dt, T2, f), nullptr}}); return f.v; }, producer);
    test("BG3's upload, then drawing that samples it", [&](Frame5 f) { upload(bq3, f.v); run({{Deferred, readD(dt, T2, f), nullptr}}); return f.v; }, producer);
    test("BG3's upload, then vertex work that reads it", [&](Frame5 f) { upload(bq3, f.v); run({{Deferred, readD(dv, Y, f), nullptr}}); return f.v; }, producer);
    test("BG3's compute, then compute that reads it", [&](Frame5 f) { { id<MTLCommandBuffer> b = [bq3 commandBuffer]; id<MTLComputeCommandEncoder> k = [b computeCommandEncoderWithDispatchType:MTLDispatchTypeSerial]; C4 c{f.v, loops, 0, 0}; [k setComputePipelineState:kp[3]]; [k setBytes:&c length:16 atIndex:0]; [k setBuffer:metalB(Y) offset:0 atIndex:1]; [k dispatchThreadgroups:one1 threadsPerThreadgroup:one1]; [k endEncoding]; [b commit]; } run({{Mesh, readBufC(Y, f)}}); return f.v; }, [](What w, id, MTLStages a, MTLStages b) { constexpr MTLStages Both = MTLStageDispatch | MTLStageBlit; return w == Producer || (w == Consumer && a == Both && b == Both); }); // two barriers cover it: the upload's and the pass's own
    test("a frame's drawing, then a copy of BG3's from it", [&](Frame5 f) { run({{Deferred, nullptr, slowDraw(T, f.v)}}); id<MTLCommandBuffer> b = [bq3 commandBuffer]; id<MTLBlitCommandEncoder> e = [b blitCommandEncoder]; [e copyFromTexture:metal(T) sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(1, 1, 1) toBuffer:metalB(f.res) destinationOffset:4 * f.n destinationBytesPerRow:16 destinationBytesPerImage:16]; [e endEncoding]; [b commit]; if (f.n == Rounds - 1) [b waitUntilCompleted]; return f.v; }, [](What w, id, MTLStages a, MTLStages b) { return w == Consumer && a == bq::Every && !(b & MTLStageVertex); });
    // ---- The last pass, in a commit of its own
    { static uint8_t frame2[0x4400]; static void *vt[16]; vt[8] = (void *)nop; w(frame2, 0, (void *)vt); CAMetalLayer *layer = [CAMetalLayer layer]; layer.device = dev; layer.drawableSize = CGSizeMake(8, 8);
      test("compute, then the last pass in the second commit", [&](Frame5 f) { @autoreleasepool { w(frame2, 0x43d8, (__bridge void *)[layer nextDrawable]); auto &R = rec(); auto *c = R.add(0x10, 66); w(c, 8, (void *)frame2); draw(R, dummy[2], db, {0, 0, uint32_t(f.n), 0}, [&] { setBuf(R, alias(X), -1, 7, -1); setBuf(R, f.res, -1, 9, -1); }); run({{Deferred, nullptr, quick(1)}, {Post, slowCompute(X, f.v)}, {CombineUI, &R}}); } return f.v; }, [](What w, id, MTLStages a, MTLStages b) { return w == Consumer && a == (MTLStageFragment | MTLStageDispatch | MTLStageBlit) && b == (MTLStageVertex | MTLStageFragment); }); }
    // ---- A change of the order while frames are on the GPU
    for (auto levels : {std::vector<int>{0, 3}, std::vector<int>{3, 0}, std::vector<int>{1, 0, 2, 3}}) { int a = go(0, [&](Frame5 f) { run({{Deferred, readD(db, X, f), nullptr}, {Resolve, slowCompute(X, f.v)}}); return f.n ? f.v - 1 : 0; }, levels), b = go(0, [&](Frame5 f) { run({{Deferred, nullptr, slowDraw(T, f.v)}, {Mesh, readTexC(T, f)}}); return f.v; }, levels), c = go(0, [&](Frame5 f) { run({{Clusters, readTexC(T, f)}, {Alpha, slowDraw(T, f.v)}}); return f.n ? f.v - 1 : 0; }, levels); bad += a || b || c; printf("%s: the order changes from frame to frame (%d, %d, ...): %d %d %d wrong\n", a || b || c ? "FAIL" : "pass", levels[0], levels[1], a, b, c); }
        printf("%d failed\n", bad);
        return bad;
    }
}

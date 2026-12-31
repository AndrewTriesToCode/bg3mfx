// The renderer's encoder, frame order and hand-over (Frame.mm) on made-up lists, views and frames.
#include <thread>
#include "FrameFixture.inc"
        { // BG3 enters character creation without the cluster buffer (compute buffer 6) that its cluster step reads, and the GPU
          // hangs on its own renderer. Here an empty slot 6 is a buffer of zeros.
            id<MTLLibrary> clusters = [dev
                newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal; kernel void ClusterAssignment(device uint *out "
                                     @"[[buffer(0)]], device const uint *info [[buffer(6)]]) { out[0] = info[0] + info[1000000] + 7; }"
                             options:nil
                               error:&err];
            static void *step;
            step = (__bridge_retained void *)[dev newComputePipelineStateWithFunction:[clusters newFunctionWithName:@"ClusterAssignment"]
                                                                               error:&err];
            id<MTLBuffer> out = [dev newBufferWithLength:64 options:MTLResourceStorageModeShared];
            auto &bound = blob(0x28);
            bound.w(0, (__bridge void *)out).w(0x18, 64u);
            static Rec G;
            G.add(2, 16, 2);
            auto *c = G.add(0x20, 34);
            w(c, 8, bound.p());
            bind(c + 0x10, -1, -1, 0);
            c = G.add(0x10, 24);
            w(c, 8, H(2));
            c = G.add(0x20, 49);
            w(c, 8, &step);
            w(c, 0x10, 1u);
            w(c, 0x14, 1u);
            w(c, 0x18, 1u);
            List &l = lists[10];
            l.rcb = listOf(G);
            for (int i = 0; i < 2; i++) { // the first time makes the buffer known
                plan.frame++;
                l.encode();
                for (auto &x : l.fresh) addKnown(x.first, x.second);
            }
            [set commit];
            id<MTL4CommandBuffer> one = l.cb;
            [queue commit:&one count:1];
            [queue signalEvent:doneEvent value:200];
            const bool done = [doneEvent waitUntilSignaledValue:200 timeoutMS:5000];
            expect(done && !l.why && *(uint32_t *)out.contents == 7, "a cluster step without its buffer reads zeros");
            l.rcb = rcbs[1];
        }
        // an index buffer that a compute list writes
        id<MTLBuffer> tiles = [dev newBufferWithLength:64 options:MTLResourceStorageModePrivate];
        tiles.label = @"tiles";
        static Rec C, D, E, F;
        auto &obj34 = blob(0x28);
        obj34.w(0, (__bridge void *)tiles).w(0x18, 64u);
        {
            setTex(C, color, -1, 0);
            C.add(2, 16, 2);
            auto *c = C.add(0x20, 34);
            w(c, 8, obj34.p());
            bind(c + 0x10, -1, -1, 3);
            auto *s = C.add(0x10, 24);
            w(s, 8, H(2));
            static void *pkp = (__bridge void *)pk;
            auto *g = C.add(0x20, 49);
            w(g, 8, &pkp);
            w(g, 0x10, 8u);
            w(g, 0x14, 4u);
            w(g, 0x18, 1u);
        }
        auto &index2 = blob(0x28);
        index2.w(4, uint8_t(2)).w(0x20, (__bridge void *)tiles);
        {
            auto *c = D.add(0x18, 28);
            w(c, 8, index2.p());
        }
        auto *writer = listOf(C), *reader = listOf(D);
        frame();
        addNamed(many[5], "nobody");
        expect(window.why && strstr(window.why, "no row") && window.encoded.empty(), "a list without a row is a failure");
        expect(kindsHaveRows(), "every stage has a row");
        {
            std::vector<int> r;
            for (auto &x : waitRows)
                for (auto *const *p :
                     {x.same.draws, x.same.computes, x.same.vertex, x.other.draws, x.other.computes, x.other.vertex})
                    for (; *p; p++) r.push_back(rowNamed(*p));
            expect(!r.empty() && std::count(r.begin(), r.end(), -1) == 0, "every wait names a list");
        }
        // lists[14] (decal) reads as an index buffer what lists[13] (surface mesh) computes: that is in the table
        frame();
        add(13, writer);
        add(14, reader);
        wait();
        for (auto *l : window.encoded) l->usedDraw = false;
        expect(lists[14].forVertex[13] && !lists[13].forVertex[14],
               "the decals' vertex work waits for the surface mesh, not the other way round");
        firstWrites(window.encoded);
        expect(!order(window.encoded), "nothing is missing there");
        frame();
        add(13, writer);
        add(14, reader);
        wait();
        lists[14].forVertex.reset();
        expect(order(window.encoded), "without that wait the frame fails");
        frame();
        addNamed(many[6], "surface mesh");
        add(13, writer);
        add(14, reader);
        wait();
        expect(lists[14].forVertex[13] && lists[14].forVertex[window.encoded[0]->index],
               "two lists of a name are both waited for");
        frame();
        add(14, reader);
        wait();
        expect(lists[14].forVertex.none(), "one that is not in the frame is not");
        { // the same lists wait for more when they belong to two views, and everything waits for a list whose work is not known
            auto two = [&](const char *a, const char *b, bool apart) -> List & {
                frame();
                window.view = 1;
                addNamed(many[7], a);
                window.view = apart ? 2 : 1;
                addNamed(many[8], b);
                wait();
                window.view = 0;
                return *window.encoded.back();
            };
            auto first = [&] { return window.encoded[0]->index; };
            {
                bool same = two("SSR", "SSAO", false).forComputes[first()], other = two("SSR", "SSAO", true).forComputes[first()];
                expect(!same && other, "targets that take turns in one view can share memory between two");
            }
            {
                bool same = two("shadow mask", "lighting", false).forClusters[first()],
                     other = two("shadow mask", "lighting", true).forClusters[first()],
                     g = two("G-buffer", "lighting", false).forClusters[first()],
                     all = two("shadow mask", "lighting", false).forDraws[first()];
                expect(!same && other && g && all,
                       "the cluster steps wait for the shadow mask of another view only, the lighting always");
            }
            {
                List &l = two("view", "sky", false);
                expect(l.forDraws[first()] && l.forComputes[first()] && l.forVertex[first()],
                       "every list waits for one whose work is not known");
            }
        }
        // strict order: no table, every pass waits for everything
        {
            plan.strict = true;
            frame();
            add(13, writer);
            add(14, reader);
            addNamed(many[0], "shadow setup");
            wait();
            bool all = true;
            for (auto *l : window.encoded) all &= l->full;
            firstWrites(window.encoded);
            expect(all && window.encoded.size() == 3 && !order(window.encoded),
                   "in strict order every list waits for everything before it");
            auto kept = window.encoded;
            expect(kept[0] == &lists[13] && kept[1] == &lists[14], "and the lists stay in BG3's order");
            memset(result.contents, 0, 4096);
            static uint64_t v = 4000;
            bool ran = true;
            for (int n = 0; n < 4; n++) {
                plan.frame++;
                bornIn = plan.frame;
                id<MTL4CommandBuffer> two[2];
                for (int i = 0; i < 2; i++) {
                    List &l = lists[9 + i];
                    l.forDraws.reset();
                    l.forComputes.reset();
                    l.forVertex.reset();
                    l.vertexCompute = l.vertexDraws = false;
                    l.full = true;
                    l.rcb = rcbs[i];
                    l.encode();
                    two[i] = l.cb;
                    ran &= !l.why;
                    for (auto &x : l.fresh) addKnown(x.first, x.second);
                }
                [set commit];
                [queue commit:two count:2];
                [queue signalEvent:doneEvent value:++v];
                ran &= [doneEvent waitUntilSignaledValue:v timeoutMS:5000];
                firstWrites({&lists[9], &lists[10]});
                ran &= !order({&lists[9], &lists[10]});
            }
            expect(ran, "frames in strict order run without any named wait");
            plan.strict = false;
        }
        // pipelines that BG3 has not built yet
        {
            static uint8_t *tableP, *nodeP;
            static int calls, compute;
            static void *renderP, *computeP;
            static uint8_t *entry2;
            static Blob *made;
            tableP = table.p();
            nodeP = node.p();
            renderP = (__bridge void *)p2;
            computeP = (__bridge void *)pk;
            entry2 = (uint8_t *)entry(d.p(), 8, 0x50, H(2));
            auto &t2 = blob(8);
            auto &n2 = blob(24);
            made = &n2;
            w(entry2, 0x38, t2.p());
            w(entry2, 0x40, 1u);
            auto old = createPipeline;
            createPipeline = [](const void *, const void *x) -> void * {
                calls++;
                auto shader = *(const uint64_t *)x;
                if (uint32_t(shader) == 1) {
                    memcpy(tableP, &nodeP, 8);
                } else {
                    compute++;
                    made->w(8, uint64_t(0)).w(16, computeP);
                    uint8_t *p = made->p();
                    memcpy(at<void *>(entry2, 0x38), &p, 8);
                }
                return nullptr;
            };
            table.w(0, (void *)nullptr);
            static Rec G;
            static void *none3 = nullptr;
            G.add(2, 16, 2);
            {
                auto *s = G.add(0x10, 24);
                w(s, 8, H(2));
            }
            {
                auto *c = G.add(0x20, 34);
                w(c, 8, obj34.p());
                bind(c + 0x10, -1, -1, 3);
            }
            setTex(G, color, -1, 0);
            for (int n = 0; n < 2; n++) {
                auto *g = G.add(0x20, 49);
                w(g, 8, &none3);
                w(g, 0x10, 8u);
                w(g, 0x14, 4u);
                w(g, 0x18, 1u);
            }
            auto *a1 = listOf(R2), *a2 = listOf(G), *a3 = listOf(G);
            frame();
            add(15, a1);
            add(16, a2);
            addNamed(a3, "alpha");
            wait();
            unsigned draws0 = lists[15].draws, disp0 = lists[16].dispatches;
            bool noted = lists[15].build.size() == 1 && lists[16].buildCompute.size() == 1 && !lists[15].why && !lists[16].why;
            bool done = buildMissing(window.encoded);
            expect(noted && !draws0 && !disp0, "a missing pipeline leaves the draw out, and is noted once");
            expect(done && lists[15].draws == 1 && lists[16].dispatches == 2 && window.encoded[2]->dispatches == 2 &&
                       lists[15].build.empty(),
                   "it is built, and the list encoded anew with everything in it");
            expect(calls == 2 && compute == 1, "and built once, for two lists that need it");
            createPipeline = [](const void *, const void *) -> void * { return nullptr; };
            table.w(0, (void *)nullptr);
            frame();
            add(15, a1);
            wait();
            expect(!buildMissing(window.encoded), "one that BG3 cannot build is a failure");
            table.w(0, node.p());
            createPipeline = old;
        }
        { // failures are errors
            static std::string said;
            onFatal = [](const char *x) { said = x; };
            frame();
            window.renderer = r.p();
            expect(!closeWindow() && said.find("no frame buffer") != said.npos, "a frame that fails is an error");
            said.clear();
            onFatal = nullptr;
        }
        // vertex work that reads a texture which turns into a target later, or which compute writes
        auto *late = tex(MTLPixelFormatRGBA8Unorm, 0x108, false);
        keys.w(8 * (texs.size() - 1), late);
        next.w(4 * (texs.size() - 2), int(texs.size() - 1)).w(4 * (texs.size() - 1), -1);
        auto setV = [&](Rec &R, int v, int c0) {
            auto *c = R.add(0x28, 31);
            bind(c + 1, v, -1, c0);
            w(c, 0x10, late);
            w(c, 0x18, int16_t(-1));
        };
        setV(E, 2, -1);
        E.add(1, 18, 1);
        {
            F.add(2, 16, 2);
            auto *c = F.add(0x48, 58);
            w(c, 8, at<void *>(last, 0x38));
            w(c, 0x10, at<void *>(late, 0x38));
            w(c, 0x18, last);
            w(c, 0x28, late);
            static uint8_t region[0x34];
            w(c, 0x38, region);
            w(c, 0x44, 1);
        }
        reader = listOf(E);
        writer = listOf(F);
        {
            auto *key = at<void *>(late, 0x38);
            auto one = [&] {
                frame();
                add(17, reader);
                wait();
                lists[17].uses.push_back({key, VertexIn});
                return order(window.encoded);
            };
            lastWrite.clear();
            expect(!one(), "a texture that nobody has written lately");
            lastWrite[key] = {plan.frame, 0};
            expect(one() && misses, "vertex work that reads what the frame before drew needs its flag");
            lastWrite[key] = {0, plan.frame};
            expect(one(), "and so for what it computed");
            lastWrite[key] = {plan.frame, plan.frame};
            plan.frame += Frames;
            expect(!one(), "not for something older than the frames under way");
        }
        frame();
        C.mem[0] = C.mem[0];
        static Rec S;
        {
            auto *c = S.add(0x18, 39);
            auto &ringObj = blob(0x28);
            ringObj.p()[0x1d] = 4;
            w(c, 8, ringObj.p());
            w(c, 0x10, 256u);
            addNamed(listOf(S), "game UI");
            expect(window.offsets[ringObj.p()] == 256, "a list's ring offsets are known before its first encode");
        }
        wait();
        {
            frame();
            static id<MTLBuffer> shared;
            shared = [dev newBufferWithLength:64 options:0];
            auto *key = (const void *)(__bridge void *)shared;
            auto now = [&](uint8_t first, uint8_t then, int kind) {
                plan.frame += 9;
                List &a = lists[13], &b = lists[16];
                for (List *l : {&a, &b})
                    l->uses.clear(), l->full = l->vertexDraws = l->vertexCompute = false, l->pre = 0,
                                     l->usedDraw = l->usedCompute = false, l->forDraws.reset(), l->forComputes.reset(),
                                     l->forVertex.reset();
                if (kind) (kind == 1 ? b.forDraws : kind == 2 ? b.forComputes : b.forVertex).set(13);
                a.touch(key, first);
                b.touch(key, then);
                return order({&a, &b});
            };
            struct {
                uint8_t a, b;
                int kind;
                const char *what;
            } cases[] = {{DrawWrites, ComputeReads, 1, "compute reads what was drawn"},
                         {DrawReads, ComputeWrites, 1, "compute writes what drawing read"},
                         {VertexIn, ComputeWrites, 1, "compute writes what vertex work read"},
                         {ComputeWrites, DrawReads, 2, "drawing reads what was computed"},
                         {ComputeReads, DrawWrites, 2, "drawing over what compute read"},
                         {ComputeWrites, VertexIn, 3, "vertex work reads what was computed"}};
            for (auto &x : cases) {
                bool bare = now(x.a, x.b, 0), waited = now(x.a, x.b, x.kind);
                expect(bare && !waited, x.what);
            }
            expect(now(ComputeWrites, VertexIn, 2), "a wait for the fragment stage alone does not cover vertex work");
            expect(!now(DrawWrites, DrawReads, 0) && !now(ComputeWrites, ComputeReads, 0),
                   "drawing after drawing and compute after compute need no row");
            expect(!now(DrawReads | DrawWrites | Material, ComputeReads, 0),
                   "a material that is only sampled does not count as drawn");
            for (uint8_t guess : {Material, Sampled})
                expect(!now(ComputeReads, DrawReads | DrawWrites | guess, 0) &&
                           !now(DrawReads | DrawWrites | guess, ComputeReads, 0) &&
                           now(ComputeWrites, DrawReads | DrawWrites | guess, 0),
                       "a texture that both only read needs no wait, one that compute writes does");
            expect(now(ComputeReads, DrawWrites, 0), "a target drawn over what compute read does");
            expect(!now(DrawWrites | MayWrite, VertexIn, 0) && now(DrawWrites | MayWrite, ComputeReads, 0),
                   "a buffer that drawing may write holds up compute, but is no failure for vertex work");
            expect(now(DrawWrites, VertexIn, 0), "a target that vertex work reads in the same frame does");
        }
        { // something that lists have only read so far is written for the first time: the reads of that very frame count
            id<MTLBuffer> x = [dev newBufferWithLength:64 options:MTLResourceStorageModePrivate];
            static id<MTLBuffer> keepX;
            keepX = x;
            auto *key = (const void *)(__bridge void *)x;
            addKnown(key, false);
            frame();
            List &a = lists[13], &b = lists[16];
            for (List *l : {&a, &b})
                l->uses.clear(), l->quiet.clear(), l->full = l->vertexDraws = l->vertexCompute = false, l->pre = 0,
                                                   l->usedDraw = l->usedCompute = false, l->forDraws.reset(),
                                                   l->forComputes.reset(), l->forVertex.reset();
            for (int i = 0; i < 5; i++) b.touch(find(key), key, DrawReads);
            expect(b.uses.empty() && b.quiet.size() == 1, "a read of what nothing writes is set aside, once");
            a.touch(find(key), key, ComputeWrites);
            expect(firstWrites({&a, &b}) && order({&a, &b}), "the frame of a first write is checked in full");
        }
        { // ---- What the check sees of BG3's commands (the last section of make_relax.py)
            auto linked = [&](uint32_t flags) {
                auto *t = tex(MTLPixelFormatRGBA8Unorm, flags, false);
                const size_t n = texs.size();
                keys.w(8 * (n - 1), t);
                next.w(4 * (n - 2), int(n - 1)).w(4 * (n - 1), -1);
                return t;
            };
            auto base = [](Tex *t) { return at<const void *>(t, 0x38); };
            auto used = [](List &l, const void *key) {
                int n = 0;
                for (auto &x : l.uses)
                    if (x.first == key) n |= x.second;
                return n;
            };
            auto aside = [](List &l, const void *key) {
                int n = 0;
                for (auto &x : l.quiet) n += x.first == key;
                return n;
            };
            auto named = [&](const uint8_t *rcb) -> List & { return lists[slots.at(rcb)]; };
            auto bufferTo = [&](Rec &R, const uint8_t *b, int v, int f, int c0) {
                auto *c = R.add(0x20, 34);
                w(c, 8, b);
                bind(c + 0x10, v, f, c0);
            };
            auto kernel = [&](Rec &R, uint32_t sh, void **p) {
                auto *s = R.add(0x10, 24);
                w(s, 8, H(sh));
                auto *g = R.add(0x20, 49);
                w(g, 8, p);
                w(g, 0x10, 1u);
                w(g, 0x14, 1u);
                w(g, 0x18, 1u);
            };
            static void *pkp = (__bridge void *)pk;
            auto check = [&] {
                firstWrites(window.encoded);
                return order(window.encoded);
            };
            { // particles store to fragment slot 23
                static Rec store23, store22, plain23, reads;
                auto *stored = linked(0x100), *plain = linked(0);
                setTex(store23, stored, 23, -1);
                setTex(store22, stored, 22, -1);
                setTex(plain23, plain, 23, -1);
                reads.add(2, 16, 2);
                setTex(reads, stored, -1, 0);
                setTex(reads, plain, -1, 1);
                bufferTo(reads, obj34.p(), -1, -1, 3);
                kernel(reads, 2, &pkp);
                auto *rd = listOf(reads);
                auto go = [&](Rec &R, Tex *t) {
                    frame();
                    auto *a = listOf(R);
                    addNamed(a, "alpha");
                    add(16, rd);
                    wait();
                    const int how = used(named(a), base(t));
                    const bool with = check(), written = lastWrite.count(base(t)) && lastWrite[base(t)][0] == plan.frame;
                    lists[16].forDraws.reset();
                    return std::array<int, 4>{how, with, order(window.encoded), written};
                };
                expect(go(store22, stored) == std::array<int, 4>{DrawReads | DrawWrites | Sampled, 0, 0, 0},
                       "a storage texture in another fragment slot stays a guess");
                expect(go(plain23, plain) == std::array<int, 4>{DrawReads, 0, 0, 0},
                       "a plain texture in fragment slot 23 is only read");
                expect(go(store23, stored) == std::array<int, 4>{DrawReads | DrawWrites, 0, 1, 1},
                       "a storage texture in fragment slot 23 counts as drawn: compute that reads it needs its wait");
            }
            { // arrays of textures in a kernel
                id<MTLLibrary> more =
                    [dev newLibraryWithSource:
                             @"#include <metal_stdlib>\nusing namespace metal; kernel void many(array<texture2d<float>, 4> t "
                             @"[[texture(4)]], array<texture2d<float, access::write>, 3> to [[texture(10)]], device float4 *o "
                             @"[[buffer(3)]], uint2 p [[thread_position_in_grid]]) { float4 s = 0; for (int i = 0; i < 4; i++) s "
                             @"+= t[i].read(p); o[0] = s; for (int i = 0; i < 3; i++) to[i].write(s, p); }"
                                      options:nil
                                        error:&err];
                if (!more) NSLog(@"%@", err);
                static id<MTLFunction> f;
                f = [more newFunctionWithName:@"many"];
                static id<MTLComputePipelineState> p;
                p = [dev newComputePipelineStateWithFunction:f error:&err];
                static void *pp;
                pp = (__bridge void *)p;
                auto *s = (uint8_t *)entry(d.p(), 8, 0x50, H(3));
                w(s, 0, 8u);
                w(s, 4, 8u);
                w(s, 8, 1u);
                w(s, 0x28, (__bridge void *)f);
                std::vector<int> r, o;
                if (auto *v = slotsOf((__bridge void *)f))
                    for (auto &x : *v)
                        if (x.texture) (x.writes ? o : r).push_back(x.index);
                std::sort(r.begin(), r.end());
                expect(r == std::vector<int>{4, 5, 6, 7} && o == std::vector<int>{10, 11, 12},
                       "a kernel's texture array counts with every element, read or written");
                auto *target = linked(0);
                {
                    auto *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                  width:64
                                                                                 height:32
                                                                              mipmapped:NO];
                    td.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
                    td.storageMode = MTLStorageModePrivate;
                    id<MTLTexture> x = [dev newTextureWithDescriptor:td];
                    keep.push_back(x);
                    w(target, 0x38, (__bridge void *)x);
                }
                bool right = true;
                for (int e = 0; e < 4; e++) {
                    static std::deque<Rec> kept;
                    auto &R = kept.emplace_back();
                    auto *t = linked(0);
                    R.add(2, 16, 2);
                    for (int i = 0; i < 4; i++) setTex(R, i == e ? t : color, -1, 4 + i);
                    for (int i = 0; i < 3; i++) setTex(R, target, -1, 10 + i);
                    bufferTo(R, obj34.p(), -1, -1, 3);
                    kernel(R, 3, &pp);
                    frame();
                    auto *a = listOf(none);
                    addNamed(a, "alpha");
                    add(16, listOf(R));
                    wait();
                    named(a).touch(base(t), DrawWrites);
                    const bool with = check();
                    lists[16].forDraws.reset();
                    const bool without = order(window.encoded);
                    right &= !lists[16].why && !with && without;
                    if (!without) printf("  element %d is not seen\n", e);
                }
                expect(right, "compute that reads any element of an array needs its wait for the drawing of it");
            }
            { // the uniform ring: a read in the frame of the first write
                static std::deque<Rec> kept;
                auto readsRing = [&](const uint8_t *o, bool vertex) {
                    auto &R = kept.emplace_back();
                    for (int i = 0; i < 3; i++) bufferTo(R, o, vertex ? 8 : -1, vertex ? -1 : 9, -1);
                    return listOf(R);
                };
                auto writesRing = [&](const uint8_t *o) {
                    auto &R = kept.emplace_back();
                    R.add(2, 16, 2);
                    setTex(R, color, -1, 0);
                    bufferTo(R, o, -1, -1, 3);
                    kernel(R, 2, &pkp);
                    return listOf(R);
                };
                auto ringObject = [&] {
                    auto &o = blob(0x28);
                    o.w(0, uint64_t(4096));
                    o.p()[0x1d] = 4;
                    return o.p();
                };
                auto tagged = [](const uint8_t *o) { return (const void *)(uintptr_t(o) | 1); };
                for (int empty = 1; empty >= 0; empty--) {
                    if (empty) ringWritten.clear();
                    auto *o = ringObject();
                    auto *a = readsRing(o, false), *b = writesRing(o);
                    frame();
                    addNamed(a, "alpha");
                    wait();
                    List &l = named(a);
                    const bool alone =
                        aside(l, tagged(o)) == 1 && !used(l, tagged(o)) && !firstWrites(window.encoded) && !used(l, tagged(o));
                    frame();
                    addNamed(a, "alpha");
                    add(16, b);
                    wait();
                    const bool set2 = aside(named(a), tagged(o)) == 1 && !used(named(a), tagged(o));
                    const bool late = firstWrites(window.encoded), with = order(window.encoded);
                    lists[16].forDraws.reset();
                    const bool without = order(window.encoded);
                    expect(
                        alone && set2 && late && !with && without,
                        empty
                            ? "ring data read before its very first write, in the same frame: the read is set aside, then counts"
                            : "and so when other ring data has been written before");
                }
                {
                    auto *o = ringObject();
                    auto *a = readsRing(o, false), *b = writesRing(o);
                    frame();
                    add(16, b);
                    addNamed(a, "alpha");
                    wait();
                    const bool with = check();
                    named(a).forComputes.reset();
                    expect(!with && order(window.encoded),
                           "drawing that reads ring data in the frame that first computes it needs its wait");
                }
                {
                    auto *o = ringObject();
                    auto *a = readsRing(o, true), *b = writesRing(o);
                    frame();
                    add(16, b);
                    addNamed(a, "alpha");
                    wait();
                    const bool without = check();
                    named(a).forVertex.set(16);
                    expect(without && !order(window.encoded), "and vertex work one for its own stage");
                }
                {
                    auto *o = ringObject();
                    auto *a = readsRing(o, false), *b = writesRing(ringObject());
                    frame();
                    addNamed(a, "alpha");
                    add(16, b);
                    wait();
                    check();
                    expect(!used(named(a), tagged(o)),
                           "ring data that nothing computes stays set aside, though other ring data is computed");
                }
            }
            { // a list that is encoded a second time in its frame sets its reads aside again
                static id<MTLBuffer> x;
                x = [dev newBufferWithLength:64 options:MTLResourceStorageModePrivate];
                auto *key = (const void *)(__bridge void *)x;
                auto &ro = blob(0x28), &rw = blob(0x28), &ringObj = blob(0x28);
                ro.w(0, key).w(0x18, 64u);
                ro.p()[0x1d] = 1;
                rw.w(0, key).w(0x18, 64u);
                ringObj.p()[0x1d] = 4;
                auto *tag = (const void *)(uintptr_t(ringObj.p()) | 1);
                auto *t = linked(0);
                addKnown(key, false);
                addKnown(base(t), true);
                static Rec A, B;
                bufferTo(A, ro.p(), -1, 7, -1);
                setTex(A, t, 3, -1);
                bufferTo(A, ringObj.p(), -1, 9, -1);
                B.add(2, 16, 2);
                setTex(B, color, -1, 0);
                bufferTo(B, rw.p(), -1, -1, 3);
                kernel(B, 2, &pkp);
                auto *a = listOf(A);
                frame();
                addNamed(a, "alpha");
                add(16, listOf(B));
                wait();
                List &l = named(a);
                auto all3 = [&] { return aside(l, key) == 1 && aside(l, base(t)) == 1 && aside(l, tag) == 1; };
                bool again3 = all3();
                for (int n = 0; n < 20; n++) l.encode(), again3 &= all3();
                expect(again3, "a list encoded again in the same frame sets aside what it reads again: a buffer, a texture and "
                               "ring data, once each");
                const bool late = firstWrites(window.encoded), with = order(window.encoded);
                lists[16].forDraws.reset();
                expect(late && !with && order(window.encoded),
                       "and those reads count when a later list writes it for the first time");
            }
            { // combine UI, a list like any other when it asks for no drawable, ahead of another view's post-process
                auto *ui = listOf(none), *post = listOf(none);
                static id<MTLBuffer> ldr;
                ldr = [dev newBufferWithLength:64 options:0];
                auto *key = (const void *)(__bridge void *)ldr;
                auto go = [&](uint8_t a, uint8_t b) {
                    frame();
                    addNamed(ui, "combine UI");
                    addNamed(post, "post-process");
                    wait();
                    named(ui).touch(key, a);
                    named(post).touch(key, b);
                    const bool with = order(window.encoded);
                    named(post).forDraws.reset();
                    return !with && order(window.encoded);
                };
                expect(go(DrawReads, ComputeWrites) && go(DrawWrites, ComputeReads),
                       "the post-process compute of a second view waits for the combine UI of the view before");
            }
        }
        { // the shadow lists go behind the G-buffer, unless they share something with a list they pass
            static id<MTLBuffer> keyB, otherB;
            keyB = [dev newBufferWithLength:64 options:0];
            otherB = [dev newBufferWithLength:64 options:0];
            auto *key = (const void *)(__bridge void *)keyB, *other = (const void *)(__bridge void *)otherB;
            auto go = [&](uint8_t a, uint8_t b, bool copy) {
                for (int i : {9, 10, 11, 0, 8, 12, 13, 20, 23})
                    lists[i].uses.clear(), lists[i].early.clear(), lists[i].copies.clear();
                lists[13].uses.push_back({key, a});
                lists[13].uses.push_back({other, ComputeWrites});
                lists[0].uses.push_back({key, b});
                static uint8_t c[8];
                if (copy) lists[0].early.push_back(c);
                std::vector<List *> v;
                for (int i : {9, 10, 13, 20, 11, 0, 8, 12, 23}) v.push_back(&lists[i]);
                bool did = shadowsFirst(v);
                std::string s;
                for (auto *l : v) s += std::to_string(l->index) + " ";
                return std::pair{did, s};
            };
            auto same = std::string("9 10 13 20 11 0 8 12 23 "), ahead = std::string("9 10 11 0 8 12 13 20 23 ");
            expect(go(DrawReads, VertexIn, false) == std::pair{true, ahead},
                   "shadows move ahead of the surface mesh, in their own order");
            expect(go(ComputeWrites, VertexIn, false) == std::pair{false, same}, "not past a list that writes what they read");
            expect(go(DrawReads, DrawWrites, false) == std::pair{false, same}, "nor past one that reads what they write");
            expect(go(DrawReads, DrawReads, true) == std::pair{false, same}, "nor with copies");
            constexpr uint8_t Read = DrawReads | DrawWrites | Material;
            expect(go(Read, Read, false) == std::pair{true, ahead}, "a material both only read does not hold them");
            expect(go(Read, DrawReads | DrawWrites, false) == std::pair{false, same}, "one written for certain does");
            expect(go(ComputeWrites, Read, false) == std::pair{false, same}, "and so does one that compute writes");
            std::vector<List *> none2 = {&lists[13], &lists[0]};
            expect(!shadowsFirst(none2) && none2[0] == &lists[13], "nor without a G-buffer list");
        }
        { // skinning: BG3's concurrent steps get no barrier between them, serial ones do
            Class kc = object_getClass([[dev newCommandBuffer] self]);
            (void)kc;
            static int barriers;
            id<MTL4CommandBuffer> cbx = [dev newCommandBuffer];
            id<MTL4CommandAllocator> al = [dev newCommandAllocator];
            [cbx beginCommandBufferWithAllocator:al];
            id<MTL4ComputeCommandEncoder> kx = [cbx computeCommandEncoder];
            Class kcls = object_getClass(kx);
            [kx endEncoding];
            [cbx endCommandBuffer];
            SEL q = @selector(barrierAfterEncoderStages:beforeEncoderStages:visibilityOptions:);
            Method mm = class_getInstanceMethod(kcls, q);
            using F4 = void (*)(id, SEL, MTLStages, MTLStages, MTL4VisibilityOptions);
            static F4 real = (F4)method_getImplementation(mm);
            class_replaceMethod(
                kcls, q,
                (IMP) +
                    [](id s, SEL c, MTLStages a, MTLStages b, MTL4VisibilityOptions v) {
                        barriers++;
                        real(s, c, a, b, v);
                    },
                method_getTypeEncoding(mm));
            auto count = [&](uint8_t type, int pre, bool together) {
                static std::deque<Rec> kept;
                auto &R = kept.emplace_back();
                setTex(R, color, -1, 0);
                {
                    auto *c = R.add(2, 16, 2);
                    c[1] = type;
                }
                for (int n = 0; n < 3; n++) {
                    auto *c = R.add(0x20, 34);
                    w(c, 8, obj34.p());
                    bind(c + 0x10, -1, -1, 3);
                    auto *s = R.add(0x10, 24);
                    w(s, 8, H(2));
                    static void *pkp = (__bridge void *)pk;
                    auto *g = R.add(0x20, 49);
                    w(g, 8, &pkp);
                    w(g, 0x10, 8u);
                    w(g, 0x14, 4u);
                    w(g, 0x18, 1u);
                }
                frame();
                plan.together = together;
                barriers = 0;
                add(16, listOf(R), pre);
                wait();
                if (lists[16].why) printf("  %s\n", lists[16].why);
                return lists[16].why ? -1 : barriers;
            };
            int a = count(1, 1, true), b = count(1, 1, false), c = count(0, 1, true), d = count(1, 0, true);
            printf("  barriers: %d %d %d %d\n", a, b, c, d);
            expect(a == 0 && b == 2 && c == 2 && d == 2, "only concurrent skinning steps run together");
        }
        { // a compute step that reads a slot which the list never set (BG3's room mask does): empty, not what the list bound a
          // frame ago
            static id<MTLBuffer> sum;
            sum = [dev newBufferWithLength:4096 options:0];
            auto &sumObj = blob(0x28);
            sumObj.w(0, (__bridge void *)sum).w(0x18, 4096u);
            static Rec U;
            static void *pkp = (__bridge void *)pk;
            U.add(2, 16, 2);
            {
                auto *s = U.add(0x10, 24);
                w(s, 8, H(2));
            }
            {
                auto *c = U.add(0x20, 34);
                w(c, 8, sumObj.p());
                bind(c + 0x10, -1, -1, 3);
            }
            auto step = [&] {
                auto *g = U.add(0x20, 49);
                w(g, 8, &pkp);
                w(g, 0x10, 8u);
                w(g, 0x14, 4u);
                w(g, 0x18, 1u);
            };
            step();
            setTex(U, color, -1, 0);
            step();
            auto *ul = listOf(U);
            float got[3];
            static uint64_t at4 = 5000;
            bool ran = true;
            for (int n = 0; n < 3; n++) {
                memset(sum.contents, 0, 4096);
                frame();
                add(16, ul);
                wait();
                List &l = lists[16];
                ran &= !l.why;
                for (auto &x : l.fresh) addKnown(x.first, x.second);
                [set commit];
                id<MTL4CommandBuffer> one = l.cb;
                [queue commit:&one count:1];
                [queue signalEvent:doneEvent value:++at4];
                ran &= [doneEvent waitUntilSignaledValue:at4 timeoutMS:5000];
                got[n] = ((float *)sum.contents)[0];
            }
            printf("  sums %.3f %.3f %.3f\n", got[0], got[1], got[2]);
            int before = 0, after = 0;
            for (auto &x : lists[16].heldT)
                for (auto &h : x) before += h.p != nullptr;
            lists[16].clean();
            for (auto &x : lists[16].heldT)
                for (auto &h : x) after += h.p != nullptr;
            expect(ran && got[0] == 1 && got[1] == 1 && got[2] == 1,
                   "a compute slot that a list has not set yet is empty, in every frame");
            expect(before && !after, "every list starts with empty tables, for drawing too");
        }
        { // ---- Order 4: the lighting steps wait only for what they use (make_lighting.py)
            auto linked = [&](uint32_t flags) {
                auto *t = tex(MTLPixelFormatRGBA8Unorm, flags, false);
                const size_t n = texs.size();
                keys.w(8 * (n - 1), t);
                next.w(4 * (n - 2), int(n - 1)).w(4 * (n - 1), -1);
                return t;
            };
            auto base = [](Tex *t) { return at<const void *>(t, 0x38); };
            auto named = [&](const uint8_t *rcb) -> List & { return lists[slots.at(rcb)]; };
            auto bufferTo = [&](Rec &R, const uint8_t *b, int v, int f, int c0) {
                auto *c = R.add(0x20, 34);
                w(c, 8, b);
                bind(c + 0x10, v, f, c0);
            };
            auto kernel = [&](Rec &R, uint32_t sh, void **p) {
                auto *s = R.add(0x10, 24);
                w(s, 8, H(sh));
                auto *g = R.add(0x20, 49);
                w(g, 8, p);
                w(g, 0x10, 1u);
                w(g, 0x14, 1u);
                w(g, 0x18, 1u);
            };
            auto check = [&] {
                firstWrites(window.encoded);
                return order(window.encoded);
            };
            static void *pkp = (__bridge void *)pk;
            id<MTLLibrary> ll = [dev
                newLibraryWithSource:
                    @"#include <metal_stdlib>\nusing namespace metal; using R = texture2d<float, access::read>; using W = "
                    @"texture2d<float, access::write>; using P = uint2;\n"
                     "kernel void ClusteredLighting_0(R s [[texture(0)]], W d [[texture(7)]], W e [[texture(8)]], device float4 "
                     "*profile [[buffer(14)]], P p [[thread_position_in_grid]]) { float v = s.read(P(0)).x; for (int i = 0; i < "
                     "300; i++) v = fract(v * 1.7 + profile[i & 3].x); d.write(0.25 + v * 1e-9, p); e.write(0.5, p); }\n"
                     "kernel void VolumetricFogInitialize(R s [[texture(0)]], W d [[texture(5)]], P p "
                     "[[thread_position_in_grid]]) { float v = s.read(p).x; for (int i = 0; i < 3000; i++) v = fract(v * 1.7 + "
                     "0.1); d.write(0.25 + v * 1e-9, p); }\n"
                     "kernel void VolumetricFogLighting(R s [[texture(0)]], W d [[texture(3)]], P p [[thread_position_in_grid]]) "
                     "{ float v = s.read(p).x; for (int i = 0; i < 3000; i++) v = fract(v * 1.7 + 0.1); d.write(0.5 + v * 1e-9, "
                     "p); }\n"
                     "kernel void VolumetricFogGather(R s [[texture(0)]], R a [[texture(1)]], R b [[texture(2)]], W d "
                     "[[texture(3)]], P p [[thread_position_in_grid]]) { d.write(a.read(p) + b.read(p) + 1e-9 * s.read(p), p); }"
                             options:nil
                               error:&err];
            expect(ll != nil, "the lighting kernels compile");
            if (!ll) puts(err.description.UTF8String);
            static id<MTLFunction> fn[4];
            static id<MTLComputePipelineState> ps[4];
            static void *pp4[4];
            NSString *kn[] = {@"ClusteredLighting_0", @"VolumetricFogInitialize", @"VolumetricFogLighting",
                              @"VolumetricFogGather"};
            for (int i = 0; i < 4; i++) {
                fn[i] = [ll newFunctionWithName:kn[i]];
                ps[i] = [dev newComputePipelineStateWithFunction:fn[i] error:&err];
                pp4[i] = (__bridge void *)ps[i];
                auto *e = (uint8_t *)entry(d.p(), 8, 0x50, H(4 + i));
                w(e, 0, 8u);
                w(e, 4, 8u);
                w(e, 8, 1u);
                w(e, 0x28, (__bridge void *)fn[i]);
            }
            auto image = [&](uint32_t flags) {
                auto *t = linked(flags);
                auto *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA32Float
                                                                              width:64
                                                                             height:32
                                                                          mipmapped:NO];
                td.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite | MTLTextureUsageRenderTarget;
                td.storageMode = MTLStorageModeShared;
                id<MTLTexture> x = [dev newTextureWithDescriptor:td];
                std::vector<float> zero(64 * 32 * 4);
                [x replaceRegion:MTLRegionMake2D(0, 0, 64, 32) mipmapLevel:0 withBytes:zero.data() bytesPerRow:64 * 16];
                keep.push_back(x);
                w(t, 0x38, (__bridge void *)x);
                return t;
            };
            static Class kcls;
            static std::atomic<int> intra, queued;
            {
                id<MTL4CommandBuffer> cbx = [dev newCommandBuffer];
                id<MTL4CommandAllocator> al = [dev newCommandAllocator];
                [cbx beginCommandBufferWithAllocator:al];
                id<MTL4ComputeCommandEncoder> kx = [cbx computeCommandEncoder];
                kcls = object_getClass(kx);
                [kx endEncoding];
                [cbx endCommandBuffer];
            }
            using F4 = void (*)(id, SEL, MTLStages, MTLStages, MTL4VisibilityOptions);
            static F4 realI, realQ;
            SEL si = @selector(barrierAfterEncoderStages:beforeEncoderStages:visibilityOptions:),
                sq = @selector(barrierAfterQueueStages:beforeStages:visibilityOptions:);
            Method mi = class_getInstanceMethod(kcls, si), mq = class_getInstanceMethod(kcls, sq);
            realI = (F4)method_getImplementation(mi);
            realQ = (F4)method_getImplementation(mq);
            class_replaceMethod(
                kcls, si,
                (IMP) +
                    [](id s, SEL c, MTLStages a, MTLStages b, MTL4VisibilityOptions v) {
                        intra++;
                        realI(s, c, a, b, v);
                    },
                method_getTypeEncoding(mi));
            class_replaceMethod(
                kcls, sq,
                (IMP) +
                    [](id s, SEL c, MTLStages a, MTLStages b, MTL4VisibilityOptions v) {
                        queued++;
                        realQ(s, c, a, b, v);
                    },
                method_getTypeEncoding(mq));
            static id<MTLBuffer> profile;
            profile = [dev newBufferWithLength:256 options:0];
            auto &prof = blob(0x28);
            prof.w(0, (__bridge void *)profile).w(0x18, 256u);
            uint8_t *src = image(0), *dif = image(0x100), *spec = image(0x100), *den = image(0x100), *light = image(0x100),
                    *fog = image(0x100);
            struct Wrong {
                bool initReadsLight, lightReadsDensity, gatherReadsLight, lightsReadLight, plainAfter, serialType, noFog;
            };
            auto lighting = [&](Rec &R, Wrong x) {
                auto open = [&](uint8_t type) {
                    auto *c = R.add(2, 16, 2);
                    c[1] = type;
                };
                const uint8_t conc = x.serialType ? 0 : 1;
                open(conc);
                bufferTo(R, prof.p(), -1, -1, 14);
                setTex(R, (x.lightsReadLight ? dif : src), -1, 0);
                setTex(R, dif, -1, 7);
                setTex(R, spec, -1, 8);
                for (int i = 0; i < 5; i++) kernel(R, 4, &pp4[0]);
                if (x.noFog && x.plainAfter) {
                    open(0);
                    bufferTo(R, obj34.p(), -1, -1, 3);
                    setTex(R, color, -1, 0);
                    kernel(R, 2, &pkp);
                }
                if (x.noFog) return;
                open(conc);
                setTex(R, (x.initReadsLight ? spec : src), -1, 0);
                setTex(R, den, -1, 5);
                auto big = [&](uint32_t sh) {
                    auto *s = R.add(0x10, 24);
                    w(s, 8, H(sh));
                    auto *g = R.add(0x20, 49);
                    w(g, 8, &pp4[sh - 4]);
                    w(g, 0x10, 8u);
                    w(g, 0x14, 4u);
                    w(g, 0x18, 1u);
                };
                big(5);
                setTex(R, (x.lightReadsDensity ? den : src), -1, 0);
                setTex(R, light, -1, 3);
                big(6);
                open(0);
                setTex(R, (x.gatherReadsLight ? dif : src), -1, 0);
                setTex(R, den, -1, 1);
                setTex(R, light, -1, 2);
                setTex(R, fog, -1, 3);
                big(7);
                if (x.plainAfter) {
                    bufferTo(R, obj34.p(), -1, -1, 3);
                    setTex(R, color, -1, 0);
                    kernel(R, 2, &pkp);
                }
            };
            struct Got {
                int intra, queued;
                unsigned apart;
                bool miss;
                const char *why;
            };
            const uint8_t *lastList = nullptr;
            auto run = [&](Wrong x, bool loose) {
                static std::deque<Rec> kept;
                auto &R = kept.emplace_back();
                lighting(R, x);
                frame();
                plan.loose = loose;
                lightsApart = 0;
                intra = 0;
                queued = 0;
                auto *l = listOf(R);
                lastList = l;
                addNamed(l, "lighting");
                wait();
                Got g{intra.load(), queued.load(), lightsApart, false, named(l).why};
                g.miss = check();
                if (g.why) printf("  %s\n", g.why);
                return g;
            };
            Got g = run({}, true);
            printf("  apart %u, barriers %d inside, %d for the queue\n", g.apart, g.intra, g.queued);
            expect(!g.why && g.apart == 1 && !g.intra && g.queued == 1 && !g.miss,
                   "lighting steps run together, the fog apart from them, and nothing is missing");
            {
                List &l = named(lastList);
                static uint64_t at5 = 9000;
                bool right = true;
                for (auto &x : l.fresh) addKnown(x.first, x.second);
                [set commit];
                for (int n = 0; n < 5; n++) {
                    std::vector<float> zero(64 * 32 * 4), v(64 * 32 * 4);
                    for (Tex *t : {den, light, fog})
                        [(id<MTLTexture>)obj(base(t)) replaceRegion:MTLRegionMake2D(0, 0, 64, 32)
                                                        mipmapLevel:0
                                                          withBytes:zero.data()
                                                        bytesPerRow:64 * 16];
                    if (n) {
                        frame();
                        addNamed(lastList, "lighting");
                        wait();
                    }
                    id<MTL4CommandBuffer> one = l.cb;
                    [queue commit:&one count:1];
                    [queue signalEvent:doneEvent value:++at5];
                    right &= [doneEvent waitUntilSignaledValue:at5 timeoutMS:5000];
                    [(id<MTLTexture>)obj(base(fog)) getBytes:v.data()
                                                 bytesPerRow:64 * 16
                                                  fromRegion:MTLRegionMake2D(0, 0, 64, 32)
                                                 mipmapLevel:0];
                    for (int i = 0; i < 64 * 32; i++) right &= std::abs(v[4 * i] - 0.75f) < 1e-3;
                    [(id<MTLTexture>)obj(base(spec)) getBytes:v.data()
                                                  bytesPerRow:64 * 16
                                                   fromRegion:MTLRegionMake2D(0, 0, 8, 8)
                                                  mipmapLevel:0];
                    right &= v[0] == 0.5f;
                }
                expect(right, "and on the GPU the gather step reads both fog steps finished");
            }
            g = run({.plainAfter = true}, true);
            expect(!g.why && g.apart == 1 && g.queued == 2 && g.intra == 1 && !g.miss,
                   "any other step after them waits for the lights too");
            g = run({.serialType = true}, true);
            expect(!g.why && g.intra == 6 && !g.miss, "steps that BG3 records as serial stay in order");
            g = run({}, false);
            expect(!g.why && !g.apart && g.intra == 6 && g.queued == 2 && !g.miss, "order 3 is as before");
            expect(run({.initReadsLight = true}, true).miss, "a fog step that reads the lighting is a missing wait");
            expect(run({.lightReadsDensity = true}, true).miss, "so is a fog step that reads the other's");
            expect(run({.gatherReadsLight = true}, true).miss, "and a gather step that reads the lighting");
            expect(run({.lightsReadLight = true}, true).miss, "and a lighting step that reads what the others write");
            // the combine passes: fA has a depth attachment, fB has none
            auto combine = [&](uint8_t *first, uint8_t *second, bool noDepthFirst, Wrong x = {}) {
                static std::deque<Rec> kept;
                auto &L = kept.emplace_back(), &R = kept.emplace_back();
                lighting(L, x);
                R.add(8, 3, 8);
                auto one = [&](uint8_t *t, bool z) {
                    if (z)
                        beginPass(R, rpA.p(), fA, 3);
                    else
                        beginPass(R, rpB.p(), fB, 1);
                    setTex(R, t, 3, -1);
                    if (!z) {
                        setTex(R, depth, 4, -1);
                        auto *q = R.add(0x20, 38);
                        w(q, 8, H(0));
                        bind(q + 0x10, -1, 2, -1);
                    }
                    ringBind(R, 0, 6, -1);
                    ringBind(R, 16, -1, 7);
                    prepare(R, 0, z ? (__bridge void *)p1 : (__bridge void *)p2);
                    {
                        auto *c = R.add(0x14, 41);
                        w(c, 4, 0);
                        w(c, 8, 0);
                        w(c, 0xc, 32);
                        w(c, 0x10, 32);
                    }
                    auto *c = R.add(0x10, 47);
                    w(c, 8, 3u);
                    R.add(1, 18, 1);
                };
                one(first, !noDepthFirst);
                one(second, noDepthFirst);
                frame();
                plan.loose = true;
                fogSkipped = 0;
                auto *l = listOf(L), *c = listOf(R);
                addNamed(l, "lighting");
                addNamed(c, "lighting combine");
                wait();
                if (named(c).why) printf("  %s\n", named(c).why);
                const bool miss = check();
                return std::array<int, 3>{int(fogSkipped), miss, named(c).why != nullptr};
            };
            auto a = combine(dif, fog, false), b = combine(fog, dif, false), c = combine(fog, dif, true);
            printf("  %d %d %d, %d %d %d, %d %d %d\n", a[0], a[1], a[2], b[0], b[1], b[2], c[0], c[1], c[2]);
            expect(a == std::array<int, 3>{1, 0, 0}, "the combine pass with depth skips the fog, the one that reads it waits");
            expect(b == std::array<int, 3>{1, 1, 0}, "one with depth that reads the fog is a missing wait");
            expect(c[0] == 0 && !c[1] && !c[2], "after a pass that waited, all wait");
            { // without fog: the lights' fence is updated all the same, or the combine pass would wait for nothing
                static std::vector<const void *> updated;
                SEL su = @selector(updateFence:afterEncoderStages:);
                Method mu = class_getInstanceMethod(kcls, su);
                using U = void (*)(id, SEL, id, MTLStages);
                static U realU;
                realU = (U)method_getImplementation(mu);
                class_replaceMethod(
                    kcls, su,
                    (IMP) +
                        [](id s, SEL c, id f, MTLStages b) {
                            {
                                static std::mutex m;
                                std::lock_guard<std::mutex> hold(m);
                                updated.push_back((__bridge void *)f);
                            }
                            realU(s, c, f, b);
                        },
                    method_getTypeEncoding(mu));
                auto lit = [&] { return std::count(updated.begin(), updated.end(), (__bridge const void *)lights[plan.slot]); };
                auto with = combine(dif, fog, false);
                const long n1 = lit();
                updated.clear();
                auto none = combine(dif, fog, false, {.noFog = true});
                const long n2 = lit();
                class_replaceMethod(kcls, su, (IMP)realU, method_getTypeEncoding(mu));
                printf("  the lights' fence updated %ld times with fog, %ld without\n", n1, n2);
                expect(n1 >= 1 && n2 == 1 && with[0] == 1 && none[0] == 1 && !none[1],
                       "without fog the combine pass still waits for the lights");
                auto behind = combine(dif, fog, false, {.plainAfter = true, .noFog = true});
                expect(behind[0] == 1 && behind[1],
                       "another step behind the lights that reads what the pass draws over is a missing wait");
            }
            { // ---- Order 5: four waits less (make_tail.py)
                id<MTLLibrary> tl = [dev
                    newLibraryWithSource:
                        @"#include <metal_stdlib>\nusing namespace metal; struct V { float4 p [[position]]; }; using R = "
                        @"texture2d<float, access::read>; using W = texture2d<float, access::write>; using P = uint2;\n"
                         "float4 slow(float4 v, int n) { float x = v.x; for (int i = 0; i < n; i++) x = fract(x * 1.7 + 0.1); "
                         "return v + x * 1e-9; }\n"
                         "fragment float4 Plain_PS(V i [[stage_in]], texture2d<float> t [[texture(0)]]) { return "
                         "slow(t.read(P(i.p.xy)), 20000) + 1; } fragment float4 PPTAA_PS(V i [[stage_in]], texture2d<float> t "
                         "[[texture(0)]]) { return slow(t.read(P(i.p.xy)), 20000) + 16; }\n"
                         "fragment float4 PPBloomDownsampleAndBlur_PS(V i [[stage_in]], texture2d<float> t [[texture(0)]]) { "
                         "return slow(t.read(P(i.p.xy)), 100) + 256; }\n"
                         "kernel void ClusteredClear(R s [[texture(0)]], W d [[texture(1)]], P p [[thread_position_in_grid]]) { "
                         "d.write(s.read(p) * 2, p); } kernel void ClusteredLighting_1(R s [[texture(0)]], R c [[texture(1)]], W "
                         "d [[texture(7)]], P p [[thread_position_in_grid]]) { d.write(s.read(p) + c.read(p) * 100, p); }"
                                 options:nil
                                   error:&err];
                expect(tl != nil, "the order 5 shaders compile");
                if (!tl) puts(err.description.UTF8String);
                static id<MTLFunction> ff[5];
                static id<MTLRenderPipelineState> rp5[3];
                static id<MTLComputePipelineState> cp5[2];
                static void *cpp5[2];
                NSString *fnames[] = {@"Plain_PS", @"PPTAA_PS", @"PPBloomDownsampleAndBlur_PS", @"ClusteredClear",
                                      @"ClusteredLighting_1"};
                for (int i = 0; i < 5; i++) {
                    ff[i] = [tl newFunctionWithName:fnames[i]];
                    auto *e = (uint8_t *)entry(d.p(), 8, 0x50, H(3 + i));
                    memset(e, 0, 0x50);
                    if (i < 3) {
                        w(e, 0x20, (__bridge void *)ff[i]);
                        auto *pd = [MTLRenderPipelineDescriptor new];
                        pd.vertexFunction = [lib newFunctionWithName:@"v"];
                        pd.fragmentFunction = ff[i];
                        pd.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA32Float;
                        rp5[i] = [dev newRenderPipelineStateWithDescriptor:pd error:&err];
                    } else {
                        cp5[i - 3] = [dev newComputePipelineStateWithFunction:ff[i] error:&err];
                        cpp5[i - 3] = (__bridge void *)cp5[i - 3];
                        w(e, 0, 8u);
                        w(e, 4, 8u);
                        w(e, 8, 1u);
                        w(e, 0x28, (__bridge void *)ff[i]);
                    }
                }
                // which fences are waited for
                static std::mutex waitedHeld;
                static std::vector<std::pair<bool, const void *>> waited; /* lists are encoded on several threads */
                static Class rcls;
                {
                    id<MTL4CommandBuffer> cbx = [dev newCommandBuffer];
                    id<MTL4CommandAllocator> al = [dev newCommandAllocator];
                    [cbx beginCommandBufferWithAllocator:al];
                    auto *rd = [MTL4RenderPassDescriptor new];
                    rd.colorAttachments[0].texture = keep[0];
                    id<MTL4RenderCommandEncoder> x = [cbx renderCommandEncoderWithDescriptor:rd];
                    rcls = object_getClass(x);
                    [x endEncoding];
                    [cbx endCommandBuffer];
                }
                using W2 = void (*)(id, SEL, id, MTLStages);
                static W2 realR, realC;
                SEL sw = @selector(waitForFence:beforeEncoderStages:);
                Method mr = class_getInstanceMethod(rcls, sw), mc = class_getInstanceMethod(kcls, sw);
                realR = (W2)method_getImplementation(mr);
                realC = (W2)method_getImplementation(mc);
                class_replaceMethod(
                    rcls, sw,
                    (IMP) +
                        [](id s, SEL c, id f, MTLStages b) {
                            {
                                std::lock_guard<std::mutex> hold(waitedHeld);
                                waited.push_back({false, (__bridge void *)f});
                            }
                            realR(s, c, f, b);
                        },
                    method_getTypeEncoding(mr));
                class_replaceMethod(
                    kcls, sw,
                    (IMP) +
                        [](id s, SEL c, id f, MTLStages b) {
                            {
                                std::lock_guard<std::mutex> hold(waitedHeld);
                                waited.push_back({true, (__bridge void *)f});
                            }
                            realC(s, c, f, b);
                        },
                    method_getTypeEncoding(mc));
                auto waits = [&](id f) {
                    int n = 0;
                    for (auto &x : waited) n += x.second == (__bridge void *)f;
                    return n;
                };
                auto &aL = blob(0x2c);
                att(aL.p(), false, 1, 3);
                auto &rpL = blob(0x30);
                rpL.w(0, aL.p()).w(0xc, 1).w(0x10, sB.p()).w(0x1c, 1); // like pass B, but it loads
                uint8_t *in = image(0), *A = image(0), *B = image(0), *Hs = image(0), *C = image(0), *D = image(0), *E = image(0);
                std::map<uint8_t *, uint8_t *> fbs;
                for (auto *t : {A, B, Hs, C, D, E}) fbs[t] = fbuf({t});
                auto fillAll = [&](std::vector<uint8_t *> t) {
                    int n = 0;
                    for (auto *x : t) {
                        std::vector<float> v(64 * 32 * 4, float(++n));
                        [(id<MTLTexture>)obj(base(x)) replaceRegion:MTLRegionMake2D(0, 0, 64, 32)
                                                        mipmapLevel:0
                                                          withBytes:v.data()
                                                        bytesPerRow:64 * 16];
                    }
                };
                auto read1 = [&](uint8_t *t) {
                    std::vector<float> v(64 * 32 * 4);
                    [(id<MTLTexture>)obj(base(t)) getBytes:v.data()
                                               bytesPerRow:64 * 16
                                                fromRegion:MTLRegionMake2D(0, 0, 64, 32)
                                               mipmapLevel:0];
                    for (float x : v)
                        if (fabsf(x - v[0]) > 0.01) return -1.f;
                    return roundf(v[0]);
                };
                auto drawTo = [&](Rec &R, int which, uint8_t *from, uint8_t *to, bool load = false) {
                    beginPass(R, load ? rpL.p() : rpB.p(), fbs[to], 0);
                    setTex(R, from, 0, -1);
                    ringBind(R, 0, 6, -1);
                    prepare(R, 3 + which, (__bridge void *)rp5[which]);
                    auto *v = R.add(0x14, 41);
                    w(v, 4, 0);
                    w(v, 8, 0);
                    w(v, 0xc, 64);
                    w(v, 0x10, 32);
                    auto *c = R.add(0x10, 47);
                    w(c, 8, 3u);
                    R.add(1, 18, 1);
                };
                auto copyTo5 = [&](Rec &R, uint8_t *from, uint8_t *to) {
                    auto *c = R.add(0x18, 53);
                    w(c, 8, from);
                    w(c, 0x10, to);
                };
                static std::deque<Rec> kept5;
                static uint64_t at5 = 40000;
                struct Out5 {
                    unsigned dropped, aside, early;
                    bool miss, ran;
                    int asideWaits;
                    std::map<uint8_t *, float> v;
                };
                auto runAll = [&](std::vector<std::pair<const char *, Rec *>> recs5, bool on) {
                    frame();
                    plan.loose = true;
                    plan.tail = on;
                    copiesDropped = copiesAside = clustersEarly = 0;
                    waited.clear();
                    fillAll({in, A, B, Hs, C, D, E});
                    std::vector<List *> ls;
                    for (auto &[name, R] : recs5) {
                        auto *l = listOf(*R);
                        addNamed(l, name);
                        ls.push_back(&named(l));
                    }
                    wait();
                    Out5 o{copiesDropped, copiesAside, clustersEarly, false, true, 0, {}};
                    for (auto *l : ls) {
                        if (l->why) {
                            printf("  %s\n", l->why);
                            o.ran = false;
                        }
                        for (auto &x : l->fresh) addKnown(x.first, x.second);
                        o.asideWaits += waits(l->asideFence);
                    }
                    o.miss = check();
                    [set commit];
                    std::vector<id<MTL4CommandBuffer>> cbs;
                    for (auto *l : ls) cbs.push_back(l->cb);
                    [queue commit:cbs.data() count:cbs.size()];
                    [queue signalEvent:doneEvent value:++at5];
                    o.ran &= [doneEvent waitUntilSignaledValue:at5 timeoutMS:8000];
                    for (auto *t : {A, B, Hs, C, D, E}) o.v[t] = read1(t);
                    return o;
                };
                auto both = [&](std::function<void(Rec &)> fill5, const char *what, unsigned dropped, unsigned asides, bool miss,
                                bool sameA = true) {
                    auto &R = kept5.emplace_back();
                    fill5(R);
                    Out5 was = runAll({{"post-process", &R}}, false), is{};
                    bool same = true;
                    for (int n = 0; n < 3; n++) {
                        is = runAll({{"post-process", &R}}, true);
                        if (!miss)
                            for (auto &[t, v] : was.v)
                                if ((t != B || sameA) && is.v[t] != v) {
                                    same = false;
                                    printf("  %s: %g, not %g\n",
                                           t == A    ? "A"
                                           : t == B  ? "B"
                                           : t == Hs ? "history"
                                           : t == C  ? "C"
                                           : t == D  ? "D"
                                                     : "E",
                                           is.v[t], v);
                                }
                    }
                    printf("  dropped %u, aside %u, waits for it %d, missing %d; E %g, history %g\n", is.dropped, is.aside,
                           is.asideWaits, is.miss, is.v[E], is.v[Hs]);
                    expect(was.ran && is.ran && same && !was.dropped && !was.aside && !was.miss && is.dropped == dropped &&
                               is.aside == asides && is.miss == miss,
                           what);
                    return is;
                };
                auto head = [&](Rec &R, bool load = false) {
                    drawTo(R, 0, in, A);
                    copyTo5(R, A, B);
                    copyTo5(R, B, A);
                    drawTo(R, 1, A, B, load);
                    copyTo5(R, B, Hs);
                };
                Out5 o = both(
                    [&](Rec &R) {
                        head(R);
                        drawTo(R, 2, B, C);
                        drawTo(R, 2, C, D);
                        copyTo5(R, D, B);
                        drawTo(R, 0, B, E);
                    },
                    "BG3's order: both copies go, bloom does not wait for the history copy, the picture is the same", 2, 1,
                    false);
                expect(o.asideWaits == 0 && o.v[Hs] == 18 && o.v[E] == 531, "with the values expected");
                both(
                    [&](Rec &R) {
                        head(R, true);
                        drawTo(R, 2, B, E);
                    },
                    "a pass that loads its target keeps the first copy", 1, 1, false);
                both(
                    [&](Rec &R) {
                        drawTo(R, 0, in, A);
                        copyTo5(R, A, B);
                        copyTo5(R, B, A);
                        drawTo(R, 0, B, D);
                        drawTo(R, 1, A, B);
                        drawTo(R, 0, B, E);
                    },
                    "so does a pass in between, which may read it", 1, 0, false);
                both(
                    [&](Rec &R) {
                        drawTo(R, 0, in, A);
                        copyTo5(R, A, B);
                        drawTo(R, 0, B, E);
                    },
                    "a copy that is read stays", 0, 0, false);
                both(
                    [&](Rec &R) {
                        drawTo(R, 0, in, A);
                        copyTo5(R, A, B);
                    },
                    "and one at the end of the list", 0, 0, false);
                both(
                    [&](Rec &R) {
                        drawTo(R, 0, in, A);
                        copyTo5(R, A, B);
                        copyTo5(R, B, C);
                        copyTo5(R, B, A);
                        drawTo(R, 0, C, E);
                    },
                    "copies that lead elsewhere stay", 0, 0, false);
                o = both(
                    [&](Rec &R) {
                        head(R);
                        drawTo(R, 0, Hs, E);
                    },
                    "a pass that is not bloom waits for the history copy", 2, 1, false);
                expect(o.asideWaits == 1, "by its fence");
                o = both(
                    [&](Rec &R) {
                        head(R);
                        drawTo(R, 2, C, B);
                        drawTo(R, 0, B, E);
                    },
                    "so does one that draws over what is being copied", 2, 1, false);
                expect(o.asideWaits == 1, "by its fence too");
                both(
                    [&](Rec &R) {
                        head(R);
                        drawTo(R, 2, Hs, E);
                    },
                    "bloom that read the history would be a missing wait", 2, 1, true);
                {
                    auto &R = kept5.emplace_back(), &U = kept5.emplace_back();
                    head(R);
                    drawTo(U, 0, Hs, E);
                    Out5 x = runAll({{"post-process", &R}, {"unlit", &U}}, true);
                    expect(x.ran && !x.miss && x.asideWaits == 1 && x.v[E] == 19, "a later list waits for the history copy");
                }
                // the cluster steps
                for (auto *t : {A, B, C, D, E}) w(t, 0x24, 0x100u);
                auto step = [&](Rec &R, int which) {
                    auto *s = R.add(0x10, 24);
                    w(s, 8, H(6 + which));
                    auto *g = R.add(0x20, 49);
                    w(g, 8, &cpp5[which]);
                    w(g, 0x10, 8u);
                    w(g, 0x14, 4u);
                    w(g, 0x18, 1u);
                };
                auto clusters = [&](bool readsAo, bool together, bool on) {
                    auto &G = kept5.emplace_back(), &S = kept5.emplace_back(), &L = kept5.emplace_back();
                    drawTo(G, 0, in, A);
                    drawTo(S, 0, A, B);
                    auto *c = L.add(2, 16, 2);
                    c[1] = 0;
                    setTex(L, readsAo ? B : A, -1, 0);
                    setTex(L, C, -1, 1);
                    step(L, 0);
                    if (!together) {
                        c = L.add(2, 16, 2);
                        c[1] = 1;
                    }
                    setTex(L, B, -1, 0);
                    setTex(L, C, -1, 1);
                    setTex(L, D, -1, 7);
                    step(L, 1);
                    Out5 x = runAll({{"G-buffer", &G}, {"SSAO", &S}, {"lighting", &L}}, on);
                    x.asideWaits = waits(lists[slots.count(listOf(S)) ? 0 : 0].drawFence);
                    for (int i = 0; i < Lists; i++)
                        if (names[i] && !strcmp(names[i], "SSAO") && lists[i].taken == plan.frame)
                            x.asideWaits = waits(lists[i].drawFence);
                    return x;
                };
                Out5 was = clusters(false, false, false), is = clusters(false, false, true), one5 = clusters(false, true, true),
                     no = clusters(true, false, true);
                printf("  %g and %g, %g; steps early %u and %u, %u; missing %d, %d, %d\n", was.v[D], is.v[D], one5.v[D],
                       was.early, is.early, one5.early, is.miss, one5.miss, no.miss);
                expect(was.ran && is.ran && one5.ran && was.v[D] == 403 && is.v[D] == 403 && one5.v[D] == 403,
                       "the cluster steps and the lighting behind them come out the same");
                expect(!was.early && is.early == 1 && one5.early == 1 && !is.miss && !one5.miss && !was.miss,
                       "the cluster steps do not wait for ambient occlusion, the lighting does, in one encoder or two");
                expect(no.miss, "a cluster step that reads what it did not wait for is a missing wait");
                // the last pass
                {
                    frame();
                    List &p = lists[30], &c = lists[31];
                    p.uses = {{base(A), ComputeWrites}};
                    c.uses = {{base(A), DrawReads}};
                    p.usedCompute = true;
                    c.usedCompute = false;
                    p.pre = c.pre = 0;
                    p.index = 30;
                    c.index = 31;
                    const char *n30 = names[30], *n31 = names[31];
                    names[30] = "vt resolve";
                    names[31] = "combine UI";
                    window.encoded = {&p, &c};
                    c.forComputes.reset();
                    bool lacks = lastPass(&c);
                    c.forComputes.set(30);
                    bool has = lastPass(&c);
                    expect(lacks && !has, "the last pass is checked against earlier compute");
                    names[30] = n30;
                    names[31] = n31;
                    p.uses.clear();
                    c.uses.clear();
                    window = {};
                }
                plan.tail = false;
            }
            plan.loose = false;
        }
        // ---- Releasing what is no longer used
        {
            wait();
            event = [dev newSharedEvent];
            value = 0;
            for (int s = 0; s < Frames; s++) slotValue[s] = 0, tickOf[s] = 0;
            for (size_t i = 0; i < Slots; i++)
                known[i].pinned = known[i].key.load() == (__bridge void *)standIn || known[i].key.load() == (__bridge void *)ring;
            static std::atomic<int> freed;
            Class c = objc_allocateClassPair(NSObject.class, "Tell", 0);
            class_addMethod(c, sel_registerName("dealloc"), imp_implementationWithBlock(^(id) { freed++; }), "v@:");
            objc_registerClassPair(c);
            static char tag;
            auto watch = [&](id x) { objc_setAssociatedObject(x, &tag, class_createInstance(c, 0), OBJC_ASSOCIATION_RETAIN); };
            auto settle = [&] {
                dispatch_barrier_sync(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{});
                usleep(30000);
            };
            auto pass = [&](uint32_t ticks) {
                tick += ticks;
                @autoreleasepool {
                    releaseIdle(Slots, 1 << 30);
                }
                settle();
            };
            auto *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                          width:64
                                                                         height:64
                                                                      mipmapped:NO];
            td.usage = MTLTextureUsageShaderRead | MTLTextureUsagePixelFormatView;
            td.storageMode = MTLStorageModePrivate;
            __weak id weak = nil;
            (void)weak;
            const void *tp, *vp, *bp, *hp;
            id<MTLTexture> owned = [dev newTextureWithDescriptor:td];
            @autoreleasepool {
                id<MTLTexture> t = [dev newTextureWithDescriptor:td];
                watch(t);
                id<MTLTexture> v = [t newTextureViewWithPixelFormat:MTLPixelFormatRGBA8Unorm_sRGB];
                id<MTLBuffer> b = [dev newBufferWithLength:4096 options:0];
                watch(b);
                auto *hd = [MTLHeapDescriptor new];
                hd.size = 1 << 20;
                hd.storageMode = MTLStorageModePrivate;
                id<MTLHeap> h = [dev newHeapWithDescriptor:hd];
                watch(h);
                id<MTLBuffer> hb = [h newBufferWithLength:4096 options:MTLResourceStorageModePrivate];
                watch(hb);
                tp = (__bridge void *)t;
                vp = (__bridge void *)v;
                bp = (__bridge void *)b;
                hp = (__bridge void *)hb;
                addKnown(tp, true);
                addKnown(vp, true);
                addKnown(bp, false);
                addKnown(hp, false);
                addKnown((__bridge void *)owned, true);
                [set commit];
            }
            size_t count = knownCount;
            tick += Idle - 1;
            pass(0);
            expect(freed == 0 && knownCount == count, "nothing is released before its time");
            useNow(find(vp));
            useNow(find((__bridge void *)ring));
            tick += 2;
            pass(0);
            expect(!find(tp) && find(vp) && !find(bp) && !find(hp) && freed == 3,
                   "what BG3 freed goes after its time, with its heap; a texture stays while a view of it is used");
            expect(!find((__bridge void *)owned) && owned.width == 64, "what BG3 still owns is only taken out of the set");
            expect(addKnown((__bridge void *)owned, true) && [set containsAllocation:owned],
                   "and comes back when it is used again");
            slotValue[2] = 7;
            tickOf[2] = find(vp)->used;
            pass(Idle + 5);
            expect(find(vp) && freed == 3, "the GPU has not finished a frame that used it: it stays");
            event.signaledValue = 7;
            pass(0);
            expect(!find(vp) && freed == 4 && find((__bridge void *)ring) && find((__bridge void *)standIn),
                   "then it goes; the ring and the stand-in never do");
            expect(holds.size() == set.allocationCount && knownCount == 2, "the set holds just what is known");
            // the table against a plain map, with many keys that come and go; readers' lists stay in step
            std::map<const void *, id> real;
            std::vector<id<MTLBuffer>> pool2;
            for (int i = 0; i < 3000; i++) pool2.push_back([dev newBufferWithLength:256 options:0]);
            srand(5);
            bool same = true;
            for (int round = 0; round < 60; round++) {
                tick += 50;
                for (int i = 0; i < 300; i++) {
                    id<MTLBuffer> b = pool2[rand() % 3000];
                    addKnown((__bridge void *)b, false);
                }
                [set commit];
                releaseIdle(Slots, 1 << 30);
                size_t live = 0, full = 0;
                for (size_t i = 0; i < Slots; i++) {
                    auto *p = known[i].key.load();
                    full += p != nullptr;
                    if (p) {
                        live++;
                        same &= find(p) == &known[i] && (known[i].pinned || tick - known[i].used <= Idle) &&
                                (known[i].pinned || known[i].address == ((id<MTLBuffer>)obj(p)).gpuAddress);
                    }
                }
                same &= live == knownCount && full == occupied;
            }
            expect(same && released > 3000, "the table holds up as things come and go");
            pass(Idle + 1);
            expect(knownCount == 2 && occupied == 2 && set.allocationCount == holds.size(), "and is empty again");
            { // made-up addresses, 60000 at a time: the search stays short however many come and go
                Known *theirs = known;
                const size_t c = knownCount, o = occupied;
                known = new Known[Slots];
                knownCount = occupied = 0;
                std::vector<uintptr_t> keys;
                std::unordered_set<uintptr_t> in;
                uint64_t x = 88172645463325252ull;
                auto next = [&] {
                    for (;;) {
                        x ^= x << 13;
                        x ^= x >> 7;
                        x ^= x << 17;
                        const uintptr_t p = 0x100000000ull + (x & 0xffffffff0ull);
                        if (in.insert(p).second) return p;
                    }
                };
                auto put = [&](uintptr_t p) {
                    const size_t i = placeFor((const void *)p);
                    known[i].address = ~p;
                    known[i].used = uint32_t(p >> 4);
                    known[i].key.store((const void *)p);
                };
                for (int i = 0; i < 60000; i++) keys.push_back(next()), put(keys.back());
                bool right = true;
                for (int i = 0; i < 10000000; i++) {
                    const size_t n = i * 7919ull % keys.size();
                    Known *k = find((const void *)keys[n]);
                    if (!k || k->address != ~keys[n] || k->used != uint32_t(keys[n] >> 4)) {
                        right = false;
                        break;
                    }
                    forget(k);
                    in.erase(keys[n]);
                    keys[n] = next();
                    put(keys[n]);
                }
                size_t longest = 0, run = 0;
                for (size_t i = 0; i < 2 * Slots; i++) {
                    run = known[i & (Slots - 1)].key.load() ? run + 1 : 0;
                    longest = std::max(longest, run);
                }
                for (auto p : keys) {
                    Known *k = find((const void *)p);
                    right &= k && k->address == ~p;
                }
                printf("  10 million came and went: %zu known, at most %zu in a row\n", knownCount, longest);
                expect(right && knownCount == 60000 && occupied == 60000 && longest < 2000,
                       "a full table that never rests finds everything, and stays quick");
                delete[] known;
                known = theirs;
                knownCount = c;
                occupied = o;
            }
            { // the limit of a wait: a GPU that gets on is waited for; one that stands still is not
                id<MTLSharedEvent> e = [dev newSharedEvent];
                dispatch_async(dispatch_get_global_queue(0, 0), ^{
                  for (int i = 1; i <= 8; i++) usleep(100000), e.signaledValue = i;
                });
                uint64_t t = awakeMs();
                expect(gpuReached(e, 8, 300) && awakeMs() - t > 600, "a wait goes on past its limit while the GPU gets on");
                t = awakeMs();
                expect(!gpuReached(e, 9, 300) && awakeMs() - t >= 300 && awakeMs() - t < 1500,
                       "and ends at its limit when it does not");
            }
            // the made-up frame again, everything released before it: tables must not keep what is gone
            auto held = [&](List &l) {
                int n = 0;
                for (auto &x : l.heldT)
                    for (auto &h : x) n += h.p && (!find(h.p) || find(h.p)->address != h.id);
                return n;
            };
            int stale = 0;
            bool drawn = true;
            for (int n = 0; n < 6; n++) {
                pass(Idle + 1);
                plan.frame++;
                bornIn = plan.frame;
                id<MTL4CommandBuffer> two[2];
                for (int i = 0; i < 2; i++) {
                    List &l = lists[9 + i];
                    l.pre = 0;
                    l.rcb = rcbs[i];
                    l.encode();
                    two[i] = l.cb;
                    drawn &= !l.why && !l.fresh.empty();
                    for (auto &x : l.fresh) addKnown(x.first, x.second);
                }
                [set commit];
                stale += held(lists[9]) + held(lists[10]);
                MTL4CommitOptions *o = [MTL4CommitOptions new];
                static bool wrong;
                [o addFeedbackHandler:^(id<MTL4CommitFeedback> b) {
                  if (b.error) wrong = true;
                }];
                [queue commit:two count:2 options:o];
                [queue signalEvent:doneEvent value:1000 + n];
                drawn &= [doneEvent waitUntilSignaledValue:1000 + n timeoutMS:5000];
                settle();
                drawn &= !wrong;
            }
            expect(!stale, "no table holds what was released");
            { // a binding from an earlier encoding is gone from the next one, though nothing was released
                frame();
                add(16, listOf(R2));
                wait();
                auto count = [&] {
                    int n = 0;
                    for (auto &x : lists[16].heldT)
                        for (auto &h : x) n += h.p != nullptr;
                    return n;
                };
                int first = count();
                frame();
                add(16, listOf(none));
                wait();
                frame();
                add(16, listOf(none));
                wait();
                int second = count();
                frame();
                add(16, listOf(R2));
                wait();
                tick += 9;
                frame();
                add(16, listOf(none));
                wait();
                second += count();
                expect(first > 2 && second == 0, "a table keeps nothing that the list no longer binds");
            }
            expect(drawn, "frames still draw after everything was released before each");
        }
        { // ---- Whole frames: BG3's render frames, views and stages, made up, through viewFinish(), closeWindow() and BG3's
          // commit
            static std::string said;
            onFatal = [](const char *x) {
                if (said.empty()) said = x;
            };
            static int finished;
            stubs[0x1065512d4] = (void *)+[](void *, bool) {};
            stubs[0x105f7d304] = (void *)+[](void *) { finished++; };
            static void *noBatch;
            stubs[0x108ac8048] = &noBatch;
            static void *batches[17];
            auto &viewVT = blob(0x80), &otherVT = blob(0x80);
            for (auto *v : {&viewVT, &otherVT}) v->w(0x70, (void *)+[](const void *) { return 1; });
            viewVT.w(0x28, (void *)viewFinish);
            otherVT.w(0x28, (void *)nop);
            auto put90 = [&](uint8_t *to, Rec *R) { memcpy(to, listOf(R ? *R : none, R != nullptr), 0x90); };
            auto recorded = [](const uint8_t *rcb) { return rcb[0x81] != 0; };
            auto stage = [&](uintptr_t vt, Rec *R, Rec *second = nullptr) {
                auto &s = blob(0x4400);
                s.w(0, vt + 0x10);
                s.p()[0x18] = 1;
                if (vt == 0x10885dbf8) {
                    put90(s.p() + 0x2160, R);
                    put90(s.p() + 0x4280, second);
                } else
                    put90(s.p() + 0x30, R);
                return s.p();
            };
            auto view = [&](std::vector<uint8_t *> stages, Rec *own, Blob &vt) {
                auto &v = blob(0x2200);
                auto &list = blob(8 * stages.size() + 8);
                for (size_t i = 0; i < stages.size(); i++) list.w(8 * i, stages[i]), w(stages[i], 8, v.p());
                v.w(0, vt.p()).w(0x20, list.p()).w(0x2c, int(stages.size())).w(0x38, batches);
                v.p()[0x2158] = 1;
                put90(v.p() + 0x50, own);
                v.p()[0x2150] = own != nullptr;
                return v.p();
            };
            auto renderFrame = [&](int type, std::vector<uint8_t *> views) {
                auto &f = blob(0x4400);
                auto &list = blob(8 * views.size() + 8);
                for (size_t i = 0; i < views.size(); i++) list.w(8 * i, views[i]), w(views[i], 8, f.p());
                f.w(0x38, type).w(0x42f0, list.p()).w(0x42fc, int(views.size()));
                f.p()[0x4300] = 1;
                return f.p();
            };
            static Rec UI, Lit;
            setTex(UI, color, 3, 0);
            setTex(UI, depth, 4, -1);
            setTex(UI, copied, 5, -1);
            {
                auto *c = UI.add(0x20, 38);
                w(c, 8, H(0));
                bind(c + 0x10, -1, 2, -1);
            }
            beginPass(UI, rpB.p(), fB, 0);
            ringBind(UI, 0, 6, -1);
            prepare(UI, 1, nullptr);
            {
                auto *c = UI.add(0x18, 21);
                w(c, 8, uint64_t(9));
            }
            {
                auto *c = UI.add(0xc, 46);
                w(c, 8, 3u);
            }
            UI.add(1, 18, 1);
            beginPass(Lit, rpB.p(), fB, 0);
            Lit.add(1, 18, 1); // one draw; a pass without one
            constexpr uintptr_t Deferred = 0x10885dbf8, LocalLights = 0x108869ec8, Alpha = 0x10885b118, GameUI = 0x108867908,
                                CombineUI = 0x10885ce98;
            static id<MTLCommandBuffer> bg3;
            id<MTLCommandQueue> other3 = [dev newCommandQueue];
            committed = [dev newSharedEvent];
            committedValue = 0;
            for (int f = 0; f < Frames; f++)
                if (!firstAlloc[f]) firstAlloc[f] = [dev newCommandAllocator], firstBuffer[f] = [dev newCommandBuffer];
            auto begin = [&] {
                bg3 = [q3 commandBuffer];
                r.w(0x28, (__bridge void *)bg3);
                said.clear();
                finished = 0;
            };
            auto end = [&] {
                [bg3 commit];
                bool ok = [event waitUntilSignaledValue:value timeoutMS:5000];
                [bg3 waitUntilCompleted];
                return ok && !bg3.error;
            };
            auto order = [&](std::vector<const char *> want) {
                if (want.size() != window.encoded.size()) return false;
                for (size_t i = 0; i < want.size(); i++)
                    if (strcmp(names[window.encoded[i]->index], want[i])) return false;
                return true;
            };
            for (int i : {9, 10})
                lists[i].vt = nil, ready(lists[i], i); // the first tests gave these two one frame's buffers only
            begin();
            frameQueue = (__bridge void *)q3;
            hookMetal3(object_getClass(bg3));
            isSetUp = true;
            failed = false;
            frameOpen = false;
            mainRenderer = r.p();
            renderThread = pthread_self();
            plan.together = plan.early = plan.loose = plan.tail = true; // the order the game runs with
            planNext();
            expect(plan.active.load(),
                   "the first frame after setup is planned as ours");
            // the main frame: a view ahead of the 3D view, then the 3D view with local light shadows, and a last stage that asks
            // for no drawable
            auto scene = [&](Rec *lights) {
                return view(
                    {stage(Deferred, &R1, nullptr), stage(LocalLights, lights), stage(Alpha, &none), stage(CombineUI, &none)},
                    &none, viewVT);
            };
            auto ahead = [&] { return view({stage(GameUI, &UI)}, &none, viewVT); };
            for (int n = 0; n < 2; n++) {
                begin();
                auto *v0 = ahead(), *v1 = scene(&Lit);
                auto *f = renderFrame(0, {v0, v1});
                int had = oursFrames;
                viewFinish(v0);
                if (!said.empty()) printf("  %s\n", said.c_str());
                bool right = order({"view", "game UI", "first view", names[9], "local light shadows", "alpha", "combine UI"}) &&
                             window.encoded[3] == &lists[9] && window.encoded[1]->view == 0 && window.encoded[4]->view == 1;
                bool empty = !recorded(v0 + 0x50) && !recorded(v1 + 0x50);
                for (auto *v : {v0, v1})
                    for (int i = 0; i < at<int>(v, 0x2c); i++) {
                        auto *s = at<uint8_t *const *>(v, 0x20)[i];
                        empty &= !recorded(s + 0x30) && !recorded(s + 0x2160);
                    }
                viewFinish(v1);
                bool done = end();
                if (!n) {
                    expect(said.empty() && window.ours && plan.view == v1 && window.frame == f,
                           "a frame with a view ahead of the 3D view is ours");
                    expect(right, "every view's lists are taken in BG3's order, local light shadows among them");
                    expect(empty && finished == 2, "BG3 then finishes each view itself, and finds every list empty");
                } else
                    expect(done && said.empty() && oursFrames == had + 1,
                           "the frames run on the GPU, and BG3's frame buffer carried no work of its own");
            }
            {
                begin();
                auto *v = scene(&none);
                renderFrame(0, {v});
                combineList = 9; /* the slot that drew an earlier frame's final image now belongs to another list */
                viewFinish(v);
                expect(window.ours && combineList == -1 && lists[9].taken == plan.frame,
                       "a list in the slot of an earlier final image does not pass for one");
                viewFinish(v);
                end();
            }
            // a frame without a 3D view: a menu or a loading screen
            {
                int had = oursFrames;
                begin();
                auto *v = view({stage(GameUI, &UI), stage(CombineUI, &none)}, nullptr, viewVT);
                renderFrame(0, {v});
                viewFinish(v);
                bool ours = said.empty() && window.ours && !plan.view && order({"game UI", "combine UI"});
                expect(end() && ours && oursFrames == had + 1, "a frame without a 3D view is ours as well");
            }
            // an offscreen frame ahead of the main frame, both in one frame buffer of BG3's
            {
                int had = oursFrames;
                uint32_t scenes = plan.scene, frames = plan.frame;
                begin();
                auto *off = view({stage(Deferred, &R1, nullptr), stage(Alpha, &none)}, nullptr, viewVT);
                renderFrame(2, {off});
                auto *v0 = ahead(), *v1 = scene(&none);
                renderFrame(0, {v0, v1});
                viewFinish(off);
                bool first = said.empty() && window.ours && !plan.main && plan.view == off && window.encoded.size() == 2;
                int slot = plan.slot;
                viewFinish(v0);
                bool second = said.empty() && window.ours && plan.main && plan.view == v1 && plan.slot != slot &&
                              window.encoded.size() == 7;
                viewFinish(v1);
                expect(end() && first && second && oursFrames == had + 2 && plan.scene == scenes + 1 && plan.frame == frames + 2,
                       "an offscreen frame and the main frame are a window each, in BG3's order, and only the main one counts "
                       "for MetalFX");
            }
            // a view of a class this build has not seen
            {
                begin();
                auto *v0 = ahead(), *v1 = view({stage(GameUI, &none)}, nullptr, otherVT);
                renderFrame(0, {v0, v1});
                viewFinish(v0);
                expect(strstr(said.c_str(), "a view that this build does not know"),
                       "a view that finishes some other way is an error");
                end();
                failed = false;
                if (!plan.active.load()) planNext();
            }
            // no image to draw to: the last list asks for the drawable and gets none
            {
                static Rec X;
                if (!X.n) {
                    static uint8_t noDrawable[0x4400];
                    static void *vt[16];
                    vt[8] = (void *)nop;
                    memcpy(noDrawable, &(void *const &)*new void *(vt), 8);
                    auto *c = X.add(0x10, 66);
                    w(c, 8, (void *)noDrawable);
                }
                int had = oursFrames, theirs = bg3Frames;
                begin();
                auto *v = view({stage(Deferred, &R1, nullptr), stage(CombineUI, &X)}, &none, viewVT);
                renderFrame(0, {v});
                viewFinish(v);
                auto *combine = at<uint8_t *const *>(v, 0x20)[1] + 0x30;
                bool ours = said.empty() && window.ours && !recorded(combine) && window.encoded.size() == 2;
                expect(end() && ours && oursFrames == had + 1 && bg3Frames == theirs,
                       "a frame without an image to draw to stays ours, without its last pass");
            }
            { // the sequence of the game: BG3 commits its frame buffer after every offscreen frame, then comes the main frame
                int had = oursFrames;
                bool fine = true;
                for (int n = 0; n < 8; n++) {
                    for (int k = 0; k < 3; k++) {
                        begin();
                        auto *off = view({stage(Deferred, &R1, nullptr), stage(Alpha, &none)}, nullptr, viewVT);
                        renderFrame(2, {off});
                        viewFinish(off);
                        fine &= said.empty() && window.ours && !plan.main;
                        fine &= end();
                    }
                    begin();
                    auto *v0 = ahead(), *v1 = scene(&none);
                    renderFrame(0, {v0, v1});
                    viewFinish(v0);
                    viewFinish(v1);
                    fine &= said.empty() && window.ours && plan.main;
                    fine &= end();
                }
                expect(fine && oursFrames - had == 32,
                       "offscreen frames, each with a commit of its own, and main frames are all ours");
            }
            { // work that BG3 has already ended, ahead of the first view
                id<MTLBuffer> x = [dev newBufferWithLength:4096 options:MTLResourceStorageModePrivate];
                begin();
                id<MTLBlitCommandEncoder> e = [bg3 blitCommandEncoder];
                [e fillBuffer:x range:NSMakeRange(0, 4096) value:7];
                [e endEncoding];
                auto *v = scene(&none);
                renderFrame(0, {v});
                viewFinish(v);
                bool waits = window.ours && !window.alone;
                bool ok = end();
                expect(waits && ok, "our frame waits for what BG3 encoded ahead of it, also when that encoder is closed");
                begin();
                v = scene(&none);
                renderFrame(0, {v});
                viewFinish(v);
                waits = window.alone;
                ok = end();
                expect(waits && ok, "and does not wait when there is nothing");
            }
            { // a view behind the one with the final image
                static Rec X2;
                if (!X2.n) {
                    static uint8_t noD[0x4400];
                    static void *vt[16];
                    vt[8] = (void *)nop;
                    memcpy(noD, &(void *const &)*new void *(vt), 8);
                    auto *c = X2.add(0x10, 66);
                    w(c, 8, (void *)noD);
                }
                begin();
                auto *v0 = view({stage(GameUI, &UI), stage(CombineUI, &X2)}, &none, viewVT);
                auto *v1 = scene(&none);
                renderFrame(0, {v0, v1});
                viewFinish(v0);
                expect(said.empty() && window.ours, "a view behind the final image that draws nothing is no error");
                viewFinish(v1);
                end();
                said.clear();
                begin();
                v0 = view({stage(GameUI, &UI), stage(CombineUI, &X2)}, &none, viewVT);
                v1 = scene(&Lit);
                renderFrame(0, {v0, v1});
                viewFinish(v0);
                expect(said.find("behind the final image") != said.npos, "one that draws is");
                viewFinish(v1);
                end();
                said.clear();
            }
            { // what the workers assume from BG3's flags, and an earlier list of the frame changes
                auto bytes = [&](id<MTLTexture> x, int z) {
                    id<MTLBuffer> to = [dev newBufferWithLength:64 * 32 * 4 options:0];
                    id<MTLCommandBuffer> b = [other3 commandBuffer];
                    id<MTLBlitCommandEncoder> e = [b blitCommandEncoder];
                    [e copyFromTexture:x
                                     sourceSlice:0
                                     sourceLevel:0
                                    sourceOrigin:{0, 0, NSUInteger(z)}
                                      sourceSize:{64, 32, 1}
                                        toBuffer:to
                               destinationOffset:0
                          destinationBytesPerRow:256
                        destinationBytesPerImage:8192];
                    [e endEncoding];
                    [b commit];
                    [b waitUntilCompleted];
                    return ((uint32_t *)to.contents)[700];
                };
                auto two = [&](Rec *a, Rec *b) {
                    begin();
                    auto *v = view({stage(LocalLights, a), stage(Alpha, b), stage(CombineUI, &none)}, nullptr, viewVT);
                    renderFrame(0, {v});
                    viewFinish(v);
                };
                int had = again;
                two(&Lit, &Lit);
                expect(end() && said.empty() && again == had, "two lists that draw to one target: nothing to encode again");
                last[0x58] = 1;
                two(&Lit, &Lit);
                auto &p0 = window.encoded[0]->passes, &p1 = window.encoded[1]->passes;
                bool loads = p0.size() == 1 && p1.size() == 1 && p0[0].color[0].load == MTLLoadActionClear &&
                             p1[0].color[0].load != MTLLoadActionClear;
                if (!said.empty()) printf("  %s\n", said.c_str());
                expect(end() && said.empty() && window.ours && loads && again == had + 1 && !last[0x58],
                       "a new target is cleared by the first list only: the second is encoded again, and the frame is ours");
                static Rec Mark;
                {
                    auto *c = Mark.add(0x30, PendingColorClear);
                    w(c, 8, color);
                    for (int i = 0; i < 4; i++) w(c, 0x20 + 4 * i, i == 1 || i == 3 ? 1.f : 0.f);
                }
                had = again;
                two(&Mark, &UI);
                bool fine = end() && said.empty() && window.ours;
                if (!said.empty()) printf("  %s\n", said.c_str());
                const uint32_t green = bytes(obj(at<void *>(color, 0x38)), 0);
                printf("  %08x, encoded again %d\n", green, again - had);
                expect(fine && again == had && !color[0x58] && green == 0xff00ff00,
                       "a texture that an earlier list marks for a clear, and a later one samples, is cleared as BG3 does");
                auto four = [&](Rec *a, Rec *b, Rec *c, Rec *d) {
                    begin();
                    auto *v = view({stage(LocalLights, a), stage(Alpha, b), stage(GameUI, c), stage(Deferred, &R1, d),
                                    stage(CombineUI, &none)},
                                   nullptr, viewVT);
                    renderFrame(0, {v});
                    viewFinish(v);
                    bool ok = end() && said.empty() && window.ours;
                    if (!said.empty()) printf("  %s\n", said.c_str());
                    return ok;
                };
                bool f1 = four(&Mark, &UI, &Mark, &UI);
                last[0x58] = 1;
                bool f2 = four(&Mark, &UI, &Lit, &Lit);
                last[0x58] = 1;
                had = again;
                bool f3 = four(&Lit, &Lit, &Lit, &Lit);
                expect(f1 && f2 && f3 && again > had + 1, "several lists of one frame can be out of date at once");
                printf("  %d encoded again\n", again - had);
                {
                    static Rec Last;
                    static uint8_t frame2[0x4400];
                    static CAMetalLayer *layer;
                    if (!Last.n) {
                        static void *vt[16];
                        vt[8] = (void *)nop;
                        memcpy(frame2, &(void *const &)*new void *(vt), 8);
                        auto *c = Last.add(0x10, 66);
                        w(c, 8, (void *)frame2);
                        setTex(Last, color, 3, 0);
                        layer = [CAMetalLayer layer];
                        layer.device = dev;
                        layer.drawableSize = CGSizeMake(64, 32);
                    }
                    auto shown = [&](bool image) {
                        @autoreleasepool {
                            id<CAMetalDrawable> x = image ? [layer nextDrawable] : nil;
                            w(frame2, 0x43d8, (__bridge void *)x);
                            begin();
                            auto *v = view({stage(LocalLights, &Mark), stage(CombineUI, &Last)}, nullptr, viewVT);
                            renderFrame(0, {v});
                            viewFinish(v);
                            bool ok = end() && said.empty() && window.ours && (!image || x);
                            if (!said.empty()) printf("  %s\n", said.c_str());
                            return ok;
                        }
                    };
                    bool without = shown(false);
                    {
                        id<MTLCommandBuffer> b = [other3 commandBuffer];
                        auto *rd = [MTLRenderPassDescriptor new];
                        rd.colorAttachments[0].texture = obj(at<void *>(color, 0x38));
                        rd.colorAttachments[0].loadAction = MTLLoadActionClear;
                        rd.colorAttachments[0].storeAction = MTLStoreActionStore;
                        rd.colorAttachments[0].clearColor = {0, 0, 1, 1};
                        [[b renderCommandEncoderWithDescriptor:rd] endEncoding];
                        [b commit];
                        [b waitUntilCompleted];
                    }
                    bool with = shown(true);
                    uint32_t now = bytes(obj(at<void *>(color, 0x38)), 0);
                    expect(without && with && now == 0xff00ff00,
                           "the last list can be the first to sample a marked texture: it is cleared ahead of that list");
                }
                uint8_t save[0x80];
                memcpy(save, copied, 0x80);
                auto *td = [MTLTextureDescriptor new];
                td.textureType = MTLTextureType3D;
                td.pixelFormat = MTLPixelFormatRGBA8Unorm;
                td.width = 64;
                td.height = 32;
                td.depth = 4;
                td.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
                td.storageMode = MTLStorageModePrivate;
                id<MTLTexture> volume = [dev newTextureWithDescriptor:td];
                keep.push_back(volume);
                w(copied, 0x38, (__bridge void *)volume);
                w(copied, 0x18, 4);
                copied[0x28] = 2;
                copied[0x58] = 1;
                for (int i = 0; i < 4; i++) w(copied, 0x60 + 4 * i, i == 0 || i == 3 ? 1.f : 0.f);
                two(&UI, &none);
                fine = end() && said.empty() && window.ours && !copied[0x58];
                if (!said.empty()) printf("  %s\n", said.c_str());
                bool all = true;
                for (int z = 0; z < 4; z++) all &= bytes(volume, z) == 0xff0000ff;
                memcpy(copied, save, 0x80);
                expect(fine && all, "a 3D texture that waits for its clear is cleared in every slice when it is sampled");
                said.clear();
            }
            { // ---- an error switches to Metal 3 and never ends the game
                auto anew = [&] {
                    broken = resting = given = cooled = false;
                    failed = false;
                    said.clear();
                    plan.active.store(false);
                    planNext();
                };
                auto blitTo = [&](id<MTLBuffer> x, uint8_t v) {
                    id<MTLBlitCommandEncoder> e = [bg3 blitCommandEncoder];
                    [e fillBuffer:x range:NSMakeRange(0, x.length) value:v];
                    [e endEncoding];
                };
                auto wrongIn = [](id<MTLBuffer> x, uint8_t v) {
                    int n = 0;
                    for (size_t i = 0; i < x.length; i++) n += ((uint8_t *)x.contents)[i] != v;
                    return n;
                };
                id<MTLBuffer> x = [dev newBufferWithLength:4096 options:0];
                auto theirs = [&](uint8_t v) {
                    begin();
                    auto *w = scene(&Lit);
                    renderFrame(0, {w});
                    viewFinish(w);
                    bool left = !window.ours && recorded(at<uint8_t *const *>(w, 0x20)[1] + 0x30);
                    blitTo(x, v);
                    return left;
                };
                static int stops, starts, told, asks;
                fxStopped = [] { stops++; };
                fxStartup = [] { starts++; };
                rendererStopped = [] { told++; };
                rendererRelease = [] { return ++asks > 2; };
                failsOver = true;
                int had = oursFrames;
                begin();
                auto *v0 = ahead(), *v1 = view({stage(GameUI, &none)}, nullptr, otherVT);
                renderFrame(0, {v0, v1});
                viewFinish(v0);
                bool left = broken && !window.ours && recorded(at<uint8_t *const *>(v0, 0x20)[0] + 0x30);
                blitTo(x, 5);
                [bg3 commit];
                [bg3 waitUntilCompleted];
                expect(left && !bg3.error && !wrongIn(x, 5) && !plan.active.load() && oursFrames == had,
                       "an error before the hand-over: the frame is BG3's, with every list still there, and no more of ours are "
                       "planned");
                expect(
                    stops == 1 && starts == 1,
                    "MetalFX is told once that the renderer stopped; the saved settings are looked at as a frame of ours opens");
                std::string first = said;
                said.clear();
                bool all = true;
                for (int n = 0; n < 4; n++) {
                    all &= theirs(uint8_t(10 + n));
                    [bg3 commit];
                    [bg3 waitUntilCompleted];
                    all &= !bg3.error && !wrongIn(x, uint8_t(10 + n));
                    usleep(20000);
                }
                expect(all && resting && given && cooled && said.empty() && !first.empty() && oursFrames == had &&
                           handed.signaledValue == handedValue,
                       "from the next frame on BG3 draws, our queue has ended its work, what we held is gone, and nothing more "
                       "is said");
                expect(stops == 1 && starts == 1, "neither happens again on Metal 3");
                expect(told == 1 && asks == 3, "the features are told once, and BG3 gets its queue back once they have let go");
                // the last pass fails, when the rest of the frame is already on the GPU
                anew();
                static Rec Last2;
                static uint8_t frame3[0x4400];
                static CAMetalLayer *layer2;
                {
                    static void *vt[16];
                    vt[8] = (void *)nop;
                    memcpy(frame3, &(void *const &)*new void *(vt), 8);
                    auto *c = Last2.add(0x10, 66);
                    w(c, 8, (void *)frame3);
                    setTex(Last2, color, 3, 0);
                    layer2 = [CAMetalLayer layer];
                    layer2.device = dev;
                    layer2.drawableSize = CGSizeMake(64, 32);
                }
                @autoreleasepool {
                    id<CAMetalDrawable> image = [layer2 nextDrawable];
                    w(frame3, 0x43d8, (__bridge void *)image);
                    begin();
                    auto *v = view({stage(LocalLights, &Lit), stage(CombineUI, &Last2)}, nullptr, viewVT);
                    at<uint8_t *const *>(v, 0x20)[1][0x30 + Layout::Immediate] = 1;
                    renderFrame(0, {v});
                    const uint64_t was = value;
                    viewFinish(v);
                    printf("  %s\n", said.c_str());
                    bool part = value == was + 2 && !window.ours && broken;
                    blitTo(x, 77);
                    [bg3 commit];
                    for (int i = 0; i < 300 && bg3.status < MTLCommandBufferStatusCompleted; i++) usleep(10000);
                    expect(part && bg3.status == MTLCommandBufferStatusCompleted && !wrongIn(x, 77),
                           "an error in the last pass, after our first commit: BG3's frame buffer does not wait for ever");
                }
                all = theirs(20);
                [bg3 commit];
                [bg3 waitUntilCompleted];
                expect(all && given && !wrongIn(x, 20), "and the next frame is BG3's");
                // the GPU reports an error on a thread of its own, in the middle of a frame
                anew();
                had = oursFrames;
                begin();
                {
                    auto *v = scene(&none);
                    renderFrame(0, {v});
                    std::thread([] { fatal("GPU error: made up"); }).join();
                    viewFinish(v);
                }
                blitTo(x, 30);
                [bg3 commit];
                [bg3 waitUntilCompleted];
                all = theirs(31);
                [bg3 commit];
                [bg3 waitUntilCompleted];
                expect(all && given && oursFrames == had && !wrongIn(x, 31), "so does an error from another thread");
                // our queue hangs: Metal 3 goes on after 5 s
                anew();
                {
                    id<MTLSharedEvent> stuck = [dev newSharedEvent];
                    [queue waitForEvent:stuck value:1];
                    begin();
                    {
                        auto *v = scene(&none);
                        renderFrame(0, {v});
                        viewFinish(v);
                    }
                    [bg3 commit];
                    id<MTLCommandBuffer> held = bg3;
                    fatal("made up");
                    const double t0 = CACurrentMediaTime();
                    all = theirs(40);
                    const double stall = CACurrentMediaTime() - t0;
                    id<MTLCommandBuffer> behind = [q3 commandBuffer];
                    [behind encodeWaitForEvent:handed value:handedValue];
                    const double t = CACurrentMediaTime();
                    [behind commit];
                    [behind waitUntilCompleted];
                    const double took = CACurrentMediaTime() - t;
                    [bg3 commit];
                    [bg3 waitUntilCompleted];
                    theirs(41);
                    [bg3 commit];
                    [bg3 waitUntilCompleted];
                    expect(all && took > 3 && took < 4.9 && !behind.error && !bg3.error && !wrongIn(x, 41),
                           "a wait on our queue that never ends holds Metal 3 back for less than the 5 seconds after which its "
                           "command buffer would fail");
                    printf("  waited %.2f s, the frame took %.3f s; all %d cooled %d wrong %d\n", took, stall, all, cooled,
                           wrongIn(x, 41));
                    stuck.signaledValue = 1;
                    [held waitUntilCompleted];
                    for (int i = 0; i < 200 && event.signaledValue < value; i++) usleep(10000);
                    theirs(42);
                    [bg3 commit];
                    [bg3 waitUntilCompleted];
                    expect(cooled, "and what we held goes when the GPU is done");
                }
                failsOver = false;
                said.clear();
                fxStopped = fxStartup = nullptr;
                rendererStopped = nullptr;
                rendererRelease = nullptr;
            }
            { // BG3 asks for a shortest time on screen with VSync or a frame rate limit: the image keeps it
                {
                    bool all = true;
                    for (int i = 0; i < 2; i++) {
                        LeftOver *l = [LeftOver new];
                        id<MTLCommandBuffer> b = [q3 commandBuffer];
                        if (i)
                            presentNow(b, @selector(presentDrawable:afterMinimumDuration:), (id<MTLDrawable>)l, .01);
                        else
                            presentPlainNow(b, @selector(presentDrawable:), (id<MTLDrawable>)l);
                        all &= l->shown == 0;
                        [b commit];
                        [b waitUntilCompleted];
                        for (int k = 0; k < 100 && !l->shown; k++) usleep(2000);
                        all &= l->shown == 1;
                    }
                    expect(all, "a stand-in that BG3 drew on Metal 3 is shown once, when its buffer is done");
                }
                FakeImage *f = [FakeImage new];
                id<MTLCommandBuffer> b = [q3 commandBuffer];
                ourDrawable = (__bridge void *)f;
                presentNow(b, @selector(presentDrawable:afterMinimumDuration:), (id<MTLDrawable>)f, 1 / 61.0);
                expect(f->timed == 1 && !f->plain && f->least == 1 / 61.0 && !ourDrawable,
                       "an image of ours keeps the shortest time on screen that BG3 asks for");
                ourDrawable = (__bridge void *)f;
                presentPlainNow(b, @selector(presentDrawable:), (id<MTLDrawable>)f);
                expect(f->plain == 1 && f->timed == 1 && !ourDrawable, "and is shown at once when BG3 asks for none");
                static double passed;
                passed = -1;
                IMP was = presentOriginal;
                const bool rested = resting;
                resting = false;
                presentOriginal = (IMP) + [](id, SEL, id, CFTimeInterval t) { passed = t; };
                presentNow(b, @selector(presentDrawable:afterMinimumDuration:), (id<MTLDrawable>)f, 1 / 61.0);
                presentOriginal = was;
                resting = rested;
                expect(passed == 1 / 61.0, "so does an image that BG3 drew");
            }
            { // Snap to Native FPS and the screen's own rate, in our present call. ProMotion: 120 Hz, steps of 1/240 s, down to
              // 24 Hz
                static BG3MFXScreenTiming screen;
                static bool snap;
                static uint8_t g[0x100];
                static uint8_t *settings = g;
                stubs[0x108af4118] = &settings;
                screenNow = +[] { return screen; };
                snapNow = +[] { return snap; };
                const BG3MFXScreenTiming proMotion{1 / 120.0, 1 / 24.0, 1 / 240.0}, fixed60{1 / 60.0, 1 / 60.0, 0};
                w(g, 0x18, int32_t(120));
                w(g, 0x1c, int32_t(1));
                auto shown = [&](BG3MFXScreenTiming s, bool on, int cap, int rate) {
                    screen = s;
                    snap = on;
                    g[0x5b] = cap > 0;
                    w(g, 0x5c, uint16_t(cap));
                    w(g, 0x18, int32_t(rate));
                    FakeImage *f = [FakeImage new];
                    ourDrawable = (__bridge void *)f;
                    presentNow([q3 commandBuffer], @selector(presentDrawable:afterMinimumDuration:), (id<MTLDrawable>)f,
                               1.0 / (rate + 1));
                    return f->plain ? 0.0 : f->least;
                };
                auto near = [](double a, double b) { return fabs(a - b) < 1e-6; };
                expect(near(shown(proMotion, true, 60, 120), 1 / 60.0 - 1 / 480.0) &&
                           near(shown(proMotion, true, 40, 120), 1 / 40.0 - 1 / 480.0) &&
                           near(shown(proMotion, true, 30, 120), 1 / 30.0 - 1 / 480.0),
                       "Snap: 60, 40 and 30 fps on ProMotion are half a step under their interval");
                expect(shown(proMotion, true, 120, 120) == 0, "Snap: no minimum at the screen's highest rate");
                expect(near(shown(fixed60, true, 30, 60), 1 / 30.0 - 1 / 120.0) && shown(fixed60, true, 60, 60) == 0,
                       "Snap on a fixed 60 Hz screen");
                expect(near(shown(proMotion, false, 60, 120), 1 / 60.0 - 1 / 480.0) && shown(proMotion, false, 120, 120) == 0,
                       "without Snap a cap that the screen shows evenly is paced the same");
                expect(near(shown(proMotion, false, 65, 120), 1 / 121.0) && near(shown(proMotion, false, 112, 120), 1 / 121.0) &&
                           near(shown(proMotion, true, 0, 120), 1 / 121.0),
                       "without Snap at 65 or 112, or without a cap, BG3's minimum stays");
                expect(near(shown(proMotion, false, 0, 60), 1 / 121.0),
                       "a refresh rate setting of another mode gives way to the screen's own");
                expect(near(shown({}, true, 40, 120), 1 / 40.0 - 1 / 240.0) && near(shown({}, false, 40, 120), 1 / 121.0),
                       "an unknown screen: BG3's refresh rate setting stands in");
                {
                    screen = proMotion;
                    snap = true;
                    g[0x5b] = 1;
                    w(g, 0x5c, uint16_t(60));
                    FakeImage *f = [FakeImage new];
                    ourDrawable = (__bridge void *)f;
                    presentPlainNow([q3 commandBuffer], @selector(presentDrawable:), (id<MTLDrawable>)f);
                    expect(f->plain == 1 && !f->timed, "VSync off: no minimum, with Snap as well");
                    standInDrawable = (id<MTLDrawable>)f;
                    ourDrawable = (__bridge void *)f;
                    presentNow([q3 commandBuffer], @selector(presentDrawable:afterMinimumDuration:), (id<MTLDrawable>)f,
                               1 / 121.0);
                    expect(near(standInMinimum, 1 / 60.0 - 1 / 480.0) && f->plain == 1 && !f->timed,
                           "Frame Generation: the pair gets Snap's minimum");
                    standInDrawable = nil;
                    standInMinimum = -1;
                }
                auto rates = [](const BG3MFXScreenTiming &s) {
                    std::vector<int> r;
                    for (int i = Pacing::LowestCap; i <= Pacing::HighestCap; i++)
                        if (Pacing::native(i, s)) r.push_back(i);
                    return r;
                };
                expect(rates(proMotion) == std::vector<int>{30, 40, 48, 60, 80, 120} &&
                           rates(fixed60) == std::vector<int>{30, 60} &&
                           rates({1 / 144.0, 1 / 144.0, 0}) == std::vector<int>{36, 48, 72, 144},
                       "the slider's rates on three screens");
                expect(Pacing::snapped(65, NAN, proMotion) == 60 && Pacing::snapped(61, 60, proMotion) == 80 &&
                           Pacing::snapped(59, 60, proMotion) == 48 && Pacing::snapped(119, 120, proMotion) == 80 &&
                           Pacing::snapped(121, 120, proMotion) == 120,
                       "a drag goes to the nearest rate, an arrow to the next one");
                screenNow = nullptr;
                snapNow = nullptr;
            }
            onFatal = nullptr;
        }
        expect(combineFree > 0, "the last pass did not wait for the readback");
        printf("%d failed\n", bad);
        return bad;
    }
}

// List.h : one of BG3's recorded command lists, encoded into Metal 4 command buffers on a worker. A part of Frame.mm, which includes the parts in order.
#pragma once
namespace {
struct List;
extern List lists[Lists];
std::atomic<int> encoding;
struct List {
    struct Held {
        const void *p;
        uint64_t id;
    } heldT[3][128]{};
    uint64_t heldA[3][31]{};
    int which(id<MTL4ArgumentTable> t) { return t == vt ? 0 : t == ft ? 1 : 2; }
    void clean() {
        id<MTL4ArgumentTable> t[3] = {vt, ft, ct};
        for (int x = 0; x < 3; x++) {
            for (int s = 0; s < 128; s++)
                if (heldT[x][s].p) {
                    [t[x] setTexture:MTLResourceID{0} atIndex:s];
                    heldT[x][s] = {};
                }
            for (int s = 0; s < 31; s++)
                if (heldA[x][s]) {
                    [t[x] setAddress:standIn.gpuAddress atIndex:s];
                    heldA[x][s] = 0;
                }
        }
    }
    const Targets *from = nullptr; /* the state to start with, when it is encoded again */
    int index;
    const uint8_t *rcb;
    const void *d;
    uint32_t encodedFrame;
    void *ringPointer;
    uint64_t ringAddress;
    const char *why;
    unsigned whyNumber;
    unsigned draws, dispatches;
    id<MTL4CommandAllocator> alloc[Frames];
    id<MTL4CommandBuffer> buffers[Frames], cb;
    id<MTL4ArgumentTable> vt, ft, ct;
    std::vector<Seen> sightings;
    id<MTL4CommandBuffer> tails[Frames], head;
    bool cut = false;
    id<MTL4ArgumentTable> own;
    id<MTLTexture> masks[Frames]; // head, MetalFX, then cb
    Targets targets;
    std::vector<const uint8_t *> events, early, copies;
    std::vector<std::pair<Tex *, TexState>> cleared;
    std::vector<PassDesc> passes;
    std::vector<std::pair<const void *, bool>> fresh;
    std::vector<std::pair<const void *, Use>> marks;
    std::vector<std::pair<const void *, uint8_t>> uses;
    const void *cBK[31], *cTK[128];
    bool full = false, vertexDraws = false, vertexCompute = false, usedDraw, usedCompute, copied = false;
    Set forDraws, forComputes, forVertex;
    id<MTLFence> drawFence, computeFence;                  // its waits in this frame
    std::unordered_map<const void *, uint8_t> clusterUses; /* by the cluster steps that ran early: 1 read, 2 written */
    Set forClusters, clusterWaits;
    std::unordered_set<const void *> besideCopy; /* what passes sampled that did not wait for the history copy */
    const void *copyInto = nullptr;
    id<MTLFence> asideFence;
    std::unordered_map<const void *, uint16_t> stepUses,
        foglessUses; /* stepUses: two bits for each Step, read and write. foglessUses: the same for the passes that did not wait
                        for the fog */
    void waits(const std::vector<List *> &before);
    int view = -1; /* the view it came from, by its place in the frame */
    uint32_t taken = 0;
    const uint8_t *walked = nullptr; // the frame whose window has this list; the commands last looked through for command 39
    std::map<const void *, uint64_t> offsets, seed;
    std::vector<std::pair<const void *, uint64_t>> offsetReads;
    std::atomic<bool> sets{false};
    int pre = 0;
    uint64_t vA[31], fA[31], cA[31], vS[16], fS[16], cS[16];
    const void *vT[128], *fT[128], *cT[128];
    uint64_t cache[10];
    std::vector<std::array<uint64_t, 10>> build;
    std::vector<uint64_t> buildCompute; // descriptors of pipelines that are not there yet
    std::vector<id<MTLBuffer>> room[Frames];
    size_t roomAt = 0;
    static constexpr size_t RoomPiece = 256, RoomPieces = 64;
    uint64_t constantsFor(const void *data, size_t n) {
        auto &r = room[plan.slot];
        const size_t i = roomAt / RoomPieces, o = roomAt % RoomPieces * RoomPiece;
        if (n > RoomPiece) {
            fail("constants of a changed draw");
            return 0;
        }
        if (i == r.size()) {
            id<MTLBuffer> b = [cb.device newBufferWithLength:RoomPiece * RoomPieces options:MTLResourceStorageModeShared];
            if (!b) {
                fail("no memory for constants");
                return 0;
            }
            r.push_back(b);
        }
        roomAt++;
        memcpy((char *)r[i].contents + o, data, n);
        return buffer((__bridge void *)r[i]).address + o;
    }
    void fail(const char *w, unsigned n = 0) {
        if (!why) {
            why = w;
            whyNumber = n;
        }
    }
    struct B {
        uint64_t address, length;
    };
    void touch(const void *key, uint8_t access) {
        if (uses.empty() || uses.back() != std::pair{key, access}) uses.push_back({key, access});
    }
    void touch(const Known *k, const void *p, uint8_t access) {
        if (!p || !access) return;
        if (access & (DrawWrites | ComputeWrites) || !k || k->gpu.load(std::memory_order_relaxed)) {
            touch(p, access);
            return;
        }
        uint64_t me = uint64_t(k - known) << 40 | uint64_t(access) << 32 | plan.frame;
        auto &had = quietSeen[((k - known) * 5 + access) % std::size(quietSeen)];
        if (had != me) had = me, quiet.push_back({p, access});
    }
    std::set<std::pair<const void *, uint8_t>> ringQuiet;
    std::vector<std::pair<const void *, uint8_t>> quiet;
    uint64_t quietSeen[4096]{}; // reads of what nothing has written so far, mostly once each: they count in the frame that writes
                                // it first
    void mark(const Known *k, const void *p, Use use) {
        if (use == Other || use == VertexReads ||
            (k && (use == GpuWrites ? k->written : k->skinned).load(std::memory_order_relaxed)))
            return;
        marks.push_back({p, use});
    } // closeWindow() files it
    B buffer(const void *p, Use use = Other, uint8_t access = 0) {
        if (!p) {
            fail("null buffer");
            return {};
        }
        auto *k = find(p);
        if (k) useNow(k);
        mark(k, p, use);
        touch(k, p, access);
        if (k) return {k->address, k->length};
        fresh.push_back({p, false});
        id<MTLBuffer> b = obj(p);
        return {b.gpuAddress, b.length};
    }
    MTLResourceID texture(const void *p, Use use = Other, uint8_t access = 0) {
        auto *k = find(p);
        if (k) useNow(k);
        mark(k, p, use);
        touch(k, p, access);
        if (k) return MTLResourceID{k->address};
        fresh.push_back({p, true});
        return ((id<MTLTexture>)obj(p)).gpuResourceID;
    }
    void address(id<MTL4ArgumentTable> t, uint64_t *seen, int slot, uint64_t a) {
        if (slot < 0) return;
        if (slot > 30) {
            fail("buffer slot", slot);
            return;
        }
        if (seen[slot] != a) {
            seen[slot] = a;
            heldA[which(t)][slot] = a;
            [t setAddress:a atIndex:slot];
        }
    }
    bool live(Tex *t) {
        int n = at<int>(d, 0x310);
        if (!n || !at<void *>(t, 0x38)) return false;
        auto *next = at<const int *>(d, 0x318);
        auto *keys = at<const void *const *>(d, 0x328);
        for (int i = at<const int *>(d, 0x308)[uintptr_t(t) % unsigned(n)]; i >= 0; i = next[i])
            if (keys[i] == t) return true;
        return false;
    }
    void encode() {
        encoding++;
        encodeAll();
        encoding--;
    }
    void encodeAll() {
        @autoreleasepool {
            clean();
            void *renderer = at<void *>(rcb, Layout::Renderer);
            d = at<const void *>(at<const void *>(renderer, 0x2d40), 0);
            if (encodedFrame == plan.frame) memset(quietSeen, 0, sizeof quietSeen);
            encodedFrame = plan.frame;
            if (index == combineList && compose.generated) compose.done = false, compose.again = true;
            why = nullptr;
            whyNumber = 0;
            sightings.clear();
            head = nil;
            cut = false;
            draws = dispatches = 0;
            targets = {};
            if (from)
                targets = *from;
            else
                targets.load(renderer);
            events.clear();
            early.clear();
            copies.clear();
            cleared.clear();
            passes.clear();
            fresh.clear();
            marks.clear();
            uses.clear();
            stepUses.clear();
            foglessUses.clear();
            clusterUses.clear();
            clusterWaits.reset();
            besideCopy.clear();
            copyInto = nullptr;
            quiet.clear();
            ringQuiet.clear();
            build.clear();
            buildCompute.clear();
            memset(cBK, 0, sizeof cBK);
            memset(cTK, 0, sizeof cTK);
            usedDraw = usedCompute = copied = false;
            offsets.clear();
            offsetReads.clear();
            memset(vA, 0, sizeof vA);
            memset(fA, 0, sizeof fA);
            memset(cA, 0, sizeof cA);
            memset(vS, 0, sizeof vS);
            memset(fS, 0, sizeof fS);
            memset(cS, 0, sizeof cS);
            memset(vT, 0, sizeof vT);
            memset(fT, 0, sizeof fT);
            memset(cT, 0, sizeof cT);
            memset(cache, 0, sizeof cache);
            roomAt = 0;
            cb = buffers[plan.slot];
            [alloc[plan.slot] reset];
            [cb beginCommandBufferWithAllocator:alloc[plan.slot]];
            ringPointer = ringOf(renderer);
            if (auto *k = find(ringPointer))
                ringAddress = k->address;
            else
                fail("ring");
            address(ft, fA, 1, standIn.gpuAddress);
            address(ct, cA, 1, standIn.gpuAddress);
            address(ct, cA, 6, standIn.gpuAddress); // BG3 can enter character creation without its cluster buffer: zeros, not a GPU hang
            id<MTL4RenderCommandEncoder> e = nil;
            id<MTL4ComputeCommandEncoder> k = nil;
            bool dispatched = false;
            int computeType = 0;
            const bool loose = plan.loose && !full && pre != 1 && isLighting(index),
                       combining = plan.loose && !full && isCombine(index);
            bool apart = false, lightsSeen = false, onlyLights = false, hasLights = false, fogless = false, fogWaited = false;
            unsigned since = 0; /* the steps after the last barrier */
            const bool tail = plan.tail && !full && pre != 1,
                       post = tail && isPost(index);
            bool unsettled = false /* a compute encoder without its waits yet */, clustersOnly = false, taaPass = false,
                 aside = false /* the history copy may still run */, passWaited = true;
            struct Held {
                const void *a, *b;
                Tex *t;
                unsigned slices, levels;
            } held{};
            const void *copySource = nullptr;
            std::function<void()> flushCopy;
            PassDesc desc{};
            // Recorded state, and what the open encoder has.
            uint64_t shader = Invalid, format = 0, blend = Invalid, depthState = Invalid;
            const uint8_t *raster = nullptr;
            unsigned stencil = 0;
            const void *pending = nullptr;
            MTLPrimitiveType topology = MTLPrimitiveTypeTriangle;
            B ib{};
            uint64_t ibOffset = 0;
            unsigned indexSize = 2;
            MTLViewport viewport{};
            MTLScissorRect scissor{};
            uint64_t aShader = Invalid, aFormat = 0, aBlend = Invalid, aDepth = Invalid;
            const uint8_t *aRaster = nullptr;
            unsigned aStencil = 0;
            const void *pso = nullptr, *set_ = nullptr;
            const BG3MFXRendererVersions *versions = nullptr;
            MTLViewport aViewport{};
            bool aScissor = false;
            static const MTLPrimitiveType types[] = {
                MTLPrimitiveTypeTriangle, MTLPrimitiveTypePoint,     MTLPrimitiveTypeTriangleStrip, MTLPrimitiveTypePoint,
                MTLPrimitiveTypeLine,     MTLPrimitiveTypeLineStrip, MTLPrimitiveTypePoint,         MTLPrimitiveTypePoint};
            // MetalFX: the last draw of the open pass, the constants and textures that BG3 bound, what waits for the end of the
            // pass, and an FSR dispatch that was left out.
            const auto *changes = drawChanges && names[index] ? drawChanges(names[index]) : nullptr;
            alignas(16) char memory[64]{}; // a feature changes draws of this list
            const bool watching = fx.on.load(std::memory_order_relaxed) && plan.main, noting = watching || changes;
            const int upscaling = fx.mode.load(std::memory_order_relaxed);
            struct Bound {
                const void *b;
                uint64_t off;
                bool set;
            } fC[16]{}, cC[16]{};
            const void *fRaw[4]{};
            Seen last{};
            bool anyDraw = false, realDraw = false, openStore = false, storeWanted = false;
            const void *copyFrom = nullptr, *copyTo = nullptr;
            bool scaling = false;
            uint64_t kShader = Invalid;
            Pass kPass = Plain;
            struct Replay {
                bool on, indexed;
                uint32_t start, count, instances, base;
                int32_t vertex;
                uint64_t index;
            } replay{};
            auto setTopology = [&](uint8_t t) { topology = t >= 1 && t <= 8 ? types[t - 1] : MTLPrimitiveTypePoint; };
            constexpr MTLStages All = MTLStageFragment | MTLStageDispatch | MTLStageBlit, Work = MTLStageDispatch | MTLStageBlit;
            const auto Dev = MTL4VisibilityOptionDevice;
            auto endRender = [&] {
                fogless = false;
                if (e) {
                    if (watching && anyDraw) {
                        sightings.push_back(last);
                        if (openStore)
                            [e setColorStoreAction:realDraw && storeWanted ? MTLStoreActionStore : MTLStoreActionDontCare
                                           atIndex:0];
                    } else if (openStore)
                        [e setColorStoreAction:storeWanted ? MTLStoreActionStore : MTLStoreActionDontCare atIndex:0];
                    openStore = anyDraw = realDraw = false;
                    for (id<MTLFence> f : {drawFence, frameDraw[plan.slot]})
                        [e updateFence:f afterEncoderStages:MTLStageVertex | MTLStageFragment];
                    [e endEncoding];
                    e = nil;
                    pending = nullptr;
                }
            };
            auto endCompute = [&] {
                unsettled = false;
                if (k) {
                    if (pre == 1) [k updateFence:skinFence[plan.slot] afterEncoderStages:Work];
                    for (id<MTLFence> f : {computeFence, frameCompute[plan.slot]}) [k updateFence:f afterEncoderStages:Work];
                    if (hasLights) [k updateFence:lights[plan.slot] afterEncoderStages:Work];
                    [k endEncoding];
                    k = nil;
                    pending = nullptr;
                }
            };
            auto waitDraw = [&](id<MTL4RenderCommandEncoder> x) {
                usedDraw = true; // before a pass
                if (full)
                    [x barrierAfterQueueStages:All beforeStages:MTLStageVertex | MTLStageFragment visibilityOptions:Dev];
                else {
                    bool vertex = vertexDraws;
                    [x barrierAfterQueueStages:MTLStageFragment beforeStages:MTLStageFragment visibilityOptions:Dev];
                    if (vertex) [x barrierAfterQueueStages:MTLStageFragment beforeStages:MTLStageVertex visibilityOptions:Dev];
                    const auto Both = MTLStageVertex | MTLStageFragment;
                    for (int f = 0; f < Frames; f++)
                            if (f != plan.slot) {
                                [x waitForFence:frameCompute[f] beforeEncoderStages:vertexCompute ? Both : MTLStageFragment];
                                [x waitForFence:lights[f] beforeEncoderStages:vertexCompute ? Both : MTLStageFragment];
                            }
                    bool lit = usedCompute && isLighting(index);
                    if (usedCompute)
                        [x waitForFence:computeFence
                            beforeEncoderStages:vertexCompute || forVertex[index] ? Both : MTLStageFragment];
                    for (int i = 0; i < Lists; i++)
                        if ((forComputes[i] || forVertex[i]) && i != index) {
                            if (isLighting(i)) {
                                lit = true;
                                if (fogless) continue;
                            }
                            [x waitForFence:lists[i].computeFence beforeEncoderStages:forVertex[i] ? Both : MTLStageFragment];
                            if (plan.tail && isPost(i))
                                [x waitForFence:lists[i].asideFence beforeEncoderStages:forVertex[i] ? Both : MTLStageFragment];
                        }
                    if (lit) [x waitForFence:lights[plan.slot] beforeEncoderStages:MTLStageFragment];
                }
                for (id<MTLFence> f : skinFence)
                        [x waitForFence:f
                            beforeEncoderStages:MTLStageVertex]; /* a frame without skinning draws what an earlier one skinned. So
                                                                    the check need not look at skinning: all vertex work waits for
                                                                    all of it */
            };
            auto waitCompute = [&](bool apart) {
                bool first = !usedCompute;
                usedCompute = true; // before a compute encoder
                if (pre == 1 && first && !full) {
                    [k barrierAfterQueueStages:MTLStageVertex
                                  beforeStages:Work
                             visibilityOptions:Dev];
                    if (plan.tail)
                        for (int f = 0; f < Frames; f++)
                            if (f != plan.slot) [k waitForFence:frameCompute[f] beforeEncoderStages:Work];
                    return;
                }
                bool all = full || pre == 1;
                if (apart)
                    [k waitForFence:computeFence
                        beforeEncoderStages:Work]; /* what ran before the lights is waited for since their encoder's barrier */
                else
                    [k barrierAfterQueueStages:all ? All | MTLStageVertex : Work beforeStages:Work visibilityOptions:Dev];
                if (all) return;
                for (int f = 0; f < Frames; f++)
                        if (f != plan.slot) [k waitForFence:frameDraw[f] beforeEncoderStages:Work];
                if (usedDraw) [k waitForFence:drawFence beforeEncoderStages:Work];
                for (int i = 0; i < Lists; i++)
                    if ((clustersOnly ? clusterWaits : forDraws)[i] && i != index)
                        [k waitForFence:lists[i].drawFence beforeEncoderStages:Work];
            };
            auto dispatched_ = [&](const void *s) { // what the dispatch that follows uses
                if (pre == 1) return;
                auto *v = slotsOf(at<void *>(s, 0x28));
                if (!v) {
                    fail("no reflection");
                    return;
                }
                const Step named = loose ? stepOf(at<void *>(s, 0x28)) : NoStep, step = named        ? named
                                                                                        : lightsSeen ? Behind
                                                                                                     : NoStep;
                for (auto &x : *v) {
                    if (x.texture ? x.index >= 128 : x.index >= 31) continue;
                    const void *p = x.texture ? cTK[x.index] : cBK[x.index];
                    if (!p) continue;
                    bool ring = uintptr_t(p) & 1;
                    auto *key = (const void *)(uintptr_t(p) & ~1ull);
                    if (clustersOnly) clusterUses[ring ? (const void *)(uintptr_t(key) | 1) : key] |= x.writes ? 2 : 1;
                    if (step)
                        stepUses[x.texture ? rootOf(p) : p] |=
                            (x.writes && !(step == Lights &&
                                           !x.texture /* DiffusionProfileBuffer is declared read_write, and never written */)
                                 ? 2
                                 : 1)
                            << 2 * (step - 1);
                    if (ring) {
                        if (x.writes || ringWritten.count(key)) touch(p, x.writes ? ComputeWrites : ComputeReads);
                    } else {
                        auto *k = find(key);
                        if (x.writes) mark(k, key, GpuWrites);
                        touch(k, key, x.writes ? ComputeWrites : ComputeReads);
                    }
                }
            };
            auto rebind = [&](bool compute) {
                for (int s = 0; s < 10; s++)
                    if (uint64_t v = cache[s]) {
                        if (noting)
                            (compute ? cC : fC)[s + 6] =
                                v >> 48 & 1 ? Bound{nullptr, v & ~(1ull << 48), true} : Bound{(const void *)v, 0, true};
                        uint64_t a = v >> 48 & 1 ? ringAddress + (v & ~(1ull << 48)) : buffer((const void *)v).address;
                        if (compute) {
                            address(ct, cA, s + 6, a);
                            cBK[s + 6] = v >> 48 & 1 ? nullptr : (const void *)v;
                        } else {
                            address(vt, vA, s + 6, a);
                            address(ft, fA, s + 6, a);
                        }
                    }
            };
            auto constants = [&](const void *b, uint64_t off, const uint8_t *g) { // b null: the uniform ring
                int v = int8_t(g[1]), f = int8_t(g[5]), c = int8_t(g[6]), s = v >= 0 ? v : f;
                if (s >= 6 && s <= 15) {
                    auto &x = cache[s - 6];
                    if (b && x == uint64_t(b)) return;
                    x = b ? uint64_t(b) : v >= 0 ? 0 : off | 1ull << 48;
                }
                uint64_t a =
                    (b ? buffer(b, v >= 0 ? VertexReads : Other, (v >= 0 ? VertexIn : 0) | (f >= 0 ? DrawReads : 0)).address
                       : ringAddress) +
                    off;
                if (noting) {
                    if (k) {
                        if (c >= 0 && c < 16) cC[c] = {b, off, true};
                    } else if (f >= 0 && f < 16)
                        fC[f] = {b, off, true};
                }
                if (k) {
                    address(ct, cA, c, a);
                    if (c >= 0 && c < 31) cBK[c] = b;
                } else if (e && targets.rp) {
                    address(vt, vA, v, a);
                    address(ft, fA, f, a);
                }
            };
            auto vb = [&](const void *metal, unsigned slot, int64_t off) {
                address(vt, vA, slot, buffer(metal, VertexReads, VertexIn).address + off);
            };
            auto applyScissor = [&](MTLScissorRect r) {
                if (r.x >= size_t(desc.w) || r.y >= size_t(desc.h)) {
                    fail("scissor outside the target");
                    return;
                }
                r.width = MIN(r.width, desc.w - r.x);
                r.height = MIN(r.height, desc.h - r.y);
                [e setScissorRect:r];
                aScissor = true;
            };
            auto contents = [&](const Bound &x, size_t bytes) -> const uint8_t * {
                if (!x.set) return nullptr;
                id<MTLBuffer> b = obj(x.b ?: ringPointer);
                if (!b || b.storageMode == MTLStorageModePrivate || x.off + bytes > b.length) return nullptr;
                auto *p = (const uint8_t *)b.contents;
                return p ? p + x.off : nullptr;
            };
            auto block = [&](const Bound &x) -> std::shared_ptr<Block> {
                auto *p = contents(x, 224);
                if (!p) return nullptr;
                auto b = std::make_shared<Block>();
                memcpy(b->data(), p, 224);
                return b;
            };
            auto leaveOut = [&]() -> bool { // the draw that follows: note it, and whether MetalFX takes its place
                if (!watching || !e) return false;
                if (shader != kShader) {
                    kShader = shader;
                    auto *s = entry(d, 8, 0x50, shader);
                    kPass = s ? passOf(at<void *>(s, 0x20)) : Plain;
                }
                const void *target = desc.colors ? desc.color[0].tex : nullptr;
                if (last.pass == Taa && anyDraw && kPass != Taa) fail("a draw after TAA");
                last = {kPass, fRaw[0], target, nullptr, false, nullptr, nullptr};
                anyDraw = true;
                bool out = false;
                if (kPass == Velocity)
                    last.camera = block(fC[11]);
                else if (kPass == Taa) {
                    last.motion = fRaw[2];
                    auto *v = contents(fC[9], 168);
                    bool whole = v && fRaw[0] && target && fRaw[2];
                    if (whole) {
                        auto *f = (const float *)v;
                        auto *n = (const uint32_t *)(v + 16);
                        id<MTLTexture> t = obj(fRaw[0]);
                        whole = f[0] == 1 && f[1] == 1 && f[2] == 0 && f[3] == 0 && n[0] == t.width && n[1] == t.height;
                    }
                    if (whole) {
                        last.temporal = block(fC[8]);
                        last.camera = block(fC[11]);
                        id<MTLTexture> a = obj(fRaw[0]), b = obj(target);
                        if (upscaling == 3 && last.temporal && a.pixelFormat == MTLPixelFormatRG11B10Float &&
                            b.pixelFormat == MTLPixelFormatRG11B10Float && a.width == b.width && a.height == b.height &&
                            fx.has(fx.taa, rootOf(target))) {
                            out = true;
                            copyFrom = fRaw[0];
                            copyTo = target;
                        }
                    }
                } else if (kPass == FsrTonemap && upscaling >= 2 && fRaw[0] && target) {
                    id<MTLTexture> a = obj(fRaw[0]), b = obj(target);
                    out = a.pixelFormat == MTLPixelFormatRG11B10Float && b.pixelFormat == MTLPixelFormatRG11B10Float &&
                          a.width == b.width && a.height == b.height && rootOf(fRaw[0]) != rootOf(target);
                }
                last.skipped = out;
                if (out)
                    fx.note(fx.skipped, target);
                else
                    realDraw = true;
                return out;
            };
            auto readConstants = [&](unsigned slot, size_t n) -> const void * {
                return slot < 16 ? contents(fC[slot], n) : nullptr;
            };
            struct {
                unsigned slot;
                uint64_t was, ours;
            } lent{}; // a changed draw's constants, until the next draw: BG3 may have bound the slot anew by then
            auto changeDraw = [&] {
                if (lent.ours) {
                    if (lent.was && fA[lent.slot] == lent.ours) address(ft, fA, lent.slot, lent.was);
                    lent = {};
                }
                BG3MFXRendererDraw x{obj(desc.depth.tex),
                                     obj(fRaw[0]),
                                     desc.colors,
                                     versions ? versions->count : 0,
                                     viewport,
                                     aScissor,
                                     &readConstants,
                                     [](const void *c, unsigned slot, size_t n) -> const void * {
                                         return (*static_cast<const decltype(readConstants) *>(c))(slot, n);
                                     }};
                BG3MFXRendererDrawChange y;
                changes->draw(x, memory, y);
                if (y.move) {
                    [e setViewport:y.viewport];
                    aViewport = y.viewport;
                }
                if (y.version >= 0) {
                    if (y.version && y.version >= x.versions)
                        fail("a pipeline version that is not there");
                    else if (auto *p = y.version ? versions->list[y.version] : pso; p != set_) {
                        [e setRenderPipelineState:obj(p)];
                        set_ = p;
                    }
                }
                if (y.bytes) {
                    if (y.bytes > sizeof y.data)
                        fail("constants of a changed draw");
                    else if (y.slot >= 31)
                        fail("a constants slot that is not there");
                    else if (auto a = constantsFor(y.data, y.bytes)) {
                        lent = {y.slot, fA[y.slot], a};
                        address(ft, fA, y.slot, a);
                    }
                }
            };
            auto acquire = [&]() -> bool { // BG3's AcquirePass
                if (!e) {
                    fail("draw without a pass");
                    return false;
                }
                if (shader != aShader || format != aFormat) {
                    aShader = shader;
                    aFormat = format;
                    aBlend = Invalid;
                }
                if (raster && raster != aRaster) {
                    aRaster = raster;
                    [e setTriangleFillMode:raster[1] == 1 ? MTLTriangleFillModeLines : MTLTriangleFillModeFill];
                    [e setCullMode:raster[0] == 1 ? MTLCullModeBack : raster[0] == 2 ? MTLCullModeFront : MTLCullModeNone];
                    if (raster[3]) {
                        if (scissor.width && scissor.height) applyScissor(scissor);
                    } else if (aScissor)
                        applyScissor({size_t(viewport.originX), size_t(viewport.originY), size_t(viewport.width),
                                      size_t(viewport.height)});
                    if (raster[4])
                        [e setDepthBias:5 slopeScale:2.5 clamp:0];
                    else
                        [e setDepthBias:0 slopeScale:0 clamp:0];
                    [e setDepthClipMode:raster[5] ? MTLDepthClipModeClip : MTLDepthClipModeClamp];
                }
                if (depthState != Invalid && depthState != aDepth) {
                    auto *s = entry(d, 0x278, 16, depthState);
                    if (!s) {
                        fail("depth state");
                        return false;
                    }
                    [e setDepthStencilState:obj(at<void *>(s, 0))];
                    aDepth = depthState;
                }
                if (stencil != aStencil) {
                    [e setStencilReferenceValue:stencil];
                    aStencil = stencil;
                }
                if (memcmp(&viewport, &aViewport, sizeof viewport)) {
                    [e setViewport:viewport];
                    aViewport = viewport;
                }
                if (blend != Invalid && blend != aBlend) {
                    const void *p = pending;
                    pending = nullptr;
                    if (!p) {
                        struct {
                            uint64_t shader, format;
                            uint8_t one, z0[7];
                            uint64_t zero, handle;
                            uint16_t flags;
                            uint8_t z1[6];
                            uint64_t blend;
                            int32_t minus;
                            uint32_t z2;
                            const void *pass;
                            int32_t sub, z3;
                        } key{};
                        static_assert(sizeof key == 0x50);
                        key.shader = shader;
                        key.format = format;
                        key.one = 1;
                        key.handle = Invalid;
                        key.blend = blend;
                        key.minus = -1;
                        key.pass = targets.rp;
                        key.sub = MAX(targets.sub, 0);
                        uint64_t h;
                        {
                            static std::mutex lock;
                            std::lock_guard<std::mutex> hold(lock);
                            h = game<uint64_t(void *)>(At::HashPipelineDescriptor)(&key);
                        }
                        auto *s = entry(d, 8, 0x50, shader);
                        if (!s) {
                            fail("shader");
                            return false;
                        }
                        if (uint32_t buckets = at<uint32_t>(s, 0x40))
                            for (auto *n = at<const uint8_t *>(at<const void *>(s, 0x38), 8 * (h % buckets)); n;
                                 n = at<const uint8_t *>(n, 0))
                                if (at<uint64_t>(n, 8) == h) {
                                    p = at<void *>(n, 0x10);
                                    break;
                                }
                        if (!p) {
                            std::array<uint64_t, 10> x;
                            memcpy(x.data(), &key, sizeof x);
                            if (std::find(build.begin(), build.end(), x) == build.end()) build.push_back(x);
                            return false;
                        }
                    }
                    if (p != pso) {
                        pso = p;
                        versions = versionsOf ? versionsOf(p) : nullptr;
                    }
                    aBlend = blend;
                }
                if (!pso) {
                    fail("no pipeline");
                    return false;
                }
                if (post) {
                    auto *s = entry(d, 8, 0x50, shader);
                    const void *f = s ? at<void *>(s, 0x20) : nullptr;
                    taaPass = passOf(f) == Taa;
                    if (!passWaited) {
                        const int n = bloomInputs(f);
                        if (n) {
                            for (int i = 0; i < n; i++)
                                if (fT[i]) besideCopy.insert(rootOf(fT[i]));
                        } else {
                            [e waitForFence:asideFence beforeEncoderStages:MTLStageFragment];
                            passWaited = true;
                            aside = false;
                        }
                    }
                }
                {
                    const int n =
                        versions && versions->choose
                            ? versions->choose(versions->count, desc.colors ? [(id<MTLTexture>)obj(desc.color[0].tex) pixelFormat]
                                                                            : MTLPixelFormatInvalid)
                            : 0;
                    if (const void *p = n > 0 && n < versions->count ? versions->list[n] : pso; p != set_) {
                        [e setRenderPipelineState:obj(p)];
                        set_ = p;
                    }
                }
                if (changes) changeDraw();
                draws++;
                if (fogless)
                    for (auto *t : fT)
                        if (t) foglessUses[rootOf(t)] |= 1;
                return true;
            };
            auto openCompute = [&](bool steps = false, bool split = false) {
                if (flushCopy) flushCopy();
                endRender();
                if (k) return;
                k = [cb computeCommandEncoder];
                dispatched = hasLights = false;
                onlyLights = true;
                since = 0;
                clustersOnly = false;
                aside = false; /* its queue barrier covers the history copy */
                if (!steps) apart = false;
                if (steps && tail && loose && !apart && !usedCompute && !usedDraw)
                    unsettled = true;
                else
                    waitCompute(apart);
                [k setArgumentTable:ct];
                if (!split) rebind(true);
            };
            auto settle = [&](const void *s) { // before a dispatch: which waits its encoder gets
                if (!k) return;
                const bool cluster = tail && isClusterStep(at<void *>(s, 0x28));
                if (unsettled) {
                    unsettled = false;
                    clustersOnly = cluster;
                    if (cluster) {
                        clustersEarly++;
                        clusterWaits = forClusters;
                    }
                    waitCompute(false);
                    return;
                }
                if (clustersOnly && !cluster) {
                    const void *kept = pending;
                    endCompute();
                    openCompute(true, true);
                    pending = kept;
                }
            };
            auto arrange = [&](const void *s) { // before a dispatch: which encoder it goes to
                if (!loose) return;
                const Step p = stepOf(at<void *>(s, 0x28));
                const bool fog = p == FogDensity || p == FogLight;
                if (fog && hasLights && onlyLights && !apart) {
                    const void *kept = pending;
                    [k updateFence:lights[plan.slot] afterEncoderStages:Work];
                    [k endEncoding];
                    k = nil;
                    apart = true;
                    lightsApart++;
                    openCompute(true, true);
                    pending = kept;
                }
                if (apart && !fog && p != FogGather) {
                    [k barrierAfterQueueStages:Work beforeStages:Work visibilityOptions:Dev];
                    apart = false;
                }
                if (p == Lights)
                    hasLights = lightsSeen = true;
                else
                    onlyLights = false;
            };
            auto serial = [&](const void *s) {
                const Step p = loose ? stepOf(at<void *>(s, 0x28)) : NoStep;
                const unsigned bit = 1u << p;
                const bool with =
                    p && computeType == 1 &&
                    (p == Lights ? since == bit
                                 : (p == FogDensity && since == 1u << FogLight) || (p == FogLight && since == 1u << FogDensity));
                since = with ? since | bit : bit;
                if (dispatched && !with && !(plan.together && pre == 1 && computeType == 1))
                    [k barrierAfterEncoderStages:MTLStageDispatch
                             beforeEncoderStages:MTLStageDispatch
                               visibilityOptions:MTL4VisibilityOptionDevice];
                dispatched = true;
                dispatches++;
            };
            auto openPass = [&](const uint8_t *c) {
                PassDesc p;
                bool opened = targets.begin(c, p);
                if (targets.bad) {
                    fail(targets.bad);
                    return;
                }
                if (!opened) {
                    if (!e) fail("reused pass");
                    return;
                }
                if (held.a) {
                    for (int i = 0; i < p.colors; i++)
                        if (auto &a = p.color[i]; a.tex == held.b && a.load != int(MTLLoadActionLoad) && a.store && !a.slice &&
                                                  !a.level && p.w == int(((id<MTLTexture>)obj(a.tex)).width) &&
                                                  p.h == int(((id<MTLTexture>)obj(a.tex)).height)) {
                            held = {};
                            copiesDropped++;
                            break;
                        }
                    flushCopy();
                }
                endRender();
                endCompute();
                taaPass = false;
                passWaited = !aside;
                desc = p;
                passes.push_back(p);
                auto *rd = [MTL4RenderPassDescriptor new];
                auto resolve = [&](const Attach &a) -> id<MTLTexture> {
                    if (!a.tex) return nil;
                    const void *m = a.tex;
                    texture(m);
                    texture(a.tex, Other, DrawWrites);
                    return obj(m);
                };
                for (int i = 0; i < p.colors; i++) {
                    auto &a = p.color[i];
                    auto *x = rd.colorAttachments[i];
                    if (!a.tex) {
                        fail("no colour texture");
                        return;
                    }
                    x.texture = resolve(a);
                    x.slice = a.slice;
                    x.level = a.level;
                    x.loadAction = MTLLoadAction(a.load);
                    x.storeAction = a.store ? MTLStoreActionStore : MTLStoreActionDontCare;
                    x.clearColor = {a.c[0], a.c[1], a.c[2], a.c[3]};
                }
                const bool late = watching && p.colors == 1 && fx.has(fx.skipped, p.color[0].tex);
                if (late) rd.colorAttachments[0].storeAction = MTLStoreActionUnknown; // decided at the end of the pass
                if (p.depth.tex) {
                    auto &a = p.depth;
                    auto *x = rd.depthAttachment;
                    x.texture = resolve(a);
                    x.slice = a.slice;
                    x.loadAction = MTLLoadAction(a.load);
                    x.storeAction = a.store ? MTLStoreActionStore : MTLStoreActionDontCare;
                    x.clearDepth = a.c[0];
                }
                if (p.stencil.tex) {
                    auto &a = p.stencil;
                    auto *x = rd.stencilAttachment;
                    x.texture = resolve(a);
                    x.loadAction = MTLLoadAction(a.load);
                    x.storeAction = a.store ? MTLStoreActionStore : MTLStoreActionDontCare;
                    x.clearStencil = uint32_t(a.c[0]);
                }
                if (why) return;
                e = [cb renderCommandEncoderWithDescriptor:rd];
                if (!e) {
                    fail("encoder");
                    return;
                }
                openStore = late;
                storeWanted = p.color[0].store;
                anyDraw = realDraw = false;
                if (copyTo) fail("a pass inside TAA");
                fogless = combining && !fogWaited && p.depth.tex;
                if (!fogless)
                    fogWaited = true;
                else {
                    fogSkipped++;
                    for (int i = 0; i < p.colors; i++) foglessUses[rootOf(p.color[i].tex)] |= 2;
                    foglessUses[rootOf(p.depth.tex)] |= 2;
                }
                waitDraw(e);
                if (aside)
                    for (int i = 0; i < p.colors; i++)
                        if (!passWaited && (p.color[i].tex == copyInto || p.color[i].tex == copySource)) {
                            [e waitForFence:asideFence beforeEncoderStages:MTLStageFragment];
                            passWaited = true;
                            aside = false;
                        }
                viewport = aViewport = {0, 0, double(p.w), double(p.h), 0, 1};
                [e setViewport:viewport];
                [e setArgumentTable:vt atStages:MTLRenderStageVertex];
                [e setArgumentTable:ft atStages:MTLRenderStageFragment];
                aShader = Invalid;
                aFormat = 0;
                aBlend = aDepth = Invalid;
                aRaster = nullptr;
                aStencil = 0;
                pso = set_ = nullptr;
                versions = nullptr;
                aScissor = false;
                rebind(false);
            };
            auto clearNow = [&](std::vector<Tex *> t, std::vector<const float *> v) { // a pass of its own that only clears
                flushCopy();
                endRender();
                endCompute();
                auto *rd = [MTL4RenderPassDescriptor new];
                for (size_t i = 0; i < t.size(); i++) {
                    const void *m = at<void *>(t[i], 0x38);
                    if (!m) {
                        fail("no texture to clear");
                        return;
                    }
                    texture(m);
                    texture(at<void *>(t[i], 0x38), Other, DrawWrites);
                    auto *x = rd.colorAttachments[i];
                    x.texture = obj(m);
                    x.loadAction = MTLLoadActionClear;
                    x.storeAction = MTLStoreActionStore;
                    x.clearColor = {v[i][0], v[i][1], v[i][2], v[i][3]};
                    auto s = targets.state(t[i]);
                    memcpy(s.v, v[i], 16);
                    cleared.push_back({t[i], s});
                    targets.state(t[i]).pending = 0;
                }
                id<MTL4RenderCommandEncoder> x = [cb renderCommandEncoderWithDescriptor:rd];
                waitDraw(x);
                for (id<MTLFence> f : {drawFence, frameDraw[plan.slot]})
                    [x updateFence:f afterEncoderStages:MTLStageVertex | MTLStageFragment];
                [x endEncoding];
            };
            auto copyNow = [&](const void *a, const void *b, Tex *t, unsigned s0, unsigned l0, unsigned s1, unsigned l1,
                               unsigned slices, unsigned levels,
                               bool alone = false) { // slices 0: the whole texture. alone: behind a fence of its own
                copied = true;
                if (!a || !b) {
                    fail("null copy");
                    return;
                }
                {
                    const void *from = a;
                    for (id<MTLTexture> up; (up = ((id<MTLTexture>)obj(from)).parentTexture);) from = (__bridge void *)up;
                    texture(from, Other, ComputeReads);
                }
                texture(a);
                texture(b);
                endRender();
                endCompute();
                openCompute();
                if (!slices)
                    [k copyFromTexture:obj(a) toTexture:obj(b)];
                else
                    [k copyFromTexture:obj(a)
                             sourceSlice:s0
                             sourceLevel:l0
                               toTexture:obj(b)
                        destinationSlice:s1
                        destinationLevel:l1
                              sliceCount:slices
                              levelCount:levels];
                if (alone) {
                    for (id<MTLFence> f : {asideFence, frameCompute[plan.slot]}) [k updateFence:f afterEncoderStages:Work];
                    [k endEncoding];
                    k = nil;
                    pending = nullptr;
                } else
                    endCompute();
                const void *base = t ? at<void *>(t, 0x38) : b;
                while (id<MTLTexture> up = ((id<MTLTexture>)obj(base)).parentTexture) base = (__bridge void *)up;
                texture(base, GpuWrites, ComputeWrites);
            };
            flushCopy = [&] {
                if (!held.a) return;
                const Held h = held;
                held = {};
                copyNow(h.a, h.b, h.t, 0, 0, 0, 0, h.slices, h.levels);
            };
            auto copyTexture = [&](const void *a, const void *b, Tex *t, unsigned s0, unsigned l0, unsigned s1, unsigned l1,
                                   unsigned slices, unsigned levels) {
                if (!post || !a || !b) {
                    copyNow(a, b, t, s0, l0, s1, l1, slices, levels);
                    return;
                }
                id<MTLTexture> x = obj(a), y = obj(b);
                const bool whole = (!slices || (slices == 1 && levels == 1 && !s0 && !l0 && !s1 && !l1)) &&
                                   x.textureType == MTLTextureType2D && y.textureType == MTLTextureType2D &&
                                   x.mipmapLevelCount == 1 && y.mipmapLevelCount == 1 && x.width == y.width &&
                                   x.height == y.height && x.pixelFormat == y.pixelFormat && !x.parentTexture &&
                                   !y.parentTexture && x != y;
                if (!whole) {
                    copyNow(a, b, t, s0, l0, s1, l1, slices, levels);
                    return;
                }
                if (taaPass && a == passes.back().color[0].tex) {
                    flushCopy();
                    taaPass = false;
                    copyNow(a, b, t, s0, l0, s1, l1, slices, levels, true);
                    aside = true;
                    copySource = a;
                    copyInto = b;
                    copiesAside++;
                    return;
                }
                if (held.a == b && held.b == a) {
                    copiesDropped++;
                    return;
                } // back to where it came from: nothing changes
                flushCopy();
                endRender();
                endCompute();
                held = {a, b, t, slices, levels};
            };                                   // whether it is needed shows at what follows
            auto cutHere = [&](const void *to) { // MetalFX runs here, in a command buffer of its own that closeWindow() encodes
                if (cut) {
                    fail("a second upscale");
                    return;
                }
                if (!to) {
                    fail("no upscaler output");
                    return;
                }
                const bool was = k;
                flushCopy();
                endRender();
                endCompute();
                cut = usedCompute = copied = true;
                texture(to);
                texture(rootOf(to), GpuWrites, ComputeWrites);
                [cb endCommandBuffer];
                head = cb;
                cb = tails[plan.slot];
                [cb beginCommandBufferWithAllocator:alloc[plan.slot]];
                if (was) openCompute();
            };
            id<MTLTexture> hairMask = nil;
            const void *hairReal = nullptr;
            uint64_t hairBlock = 0;
            auto widenMask =
                [&] { // CAS with an image larger than the render size: its hair mask and the mask's bounds have to grow with it
                    id<MTLTexture> image = obj(cTK[1]), hair = obj(cT[2]);
                    if (!image || !hair || hair.pixelFormat != MTLPixelFormatR8Unorm) return;
                    size_t w = (image.width + 7) / 8, h = (image.height + 7) / 8;
                    if (hair.width >= w && hair.height >= h) return;
                    auto *v = contents(cC[9], 168);
                    if (!v) {
                        fail("no viewport for CAS");
                        return;
                    }
                    hairMask = fx.maskFor(masks[plan.slot], w, h);
                    auto to = fx.bytes();
                    memcpy(to.first, v, 168);
                    auto *n = (uint32_t *)((char *)to.first + 128);
                    const size_t from[2] = {hair.width, hair.height}, size[2] = {w, h};
                    for (int i = 0; i < 2; i++) {
                        n[i] = uint32_t(n[i] * size[i] / from[i]);
                        n[2 + i] = uint32_t(MIN((n[2 + i] + 1) * size[i] / from[i], size[i])) - 1;
                    }
                    buffer((__bridge void *)fx.scratch);
                    auto rid = texture((__bridge void *)hairMask);
                    [own setTexture:texture(cT[2]) atIndex:0];
                    [own setTexture:rid atIndex:1];
                    if (dispatched)
                        [k barrierAfterEncoderStages:MTLStageDispatch
                                 beforeEncoderStages:MTLStageDispatch
                                   visibilityOptions:MTL4VisibilityOptionDevice];
                    dispatched = true;
                    [k setArgumentTable:own];
                    [k setComputePipelineState:fx.mask];
                    [k dispatchThreads:MTLSizeMake(w, h, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
                    [k setArgumentTable:ct];
                    hairReal = cT[2];
                    hairBlock = cA[9];
                    [ct setTexture:rid atIndex:2];
                    [ct setAddress:to.second atIndex:9];
                };
            auto restoreMask = [&] {
                if (!hairReal) return;
                [ct setTexture:texture(hairReal) atIndex:2];
                [ct setAddress:hairBlock ?: standIn.gpuAddress atIndex:9];
                hairReal = nullptr;
            };
            auto composeAgain = [&] { // the generated image: the same draw, with the generated scene
                id<MTLTexture> to = compose.generated, scene = compose.interpolated;
                id<MTLTexture> real = obj(desc.color[0].tex);
                if (!to || !scene || !pso || desc.colors != 1) return;
                bool part = aViewport.originX > 0 || aViewport.originY > 0 || aViewport.originX + aViewport.width < to.width ||
                            aViewport.originY + aViewport.height < to.height ||
                            (aScissor && (scissor.x || scissor.y || scissor.width < to.width || scissor.height < to.height));
                if (part) copyTexture((__bridge void *)real, (__bridge void *)to, nullptr, 0, 0, 0, 0, 1, 1);
                endCompute();
                texture((__bridge void *)to);
                auto rid = texture((__bridge void *)scene);
                auto *rd = [MTL4RenderPassDescriptor new];
                auto *x = rd.colorAttachments[0];
                x.texture = to;
                x.loadAction = part ? MTLLoadActionLoad : MTLLoadActionDontCare;
                x.storeAction = MTLStoreActionStore;
                id<MTL4RenderCommandEncoder> r = [cb renderCommandEncoderWithDescriptor:rd];
                waitDraw(r);
                [r setViewport:aViewport];
                if (aScissor && scissor.width && scissor.height) [r setScissorRect:scissor];
                [r setRenderPipelineState:obj(set_)];
                [r setArgumentTable:vt atStages:MTLRenderStageVertex];
                [r setArgumentTable:ft atStages:MTLRenderStageFragment];
                [ft setTexture:rid atIndex:0];
                if (replay.indexed)
                    [r drawIndexedPrimitives:topology
                                  indexCount:replay.count
                                   indexType:indexSize == 4 ? MTLIndexTypeUInt32 : MTLIndexTypeUInt16
                                 indexBuffer:ib.address + replay.index
                           indexBufferLength:ib.length - replay.index
                               instanceCount:replay.instances
                                  baseVertex:replay.vertex
                                baseInstance:replay.base];
                else
                    [r drawPrimitives:topology vertexStart:replay.start vertexCount:replay.count];
                [ft setTexture:texture(fT[0]) atIndex:0];
                for (id<MTLFence> f : {drawFence, frameDraw[plan.slot]})
                    [r updateFence:f afterEncoderStages:MTLStageVertex | MTLStageFragment];
                [r endEncoding];
                compose.done = true;
            };
            auto composing = [&]() -> bool {
                if (compose.again && kPass == CombineUI && index == combineList && fRaw[0] == compose.source) {
                    compose.again = false;
                    return compose.interpolated != nil;
                } // BG3's last draw has just been encoded: whether to run it again
                if (!watching || kPass != CombineUI || index != combineList || !compose.wanted || compose.generated) return false;
                auto i = compose.chain->find(rootOf(fRaw[0]));
                if (i == compose.chain->end() || !i->second.depth || !i->second.camera || i->second.cut) return false;
                id<MTLTexture> scene = obj(fRaw[0]), to = obj(desc.color[0].tex);
                if (scene.pixelFormat != MTLPixelFormatRGB10A2Unorm) return false;
                compose.scene = i->second;
                compose.source = fRaw[0];
                compose.interpolated = compose.output(scene.width, scene.height);
                compose.generated = compose.target(to);
                return compose.generated && compose.interpolated;
            };
            std::vector<Tex *> bound;
            auto setTexture = [&](const uint8_t *c) {
                const uint8_t *g = c + 1, *info = c + 0x10;
                auto *t = at<Tex *>(info, 0);
                int view = at<int16_t>(info, 8), n = at<int>(info, 0x14), type = info[0xa];
                if (!t) {
                    fail("null texture");
                    return;
                }
                if (!live(t)) {
                    t = at<Tex *>((void *)global(At::DefaultTexture), 0);
                    view = -1;
                    n = 0;
                    type = 0;
                } else if (t[0x24] & 8 && (targets.sampled(t) || std::find(bound.begin(), bound.end(), t) == bound.end())) {
                    events.push_back(c);
                    bound.push_back(t);
                }
                auto *views = at<const void *const *>(t, 0x40);
                const void *p = at<void *>(t, 0x38);
                auto use = [&](id<MTL4ArgumentTable> table, const void **seen, int slot) {
                    if (!p) {
                        fail("null view");
                        return;
                    }
                    const void *m = p;
                    if (seen[slot] != m) {
                        seen[slot] = m;
                        auto id = texture(m);
                        heldT[which(table)][slot] = {m, id._impl};
                        [table setTexture:id atIndex:slot];
                    }
                };
                if (int s = int8_t(g[1]); s >= 0) {
                    if (view != -1)
                        p = views[view];
                    else if (n >= 1)
                        p = views[n - 1];
                    if (auto *base = at<void *>(t, 0x38)) texture(base, VertexReads, VertexIn);
                    use(vt, vT, s);
                }
                auto *desc10 = n >= 1 ? at<const uint8_t *>(t, 0) + n * 10 : nullptr;
                bool whole = desc10 && desc10[2] == 0xff && at<uint16_t>(desc10, 4) == 0xffff;
                if (int s = int8_t(g[5]); s >= 0) {
                    if (view != -1)
                        p = views[view];
                    else if (n >= 1) {
                        if (game<uint8_t(uint8_t)>(At::SRGBFormat)(t[0x29]) == desc10[0])
                            p = views[0];
                        else if (!whole)
                            p = views[n - 1];
                    } else if (type == 8)
                        p = views[0];
                    if (fT[s] != p)
                        texture(at<void *>(t, 0x38), Other,
                                type == 2 || (s == 23 && at<uint32_t>(t, 0x24) & 0x100) ? DrawReads | DrawWrites
                                : at<uint32_t>(t, 0x24) & 0x100
                                    ? DrawReads | DrawWrites |
                                          ([(id<MTLTexture>)obj(at<void *>(t, 0x38)) mipmapLevelCount] > 1 ? Material : Sampled)
                                    : DrawReads);
                    if (noting && s < 4) fRaw[s] = p;
                    use(ft, fT, s);
                }
                if (int s = int8_t(g[6]); s >= 0) {
                    if (type == 2)
                        p = views[0];
                    else if (view != -1)
                        p = views[view];
                    else if (n >= 1 && at<uint16_t>(t, 0x48)) {
                        if (desc10[0] == 0x5c)
                            p = views[0];
                        else if (!whole)
                            p = views[n - 1];
                    }
                    use(ct, cT, s);
                    cTK[s] = at<void *>(t, 0x38);
                    texture(cTK[s]);
                }
            };
            auto setSampler = [&](const uint8_t *c) {
                uint64_t h = read<uint64_t>(c, 8);
                const uint8_t *g = c + 0x10;
                int s[3] = {int8_t(g[1]), int8_t(g[5]), int8_t(g[6])};
                uint64_t *seen[3] = {vS, fS, cS};
                id<MTL4ArgumentTable> tables[3] = {vt, ft, ct};
                for (int i = 0; i < 3; i++)
                    if (s[i] >= 0 && seen[i][s[i]] != h) {
                        auto *x = entry(d, 0x158, 16, h);
                        if (!x) {
                            fail("sampler");
                            return;
                        }
                        seen[i][s[i]] = h;
                        [tables[i] setSamplerState:((id<MTLSamplerState>)obj(at<void *>(x, 0))).gpuResourceID atIndex:s[i]];
                    }
            };
            auto drawIndexed = [&](uint32_t count, uint64_t off, uint32_t instances, int32_t base, uint32_t first) {
                if (leaveOut()) return;
                if (!acquire() || !count || !instances) return;
                if (!ib.address || off >= ib.length) {
                    fail("index buffer");
                    return;
                }
                [e drawIndexedPrimitives:topology
                              indexCount:count
                               indexType:indexSize == 4 ? MTLIndexTypeUInt32 : MTLIndexTypeUInt16
                             indexBuffer:ib.address + off
                       indexBufferLength:ib.length - off
                           instanceCount:instances
                              baseVertex:base
                            baseInstance:first];
                if (watching && composing()) replay = {true, true, 0, count, instances, first, base, off};
            };
            bool theirs = false; // BG3's compute encoder would be open
            void *liveLock = (char *)d + 0x338;
            game<void(void *)>(At::ReadLock)(liveLock); // BG3 takes it for every texture
            auto result = walk(at<const Page *>(rcb, Layout::FirstPage), [&](const uint8_t *c) {
                if (why) return;
                switch (c[0]) {
                case ClearTextures:
                case ClearBuffer:
                case BeginRenderPass:
                case BeginSubPass:
                case BeginBlit:
                case 53:
                case 54:
                case 56:
                case 58:
                    theirs = false;
                    break;
                case ClearPending:
                    if (auto *t = read<Tex *>(c, 8); t && targets.state(t).pending) theirs = false;
                    break;
                default:
                    break;
                }
                switch (c[0]) {
                case 4:
                case 6:
                case 44:
                case 52:
                case 59:
                case 60:
                    break;
                case BeginBlit:
                case EndBlit:
                    break; // copies in between are taken one by one; closeWindow() commits the uploads
                case ResetBindCache:
                    if (read<uint32_t>(c, 4) != 2) memset(cache, 0, sizeof cache);
                    break;
                case SetConstants:
                    constants(read<const void *>(c, 8), read<uint64_t>(c, 0x10), c + 0x18);
                    break;
                case SetDynamicConstants: {
                    auto *q = read<const uint8_t *>(c, 8);
                    constants(at<void *>(q, 8 * (at<uint32_t>(q, 0x28) & 3)), read<uint64_t>(c, 0x10), c + 0x18);
                    break;
                }
                case PendingColorClear:
                case ClearDepth:
                    targets.mark(c);
                    events.push_back(c);
                    break;
                case BeginRenderPass:
                    targets.pass(c);
                    events.push_back(c);
                    break;
                case BeginSubPass:
                    events.push_back(c);
                    openPass(c);
                    break;
                case EndPass:
                    targets.end();
                    events.push_back(c);
                    endRender();
                    if (copyTo) {
                        auto *a = copyFrom, *b = copyTo;
                        copyFrom = copyTo = nullptr;
                        copyTexture(a, b, nullptr, 0, 0, 0, 0, 1, 1);
                    }
                    if (replay.on) {
                        composeAgain();
                        replay.on = false;
                    }
                    break;
                case BeginComputePass:
                    if (k && computeType != c[1]) endCompute();
                    computeType = c[1];
                    {
                        const bool open = k;
                        openCompute(true);
                        if (open && !theirs) rebind(true);
                        theirs = true;
                    }
                    break; // only the steps named above run together
                case SetBlend:
                    blend = read<uint64_t>(c, 8);
                    break;
                case SetRasterizer:
                    raster = read<const uint8_t *>(c, 8);
                    break;
                case SetDepthStencil:
                    depthState = read<uint64_t>(c, 8);
                    stencil = read<uint32_t>(c, 0x10);
                    break;
                case SetShader:
                    shader = read<uint64_t>(c, 8);
                    break;
                case SetVertexFormat:
                    format = read<uint64_t>(c, 8);
                    break;
                case SetVertexBuffer:
                    if (auto *v = read<const uint8_t *>(c, 8))
                        vb(at<void *>(v, 0x20), read<uint32_t>(c, 4), read<int32_t>(c, 0x10));
                    break;
                case SetVertexMetalBuffer:
                    if (auto *v = read<const void *>(c, 8)) vb(v, read<uint32_t>(c, 4), read<int32_t>(c, 0x10));
                    break;
                case SetIndexBuffer: {
                    auto *v = read<const uint8_t *>(c, 8);
                    ib = buffer(at<void *>(v, 0x20), VertexReads, VertexIn);
                    ibOffset = read<uint32_t>(c, 0x10);
                    indexSize = v[4];
                    break;
                }
                case SetIndexMetalBuffer:
                    ib = buffer(read<const void *>(c, 8), VertexReads, VertexIn);
                    ibOffset = read<uint32_t>(c, 0x10);
                    indexSize = c[0x14];
                    break;
                case SetTopology:
                    setTopology(c[1]);
                    break;
                case SetTexture:
                    setTexture(c);
                    break;
                case SetBuffer: {
                    auto *v = read<const uint8_t *>(c, 8);
                    if (!v) {
                        fail("null buffer object");
                        break;
                    }
                    uint64_t a;
                    if (v[0x1d] == 4) {
                        uint64_t o;
                        if (auto i = offsets.find(v); i != offsets.end())
                            o = i->second;
                        else {
                            auto j = seed.find(v);
                            o = j != seed.end() ? j->second : at<uint64_t>(v, 0);
                            offsetReads.push_back({v, o});
                        }
                        a = ringAddress + o;
                    } else {
                        auto *w = c + 0x10;
                        bool reads = !k && int8_t(w[1]) >= 0;
                        auto *p = at<void *>(v, 0);
                        a = p ? buffer(p,
                                       k && pre == 1 ? SkinningReads
                                       : reads       ? VertexReads
                                                     : Other,
                                       reads ? VertexIn : 0)
                                    .address
                              : standIn.gpuAddress;
                    }
                    const uint8_t *g = c + 0x10;
                    const bool ring = v[0x1d] == 4;
                    const void *metal = at<void *>(v, 0), *key = ring ? (const void *)(uintptr_t(v) | 1) : metal;
                    int fs = int8_t(g[5]), cs = int8_t(g[6]);
                    if (ring) {
                        if (uint8_t how = (int8_t(g[1]) >= 0 ? VertexIn : 0) | (fs >= 0 ? DrawReads : 0)) {
                            if (ringWritten.count(v))
                                touch(key, how);
                            else if (ringQuiet.insert({key, how}).second)
                                quiet.push_back({key, how});
                        }
                    } else if (metal && fs >= 0 && fs < 31 && fA[fs] != a)
                        buffer(metal, Other,
                               v[0x1d] == 0 && v[0x1e] == 0 ? DrawWrites | MayWrite
                                                            : DrawReads); // a fragment function may write such a buffer
                    if (changes && e && fs >= 0 && fs < 16)
                        fC[fs] = ring ? Bound{nullptr, a - ringAddress, true} : Bound{metal, 0, metal != nullptr};
                    if (e) {
                        address(vt, vA, int8_t(g[1]), a);
                        address(ft, fA, int8_t(g[5]), a);
                    }
                    if (k) {
                        address(ct, cA, int8_t(g[6]), a);
                        if (cs >= 0 && cs < 31) cBK[cs] = key;
                    }
                    break;
                }
                case 35:
                case 36: {
                    auto *v = read<const uint8_t *>(c, 8);
                    if (v && k) {
                        int s = int8_t(c[0x16]);
                        address(ct, cA, s, buffer(at<void *>(v, 0x20), pre == 1 ? SkinningReads : Other).address);
                        if (s >= 0 && s < 31) cBK[s] = at<void *>(v, 0x20);
                    }
                    break;
                }
                case SetSampler:
                    setSampler(c);
                    break;
                case SetBufferOffset: {
                    auto *v = read<const uint8_t *>(c, 8);
                    if (v[0x1d] == 4) {
                        offsets[v] = read<uint32_t>(c, 0x10);
                        sets = true;
                    }
                    break;
                }
                case SetViewport:
                    viewport = {double(read<int32_t>(c, 0xc)),
                                double(read<int32_t>(c, 0x10)),
                                double(read<int32_t>(c, 4)),
                                double(read<int32_t>(c, 8)),
                                0,
                                1};
                    break;
                case SetScissor: {
                    int x0 = read<int32_t>(c, 4), y0 = read<int32_t>(c, 8), x1 = read<int32_t>(c, 0xc),
                        y1 = read<int32_t>(c, 0x10);
                    if (x0 < 0 || y0 < 0 || x1 <= x0 || y1 <= y0) {
                        fail("scissor");
                        break;
                    }
                    scissor = {size_t(x0), size_t(y0), size_t(x1 - x0), size_t(y1 - y0)};
                    if (e) applyScissor(scissor);
                    break;
                }
                case PrepareDraw: {
                    pending = read<const void *>(c, 0x80);
                    shader = read<uint64_t>(c, 8);
                    depthState = read<uint64_t>(c, 0x10);
                    stencil = c[0x18];
                    raster = read<const uint8_t *>(c, 0x20);
                    blend = read<uint64_t>(c, 0x28);
                    format = read<uint64_t>(c, 0x38);
                    if (auto *v = read<const uint8_t *>(c, 0x40))
                        vb(at<void *>(v, 0x20), read<uint32_t>(c, 0x48), read<int32_t>(c, 0x4c));
                    if (auto *v = read<const uint8_t *>(c, 0x50)) vb(at<void *>(v, 0x20), 1, read<int32_t>(c, 0x58));
                    if (auto *v = read<const uint8_t *>(c, 0x60)) vb(at<void *>(v, 0x20), 2, read<int32_t>(c, 0x68));
                    if (auto *v = read<const uint8_t *>(c, 0x70)) {
                        ib = buffer(at<void *>(v, 0x20), VertexReads, VertexIn);
                        ibOffset = read<uint32_t>(c, 0x78);
                        indexSize = v[4];
                    }
                    setTopology(c[0x7c]);
                    break;
                }
                case Draw:
                    if (leaveOut()) break;
                    if (acquire() && read<uint32_t>(c, 8)) {
                        [e drawPrimitives:topology vertexStart:read<uint32_t>(c, 4) vertexCount:read<uint32_t>(c, 8)];
                        if (watching && composing())
                            replay = {true, false, read<uint32_t>(c, 4), read<uint32_t>(c, 8), 1, 0, 0, 0};
                    }
                    break;
                case DrawIndexed:
                    drawIndexed(read<uint32_t>(c, 8), ibOffset + uint64_t(read<uint32_t>(c, 4)) * indexSize, 1,
                                read<int32_t>(c, 0xc), 0);
                    break;
                case DrawIndexedInstanced:
                    drawIndexed(read<uint32_t>(c, 0x10), uint64_t(read<uint32_t>(c, 0xc)) * indexSize, read<uint32_t>(c, 8),
                                read<int32_t>(c, 0x14), read<uint32_t>(c, 4));
                    break;
                case Dispatch: {
                    auto *s = entry(d, 8, 0x50, shader);
                    if (!s || !k) {
                        fail("dispatch");
                        break;
                    }
                    if (!at<void *>(s, 0x28)) break;
                    Pass kind = watching ? passOf(at<void *>(s, 0x28)) : Plain;
                    if (kind == Fsr) {
                        sightings.push_back({Fsr, cTK[0], cTK[1], nullptr, upscaling >= 2, nullptr, nullptr});
                        if (upscaling >= 2) {
                            if (scaling) fail("FSR twice");
                            scaling = true;
                            break;
                        }
                    } else if (kind == Rcas) {
                        sightings.push_back({Rcas, cTK[0], cTK[2], nullptr, scaling, nullptr, nullptr});
                        if (scaling) {
                            scaling = false;
                            cutHere(cTK[2]);
                            break;
                        }
                    } else if (scaling)
                        fail("a dispatch inside FSR");
                    else if (kind == Cas) {
                        sightings.push_back({Cas, cTK[0], cTK[1], nullptr, false, nullptr, nullptr});
                        widenMask();
                    }
                    auto *arg = read<const uint8_t *>(c, 8);
                    const void *p = arg ? at<void *>(arg, 0) : nullptr;
                    if (!p && at<uint32_t>(s, 0x40))
                        for (auto *n = at<const uint8_t *>(at<const void *>(s, 0x38), 0); n; n = at<const uint8_t *>(n, 0))
                            if (!at<uint64_t>(n, 8)) {
                                p = at<void *>(n, 0x10);
                                break;
                            }
                    if (!p) {
                        if (std::find(buildCompute.begin(), buildCompute.end(), shader) == buildCompute.end())
                            buildCompute.push_back(shader);
                        break;
                    }
                    settle(s);
                    arrange(s);
                    dispatched_(s);
                    serial(s);
                    [k setComputePipelineState:obj(p)];
                    size_t x = read<uint32_t>(c, 0x10), y = read<uint32_t>(c, 0x14), z = read<uint32_t>(c, 0x18);
                    MTLSize group{at<uint32_t>(s, 0), at<uint32_t>(s, 4), at<uint32_t>(s, 8)};
                    if (!x || !y || !z) break;
                    if (s[0x30])
                        [k dispatchThreads:MTLSizeMake(x * at<uint32_t>(s, 0xc), y * at<uint32_t>(s, 0x10),
                                                       z * at<uint32_t>(s, 0x14))
                            threadsPerThreadgroup:group];
                    else
                        [k dispatchThreadgroups:MTLSizeMake(x, y, z) threadsPerThreadgroup:group];
                    if (kind == Cas) restoreMask();
                    break;
                }
                case 50: {
                    auto *s = entry(d, 8, 0x50, shader);
                    auto *b = read<const uint8_t *>(c, 8);
                    if (!s || !k || !b || !pending) {
                        fail("indirect dispatch");
                        break;
                    }
                    settle(s);
                    arrange(s);
                    dispatched_(s);
                    buffer(at<void *>(b, 0), Other, ComputeReads);
                    serial(s);
                    [k setComputePipelineState:obj(pending)];
                    [k dispatchThreadgroupsWithIndirectBuffer:buffer(at<void *>(b, 0)).address + read<uint32_t>(c, 0x10)
                                        threadsPerThreadgroup:MTLSizeMake(at<uint32_t>(s, 0), at<uint32_t>(s, 4),
                                                                          at<uint32_t>(s, 8))];
                    break;
                }
                case ClearBuffer: {
                    auto *b = read<const uint8_t *>(c, 8);
                    endRender();
                    endCompute();
                    const void *m = at<void *>(b, 0);
                    buffer(m, GpuWrites, ComputeWrites);
                    openCompute();
                    [k fillBuffer:obj(m) range:NSMakeRange(0, at<uint32_t>(b, 0x18)) value:c[0x10]];
                    endCompute();
                    break;
                }
                case 56: {
                    auto *t = read<Tex *>(c, 8), *b = read<const uint8_t *>(c, 0x18);
                    const void *m = at<void *>(t, 0x38), *q = at<void *>(b, 0);
                    id<MTLTexture> x = obj(m);
                    size_t bpp = bytesOf(x.pixelFormat);
                    if (!bpp || x.pixelFormat == MTLPixelFormatDepth32Float_Stencil8) {
                        fail("readback format", unsigned(x.pixelFormat));
                        break;
                    }
                    texture(m);
                    texture(at<void *>(t, 0x38), Other, ComputeReads);
                    buffer(q, GpuWrites, ComputeWrites);
                    endRender();
                    endCompute();
                    openCompute();
                    size_t w = at<int>(t, 0x10), h = at<int>(t, 0x14);
                    [k copyFromTexture:x
                                     sourceSlice:MAX(read<int16_t>(c, 0x10), 0)
                                     sourceLevel:MAX(read<int32_t>(c, 0x14), 0)
                                    sourceOrigin:{0, 0, 0}
                                      sourceSize:{w, h, 1}
                                        toBuffer:obj(q)
                               destinationOffset:0
                          destinationBytesPerRow:w * bpp
                        destinationBytesPerImage:w * bpp * h];
                    endCompute();
                    break;
                }
                case ScissorToViewport:
                    scissor = {size_t(viewport.originX), size_t(viewport.originY), size_t(viewport.width),
                               size_t(viewport.height)};
                    if (e) applyScissor(scissor);
                    break;
                case ClearPending: {
                    auto *t = read<Tex *>(c, 8);
                    if (t && targets.state(t).pending) clearNow({t}, {targets.state(t).v});
                    events.push_back(c);
                    break;
                }
                case ClearTextures: {
                    std::vector<Tex *> t;
                    std::vector<const float *> v;
                    auto *p = read<Tex *const *>(c, 8);
                    auto *q = read<const float *>(c, 0x18);
                    int n = p ? read<int>(c, 0x14) : 0;
                    if (n < 1 || n > 8) {
                        fail("clear", n);
                        break;
                    }
                    for (int i = 0; i < n; i++) t.push_back(p[i]), v.push_back(q + 4 * i);
                    clearNow(t, v);
                    events.push_back(c);
                    break;
                }
                case 53: {
                    auto *a = read<Tex *>(c, 8), *b = read<Tex *>(c, 0x10);
                    copyTexture(at<void *>(a, 0x38), at<void *>(b, 0x38), b, 0, 0, 0, 0, 0, 0);
                    events.push_back(c);
                    break;
                }
                case 54:
                    copyTexture(read<const void *>(c, 8), read<const void *>(c, 0x18), nullptr, read<int16_t>(c, 0x10),
                                read<int32_t>(c, 0x14), read<int16_t>(c, 0x20), read<int32_t>(c, 0x24), 1, 1);
                    break;
                case 58: {
                    const void *a = read<const void *>(c, 8), *b = read<const void *>(c, 0x10);
                    auto *t = read<Tex *>(c, 0x28);
                    auto *g = read<const uint8_t *>(c, 0x38);
                    int n = read<int32_t>(c, 0x44);
                    if (((id<MTLTexture>)obj(b)).textureType == MTLTextureTypeCubeArray) {
                        copyTexture(a, b, t, 0, at<uint32_t>(g, 0xc), at<uint32_t>(g, 0x24), 0, 6, n / 6);
                        break;
                    }
                    if (!g) {
                        fail("copy without regions");
                        break;
                    }
                    int i = 0;
                    bool whole = false;
                    for (; i < n; i++) {
                        auto *x = g + 0x34 * i;
                        if (at<uint64_t>(x, 0) || at<uint64_t>(x, 0x14)) {
                            whole = true;
                            break;
                        }
                        if (at<uint32_t>(x, 0x24) != at<uint32_t>(g, 0x24)) break;
                    }
                    if (whole)
                        copyTexture(a, b, t, 0, 0, 0, 0, 0, 0);
                    else {
                        int levels = i < n ? i & 0xff : 0, slices = 1;
                        uint32_t slice = at<uint32_t>(g, 0x24);
                        if (i < n)
                            slices = n / levels;
                        else
                            levels = n & 0xff;
                        copyTexture(a, b, t, 0, at<uint32_t>(g, 0xc), slice, 0, slices, levels);
                    }
                    break;
                }
                case 5:
                    if (read<const void *>(c, 8)) copies.push_back(c);
                    break;
                case 55:
                case 57:
                    early.push_back(c);
                    break; // BG3 runs these ahead of the frame, in a buffer of their own
                case 66:
                    if (index != combineList) fail("drawable");
                    break; // closeWindow() has made the call
                default:
                    fail("command", c[0]);
                }
            });
            game<void(void *)>(At::ReadUnlock)(liveLock);
            if (!why) flushCopy();
            if (result != Result::Complete) fail("list", unsigned(result));
            endRender();
            endCompute();
            [cb endCommandBuffer];
        }
    }
};
List lists[Lists];
const char *names[Lists] = {"shadow 0",         "shadow 1",       "shadow 2", "shadow 3a", "shadow 3b", "shadow 3c",
                            "shadow 3d",        "shadow 3e",      "vista",    "prepass",   "G-buffer",  "shadow setup",
                            "shadow after",     "surface mesh",   "decal",    "sky",       "clouds",    "emissive",
                            "surface emissive", "decal emissive", "velocity", "SSAO",      "SSR",       "shadow mask"};
}

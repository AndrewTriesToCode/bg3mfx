// Commit.h : errors, and the hand-over of a whole frame to our queue. A part of Frame.mm, which includes the parts in order.
#pragma once
namespace {
void *ourDrawable;
std::atomic<bool> broken; /* an error: our renderer is off until the game quits */
void (*onFatal)(const char *) = nullptr; // set by the tests: told of errors
#ifdef BG3MFX_METAL4_TEST
bool failsOver = false; // on only in the tests of the switch
#else
constexpr bool failsOver = true;
#endif
void fatal(const std::string &what) { // from any thread, with any lock held. The render thread does the rest, in viewFinish()
    if (onFatal) onFatal(what.c_str());
    if (!failsOver || broken.exchange(true)) return;
    const bool scaled = chosenMode && chosenMode() > 1, generated = chosenGeneration && chosenGeneration();
    if (rendererStopped) rendererStopped();
    if (fxStopped) fxStopped();
    if (onFatal) return;
    NSString *why = [NSString stringWithUTF8String:what.c_str()];
    BG3MFXFail([@"Metal 4 renderer: " stringByAppendingString:why], @"The game switched to Metal 3",
               [NSString
                   stringWithFormat:
                       @"The Metal 4 renderer had a problem:\n%@\n\nYou can keep playing: the game goes on with its own Metal 3 "
                       @"renderer. BG3MFX's graphics features, such as MetalFX, Improved Display and Improved Shadows, are off.%@ "
                       @"Everything is back the next time you start the game.",
                       why,
                       scaled && generated
                           ? @" Until then the game is not upscaled, so it runs at full resolution, and Frame Generation is off."
                       : scaled    ? @" Until then the game is not upscaled, so it runs at full resolution."
                       : generated ? @" Until then Frame Generation is off."
                                   : @""]);
}
void failedFrame(const char *why, unsigned n, const char *where) {
    fatal(std::string(why) + (n ? " " + std::to_string(n) : "") + " in " + where + ".");
}
// Moves the main view's shadow lists to just behind the G-buffer, so that they draw while the surface mesh is computed. Only if
// nothing they use is written by a list they pass, or the other way round, and neither side copies anything. The lists are
// encoded and checked in BG3's order; only the order they are handed over in changes.
bool shadowsFirst(std::vector<List *> &v) {
    auto shadow = [](const List *l) {
        int i = l->index;
        return i < 9 || i == 11 || i == 12;
    };
    auto from = std::find_if(v.begin(), v.end(), [](List *l) { return l->index == 10; });
    if (from == v.end()) return false;
    ++from;
    auto last = v.end();
    while (last != from && !shadow(*(last - 1))) --last;
    if (last == from) return false;
    auto plain = [](uint8_t a) { return uint8_t(a & Material ? a & ~DrawWrites : a); };
    static std::unordered_map<const void *, uint8_t> passed;
    passed.clear();
    for (auto i = from; i != last; ++i) {
        for (auto &x : (*i)->uses)
            if (uintptr_t(x.first) & 1 && x.second & ComputeWrites) return false; // ring data that compute writes
        if ((*i)->copied || !(*i)->early.empty() || !(*i)->copies.empty()) return false;
        if (!shadow(*i))
            for (auto &x : (*i)->uses) passed[x.first] |= plain(x.second);
    }
    constexpr uint8_t Writes = DrawWrites | ComputeWrites;
    for (auto i = from; i != last; ++i)
        if (shadow(*i))
            for (auto &x : (*i)->uses)
                if (auto o = passed.find(x.first); o != passed.end() && (plain(x.second) | o->second) & Writes) return false;
    std::stable_partition(from, last, shadow);
    return true;
}
Count again; // lists encoded a second time
void *(*createPipeline)(const void *device, const void *descriptor) = [](const void *d, const void *x) {
    return game<void *(const void *, const void *)>(At::CreatePipeline)(d, x);
};
bool buildMissing(
    const std::vector<List *> &of) { // on the render thread, with the workers done. False: a pipeline still is not there
    for (int round = 0;; round++) {
        std::vector<List *> again;
        for (auto *l : of)
            if (l->encodedFrame == plan.frame && !(l->build.empty() && l->buildCompute.empty())) again.push_back(l);
        if (again.empty()) return true;
        if (round == 2) return false;
        for (auto *l : again) {
            for (auto &x : l->build) createPipeline(l->d, x.data());
            for (uint64_t shader : l->buildCompute) {
                auto *x = entry(l->d, 8, 0x50, shader);
                if (!x || !at<uint32_t>(x, 0x40)) continue;
                bool there = false;
                for (auto *n = at<const uint8_t *>(at<const void *>(x, 0x38), 0); n; n = at<const uint8_t *>(n, 0))
                    there |= !at<uint64_t>(n, 8) && at<void *>(n, 0x10);
                if (there) continue; /* a second one would shrink its groups twice */
                std::array<uint64_t, 10> key{};
                key[0] = shader;
                key[1] = key[4] = key[6] = Invalid;
                createPipeline(l->d, key.data());
            }
        }
        for (auto *l : again) dispatch_group_async(group, workers, ^{ l->encode(); });
        dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
    }
}
bool closeWindow() { // false: BG3 drew the frame
    window.open = false;
    void *r = window.renderer;
    dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
    id<MTLDrawable> drawable = nil;
    id<MTLCommandBuffer> bg3 = obj(at<void *>(r, 0x28));
    if (!bg3) {
        failedFrame("no frame buffer", 0, "window");
        return false;
    }
    if (!window.why && !buildMissing(window.encoded)) window.why = "BG3 could not build a pipeline", window.where = "window";
    bornIn = plan.frame;
    Targets master;
    master.load(r);
    auto file = [&](List *l) {
        bool more = false;
        if (l->encodedFrame == plan.frame && !l->why)
            for (auto &x : l->fresh) more |= addKnown(x.first, x.second);
        return more;
    };
    std::map<const void *, uint64_t> offsets;
    std::vector<std::pair<Tex *, TexState>> clears;
    const char *why = window.why;
    unsigned number = 0;
    const char *where = window.where ?: "";
    void *ring = ringOf(r);
    int opened = 0;
    auto wrote = [&](List *l, Tex *t) {
        l->touch(at<void *>(t, 0x38), DrawWrites);
    };
    std::vector<List *> inOrder; /* BG3's order, once the shadows have moved */
    bool stale = false;
    auto checkOnce = [&](List *l) {
        stale = false;
        where = names[l->index];
        if (l->encodedFrame != plan.frame)
            why = "not encoded";
        else if (l->why)
            why = l->why, number = l->whyNumber;
        else if (l->ringPointer != ring)
            why = "ring changed";
        else if (l->rcb[Layout::Immediate])
            why = "immediate";
        if (why) return;
        for (auto &x : l->offsetReads) {
            auto i = offsets.find(x.first);
            if ((i != offsets.end() ? i->second : at<uint64_t>(x.first, 0)) != x.second) why = "buffer offset", stale = true;
        }
        for (auto &x : l->offsets) offsets[x.first] = x.second;
        size_t p = 0, z = 0;
        for (auto *c : l->events) switch (c[0]) {
            case PendingColorClear:
            case ClearDepth:
                master.mark(c);
                break;
            case 53:
                master.state(read<Tex *>(c, 0x10)).pending = 0;
                break;
            case ClearPending: {
                auto *t = read<Tex *>(c, 8);
                if (!t) break;
                auto &st = master.state(t);
                bool did = z < l->cleared.size() && l->cleared[z].first == t;
                if (did != bool(st.pending) || (did && memcmp(l->cleared[z].second.v, st.v, 16)))
                    why = "pending clear changed", stale = true;
                z += did;
                st.pending = 0;
                break;
            }
            case ClearTextures: {
                int n = read<int>(c, 0x14);
                auto *p = read<Tex *const *>(c, 8);
                for (int i = 0; i < n; i++) master.state(p[i]).pending = 0;
                z += n;
                break;
            }
            case BeginRenderPass:
                master.pass(c);
                break;
            case EndPass:
                master.end();
                break;
            case SetTexture: {
                auto *t = read<Tex *>(c, 0x10);
                if (master.sampled(t)) clears.push_back({t, master.state(t)});
                break;
            }
            case BeginSubPass: {
                PassDesc x;
                if (master.begin(c, x)) {
                    opened++;
                    if (p >= l->passes.size() || memcmp(&x, &l->passes[p], sizeof x))
                        why = "targets changed", stale = true, number = unsigned(p);
                    p++;
                    auto *subs = at<const uint8_t *>(master.rp, 0x10) + 0x28 * master.sub,
                         *ent = at<const uint8_t *>(master.fb, 0);
                    for (int j = 0; j < x.colors; j++) wrote(l, at<Tex *>(ent + 0x18 * at<const int *>(subs, 0)[j], 0));
                    if (int d = at<int>(subs, 0x10); d != -1) wrote(l, at<Tex *>(ent + 0x18 * d, 0));
                }
                break;
            }
            }
        if (master.bad) why = master.bad, stale = false;
    };
    auto check = [&](List *l) {
        checkOnce(l);
        if (!why || !stale) return;
        again++;
        // what the check has changed so far is made anew from BG3's own state, which stays as it was until the frame is ours: the
        // lists before this one have passed
        auto rewind = [&] {
            why = nullptr;
            number = 0;
            master = {};
            master.load(r);
            offsets.clear();
            clears.clear();
            opened = 0;
            for (auto *x : inOrder.empty() ? window.encoded : inOrder) {
                if (x == l) break;
                checkOnce(x);
                if (why) return false;
            }
            return true;
        };
        if (!rewind()) return;
        Targets before = master;
        before.rp = before.fb = nullptr;
        before.sub = -1;
        l->from = &before;
        l->seed = offsets;
        l->encode();
        if (!buildMissing({l}))
            why = "BG3 could not build a pipeline", where = names[l->index];
        else
            checkOnce(l);
        l->from = nullptr;
    };
    if (!why)
        for (auto *l : window.encoded) {
            check(l);
            if (why) break;
        }
    bool grew = false;
    for (auto *l : window.encoded) grew |= file(l);
    fileMarks(window.encoded);
    bool late = firstWrites(window.encoded);
    inOrder = window.encoded;
    if (!why && !late && plan.early) shadowsFirst(window.encoded);
    bool noDrawable = false;
    const bool split = window.combine;
    auto takeLast = [&] { // the last pass: BG3 takes the drawable as it replays this list
        const uint8_t *call = nullptr;
        walk(at<const Page *>(window.combine, Layout::FirstPage), [&](const uint8_t *c) {
            if (c[0] == 66) call = c;
        });
        if (!call)
            why = "no drawable command", where = "combine UI";
        else {
            auto *frame = read<const uint8_t *>(call, 8);
            ((void (*)(const void *))at<void *>(at<const void *>(frame, 0), 0x40))(frame);
            drawable = obj(at<void *>(frame, 0x43d8));
            if (!drawable) noDrawable = true, why = "no drawable", where = "combine UI";
        }
        if (!why) {
            fxPrepare(drawable);
            int i = combineList;
            window.all.push_back((uint8_t *)window.combine);
            List &l = lists[i];
            l.seed = window.offsets;
            l.rcb = window.combine;
            l.taken = plan.frame;
            l.view = window.view;
            l.waits(window.encoded);
            window.encoded.push_back(&l);
            l.encode();
            if (!buildMissing({&l}))
                why = "BG3 could not build a pipeline", where = "combine UI";
            else
                check(&l);
            if (!why && !l.full && lastPass(&l)) why = "missing wait", where = missing.c_str();
            if (file(&l)) {
                grew = true;
                if (split) [set commit];
            }
            if (!why) fileMarks({&l});
        }
    };
    if (!why)
        if (const char *w = fxResolve(window.encoded)) why = w, where = "window";
    if (!why)
        for (auto &u : ups)
            for (auto *p : {u.colour, fx.mode == 3 ? u.depth : nullptr, fx.mode == 3 ? u.motion : nullptr})
                if (p) u.list->touch(rootOf(p), ComputeReads);
    if (!why && order(window.encoded)) why = "missing wait", where = missing.c_str();
    if (!why)
        for (auto &u : ups)
            if (const char *w = fxUpscale(u)) {
                why = w, where = "MetalFX";
                break;
            }
    if (!why && window.combine && !split) takeLast();
    for (auto &t : clears) grew |= addKnown(at<void *>(t.first, 0x38), true);
    if (grew) [set commit];
    if (tableFull) why = "table full", where = "window";
    if (why && why == fxShared) {
        fxRestTo = tick + 600;
        window.left = true;
        dropGenerated(drawable, bg3);
        return false;
    } /* BG3 draws this frame, and upscales the next ones itself */
    if (why) {
        failedFrame(why, number, where);
        dropGenerated(drawable, bg3);
        return false;
    }
    std::vector<id<MTL4CommandBuffer>> buffers;
    auto generate = [&] {
        if (!compose.generated) return;
        if (compose.done && fxInterpolate())
            buffers.push_back(genBuffer[plan.slot]), standInGenerated = compose.generated, compose = {};
        else
            dropGenerated(drawable, bg3);
    };
    bool copying = false;
        for (auto *l : window.encoded)
            for (auto *c : l->early) {
                bool t = c[0] == 57;
                {
                    id<MTLBuffer> x = t ? nil : obj(read<const void *>(c, 8)), y = t ? nil : obj(read<const void *>(c, 0x10));
                    copying |= t || (x && y && x.length && y.length &&
                                     (x.storageMode == MTLStorageModePrivate || y.storageMode == MTLStorageModePrivate));
                }
                for (size_t o : {size_t(8), size_t(t ? 0x18 : 0x10)})
                    if (read<const void *>(c, o) && addKnown(read<const void *>(c, o), t)) [set commit];
            }
    for (auto *l : window.encoded)
        for (auto *c : l->copies)
            memcpy(((id<MTLBuffer>)obj(read<const void *>(c, 8))).contents, read<const void *>(c, 0x10), read<uint64_t>(c, 0x18));
    auto clearAll = [&](id<MTL4CommandBuffer> f, size_t first) {
        for (size_t n = first; n < clears.size(); n++) {
            auto &t = clears[n];
            auto *rd = [MTL4RenderPassDescriptor new];
            if (t.first[0x28] == 2) rd.renderTargetArrayLength = at<int>(t.first, 0x18);
            auto *x = rd.colorAttachments[0];
            const void *m = at<void *>(t.first, 0x38);
            x.texture = obj(m);
            x.loadAction = MTLLoadActionClear;
            x.storeAction = MTLStoreActionStore;
            auto *v = t.second.v;
            x.clearColor = {v[0], v[1], v[2], v[3]};
            id<MTL4RenderCommandEncoder> e = [f renderCommandEncoderWithDescriptor:rd];
            [e barrierAfterQueueStages:MTLStageFragment | MTLStageDispatch | MTLStageBlit
                          beforeStages:MTLStageFragment
                     visibilityOptions:MTL4VisibilityOptionDevice];
            [e barrierAfterStages:MTLStageFragment
                beforeQueueStages:MTLStageVertex | MTLStageDispatch | MTLStageBlit
                visibilityOptions:MTL4VisibilityOptionDevice];
            [e endEncoding];
        }
    };
    if (copying || !clears.empty()) {
        [firstAlloc[plan.slot] reset];
        id<MTL4CommandBuffer> f = firstBuffer[plan.slot];
        [f beginCommandBufferWithAllocator:firstAlloc[plan.slot]];
        buffers.push_back(f);
        if (copying) {
            id<MTL4ComputeCommandEncoder> k = [f computeCommandEncoder];
            [k barrierAfterQueueStages:MTLStageVertex | MTLStageFragment | MTLStageDispatch | MTLStageBlit
                          beforeStages:MTLStageBlit
                     visibilityOptions:MTL4VisibilityOptionDevice];
            for (auto *l : window.encoded)
                for (auto *c : l->early)
                    if (c[0] == 55) {
                        id<MTLBuffer> x = obj(read<const void *>(c, 8)), y = obj(read<const void *>(c, 0x10));
                        if (!x || !y || !x.length || !y.length ||
                            (x.storageMode != MTLStorageModePrivate && y.storageMode != MTLStorageModePrivate))
                            continue;
                        [k copyFromBuffer:x
                                 sourceOffset:read<uint32_t>(c, 0x18)
                                     toBuffer:y
                            destinationOffset:read<uint32_t>(c, 0x20)
                                         size:x.length & 0xffffffff];
                    } else
                        [k copyFromTexture:obj(read<const void *>(c, 8))
                                 sourceSlice:read<int16_t>(c, 0x10)
                                 sourceLevel:read<int32_t>(c, 0x14)
                                   toTexture:obj(read<const void *>(c, 0x18))
                            destinationSlice:read<int16_t>(c, 0x20)
                            destinationLevel:read<int32_t>(c, 0x24)
                                  sliceCount:read<int32_t>(c, 0x28)
                                  levelCount:read<int32_t>(c, 0x2c)];
            [k updateFence:frameCompute[plan.slot] afterEncoderStages:MTLStageBlit];
            [k barrierAfterStages:MTLStageBlit
                beforeQueueStages:MTLStageVertex | MTLStageDispatch | MTLStageFragment
                visibilityOptions:MTL4VisibilityOptionDevice];
            [k endEncoding];
        }
        clearAll(f, 0);
        [f endCommandBuffer];
    }
    for (auto *l : window.encoded) {
        if (l->cut) {
            buffers.push_back(l->head);
            if (!ups.empty() && ups[0].list == l) buffers.push_back(upBuffer[plan.slot]);
        }
        if (l == window.encoded.back()) generate();
        buffers.push_back(l->cb);
    }
    static bool seenAll; // what BG3 records ahead of our first frame is not in `working`
    {
        std::lock_guard<std::mutex> hold(workLock);
        window.alone = seenAll && !working.count((__bridge void *)bg3) && !at<void *>(r, 0x30) && !at<void *>(r, 0x38) &&
                       !at<void *>(r, 0x68);
    }
    seenAll = true;
    endEncoders(r);
    const bool standsIn = queueIs(bg3);
    if (!standsIn && queueStandIn()) {
        fatal("BG3's frame buffer is a Metal 3 command buffer though its queue went to Metal 4: some place still makes them.");
        window.alone = false;
        dropGenerated(drawable, bg3);
        return false;
    }
    if (standsIn)
        window.alone = true; /* on our queue: what it holds is committed below, ahead of our passes, and the rest behind them */
    else {
        if (!window.alone) [bg3 encodeSignalEvent:event value:value + 1];
        [bg3 encodeWaitForEvent:event value:value + 2];
    }
    waitJobs();
    if (at<void *>(r, 0x58)) {
        game<void(void *, bool)>(At::EndBlitPass)(r, false);
    }
    if (standsIn) [(id)bg3 bqSplit]; /* after BG3's uploads, as on its own queue */
    std::unique_lock<std::mutex> queueHeld(graniteLock());
    waitForCommits();
    if (!window.alone) {
        [queue waitForEvent:event value:value + 1];
        graniteBehind();
    }
    MTL4CommitOptions *o = [MTL4CommitOptions new];
    [o addFeedbackHandler:^(id<MTL4CommitFeedback> b) {
      if (b.error) fatal(std::string("GPU error: ") + b.error.description.UTF8String);
    }];
    if (split) {
        if (!buffers.empty()) [queue commit:buffers.data() count:buffers.size() options:o];
        buffers.clear();
        size_t had = clears.size();
        if (standsIn) queueHeld.unlock();
        takeLast();
        if (standsIn) {
            queueHeld.lock();
            waitForCommits();
        } /* uploads committed meanwhile come first, as they would on BG3's queue */
        List *l = why ? nullptr : window.encoded.back();
        if (!why && !l->early.empty()) why = "late work", where = "combine UI";
        if (!why) {
            bool more = false;
            for (auto &x : l->fresh) more |= addKnown(x.first, x.second);
            for (size_t n = had; n < clears.size(); n++) more |= addKnown(at<void *>(clears[n].first, 0x38), true);
            if (more) [set commit];
            for (auto *c : l->copies)
                memcpy(((id<MTLBuffer>)obj(read<const void *>(c, 8))).contents, read<const void *>(c, 0x10),
                       read<uint64_t>(c, 0x18));
            if (clears.size() > had) {
                static id<MTL4CommandAllocator> a[Frames];
                static id<MTL4CommandBuffer> b[Frames];
                auto &x = a[plan.slot];
                auto &y = b[plan.slot];
                if (!x) x = [queue.device newCommandAllocator], y = [queue.device newCommandBuffer];
                [x reset];
                [y beginCommandBufferWithAllocator:x];
                clearAll(y, had);
                [y endCommandBuffer];
                buffers.push_back(y);
            }
            generate();
            buffers.push_back(l->cb);
        } else if (noDrawable) {
            why = nullptr;
            window.all.push_back((uint8_t *)window.combine);
            dropGenerated(drawable, bg3);
        } // BG3 would not present either
        else {
            failedFrame(why, number, where);
            dropGenerated(drawable, bg3);
            window.alone = false;
            [queue signalEvent:event value:value + 2];
            value += 2;
            slotValue[plan.slot] = value;
            tickOf[plan.slot] = tick;
            lastSlot = plan.slot;
            return false;
        }
    }
    const bool standIn_ = drawable && presentStandIn(drawable);
    if (drawable && !standIn_) [queue waitForDrawable:drawable];
    if (!buffers.empty()) [queue commit:buffers.data() count:buffers.size() options:o];
    if (drawable) {
        if (standIn_)
            standInDrawable = drawable, presentOrdered(drawable);
        else
            [queue signalDrawable:drawable];
        ourDrawable = (__bridge void *)drawable;
    }
    if (plan.main) fxDone(true);
    [queue signalEvent:event value:value + 2];
    value += 2;
    slotValue[plan.slot] = value;
    tickOf[plan.slot] = tick;
    lastSlot = plan.slot;
    // BG3's state, as its own replay would have left it.
    for (auto &kv : master.tex) {
        auto *t = kv.first;
        auto &s = kv.second;
        put(t, 0x58, s.pending);
        put(t, 0x59, s.bits);
        put(t, 0x70, s.type);
        put(t, 0x71, s.stencil);
        memcpy((void *)(t + 0x60), s.v, 16);
    }
    memcpy((char *)r + 0x2c08, master.cf, 8);
    memcpy((char *)r + 0x2c10, master.cv, sizeof master.cv);
    put(r, 0x2c90, master.df);
    put(r, 0x2c94, master.dz);
    put(r, 0x2c98, master.ds);
    put<uint64_t>(r, 0x2b70, 0);
    put<uint64_t>(r, 0x2b78, 0);
    put<int>(r, 0x2b80, -1);
    put<uint8_t>(r, 0x70, uint8_t(at<uint8_t>(r, 0x70) + opened));
    for (auto &x : offsets) put(x.first, 0, x.second);
    for (auto *l : window.all) {
        if (l[Layout::Recorded]) {
            l[Layout::Recorded] = 0;
            l[0x80] = 1;
        }
    }
    return true; // BG3 finishes each stage next, and clears the lists
}
}

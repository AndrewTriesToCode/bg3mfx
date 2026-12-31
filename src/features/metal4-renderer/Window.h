// Window.h : the frame that is being taken: its lists, their order, and BG3's own command buffers around them. A part of Frame.mm, which includes the parts in order.
#pragma once
namespace {
// ---- The window
id<MTL4CommandQueue> queue;
id<MTLSharedEvent> event, committed;
uint64_t value, committedValue, slotValue[Frames];
int lastSlot;
uint32_t tickOf[Frames];
std::mutex commitLock;
void *frameQueue;
IMP commitOriginal;
id<MTL4CommandAllocator> firstAlloc[Frames];
id<MTL4CommandBuffer> firstBuffer[Frames];
struct Window {
    bool open, ours;
    const uint8_t *frame; /* BG3's render frame */
    bool left;            /* to BG3, with no error of this frame */
    int view;             /* the one being taken */
    void *renderer;
    std::vector<List *> encoded;
    std::vector<uint8_t *> all;
    const uint8_t *combine;
    const char *why, *where;
    std::map<const void *, uint64_t> offsets;
    bool alone;
} window;
dispatch_group_t group;
dispatch_queue_t workers;
void fatal(const std::string &what);
#include "features/metal4-renderer/metalfx/Encoding.h"
void waitJobs();
void frameEnd();
void *mainRenderer;
bool frameOpen;
pthread_t renderThread;
int queueSince = -1; /* frame buffers BG3 has committed since its queue is a stand-in */
std::mutex workLock;
std::unordered_map<void *, SEL> working; /* Metal 3 command buffers with an encoder, and the call that made the first */
struct Encoder {
    SEL s;
    IMP was;
} encoders[8];
IMP wasEncoder(SEL s) {
    for (auto &e : encoders)
        if (e.s == s) return e.was;
    return nullptr;
}
id encoder0(id self, SEL s) {
    {
        std::lock_guard<std::mutex> hold(workLock);
        working.try_emplace((__bridge void *)self, s);
    }
    return ((id (*)(id, SEL))wasEncoder(s))(self, s);
}
id encoder1(id self, SEL s, void *x) {
    {
        std::lock_guard<std::mutex> hold(workLock);
        working.try_emplace((__bridge void *)self, s);
    }
    return ((id (*)(id, SEL, void *))wasEncoder(s))(self, s, x);
}
// Work on BG3's old Metal 3 queue once that queue is on Metal 4: something still makes command buffers there.
void strayWork(id<MTLCommandBuffer> self, bool elsewhere) { // at its commit
    std::lock_guard<std::mutex> hold(workLock);
    auto i = working.find((__bridge void *)self);
    if (i == working.end()) return;
    SEL s = i->second;
    working.erase(i);
    if (!elsewhere && queueSince > 300)
        fatal(std::string("A Metal 3 command buffer with GPU work was committed to BG3's old queue long after that queue went to "
                          "Metal 4: ") +
              sel_getName(s) + ", label " + (self.label.UTF8String ?: "none") + ".");
}
// Every BG3 commit is followed by a signal, so that our queue can wait for all of them (earlier frames and uploads).
void commitNow(id<MTLCommandBuffer> self, SEL c) {
    auto commit = [&] { ((void (*)(id, SEL))commitOriginal)(self, c); };
    if (void *q = (__bridge void *)self.commandQueue; q != frameQueue) {
        strayWork(self, true);
        if (graniteWas(q))
            graniteCommitOld(self, commit);
        else
            commit();
        return;
    }
    bool frame = false; // BG3's frame buffer
    if (mainRenderer && pthread_equal(pthread_self(), renderThread) && at<void *>(mainRenderer, 0x28) == (__bridge void *)self) {
        frame = true;
        if (!frameOpen || !window.ours) graniteFinish();
        if (frameOpen) {
            frameEnd();
            fxPresent(self);
            if (window.alone) {
                window.alone = false;
                strayWork(self, false);
                commit();
                return;
            }
        }
    }
    strayWork(self, false);
    std::lock_guard<std::mutex> hold(commitLock);
    [self encodeSignalEvent:committed value:++committedValue];
    commit();
    if (frame) graniteAhead();
}
void endEncoders(void *r) {
    if (void *e = at<void *>(r, 0x30)) {
        [(id<MTLRenderCommandEncoder>)obj(e) endEncoding];
        put<void *>(r, 0x30, nullptr);
        memset((char *)r + 0x2b90, 0, 0x30);
        put<uint64_t>(r, 0x2bc8, 0);
        put(r, 0x2bd0, Invalid);
        put<uint64_t>(r, 0x2bd8, 0);
        put(r, 0x2be0, Invalid);
        put(r, 0x2be8, Invalid);
        put<uint64_t>(r, 0x2bf0, 0);
        put(r, 0x2c00, Invalid);
        put<uint8_t>(r, 0x2d31, 0);
        put<uint16_t>(r, 0x2bf8, 0);
        memset((char *)r + 0x2ca0, 0, 0x90);
        put(r, 0x2ad8, at<uint64_t>(r, 0x2ad8) | 3);
        put(r, 0x2ae0, at<uint64_t>(r, 0x2ae0) | 3);
        put<uint64_t>(r, 0x2b68, 0);
        put<uint8_t>(r, 0x2ad4, 0xff);
        put<uint32_t>(r, 0x2ad0, 0xffffffff);
    }
    if (void *e = at<void *>(r, 0x38)) {
        [(id<MTLComputeCommandEncoder>)obj(e) endEncoding];
        put<void *>(r, 0x38, nullptr);
        put<uint64_t>(r, 0x2b68, 0);
        put(r, 0x2ad8, at<uint64_t>(r, 0x2ad8) | 4);
        put(r, 0x2ae0, at<uint64_t>(r, 0x2ae0) | 4);
    }
    if (void *e = at<void *>(r, 0x68)) {
        [(id<MTLBlitCommandEncoder>)obj(e) endEncoding];
        put<void *>(r, 0x68, nullptr);
    }
}
bool startWaits() {
    if (!readWaits() || !waitRows[rowNamed("combine UI")].everything) {
        return false;
    }
    for (int i = 0; i < Lists; i++) rowOf[i] = names[i] ? rowNamed(names[i]) : -1;
    for (int i = 0; i < FixedLists; i++)
        if (rowOf[i] < 0) {
            return false;
        }
    std::vector<List *> shadows;
    for (int i : {11, 0, 1, 2, 3, 4, 5, 6, 7, 8, 12}) {
        lists[i].index = i;
        lists[i].waits(shadows);
        shadows.push_back(&lists[i]);
    }
    return true;
}
void waitForCommits() {
    std::lock_guard<std::mutex> hold(commitLock);
    [queue waitForEvent:committed value:committedValue];
    graniteWaitOld();
}
// Lists 0 to 23 are the main view's, one for each kind. Every other list has a slot of its own, found by its address, for as long
// as it is seen; when all are in use, the slot unused for longest goes to the new list. A slot used in this frame is never given
// away.
struct Owner {
    const void *rcb = nullptr;
    uint32_t used = 0;
} owners[Lists];
std::unordered_map<const void *, int> slots;
Count released;
size_t sweepAt;
void release(Known *k, std::vector<id> &going) {
    auto *p = k->key.load(std::memory_order_relaxed);
    auto drop = [&](id x) {
        std::lock_guard<std::mutex> locked(holdsLock);
        auto i = holds.find((__bridge void *)x);
        if (i != holds.end() && !--i->second) {
            holds.erase(i);
            [set removeAllocation:x];
            going.push_back(x);
        }
    };
    id<MTLAllocation> a = obj(p);
    if (k->isTexture) {
        id<MTLTexture> t = obj(p);
        going.push_back(t);
        while (t.parentTexture) t = t.parentTexture;
        a = t.buffer ? (id<MTLAllocation>)t.buffer : (id<MTLAllocation>)t;
        drop(obj(p));
    }
    going.push_back(a);
    id<MTLHeap> h = [(id<MTLResource>)a heap];
    drop(a);
    if (h) drop(h);
    lastWrite.erase(p);
    forget(k);
    released++;
}
void releaseIdle(size_t look = Slots / 128, int most = 512) { // on the render thread, between frames
    if (encoding.load()) return;
    uint32_t pending = UINT32_MAX;
    for (int s = 0; s < Frames; s++)
        if (slotValue[s] > event.signaledValue) pending = std::min(pending, tickOf[s]);
    std::vector<id> going;
    int n = 0;
    for (size_t i = 0; i < look && n < most; i++, sweepAt = (sweepAt + 1) & (Slots - 1)) {
        Known &k = known[sweepAt];
        auto *p = k.key.load(std::memory_order_relaxed);
        if (!p || k.pinned) continue;
        uint32_t u = k.used.load(std::memory_order_relaxed);
        if (tick - u > Idle && u < pending) release(&k, going), n++, i--, sweepAt = (sweepAt - 1) & (Slots - 1);
    } // another entry may have moved here
    if (!n) return;
    [set commit];
    auto last = std::make_shared<std::vector<id>>(std::move(going));
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
      @autoreleasepool {
          last->clear();
      }
    });
} // freeing a large texture takes a while

bool ready(List &l, int i) {
    l.index = i;
    if (l.vt) return true;
    id<MTLDevice> device = standIn.device;
    NSError *error = nil;
    auto *ad = [MTL4ArgumentTableDescriptor new];
    ad.maxBufferBindCount = 31;
    ad.maxTextureBindCount = 128;
    ad.maxSamplerStateBindCount = 16;
    ad.initializeBindings = YES;
    for (int f = 0; f < Frames; f++)
        if (!(l.alloc[f] = [device newCommandAllocator]) || !(l.buffers[f] = [device newCommandBuffer]) ||
            !(l.tails[f] = [device newCommandBuffer]))
            return false;
    {
        auto *od = [MTL4ArgumentTableDescriptor new];
        od.maxTextureBindCount = 2;
        od.maxBufferBindCount = 1;
        od.initializeBindings = YES;
        if (!(l.own = [device newArgumentTableWithDescriptor:od error:&error])) return false;
    }
    l.ft = [device newArgumentTableWithDescriptor:ad error:&error];
    l.ct = [device newArgumentTableWithDescriptor:ad error:&error];
    l.drawFence = [device newFence];
    l.computeFence = [device newFence];
    l.asideFence = [device newFence];
    return l.ft && l.ct && l.drawFence && l.computeFence && (l.vt = [device newArgumentTableWithDescriptor:ad error:&error]);
}
int slotOf(const void *rcb, const char *name) { // -1: every slot is in use in this frame
    int n = -1;
    auto i = slots.find(rcb);
    if (i != slots.end()) {
        n = i->second;
        if (owners[n].used == plan.frame || !strcmp(names[n], name)) {
            owners[n].used = plan.frame;
            return n;
        }
    } else {
        for (int j = FixedLists; j < Lists; j++)
            if (!owners[j].rcb) {
                n = j;
                break;
            } else if (owners[j].used != plan.frame && (n < 0 || plan.frame - owners[j].used > plan.frame - owners[n].used))
                n = j;
        if (n < 0 || !ready(lists[n], n)) return -1;
    }
    if (owners[n].rcb) {
        slots.erase(owners[n].rcb);
    }
    List &l = lists[n];
    l.sets = false;
    l.walked = nullptr;
    l.encodedFrame = 0;
    l.taken = 0;
    l.pre = 0;
    rowOf[n] = rowNamed(name);
    names[n] = name;
    owners[n] = {rcb, plan.frame};
    return slots[rcb] = n;
}
// Marks what is written for the first time, and adds the reads of it in this frame, which were set aside. True if there is
// something.
bool firstWrites(const std::vector<List *> &of) {
    bool late = false; // also on a frame that BG3 draws: what is filed there must be known as written
    for (auto *l : of)
        if (l->pre != 1)
            for (auto &x : l->uses)
                if (x.second & (DrawWrites | ComputeWrites)) {
                    if (uintptr_t(x.first) & 1)
                        late |= ringWritten.insert((const void *)(uintptr_t(x.first) & ~1ull)).second;
                    else if (auto *k = find(x.first); k && !k->gpu.exchange(true, std::memory_order_relaxed))
                        late |= k->born != plan.frame;
                }
    if (!late) return false;
    for (auto *l : of) {
        if (l->pre == 1) continue;
        for (auto &x : l->quiet) {
            if (uintptr_t(x.first) & 1) {
                if (ringWritten.count((const void *)(uintptr_t(x.first) & ~1ull))) l->uses.push_back(x);
            } else if (auto *k = find(x.first); k && k->gpu.load(std::memory_order_relaxed))
                l->uses.push_back(x);
        }
    }
    return true;
}
void List::waits(const std::vector<List *> &before) { // before: the lists of this frame that run earlier
    auto &row = waitRows[rowOf[index]];
    const bool freed =
        plan.tail && index == combineList && !plan.strict && !fx.on && !fx.generate;
    full = plan.strict || (row.everything && !freed);
    vertexDraws = row.vertexAfterDraws || freed;
    vertexCompute = row.vertexAfterCompute || freed;
    forDraws.reset();
    forComputes.reset();
    forVertex.reset();
    forClusters.reset();
    forVertex[index] = row.vertexOwn;
    static const int clusters = rowNamed("light cluster steps");
    for (auto *l : before)
        if (int r = rowOf[l->index]; l != this) {
            const bool other = l->view != view, any = waitRows[r].unknown;
            auto &w = waitsOf[rowOf[index]][other];
            forDraws[l->index] = any || w.draws[r];
            forComputes[l->index] = any || w.computes[r];
            forVertex[l->index] = any || w.vertex[r];
            forClusters[l->index] = any || waitsOf[clusters][other].draws[r];
        }
    if (freed) forVertex = forComputes, combineFree++;
}
// Compares what the frame's lists used, in the order they run, with the waits they had. True if one is missing. Skinning has its
// own fence.
bool isPost(int l) {
    static const int row = rowNamed("post-process");
    return rowOf[l] == row;
}
bool isLighting(int l) {
    static const int row = rowNamed("lighting");
    return rowOf[l] == row;
}
bool isCombine(int l) {
    static const int row = rowNamed("lighting combine");
    return rowOf[l] == row;
}
std::string missing; // the first wait that the last frame checked lacked
Count misses;
bool order(const std::vector<List *> &of) {
    missing.clear();
    constexpr uint8_t Guess = Material | Sampled;
    static std::unordered_map<const void *, std::array<Set, 5>> now;
    now.clear();
    auto lacks = [&](List *l, const char *what, const char *of, const void *key) {
        if (missing.empty()) missing = std::string(names[l->index]) + ": " + what + of;
        misses++;
    };
    auto recent = [&](const void *key, int by) {
        auto i = lastWrite.find(key);
        return !(uintptr_t(key) & 1) && i != lastWrite.end() && i->second[by] && plan.frame - i->second[by] <= Frames;
    };
    {
        std::vector<List *> lit;
        for (auto *l : of) { // steps and passes that did not wait for each other
            for (auto &[key, b] : l->stepUses)
                if ((b & 3) == 3 || (b & 2 && b & 0xfc) || (b & 1 && b & 0xa8) || (b & 8 && b & 0x30) || (b & 4 && b & 0x20))
                    lacks(l, "a lighting or fog step, in ", names[l->index], key);
            for (auto &[key, how] : l->foglessUses)
                for (auto *m : lit)
                    if (auto i = m->stepUses.find(key); i != m->stepUses.end() && i->second & (how & 2 ? 0x3fc : 0x2a8))
                        lacks(l, "the fog of ", names[m->index], key);
            if (!l->stepUses.empty()) lit.push_back(l);
        }
    }
    for (auto *l : of)
        if (l->pre != 1) {
            int i = l->index;
            for (auto &[key, how] : l->clusterUses) {
                auto &a = now[key];
                Set lack = (a[1] | (how & 2 ? a[0] | a[4] : Set{})) & ~l->clusterWaits;
                lack[i] = false;
                if (lack.any())
                    for (int j = 0; j < Lists; j++)
                        if (lack[j]) lacks(l, "drawing that its cluster steps use, in ", names[j], key);
            }
            if (l->copyInto && l->besideCopy.count(rootOf(l->copyInto))) lacks(l, "its copy into TAA's history", "", l->copyInto);
            const Set computed = l->forComputes | l->forVertex;
            if (!l->full)
                for (auto &x : l->uses) {
                    auto &a = now[x.first];
                    auto need = [&](const Set &by, const Set &has, const char *what) {
                        Set lack = by & ~has;
                        lack[i] = false;
                        if (lack.any())
                            for (int j = 0; j < Lists; j++)
                                if (lack[j]) lacks(l, what, names[j], x.first);
                    };
                    if (x.second & (DrawReads | DrawWrites)) need(a[3], computed, "compute in ");
                    if (x.second & DrawWrites && !(x.second & Guess)) need(a[2], computed, "compute in ");
                    if (x.second & VertexIn) {
                        need(a[3], l->forVertex, "compute that vertex work reads in ");
                        if (!l->vertexDraws && recent(x.first, 0))
                            lacks(l, "earlier drawing that vertex work reads", "", x.first);
                        if (!l->vertexCompute && recent(x.first, 1))
                            lacks(l, "an earlier frame's compute that vertex work reads", "", x.first);
                    }
                    if (x.second & ComputeReads) need(a[1], l->forDraws, "drawing in ");
                    if (x.second & ComputeWrites) need(a[0] | a[1] | a[4], l->forDraws, "drawing in ");
                }
            if (!l->full && !l->forVertex[i] && !l->vertexCompute && l->usedCompute) {
                std::unordered_set<const void *> own;
                for (auto &x : l->uses)
                    if (x.second & ComputeWrites) own.insert(x.first);
                for (auto &x : l->uses)
                    if (x.second & VertexIn && own.count(x.first)) {
                        lacks(l, "its own compute, which vertex work reads", "", x.first);
                        break;
                    }
            }
            for (auto &x : l->uses) {
                auto &a = now[x.first];
                bool maybe = x.second & Guess;
                if (x.second & DrawWrites && !(x.second & (Guess | MayWrite)) && !(uintptr_t(x.first) & 1))
                    lastWrite[x.first][0] = plan.frame;
                for (int b = 0; b < 5; b++)
                    if (x.second >> b & 1 && !(maybe && (1 << b) == DrawWrites)) a[b][i] = true;
            }
        }
    for (auto *l : of)
        if (l->pre != 1)
            for (auto &x : l->uses)
                if (!(uintptr_t(x.first) & 1)) {
                    if (x.second & ComputeWrites) lastWrite[x.first][1] = plan.frame;
                }
    if (plan.frame % 512 == 0)
        std::erase_if(lastWrite, [](auto &x) { return plan.frame - std::max(x.second[0], x.second[1]) > Frames; });
    return !missing.empty();
}

bool lastPass(List *l) { // the last pass is not among the lists that order() sees: what it uses against what compute wrote, and
                         // its vertex work against drawing too. True if a wait is missing
    missing.clear();
    std::unordered_map<const void *, uint8_t> mine;
    for (auto &x : l->uses) mine[x.first] |= x.second;
    if (l->usedCompute) missing = "the last pass has compute";
    for (auto *m : window.encoded)
        if (m != l && m->pre != 1 && !l->forComputes[m->index])
            for (auto &x : m->uses)
                if (x.second & ComputeWrites)
                    if (auto i = mine.find(x.first); i != mine.end()) {
                        missing = std::string(names[l->index]) + ": compute in " + names[m->index];
                        misses++;
                        return true;
                    }
    return !missing.empty();
}

int oursFrames, bg3Frames;
void stop(const char *why, const char *where) {
    if (!window.why) window.why = why, window.where = where;
} // BG3 draws this frame
void add(int index, const void *rcbIn, int pre = 0, const char *name = "a list") {
    auto *rcb = (uint8_t *)rcbIn;
    window.all.push_back(rcb);
    if (!rcb[Layout::Recorded]) return;
    if (index < 0) {
        stop("no list slot left", name);
        return;
    }
    List &l = lists[index];
    if (l.taken == plan.frame) {
        stop("list slot taken twice", names[index]);
        return;
    }
    if (rowOf[index] < 0) {
        stop("no row in Waits.h", name);
        return;
    }
    l.taken = plan.frame;
    l.view = window.view;
    window.encoded.push_back(&l);
    if (l.encodedFrame == plan.frame && l.rcb == rcb) return;
    l.pre = pre;
    l.seed = window.offsets;
    {
        auto before = window.encoded;
        before.pop_back();
        l.waits(before);
    }
    if (l.sets.load() || l.walked != rcb) {
        l.walked = rcb;
        walk(at<const Page *>(rcb, Layout::FirstPage), [&](const uint8_t *c) {
            if (c[0] == SetBufferOffset) {
                auto *v = read<const uint8_t *>(c, 8);
                if (v[0x1d] == 4) {
                    l.sets = true;
                    window.offsets[v] = read<uint32_t>(c, 0x10);
                }
            }
        });
    }
    l.rcb = rcb;
    dispatch_group_async(group, workers, ^{ lists[index].encode(); });
}
void addNamed(const void *rcb, const char *name, int pre = 0) {
    if (!((const uint8_t *)rcb)[Layout::Recorded]) {
        window.all.push_back((uint8_t *)rcb);
        return;
    }
    add(slotOf(rcb, name), rcb, pre, name);
}
void addKind(int kind, const void *rcb, bool mainView) {
    if (mainView && lists[kind].taken != plan.frame)
        add(kind, rcb);
    else
        addNamed(rcb, names[kind]);
}
// Files which buffers skinning reads and which are written, for the copies that BG3 submits ahead of a frame.
void fileMarks(const std::vector<List *> &of) {
    for (auto *l : of)
        if (l->encodedFrame == plan.frame && !l->why)
            for (auto &x : l->marks)
                if (auto *k = find(x.first))
                    (x.second == GpuWrites ? k->written : k->skinned).store(true, std::memory_order_relaxed);
}
}

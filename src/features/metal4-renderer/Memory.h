// Memory.h : reading BG3's memory, and what our residency set holds. A part of Frame.mm, which includes the parts in order.
#pragma once
namespace {
intptr_t slide;
using Tex = const uint8_t;
template <class T> T at(const void *p, size_t o) {
    T v;
    memcpy(&v, (const char *)p + o, sizeof v);
    return v;
}
template <class T> void put(const void *p, size_t o, T v) { memcpy((char *)p + o, &v, sizeof v); }
#ifdef BG3MFX_METAL4_TEST
std::unordered_map<uintptr_t, void *> stubs;
uintptr_t global(uintptr_t a) { return (uintptr_t)stubs.at(a); }
template <class F> F *game(uintptr_t a) { return (F *)stubs.at(a); }
#else
uintptr_t global(uintptr_t a) { return a + slide; }
template <class F> F *game(uintptr_t a) { return (F *)(a + slide); }
#endif
double now() { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e6; }
constexpr uint64_t Invalid = 0xFFC0000000000000ull;
inline id obj(const void *p) { return (__bridge __unsafe_unretained id)(void *)p; }
const uint8_t *entry(const void *d, size_t pool, size_t stride, uint64_t handle) {
    if (!(handle & 0x3fffff00000000)) return nullptr;
    uint32_t per = at<uint32_t>(d, pool + 0x10), i = uint32_t(handle) / per, j = uint32_t(handle) % per;
    if (at<uint32_t>(at<const uint8_t *>(at<const void *>(d, pool + 8), i * 8ull), j * 4ull) != (handle >> 32 & 0x3fffff))
        return nullptr;
    auto *chunk = at<const uint8_t *>(at<const void *>(d, pool), i * 8ull);
    return chunk ? chunk + j * stride : nullptr;
}

// ---- Allocations in our residency set. The set keeps them alive, so an address here can't be reused.
struct Known {
    std::atomic<const void *> key{nullptr};
    uint64_t address = 0, length = 0;
    std::atomic<bool> written{false}, skinned{false}, gpu{false};
    uint32_t born = 0;
    std::atomic<uint32_t> used{0};
    bool pinned = false, isTexture = false;
}; // gpu: some list writes it, so its uses are tracked
constexpr size_t Slots = 1 << 17;
Known *known = new Known[Slots];
size_t knownCount, occupied;
uint32_t bornIn, tick = 1000; /* counts our frames */
id<MTLResidencySet> set;
std::mutex holdsLock; /* BG3's threads ask what is in it (queueUsed) */
std::unordered_map<const void *, int> holds;
bool tableFull;
constexpr uint32_t Idle = 600;
void useNow(Known *k) {
    if (k->used.load(std::memory_order_relaxed) != tick) k->used.store(tick, std::memory_order_relaxed);
}
void hold(id x) {
    bool first;
    {
        std::lock_guard<std::mutex> locked(holdsLock);
        first = !holds[(__bridge void *)x]++;
    }
    if (first) [set addAllocation:x];
}
bool heldHere(const void *x) {
    std::lock_guard<std::mutex> locked(holdsLock);
    return holds.count(x);
}
size_t hashOf(const void *p) { return (uintptr_t(p) >> 4) * 0x9E3779B97F4A7C15ull >> 47; }
Known *find(const void *p) {
    for (size_t i = hashOf(p);; i = (i + 1) & (Slots - 1)) {
        const void *k = known[i].key.load(std::memory_order_acquire);
        if (k == p) return &known[i];
        if (!k) return nullptr;
    }
} // ends: addKnown() keeps half of the table empty
size_t placeFor(const void *p) {
    size_t i = hashOf(p);
    while (known[i].key.load(std::memory_order_relaxed)) i = (i + 1) & (Slots - 1);
    occupied++;
    knownCount++;
    return i;
}                       // its key is stored last
void forget(Known *k) { // between frames, when nobody looks anything up
    size_t hole = k - known;
    for (size_t i = (hole + 1) & (Slots - 1);; i = (i + 1) & (Slots - 1)) {
        Known &x = known[i];
        auto *p = x.key.load(std::memory_order_relaxed);
        if (!p) break;
        if (((i - hashOf(p)) & (Slots - 1)) < ((i - hole) & (Slots - 1)))
            continue; // it would come to lie ahead of where its search starts
        Known &to = known[hole];
        to.address = x.address;
        to.length = x.length;
        to.written = x.written.load();
        to.skinned = x.skinned.load();
        to.gpu = x.gpu.load();
        to.born = x.born;
        to.used = x.used.load();
        to.pinned = x.pinned;
        to.isTexture = x.isTexture;
        to.key.store(p, std::memory_order_release);
        hole = i;
    }
    known[hole].key.store(nullptr, std::memory_order_release);
    known[hole].pinned = false;
    occupied--;
    knownCount--;
}
bool addKnown(const void *p, bool isTexture) { // main thread only; whether it is new
    if (!p) return false;
    if (auto *k = find(p)) {
        useNow(k);
        return false;
    }
    if (knownCount > Slots / 2) {
        tableFull = true;
        return false;
    }
    id<MTLAllocation> a = obj(p);
    uint64_t address, length = 0;
    if (isTexture) {
        id<MTLTexture> t = obj(p);
        address = t.gpuResourceID._impl;
        hold(t);
        while (t.parentTexture) t = t.parentTexture;
        a = t.buffer ? (id<MTLAllocation>)t.buffer : (id<MTLAllocation>)t;
    } else {
        id<MTLBuffer> b = obj(p);
        address = b.gpuAddress;
        length = b.length;
    }
    hold(a);
    if (id<MTLHeap> h = [(id<MTLResource>)a heap]) hold(h);
    size_t i = placeFor(p);
    known[i].written = known[i].skinned = known[i].gpu = false;
    known[i].pinned = false;
    known[i].isTexture = isTexture;
    known[i].used = tick;
    known[i].address = address;
    known[i].length = length;
    known[i].born = bornIn;
    known[i].key.store(p, std::memory_order_release);
    return true;
}
}

// Stages.h : which of BG3's render stages make which lists. A part of Frame.mm, which includes the parts in order.
#pragma once
namespace {
// ---- Stages: which of BG3's stages make which lists
enum : int { // a stage's list in the 3D view: 0 to 23, a slot of its own, or
    Named = -1,    // any slot, found by the list's address
    AllShadows = -2,
    Lighting = -3, // one list for each part, and so for the next
    Combine = -4,
    Final = -5,    // the pass that draws the final image
    Deferred = -6, // depth prepass and G-buffer
    Nothing = -7,  // work for the CPU alone
    Skins = -8,    // ahead of the frame, before everything
    Before = -9    // ahead of the frame, behind skinning
};
struct Kind {
    uintptr_t vtable;
    int list;
    const char *name;
};
constexpr Kind kinds[] = {{0x108875eb0, Nothing, "cull"},
                          {0x10886f910, Nothing, "cull"},
                          {0x10886f9e0, Nothing, "cull"},
                          {0x108869de0, Nothing, "cull"},
                          {0x10886d1b0, Nothing, "cull"},
                          {0x10885d338, Nothing, "cull"},
                          {0x1087aa7d8, Nothing, "cull"},
                          {0x108876ff8, Skins, "skinning"},
                          {0x10885cca8, Before, "light clusters"},
                          {0x10886faf8, Before, "shadow tiles"},
                          {0x108860908, Before, "effects prepare"},
                          {0x1088609d8, Before, "effects update"},
                          {0x108869ec8, Before, "local light shadows"},
                          {0x10885dbf8, Deferred, "deferred"},
                          {0x1087aab98, 13, "surface mesh"},
                          {0x10885d9d0, 14, "decal"},
                          {0x1088702a0, 15, "sky"},
                          {0x108877740, 16, "clouds"},
                          {0x10885e4d0, 17, "emissive"},
                          {0x1087aa9a8, 18, "surface emissive"},
                          {0x10885e400, 19, "decal emissive"},
                          {0x108876f28, 20, "velocity"},
                          {0x10886ed50, 21, "SSAO"},
                          {0x10886f060, 22, "SSR"},
                          {0x10885c868, 23, "shadow mask"},
                          {0x10885c798, AllShadows, "shadows"},
                          {0x108869178, Lighting, "lighting"},
                          {0x108869248, Combine, "lighting combine"},
                          {0x10885b118, Named, "alpha"},
                          {0x1087a51f8, Named, "outline"},
                          {0x1087a69d0, Named, "region room"},
                          {0x10885d7c8, Named, "debug world"},
                          {0x10886b590, Named, "post-process"},
                          {0x108876e38, Named, "unlit"},
                          {0x108867908, Named, "game UI"},
                          {0x108877810, Named, "vt resolve"},
                          {0x10885ce98, Final, "combine UI"}};
bool kindsHaveRows() {
    for (auto &k : kinds)
        if (k.list != Nothing && k.list != Deferred && k.list != AllShadows && rowNamed(k.name) < 0) {
            return false;
        }
    for (auto *n : {"part 0", "part 9", "view", "first view"})
        if (rowNamed(n) < 0) {
            return false;
        }
    return true;
}
void waitBatch(void *b) { game<void(void *, bool)>(At::WaitForBatch)(b, true); }
void waitStage(void *stage) { waitBatch(at<void *>(stage, 0x2138)); }
int indexOf(const void *stage, const void *job) {
    for (int i = 0; i < 8; i++)
        if (at<const void *>(stage, 0x2140 + 8 * i) == job) return i;
    return at<const void *>(stage, 0x21a0) == job ? 8 : -1;
}
void leaveOut(uint8_t *rcb) {
    window.all.push_back(rcb);
    if (rcb[Layout::Recorded])
        walk(at<const Page *>(rcb, Layout::FirstPage), [&](const uint8_t *c) {
            if (c[0] == SetBufferOffset) {
                auto *v = read<const uint8_t *>(c, 8);
                if (v[0x1d] == 4) window.offsets[v] = read<uint32_t>(c, 0x10);
            }
        });
}
enum Shadows { Main, Other_, Extra };
void addShadows(const uint8_t *stage, Shadows which) {
    auto add = [which](int i, const uint8_t *rcb) {
        if (which == Main)
            ::add(i, rcb);
        else if (which == Other_)
            addNamed(rcb, names[i]);
        else
            leaveOut((uint8_t *)rcb);
    };
    auto batch = [](const void *job) {
        return at<void *>(at<const char *>(job, 0x2140) + 8 * intptr_t(at<int>(job, 0x2188)), 0x2638);
    };
    waitStage((void *)stage);
    add(11, stage + 0x30);
    for (int i = 0; i < 8; i++) {
        auto *job = at<const uint8_t *>(stage, 0x2140 + 8 * i);
        if (at<int>(job, 0x2188) >= at<int>(stage, 0x2668)) break;
        waitBatch(batch(job));
        add(i, job + 0x30);
    }
    if (!at<int>(at<const void *>(at<const void *>(stage, 8), 8), 0x38)) {
        auto *job = at<const uint8_t *>(stage, 0x21a0);
        waitBatch(batch(job));
        add(8, job + 0x30);
    }
    add(12, stage + 0x2670);
}
void addParts(const uint8_t *stage, size_t array, size_t count) {
    auto *list = at<uint8_t *const *>(stage, array);
    for (int i = 0, n = list ? at<int>(stage, count) : 0; i < n; i++) {
        auto *sub = list[i];
        if (!at<uint8_t>(sub, 0x18)) continue;
        auto *parent = at<const uint8_t *>(sub, 0x30), *rcb = at<const uint8_t *>(sub, 0x38);
        if (rcb == parent + 0x30) continue;
        waitBatch(at<void *>(parent, 0x2138));
        static const char *n9[] = {"part 0", "part 1", "part 2", "part 3", "part 4",
                                   "part 5", "part 6", "part 7", "part 8", "part 9"};
        addNamed(rcb, n9[MIN(i, 9)]);
    }
}
// Takes the view's stages from `i` on, in BG3's order. False: stopped before one that this build leaves to BG3.
const uint8_t *rendering(const void *view, uintptr_t vtable) {
    auto *stages = at<const uint8_t *const *>(view, 0x20);
    for (int j = 0, n = at<int>(view, 0x2c); j < n; j++)
        if (at<uint8_t>(stages[j], 0x18) && at<uintptr_t>(stages[j], 0) - slide - 0x10 == vtable) return stages[j];
    return nullptr;
}
const uint8_t *firstShadow(const void *view) { return rendering(view, 0x10885c798); }
bool drawn(const uint8_t *w) {
    return ((int (*)(const void *))at<void *>(at<const void *>(w, 0), 0x70))(w) && w[0x2158] && at<uint8_t *>(w, 8)[0x4300];
} // the views that RenderFrame::FinishRecording finishes
// The view with the 3D scene: the first that BG3 draws whose G-buffer stage is on. Its lists have the fixed slots. Null in menus,
// loading screens and videos.
const uint8_t *sceneView(const uint8_t *frame) {
    auto *views = at<const uint8_t *const *>(frame, 0x42f0);
    for (int v = 0, m = at<int>(frame, 0x42fc); v < m; v++)
        if (drawn(views[v]) && rendering(views[v], 0x10885dbf8)) return views[v];
    return nullptr;
}
unsigned drawsIn(const uint8_t *rcb) {
    unsigned n = 0;
    if (rcb[Layout::Recorded])
        walk(at<const Page *>(rcb, Layout::FirstPage),
             [&](const uint8_t *c) { n += c[0] == BeginSubPass || (c[0] >= Draw && c[0] <= Dispatch); });
    return n;
}
bool takeStages(const uint8_t *view, int i) {
    auto *stages = at<const uint8_t *const *>(view, 0x20);
    const bool mainView = view == plan.view;
    const uint8_t *const first = firstShadow(view);
    for (int n = at<int>(view, 0x2c); i < n; i++) {
        auto *s = stages[i];
        if (!at<uint8_t>(s, 0x18)) continue;
        uintptr_t vt = at<uintptr_t>(s, 0) - slide - 0x10;
        const Kind *k = nullptr;
        for (auto &x : kinds)
            if (x.vtable == vt) k = &x;
        if (!k) {
            stop("a stage that this build does not know", "window");
            return false;
        }
        if (k->list == Nothing) continue;
        if (k->list == Deferred) {
            waitStage((void *)s);
            addKind(9, s + 0x2160, mainView);
            addKind(10, s + 0x4280, mainView);
            continue;
        }
        if (k->list == Skins || k->list == Before) {
            waitStage((void *)s);
            addNamed(s + 0x30, k->name, k->list == Skins ? 1 : 2);
            continue;
        }
        if (k->list == AllShadows) {
            addShadows(s, s == plan.shadowStage ? Main : !mainView && s == first ? Other_ : Extra);
            continue;
        }
        if (k->list == Final) {
            waitStage((void *)s);
            bool image = false;
            if (s[0x30 + Layout::Recorded])
                walk(at<const Page *>(s + 0x30, Layout::FirstPage), [&](const uint8_t *c) { image |= c[0] == 66; });
            if (!image) {
                addNamed(s + 0x30, k->name);
                continue;
            } /* it asks for no drawable: a list like any other */
            combineList = slotOf(s + 0x30, "combine UI");
            if (combineList < 0) {
                stop("no list slot left", "combine UI");
                return false;
            } /* encoded after the first commit, so its row waits for everything */
            window.combine = s + 0x30;
            return false;
        }
        waitStage((void *)s);
        if (k->list == Lighting) addParts(s, 0x26a0, 0x26ac);
        if (k->list == Combine) addParts(s, 0x2148, 0x2154);
        if (k->list >= 0)
            addKind(k->list, s + 0x30, mainView);
        else
            addNamed(s + 0x30, k->name);
    }
    return true;
}
void viewFinish(void *view);
void nothingBehind(const uint8_t *frame, int last) {
    auto *views = at<const uint8_t *const *>(frame, 0x42f0);
    bool behind = false;
    for (int v = last, m = at<int>(frame, 0x42fc); v < m; v++) {
        auto *w = views[v];
        if (!drawn(w)) continue;
        if (v > last && w[0x2150] && drawsIn(w + 0x50)) {
            stop("a view draws behind the final image", "view");
            return;
        }
        auto *stages = at<const uint8_t *const *>(w, 0x20);
        for (int i = 0, n = at<int>(w, 0x2c); i < n; i++) {
            auto *s = stages[i];
            if (!at<uint8_t>(s, 0x18)) continue;
            if (v == last && !behind) {
                behind = s + 0x30 == window.combine;
                continue;
            }
            uintptr_t vt = at<uintptr_t>(s, 0) - slide - 0x10;
            for (auto &k : kinds)
                if (k.vtable == vt && (k.list >= 0 || k.list == Final || k.list == Skins || k.list == Before)) {
                    waitStage((void *)s);
                    if (drawsIn(s + 0x30)) {
                        stop("a stage draws behind the final image", k.name);
                        return;
                    }
                }
        }
    }
}
void takeViews(
    const uint8_t *frame) { // every view that BG3 finishes in this frame, in its order, up to the pass that draws the final image
    combineList = -1;       // its slot may since have gone to another list, which must not pass for the final image
    auto *views = at<const uint8_t *const *>(frame, 0x42f0);
    for (int v = 0, m = at<int>(frame, 0x42fc); v < m; v++) {
        auto *w = views[v];
        if (!drawn(w)) continue;
        window.view = v;
        if (at<void *>(at<const void *>(w, 0), 0x28) != (void *)viewFinish) {
            stop("a view that this build does not know", "window");
            return;
        }
        if (w[0x2150]) addNamed(w + 0x50, w == plan.view ? "first view" : "view", w == plan.view ? 2 : 0);
        if (!takeStages(w, 0)) {
            if (window.combine && !window.why) nothingBehind(frame, v);
            return;
        }
    }
}
}

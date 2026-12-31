// Targets.h : BG3's render targets and clears while a command list is encoded. A part of Frame.mm, which includes the parts in order.
#pragma once
namespace {
// ---- What commands 9, 11, 15, 17 and 18 do to targets and clears, on a copy of BG3's state.
struct Attach {
    const void *tex;
    int slice, level;
    int load, store;
    float c[4];
};
struct PassDesc {
    Attach color[8], depth, stencil;
    int colors, w, h, pad;
};
struct TexState {
    uint8_t pending, bits, type, stencil;
    float v[4];
};
struct Targets {
    std::map<Tex *, TexState> tex;
    uint8_t cf[8]{};
    float cv[8][4]{};
    uint8_t df = 0;
    float dz = 0, ds = 0;
    const uint8_t *rp = nullptr, *fb = nullptr;
    int sub = -1;
    const char *bad = nullptr;
    void load(const void *r) {
        memcpy(cf, (char *)r + 0x2c08, 8);
        memcpy(cv, (char *)r + 0x2c10, sizeof cv);
        df = at<uint8_t>(r, 0x2c90);
        dz = at<float>(r, 0x2c94);
        ds = at<float>(r, 0x2c98);
    }
    TexState &state(Tex *t) {
        auto i = tex.find(t);
        if (i == tex.end()) {
            TexState s{t[0x58], t[0x59], t[0x70], t[0x71], {}};
            memcpy(s.v, t + 0x60, 16);
            i = tex.emplace(t, s).first;
        }
        return i->second;
    }
    static bool equal(const uint8_t *a, const uint8_t *b) {
        int n = at<int>(a, 0xc), m = at<int>(a, 0x24);
        if (n != at<int>(b, 0xc) || m != at<int>(b, 0x24) || at<int>(a, 0x10) != at<int>(b, 0x10) || a[0x14] != b[0x14])
            return false;
        return !memcmp(at<void *>(a, 0), at<void *>(b, 0), n * 4ull) &&
               (!m || !memcmp(at<void *>(a, 0x18), at<void *>(b, 0x18), m * 4ull));
    }
    void mark(const uint8_t *c) {
        auto *t = read<Tex *>(c, 8);
        if (!t) return;
        auto &s = state(t);
        s.pending = 1;
        if (at<void *>(t, 0x40)) s.bits |= 0x3f;
        if (c[0] == PendingColorClear)
            memcpy(s.v, c + 0x20, 16);
        else {
            s.type = c[0x12];
            s.v[0] = read<float>(c, 0x14);
            s.stencil = c[0x18];
        }
    }
    void pass(const uint8_t *c) {
        rp = read<const uint8_t *>(c, 8);
        fb = read<const uint8_t *>(c, 0x10);
        auto *v = (const uint8_t *)((uintptr_t(c) + 0x2f) & ~uintptr_t(15));
        auto *att = at<const uint8_t *>(rp, 0);
        for (int i = 0, n = MIN(at<int>(fb, 0xc), read<int>(c, 0x18)); i < n; i++) {
            auto *a = att + 0x2c * i;
            if (!a[0x28]) {
                if (i >= 8) {
                    bad = "attachments";
                    return;
                }
                cf[i] = at<int>(a, 0xc) == 1;
                if (cf[i]) memcpy(cv[i], v + 16 * i, 16);
            } else if (at<int>(a, 0x14) == 1 || at<int>(a, 0x1c) == 1) {
                df = 1;
                dz = at<float>(v, 16 * i + 8);
                ds = at<float>(v, 16 * i + 12);
            } else
                df = 0;
        }
    }
    void end() {
        rp = fb = nullptr;
        sub = -1;
    }
    bool begin(const uint8_t *c, PassDesc &p) { // whether a new encoder opens
        if (!rp || !fb) {
            bad = "subpass outside a pass";
            return false;
        }
        int idx = read<int>(c, 4), prev = sub;
        auto *subs = at<const uint8_t *>(rp, 0x10);
        if (idx < 0) {
            bad = "subpass index";
            return false;
        }
        sub = idx;
        if (prev >= 0 && equal(subs + 0x28 * prev, subs + 0x28 * idx)) return false;
        memset(&p, 0, sizeof p);
        auto *s = subs + 0x28 * idx, *att = at<const uint8_t *>(rp, 0), *ent = at<const uint8_t *>(fb, 0);
        auto *ci = at<const int *>(s, 0);
        p.colors = at<int>(s, 0xc);
        if (p.colors > 8) {
            bad = "colours";
            return false;
        }
        for (int j = 0; j < p.colors; j++) {
            int a = ci[j];
            if (a < 0 || a >= 8) {
                bad = "colour index";
                return false;
            }
            auto *e = ent + 0x18 * a, *x = att + 0x2c * a;
            auto *t = at<Tex *>(e, 0);
            auto &q = p.color[j];
            auto &st = state(t);
            q.tex = at<void *>(t, 0x38);
            q.slice = MAX(at<int16_t>(e, 8), 0);
            q.level = MAX(at<int>(e, 0x10), 0);
            q.store = at<int>(x, 0x10) == 3;
            if (cf[a] || st.pending) {
                q.load = MTLLoadActionClear;
                memcpy(q.c, st.pending ? st.v : cv[a], 16);
                st.pending = 0;
                cf[a] = 0;
            } else
                q.load = at<int>(x, 0xc) ? MTLLoadActionLoad : MTLLoadActionDontCare;
        }
        int d = at<int>(s, 0x10);
        if (d != -1) {
            auto *e = ent + 0x18 * d, *x = att + 0x2c * d;
            auto *t = at<Tex *>(e, 0);
            auto &st = state(t);
            auto &D = p.depth, &S = p.stencil;
            const void *m = at<void *>(t, 0x38);
            if (!m) {
                bad = "no depth texture";
                return false;
            }
            auto pf = ((id<MTLTexture>)obj(m)).pixelFormat;
            int sl = at<int16_t>(e, 8);
            bool bit = false;
            if (pf == MTLPixelFormatStencil8)
                S.tex = m;
            else {
                D.tex = m;
                if (sl != -1) {
                    D.slice = sl;
                    uint8_t mask = uint8_t(1u << sl);
                    if (st.bits & mask) {
                        st.bits &= ~mask;
                        bit = true;
                    }
                }
                S.tex = pf == MTLPixelFormatDepth16Unorm || pf == MTLPixelFormatDepth32Float ? nullptr : m;
            }
            D.store = at<int>(x, 0x18) != 0;
            S.store = at<int>(x, 0x20) != 0;
            bool pend = bit || st.pending;
            int ty;
            float z, sv;
            if (!pend && !df) {
                D.load = at<int>(x, 0x14) ? MTLLoadActionLoad : MTLLoadActionDontCare;
                S.load = at<int>(x, 0x1c) ? MTLLoadActionLoad : MTLLoadActionDontCare;
            } else {
                if (pend) {
                    ty = st.type;
                    z = st.v[0];
                    sv = st.stencil;
                    st.pending = 0;
                } else {
                    bool dl = at<int>(x, 0x14) == 1, sc = at<int>(x, 0x1c) == 1;
                    ty = dl && sc ? 2 : dl ? 0 : sc ? 1 : 3;
                    z = dz;
                    sv = int(ds);
                    if (!(t[0x24] & 1)) df = 0;
                }
                D.load = ty == 0 || ty == 2 ? MTLLoadActionClear : MTLLoadActionLoad;
                S.load = ty == 0 ? MTLLoadActionDontCare : ty == 1 || ty == 2 ? MTLLoadActionClear : MTLLoadActionLoad;
                if (ty == 0 || ty == 2) D.c[0] = z;
                if (ty == 1 || ty == 2) S.c[0] = sv;
            }
            if (!D.tex) D = {};
            if (!S.tex) S = {};
        }
        int a = p.colors ? ci[0] : d;
        if (a < 0) {
            bad = "no attachments";
            return false;
        }
        auto *t = at<Tex *>(ent + 0x18 * a, 0);
        p.w = at<int>(t, 0x10);
        p.h = at<int>(t, 0x14);
        return true;
    }
    bool sampled(Tex *t) {
        if (!(t[0x24] & 8)) return false;
        auto i = tex.find(t);
        if (i == tex.end() ? !t[0x58] : !i->second.pending) return false;
        state(t).pending = 0;
        return true;
    } // BG3 clears a pending colour target when it is bound
};
}

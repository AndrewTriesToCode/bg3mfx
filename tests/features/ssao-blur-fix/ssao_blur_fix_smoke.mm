// SSAOBlurFix.mm on the 13 instructions that it changes, from each supported build's table: the record they write with the fix, and
// after a failure of the renderer.
#include "features/ssao-blur-fix/SSAOBlurFix.mm"
#include "features/metal4-renderer/RendererInternal.h"
#include <cstdio>
#include <libkern/OSCacheControl.h>
#include <pthread.h>
#include <sys/mman.h>
// x19: the record - 8, x20: the ring buffer, as BG3 holds them
extern "C" void *ssaoRun(void *ring, void *recordLess8, const void *code);
asm(R"(
.text
.p2align 2
_ssaoRun:
    stp x19, x20, [sp, #-32]!
    stp x21, x30, [sp, #16]
    mov x20, x0
    mov x19, x1
    blr x2
    mov x0, x20
    ldp x21, x30, [sp, #16]
    ldp x19, x20, [sp], #32
    ret
)");
int main() {
    int bad = 0;
    auto expect = [&](bool ok, const char *s) {
        printf("%s  %s\n", ok ? "  ok " : " FAIL", s);
        bad += !ok;
    };
    struct Ring {
        void *slots[4];
        void *gpu;
        uint32_t counter, pad;
    } ring{};
    int slot[4];
    for (int i = 0; i < 4; i++) ring.slots[i] = &slot[i];
    auto *code = (uint32_t *)mmap(nullptr, 0x4000, PROT_READ | PROT_WRITE | PROT_EXEC, MAP_PRIVATE | MAP_ANON | MAP_JIT, -1, 0);
    if (code == MAP_FAILED) {
        printf(" FAIL  no memory for code\n");
        return 1;
    }
    for (const auto *build : BG3MFXBuild::Builds) {
        const uint32_t *o = build->SSAOBlur.BindOriginal;
        uint32_t *island = code + 64, w[17] = {0xaa1e03ea}; /* mov x10, x30 */
        memcpy(w + 1, o, 13 * 4);
        expect(o[1] == 0x52800115 && o[5] == 0xf9000414 && o[11] == 0x39000015,
               "BG3 loads command 8, stores the buffer, then the command");
        w[1 + 4] = w[1 + 6] = w[1 + 7] = w[1 + 8] = 0xd503201f;
        w[1 + 12] = 0xaa0a03fe;
        w[14] = 0xd65f03c0; // no call for the record, no view constant; mov x30, x10; ret in place of the branch
        uint32_t words[4], call;
        encode(words, call, uintptr_t(code + 1 + Site::BufferWord), uintptr_t(island));
        w[1 + Site::BufferWord] = call;
        pthread_jit_write_protect_np(0);
        memcpy(code, w, sizeof w);
        memcpy(island, words, sizeof words);
        pthread_jit_write_protect_np(1);
        sys_icache_invalidate(code, 0x4000);
        auto record = [&](uint8_t &op) {
            alignas(8) uint8_t r[8 + 0x28];
            memset(r, 0xa5, sizeof r);
            void *x20 = ssaoRun(&ring, r, code);
            void *b;
            memcpy(&b, r + 16, 8);
            op = r[8];
            return x20 == &ring ? b : nullptr;
        };
        uint8_t op = 0;
        bool ok = true;
        BG3MFXSSAOFixed = true;
        for (uint32_t n : {0u, 1u, 2u, 3u, 4u, 0x7fffffffu, 0xffffffffu}) {
            ring.counter = n;
            ok &= record(op) == ring.slots[n & 3] && op == 7;
        }
        expect(ok, "with the fix: command 7 with the slot just written");
        expect(release() && record(op) == &ring && op == 8, "after a failure: BG3's own command 8 with the ring buffer");
    }
    BG3MFXSSAOFixed = true;
    BG3MFXRendererOnRelease(release);
    BG3MFXRendererTook();
    BG3MFXRendererHasStopped();
    expect(BG3MFXRendererRelease() && !BG3MFXSSAOFixed, "a failure of the renderer turns it off");
    printf("%d failed\n", bad);
    return bad;
}

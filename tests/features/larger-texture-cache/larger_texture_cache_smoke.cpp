#include "common/native/SupportedBuild.h"
#include "features/larger-texture-cache/LargerTextureCache.h"
#include <cstdio>
#include <cstring>
#include <libkern/OSCacheControl.h>
#include <pthread.h>
#include <sys/mman.h>

// Checks larger-texture-cache's sizes against Granite's limits, and runs the
// patch's own instructions on a stand-in for BG3's code. Synthetic, CPU only.
using namespace LargerTextureCache;

int main() {
    int failures = 0;
    auto check = [&](bool ok, const char *what) { if (!ok) { std::printf("Failed: %s\n", what); ++failures; } };
    // The rule.
    check(Factor(0) == FactorOne && Factor(16 * GiB) == FactorOne, "BG3's own size up to 16 GiB of GPU memory");
    check(Scaled(uint32_t(NativeBytes), Factor(32 * GiB)) == 4 * GiB, "an eighth of the GPU memory");
    check(Scaled(uint32_t(NativeBytes), Factor(64 * GiB)) == LargestBytes && Factor(~0ull) == Factor(64 * GiB), "8 GiB at most");
    // Granite: tiles of 144x144 and 72x72 BC3 pixels, 113 by 105 to a slice,
    // and seven bits for the slice in each lookup table entry.
    const uint64_t slice = 113 * 105 * (144 * 144 + 72 * 72);
    check((LargestBytes + slice - 1) / slice <= 128, "slices fit the lookup table");
    for (const BG3MFXBuild::Build *build : BG3MFXBuild::Builds)
        check(build->TextureCache.SizeLoadOriginal[0] == 0xb94df263, build->Version);

    // The patch, in a page of its own: BG3's load stands in the middle of a
    // function that puts its argument in x19 and returns x3.
    void *page = mmap(nullptr, 0x4000, PROT_READ | PROT_WRITE | PROT_EXEC, MAP_PRIVATE | MAP_ANON | MAP_JIT, -1, 0);
    check(page != MAP_FAILED, "a page for code");
    if (page != MAP_FAILED) {
        uint32_t *code = static_cast<uint32_t *>(page);
        const uint32_t load = BG3MFXBuild::Builds[0]->TextureCache.SizeLoadOriginal[0];
        const uintptr_t site = reinterpret_cast<uintptr_t>(code + 2), island = reinterpret_cast<uintptr_t>(code + 64);
        const uint32_t factor = Factor(uint64_t(51.84 * GiB));
        pthread_jit_write_protect_np(0);
        code[0] = 0xa9bf7bf3;  // stp x19, x30, [sp, #-16]!
        code[1] = 0xaa0003f3;  // mov x19, x0
        code[2] = BG3MFXBranch(site, island);
        code[3] = 0xaa0303e0;  // mov x0, x3
        code[4] = 0xa8c17bf3;  // ldp x19, x30, [sp], #16
        code[5] = 0xd65f03c0;  // ret
        EncodeIsland(code + 64, island, site, load, factor);
        pthread_jit_write_protect_np(1);
        sys_icache_invalidate(page, 0x4000);
        alignas(8) char manager[0xe00] = {};
        for (uint32_t bytes : {0x80000000u, 0x40000000u, 0x28000000u, 0x18000000u}) {
            memcpy(manager + 0xdf0, &bytes, 4);
            const uint64_t size = reinterpret_cast<uint64_t (*)(const void *)>(page)(manager);
            check(size == Scaled(bytes, factor) && size > bytes, "the patched load");
        }
    }
    if (!failures) std::printf("Larger texture cache: sizes, limits and patch passed.\n");
    return failures ? 1 : 0;
}

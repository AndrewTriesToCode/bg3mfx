#include "common/native/SupportedBuild.h"
#include "features/faster-texture-streaming/FasterTextureStreaming.h"
#include <cstdio>
#include <libkern/OSCacheControl.h>
#include <pthread.h>
#include <sys/mman.h>

// Checks faster-texture-streaming's instruction against BG3's, and runs it.
// Synthetic, CPU only.
using namespace FasterTextureStreaming;

int main() {
    int failures = 0;
    auto check = [&](bool ok, const char *what) { if (!ok) { std::printf("Failed: %s\n", what); ++failures; } };
    for (const BG3MFXBuild::Build *build : BG3MFXBuild::Builds)
        check(build->TextureStreaming.DecodeSlotsOriginal[0] == MoveCount(64), build->Version);
    void *page = mmap(nullptr, 0x4000, PROT_READ | PROT_WRITE | PROT_EXEC, MAP_PRIVATE | MAP_ANON | MAP_JIT, -1, 0);
    check(page != MAP_FAILED, "a page for code");
    if (page != MAP_FAILED) {
        uint32_t *code = static_cast<uint32_t *>(page);
        pthread_jit_write_protect_np(0);
        code[0] = MoveCount(DecodeSlots);
        code[1] = 0xaa0903e0;  // mov x0, x9
        code[2] = 0xd65f03c0;  // ret
        pthread_jit_write_protect_np(1);
        sys_icache_invalidate(page, 12);
        check(reinterpret_cast<uint64_t (*)()>(page)() == DecodeSlots, "the decoding limit");
    }
    if (!failures) std::printf("Faster texture streaming: decoding limit passed.\n");
    return failures ? 1 : 0;
}

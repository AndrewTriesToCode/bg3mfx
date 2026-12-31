#pragma once
// Sizes and code for larger-texture-cache. No Metal and no BG3 state, so the
// test can check both.
#include "common/native/CodePatch.h"
#include <cstdint>

namespace LargerTextureCache {
// BG3's cache is a fixed 2 GiB at the highest Texture Quality, whatever the
// Mac's memory. The factor lets it be an eighth of the recommended GPU memory
// instead: never less than BG3's own size, never more than 8 GiB, the largest
// size considered. BG3's sizes for the other qualities grow by the same factor.
inline constexpr uint64_t GiB = 1ull << 30;
inline constexpr uint64_t NativeBytes = 2 * GiB, LargestBytes = 8 * GiB, MemoryShare = 8;
// The factor is in 1/256ths, so that the patch can multiply and shift.
inline constexpr uint32_t FactorOne = 256;
constexpr uint32_t Factor(uint64_t recommendedBytes) {
    uint64_t bytes = recommendedBytes / MemoryShare;
    if (bytes < NativeBytes) bytes = NativeBytes;
    if (bytes > LargestBytes) bytes = LargestBytes;
    return uint32_t(bytes / (NativeBytes / FactorOne));
}
constexpr uint64_t Scaled(uint32_t bytes, uint32_t factor) { return uint64_t(bytes) * factor / FactorOne; }

// The island: BG3's own load of its 32-bit size, then the multiplication into
// the 64-bit argument Granite takes. x16 is free here: BG3 sets every register
// it reads next.
inline constexpr size_t IslandWords = 6;
inline void EncodeIsland(uint32_t words[IslandWords], uintptr_t island, uintptr_t site, uint32_t load, uint32_t factor) {
    words[0] = load;        // ldr w3, [x19, #0xdf0]
    words[1] = 0x18000090;  // ldr w16, factor (words[5])
    words[2] = 0x9bb07c63;  // umull x3, w3, w16
    words[3] = 0xd348fc63;  // lsr x3, x3, #8
    words[4] = BG3MFXBranch(island + 16, site + 4);
    words[5] = factor;
}
}

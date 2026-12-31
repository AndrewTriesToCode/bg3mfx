#pragma once
// Values and code for faster-texture-streaming. No BG3 state, so the test can
// run the patch's own instructions.
#include <cstdint>

namespace FasterTextureStreaming {
// Tiles Granite may decode at once. BG3 leaves it at Granite's default, 64; one
// upload takes at most 128 tiles, so more slots than that would only wait.
inline constexpr uint32_t DecodeSlots = 128;
// mov w9, #value
constexpr uint32_t MoveCount(uint32_t value) { return 0x52800009 | (value & 0xffff) << 5; }
}

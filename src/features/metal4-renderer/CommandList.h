#pragma once
#include <cstddef>
#include <cstdint>
#include <cstring>

// BG3's recorded render commands (rf::RendererCommandBuffer), as its Submit
// replays them. Workers append commands to a chain of pages; each command
// starts with its number, and is preceded by padding whose first byte is the
// command's alignment. Sizes and fields are from Submit's handlers in the
// supported build. Nothing here writes to a list.
namespace BG3MFXCommandList {

struct Page {
    const uint8_t *data;
    uint32_t bytes, reserved0;
    uint32_t count, reserved1;
    const Page *next;
};
static_assert(offsetof(Page, count) == 0x10 && offsetof(Page, next) == 0x18, "BG3's page layout");

// rf::RendererCommandBuffer.
namespace Layout {
inline constexpr size_t FirstPage = 0x08;     // Page*
inline constexpr size_t FirstCallback = 0x20; // Page* of {object, function}, called after replay
inline constexpr size_t Renderer = 0x38;      // rf::metal::MetalRenderer*
inline constexpr size_t Recorded = 0x81;      // u8: has commands to replay
inline constexpr size_t Immediate = 0x82;     // u8: recorded straight into Metal, not deferred
}

enum Command : uint8_t {
    ResetBindCache = 3, SetConstants = 7, SetDynamicConstants = 8, PendingColorClear = 9, ClearPending = 10,
    ClearDepth = 11, ClearTextures = 13, ClearBuffer = 14, BeginRenderPass = 15, BeginComputePass = 16,
    BeginSubPass = 17, EndPass = 18, BeginBlit = 19, EndBlit = 20, SetBlend = 21, SetRasterizer = 22,
    SetDepthStencil = 23, SetShader = 24, SetVertexFormat = 25, SetVertexBuffer = 26, SetVertexMetalBuffer = 27,
    SetIndexBuffer = 28, SetIndexMetalBuffer = 29, SetTopology = 30, SetTexture = 31, SetTextures = 32,
    SetBuffer = 34, SetSampler = 38, SetBufferOffset = 39, SetViewport = 40, SetScissor = 41,
    ScissorToViewport = 42, PrepareDraw = 43, Draw = 46, DrawIndexed = 47, DrawIndexedInstanced = 48, Dispatch = 49,
};

template<class T> T read(const uint8_t *command, size_t offset) {
    T value; memcpy(&value, command + offset, sizeof value); return value;
}

// The command's size in bytes, or 0 for a number Submit has no size for.
inline size_t size(const uint8_t *command) {
    static constexpr uint8_t sizes[] = {
        // 3: 0x08, 4 onwards
        0x08, 0x01, 0x20, 0x28, 0x28, 0x28, 0x30, 0x18, 0x20, 0,    // 3-12
        0x28, 0x18, 0, 0x02, 0x08, 0x01, 0x02, 0x02, 0x18, 0x10,    // 13-22 (15 varies)
        0x18, 0x10, 0x10, 0x18, 0x18, 0x18, 0x18, 0x02, 0x28, 0,    // 23-32 (32 varies)
        0x18, 0x20, 0x20, 0x20, 0, 0x20, 0x18, 0x14, 0x14, 0x01,    // 33-42
        0x88, 0x01, 0, 0x0c, 0x10, 0x18, 0x20, 0x18, 0x28, 0x18,    // 43-52
        0x18, 0x28, 0x28, 0x20, 0x30, 0x48, 0x10, 0x20, 0, 0,       // 53-62
        0, 0, 0x40, 0x10,                                           // 63-66
    };
    uint8_t number = command[0];
    if (number == BeginRenderPass) return size_t(read<int32_t>(command, 0x18)) * 16 + 0x2f;
    if (number == SetTextures) return size_t(read<uint32_t>(command, 4)) * 8 + 0x14;
    return number >= 3 && size_t(number - 3) < sizeof sizes ? sizes[number - 3] : 0;
}

enum class Result : uint8_t { Complete, UnknownCommand, BadAlignment, OutOfPage };

// Calls visit(const uint8_t *command) for each command in order. Stops before
// the first one it can't size or that would leave its page.
template<class Visitor> Result walk(const Page *page, Visitor &&visit) {
    for (; page; page = page->next) {
        const uint8_t *at = page->data, *end = at + page->bytes;
        for (uint32_t i = 0; i < page->count; ++i) {
            if (at >= end) return Result::OutOfPage;
            uintptr_t alignment = *at;
            if (!alignment || (alignment & (alignment - 1))) return Result::BadAlignment;
            const uint8_t *command = at + alignment - uintptr_t(at) % alignment;
            if (command >= end) return Result::OutOfPage;
            size_t bytes = size(command);
            if (!bytes) return Result::UnknownCommand;
            if (command + bytes > end) return Result::OutOfPage;
            visit(command);
            at = command + bytes;
        }
    }
    return Result::Complete;
}

}

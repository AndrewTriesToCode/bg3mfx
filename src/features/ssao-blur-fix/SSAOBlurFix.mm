#include "common/native/SupportedBuild.h"
#include "common/native/CodePatch.h"
#include "common/Feature.h"
#include "features/metal4-renderer/Renderer.h"
#include <atomic>
#include <cstring>

// BG3 records the blur direction as "this ring buffer, whatever is newest at
// replay" (command 8), so both passes blur vertically. The fix records the slot
// just written (command 7). One instruction of BG3 is patched once, before the
// game runs, to call BG3MFXSSAOBind, which picks one or the other by a flag.
// After a failure of the renderer only the flag changes: BG3's code can't be
// changed safely while its workers may be running it.
extern "C" {
__attribute__((visibility("hidden"), used)) std::atomic<bool> BG3MFXSSAOFixed{false};
__attribute__((visibility("hidden"))) void BG3MFXSSAOBind();
}
static_assert(sizeof BG3MFXSSAOFixed == 1, "read as a byte below");
// In place of BG3's `str x20, [x0, #8]`. x20: the ring buffer (slots at 0, counter at 0x28), x0: the new record, w21: the
// command, 8, which BG3 stores after this. Only x9 is free; the caller has saved x30.
asm(R"(
.text
.p2align 2
.private_extern _BG3MFXSSAOBind
_BG3MFXSSAOBind:
    adrp x9, _BG3MFXSSAOFixed@PAGE
    ldrb w9, [x9, _BG3MFXSSAOFixed@PAGEOFF]
    cbz w9, 1f
    mov w21, #7
    ldr w9, [x20, #0x28]
    and w9, w9, #3
    ldr x9, [x20, w9, uxtw #3]
    str x9, [x0, #8]
    ret
1:  str x20, [x0, #8]
    ret
)");
namespace {
namespace Site = BG3MFXBuild::SSAOBlur;
constexpr size_t islandBytes = BG3MFXBuild::Islands::SSAOBlur.bytes;
static_assert(islandBytes >= 16);
// The jump to BG3MFXSSAOBind, near enough for BG3's code to reach, and the call to it.
void encode(uint32_t island[4], uint32_t &call, uintptr_t callAt, uintptr_t islandAt) {
    const auto target = reinterpret_cast<uintptr_t>(BG3MFXSSAOBind);
    island[0] = 0x58000049;
    island[1] = 0xd61f0120;
    memcpy(island + 2, &target, 8); // ldr x9, #8; br x9; the address
    call = 0x94000000 | (BG3MFXBranch(callAt, islandAt) & 0x03ffffff);
}
bool release() {
    BG3MFXSSAOFixed.store(false);
    return true;
}
BOOL install(const BG3MFXFeatureContext &context, NSError **error) {
    auto fail = [&](NSString *message) {
        if (error) *error = [NSError errorWithDomain:@"BG3MFXSSAOBlurFix" code:1 userInfo:@{NSLocalizedDescriptionKey : message}];
        return NO;
    };
    const auto &native = BG3MFXBuild::Active().SSAOBlur;
    const uintptr_t bind = native.Bind + context.slide, call = bind + Site::BufferWord * 4;
    const uintptr_t island = BG3MFXBuild::HeaderPadding + context.slide + BG3MFXBuild::Islands::SSAOBlur.offset;
    if (memcmp(reinterpret_cast<const void *>(bind), native.BindOriginal, sizeof native.BindOriginal))
        return fail(@"Unsupported SSAO blur constant binding.");
    for (size_t i = 0; i < islandBytes; ++i)
        if (reinterpret_cast<const uint8_t *>(island)[i]) return fail(@"SSAO blur island space is in use.");
    if (!BG3MFXBranchReaches(call, island)) return fail(@"The SSAO blur island is out of range.");
    uint32_t words[4], branch;
    encode(words, branch, call, island);
    if (BG3MFXPatchCode({{island, islandBytes}, {call, 4}}, [&] {
            memcpy(reinterpret_cast<void *>(island), words, sizeof words);
            memcpy(reinterpret_cast<void *>(call), &branch, 4);
        }) == BG3MFXCodePatchResult::NotWritable)
        return fail(@"Could not make the SSAO blur binding writable.");
    BG3MFXRendererOnRelease(release);
    BG3MFXSSAOFixed.store(true);
    return YES;
}
const char *const ssaoBlurFixRequires[] = {"metal4-renderer", nullptr};
}
BG3MFX_FEATURE(ssaoBlurFix, {"ssao-blur-fix", ssaoBlurFixRequires, true, install, nullptr});

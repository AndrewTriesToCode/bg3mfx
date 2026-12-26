#import <Foundation/Foundation.h>
#include "common/Feature.h"
#include "common/native/CodePatch.h"
#include "features/scripting-engine-improvements/ScriptingEngineImprovements.h"
#include <libkern/OSCacheControl.h>
#include <setjmp.h>
#include <cstring>

// Two changes to BG3's copy of Lua 5.3 (README.md). Neither changes what a
// script does.

namespace {
namespace Collector = BG3MFXBuild::LuaGarbageCollection;
namespace Islands = BG3MFXBuild::Islands;

// Memory cleanup. BG3 turns Lua's automatic collector off and steps it by hand,
// every frame for the client's states and every tick for the server's. A step
// asked for between two cycles starts the next one at once, so the collector
// never rests, however little there is to collect. This entry hook on lua_gc
// answers such a step with "cycle finished", which ends BG3's stepping loop,
// until the state has grown. A cycle already running, and every other request,
// is Lua's.
using Collect = int (*)(void *state, int what, int data);
Collect originalCollect;

int collectHook(void *state, int what, int data) {
    if (what == Collector::OptionStep && data == 0 && BG3MFXScriptingEngine::Resting(state)) return 1;
    return originalCollect(state, what, data);
}

// Error jumps. BG3's Lua was built without LUA_USE_POSIX, so every protected
// call (luaD_rawrunprotected) uses setjmp and every error (luaD_throw) longjmp.
// On macOS these also save and restore the signal mask and alternate signal
// stack: two system calls per protected call. POSIX Lua uses _setjmp/_longjmp,
// which skip them; Lua never changes either, so behavior is unchanged. Each call
// is redirected through a tail-jump island, so the stub's caller and return
// address match.
struct Jumps { uintptr_t throwCall, protectCall, island; };

const char *checkJumps(const BG3MFXBuild::Build::LuaSites &native, const Jumps &jumps) {
    // `bl _longjmp` in luaD_throw and `bl _setjmp` in luaD_rawrunprotected, each
    // checked with the instructions before it.
    const auto *throwWords = reinterpret_cast<const uint32_t *>(jumps.throwCall - 8);
    const auto *protectWords = reinterpret_cast<const uint32_t *>(jumps.protectCall - 4);
    if (memcmp(throwWords, native.LongjmpBefore, sizeof native.LongjmpBefore) != 0 || throwWords[2] != native.LongjmpInstruction ||
        protectWords[0] != native.SetjmpBefore || protectWords[1] != native.SetjmpInstruction)
        return "unsupported error handling";
    for (size_t i = 0; i < Islands::Lua.bytes; ++i)
        if (*reinterpret_cast<const uint8_t *>(jumps.island + i)) return "the space for its error jumps is in use";
    if (!BG3MFXBranchReaches(jumps.throwCall, jumps.island) || !BG3MFXBranchReaches(jumps.protectCall, jumps.island + 16))
        return "the space for its error jumps is out of range";
    return nullptr;
}

const char *patchJumps(const Jumps &jumps) {
    auto result = BG3MFXPatchCode({{jumps.island, Islands::Lua.bytes}, {jumps.throwCall, 4}, {jumps.protectCall, 4}}, [&] {
        const uintptr_t targets[2] = {reinterpret_cast<uintptr_t>(&_longjmp), reinterpret_cast<uintptr_t>(&_setjmp)};
        for (unsigned i = 0; i < 2; ++i) {
            // ldr x16, #8; br x16; .quad target
            uint32_t code[4] = {0x58000050, 0xd61f0200, 0, 0};
            memcpy(code + 2, &targets[i], 8);
            memcpy(reinterpret_cast<void *>(jumps.island + i * 16), code, sizeof code);
        }
        sys_icache_invalidate(reinterpret_cast<void *>(jumps.island), Islands::Lua.bytes);
        // _longjmp also unwinds setjmp buffers, so redirect the throw first: no
        // _setjmp buffer can ever reach the original longjmp.
        uint32_t call = 0x94000000 | (BG3MFXBranch(jumps.throwCall, jumps.island) & 0x03ffffff);
        memcpy(reinterpret_cast<void *>(jumps.throwCall), &call, 4);
        call = 0x94000000 | (BG3MFXBranch(jumps.protectCall, jumps.island + 16) & 0x03ffffff);
        memcpy(reinterpret_cast<void *>(jumps.protectCall), &call, 4);
    });
    // Written but not executable again still counts as installed, not skipped.
    return result == BG3MFXCodePatchResult::NotWritable ? "only memory cleanup is improved, because its error handling is not writable" : nullptr;
}

BOOL installScriptingEngineImprovements(const BG3MFXFeatureContext &context, NSError **error) {
    auto fail = [&](const char *failure) {
        if (error)
            *error = [NSError errorWithDomain:@"BG3MFXScriptingEngineImprovements" code:1 userInfo:@{
                NSLocalizedDescriptionKey: [NSString stringWithFormat:@"Could not patch BG3's Lua: %s.", failure]}];
        return NO;
    };
    const auto &native = BG3MFXBuild::Active().Lua;
    const uintptr_t padding = BG3MFXBuild::HeaderPadding + context.slide, collect = native.Collect + context.slide;
    const Jumps jumps{native.LongjmpCall + context.slide, native.SetjmpCall + context.slide, padding + Islands::Lua.offset};
    // Check both changes before making either.
    if (const char *failure = checkJumps(native, jumps)) return fail(failure);
    // The instructions that show where Lua keeps what Resting reads.
    for (const auto &guard : Collector::Guards)
        if (*reinterpret_cast<const uint32_t *>(collect + guard.offset) != guard.word) return fail("unsupported collector");
    const uintptr_t island = padding + Islands::LuaGarbageCollection.offset;
    originalCollect = reinterpret_cast<Collect>(island + BG3MFXEntryOriginalOffset);
    if (const char *failure = BG3MFXHookEntry(collect, native.CollectFirst, island, reinterpret_cast<void *>(collectHook)))
        return fail(failure);
    if (const char *failure = patchJumps(jumps)) return fail(failure);
    return YES;
}
}
BG3MFX_FEATURE(scriptingEngineImprovements, {"scripting-engine-improvements", nullptr, true, installScriptingEngineImprovements, nullptr});

#import <Foundation/Foundation.h>
#include "common/Feature.h"
#include "common/native/CodePatch.h"
#include "features/lua-garbage-collection/LuaGarbageCollection.h"

// BG3 turns Lua's automatic collector off and steps it by hand, every frame for
// the client's states and every tick for the server's. A step asked for between
// two cycles starts the next one at once, so the collector never rests, however
// little there is to collect (README.md). This entry hook on lua_gc answers
// such a step with "cycle finished", which ends BG3's stepping loop, until the
// state has grown. A cycle already running, and every other request, is Lua's.
namespace {
namespace Sites = BG3MFXBuild::LuaGarbageCollection;
using Collect = int (*)(void *state, int what, int data);
Collect originalCollect;

int collectHook(void *state, int what, int data) {
    if (what == Sites::OptionStep && data == 0 && BG3MFXLuaGarbageCollection::Resting(state)) return 1;
    return originalCollect(state, what, data);
}

BOOL installLuaGarbageCollection(const BG3MFXFeatureContext &context, NSError **error) {
    auto fail = [&](const char *failure) {
        if (error)
            *error = [NSError errorWithDomain:@"BG3MFXLuaGarbageCollection" code:1 userInfo:@{
                NSLocalizedDescriptionKey: [NSString stringWithFormat:@"Could not hook BG3's Lua garbage collection: %s.", failure]}];
        return NO;
    };
    const auto &native = BG3MFXBuild::Active().LuaGarbageCollection;
    const uintptr_t collect = native.Collect + context.slide;
    // The instructions that show where Lua keeps what Resting reads.
    for (const auto &guard : Sites::Guards)
        if (*reinterpret_cast<const uint32_t *>(collect + guard.offset) != guard.word) return fail("unsupported collector");
    const uintptr_t island = BG3MFXBuild::HeaderPadding + context.slide + BG3MFXBuild::Islands::LuaGarbageCollection.offset;
    originalCollect = reinterpret_cast<Collect>(island + BG3MFXEntryOriginalOffset);
    if (const char *failure = BG3MFXHookEntry(collect, native.CollectFirst, island, reinterpret_cast<void *>(collectHook)))
        return fail(failure);
    return YES;
}
}
BG3MFX_FEATURE(luaGarbageCollection, {"lua-garbage-collection", nullptr, true, installLuaGarbageCollection, nullptr});

#pragma once
#include "common/native/SupportedBuild.h"
#include <cstdint>
#include <cstring>

namespace BG3MFXLuaGarbageCollection {
// A new cycle starts once a state uses this much more memory than it kept at
// the end of its last cycle. Small on purpose: Lua finalizes a cycle's dead
// objects in batches that double, so a longer rest makes a longer worst frame.
inline constexpr int64_t GrowthBytes = 512 << 10;

// Whether `state` (a lua_State) is between two cycles and has not grown enough
// to need the next. Reads only that state, so it is as safe as the step it
// replaces.
inline bool Resting(const void *state) {
    namespace Layout = BG3MFXBuild::LuaGarbageCollection::Layout;
    const char *global;
    memcpy(&global, static_cast<const char *>(state) + Layout::StateGlobal, sizeof global);
    if (static_cast<uint8_t>(global[Layout::Phase]) != Layout::PhasePause) return false;
    int64_t total, debt, kept;
    memcpy(&total, global + Layout::TotalBytes, sizeof total);
    memcpy(&debt, global + Layout::Debt, sizeof debt);
    memcpy(&kept, global + Layout::Estimate, sizeof kept);
    return total + debt - kept < GrowthBytes;
}
}

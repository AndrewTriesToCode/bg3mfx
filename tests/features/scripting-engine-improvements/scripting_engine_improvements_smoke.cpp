// scripting-engine-improvements: when a state may skip a collection step. Synthetic
// states; nothing runs in BG3.
#include "features/scripting-engine-improvements/ScriptingEngineImprovements.h"
#include <cstdio>

namespace Layout = BG3MFXBuild::LuaGarbageCollection::Layout;

static bool resting(int64_t total, int64_t debt, int64_t kept, uint8_t phase) {
    char global[0x100] = {}, state[0x40] = {};
    const char *address = global;
    memcpy(state + Layout::StateGlobal, &address, sizeof address);
    memcpy(global + Layout::TotalBytes, &total, sizeof total);
    memcpy(global + Layout::Debt, &debt, sizeof debt);
    memcpy(global + Layout::Estimate, &kept, sizeof kept);
    global[Layout::Phase] = static_cast<char>(phase);
    return BG3MFXScriptingEngine::Resting(state);
}

int main() {
    int failures = 0;
    auto check = [&](bool ok, const char *what) {
        if (!ok) { ++failures; fprintf(stderr, "FAIL: %s\n", what); }
    };
    constexpr int64_t MB = 1 << 20, limit = BG3MFXScriptingEngine::GrowthBytes;
    constexpr uint8_t pause = Layout::PhasePause;
    check(resting(10 * MB, 0, 10 * MB, pause), "rests straight after a cycle");
    check(resting(10 * MB + limit - 1, 0, 10 * MB, pause), "rests below the growth limit");
    check(!resting(10 * MB + limit, 0, 10 * MB, pause), "collects at the growth limit");
    check(!resting(100 * MB, 0, 10 * MB, pause), "collects far above it");
    check(resting(8 * MB, 0, 10 * MB, pause), "rests when memory has shrunk");
    // Memory in use is the total plus the debt, whichever way Lua splits it.
    check(resting(20 * MB, -10 * MB, 10 * MB, pause), "counts a credit");
    check(!resting(8 * MB, 8 * MB, 10 * MB, pause), "counts a debt");
    check(!resting(limit, 0, 0, pause), "a new state is collected once it reaches the limit");
    for (uint8_t phase = 0; phase < pause; ++phase)
        check(!resting(10 * MB, 0, 10 * MB, phase), "a running cycle continues");
    if (failures) return 1;
    puts("Scripting engine improvements: growth limit, debt, a new state and running cycles passed.");
}

#include "features/metal4-renderer/RendererInternal.h"
#include <atomic>

// Whether the renderer draws, and who has to clean up after it.

namespace {
enum State { Waiting, Draws, Stopped };
std::atomic<int> state{Waiting};
std::atomic<bool> installed{false};
constexpr int Most = 8;
bool (*releases[Most])();
std::atomic<int> releaseCount{0};
}
void BG3MFXRendererSetInstalled() { installed.store(true); }
bool BG3MFXRendererInstalled() { return installed.load(); }
bool BG3MFXRendererDraws() { return state.load(std::memory_order_acquire) == Draws; }
bool BG3MFXRendererStopped() { return state.load(std::memory_order_acquire) == Stopped; }
void BG3MFXRendererOnRelease(bool (*release)()) { // from the installs, one after another
    const int n = releaseCount.load();
    if (n < Most) releases[n] = release, releaseCount.store(n + 1, std::memory_order_release);
}
void BG3MFXRendererTook() {
    int was = Waiting;
    state.compare_exchange_strong(was, Draws);
}
void BG3MFXRendererHasStopped() { state.store(Stopped, std::memory_order_release); }
bool BG3MFXRendererRelease() {
    static bool done[Most];
    bool all = true;
    for (int i = 0, n = releaseCount.load(std::memory_order_acquire); i < n; i++)
        if (!done[i] && !(done[i] = releases[i]())) all = false;
    return all;
}

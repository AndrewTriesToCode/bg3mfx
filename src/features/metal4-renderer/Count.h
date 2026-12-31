// Count.h : counts that the tests read. Nothing in the game's build.
#pragma once
#ifdef BG3MFX_METAL4_TEST
#include <atomic>
#include <cstdint>
struct Count : std::atomic<uint32_t> {
    Count() : std::atomic<uint32_t>(0) {}
    using std::atomic<uint32_t>::operator=;
};
#else
struct Count {
    void operator++(int) const {}
};
#endif

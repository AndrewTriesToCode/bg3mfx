// Wait.h : CPU waits for the GPU with a limit that only a GPU that stands still reaches. Time asleep does not count, and neither
// does time in which the GPU got on.
#pragma once
#import <Metal/Metal.h>
#include <ctime>
static inline uint64_t awakeMs() { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000000; } // stops while the Mac sleeps
static inline bool gpuReached(id<MTLSharedEvent> e, uint64_t value, uint32_t limitMs) {
    uint64_t seen = e.signaledValue, since = awakeMs();
    for (;;) {
        const uint64_t spent = awakeMs() - since;
        if ([e waitUntilSignaledValue:value timeoutMS:spent < limitMs ? limitMs - spent : 1]) return true;
        const uint64_t v = e.signaledValue;
        if (v >= value) return true;
        if (v != seen) {
            seen = v;
            since = awakeMs();
            continue;
        }
        if (awakeMs() - since >= limitMs) return false;
    }
}

#pragma once
#import <Metal/Metal.h>

// Protected by the renderer guard. Both queues and several frames in flight
// can report the same outage. Only failures from the current attempt count.
struct TemporalRecovery {
    enum Action { Ignore, ResetHistory, Retry, FallBack };
    uint64_t generation = 0;
    bool retried = false;

    void selectionChanged() {
        ++generation;
        retried = false;
    }

    Action completion(uint64_t attempt, MTLCommandBufferStatus status, NSError *error) {
        if (attempt != generation || status == MTLCommandBufferStatusCompleted) return Ignore;
        // Metal also calls the completion handler on an abandoned recording.
        if (status == MTLCommandBufferStatusNotEnqueued && !error) return ResetHistory;
        bool timeout = ([error.domain isEqualToString:MTLCommandBufferErrorDomain] &&
                        error.code == MTLCommandBufferErrorTimeout) ||
                       ([error.domain isEqualToString:MTL4CommandQueueErrorDomain] &&
                        error.code == MTL4CommandQueueErrorTimeout);
        if (status == MTLCommandBufferStatusError && !retried && timeout) {
            retried = true;
            ++generation;
            return Retry;
        }
        return FallBack;
    }
};

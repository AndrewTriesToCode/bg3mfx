#pragma once
// Paces a loop at a fixed rate by sleeping until absolute deadlines, so one
// late wake does not delay the ticks after it. The sleep is a critical kqueue
// timer because macOS delays the others to group wakes together:
// mach_wait_until ran up to 8 ms late here, and this under 0.1 ms.
#include <cstdint>
#include <mach/mach_time.h>
#include <sys/event.h>
#include <unistd.h>

namespace BG3MFXMainLoop {

class FrameClock {
public:
    explicit FrameClock(double hertz) {
        mach_timebase_info_data_t base;
        mach_timebase_info(&base);
        period_ = (uint64_t)(1e9 / hertz * base.denom / base.numer);
        next_ = mach_absolute_time() + period_;
        queue_ = kqueue();
    }
    ~FrameClock() { if (queue_ >= 0) close(queue_); }
    FrameClock(const FrameClock &) = delete;
    FrameClock &operator=(const FrameClock &) = delete;
    // Sleeps until the next deadline and returns it, in mach ticks. If the loop
    // is more than one period behind, the schedule restarts from now instead of
    // running the missed ticks in a burst.
    uint64_t wait() {
        uint64_t deadline = next_, now = mach_absolute_time();
        if (now > deadline + period_) deadline = now;
        while (mach_absolute_time() < deadline) sleepUntil(deadline);
        next_ = deadline + period_;
        return deadline;
    }
    uint64_t period() const { return period_; }
private:
    void sleepUntil(uint64_t deadline) {
        struct kevent64_s timer, fired;
        EV_SET64(&timer, 1, EVFILT_TIMER, EV_ADD | EV_ONESHOT,
                 NOTE_ABSOLUTE | NOTE_MACHTIME | NOTE_CRITICAL, (int64_t)deadline, 0, 0, 0);
        if (kevent64(queue_, &timer, 1, &fired, 1, 0, nullptr) != 1 || fired.flags & EV_ERROR)
            mach_wait_until(deadline);  // late, but still paced
    }
    uint64_t period_, next_;
    int queue_;
};

}  // namespace BG3MFXMainLoop

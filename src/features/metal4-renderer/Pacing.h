// Pacing.h : how long an image stays on screen, for the renderer's present call, and which frame caps the screen shows evenly,
// for the menu. Snap to Native FPS. Plain arithmetic: the caller passes the screen, BG3's settings and the checkbox.
#pragma once
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>
#include "common/ScreenTiming.h"
namespace Pacing {
struct Settings {
    double refresh = 0; /* BG3's refresh rate setting; 0: not set */
    int cap = 0;        /* Max Frame Rate; 0: off */
};
constexpr int LowestCap = 10, HighestCap = 240 /* the slider's range */, LowestNative = 30;

// The lowest rate the screen shows that is at least `cap`; `cap` itself when the screen is unknown.
inline double displayRate(int cap, const BG3MFXScreenTiming &s) {
    if (s.minimumInterval <= 0 || s.granularity <= 0) return cap;
    double interval = 1.0 / cap;
    if (interval <= s.minimumInterval) return 1.0 / s.minimumInterval;
    const double steps = std::floor((interval - s.minimumInterval) / s.granularity + 1e-6);
    return 1.0 / std::min(s.minimumInterval + steps * s.granularity, std::max(s.maximumInterval, s.minimumInterval));
}
// Whether the screen shows `rate` evenly: no faster than the screen, and a whole number of its steps. Every rate from
// LowestNative when it is unknown.
inline bool native(int rate, const BG3MFXScreenTiming &s) {
    const double interval = 1.0 / rate, step = s.granularity > 0 ? s.granularity : s.minimumInterval;
    if (rate < LowestNative && !(s.minimumInterval > 0 && std::fabs(interval - s.minimumInterval) < 1e-6)) return false;
    if (step <= 0) return true;
    return interval >= s.minimumInterval - 1e-6 && std::fabs(interval / step - std::round(interval / step)) < 1e-3;
}
// The shortest time on screen for a frame of ours. `asked` is BG3's, 1 / (refresh rate setting + 1), or 0 when it asks for none
// (VSync off): that stays. A cap that the screen shows evenly, or any with Snap: none at the screen's highest rate, where the
// screen paces, else 1 / rate less half a screen step, clear of both neighbouring steps. Any other cap cannot be shown evenly,
// and a minimum just past a step waits for the next one: BG3's limiter paces it. Then the screen's own rate takes the place of
// BG3's setting, which in a borderless window can be another mode's.
inline double onScreen(double asked, const BG3MFXScreenTiming &s, const Settings &g, bool snap) {
    if (asked <= 0) return asked;
    if (g.cap > 0 && (snap || (s.minimumInterval > 0 && native(g.cap, s)))) {
        double least = s.minimumInterval, step = s.granularity > 0 ? s.granularity : least;
        if (least <= 0) least = step = g.refresh > 0 ? 1 / g.refresh : 0;
        if (least <= 0) return asked;
        const double interval = 1.0 / displayRate(g.cap, s);
        return interval <= least + 1e-6 ? 0 : interval - step / 2;
    }
    if (s.minimumInterval <= 0 || g.refresh <= 0 || std::fabs(asked - 1 / (g.refresh + 1)) > 1e-5) return asked;
    return 1 / (1 / s.minimumInterval + 1);
}
inline float nearest(float value, const BG3MFXScreenTiming &s) { // the lower on a tie
    int best = 0;
    for (int r = LowestCap; r <= HighestCap; r++)
        if (native(r, s) && (!best || std::fabs(r - value) < std::fabs(best - value))) best = r;
    return best ? best : value;
}
inline float next(float value, int direction, const BG3MFXScreenTiming &s) { // `value` at the end of the range
    for (int r = int(std::lround(value)) + direction; r >= LowestCap && r <= HighestCap; r += direction)
        if (native(r, s)) return r;
    return value;
}
// The slider's rate after a change from the rate shown last (NAN: none). A change of exactly one is an arrow or a key: the next
// rate that way.
inline float snapped(float value, float shown, const BG3MFXScreenTiming &s) {
    const float change = std::isnan(shown) ? 0 : value - shown;
    return std::fabs(std::fabs(change) - 1) < 1e-4 ? next(shown, change > 0 ? 1 : -1, s) : nearest(value, s);
}
}

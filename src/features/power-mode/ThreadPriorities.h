#pragma once
// Which of BG3's threads run at low priority. macOS has no public way to pick a
// core type: it chooses, and may choose differently with load, heat or another
// Mac. Priority 4 and below is only a strong hint. On an M5 Pro, threads at 5
// ran on the top tier of cores and threads at 4 almost only on the lower one.

namespace BG3MFXPowerMode {

enum Mode : int {
    Improved = 0,    // every thread at BG3's own priority
    LowPower = 1,  // the High workers low
    Eco = 2,       // and the Low workers, Main and BG3's other busy threads
};

// Applies `mode` now, and to threads that start later. Any thread.
void setThreadMode(Mode mode);
// A BG3 worker, from its own thread: when it starts taking jobs, and before it
// ends.
void workerStarted(bool high);
void workerStopped();

}  // namespace BG3MFXPowerMode

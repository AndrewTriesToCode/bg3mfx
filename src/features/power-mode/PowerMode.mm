#import <Foundation/Foundation.h>
#include <libkern/OSCacheControl.h>
#include <mach/mach_time.h>
#include <pthread.h>
#include <sys/event.h>
#include <unistd.h>
#include <cstring>
#include <vector>
#include "common/Feature.h"
#include "common/native/CodePatch.h"
#include "common/native/SupportedBuild.h"
#import "features/custom-menu/CustomMenu.h"
#include "features/power-mode/JobSystem.h"
#include "features/power-mode/ThreadPriorities.h"

// power-mode: BG3's job system, with waits that block instead of spinning, and
// a Power Mode combo in Gameplay options that picks which threads macOS may keep
// on the lower tier of cores. See README.md.
//
// BG3 keeps its worker threads, jobs, batches and events; this replaces how
// jobs are queued and how threads wait for them. The job system goes in before
// BG3 starts its workers and stays: BG3's own queues are not used after that,
// so the option changes thread priorities only.
using namespace BG3MFXPowerMode;
namespace Layout = BG3MFXBuild::PowerMode::Layout;
static const BG3MFXBuild::Build::PowerModeSites &Native() { return BG3MFXBuild::Active().PowerMode; }

extern "C" void *objc_autoreleasePoolPush(void);
extern "C" void objc_autoreleasePoolPop(void *);

namespace {
JobSystem *jobs;  // never destroyed: BG3's threads use it until the process ends
void (*notifyJobCompletion)(void *batch, void *job);
void (*finishCompletedJobs)(void *batch);
void (*originalOpenDoor)(void *event);

template <class T> T &at(void *base, size_t offset) { return *reinterpret_cast<T *>(static_cast<char *>(base) + offset); }

void runJob(void *job) {
    void *batch = at<void *>(job, Layout::JobBatch);  // the job may free itself
    (*static_cast<void (***)(void *)>(job))[Layout::JobRunSlot](job);
    notifyJobCompletion(batch, job);
}

void scheduleJob(void *, void *job, int priority) { jobs->schedule(job, priority); }
bool stealJob(void *, int priority, void **job) {
    void *found = priority < 0 ? nullptr : jobs->steal(priority);
    if (found) *job = found;
    return found;
}
void workerLoop(void *worker) {
    const uint32_t id = at<uint32_t>(worker, Layout::WorkerID);
    const bool low = id >> 31;
    workerStarted(!low);
    jobs->work(low, id & 0x7fffffff, &at<volatile uint8_t>(worker, Layout::WorkerStop), &at<char>(worker, Layout::WorkerEvent),
               objc_autoreleasePoolPush, objc_autoreleasePoolPop);
    workerStopped();
}

void waitForCompletion(void *batch, bool help) {
    jobs->waitForBatch(at<BatchWords>(batch, 0), &at<char>(batch, Layout::BatchEvent), at<int>(batch, Layout::BatchPriority), help,
                       at<uint8_t>(batch, Layout::BatchFlags) & Layout::BatchKeepsNoList ? nullptr : finishCompletedJobs, batch);
}

std::atomic<uint8_t> &eventFlags(void *event) { return at<std::atomic<uint8_t>>(event, Layout::EventFlags); }
bool consumeEvent(void *event) {
    const uint8_t flags = eventFlags(event).load(std::memory_order_acquire);
    if (!(flags & Layout::EventOpen) || !(flags & Layout::EventClosesItself)) return flags & Layout::EventOpen;
    return eventFlags(event).fetch_and(static_cast<uint8_t>(~Layout::EventOpen)) & Layout::EventOpen;
}
int waitForEvent(void *, void *event, int priority) {
    jobs->waitForEvent(event, priority, consumeEvent);
    return 0;
}
void openDoor(void *event) {
    if (jobs->openBatchEvent(event)) return;
    originalOpenDoor(event);
    jobs->eventOpened(event);
}

// CapFrame limits the server's tick and the client's frame rate. BG3 ran jobs
// and yielded until the last millisecond, then spun; this sleeps on one timer.
void sleepUntil(uint64_t deadline) {
    struct Queue { int fd = kqueue(); ~Queue() { if (fd >= 0) close(fd); } };
    thread_local Queue queue;
    while (mach_absolute_time() < deadline) {
        struct kevent64_s timer, fired;
        EV_SET64(&timer, 1, EVFILT_TIMER, EV_ADD | EV_ONESHOT, NOTE_ABSOLUTE | NOTE_MACHTIME | NOTE_CRITICAL,
                 static_cast<int64_t>(deadline), 0, 0, 0);
        if (kevent64(queue.fd, &timer, 1, &fired, 1, 0, nullptr) != 1 || fired.flags & EV_ERROR) mach_wait_until(deadline);
    }
}
void capFrame(void *clock, uint64_t used) {
    static const mach_timebase_info_data_t base = [] { mach_timebase_info_data_t b; mach_timebase_info(&b); return b; }();
    const uint64_t start = mach_absolute_time();
    at<uint64_t>(clock, Layout::ClockCleared) = 0;
    at<uint64_t>(clock, Layout::ClockStart) = start;
    at<uint8_t>(clock, Layout::ClockStarted) = 1;
    int64_t target = at<int64_t>(clock, Layout::ClockPeriod) - (at<int64_t>(clock, Layout::ClockOverrun) + static_cast<int64_t>(used));
    if (target < 0) target = 0;
    sleepUntil(start + static_cast<uint64_t>(target) * 1000 * base.denom / base.numer);
    const int64_t elapsed = static_cast<int64_t>((mach_absolute_time() - start) * base.numer / base.denom / 1000);
    at<int64_t>(clock, Layout::ClockElapsed) = elapsed;
    at<int64_t>(clock, Layout::ClockOverrun) = elapsed > target ? elapsed - target : 0;
}

// The Power Mode combo. It applies on selection; BG3's own Apply ignores its id.
// The choice is saved.
constexpr uint16_t modeID = 0x7f11, inputModeID = 0x21;
NSString *const modePreference = @"BG3MFXPowerMode";
int chosen = Improved;  // on the menu's thread once installed
bool validMode(NSInteger mode) { return mode == Improved || mode == LowPower || mode == Eco; }
void applyMode(int mode) {
    chosen = mode;
    setThreadMode(static_cast<Mode>(mode));
}
void modeChanged(void *, const void *item) {
    if (!item || BG3MFXMenuItemID(const_cast<void *>(item)) != modeID) return;
    const int mode = BG3MFXMenuComboSelection(item);
    if (!validMode(mode)) return;
    [NSUserDefaults.standardUserDefaults setInteger:mode forKey:modePreference];
    applyMode(mode);
}
struct ModeText { const char *handle, *literal; };
// Makes both texts, passes them to `use`, and destroys them.
template <class Use> bool withTexts(ModeText name, ModeText description, Use use) {
    BG3MFXMenuText n, d;
    const bool made = BG3MFXMenuMakeText(n, name.handle, name.literal) && BG3MFXMenuMakeText(d, description.handle, description.literal);
    if (made) use(n, d);
    BG3MFXMenuDestroyText(n);
    BG3MFXMenuDestroyText(d);
    return made;
}
void menuBuilt(void *manager) {
    void *combo = nullptr;
    bool made = withTexts({"h00000000g0000g0000g0000g00000000f030", "Power Mode"},
                          {"h00000000g0000g0000g0000g00000000f031", "How much processor power the game uses."},
                          [&](auto &name, auto &description) { combo = BG3MFXMenuAddCombo(manager, modeID, name, description, modeChanged); });
    if (!combo) {
        BG3MFXMenuProblem(@"Could not add the Power Mode option.");
        return;
    }
    const struct { Mode mode; ModeText name, description; } items[] = {
        {Improved, {"h00000000g0000g0000g0000g00000000f032", "Improved"},
         {"h00000000g0000g0000g0000g00000000f033", "The highest frame rate."}},
        {LowPower, {"h00000000g0000g0000g0000g00000000f034", "Low Power"},
         {"h00000000g0000g0000g0000g00000000f035", "Uses less power. The frame rate can drop when the Mac is busy."}},
        {Eco, {"h00000000g0000g0000g0000g00000000f036", "Eco"},
         {"h00000000g0000g0000g0000g00000000f037", "Uses the least power, at a much lower frame rate and with longer loading."}}};
    for (const auto &item : items)
        made = made && withTexts(item.name, item.description, [&](auto &name, auto &description) {
            BG3MFXMenuAppendComboValue(combo, item.mode, name, description);
        });
    if (!made) BG3MFXMenuProblem(@"Could not register the Power Mode text.");
    BG3MFXMenuShowComboItemDescriptions(combo);
    BG3MFXMenuComboItemsChanged(combo);
    BG3MFXMenuShowComboSelection(combo, chosen);
    // Below Input Mode, the last of the tab's first group; last of all if that is
    // missing.
    const size_t count = BG3MFXMenuItemCount(manager);
    if (count && BG3MFXMenuItem(manager, count - 1) == combo)
        for (size_t i = 0; i + 1 < count; ++i)
            if (BG3MFXMenuItemID(BG3MFXMenuItem(manager, i)) == inputModeID) {
                BG3MFXMenuMoveLast(manager, i + 1);
                break;
            }
}

// ldr x16, #8; br x16; .quad hook
void writeJump(uintptr_t address, void *hook) {
    uint32_t code[4] = {0x58000050, 0xd61f0200};
    memcpy(code + 2, &hook, sizeof hook);
    memcpy(reinterpret_cast<void *>(address), code, sizeof code);
}

BOOL installPowerMode(const BG3MFXFeatureContext &context, NSError **error) {
    auto fail = [&](NSString *message) {
        if (error) *error = [NSError errorWithDomain:@"BG3MFXPowerMode" code:1 userInfo:@{NSLocalizedDescriptionKey: message}];
        return NO;
    };
    const auto &native = Native();
    const intptr_t slide = context.slide;
    // Everything replaced or called must be as expected before anything changes.
    std::vector<std::pair<uintptr_t, size_t>> ranges;
    bool supported = true;
    auto replaces = [&](uintptr_t address, const auto &original) {
        supported &= !memcmp(reinterpret_cast<const void *>(address + slide), original, sizeof original);
        ranges.push_back({address + slide, sizeof original});
    };
    replaces(native.ScheduleJob, native.ScheduleJobOriginal);
    replaces(native.StealJob, native.StealJobOriginal);
    replaces(native.WaitForCompletion, native.WaitForCompletionOriginal);
    replaces(native.WaitForEvent, native.WaitForEventOriginal);
    replaces(native.OpenDoor, native.OpenDoorOriginal);
    replaces(native.CapFrame, native.CapFrameOriginal);
    replaces(native.WorkerLoop, native.WorkerLoopOriginal);
    replaces(native.WorkerSpare, native.WorkerSpareOriginal);
    auto calls = [&](uintptr_t address, uint32_t first) { supported &= *reinterpret_cast<const uint32_t *>(address + slide) == first; };
    calls(native.NotifyJobCompletion, native.NotifyJobCompletionFirst);
    calls(native.FinishCompletedJobs, native.FinishCompletedJobsFirst);
    calls(native.WorkerFinish, native.WorkerFinishFirst);
    for (uint32_t word : native.OpenDoorOriginal) supported &= BG3MFXRelocatable(word);
    if (!supported) return fail(@"BG3's job system is not the supported one.");

    notifyJobCompletion = reinterpret_cast<void (*)(void *, void *)>(native.NotifyJobCompletion + slide);
    finishCompletedJobs = reinterpret_cast<void (*)(void *)>(native.FinishCompletedJobs + slide);
    originalOpenDoor = reinterpret_cast<void (*)(void *)>(native.WorkerSpare + slide);
    jobs = new JobSystem(Layout::WorkersPerGroup, runJob);
    const auto result = BG3MFXPatchCode(ranges, [&] {
        writeJump(native.ScheduleJob + slide, reinterpret_cast<void *>(scheduleJob));
        writeJump(native.StealJob + slide, reinterpret_cast<void *>(stealJob));
        writeJump(native.WaitForCompletion + slide, reinterpret_cast<void *>(waitForCompletion));
        writeJump(native.WaitForEvent + slide, reinterpret_cast<void *>(waitForEvent));
        writeJump(native.CapFrame + slide, reinterpret_cast<void *>(capFrame));
        // mov x0, x19; ldr x16, #12; blr x16; b WorkerFinish; .quad workerLoop
        uint32_t loop[6] = {0xaa1303e0, 0x58000070, 0xd63f0200, BG3MFXBranch(native.WorkerLoop + 12, native.WorkerFinish)};
        void *hook = reinterpret_cast<void *>(workerLoop);
        memcpy(loop + 4, &hook, sizeof hook);
        memcpy(reinterpret_cast<void *>(native.WorkerLoop + slide), loop, sizeof loop);
        // OpenDoor's first four instructions, then a branch to its fifth, in the
        // worker loop's code, which no longer runs.
        uint32_t spare[6];
        memcpy(spare, native.OpenDoorOriginal, sizeof native.OpenDoorOriginal);
        spare[4] = BG3MFXBranch(native.WorkerSpare + 16, native.OpenDoor + 16);
        spare[5] = 0xd4200000;  // brk
        memcpy(reinterpret_cast<void *>(native.WorkerSpare + slide), spare, sizeof spare);
        writeJump(native.OpenDoor + slide, reinterpret_cast<void *>(openDoor));
    });
    if (result == BG3MFXCodePatchResult::NotWritable) return fail(@"Could not make BG3's job system writable.");
    const NSInteger saved = [NSUserDefaults.standardUserDefaults integerForKey:modePreference];
    applyMode(validMode(saved) ? static_cast<int>(saved) : Improved);
    BG3MFXMenuOnGameplayBuilt(menuBuilt);
    return YES;
}

const char *const requires[] = {"custom-menu", nullptr};
}
BG3MFX_FEATURE(powerMode, {"power-mode", requires, true, installPowerMode, nullptr});

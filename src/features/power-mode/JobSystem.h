#pragma once
// Blocking job scheduling and waits for BG3's job graph, run by BG3's own
// worker threads. BG3 inlines its batch bookkeeping (a job count and a state
// word) at over a hundred sites, so this keeps those words and their protocol,
// and replaces only the functions every site calls.
#include <atomic>
#include <cstddef>
#include <cstdint>
#include <deque>
#include <memory>
#include <os/lock.h>
#include <vector>

namespace BG3MFXPowerMode {

// The first words of ls::WorkerThreadBatch. The completion event starts at +8.
struct BatchWords {
    std::atomic<int32_t> pending;  // unfinished jobs, plus one until scheduled
    std::atomic<uint32_t> state;
};
enum BatchState : uint32_t {
    Armed = 0x1, Scheduled = 0x2, Sealed = 0x4, Finishing = 0x8, Complete = 0x10,
    // Set by a waiter. Whoever then sets Complete must open the batch's event.
    HasWaiter = 0x20,
};

// BG3 has six priorities, most urgent first: 0-2 run on the High workers, 3-5
// on the Low ones.
inline constexpr int Priorities = 6, PrioritiesPerGroup = 3;

class JobSystem {
public:
    using Run = void (*)(void *job);  // runs a job and records its completion
    JobSystem(int workersPerGroup, Run run);
    JobSystem(const JobSystem &) = delete;
    JobSystem &operator=(const JobSystem &) = delete;

    // Runs jobs on the calling thread, one of BG3's workers, until `*stop`.
    // Whoever sets it then opens `stopEvent`. Group 0 is High, 1 is Low. `push`
    // and `pop` make and drain an autorelease pool around each run of jobs.
    void work(int group, int index, const volatile uint8_t *stop, void *stopEvent, void *(*push)(), void (*pop)(void *));

    // ScheduleJob: queues a job and wakes one sleeping thread that can run it.
    void schedule(void *job, int priority);
    // StealJob: a job at least as urgent as `priority` from its group, or null.
    void *steal(int priority);

    // WaitForCompletion. Runs jobs at least as urgent as `priority` while it
    // waits if `help`, and otherwise sleeps. `drain` runs once before the batch
    // is reset. If several threads wait, one drains and resets, then releases
    // the others, which do not touch the batch again.
    void waitForBatch(BatchWords &batch, void *event, int priority, bool help,
                      void (*drain)(void *), void *context);
    // WaitForEventAndDoWork. `consume` returns whether the event was open, and
    // closes it if it resets automatically.
    void waitForEvent(void *event, int priority, bool (*consume)(void *));
    // OpenDoor, for an event a batch waiter may be on. Returns true if it
    // released one: BG3's own semaphore must then be left alone.
    bool openBatchEvent(void *event);
    // OpenDoor for any other event, after BG3 has marked it open.
    void eventOpened(void *event);

private:
    // One sleeping thread. `word` collects why it was woken.
    struct Sleeper {
        enum : uint32_t { Job = 1, Released = 2, Lead = 4 };
        std::atomic<uint32_t> word{0};
        void *event = nullptr;
        bool batch = false;
        int priority = -1;  // least urgent job it will run, or -1 for none
        Sleeper *next = nullptr, *nextHelper = nullptr;
        void wake(uint32_t reason);
        // Returns and clears the reasons: 0 if nothing woke it in time.
        uint32_t sleep(uint64_t nanoseconds);
    };
    // Bounded multi-producer, multi-consumer ring, with an overflow list so a
    // push never blocks or fails.
    class Queue {
    public:
        Queue();
        void push(void *job);
        void *pop();
        bool hasJob();
    private:
        static constexpr size_t Slots = 4096;
        struct alignas(128) Slot { std::atomic<size_t> turn; void *job; };
        bool tryPush(void *job);
        std::unique_ptr<Slot[]> slots_;
        alignas(128) std::atomic<size_t> head_{0};
        alignas(128) std::atomic<size_t> tail_{0};
        alignas(128) std::atomic<size_t> overflowed_{0};
        os_unfair_lock lock_ = OS_UNFAIR_LOCK_INIT;
        std::deque<void *> overflow_;
    };
    struct Bucket {
        os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
        std::atomic<uint32_t> count{0};
        Sleeper *first = nullptr;
    };
    void wakeOne(int priority);
    bool wakeWorker(int group);
    void wakeHelper(int priority);
    void endWake(int group);
    bool hasWork(int priority);  // a job steal(priority) could take
    // Wakes a thread for the group's most urgent job, if there is one. Whoever
    // was woken for a job calls it: later jobs may have skipped their wake.
    void passOn(int group);
    Bucket &bucket(void *event);
    void enlist(Sleeper &);
    bool unlist(Sleeper &);  // false if openBatchEvent already took it
    void addHelper(Sleeper &);
    bool removeHelper(Sleeper &);  // false if wakeOne already took it

    Run run_;
    Queue queues_[Priorities];
    std::vector<std::unique_ptr<Sleeper>> workers_;  // High, then Low
    // A bit per worker: sleeping or about to.
    alignas(128) std::atomic<uint64_t> idle_[2]{};
    // One worker wake is in flight per group at a time: a woken worker wakes
    // the next if jobs remain. That took a third fewer wakes than one per job.
    alignas(128) std::atomic<bool> waking_[2]{};
    os_unfair_lock helperLock_ = OS_UNFAIR_LOCK_INIT;
    std::atomic<uint32_t> helperCount_{0};
    Sleeper *helpers_ = nullptr;
    Bucket buckets_[256];
};

}  // namespace BG3MFXPowerMode

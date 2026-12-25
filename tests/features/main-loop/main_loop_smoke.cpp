// Offline stress test of the main loop's job system and frame clock. Batches
// here follow the protocol BG3 inlines at its call sites (disassembled from
// ls::WorkerThreadBatch and WorkerThreadScheduler), including when it opens the
// completion event. A lost wake shows up as a stall, which the watchdog ends.
#include "features/main-loop/FrameClock.h"
#include "features/main-loop/JobSystem.h"
#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <functional>
#include <thread>
#include <unistd.h>
using namespace BG3MFXMainLoop;

static std::atomic<uint64_t> progress{0};
static const char *phase = "start";
#define CHECK(x) do { if (!(x)) { fprintf(stderr, "FAIL %s:%d (%s): %s\n", __FILE__, __LINE__, phase, #x); _exit(1); } } while (0)

static JobSystem *jobs;
// `run` counts a job as returned last of all, so once these match, a phase can
// free its jobs and what they capture.
static std::atomic<uint64_t> scheduled{0}, returned{0};
static void waitForAllJobs() { while (returned.load(std::memory_order_acquire) != scheduled.load()) usleep(50); }
struct Batch;
struct Job { std::function<void()> body; Batch *batch; };
static void schedule(Job &job, int priority) {
    scheduled.fetch_add(1);
    jobs->schedule(&job, priority);
}

struct Batch {
    BatchWords words{};
    uint64_t event[2]{};
    int priority = 1;
    std::vector<Batch *> dependsOn, dependents;
    std::atomic<int> drained{0}, finished{0};

    void arm() { words.pending.store(1); words.state.store(Armed | Sealed); }
    // Push, with jobs added before scheduling held back by the caller here.
    void add(int count) { words.pending.fetch_add(count, std::memory_order_acq_rel); }
    void drop() {
        if (words.pending.fetch_sub(1, std::memory_order_acq_rel) != 1) return;
        if (~words.state.load(std::memory_order_acquire) & (Scheduled | Sealed)) return;
        if (words.state.fetch_or(Finishing, std::memory_order_acq_rel) & Finishing) return;
        for (Batch *dependent : dependents) dependent->trySchedule();
        if (words.state.fetch_or(Complete, std::memory_order_acq_rel) & HasWaiter) CHECK(jobs->openBatchEvent(event));
    }
    std::vector<Job> held;
    void trySchedule() {
        uint32_t state = words.state.load(std::memory_order_acquire);
        do {
            if ((state & (Armed | Scheduled)) != Armed) return;
            for (Batch *before : dependsOn)
                if ((before->words.state.load(std::memory_order_acquire) & (Armed | Finishing)) == Armed) return;
        } while (!words.state.compare_exchange_weak(state, state | Scheduled, std::memory_order_acq_rel));
        for (Job &job : held) schedule(job, priority);
        drop();
    }
    void wait(bool help) {
        jobs->waitForBatch(words, event, priority, help,
                           [](void *self) { ((Batch *)self)->drained.fetch_add(1); }, this);
    }
};
static void run(void *pointer) {
    Job &job = *(Job *)pointer;
    job.body();
    Batch *batch = job.batch;
    if (batch) batch->drop();
    progress.fetch_add(1, std::memory_order_relaxed);
    returned.fetch_add(1, std::memory_order_release);
}
static void spin(unsigned n) { for (volatile unsigned i = 0; i < n; i = i + 1) {} }

struct Door {
    std::atomic<bool> open{false};
    static bool consume(void *door) { return ((Door *)door)->open.exchange(false); }
    void signal() { open.store(true); jobs->eventOpened(this); }
};

int main(int argc, char **argv) {
    const int rounds = argc > 1 ? atoi(argv[1]) : 20000;
    std::thread([] {
        for (uint64_t last = ~0ull;;) {
            sleep(5);
            uint64_t now = progress.load();
            if (now == last) { fprintf(stderr, "FAIL: stalled in \"%s\"\n", phase); _exit(1); }
            last = now;
        }
    }).detach();

    JobSystem system(6, run, QOS_CLASS_USER_INTERACTIVE, QOS_CLASS_UTILITY);
    jobs = &system;

    phase = "sleep window";  // jobs that arrive just as the only worker falls asleep
    {
        JobSystem single(1, run, QOS_CLASS_USER_INTERACTIVE, QOS_CLASS_UTILITY);
        std::atomic<int> ran{0};
        Job job{[&] { ran.fetch_add(1); }, nullptr};
        for (int r = 0; r < rounds * 10; ++r) {
            scheduled.fetch_add(1);
            single.schedule(&job, r % 3);
            while (returned.load(std::memory_order_acquire) != scheduled.load()) {}
            spin(r % 64);
        }
        CHECK(ran.load() == rounds * 10);
    }

    phase = "chain";  // a chain of batches, reused each round, waited on at the end
    {
        Batch chain[4];
        std::atomic<int> stage{0};
        for (int i = 1; i < 4; ++i) { chain[i].dependsOn = {&chain[i - 1]}; chain[i - 1].dependents = {&chain[i]}; }
        for (int round = 0; round < rounds; ++round) {
            const int count = 1 + round % 13;
            stage = 0;
            for (int i = 0; i < 4; ++i) {
                chain[i].held.clear();
                for (int j = 0; j < count; ++j)
                    chain[i].held.push_back({[&, i, j] { CHECK(stage.load() / count == i); spin(j * 20); stage.fetch_add(1); }, &chain[i]});
                chain[i].arm();
                chain[i].add(count);
            }
            for (int i = 3; i >= 0; --i) chain[i].trySchedule();
            for (int i = 3; i >= 0; --i) chain[(i + round) % 4].wait(round & 1);
            CHECK(stage.load() == 4 * count);
            for (Batch &batch : chain) CHECK(batch.words.state.load() == 0 && batch.drained.load() == round + 1);
        }
    }

    phase = "short-lived batches";  // freed as soon as the wait returns
    std::vector<std::thread> threads;
    for (int t = 0; t < 4; ++t) threads.emplace_back([&, t] {
        for (int round = 0; round < rounds; ++round) {
            auto batch = std::make_unique<Batch>();
            batch->priority = t % 3;
            std::atomic<int> done{0};
            for (int j = 0; j < 3; ++j) batch->held.push_back({[&] { spin(50); done.fetch_add(1); }, batch.get()});
            batch->arm();
            batch->add(3);
            batch->trySchedule();
            batch->wait(round % 3 != 0);
            CHECK(done.load() == 3 && batch->drained.load() == 1);
        }
    });
    for (auto &thread : threads) thread.join();
    threads.clear();

    phase = "several waiters";
    {
        Batch batch;
        std::atomic<int> round{-1}, left{0};
        for (int t = 0; t < 3; ++t) threads.emplace_back([&, t] {
            for (int r = 0; r < rounds / 4; ++r) {
                while (round.load() < r) std::this_thread::yield();
                batch.wait(t == 0);
                left.fetch_sub(1);
            }
        });
        for (int r = 0; r < rounds / 4; ++r) {
            batch.held.clear();
            for (int j = 0; j < 4; ++j) batch.held.push_back({[&] { spin(200); }, &batch});
            batch.arm();
            batch.add(4);
            left = 3;
            round = r;
            batch.trySchedule();
            while (left.load()) std::this_thread::yield();
            CHECK(batch.drained.load() == r + 1);
        }
        for (auto &thread : threads) thread.join();
        threads.clear();
    }

    waitForAllJobs();
    phase = "doors";  // two threads hand over through doors while jobs arrive
    {
        Door ping, pong;
        std::atomic<int> ran{0};
        std::vector<Job> noise(rounds, Job{[&] { spin(100); ran.fetch_add(1); }, nullptr});
        std::thread other([&] {
            for (int r = 0; r < rounds; ++r) { system.waitForEvent(&ping, 2, Door::consume); pong.signal(); }
        });
        for (int r = 0; r < rounds; ++r) {
            schedule(noise[r], r % 3);
            ping.signal();
            system.waitForEvent(&pong, 2, Door::consume);
            progress.fetch_add(1, std::memory_order_relaxed);
        }
        other.join();
        waitForAllJobs();
        CHECK(ran.load() == rounds);
    }

    phase = "helping";  // every worker is stuck, so only the waiter can finish it
    {
        std::atomic<bool> release{false};
        std::atomic<int> stuck{0};
        std::vector<Job> blockers(6, Job{[&] { stuck.fetch_add(1); while (!release.load()) usleep(50); }, nullptr});
        for (Job &job : blockers) schedule(job, 0);
        while (stuck.load() < 6) usleep(50);
        Batch batch;
        std::thread::id runner, self = std::this_thread::get_id();
        batch.held.push_back({[&] { runner = std::this_thread::get_id(); }, &batch});
        batch.arm();
        batch.add(1);
        std::thread late([&] { usleep(20000); batch.trySchedule(); });  // after the waiter sleeps
        batch.wait(true);
        late.join();
        CHECK(runner == self);
        // Less urgent work must not run on a waiting thread.
        Batch urgent;
        urgent.priority = 0;
        urgent.arm();
        std::atomic<bool> ranLow{false};
        Job low{[&] { CHECK(std::this_thread::get_id() != self); ranLow = true; }, nullptr};
        schedule(low, 2);
        std::thread finish([&] { usleep(20000); urgent.trySchedule(); });
        urgent.wait(true);
        finish.join();
        CHECK(!ranLow.load());
        release = true;
        waitForAllJobs();
        CHECK(ranLow.load());
    }

    phase = "overflow";  // more jobs than the ring holds
    {
        std::atomic<int> ran{0};
        std::vector<Job> many(20000, Job{[&] { ran.fetch_add(1); }, nullptr});
        for (Job &job : many) schedule(job, 4);
        waitForAllJobs();
        CHECK(ran.load() == (int)many.size());
    }

    phase = "clock";
    {
        FrameClock clock(1000);
        uint64_t first = clock.wait(), last = first;
        for (int i = 0; i < 200; ++i) { uint64_t at = clock.wait(); CHECK(at > last && mach_absolute_time() >= at); last = at; }
        usleep(20000);  // miss many ticks: one restart, no burst
        uint64_t resumed = clock.wait();
        CHECK(resumed > last + 10 * clock.period());
        CHECK(clock.wait() == resumed + clock.period());
    }
    phase = "clock lateness";  // coalesced timers are typically 2-4 ms late
    {
        FrameClock clock(60);
        std::vector<uint64_t> late;
        for (int i = 0; i < 45; ++i) { uint64_t at = clock.wait(); late.push_back(mach_absolute_time() - at); progress.fetch_add(1); }
        std::sort(late.begin(), late.end());
        CHECK(late[late.size() / 2] < clock.period() / 16);  // about 1 ms
    }
    printf("main loop: ok (%d rounds)\n", rounds);
    return 0;
}

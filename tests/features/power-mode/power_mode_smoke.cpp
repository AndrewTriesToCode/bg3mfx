// Offline stress test of Power Mode's job system and thread priorities, on
// threads made as BG3 makes its workers. Batches here follow the protocol BG3
// inlines at its call sites (disassembled from ls::WorkerThreadBatch and
// WorkerThreadScheduler), including when it opens the completion event. A lost
// wake shows up as a stall, which the watchdog ends.
#include "features/power-mode/JobSystem.h"
#include "features/power-mode/ThreadPriorities.h"
#include <algorithm>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <functional>
#include <mach/mach.h>
#include <memory>
#include <pthread.h>
#include <thread>
#include <unistd.h>
using namespace BG3MFXPowerMode;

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

// A thread with a fixed priority and no QoS class, as BG3 makes them.
struct Thread {
    std::function<void()> body;
    pthread_t thread;
    const char *name;
    Thread(const char *name, int priority, std::function<void()> body) : body(std::move(body)), name(name) {
        pthread_attr_t attributes;
        pthread_attr_init(&attributes);
        pthread_attr_setinheritsched(&attributes, PTHREAD_EXPLICIT_SCHED);
        pthread_attr_setschedpolicy(&attributes, SCHED_OTHER);
        sched_param parameters{};
        parameters.sched_priority = priority;
        pthread_attr_setschedparam(&attributes, &parameters);
        CHECK(!pthread_create(&thread, &attributes, [](void *self) -> void * {
            pthread_setname_np(((Thread *)self)->name);
            ((Thread *)self)->body();
            return nullptr;
        }, this));
        pthread_attr_destroy(&attributes);
    }
    ~Thread() { pthread_join(thread, nullptr); }
    int priority() const {
        thread_extended_info_data_t info;
        mach_msg_type_number_t count = THREAD_EXTENDED_INFO_COUNT;
        CHECK(!thread_info(pthread_mach_thread_np(thread), THREAD_EXTENDED_INFO, (thread_info_t)&info, &count));
        return info.pth_priority;
    }
};
// Workers as PowerMode.mm runs them.
struct Workers {
    struct Worker { volatile uint8_t stop = 0; uint64_t event[2]{}; std::unique_ptr<Thread> thread; };
    JobSystem &system;
    std::vector<std::unique_ptr<Worker>> all;
    Workers(JobSystem &system, int perGroup) : system(system) {
        for (int i = 0; i < 2 * perGroup; ++i) {
            all.emplace_back(new Worker);
            Worker *worker = all.back().get();
            const int group = i / perGroup, index = i % perGroup;
            worker->thread.reset(new Thread("worker", group ? 15 : 31, [&system, worker, group, index] {
                workerStarted(!group);
                system.work(group, index, &worker->stop, worker->event, [] { return (void *)nullptr; }, [](void *) {});
                workerStopped();
            }));
        }
    }
    // One after another, as BG3 stops them.
    ~Workers() { for (auto &worker : all) { worker->stop = 1; system.eventOpened(worker->event); worker->thread.reset(); } }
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

    JobSystem system(6, run);
    jobs = &system;
    auto workers = std::make_unique<Workers>(system, 6);

    phase = "sleep window";  // jobs that arrive just as the only worker falls asleep
    {
        JobSystem single(1, run);
        Workers one(single, 1);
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

    // With one of two workers busy and helpers asleep, jobs that skip their own
    // wake must be passed on, not left until a sleep times out.
    for (bool two : {false, true}) {
        phase = two ? "passed on by a helper" : "passed on by a worker";
        JobSystem pair(2, run);
        JobSystem *before = jobs;
        jobs = &pair;
        {
            Workers both(pair, 2);
            std::vector<double> late;
            for (int r = 0; r < 5; ++r) {
                usleep(5000);
                using Clock = std::chrono::steady_clock;
                std::atomic<int> busy{0}, ran{0};
                std::atomic<bool> release{false};
                std::atomic<int64_t> done{0};
                const int needed = two ? 2 : 1;
                Job blocker{[&] { busy.fetch_add(1); while (!release) usleep(100); }, nullptr};
                schedule(blocker, 0);
                while (!busy) usleep(50);
                // Holds the other worker until the helpers' jobs have started.
                Job holder{[&] { while (ran < needed) usleep(50); }, nullptr};
                auto body = [&] {
                    if (ran.fetch_add(1) + 1 == needed) done = Clock::now().time_since_epoch().count();
                    while (ran < needed) usleep(50);
                };
                Batch batches[2];
                std::vector<std::thread> helpers;
                std::vector<Job> work;
                for (int i = 0; i < needed; ++i) {
                    batches[i].priority = two ? 2 : 1;
                    batches[i].arm();
                    batches[i].add(1);
                    batches[i].trySchedule();
                    work.push_back({body, &batches[i]});
                }
                for (int i = 0; i < needed; ++i) helpers.emplace_back([&, i] { batches[i].wait(true); });
                usleep(10000);  // asleep
                const int64_t start = Clock::now().time_since_epoch().count();
                schedule(holder, 0);
                for (int i = 0; i < needed; ++i) schedule(work[i], batches[i].priority);
                for (auto &helper : helpers) helper.join();
                late.push_back((done - start) / 1e6);
                release = true;
                waitForAllJobs();
            }
            std::sort(late.begin(), late.end());
            CHECK(late[2] < 40);  // ms
        }
        jobs = before;
    }

    phase = "priorities";
    {
        std::atomic<bool> done{false};
        auto wait = [&] { while (!done) usleep(1000); };
        Thread game("GameThread", 40, wait), audio("", 47, wait), textures("TextureStreamerThread", 31, wait), files("Async I/O Processor", 31, wait);
        usleep(20000);  // all named
        // Compared with where each started: `nice` moves them all.
        std::vector<int> normal;
        for (auto &worker : workers->all) normal.push_back(worker->thread->priority());
        const int gameNormal = game.priority(), audioNormal = audio.priority(), texturesNormal = textures.priority(), filesNormal = files.priority();
        auto is = [](int priority, int normally, bool low) { return low ? priority <= 4 : priority == normally; };
        auto expect = [&](bool highLow, bool lowLow, bool gameLow) {
            for (size_t i = 0; i < 12; ++i) CHECK(is(workers->all[i]->thread->priority(), normal[i], i < 6 ? highLow : lowLow));
            CHECK(is(game.priority(), gameNormal, gameLow) && audio.priority() == audioNormal);
        };
        CHECK(normal[0] > 4 && normal[11] > 4 && gameNormal > 4);
        setThreadMode(LowPower); expect(true, false, false);
        setThreadMode(Eco); expect(true, true, true);
        Thread later("ServerWorker thread", 31, wait);
        for (int i = 0; i < 100 && later.priority() > 4; ++i) { usleep(50000); progress.fetch_add(1); }
        CHECK(later.priority() <= 4);
        CHECK(textures.priority() == texturesNormal && files.priority() == filesNormal && texturesNormal > 4);  // also after a scan
        setThreadMode(Improved); expect(false, false, false);
        CHECK(later.priority() == normal[0]);
        CHECK(pthread_main_np() && qos_class_self() != QOS_CLASS_UNSPECIFIED);  // a thread with a class keeps it
        done = true;
    }

    phase = "released while helping";  // a waiter stops helping once its batch is done
    {
        JobSystem pair(2, run);
        JobSystem *before = jobs;
        jobs = &pair;
        {
            Workers both(pair, 2);
            std::vector<double> late;
            for (int r = 0; r < 5; ++r) {
                using Clock = std::chrono::steady_clock;
                std::atomic<int> started{0};
                std::atomic<int64_t> done{0};
                Batch batch;
                batch.priority = 2;
                for (int i = 0; i < 2; ++i) batch.held.push_back({[&] {
                    started.fetch_add(1);
                    usleep(10000);
                    done = Clock::now().time_since_epoch().count();
                }, &batch});
                batch.arm();
                batch.add(2);
                batch.trySchedule();
                while (started < 2) usleep(50);
                std::vector<Job> others(100, Job{[] { usleep(1000); }, nullptr});
                std::thread later([&] { usleep(3000); for (Job &job : others) schedule(job, 2); });  // once it sleeps
                batch.wait(true);
                late.push_back((Clock::now().time_since_epoch().count() - done) / 1e6);
                later.join();
                waitForAllJobs();
            }
            std::sort(late.begin(), late.end());
            CHECK(late[2] < 10);  // ms: one job, not the other 90
        }
        jobs = before;
    }

    phase = "quitting";  // idle workers must not sleep out their timeout
    {
        usleep(50000);
        auto start = std::chrono::steady_clock::now();
        workers.reset();
        CHECK(std::chrono::steady_clock::now() - start < std::chrono::milliseconds(300));
    }
    printf("power mode: ok (%d rounds)\n", rounds);
    return 0;
}

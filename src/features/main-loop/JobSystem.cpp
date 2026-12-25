#include "JobSystem.h"
#include <cstdlib>
#include <os/os_sync_wait_on_address.h>
#include <pthread.h>
#include <unistd.h>

namespace BG3MFXMainLoop {

// Every sleep follows one pattern: publish that we sleep, full fence, look for
// work once more, then sleep. Every wake is: publish the work, full fence, look
// for sleepers. One side always sees the other, so no wake is lost.
static void fullFence() { std::atomic_thread_fence(std::memory_order_seq_cst); }

void JobSystem::Sleeper::wake(uint32_t reason) {
    // The sleeper may return, and its stack frame end, as soon as the word is
    // set. The wake then uses only the address, which the kernel does not read.
    void *address = &word;
    if (word.fetch_or(reason, std::memory_order_release) == 0)
        os_sync_wake_by_address_any(address, sizeof(uint32_t), OS_SYNC_WAKE_BY_ADDRESS_NONE);
}

uint32_t JobSystem::Sleeper::sleep() {
    for (;;) {
        if (uint32_t reasons = word.exchange(0, std::memory_order_acquire)) return reasons;
        os_sync_wait_on_address(&word, 0, sizeof(uint32_t), OS_SYNC_WAIT_ON_ADDRESS_NONE);
    }
}

JobSystem::Queue::Queue() : slots_(new Slot[Slots]) {
    for (size_t i = 0; i < Slots; ++i) slots_[i].turn.store(i, std::memory_order_relaxed);
}

bool JobSystem::Queue::tryPush(void *job) {
    size_t at = tail_.load(std::memory_order_relaxed);
    for (;;) {
        Slot &slot = slots_[at % Slots];
        intptr_t lead = (intptr_t)(slot.turn.load(std::memory_order_acquire) - at);
        if (lead < 0) return false;
        if (lead > 0) { at = tail_.load(std::memory_order_relaxed); continue; }
        if (tail_.compare_exchange_weak(at, at + 1, std::memory_order_relaxed)) {
            slot.job = job;
            slot.turn.store(at + 1, std::memory_order_release);
            return true;
        }
    }
}

void JobSystem::Queue::push(void *job) {
    if (tryPush(job)) return;
    os_unfair_lock_lock(&lock_);
    overflow_.push_back(job);
    overflowed_.store(overflow_.size(), std::memory_order_release);
    os_unfair_lock_unlock(&lock_);
}

void *JobSystem::Queue::pop() {
    size_t at = head_.load(std::memory_order_relaxed);
    for (;;) {
        Slot &slot = slots_[at % Slots];
        intptr_t lead = (intptr_t)(slot.turn.load(std::memory_order_acquire) - (at + 1));
        if (lead < 0) break;
        if (lead > 0) { at = head_.load(std::memory_order_relaxed); continue; }
        if (head_.compare_exchange_weak(at, at + 1, std::memory_order_relaxed)) {
            void *job = slot.job;
            slot.turn.store(at + Slots, std::memory_order_release);
            return job;
        }
    }
    if (!overflowed_.load(std::memory_order_acquire)) return nullptr;
    void *job = nullptr;
    os_unfair_lock_lock(&lock_);
    if (!overflow_.empty()) {
        job = overflow_.front();
        overflow_.pop_front();
        overflowed_.store(overflow_.size(), std::memory_order_release);
    }
    os_unfair_lock_unlock(&lock_);
    return job;
}

JobSystem::JobSystem(int workersPerGroup, Run run, qos_class_t high, qos_class_t low) : run_(run) {
    if (workersPerGroup < 1 || workersPerGroup > 64) abort();
    workers_.reserve(2 * workersPerGroup);
    for (int group = 0; group < 2; ++group) {
        pthread_attr_t attributes;
        pthread_attr_init(&attributes);
        pthread_attr_setstacksize(&attributes, 2 << 20);  // BG3's own size
        pthread_attr_set_qos_class_np(&attributes, group ? low : high, 0);
        for (int i = 0; i < workersPerGroup; ++i) {
            workers_.emplace_back(new Worker{this, group, i, {}, {}});
            if (pthread_create(&workers_.back()->thread, &attributes, workerMain, workers_.back().get())) abort();
        }
        pthread_attr_destroy(&attributes);
    }
}

JobSystem::~JobSystem() {
    stop_.store(true, std::memory_order_seq_cst);
    for (auto &worker : workers_) worker->sleeper.wake(Sleeper::Released);
    for (auto &worker : workers_) pthread_join(worker->thread, nullptr);
}

void *JobSystem::workerMain(void *argument) {
    Worker &worker = *(Worker *)argument;
    worker.system->work(worker);
    return nullptr;
}

void JobSystem::work(Worker &worker) {
    const int leastUrgent = worker.group * PrioritiesPerGroup + PrioritiesPerGroup - 1;
    const uint64_t bit = 1ull << worker.index;
    while (!stop_.load(std::memory_order_acquire)) {
        if (void *job = steal(leastUrgent)) { run_(job); continue; }
        idle_[worker.group].fetch_or(bit, std::memory_order_relaxed);
        fullFence();
        if (void *job = steal(leastUrgent)) {
            // If a waker had already claimed us, its job may not be this one:
            // pass the wake on, so that job does not wait behind ours. The wake
            // itself only makes our next sleep return at once.
            if (!(idle_[worker.group].fetch_and(~bit, std::memory_order_relaxed) & bit)) wakeOne(leastUrgent);
            run_(job);
            continue;
        }
        worker.sleeper.sleep();
        idle_[worker.group].fetch_and(~bit, std::memory_order_relaxed);
    }
}

void *JobSystem::steal(int priority) {
    for (int p = priority - priority % PrioritiesPerGroup; p <= priority; ++p)
        if (void *job = queues_[p].pop()) return job;
    return nullptr;
}

void JobSystem::schedule(void *job, int priority) {
    queues_[priority].push(job);
    fullFence();
    wakeOne(priority);
}

void JobSystem::wakeOne(int priority) {
    const int group = priority / PrioritiesPerGroup;
    uint64_t idle = idle_[group].load(std::memory_order_relaxed);
    while (idle) {
        int index = __builtin_ctzll(idle);
        if (idle_[group].compare_exchange_weak(idle, idle & ~(1ull << index), std::memory_order_relaxed)) {
            workers_[group * workers_.size() / 2 + index]->sleeper.wake(Sleeper::Job);
            return;
        }
    }
    // Every worker is busy, so let a waiting thread help.
    if (!helperCount_.load(std::memory_order_relaxed)) return;
    os_unfair_lock_lock(&helperLock_);
    for (Sleeper **at = &helpers_; *at; at = &(*at)->nextHelper) {
        Sleeper &helper = **at;
        if (helper.priority / PrioritiesPerGroup != group || helper.priority < priority) continue;
        *at = helper.nextHelper;
        helper.nextHelper = nullptr;
        helperCount_.fetch_sub(1, std::memory_order_relaxed);
        helper.wake(Sleeper::Job);  // under the lock: removeHelper waits for it
        break;
    }
    os_unfair_lock_unlock(&helperLock_);
}

void JobSystem::addHelper(Sleeper &sleeper) {
    os_unfair_lock_lock(&helperLock_);
    sleeper.nextHelper = helpers_;
    helpers_ = &sleeper;
    helperCount_.fetch_add(1, std::memory_order_relaxed);
    os_unfair_lock_unlock(&helperLock_);
}

bool JobSystem::removeHelper(Sleeper &sleeper) {
    bool found = false;
    os_unfair_lock_lock(&helperLock_);
    for (Sleeper **at = &helpers_; *at; at = &(*at)->nextHelper) {
        if (*at != &sleeper) continue;
        *at = sleeper.nextHelper;
        helperCount_.fetch_sub(1, std::memory_order_relaxed);
        found = true;
        break;
    }
    os_unfair_lock_unlock(&helperLock_);
    return found;
}

JobSystem::Bucket &JobSystem::bucket(void *event) {
    return buckets_[((uintptr_t)event >> 3) * 0x9E3779B97F4A7C15ull >> 58];
}

void JobSystem::enlist(Sleeper &sleeper) {
    Bucket &b = bucket(sleeper.event);
    os_unfair_lock_lock(&b.lock);
    sleeper.next = b.first;
    b.first = &sleeper;
    b.count.fetch_add(1, std::memory_order_relaxed);
    os_unfair_lock_unlock(&b.lock);
    fullFence();
}

bool JobSystem::unlist(Sleeper &sleeper) {
    Bucket &b = bucket(sleeper.event);
    bool found = false;
    os_unfair_lock_lock(&b.lock);
    for (Sleeper **at = &b.first; *at; at = &(*at)->next) {
        if (*at != &sleeper) continue;
        *at = sleeper.next;
        b.count.fetch_sub(1, std::memory_order_relaxed);
        found = true;
        break;
    }
    os_unfair_lock_unlock(&b.lock);
    return found;
}

bool JobSystem::openBatchEvent(void *event) {
    fullFence();
    Bucket &b = bucket(event);
    if (!b.count.load(std::memory_order_relaxed)) return false;
    Sleeper *released = nullptr;
    os_unfair_lock_lock(&b.lock);
    for (Sleeper **at = &b.first; *at;) {
        Sleeper *sleeper = *at;
        if (sleeper->event != event || !sleeper->batch) { at = &sleeper->next; continue; }
        *at = sleeper->next;
        b.count.fetch_sub(1, std::memory_order_relaxed);
        sleeper->next = released;
        released = sleeper;
    }
    os_unfair_lock_unlock(&b.lock);
    if (!released) return false;
    // The first keeps the list of the others and releases them after its reset.
    released->wake(Sleeper::Released | Sleeper::Lead);
    return true;
}

void JobSystem::eventOpened(void *event) {
    fullFence();
    Bucket &b = bucket(event);
    if (!b.count.load(std::memory_order_relaxed)) return;
    os_unfair_lock_lock(&b.lock);
    for (Sleeper *sleeper = b.first; sleeper; sleeper = sleeper->next)
        if (sleeper->event == event && !sleeper->batch) sleeper->wake(Sleeper::Released);
    os_unfair_lock_unlock(&b.lock);
}

void JobSystem::waitForBatch(BatchWords &batch, void *event, int priority, bool help,
                             void (*drain)(void *), void *context) {
    if (!(batch.state.load(std::memory_order_acquire) & Armed)) return;
    auto finish = [&] {
        if (drain) drain(context);
        batch.state.store(0, std::memory_order_release);
        batch.pending.store(0, std::memory_order_release);
    };
    // Help first: often the batch finishes without anyone sleeping.
    while (!(batch.state.load(std::memory_order_acquire) & Complete)) {
        void *job = help ? steal(priority) : nullptr;
        if (!job) break;
        run_(job);
    }
    // Sets HasWaiter if the batch is still armed, and returns the state before.
    // Before Complete that asks for a release. After it, nobody else looks at
    // the bit, so the one waiter that sets it owns the drain and reset.
    auto claim = [&] {
        uint32_t state = batch.state.load(std::memory_order_acquire);
        while (state & Armed && !(state & HasWaiter) &&
               !batch.state.compare_exchange_weak(state, state | HasWaiter, std::memory_order_acq_rel)) {}
        return state;
    };
    auto finishOrFollow = [&](uint32_t state) {
        if (!(state & Armed)) return;  // another waiter has already reset it
        if (!(state & HasWaiter)) return finish();
        // Another waiter owns the reset. Only its drain is left, so this is
        // short and rare.
        while ((batch.state.load(std::memory_order_acquire) & (Armed | Complete)) == (Armed | Complete)) usleep(20);
    };
    if (batch.state.load(std::memory_order_acquire) & Complete) return finishOrFollow(claim());

    Sleeper sleeper;
    sleeper.event = event;
    sleeper.batch = true;
    sleeper.priority = help ? priority : -1;
    enlist(sleeper);
    uint32_t state = claim();
    // Already finished or reset: unless a release has taken us along, nobody
    // will wake us.
    if ((state & (Armed | Complete)) != Armed && unlist(sleeper)) return finishOrFollow(state);
    // From here the batch may be freed once we are released, so only `sleeper`
    // says when it is done.
    uint32_t reasons = 0;
    while (!(reasons & Sleeper::Released)) {
        if (help) {
            addHelper(sleeper);
            fullFence();
            void *job = steal(priority);
            if (!job) reasons |= sleeper.sleep();
            bool claimed = !removeHelper(sleeper);
            // As for a worker: pass on a wake we will not act on at once.
            if (claimed && (job || reasons & Sleeper::Released)) wakeOne(priority);
            if (job) run_(job);
        } else {
            reasons |= sleeper.sleep();
        }
    }
    if (!(reasons & Sleeper::Lead)) return;
    Sleeper *others = sleeper.next;
    finish();
    while (others) {
        Sleeper *next = others->next;
        others->wake(Sleeper::Released);
        others = next;
    }
}

void JobSystem::waitForEvent(void *event, int priority, bool (*consume)(void *)) {
    if (consume(event)) return;
    Sleeper sleeper;
    sleeper.event = event;
    sleeper.priority = priority;
    enlist(sleeper);
    for (;;) {
        addHelper(sleeper);
        fullFence();
        if (consume(event)) break;
        void *job = steal(priority);
        if (!job) sleeper.sleep();
        if (!removeHelper(sleeper) && job) wakeOne(priority);
        if (job) run_(job);
    }
    if (!removeHelper(sleeper)) wakeOne(priority);
    unlist(sleeper);
}

}  // namespace BG3MFXMainLoop

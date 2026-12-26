#include "JobSystem.h"
#include <cstdlib>
#include <os/os_sync_wait_on_address.h>
#include <time.h>
#include <unistd.h>

namespace BG3MFXPowerMode {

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

uint32_t JobSystem::Sleeper::sleep(uint64_t nanoseconds) {
    if (uint32_t reasons = word.exchange(0, std::memory_order_acquire)) return reasons;
    os_sync_wait_on_address_with_timeout(&word, 0, sizeof(uint32_t), OS_SYNC_WAIT_ON_ADDRESS_NONE,
                                         OS_CLOCK_MACH_ABSOLUTE_TIME, nanoseconds);
    return word.exchange(0, std::memory_order_acquire);
}

// No wake is known to be lost, but a lost one would freeze the game, so every
// sleep ends by itself and looks again.
static constexpr uint64_t WorkerSleep = 500'000'000, BatchSleep = 100'000'000, EventSleep = 100'000'000;

JobSystem::JobSystem(int workersPerGroup, Run run) : run_(run) {
    if (workersPerGroup < 1 || workersPerGroup > 64) abort();
    for (int i = 0; i < 2 * workersPerGroup; ++i) workers_.emplace_back(new Sleeper);
}

void JobSystem::work(int group, int index, const volatile uint8_t *stop, void *stopEvent, void *(*push)(), void (*pop)(void *)) {
    const size_t perGroup = workers_.size() / 2;
    if ((size_t)index >= perGroup) abort();
    Sleeper &sleeper = *workers_[group * perGroup + index];
    const int leastUrgent = group * PrioritiesPerGroup + PrioritiesPerGroup - 1;
    const uint64_t bit = 1ull << index;
    sleeper.event = stopEvent;
    enlist(sleeper);
    bool claimed = false;  // a waker took our idle bit, so its wake is ours to end
    while (!*stop) {
        void *pool = push();
        // End the wake in flight before looking. A thread that skipped its wake
        // because of us has queued its job by then, so we or the next see it.
        if (claimed) endWake(group);
        void *job = steal(leastUrgent);
        if (claimed && job) passOn(group);
        for (; job; job = steal(leastUrgent)) run_(job);
        pop(pool);
        idle_[group].fetch_or(bit, std::memory_order_relaxed);
        fullFence();
        if (!hasWork(leastUrgent)) sleeper.sleep(WorkerSleep);
        claimed = !(idle_[group].fetch_and(~bit, std::memory_order_acq_rel) & bit);
    }
    if (claimed) endWake(group);
    passOn(group);
    unlist(sleeper);
}

void JobSystem::endWake(int group) {
    waking_[group].exchange(false, std::memory_order_acq_rel);
    fullFence();
}

void JobSystem::passOn(int group) {
    for (int p = group * PrioritiesPerGroup; p < (group + 1) * PrioritiesPerGroup; ++p)
        if (queues_[p].hasJob()) return wakeOne(p);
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

bool JobSystem::Queue::hasJob() {
    size_t at = head_.load(std::memory_order_relaxed);
    for (;;) {
        intptr_t lead = (intptr_t)(slots_[at % Slots].turn.load(std::memory_order_acquire) - (at + 1));
        if (lead == 0) return true;
        if (lead < 0) return overflowed_.load(std::memory_order_acquire) != 0;
        at = head_.load(std::memory_order_relaxed);
    }
}

bool JobSystem::hasWork(int priority) {
    for (int p = priority - priority % PrioritiesPerGroup; p <= priority; ++p)
        if (queues_[p].hasJob()) return true;
    return false;
}

bool JobSystem::wakeWorker(int group) {
    uint64_t idle = idle_[group].load(std::memory_order_relaxed);
    while (idle) {
        int index = __builtin_ctzll(idle);
        if (idle_[group].compare_exchange_weak(idle, idle & ~(1ull << index), std::memory_order_acq_rel)) {
            workers_[group * workers_.size() / 2 + index]->wake(Sleeper::Job);
            return true;
        }
    }
    return false;
}

void JobSystem::wakeOne(int priority) {
    const int group = priority / PrioritiesPerGroup;
    // With every worker busy, let a waiting thread help.
    if (!idle_[group].load(std::memory_order_relaxed) && !waking_[group].load(std::memory_order_relaxed)) return wakeHelper(priority);
    if (waking_[group].load(std::memory_order_relaxed) || waking_[group].exchange(true, std::memory_order_acq_rel)) return;
    if (wakeWorker(group)) return;
    // The last idle worker woke by itself. Others may have skipped a wake
    // because of ours, so look again on their behalf.
    endWake(group);
    wakeHelper(priority);
    for (int p = group * PrioritiesPerGroup; p < (group + 1) * PrioritiesPerGroup; ++p)
        if (queues_[p].hasJob()) {
            if (idle_[group].load(std::memory_order_relaxed)) return wakeOne(p);
            wakeHelper(p);
        }
}

void JobSystem::wakeHelper(int priority) {
    const int group = priority / PrioritiesPerGroup;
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
    return buckets_[((uintptr_t)event >> 3) * 0x9E3779B97F4A7C15ull >> 56];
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
        // Another waiter owns the reset, and at most has a job to finish first.
        // Rare.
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
    bool woken = false;  // to help: like a worker, wake the next if jobs remain
    while (!(reasons & Sleeper::Released)) {
        if (help) {
            // Released during the last job: take no more.
            if (sleeper.word.load(std::memory_order_relaxed) & Sleeper::Released) {
                if (woken) passOn(priority / PrioritiesPerGroup);
                reasons |= sleeper.word.exchange(0, std::memory_order_acquire);
                break;
            }
            addHelper(sleeper);
            fullFence();
            void *job = steal(priority);
            if (woken) passOn(priority / PrioritiesPerGroup);
            if (!job) reasons |= sleeper.sleep(BatchSleep);
            bool claimed = !removeHelper(sleeper);
            // As for a worker: pass on a wake we will not act on at once.
            if (claimed && (job || reasons & Sleeper::Released)) passOn(priority / PrioritiesPerGroup);
            woken = claimed && !job;
            if (job) run_(job);
        } else {
            reasons |= sleeper.sleep(BatchSleep);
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
    bool woken = false;
    for (;;) {
        addHelper(sleeper);
        fullFence();
        if (consume(event)) break;
        void *job = steal(priority);
        if (woken) passOn(priority / PrioritiesPerGroup);
        if (!job) sleeper.sleep(EventSleep);
        woken = !removeHelper(sleeper);
        if (!job) continue;
        if (woken) passOn(priority / PrioritiesPerGroup);
        woken = false;
        run_(job);
    }
    if (!removeHelper(sleeper) || woken) passOn(priority / PrioritiesPerGroup);
    unlist(sleeper);
}

}  // namespace BG3MFXPowerMode

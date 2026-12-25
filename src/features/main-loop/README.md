# Main loop

Technical name: `main-loop`. **Not connected to the game yet.** This folder
holds the library for Stage 1 of the
[main loop plan](../../../docs/dev/main-loop-plan.md). It is not in the runtime,
is not registered with root, and changes nothing for players.

- [`JobSystem`](JobSystem.h) replaces BG3's worker scheduler and its polling
  waits. Queuing a job wakes one sleeping thread directly, so there is no
  scheduler thread. A thread waiting on a batch or an event runs jobs at least
  as urgent as its own, and otherwise sleeps. Several threads can wait on one
  batch.
- [`FrameClock`](FrameClock.h) paces a loop with absolute deadlines.

## Fitting BG3's batches

BG3 inlines its batch bookkeeping, so `JobSystem` keeps the count and state word
at the start of `ls::WorkerThreadBatch` and their meaning. A waiter sets
`HasWaiter`; the thread that then sets `Complete` opens the batch's event. Three
rules follow for the hooks to come:

- The `OpenDoor` hook calls `openBatchEvent` before touching the event. If it
  returns true, the hook must return at once: the batch may be on the stack of a
  waiter that has already left.
- Every other `OpenDoor` calls `eventOpened` after marking the event open.
- The caller's `run` function does what BG3's worker does around a job:
  autorelease pool, thread-local wrappers, and `NotifyJobCompletion`.

## Tests

`build/bin/main-loop-smoke`, part of `make test`, stresses chained, stack-like
and shared batches, events, overflow, and jobs that arrive as a worker falls
asleep. A lost wake stops the test. It also checks that the clock is on time.

## Measured, synthetic

A model of BG3's waits and this library ran the same made-up frame graph on an
M5 Pro (macOS 27.3), three runs each. **These are not game results.** The plan
has the table and its limits.

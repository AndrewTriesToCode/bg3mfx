# Power Mode

Technical name: `power-mode`.

Opt-in with `BG3MFX_FEATURE_POWER_MODE=1` (the `bg3mfx` launcher sets it);
requires custom-menu. It replaces CPU Thread Idling (`thread-idling`).

## Behavior

BG3's threads look for work by polling and yielding, which keeps cores busy
doing nothing. This feature replaces BG3's job scheduling and its waits, so a
thread with nothing to do sleeps. That is active in every mode.

It also adds a **Power Mode** option in Options → Gameplay, below Input Mode:

| Mode | Threads at low priority |
| --- | --- |
| Normal (default) | None |
| Low Power | The High job workers |
| Eco | All job workers, Main, GameThread and the server |

A choice applies at once and is saved (`BG3MFXPowerMode`). Texture
streaming, file I/O, audio, network and system threads always keep their own
priority.

macOS has no public way to choose a core type, so a mode is a hint. On an M5 Pro
(macOS 27.3), threads at priority 4 ran almost only on the lower tier of cores
and threads at 5 on the top one. macOS decides that and may decide differently
with load, heat or another Mac. No QoS class is used: BG3 gives its threads
fixed priorities, which takes them out of the QoS system for good.

**Limits.** macOS can hold low-priority threads back while other programs are
busy. In Low Power the frame rate then drops, since Main waits for the workers.
Macs with only a few efficiency cores have not been tested. Neither have
dialogue, combat, saving, the server's tick rate, and long sessions in Low Power
and Eco.

## Implementation

- [`JobSystem`](JobSystem.h) queues jobs and puts threads to sleep. Queuing a job
  wakes a sleeping worker directly. One worker wake is in flight per group at a
  time, and a woken worker wakes the next if jobs remain. A thread waiting for a
  batch or an event runs jobs at least as urgent as its own, and otherwise sleeps.
- [`ThreadPriorities`](ThreadPriorities.h) lowers and restores threads. Workers
  report themselves; Eco finds the others by name, again every 3 s for threads
  that start later.
- [`PowerMode.mm`](PowerMode.mm) installs the hooks and the option. Every
  replaced or called address is checked first, and nothing changes if one differs.

BG3 keeps its worker threads, jobs, batches and events. These functions are
replaced: `ScheduleJob`, `StealJob`, `WaitForCompletion`,
`WaitForEventAndDoWork`, `GameClock::CapFrame` and the worker loop. `OpenDoor`
is wrapped.

BG3 inlines its batch bookkeeping at over a hundred sites, so the count and state
word at the start of `ls::WorkerThreadBatch` keep their meaning. A waiter sets
`HasWaiter`; the thread that then sets `Complete` opens the batch's event. If
`openBatchEvent` returns true, the `OpenDoor` hook must return at once: the batch
may be on the stack of a waiter that has already left.

`CapFrame` sleeps on one critical kernel timer. It no longer runs jobs meanwhile.

No wake is known to be lost, but every sleep still ends within half a second and
looks again.

## Tests

`build/bin/power-mode-smoke`, part of `make test`, stresses chained, short-lived
and shared batches, events, overflow, passed-on wakes, helping waiters, thread
priorities and quitting. A lost wake stops the test. It is synthetic.

## Measured

Displayed, Lower City, idle party, M5 Pro, 120 Hz with VSync, Game Mode on,
2026-12-25. One 20 s sample each; processor power of BG3 only:

| Mode | Power | Frame rate | With 12 busy background threads |
| --- | --: | --: | --: |
| Normal | 11.8 W | 120 fps | 120 fps, 12.2 W |
| Low Power | 8.4 W | 120 fps | 80 fps, 7.4 W |
| Eco | 1.5 W | 56 fps | Not measured |

Eco was measured while it still lowered texture streaming and file I/O.

Against CPU Thread Idling at the same settings, a prototype of this job system
used about 7 to 11% less processor energy per frame. The
[main loop plan](../../../docs/dev/main-loop-plan.md) has those runs.

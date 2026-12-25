# Main loop rearchitecture plan

A stand-alone replacement for BG3's frame loop, designed for Apple silicon.
Priorities, in order: performance, efficiency, low power. Only the Stage 1
library exists, tested offline; nothing is connected to the game. Findings are for BG3 4.1.1.7854485 (arm64), and addresses
are unslid.

## Summary

BG3 runs a Windows-style loop: threads poll for work, wait by yielding, and pace
frames by spinning on the clock. In a stock 60 fps capped scene, 4.7 cores were
busy, but only 1.7 of them did work.

The new loop keeps BG3's game systems, render stages and shaders, and replaces
what drives them:

1. One frame clock. Every wait blocks, either on a dependency or until an
   absolute deadline.
2. A job system without a scheduler thread. Queuing a job wakes a worker
   directly.
3. Threads we create, with QoS classes, so macOS can place them.
4. Later, and only if measurements justify it: more overlap between simulation
   and rendering, and Metal 4 submission.

The existing features already recover part of the waste, so **each stage must
beat today's BG3MFX, not just stock BG3**. Stage 0 measures that gap and can end
the project.

### Status, 2026-12-25

- **Stage 0, static half: done.** BG3's job system can be intercepted if its
  batch layout is kept ([details](#can-bg3s-job-system-be-intercepted)). The live
  half needs a gameplay save.
- **Stage 1: built and passing offline**, in
  [`src/features/main-loop/`](../../src/features/main-loop/README.md). In a
  synthetic model it used 38% fewer busy cores uncapped at the same frame rate
  ([results](#stage-1-results-synthetic)). Its wake latency gate is not settled.

## The loop today

### Threads

| Thread | Runs | Paced by |
| --- | --- | --- |
| Main | AppKit events and all rendering | Doors from GameThread, frames in flight, drawables |
| GameThread | Client simulation, input, UI | Doors from Main, `CapFrame` |
| ServerWorker | Server simulation, 30 ticks/s | `CapFrame` |
| WorkerThreadScheduler | Watches queue depth and wakes workers; drains the overflow queue | Yield loop |
| WT/High, WT/Low | Jobs; 6 + 6 threads on this M5 Pro (6 + 12 cores) | Up to 500 µs polling, then a semaphore |

### One frame

```
GameThread   jobs barrier | input | open A | App::Update (ECS) ........ | open B, C | wait D
Main (render)                       wait A, B | uploads | wait C | begin | record + submit | end
Worker job                                                          LeaveGameDrawScope: open D
```

A, B, C and D are the doors at context offsets 0x00, 0x20, 0x30 and 0x10.

- `-[AppDelegate launchGame]` (0x100b8db30) loops over: drain events,
  `BaseApp::OnIdle` (0x105d0f2e4), `RenderThread::Update` (0x1060db3b8). There
  is no run loop or display link, so rendering delays event handling.
- `GameThread::DoWork` (0x105f9072c) runs `SyncGameJobs`, `CapFrame`, input,
  then `App::Update` (0x100bd4508). `SyncGameJobs` (0x100bd8814, 0x105d221ac) is
  a serial barrier with up to about nine batch waits.
- `LeaveGameDrawScopeJob` (0x1060daf04) opens door D. The next simulation frame
  can overlap only the part of rendering after that point.
- `RenderFrame::FinishRecording` replays recorded commands into Metal on the
  main thread. It held 91–96% of main-thread samples in both new traces,
  including the job waits inside it.
- `MetalRenderer::BeginFrame` (0x10645da1c) allows three frames in flight.

### How it waits

| Code | Behavior |
| --- | --- |
| `GameClock::CapFrame` 0x1064d1b8c | Steals jobs and yields, then spins for the last 1 ms |
| `WorkerThreadScheduler::DoWork` 0x1065516e0 | Yields for about 101 µs before each sleep |
| `WorkerThreadWorker::DoWork` 0x106553604 | Yields for up to 500 µs before sleeping |
| `WaitForEventAndDoWork` 0x106552e80 | Steals a job or sleeps 1 ms, repeatedly |
| `WorkerThreadBatch::WaitForCompletion` 0x1065512d4 | Yields and steals, spins 400 times, then blocks |

`_threadstartroutine` (0x106504bec) gives threads explicit scheduling parameters
through `pthread_setschedparam`, which takes them out of the QoS system. It can
also request a thread affinity tag (`THREAD_AFFINITY_POLICY`). BG3 imports no
QoS or workgroup functions.

### Can BG3's job system be intercepted?

Yes, by replacing its functions and keeping its objects. From disassembly of
every call site in 4.1.1.7854485:

| Part | Finding | Consequence |
| --- | --- | --- |
| Queuing a job | Inlined at 203 sites: they raise the batch's count, test its state, then call `ScheduleJob` or fill the batch's own queue and call `FlushJobQueueToWorkers` | Keep the batch layout; replace `ScheduleJob` |
| Finishing a batch | Inlined at 138 candidate sites in 73 functions. 68 of these call `OpenDoor`; the other 5 only match by chance | Replace `OpenDoor` |
| Waiting | `WaitForCompletion`, `WaitForEventAndDoWork`, `WaitEvent`, `StealJob` | Replace these |
| Scheduler queues | Used directly only by the scheduler's own functions and `CapFrame` | Free to change once `CapFrame` is replaced |
| Batch lifetime | Many batches are on the caller's stack | Never touch one after its waiter is released |

BG3 already lets the last job of a batch start the batches that depend on it.
That part stays as it is.

Not covered: indirect calls, and whether BG3 relies on job order by accident.
Only a live run can show those.

## Measurements

M5 Pro, 64 GB, macOS 27.3, stock BG3, launched with `open`, nice 0.

### New, 2026-12-25, 4.1.1.7854485

CPU use and power come from `procpower`, without tracing:

| Scene | CPU | CPU power |
| --- | --: | --: |
| In game (The Hollow), app in the background | 380% | 5.5–6.6 W |
| Title screen, focused | 249% | 1.9 W |
| Main menu, focused | 380% | 2.0 W |

A 5.3 s System Trace of the background scene, in percent of each thread's time:

| Thread | Work | Spin | Lock | Main wait loop |
| --- | --: | --: | --: | --- |
| ServerWorker | 37 | 59 | 2 | `CapFrame` |
| WorkerThreadScheduler | 0 | 97 | 0 | Its yield loop |
| GameThread | 15 | 80 | 2 | `CapFrame` |
| Main | 10 | 3 | 1 | Asleep 87% |
| WT/High, each of 6 | 3 | 1 | 1 | Asleep 94% |

- About 2.4 of 3.5 busy cores were spinning, in an app nobody was looking at.
- The main menu presented at a median interval of 8.6 ms (about 116 fps).
- **CPU percentage does not predict power.** 380% cost 2.0 W in the menu, where
  no time was on the super cores, and about 6 W in the background scene, which
  was about 90% on them. The scenes differ, so this shows no cause, but it is
  why the gates below use energy per frame.

### Retained, October 2026, mostly on 4.1.1.7631656

| Measurement | Result |
| --- | --- |
| Stock, Lower City, 60 fps cap (10 s trace) | 1.73 cores working, 2.35 spinning, 0.61 on locks |
| Lower City power, stock | CPU about 21.5 W, GPU about 24 W |
| `thread-idling`, 95–96 fps | CPU 23.7 → about 11 W |
| `thread-idling`, uncapped at about 186 fps | CPU 727 → 596% |
| `reduce-locking`, 60 fps cap | CPU 205 → 162%, 6.6 → 5.8 W |
| Server tick | About 9 ms of work per 33 ms |
| GPU frame, Lower City | About 9.1 ms, and the limit at normal settings |

### Not measured

- **Focused gameplay on this build.** The latest save needs three mods that are
  missing or disabled. It was not loaded, to avoid saving over it without them.
- The time from each door opening to its waiter running, and how long door D
  holds back the next simulation frame.
- The graphics settings and frame cap in use for the new runs; they could not be
  read. Compare the new numbers with each other, not with the retained ones.
- Tracing raised the menu from 3.8 to 6.3 busy cores. Its trace is good for
  finding where time goes, not for how much.

## Target design

```
Frame clock    deadline N ------------------------------ deadline N+1
Simulation     | input, sim N | publish |                | input, sim N+1 |
Render               | extract N | record on workers | submit N |
GPU                                                     | frame N |
Server         own absolute 33.3 ms timer, blocked between ticks
Workers        run ready jobs, otherwise blocked
```

### 1. Frame clock

One object owns frame timing; `CapFrame` and the door chain no longer do.

- **VSync on:** a `CAMetalDisplayLink` on its own run-loop thread supplies the
  drawable and target presentation time.
- **VSync off or capped:** absolute deadlines, so error does not accumulate,
  with a `kevent` timer marked `NOTE_CRITICAL`. Not `mach_wait_until`: macOS
  delayed it by 2 to 8 ms ([timers](#timers)). Uncapped, only frames in flight
  limit the rate.
- **Late start:** when there is slack, start simulation at the deadline minus
  recent high-percentile simulation, render and GPU time, plus a margin. Input
  is then fresher, and idle time becomes one long sleep.
- Simulation time advances by presentation time, not by when a thread woke.
- In the background, the same clock runs at BG3's background rate and blocks.

### 2. Blocking primitives

- Each sleeping thread waits on its own word with `os_sync_wait_on_address`
  (public since macOS 14.4), and doors and batches keep a list of sleepers. Many
  threads can wait on one batch: one resets it, then releases the rest. BG3's completion event holds one semaphore, which is why
  `thread-idling` had to leave `WaitForCompletion` yielding.
- No timed polling. A waiter that can also run jobs registers for both events
  and is woken by whichever comes first.
- A short spin is allowed only where a benchmark shows it saves energy or frame
  time. The default is none.

### 3. Job system

- **No scheduler thread.** Whoever queues a job wakes one sleeping worker, or a
  waiting thread if every worker is busy.
- One queue per priority, as in BG3. Per-worker queues only if a live trace shows
  contention on them.
- A thread waiting on a batch helps only with work at least as urgent, so a long
  background job cannot delay a frame.
- `SyncGameJobs` becomes dependencies, one barrier at a time. A barrier stays
  until what it protects is known.

### 4. Threads and cores

| Work | QoS class |
| --- | --- |
| Frame clock, main, simulation, render | User interactive |
| Frame jobs | User interactive |
| Server tick | User initiated |
| Low-priority jobs | Utility, after checking dialogue audio |

- BG3's threads have left the QoS system, so the runtime creates its own and
  runs BG3's `DoWork` bodies or their replacements on them.
- Size the pool from `hw.perflevel*` at launch, and cap it by measured
  parallelism. More awake workers is not a goal.
- No core pinning and no background QoS. Background placement delayed dialogue
  and slowed the server to 27.5 ticks/s, and the user removed it.
- Frame-deadline workgroups are not planned: the SDK has no public function to
  create an interval workgroup.

### 5. Simulation and render overlap

Door D exists because rendering reads live game state. The goal is to copy what
rendering needs into a frame packet early, then open D. The packet would hold
visible objects, transforms, bone palettes, material parameters and UI commands.

This has the most uncertain cost and benefit. It helps only when CPU-bound, and
every later read of live state must be found first. It proceeds only if Stage 0
shows door D limits the frame rate.

### 6. Submission

- Uniforms come from per-thread slices of the frame buffer at every site,
  extending `reduce-locking` beyond its two hottest sites.
- Try two frames in flight when pacing has slack, and keep three when GPU-bound.
- Metal 4 is a separate backend for the recorded command stream: reusable
  command buffers, one allocator per frame in flight, argument tables, residency
  sets, and passes split across workers with suspend and resume. Metal 4 does
  not track hazards, so every dependency Metal handles today needs an explicit
  barrier. That is the main cost.
- Metal 3 and Metal 4 queues can coexist, so one pass can be converted and
  compared at a time.

## How it fits into BG3MFX

A new feature, `src/features/main-loop/`, off by default, patches the running
process like the others. The installed game is not modified.

| Seam | Replacement |
| --- | --- |
| `RenderThread::Update`, called from `BaseApp::OnIdle` | Our frame driver |
| `GameThread::DoWork`, `ServerWorker::DoWork` | Our loops, calling BG3's `Update` functions |
| `WorkerThreadScheduler` and `WorkerThreadBatch` functions | Our job system, keeping BG3's object layout |
| `GameClock::CapFrame` | The frame clock |
| `MetalRenderer::BeginFrame` and the present path | Our frames in flight, through metal-hooks |

| Existing feature | With the new loop |
| --- | --- |
| `thread-idling` | Replaced; root must not install both |
| `reduce-locking` | Slice design reused; its two patches replaced in Stage 4 |
| `max-frame-rate` | Setting kept; feeds the frame clock |
| `render-thread-optimizations`, `animation-optimizations` | Unchanged |
| `metalfx` | Frame Generation presents on its own schedule, so it must take deadlines from the frame clock |

It installs completely or not at all: if any expected instruction differs, BG3
keeps its own loop and the player is told through `BG3MFXFail`.

## Stage 1 results, synthetic

Offline on an M5 Pro, macOS 27.3, on AC power. A made-up frame graph (three job
batches plus serial work, a render thread and a 30 Hz server) ran on a model of
BG3's waits and on the new library. Medians of three alternating 1.8 s runs.
**The model is not BG3**: it has six workers, no locks, no GPU and no game code.

| Scene | | Frame rate | Busy cores | CPU energy per frame | Frame work, median |
| --- | --- | --: | --: | --: | --: |
| Uncapped | BG3 model | 325 | 5.89 | 42.1 mJ | 3.08 ms |
| | New | 327 | 3.63 | 21.2 mJ | 3.07 ms |
| 60 fps cap | BG3 model | 59.9 | 2.77 | 176 mJ | 3.14 ms |
| | New | 59.8 | 1.03 | 13.3 mJ | 4.67 ms |
| 60 fps, light work | BG3 model | 60.0 | 2.19 | 176 mJ | 0.30 ms |
| | New | 60.0 | 0.11 | 0.3 mJ | 0.83 ms |

- Uncapped, the frame rate is the same within noise. The gain is energy.
- **At a cap, each frame's work takes longer:** 1.5 ms more here. Cores that
  sleep between bursts ran at about 2.9 GHz instead of 4.3. The frame still met
  its deadline, but late start must use times measured at that speed.
- **The first job of a batch starts later:** a median of 5 to 11 µs, against
  under 1 µs for a worker that is still polling. Waking a sleeping thread costs
  this. Uncapped frame times did not suffer.
- Giving the BG3 model QoS threads changed nothing measurable, so the saving
  comes from blocking, not from QoS.
- Frame interval at the cap, 99th percentile: 16.69 ms, against 16.67.
- The energy ratios are far larger than any game will show, because the model
  has little work between waits. Do not quote them as expected savings.

### Timers

How late a thread woke from an 8 ms sleep, median, in microseconds:

| Timer | Outside QoS, as BG3's threads | User interactive QoS |
| --- | --: | --: |
| `mach_wait_until` | 2,009 | 4,006 |
| `kevent` with `NOTE_CRITICAL` | 21 | 21 |

- `mach_wait_until` was late by about a quarter of the wait, or half with user
  interactive QoS. Energy per wake was similar for both timers.
- Results were the same from a shell and from an app launched with `open`. Not
  checked in BG3, or in a focused or full-screen app.
- Two current features use `mach_wait_until`. Frame Generation waits with it to
  space its two images, which could make them uneven. `thread-idling` uses it for
  waits of about 1 ms or less, where the error is mostly inside its margin.

## Stages

Each stage is usable alone, has an off switch while in development, and stops if
its gate fails. Stages 5 to 7 are optional.

| Stage | Work | Continue if |
| --- | --- | --- |
| 0. Baseline | Measure stock and current BG3MFX. Time the doors. List the callers and inlined uses of batch and event fields | At least 0.3 cores or 10% of CPU energy per frame is still wasted with current features, and batch fields can be intercepted safely |
| 1. Primitives | Doors, timers and job system as a library with offline tests | No lost wakeups in stress tests: passed. Wake latency no worse than BG3's: not met for the first job of a batch, met for doors uncapped. Decide from live frame times |
| 2. Job system | Replace the scheduler, workers and batch waits | Common gates |
| 3. Clocks | Replace `CapFrame`, server pacing and door polling; add the display link and late start | Common gates; server holds 30 ticks/s |
| 4. Uniforms and frames in flight | Slices at all sites; test two frames | Common gates; lock time below 0.05 cores |
| 5. Overlap | Frame packet, earlier door D | Uncapped CPU-bound frame rate up at least 5% |
| 6. Metal 4 | Convert one pass, then decide | Submission time for that pass down at least 25%, image identical |
| 7. Event thread | Rendering off the AppKit thread | A measured event or resize stall that it fixes |

Stages 2 and 3 carry most of the expected power benefit. Stage 7 is last because
BG3's window code, overlay and dispatchers may assume that rendering happens on
the main thread.

### Common gates

Compared with **current BG3MFX**, same scene and settings, three alternating
runs each. These are targets, not predictions.

- Frame rate: average and 1% low no worse than run-to-run variation.
- Frame interval at a 60 fps cap: 99th percentile no worse.
- CPU energy per frame: lower.
- Spin time below 0.1 cores in total, at a cap and in the background.
- Input to present: no worse.
- A one-hour session with combat, dialogue, cutscenes, saving, loading, resizing
  and fullscreen changes, without hangs or late dialogue.

### Test scenes

| Scene | Purpose |
| --- | --- |
| Lower City crowd, 60 fps cap | Efficiency; matches the retained data |
| Lower City crowd, Low, uncapped | CPU-bound performance |
| A quiet area, VSync on | Pacing and power at light load |
| The same area, in the background | Idle cost |

## Risks

| Risk | Handling |
| --- | --- |
| BG3 code reads batch or event fields directly | It does, at over 200 sites; the library keeps the layout |
| Order that BG3 relies on by accident | Replace one barrier at a time; stress tests with shuffled job order |
| A lost wakeup hangs the game | Stress tests, checked against five deliberately broken copies of the library; all five fail |
| Blocking lets cores slow down, so capped frames take longer | Measured offline at 1.5 ms; check input to present live before Stage 3 |
| Thread-local setup and dispatcher registration on our threads | Copy BG3's thread start sequence; check in Stage 1 |
| Each BG3 update moves the addresses | One table per build, exact instruction checks, all or nothing |
| GPU hang while developing Stage 6 | Reboot before trusting later results; a hang can leave the driver stuck |

## Considered and left out

- **Early GPU submission.** Tried in October and dropped: time to present
  improved only from 22.0 to 21.5 ms. Metal 4 does not change that by itself.
- **Parallel encoding with Metal 3.** Estimated at about 1 ms, only when
  CPU-bound, and it needs a second copy of the renderer's state. Stage 6 is the
  route if this becomes worthwhile.
- **Lower image quality or a lower frame rate.** Players choose those. A frame
  cap on the main menu would save power, but needs the owner's decision.
- **GPU workload.** The GPU uses about half the power in heavy scenes, and this
  plan does not reduce it. That limits the whole-machine saving at the same
  frame rate.

## First steps

1. The owner loads a Lower City save with its mods and settings in place.
2. Record the four scenes with stock BG3 and with current BG3MFX.
3. Time the four doors with a temporary probe under `build/`.
4. Decide on Stage 2 from those results.

## Evidence

- New traces, samples and scripts: `build/evidence/2026-12-25-main-loop/`
  (local, not committed).
- Stage 1 benchmark, timer tests and their results: `bench/` in that folder.
- Retained baseline: `build/analysis/baseline/`.
- Background: [app lifecycle](static-analysis/app-lifecycle.md),
  [Metal renderer](static-analysis/metal.md), [architecture](architecture.md).
- From static disassembly only: the frame order, the door offsets, and the
  behavior inside each wait function. The live traces confirm which loops spin.
- Unresolved: how BG3 chooses the worker count, and several virtual calls in
  `RenderThread::Update`.

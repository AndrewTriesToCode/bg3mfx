# Main loop rearchitecture plan

A stand-alone replacement for BG3's frame loop, designed for Apple silicon.
Priorities, in order: performance, efficiency, low power. Its job system and
lower-tier threads shipped as [Power Mode](../../src/features/power-mode/README.md);
the rest is a plan. Findings are for BG3 4.1.1.7854485 (arm64), and addresses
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
  batch layout is kept ([details](#can-bg3s-job-system-be-intercepted)).
- **Stage 0, live half: one scene measured** ([results](#lower-city-stock-and-current-bg3mfx)).
  Current BG3MFX already halves CPU energy per frame. About 0.37 cores still
  spin, so the 0.3 core gate is met, but only just. The doors are not timed yet.
- **Stage 2: built as [Power Mode](../../src/features/power-mode/README.md)**,
  which replaces `thread-idling`. The job system saves about 7 to 11% of CPU energy
  per frame over the earlier BG3MFX ([prototype](#prototype-with-fewer-wake-ups)),
  below this plan's 10% bar at the low end. It was kept as the base for the power
  modes.
- **Core steering: part of Power Mode.** Moving the High workers to the lower core
  tier saves about 30% of CPU power at 120 fps, but the frame rate drops when the
  Mac is busy ([results](#steering-threads-to-the-lower-core-tier)).
- **Stage 1: built and passing offline**, now in Power Mode. In a synthetic model it
  used 38% fewer busy cores uncapped at the same frame rate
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

### Lower City, stock and current BG3MFX

Displayed gameplay on 2026-12-25, BG3 4.1.1.7854485: the statue square with a
crowd, party idle, same save and camera. 1728 x 1080 borderless, Ultra, FSR 1.0
Performance, TAA, triple-buffered VSync at 120 Hz, no frame cap, Metal HUD on.
Runs in the order stock, BG3MFX, stock. Each row is 15 to 20 s without tracing.

| Run | Frame rate | Busy cores | CPU power | CPU energy per frame |
| --- | --- | --- | --- | --- |
| Stock, run 1 (Game Mode off) | 106.2 fps | 7.4 | 23.5 W | 222 mJ |
| Stock, run 2 (Game Mode on) | 102.3 fps | 7.1 | 22.6 W | 221 mJ |
| BG3MFX, sample 1 (Game Mode on) | 120.0 fps, the display's limit | 4.1 | 13.5 W | 112 mJ |
| BG3MFX, sample 2, same launch | 120.0 fps | 4.1 | 12.6 W | 105 mJ |
| Stock, in the background | Not recorded | 4.1 | 15.9 W | |
| BG3MFX, in the background | 29.9 fps | 1.2 | 3.9 W | |

BG3MFX ran with MetalFX, Frame Generation, Improved Display, Improved Draw
Distance and Max Frame Rate off, so these are all rendered frames. Its shadow and
SSAO features were on and also change GPU work, so the frame rate gain is not
only from the CPU features.

Where the cores went, from a 4 s System Trace of each run. Tracing adds load, so
use these for proportions:

| Cores | Stock, run 1 | Stock, run 2 | BG3MFX |
| --- | --- | --- | --- |
| Working | 4.52 | 4.24 | 3.89 |
| Spinning | 1.87 | 1.54 | 0.37 |
| On locks | 1.41 | 1.13 | 0.02 |
| Ready, waiting for a core | 0.22 | 0.38 | 0.53 |

What this means for the plan:

- The remaining spin is spread out: about 0.11 cores each in the scheduler
  thread and the six high-priority workers together, 0.10 on Main, and the rest
  on GameThread and ServerWorker. Removing all of it frees at most about 9% of
  busy core time in this scene. The energy saving is not known.
- The locks are no longer a target; `reduce-locking` has removed them.
- The scheduler thread woke about 17,800 times a second and the workers about
  21,500 in total. Direct wake-ups would remove the scheduler's share. The cost
  of those wake-ups is not measured, and could be the larger part of the gain.
- VSync held BG3MFX at 120 fps, so this does not show its CPU-bound limit.

### Job system prototype in BG3

A temporary library, loaded with current BG3MFX, that replaced BG3's job queues,
worker and batch waits, the GameThread's event wait and `CapFrame`. BG3 kept its
own threads, batches and events. Same scene and settings as above, 2026-12-25,
launches in the order BG3MFX, prototype, BG3MFX, prototype:

| Launch | Frame rate | Busy cores | CPU power | CPU energy per frame |
| --- | --- | --- | --- | --- |
| BG3MFX, launch 1 (Game Mode on) | 120.0, 120.0 fps | 4.1, 4.1 | 13.5, 12.6 W | 112, 105 mJ |
| Prototype, launch 1 (Game Mode on) | 120.0, 120.0 fps | 3.8, 3.9 | 11.8, 11.9 W | 98, 99 mJ |
| BG3MFX, launch 2 (Game Mode off) | 119.5 fps | 3.9 | 12.2 W | 102 mJ |
| Prototype, launch 2 (Game Mode on) | 120.0, 120.0 fps | 3.9, 3.9 | 12.5, 12.7 W | 104, 106 mJ |

Another sample from BG3MFX launch 2 is left out: its frame rate fell to 60 fps
partway, for a reason not found (107 mJ over the whole sample). Prototype launch 1
did not show BG3's mod notice, which the other prototype launch and BG3MFX
launch 2 did; its open mod files were not checked.

- **Energy: no proven gain.** The prototype averages about 5% less per frame, but
  the ranges overlap and launches of the same build differ by as much.
- **Background: no gain.** 2.8 to 3.8 W, against 3.8 to 4.1 W for BG3MFX. The
  prototype's one low reading came as its CPU use rose, so it is not a saving.
- **Spin: gone.** 0.00 cores in the traces, against 0.34 to 0.37 for BG3MFX.
- **Wake-ups: moved, not removed.** The scheduler thread went from about 17,800 a
  second to 0, but the high-priority workers rose from 21,000 to 24,000 to between
  36,000 and 40,000. The totals for BG3's named threads are 44,000 to 49,000,
  against 43,000 to 48,000.
- **Stability:** two launches loaded the save, ran for several minutes and quit
  normally. No lost wake-ups were seen. This is not the one-hour test.

BG3 queues about 88,000 jobs a second here, and the prototype wakes a worker about
35,000 times a second, or 290 times a frame. So the next gain, if there is one, is
in waking fewer workers for short jobs, not in how a worker is woken.

### Prototype with fewer wake-ups

Two rules were added to the prototype, switchable while the game runs:

- **Chain:** at most one worker wake-up in flight per group. The woken worker
  takes a job and wakes the next worker only if jobs are still waiting.
- **Linger:** chain, and one High worker polls for 10 or 50 us before it sleeps.

Rules compared within one Lower City launch, 8 s samples in mixed order, all at
120 fps:

| Rule | Samples | CPU power | Worker wake-ups per second |
| --- | --- | --- | --- |
| Wake for every job | 3 | 12.1 to 12.3 W | About 36,000 |
| Chain | 4 | 11.5 to 11.9 W | About 20,000 |
| Chain, linger 10 us | 3 | 12.0 to 12.4 W | About 16,000 |
| Chain, linger 50 us | 2 | 12.4 to 12.6 W | About 14,000 |

Chain saves about 4% over waking for every job. Lingering wakes fewer workers but
uses more power than chain alone.

Chain against current BG3MFX, alternating launches in the order shown, all at an
average of 120.0 fps. The first pair is 20 s per launch, the others 45 s:

| Pair | Prototype | BG3MFX | Difference per frame |
| --- | --- | --- | --- |
| 1 (Game Mode on, off) | 11.55 W, 96 mJ | 12.93 W, 108 mJ | -11% |
| 2 (Game Mode on, on) | 12.13 W, 101 mJ | 13.07 W, 109 mJ | -7% |
| 3 (Game Mode on, on) | 12.27 W, 102 mJ | 13.31 W, 111 mJ | -8% |

- **Energy: a repeatable gain of about 7 to 8%**, about 1 W of CPU power, in the
  two pairs with Game Mode matched. This is below the 10% set for continuing.
  Earlier BG3MFX launches ranged from 102 to 112 mJ, so compare only within pairs.
- **CPU: 3.7 to 3.8 busy cores**, against 4.0 to 4.1. Spin stays at 0.00 cores,
  against 0.37 for BG3MFX in pair 1.
- **Wake-ups:** 23,000 a second on the High workers in a trace, about the same as
  BG3MFX, and none on the scheduler thread, against 17,500.
- **Background: no clear gain.** 3.5 to 3.6 W with chain, against 3.8 to 4.1 W for
  BG3MFX in earlier launches; not compared in alternating launches.
- **Open question:** in the third launch one wait for a batch lasted over a
  second during play. It ended by itself and the frame rate stayed at 118 fps or
  more. Its cause is not known. No missed jobs or events were counted.

When measuring, wait about 20 s between quitting BG3 and launching it again. macOS
ends Game Mode late, and after a quick relaunch it took it from the new game.

### Steering threads to the lower core tier

This Mac (M5 Pro) has 6 "Super" and 12 "Performance" cores and no cores named
efficiency, so the lower tier here means the Performance cores. macOS has no public
call to choose a tier. In a synthetic test on this Mac, plain threads at priority 4
or lower ran mostly on the lower tier and used about half the energy for the same
work in short bursts, at a small fraction of the speed. At priority 5 or higher they
ran on the Super cores, so there is no middle setting.

The prototype set groups of BG3's threads to priority 4 while the game ran. System
threads were left alone. Lower City, same scene and settings as above, 120 Hz
VSync, Game Mode on, 2026-12-25. One launch per column, 44 s per row (20 s and 8 s
for the last):

| Threads on the lower tier | Current BG3MFX jobs | Prototype jobs | 1% low |
| --- | --- | --- | --- |
| None | 12.8 W, 120.0 fps | 11.8 W, 120.0 fps | 120, 120 fps |
| High and Low workers | 9.4 W, 119.9 fps | 8.5 W, 119.9 fps | 108, 108 fps |
| Workers, server, streaming and I/O | 8.4 W, 119.8 fps | 7.5 W, 119.8 fps | 103, 106 fps |
| All, with Main and GameThread | 1.3 W, 51 fps | 1.2 W, 53 fps | 34, 26 fps |

Frame rates and 1% lows are from the times frames were shown.

- **Most of the saving is from steering, not the job system.** With current BG3MFX
  jobs it saves 27 to 34% at 120 fps. The prototype adds about 8 to 11% in each row.
- **Steering everything costs over half the frame rate**, but uses about 77% less
  CPU energy per frame. It did not reach 60 fps.
- **It adds rare hitches.** Each 44 s sample with threads steered had one frame of 33
  to 58 ms and up to three shorter ones. The samples without steering had none.
- **It leaves less headroom.** Busy cores rose from 4.0 to between 5.0 and 5.3,
  and only a scene held at 120 fps by VSync was measured.
- **The High workers give most of the worker saving.** The Low workers alone saved
  nothing (12.1 W against 12.0 W in an 8 s sample).
- **Not checked:** dialogue, server ticks per second, movement, combat, saving,
  loading, battery use of the whole Mac.

An earlier feature, dynamic worker core prioritization, put the High workers in the
background and was removed in October 2026: about 0.9 W was judged not worth the
extra CPU time and frame rate risk. Background placement of the Low workers had
delayed dialogue, and of the server had slowed it to 27.5 ticks/s. Priority 4 is a
different setting, and whether it has those effects is not known.

In the prototype launch, 3 jobs were counted as possibly missed during startup and
loading. That check could not tell a missed job from a slow worker already on its
way. A corrected check counted none in the next launch that was checked, and it
still catches four deliberately broken versions offline.

### Main and GameThread lowered separately

Prototype jobs, a later launch, two samples of 12 s per setting (one for none
lowered), no raising on demand:

| Lowered to priority 4 | CPU power | Mean fps |
| --- | --- | --- |
| None | 11.7 W | 120.0 |
| GameThread alone | 11.3, 11.3 W | 120.0, 120.0 |
| Main alone | 10.5, 11.1 W | 118.7, 119.2 |
| Main and GameThread | 8.8, 8.6 W | 107.5, 108.1 |
| All but Main and GameThread | 7.5, 7.6 W | 120.0, 120.0 |
| All but Main | 3.0, 2.1 W | 74.4, 70.1 |
| All but GameThread | 3.1, 2.7 W | 68.5, 65.2 |
| Everything | 1.7, 1.3 W | 58.4, 52.8 |

- **Neither thread alone explains the drop.** With everything else lowered, lowering
  either one costs most of it. Main costs slightly more.
- **The rest being lowered matters as much.** One CPU reading per setting, in CPU time
  per frame: Main takes 4.7 ms normally, 7.4 ms lowered alone and 12.1 ms with the
  rest lowered too. GameThread takes 5.1, 6.9 and 10.2 ms. A frame at 120 fps is
  8.3 ms. Slower clocks or sharing the lower tier could explain it; neither was
  measured.
- Main and GameThread therefore both need to stay on normal placement.

### Cause of the hitches, and raising priority on demand

A log of slow events, lined up with late frames, showed the High workers paused
together: jobs took 8 to 13 ms but used 0.1 to 0.6 ms of CPU, and a worker took
12.5 ms to wake, while Main waited 8.4 ms. macOS runs threads this low in priority as
background work and can keep them off the cores.

The prototype can now raise the High workers to normal priority for 100 ms when Main
or GameThread has waited too long for them. High workers steered only, one launch:

| Raise after | CPU power | Raised |
| --- | --- | --- |
| 1 or 2 ms (8 s each) | 11.6, 11.2 W | 168, 230 times |
| 4 ms (three samples of 44 s) | 8.4 to 8.5 W | 4 to 6 times each |
| Never (two samples of 44 s) | 8.6, 8.6 W | |
| Not steered (44 s) | 12.0 W | |

At 4 ms the saving stays about 30%. **Whether it removes the hitches is not proven:**
it had one late frame (16.7 ms) in three samples, but the samples without it in the
same launch had none.

Power Mode ships without raising. A review found that it could also fire while
GameThread was only waiting for its next frame, and could miss real waits. Without
it, Low Power fell to about 80 fps with 12 busy background threads, where the
prototype with raising held about 118.

### Which jobs cost the most, and which hold up the frame

Prototype jobs in the Lower City at 120 fps, 15 s, normal placement. All jobs
together used 1.97 cores, or 2.96 with the High workers on the lower tier:

| Job | Share of job CPU | Per frame |
| --- | --- | --- |
| Animation blueprints (`AnimationBlueprintSystem::UpdateJob`) | 24% | 4.0 ms |
| Shadow culling (`ShadowCullStage`) | 12% | 2.0 ms |
| Shadow draw recording (`ShadowStageJob`) | 10% | 1.7 ms |
| Script garbage collection (`KhonsuGarbageCollectionJob`) | 8% | 1.3 ms |
| Cloth (`PhysXSceneClothSolverUpdateSystem`) | 6% | 1.0 ms |
| Camera culling, texture culling, interface recording | 3% each | 0.5 ms each |

Times are summed over threads, which run at once. The most expensive jobs are not
the ones the frame waits for:

- **Main is the busiest link.** In a 5 s `sample`, about 76% of its samples were in
  submitting draws to Metal, 32% of them for shadows, and about 20% waiting for or
  helping jobs. `sample` slows the game, so use these for proportions only.
- **Main waits for vertex processing jobs** (`VertexProcessingStage`, in
  `FxRenderPrepareStage::FinishRecording`): 0.5 ms a frame of 0.6 ms in all. With the
  High workers on the lower tier this grows to 1.3 ms of 1.9 ms. G-buffer recording
  is next, 0.1 ms and 0.3 ms.
- **GameThread is not the limit here.** It waits 3.2 ms a frame for its next frame,
  and about 0.2 ms in all for jobs.
- VSync held every run at 120 fps, so what limits an uncapped frame is not measured.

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

- The other test scenes: a 60 fps cap, Low uncapped, and a quiet area. They need
  changes to the owner's video settings or another save.
- 1% low frame rate and frame interval percentiles in the Lower City runs, and
  the stock frame rate in the background.
- The time from each door opening to its waiter running, and how long door D
  holds back the next simulation frame.
- The graphics settings and frame cap in use for the main menu and background
  runs above; they were not read. Compare those numbers with each other only.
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

The remaining stages would be a new feature, off by default, that patches the
running process like the others. The installed game is not modified.

| Seam | Replacement |
| --- | --- |
| `RenderThread::Update`, called from `BaseApp::OnIdle` | Our frame driver |
| `GameThread::DoWork`, `ServerWorker::DoWork` | Our loops, calling BG3's `Update` functions |
| `WorkerThreadScheduler` and `WorkerThreadBatch` functions | Our job system, keeping BG3's object layout |
| `GameClock::CapFrame` | The frame clock |
| `MetalRenderer::BeginFrame` and the present path | Our frames in flight, through metal-hooks |

| Existing feature | With the new loop |
| --- | --- |
| `thread-idling` | Replaced by `power-mode` |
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
- Two features used `mach_wait_until` then. Frame Generation waits with it to
  space its two images, which could make them uneven. `thread-idling` used it for
  waits of about 1 ms or less. Power Mode uses `NOTE_CRITICAL`.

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

1. Time the four doors with a temporary probe under `build/`.
2. Record the remaining scenes with stock BG3 and with current BG3MFX.
3. Power Mode: run the one-hour session and the other scenes in each mode, with
   dialogue, combat and the server's tick rate. Test Macs with few efficiency cores.

## Evidence

- New traces, samples and scripts: `build/evidence/2026-12-25-main-loop/`
  (local, not committed).
- Lower City runs, with their launch and measuring scripts: `live/` in that folder.
- Job system prototype and its stress tests: `prototype/` in that folder.
- Stage 1 benchmark, timer tests and their results: `bench/` in that folder.
- Retained baseline: `build/analysis/baseline/`.
- Background: [app lifecycle](static-analysis/app-lifecycle.md),
  [Metal renderer](static-analysis/metal.md), [architecture](architecture.md).
- From static disassembly only: the frame order, the door offsets, and the
  behavior inside each wait function. The live traces confirm which loops spin.
- Unresolved: how BG3 chooses the worker count, and several virtual calls in
  `RenderThread::Update`.

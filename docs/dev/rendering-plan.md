# Rendering rearchitecture plan

A plan to understand BG3's renderer completely, then replace its Metal backend
with one built for Metal 4 and Apple silicon. Priorities, in order: performance,
efficiency, low power, with no loss of image quality.

**Status, 2026-12-30:** built, as the
[`metal4-renderer`](../../src/features/metal4-renderer/README.md) feature. The results
below were measured with earlier test builds; the version in `src/` has not run in the
game yet. The plan stays as the record of how it was decided.

Findings are for BG3 4.1.1.7854485 (arm64), and addresses are unslid.

## Summary

BG3 records each frame on worker threads as a list of about 64 kinds of command,
then replays the lists through Metal 3 on the main thread. The replay is 82% of
the main thread's CPU time: about 4.0 ms a frame in Lower City.

**Recommendation: a clean slate below the command lists, not above them.**

- **Replace:** everything that turns commands into GPU work. That is the replay,
  the binding state, uniform memory, synchronization, pass setup, submission and
  presentation.
- **Keep:** BG3's culling, recording, render stages, materials and shaders. The
  shader libraries hold 31,205 functions, so a renderer that replaced them could
  not match the game's image.
- **Later, only if measurements justify it:** take over recording for the few
  geometry passes that hold most of the draws.

Three findings shape the plan:

1. **There is one way in.** All draws and dispatches found go through
   `rf::RendererCommandBuffer::Submit`. The lists can be read without changing
   them, so any frame we can't handle can go to BG3's own path.
2. **Metal 4 is not faster by itself.** In a synthetic test, encoding on one
   thread took 0.96 ms on Metal 4 and 0.87 ms on Metal 3. The gain has to come
   from encoding in parallel, using fewer passes and doing less work.
3. **Metal 3 can encode in parallel too.** Metal 4 therefore has to earn its
   place on the GPU side and in simplicity. Phase 3 tests both on the same pass.

**The payoff was measured on 2026-12-26, and it is real but small.** With the frame
rate uncapped, the replay is about 60% of the frame. Removing it would raise the
frame rate by 12 to 16% at most, because the GPU is the next limit. At native and half native
without upscaling the GPU is the limit already, and there the test renderer is no faster than
stock BG3 [with its shadow bug fixed](#stock-bg3-with-its-shadow-bug-fixed-measured-live). In normal play,
capped at 120 fps with Frame Generation, it adds no frames. Joining passes saves
almost nothing. The GPU's time goes into triangles. See
[Payoff](#payoff-measured) and [Next steps](#next-steps).

## The renderer today

### One frame

1. **Cull and record, on workers.** Each stage's `ExecuteWTKernel` writes
   commands into a `rf::RendererCommandBuffer`. This is about 4.8 ms of CPU a
   frame, spread over the workers. Shadow recording and culling are most of it.
2. **Replay, on the main thread.** `RenderFrame::FinishRecording` waits for each
   group of stages, then calls `Submit` (`0x106429f40`), which decodes the
   commands and calls Metal.
3. **Commit.** One Metal 3 command buffer holds nearly the whole frame. The
   drawable is fetched late and presented from that buffer.

### Commands

`Submit` dispatches through a 64-entry table at `0x10787ab20`. A command's first
byte is its number, and the table index is that number minus 3.

| Commands | Work |
| --- | --- |
| 7, 8, 9 | Constants |
| 16 to 20 | Start and end render, compute and copy passes |
| 26 to 29 | Vertex and index buffers |
| 31, 34, 38 | Textures, buffers, samplers |
| 40 to 42 | Viewport and scissor |
| 43 | Pipeline and fixed state for the next draw |
| 46 to 50 | Draws and dispatches, direct and indirect |
| 14, 51, 53 to 58, 65 | Fills and copies. Some use a command buffer of their own |
| 60 | Does nothing on Metal. It carries a resource and looks like an unordered-access barrier |
| 12, 37, 45, 61 to 64, 66 | Indirect calls: recorded functions and callbacks |

The program has 1,557 places that add a command. The number was identified at
1,439 of them; the other 118 are not decoded yet.

Stage code also contains direct Metal draw calls, but they appear to be unused.
A flag at `RendererCommandBuffer+0x82` selects them, and only code that clears it
was found. In 6,129 samples of stages recording on workers, none was in a Metal
draw or bind call.

### Dependencies

`rf::SceneGraph` stores, for each stage, every render target and buffer it
declares, with a "before" and "after" barrier value. The entries are 32 bytes:
target, a null field, before, after and a flag. There are 311 such declarations in
the code. Metal 3 tracks dependencies itself, but Metal 4 does not, so this is the
natural source for its barriers. Not confirmed yet: what the bits mean, and
whether the declarations are complete.

### Passes

From the stock captures at 3456×2160, with each pass timed alone:

| | Scene 1 | Scene 2 |
| --- | --- | --- |
| Encoders (render, compute, copy) | 94 (68, 12, 14) | 81 (63, 11, 7) |
| Draws, dispatches | 5,676, 212 | 5,654, 71 |
| Encoders after joining compatible neighbours, without reordering | 67 | 62 |
| Largest costs | Shadows 19%, depth prepass 14%, G-buffer 13%, clustered lighting 9% | Shadows 35%, clustered lighting 12%, postprocessing 9% |

These are upper bounds for today's BG3MFX: `improved-shadows` already removes the
second copy of the shadow passes, and upscaling lowers the resolution.

## Measurements

### Main thread, Lower City

Time Profiler, 120 fps with VSync, with the early Power Mode prototype. CPU time
per 1/120 s:

| Part | Time |
| --- | --- |
| Main thread, total | 4.92 ms |
| Not in the replay | 0.90 ms |
| Draw calls | 1.40 ms |
| Starting and ending passes | 0.71 ms |
| Textures and samplers | 0.33 ms |
| Pipeline and state before draws | 0.31 ms |
| Getting the current pass | 0.28 ms |
| Buffers and constants | 0.35 ms |
| Decoding commands | 0.21 ms |
| Dispatches and the rest | 0.43 ms |

By stage group, the main view took 1.75 ms, shadows 1.59 ms, the depth prepass and
G-buffer 0.46 ms, and postprocessing 0.20 ms. About 2.6 ms of the replay was inside
the Metal driver. A second trace gave 4.4 ms of replay in a 6.0 ms total.

### Payoff, measured

Live, on 2026-12-26: Lower City save, M5 Pro, 1728×1080 output, Ultra preset,
MetalFX Temporal, all BG3MFX features and the Metal HUD on. One recording each. The
Low preset was not used, because the game's settings file could not be backed up.

| | Normal play | Uncapped | Uncapped, Ultra Performance |
| --- | --- | --- | --- |
| Frame rate | 120 shown, 59 rendered | 127 | 131 |
| Main thread running, per frame | 5.73 of 16.67 ms | 5.51 of 7.87 ms | 5.41 of 7.63 ms |
| Replay, per frame | 4.55 ms | 4.67 ms | 4.63 ms |
| **Replay, share of the frame** | 27% | **59%** | **61%** |
| GPU busy, all work | 84% | 89%, about 7.0 ms | 86%, about 6.6 ms |
| GPU idle inside BG3's frame | 0.96 ms | 0.67 ms | 0.74 ms |

- **Frame rate limit.** At 7.0 ms of GPU work the ceiling is about 142 fps, or about
  152 fps with Ultra Performance: 12 to 16% above today, however fast the replay
  gets.
- **Resolution matters little.** Rendering fewer than half the pixels gained 4 fps.

A GPU capture of the same scene, with MetalFX and Frame Generation off and BG3's own
upscaling from 864×540, replayed at 6.4 ms a frame:

| Passes | Draws | Triangles | GPU time | Share |
| --- | --- | --- | --- | --- |
| Shadow cascades, 5 | 3,549 | 7.7 million | 2.78 ms | 43% |
| G-buffer | 572 | 1.6 million | 0.81 ms | 13% |
| Depth prepass | 569 | 1.6 million | 0.62 ms | 10% |
| Motion vectors | 339 | 1.1 million | 0.47 ms | 7% |
| Everything else, 67 | about 320 | few | 1.73 ms | 27% |

Triangles are as listed for the draws, not counted by the GPU.

- **Geometry is 73% of the GPU frame.** The prepass and G-buffer send 3.2 million
  triangles to 467,000 pixels. In seven of these eight passes the largest limits after
  shader occupancy are the unit that culls triangles and the reading of shaded
  vertices.
- **Joining passes is worth about 0.05 ms**, under 1%. That is the whole cost of the
  cloud, emissive and water passes that share attachments. Joining the prepass with
  the G-buffer is not included.
- **Barriers are unproven.** The replayed frame was idle for only 0.03 ms, so the
  live gaps probably come from submission and from switching queues for MetalFX, not
  from dependencies between passes. One shared queue could recover some of the 0.67
  to 0.96 ms.

### Encoding cost, synthetic

An offscreen test shaped like a BG3 frame: 59 passes and 5,283 draws, on an M5 Pro.
It shows how the APIs scale, not what BG3 would gain: BG3's replay costs more per
draw.

| | Wall time | Total CPU |
| --- | --- | --- |
| Metal 3, 1 thread | 0.87 ms | 0.87 ms |
| Metal 4, 1 thread | 0.96 ms | 0.96 ms |
| Metal 3, 4 threads | 0.34 ms | 1.10 ms |
| Metal 4, 4 threads | 0.38 ms | 1.28 ms |
| Metal 4, 6 threads | 0.33 ms | 1.49 ms |
| Metal 4, 4 threads, every texture bind issued | 0.93 ms | 3.44 ms |

Two rules follow:

- **Bind textures through prebuilt tables, one per material.** `-[MTL4ArgumentTable
  setTexture:atIndex:]` takes a lock shared by all threads, so parallel encoding
  gains nothing if every bind is issued. Skipping repeats is not enough: about 92%
  of BG3's fragment texture binds are redundant, but the other 2,400 or so a frame
  still cost too much. On four threads, with a texture change every two or three
  draws, skipping repeats took 0.55 to 0.66 ms and prebuilt tables 0.37 ms. Metal 3
  took 0.33 ms. A texture view pool does not help.
- **More threads cost more energy.** Four threads used 33% more CPU than one.
  The backend must save that elsewhere, and should use fewer threads in Low Power
  and Eco.

### What Metal 4 allows

From the macOS 27.3 SDK headers:

| Need | Metal 4 |
| --- | --- |
| Split one pass between threads | Suspend and resume. All parts go in one commit, in order, with no other work between them |
| Bindings | Argument tables with up to 31 buffers, 128 textures and 16 samplers. BG3's slots fit |
| Keep resources available | Residency sets, up to 32 per queue |
| Dependencies | Barriers and fences, written by us |
| Copies | On the compute encoder, so copies and dispatches can share one |
| Join passes with different targets | Color attachment mapping |
| Pipelines | Background compilation and archives |
| Presentation | `waitForDrawable` and `signalDrawable` on the queue |
| GPU-driven drawing | Indirect commands can't set textures |

The last row rules out GPU-driven drawing with the game's shaders. In two captures
only 9% and 15% of prepass draws used no fragment shader.

### Not measured

- GPU gain from explicit barriers instead of automatic tracking, and from joining
  the depth prepass with the G-buffer.
- How many of the listed triangles are hidden, off screen or facing away.
- Cost of a suspended and resumed pass on the GPU.
- BG3's own shaders and pipelines on a Metal 4 encoder.
- A scene with combat, and the Low preset.

## How much to replace

| Option | For | Against | Decision |
| --- | --- | --- | --- |
| 1. Wrap the Metal API with our own objects | No game addresses | Calls still arrive one at a time on the main thread, without dependency information | No |
| 2. Parallel replay on Metal 3 | Smallest change; scales in the test | Keeps automatic tracking, the pass count, the selector hooks and the separate MetalFX queue | Control in phase 3 |
| **3. New Metal 4 backend under BG3's command lists** | One way in, every stage covered, fallback per frame, parallel | Must reproduce every command and resource path | **Yes** |
| 4. Our own recording for the large geometry passes | Removes the record and replay steps; allows better sorting and instancing | Depends on scene structures and material setup | Later, if phase 5 shows recording matters |
| 5. A complete new renderer | Full freedom | 31,205 shader functions and every visual effect to match | No |

Option 3 is a clean slate where the Windows-style design costs the most. It is
also the step that option 4 needs first.

## Target design

### 1. Entry

Our `Submit` replaces BG3's for a frame when the backend is on. It reads the
command lists without changing them and keeps them until commit. Each list is
checked before anything with side effects runs, such as a recorded function. If a
list holds something unknown, our work is discarded and the whole frame goes
through BG3's `Submit`. Both paths write the same textures, so frames can switch
between them, with a GPU wait at each switch.

### 2. Parallel encoding

- A stage's commands are encoded on a worker as soon as its recording ends. The
  main thread only fixes the order and commits once.
- Each worker has its own encoder state, argument tables, allocator and uniform
  slice. Nothing uses BG3's shared `MetalRenderer` state.
- Large passes are split with suspend and resume. The test used 200 draws a part;
  phase 1 finds the right size.
- Recorded functions run on the main thread, in order, until each is shown to be
  safe elsewhere.
- Workers come from [Power Mode](../../src/features/power-mode/README.md)'s job
  system: up to four in Improved, fewer in Low Power and Eco.

### 3. Binding and uniforms

- Textures and samplers come from argument tables built ahead of time, one per
  material, and attached to the encoder when the material changes. A table is filled
  once and reused over draws, passes and frames, by any thread.
- Buffers and constants that change with each draw use a table per thread. Values
  already set are skipped. A stage has one table at a time, so phase 2 must find how
  to combine the two: a copy per thread, or constants at a fixed place.
- Tables hold addresses and IDs only. They don't keep a resource alive or available,
  so a table is rebuilt when streaming replaces one of its textures.
- Uniforms come from a slice per thread and frame, and are bound by GPU address.
  This also removes the shared allocator lock.

### 4. Residency

One long-lived set holds the game's resources and changes only when they are
created or destroyed. Render targets and the layer's drawables have their own
sets. Destruction waits until the GPU has finished the frame.

### 5. Synchronization

Barriers come from the scene graph's declarations, checked against what the
commands really bind. Start with a full barrier between all passes, which is slow
but safe, then narrow it pair by pair.

### 6. Pass plan

Built once per stage configuration, not per frame:

- Join copies and dispatches that sit next to each other.
- Join passes with the same attachments, such as sky and emissive.
- Join the depth prepass with the G-buffer, so depth stays in tile memory. The
  prepass pipelines must be created again with the G-buffer's formats.
- Drop loads and stores that nothing reads.

### 7. Pipelines

Start with BG3's Metal 3 pipelines, which Metal 4 encoders accept. Then create them
with `MTL4Compiler` in the background, with an archive on disk. BG3 compiles on
whichever thread asks, so this may also remove hitches.

### 8. One queue

BG3's work, MetalFX, Frame Generation and presentation share one Metal 4 queue.
The bridge between queues goes away, and with it the case where a stuck Metal 3
buffer blocks the Metal 4 queue for four seconds.

## How it fits into BG3MFX

The current proposal is [Making it a feature](#making-it-a-feature). This is the first idea, kept
for reference.

A new feature, `src/features/metal4-renderer/`, off by default until phase 5
passes. Failures go through `BG3MFXFail` and return to BG3's path.

| Feature | On the new path |
| --- | --- |
| `metal-hooks`, `render-thread-optimizations`, `reduce-locking` | Not used. The backend sees commands directly. The hooks were last measured at 16 to 17% of the render thread |
| `metalfx` | Finds its inputs from commands and pipelines, and runs on the same queue |
| `improved-shadows`, `custom-pipeline-bundles` | Pipelines are replaced at command 43. Pipeline bundles act on BG3's own records and should not change |
| `custom-render-stages` | Unchanged. The pass plan must include added stages |
| `new-character-crash-fix` | The stand-in buffer moves to our buffer binding |
| `improved-display`, `max-frame-rate` | Move to the new presentation path |
| `custom-menu` | Its Metal use must be checked |

The Metal 3 path stays for fallback until the new one has shipped and settled.

## Phases

Each phase has a gate. If a gate fails, the project stops or returns to the
previous phase.

| Phase | Work | Continue if |
| --- | --- | --- |
| 1. Understand | Answer the questions below | The gate below passes |
| 2. Offline backend | Encode saved command lists offscreen, on Metal 3 and Metal 4 | Every saved frame matches, with Metal validation clean |
| 3. Shadows, live | Encode the dynamic shadow cascades on Metal 4 through the existing bridge. Test Metal 3 in parallel as the control | Depth is identical, and the main thread's shadow time is down at least 60%. Metal 4 is no slower than the control on CPU or GPU |
| 4. Whole frame, one thread | All commands, UI, MetalFX and presentation on one Metal 4 queue, with full barriers | Every test scene matches, all features work, and no failure in an hour of play |
| 5. Parallel and joined | Encode on workers, narrow the barriers, join passes | Common gates, and at least one of: frame rate up 5% when CPU-bound, or GPU time down 5% |
| 6. Pipelines | Background compilation and an archive | Fewer or shorter hitches on first visits |
| 7. Own geometry recording, optional | Shadows first, then prepass, G-buffer and motion vectors | Worker CPU for that pass down at least 30%, image identical |

Shadows go first because they are 32% of the main thread's time, write only depth,
contain no recorded functions in the passes checked so far. Skinning is the only
input known to be made on the GPU in the same frame.

### Phase 1: understand

| Question | How | Done when |
| --- | --- | --- |
| **Commands.** Size and fields of each | Static analysis, then a temporary read-only decoder in the game | Every command in every test scene decodes, with none unknown |
| **Recorded functions.** Who records them and what they touch | Trace the handlers for commands 12, 37, 45, 61 to 64 and 66 | Each is listed as safe on a worker, main thread only, or replaceable, and as safe to run again or not |
| **Lists.** How stage lists nest and in what order they are submitted | Decoder and stage graph | The order can be predicted for each view |
| **Dependencies.** Barrier bits, and whether declarations are complete | Compare declared use with what the commands bind | Every gap is listed, including buffers |
| **Bindings.** Slots per shader, and any GPU addresses stored in buffers | Shader reflection; find what records the `useResources` command | Every indirectly used resource is known |
| **Resources.** Creation, destruction, streaming, virtual textures, video, UI | Static analysis of `GPUDevice` and the Granite uploader | Every path that must update residency is listed |
| **Work outside the lists.** Frame start and end, clears, uploads, presentation | Follow every function that opens an encoder or command buffer | Each has an owner in the new design |
| **Views and settings.** Main, portrait, character creation, split screen, screenshots, HDR, each anti-aliasing and upscaling mode | Decoder run in each | Pass lists saved for each |
| **CPU payoff** | Time Profiler: crowd, Low, uncapped, and normal play | The replay's share of the critical path is known |
| **GPU payoff** | GPU capture with counters at normal play settings: gaps, overlap, loads and stores | Expected gain from joining and barriers is known |
| **Metal 4 behavior** | Offscreen tests with BG3's shaders: pipelines, split passes, joined passes, barriers | Each design choice above is confirmed or changed |

The results go in `docs/dev/static-analysis/rendering.md`. Saved frames contain
game assets, so they stay under `build/`.

**Gate.** Continue if every command decodes, every dependency has a source, and
the measurements support at least one of these:

- The replay is at least 25% of the critical path in a CPU-bound scene.
- Joined passes and explicit barriers should save at least 5% of GPU time.

If only the first holds, compare option 2 seriously before going further.

**Result so far, 2026-12-26: only the first holds.** The replay is 59 to 61% of the
frame. Joined passes save under 1%, and barriers are unproven. The questions about
commands and dependencies are still open.

### Checking the image

Both backends can encode the same commands in the same frame. A temporary check
runs ours into separate targets, then compares every pixel with BG3's. This needs
no matching save or camera, and names the first pass that differs. Passes whose
output feeds the next frame, such as temporal anti-aliasing, are compared from the
same starting history.

### Common gates

Against current BG3MFX, same scene and settings, three alternating runs each.
These are targets, not predictions.

- Average frame rate and 1% low: no worse than run-to-run variation.
- CPU energy per frame: no higher, in each power mode.
- GPU time per frame: no higher.
- Memory: no more than 100 MB higher.
- Image: identical, or the difference is explained and approved.
- An hour with combat, dialogue, cutscenes, saving, loading, resizing and
  fullscreen changes, without a hang.

### Test scenes

| Scene | Purpose |
| --- | --- |
| Lower City crowd, Low, uncapped | CPU-bound performance |
| Lower City crowd, normal settings, 120 fps | Normal play, and comparison with retained traces |
| Baseline scenes 1 and 2 | Comparison with the stock captures |
| Inside a building | Cutaway and room masks |
| Character creation and inventory portrait | Extra views; the known cluster buffer crash |
| Combat with spell effects | Particles, transparency and first-use pipelines |

## What to expect

Estimates, using the measured frame.

- **Uncapped:** at most 142 to 152 fps, from 127 to 131. If BG3's replay scaled like
  the test, 4.7 ms would become about 1.9 ms on four threads.
- **Normal play:** no frame rate gain. The main thread already sleeps for 11 of
  every 16.7 ms.
- **GPU:** little from joined passes. Perhaps some of the 0.67 to 0.96 ms of idle time
  from a single queue.
- **Power:** worse if only parallel encoding is added. Better only if skipped
  binds, fewer passes and the removed hooks save more than the threads cost.

### If we rewrote the shaders too

A guess, not a measurement: our own shaders for every geometry pass, reading
resources through GPU addresses, with the GPU choosing what to draw.

| GPU change | Today | Likely saving |
| --- | --- | --- |
| Cull triangles in the shadow cascades | 2.78 ms | 0.7 to 1.25 ms |
| Drop the depth prepass, or join it with the G-buffer | 0.62 ms | 0.3 to 0.5 ms |
| Write motion vectors in the G-buffer | 0.47 ms | 0.3 to 0.4 ms |
| Cull triangles in the G-buffer | 0.81 ms | 0.1 to 0.3 ms |
| Work spent culling | none | costs 0.2 to 0.4 ms |
| **Net, of 6.4 ms** | | **1.0 to 2.2 ms, 15 to 35%** |

The table assumed culling removes 25 to 45% of the shadow passes' cost. Offline
tests on 2026-12-27 contradict that and the gain from joining the prepass: see
[tested offline and dropped](#tested-offline-and-dropped).

- **CPU:** the main thread gains nothing beyond this plan, since the replay is
  already gone. Workers record for about 4.8 ms a frame, and perhaps 3 ms of that
  would go.
- **Frame rate, uncapped:** a ceiling of about 165 to 200 fps with this plan
  included. The game thread needs about 5 ms a frame, so it limits near 200.
- **Argument tables alone need no shader changes**, and rewriting shaders for them
  would gain nothing.
- **Cost:** this one scene uses 253 vertex and fragment pairs in the geometry passes,
  and the libraries hold 31,205 functions. Each has to match the original image.

A compute pass can remove hidden triangles without new shaders: it writes shorter
index buffers, and BG3's own pipelines draw them with ordinary indirect draws. Tested
for the shadow passes, that was slower than drawing everything.

## Risks

| Risk | Response |
| --- | --- |
| A missing barrier corrupts the image or hangs the GPU. A hang can need a restart of the Mac | Offscreen first, full barriers first, Metal and shader validation, comparison against declared use |
| Recorded functions change BG3's shared renderer state | List them all in phase 1; keep them on the main thread |
| A resource missing from residency | One set updated at creation; validation in development |
| BG3 keeps cached encoder state that a skipped replay leaves stale | Whole-frame switch; reset the cache when falling back |
| Metal 3 and Metal 4 queues wait on each other in phase 3 | Reuse the bridge's commit order; remove it in phase 4 |
| Driver differences between Apple GPUs | Test on the oldest supported Mac before turning it on by default |
| A game update moves addresses | Few entry points; the same executable validation as other features |
| A large second path to maintain | Stop rules at each phase; remove the old path once the new one settles |

## Considered and left out

- **Early submission of part of the frame.** Tried in October 2026 without a useful
  latency gain, and dropped.
- **Cheaper shadows, foliage or motion vectors.** These lower image quality.
- **Skinning once per frame.** BG3 already does.
- **Fully GPU-driven drawing.** Indirect command buffers can't set the textures that
  BG3's shaders use. Culling triangles before ordinary indirect draws is still
  possible; see [What to expect](#what-to-expect).
- **Smart Shadows.** A separate idea that changes the image.

The October advice against parallel encoding still holds for a change that does
only that, because the frame rate is usually limited by the GPU. This plan differs
by also targeting GPU passes, the hook layer and the separate MetalFX queue.

## Next steps

**Decided on 2026-12-26: shadows are the first part rebuilt on Metal 4.** They are
the largest group of GPU work, 28% of the replay, and write only depth. This brings
phase 3 forward. The rest of the backend waits for its result.

1. **Decode.** A temporary, read-only decoder for the commands the shadow cascades
   use. Continue when every command in a live frame decodes.
2. **Encode offscreen.** Draw the decoded cascades with Metal 4, using prebuilt
   argument tables, and compare the depth with BG3's.
3. **Run live.** Encode on Power Mode's workers and hand the result to the rest of the
   frame, which stays on Metal 3.
4. **Measure.** Keep it if depth is identical, the main thread's shadow time drops by
   at least 60%, the uncapped frame rate rises by at least 5%, and GPU time and CPU
   energy per frame are no higher.
5. **Then cull triangles.** Test removing hidden shadow triangles on the GPU. It is the
   larger possible GPU gain, and our own encoder makes it easier to add.

### Shadows, measured live

2026-12-26, a temporary test build: Lower City save, M5 Pro, 1728×1080 output, MetalFX
and Frame Generation off, uncapped and limited by the GPU. Averages of four
alternating rounds, 1,880 frames each. "Cut off" means that the GPU finishes
everything before the shadows, then the shadows, then the rest.

| | Frame rate | Main thread, shadows | CPU energy per frame |
| --- | --- | --- | --- |
| BG3, Metal 3 | 131.2 | 1.67 ms | 100.8 mJ |
| BG3, Metal 3, cut off | 121.0 | 1.54 ms | 101.5 mJ |
| Metal 4, cut off | 126.1 | 0.06 ms | 97.7 mJ |
| Metal 4, overlap allowed | 126.2 | 0.03 ms | 97.8 mJ |

- **Passed:** identical depth in every compared map, main thread shadow time down 98%,
  CPU energy down 3%.
- **Failed:** the frame rate is 4% lower, not 5% higher, and BG3's own command buffer
  spans about 0.8 ms more on the GPU.
- **Metal 4 is not the cause.** With the same cuts it is 4% faster than Metal 3.
  Cutting the shadows out of BG3's Metal 3 frame costs 8%, because the GPU overlaps
  less work. Signalling earlier and waiting later did not recover it.
- **Not measured:** a scene limited by the CPU, a moving camera, MetalFX or Frame
  Generation on, and build 4.1.1.7631656.

### Everything before lighting, measured live

2026-12-26, the same scene and settings, with a second temporary test build. It encodes
stages 8 to 20 with Metal 4: depth prepass, G-buffer, shadows, decals, sky, clouds,
emissive, velocity, SSAO and shadow mask. SSR is supported but recorded nothing in this
scene. There is one hand-off, just before lighting. "Cut off" is Metal 3 with the same
hand-off. Averages of two runs, 2,860 to 3,300 frames each.

| | Frame rate | Main thread, these stages | of which CPU | CPU energy per frame |
| --- | --- | --- | --- | --- |
| BG3, Metal 3 | 133.3 | 3.19 ms | 3.19 ms | 98.6 mJ |
| BG3, Metal 3, cut off | 127.9 | 3.16 ms | 3.16 ms | 99.6 mJ |
| Metal 4 | 128.0 | 1.08 ms | 0.09 ms | 96.7 mJ |

- **Passed:** main thread time down 66%, CPU energy down 2%, and no frame fell back to
  BG3's own path in the measured runs.
- **Failed:** the frame rate is 4% lower, not 5% higher. That is the cost of the cut;
  Metal 4 neither adds to it nor wins it back.
- **Not passed yet: identical output.** 50 of 3,589 compared images differed, in up to
  137 pixels each, in small clusters and mostly by a few steps. All of them came within
  the first few of the 115 comparisons, right after a test build was loaded: in the two
  builds that logged it, the first comparison, plus one later by a single step. The
  cause is not known.
- **Barriers matter.** A first version made the G-buffer's vertex work wait for all
  earlier pixel work, because its vertex shaders read a small render target that is
  drawn elsewhere. It ran at 111 to 116 fps. Waiting only for targets drawn in these
  stages gave the result above.
- **The main thread still waits** about 1 ms for lists that are encoded late. Encoding
  takes 3.0 ms in total over all threads, and the longest list 0.47 ms.
- **For the real feature:** resources must leave the residency set when BG3 frees them.
  Metal memory grew from 5.4 to 16.9 GB during the test, which also kept copies for the
  comparisons.
- **Not measured:** the same gaps as for the shadows.

### The whole frame, measured live

2026-12-26, the same scene and settings, with a third temporary test build. It encodes
every pass with Metal 4, from skinning to the UI, and presents the image itself. BG3's own
command buffer is empty. The versions took turns within one run, 440 frames each.

Upscaling was on: the scene was drawn at 1016x635 for a 1728x1080 image. The "BG3" rows had
the other bg3mfx features loaded, with MetalFX, Improved Display and Max Frame Rate off.
From here on the baseline is stock BG3 against this renderer, both without upscaling: see
[the next section](#native-resolution-against-stock-bg3-measured-live). None of the earlier
results in this plan should be compared with it.

| | Frame rate | Main thread CPU, view to commit | CPU energy per frame |
| --- | --- | --- | --- |
| BG3, Metal 3 | 138.7 | 4.93 ms | 98.8 mJ |
| Metal 4 up to the shadow mask | 130.0 | 1.52 ms | 96.1 mJ |
| Metal 4 from the G-buffer on | 121.6 | 1.00 ms | 95.3 mJ |
| Metal 4, whole frame | 132.1 | 0.81 ms | 96.2 mJ |

- **Passed:** main thread CPU time down 84%, CPU energy down 3%, and no measured frame
  fell back to BG3's path.
- **Failed:** the frame rate is 5% lower, not 5% higher. This scene is limited by the GPU,
  so the free main thread time does not show.
- **Images nearly match.** 102 of 18,518 compared images and buffers differed in 20
  comparisons. Apart from the first comparison after loading, the images that differ do so
  in about 40 pixels at most, by up to 8 steps of 255. Three light-list buffers also differ
  every time, probably because their order varies from run to run.
- **What made it faster,** from 112 fps: vertex work no longer waits for compute that only
  reads the same constants (125), and only the last pass waits for the drawable (132).
- **Frames were allowed to overlap,** so shadow and G-buffer passes wait for the previous
  frame's readers. The barrier for this cost nothing measurable. Recordings later showed
  that frames did not in fact overlap: see [Overlapping frames](#overlapping-frames-measured-live-and-dropped).
- **Likely next gain:** compute still waits for all earlier pixel work, and later pixel
  work for all compute. BG3's Metal 3 waits per resource.
- **For the real feature:** the test build reached 51 GB of memory. It kept comparison
  copies and never removed freed resources from the residency set, which has
  [since been fixed](#releasing-gpu-memory-and-a-45-minute-run). MetalFX, Frame
  Generation and Improved Display hook Metal 3 encoders in post-processing and the UI, so
  with any of them on Metal 4 has to stop before post-processing.
  MetalFX and Frame Generation have [since been added](#metalfx-in-our-renderer-measured-live).
- **Not measured:** a scene limited by the CPU, a moving camera, local light shadows, those
  three features turned on, and build 4.1.1.7631656.

### Native resolution against stock BG3, measured live

2026-12-26, the same Lower City save, M5 Pro, 3456x2160, Upscaling Off, TAA, Ultra. Stock
BG3 ran with nothing loaded. Our side had only the test renderer, with every other bg3mfx
feature off. Frame rate comes from the Metal HUD, CPU and energy from outside the process,
and frame and GPU times from Instruments.

Stock BG3 has a bug: it draws the sun shadows twice and never reads the first result. The
renderer draws them once, so the comparison is stock as it ships, with two shadow passes,
against the renderer with one. Improved Shadows already fixes the same bug on Metal 3.

| Per frame | Stock BG3, two shadow passes | Ours, one shadow pass |
| --- | --- | --- |
| Frame rate | 41.1-41.5 fps | 44.4-45.1 fps |
| Frame time, median / worst 1% | 24.7 / 27.9 ms | 22.5 / 28.8 ms |
| GPU busy | 24.2 ms | 22.6 ms |
| Main thread CPU, whole frame | 8.0 ms | 4.7 ms |
| CPU, all threads | 100-103 ms | 96 ms |
| CPU energy | 356-374 mJ | 344-354 mJ |

- **The renderer is about 8% faster than stock.** The GPU is busy the whole frame on both
  sides.
- **Most or all of that gain is the shadow bug fix, not Metal 4.** As a diagnostic only, the
  renderer was also run with stock's extra pass put back: 39.4-39.8 fps, below stock. Stock
  with only the bug fixed was not measured at this resolution.
- **Main thread CPU time falls by about 40%,** which can only show where the CPU is the limit.
- **Images match.** In each run, two of the three comparisons with BG3 differed only in the
  light-list buffers. The first one after loading differed in up to 277 pixels of 7.5
  million, some by large steps. The cause is not known.
- **Memory is higher:** the HUD showed 10.1 GB of Metal memory against 6.8 GB. Part of it is
  the test build's comparison copies.
- **The test build is not all Metal 4.** It hands about 6% of frames to BG3, plus 30 frames
  after every fallback, of which there was one in a whole run. The renderer's frame rates
  therefore come from its own counter, which leaves those frames out. The other rows include
  them, and the worst frames may be the switches.
- **Limits:** two runs each. The 5 and 8 second Instruments recordings slow the game a little.

### After the narrower waits, native and half native, measured live

2026-12-26, later the same day: same save, settings and method, no upscaling, at 3456x2160
and 1728x1080. Stock BG3 was measured again, then the game was restarted with the renderer.
Each figure is two runs of 20 to 25 seconds.

What changed: compute used to wait for all earlier drawing, and drawing for all earlier
compute. Now each command list waits only for the lists whose output it uses. The renderer
works those out from what each list binds, waits for everything until it has seen a list for
30 frames, and checks every frame before submitting it. If a wait is missing, BG3 draws
that frame.

| Per frame, native | Stock BG3, two shadow passes | Ours, one shadow pass |
| --- | --- | --- |
| Frame rate | 41.2-41.4 fps | 44.7-44.9 fps |
| GPU busy | 24.3 ms | 22.5 ms |
| Main thread CPU, whole frame | 8.1 ms | 4.6 ms |
| CPU, all threads | 101-102 ms | 96 ms |
| CPU energy | 357-361 mJ | 339 mJ |

| Per frame, half native | Stock BG3, two shadow passes | Ours, one shadow pass |
| --- | --- | --- |
| Frame rate | 79.8-80.6 fps | 95.5-96.6 fps |
| GPU busy | 12.4 ms | 10.6 ms |
| Main thread CPU, whole frame | 8.0-8.2 ms | 4.5-4.6 ms |
| CPU, all threads | 75-76 ms | 67-68 ms |
| CPU energy | 245-247 mJ | 208-214 mJ |

- **The narrower waits gained no frame rate at native.** Compute and drawing now overlap for
  0.81 ms a frame instead of 0.19, but the GPU's busy time only went from 22.6 to 22.5 ms.
  The review had estimated 0.9 ms. Stock overlaps for 3.3 ms, with its extra shadow pass. The
  old waits were not measured at half native.
- **Half native is still limited by the GPU.** It is busy nearly the whole frame there, so
  the main thread savings do not show in the frame rate at either resolution.
- **Against stock, the renderer is 8% faster at native and 20% faster at half native.** That
  includes the shadow bug fix. With stock's extra pass put back as a diagnostic, it ran at
  40.7-40.9 fps at native and 77.5-79.1 at half native, 1 to 3% below stock. Stock with only
  the bug fixed was [measured later](#stock-bg3-with-its-shadow-bug-fixed-measured-live) and is
  slightly faster than ours.
- **The image check caught a missing wait.** The UI writes the texture streaming feedback
  from fragment shaders, and that had been recorded as a read. After the fix, the feedback
  matched in all twelve later comparisons. The light lists still differ in every comparison,
  and the first comparison after each load still differs in a few hundred pixels at most.
- **Fallbacks:** two while learning and none after that.
- **Not equal on both sides:** the renderer's image went straight to the display, while
  stock's was composited by macOS. The effect was not measured. HUD frame rates include the
  frames that BG3 draws.

### GPU time pass by pass, against stock

2026-12-26, from the four recordings behind the tables above. Both sides run the same passes
in the same order, so frames were matched by pass order: 327 stock and 334 of ours at
native, 495 and 560 at half native. Three independent checks then went over the numbers, the
causes and the likely savings.

**Drawing a pass costs the same on both sides.** These ran alone, so their times compare
directly:

| Native, per frame | Stock BG3 | Ours |
| --- | --- | --- |
| Shadow mask | 1.07 ms | 1.07 ms |
| Temporal anti-aliasing | 0.75 ms | 0.76 ms |
| Fog | 0.60 ms | 0.60 ms |

Passes that overlap others slow each other down, so their raw times do not compare. The
differences found are in how the work is ordered:

- **Skinning takes about twice as long.** With the light clusters it takes 0.49 ms at half
  native against 0.20 in stock. Our time is nearly the same at native. BG3 records skinning
  as steps that may run together, but the renderer puts a barrier before every one. In a
  captured frame, the 235 steps write separate ranges and do not depend on each other. A
  synthetic test with 249 similar steps took 0.40 ms with the barriers and 0.15 without.
- **A frame never overlaps the one before it.** The first drawing starts 1.19 ms after the
  previous frame ends at native and 1.09 at half native, against 0.98 and 0.75 in stock. That
  gap includes the skinning time. What holds the next frame back is the renderer's own waits:
  in skinning, in the final UI pass and in late compute work. BG3's queue is not in the way.
  Removing them was [tried and dropped](#overlapping-frames-measured-live-and-dropped).
- **Surface mesh generation runs alone,** for 1.05 ms at native and 0.28 at half native. In
  stock the unused shadow pass runs beside it. Stock without the bug would have the same gap,
  so this is a chance to gain, not a loss against stock.

Estimated savings, from a model of the three GPU queues that reproduces the measured frame
times to within 3%. The first two have since been [built and measured](#skinning-steps-together-and-shadows-earlier-measured-live).
The third was built too and [gained nothing](#overlapping-frames-measured-live-and-dropped):

| Change | Native | Half native |
| --- | --- | --- |
| Let skinning steps run together | 0.15-0.28 ms | 0.15-0.28 ms |
| Draw the shadows before surface mesh generation | 0-0.8 ms | 0.2-0.6 ms |
| Both | 0.15-1.1 ms, about 2.5% | 0.35-0.85 ms, about 6.5% |
| Also let frames overlap | 0.35-1.6 ms, about 4% | 0.5-1.5 ms, about 9% |

The savings do not simply add up: overlapping frames would hide most of the skinning time.
Overlapping passes also slow each other, so filling a gap wins back only part of it. The
narrower waits already showed that.

- **Stock with only the shadow bug fixed would probably be slightly faster than ours.** The
  extra pass costs our renderer 2.2 to 2.5 ms. Taking that off stock puts it 0.2 to 0.8 ms
  ahead at native and 0.3 to 0.6 at half native. That was an estimate;
  [measured](#stock-bg3-with-its-shadow-bug-fixed-measured-live), after two more improvements to
  ours, it is 0.18 and 0.11 ms ahead.
- **Stock's native figure is a little pessimistic.** macOS composited its image. The few
  frames that BG3 drew uncomposited in our recordings took 24.0 ms against 24.6 at native,
  and 12.2 against 12.4 at half native.
- **Limits:** one scene with a still camera. The recordings hold no GPU clock data, but the
  equal times above make a clock difference unlikely.

### Skinning steps together and shadows earlier, measured live

2026-12-26, the first two changes from the table above. In one session BG3 and three versions
of our renderer took turns, 220 measured frames at a time, seven turns each at native and
nine at half native. All of ours draw one shadow pass, BG3 its two. Lower City, still camera,
no upscaling, M5 Pro.

| Native, 3456x2160 | Frame rate | Frame time | Against ours before | CPU and GPU energy a frame |
| --- | --- | --- | --- | --- |
| BG3 | 42.5 fps | 23.54 ms | +1.24 ms | 358 mJ |
| Ours, before | 44.9 fps | 22.29 ms | | 337 mJ |
| Ours, skinning steps together | 45.3 fps | 22.06 ms | -0.23 ± 0.06 ms | 334 mJ |
| Ours, shadows earlier too | 46.3 fps | 21.59 ms | -0.70 ± 0.03 ms | 328 mJ |

| Half native, 1728x1080 | Frame rate | Frame time | Against ours before | CPU and GPU energy a frame |
| --- | --- | --- | --- | --- |
| BG3 | 81.1 fps | 12.32 ms | +1.88 ms | 242 mJ |
| Ours, before | 95.8 fps | 10.44 ms | | 210 mJ |
| Ours, skinning steps together | 98.0 fps | 10.20 ms | -0.24 ± 0.01 ms | 208 mJ |
| Ours, shadows earlier too | 101.4 fps | 9.87 ms | -0.57 ± 0.01 ms | 205 mJ |

The ± is the standard error over the turns. BG3 here ran with our runtime loaded and its
features off, so it is a little different from the stock runs above (41.3 and 80.2 fps).

- **Skinning:** the barrier between steps is left out only where BG3 records them as
  concurrent, in the skinning list. The skinned vertices were the same as BG3's in every check.
- **Shadows:** the main view's shadow lists are handed to the GPU right after the G-buffer.
  They are still encoded and checked in BG3's order. They stay in place if they share anything
  written with a list they pass, or if either side copies. In the measured frames they moved
  every time.
- **Images:** all 14 checks after the first were identical to BG3's, 6 of them with both
  changes, at both resolutions. The first check after a load differed in up to 138 of 7.5
  million pixels, as it did before these changes. The three light list buffers differed in
  every check, also in the version without today's changes.
- **Memory:** this version never released a resource that BG3 had freed. The next section
  fixes that. An earlier run that also compared images every 300 frames reached 56 GB, just past
  what this GPU can keep resident (55.7 GB), and then had a GPU page fault. The faulting
  address was in no buffer the renderer knew. With 14 checks instead of 52, memory stayed at 25 GB or
  less and no fault came back. That points to memory as the cause but does not prove it.
- **Limits:** one scene with a still camera. The later checks need a moving camera and scenes
  with local light shadows.

### Releasing GPU memory, and a 45 minute run

2026-12-26. The renderer now lets go of any resource that no frame of ours has used for 600
frames, once the GPU has finished with it, and takes it back if it is used again. Lower City,
native, still camera.

- **45 minutes without an error.** GPU memory stayed at 6.79 to 6.81 GB, with 5.25 GB of it
  held by the renderer in about 7,150 resources. The process footprint was 12 to 13 GB.
- **77 image checks,** one a minute and a few more at the start. Only the first after loading
  differed, as in earlier runs. The longest frame in the lines read was 35.7 ms, and no frame
  fell back to BG3.
- **A harder run,** with 62 checks in a row, stayed at 12 to 15 GB of footprint and had no
  fault. The run that ended in a GPU page fault had reached 56 GB after 52 checks. Memory is
  therefore very likely the cause of that fault, but this does not prove it.
- **Speed:** releasing cost nothing measurable.

### Overlapping frames, measured live and dropped

2026-12-26. Skinning moved to a second Metal 4 queue and started as soon as the frame before
was past its velocity pass, the last to read the older skinned vertices. The final UI pass
held back only its pixel work. Versions took turns, 220 measured frames at a time, 16 turns
at native and 10 at half native. "Without overlap" is the fastest version above.

| | Native | Against no overlap | Half native | Against no overlap |
| --- | --- | --- | --- | --- |
| BG3 | 42.0 fps, 23.81 ms | +1.99 ms | 80.4 fps, 12.43 ms | +2.56 ms |
| Ours, without overlap | 45.8 fps, 21.82 ms | | 101.2 fps, 9.88 ms | |
| Ours, second queue only | 44.9 fps, 22.28 ms | +0.47 ± 0.02 ms | 99.3 fps, 10.07 ms | +0.19 ± 0.01 ms |
| Ours, frames overlap | 45.2 fps, 22.13 ms | +0.32 ± 0.03 ms | 100.5 fps, 9.95 ms | +0.07 ± 0.01 ms |

- **Dropped: it is slower at both resolutions.** Overlapping wins back 0.12 to 0.15 ms, less
  than the second queue costs. The estimate was a gain of 0.4 to 0.9 ms. Why the second queue
  costs so much was not found out. Extra waits between the queues, or skinning competing with
  other GPU work, are guesses.
- **It did overlap.** 273 to 281 of every 300 frames started early. Most others waited because
  BG3 was uploading data.
- **The images were right where tested.** Overwriting the older vertices right after the
  velocity pass changed no image in 10 checks. Doing it too early changed 13 or more images in
  both control checks. The checks never compared a frame drawn while the one before was still
  finishing.

### Stock BG3 with its shadow bug fixed, measured live

2026-12-26. All comparisons above use stock as it ships, which draws the sun shadows twice.
Here BG3 also ran on its own Metal 3 path with the unused first shadow pass left out: the same
fix as in Improved Shadows, made just before BG3 hands the pass over. Versions took turns, 6
at native and 7 at half native.

| Native | Frame rate | Frame time | Main thread CPU, view to commit | Energy a frame |
| --- | --- | --- | --- | --- |
| BG3 as it ships | 41.8 fps | 23.91 ms | 7.96 ms | 360 mJ |
| BG3, shadow bug fixed | 46.3 fps | 21.61 ms | 6.63 ms | 332 mJ |
| Ours | 45.9 fps | 21.79 ms | 4.32 ms | 329-331 mJ |

| Half native | Frame rate | Frame time | Main thread CPU, view to commit | Energy a frame |
| --- | --- | --- | --- | --- |
| BG3 as it ships | 81.0 fps | 12.35 ms | 8.17 ms | 242 mJ |
| BG3, shadow bug fixed | 102.5 fps | 9.75 ms | 6.73 ms | 210 mJ |
| Ours | 101.4 fps | 9.87 ms | 4.10 ms | 204 mJ |

- **The shadow fix accounts for all of our frame rate gain.** With it, BG3 on Metal 3 is
  0.18 ± 0.05 ms faster than ours at native and 0.11 ± 0.03 ms at half native, about 1%. Our
  renderer ran twice in each turn, and the two agreed to within 0.01 ms.
- **What Metal 4 gives today is CPU time.** The main thread does 35 to 39% less work than in
  fixed BG3. Energy is about 3% lower at half native and the same at native. That can raise the
  frame rate only where the CPU is the limit, which was not measured.
- **Images:** all four checks of the fixed version were identical to ours. It left out 9 lists
  a frame. BG3 still recorded them, so its CPU time and energy are slightly overstated.
- **Limits:** one scene with a still camera, limited by the GPU.

### With Power Mode, measured live

2026-12-26. The same runs with the `power-mode` and `custom-menu` features on, every other
bg3mfx feature off, and Power Mode switched in the running game. Each mode has 3 to 7 turns of
all versions. Every version has Power Mode on, including BG3's. Turns with a pause from
switching the mode are left out.

| Native | BG3 as it ships | BG3, shadow bug fixed | Ours | Ours, energy a frame |
| --- | --- | --- | --- | --- |
| Without Power Mode (earlier run) | 41.8 fps | 46.3 fps | 45.9 fps | 330 mJ |
| Improved | 42.2 fps | 46.7 fps | 45.9 fps | 153 mJ |
| Low Power | 42.0 fps | 46.9 fps | 45.8 fps | 101 mJ |
| Eco | 36.9 fps | 44.4 fps | 46.1 fps | 38 mJ |

| Half native | BG3 as it ships | BG3, shadow bug fixed | Ours | Ours, energy a frame |
| --- | --- | --- | --- | --- |
| Without Power Mode (earlier run) | 81.0 fps | 102.5 fps | 101.4 fps | 204 mJ |
| Improved | 80.2 fps | 100.7 fps | 101.2 fps | 139 mJ |
| Low Power | 80.9 fps | 97.6 fps | 91.1 fps | 89 mJ |
| Eco | 36.4 fps | 44.1 fps | 52.2 fps | 32 mJ |

- **They work together.** 17 image checks across the modes, 11 at native and 6 in Eco at half
  native, matched BG3. There were no Metal 4 errors.
- **Eco shows the CPU saving.** The main thread runs at low priority there and limits the frame
  rate. At half native ours is 3.5 ± 0.5 ms a frame faster than fixed BG3. The two copies of
  ours differed by 1.2 ms in Eco, so the size of the gain is rough.
- **Low Power costs us more than BG3 at half native.** Ours lost 10% against Improved, fixed BG3
  3%, which leaves ours 0.73 ± 0.04 ms slower. Shadow lists are encoded in BG3's own High
  workers, which that mode slows. That is the likely cause, not a proven one.
- **Limits:** one scene, still camera, CPU energy of the game only. The runs without Power Mode
  are from an earlier launch.

### MetalFX in our renderer, measured live

2026-12-26. The test renderer now does the `metalfx` feature's GPU work itself, on its own
Metal 4 queue: Temporal, Spatial, the larger hair mask for CAS, and Frame Generation. The
feature's menu, jitter, Ultra Performance and presenter are used as they are. When a frame does
not fit what MetalFX needs, BG3 draws it and the feature does its usual work.

Same Lower City save, M5 Pro, 1728x1080 to 3456x2160 (Performance), still camera, all other
bg3mfx features except `custom-menu` and `metal-hooks` off. Both BG3 columns use the current
feature. Rates are rendered frames, over 4 to 5 turns of all versions.

| | BG3 as it ships | BG3, shadow bug fixed | Ours | Ours against fixed BG3 |
| --- | --- | --- | --- | --- |
| Temporal | 67.3 fps | 81.0 fps | 79.0 fps | 0.31 ± 0.05 ms slower |
| Spatial | 72.9 fps | 89.7 fps | 88.0 fps | 0.21 ± 0.02 ms slower |
| Temporal and Frame Generation | 46.7 fps | 52.7 fps | 54.2 fps | 0.53 ± 0.07 ms faster |

- **Same images.** In about 40 comparisons with upscaling on, no image differed from the one BG3
  and the current feature made. Both sides start without history in a comparison, so a long
  history was compared only offline, against a scaler running alone: identical. Generated
  images were looked at, not compared.
- **Generated images are shown.** With Frame Generation the Metal HUD counted 108.2 images a
  second for ours and 105.6 for fixed BG3, twice the rendered rate.
- **Main thread CPU a frame:** 4.65 ms against 7.96 for fixed BG3 with Temporal, 4.8 against 7.9
  with Frame Generation too.
- **A timeout in the current feature.** Its Metal 4 queue timed out once, so it fell back to FSR
  and showed its notice. That happened while the debugger held the game to lift the background
  cap, which is the likely cause. It did not come back in the later run without the debugger.
- **One frame had no drawable** with Frame Generation on. BG3 drew it and ours carried on.
- **Not tested in the game:** a moving camera, CAS and its hair mask, Ultra Performance, split
  screen, local light shadows with Frame Generation, and display sync on, which the test
  turns off.

### Low Power with the render thread lowered too, measured live

2026-12-26. Low Power lowers only the High workers. Our renderer leaves the render thread (Main)
much less to do, so this run lowers Main to priority 4 as well. Same Lower City save, still
camera, no upscaling, `power-mode` and `custom-menu` on, M5 Pro. The four rows took turns in one
launch, 3 or 4 turns each. The "Main low" rows differ from today's Low Power only in Main's priority.

| Low Power | Native | Half native | Half native, 12 busy background threads |
| --- | --- | --- | --- |
| BG3, shadow bug fixed | 46.6 fps, 102 mJ | 96.1 fps, 93 mJ | 73.5 fps, 99 mJ |
| the same, Main low | 46.7 fps, 85 mJ | 74.9 fps, 77 mJ | 45.5 fps, 78 mJ |
| Ours | 46.1 fps, 103 mJ | 89.2 fps, 91 mJ | 70.2 fps, 94 mJ |
| the same, Main low | 46.3 fps, 91 mJ | 88.5 fps, 82 mJ | 64.4 fps, 87 mJ |

Energy is the game's CPU energy per frame.

- **It suits our renderer.** At half native it costs 0.09 ± 0.03 ms a frame, about 1%, and saves
  10% of the CPU energy. At native it saves 12 ± 2% with no measurable cost. The slowest 1% of
  frames did not get slower.
- **It does not suit BG3's own renderer.** That loses 22% of its frame rate at half native. Main
  needs 9.6 ms of CPU a frame when lowered there, against 3.1 ms with ours. So Low Power may lower
  Main only while our renderer draws the frames, and must raise it again when BG3 draws them.
- **Busy Macs pay more.** With 12 busy threads ours lost a further 8% (1.28 ± 0.70 ms), on top of
  the loss Low Power already has there.
- **Images match.** 24 checks compared ours with Main low against BG3, 3 of them after the switch
  to Low Power, at half native. The only differences were in the first check of the launch, on the
  main menu, before Main was lowered. Earlier runs have them too.
- **Not tested:** a moving camera, combat, loading, input delay, MetalFX with it, and Macs with
  few efficiency cores. The shipped `power-mode` feature is unchanged.

## Making it a feature

Proposed on 2026-12-28, and moved into `src/` on 2026-12-30. It replaces the older table
in [How it fits into BG3MFX](#how-it-fits-into-bg3mfx).

**It replaces the Metal 3 path.** The recommendation of 2026-12-28 was to ship it beside
that path first, off by default. It was decided instead that the renderer is the new base
and BG3MFX's Metal 3 code goes, so the launcher turns it on. The [gates](#gates-for-turning-it-on-by-default)
below have not been run and are still worth running before a release.

What it is measured to give is CPU time: 35 to 39% less work on the main thread, and more
frames in Eco. When the GPU is the limit it has been about 1% slower than BG3 with the
shadow fix, which BG3MFX players already have. The renderer has changed since, and that has
not been measured again. It has never been compared with all of BG3MFX turned on.

### What the renderer offers to features

Decided on 2026-12-30: the Metal 4 renderer replaces the Metal 3 drawing code, so features register
with the renderer and none of them needs `metal-hooks`. A feature requires the renderer; the renderer
knows no feature by name. BG3 always gets the pipelines it asks for, unchanged. A feature's own
pipelines are kept beside them and only the renderer uses them:

- **As BG3 makes a pipeline:** a feature returns other versions of it.
- **As the renderer sets a pipeline:** the feature picks a version for that draw, by the format of
  the target. This also covers BG3's own encoders while they run on our queue.
- **At one draw:** in one kind of list, a feature can move the viewport, pick a version and add
  constants, for that draw alone.

BG3's own pipeline objects (`custom-pipeline-bundles`) are a fixed part of the renderer too.

**After any failure, at startup or later, no feature that needs the renderer stays on** (decided on
2026-12-30). BG3 then draws as it does without BG3MFX, until the next launch. Features that do not
need the renderer, such as `script-fixes` and `power-mode`, go on. How each one stops:

| Part | After a failure |
| --- | --- |
| Improved Display | At the start of the next frame, before BG3 takes its drawable, the layer has BG3's format, color space and HDR state again. The tone scale and the Color Mode have no effect. BG3 made its pipelines without us, so it draws with its own |
| Improved Shadows, the mask | Every stage gets BG3's programs back, and no new one gets ours |
| Improved Shadows, one sun pass | Stays: the second stage is missing from BG3's own lists, which does not need Metal 4. The two passes are identical, so the image is BG3's. If the renderer could not start at all, the feature is off and BG3 draws both |
| Improved Shadows, point lights | Done by the renderer at the draw, so it ends with it |
| SSAO blur fix | BG3 records its own command again, so both blur passes are vertical. Only a flag changes: BG3's code stays patched, because changing it while its workers run is not safe |
| MetalFX | Nothing is upscaled or generated. The saved choice stays |
| Snap to Native FPS | No snapping. The saved choice stays |

BG3 gets its Metal 3 queue back only after every feature has let go. Three things remain. Views
keep the single sun shadow stage. Improved Display still skips the peak brightness page of BG3's
HDR calibration. And BG3's own GPU hang in character creation at FSR Ultra Quality is possible
again, because the fix for it is part of the renderer.

`metal-hooks`, `max-frame-rate`, the drawing code of `metalfx`, `render-thread-optimizations`,
`new-character-crash-fix` and the refresh rate repair in `custom-menu` are gone from `src/`.

| Feature | With the Metal 4 renderer | Work |
| --- | --- | --- |
| `script-fixes`, `scripting-engine-improvements`, `animation-optimizations`, `improved-draw-distance` | Do not touch rendering | None expected; run together once |
| `power-mode` | Works, measured. Stays a separate feature that does not need the renderer, also after a failure (decided on 2026-12-30). The renderer's own encoding threads keep full priority in every mode | None. Lowering the main thread in Low Power too saved 10 to 12% CPU energy with this renderer; left out for now |
| `reduce-locking` | Still useful: it speeds up BG3's recording, which stays | Run together once. The older table was wrong to drop it |
| `ssao-blur-fix` | Requires the renderer (decided on 2026-12-30), although it only changes what BG3 records (command 7 for 8) | Done; not tried in the game. Check the image once |
| `custom-render-stages` | Stays a separate feature (decided on 2026-12-30). Its method overrides carry the shadow mask, its stage lists the single sun shadow pass. A list may only leave out some of BG3's stages: an added, repeated or moved one is refused at startup, because the renderer has no waits for it | Done; not tried in the game |
| `custom-pipeline-bundles` | Part of the renderer, no longer a feature | Done |
| `new-character-crash-fix` | Built in: empty slots start with the stand-in buffer | Removed; `frame_smoke` checks it |
| `render-thread-optimizations` | Nothing to do: there is no Metal 3 encoding | Removed |
| `custom-menu`, `max-frame-rate` | Snap to Native FPS and the image times are part of the renderer; its checkbox stays | Done; not tried in the game |
| `metal-hud` | Stays a separate feature, also after a failure (decided on 2026-12-30). It only sets the overlay on the layer. After a failure the overlay may not show until the next launch: in offline tests it stopped drawing on Metal 3 images once the process had presented with Metal 4 | None. Check it with Frame Generation on |
| `metalfx` | Part of the renderer. After an error nothing is upscaled | Done; not tried in the game |
| `improved-display` | Registers versions of BG3's final pipelines with the renderer. Its layer is only in place while the renderer draws, so loading before the first frame of ours has BG3's look | Done; not tried in the game. Check all four color modes |
| `improved-shadows` | BG3's stage lists lose the second sun shadow stage, so BG3 no longer records that pass. This does not need Metal 4 and stays after a failure. Without the feature the renderer leaves the recorded pass out itself. The mask works on BG3's own programs. The point light fix changes single draws through the renderer. In split screen with MetalFX one frame in about 600 is drawn without that fix | Done; not tried in the game. Measure the CPU time saved by not recording the second pass. Turn the feature off when stock BG3 is measured in the same process |

### Rules

The first three are decided; the others follow from how BG3 works. The goal behind them: the game is stable on Metal 4 and
is expected to stay on it. The switch to Metal 3 is only a safety net.

1. **Failures.** Decided on 2026-12-28: an error never closes the game. The player gets a notice and
   the game goes on with Metal 3, whether the error comes at startup or in the middle of play. That
   is the rule `Notice.h` already has, so there is no exception to it. How the switch works:
   - The frame with the error is drawn by BG3 itself. Its command lists stay as they were until
     our frame is handed over. If our first part of that frame had already gone to the GPU, the
     work is done twice, which can show for one frame.
   - Between two frames BG3 gets its Metal 3 queue back, in the four places that hold it, and Granite
     its own. Metal 3 work waits for all Metal 4 work before it.
   - Metal 4 stays off until the next launch, which starts with it again.
   - If our queue hangs, Metal 3 stops waiting for it after 4.5 seconds. A Metal 3 command buffer that
     waits longer than 5 fails (measured).
   - Features that need the renderer are all off from then on; the others go on. A feature gives the
     renderer a release function, which is called between frames until it reports that nothing of the
     feature is left. The table above says what each one puts back.
   - Every command buffer that BG3 commits runs its completed handlers exactly once, also when its
     commit fails or its work is given up. BG3 has three places for frames in flight, only those
     handlers free them, and `BeginFrame` waits for one without a limit.
   - What it cannot save: a crash, or a GPU hang that takes Metal 3 down too.
2. **No setting.** Decided on 2026-12-28: players do not choose the renderer. The launcher's feature
   switch is there for development and testing.
3. **Waits come from BG3's code.** Decided on 2026-12-28: no wait is learned while playing, inferred or
   copied from a capture.
   - Every wait follows from what BG3's executable and shaders say a stage reads and writes: its render
     targets, the textures and buffers it declares, its shader arguments, its copies, and the memory that
     two render targets share. Each wait names its resource and the code address that shows it.
   - A static check proves the table complete before the game runs. It reads the executable and fails on
     any stage, declaration, GPU command, resource name, shader argument or texture source that the table
     does not cover. Run it for every new game build. It passes for 4.1.1.7854485: 55 rows, 355 waits
     inside a view and 62 more between views.
   - 38 functions were read by hand. The check fails when one of them changes.
   - 12 of the 55 rows are not worked out resource by resource: a view's own list (`first view`, `view`),
     whose virtual calls are not all followed, and `part 0` to `part 9`, which this build does not use.
     Such a list waits for everything before it, and everything after waits for it.
   - A frame that needs a wait the table lacks is an error, and rule 1 applies. Keep that check of every
     frame through the experimental releases, then measure what it costs.
4. **BG3 frees by frame count.** What BG3 destroys in frame N is emptied and released at the end of
   frame N+3, whatever the GPU has done (`ls::RenderThread::Update`, 0x1060db3b8). So BG3's handler
   for a frame must not run before all our work of that frame is done, and nothing may read BG3's own
   textures or buffers later than that. This limits any overlap of frames.
5. **Split-screen.** Each player's view has its own FSR passes. MetalFX leaves such frames to BG3's
   FSR, as the Metal 3 feature does not support them either.
6. **Nothing of ours is destroyed when the game quits.** BG3's workers and the GPU's handlers still run
   then, and a lock that no longer exists aborts the game. Build with
   `-fc++-static-destructors=thread-local`; `nm -u` must not list `__cxa_atexit`. The runtime in `src/`
   still lists it.
7. **Run the threaded tests under ThreadSanitizer** (`-fsanitize=thread`) after each change to code that
   workers run. It cannot see order that comes from the GPU, so read each report before believing it.

### Steps

Steps 1, 3, 4 and 5 are done (2026-12-30). Of step 2, the addresses and the checked code match
in both supported builds, but the older one has not been run with the renderer. Step 6 was
replaced by the decision above.

1. **Real source files.** The test renderer is about 320 KB of dense code that scripts generate from
   each other. Write it out by hand in `src/features/metal4-renderer/`: lists and encoding, waits,
   BG3's queue, Granite, MetalFX, presenting. Leave out the comparison mode, the older order levels,
   counters, reports, the reloadable module and the switch files. The runtime allows no diagnostics.
2. **Both supported builds.** The renderer uses 74 addresses, all for 4.1.1.7854485. Each one's
   symbol also exists exactly once in 4.1.1.7631656, so they can be looked up there. The code and the
   field offsets behind them are not compared yet. Move them to `src/common/native/builds/` and
   validate both executables as in step 1 of Releasing. Until then it installs on the newer build only.
3. **Tests.** Turn the offline suites into a few light programs in `make test`: decoding, waits, whole
   synthetic frames with Metal validation, presenting. Captured data stays out of the repository.
4. **Shader replacement.** Move the renderer's registration calls into `src/` and remove `metal-hooks`.
5. **Features.** Move the test build's versions of `metalfx`, `improved-display` and `improved-shadows`
   into `src/`, then check the features that need no change.
6. **Experimental release.** `BG3MFX_FEATURE_METAL4_RENDERER`, off by default.
7. **Default, or stop.** See the gates. If it passes, the Metal 3 code listed above goes.

### Gates for turning it on by default

All against the BG3MFX of that day with every feature on, in both, same scene and settings.

- Frame rate and slowest 1%: no worse than the variation between runs, at native, half native,
  and with Temporal and Frame Generation.
- CPU energy a frame: lower in at least one power mode, and no higher in any.
- An hour of play without an error: combat, dialogue, cutscenes, split screen, character creation,
  loading, resizing and display changes. Most of these have never been run with it.
- A second Apple GPU, the oldest supported Mac if possible. Everything so far is one M5 Pro.
- The start error of the Frame Generation presenter, seen once and set aside, explained or gone.
- The open findings of the earlier code review closed.

If the frame rate gate fails and CPU energy is the only gain, keep it as an option for Low Power
and Eco, or drop it. It is a second renderer to maintain through every game update.

## Later optimizations

Every pass now runs on Metal 4 and the picture is confirmed in the game. None of these is
measured yet, except where this list or another section says so.

- **Overlap between stages.** Done for the waits a table of BG3's stages allows, for skinning and
  for shadows. At half native without upscaling: 74.7 fps when every pass waited for all earlier
  work, 94.4 with the table's waits, 98.7 with skinning together, 98.2 with shadows early as well.
  Before strict order it was 101.4, so about 0.3 ms a frame may still be lost to waits.
  One suspect: each upload of BG3's (a new buffer or texture) waited for all GPU work before it and
  let the GPU run empty. That cost 0.4 to 1.0 ms an upload in synthetic frames. About half of the
  10 to 20 second stretches of the live run had more than 0.15 uploads a frame. Uploads into things
  nothing has used yet now skip that wait, which cost nothing measurable in synthetic frames. In
  the game, standing still in the Lower City, it made no difference: 95.8 fps with and without the
  wait, over four readings each, with about 0.1 uploads a frame. So this is not where the 0.3 ms
  goes. Walking into new areas, where uploads are many, is not measured.
- **Passes.** Merge passes, and leave out loads and stores that nothing needs.
- **Temporal without the TAA step.** MetalFX Temporal finds its color, depth, motion and jitter
  at BG3's TAA pass, whose draw is replaced by a copy. Take them from the stages that make them
  and drop the copy. BG3 must still jitter the camera.
- **Texture pop-in.** Surfaces that start blurry and sharpen are most likely Granite's virtual
  texture tiles arriving late. BG3 reads the list of needed tiles about two frames later, then
  they are read from disk, decoded and copied. The likely limit, from static analysis and not
  measured: Granite decodes at most 64 tiles at once, and frees finished slots only in its tick,
  once a frame. 64 is Granite's default (`ContextImplementation::Initialize`, `0x100087e04`),
  because BG3 leaves the count at 0 in `ContextCreationParameters` (+0x18, `GraniteManager::Init`).
  Uploads flush at 128 tiles or fewer (`UploadManager::UpdateCapacity`), and the bandwidth budget
  is 0, which means none. The count is now 128, one full
  upload: [Faster Texture Streaming](../../src/features/faster-texture-streaming/README.md). Then consider loading ahead of the camera. The cost to watch is stutter. A larger
  cache is the least likely fix at Ultra, where it is already 2 GiB: one BC3 array of 16272x15120, 7 slices and 2 mips,
  with room for 83,055 tiles (GPU capture, M5 Pro). `OnGraphicsSettingsChange` sets the budget to
  2 GiB, 1 GiB, 640 MiB or 384 MiB by texture quality and GPU memory. The lowest quality also
  takes virtual textures one mip lower; the other three are equally sharp. The size now follows
  the Mac's GPU memory: [Larger Texture Cache](../../src/features/larger-texture-cache/README.md),
  a feature of its own because it does not depend on Metal 4.
- **Texture pop-in in dialogue.** The user sees it most here, on characters' clothing. From static
  analysis of 4.1.1.7854485, not measured: characters' textures are streamed too, and BG3 preloads
  them for a dialogue. `ecl::TimelineSystem::Update` collects the visuals' textures
  (`CollectVirtualTextureResourceIds`) and calls `GraniteManager::PrefetchManyAsync` with level 1,
  2 or 3, chosen from the bytes at graphic settings +0x40 and +0x41 (call at `0x10376d340`). Level 0
  is the sharpest, so the preload never asks for it. The dialogue goes on when
  the preload is done or after 250 ms (`0x10376d408`); `GranitePrefetchWorker::ExecuteWTKernel` keeps
  loading for up to one second (`0x1037d2f80`). The sharpest tiles of a close-up are then first
  requested when the shot is on screen. Each shot may have its own recorded tile list as well
  (`ls::TLShot::PrefetchVTData`); whether it covers a player's own equipment is not known.
  A version that preloaded level 0 for up to four seconds was tried in the game (one test,
  2026-12-30): less pop-in, but still some. BG3 also lists the textures once, when the body has a
  pose (`0x10376c98c`), and equipment is attached at least two frames after it is asked for, so
  late clothes are likely missed. Those changes were dropped.
  Now the sharpest textures of the party and nearby characters are kept loaded all the time:
  [Reduce Dialog Pop-in](../../src/features/reduce-dialog-pop-in/README.md). On 2026-12-31 it kept the
  whole party's streamed textures loaded, but a robe still sharpened in view: BG3's ordinary
  textures choose their level by distance. It now covers those too, and the
  user saw no more pop-in there.
- **Sparse textures for Granite.** They could replace its tile cache and lookup table, but not
  its loading and decoding. Every material shader that samples virtual textures would change.
  BG3's tiles are 144x144 pixels, of which 8 on each side are border (read from the tile set's
  header), so 128x128 are image. The cache is BC3, one byte a pixel, so that is exactly one 16 KB sparse
  page.

### Captures of stock and ours compared

2026-12-27, half native, no upscaling, same Lower City view. Times inside a frame are from Metal
System Traces of the running game. Allowing captures made the CPU the limit, so they say nothing
about frame rate. The shadow mask (0.28 ms) and anti-aliasing (0.20 ms) passes took the same time
on both sides, so the GPU clock was comparable.

- **Same work.** The 55 render passes matched one to one: targets, formats, load and store
  actions. Stock has its extra shadow pass. State per draw was not compared.
- **From lighting to the end of the frame ours takes 2.30 ms, stock 2.06.** Lighting compute is
  1.17 against 1.05 ms: we put a barrier between all of its steps. Stock also draws the first two
  lighting combine passes beside the fog compute; ours waited for all of it. A later combine pass does read the fog and has to wait.
  Fixed the same day, see below.
- **This does not explain the drop from 101.4 to about 98 fps.** Lighting was already 1.17 against
  1.05 ms in the 2026-12-26 recordings.
- **"Shadows early" moves nothing now.** The first shadow pass, the one we keep, already sits right
  behind the G-buffer. Levels 2 and 3 give the same order of passes.
- **Shadow draw order: at most 0.1 ms** in an offline replay with white stand-in textures.
  Leaving out pixel shaders that cannot discard: 0.01 ms. All shadow pixel shading is worth
  0.55-0.8 ms; the rest is geometry.
- **Waiting between pixel work of different passes costs under 0.1 ms** offline, as the shader
  cores are busy either way.

### Lighting waits loosened

2026-12-27, order level 4, now the default of the test build. What each step reads and writes comes
from the shaders' own arguments:

- **The 14 `ClusteredLighting_*` steps run together.** BG3 records them as concurrent. They write
  only the two lighting textures, and read neither.
- **The fog no longer waits for the lighting.** `VolumetricFogInitialize` and `VolumetricFogLighting`
  run together, and `VolumetricFogGather` waits for those two.
- **The two skin scattering passes (`PPSSSS_H`, `PPSSSS_V`) wait for the lighting only.** They are the
  combine passes with a depth attachment. The `DeferredFog_*` pass still waits for the fog.
- **The missing-wait check covers these steps and passes**, in every frame. A miss is an error.

In the game (Lower City, half native, no upscaling, camera still), alternating old and new waits in
one session, four rounds of 1,200 frames each:

| Waits | Frame rate | Rounds | GPU time | Energy a frame |
| --- | --- | --- | --- | --- |
| Old (level 3) | 95.7 fps | 94.8-96.3 | 10.42 ms | 215 mJ |
| New (level 4) | 99.0 fps | 97.0-100.0 | 10.04 ms | 211 mJ |

That is 3.4% more frames, more than the 0.15-0.25 ms expected from the captures. No wait was missing
in 43,500 frames. Not tested: a moving camera, other areas, native resolution, other video settings.

### Overlapping frames on one queue, measured live and dropped

2026-12-27. The [first attempt](#overlapping-frames-measured-live-and-dropped) put skinning on a
second queue, and the queue cost more than the overlap won back. This one kept a single queue and
took away what held the next frame back:

- The final UI pass held back later vertex work. It then held back only its pixel work.
- Late compute steps waited through queue barriers, which also caught the next frame's skinning.
  They then used fences.
- The pass that clears targets no longer held back vertex work.

In a synthetic offline test the GPU did run the next frame's skinning while the frame before was
still working, 5 times out of 5, and never with the old waits. In the game (Lower City, half native,
no upscaling, camera still, eight rounds of 1,200 frames in turns) it gained nothing:

| Waits | Frame rate | Rounds | Energy a frame |
| --- | --- | --- | --- |
| As before (level 4) | 99.3 fps | 98.6-99.9 | 211 mJ |
| Frames may overlap | 99.3 fps | 98.9-99.7 | 211 mJ |

- **The work did not move.** In GPU recordings of both, the next frame's vertex work starts at the
  same point after the lighting. Something else still holds it back. What that is was not found out.
- No wait was missing, and the still picture looked right.

### Waits between the remaining passes, reviewed offline

2026-12-27. Every pass from the depth prepass to the end of the frame, with the textures it reads and
writes in the captured Lower City frame, against the waits of order level 4. Nothing was built into
the renderer or tested in the game.

The savings come from a synthetic model of the frame after the shadows: 46 steps with stand-in
shaders, most of them tuned to within about 20 us of their time in the game. In one run a bloom step
came out far too long. There were five runs over three shader mixes, two of them with a
triangle-limited motion vector pass, as in the game. The range covers the medians of all five:

| Change | Saving | Why nothing needs the wait |
| --- | --- | --- |
| Drop two copies before TAA | 43-71 us | HDR is copied to a second texture and straight back. TAA then overwrites the second one whole |
| Light cluster steps right after the decals | 0-99 us | They read linear depth and one G-buffer texture, not ambient occlusion or the shadow mask |
| Copy of TAA history beside the bloom | 5-40 us | The bloom reads the copy's source, not its result |
| UI beside sharpening (CAS) | 0-22 us | The UI passes read only each other's targets |
| Final combine not behind the virtual texture readback | 0-42 us | It reads the sharpened picture and the UI |
| Fog steps early, beside motion vectors, AO and shadow mask | nothing beyond the clusters | The fog already runs beside the lighting |
| All of them | 55-146 us | |

- **So at most about 1.5% is left in waits here**, and 0.5% is the safer guess. Single changes
  under 40 us are within the noise of the model.
- **The copies are the surest gain**, the same in every mix. The second copy never does anything when it directly
  follows the first. The first is dead only if the next use of its target overwrites all of it, so
  that has to be checked in each frame.
- **UI beside sharpening is the riskiest.** One frame was looked at. A menu or dialogue that reads
  the scene would need the wait, and the UI target shares its texture with a G-buffer target that
  the lighting reads.
- **Everything else has to wait.** Lighting, skin, fog, exposure, TAA, bloom, grading, tone mapping and
  sharpening each read the result of the step before.

### The four safe changes, measured live

2026-12-28. The first three rows of the table above and the final combine are now in the test
renderer, as order level 5. The UI beside sharpening is not.

Lower City, Tactician save, still camera, half native without upscaling, M5 Pro, one launch. The
two levels took turns, six readings each of 1,200 frames:

| | Frame rate | Frame time | GPU time | Energy a frame |
| --- | --- | --- | --- | --- |
| Before (level 4) | 98.4 fps | 10.16 ms | 10.13 ms | 212 mJ |
| With the four changes (level 5) | 99.7 fps | 10.03 ms | 10.04 ms | 210 mJ |

- **About 1.3% faster, and kept.** No reading of level 5 (98.9 to 100.3 fps) was below any of
  level 4 (98.1 to 98.9). The energy difference is within the variation. A first short
  round, before these, showed no difference: 99.3 against 99.2 fps.
- **All four were active in every frame,** and no frame had a missing wait. The picture looked right in
  the scene and with the game menu open. It was looked at, not compared pixel by pixel.
- **Not tested:** a moving camera, MetalFX on, combat and dialogue at this level.
- **How they stay safe.** A dropped copy is held back until the next pass is known to overwrite its
  target. The offline tests check that each change still waits when something does need the result.

### Tested offline and dropped

Both tests replay one captured Lower City frame with BG3's own shaders and geometry
on an M5 Pro, with the game closed on 2026-12-27. Pixel shader textures were white stand-ins, so
cutouts drew as solid. Nothing was tested in the game. Times are median GPU time.

- **Skipping the depth prepass for solid objects.** Alpha-tested objects must stay in the prepass,
  because their G-buffer shaders don't discard. Skipping the solid ones and those whose cutaway is
  off, 209 of 569 draws, saves about 0.1 ms: 1.52 to 1.39 ms at 864x540, 1.99 to 1.86 at
  1728x1080, 3.32 to 3.23 at 3456x2160, for the prepass and G-buffer together. Depth and four of
  the five G-buffer images were identical. The virtual texture feedback differed on up to 0.02% of
  pixels, cause not found. `depth-prepass`, removed from bg3mfx earlier, did the same for solid
  objects and made hair pop in during character creation.
- **Joining the prepass with the G-buffer.** Slower, by 0.3 to 0.5 ms: 1.86, 2.36 and 3.85 ms.
- **Culling hidden shadow casters.** Only 24% of the triangles touch a shadow pixel, and perfect
  culling in groups of 64 would save 1.0 of 2.85 ms. The full chain draws last frame's visible
  groups, builds a depth pyramid, tests every box and draws the newly visible. The shadow maps were
  identical but it took 4.0 ms, or 3.2 ms with whole objects. Real boxes keep 65% of the triangles,
  copying the survivors costs about 1.0 ms, and the second drawing round about 0.7 ms.

## Evidence

Local files, not in the repository:

- `build/analysis/metal4-renderer/`: command table, recording sites, main thread
  breakdown, and the encoding benchmark with its results.
- `build/analysis/metal4-renderer/live/`: results of the 2026-12-26 traces and the
  per-pass tables of that day's GPU capture, `lowercity.gputrace`. The recordings themselves
  were deleted on 2026-12-27 to save space. With MetalFX on, captures missed BG3's
  passes or crashed the game inside Apple's capture tool. Turning `metalfx`,
  `improved-display` and `max-frame-rate` off and capturing two frames of the
  **Layer** boundary worked.
- `build/analysis/metal4-renderer/passes/`: scripts and tables of the pass by pass
  comparison. Its recordings were removed on 2026-12-31 to save space.
- `build/analysis/metal4-renderer/live/order-2026-12-26.txt`: the log of the skinning and
  shadow order run; `fault-2026-12-26-full.txt` is the run with the GPU fault.
- In the same folder, all dated 2026-12-26: `long-run-…` is the 45 minute run, `overlap-…` the
  overlap run, `fixed-stock-…` the run with the shadow bug fixed in BG3, `power-mode-…` the
  Power Mode run, `metalfx-…` the MetalFX run and `low-power-main-…` the run with Main lowered.
- `build/analysis/baseline/`: stock captures and per-pass tables.
- `build/analysis/depth-prepass/`: prepass draws by type.
- `build/analysis/metal4-renderer/shadow-cull/` and `prepass-trim/`: the offline culling and
  prepass tests, each with a `results.md`. The raw buffers were removed on 2026-12-31.
- `build/evidence/pair/`: logs, scripts and timelines (`fable/`) from GPU captures and Metal System
  Traces, themselves removed on 2026-12-31 to save space. They showed stock BG3 and our renderer in
  the same Lower City view, 2026-12-27, half native without upscaling. Allowing captures made the
  CPU the limit, so frame rates and gaps between frames in these traces are not real play.
- `build/evidence/2026-12-25-main-loop/live/`: results of `chain1.trace` and `mfx5.trace`, whose
  recordings were deleted too.

In the repository: [Metal analysis](static-analysis/metal.md),
[architecture](architecture.md), and the
[main loop plan](main-loop-plan.md), whose submission stage this plan replaces.

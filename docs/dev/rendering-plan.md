# Rendering rearchitecture plan

A plan to understand BG3's renderer completely, then replace its Metal backend
with one built for Metal 4 and Apple silicon. Priorities, in order: performance,
efficiency, low power, with no loss of image quality. Nothing here is built yet.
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
frame rate by 12 to 16% at most, because the GPU is the next limit. In normal play,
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
  system: up to four in Normal, fewer in Low Power and Eco.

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

This assumes culling removes 25 to 45% of the shadow passes' cost, which is
untested here.

- **CPU:** the main thread gains nothing beyond this plan, since the replay is
  already gone. Workers record for about 4.8 ms a frame, and perhaps 3 ms of that
  would go.
- **Frame rate, uncapped:** a ceiling of about 165 to 200 fps with this plan
  included. The game thread needs about 5 ms a frame, so it limits near 200.
- **Argument tables alone need no shader changes**, and rewriting shaders for them
  would gain nothing.
- **Cost:** this one scene uses 253 vertex and fragment pairs in the geometry passes,
  and the libraries hold 31,205 functions. Each has to match the original image.

Most of the GPU saving may not need new shaders. A compute pass can remove hidden
triangles and write shorter index buffers, and BG3's own pipelines can then draw
them with ordinary indirect draws. Those keep textures set by the CPU; only indirect
command buffers can't. It needs each object's transform, and foliage that moves in
the vertex shader must be skipped or given wider bounds.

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

## Evidence

Local files, not in the repository:

- `build/analysis/metal4-renderer/`: command table, recording sites, main thread
  breakdown, and the encoding benchmark with its results.
- `build/analysis/metal4-renderer/live/`: the 2026-12-26 traces, the GPU capture
  `lowercity.gputrace` and its per-pass tables. With MetalFX on, captures missed BG3's
  passes or crashed the game inside Apple's capture tool. Turning `metalfx`,
  `improved-display` and `max-frame-rate` off and capturing two frames of the
  **Layer** boundary worked.
- `build/analysis/baseline/`: stock captures and per-pass tables.
- `build/analysis/depth-prepass/`: prepass draws by type.
- `build/evidence/2026-12-25-main-loop/live/`: `chain1.trace` and `mfx5.trace`.

In the repository: [Metal analysis](static-analysis/metal.md),
[architecture](architecture.md), and the
[main loop plan](main-loop-plan.md), whose submission stage this plan replaces.

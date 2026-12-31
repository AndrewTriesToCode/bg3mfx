# Metal 4 Renderer

Technical name: `metal4-renderer`.

Opt-in with `BG3MFX_FEATURE_METAL4_RENDERER=1` (the `bg3mfx` launcher sets it;
development launches: `--feature metal4-renderer`). It also turns on with any
feature that needs it. Native: it needs a supported ARM64 executable.

## Behavior

BG3's frames are drawn with Metal 4 instead of Metal 3. BG3 still culls, records
its command lists and uses its own shaders, so the picture is BG3's. There is no
setting for players.

The renderer also:

- runs MetalFX upscaling and Frame Generation, as chosen in the
  [metalfx](../metalfx/README.md) feature;
- decides how long each image stays on screen, including
  [Snap to Native FPS](../max-frame-rate/README.md), and uses the screen's real
  refresh rate in a borderless window, where BG3 kept fullscreen's;
- prevents a GPU hang in BG3's character creation: BG3 can run its light cluster
  step without the buffer it reads, which here reads zeros.

### After an error

Any error, at startup or in play, shows a notice, and BG3 draws with its own Metal
3 renderer until the next launch. The game never closes for it. Every feature that
needs this renderer goes off with it; the others go on. Three things remain:

- views keep the single sun shadow stage (the image is the same);
- BG3's HDR calibration still skips its peak brightness page;
- BG3's own hang in character creation, seen at FSR Ultra Quality, is possible again.

The Metal HUD may not show again until the next launch. A crash, or a GPU hang that
takes Metal 3 down too, can't be saved.

## For other features

A feature lists `metal4-renderer` in what it requires and registers from its
install through [`Renderer.h`](Renderer.h). The renderer knows no feature by name.

| Service | Use |
| --- | --- |
| State | Whether the renderer draws, or has stopped |
| Release | A function that puts back what the feature changed in BG3, called between frames after an error until it reports that it is done |
| Shader replacement | Other versions of a pipeline as BG3 makes it, chosen by target format or for a single draw, with a moved viewport or extra constants. BG3 always gets its own pipelines, unchanged |
| [Pipeline bundles](pipeline-bundles/README.md) | New programs and fixed states made by BG3 itself |
| MetalFX | What to upscale with, and whether to generate frames |
| Snap | Whether images are paced to Max Frame Rate |

A stage list from [custom-render-stages](../custom-render-stages/README.md) can only
leave stages out: the renderer has no waits for added or moved ones.

## Implementation

1. BG3's workers record each stage's command list. Right after that, the renderer
   encodes the list into Metal 4 command buffers on a worker, several at a time.
2. At the end of the frame the render thread commits them all to one Metal 4 queue,
   in BG3's order.
3. BG3 gets a stand-in for its Metal 3 queue, so its uploads, clears and own encoders
   go to the same queue. Granite, its texture streaming library, gets one too.

| File | Part |
| --- | --- |
| [`Install.mm`](Install.mm) | Registers the feature, installs the parts, shows the notice if one can't be |
| [`Renderer.h`](Renderer.h), [`State.mm`](State.mm), [`Shaders.mm`](Shaders.mm) | What features use |
| [`Frame.mm`](Frame.mm) | Hooks BG3's views and shadow workers. Includes the parts below as one C++20 file |
| [`CommandList.h`](CommandList.h), [`List.h`](List.h), [`Targets.h`](Targets.h), [`Memory.h`](Memory.h) | Read a command list and encode it; render targets and clears; residency |
| [`Stages.h`](Stages.h), [`Plan.h`](Plan.h), [`Waits.h`](Waits.h) | Which stage makes which list, their order, and what waits for what |
| [`Window.h`](Window.h), [`Commit.h`](Commit.h) | Collect the frame, hand it over, and switch to Metal 3 after an error |
| [`Queue.h`](Queue.h), [`Granite.h`](Granite.h), [`Wait.h`](Wait.h) | The stand-in queues, and CPU waits with a limit |
| [`Pacing.h`](Pacing.h) | Time on screen for each image |
| [`metalfx/`](metalfx/) | Follows the scene through BG3's passes, runs the scalers and the frame interpolator, and presents |

**One queue.** All of BG3's and MetalFX's work is on it, and so are Frame Generation's
copies to the screen. They follow the frame that drew the images, behind a barrier,
with no timed wait: Metal 4 gives up a wait for an event after 4 seconds and says
nothing, so after a long stall a second queue could show a black or old image.
Measured offline on December 31, 2026 (M5 Pro, small window, 120 Hz, made-up GPU
load), one queue rendered as many frames as a second queue with its own thread, or
more. Without a frame cap, a frame's real image was on screen 49 to 83 ms after the
frame's start, instead of 72 to 145 ms. At a 30 fps cap the two were about the same.

**Waits.** Metal 4 does not track dependencies. `Waits.h` lists, for each command
list, the earlier lists it waits for. It is generated from BG3's executable and
shaders: what each stage declares, records, samples and copies. Nothing is learned
while playing. A frame that needs a wait the table lacks is an error. The generator
and its check of the whole executable are development tools and stay in the ignored
`build/` folder; run them for every new game build.

**Lifetimes.** A Metal 4 command buffer keeps nothing alive. What a command names is
held until the GPU has run it, and BG3's completion handlers run after that. BG3
frees what it destroyed in frame N at the end of frame N+3 whatever the GPU has done,
so no work of a frame may finish later than its handler.

**Exit.** BG3's threads and the GPU still run while the game quits, so `Frame.mm` is
built without static destructors.

Background, measurements and rejected ideas are in the
[rendering plan](../../../docs/dev/rendering-plan.md).

### Limits

- Split-screen frames with MetalFX are drawn by BG3 with its FSR.
- Checked in the game on one Mac (M5 Pro) with BG3 4.1.1.7854485. On 4.1.1.7631656
  the addresses and the checked code match, but it has not been run.
- Since it moved here from its test build it has run in the game with every feature
  on, December 30 and 31, 2026: loading saves, walking and dialogue, with no error
  logged. Each feature's picture was not checked again, and speed was not measured.

## Improvement

Measured in the game on December 26, 2026, with the test build of that day (M5 Pro,
Lower City, still camera, no upscaling), against BG3 with its duplicate sun shadow
pass left out:

| | Native (3456×2160) | Half native |
| --- | --- | --- |
| Main thread work a frame | 4.32 ms against 6.63 | 4.10 ms against 6.73 |
| Frame rate | 45.9 fps against 46.3 | 101.4 fps against 102.5 |
| Frame rate in Eco | 46.1 fps against 44.4 | 52.2 fps against 44.1 |

- **The gain is processor time:** 35 to 39% less work on the main thread. It raises
  the frame rate where the processor is the limit.
- **Where the GPU is the limit it was about 1% slower.** Later changes to the waits
  gained 3.4% and 1.3% over the version before them; the comparison with BG3 has not
  been repeated.
- With Temporal and Frame Generation it rendered 54.2 fps against 52.7.

## Tests

In [`tests/features/metal4-renderer/`](../../../tests/features/metal4-renderer/), all
synthetic: made-up command lists and frames, drawn offscreen with Metal's API and
shader validation. `make test` runs them.

| Test | Checks |
| --- | --- |
| `frame` | Decoding, order, waits, the hand-over, and the switch after an error |
| `barrier` | Each kind of wait holds on the GPU |
| `queue`, `queue_compare`, `granite` | The stand-in queues, also against Metal 3's result |
| `metalfx` | Upscaling, the CAS hair mask and Frame Generation's input |
| `shaders`, `shadow_mask` | Shader replacement, and Improved Shadows drawn by the renderer |
| `present` | Frame Generation's images and their timing. Shows a small window, so it has its own target: `make test-present` |

# Rendering architecture

## User-visible settings

metal-hud adds a persistent Show Metal HUD checkbox at the top of General, and
metalfx (`MetalFXOptions.mm`) appends the “MetalFX Spatial” and “MetalFX Temporal” choices to BG3's existing
Upscaling Type combo. These implement **MetalFX Spatial Upscaling** and
**MetalFX Temporal Upscaling**. The native Off and AMD FSR 1.0 entries remain
owned by BG3. The native quality combo supplies Ultra Quality, Quality,
Balanced, and Performance; with MetalFX Temporal, metalfx adds Ultra Performance
after them.

BG3's settings code accepts only Off and FSR as upscaling types. Selecting a
MetalFX type temporarily invokes BG3's FSR setup callback to retain its quality
and render-resolution behavior, then restores the custom menu value and stores
the selected type separately. Startup and Options → Back use the same setup.
The quality state is independent of the custom type. This bridge is
build-specific and guarded by the executable's Mach-O UUID. BG3's FSR quality
setter resets Upscaling Sharpness to 0.8 whenever the quality changes, and
BG3's Upscaling Type callback redraws the slider from that setting. A moved
slider reaches the setting only on Apply, so the bridge saves the slider's
displayed value and restores both across type changes, Options → Back and
MetalFX quality changes. The slider controls FSR's RCAS pass,
which MetalFX replaces, so it is dimmed while MetalFX Spatial or Temporal is
selected.

Spatial keeps the native anti-aliasing option enabled unless Frame Generation is
on. While Temporal or Frame Generation is on, the menu selects the Anti-Aliasing
entry labelled "TAA" through its own callback, dims the control, and saves the
player's previous choice (`BG3MFXSavedAntiAliasing`) to restore when neither is
on. Temporal keeps BG3's TAA
input production but skips the TAA draw only on exact targets previously seen
feeding the upscaling stage. Inventory and other auxiliary views retain native
TAA. A newly discovered upscaled target keeps native AA for its discovery frame;
Temporal history is reset before and after that frame so its filtered input is
not accumulated with later raw jittered inputs. Weak target identities avoid
retaining obsolete textures or matching a recycled address. Its output is
written where the game's upscaling result is expected, and the separate AA
control is disabled while Temporal is selected.

## Renderer flow

`MetalHooks.mm` (metal-hooks) contains the Metal interception layer used by both
runtime builds; `MetalFXRenderer.mm` (metalfx's renderer) does the MetalFX work
from its extension points. It
tracks each command buffer's selected mode and associates exact BG3 textures
through TAA, post-processing, and the native FSR stage. Unknown or mismatched
resources fail closed instead of guessing from dimensions. Native FSR and RCAS
dispatches are skipped only for an active MetalFX mode. Off and FSR retain
BG3's callbacks and native rendering.

`SpatialUpscaler.mm` copies BG3's linear HDR scene color from RG11B10Float into
RGBA16Float, runs MetalFX Spatial in HDR mode, and copies the result into BG3's
FSR output target. The input is after bloom and color grading but before
`FSR_Tonemap`; BG3's tone mapping and UI composition remain downstream.
Spatial needs only this color image, not TAA. With TAA on, the chain is seeded
at BG3's TAA output as described below. With SMAA or no anti-aliasing there is
no TAA pass, so an untagged `FSR_Tonemap` input (RG11B10Float, the same size as
its output) seeds the chain there. A live trace with SMAA (October 19) showed
SMAA, bloom and color grading writing that input; before this seeding, every
SMAA frame fell back to native FSR.

While Spatial or Temporal is selected and has not failed, BG3's `FSR_Tonemap`
draw is skipped: MetalFX reads its input, and its output feeds only FSR (it is
FSR 1's reversible `rgb / (1 + max(rgb))` normalization, undone by RCAS). BG3
gives that draw its own render pass, loading nothing (DontCare) and storing its
one color target (October 21 Temporal capture). The pass itself stays, since BG3
caches encoder state it believes it has set and only resets that cache when it
ends a real encoder (a nil encoder would leave it stale), but a pass into a
target a skipped draw has written starts with an Unknown store action that
`endEncoding` resolves: DontCare when the FSR_Tonemap draw was skipped and
nothing else drew or bound another pipeline, Store otherwise. Whether a frame
falls back to native FSR (size settling, mismatched resources) is known only at
the FSR dispatch, after that pass has ended, so at a fallback dispatch
`MetalFXRenderer.mm` first runs its own compute kernel with the same normalization from the
skipped draw's source into its target inside BG3's compute encoder, then
restores BG3's FSR pipeline and textures. BG3's draw cannot run there: a render
pass cannot open inside the active compute encoder.

`MetalFXRenderer.mm` captures HDR scene color, device depth, motion, camera constants, and
BG3's original jitter at the TAA stage. It copies current color into the skipped
TAA output and tracks that color through native bloom, color grading, and outline
passes. `TemporalUpscaler.mm` receives the final tracked HDR color before
`FSR_Tonemap`, alongside the earlier scene inputs. MetalFX reads BG3's
RG11B10Float color, Depth32Float_Stencil8 depth and RG16Float motion in place
and writes straight into BG3's final upscaler target when that target has the
usage MetalFX requires (BG3's does); otherwise it writes a pooled output that is
copied into the target. The current motion scale is −1, −1 and depth is reversed, based
on inspected BG3 shader conventions. History is reset when the selected scaling
mode changes or input resources become invalid. `TemporalJitter.mm` substitutes
Halton (2,3) samples at three guarded native loads: projection, camera constants,
and velocity history. Only Temporal views with an enabled native FSR stage use
14/18/24/32 phases for Ultra Quality/Quality/Balanced/Performance, and
ceil(8 / area) phases (8-128) for Ultra Performance. A frame-local
choice keeps all three consumers consistent during settings changes. BG3's
previous projection/jitter storage remains responsible for motion compensation;
the shared eight-sample table is unchanged for other views and modes.
`BG3MFXApplyTemporalJitter` converts BG3's sample displacement to MetalFX's
image displacement: X is negated and Y retains the native Y-up sign. The old
adapter supplied the opposite displacement in both framebuffer axes, preventing
correct temporal reconstruction. The analytic reconstruction test and captured
depth registration establish this conversion.

A discarded command buffer resets Temporal history. The first GPU timeout per
upscaler selection resets history and retries, evicting the scaler only above
1512 pixels to avoid the small-output leak. A second timeout or a different GPU
failure falls back to FSR. The renderer guard serializes the attempt check and
fallback preference update with menu selection. Old completions are ignored.

Temporal defaults to `MTL4FXTemporalScaler`. Launch with
`BG3MFX_TEMPORAL_METAL3=1 bg3mfx` for the optional `MTLFXTemporalScaler`
backend. Frame Generation is unavailable for that process because mixing the
two paths produced mismatched generated frames in offscreen tests. The saved
Frame Generation preference is unchanged. Encoding directly into a game buffer that
is later discarded can pin the buffer and its textures. For hooked buffers,
record a ready signal and a completion wait in the game buffer. Only once BG3
commits, encode the scaler on a private Metal 3 queue between the matching wait
and signal. Dropped or recycled buffers discard the closure without encoding.
The closure owns the inputs and output, never the game buffer. Failure handlers
release the other queue's wait. Standalone clients without the game hook encode
directly and must commit their buffers.

Spatial and default Temporal check `supportsMetal4FX:`. A dedicated Metal 4 queue waits on
an event signaled after BG3 produces the scaler inputs, then signals another
event that BG3's original Metal 3 buffer waits on before consuming the output.
The Metal 4 work is recorded during BG3's encoding but submitted from the
`commit` hook, after BG3 commits that buffer: a queue-level wait has no
per-command-buffer form, so work submitted earlier would hold the whole Metal 4
queue on a buffer BG3 had not committed yet, or never would. A buffer BG3 drops
uncommitted is detected when it is destroyed or recycled, or when a later one
commits (BG3 commits in order). Its Metal 4 work runs without the wait, because
the MetalFX scaler stalls its next submission if any encoded buffer never runs.
An abandoned later buffer stays behind earlier live submissions. Each queued
submission also waits for the previous one's `done` signal, so two never run at
once (an orphan, which has no wait of its own, could otherwise overwrite or be
overwritten by the one before it). An associated
ownership token supplies cleanup even when no later frame arrives; commit
disarms it, and GPU feedback releases resources after the work completes.
When committing a buffer would not reach the hook, the work is submitted at once.
Per-submission residency and feedback-owned resources preserve GPU lifetimes.
This does not convert BG3's renderer or presentation to Metal 4.

`MetalFXPipeline.mm` owns only the MetalFX Spatial/Temporal scaler objects,
resource checks, output allocation, scaler encoding, and its cross-API GPU event bridge. It has no BG3 menu,
frame presentation, patching, or distribution responsibilities.

## Frame Generation

Frame Generation is the "MetalFX Frame Generation" checkbox (item `0x7f02`),
added right below VSync, and requires it on (combo 82: 0 Off, 1 Double, 2 Triple; manager +0x88/+0x89, live settings +0x28/+0x29). `MetalFXOptions.mm` dims the checkbox while VSync is Off, wraps the VSync combo's callback so choosing Off while it is ticked snaps back to the last Double or Triple (removing the entry blanked BG3's dropdown), and `BG3MFXFrameGenerationEnabled` also reads the live VSync, so a VSync-off state never pairs frames. The VSync-off presentation rows below are only a defensive path. The checkbox is placed after the upscaling controls if VSync is missing,
appears only on supported devices, and saved as `BG3MFXFrameGenerationEnabled`. It combines with every Upscaling Type, which
is back to BG3's Off and FSR plus MetalFX Spatial and Temporal (values 0–3).
Startup migrates earlier settings: Upscaling Type values 4 (Temporal + Frame
Generation) and 5 (Spatial + Frame Generation) become Temporal or Spatial with
the checkbox set, and the older Temporal-only checkbox carries over. Clearing
the checkbox releases the interpolator and presentation worker.

Frame Generation pairs frames using the depth, motion and camera constants
captured at BG3's TAA pass, validated as for Temporal, so the scene must be
followed from there to `CombineUI`. Temporal attaches them to its output.
Every other type keeps native TAA, whose output seeds the chain: MetalFX
Spatial attaches them to its output, BG3's FSR and RCAS dispatches forward them
from input to output, and with Off, BG3's CAS (FidelityFX sharpening) dispatch
after tone mapping forwards them from its input to its output. The
recognized color passes and tone mapping then carry them to `CombineUI`. Jitter
comes from BG3's constants, so the native eight-phase sequence is described as
is. Frames that reach `CombineUI` without these inputs (menus, loading screens,
native-FSR fallback frames) are presented unpaired, and pairing resumes with the
next frame that has them.
A live trace (October 13) showed Off + Frame Generation losing the scene at
CAS, which reads the tone-mapped RGB10A2 scene and writes the one `CombineUI`
composes; with the CAS forward, Off + Frame Generation works live.
EoCSight (the stealth/visibility overlay, which ping-pongs a variable number of
times) forwards the inputs like the other color passes. Two passes draw onto an
image that already carries them, so they keep it in place instead of clearing it:
`PPColorGradingApplyLUTPS` with bloom off (it reads the untagged TAA input and
writes the tagged TAA output; with bloom on it reads the tagged output and
forwards normally) and the `Shared_UI_VFX_UI_Model_*` 3D UI effects alpha-blended
onto the final scene image. An unrecognized draw later in the same encoder still
clears the tag.

Presentation follows Apple's present-thread model. While Frame Generation is on, a
`CAMetalLayer nextDrawable` hook gives BG3 stand-in drawables backed by three
pooled textures; BG3 renders, composes UI, and "presents" into them unchanged.
BG3's buffering, less the drawable on screen, limits the stand-ins waiting to
be shown: one when double-buffered, for lower latency, otherwise two. BG3 presents before encoding `CombineUI`, so the
stand-in present is resolved at `commit`, which also signals a shared event.
The worker in `FrameInterpolation.*` acquires real
drawables itself and waits for that event on the GPU. It spaces the generated
and real images about half of BG3's smoothed frame interval apart:

| Case | Presentation |
| --- | --- |
| VSync on | `presentDrawable:afterMinimumDuration:`, the frame's whole screen steps (refreshes, or ProMotion's update granularity; at least two refreshes, and at least BG3's filtered minimum duration rounded up) split between the images |
| VSync off, a frame spans at least two refreshes | The same |
| VSync off, faster | Generated image when its copy finishes, a half-interval wait on the worker, then the real image; uncapped and tearing |

`afterMinimumDuration:` rounds up to whole screen steps, so each minimum is set
half a step under its count of steps: half the interval rounded up past the frame
time and let the presenter fall behind. It would also cap the vsync-off fast
case. The
refresh interval is read on the main thread from the
layer's window. The stand-in is released when the real copy completes, before
any wait, and the worker skips the wait when BG3's next frame is already
queued. Frames without a generated image are presented at once. Only the generated scene goes through an extra
`CombineUI` pass. The worker never blocks BG3's or Metal's threads. Frame
Generation requires Metal 4 FX. This implementation still needs
displayed/pacing validation and does not establish HDR support.

## Hook overhead

Every intercepted Metal call runs on BG3's render thread, which issues about
12,000 draws per frame. A `sample` of the runtime showed about half of
that thread inside the hooks, in Temporal and in Frame Generation alike, when
binds built strings and dictionaries and every call took a global lock to find
the original method. Hooks now keep one `BG3MFXEncoderState` per encoder with
fixed binding slots. Pipelines are classified once, at creation, and draws with
unrecognized pipelines go straight to Metal. Original-method lookups are cached
per thread. An unrecognized draw's only effect, dropping a scene association for
the encoder's target, is applied once at `endEncoding`. A synthetic run of
20,000 draws and 80,000 binds took 5.5 ms without hooks, 50.2 ms with the
original hooks, and 7.2 ms after the first rewrite. In the live game the hooks'
own share of the render thread fell from 52-54% to 14-22%. A second round caches
the current encoder's state per thread (refreshed at encoder creation, cleared at
`endEncoding`). It also holds bound buffers, textures and the pipeline without
retaining them, since the encoder of a retained-references command buffer keeps
them alive. That halved the remaining synthetic overhead (about 4.5 ms to
2.3 ms per 20,000 draws). Encoder classes already hooked skip re-hooking, which
otherwise took the global lock about 25 times per new encoder. A third round
makes the per-call hooks take `self` and object arguments as non-owning, so ARC
does not retain and release them around each call to the original method. It
also keeps `setBytes` data in a lazy side table, so each encoder's state owns
nothing in its binding table and is free to destroy. Synthetic overhead for 150
encoders and about 20,000 draws went from about 1.9 ms (round 2) to about
0.9 ms. Measured live on
the runtime before round 3, with the game in the foreground (samples
taken while BG3 is in the background measure its background frame throttle,
`GameClock::CapFrame`, instead): about 16-17% of the render thread. Use
`MTL_HUD_LOG_ENABLED=1` and `sample` for performance comparisons.

## GPU resource reuse

`GPUResources.*` provides pooled textures, returned on command-buffer
completion, and a reusable Metal 4 bridge with recycled allocators, command
buffers, events and a persistent residency set. Spatial, Temporal and frame
interpolation intermediates come from these pools, so steady-state frames
allocate no textures and create no Metal 4 submission objects.

Temporal scalers are cached per input/output size. Creating one takes tens of
milliseconds, and on macOS 27.0.1 MetalFX never deallocates a Temporal scaler
whose output is 1512 px tall or less, through either the Metal 3 or Metal 4 API.
Each keeps an `ANEServicesThread` and about 28 MB, or about 200 MB after
encoding. Taller outputs, Spatial scalers and the frame interpolator are freed.
Evicting such a scaler from the cache therefore reclaims nothing. A standalone
reproduction with the full measurements is kept outside this repository for an
Apple report. A live windowed-mode drag created one per frame
until BG3 hung inside scaler creation with about 1,000 `ANEServicesThread`s
(October 13). A size with no scaler now runs BG3's native FSR until it holds for
0.3 s; the session's first scaler is created at once. The cache keeps every
settled size whose scaler leaks: its former six-entry bound evicted by
`NSDictionary` key order, which could drop the scaler just added, so a steady
size recreated one every frame (about 1,000 in 35 s live, after nine window
sizes) and hung BG3 the same way. Once another size is rendered, cached scalers
with taller outputs, which MetalFX frees, are evicted. `temporal-hook-smoke`
resizes through nine sizes, returns to each, and checks that every size creates
exactly one scaler.

MetalFX scalers retain the textures last assigned to them, and a Metal 4
residency set retains every allocation added to it (both verified standalone).
A cached scaler for a size no longer rendered therefore kept that size's BG3
color, depth and motion targets alive after BG3 freed them. The pipeline now
clears the scaler's texture properties after encoding (the command buffer or
the Metal 4 bridge keeps them for the GPU), and the previous size's scaler drops
its residency set when the size changes. `temporal-hook-smoke` checks that no
earlier size's textures survive (24 of 32 did before).

BG3 also replaces render targets at the same size (live: save loads and
settings changes), which no size change releases. Each Metal 4 bridge records
the submission that last used each member of its residency set and rebuilds the
set without members idle for 16 submissions; pooled textures rotate well within
that. `metal4-bridge-smoke` replaces its inputs at the same size and checks that
the old ones are freed (the earlier set kept them until it reached 64
allocations).

The Metal 4 queue waits on an event that BG3's command buffer signals before
the FX work. If that buffer fails before signaling, the queue would wait
forever and stall every later submission, so each slot's event is a shared
event and BG3's buffer completion raises it when the buffer ended in error.
This path has no regression: a command buffer cannot be made to fail on
demand.

Spatial uses the same 0.3 s settle and keeps at most two sizes, the current one
and the one before it; MetalFX frees evicted Spatial scalers. Keeping every size
held each one's scaler and pooled textures for the session: `spatial-hook-smoke
resize` measured +170.8 MB of GPU allocations after 24 sizes at 200–384 px input,
and +6.3 MB with the bound.

MetalFX consumes BG3's textures directly wherever it accepts their format and
usage, avoiding per-frame conversion passes (about 0.7 ms each for Temporal and
Frame Generation at 4K, measured with GPU timestamps). Frame Generation reads
the RGB10A2 scene in place only on macOS 27, where `requiresPrevColorTexture = NO`
lets the interpolator keep its own history; macOS 26 still copies the scene so a
retained copy can serve as the previous color. Inputs that do not qualify are
converted into pooled copies. Live, the saving is within HUD noise (about 1 fps
at 4K); it is kept because it removes passes and memory, not for frame rate.

## Failure

No failure closes BG3: the player may have unsaved progress. Each turns off
what failed and shows one notice on the main run loop (`BG3MFXFail` in
`common/Notice.mm`); in the test build, `BG3MFX_TEST_ERRORS_STDERR=1` sends the message to stderr instead of a dialog.

- A MetalFX Spatial or Temporal initialization, resource, sequencing,
  encoding, or GPU-completion failure turns that upscaler off. BG3's TAA and
  FSR + RCAS, which the menu already configured underneath, render instead:
  the FSR dispatches are forwarded and the TAA draw is no longer replaced.
  Choosing another Upscaling Type clears the failure, so selecting the
  MetalFX type again retries.
- Frame Generation turns itself off with a notice naming the problem for
  frames it cannot reproduce (unexpected composition bindings or scene
  format, camera parameters) and for interpolator or presenter creation,
  encoding, allocation, and GPU failures. The selected Upscaling Type
  continues, and turning the checkbox off and on again retries.
- Native menu problems leave BG3's own options working and show one notice.
  If the native integration cannot be installed at startup, BG3 runs without
  MetalFX or the other optimizations.

`libBG3MetalFX.dylib` is the one runtime, with no diagnostics; `libBG3MetalFXTest.dylib`
adds exports for the standalone tests. Temporary diagnostics may be added while
developing a feature and are removed before it is committed.
`tools/launch/bg3mfx.py` supports only inspection and launch-time injection; it
does not alter the app bundle.

## Repository layout

- `src/features/<feature>/`: feature implementations and a README describing
  behavior, integration, measured results, and validation limits.
  `src/features/root/` installs the others.
- `src/common/`: the feature interface (`Feature.h`) and failure reporting
  (`Notice.h`).
- `src/common/gpu/`: reusable MetalFX encoding and GPU resource ownership.
- `src/common/native/`: shared guarded code patching and the supported-build manifest (`SupportedBuild.h`, one `builds/<version>.h` per supported build).
- `src/features/metal-hooks/`: the metal-hooks feature (Metal interception).
  It owns hook installation, shared encoder state and original-method
  dispatch; `MetalHooks.h` is its interface for features and
  `MetalHooksInternal.h` the private one for metalfx's renderer. It includes
  no feature's header: the bind filter (`BindFilter.h`) is its own, switched
  on by render-thread-optimizations.
- Standalone probes and analysis programs live under `tools/probes/` and
  `tools/analysis/`.
- `src/launcher/` and `packaging/homebrew/`: the player launcher and formula.
  `src/launcher/Icon.m` draws BG3MFX.app's icon at build time
  (`build/bin/BG3MFX.icns`, installed to `share/bg3mfx/`); `install-app` copies
  it into the app.
- `tests/`: feature, common, integration, and launcher checks. Python package
  markers keep recursive discovery working with `make test-python`.
- `tools/launch/`, `tools/reference/`, `tools/release/`, and `tools/build/`: development
  launch, licensed-reference downloads, release maintenance, and scoped cleanup.
- `build/bin/`: disposable compiled launchers, libraries, tests, and probes.
- `build/evidence/<date>-<experiment>/`: retained captures, traces, and pixel-test
  images. Temporal quality runs use dated folders.
- `build/analysis/baseline/`: retained unmodded-game baseline evidence.
- Other `build/` paths (`build/profiling/`, downloaded references) are local
  only; `make clean` never removes them. Never place game assets in tracked folders.

Use source-root include paths (for example `common/gpu/GPUResources.h`) with
`-Isrc`. Both runtime variants share the Makefile's source and header lists;
`make install` still installs only the player launcher and runtime.

## Supported native builds

BG3MFX supports more than one Steam build at a time.
[`SupportedBuild.h`](../../src/common/native/SupportedBuild.h) lists them in
`BG3MFX_SUPPORTED_BUILDS` (version, universal-executable SHA-256, ARM64 runtime
UUID; newest first). Each build's values are in
[`builds/<version>.h`](../../src/common/native/builds/): a `BG3MFXBuild::Build`
with the unslid native addresses and the original instructions and data each
installer checks, grouped by feature. The rest of `SupportedBuild.h` is shared
by every build: native object-layout offsets, our own patch words and island
code, and the reserved branch-island ranges. A value moves into `Build` when a
build needs a different one.

The player launcher accepts any listed SHA-256 and names every supported
version when it refuses one; the source-tree Python helper reads the same list.
At load, Root looks up the running executable's ARM64 UUID among the builds and
selects that build (`BG3MFXBuild::Select`) before any feature installs; native
code reads its values through `BG3MFXBuild::Active()`, which stops the process
if no build was selected. An executable with another UUID gets no native
features.

Each installer still checks its instructions, resource shapes, branch ranges
and zero island bytes before writing. A build's table must match its
`BG3MFX_SUPPORTED_BUILDS` entry (a compile-time check), and a list of the wrong
length in a build file does not compile. Compile-time checks also reject
overlapping, misaligned, empty, overflowing, or out-of-padding island
reservations; a synthetic guard test includes negative cases. The SSAO blur
and draw distance fixtures check their patch words against every build.

## Code map

Every part of the runtime is a feature (`src/common/Feature.h`). Each
registers itself with `BG3MFX_FEATURE` in its own source file, names the
features it requires, and knows only those, through their headers. When the
runtime loads, `src/features/root/` finds the registrations, enables each
feature whose `BG3MFX_FEATURE_<NAME>=1` is set while `BG3MFX_ENABLE=1`, or
whose own check asks for it, together with everything it requires, and
installs them in dependency order. Every feature installs before any
activates, so a provider (custom-render-stages) patches BG3 only once its
dependents have registered with it. A feature that patches the executable
installs only on the supported build, and a skipped feature skips its
dependents, each reporting why through `BG3MFXFail`. The player launcher sets every player-facing feature; a player can set one to 0 to
turn it off. `tools/launch/bg3mfx.py` sets only the
features named with `--feature`, so a live test exercises one at a time.
`BG3MFX_FEATURE_METALFX` covers MetalFX Spatial, Temporal (with its jitter
hooks and Ultra Performance), Frame Generation and the FSR_Tonemap skip. No
feature enables itself. The Video menu is patched
only for a feature that adds options to it (metal-hud, metalfx).

- `src/features/root/Root.mm`: the root feature. Its constructor runs last in
  the image (the Makefile links it last), checks the executable's UUID once,
  and resolves, installs and activates the registered features.
- `src/features/custom-menu/CustomMenu.*`: the custom-menu feature, enabled
  by the features that add options. `CustomMenu.h` is its API: built
  callbacks, an ApplyCombo wrapper chain, and item calls on BG3's ABI
  (tick boxes, sliders and combos). It
  patches the Video and Gameplay options managers' Init, and the Video one's
  ApplyCombo, at activation, after those features have installed.
- `src/features/custom-menu/RefreshRepair.*`: part of custom-menu (which
  requires metal-hooks for it): a present-duration filter that replaces BG3's
  1/(settings refresh + 1), the fullscreen mode's rate kept in a borderless
  window, with 1/(screen rate + 1).
- `src/features/custom-menu/FullscreenFit.*`: part of custom-menu: after
  macOS's full-screen transition, moves BG3's Borderless window, left as tall
  as the whole screen with its bottom off screen on a notched display, to the
  frame below the notch.
- `src/common/ScreenTiming.*`: the game window's screen timing from
  `NSScreen` (shortest and longest intervals, step), read on the main thread
  and copied for any thread; used by custom-menu and max-frame-rate.
- `src/features/custom-menu/RenderViewFocus.*`: part of custom-menu. It keeps
  BG3's render view first responder across `BindSurface`, so the Video options
  respond to the first click after a fullscreen settings change.
- `src/features/metalfx/MetalFX.mm`: the metalfx feature (native; requires
  custom-menu and metal-hooks), the only feature under `metalfx/`. Its
  install puts in Temporal's jitter, Ultra Performance (optional), the
  renderer and the options; its activation hooks `CAMetalLayer` for the
  renderer and restores the saved choices. In the test runtime
  (`BG3MFX_STANDALONE_TEST_HOOKS`) it is not native, requires only
  metal-hooks and installs only the renderer, so the hook regressions run it
  outside BG3.
- `src/features/metalfx/temporal-upscaling/TemporalJitter.*`: part of
  metalfx: Temporal's jitter, guarded sample selection and ARM64
  preservation. If it cannot install it shows "MetalFX could not start" and
  metalfx's install fails.
- `src/features/improved-draw-distance/ImprovedDrawDistance.*`: raises the distance at which
  BG3's size cull reaches full strength from 50 m to 100 m, so small props and
  their shadows stay drawn about twice as far
  (`BG3MFX_FEATURE_IMPROVED_DRAW_DISTANCE=1`, set by the player launcher). Patches the two sites in
  `ls::GlobalSwitches::Reset` that write it (+0x80/+0x84/+0x88).
- `src/features/metalfx/ultra-performance/UltraPerformance.*`: part of
  metalfx, optional: when it cannot install, MetalFX starts without Ultra Performance.
- `src/features/metalfx/cas-sharpening/CASSharpening.*`: part of metalfx,
  optional. `ls::PostProcessStep_CAS::UpdateIsRenderingInternal` (`0x106099628`)
  sets the stage's byte (`+0x18`) to CAS enabled (settings `+0xa1`) and
  upscaling type (`+0x97`) below 1. An entry hook at its second instruction
  (`CASRendering` island) applies the same rule but also accepts MetalFX Spatial
  and Temporal, and the menu keeps the CAS options (ids 105, 106) available with
  them. CAS reads its hair mask (an eighth of the render resolution) at output
  pixel / 8 within the Viewport block's (buffer 9) half-resolution bounds; with
  upscaling the renderer resamples the mask to an eighth of the output and
  scales those bounds for BG3's CAS dispatch, using the compute constant
  bindings metal-hooks records for the watched slots.
- `src/features/metalfx/renderer/MetalFXRenderer.mm`: part of metalfx. It is metal-hooks'
  renderer extension (`MetalHooksInternal.h`): scene tracking, the Spatial and
  Temporal dispatch that replaces FSR, the FSR_Tonemap skip, Frame
  Generation's composition, presentation and stand-in drawables, and reduced
  resolution's renderer corrections. metal-hooks calls it at command buffer
  and encoder creation, pipeline creation and bind, the draws of the
  pipelines it recognizes, dispatch, encoder end, present and commit.
- `src/features/metalfx/MetalFXOptions.mm`: the MetalFX Upscaling Types,
  Frame Generation, the Ultra Performance quality, and mode persistence.
  Selection changes reach the renderer through
  `BG3MFXMetalFXSelectionChanged`.
- `src/features/metal-hud/MetalHUD.mm`: the metal-hud feature (requires
  custom-menu): adds the Show Metal HUD checkbox.
- `src/features/max-frame-rate/MaxFrameRate.mm`: the max-frame-rate feature (requires
  custom-menu and metal-hooks): a Snap to Native FPS checkbox between Max
  Frame Rate's tick box (0x53) and slider (0x54), following the tick box.
  Ticked, it wraps the slider's callback to keep the cap on rates the screen
  shows natively (divisors of its native refresh rates, down to 30), and, as a `BG3MFXMetalHooksFilterPresentDuration` filter
  after custom-menu's refresh repair, makes BG3's
  `presentDrawable:afterMinimumDuration:` use 0 at the screen's highest
  rate and 1/rate - half a screen update step below it while the cap is on.
- `src/features/metal-hooks/MetalHooks.mm`: the metal-hooks feature, enabled by the
  features that require it (the hook regressions set its flag); it hooks Metal
  at activation, after the menu and the native patches. Features that require
  it register with its hook points (`MetalHooks.h`) from their install: a
  new-encoder observer, a render-pass observer, a present-duration filter, a render-pipeline descriptor filter, one draw
  replacement and one pipeline substitution (Metal gets another pipeline at
  bind; every part of bg3mfx still sees BG3's). Each point holds up to four observers in a fixed array,
  read without locks; with none registered the cost is one count check.
- `src/common/native/CodePatch.*`: shared in-memory code patching (header-padding branch
  islands, branch range checks, all-or-nothing page protection) and read-only
  pointer writes (vtable entries in `__DATA_CONST`). `BG3MFXHookEntry` hooks
  a function's entry through a 24-byte island that keeps its first
  instruction, for features that call the original.
- `src/features/custom-render-stages/CustomRenderStages.*`: per-view stage lists. It replaces
  `BaseApp::InitFrameStages(view, Span)` in App's vtable (slot 0x2c8), the call
  that adds one stage per code of each pack BG3 passes. Features register a list per view kind
  (Game, Player, Fullscreen, Offscreen) with `BG3MFXSetViewStages`; a kind
  without one gets BG3's calls unchanged. A list is added on the call that
  opens the view's sequence (the First or FullScreen pack) and the view's
  later packs are skipped, without depending on their number or order.
  Registration rejects types the Span overload does not build, a stage before
  a stage its construction looks up, and Game or Player lists without the
  stages `App::InitFrameStages` inserts around. Enabled by the features that
  require it; dependents register from their install, and it patches App's
  vtable at activation only once a list is registered.
  It also lets features override a stage class's `Load`, `Unload`, `Submit` or
  `StartRecording` (`BG3MFXOverrideStageMethod`) by replacing the entry in that
  class's vtable at activation, after checking it against the active build
  (`CustomRenderStages::StageMethods`).
- `src/features/custom-pipeline-bundles/`: the pieces of BG3 pipelines a
  pipeline record (op 0x2b) carries. `PipelineRecord.h` reads and writes a
  record's program, depth-stencil state, stencil reference, rasterizer and
  blend state. `CustomPipelineBundles.*` describes each kind of piece BG3
  made and has BG3 make new ones through its own creating functions:
  `BG3MFXCreateProgram` loads a program from a base `.bshd` through the
  uncached `rf::DataLoader::CreateShader` and swaps in the given stage
  functions (from `BG3MFXFunctionLibrary`, a metallib beside the runtime);
  `BG3MFXGetOrCreateDepthState`, `BG3MFXGetOrCreateBlendState` and
  `BG3MFXGetOrCreateRasterizerState` call `GPUDevice`'s. Entry hooks on
  `DataLoader::CreateShader` and `GPUDevice::CreateDepthState` record
  programs' paths and depth-stencil states' settings; blend and rasterizer
  settings are read from BG3's own copies.
- `src/features/render-thread-optimizations/` filters redundant binds (`BG3MFX_FEATURE_RENDER_THREAD_OPTIMIZATIONS=1`, requires metal-hooks): fragment texture slots and pipelines
  already bound in the encoder are not forwarded to the driver. The rules
  are metal-hooks' (`src/features/metal-hooks/BindFilter.h`), inline in its
  bind hooks; the feature turns them on with
  `BG3MFXMetalHooksFilterRedundantBinds`.
- `src/features/improved-shadows/`: Improved Shadows
  (`BG3MFX_FEATURE_IMPROVED_SHADOWS=1`, requires custom-render-stages,
  custom-pipeline-bundles and metal-hooks; native, since it calls BG3
  functions). `ImprovedShadows.mm` registers the feature and installs three
  parts:
- `src/features/improved-shadows/DuplicateShadowFix.*`: it registers bg3mfx's
  own stage lists with custom-render-stages for the Game, Player and
  Offscreen views: BG3's lists with the second Shadow pack removed, so the sun
  cascades render once per frame.
- `src/features/improved-shadows/ShadowMask.*`: it replaces BG3's sun shadow
  mask shaders, PCSS (Medium, High) and PCF (Low):
  - it uses each pixel's G-buffer normal in place of BG3's per-quad derived
    normal, and keeps the full normal offset (no grazing fade);
  - at the first `CascadedShadowMaskStage::Load` (an override through
    custom-render-stages) it clones BG3's 12 programs with its own fragment
    function (custom-pipeline-bundles) and puts the clones in every shadow mask
    stage's program table; its `Unload` override puts BG3's back first;
  - its `StartRecording` override records GBuffer0's bind at fragment
    texture 6 with BG3's `SetTextureSafe` at the head of the stage's list,
    before the kernel records, only when BG3's recording-enabled flag is set.
    Disabled stages cancel without beginning a list; injecting a bind there
    would leave it queued across frames and could replay a retired texture
    when the stage becomes enabled again. With no G-buffer normal (Bink videos),
    `SetTextureSafe` binds BG3's transparent default texture, and the
    shader drops the normal offset for that frame.

- `src/features/improved-shadows/PointLightShadowFix.*`: point lights no
  longer throw straight-edged black wedges from their own shadow faces. BG3
  draws each tetrahedron face over half the light's tile without the clip
  distances that keep it to its triangle. Through metal-hooks' draw
  replacement, shadow caster draws whose `_PerCamera` (fragment buffer 11) has
  `g_TetrahedronFaceIndex` 0-3 are drawn with the viewport moved into a region
  of their own (at half resolution when the tile fills the target), and the
  next atlas `LinearizeDepth` uses a clone that reads each texel from its
  face's region. Pending tile coordinates hold weak source-texture and
  command-buffer identities, plus the buffer's recording generation. Only a
  matching atlas source in that recording consumes them. Missing constants,
  incompatible casters and rejected composites invalidate the pending sequence;
  driver recycling cannot match a previous recording at the same address.
- `src/features/improved-display/`: Improved Display (`BG3MFX_FEATURE_IMPROVED_DISPLAY=1`,
  requires metal-hooks and custom-menu; native). A Color Mode combo
  (Improved SDR, Vivid SDR, Improved HDR, Vivid HDR; saved; before a
  choice, Improved HDR where the screen reports any potential headroom)
  chooses BG3's SDR path or its HDR grading, at SDR's saturation or (Vivid)
  BG3's HDR saturation; Max Nits is dimmed. It replaces BG3's
  Windows-style PQ HDR with macOS EDR and ignores the launcher's HDR option.
  `ImprovedDisplay.mm` replaces `LSMTLView`'s init and `updateHDRState:` so
  the drawable is always RGBA16Float, extended-linear BT.2020, and BG3 takes
  its HDR path in Improved HDR and its SDR path in Improved SDR. Entry hooks
  on `ampas::init_TsParams` (Improved HDR: mid grey at SDR's level, held at
  3 nits or more, and a `maxNits` that puts the display LUT's peak at 100 nits
  × the screen's current headroom, from a table measured on BG3's LUT and
  paper white read from `GraphicSettings`) and
  `ls::GameRenderView::Update` (it sets the view's state-changed flag when
  the headroom or mode changes, so BG3 rebuilds its display LUT). Through
  metal-hooks it turns BGR10A2 attachments, and the composites' and soft
  cursor's RGB10A2 ones (the launcher's HDR option), into RGBA16Float, replaces
  `CombineUI_HDR` and `CombineUINo_UI_HDR` (PQ to extended linear, partly
  covered UI blended as BG3's SDR composite does) and `CombineUI` and
  `CombineUI_NoUI` (BG3's SDR composite, decoded as sRGB BT.709) with
  `ImprovedDisplayShader.h`'s (Improved HDR also scales chroma to SDR's),
  and substitutes variants that apply BG3's HDR saturation (Vivid SDR and HDR),
  compress into sRGB on screens without P3 and roll highlights off into the
  headroom where BG3's LUT would clamp them.
  One patched instruction starts BG3's HDR calibration at its paper white and
  contrast phase, skipping the peak luminance page.
- `src/features/power-mode/`: Power Mode (`BG3MFX_FEATURE_POWER_MODE=1`,
  requires custom-menu; native). `JobSystem.*` replaces BG3's job scheduling,
  worker loop and waits, and `PowerMode.mm` its frame limiter
  (`GameClock::CapFrame`, the server tick and client frame cap), so idle threads
  sleep instead of spinning. The Power Mode combo in Gameplay options sets which
  threads `ThreadPriorities.*` puts at low priority. `OpenDoor`'s first
  instructions move into the worker loop's code, which no longer runs.
- `src/features/reduce-locking/UniformSlices.*`: Reduced Locking
  (experimental;
  `BG3MFX_FEATURE_REDUCE_LOCKING=1`). `BindMaterialParameters` and
  `SetupEngineParameters` take their uniform allocations from a per-thread
  slice reserved through BG3's own `MetalRenderer` lock; a hook on
  `BeginFrame`'s reset retires the slices.
- `src/features/new-character-crash-fix/NewCharacterCrashFix.*`: Character Creation Crash Fix (experimental;
  `BG3MFX_FEATURE_NEW_CHARACTER_CRASH_FIX=1`, requires metal-hooks). From
  metal-hooks' new-encoder hook point it binds a zero-filled,
  untracked stand-in at compute buffer indices 1 and 6 and fragment index 1 on
  each new encoder, so a clustered-lighting pass that BG3 dispatches without
  `ClusterInfoBuffer` reads no lights instead of faulting the GPU.
- `src/features/scripting-engine-improvements/ScriptingEngineImprovements.*`: Scripting
  Engine Improvements (`BG3MFX_FEATURE_SCRIPTING_ENGINE_IMPROVEMENTS=1`; native). An entry
  hook on `lua_gc` answers BG3's manual collection steps with "cycle finished" while a
  Lua state is between cycles and has grown by less than 512 KB, instead of starting
  another cycle at once. Lua's error handling uses `_setjmp`/`_longjmp`, avoiding two
  system calls per protected call.
- `src/features/script-fixes/ScriptFixes.*`: Script Fixes
  (`BG3MFX_FEATURE_SCRIPT_FIXES=1`; native). Entry hooks on Lua's `lua_load`
  and on `ls::FileReader`'s constructor patch BG3's Thoth condition helpers,
  its condition preprocessor, 90 Anubis NPC behaviours and one AI archetype as
  the game reads them.
  A file from the table is edited only if its SHA-256 is the shipped file's;
  any other file, or a mod's replacement, loads unchanged. Scripts get a
  patched copy; archetypes are patched in place with same-length edits (a
  packaged file's shared copy is recognized once patched).
- `src/features/animation-optimizations/AnimationOptimizations.*`,
  `GrannyKernels.h`: bit-exact NEON replacements for hot functions of BG3's
  unoptimized (-O0) Granny animation runtime: four Granny function pointers
  (matrix products and world/composite transforms) are swapped, and composite
  transforms, quaternion-to-matrix and normalization, spline sampling, knot
  searches and three curve decoders are entry-patched
  (`BG3MFX_FEATURE_ANIMATION_OPTIMIZATIONS=1`).
- `src/features/ssao-blur-fix/SSAOBlurFix.*`: SSAO's horizontal blur pass
  blurs horizontally again (`BG3MFX_FEATURE_SSAO_BLUR_FIX=1`, set by the
  player launcher). Patches the unified-memory branch of
  `CompareSetAndBindConstantBuffer<PPSAO_Blur::blur>` to record op 0x07 with
  the ring slot it just wrote, through the `SSAOBlur` island, instead of op
  0x08, whose replay binds the frame's last write for both passes.
- `src/features/metalfx/ultra-performance/UltraPerformance.*`: the Ultra
  Performance (4) Upscaling Quality, MetalFX Temporal only, with or without
  Frame Generation; installed by metalfx. BG3 reads a table of four render
  scales (`0x107872d40`: 1.3, 1.5, 1.7, 2.0) inline in `RenderFrame::Resize`,
  `BaseApp::InitAPI` and `PostProcessStep_FSR::ExecuteWTKernel`, after
  `cmp quality, #3` sends higher qualities to 1.0. Those comparisons become 4
  and the table loads go through a pointer in the `RenderScale` island, to a
  table in the runtime whose entry 4 is the device's largest MetalFX Temporal
  input scale less 1/300 (2.99 on the M5 Pro, BG3's truncated render size
  keeping the ratio within the scaler's limit) while Temporal is selected and
  working, and 1.0 otherwise. BG3 then sizes its own render targets, 72 jitter
  phases and a plain Temporal scaler need no further patches.
- Header-padding islands: Temporal jitter `0x000`–`0x0c0`, Lua error jumps `0x700`, uniform
  slices `0xa00`, render scale `0xa40`, SSAO blur `0xac0`, custom pipeline bundles `0xad8`, improved display `0xb08`, script fixes `0xb38`, CAS rendering `0xb68`, Lua garbage collection `0xb80` (offsets from
  `0x100004000`). Each install checks its range is still zero.
- `src/features/metal-hooks/MetalHooks.mm`: Metal hooks; `src/features/metalfx/renderer/MetalFXRenderer.mm`: exact texture
  association and pass replacement.
- `src/features/metalfx/spatial-upscaling/SpatialUpscaler.*` and `src/features/metalfx/temporal-upscaling/TemporalUpscaler.*`: BG3-specific inputs,
  conversions, and destinations for each scaler.
- `src/common/gpu/MetalFXPipeline.*`: backend MetalFX scaler setup and encoding.
- `src/common/gpu/GPUResources.*`: texture pools and the reusable Metal 4 submission bridge.
- `src/features/metalfx/frame-generation/FrameInterpolation.*`: frame interpolation, stand-in drawables, and the
  presentation worker.
- `tests/features/`, `tests/common/`, and `tests/integration/`: synthetic Metal pixel and hook regressions.
- `tools/launch/bg3mfx.py`: guarded, bundle-preserving development launch.

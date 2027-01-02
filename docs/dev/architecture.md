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
on. Other views, such as the inventory, keep BG3's TAA.

## Renderer flow

The [Metal 4 renderer](../../src/features/metal4-renderer/README.md) draws every
frame. BG3's workers record command lists as in the stock game. The renderer encodes
each list into Metal 4 command buffers on a worker, and the render thread commits
them in BG3's order to one Metal 4 queue. BG3's own Metal 3 queue, and that of its
texture streaming library Granite, are replaced by stand-ins that encode to the same
queue. Dependencies come from a table (`Waits.h`) generated from BG3's executable and
shaders. Its README describes the parts, the rules and the measurements.

Features depend on the renderer, never the other way around. They register through
`Renderer.h`: other versions of BG3's pipelines, changes to single draws, what MetalFX
should do, and a function that puts back what they changed in BG3.

### MetalFX

`metalfx/Passes.h` recognizes BG3's passes by shader name as their lists are encoded.
`metalfx/Encoding.h` then follows the main view's image from TAA through bloom, color
grading and tone mapping. It does the following on the renderer's queue:

- **Spatial** scales BG3's linear HDR scene color, after bloom and color grading and
  before `FSR_Tonemap`. Tone mapping and UI composition stay BG3's. It needs only the
  color image, so it works with TAA, SMAA or no anti-aliasing.
- **Temporal** takes scene color, depth, motion, camera constants and jitter at BG3's
  TAA pass, whose draw becomes a copy. The scaler gets the final HDR color with those
  inputs.
- `FSR_Tonemap`, FSR and RCAS are skipped while a scaler is on. Off and FSR keep BG3's
  own passes.

`TemporalJitter.mm` (metalfx) substitutes Halton (2,3) samples at three guarded native
loads: projection, camera constants, and velocity history. Temporal uses 14/18/24/32
phases for Ultra Quality/Quality/Balanced/Performance, and ceil(8 / area) phases
(8-128) for Ultra Performance. A frame-local choice keeps all three consumers
consistent during settings changes. BG3's previous projection and jitter storage
remains responsible for motion compensation; the shared eight-sample table is
unchanged for other views and modes. BG3's sample displacement becomes MetalFX's image
displacement by negating X; Y keeps the native Y-up sign. The motion scale is −1, −1
and depth is reversed.

MetalFX never frees some Temporal scalers: on macOS 27.0.1, one whose output is 1512
pixels tall or less keeps a thread and about 28 MB, or about 200 MB after encoding.
Creating one per frame while a window is resized hung BG3 (October 13).

### Frame Generation

The "MetalFX Frame Generation" checkbox (item `0x7f02`) sits right below VSync and
requires it on (combo 82: 0 Off, 1 Double, 2 Triple; manager +0x88/+0x89, live settings
+0x28/+0x29). `MetalFXOptions.mm` dims it while VSync is Off, and choosing Off while it
is ticked snaps back to the last Double or Triple. It appears only on supported
devices, is saved as `BG3MFXFrameGenerationEnabled`, and combines with every Upscaling
Type. Startup migrates earlier settings: Upscaling Type values 4 (Temporal + Frame
Generation) and 5 (Spatial + Frame Generation) become Temporal or Spatial with the
checkbox set, and the older Temporal-only checkbox carries over.

`metalfx/Presenter.h` presents. While the checkbox is on, `CAMetalLayer nextDrawable`
gives BG3 stand-in drawables. The renderer composes the UI over the generated image as
well as the real one. Right after the frame's commit, the render thread takes real
drawables, copies both images to them on the renderer's queue, and presents them with
minimum durations half a frame apart. When no drawable is free, the render thread waits
for one, as it does without Frame Generation.

### Presenting

`Pacing.h` decides how long an image stays on screen. A Max Frame Rate that the screen
shows evenly, or any with Snap to Native FPS, is paced by the screen's own steps. Other
frames use BG3's 1/(refresh rate + 1), with the screen's real rate in place of the one
in BG3's settings, which in a borderless window can be fullscreen's.

## Failure

No failure closes BG3: the player may have unsaved progress. Each turns off
what failed and shows one notice on the main run loop (`BG3MFXFail` in
`common/Notice.mm`).

- Any error of the Metal 4 renderer, MetalFX and Frame Generation included, gives BG3
  its own Metal 3 renderer back between two frames, until the next launch. Every
  feature that requires the renderer lets go first, through the release function it
  registered. Features that don't need it go on. Nothing is upscaled then: the game
  runs at full resolution.
- Native menu problems leave BG3's own options working and show one notice.
- A feature that can't be installed is skipped, with the features that require it, and
  the others install.

`libBG3MetalFX.dylib` is the one runtime, with no diagnostics. The tests include its
source files and define `BG3MFX_METAL4_TEST` where the renderer needs stand-ins for
BG3's functions. Temporary diagnostics may be added while developing a feature and are
removed before it is committed. `tools/launch/bg3mfx.py` supports only inspection and
launch-time injection; it does not alter the app bundle.

## Repository layout

- `src/features/<feature>/`: feature implementations and a README describing
  behavior, integration, measured results, and validation limits.
  `src/features/root/` installs the others.
- `src/common/`: the feature interface (`Feature.h`), failure reporting
  (`Notice.h`) and the screen's timing (`ScreenTiming.h`).
- `src/common/native/`: shared guarded code patching and the supported-build manifest (`SupportedBuild.h`, one `builds/<version>.h` per supported build).
- `src/features/metal4-renderer/`: the renderer that the graphics features build on.
  `Renderer.h` is its interface for them; it includes no feature's header.
- Standalone probes and analysis programs live under `tools/probes/` and
  `tools/analysis/`.
- `src/launcher/` and `packaging/homebrew/`: the player launcher and formula.
  `src/launcher/Icon.m` draws BG3MFX.app's icon at build time
  (`build/bin/BG3MFX.icns`, installed to `share/bg3mfx/`); `install-app` copies
  it into the app. Each start corrects the version in the app's `Info.plist`, which
  `brew upgrade` can't write to.
- `tests/`: feature, common, integration, and launcher checks. Python package
  markers keep recursive discovery working with `make test-python`.
- `tools/launch/`, `tools/reference/`, `tools/release/`, and `tools/build/`: development
  launch, licensed-reference downloads, release maintenance, and scoped cleanup.
- `build/bin/`: disposable compiled launchers, libraries, tests, and probes.
- `build/evidence/<date>-<experiment>/`: retained captures, traces, and pixel-test
  images.
- `build/analysis/baseline/`: retained unmodded-game baseline evidence.
- Other `build/` paths (`build/profiling/`, downloaded references) are local
  only; `make clean` never removes them. Never place game assets in tracked folders.

Use source-root include paths (for example `common/native/CodePatch.h`) with
`-Isrc`. The renderer's `Frame.mm` is C++20 and built on its own, without static
destructors; everything else is C++17.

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
whose own check asks for it, together with everything it requires or wants, and
installs them in dependency order. Every feature installs before any
activates, so a provider (custom-render-stages) patches BG3 only once its
dependents have registered with it. A feature that patches the executable
installs only on the supported build, and a skipped feature skips its
dependents, each reporting why through `BG3MFXFail`. The player launcher sets every player-facing feature; a player can set one to 0 to
turn it off. `tools/launch/bg3mfx.py` sets only the
features named with `--feature`, so a live test exercises one at a time.
`BG3MFX_FEATURE_METALFX` covers MetalFX Spatial, Temporal (with its jitter
hooks and Ultra Performance) and Frame Generation. No
feature enables itself. The Video menu is patched
only for a feature that adds options to it.

- `src/features/root/Root.mm`: the root feature. Its constructor runs last in
  the image (the Makefile links it last), checks the executable's UUID once,
  and resolves, installs and activates the registered features.
- `src/features/custom-menu/CustomMenu.*`: the custom-menu feature, enabled
  by the features that add options. `CustomMenu.h` is its API: built
  callbacks, an ApplyCombo wrapper chain, and item calls on BG3's ABI
  (tick boxes, sliders and combos). It
  patches the Video and Gameplay options managers' Init, and the Video one's
  ApplyCombo, at activation, after those features have installed.
- `src/features/custom-menu/FullscreenFit.*`: part of custom-menu: gives BG3's
  Borderless (macOS full screen) window a frame below the notch, where its
  bottom was off screen, with the shape of the chosen resolution, which was
  stretched; the rest is black. Keeps the cursor inside that frame, and out
  of the black above notch-area's 16:10 picture.
- `src/features/custom-menu/ComboSelection.*`: part of custom-menu: keeps
  BG3's choice in an options drop-down whose list is filled anew (Resolution
  after another Aspect Ratio), which the UI otherwise cleared.
- `src/features/custom-menu/AspectRatios.*`: part of custom-menu: merges the
  Aspect Ratio option's ratios of the display's native shape into one, "Native".
- `src/common/ScreenTiming.*`: the game window's screen timing from
  `NSScreen` (shortest and longest intervals, step), read on the main thread
  and copied for any thread; used by the renderer and max-frame-rate.
- `src/features/custom-menu/RenderViewFocus.*`: part of custom-menu. It keeps
  BG3's render view first responder across `BindSurface`, so the Video options
  respond to the first click after a fullscreen settings change.
- `src/features/metal4-renderer/`: the metal4-renderer feature. `Install.mm` registers
  it, `Renderer.h` is what features use, `Shaders.mm` hooks pipeline creation, and
  `Frame.mm` with the headers it includes encodes and commits the frames. The
  [README](../../src/features/metal4-renderer/README.md#implementation) lists every file.
- `src/features/metal4-renderer/metalfx/`: `Passes.h` (scene tracking), `Encoding.h`
  (scalers, interpolator, composition) and `Presenter.h` (Frame Generation's images).
- `src/features/metalfx/MetalFX.mm`: the metalfx feature (native; requires
  custom-menu, wants metal4-renderer), the only feature under `metalfx/`. Its
  install puts in Temporal's jitter, Ultra Performance (optional), CAS sharpening
  (optional) and the options.
- `src/features/metalfx/temporal-upscaling/TemporalJitter.*`: part of
  metalfx: Temporal's jitter, guarded sample selection and ARM64
  preservation. If it cannot install it shows "MetalFX could not start" and
  MetalFX stays off.
- `src/features/improved-draw-distance/ImprovedDrawDistance.*`: raises the distance at which
  BG3's size cull reaches full strength from 50 m to 100 m, so small props and
  their shadows stay drawn about twice as far
  (`BG3MFX_FEATURE_IMPROVED_DRAW_DISTANCE=1`, set by the player launcher). Patches the two sites in
  `ls::GlobalSwitches::Reset` that write it (+0x80/+0x84/+0x88).
- `src/features/larger-texture-cache/LargerTextureCache.*`: multiplies the size of
  Granite's texture tile cache, so that it follows the Mac's recommended GPU memory
  (`BG3MFX_FEATURE_LARGER_TEXTURE_CACHE=1`, set by the player launcher). Patches the one load in
  `vt::GraniteManager::GetOrCreateGpuCache` that passes the size to Granite. Independent of
  the Metal 4 renderer.
- `src/features/faster-texture-streaming/FasterTextureStreaming.*`: 128 texture tiles decoded at once
  instead of 64 (`BG3MFX_FEATURE_FASTER_TEXTURE_STREAMING=1`, set by the player launcher). Patches
  Granite's `ContextImplementation::Initialize`. Independent of the Metal 4 renderer.
- `src/features/reduce-dialog-pop-in/ReduceDialogPopIn.*`: keeps the sharpest textures of the
  party and nearby characters loaded (`BG3MFX_FEATURE_REDUCE_DIALOG_POP_IN=1`, set by the player
  launcher). Hooks `UpdateCharacterVisual`, `vt::GraniteManager::UpdateSystem` and
  `ls::TextureCache::CalculateTextureLOD`. Independent of the
  Metal 4 renderer.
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
  scales those bounds for BG3's CAS dispatch.
- `src/features/metalfx/MetalFXOptions.mm`: the MetalFX Upscaling Types,
  Frame Generation, the Ultra Performance quality, and mode persistence.
  The renderer reads the choices through `BG3MFXRendererUseMetalFX`.
- `src/features/metal-hud/MetalHUD.mm`: the metal-hud feature (requires
  custom-menu): adds the Show Metal HUD checkbox.
- `src/features/notch-area/NotchArea.mm`: the notch-area feature (requires
  custom-menu): on a MacBook's own display, Borderless and Fullscreen get a window over
  the whole screen instead of macOS full screen: over the strip beside the notch for a
  resolution with the shape of the panel, with black there for 16:10. Entry hooks on
  `ui::NoesisUIManager::Render` and `Noesis::View::Update` move the UI that the notch
  would hide, listed in `CoveredElements.h`, below it.
- `src/features/notch-area/GameSpace.*`: part of notch-area: gives that window a Mission
  Control space of its own, that of a black window in native full screen behind it.
- `src/features/max-frame-rate/MaxFrameRate.mm`: the max-frame-rate feature (requires
  custom-menu and metal4-renderer): a Snap to Native FPS checkbox between Max
  Frame Rate's tick box (0x53) and slider (0x54), following the tick box.
  Ticked, it wraps the slider's callback to keep the cap on rates the screen
  shows natively (divisors of its native refresh rates, down to 30). The renderer
  paces to it (`Pacing.h`).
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
  A list can only leave out some of BG3's stages.
  Registration rejects types the Span overload does not build, a stage before
  a stage its construction looks up, and Game or Player lists without the
  stages `App::InitFrameStages` inserts around. Enabled by the features that
  require it; dependents register from their install, and it patches App's
  vtable at activation only once a list is registered.
  It also lets features override a stage class's `Load`, `Unload`, `Submit` or
  `StartRecording` (`BG3MFXOverrideStageMethod`) by replacing the entry in that
  class's vtable at activation, after checking it against the active build
  (`CustomRenderStages::StageMethods`).
- `src/features/metal4-renderer/pipeline-bundles/`: the pieces of BG3 pipelines a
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
- `src/features/improved-shadows/`: Improved Shadows
  (`BG3MFX_FEATURE_IMPROVED_SHADOWS=1`, requires custom-render-stages
  and metal4-renderer; native, since it calls BG3
  functions). `ImprovedShadows.mm` registers the feature and installs four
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
    function (pipeline bundles) and puts the clones in every shadow mask
    stage's program table; its `Unload` override puts BG3's back first;
  - its `StartRecording` override records GBuffer0's bind at fragment
    texture 6 with BG3's `SetTextureSafe` at the head of the stage's list,
    before the kernel records, only when BG3's recording-enabled flag is set.
    Disabled stages cancel without beginning a list; injecting a bind there
    would leave it queued across frames and could replay a retired texture
    when the stage becomes enabled again. With no G-buffer normal (Bink videos),
    `SetTextureSafe` binds BG3's transparent default texture, and the
    shader drops the normal offset for that frame.

- `src/features/improved-shadows/ShadowCulling.*`, `ShadowReach.h`: wraps
  `ls::ShadowCullStage`'s job through its vtable entry. Before BG3 culls a sun
  shadow map it replaces the map's planes by the outline, along the light, of what
  the camera can see of the map's box above the terrain. The floor comes from the
  heights of the scene's `ls::Terrain`s, read in the same frame under the scene's
  lock. Terrain that is fading, hidden or throws no shadow does not count, and
  BG3's planes stay when no single terrain lies under the whole view.
- `src/features/improved-shadows/PointLightShadowFix.*`: point lights no
  longer throw straight-edged black wedges from their own shadow faces. BG3
  draws each tetrahedron face over half the light's tile without the clip
  distances that keep it to its triangle. Through the renderer's changes to
  single draws, shadow caster draws whose `_PerCamera` (fragment buffer 11) has
  `g_TetrahedronFaceIndex` 0-3 are drawn with the viewport moved into a region
  of their own (at half resolution when the tile fills the target), and the
  next atlas `LinearizeDepth` of the same list uses a version that reads each texel
  from its face's region.
- `src/features/improved-display/`: Improved Display (`BG3MFX_FEATURE_IMPROVED_DISPLAY=1`,
  requires metal4-renderer and custom-menu; native). A Color Mode combo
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
  the headroom or mode changes, so BG3 rebuilds its display LUT). It gives the renderer
  versions of the pipelines that draw to BG3's drawable, for RGBA16Float: `CombineUI_HDR`
  and `CombineUINo_UI_HDR` (PQ to extended linear, partly covered UI blended as BG3's
  SDR composite does) and `CombineUI` and `CombineUI_NoUI` (BG3's SDR composite, decoded
  as sRGB BT.709) use `ImprovedDisplayShader.h`'s functions, one version for each
  saturation, sRGB compression on screens without P3, and highlight roll-off into the
  headroom where BG3's LUT would clamp.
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
  player launcher; requires metal4-renderer). Patches the unified-memory branch of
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
  slices `0xa00`, render scale `0xa40`, SSAO blur `0xac0`, custom pipeline bundles `0xad8`, improved display `0xb08`, script fixes `0xb38`, CAS rendering `0xb68`, Lua garbage collection `0xb80`, larger texture cache `0xb98`, reduce dialog pop-in `0xbb0` (offsets from
  `0x100004000`). Each install checks its range is still zero.
- `tests/features/`, `tests/common/`, and `tests/integration/`: synthetic checks of each feature and of the renderer.
- `tools/launch/bg3mfx.py`: guarded, bundle-preserving development launch.

# MetalFX

Technical name: `metalfx`.

Opt-in with `BG3MFX_FEATURE_METALFX=1` (the `bg3mfx` launcher sets it).
Requires custom-menu and a supported ARM64 executable. It also turns on the
[Metal 4 renderer](../metal4-renderer/README.md), which does the GPU work.

## Behavior

Adds the MetalFX options to Options → Video:

- **MetalFX Spatial** and **MetalFX Temporal**, two more Upscaling Types.
- **Ultra Performance**, an Upscaling Quality offered with Temporal that renders
  at the largest scale the device's Temporal scaler accepts (1/9 of the pixels
  on the M5 Pro).
- BG3's **CAS** tick box and sharpness slider, kept available with MetalFX
  Spatial and Temporal.
- **MetalFX Frame Generation**, a checkbox shown on devices that support it. It requires BG3's VSync (Double or
  Triple Buffering): it is dimmed while VSync is Off, and choosing VSync Off while
  it is ticked snaps back to the previous setting.

The parts:

- [Spatial upscaling](spatial-upscaling/README.md)
- [Temporal upscaling](temporal-upscaling/README.md), with its jitter
- [Ultra Performance](ultra-performance/README.md)
- [CAS sharpening](cas-sharpening/README.md), BG3's sharpener with MetalFX
- [Frame generation](frame-generation/README.md)

After an error of the renderer nothing is upscaled or generated until the next
launch: the game runs at full resolution. The saved choices stay.

## Implementation

[`MetalFX.mm`](MetalFX.mm) registers the feature, the only one in this
folder. Its install puts in each part, in order:

1. Temporal's native jitter ([`TemporalJitter.mm`](temporal-upscaling/TemporalJitter.mm)).
   If it cannot install, the player sees "MetalFX could not start" and MetalFX
   stays off.
2. Ultra Performance ([`UltraPerformance.mm`](ultra-performance/UltraPerformance.mm)),
   optional: if it cannot install, metalfx reports it through `BG3MFXFail` and
   carries on without Ultra Performance.
3. CAS sharpening ([`CASSharpening.mm`](cas-sharpening/CASSharpening.mm)),
   optional like Ultra Performance: without it CAS stays off with MetalFX.
4. The options, registered with custom-menu and with the renderer.

metalfx *wants* the renderer rather than requiring it: a saved MetalFX type runs
on BG3's FSR setup, so when the renderer can't start, this feature still has to
tell BG3 that upscaling is off.

[`MetalFXOptions.mm`](MetalFXOptions.mm) holds the options. BG3's settings
code accepts only Off and FSR, so a MetalFX type runs BG3's FSR setup for its
quality and render resolution. The MetalFX type itself is tracked separately.
Saved choices are restored before BG3's first frame, and earlier preference keys
migrated. While Temporal or Frame Generation is on, the options also do two things:

- select TAA and dim Anti-Aliasing, restoring the player's choice afterwards;
- dim Upscaling Sharpness, which only FSR uses.

The options give the renderer three functions (`BG3MFXRendererUseMetalFX` in
[`Renderer.h`](../metal4-renderer/Renderer.h)): which scaler to run, whether to
generate frames, and one that publishes saved settings before a frame.

The GPU work is in the renderer's
[`metalfx/`](../metal4-renderer/metalfx/) folder. It follows the main view's
image from BG3's TAA pass through post-processing, runs the scaler in place of
FSR and RCAS, skips FSR_Tonemap, and generates and presents images. A frame that
does not fit is an error of the renderer.

## Improvement

See each part's README for what was measured and how. With the renderer's test
build (December 26, 2026, M5 Pro, 1728×1080 to 3456×2160, still camera) the images
matched those of BG3MFX's earlier Metal 3 version in about 40 comparisons.

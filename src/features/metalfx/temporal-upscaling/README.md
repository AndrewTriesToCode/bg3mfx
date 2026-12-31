# MetalFX Temporal Upscaling

Part of the [metalfx](../README.md) feature (`BG3MFX_FEATURE_METALFX`). Its native
jitter (`TemporalJitter.mm`) is the first part metalfx's install puts in.

Adds the “MetalFX Temporal” choice to BG3's Upscaling Type menu. It is user-selected and
defaults to BG3's native Off setting. Temporal replaces the TAA result used by
the upscaled scene, disables the separate anti-aliasing control while selected,
and uses BG3's depth, motion, camera, and post-processing inputs. Native and
auxiliary views retain BG3's TAA. Upscaled scenes use quality-dependent
14/18/24/32-phase Halton jitter, and Ultra Performance
([Ultra Performance](../ultra-performance/README.md)) ceil(8 × scale²) phases
(8–128) for its render scale;
other views keep the native eight-phase table.
BG3's `FSR_Tonemap` draw is skipped as for
[Spatial](../spatial-upscaling/README.md). The scaler runs on the renderer's one
Metal 4 queue, in the frame's order.

[`TemporalJitter.mm`](TemporalJitter.mm) and [`TemporalJitter.S`](TemporalJitter.S)
are the jitter. The scaler's inputs and encoding are in the renderer's
[`Passes.h` and `Encoding.h`](../../metal4-renderer/metalfx/), and the menu and
saved choice in [`MetalFXOptions.mm`](../MetalFXOptions.mm).

There is no isolated Temporal-versus-native performance result. At 3840×2160
output on an M5 Pro MacBook, the scaler itself measured about 3.1 ms with GPU
profiling; that is a cost, not a net improvement over a matched baseline. Analytic 1.5×/2× static and moving tests measured 78–88% less reconstruction
error than bilinear after the jitter-sign correction; these are offscreen image
quality results, not live performance measurements. The
user confirmed corrected jitter was clearly better and stable in a saved-camera
and slow-motion test, then reported that the longer quality-dependent sequence
looks good in the tested scene. That does not cover every scene or material;
full Metal shader validation still reports invalid threadgroup loads in Apple's
private `BBRNetAnisoGaussian` kernel. See [architecture](../../../../docs/dev/architecture.md).

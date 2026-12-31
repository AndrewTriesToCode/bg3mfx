# Larger Texture Cache

Technical name: `larger-texture-cache`.

Opt-in with `BG3MFX_FEATURE_LARGER_TEXTURE_CACHE=1` (the `bg3mfx` launcher sets
it), for the supported BG3 builds. It lets BG3 keep more of its streamed
textures in memory on Macs with more of it. It does not need the Metal 4
renderer.

## Behavior

BG3 streams most material textures, characters' included, in small tiles through
a fixed GPU cache. When the cache is full, the tiles unused for longest are
dropped, and must be read and decoded again when they are next seen. BG3 picks
the cache's size from Texture Quality and stops at 2 GiB on every Mac.

With this feature the size at the highest quality is an eighth of the memory
that macOS recommends for the GPU, but never less than BG3's own 2 GiB and never
more than 8 GiB. The other qualities grow by the same factor:

| Recommended GPU memory | Factor | Highest quality | Next | Next | Lowest |
|---|---|---|---|---|---|
| up to 16 GiB | 1 (unchanged) | 2 GiB | 1 GiB | 640 MiB | 384 MiB |
| 24 GiB | 1.5 | 3 GiB | 1.5 GiB | 960 MiB | 576 MiB |
| 51.84 GiB (M5 Pro, 64 GB) | 3.24 | 6.48 GiB | 3.24 GiB | 2.02 GiB | 1.21 GiB |
| 64 GiB and more | 4 | 8 GiB | 4 GiB | 2.5 GiB | 1.5 GiB |

These are BG3's sizes on a Mac with enough memory for each quality; with less, BG3
picks a smaller one itself. Granite rounds up to whole layers of about 0.3 GiB.
The memory is used for as long as the game runs.

## Implementation

`vt::GraniteManager::Init` and `OnGraphicsSettingsChange` pick the size and keep
it at +0xdf0, in 32 bits. `GetOrCreateGpuCache` is the only place that hands it
to Granite, as a 64-bit argument. That one load goes to a 24-byte island, which
runs it and multiplies the result by the factor, in 1/256ths. BG3's own choice and
its check for a changed setting stay as they are. Changing Texture Quality in the
game still rebuilds the cache, as it does without the feature.

Limits read from the executable and shaders:

- Granite makes one BC3 array texture and adds layers until the size is reached.
  A lookup table entry has 7 bits for the layer and 10 each for the tile's column
  and row, and the material shaders read the same bits. So 128 layers fit; 8 GiB
  needs 28.
- The arrays that track tiles are indexed with 32 bits. The work for each frame
  that was read does not grow with the cache's size.

Implementation is in [`LargerTextureCache.mm`](LargerTextureCache.mm), with the
sizes and the island's code in [`LargerTextureCache.h`](LargerTextureCache.h).
The addresses are in [`SupportedBuild.h`](../../common/native/SupportedBuild.h).

## Improvement

No speed or pop-in difference is measured. In the game on December 31, 2026 (M5 Pro,
64 GB, highest quality), the cache had room for 268,488 tiles. BG3's own 2 GiB has room
for 83,055.

It can only help with textures that were shown before and dropped since, such as
when returning to an area. It does not load a texture any sooner the first time,
so it should not change most pop-in by itself. It does give
[Reduce Dialog Pop-in](../reduce-dialog-pop-in/README.md), which may fill a third of the
cache, room for more characters. More is in the texture notes of the
[rendering plan](../../../docs/dev/rendering-plan.md).

The test checks the sizes, the layer limit and the patch's instructions, all
synthetic. Metal on the M5 Pro also made an array texture of this shape with 28
layers (8.73 GiB), in a separate check.

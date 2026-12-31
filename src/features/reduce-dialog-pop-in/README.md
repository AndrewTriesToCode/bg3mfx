# Reduce Dialog Pop-in

Technical name: `reduce-dialog-pop-in`.

Opt-in with `BG3MFX_FEATURE_REDUCE_DIALOG_POP_IN=1` (the `bg3mfx` launcher sets it),
for the supported BG3 builds. It stops the clothes, armor and faces of the party and of
characters near it from sharpening in view when a dialogue starts or the camera comes
close, by loading their sharpest textures ahead of time and keeping them loaded. It does
not need the Metal 4 renderer.

## Behavior

BG3 keeps a character's textures in two pools, and this feature covers both.

**Streamed textures** (most color, surface detail and material layers) load in small tiles, a
sharp one only once it is needed on screen. With this feature BG3 also loads, in this order:

1. every party member's textures, one level below the sharpest;
2. the sharpest level for each of them;
3. other characters' textures from the nearest, at the sharpest level or else one below.

All of that takes at most a third of BG3's texture cache, so it follows Texture Quality
and [Larger Texture Cache](../larger-texture-cache/README.md). Calculated, at 12 textures
a character (a guess) of average size: 2 characters at the sharpest level with 2 GiB, or 9
with 6.5 GiB. At the lowest Texture Quality, where BG3 never shows the sharpest level, the
next one counts as the sharpest.

A character counts once it has been around for 3 s, so that nothing is added to a loading
screen, and is forgotten 5 s after BG3 last updated it. Only decoding slots that the screen
leaves free are used.

**Ordinary textures** (much of faces and bodies, and the masks of clothes and armor) have four
levels, which BG3 chooses by the distance to the camera. With this feature it always chooses the
sharpest for the party and the 8 characters nearest to it. BG3's own limit for these textures
still applies: over it, nothing is made sharper.

Not covered: people in a dialogue who were not nearby before it, the detail of meshes, and
the background of a dialogue: its props, terrain and textures.

## Implementation

Three functions are hooked at their entry:

- `UpdateCharacterVisual`, which `ecl::CharacterManager::Update` calls for each active
  character on the game thread. After BG3's own work it notes the character's position and
  whether it is in the party. One character a frame, each every 2 s, has its textures read:
  the walk of BG3's own `CollectVirtualTextureResourceIds`, then where each lies in its
  Granite tile set.
- `vt::GraniteManager::UpdateSystem`, which a job on one of BG3's worker threads runs once a
  frame through the vtable (`EndFrame` calls it only if none has). Every half second it chooses
  whom to keep. Each frame it looks at some of the tiles with Granite's `IsTileResident`, which also
  marks a loaded tile as used, and asks for up to 80 missing ones with `MakeTileResident`. A tile
  that does not come after 360 requests is left out. In one scene that was 83 of 21,064, all in two textures of
  characters outside the party. Each had a layer whose data BG3's tile set index gives to a
  second texture as well; no tile without one was stuck, but about half of the similar tiles
  beside them did load. Presumably Granite counts the shared layer as loaded for only one of
  the two; that has not been traced.
- `ls::TextureCache::CalculateTextureLOD`, with which `ls::TextureCullStage` chooses the level of an
  object's ordinary textures. It is given the object's bounds, whose address says which object it
  is, so the hook answers 0 for the chosen characters' visuals. BG3 then does the loading and the
  releasing itself. The addresses are only compared, never read through, and are renewed every half
  second.

Granite drops the tiles unused for longest, so looking at every tile once in 4 s keeps it. It
forgets a request that it cannot serve at once, so a missing tile is asked for until it is
there. BG3's own warm list (`KeepWarm`) does the same for every tile in every frame, which
would cost too much here, and its entries are left behind when a tile set closes. This
feature keeps numbers only, and checks them against the open tile sets under Granite's lock.

Implementation is in [`ReduceDialogPopIn.mm`](ReduceDialogPopIn.mm), with the choice and the
rotation in [`ReduceDialogPopIn.h`](ReduceDialogPopIn.h). Addresses and offsets are in
[`SupportedBuild.h`](../../common/native/SupportedBuild.h).

## Improvement

Not measured. Seen in the game on 2026-12-31, with Frame Limit at 30, by reading its memory:

- The first version loaded nothing: it hooked `EndFrame` and waited for an update that a job had
  always done by then.
- With that corrected, the streamed textures of all four party members (10 to 12 each, 33,372 tiles
  in all) were loaded about a minute after a save was. The hook took under 1 ms a frame on a worker
  thread, in one 2 s sample.
- One party member's robe still sharpened in view when a dialogue started. Many of the party's
  ordinary textures were then one or two levels below the sharpest, with 0.79 GB of 2.01 GB in use.
  That led to the third hook, and to asking for 80 tiles at a time instead of 24, the whole
  party together.
- With both, the user saw no pop-in when talking to the same party member. All of the party's
  streamed textures were loaded, and the ordinary ones took 0.83 GB of 2.01 GB. Whether the streamed
  half is needed for this has not been tested: no run had only the ordinary half.

Still to check: loading screens and portraits, which wait while textures are streaming, and
crowded areas, where the ordinary textures may come closer to BG3's limit.

The test covers the choice, the tiles and the rotation, without BG3. It is synthetic.

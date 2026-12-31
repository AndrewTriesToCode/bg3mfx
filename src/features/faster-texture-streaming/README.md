# Faster Texture Streaming

Technical name: `faster-texture-streaming`.

Opt-in with `BG3MFX_FEATURE_FASTER_TEXTURE_STREAMING=1` (the `bg3mfx` launcher sets
it), for the supported BG3 builds. It is meant to shorten the time that textures stay
blurry before they sharpen. It does not need the Metal 4 renderer.

## Behavior

BG3 streams most material textures in small tiles through Granite. Granite decodes at
most 64 tiles at once; with this feature, 128. This applies to every streamed texture.

## Implementation

One instruction is patched, after checking BG3's own there: the count that Granite's
`ContextImplementation::Initialize` uses because BG3 gives none. It sizes one allocation
and its free list. One upload takes at most 128 tiles (`UploadManager`), so more slots
than that would only wait.

Implementation is in [`FasterTextureStreaming.mm`](FasterTextureStreaming.mm) and
[`FasterTextureStreaming.h`](FasterTextureStreaming.h). The address is in
[`SupportedBuild.h`](../../common/native/SupportedBuild.h).

## Improvement

Not measured. Granite frees decoding slots once a frame, so at 60 fps 64 slots decode at
most 3,840 tiles a second, and 128 slots 7,680. Reading and decoding may be slower than
that. The cost is more of both at once, which could show as stutter. It has run in the
game since December 30, 2026, without a comparison.

An earlier version also changed BG3's texture preload at the start of a dialogue: its
sharpest level, for up to 4 s. In one test in the game on 2026-12-30 the user saw less
pop-in in dialogue, but still some. Those changes were removed:
[Reduce Dialog Pop-in](../reduce-dialog-pop-in/README.md) keeps nearby characters' textures
loaded instead, which does not depend on a dialogue's timing. It uses the slots that this
feature adds, and leaves 40 free for what is on screen.

The test runs the patched instruction. It is synthetic.

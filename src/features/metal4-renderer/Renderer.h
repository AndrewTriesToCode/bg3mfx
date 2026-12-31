#pragma once
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

// What the metal4-renderer feature offers to others. A feature that requires
// the renderer registers here from its install; the renderer knows no feature
// by name. After any failure nothing of these features stays:
// BG3MFXRendererStopped() is true at once, and each registered `release` puts
// back what its feature changed in BG3.

// ---- State
// The renderer's install succeeded. Fixed once every feature has installed.
bool BG3MFXRendererInstalled();
// The renderer draws, or carries out, everything that BG3 draws from now on.
// False again once it has stopped.
bool BG3MFXRendererDraws();
// It failed, or could not start. For the rest of the session.
bool BG3MFXRendererStopped();
// `release` runs on the render thread between frames, after a failure, until it
// returns true: nothing of the feature is left. BG3 gets its Metal 3 queue back
// after all have.
void BG3MFXRendererOnRelease(bool (*release)());

// ---- Shader replacement
// BG3 always gets the pipelines it asks for; a feature's own are used by the
// renderer alone. So BG3's Metal 3 renderer draws the game as it was, whatever
// is registered. All of these are called on BG3's and the renderer's worker
// threads, several at a time.
struct BG3MFXRendererDraw {
    id<MTLTexture> __unsafe_unretained depth;    // the pass's depth target, or nil
    id<MTLTexture> __unsafe_unretained texture0; // fragment texture 0
    int colors, versions;                        // colour targets of the pass; versions of the pipeline, 0 if it has none
    MTLViewport viewport;
    bool scissor; // BG3 set one
    const void *context;
    const void *(*read)(const void *context, unsigned slot, size_t bytes);
    // A fragment buffer's bytes, slots 0 to 15; null if the CPU can't read them.
    // This is what the CPU sees as the list is encoded: a buffer that the GPU
    // updates in the same frame may still show its older contents.
    const void *constants(unsigned slot, size_t bytes) const { return read(context, slot, bytes); }
};
struct BG3MFXRendererDrawChange {
    bool move = false; // use `viewport`
    MTLViewport viewport;
    int version = -1;
    unsigned slot = 0; // `data` becomes the constants of this fragment buffer
    size_t bytes = 0;
    alignas(16) char data[64];
};
struct BG3MFXRendererShaders {
    // As BG3 makes a pipeline: other pipelines for the same draws, numbered from
    // 1 in the order returned. nil: none. The renderer keeps them.
    NSArray<id<MTLRenderPipelineState>> *(*versions)(id<MTLDevice> device, MTLRenderPipelineDescriptor *desc);
    // As the renderer sets a pipeline that has versions, for a pass whose first
    // colour target has this format: which one, 0 (BG3's) to count - 1. Null: 0,
    // and `draw` may still pick one.
    int (*choose)(int count, MTLPixelFormat target);
    // Before each draw of the lists called `stage` (the names in Waits.h): move
    // the viewport, pick a version or add constants, for this draw alone.
    // `memory` is 64 bytes, cleared as a list starts.
    const char *stage;
    void (*draw)(const BG3MFXRendererDraw &draw, void *memory, BG3MFXRendererDrawChange &change);
};
BOOL BG3MFXRendererChangeShaders(const BG3MFXRendererShaders &shaders, NSError **error);
// A pipeline made without any change, for `versions`.
id<MTLRenderPipelineState> BG3MFXRendererMakePipeline(id<MTLDevice> device, MTLRenderPipelineDescriptor *desc, NSError **error);

// ---- Upscaling and frame generation
// The renderer runs MetalFX on its own queue. One feature chooses what runs; it
// has set BG3 up for it (render size, jitter).
struct BG3MFXRendererMetalFX {
    int (*mode)();             // 2: Spatial, 3: Temporal, anything else: none
    bool (*frameGeneration)();
    void (*beforeFrame)(); // on the render thread, before each frame the renderer draws
    void (*stopped)();     // from any thread, as the renderer fails
};
void BG3MFXRendererUseMetalFX(const BG3MFXRendererMetalFX &use);

// ---- Presenting
// Whether images are paced to Max Frame Rate on the screen's own steps
// (Pacing.h), read for each image.
void BG3MFXRendererUseSnap(bool (*on)());

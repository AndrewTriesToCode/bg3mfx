#pragma once
#include "features/metal4-renderer/Renderer.h"
#include <cstdint>

// Calls between the renderer's own files. Features use Renderer.h.

// Frame.mm: hooks BG3's views and shadow workers. Before BG3's first frame.
bool BG3MFXStartRenderer(intptr_t slide);

// Shaders.mm: hooks the device's pipeline creation. Before BG3 has a device.
bool BG3MFXInstallRendererShaders();
struct BG3MFXRendererVersions {
    int count;
    const void *const *list; // 0: BG3's
    int (*choose)(int, MTLPixelFormat);
};
const BG3MFXRendererVersions *BG3MFXRendererVersionsOf(const void *pipeline);
const BG3MFXRendererShaders *BG3MFXRendererDrawChanges(const char *stage);

// State.mm.
void BG3MFXRendererSetInstalled();
void BG3MFXRendererTook();       // it draws from now on
void BG3MFXRendererHasStopped(); // from any thread
bool BG3MFXRendererRelease();    // whether every registered `release` is done

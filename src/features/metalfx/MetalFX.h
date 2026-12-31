#pragma once
#import <Foundation/Foundation.h>

// The metalfx feature: MetalFX Spatial and Temporal upscaling (with
// Temporal's jitter and Ultra Performance), CAS sharpening and Frame
// Generation, with their Video options. This part acts on BG3: the options, the
// render size and the jitter. The metal4-renderer feature does the GPU work.

// What runs: 0 Off, 1 FSR, 2 Spatial, 3 Temporal. After an error of the
// renderer a MetalFX type is Off.
int BG3MFXSelectedScalingMode(void);
// Temporal's native jitter (temporal-upscaling/TemporalJitter.mm); NO with
// `error` when it can't be installed.
BOOL BG3MFXInstallTemporalJitter(intptr_t slide, NSError **error);
// MetalFXOptions.mm: registers the options with custom-menu and the choices with
// the renderer, and restores the saved ones.
void BG3MFXInstallMetalFXOptions(intptr_t slide);
// No MetalFX until the next launch: BG3's own upscaling goes to Off. The
// player's choices stay as they are, in the menu and saved. From any thread.
void BG3MFXStopMetalFX(void);

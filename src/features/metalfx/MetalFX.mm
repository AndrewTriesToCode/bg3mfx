#include "common/Feature.h"
#import "common/Notice.h"
#import "features/metal4-renderer/Renderer.h"
#import "features/metalfx/MetalFX.h"
#import "features/metalfx/cas-sharpening/CASSharpening.h"
#import "features/metalfx/ultra-performance/UltraPerformance.h"

// Installs each part: Temporal's native jitter (temporal-upscaling/), Ultra
// Performance (ultra-performance/), CAS sharpening (cas-sharpening/) and the
// options.
//
// It wants metal4-renderer but does not require it. Without the renderer
// nothing can upscale, but a MetalFX type saved by an earlier launch runs on
// BG3's FSR setup, so BG3 has to be told that it is off.

namespace {
BOOL installMetalFX(const BG3MFXFeatureContext &context, NSError **) {
    if (!BG3MFXRendererInstalled()) BG3MFXStopMetalFX();
    NSError *error = nil;
    if (!BG3MFXInstallTemporalJitter(context.slide, &error)) {
        BG3MFXStopMetalFX();
        NSString *reason = error.localizedDescription ?: @"Temporal's jitter could not be installed.";
        BG3MFXFail([@"MetalFX could not start: " stringByAppendingString:reason], @"MetalFX could not start",
                   [reason stringByAppendingString:@"\n\nThe game continues without MetalFX."]);
    }
    // The other two are optional: without them the menu offers no Ultra
    // Performance, and BG3 keeps CAS off with MetalFX.
    if (!BG3MFXInstallUltraPerformance(context.slide, &error))
        BG3MFXFail([@"Ultra Performance is unavailable: "
                       stringByAppendingString:error.localizedDescription ?: @"its installation failed."],
                   nil, nil);
    if (!BG3MFXInstallCASSharpening(context.slide, &error))
        BG3MFXFail([@"CAS sharpening with MetalFX is unavailable: "
                       stringByAppendingString:error.localizedDescription ?: @"its installation failed."],
                   nil, nil);
    BG3MFXInstallMetalFXOptions(context.slide);
    return YES;
}
const char *const metalFXRequires[] = {"custom-menu", nullptr};
const char *const metalFXWants[] = {"metal4-renderer", nullptr};
}
BG3MFX_FEATURE(metalFX, {"metalfx", metalFXRequires, true, installMetalFX, nullptr, metalFXWants});

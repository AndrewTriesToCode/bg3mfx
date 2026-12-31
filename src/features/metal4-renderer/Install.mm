#include "common/Feature.h"
#import "common/Notice.h"
#import "common/ScreenTiming.h"
#include "features/metal4-renderer/RendererInternal.h"
#import "features/metal4-renderer/pipeline-bundles/CustomPipelineBundles.h"

// The metal4-renderer feature: BG3's frames drawn with Metal 4 (README.md).
// If any part can't be installed, BG3 keeps its own Metal 3 renderer, root
// skips the features that require this one, and the player is told.

namespace {
BOOL install(const BG3MFXFeatureContext &context, NSError **error) {
    NSError *problem = nil;
    NSString *why = nil;
    if (!BG3MFXInstallRendererShaders())
        why = @"Metal makes pipelines in a way that it does not know.";
    else if (!BG3MFXInstallPipelineBundles(context, &problem))
        why = problem.localizedDescription ?: @"Its pipeline hooks could not be installed.";
    else if (!BG3MFXStartRenderer(context.slide))
        why = @"This is not the BG3 build that it knows.";
    if (!why) {
        BG3MFXScreenTimingStart();
        BG3MFXRendererSetInstalled();
        return YES;
    }
    BG3MFXRendererHasStopped();
    BG3MFXFail([@"Metal 4 renderer: " stringByAppendingString:why], @"The game is using Metal 3",
               [NSString stringWithFormat:
                             @"The Metal 4 renderer could not start:\n%@\n\nYou can keep playing: the game uses its own Metal 3 "
                             @"renderer. BG3MFX's graphics features, such as MetalFX, Improved Display and Improved Shadows, are off.",
                             why]);
    if (error) *error = [NSError errorWithDomain:@"BG3MFXRenderer" code:1 userInfo:@{NSLocalizedDescriptionKey : why}];
    return NO;
}
}
BG3MFX_FEATURE(metal4Renderer, {"metal4-renderer", nullptr, true, install, nullptr});

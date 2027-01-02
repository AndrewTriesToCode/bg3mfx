#import "features/improved-shadows/DuplicateShadowFix.h"
#import "features/improved-shadows/PointLightShadowFix.h"
#import "features/improved-shadows/ShadowCulling.h"
#import "features/improved-shadows/ShadowMask.h"
#include "common/Feature.h"

// Improved shadows: BG3's sun shadow maps rendered once per frame
// (DuplicateShadowFix), its sun shadow mask drawn with the G-buffer normal
// (ShadowMask), each point light's tetrahedron faces kept to their own
// triangles (PointLightShadowFix), and the sun shadow maps without what can't
// shadow anything in view (ShadowCulling). See README.md.
namespace {
BOOL install(const BG3MFXFeatureContext &context, NSError **error) {
    return BG3MFXInstallDuplicateShadowFix(error) && BG3MFXInstallShadowMask(context, error) &&
        BG3MFXInstallPointLightShadowFix(error) && BG3MFXInstallShadowCulling(context, error);
}
const char *const requires[] = {"custom-render-stages", "metal4-renderer", nullptr};
}
// Native: the shadow mask calls BG3's functions at the supported build's addresses.
BG3MFX_FEATURE(improvedShadows, {"improved-shadows", requires, true, install, nullptr});

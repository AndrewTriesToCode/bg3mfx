#pragma once
#import <Foundation/Foundation.h>
#include "common/Feature.h"

// Improved shadows' culling: BG3 leaves out of each sun shadow map what can't
// throw a shadow into the camera's view, but the view it tests runs on below
// the ground. This ends it at the terrain (ShadowReach.h). See README.md.
BOOL BG3MFXInstallShadowCulling(const BG3MFXFeatureContext &context, NSError **error);

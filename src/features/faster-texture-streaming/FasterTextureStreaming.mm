#include "common/native/CodePatch.h"
#include "common/native/SupportedBuild.h"
#include "common/Feature.h"
#include "features/faster-texture-streaming/FasterTextureStreaming.h"
#import <Foundation/Foundation.h>
#include <cstring>

// BG3 streams material textures through Granite. This lets it decode more tiles
// at once. This build's TextureStreaming values are in BG3MFXBuild::Build; Root
// selects the build before any feature installs.
static const BG3MFXBuild::Build::TextureStreamingSites &Native() { return BG3MFXBuild::Active().TextureStreaming; }

namespace {
BOOL installFasterTextureStreaming(const BG3MFXFeatureContext &context, NSError **error) {
    using namespace FasterTextureStreaming;
    auto fail = [&](NSString *message) {
        if (error) *error = [NSError errorWithDomain:@"BG3MFXFasterTextureStreaming" code:1 userInfo:@{NSLocalizedDescriptionKey:message}];
        return NO;
    };
    // Root has already checked the executable UUID; also check the site.
    const auto &native = Native();
    const uintptr_t slots = native.DecodeSlots + context.slide;
    if (memcmp(reinterpret_cast<const void *>(slots), native.DecodeSlotsOriginal, sizeof native.DecodeSlotsOriginal))
        return fail(@"Unsupported texture streaming code.");
    const auto result = BG3MFXPatchCode({{slots, 4}}, [&] {
        const uint32_t count = MoveCount(DecodeSlots);
        memcpy(reinterpret_cast<void *>(slots), &count, 4);
    });
    if (result == BG3MFXCodePatchResult::NotWritable) return fail(@"Could not make the texture streaming code writable.");
    return YES;
}
}
BG3MFX_FEATURE(fasterTextureStreamingFeature, {"faster-texture-streaming", nullptr, true, installFasterTextureStreaming, nullptr});

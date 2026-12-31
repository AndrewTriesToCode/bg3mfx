#include "common/native/SupportedBuild.h"
#include "common/Feature.h"
#include "features/larger-texture-cache/LargerTextureCache.h"
#import <Metal/Metal.h>
#include <cstring>

// BG3 streams material textures as tiles through Granite's GPU cache, whose
// size vt::GraniteManager picks from Texture Quality and stops at 2 GiB. The
// size is multiplied where GetOrCreateGpuCache passes it to Granite, so BG3's
// own choice, and its check for a changed setting, stay as they are.
// This build's TextureCache values (BG3MFXBuild::Build); Root selects the build
// before any feature installs.
static const BG3MFXBuild::Build::TextureCacheSites &Native() { return BG3MFXBuild::Active().TextureCache; }

namespace {
BOOL installLargerTextureCache(const BG3MFXFeatureContext &context, NSError **error) {
    auto fail = [&](NSString *message) {
        if (error) *error = [NSError errorWithDomain:@"BG3MFXLargerTextureCache" code:1 userInfo:@{NSLocalizedDescriptionKey:message}];
        return NO;
    };
    // Root has already checked the executable UUID; also check the site.
    const uintptr_t site = Native().SizeLoad + context.slide;
    if (memcmp(reinterpret_cast<const void *>(site), Native().SizeLoadOriginal, sizeof Native().SizeLoadOriginal))
        return fail(@"Unsupported texture cache size.");
    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    if (!device) return fail(@"No Metal device.");
    const uint32_t factor = LargerTextureCache::Factor(device.recommendedMaxWorkingSetSize);
    if (factor == LargerTextureCache::FactorOne) return YES;  // BG3's own size is right for this Mac
    constexpr auto reserved = BG3MFXBuild::Islands::LargerTextureCache;
    static_assert(reserved.bytes == LargerTextureCache::IslandWords * 4);
    const uintptr_t island = BG3MFXBuild::HeaderPadding + context.slide + reserved.offset;
    for (size_t i = 0; i < reserved.bytes; ++i)
        if (reinterpret_cast<const uint8_t *>(island)[i]) return fail(@"Texture cache island space is in use.");
    if (!BG3MFXBranchReaches(site, island) || !BG3MFXBranchReaches(island + 16, site + 4))
        return fail(@"Texture cache island is out of range.");
    const auto result = BG3MFXPatchCode({{island, reserved.bytes}, {site, 4}}, [&] {
        uint32_t words[LargerTextureCache::IslandWords];
        LargerTextureCache::EncodeIsland(words, island, site, Native().SizeLoadOriginal[0], factor);
        memcpy(reinterpret_cast<void *>(island), words, sizeof words);
        const uint32_t entry = BG3MFXBranch(site, island);
        memcpy(reinterpret_cast<void *>(site), &entry, 4);
    });
    if (result == BG3MFXCodePatchResult::NotWritable) return fail(@"Could not make the texture cache size writable.");
    return YES;
}
}
BG3MFX_FEATURE(largerTextureCacheFeature, {"larger-texture-cache", nullptr, true, installLargerTextureCache, nullptr});

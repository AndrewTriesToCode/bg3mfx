#import "features/improved-shadows/PointLightShadowFix.h"
#include "features/metal4-renderer/Renderer.h"
#include "common/Notice.h"
#include <atomic>
#include <cmath>
#include <cstring>
#include <mutex>
bool BG3MFXShadowFaceTile(int face, MTLViewport viewport, NSUInteger width, NSUInteger height,
                          BG3MFXShadowTile *tile) {
    if (face < 0 || face > 3) return false;
    bool wide = face == 0 || face == 2;
    double size = wide ? viewport.width : viewport.height;
    if (size < 4.0 || size != std::floor(size) || (wide ? viewport.height : viewport.width) * 2.0 != size) return false;
    double x = viewport.originX - (face == 1 ? size / 2 : 0.0), y = viewport.originY - (face == 0 ? size / 2 : 0.0);
    if (x < 0.0 || y < 0.0 || x != std::floor(x) || y != std::floor(y)) return false;
    uint32_t region = (uint32_t)size;
    while (x + 2.0 * region > width || y + 2.0 * region > height) {
        if (region * 4 <= (uint32_t)size || region % 2) return false;
        region /= 2;
    }
    *tile = {(uint32_t)x, (uint32_t)y, (uint32_t)size, region};
    return true;
}
MTLViewport BG3MFXShadowFaceViewport(int face, MTLViewport viewport, const BG3MFXShadowTile &tile) {
    double scale = (double)tile.region / tile.size;
    viewport.originX = tile.x + (viewport.originX - tile.x) * scale + (face & 1) * (double)tile.region;
    viewport.originY = tile.y + (viewport.originY - tile.y) * scale + (face >> 1) * (double)tile.region;
    viewport.width *= scale;
    viewport.height *= scale;
    return viewport;
}
bool BG3MFXShadowAtlasPipeline(MTLRenderPipelineDescriptor *desc) {
    return [desc.fragmentFunction.name isEqualToString:@"LinearizeDepth"] &&
           desc.colorAttachments[0].pixelFormat == MTLPixelFormatR16Unorm;
}
namespace {
struct Memory {
    const void *depth;
    BG3MFXShadowTile tile;
};
static_assert(sizeof(Memory) <= 64); // of one list: the light whose faces were moved, until its copy
NSArray<id<MTLRenderPipelineState>> *versions(id<MTLDevice> device, MTLRenderPipelineDescriptor *desc) {
    if (!BG3MFXShadowAtlasPipeline(desc)) return nil;
    static std::mutex lock;
    static id<MTLFunction> function;
    static bool tried;
    NSError *error = nil;
    std::lock_guard<std::mutex> hold(lock);
    if (!tried) {
        tried = true;
        function = [[device newLibraryWithSource:@(BG3MFXPointLightShadowSource) options:nil
                                           error:&error] newFunctionWithName:@"LinearizeDepthTetrahedron"];
    }
    MTLRenderPipelineDescriptor *d = [desc copy];
    d.fragmentFunction = function;
    id<MTLRenderPipelineState> made = function ? BG3MFXRendererMakePipeline(device, d, &error) : nil;
    if (made) return @[ made ];
    static std::atomic<bool> told;
    if (!told.exchange(true))
        BG3MFXFail([@"Point-light shadow fix kept BG3's shadows: "
                       stringByAppendingString:error.localizedDescription ?: @"unknown error"],
                   nil, nil);
    return nil;
}
std::atomic<bool> ready; // a copy that can read the regions exists. Until then no face is moved
NSArray<id<MTLRenderPipelineState>> *versionsReady(id<MTLDevice> device, MTLRenderPipelineDescriptor *desc) {
    NSArray *a = versions(device, desc);
    if (a) ready = true;
    return a;
}
void draw(const BG3MFXRendererDraw &x, void *memory, BG3MFXRendererDrawChange &change) {
    auto &m = *static_cast<Memory *>(memory);
    if (!x.colors &&
        x.depth.pixelFormat == MTLPixelFormatDepth32Float) { // a caster. One that does not fit ends the light before it
        m.depth = nullptr;
        if (!ready.load(std::memory_order_acquire) || x.scissor) return;
        auto *camera = static_cast<const BG3MFXShadowCamera *>(x.constants(BG3MFXShadowCameraIndex, sizeof(BG3MFXShadowCamera)));
        if (!camera) return;
        const int face = camera->tetrahedronFaceIndex;
        BG3MFXShadowTile tile;
        if (!BG3MFXShadowFaceTile(face, x.viewport, x.depth.width, x.depth.height, &tile)) return;
        m = {(__bridge const void *)x.depth, tile};
        change.move = true;
        change.viewport = BG3MFXShadowFaceViewport(face, x.viewport, tile);
    } else if (x.colors && x.versions > 1) { // the copy into the atlas
        const bool ours = m.depth && m.depth == (__bridge const void *)x.texture0;
        m.depth = nullptr;
        if (!ours) return;
        change.version = 1;
        change.slot = BG3MFXShadowTileIndex;
        change.bytes = sizeof m.tile;
        memcpy(change.data, &m.tile, sizeof m.tile);
    }
}
}
BOOL BG3MFXInstallPointLightShadowFix(NSError **error) {
    return BG3MFXRendererChangeShaders({versionsReady, nullptr, "local light shadows", draw}, error);
}

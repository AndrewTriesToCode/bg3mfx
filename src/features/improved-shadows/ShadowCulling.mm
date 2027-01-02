#import "features/improved-shadows/ShadowCulling.h"
#include "common/native/CodePatch.h"
#include "common/native/SupportedBuild.h"
#include "features/improved-shadows/ShadowReach.h"
#include <array>
#include <cstring>

// Wraps the job that culls one sun shadow map. CascadedShadowBufferStage has
// put the map's planes in the job's stage by then; BG3's cull copies them from
// there. Only what this frame holds is read: the camera, and the terrains
// attached to the scene, under the scene's own lock. A terrain that is not solid
// to the eye and to the sun counts as missing.
static const BG3MFXBuild::Build::ShadowsSites &Native() { return BG3MFXBuild::Active().Shadows; }
namespace Layout = BG3MFXBuild::Shadows::Layout;

namespace {
intptr_t slide;
void (*cull)(void *job);
template <class T> T at(const void *p, size_t offset) {
    T value;
    memcpy(&value, static_cast<const char *>(p) + offset, sizeof value);
    return value;
}
template <class T> T *function(uintptr_t address) { return reinterpret_cast<T *>(address + slide); }

// False: not a terrain this can read, so nothing is known about the ground.
bool readTerrain(const void *object, BG3MFXTerrain &out) {
    auto *terrain = at<const void *>(object, Layout::ObjectTerrain);
    if (!terrain) return false;
    // Turned about the vertical only, and not scaled. Ceilings are terrains upside down.
    const auto turn = at<std::array<float, 4>>(object, Layout::ObjectRotation);
    const auto place = at<std::array<float, 3>>(object, Layout::ObjectRotation + 16);
    const auto scale = at<std::array<float, 3>>(object, Layout::ObjectRotation + 28);
    if (std::fabs(turn[0]) > 1e-4f || std::fabs(turn[2]) > 1e-4f || std::fabs(turn[1] * turn[1] + turn[3] * turn[3] - 1) > 1e-3f) return false;
    for (float s : scale)
        if (std::fabs(s - 1) > 1e-4f) return false;
    auto *patches = at<const void *const *>(terrain, Layout::TerrainPatches);
    const int count = at<int>(terrain, Layout::TerrainPatches + Layout::ArrayCount);
    if (!patches || count < 1 || count > 4096 || !patches[0]) return false;
    // Patches of 64 m share the terrain's heights. Together they have to fill a rectangle.
    const float *heights = nullptr;
    int stride = 0, width = 0, depth = 0;
    long area = 0;
    for (int i = 0; i < count; i++) {
        struct Patch {
            int x, z, columns, rows, width, depth, stride, pad;
        };
        if (!patches[i]) return false;
        const auto p = at<Patch>(patches[i], 0);
        auto *h = at<const float *>(patches[i], Layout::PatchHeights);
        if (!i) heights = h, stride = p.stride;
        if (!h || h != heights || p.stride != stride || p.x < 0 || p.z < 0 || p.width < 1 || p.width > 64 ||
            p.depth < 1 || p.depth > 64 || p.columns != p.width + 1 || p.rows != p.depth + 1)
            return false;
        width = std::max(width, p.x * 64 + p.width);
        depth = std::max(depth, p.z * 64 + p.depth);
        area += long(p.width) * p.depth;
    }
    if (area != long(width) * depth || stride != width + 1) return false;
    out = {heights, stride, width, depth, {place[0], place[1], place[2]}, 2 * turn[1] * turn[3],
           turn[3] * turn[3] - turn[1] * turn[1]};
    // BG3's own bounds have to agree.
    const auto box = at<std::array<float, 6>>(object, Layout::ObjectBounds);
    const float x = out.width * out.cosine, z = out.depth * out.cosine, across = out.depth * out.sine, along = -out.width * out.sine;
    auto same = [](float a, float b) { return std::fabs(a - b) < .5f; };
    return same(box[0], place[0] + std::min(x, 0.f) + std::min(across, 0.f)) && same(box[3], place[0] + std::max(x, 0.f) + std::max(across, 0.f)) &&
        same(box[2], place[2] + std::min(z, 0.f) + std::min(along, 0.f)) && same(box[5], place[2] + std::max(z, 0.f) + std::max(along, 0.f));
}

// BG3 fades terrain that stands between the camera and the party, as roofs of
// caves and cellars. It is then see-through, or not drawn, with no other mark.
bool faded(const void *visual, int kind) {
    for (int depth = 0; visual; visual = at<const void *>(visual, Layout::VisualParent), depth++) {
        auto *world = at<void *>(visual, Layout::VisualWorld);
        if (!world || depth == 16) return true; // can't tell
        auto *fade = function<const void *(void *, uint64_t)>(Native().GetFade[kind])(world, at<uint64_t>(visual, Layout::VisualEntity));
        if (fade && !(at<float>(fade, 0) >= 1)) return true;
    }
    return false;
}

// Adds to BG3's planes for `stage`'s map what the terrain in view allows. False: nothing to add.
bool planesFor(const void *stage, BG3MFXCullPlane out[11], int &count) {
    const int cascade = at<int>(stage, Layout::CullCascade);
    auto *frame = at<const void *>(stage, Layout::CullFrame);
    if (cascade < 0 || cascade > 3 || !frame) return false;
    const int had = at<int8_t>(stage, Layout::CullPlaneCount);
    if (had < 6 || had > 10) return false;
    auto *view = at<const void *>(frame, Layout::FrameView);
    auto *scene = at<char *>(frame, Layout::FrameScene);
    const int kind = at<uint8_t>(frame, Layout::FrameKind);
    if (!view || !scene || !at<uint8_t>(scene, Layout::SceneReady) || kind > 1) return false;
    BG3MFXCullPlane drawn[6]; // the cull trigger's box: BG3 draws nothing outside it
    bool limited = false;
    if (auto *trigger = at<const void *>(frame, Layout::FrameCullTrigger)) {
        auto *planes = function<const void *(void *, uint64_t)>(Native().GetCullTrigger)(at<void *>(trigger, Layout::TriggerWorld),
                                                                                         at<uint64_t>(trigger, Layout::TriggerEntity));
        if (!planes) return false;
        memcpy(drawn, planes, sizeof drawn);
        limited = at<uint8_t>(planes, Layout::TriggerActive);
    }
    const auto entity = at<uint64_t>(view, Layout::ViewCamera);
    auto *component = function<const void *(void *, uint64_t)>(Native().GetCamera)(at<void *>(view, Layout::ViewWorld), entity);
    auto *camera = component ? at<void *>(component, Layout::ComponentCamera) : nullptr;
    if (!camera) return false;
    BG3MFXCullPlane volume[12]; // the map's box, then the camera's view
    memcpy(volume, static_cast<const char *>(stage) + Layout::CullPlanes, 6 * sizeof *volume);
    memcpy(volume + 6, static_cast<const char *>(camera) + Layout::CameraPlanes, 6 * sizeof *volume);
    float position[3];
    memcpy(position, (*reinterpret_cast<const void *(***)(const void *)>(camera))[Layout::CameraPosition](camera), sizeof position);
    BG3MFXCorners corners;
    BG3MFXFindCorners(volume, 12, corners);

    void *lock = scene + Layout::SceneLock;
    function<void(void *)>(Native().ReadLock)(lock);
    float floor = 0;
    const bool known = [&] {
        constexpr int Most = 64;
        BG3MFXTerrain terrains[Most];
        auto *group = scene + Layout::SceneTerrains;
        auto *objects = at<const void *const *>(group, Layout::GroupObjects);
        auto *flags = at<const uint32_t *>(group, Layout::GroupFlags);
        const int attached = at<int>(group, Layout::GroupObjects + Layout::ArrayCount);
        if (!objects || !flags || at<int>(group, Layout::GroupFlags + Layout::ArrayCount) < attached) return false;
        double low[3], high[3];
        for (int k = 0; k < 3; k++) {
            low[k] = high[k] = position[k];
            for (int i = 0; i < corners.count; i++) low[k] = std::min(low[k], corners.at[i][k]), high[k] = std::max(high[k], corners.at[i][k]);
        }
        int n = 0;
        for (int i = 0; i < attached; i++) {
            constexpr uint32_t Casts = Layout::CastsSunShadow;
            if (!objects[i] || !(flags[i] & Layout::DrawnIn[kind]) || (flags[i] & Casts) != Casts) continue;
            const auto box = at<std::array<float, 6>>(objects[i], Layout::ObjectBounds);
            if (box[0] > high[0] || box[3] < low[0] || box[2] > high[2] || box[5] < low[2]) continue;
            if (n == Most) return false;
            if (readTerrain(objects[i], terrains[n]) && !faded(at<const void *>(objects[i], Layout::ObjectTerrain), kind)) n++;
        }
        return BG3MFXTerrainFloor(volume, 12, corners, position, terrains, n, limited ? drawn : nullptr, floor);
    }();
    function<void(void *)>(Native().ReadUnlock)(lock);
    if (!known) return false;
    // Shadow filters read up to 20 texels and 0.2 m beside a point, and bias by a texel or two.
    const float side = std::fabs(volume[0].w + volume[1].w); // two opposite sides: the map's width
    memcpy(out, static_cast<const char *>(stage) + Layout::CullPlanes, had * sizeof *out);
    count = BG3MFXAddOutline(out, had, volume + 6, floor - .5f, .5f + side * .025f);
    return count > had;
}
void cullJob(void *job) {
    char *stage = static_cast<char *>(job) - Layout::CullJob;
    BG3MFXCullPlane planes[11];
    int count = 0;
    if (planesFor(stage, planes, count)) {
        memcpy(stage + Layout::CullPlanes, planes, count * sizeof *planes);
        memcpy(stage + Layout::CullPlaneCount, &count, sizeof count);
    }
    cull(job);
}
}

BOOL BG3MFXInstallShadowCulling(const BG3MFXFeatureContext &context, NSError **error) {
    auto fail = [&](NSString *message) {
        if (error) *error = [NSError errorWithDomain:@"BG3MFXShadowCulling" code:1 userInfo:@{NSLocalizedDescriptionKey : message}];
        return NO;
    };
    slide = context.slide;
    for (auto &f : Native().CullingFunctions)
        if (*function<const uint32_t>(f.address) != f.first) return fail(@"Unsupported shadow culling code.");
    auto **slot = function<void *>(Native().CullJobSlot);
    auto *original = function<void(void *)>(Native().CullJob);
    if (*slot != reinterpret_cast<void *>(original)) return fail(@"Unsupported shadow culling job.");
    cull = original;
    bool restored = false;
    if (!BG3MFXPatchPointer(slot, reinterpret_cast<void *>(cullJob), &restored)) return fail(@"Could not make the shadow culling job's entry writable.");
    return YES;
}

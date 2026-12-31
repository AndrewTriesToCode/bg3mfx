// Plan.h : the order of a frame: slots, fences, and which list waits for which (Waits.h). A part of Frame.mm, which includes the parts in order.
#pragma once
namespace {
constexpr int Frames = 4, FixedLists = 24, Lists = 128;
struct Plan {
    std::atomic<bool> active{false};
#ifdef BG3MFX_METAL4_TEST // the tests compare with coarser orders
    bool strict = true, together = false, early = false, loose = false, tail = false;
#else
    static constexpr bool strict = false; // every pass waits for all before it
    static constexpr bool together = true, // skinning steps run together
        early = true,                     // shadows move to just behind the G-buffer
        loose = true,                     // lighting steps wait only for what they use
        tail = true;                      // so do the copies and cluster steps, and the last pass
#endif
    const void *view;
    std::atomic<const void *> shadowStage{nullptr};
    int slot, previous;
    uint32_t frame;
    bool main = true;   /* the window is the main frame's: MetalFX works there only */
    uint32_t scene = 0; /* counts the main frame's windows, for MetalFX's history */
} plan;
id<MTLBuffer> standIn;
std::atomic<bool> failed{true};
id<MTLFence> skinFence[Frames], lights[Frames]; /* lights: the lighting steps that have an encoder of their own */
Count lightsApart, fogSkipped; // steps with an encoder of their own, and passes that do not wait for the fog

enum Use { Other, VertexReads, GpuWrites, SkinningReads };
// Which lists wait for which: Waits.h, one row for each name. add() turns a row into the lists of this frame that were handed
// over before. closeWindow() compares every frame with what its lists used. A wait that is missing there is a failure.
enum Access : uint8_t {
    DrawReads = 1,
    DrawWrites = 2,
    ComputeReads = 4,
    ComputeWrites = 8,
    VertexIn = 16,
    Material = 32,
    Sampled = 64,
    MayWrite = 128
}; /* DrawWrites with Material or Sampled: a texture that drawing could write, but only samples as far as we see. With MayWrite: a
      buffer that a fragment shader could write */
using Set = std::bitset<Lists>;
#include "features/metal4-renderer/Waits.h"
constexpr int Rows = sizeof waitRows / sizeof *waitRows;
struct Waits {
    std::bitset<Rows> draws, computes, vertex;
} waitsOf[Rows][2]; /* 1: for lists of another view */
int rowOf[Lists];   // the row of each list's name, -1 if there is none
int rowNamed(const char *n) {
    for (int i = 0; i < Rows; i++)
        if (!strcmp(waitRows[i].name, n)) return i;
    return -1;
}
bool readWaits() {
    for (int i = 0; i < Rows; i++) {
        auto &r = waitRows[i];
        auto read = [&](const char *const *from, std::bitset<Rows> &to) {
            for (; *from; from++) {
                int j = rowNamed(*from);
                if (j < 0) return false;
                to.set(j);
            }
            return true;
        };
        auto both = [&](auto &from, Waits &to) {
            return read(from.draws, to.draws) && read(from.computes, to.computes) && read(from.vertex, to.vertex);
        };
        if (rowNamed(r.name) != i || !both(r.same, waitsOf[i][0])) return false;
        waitsOf[i][1] = waitsOf[i][0];
        if (!both(r.other, waitsOf[i][1])) return false;
    }
    return rowNamed("light cluster steps") >= 0;
}
std::unordered_map<const void *, std::array<uint32_t, 2>>
    lastWrite; // the frame in which drawing and compute last wrote something; render thread only
id<MTLFence> frameDraw[Frames],
    frameCompute[Frames];                     // updated by everything a frame draws and computes; the next frame waits for them
std::unordered_set<const void *> ringWritten; // BG3 buffer objects in the uniform ring that a dispatch writes
struct Slot {
    bool texture, writes;
    uint8_t index;
};
const std::vector<Slot> *slotsOf(const void *function) { // what a compute function's slots do, from Metal's reflection
    static std::shared_mutex lock;
    static std::unordered_map<const void *, std::optional<std::vector<Slot>>> all;
    static std::vector<id> functions;
    {
        std::shared_lock<std::shared_mutex> hold(lock);
        auto i = all.find(function);
        if (i != all.end()) return i->second ? &*i->second : nullptr;
    }
    std::optional<std::vector<Slot>> v;
    id<MTLFunction> f = obj(function);
    MTLComputePipelineReflection *r = nil;
    NSError *error = nil;
    if ([f.device newComputePipelineStateWithFunction:f options:MTLPipelineOptionBindingInfo reflection:&r error:&error] && r) {
        v.emplace();
        for (id<MTLBinding> b in r.bindings)
            if (b.used && (b.type == MTLBindingTypeBuffer || b.type == MTLBindingTypeTexture))
                for (NSUInteger j = 0, m = b.type == MTLBindingTypeTexture ? MAX(((id<MTLTextureBinding>)b).arrayLength, 1ul) : 1;
                     j < m; j++)
                    v->push_back({b.type == MTLBindingTypeTexture, b.access != MTLBindingAccessReadOnly, uint8_t(b.index + j)});
    }
    std::unique_lock<std::shared_mutex> hold(lock);
    if (!all.count(function)) functions.push_back(f);
    auto &to = all.try_emplace(function, std::move(v)).first->second;
    return to ? &*to : nullptr;
}
void *ringOf(const void *r) {
    auto *d = at<const void *>(at<const void *>(r, 0x2d40), 0);
    uint32_t f = at<uint32_t>(at<const void *>(r, 0x2d50), 0) & 3;
    return at<void *>(d, at<uint8_t>((void *)global(At::UnifiedMemory), 0) ? 0x858 + 8 * f : 0x878);
}

size_t bytesOf(MTLPixelFormat f) {
    switch (f) {
    case MTLPixelFormatR8Unorm:
    case MTLPixelFormatR8Uint:
        return 1;
    case MTLPixelFormatDepth16Unorm:
    case MTLPixelFormatR16Float:
    case MTLPixelFormatRG8Unorm:
    case MTLPixelFormatR16Unorm:
        return 2;
    case MTLPixelFormatRGBA16Float:
        return 8;
    case MTLPixelFormatRG32Float:
    case MTLPixelFormatRG32Uint:
    case MTLPixelFormatRGBA16Unorm:
    case MTLPixelFormatRGBA16Uint:
        return 8;
    case MTLPixelFormatRGBA32Float:
    case MTLPixelFormatRGBA32Uint:
        return 16;
    case MTLPixelFormatRG16Float:
    case MTLPixelFormatRGBA8Unorm:
    case MTLPixelFormatR32Float:
    case MTLPixelFormatRG11B10Float:
    case MTLPixelFormatRGB10A2Unorm:
    case MTLPixelFormatDepth32Float:
    case MTLPixelFormatDepth32Float_Stencil8:
    case MTLPixelFormatR32Uint:
    case MTLPixelFormatRGBA8Unorm_sRGB:
    case MTLPixelFormatRG16Unorm:
        return 4;
    default:
        return 0;
    }
}
extern const char *names[Lists];
std::atomic<int> combineList{-1}; /* this frame's; -1 until it is found */
#include "features/metal4-renderer/metalfx/Passes.h"
enum Step : uint8_t { NoStep, Lights, FogDensity, FogLight, FogGather, Behind /* the lights: any other step */ };
Step stepOf(const void *function) { // by the function object, which BG3 keeps
    if (!function) return NoStep;
    static std::shared_mutex lock;
    static std::unordered_map<const void *, Step> all;
    {
        std::shared_lock<std::shared_mutex> hold(lock);
        auto i = all.find(function);
        if (i != all.end()) return i->second;
    }
    NSString *n = ((id<MTLFunction>)obj(function)).name;
    Step p = [n hasPrefix:@"ClusteredLighting_"]              ? Lights
             : [n isEqualToString:@"VolumetricFogInitialize"] ? FogDensity
             : [n isEqualToString:@"VolumetricFogLighting"]   ? FogLight
             : [n isEqualToString:@"VolumetricFogGather"]     ? FogGather
                                                              : NoStep;
    std::unique_lock<std::shared_mutex> hold(lock);
    return all[function] = p;
}
bool isClusterStep(const void *function) {
    if (!function) return false;
    static std::shared_mutex lock;
    static std::unordered_map<const void *, bool> all;
    {
        std::shared_lock<std::shared_mutex> hold(lock);
        auto i = all.find(function);
        if (i != all.end()) return i->second;
    }
    NSString *n = ((id<MTLFunction>)obj(function)).name;
    bool p = [n isEqualToString:@"ClusteredClear"] || [n hasPrefix:@"DepthMaxZ"] || [n hasPrefix:@"DilateMax"] ||
             [n isEqualToString:@"ClusterLightingClassification"];
    std::unique_lock<std::shared_mutex> hold(lock);
    return all[function] = p;
}
int bloomInputs(const void *function) { // how many textures from slot 0 on a bloom pass samples, 0 for any other
    if (!function) return 0;
    static std::shared_mutex lock;
    static std::unordered_map<const void *, int> all;
    {
        std::shared_lock<std::shared_mutex> hold(lock);
        auto i = all.find(function);
        if (i != all.end()) return i->second;
    }
    NSString *n = ((id<MTLFunction>)obj(function)).name;
    int p = [n isEqualToString:@"PPBloomScaleBiasDownsampleAndBlur_PS"] || [n isEqualToString:@"PPBloomDownsampleAndBlur_PS"] ? 1
            : [n isEqualToString:@"PPBloomUpsampleAndBlur_PS"] || [n isEqualToString:@"PPBloomUpsampleBlurAndCombine_PS"]     ? 2
                                                                                                                              : 0;
    std::unique_lock<std::shared_mutex> hold(lock);
    return all[function] = p;
}
bool isPost(int list);
Count copiesDropped, clustersEarly, copiesAside, combineFree;
bool isLighting(int list), isCombine(int list);
const BG3MFXRendererVersions *(*versionsOf)(const void *);
const BG3MFXRendererShaders *(*drawChanges)(const char *);
[[maybe_unused]] void (*rendererTook)();
void (*rendererStopped)();
bool (*rendererRelease)(); // the runtime library's, Shaders.mm
[[maybe_unused]] const void *versionFor(const void *p, MTLPixelFormat f) {
    auto *v = versionsOf ? versionsOf(p) : nullptr;
    const int n = v && v->choose ? v->choose(v->count, f) : 0;
    return n > 0 && n < v->count ? v->list[n] : p;
} // for BG3's own encoders on our queue
}

// MetalFX in our renderer, part 2: at the end of the window, on the render thread. Follows the main view's image through what the
// lists saw, and encodes the scalers on our own queue. Anything that does not fit is an error: BG3 does not draw the frame
// instead. Works in the main frame's windows only.
// What the metalfx feature registered (BG3MFXRendererUseMetalFX): the menu's choices, and what it wants to be told. Null: no MetalFX.
int (*chosenMode)() = nullptr;
bool (*chosenGeneration)() = nullptr;
void (*fxStopped)() = nullptr;
void (*fxStartup)() = nullptr;
struct Up {
    const void *colour, *depth, *motion, *to, *taa;
    List *list;
    std::shared_ptr<Block> temporal, camera;
    bool reset;
};
struct Upscaler {
    id<MTL4FXTemporalScaler> temporal;
    id<MTL4FXSpatialScaler> spatial;
    id<MTLTexture> in, out;
    size_t height;
    uint32_t used;
};
std::map<std::array<size_t, 5>, Upscaler> upscalers;
std::vector<std::pair<id, uint64_t>> retired; /* until the GPU is past the last frame that may have used them */
std::unordered_map<const void *, Scene> chain;
std::vector<Up> ups;
id<MTL4Compiler> fxCompiler;
id<MTL4CommandAllocator> upAlloc[Frames], genAlloc[Frames];
id<MTL4CommandBuffer> upBuffer[Frames], genBuffer[Frames];
id<MTL4ArgumentTable> fxTable;
id<MTLFence> upFence, genFence;
uint32_t upFrame, genFrame;
bool warmed;
Count fxResets; // times the history started anew
double genTime; // the last frames that were ours
id<MTL4FXFrameInterpolator> interpolator;
std::array<size_t, 7> interpolatorFor;
id<MTLTexture> genOut[Frames];
bool genFailed;
id<MTLDrawable> standInDrawable;
id<MTLTexture> standInGenerated;
double standInInterval, standInMinimum = -1;
void retire(id x) {
    if (x) retired.push_back({x, value});
}
void retire(const Upscaler &u) {
    retire(u.temporal);
    retire(u.spatial);
    retire(u.in);
    retire(u.out);
}
void sweep() {
    const uint64_t at = event.signaledValue;
    retired.erase(std::remove_if(retired.begin(), retired.end(), [&](auto &x) { return x.second <= at; }), retired.end());
}
bool fxSetup(id<MTLDevice> device) {
    NSError *error = nil;
    if (!fx.setup(device)) return false;
    for (int f = 0; f < Frames; f++)
        upAlloc[f] = [device newCommandAllocator], genAlloc[f] = [device newCommandAllocator],
        upBuffer[f] = [device newCommandBuffer], genBuffer[f] = [device newCommandBuffer];
    auto *ad = [MTL4ArgumentTableDescriptor new];
    ad.maxTextureBindCount = 2;
    ad.maxBufferBindCount = 1;
    ad.initializeBindings = YES;
    fxTable = [device newArgumentTableWithDescriptor:ad error:&error];
    upFence = [device newFence];
    genFence = [device newFence];
    fxCompiler = [device newCompilerWithDescriptor:[MTL4CompilerDescriptor new] error:&error];
    addKnown((__bridge void *)fx.scratch, false);
    return fxTable && upFence && genFence && fxCompiler;
}
const char *fxShared;
uint32_t fxRestTo; // two views upscaled in one frame (split-screen): the reason, and until which frame BG3's own FSR does it
const char *shared(const char *why) { return fxShared = why; }
void fxChoose() {
    if (chosenGeneration && !chosenGeneration()) genFailed = false;
    int m = chosenMode ? chosenMode() : 0;
    bool g = chosenGeneration && chosenGeneration() && !genFailed;
    if (tick < fxRestTo) m = 0, g = false;
    
    fx.mode = m;
    fx.generate = g;
    fx.on = m || g;
    if (m != 2 && m != 3) {
        for (auto j = upscalers.begin(); j != upscalers.end();)
            if (j->first[0] == 2 || j->second.height > 1512) {
                retire(j->second);
                j = upscalers.erase(j);
            } else
                ++j; // macOS keeps smaller Temporal ones for good anyway
    }
    if (!g) {
        retire(interpolator);
        interpolator = nil;
        genFrame = 0;
        genTime = 0;
        for (auto &t : genOut) retire(t), t = nil;
    }
    sweep();
}
id<MTLTexture> tex(const void *p) { return obj(p); }
// BG3 starts its history anew with a 16x16 texture in place of the motion vectors. The scaler needs them at the size of the
// scene: nothing moves, and it starts anew as well.
const void *stillMotion(size_t w, size_t h) {
    static id<MTLTexture> still;
    if (still.width != w || still.height != h) {
        retire(still);
        auto *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRG16Float width:w height:h mipmapped:NO];
        d.storageMode = MTLStorageModeShared;
        d.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget;
        still = [standIn.device newTextureWithDescriptor:d];
        std::vector<uint8_t> zero(w * h * 4);
        [still replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0 withBytes:zero.data() bytesPerRow:w * 4];
    }
    return (__bridge void *)still;
}
bool sameSize(const void *a, const void *b) { return a && b && tex(a).width == tex(b).width && tex(a).height == tex(b).height; }
bool format(const void *a, MTLPixelFormat f) { return a && tex(a).pixelFormat == f; }
const float *floats(const std::shared_ptr<Block> &b) { return (const float *)b->data(); }
// Follows the image. Null: everything fits.
const char *fxResolve(const std::vector<List *> &of) {
    chain.clear();
    ups.clear();
    if (!fx.on || !plan.main) return nullptr;
    const int mode = fx.mode;
    const void *depth = nullptr;
    std::shared_ptr<Block> camera;
    const void *pending = nullptr, *scaled = nullptr;
    std::set<const void *> unwritten;
    constexpr auto Hdr = MTLPixelFormatRG11B10Float;
    for (auto *l : of)
        for (auto &s : l->sightings) {
            const void *from = rootOf(s.source), *to = rootOf(s.target);
            auto i = from ? chain.find(from) : chain.end();
            const Scene *scene = i == chain.end() ? nullptr : &i->second;
            switch (s.pass) {
            case LinearDepth:
                if (format(s.source, MTLPixelFormatDepth32Float_Stencil8) && format(s.target, MTLPixelFormatR32Float) &&
                    sameSize(s.source, s.target))
                    depth = s.source;
                chain.erase(to);
                break;
            case Velocity:
                if (s.camera) camera = s.camera;
                chain.erase(to);
                break;
            case Taa: {
                chain.erase(to);
                if (!s.temporal) break; /* not the whole target: BG3 keeps its own */
                const bool anew = (mode == 3 || fx.generate) && s.motion && tex(s.motion).width == 16 &&
                                  tex(s.motion).height == 16 && tex(s.source).width != 16,
                           cut = anew && mode == 3;
                const void *motion = cut ? stillMotion(tex(s.source).width, tex(s.source).height) : s.motion;
                bool inputs = !(anew && !cut) && format(motion, MTLPixelFormatRG16Float) && sameSize(s.source, motion) &&
                              sameSize(s.source, depth) && sameSize(s.source, s.target);
                auto cam = camera ?: s.camera;
                Scene n;
                n.taa = to;
                n.colour = mode == 3 ? s.source : s.target;
                if (mode == 3 && (!inputs || !cam)) {
                    if (s.skipped) return "MetalFX: scene inputs";
                    break;
                }
                if (mode != 3 && !format(s.target, Hdr)) break;
                if (inputs && cam) n.depth = depth, n.motion = motion, n.temporal = s.temporal, n.camera = cam;
                n.cut = cut;
                n.warm = mode == 3 && (!s.skipped || cut);
                chain[to] = n;
                break;
            }
            case PostColour:
            case Grading:
            case FsrTonemap:
            case ToneMapLut: {
                const bool hdr = format(s.source, Hdr) && format(s.target, Hdr),
                           other = from != to && sameSize(s.source, s.target), tone = s.pass == FsrTonemap;
                if (s.skipped) unwritten.insert(to);
                if (scene && other && (s.pass == ToneMapLut ? bool(fx.generate) : hdr)) {
                    Scene n = *scene;
                    n.colour = tone ? s.source : s.target;
                    chain[to] = n;
                } else if (tone && mode == 2 && other && hdr) {
                    Scene n;
                    n.colour = s.source;
                    chain[to] = n;
                } else if (!(s.pass == Grading && chain.count(to) && format(s.target, Hdr)))
                    chain.erase(to);
                break;
            }
            case Overlay:
                break; // drawn into the image: it stays the image
            case Cas: {
                if (from == to) break;
                if (scene && sameSize(s.source, s.target)) {
                    Scene n = *scene;
                    chain[to] = n;
                } else
                    chain.erase(to);
                break;
            }
            case Fsr:
                if (pending) return shared("MetalFX: two FSR passes in a row");
                pending = from;
                scaled = to;
                break;
            case Rcas: {
                if (!pending || scaled != from || !to) return "MetalFX: FSR and its sharpening do not match";
                auto j = chain.find(pending);
                const void *source = pending;
                pending = nullptr;
                if (!s.skipped) {
                    if (j != chain.end()) {
                        Scene n = j->second;
                        chain[to] = n;
                    } else
                        chain.erase(to);
                    break;
                }
                if (j == chain.end()) return "MetalFX: the upscaler's input is not the scene";
                Scene n = j->second;
                if (!ups.empty()) return shared("MetalFX: two upscaled images");
                if (!format(n.colour, Hdr) || !format(s.target, Hdr) || !(tex(s.target).usage & MTLTextureUsageShaderWrite))
                    return "MetalFX: formats";
                size_t w = tex(n.colour).width, h = tex(n.colour).height, W = tex(s.target).width, H = tex(s.target).height;
                if (W < w || H < h || W > 3 * w || H > 3 * h) return "MetalFX: sizes";
                if (mode == 3) {
                    if (!n.temporal || !n.camera || !sameSize(n.colour, n.depth) || !sameSize(n.colour, n.motion))
                        return "MetalFX: scene inputs";
                    auto *c = floats(n.camera), *t = floats(n.temporal);
                    float fov = 2 * atanf(1 / c[21]) * 180 / M_PI, close = c[26] + c[30] / c[48], away = c[26] + c[30] / c[49];
                    if (!isfinite(close) || !isfinite(away) || fabsf(close - 1) > .001f || fabsf(away) > .001f || c[48] <= 0 ||
                        c[49] <= c[48] || !(fov > 0 && fov < 180) || !(fabsf(t[52]) <= .5f) || !(fabsf(t[53]) <= .5f))
                        return "MetalFX: camera or jitter";
                }
                ups.push_back({n.colour, n.depth, n.motion, s.target, n.taa, l, n.temporal, n.camera, n.warm});
                unwritten.erase(source);
                chain[to] = n;
                break;
            }
            case CombineUI:
                break;
            default:
                chain.erase(to);
            }
        }
    if (pending) return "MetalFX: FSR without its sharpening";
    if (!unwritten.empty()) return "MetalFX: a tone map that nothing scaled";
    return nullptr;
}
// The scaler for these sizes. A Temporal one takes 70 to 850 ms to make and 180 to 270 MB, so while a size is younger than 0.3 s
// (a window being resized) Spatial scales the frame. macOS never frees a Temporal scaler of up to 1512 lines, so those stay
// (measured).
double settle = .3;
Upscaler *upscalerFor(const Up &u, const char **why) {
    int mode = fx.mode;
    id<MTLDevice> device = standIn.device;
    id<MTLTexture> c = tex(u.colour), t = tex(u.to);
    std::array<size_t, 5> key{size_t(mode), c.width, c.height, t.width, t.height};
    static std::array<size_t, 5> current, young;
    static double since;
    if (young != key) young = key, since = now();
    if (mode == 3 && now() - since < settle && !upscalers.count(key)) mode = 2, key[0] = 2;
    auto i = upscalers.find(key);
    if (i == upscalers.end()) {
        Upscaler n{};
        n.height = t.height;
        auto texture = [&](size_t w, size_t h, MTLPixelFormat f, MTLTextureUsage usage) {
            auto *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:f width:w height:h mipmapped:NO];
            d.storageMode = MTLStorageModePrivate;
            d.usage = usage;
            return [device newTextureWithDescriptor:d];
        };
        if (mode == 3) {
            auto *d = [MTLFXTemporalScalerDescriptor new];
            d.inputWidth = c.width;
            d.inputHeight = c.height;
            d.outputWidth = t.width;
            d.outputHeight = t.height;
            d.colorTextureFormat = d.outputTextureFormat = MTLPixelFormatRG11B10Float;
            d.depthTextureFormat = MTLPixelFormatDepth32Float_Stencil8;
            d.motionTextureFormat = MTLPixelFormatRG16Float;
            d.autoExposureEnabled = NO;
            d.requiresSynchronousInitialization = YES;
            if (![MTLFXTemporalScalerDescriptor supportsMetal4FX:device] ||
                !(n.temporal = [d newTemporalScalerWithDevice:device compiler:fxCompiler])) {
                *why = "MetalFX: no Temporal scaler";
                return nullptr;
            }
            if ((t.usage & n.temporal.outputTextureUsage) != n.temporal.outputTextureUsage)
                n.out = texture(t.width, t.height, MTLPixelFormatRG11B10Float,
                                n.temporal.outputTextureUsage | MTLTextureUsageShaderRead);
        } else {
            auto *d = [MTLFXSpatialScalerDescriptor new];
            d.inputWidth = c.width;
            d.inputHeight = c.height;
            d.outputWidth = t.width;
            d.outputHeight = t.height;
            d.colorTextureFormat = d.outputTextureFormat = MTLPixelFormatRGBA16Float;
            d.colorProcessingMode = MTLFXSpatialScalerColorProcessingModeHDR;
            if (![MTLFXSpatialScalerDescriptor supportsMetal4FX:device] ||
                !(n.spatial = [d newSpatialScalerWithDevice:device compiler:fxCompiler])) {
                *why = "MetalFX: no Spatial scaler";
                return nullptr;
            }
            n.in =
                texture(c.width, c.height, MTLPixelFormatRGBA16Float, n.spatial.colorTextureUsage | MTLTextureUsageShaderWrite);
            n.out =
                texture(t.width, t.height, MTLPixelFormatRGBA16Float, n.spatial.outputTextureUsage | MTLTextureUsageShaderRead);
        }
        i = upscalers.emplace(key, n).first;
    }
    if (current != key) {
        current = key;
        upFrame = 0;
        for (auto j = upscalers.begin(); j != upscalers.end();)
            if (j->first != key && (j->first[0] == 2 || j->second.height > 1512)) {
                retire(j->second);
                j = upscalers.erase(j);
            } else
                ++j;
    }
    i->second.used = tick;
    return &i->second;
}
constexpr MTLStages Everything = MTLStageVertex | MTLStageFragment | MTLStageDispatch | MTLStageBlit,
                    Compute = MTLStageDispatch | MTLStageBlit;
void copyWith(id<MTL4ComputeCommandEncoder> k, id<MTLTexture> a, id<MTLTexture> b) {
    [fxTable setTexture:a.gpuResourceID atIndex:0];
    [fxTable setTexture:b.gpuResourceID atIndex:1];
    [k setArgumentTable:fxTable];
    [k setComputePipelineState:fx.copy];
    [k dispatchThreads:MTLSizeMake(b.width, b.height, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
}
void nothingIn(id<MTL4ComputeCommandEncoder> k) {
    [k setArgumentTable:fxTable];
    [k setComputePipelineState:fx.nothing];
    [k dispatchThreads:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(1, 1, 1)];
} // so that the waits of an encoder without other work count
// Everything before it on the queue, the scaler, then whatever waits for this list's compute.
const char *fxUpscale(const Up &u) {
    const char *why = nullptr;
    Upscaler *s = upscalerFor(u, &why);
    if (!s) return why;
    id<MTLTexture> colour = tex(u.colour), to = tex(u.to);
    if (s->temporal && ((colour.usage & s->temporal.colorTextureUsage) != s->temporal.colorTextureUsage ||
                        (tex(u.depth).usage & s->temporal.depthTextureUsage) != s->temporal.depthTextureUsage ||
                        (tex(u.motion).usage & s->temporal.motionTextureUsage) != s->temporal.motionTextureUsage))
        return "MetalFX: usage of the inputs";
    bool more = false;
    for (id<MTLTexture> t : {colour, to, s->in, s->out})
        if (t) more |= addKnown((__bridge void *)t, true);
    if (s->temporal)
        for (auto *p : {u.depth, u.motion}) more |= addKnown(p, true);
    if (more) [set commit];
    [upAlloc[plan.slot] reset];
    id<MTL4CommandBuffer> b = upBuffer[plan.slot];
    [b beginCommandBufferWithAllocator:upAlloc[plan.slot]];
    b.label = @"MetalFX";
    id<MTL4ComputeCommandEncoder> k = [b computeCommandEncoder];
    [k barrierAfterQueueStages:Everything beforeStages:Compute visibilityOptions:MTL4VisibilityOptionDevice];
    if (s->in)
        copyWith(k, colour, s->in);
    else
        nothingIn(k);
    [k updateFence:upFence afterEncoderStages:Compute];
    [k endEncoding];
    if (s->temporal) {
        auto *t = floats(u.temporal);
        id<MTL4FXTemporalScaler> x = s->temporal;
        bool reset = u.reset || warmed || upFrame + 1 != plan.scene;
        if (reset) fxResets++;
        x.colorTexture = colour;
        x.depthTexture = tex(u.depth);
        x.motionTexture = tex(u.motion);
        x.outputTexture = s->out ?: to;
        x.jitterOffsetX = -t[52];
        x.jitterOffsetY = t[53];
        x.motionVectorScaleX = x.motionVectorScaleY = -1;
        x.depthReversed = YES;
        x.preExposure = 1;
        x.reset = reset;
        x.fence = upFence;
        [x encodeToCommandBuffer:b];
        x.colorTexture = nil;
        x.depthTexture = nil;
        x.motionTexture = nil;
        x.outputTexture = nil;
    } else {
        id<MTL4FXSpatialScaler> x = s->spatial;
        x.colorTexture = s->in;
        x.outputTexture = s->out;
        x.fence = upFence;
        [x encodeToCommandBuffer:b];
        x.colorTexture = nil;
        x.outputTexture = nil;
    }
    k = [b computeCommandEncoder];
    [k waitForFence:upFence beforeEncoderStages:Compute];
    if (!s->out)
        nothingIn(k);
    else if (s->temporal)
        [k copyFromTexture:s->out
                 sourceSlice:0
                 sourceLevel:0
                   toTexture:to
            destinationSlice:0
            destinationLevel:0
                  sliceCount:1
                  levelCount:1];
    else
        copyWith(k, s->out, to);
    for (id<MTLFence> f : {u.list->computeFence, frameCompute[plan.slot]}) [k updateFence:f afterEncoderStages:Compute];
    [k endEncoding];
    [b endCommandBuffer];
    return nullptr;
}
void fxDone(bool ours) { // the frame is handed over: remember what a next one builds on
    if (!ours || ups.empty()) {
        warmed = false;
        return;
    }
    upFrame = plan.scene;
    warmed = ups[0].reset;
    if (ups[0].taa) fx.note(fx.taa, ups[0].taa);
}

// ---- Frame Generation. Presenter.h hands BG3 a stand-in for the drawable and shows both images; the generated one is made here.
void dropGenerated(id<MTLDrawable> drawable, id<MTLCommandBuffer> bg3) {
    if (compose.generated) [(PresentStandIn *)drawable dropGenerated:compose.generated];
    compose = {};
}                                          // back to the presenter's pool, which would otherwise never use it again
void fxPrepare(id<MTLDrawable> drawable) { // before the last list is encoded
    compose = {};
    if (!fx.generate || genFailed) return;
    if (!presentStandIn(drawable)) return;
    PresentStandIn *standsFor = (id)drawable;
    compose.wanted = true;
    compose.chain = &chain;
    compose.target = ^(id<MTLTexture> like) { return [standsFor generatedTargetLike:like]; };
    compose.output = ^(size_t w, size_t h) {
      auto &t = genOut[plan.slot];
      if (t.width != w || t.height != h) {
          auto *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float
                                                                       width:w
                                                                      height:h
                                                                   mipmapped:NO];
          d.storageMode = MTLStorageModePrivate;
          d.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite | MTLTextureUsageRenderTarget;
          t = [standIn.device newTextureWithDescriptor:d];
      }
      return t;
    };
}
void declineGeneration(const char *why) {
    genFailed = true;
    fatal(std::string("MetalFX: no frame generation: ") + why);
}
bool fxInterpolate() { // the image between the last two frames, for compose.interpolated. False: this frame goes without
    auto &s = compose.scene;
    id<MTLTexture> scene = tex(compose.source), depth = tex(s.depth), motion = tex(s.motion);
    id<MTLDevice> device = scene.device;
    auto *c = floats(s.camera), *t = floats(s.temporal);
    float fov = 2 * atanf(1 / c[21]) * 180 / M_PI;
    if (!(fov > 0 && fov < 180) || c[48] <= 0 || c[49] <= c[48]) return false; // this frame only
    std::array<size_t, 7> key{depth.width,         depth.height,       scene.width, scene.height, size_t(scene.pixelFormat),
                              size_t(scene.usage), size_t(depth.usage)};
    if (!interpolator || key != interpolatorFor) {
        if (interpolator) {
            retire(interpolator);
            interpolator = nil;
        }
        if (![MTLFXFrameInterpolatorDescriptor supportsMetal4FX:device]) {
            declineGeneration("not supported");
            return false;
        }
        auto *d = [MTLFXFrameInterpolatorDescriptor new];
        d.inputWidth = depth.width;
        d.inputHeight = depth.height;
        d.outputWidth = scene.width;
        d.outputHeight = scene.height;
        d.colorTextureFormat = scene.pixelFormat;
        d.outputTextureFormat = MTLPixelFormatRGBA16Float;
        d.depthTextureFormat = depth.pixelFormat;
        d.motionTextureFormat = motion.pixelFormat;
        if (@available(macOS 27.0, *))
            d.requiresPrevColorTexture = NO;
        else {
            declineGeneration("needs macOS 27");
            return false;
        }
        interpolator = [d newFrameInterpolatorWithDevice:device compiler:fxCompiler];
        auto lacks = [](id<MTLTexture> x, MTLTextureUsage u) { return (x.usage & u) != u; };
        if (!interpolator || lacks(scene, interpolator.colorTextureUsage) || lacks(depth, interpolator.depthTextureUsage) ||
            lacks(motion, interpolator.motionTextureUsage) || lacks(compose.interpolated, interpolator.outputTextureUsage)) {
            declineGeneration("interpolator or usage");
            return false;
        }
        interpolatorFor = key;
        genFrame = 0;
    }
    double at = now() / 1000, interval = genTime > 0 ? at - genTime : 1.0 / 60;
    genTime = at;
    bool reset = genFrame + 1 != plan.scene;
    if (interval <= 0 || interval > .1) reset = true, interval = 1.0 / 60;
    genFrame = plan.scene;
    standInInterval = interval;
    [genAlloc[plan.slot] reset];
    id<MTL4CommandBuffer> b = genBuffer[plan.slot];
    [b beginCommandBufferWithAllocator:genAlloc[plan.slot]];
    b.label = @"MetalFX generated scene";
    id<MTL4ComputeCommandEncoder> k = [b computeCommandEncoder];
    [k barrierAfterQueueStages:Everything beforeStages:Compute visibilityOptions:MTL4VisibilityOptionDevice];
    nothingIn(k);
    [k updateFence:genFence afterEncoderStages:Compute];
    [k endEncoding];
    auto x = interpolator;
    x.colorTexture = scene;
    x.prevColorTexture = nil;
    x.outputTexture = compose.interpolated;
    x.depthTexture = depth;
    x.motionTexture = motion;
    x.depthReversed = YES;
    x.motionVectorScaleX = x.motionVectorScaleY = -1;
    x.jitterOffsetX = -t[52];
    x.jitterOffsetY = t[53];
    x.nearPlane = c[48];
    x.farPlane = c[49];
    x.fieldOfView = fov;
    x.aspectRatio = float(scene.width) / scene.height;
    x.deltaTime = interval;
    x.shouldResetHistory = reset;
    x.uiTexture = nil;
    x.fence = genFence;
    [x encodeToCommandBuffer:b];
    x.colorTexture = nil;
    x.outputTexture = nil;
    x.depthTexture = nil;
    x.motionTexture = nil;
    k = [b computeCommandEncoder];
    [k waitForFence:genFence beforeEncoderStages:Compute];
    nothingIn(k);
    [k barrierAfterStages:Compute beforeQueueStages:Everything visibilityOptions:MTL4VisibilityOptionDevice];
    [k endEncoding];
    [b endCommandBuffer];
    return true;
}
void fxPresent(
    id<MTLCommandBuffer> bg3) { // at BG3's commit: its buffer waits for our frame, so the presenter's signal belongs behind that
    if (!standInDrawable) return;
    PresentStandIn *d = (id)standInDrawable;
    id<MTLTexture> g = standInGenerated;
    standInDrawable = nil;
    standInGenerated = nil;
    [d submitGenerated:g afterBuffer:bg3 interval:g ? standInInterval : 0 minimum:standInMinimum];
    standInMinimum = -1;
}

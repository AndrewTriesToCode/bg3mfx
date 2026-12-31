// MetalFX in our renderer, part 1: what the lists collect while they are encoded. Included in Frame.mm's namespace, ahead of
// List.
// The menu, the jitter, Ultra Performance and the CAS rule act on BG3 itself and are the metalfx feature. The GPU work is here.
enum Pass : uint8_t {
    Plain,
    Taa,
    LinearDepth,
    Velocity,
    PostColour,
    Grading,
    FsrTonemap,
    ToneMapLut,
    Overlay,
    CombineUI,
    Fsr,
    Rcas,
    Cas
};
Pass classify(NSString *n) {
    static NSDictionary<NSString *, NSNumber *> *names = @{
        @"PPTAA_PS" : @(Taa),
        @"LinearizeDepth" : @(LinearDepth),
        @"VelocityBufferCamera_PS" : @(Velocity),
        @"PPBloomUpsampleBlurAndCombine_PS" : @(PostColour),
        @"EoCOutlineCombinePS" : @(PostColour),
        @"EoCSight" : @(PostColour),
        @"PPColorGradingApplyLUTPS" : @(Grading),
        @"FSR_Tonemap" : @(FsrTonemap),
        @"PPToneMap_LUT" : @(ToneMapLut),
        @"CombineUI" : @(CombineUI),
        @"CombineUI_HDR" : @(CombineUI),
        @"FSR" : @(Fsr),
        @"FSR_RCAS" : @(Rcas),
        @"CAS" : @(Cas)
    };
    if (NSNumber *k = names[n]) return Pass(k.intValue);
    return [n hasPrefix:@"Shared_UI_VFX_UI_Model_"] ? Overlay : Plain;
}
Pass passOf(const void *function) { // by the function object, which BG3 keeps
    if (!function) return Plain;
    static std::shared_mutex lock;
    static std::unordered_map<const void *, Pass> all;
    {
        std::shared_lock<std::shared_mutex> hold(lock);
        auto i = all.find(function);
        if (i != all.end()) return i->second;
    }
    Pass p = classify(((id<MTLFunction>)obj(function)).name);
    std::unique_lock<std::shared_mutex> hold(lock);
    return all[function] = p;
}
const void *rootOf(const void *p) {
    while (p) {
        id<MTLTexture> up = ((id<MTLTexture>)obj(p)).parentTexture;
        if (!up) break;
        p = (__bridge void *)up;
    }
    return p;
}
using Block = std::array<uint8_t, 224>;
struct Seen {
    Pass pass;
    const void *source, *target, *motion;
    bool skipped;
    std::shared_ptr<Block> temporal, camera;
}; // one for each pass that draws, and for each FSR, RCAS and CAS dispatch
struct Scene {
    const void *colour = nullptr, *depth = nullptr, *motion = nullptr, *taa = nullptr;
    bool warm = false, cut = false; /* BG3 starts its history anew here: nothing is generated across it */
    std::shared_ptr<Block> temporal, camera;
}; // the main view's image, and what belongs to it
struct Fx {
    std::atomic<int> mode{0};
    std::atomic<bool> on{false}, generate{false}; // for the frame that is planned. mode: 0 off, 1 FSR, 2 Spatial, 3 Temporal
    std::shared_mutex lock;
    NSHashTable<id<MTLTexture>> *taa,
        *skipped; // targets of TAA that is known to feed the upscaler; targets whose only draw was left out
    id<MTLComputePipelineState> copy, mask, nothing;
    id<MTLBuffer> scratch;
    std::atomic<unsigned> scratchAt{0};
    bool has(NSHashTable *t, const void *p) {
        std::shared_lock<std::shared_mutex> hold(lock);
        return p && [t containsObject:obj(p)];
    }
    void note(NSHashTable *t, const void *p) {
        if (!p || has(t, p)) return;
        std::unique_lock<std::shared_mutex> hold(lock);
        [t addObject:obj(p)];
    }
    bool setup(id<MTLDevice> device) {
        auto weak = ^{
          return [[NSHashTable alloc] initWithOptions:NSPointerFunctionsWeakMemory | NSPointerFunctionsObjectPointerPersonality
                                             capacity:16];
        };
        taa = weak();
        skipped = weak();
        NSError *error = nil;
        id<MTLLibrary> library = [device
            newLibraryWithSource:
                @"#include <metal_stdlib>\nusing namespace metal;\n"
                 "kernel void Copy(texture2d<float,access::read> s [[texture(0)]],texture2d<float,access::write> d "
                 "[[texture(1)]],uint2 p "
                 "[[thread_position_in_grid]]){if(p.x<d.get_width()&&p.y<d.get_height())d.write(float4(s.read(p).rgb,1.0),p);}\n"
                 "kernel void Mask(texture2d<float,access::read> s [[texture(0)]],texture2d<float,access::write> d "
                 "[[texture(1)]],uint2 p [[thread_position_in_grid]]){uint2 "
                 "n=uint2(d.get_width(),d.get_height()),f=uint2(s.get_width(),s.get_height());if(p.x>=n.x||p.y>=n.y)return;d."
                 "write(s.read(min(uint2((float2(p)+0.5)*float2(f)/float2(n)),f-1)),p);}\n"
                 "kernel void Nothing(uint2 p [[thread_position_in_grid]]){}"
                         options:nil
                           error:&error];
        auto make = [&](NSString *n) {
            return [device newComputePipelineStateWithFunction:[library newFunctionWithName:n] error:&error];
        };
        if (!library) {
            return false;
        }
        copy = make(@"Copy");
        mask = make(@"Mask");
        nothing = make(@"Nothing");
        scratch = [device newBufferWithLength:Frames * 4 * 256 options:MTLResourceStorageModeShared];
        return copy && mask && nothing && scratch;
    }
    std::pair<void *, uint64_t> bytes() {
        size_t o = (plan.slot * 4 + scratchAt++ % 4) * 256;
        return {(char *)scratch.contents + o, scratch.gpuAddress + o};
    }
    id<MTLTexture> maskFor(id<MTLTexture> __strong &m, size_t w, size_t h) { /* m: the list's own, for this slot */
        if (m.width != w || m.height != h) {
            auto *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR8Unorm
                                                                         width:w
                                                                        height:h
                                                                     mipmapped:NO];
            d.storageMode = MTLStorageModePrivate;
            d.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
            m = [scratch.device newTextureWithDescriptor:d];
        }
        return m;
    }
} fx;
// The generated frame's composition: BG3's own last draw once more, with the generated scene. Render thread only.
struct Compose {
    bool wanted = false, done = false, again = false; /* the last list is encoded a second time */
    const std::unordered_map<const void *, Scene> *chain = nullptr;
    Scene scene;
    const void *source = nullptr;
    id<MTLTexture> generated, interpolated;
    id<MTLTexture> (^target)(id<MTLTexture>);
    id<MTLTexture> (^output)(size_t, size_t);
} compose;

// Improved Display's own pipelines as they come out of the renderer's shader replacement, which one each mode draws, and the
// layer before, during and after the renderer's frames. The menu and BG3 are stand-ins.
#include "features/improved-display/ImprovedDisplay.mm"
#include "features/metal4-renderer/RendererInternal.h"
#include <cstdio>
#include <set>
static int bad;
static void expect(bool ok, const char *what) {
    printf("%s: %s\n", ok ? "pass" : "FAIL", what);
    bad += !ok;
}
void BG3MFXFail(NSString *m, NSString *, NSString *) {
    NSLog(@"error: %@", m);
    bad++;
}
@interface TestView : NSObject {
@public
    CAMetalLayer *metalLayer;
}
@property(readonly) NSWindow *window;
@end
@implementation TestView
- (NSWindow *)window {
    return nil;
}
@end
int main() {
    @autoreleasepool {
        id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
        NSError *e = nil;
        id<MTLCommandQueue> q = [dev newCommandQueue];
        expect(BG3MFXInstallRendererShaders() && BG3MFXRendererChangeShaders({displayVersions, chooseVersion, nullptr, nullptr}, &e),
               "registered");
        std::string source = std::string(BG3MFXImprovedDisplaySource) +
                             "vertex In DefaultVS(uint i [[vertex_id]]) { float2 u = float2((i << 1) & 2, i & 2); In o; "
                             "o.position = float4(u * float2(2, -2) + float2(-1, 1), 0, 1); o.texCoord = u; return o; } fragment "
                             "float4 SoftCursorPS() { return 1; } fragment float4 Plain() { return 1; }";
        id<MTLLibrary> lib = [dev newLibraryWithSource:@(source.c_str()) options:nil error:&e];
        if (!lib) NSLog(@"error: %@", e);
        auto make = [&](NSString *f, MTLPixelFormat format, bool with = false) {
            auto *d = [MTLRenderPipelineDescriptor new];
            d.vertexFunction = [lib newFunctionWithName:@"DefaultVS"];
            auto *k = [MTLFunctionConstantValues new];
            bool no = false;
            float zero = 0;
            [k setConstantValue:&no type:MTLDataTypeBool atIndex:0];
            [k setConstantValue:&zero type:MTLDataTypeFloat atIndex:1];
            [k setConstantValue:&no type:MTLDataTypeBool atIndex:2];
            d.fragmentFunction = [lib newFunctionWithName:f constantValues:k error:nil];
            d.colorAttachments[0].pixelFormat = format;
            NSError *x = nil;
            id<MTLRenderPipelineState> p = with ? [dev newRenderPipelineStateWithDescriptor:d
                                                                                    options:MTLPipelineOptionNone
                                                                                 reflection:nil
                                                                                      error:&x]
                                                : [dev newRenderPipelineStateWithDescriptor:d error:&x];
            if (!p) NSLog(@"error: %@", x);
            return p;
        };
        auto count = [&](id p) {
            auto *v = BG3MFXRendererVersionsOf((__bridge void *)p);
            return v ? v->count : 0;
        };
        static int complaints = 0;
        auto fits = [&](const void *p, MTLPixelFormat f, float *out) {
            auto *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:f width:4 height:4 mipmapped:NO];
            t.usage = MTLTextureUsageRenderTarget;
            id<MTLTexture> to = [dev newTextureWithDescriptor:t];
            t.usage = MTLTextureUsageShaderRead;
            t.pixelFormat = MTLPixelFormatRGB10A2Unorm;
            id<MTLTexture> scene = [dev newTextureWithDescriptor:t], ui = [dev newTextureWithDescriptor:t];
            uint32_t px[16];
            std::fill(px, px + 16, 600u | 780u << 10 | 500u << 20 | 3u << 30);
            [scene replaceRegion:MTLRegionMake2D(0, 0, 4, 4) mipmapLevel:0 withBytes:px bytesPerRow:16];
            memset(px, 0, sizeof px);
            [ui replaceRegion:MTLRegionMake2D(0, 0, 4, 4) mipmapLevel:0 withBytes:px bytesPerRow:16];
            auto *rp = [MTLRenderPassDescriptor renderPassDescriptor];
            rp.colorAttachments[0].texture = to;
            rp.colorAttachments[0].loadAction = MTLLoadActionClear;
            rp.colorAttachments[0].storeAction = MTLStoreActionStore;
            id<MTLCommandBuffer> c = [q commandBuffer];
            id<MTLRenderCommandEncoder> r = [c renderCommandEncoderWithDescriptor:rp];
            [r setRenderPipelineState:(__bridge id<MTLRenderPipelineState>)p];
            auto *sd = [MTLSamplerDescriptor new];
            id<MTLSamplerState> s = [dev newSamplerStateWithDescriptor:sd];
            for (int i = 0; i < 4; i++) [r setFragmentTexture:i ? ui : scene atIndex:i], [r setFragmentSamplerState:s atIndex:i];
            const float k[] = {300, 1, 1, 100};
            [r setFragmentBytes:k length:16 atIndex:0];
            [r drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
            [r endEncoding];
            [c commit];
            [c waitUntilCompleted];
            if (c.error) {
                complaints++;
                return;
            }
            _Float16 o[4];
            [to getBytes:o bytesPerRow:32 fromRegion:MTLRegionMake2D(1, 1, 1, 1) mipmapLevel:0];
            for (int i = 0; i < 3; i++) out[i] = o[i];
        };
        const MTLPixelFormat F = MTLPixelFormatRGBA16Float;
        float out[3];
        bool all = true;
        for (NSString *f in @[ @"CombineUI_HDR", @"CombineUINo_UI_HDR" ])
            for (auto x : {MTLPixelFormatBGR10A2Unorm, MTLPixelFormatRGB10A2Unorm}) {
                auto p = make(f, x, x == MTLPixelFormatRGB10A2Unorm);
                all &= count(p) == 1 + variantCount;
                if (x == MTLPixelFormatBGR10A2Unorm) {
                    auto *v = BG3MFXRendererVersionsOf((__bridge void *)p);
                    fits(v->list[1], F, out);
                    fits((__bridge void *)p, x, out);
                }
            }
        expect(
            all && !complaints,
            "HDR's final image, in both formats that BG3 gives it: BG3 keeps its own, with 60 versions in half floats beside it");
        all = true;
        for (NSString *f in @[ @"CombineUI", @"CombineUI_NoUI" ])
            for (auto x : {MTLPixelFormatBGR10A2Unorm, MTLPixelFormatBGRA8Unorm}) {
                auto p = make(f, x);
                all &= count(p) == 1 + sdrVariantCount;
                if (count(p)) fits(BG3MFXRendererVersionsOf((__bridge void *)p)->list[1], F, out);
            }
        expect(all && !complaints, "SDR's: BG3's own, and 2 versions");
        expect(!count(make(@"CombineUI", MTLPixelFormatRGBA8Unorm)) && !count(make(@"Plain", MTLPixelFormatBGRA8Unorm)),
               "an 8-bit target off the screen and other pipelines are BG3's own");
        auto cursor = make(@"SoftCursorPS", MTLPixelFormatBGRA8Unorm);
        expect(count(cursor) == 2, "the cursor has one version");
        fits(BG3MFXRendererVersionsOf((__bridge void *)cursor)->list[1], F, out);
        expect(!complaints, "in half floats");
        // the modes: each combination picks a version of its own, which draws what its constants say
        auto hdr = make(@"CombineUI_HDR", MTLPixelFormatBGR10A2Unorm), sdr = make(@"CombineUI", MTLPixelFormatBGRA8Unorm);
        auto *v = BG3MFXRendererVersionsOf((__bridge void *)hdr), *s = BG3MFXRendererVersionsOf((__bridge void *)sdr);
        hdrLook = true;
        toneHeadroom = 1000;
        std::set<int> picks;
        std::set<std::array<float, 3>> looksSeen;
        bool match = true;
        for (int vivid = 0; vivid < 2; vivid++)
            for (int srgb = 0; srgb < 2; srgb++) {
                vividLook = vivid;
                compressToSRGB = srgb;
                const int n = v->choose(v->count, F);
                picks.insert(n);
                match &= n == 1 + variantIndex(vivid, srgb, rolloffStep() + 1) && n >= 0 && n < v->count;
                if (n >= 0 && n < v->count) {
                    fits(v->list[n], F, out);
                    looksSeen.insert({out[0], out[1], out[2]});
                }
                match &= s->choose(s->count, F) == 1 + vivid && !v->choose(v->count, MTLPixelFormatBGR10A2Unorm) &&
                         !s->choose(s->count, MTLPixelFormatBGRA8Unorm);
            }
        expect(match && picks.size() == 4 && looksSeen.size() == 4 && !complaints,
               "colour mode and screen: four versions, four different colours; Vivid SDR has its own");
        vividLook = false;
        compressToSRGB = false;
        std::set<int> steps;
        for (float h = 1; h < 12; h *= 1.05f) {
            rolloffHeadroom = h;
            const int n = v->choose(v->count, F);
            steps.insert(n);
            match &= n >= 1 && n <= looks;
        }
        expect(match && steps.size() > 3, "the headroom picks a roll-off");
        float a[3], b[3];
        fits(s->list[1], F, a);
        fits(s->list[2], F, b);
        expect(memcmp(a, b, 12), "Vivid SDR differs from Improved SDR");
        { // the layer: BG3's until the renderer draws, ours while it does, BG3's again after a failure
            TestView *view = [TestView new];
            view->metalLayer = [CAMetalLayer layer];
            view->metalLayer.pixelFormat = MTLPixelFormatBGRA8Unorm;
            metalLayerIvar = class_getInstanceVariable(TestView.class, "metalLayer");
            static int native = 0;
            originalUpdateHDRState = [](id self, SEL, BOOL wanted) -> BOOL {
                native++;
                ((TestView *)self)->metalLayer.wantsExtendedDynamicRangeContent = NO;
                return wanted;
            };
            auto begin = [&] { return updateHDRStateHook(view, @selector(updateHDRState:), NO); };
            CAMetalLayer *l = view->metalLayer;
            begin();
            expect(native == 1 && l.pixelFormat == MTLPixelFormatBGRA8Unorm && !active && release(),
                   "before the renderer draws the layer is BG3's");
            BG3MFXRendererTook();
            const unsigned g = headroomGeneration;
            begin();
            expect(native == 1 && active && l.pixelFormat == F && l.wantsExtendedDynamicRangeContent && headroomGeneration != g &&
                       !release(),
                   "from its first frame on it is ours, and BG3 makes its tone scale anew");
            BG3MFXRendererHasStopped();
            expect(!release() && l.pixelFormat == F, "a failure in the middle of a frame leaves that frame's layer");
            const unsigned h = headroomGeneration;
            BOOL path = begin();
            expect(native == 2 && !path && !active && l.pixelFormat == MTLPixelFormatBGRA8Unorm &&
                       !l.wantsExtendedDynamicRangeContent && headroomGeneration != h && release(),
                   "the next frame has BG3's layer, tone scale and choice of HDR again");
        }
        printf("%d failed\n", bad);
        return bad;
    }
}

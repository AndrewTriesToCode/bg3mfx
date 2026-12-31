// The renderer's shader replacement (Renderer.h): hooks pipeline creation, because
// BG3 makes pipelines before it draws a first frame.
#include "features/metal4-renderer/RendererInternal.h"
#import "common/Notice.h"
#include <atomic>
#include <cstring>
#include <mutex>
#include <objc/runtime.h>
#include <vector>
namespace {
constexpr int Most = 8;
BG3MFXRendererShaders registered[Most];
std::atomic<int> count{0};
std::mutex lock;
using Make = void *(*)(id, SEL, MTLRenderPipelineDescriptor *, NSError **);
using MakeWith = void *(*)(id, SEL, MTLRenderPipelineDescriptor *, MTLPipelineOption, MTLRenderPipelineReflection **,
                           NSError **); // +1, as `new` methods return
Make make;
MakeWith makeWith;
Class hooked;
const SEL Plain = @selector(newRenderPipelineStateWithDescriptor:error:),
          With = @selector(newRenderPipelineStateWithDescriptor:options:reflection:error:);
// Pipelines with versions, by address. Read without a lock at every bind; written under one. An address keeps its place, and
// loses its versions if a later pipeline gets it.
constexpr size_t Slots = 1 << 12;
struct Slot {
    std::atomic<const void *> key{nullptr};
    std::atomic<const BG3MFXRendererVersions *> versions{nullptr};
} slots[Slots];
size_t used;
Slot *find(const void *p) {
    for (size_t i = (uintptr_t(p) >> 4) * 0x9E3779B97F4A7C15ull >> 52;; i = (i + 1) & (Slots - 1)) {
        auto *k = slots[i].key.load(std::memory_order_acquire);
        if (k == p || !k) return &slots[i];
    }
}
void remember(id device, MTLRenderPipelineDescriptor *desc, const void *state) {
    if (!state) return;
    NSArray *found = nil;
    int (*choose)(int, MTLPixelFormat) = nullptr;
    for (int i = 0, n = count.load(std::memory_order_acquire); i < n && !found; i++)
        if (registered[i].versions) found = registered[i].versions(device, desc), choose = registered[i].choose;
    std::lock_guard<std::mutex> hold(lock);
    Slot *s = find(state);
    const bool there = s->key.load(std::memory_order_relaxed);
    if (!found.count) {
        if (there) s->versions.store(nullptr, std::memory_order_release);
        return;
    }
    if (!there && used > Slots / 2) {
        static bool told;
        if (!told)
            BG3MFXFail(@"Metal 4 renderer: too many pipelines with versions. Some of BG3MFX's shaders are not used.", nil, nil);
        told = true;
        return;
    }
    auto **list = new const void *[found.count + 1];
    list[0] = state;
    for (NSUInteger i = 0; i < found.count; i++)
        list[i + 1] = (__bridge_retained void *)found[i]; // never freed: a worker may be drawing with them
    s->versions.store(new BG3MFXRendererVersions{int(found.count + 1), list, choose}, std::memory_order_release);
    if (!there) used++, s->key.store(state, std::memory_order_release);
}
void *makeHook(id self, SEL how, MTLRenderPipelineDescriptor *d, NSError **e) {
    void *p = make(self, how, d, e);
    remember(self, d, p);
    return p;
}
void *makeWithHook(id self, SEL how, MTLRenderPipelineDescriptor *d, MTLPipelineOption o, MTLRenderPipelineReflection **r,
                   NSError **e) {
    void *p = makeWith(self, how, d, o, r, e);
    remember(self, d, p);
    return p;
}
}
bool BG3MFXInstallRendererShaders() { // by the renderer's install, before BG3 has a device
    if (hooked) return true;
    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    Class c = object_getClass(device);
    Method a = class_getInstanceMethod(c, Plain), b = class_getInstanceMethod(c, With);
    if (!a || !b) return false;
    make = (Make)method_getImplementation(a);
    makeWith = (MakeWith)method_getImplementation(b);
    hooked = c;
    class_replaceMethod(c, Plain, (IMP)makeHook, method_getTypeEncoding(a));
    class_replaceMethod(c, With, (IMP)makeWithHook, method_getTypeEncoding(b));
    return true;
}
BOOL BG3MFXRendererChangeShaders(const BG3MFXRendererShaders &s, NSError **error) {
    std::lock_guard<std::mutex> hold(lock);
    const int n = count.load();
    NSString *why = !hooked     ? @"The Metal 4 renderer is not installed."
                    : n == Most ? @"The Metal 4 renderer has no room for more shader changes."
                    : (s.choose && !s.versions) || !s.stage != !s.draw ? @"The shader change is not complete."
                                                                       : nil;
    for (int i = 0; i < n && !why; i++)
        if (s.stage && registered[i].stage && !strcmp(s.stage, registered[i].stage))
            why = [NSString stringWithFormat:@"Another feature already changes the draws of \"%s\".", s.stage];
    if (why) {
        if (error) *error = [NSError errorWithDomain:@"BG3MFXRenderer" code:1 userInfo:@{NSLocalizedDescriptionKey : why}];
        return NO;
    }
    registered[n] = s;
    count.store(n + 1, std::memory_order_release);
    return YES;
}
id<MTLRenderPipelineState> BG3MFXRendererMakePipeline(id<MTLDevice> device, MTLRenderPipelineDescriptor *d, NSError **e) {
    return make ? (__bridge_transfer id<MTLRenderPipelineState>)make(device, Plain, d, e) : nil;
}
const BG3MFXRendererVersions *BG3MFXRendererVersionsOf(const void *p) {
    auto *s = find(p);
    return s->key.load(std::memory_order_acquire) == p ? s->versions.load(std::memory_order_acquire) : nullptr;
}
const BG3MFXRendererShaders *BG3MFXRendererDrawChanges(const char *stage) {
    for (int i = 0, n = count.load(std::memory_order_acquire); i < n; i++)
        if (registered[i].stage && !strcmp(registered[i].stage, stage)) return &registered[i];
    return nullptr;
}

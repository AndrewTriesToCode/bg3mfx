// The runtime in a process that is not BG3, with every feature asked for: it loads, installs nothing, and Metal is as it was.
// usage: runtime-smoke RUNTIME.dylib
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#include <dlfcn.h>
#include <objc/runtime.h>
#include <vector>

int main(int argc, const char **argv) {
    @autoreleasepool {
        if (argc != 2) return 2;
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        if (!device) return 3;
        id<MTLCommandBuffer> buffer = [[device newCommandQueue] commandBuffer];
        const std::vector<std::pair<Class, SEL>> methods = {
            {object_getClass(device), @selector(newRenderPipelineStateWithDescriptor:error:)},
            {object_getClass(buffer), @selector(commit)},
            {object_getClass(buffer), @selector(presentDrawable:)},
            {CAMetalLayer.class, @selector(nextDrawable)},
        };
        std::vector<IMP> before;
        for (auto &m : methods) before.push_back(class_getMethodImplementation(m.first, m.second));
        if (!dlopen(argv[1], RTLD_NOW)) {
            fprintf(stderr, "%s\n", dlerror());
            return 1;
        }
        for (size_t i = 0; i < methods.size(); i++)
            if (class_getMethodImplementation(methods[i].first, methods[i].second) != before[i]) {
                fprintf(stderr, "%s was changed outside BG3\n", sel_getName(methods[i].second));
                return 4;
            }
        puts("runtime: loads outside BG3 and changes nothing");
    }
}

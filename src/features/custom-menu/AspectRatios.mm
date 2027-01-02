#include "features/custom-menu/AspectRatios.h"
#import "features/custom-menu/CustomMenu.h"
#include "common/native/CodePatch.h"
#include "common/native/SupportedBuild.h"
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>
#include <algorithm>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <utility>
#include <vector>

// BG3 lists a display's resolutions by their exact aspect ratio. macOS rounds the
// sizes of scaled modes, so a MacBook's own shape came as five ratios: 1728:1117,
// 1168:755, 82:53, 1496:967 and 2056:1329. Those of the display's native shape
// are merged into the native resolution's ratio, shown as "Native", in the lists
// that BG3 keeps: every menu and Apply read those. Part of custom-menu.

namespace {
namespace Layout = BG3MFXBuild::Menu::Layout;
int (*addAspectRatios)(void *manager, void *combo, int display);
void (*addComboText)(void *combo, int value, const void *text);
template<class T> T &at(void *object, size_t offset) { return *reinterpret_cast<T *>(static_cast<char *>(object) + offset); }

struct PixelSize { int width, height; };
struct Resolution { PixelSize size; char refreshRates[Layout::ResolutionStride - sizeof(PixelSize)]; };
static_assert(sizeof(Resolution) == Layout::ResolutionStride);
struct Ratio {
    char *data;
    Resolution *resolutions() const { return at<Resolution *>(data, Layout::Resolutions); }
    int count() const { return resolutions() ? at<int>(data, Layout::ResolutionCount) : 0; }
    int find(PixelSize size) const {
        for (int i = 0; i < count(); ++i)
            if (resolutions()[i].size.width == size.width && resolutions()[i].size.height == size.height) return i;
        return -1;
    }
};
// A display in BG3's list and its ratios.
struct Display {
    char *data;
    int count() const { return at<char *>(data, Layout::Ratios) ? at<int>(data, Layout::RatioCount) : 0; }
    Ratio ratio(int i) const { return {at<char *>(data, Layout::Ratios) + i * Layout::RatioStride}; }
    int find(PixelSize size) const {
        for (int i = 0; i < count(); ++i)
            if (ratio(i).find(size) >= 0) return i;
        return -1;
    }
};

// The size in pixels that macOS marks as a display's native mode, or zero.
PixelSize nativeSize(CGDirectDisplayID display) {
    constexpr uint32_t nativeFlag = 0x02000000; // kDisplayModeNativeFlag
    PixelSize native{};
    NSArray *modes = CFBridgingRelease(CGDisplayCopyAllDisplayModes(display,
        (__bridge CFDictionaryRef)@{(__bridge id)kCGDisplayShowDuplicateLowResolutionModes: @YES}));
    for (id object in modes) {
        CGDisplayModeRef mode = (__bridge CGDisplayModeRef)object;
        const PixelSize size{static_cast<int>(CGDisplayModeGetPixelWidth(mode)), static_cast<int>(CGDisplayModeGetPixelHeight(mode))};
        if (CGDisplayModeGetIOFlags(mode) & nativeFlag && size.width > native.width) native = size;
    }
    return native;
}
// The native size of BG3's display `index`, whose order is the system's, if BG3 lists it.
PixelSize nativeSizeOf(const Display &display, int index) {
    CGDirectDisplayID displays[16];
    uint32_t count = 0;
    if (CGGetActiveDisplayList(16, displays, &count) != kCGErrorSuccess || index >= static_cast<int>(count)) return {};
    const PixelSize native = nativeSize(displays[index]);
    return native.width > 0 && display.find(native) >= 0 ? native : PixelSize{};
}
// Whether `size` has the native shape, to the two pixels that rounding takes.
bool isNativeShape(PixelSize size, PixelSize native) {
    if (size.width <= 0 || size.height <= 0) return false;
    const double fit = std::min(double(native.width) / size.width, double(native.height) / size.height);
    return native.width - size.width * fit < 2 && native.height - size.height * fit < 2;
}
// Moves the resolutions of every ratio of the native shape to the native one's,
// in the order of BG3's lists. BG3 moves these structures as bytes too.
void mergeNative(Display display, PixelSize native) {
    std::vector<int> others;
    const int target = display.find(native);
    int total = display.ratio(target).count();
    for (int i = 0; i < display.count(); ++i)
        if (i != target && display.ratio(i).count() > 0 && isNativeShape(display.ratio(i).resolutions()[0].size, native)) {
            others.push_back(i);
            total += display.ratio(i).count();
        }
    if (others.empty()) return;
    auto *merged = static_cast<Resolution *>(malloc(total * sizeof(Resolution)));
    if (!merged) return;
    bool descending = false; // as in any list of several
    for (int i = 0; i < display.count(); ++i)
        if (Ratio ratio = display.ratio(i); ratio.count() > 1)
            descending = ratio.resolutions()[0].size.width > ratio.resolutions()[ratio.count() - 1].size.width;
    int count = 0;
    auto take = [&](Ratio ratio) {
        memcpy(merged + count, ratio.resolutions(), ratio.count() * sizeof(Resolution));
        count += ratio.count();
        free(ratio.resolutions());
    };
    take(display.ratio(target));
    for (int i : others) take(display.ratio(i));
    std::stable_sort(merged, merged + count, [&](const Resolution &a, const Resolution &b) {
        const auto x = std::pair(a.size.width, a.size.height), y = std::pair(b.size.width, b.size.height);
        return descending ? y < x : x < y;
    });
    char *data = display.ratio(target).data;
    at<Resolution *>(data, Layout::Resolutions) = merged;
    at<int>(data, Layout::ResolutionCapacity) = at<int>(data, Layout::ResolutionCount) = count;
    for (size_t n = others.size(); n-- > 0;) {
        int &ratios = at<int>(display.data, Layout::RatioCount);
        memmove(display.ratio(others[n]).data, display.ratio(others[n] + 1).data, (ratios - others[n] - 1) * Layout::RatioStride);
        --ratios;
    }
}
int addAspectRatiosHook(void *manager, void *combo, int index) {
    if (!combo || index < 0 || index >= at<int>(manager, Layout::DisplayCount)) return addAspectRatios(manager, combo, index);
    const Display display{at<char *>(manager, Layout::Displays) + index * Layout::DisplayStride};
    const PixelSize native = nativeSizeOf(display, index);
    if (native.width > 0) mergeNative(display, native);
    int selected = addAspectRatios(manager, combo, index);
    if (native.width <= 0) return selected;
    // BG3 finds the ratio in use by its exact fraction, which a merged resolution lacks.
    const int inUse = display.find({at<int>(manager, Layout::CurrentWidth), at<int>(manager, Layout::CurrentHeight)});
    if (inUse >= 0) selected = inUse;

    const int nativeRatio = display.find(native);
    NSArray<NSNumber *> *values = BG3MFXMenuComboValues(combo);
    if (values.count != static_cast<NSUInteger>(display.count())) return selected;
    NSMutableArray<NSString *> *labels = [NSMutableArray array];
    for (int i = 0; i < display.count(); ++i) {
        NSString *label = i == nativeRatio ? @"Native" : BG3MFXMenuComboLabel(combo, i);
        if (!label.length) return selected;
        [labels addObject:label];
    }
    BG3MFXMenuClearCombo(combo);
    for (int i = 0; i < display.count(); ++i) {
        // An ls::STDString that is only read: its long form, a pointer, size and capacity.
        const char *utf8 = labels[i].UTF8String;
        const uint32_t size = static_cast<uint32_t>(strlen(utf8));
        const struct { const char *data; uint32_t size, capacity; } text{utf8, size, (size + 1) | 0x80000000u};
        addComboText(combo, values[i].intValue, &text);
    }
    return selected;
}
}

const char *BG3MFXInstallAspectRatios(intptr_t slide) {
    const auto &native = BG3MFXBuild::Active().Menu;
    const uintptr_t island = BG3MFXBuild::HeaderPadding + slide + BG3MFXBuild::Islands::AspectRatios.offset;
    addAspectRatios = reinterpret_cast<decltype(addAspectRatios)>(island + BG3MFXEntryOriginalOffset);
    addComboText = reinterpret_cast<decltype(addComboText)>(native.AddComboText + slide);
    return BG3MFXHookEntry(native.AddAspectRatios + slide, native.AddAspectRatiosFirst, island,
                           reinterpret_cast<void *>(addAspectRatiosHook));
}

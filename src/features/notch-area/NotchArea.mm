#include "common/Feature.h"
#include "common/Notice.h"
#include "common/native/CodePatch.h"
#include "common/native/SupportedBuild.h"
#import "features/custom-menu/FullscreenFit.h"
#import "features/notch-area/GameSpace.h"
#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>
#include <objc/runtime.h>
#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdlib>
#include <cstring>

// The notch-area feature: on a MacBook's own display, Borderless and Fullscreen get a
// window over the whole screen, in a Mission Control space of its own (GameSpace.h).
// A resolution with the shape of the whole panel (3456x2234 on a 16-inch MacBook Pro)
// is drawn over the strip beside the camera notch too, and the game's UI behind the
// notch moves down. One of another shape that is as wide as the panel (16:10) is drawn
// below the notch, with black above it.
//
// BG3 creates both windows as a borderless LSWindow, and
// CocoaWindow::Show calls toggleFullScreen: while its style mask is 0. macOS
// keeps a native full-screen window below the notch: it cuts any taller frame
// to that height. So the window leaves native full screen, or never enters it,
// and gets the screen's whole frame with the menu bar and Dock hidden; BG3
// already raises its window above the menu bar (level 25) while it is key. A
// window of the picture's size would do for 16:10, but macOS composites one that
// does not fill the screen, at a fixed refresh rate: a cap of 80 fps then showed
// 60 on a 120 Hz ProMotion panel. Other displays, and pictures with black at their
// sides, stay in native full screen, where custom-menu's FullscreenFit keeps
// their shape.

namespace {
namespace Layout = BG3MFXBuild::NotchArea::Layout;
#include "features/notch-area/CoveredElements.h"

// The notch's share of the screen's height while the window covers it, else 0.
std::atomic<float> notchShare{0};

// The UI part. Everything below runs on the thread that updates BG3's view.
struct Thickness { float left, top, right, bottom; }; // Noesis::Thickness
// The Noesis::View BG3's UI manager last rendered.
std::atomic<uintptr_t> mainView{0};
void (*managerRender)(void *manager);
bool (*viewUpdate)(void *view, double time);
const char *(*getName)(const void *element);
float (*getActualHeight)(const void *element);
const Thickness &(*getMargin)(const void *element);
void (*setMargin)(void *element, const Thickness &margin);
unsigned (*getChildrenCount)(const void *visual);
void *(*getChild)(const void *visual, unsigned index);

bool named(const void *element, const char *name) {
    const char *actual = element ? getName(element) : nullptr;
    return actual && strcmp(actual, name) == 0;
}
void *namedChild(const void *element, const char *name) {
    void *child = element && getChildrenCount(element) ? getChild(element, 0) : nullptr;
    return named(child, name) ? child : nullptr;
}
// The grid of widgets in BG3's view: CanvasRoot > ViewboxRoot > Decorator > ContentRoot.
void *widgetGrid(void *view) {
    void *root = *reinterpret_cast<void **>(static_cast<char *>(view) + Layout::ViewContent);
    if (!named(root, "CanvasRoot")) return nullptr;
    void *viewbox = namedChild(root, "ViewboxRoot");
    void *decorator = viewbox && getChildrenCount(viewbox) ? getChild(viewbox, 0) : nullptr;
    return namedChild(decorator, "ContentRoot");
}

// The elements of one widget, nearest to its root first.
struct Node { void *element; int parent; unsigned index; };
constexpr size_t maximumNodes = 1024, unnamedWidgetNodes = 160;
Node nodes[maximumNodes];

// The notch's height in the UI's units now and before the last change.
float notchHeight, earlierNotchHeight;
float shift(const CoveredElement &covered, float notch) {
    return notch > 0 ? std::max(0.0f, std::round(notch) + notchGap - covered.clear) : 0;
}
void move(const CoveredElement &covered, int found) {
    void *element = nodes[found].element;
    unsigned index = nodes[found].index;
    for (int i = 0; i < covered.up; ++i) {
        if (nodes[found].parent < 0) return;
        found = nodes[found].parent;
        element = nodes[found].element;
        index = nodes[found].index;
    }
    const int parentNode = nodes[found].parent;
    void *parent = parentNode < 0 ? nullptr : nodes[parentNode].element;
    if (covered.sibling) {
        const int sibling = static_cast<int>(index) + covered.sibling;
        if (!parent || sibling < 0 || static_cast<unsigned>(sibling) >= getChildrenCount(parent)) return;
        element = getChild(parent, static_cast<unsigned>(sibling));
    }
    if (!element) return;
    Thickness margin = getMargin(element);
    const bool moves = !covered.parentTop || (parent && getMargin(parent).top >= covered.parentTop);
    const float top = covered.top + (moves ? shift(covered, notchHeight) : 0);
    if (margin.top == top) return;
    // Only from a margin known here: the layout's own, or one set here before.
    if (margin.top != covered.top && margin.top != covered.top + shift(covered, notchHeight) &&
        margin.top != covered.top + shift(covered, earlierNotchHeight))
        return;
    margin.top = top;
    setMargin(element, margin);
}
void moveIn(void *widget, const char *name, size_t limit) {
    uint64_t wanted = 0;
    for (size_t i = 0; i < std::size(coveredElements); ++i)
        if (name ? coveredElements[i].widget && !strcmp(coveredElements[i].widget, name) : !coveredElements[i].widget)
            wanted |= 1ull << i;
    if (!wanted) return;
    nodes[0] = {widget, -1, 0};
    size_t count = 1;
    for (size_t at = 0; at < count && wanted; ++at) {
        void *element = nodes[at].element;
        const char *elementName = getName(element);
        if (elementName && *elementName)
            for (size_t i = 0; i < std::size(coveredElements); ++i)
                if (wanted >> i & 1 && !strcmp(coveredElements[i].anchor, elementName)) {
                    wanted &= ~(1ull << i);
                    move(coveredElements[i], static_cast<int>(at));
                }
        const unsigned children = getChildrenCount(element);
        for (unsigned i = 0; i < children && count < limit; ++i)
            if (void *child = getChild(element, i)) nodes[count++] = {child, static_cast<int>(at), i};
    }
}
bool listed(const char *name) {
    for (const CoveredElement &covered : coveredElements)
        if (covered.widget && !strcmp(covered.widget, name)) return true;
    return false;
}
void moveCoveredElements(void *view) {
    static bool moved;
    const float share = notchShare.load(std::memory_order_relaxed);
    if (!moved && !(share > 0)) return;
    void *grid = widgetGrid(view);
    if (!grid) return;
    const float height = getActualHeight(grid);
    if (!(height > 0)) return;
    moved = true;
    const float notch = share * height;
    // Widgets without a listed name are searched only while they may still be
    // loading: for some frames after the set of widgets or the notch changed.
    static uint64_t widgetsBefore;
    static int framesLeft;
    if (notch != notchHeight) {
        earlierNotchHeight = notchHeight;
        notchHeight = notch;
        framesLeft = framesToLoad;
    }
    const unsigned widgets = getChildrenCount(grid);
    uint64_t hash = widgets;
    for (unsigned i = 0; i < widgets; ++i) hash = hash * 1099511628211ull ^ reinterpret_cast<uintptr_t>(getChild(grid, i));
    if (hash != widgetsBefore) {
        widgetsBefore = hash;
        framesLeft = framesToLoad;
    }
    for (unsigned i = 0; i < widgets; ++i) {
        void *widget = getChild(grid, i);
        if (!widget) continue;
        const char *name = getName(widget);
        if (name && listed(name)) moveIn(widget, name, maximumNodes);
        else if (framesLeft > 0) moveIn(widget, nullptr, unnamedWidgetNodes);
    }
    if (framesLeft > 0) --framesLeft;
}
void managerRenderHook(void *manager) {
    const uintptr_t view = *reinterpret_cast<uintptr_t *>(static_cast<char *>(manager) + Layout::ManagerView);
    mainView.store(view ? view - Layout::ViewInterface : 0, std::memory_order_relaxed);
    managerRender(manager);
}
bool viewUpdateHook(void *view, double time) {
    if (reinterpret_cast<uintptr_t>(view) == mainView.load(std::memory_order_relaxed)) moveCoveredElements(view);
    return viewUpdate(view, time);
}
const char *hookInterface(intptr_t slide) {
    if (!slide) return "this BG3 build is not supported";
    const auto &native = BG3MFXBuild::Active().NotchArea;  // selected whenever there is a slide
    getName = reinterpret_cast<decltype(getName)>(native.GetName + slide);
    getActualHeight = reinterpret_cast<decltype(getActualHeight)>(native.GetActualHeight + slide);
    getMargin = reinterpret_cast<decltype(getMargin)>(native.GetMargin + slide);
    setMargin = reinterpret_cast<decltype(setMargin)>(native.SetMargin + slide);
    getChildrenCount = reinterpret_cast<decltype(getChildrenCount)>(native.GetChildrenCount + slide);
    getChild = reinterpret_cast<decltype(getChild)>(native.GetChild + slide);
    const uintptr_t islands = BG3MFXBuild::HeaderPadding + slide + BG3MFXBuild::Islands::NotchArea.offset;
    const uintptr_t renderIsland = islands, updateIsland = islands + BG3MFXEntryIslandBytes;
    managerRender = reinterpret_cast<decltype(managerRender)>(renderIsland + BG3MFXEntryOriginalOffset);
    viewUpdate = reinterpret_cast<decltype(viewUpdate)>(updateIsland + BG3MFXEntryOriginalOffset);
    if (const char *failure = BG3MFXHookEntry(native.ManagerRender + slide, native.ManagerRenderFirst, renderIsland,
                                              reinterpret_cast<void *>(managerRenderHook)))
        return failure;
    return BG3MFXHookEntry(native.ViewUpdate + slide, native.ViewUpdateFirst, updateIsland,
                           reinterpret_cast<void *>(viewUpdateHook));
}

// The window part, on the main thread.
IMP originalToggleFullScreen;
__weak NSWindow *coveringWindow;      // drawn over the whole screen
__weak NSWindow *transitioningWindow; // entering or leaving native full screen
__weak NSWindow *leavingWindow;       // taken out of native full screen here
CGDirectDisplayID coveredDisplay;
IMP originalDidChangeScreen;

bool isGameWindow(NSWindow *window) {
    Class type = NSClassFromString(@"LSWindow");
    return type && [window isKindOfClass:type];
}
// The window's screen; before it is first ordered in, the screen under its frame.
// A covering window stays on the display it covers: while Fullscreen changes the
// display's mode, the old frame can reach over to another screen.
CGDirectDisplayID displayOf(NSScreen *screen) { return [screen.deviceDescription[@"NSScreenNumber"] unsignedIntValue]; }
NSScreen *screenOf(NSWindow *window) {
    if (window == coveringWindow)
        for (NSScreen *screen in NSScreen.screens)
            if (displayOf(screen) == coveredDisplay) return screen;
    if (NSScreen *screen = window.screen) return screen;
    const NSPoint center = NSMakePoint(NSMidX(window.frame), NSMidY(window.frame));
    for (NSScreen *screen in NSScreen.screens)
        if (NSPointInRect(center, screen.frame)) return screen;
    return nil;
}
// Whether a picture has the shape of the whole screen, to the two points that
// the rounding of scaled display modes takes.
bool fillsScreen(NSSize picture, NSSize screen) {
    if (!(picture.width > 0 && picture.height > 0 && screen.width > 0 && screen.height > 0)) return false;
    const CGFloat fit = std::min(screen.width / picture.width, screen.height / picture.height);
    return screen.width - picture.width * fit < 2 && screen.height - picture.height * fit < 2;
}

// The size of BG3's picture in a Borderless or Fullscreen window. Fullscreen has
// none of its own: the resolution is the drawable's size, and the display's mode.
bool pictureIn(NSWindow *window, NSSize &size) {
    if (!BG3MFXBorderlessPicture(window, size)) return false;
    if (size.width > 0 && size.height > 0) return true;
    CALayer *layer = window.contentView.layer;
    if (![layer isKindOfClass:CAMetalLayer.class]) return false;
    size = static_cast<CAMetalLayer *>(layer).drawableSize;
    return true;
}
// The picture's place in a window over the whole screen, or an empty rect when it
// should not have one. On the built-in display both modes do, also in display modes
// without the notch: going to or from native full screen changes spaces, which
// macOS refuses while another space closes. BG3 takes the mouse's place in the window
// for that in its view, so the view has to start at the window's left and bottom:
// no black at the sides.
NSRect pictureOver(NSWindow *window, NSSize picture) {
    NSScreen *screen = screenOf(window);
    if (!screen || !CGDisplayIsBuiltin(displayOf(screen))) return NSZeroRect;
    const NSRect whole = NSMakeRect(0, 0, screen.frame.size.width, screen.frame.size.height);
    // The game's "Scale to fit below built-in camera": macOS scales native full screen to
    // the space below the notch, and the safe area has no notch though the display mode has
    // the panel's shape. Modes of another shape have none either, but need no scaling.
    const CGSize panel = CGDisplayScreenSize(displayOf(screen)); // in millimeters
    const bool panelShape = std::abs(whole.size.width * panel.height - whole.size.height * panel.width) <
                            0.01 * whole.size.width * panel.height;
    if (!(screen.safeAreaInsets.top > 0) && !NSIsEmptyRect(screen.auxiliaryTopLeftArea) && panelShape) return NSZeroRect;
    NSSize borderless;
    if (!BG3MFXBorderlessPicture(window, borderless)) return NSZeroRect;
    // Fullscreen's resolution is the display's mode, now or in a moment.
    if (!(borderless.width > 0 && borderless.height > 0) || fillsScreen(picture, whole.size)) return whole;
    const NSSize below = BG3MFXPictureBelowNotch(screen, picture).size;
    return whole.size.width - below.width < 2 ? NSMakeRect(0, 0, whole.size.width, below.height) : NSZeroRect;
}
void toggleNative(NSWindow *window) {
    reinterpret_cast<void (*)(id, SEL, id)>(originalToggleFullScreen)(window, @selector(toggleFullScreen:), nil);
}
// Going in or out of full screen leaves the window as first responder, so that
// BG3's view would miss the keys and the first click.
void focusView(NSWindow *window) {
    if (window.isKeyWindow && !window.attachedSheet && (!window.firstResponder || window.firstResponder == window))
        [window makeFirstResponder:window.contentView];
}
void cover(NSWindow *window, NSRect picture) {
    NSScreen *screen = screenOf(window);
    if (!screen) return;
    if (window != coveringWindow) {
        // BG3's delegate records the cursor capture, display and display rect
        // that native full screen would; its options are replaced below.
        id<NSWindowDelegate> delegate = window.delegate;
        if ([delegate respondsToSelector:@selector(window:willUseFullScreenPresentationOptions:)])
            [delegate window:window willUseFullScreenPresentationOptions:NSApp.presentationOptions];
        coveringWindow = window;
        coveredDisplay = displayOf(screen);
    }
    const NSApplicationPresentationOptions options = NSApplicationPresentationHideDock | NSApplicationPresentationHideMenuBar;
    // In its own space macOS keeps the options that the space's window asks for.
    if (!BG3MFXSpaceActive() && NSApp.presentationOptions != options) NSApp.presentationOptions = options;
    if (!NSEqualRects(window.frame, screen.frame)) [window setFrame:screen.frame display:YES];
    // BG3 and AppKit give the view the whole window; the rest of the window is black.
    if (!NSEqualRects(window.contentView.frame, picture)) window.contentView.frame = picture;
    if (![window.backgroundColor isEqual:NSColor.blackColor]) window.backgroundColor = NSColor.blackColor;
    BG3MFXSpaceEnter(window, screen);
    focusView(window);
    const bool overNotch = NSMaxY(picture) >= screen.frame.size.height;
    notchShare.store(overNotch ? screen.safeAreaInsets.top / screen.frame.size.height : 0, std::memory_order_relaxed);
}
void uncover(NSWindow *window) {
    if (!window || window != coveringWindow) return;
    coveringWindow = nil;
    if (!BG3MFXSpaceActive()) NSApp.presentationOptions = NSApplicationPresentationDefault; // as BG3 leaves native full screen
    notchShare.store(0, std::memory_order_relaxed);
}
// Puts the window where its resolution belongs.
void arrange(NSWindow *window) {
    NSSize picture;
    // BindSurface takes the view out of the window for a moment.
    if (!window || window == transitioningWindow || !isGameWindow(window) || !screenOf(window) || !pictureIn(window, picture)) return;
    const NSRect place = pictureOver(window, picture);
    const bool covers = !NSIsEmptyRect(place);
    if (window.styleMask & NSWindowStyleMaskFullScreen) {
        if (!covers || window == leavingWindow) return;
        leavingWindow = window;
        toggleNative(window);
    } else if (window == coveringWindow || window == leavingWindow) {
        leavingWindow = nil;
        if (covers) {
            cover(window, place);
        } else if (BG3MFXSpaceActive()) {
            BG3MFXSpaceLeave(^{
                uncover(window);
                leavingWindow = window; // arranged as its resolution is then
                arrange(window);
            });
        } else {
            uncover(window);
            toggleNative(window);
        }
    }
}
void arrangeSoon(NSWindow *window) {
    dispatch_async(dispatch_get_main_queue(), ^{ arrange(window); });
}
void toggleFullScreen(NSWindow *window, SEL selector, id sender) {
    NSSize picture;
    if (NSThread.isMainThread && window.styleMask == NSWindowStyleMaskBorderless &&
        pictureIn(window, picture)) {
        if (const NSRect place = pictureOver(window, picture); !NSIsEmptyRect(place)) {
            cover(window, place);
            return;
        }
    }
    if (window == coveringWindow) {
        BG3MFXSpaceLeave(^{});
        uncover(window);
    }
    reinterpret_cast<void (*)(id, SEL, id)>(originalToggleFullScreen)(window, selector, sender);
}
bool wrapToggleFullScreen() {
    Class type = NSClassFromString(@"LSWindow");
    SEL selector = @selector(toggleFullScreen:);
    Method method = type ? class_getInstanceMethod(type, selector) : nullptr;
    const char *encoding = method ? method_getTypeEncoding(method) : nullptr;
    if (!encoding || method_getNumberOfArguments(method) != 3 || encoding[0] != 'v') return false;
    originalToggleFullScreen = method_getImplementation(method);
    // LSWindow inherits it: this adds an override for LSWindow only.
    class_replaceMethod(type, selector, reinterpret_cast<IMP>(toggleFullScreen), encoding);
    return true;
}
// A resolution change sets the picture's size, but not always another window frame.
bool wrapPictureSize() {
    Class type = NSClassFromString(@"LSMTLView");
    SEL selector = NSSelectorFromString(@"setFakeWidth:fakeHeight:");
    Method method = type ? class_getInstanceMethod(type, selector) : nullptr;
    if (!method || method_getNumberOfArguments(method) != 4) return false;
    for (unsigned i : {2u, 3u}) {
        char argument[8] = {};
        method_getArgumentType(method, i, argument, sizeof argument);
        if (strcmp(argument, "I") && strcmp(argument, "i")) return false;
    }
    auto original = reinterpret_cast<void (*)(id, SEL, unsigned, unsigned)>(method_getImplementation(method));
    method_setImplementation(method, imp_implementationWithBlock(^(NSView *view, unsigned width, unsigned height) {
        original(view, selector, width, height);
        dispatch_async(dispatch_get_main_queue(), ^{ arrange(view.window); });
    }));
    return true;
}
// BG3 quits when its window reaches another display with another size. The covering
// window does not change displays, but macOS can say so during a mode change.
void didChangeScreen(id view, SEL selector, NSNotification *note) {
    if (note.object && note.object == coveringWindow) return;
    reinterpret_cast<void (*)(id, SEL, id)>(originalDidChangeScreen)(view, selector, note);
}
// AppKit tells only the delegate of a transition that failed.
void didFailTransition(id, SEL, NSWindow *window) {
    transitioningWindow = nil;
    leavingWindow = nil;
    if (!(window.styleMask & NSWindowStyleMaskFullScreen) && window != coveringWindow) leavingWindow = window; // arranged again below
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{ arrange(window); });
}
bool wrapDelegate() {
    Class type = NSClassFromString(@"LSMTLView");
    Method method = type ? class_getInstanceMethod(type, @selector(windowDidChangeScreen:)) : nullptr;
    if (!method) return false;
    originalDidChangeScreen = method_setImplementation(method, reinterpret_cast<IMP>(didChangeScreen));
    for (SEL selector : {@selector(windowDidFailToEnterFullScreen:), @selector(windowDidFailToExitFullScreen:)})
        class_addMethod(type, selector, reinterpret_cast<IMP>(didFailTransition), "v@:@");
    return true;
}
void observeWindows() {
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    for (NSNotificationName name in @[NSWindowWillEnterFullScreenNotification, NSWindowWillExitFullScreenNotification])
        [center addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification *note) {
            if (isGameWindow(note.object)) transitioningWindow = note.object;
        }];
    for (NSNotificationName name in @[NSWindowDidEnterFullScreenNotification, NSWindowDidExitFullScreenNotification])
        [center addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification *note) {
            NSWindow *window = note.object;
            if (!isGameWindow(window)) return;
            transitioningWindow = nil;
            // After BG3's own windowDidExitFullScreen:, which clears the presentation options.
            dispatch_async(dispatch_get_main_queue(), ^{
                if (window.styleMask & NSWindowStyleMaskFullScreen) {
                    leavingWindow = nil;
                    focusView(window);
                }
                arrange(window);
            });
        }];
    for (NSNotificationName name in @[NSWindowDidMoveNotification, NSWindowDidResizeNotification, NSWindowDidChangeScreenNotification])
        [center addObserverForName:name object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
            if (note.object == coveringWindow) arrangeSoon(note.object);
        }];
    // BG3 and AppKit give the view the whole window again at a resolution change.
    [center addObserverForName:NSViewFrameDidChangeNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        NSView *view = note.object;
        Class type = NSClassFromString(@"LSMTLView");
        if (type && [view isKindOfClass:type]) dispatch_async(dispatch_get_main_queue(), ^{
            if (view.window && view.window == coveringWindow) arrange(view.window);
        });
    }];
    // BG3 may close its window off the main thread.
    [center addObserverForName:NSWindowWillCloseNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        NSWindow *closing = note.object;
        void (^release)(void) = ^{
            if (!closing || closing != coveringWindow) return;
            // At once: kept for BG3's next window, the space took the focus from the game.
            BG3MFXSpaceLeave(^{});
            uncover(closing);
        };
        if (NSThread.isMainThread) release();
        else dispatch_async(dispatch_get_main_queue(), release);
    }];
    [center addObserverForName:NSApplicationDidChangeScreenParametersNotification object:nil
                         queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *) {
        for (NSWindow *window in NSApp.windows)
            if (isGameWindow(window)) arrangeSoon(window);
    }];
}

BOOL installNotchArea(const BG3MFXFeatureContext &context, NSError **error) {
    // The UI first: without it the notch would hide parts of the game's UI.
    const char *failure = hookInterface(context.slide);
    if (!failure && !wrapPictureSize()) failure = "LSMTLView's setFakeWidth:fakeHeight: is not the expected method";
    if (!failure && !wrapDelegate()) failure = "LSMTLView has no windowDidChangeScreen:";
    if (!failure && !wrapToggleFullScreen()) failure = "LSWindow's toggleFullScreen: is not the expected method";
    if (failure) {
        if (error) *error = [NSError errorWithDomain:@"BG3MFXNotchArea" code:1
                                            userInfo:@{NSLocalizedDescriptionKey: @(failure)}];
        return NO;
    }
    observeWindows();
    return YES;
}
const char *const notchAreaRequires[] = {"custom-menu", nullptr};
}
BG3MFX_FEATURE(notchArea, {"notch-area", notchAreaRequires, false, installNotchArea, nullptr});

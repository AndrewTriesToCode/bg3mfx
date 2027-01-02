#import "features/custom-menu/FullscreenFit.h"
#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#include <objc/runtime.h>
#include <algorithm>
#include <cmath>
#include <cstring>

// BG3's Borderless mode is macOS full screen, and its Resolution only sets the
// size of the picture, which is stretched over the window. Two repairs, both
// by giving the full-screen window another frame (BG3 scales the picture and
// the mouse position to the window, whatever its size):
//
// - At startup BindSurface sizes the window to the whole screen, notch strip
//   included (1728x1117 pt on a 16-inch MacBook Pro), before AppKit's
//   full-screen transition; the transition keeps that height but puts the top
//   under the notch, at y = -33, so the bottom 33 pt were off screen until a
//   resolution change set the frame again, which AppKit fits below the notch
//   (1728x1084).
// - The space below the notch is not the shape of any resolution BG3 lists, so
//   16:10 was stretched by 0.4%, and others by much more. In Borderless the
//   window gets the largest frame with the picture's shape, at the bottom of
//   the space and centered; macOS leaves the rest black.
//
// Part of custom-menu (the Video settings repairs).

namespace {
// BG3's view, LSMTLView: the picture's size in pixels, which is 0 except in
// Borderless, and whether the cursor is kept inside the view.
Ivar pictureWidth, pictureHeight, captureCursor;
template<class T> T &field(NSView *view, Ivar ivar) {
    return *reinterpret_cast<T *>(static_cast<char *>((__bridge void *)view) + ivar_getOffset(ivar));
}
Ivar ivarOf(Class type, const char *name, const char *encoding) {
    Ivar ivar = type ? class_getInstanceVariable(type, name) : nullptr;
    return ivar && ivar_getTypeEncoding(ivar) && !strcmp(ivar_getTypeEncoding(ivar), encoding) ? ivar : nullptr;
}
// The picture's size in Borderless, or zero.
NSSize pictureSize(NSWindow *window) {
    NSSize size;
    return BG3MFXBorderlessPicture(window, size) ? size : NSZeroSize;
}
bool isFullScreenGameWindow(NSWindow *window) {
    Class type = NSClassFromString(@"LSWindow");
    return type && [window isKindOfClass:type] && (window.styleMask & NSWindowStyleMaskFullScreen) && window.screen;
}
// The screen below its notch: the bottom of the areas beside the camera
// housing (auxiliaryTopLeftArea, 1084 pt up on a 16-inch MacBook Pro), with the
// full width and bottom. The visible frame is not this: it excludes the menu
// bar until the full-screen space is shown. With the app's "Scale to fit below
// built-in camera" on, that area is the same but the safe area has no notch:
// the window is then the whole screen, which macOS scales below the camera.
NSRect belowNotch(NSScreen *screen) {
    NSRect frame = screen.frame, beside = screen.auxiliaryTopLeftArea;
    if (screen.safeAreaInsets.top > 0 && !NSIsEmptyRect(beside) && NSMinY(beside) > NSMinY(frame))
        frame.size.height = NSMinY(beside) - NSMinY(frame);
    return frame;
}
// The largest frame in `area` with the picture's shape, in whole pixels: at the
// bottom, so that the black above joins the notch strip, and centered.
NSRect pictureFrame(NSRect area, NSSize picture, CGFloat scale) {
    const CGFloat fit = std::min(area.size.width / picture.width, area.size.height / picture.height);
    const CGFloat width = std::round(picture.width * fit * scale) / scale, height = std::round(picture.height * fit * scale) / scale;
    return NSMakeRect(NSMinX(area) + std::floor((area.size.width - width) / 2), NSMinY(area), width, height);
}
NSRect asked, given; // fit's last
void fit(NSWindow *window) {
    if (!isFullScreenGameWindow(window)) return;
    NSScreen *screen = window.screen;
    const NSRect area = belowNotch(screen), frame = window.frame;
    const NSSize picture = pictureSize(window);
    if (NSIsEmptyRect(area)) return;
    NSRect target = area;
    if (picture.width > 0 && picture.height > 0) target = pictureFrame(area, picture, screen.backingScaleFactor);
    else if (NSMinY(frame) >= NSMinY(screen.frame) - 0.5) return; // Fullscreen: only the bottom off screen
    // If AppKit gave the window another frame than the one asked for, asking again would not end.
    if (NSEqualRects(frame, target) || (NSEqualRects(asked, target) && NSEqualRects(given, frame))) return;
    [window setFrame:target display:YES];
    // AppKit can keep the window a point lower than the notch: fit the shape in the height it gave.
    if (picture.height > 0 && window.frame.size.height < target.size.height) {
        NSRect lower = area;
        lower.size.height = window.frame.size.height;
        [window setFrame:pictureFrame(lower, picture, screen.backingScaleFactor) display:YES];
    }
    asked = target;
    given = window.frame;
}

// BG3 keeps the cursor inside its view by moving it to the same position from
// the screen's top left corner, which is wrong for a window that is not there:
// beside a black bar the cursor jumped. This moves it to the nearest position in the view.
void keepCursorInside(NSView *view, NSPoint at) {
    NSScreen *screen = view.window.screen;
    const NSSize size = view.frame.size;
    const NSPoint inside = [view.window convertPointToScreen:NSMakePoint(std::clamp(at.x, 0.0, std::max(size.width - 1, 0.0)),
                                                                         std::clamp(at.y, 1.0, std::max(size.height - 1, 1.0)))];
    CGDisplayMoveCursorToPoint([screen.deviceDescription[@"NSScreenNumber"] unsignedIntValue],
                               CGPointMake(inside.x - NSMinX(screen.frame), NSMaxY(screen.frame) - inside.y));
    // After such a move macOS ignores the mouse for 0.25 s, which stopped the cursor
    // while it was pushed along the edge. This ends that at once.
    CGAssociateMouseAndMouseCursorPosition(true);
}
// The height of the black above the picture in a borderless window taller than it (notch-area).
CGFloat blackAbove(NSView *view) {
    NSWindow *window = view.window;
    if (!window || window.styleMask != NSWindowStyleMaskBorderless || !field<unsigned>(view, pictureWidth)) return 0;
    return std::max(window.frame.size.height - view.frame.size.height, 0.0);
}
void wrapMouse(Class type, SEL selector) {
    Method method = class_getInstanceMethod(type, selector);
    if (!method) return;
    auto original = reinterpret_cast<void (*)(id, SEL, NSEvent *)>(method_getImplementation(method));
    IMP wrapper = imp_implementationWithBlock(^(NSView *view, NSEvent *event) {
        const NSPoint at = event.locationInWindow;
        const NSSize size = view.frame.size;
        bool &capture = field<bool>(view, captureCursor);
        const CGFloat above = blackAbove(view);
        // Nothing is in the black: the cursor stops at the picture's top edge, also when BG3 does not keep it inside.
        const bool inBlack = at.x >= 0 && at.x < size.width && at.y > size.height && at.y <= size.height + above;
        const bool inside = at.x >= 0 && at.x < size.width && at.y >= 0 && at.y <= size.height;
        if (inside || !(capture || inBlack) || !(above > 0 || isFullScreenGameWindow(view.window)) ||
            !field<unsigned>(view, pictureWidth)) {
            original(view, selector, event);
            // BG3 moves a captured cursor back itself.
            if (capture && !inside) CGAssociateMouseAndMouseCursorPosition(true);
            return;
        }
        keepCursorInside(view, at);
        const bool captured = capture;
        capture = false; // BG3's own move
        original(view, selector, event);
        capture = captured;
    });
    class_replaceMethod(type, selector, wrapper, method_getTypeEncoding(method));
}
}

bool BG3MFXBorderlessPicture(NSWindow *window, NSSize &size) {
    NSView *view = window.contentView;
    Class type = NSClassFromString(@"LSMTLView");
    if (!pictureWidth || !pictureHeight || !type || ![view isKindOfClass:type]) return false;
    size = NSMakeSize(field<unsigned>(view, pictureWidth), field<unsigned>(view, pictureHeight));
    return true;
}

NSRect BG3MFXPictureBelowNotch(NSScreen *screen, NSSize picture) {
    return pictureFrame(belowNotch(screen), picture, screen.backingScaleFactor);
}

void BG3MFXInstallFullscreenFit() {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Class type = NSClassFromString(@"LSMTLView");
        pictureWidth = ivarOf(type, "fakeWidth", "I");
        pictureHeight = ivarOf(type, "fakeHeight", "I");
        captureCursor = ivarOf(type, "captureCursor", "B");
        if (pictureWidth && captureCursor)
            for (SEL selector : {@selector(mouseMoved:), @selector(mouseDragged:), @selector(otherMouseDragged:)})
                wrapMouse(type, selector);
        // After the transition, and again when BG3 (a resolution change) or AppKit changes the frame later.
        for (NSNotificationName name in @[NSWindowDidEnterFullScreenNotification, NSWindowDidMoveNotification, NSWindowDidResizeNotification])
            [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:NSOperationQueue.mainQueue
                                                        usingBlock:^(NSNotification *note) {
                NSWindow *window = note.object;
                if ([note.name isEqualToString:NSWindowDidEnterFullScreenNotification]) asked = NSZeroRect;
                dispatch_async(dispatch_get_main_queue(), ^{ fit(window); });
            }];
    });
}

#import "features/notch-area/GameSpace.h"

// The black window behind the game's. It has the keyboard only on the way back
// to its space.
@interface BG3MFXSpaceWindow : NSWindow <NSWindowDelegate>
@end

namespace {
constexpr int maximumFailures = 4;
BG3MFXSpaceWindow *host;
bool entered;            // the host's transition has ended
bool returning;          // to the space, after the app was activated elsewhere
int failures;            // of the host's transition, for this window
__weak NSWindow *member; // the game's window
NSWindowCollectionBehavior memberBehavior; // BG3's own

// As the host's child the window goes where the host goes: macOS moves both at once.
void attach(NSWindow *window) {
    const NSInteger level = window.level;
    window.collectionBehavior = NSWindowCollectionBehaviorFullScreenAuxiliary;
    [host addChildWindow:window ordered:NSWindowAbove];
    window.level = level; // the host's until here
}
void detach() {
    NSWindow *window = member;
    if (!window) return;
    const NSInteger level = window.level;
    if (window.parentWindow && window.parentWindow == host) [host removeChildWindow:window];
    window.level = level;
    window.collectionBehavior = memberBehavior;
}
void end() {
    BG3MFXSpaceWindow *ending = host;
    host = nil;
    entered = returning = false;
    ending.delegate = nil;
    [ending close];
    // Without the space, a window that still covers the screen needs them hidden.
    NSApp.presentationOptions = member ? NSApplicationPresentationHideDock | NSApplicationPresentationHideMenuBar
                                       : NSApplicationPresentationDefault;
}
// Activating an app shows the space of its key window, but macOS does not count an
// auxiliary window: after Cmd-Tab or a click in the Dock the desktop stayed. The
// black window counts, so it takes the keyboard until its space is shown.
void returned() {
    if (!returning || !host.isOnActiveSpace) return;
    returning = false;
    if (NSWindow *window = member) [window makeKeyAndOrderFront:nil];
}
void comeBack() {
    if (!entered || !member || host.isOnActiveSpace) return;
    returning = true;
    [host makeKeyAndOrderFront:nil];
}
void watchSpaces() {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        [NSWorkspace.sharedWorkspace.notificationCenter
            addObserverForName:NSWorkspaceActiveSpaceDidChangeNotification object:nil queue:NSOperationQueue.mainQueue
                    usingBlock:^(NSNotification *) { returned(); }];
        [NSNotificationCenter.defaultCenter
            addObserverForName:NSApplicationDidBecomeActiveNotification object:nil queue:NSOperationQueue.mainQueue
                    usingBlock:^(NSNotification *) { comeBack(); }];
    });
}
}

@implementation BG3MFXSpaceWindow
- (BOOL)canBecomeKeyWindow { return returning; }
- (BOOL)canBecomeMainWindow { return NO; }
- (NSApplicationPresentationOptions)window:(NSWindow *)window
      willUseFullScreenPresentationOptions:(NSApplicationPresentationOptions)proposed {
    // Hidden, not shown at the screen's edges, where the cursor goes in the game.
    return NSApplicationPresentationFullScreen | NSApplicationPresentationHideDock | NSApplicationPresentationHideMenuBar;
}
- (void)windowDidEnterFullScreen:(NSNotification *)note {
    entered = true;
    failures = 0;
}
// As macOS does while another space closes, such as that of BG3's last window.
- (void)windowDidFailToEnterFullScreen:(NSWindow *)window {
    if (window != host) return;
    detach();
    end();
    ++failures;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (NSWindow *game = member; game && game.screen) BG3MFXSpaceEnter(game, game.screen);
    });
}
@end

void BG3MFXSpaceEnter(NSWindow *window, NSScreen *screen) {
    if (window != member) {
        detach();
        member = window;
        memberBehavior = window.collectionBehavior;
        failures = 0;
        if (host) attach(window);
    }
    if (host || failures >= maximumFailures) return;
    watchSpaces();
    host = [[BG3MFXSpaceWindow alloc] initWithContentRect:screen.frame styleMask:NSWindowStyleMaskBorderless
                                                  backing:NSBackingStoreBuffered defer:NO];
    host.releasedWhenClosed = NO;
    host.backgroundColor = NSColor.blackColor;
    host.collectionBehavior = NSWindowCollectionBehaviorFullScreenPrimary;
    host.delegate = host;
    [host orderWindow:NSWindowBelow relativeTo:window.windowNumber];
    attach(window);
    [host toggleFullScreen:nil];
}
void BG3MFXSpaceLeave(void (^then)(void)) {
    detach();
    member = nil;
    if (!host) {
        then();
        return;
    }
    end();
    dispatch_async(dispatch_get_main_queue(), then);
}
bool BG3MFXSpaceActive(void) { return host != nil; }

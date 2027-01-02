#pragma once
#import <AppKit/AppKit.h>

// A Mission Control space of its own for the window that covers the whole screen.
// macOS gives one only to a window in native full screen, which it keeps below
// the notch. So a black window goes into native full screen, with the game's over
// it as its child. Main thread only.

// Brings `window` into the space, made first when there is none. If macOS does not
// make it, the window stays where it is. Idempotent.
void BG3MFXSpaceEnter(NSWindow *window, NSScreen *screen);
// Ends the space; `then` runs when its window is gone. At once without one.
void BG3MFXSpaceLeave(void (^then)(void));
// Whether there is a space, or one is being made.
bool BG3MFXSpaceActive(void);

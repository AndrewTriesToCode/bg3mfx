#pragma once
#import <AppKit/AppKit.h>

// Fits BG3's Borderless (macOS full screen) window: below the notch, where at
// startup its bottom was off screen until a resolution change, and with the
// shape of the chosen resolution, which was stretched over the window; the
// rest is black. Installed by custom-menu.
void BG3MFXInstallFullscreenFit();

// The size in pixels of BG3's picture in `window`: zero except in Borderless.
// False when the window does not hold BG3's view now.
bool BG3MFXBorderlessPicture(NSWindow *window, NSSize &size);

// Where a picture goes below the notch of `screen`, in screen coordinates: the
// largest frame with its shape, at the bottom and centered.
NSRect BG3MFXPictureBelowNotch(NSScreen *screen, NSSize picture);

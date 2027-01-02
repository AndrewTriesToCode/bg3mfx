# Notch Area

Technical name: `notch-area`.

Opt-in with `BG3MFX_FEATURE_NOTCH_AREA=1` (the `bg3mfx` launcher sets it;
development launches: `--feature notch-area`). Requires custom-menu. Not
native: the window part is AppKit on BG3's `LSWindow`; the UI part hooks BG3
and Noesis functions, on the supported builds only (`SupportedBuild.h`,
`Build::NotchArea`). It does not need the Metal 4 renderer. If either part
cannot be installed, neither is.

## Behavior

On a MacBook with a notch, BG3's Borderless and Fullscreen modes leave the strip
beside the notch black. With this feature the resolution decides, and there is no option:

- **The shape of the whole panel** (3456×2234 or 1728×1117 on a 16-inch MacBook
  Pro): the picture fills the screen, strip included. The notch hides the part behind
  it. The Aspect Ratio option calls this shape "Native"
  ([custom-menu](../custom-menu/README.md#native-aspect-ratio)).
- **Another shape as wide as the panel** (16:10): the picture sits below the notch,
  unstretched, with black above it, where the cursor cannot go.

Both use one window over the whole built-in display, in a Mission Control space of its
own, so changing between Borderless and Fullscreen or between resolutions does not
change spaces. If macOS refuses the space, the window covers the desktop it is on.

These stay in macOS full screen, in the picture's own shape
([custom-menu](../custom-menu/README.md#borderless-fit-repair)): external displays, a
picture with black at its sides, and the game's "Scale to fit below built-in camera".
Windowed is as before.

While the picture is over the notch, the UI that the notch would hide moves
down by what it lacks, plus a small gap: combat's turn order, the portraits of
turn-based mode, the target's name and health below either, the tabs of the
journal, map, options and mod browser, the titles of full-screen menus, and the
poll in dialogues. With a controller, the tab bars and titles do. Backgrounds
and everything that the notch does not touch stay. A mod that replaces one of
these layouts may keep its parts behind the notch.

## Implementation

BG3 creates both windows as a borderless `LSWindow` (style mask 0),
and `cocoa::CocoaWindow::Show` calls `toggleFullScreen:` while the style mask
is 0. macOS does not let a native full-screen window into the strip: it cuts
any frame to the height below the notch, also with `constrainFrameRect:`
overridden or at a higher window level (checked with a test window,
January 1, 2027).

[`NotchArea.mm`](NotchArea.mm) wraps `LSWindow`'s `toggleFullScreen:` and
`LSMTLView`'s `setFakeWidth:fakeHeight:`, which BG3 calls with the picture's
size at a resolution change (zero in Fullscreen, where the resolution is the display's
mode). The window leaves native full screen or never enters it. Instead it:

- calls the window delegate's (`LSMTLView`)
  `window:willUseFullScreenPresentationOptions:`, which records the cursor
  capture, display and display rect that native full screen would;
- hides the menu bar and Dock (`NSApp.presentationOptions`);
- gives the window the screen's whole frame, and BG3's view the picture's place in
  it. BG3 and AppKit give the view the whole window again at a resolution change, so
  its frame is watched.

BG3 already raises an `LSWindow` above the menu bar (level 25) while it is
key, so the window is over the strip only while the game is in front. Going in
or out of native full screen leaves the window as first responder; the view is
made first responder again, or the next click in the options would be lost.

**Why 16:10 gets the whole screen too.** macOS composites a window that does not fill
the screen, at a fixed refresh rate. On a 120 Hz ProMotion panel a cap of 80 fps then
showed 60, and 48 showed 40: the minimum time on screen waited for the next 8.3 ms
refresh.

**The mouse.** BG3 scales the mouse's place in the window by its view's size, so the view
has to start at the window's bottom left. That is why a picture with black at its sides
stays in native full screen. custom-menu's `FullscreenFit` keeps the cursor out of the
black above the picture.

**Changing displays.** The window keeps the display it covers, and BG3's
`windowDidChangeScreen:` is not called for it: BG3 quits when its window reaches
another display with another size, and macOS can report that while Fullscreen
changes the display's mode. After a failed transition the window is arranged
again a second later.

### The space

macOS gives a space only to a window in native full screen. So
[`GameSpace.mm`](GameSpace.mm) puts a black window into native full screen, with
the game's window as its child, so that macOS moves the two together. Two things differ
from a window with a space of its own:

- Activating the app does not bring back the space of a child window. The black window
  takes the keyboard until its space is shown, then hands it to the game's.
- macOS refuses a new space while an old one closes, as when BG3 makes its window anew.
  It is asked again a second later, up to four times.

The space ends when the picture needs native full screen or BG3 closes the window.
Keeping it for BG3's next window took the focus from the game.

### The UI

BG3's UI is one Noesis view: `CanvasRoot`, then `ViewboxRoot` (scaling a
2160-unit-high design to the screen), then `ContentRoot`, a grid of widgets.
Two entry hooks (islands in `Islands::NotchArea`):

- `ui::NoesisUIManager::Render` records the view that BG3 renders.
- `Noesis::View::Update`, on the thread that may change the view's tree, looks
  up the elements listed in [`CoveredElements.h`](CoveredElements.h) in the
  widgets present and sets their top margins.

Each entry names a widget, an element in it that leads to the covered one
(many have no name), the top margin in the layout, and how far down its
contents begin. An element whose margin is not one of those known values is
left alone. Several options pages have no widget name; those are searched only
for 120 frames after the set of widgets changes. Noesis hit-tests in its own
layout, so hover and clicks follow.

Moving BG3's whole UI instead was tried and dropped: full-screen panels and
loading art then sat below a strip of game world.

## Improvement

Not a speedup: it uses the 32 pt strip beside the notch (3% more of a 16-inch
MacBook Pro's panel).

Also, at 16:10 in Borderless a frame rate cap below the refresh rate is shown as set.

In the game, January 1, 2027 (16-inch MacBook Pro, BG3 4.1.1.7854485), user-confirmed:
both shapes in Borderless and Fullscreen, the cursor at 16:10, and the space when
leaving it, coming back and changing modes.

With a test window of BG3's class names on the same screen, and real display mode changes:

- A cap of 80 fps showed 80 (12.5 ms intervals) at 3456×2234, 3456×2160 and 1728×1080,
  against 60 in native full screen and in a window of the picture's size.
- Borderless and Fullscreen in both shapes used one space, never without the picture. The
  window kept the keyboard after Finder was in front, after native full screen, and when it
  was made anew. A new space slides in for 0.5 s, as macOS full screen does.
- The UI lookup, on trees built from the layouts in the game's package, moved the listed
  elements and nothing else, and put them back.

Not checked: MacBooks without a notch, and the game with "Scale to fit" on.

An earlier version, with a tick box and only the combat turn order moved, was
user-confirmed November 26, 2026 (13-inch MacBook Air, BG3 4.1.1.7631656): the
fill, clicks at the top and bottom edges, and the turn order's hover and clicks.

# Custom Menu

Technical name: `custom-menu`.

There is no flag of its own: it is enabled by the features that require it
(metal-hud, metalfx, max-frame-rate, improved-display, power-mode and notch-area). It needs the
supported ARM64 executable. It also repairs four BG3 Video settings problems
(below).

## Behavior

Features add their options to Options → Video and Options → Gameplay through
custom-menu. Without a feature that requires it, those options are BG3's own. If BG3's option
list is not what custom-menu expects, it reports the problem and shows
"bg3mfx options may be unavailable" once. BG3's own options keep working.

### Fullscreen focus repair

After a Video settings change in fullscreen, BG3's options sometimes needed a
second click before a control responded. BG3's `BindSurface` removes its render
view (`LSMTLView`) from the window and sets it back as the content view. That
leaves the window as first responder, so the next click only gave the view its
focus back.

### Borderless fit repair

BG3's Borderless mode is macOS full screen. On a MacBook with a notch, with
the game's "Scale to fit below built-in camera" off, it started with the
bottom of the picture off screen until a resolution change: BG3 sizes the
window to the whole screen, notch strip included (1728×1117 pt on a 16-inch
MacBook Pro), and macOS's full-screen transition keeps that height but puts
the top under the notch, 33 pt down. custom-menu gives the window the frame
below the notch (1728×1084 pt), as a resolution change does.

Borderless also keeps the shape of the chosen resolution. BG3 draws a picture
of that size and stretches it over the window, and the space below the notch
is not the shape of any resolution it lists: 16:10 was stretched by 0.4%, and
others by much more. The window now gets the largest frame with the picture's
shape, at the bottom of the screen and centered, and the rest is black: 4 pt
above a 16:10 picture on a 16-inch MacBook Pro. With Scale to fit on, macOS scales
the whole full-screen space below the camera, and the picture keeps its shape
in it. Fullscreen and Windowed are as before. On a MacBook's own display,
[notch-area](../notch-area/README.md) takes over from this repair for most resolutions.

### Empty Resolution repair

After another Aspect Ratio, Resolution often showed nothing. BG3 fills the list
anew and chooses an entry, but the drop-down, whose old entry is gone, also
sends that nothing is selected, and BG3 applied that last. custom-menu does not
let a drop-down choose nothing, so BG3's choice stays.

### Native aspect ratio

BG3 lists resolutions by their exact ratio, and macOS rounds the sizes of scaled
modes, so a 16-inch MacBook Pro's own shape came as five ratios (1728:1117,
1168:755, 82:53, 1496:967 and 2056:1329). They are now one, "Native", for the
mode that macOS marks as the display's native one; on a 16:9 display that is 16:9.
Ratios of other shapes are as BG3 lists them.

## Implementation

[`CustomMenu.h`](CustomMenu.h) is the API. Features call it from their install:

- `BG3MFXMenuOnBuilt` registers a callback for when BG3 has built the Video
  options. Callbacks run in install order (requirements first, then by name).
- `BG3MFXMenuOnGameplayBuilt` does the same for the Gameplay options. BG3 ignores
  an unknown combo there when it applies them, so there is no wrapper.
- `BG3MFXMenuWrapApplyCombo` wraps the manager's ApplyCombo; each wrapper calls
  the rest of the chain, BG3's own last.
- Item calls add tick boxes and sliders, append combo values, list a combo's
  values with their descriptions (as BG3's Display Mode does), move and dim
  items, and replace selection callbacks. Each uses BG3's observed ARM64 ABI.

[`CustomMenu.mm`](CustomMenu.mm) patches the Video options manager's Init and
ApplyCombo vtable slots, and the Gameplay one's Init, at its activation. That runs after every install and
before BG3 builds a menu. It checks the slots first. Init calls BG3's own,
then validates the option list. It runs the Video callbacks only for the Video
pass, which it recognizes by the Upscaling Type combo (type 3, id 99).

[`RenderViewFocus.mm`](RenderViewFocus.mm), installed with custom-menu, is the
focus repair. It wraps `LSWindow`'s `setContentView:`. When the render view
that had focus is removed and the same view is set back, it makes that view
first responder again. It does this only for the active key window with no
sheet or modal window open. If a different view is set, it stops tracking the
old one without keeping it alive.

[`FullscreenFit.mm`](FullscreenFit.mm), installed with custom-menu, is the
fit repair. After `NSWindowDidEnterFullScreenNotification`, and when the
window moves or is resized later (a resolution change), it sets the frame of a
full-screen `LSWindow`. The picture's size is `LSMTLView`'s `fakeWidth` and
`fakeHeight`, which BG3 sets only in Borderless. The space is the
screen's frame up to the bottom of `auxiliaryTopLeftArea` (the areas beside the
camera housing), or the whole frame when the safe area reports no notch. In
Fullscreen only a window whose bottom is below its screen is moved.

BG3 scales the mouse position to its view, so clicks follow the picture. Its
own way to keep the cursor in the view assumes a window at the screen's top left
corner, so beside a black bar the cursor would jump; the view's mouse-moved and
dragged methods are wrapped to move it to the nearest position in the picture.
macOS then ignores the mouse for 0.25 s. The wrapper ends that at once, also after
BG3's own move, so that the cursor slides along the edge. In notch-area's window it also
keeps the cursor out of the black above a 16:10 picture.

[`ComboSelection.mm`](ComboSelection.mm), installed with custom-menu, is the
empty Resolution repair: an entry hook on
`gui::VMComboBoxSetting::SetFromUISelectedItem` that passes an item through and
drops null.

[`AspectRatios.mm`](AspectRatios.mm), installed with custom-menu, makes the
Native ratio. An entry hook on `ecl::VideoOptionsManager::AddAspectRatioOptions`
first merges the resolutions in the manager's own lists, which every menu and
Apply read, then fills the combo again with the new name. It looks up the ratio
in use by its resolution, since BG3 does so by the exact ratio.

## Improvement

The menu API is not a speedup; it only adds options. The focus repair is a fix:
the Video menu stayed responsive after fullscreen settings changes
(user-confirmed October 16, 2026, BG3 4.1.1.7631656). The API move has not been
re-checked live.
The fit repair showed the
whole picture at startup with Scale to fit off (user-confirmed November 7,
2026, 16-inch MacBook Pro, BG3 4.1.1.7631656).
Keeping the picture's shape, the empty Resolution repair and the Native ratio were
user-confirmed in the game January 1, 2027 (BG3 4.1.1.7854485), on a 16-inch MacBook
Pro and on a Studio Display.

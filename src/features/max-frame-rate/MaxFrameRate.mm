// The max-frame-rate feature: Snap to Native FPS, a checkbox under Max Frame
// Rate's own and above its slider, available while the cap is on. It keeps the
// slider on rates the screen shows evenly. The renderer reads it for each image
// and paces to it (metal4-renderer/Pacing.h).
#include "common/Feature.h"
#import "features/custom-menu/CustomMenu.h"
#import "common/native/SupportedBuild.h"
#import "common/ScreenTiming.h"
#import <Foundation/Foundation.h>
#include "features/metal4-renderer/Pacing.h"
#include "features/metal4-renderer/Renderer.h"
#include <atomic>
#include <string>
namespace {
constexpr uint16_t snapID = 0x7f07, frameCapToggleID = 0x53, frameCapID = 0x54; // the last two are BG3's
NSString *const snapPreference = @"BG3MFXSnapNativeFPS";
std::atomic<bool> snapChecked{false};
BG3MFXMenuCallback capToggleChanged, capChanged; // BG3's own
uintptr_t settingsGlobal;
bool capSaved() { // in BG3's settings, when its tick box is not found
    const char *settings = *reinterpret_cast<const char *const *>(settingsGlobal);
    return settings && settings[BG3MFXBuild::Temporal::Layout::SettingsFrameCapEnabled];
}
// Item ids are unique only per type: the cap's items are not combos.
void *findCapItem(void *manager, uint16_t id) {
    for (size_t i = 0, count = BG3MFXMenuItemCount(manager); i < count; ++i) {
        void *item = BG3MFXMenuItem(manager, i);
        if (BG3MFXMenuItemID(item) == id && BG3MFXMenuItemType(item) != 3) return item;
    }
    return nullptr;
}
size_t indexOf(void *manager, void *item) {
    for (size_t i = 0, count = BG3MFXMenuItemCount(manager); i < count; ++i)
        if (BG3MFXMenuItem(manager, i) == item) return i;
    return SIZE_MAX;
}
float shownRate = NAN; // the rate Snap last showed on the slider
// Shows the snapped rate before BG3 reads it: BG3 applies the slider's value after its callback, every UI frame of a drag.
void snapCap(void *slider) {
    if (!snapChecked || !slider) return;
    const float value = BG3MFXMenuSliderValue(slider);
    shownRate = Pacing::snapped(value, shownRate, BG3MFXScreenTimingCurrent());
    if (shownRate != value) BG3MFXMenuShowSliderValue(slider, shownRate);
}
void sliderChanged(void *storage, const void *item) {
    snapCap(const_cast<void *>(item));
    if (capChanged) capChanged(storage, item);
}
bool capOn(void *manager) {
    void *toggle = findCapItem(manager, frameCapToggleID);
    return toggle ? BG3MFXMenuTickBoxValue(toggle) : capSaved();
}
void refreshEnabled(void *manager) {
    bool on = capOn(manager);
    BG3MFXMenuSetEnabled(BG3MFXMenuFind(manager, -1, snapID), on);
}
void capToggled(void *storage, const void *item) {
    if (capToggleChanged) capToggleChanged(storage, item);
    if (void *manager = BG3MFXMenuManager()) refreshEnabled(manager);
}
void snapChanged(void *, const void *item) {
    if (!item || BG3MFXMenuItemID(const_cast<void *>(item)) != snapID) return;
    snapChecked.store(BG3MFXMenuTickBoxValue(item));
    [NSUserDefaults.standardUserDefaults setBool:snapChecked.load() forKey:snapPreference];
    // Snap the current cap through BG3's callback, as a drag would.
    void *manager = BG3MFXMenuManager();
    void *slider = manager ? findCapItem(manager, frameCapID) : nullptr;
    if (!slider) return;
    float before = BG3MFXMenuSliderValue(slider);
    shownRate = NAN;
    snapCap(slider);
    if (BG3MFXMenuSliderValue(slider) != before && capChanged) capChanged(BG3MFXMenuCallbackStorage(slider), slider);
}
// Settings reset or restored by Apply.
void applyCombo(void *manager, const void *item, BG3MFXMenuApply next) {
    next(manager, item);
    refreshEnabled(manager);
}
// BG3 indents the cap's slider in its own menu layout, which options cannot
// set; leading em spaces line the new labels up with it.
constexpr const char *labelIndent = "\u2003\u2003";
// Adds a tick box `offset` places under the cap's tick box (or that far above
// the slider without it), its label indented; null after reporting why.
void *addUnderCapToggle(void *manager, size_t offset, uint16_t id, const char *nameHandle, const char *nameText,
                        const char *descriptionHandle, const char *descriptionText, bool value, BG3MFXMenuCallback changed) {
    BG3MFXMenuText name, description;
    std::string label = std::string(labelIndent) + nameText;
    if (!BG3MFXMenuMakeText(name, nameHandle, label.c_str()) ||
        !BG3MFXMenuMakeText(description, descriptionHandle, descriptionText)) {
        BG3MFXMenuDestroyText(name);
        BG3MFXMenuDestroyText(description);
        BG3MFXMenuProblem([NSString stringWithFormat:@"Could not register the %s text.", nameText]);
        return nullptr;
    }
    void *box = BG3MFXMenuAddTickBox(manager, id, name, description, value, changed);
    BG3MFXMenuDestroyText(name);
    BG3MFXMenuDestroyText(description);
    if (!box) {
        BG3MFXMenuProblem([NSString stringWithFormat:@"Could not add the %s option.", nameText]);
        return nullptr;
    }
    size_t count = BG3MFXMenuItemCount(manager), toggle = indexOf(manager, findCapItem(manager, frameCapToggleID));
    size_t slider = indexOf(manager, findCapItem(manager, frameCapID));
    size_t index = toggle != SIZE_MAX ? toggle + 1 + offset : slider != SIZE_MAX ? slider + offset : SIZE_MAX;
    if (index == SIZE_MAX || !count || BG3MFXMenuItem(manager, count - 1) != box)
        BG3MFXMenuProblem(
            [NSString stringWithFormat:@"Could not find Max Frame Rate; %s is at the end of Video options.", nameText]);
    else
        BG3MFXMenuMoveLast(manager, index);
    return box;
}
void menuBuilt(void *manager) {
    if (BG3MFXRendererStopped()) return;
    // Under the cap's tick box, above its slider.
    addUnderCapToggle(
        manager, 0, snapID, "h00000000g0000g0000g0000g00000000f019", "Snap to Native FPS",
        "h00000000g0000g0000g0000g00000000f01a",
        "Keeps Max Frame Rate on rates the display shows evenly and paces frames to it. Available while Max Frame Rate is on.",
        snapChecked.load(), snapChanged);
    // BG3's cap items are rebuilt with the menu: wrap their callbacks again.
    shownRate = NAN;
    if (void *slider = findCapItem(manager, frameCapID)) {
        if (snapChecked) shownRate = Pacing::nearest(BG3MFXMenuSliderValue(slider), BG3MFXScreenTimingCurrent());
        if (BG3MFXMenuSelectionCallback(slider) != sliderChanged) capChanged = BG3MFXMenuSelectionCallback(slider);
        BG3MFXMenuSetSelectionCallback(slider, sliderChanged);
    }
    if (void *toggle = findCapItem(manager, frameCapToggleID)) {
        if (BG3MFXMenuSelectionCallback(toggle) != capToggled) capToggleChanged = BG3MFXMenuSelectionCallback(toggle);
        BG3MFXMenuSetSelectionCallback(toggle, capToggled);
    }
    refreshEnabled(manager);
}
bool snapOn() { return snapChecked.load(std::memory_order_relaxed); }
bool release() { // the saved choice stays
    snapChecked.store(false);
    return true;
}
BOOL install(const BG3MFXFeatureContext &context, NSError **) {
    snapChecked.store([NSUserDefaults.standardUserDefaults boolForKey:snapPreference]);
    settingsGlobal = BG3MFXBuild::Active().Temporal.Settings + context.slide;
    BG3MFXRendererUseSnap(snapOn);
    BG3MFXRendererOnRelease(release);
    BG3MFXMenuOnBuilt(menuBuilt);
    BG3MFXMenuWrapApplyCombo(applyCombo);
    return YES;
}
const char *const maxFrameRateRequires[] = {"custom-menu", "metal4-renderer", nullptr};
}
BG3MFX_FEATURE(maxFrameRate, {"max-frame-rate", maxFrameRateRequires, true, install, nullptr});

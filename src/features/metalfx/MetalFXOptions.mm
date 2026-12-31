#include "common/native/SupportedBuild.h"
#import "common/Notice.h"
#import "features/metalfx/MetalFX.h"
#import "features/custom-menu/CustomMenu.h"
#import "features/metal4-renderer/Renderer.h"
#import "features/metalfx/ultra-performance/UltraPerformance.h"
#import "features/metalfx/cas-sharpening/CASSharpening.h"
#import <MetalFX/MetalFX.h>
#import <QuartzCore/QuartzCore.h>
#include <algorithm>
#include <atomic>
#include <cmath>

// MetalFX's Video options: the MetalFX Spatial and Temporal Upscaling Types,
// the Frame Generation checkbox and Temporal's Ultra Performance quality. BG3's settings code accepts
// only Off and FSR as upscaling types, so a MetalFX type runs BG3's FSR setup
// for its quality and render resolution and is tracked separately here.
// Frame Generation requires BG3's VSync (Double or Triple Buffering): the
// checkbox is dimmed while VSync is Off, and while it is ticked choosing VSync Off
// snaps back to the previous Double or Triple. After an error of the renderer
// (BG3MFXStopMetalFX) nothing is upscaled or generated until the next launch.

// This build's Menu values (BG3MFXBuild::Build); Root selects the build
// before any feature installs.
static const BG3MFXBuild::Build::MenuSites &Native() { return BG3MFXBuild::Active().Menu; }
namespace Layout = BG3MFXBuild::Menu::Layout;

namespace {
intptr_t slide;
BG3MFXMenuCallback originalUpscaleCall, originalQualityCall, originalVSyncCall, originalCASTickCall;
// The last VSync combo value that was on (1 Double, 2 Triple).
int lastVSyncOn = 1;
// The renderer had an error: BG3 draws with Metal 3 until the next launch.
std::atomic<bool> stopped{false};
// Upscaling Type menu value: 0 Off, 1 FSR, 2 Spatial, 3 Temporal. Frame
// Generation is a separate checkbox that combines with any of them.
std::atomic<int> selectedScalingMode{0};
std::atomic<bool> frameGenerationChecked{false};
// Ultra Performance renders small only while Temporal can upscale it. BG3 reads
// the scale when it sets a quality and when it resizes, so this comes first.
void renderSmall(int mode) { BG3MFXUltraPerformanceActive(mode == 3 && !stopped.load()); }
bool metalFXValue(int value) { return value == 2 || value == 3; }
// BG3's own type under a menu value: a MetalFX type runs on FSR's setup, and as Off once the renderer has stopped.
int nativeType(int value) { return !metalFXValue(value) ? value : stopped.load() ? 0 : 1; }
bool temporalValue(int value) { return value == 3; }
NSString *const frameGenerationPreference = @"BG3MFXFrameGenerationEnabled";
// The player's Anti-Aliasing choice while MetalFX holds it at TAA.
NSString *const savedAntiAliasingPreference = @"BG3MFXSavedAntiAliasing";
std::atomic<int> startupQuality{0}, savedQualityChoice{2};
// The saved CAS tick under MetalFX (BG3MFXCASWithMetalFX); -1 when none.
std::atomic<int> startupCAS{-1};
// Earlier builds stored Frame Generation as a Temporal-only checkbox under this
// key, then as Upscaling Type values 4 (Temporal + FG) and 5 (Spatial + FG).
NSString *const legacyFrameGenerationPreference = @"BG3MFXFrameGeneration";
NSString *const scalingPreference = @"BG3MFXUpscalingType";
// BG3 does not save its CAS tick under the FSR type MetalFX runs on (the saved
// settings omit it, and the next launch loads it off), so keep the choice here.
NSString *const casPreference = @"BG3MFXCASWithMetalFX";
NSString *const qualityPreference = @"BG3MFXUpscalingQuality";
constexpr uint16_t upscaleTypeID = 99, upscaleQualityID = 100, upscaleSharpnessID = 101, antiAliasingID = 98, vsyncID = 82;
constexpr uint16_t frameGenerationID = 0x7f02;
constexpr uint16_t casTickBoxID = BG3MFXBuild::CASRendering::TickBoxID, casSliderID = BG3MFXBuild::CASRendering::SliderID;
template <class T> T at(uintptr_t address) { return reinterpret_cast<T>(address + slide); }
template <class T> T &field(const void *object, size_t offset) {
    return *reinterpret_cast<T *>(static_cast<char *>(const_cast<void *>(object)) + offset);
}
bool menuVSyncOn(void *manager) { return field<uint8_t>(manager, Layout::VSync) != 0; }
// BG3's live VSync, for the renderer.
bool bg3VSyncOn() {
    if (!slide) return true;
    void *settings = *at<void **>(BG3MFXBuild::Active().Temporal.Settings);
    return !settings || field<uint8_t>(settings, BG3MFXBuild::Temporal::Layout::SettingsVSync) != 0;
}
void publishSettings(void *manager) { at<void (*)(void *, bool)>(Native().PublishSettings)(manager, false); }
bool frameGenerationSupported() {
    static bool supported = [MTLFXFrameInterpolatorDescriptor supportsMetal4FX:MTLCreateSystemDefaultDevice()];
    return supported;
}
// The Anti-Aliasing combo value labelled "TAA", or -1.
int taaValue(void *aa) {
    NSArray<NSNumber *> *values = BG3MFXMenuComboValues(aa);
    for (NSUInteger i = 0; i < values.count; ++i) {
        NSString *label = BG3MFXMenuComboLabel(aa, i);
        if (label.length < 64 && [label containsString:@"TAA"]) return values[i].intValue;
    }
    return -1;
}
// The player's sharpness is what the slider shows: moving it updates only the
// slider until Apply copies it to the manager (VideoOptionsManager::ApplySlider).
float currentSharpness(void *manager) {
    void *slider = BG3MFXMenuFind(manager, -1, upscaleSharpnessID);
    return slider ? BG3MFXMenuSliderValue(slider) / 100 : field<float>(manager, Layout::UpscaleSharpness);
}
// BG3's FSR quality setter resets Upscaling Sharpness to 0.8 whenever the quality
// changes, which the MetalFX bridge does behind the player's back. Put back the
// player's value and show it, as the native Upscaling Type callback does.
bool restoreSharpness(void *manager, float value) {
    bool changed = field<float>(manager, Layout::UpscaleSharpness) != value;
    field<float>(manager, Layout::UpscaleSharpness) = value;
    if (void *slider = BG3MFXMenuFind(manager, -1, upscaleSharpnessID)) BG3MFXMenuShowSliderValue(slider, value * 100);
    return changed;
}
// BG3's FSR quality setter clears CAS (FSR has its own sharpening), which the
// MetalFX bridge does behind the player's choice; put the choice back and show it.
uint8_t &casStorage(void *manager) {
    return field<uint8_t>(manager, Layout::SettingsStorage + BG3MFXBuild::CASRendering::SettingsCASEnabled);
}
bool restoreCAS(void *manager, uint8_t value) {
    if (!BG3MFXCASSharpeningInstalled()) return false;
    bool changed = casStorage(manager) != value;
    casStorage(manager) = value;
    if (void *tick = BG3MFXMenuFind(manager, -1, casTickBoxID)) BG3MFXMenuShowTickBoxValue(tick, value != 0);
    return changed;
}
void updateDependentControls(void *manager, int mode) {
    // Upscaling Sharpness drives FSR's RCAS pass, which MetalFX replaces; dim it
    // there. BG3 enables it for its FSR type, which the MetalFX types run as.
    if (metalFXValue(mode)) BG3MFXMenuSetEnabled(BG3MFXMenuFind(manager, -1, upscaleSharpnessID), false);
    // BG3 dims its CAS options for every type but Off; CAS runs with MetalFX
    // (src/features/metalfx/cas-sharpening/), so they stay available.
    if (BG3MFXCASSharpeningInstalled() && (mode == 2 || mode == 3)) {
        void *tick = BG3MFXMenuFind(manager, -1, casTickBoxID);
        BG3MFXMenuSetEnabled(tick, true);
        BG3MFXMenuSetEnabled(BG3MFXMenuFind(manager, -1, casSliderID), tick && BG3MFXMenuTickBoxValue(tick));
    }
    // MetalFX Temporal and Frame Generation use the depth, motion and camera
    // data of BG3's TAA pass (Temporal then replaces its draw). While either is
    // on, select TAA and dim the control; afterwards restore the player's choice.
    void *aa = BG3MFXMenuFind(manager, 3, antiAliasingID);
    if (!aa) return;
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    bool requiresTAA = temporalValue(mode) || (frameGenerationChecked.load() && frameGenerationSupported());
    int current = BG3MFXMenuComboSelection(aa), taa = taaValue(aa);
    NSArray<NSNumber *> *values = BG3MFXMenuComboValues(aa);
    if (requiresTAA && taa >= 0 && current != taa) {
        if (![defaults objectForKey:savedAntiAliasingPreference])
            [defaults setInteger:current forKey:savedAntiAliasingPreference];
        BG3MFXMenuSelectCombo(aa, taa);
    } else if (!requiresTAA && [defaults objectForKey:savedAntiAliasingPreference]) {
        int saved = (int)[defaults integerForKey:savedAntiAliasingPreference];
        [defaults removeObjectForKey:savedAntiAliasingPreference];
        if (saved != current && [values containsObject:@(saved)]) { BG3MFXMenuSelectCombo(aa, saved); }
    }
    if (requiresTAA && taa < 0) BG3MFXMenuProblem(@"No TAA Anti-Aliasing option found");
    BG3MFXMenuSetEnabled(aa, !requiresTAA && values.count > 1);
}
// Frame Generation needs VSync: dim its checkbox while VSync is Off. While it is
// ticked, VSync Off is refused (removing the entry blanks BG3's dropdown).
void syncFrameGenerationVSync(void *manager) {
    if (!frameGenerationSupported()) return;
    BG3MFXMenuSetEnabled(BG3MFXMenuFind(manager, -1, frameGenerationID), menuVSyncOn(manager));
}
void casTickChanged(void *storage, const void *item) {
    if (originalCASTickCall) originalCASTickCall(storage, item);
    if (!item || !metalFXValue(selectedScalingMode.load())) return;
    [NSUserDefaults.standardUserDefaults setBool:BG3MFXMenuTickBoxValue(item) forKey:casPreference];
}
void vsyncChanged(void *storage, const void *item) {
    void *manager = BG3MFXMenuStorageManager(storage);
    void *combo = const_cast<void *>(item);
    int value = item ? BG3MFXMenuComboSelection(item) : -1;
    if (value == 0 && frameGenerationChecked.load() && frameGenerationSupported() && combo) {
        BG3MFXMenuSetComboSelection(combo, lastVSyncOn);
        if (originalVSyncCall) originalVSyncCall(storage, item);
        BG3MFXMenuShowComboSelection(combo, lastVSyncOn);
        return;
    }
    if (value == 1 || value == 2) lastVSyncOn = value;
    if (originalVSyncCall) originalVSyncCall(storage, item);
    if (manager) syncFrameGenerationVSync(manager);
}
void frameGenerationChanged(void *, const void *item) {
    if (!item || BG3MFXMenuItemID(const_cast<void *>(item)) != frameGenerationID) return;
    bool enabled = BG3MFXMenuTickBoxValue(item);
    frameGenerationChecked.store(enabled);
    [NSUserDefaults.standardUserDefaults setBool:enabled forKey:frameGenerationPreference];
    // BG3 can quit right after a change; keep the next launch consistent.
    [NSUserDefaults.standardUserDefaults synchronize];
    if (void *manager = BG3MFXMenuManager()) {
        syncFrameGenerationVSync(manager);
        updateDependentControls(manager, selectedScalingMode.load());
    }
}
// Ultra Performance is an Upscaling Quality of MetalFX Temporal only. BG3 renders
// any quality above Ultra Quality at full size; the patch in
// src/features/metalfx/ultra-performance/ gives quality 4 its own render scale.
// Only where MetalFX Temporal can scale input down at all (installed checks the
// device's maximum scale).
bool reducedOffered(int mode) { return temporalValue(mode) && BG3MFXUltraPerformanceInstalled(); }
int customQuality(void *manager, int mode) {
    id saved = [NSUserDefaults.standardUserDefaults objectForKey:qualityPreference];
    int value =
        saved ? [saved intValue]
              : (field<uint8_t>(manager, Layout::NativeUpscalingType) == 1 ? field<uint8_t>(manager, Layout::NativeQuality) : 2);
    // Other types keep the saved choice for Temporal but use Balanced.
    if (value == BG3MFXUltraPerformanceQuality) return reducedOffered(mode) ? value : 2;
    return value >= 0 && value <= 3 ? value : 2;
}
// The native type callback rebuilds the quality list with BG3's four
// qualities; add Ultra Performance after them while MetalFX Temporal is selected.
constexpr uint32_t offeredQualityCount = 5;
void offerReducedQualities(void *manager, int mode) {
    if (!reducedOffered(mode)) return;
    void *quality = BG3MFXMenuFind(manager, 3, upscaleQualityID);
    if (!quality || ![BG3MFXMenuComboValues(quality) isEqualToArray:@[ @0, @1, @2, @3 ]]) return;
    BG3MFXMenuText name, description;
    if (BG3MFXMenuMakeText(name, "h00000000g0000g0000g0000g00000000f00d", "Ultra Performance") &&
        BG3MFXMenuMakeText(description, "h00000000g0000g0000g0000g00000000f00e",
                           "Renders at the lowest resolution MetalFX Temporal supports on this Mac (3x less per axis, 1/9 of the "
                           "pixels) and upscales it. The most frame rate, at the lowest image quality."))
        BG3MFXMenuAppendComboValue(quality, BG3MFXUltraPerformanceQuality, name, description);
    else
        BG3MFXMenuProblem(@"Could not register the Ultra Performance text.");
    BG3MFXMenuDestroyText(name);
    BG3MFXMenuDestroyText(description);
    // An open menu shows the list it was given: send the items-changed
    // notification RefreshUIUpscaleMode sends after rebuilding it.
    BG3MFXMenuComboItemsChanged(quality);
}
void restoreCustomQuality(void *manager, int mode, int value, bool refresh) {
    // Applying native type 1 always chooses Balanced. Reapply the requested
    // quality through BG3's setter, including the actual render-resolution state.
    at<void (*)(void *, int)>(Native().SetQuality)(static_cast<char *>(manager) + Layout::SettingsStorage, value);
    if (!refresh) return;
    offerReducedQualities(manager, mode);
    // The native type callback already rebuilt the quality list. Rebuilding it
    // again while its UI change is being handled can leave the displayed value
    // blank. Update only the selection, using RefreshUIUpscaleMode's observed
    // SelectedChanged notification ABI.
    void *quality = BG3MFXMenuFind(manager, 3, upscaleQualityID);
    if (quality && BG3MFXMenuComboValues(quality).count == (reducedOffered(mode) ? offeredQualityCount : 4u)) {
        BG3MFXMenuShowComboSelection(quality, value);
        return;
    }
    at<void (*)(void *)>(Native().RefreshQuality)(manager);
}
void qualityChanged(void *storage, const void *item) {
    int value = item ? BG3MFXMenuComboSelection(item) : -1;
    int mode = selectedScalingMode.load();
    void *manager = BG3MFXMenuStorageManager(storage);
    float sharpness = manager ? currentSharpness(manager) : 0;
    uint8_t cas = manager ? casStorage(manager) : 0;
    if (originalQualityCall) originalQualityCall(storage, item);
    if (!manager) return;
    if (metalFXValue(mode)) {
        bool restored = restoreSharpness(manager, sharpness);
        if (restoreCAS(manager, cas)) restored = true;
        if (restored) publishSettings(manager);
    }
    if (metalFXValue(mode) && ((value >= 0 && value <= 3) || (value == BG3MFXUltraPerformanceQuality && reducedOffered(mode)))) {
        [NSUserDefaults.standardUserDefaults setInteger:value forKey:qualityPreference];
    }
    updateDependentControls(manager, mode);
}
// Apply() runs again when closing Options. Its virtual ComboItem apply must use
// the same native resolution setup as the selection callback.
void applyCombo(void *manager, const void *item, BG3MFXMenuApply next) {
    void *mutableItem = const_cast<void *>(item);
    bool upscale = item && BG3MFXMenuItemType(mutableItem) == 3 && BG3MFXMenuItemID(mutableItem) == upscaleTypeID;
    if (item && BG3MFXMenuItemType(mutableItem) == 3 && BG3MFXMenuItemID(mutableItem) == vsyncID) {
        next(manager, item);
        syncFrameGenerationVSync(manager);
        return;
    }
    // Closing Options applies every combo again, after the tick box in a live
    // log: any of them (quality, anti-aliasing) may run BG3's rules that clear
    // CAS, which MetalFX keeps. Put back the CAS value the apply started with.
    if (item && !upscale && BG3MFXMenuItemType(mutableItem) == 3 && metalFXValue(selectedScalingMode.load())) {
        uint8_t cas = casStorage(manager);
        next(manager, item);
        restoreCAS(manager, cas);
        return;
    }
    int value = upscale ? BG3MFXMenuComboSelection(item) : -1;
    bool custom = metalFXValue(value);
    int quality = custom && !stopped.load() ? customQuality(manager, value) : -1;
    float sharpness = currentSharpness(manager);
    uint8_t cas = casStorage(manager);
    if (custom) BG3MFXMenuSetComboSelection(mutableItem, nativeType(value));
    next(manager, item);
    if (!custom) return;
    if (quality >= 0) restoreCustomQuality(manager, value, quality, true);
    restoreSharpness(manager, sharpness);
    restoreCAS(manager, cas);
    BG3MFXMenuSetComboSelection(mutableItem, value);
    updateDependentControls(manager, value);
}
void upscaleChanged(void *storage, const void *item) {
    void *mutableItem = const_cast<void *>(item);
    if (!originalUpscaleCall || !storage || !item || BG3MFXMenuItemID(mutableItem) != upscaleTypeID) {
        if (originalUpscaleCall) originalUpscaleCall(storage, item);
        return;
    }
    void *manager = BG3MFXMenuStorageManager(storage);
    int value = BG3MFXMenuComboSelection(item);
    if (!manager || value < 0 || value > 3) {
        originalUpscaleCall(storage, item);
        BG3MFXFail([NSString stringWithFormat:@"The Upscaling Type menu reported an unknown value (%d).", value], nil, nil);
        return;
    }
    // BG3's settings system only understands Off (0) and FSR (1). For the
    // MetalFX choices, apply the game's normal FSR quality/resolution setup,
    // then restore the menu's custom value and track it independently. The
    // renderer hooks replace only FSR dispatches while one of these values is
    // selected, so the native Off and FSR paths remain unchanged.
    int quality = metalFXValue(value) && !stopped.load() ? customQuality(manager, value) : -1;
    float sharpness = currentSharpness(manager);
    uint8_t cas = casStorage(manager);
    BG3MFXMenuSetComboSelection(mutableItem, nativeType(value));
    originalUpscaleCall(storage, item);
    renderSmall(value);
    if (quality >= 0) restoreCustomQuality(manager, value, quality, true);
    // Changing the type is not a sharpness choice, even to or from FSR.
    bool sharpnessRestored = restoreSharpness(manager, sharpness);
    // The MetalFX types keep CAS; BG3's own FSR setup would have cleared it.
    if (metalFXValue(value) && restoreCAS(manager, cas)) sharpnessRestored = true;
    BG3MFXMenuSetComboSelection(mutableItem, value);
    // The selection callback already published Balanced before we restored
    // the manager's quality. Publish the restored settings to the renderer too.
    if (quality >= 0 || sharpnessRestored) publishSettings(manager);
    selectedScalingMode.store(value);
    updateDependentControls(manager, value);
    if (metalFXValue(value))
        [NSUserDefaults.standardUserDefaults setInteger:value forKey:scalingPreference];
    else
        [NSUserDefaults.standardUserDefaults removeObjectForKey:scalingPreference];
    // BG3 can quit immediately after a selection; flush the separate mode so
    // the next process cannot revive a previously saved MetalFX selection.
    [NSUserDefaults.standardUserDefaults synchronize];
}

void addFrameGeneration(void *manager) {
    BG3MFXMenuText name, description;
    if (BG3MFXMenuMakeText(name, "h00000000g0000g0000g0000g00000000f00b", "MetalFX Frame Generation") &&
        BG3MFXMenuMakeText(description, "h00000000g0000g0000g0000g00000000f00c",
                           "Adds a MetalFX-generated frame between rendered frames, with any Upscaling Type. Uses the game's TAA "
                           "depth and motion data. The FPS limiter controls rendered frames. Requires VSync (Double or Triple "
                           "Buffering): unavailable while VSync is Off, and VSync cannot be set to Off while it is on.")) {
        void *item = BG3MFXMenuAddTickBox(manager, frameGenerationID, name, description, frameGenerationChecked.load(),
                                          frameGenerationChanged);
        // Right below VSync (combo 82, EVSyncMode), which also governs
        // presentation; without it, after the upscaling controls (Upscaling
        // Type, then Upscaling Quality when BG3 lists it).
        size_t count = BG3MFXMenuItemCount(manager);
        if (item && count && BG3MFXMenuItem(manager, count - 1) == item) {
            size_t anchor = count, vsync = count;
            for (size_t i = 0; i + 1 < count; ++i) {
                void *candidate = BG3MFXMenuItem(manager, i);
                uint16_t id = BG3MFXMenuItemType(candidate) == 3 ? BG3MFXMenuItemID(candidate) : 0;
                if (id == upscaleTypeID || id == upscaleQualityID) anchor = i;
                if (id == vsyncID) vsync = i;
            }
            if (vsync < count) anchor = vsync;
            if (anchor + 2 < count) BG3MFXMenuMoveLast(manager, anchor + 1);
        }
    } else
        BG3MFXMenuProblem(@"Could not register the Frame Generation text.");
    BG3MFXMenuDestroyText(name);
    BG3MFXMenuDestroyText(description);
}
void menuBuilt(void *manager) {
    void *upscale = BG3MFXMenuFind(manager, 3, upscaleTypeID), *quality = BG3MFXMenuFind(manager, 3, upscaleQualityID);
    NSArray<NSNumber *> *nativeValues = BG3MFXMenuComboValues(upscale);
    BOOL nativeOptions = [nativeValues isEqualToArray:@[ @0, @1 ]];
    NSArray *extendedValues = @[ @0, @1, @2, @3 ];
    if (!nativeOptions && ![nativeValues isEqualToArray:extendedValues]) {
        BG3MFXMenuProblem([NSString
            stringWithFormat:@"Unexpected Upscaling Type options (%@).", [nativeValues componentsJoinedByString:@", "]]);
        return;
    }
    if (nativeOptions) {
        BG3MFXMenuText spatialName, spatialDescription, temporalName, temporalDescription;
        if (BG3MFXMenuMakeText(spatialName, "h00000000g0000g0000g0000g00000000f001", "MetalFX Spatial") &&
            BG3MFXMenuMakeText(spatialDescription, "h00000000g0000g0000g0000g00000000f002",
                               "Upscales each frame with MetalFX Spatial. Anti-aliasing remains a separate setting.") &&
            BG3MFXMenuMakeText(temporalName, "h00000000g0000g0000g0000g00000000f005", "MetalFX Temporal") &&
            BG3MFXMenuMakeText(temporalDescription, "h00000000g0000g0000g0000g00000000f006",
                               "Uses MetalFX Temporal history to upscale each frame and replaces TAA.")) {
            BG3MFXMenuAppendComboValue(upscale, 2, spatialName, spatialDescription);
            BG3MFXMenuAppendComboValue(upscale, 3, temporalName, temporalDescription);
        }
        for (BG3MFXMenuText *t : {&spatialName, &spatialDescription, &temporalName, &temporalDescription})
            BG3MFXMenuDestroyText(*t);
    }
    if (![BG3MFXMenuComboValues(upscale) isEqualToArray:extendedValues]) {
        BG3MFXMenuProblem(@"Could not append the MetalFX options");
        return;
    }
    BG3MFXMenuCallback selectionCall = BG3MFXMenuSelectionCallback(upscale);
    if (selectionCall != upscaleChanged) originalUpscaleCall = selectionCall;
    if (!originalUpscaleCall)
        BG3MFXMenuProblem(@"Missing Upscaling Type selection callback");
    else
        BG3MFXMenuSetSelectionCallback(upscale, upscaleChanged);
    id savedScaling = [NSUserDefaults.standardUserDefaults objectForKey:scalingPreference];
    int storedMode = savedScaling ? (int)[savedScaling integerValue] : -1;
    int nativeMode = field<uint8_t>(manager, Layout::NativeUpscalingType) == 1 ? 1 : 0;
    int mode = metalFXValue(storedMode) ? storedMode : nativeMode;
    if (quality) {
        BG3MFXMenuCallback qualityCall = BG3MFXMenuSelectionCallback(quality);
        if (qualityCall != qualityChanged) originalQualityCall = qualityCall;
        if (originalQualityCall) BG3MFXMenuSetSelectionCallback(quality, qualityChanged);
    }
    // The CAS tick: remember the player's choice under MetalFX, and start the
    // manager with it (before the Upscaling Type callback below captures the
    // manager's CAS to keep), as BG3's loaded settings have it off.
    if (BG3MFXCASSharpeningInstalled()) {
        if (void *tick = BG3MFXMenuFind(manager, -1, casTickBoxID)) {
            BG3MFXMenuCallback call = BG3MFXMenuSelectionCallback(tick);
            if (call != casTickChanged) originalCASTickCall = call;
            if (originalCASTickCall) BG3MFXMenuSetSelectionCallback(tick, casTickChanged);
            id savedCAS = [NSUserDefaults.standardUserDefaults objectForKey:casPreference];
            if (savedCAS && metalFXValue(mode)) restoreCAS(manager, [savedCAS boolValue]);
        }
    }
    // Frame Generation needs VSync: a tick saved with VSync Off (an earlier
    // version allowed it) is cleared.
    if (frameGenerationChecked.load() && frameGenerationSupported() && !menuVSyncOn(manager)) {
        frameGenerationChecked.store(false);
        [NSUserDefaults.standardUserDefaults setBool:NO forKey:frameGenerationPreference];
        [NSUserDefaults.standardUserDefaults synchronize];
    }
    if (void *vsync = BG3MFXMenuFind(manager, 3, vsyncID)) {
        BG3MFXMenuCallback call = BG3MFXMenuSelectionCallback(vsync);
        if (call != vsyncChanged) originalVSyncCall = call;
        int shown = BG3MFXMenuComboSelection(vsync);
        if (shown == 1 || shown == 2) lastVSyncOn = shown;
        if (originalVSyncCall)
            BG3MFXMenuSetSelectionCallback(vsync, vsyncChanged);
        else
            BG3MFXMenuProblem(@"Missing VSync selection callback");
    }
    // Restore through the same native callback as an interactive selection.
    // Merely changing +0xf7 left the quality ComboItems disabled and never
    // activated the render-resolution setting.
    if (metalFXValue(mode)) {
        if (BG3MFXMenuItemManager(upscale) != manager || !originalUpscaleCall) {
            BG3MFXMenuProblem(@"Unsupported native upscaling callback storage.");
            return;
        }
        BG3MFXMenuSetComboSelection(upscale, mode);
        upscaleChanged(BG3MFXMenuCallbackStorage(upscale), upscale);
    } else {
        selectedScalingMode.store(mode);
        renderSmall(mode);
        updateDependentControls(manager, mode);
    }
    bool frameGeneration = frameGenerationSupported();
    if (frameGeneration) {
        addFrameGeneration(manager);
        syncFrameGenerationVSync(manager);
    }
}
}

// The native settings file persists the FSR resolution/quality setup used by
// MetalFX. Restore the separate selection before BG3 creates its first command
// buffer, rather than waiting for Video Options to open.
static void restoreChoices() {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    id savedScaling = [defaults objectForKey:scalingPreference];
    int startupMode = savedScaling ? [savedScaling intValue] : 0;
    // Migrate earlier Frame Generation settings to the checkbox.
    if ([defaults objectForKey:legacyFrameGenerationPreference]) {
        if (startupMode == 3 && [defaults boolForKey:legacyFrameGenerationPreference])
            [defaults setBool:YES forKey:frameGenerationPreference];
        [defaults removeObjectForKey:legacyFrameGenerationPreference];
    }
    if (startupMode == 4 || startupMode == 5) {
        [defaults setBool:YES forKey:frameGenerationPreference];
        startupMode = startupMode == 4 ? 3 : 2;
        [defaults setInteger:startupMode forKey:scalingPreference];
    }
    [defaults synchronize];
    if (!metalFXValue(startupMode)) startupMode = 0;
    selectedScalingMode.store(startupMode);
    renderSmall(startupMode);
    // MetalFX AA, removed, stored its choice under this key.
    [defaults removeObjectForKey:@"BG3MFXMetalFXAA"];
    // Dynamic's minimum frame rate and thermal guard no longer exist.
    [defaults removeObjectForKey:@"BG3MFXDynamicMinimumFrameRate"];
    [defaults removeObjectForKey:@"BG3MFXDynamicThermalGuard"];
    id savedQuality = [defaults objectForKey:qualityPreference];
    // The unreleased Max Performance quality 5 is now Ultra Performance.
    if (savedQuality && [savedQuality intValue] == 5) {
        [defaults setInteger:BG3MFXUltraPerformanceQuality forKey:qualityPreference];
        savedQuality = @(BG3MFXUltraPerformanceQuality);
    }
    if (savedQuality && [savedQuality intValue] == BG3MFXUltraPerformanceQuality) startupQuality.store([savedQuality intValue]);
    if (savedQuality && [savedQuality intValue] >= 0 && [savedQuality intValue] <= 3)
        savedQualityChoice.store([savedQuality intValue]);
    id savedCAS = [defaults objectForKey:casPreference];
    if (savedCAS) startupCAS.store([savedCAS boolValue] ? 1 : 0);
    frameGenerationChecked.store([defaults boolForKey:frameGenerationPreference]);
}

static void turnOff();
// What runs. After an error of the renderer a MetalFX type is no upscaling. Then only BG3's own frames ask (jitter, CAS), so BG3
// is there to be told.
int BG3MFXSelectedScalingMode(void) {
    int mode = selectedScalingMode.load();
    if (!stopped.load() || !metalFXValue(mode)) return mode;
    turnOff();
    return 0;
}
// Frame Generation needs BG3's VSync, checked live: a saved tick with VSync Off
// stays inactive until Options is opened, and a VSync change that bypasses the
// menu (a reverted display setting) ends it at once.
static bool frameGenerationEnabled() {
    return !stopped.load() && frameGenerationChecked.load() && frameGenerationSupported() && bg3VSyncOn();
}

// Publishes settings to BG3's renderer from the main thread, as the menu does, so BG3 also resizes its render targets. Below 0:
// as it is. Quality NoUpscaling: BG3's own Off, as rf::GraphicSettings::SetResolutionUpscaleOff leaves it (type 0, quality 4:
// full size), but CAS stays the player's.
constexpr int NoUpscaling = 100;
static void publish(int quality, int cas, bool startup) {
    dispatch_async(dispatch_get_main_queue(), ^{
      void *current = *at<void **>(BG3MFXBuild::Active().Temporal.Settings);
      if ((startup && BG3MFXMenuOptionsBuilt()) || !current) return;
      // PublishSettings reads only the manager's settings storage (its two
      // strings by copy) and +0x131, so a zeroed manager holding a copy of
      // the renderer's settings stands in for the Video options manager.
      alignas(16) char manager[Layout::PublishedManagerBytes] = {};
      char *storage = manager + Layout::SettingsStorage;
      memcpy(storage, current, Layout::PublishedSettingsBytes);
      float sharpness = field<float>(storage, BG3MFXBuild::Temporal::Layout::SettingsSharpness);
      uint8_t &casEnabled = field<uint8_t>(storage, BG3MFXBuild::CASRendering::SettingsCASEnabled);
      uint8_t keptCAS = cas >= 0 ? (uint8_t)cas : casEnabled;
      uint8_t &type = field<uint8_t>(storage, BG3MFXBuild::CASRendering::SettingsUpscalingType);
      uint8_t &qualityNow = field<uint8_t>(storage, BG3MFXBuild::Temporal::Layout::SettingsQuality);
      if (quality == NoUpscaling) {
          if (type != 1) return;
          // BG3 saves its settings with Off: keep the quality for the next launch.
          NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
          if (qualityNow <= 3 && ![defaults objectForKey:qualityPreference])
              [defaults setInteger:qualityNow forKey:qualityPreference];
          type = 0;
          qualityNow = 4;
      }
      // The quality setter clears CAS; keep sharpness and the CAS choice.
      else if (quality >= 0)
          at<void (*)(void *, int)>(Native().SetQuality)(storage, quality);
      field<float>(storage, BG3MFXBuild::Temporal::Layout::SettingsSharpness) = sharpness;
      casEnabled = keptCAS;
      publishSettings(manager);
    });
}
// After an error, from BG3's frames: until its type is Off, and again if something brings FSR back (an open menu that still holds
// the old settings).
static void turnOff() {
    if (!slide) return;
    void *settings = *at<void **>(BG3MFXBuild::Active().Temporal.Settings);
    if (!settings || field<uint8_t>(settings, BG3MFXBuild::CASRendering::SettingsUpscalingType) != 1) return;
    static std::atomic<double> published{0};
    double now = CACurrentMediaTime(), last = published.load();
    if (now - last < 1 || !published.compare_exchange_strong(last, now)) return;
    publish(NoUpscaling, -1, false);
}

// Render thread, each frame. BG3 starts with a quality of its own (at most Ultra
// Quality) and with CAS off under the FSR type that MetalFX runs on. Until Video
// options are first built and restore the saved choices themselves, publish them.
// The type is Off when the last launch ended after an error of the renderer.
static void publishStartupSettings() {
    if (BG3MFXMenuOptionsBuilt()) return;
    int mode = selectedScalingMode.load();
    int quality = reducedOffered(mode) ? startupQuality.load() : 0;
    int cas = metalFXValue(mode) && BG3MFXCASSharpeningInstalled() ? startupCAS.load() : -1;
    if (!metalFXValue(mode) && !quality && cas < 0) return;
    void *settings = *at<void **>(BG3MFXBuild::Active().Temporal.Settings);
    if (!settings) return;
    bool qualityDue = quality && field<uint8_t>(settings, BG3MFXBuild::Temporal::Layout::SettingsQuality) != quality;
    bool casDue = cas >= 0 && field<uint8_t>(settings, BG3MFXBuild::CASRendering::SettingsCASEnabled) != cas;
    bool typeDue = metalFXValue(mode) && field<uint8_t>(settings, BG3MFXBuild::CASRendering::SettingsUpscalingType) != 1;
    if (typeDue && !quality) quality = savedQualityChoice.load();
    if (!qualityDue && !casDue && !typeDue) return;
    // Once a second at most, in case BG3 loads its settings again later.
    static std::atomic<double> published{0};
    double now = CACurrentMediaTime(), last = published.load();
    if (now - last < 1 || !published.compare_exchange_strong(last, now)) return;
    publish(qualityDue || typeDue ? quality : -1, cas, true);
}

// Any thread: the renderer had an error, or could not start. BG3's next frame turns its upscaling off (turnOff).
void BG3MFXStopMetalFX(void) {
    if (!stopped.exchange(true)) renderSmall(1);
}

void BG3MFXInstallMetalFXOptions(intptr_t gameSlide) {
    slide = gameSlide;
    BG3MFXMenuOnBuilt(menuBuilt);
    BG3MFXMenuWrapApplyCombo(applyCombo);
    restoreChoices();
    BG3MFXRendererUseMetalFX({BG3MFXSelectedScalingMode, frameGenerationEnabled, publishStartupSettings, BG3MFXStopMetalFX});
}

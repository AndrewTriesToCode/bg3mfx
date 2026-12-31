// What MetalFXOptions.mm answers the renderer and tells BG3, at the start, and before and after an error of the renderer. The menu
// and BG3's settings are stand-ins.
#include "features/metalfx/MetalFXOptions.mm"
#include <cstdio>
static int failures;
static bool small;
static void expect(bool ok, const char *what) {
    printf("%s %s\n", ok ? "ok    " : "FAILED", what);
    failures += !ok;
}
void BG3MFXUltraPerformanceActive(bool a) { small = a; }
static uint8_t game[0xa8];
static void *gamePointer = game;
static int publishes;
static BG3MFXBuild::Build fake;
namespace CR = BG3MFXBuild::CASRendering;
namespace TL = BG3MFXBuild::Temporal::Layout;
static void fsr(void *s, int q) {
    auto *b = (uint8_t *)s;
    b[CR::SettingsUpscalingType] = 1;
    b[TL::SettingsQuality] = uint8_t(q);
    b[CR::SettingsCASEnabled] = 0;
}
static void published(void *m, bool) {
    memcpy(game, (char *)m + Layout::SettingsStorage, sizeof game);
    publishes++;
}
static void setGame(int type, int quality, int cas) {
    game[CR::SettingsUpscalingType] = uint8_t(type);
    game[TL::SettingsQuality] = uint8_t(quality);
    game[CR::SettingsCASEnabled] = uint8_t(cas);
}
static bool isGame(int type, int quality, int cas) {
    return game[CR::SettingsUpscalingType] == type && game[TL::SettingsQuality] == quality && game[CR::SettingsCASEnabled] == cas;
}
static bool built;
bool BG3MFXMenuOptionsBuilt() { return built; }
BOOL BG3MFXCASSharpeningInstalled() { return YES; }
BOOL BG3MFXUltraPerformanceInstalled() { return YES; }
static void turn(double seconds = .05) { CFRunLoopRunInMode(kCFRunLoopDefaultMode, seconds, false); }
int main() {
    @autoreleasepool {
        slide = 16;
        fake.Temporal.Settings = (uintptr_t)&gamePointer - slide;
        fake.Menu.SetQuality = (uintptr_t)fsr - slide;
        fake.Menu.PublishSettings = (uintptr_t)published - slide;
        BG3MFXBuild::Detail::active = &fake;
        NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
        auto saved = [&](int quality) {
            [d setVolatileDomain:@{
                scalingPreference : @3,
                frameGenerationPreference : @YES,
                qualityPreference : @(quality),
                casPreference : @YES
            }
                         forName:NSArgumentDomain];
            restoreChoices();
        }; // as saved by an earlier launch; nothing is written
        float sharp = .35f;
        memcpy(game + TL::SettingsSharpness, &sharp, 4);
        saved(1);
        expect(BG3MFXSelectedScalingMode() == 3 && small,
               "the saved choice is there at the start: Temporal, and Ultra Performance may render small");
        game[TL::SettingsVSync] = 1;
        expect(frameGenerationEnabled() == frameGenerationSupported(), "and Frame Generation, where the Mac has it");
        // the launch after an error: BG3 saved Off
        setGame(0, 4, 1);
        publishStartupSettings();
        turn();
        expect(publishes == 1 && isGame(1, 1, 1),
               "BG3 starts with Off, saved after an error: it gets FSR's setup again, with the player's quality and CAS");
        turn(1.05);
        publishStartupSettings();
        turn();
        expect(publishes == 1, "with the right settings nothing is published");
        saved(4);
        setGame(0, 4, 1);
        publishStartupSettings();
        turn();
        expect(publishes == 2 && isGame(1, 4, 1),
               "the same with Ultra Performance, whose quality has the number that Off leaves");
        // the error
        setGame(1, 4, 1);
        BG3MFXStopMetalFX();
        BG3MFXStopMetalFX();
        expect(!small && publishes == 2 && isGame(1, 4, 1),
               "an error: no small image from now on; BG3 is told by its next frame, not by the thread of the error");
        expect(BG3MFXSelectedScalingMode() == 0 && !frameGenerationEnabled(),
               "no upscaling for the jitter and CAS, no Frame Generation");
        BG3MFXSelectedScalingMode();
        turn();
        float now;
        memcpy(&now, game + TL::SettingsSharpness, 4);
        expect(publishes == 3 && isGame(0, 4, 1) && now == sharp,
               "BG3 is told once: type Off at full size, CAS and sharpness as they were");
        BG3MFXSelectedScalingMode();
        turn(1.05);
        BG3MFXSelectedScalingMode();
        turn();
        expect(publishes == 3, "and not again");
        setGame(1, 2, 0);
        BG3MFXSelectedScalingMode();
        turn();
        expect(publishes == 4 && isGame(0, 4, 0),
               "an open menu that brings FSR back is undone by the next frames, with Options built or not");
        expect(selectedScalingMode == 3 && frameGenerationChecked && [d integerForKey:scalingPreference] == 3 &&
                   [d integerForKey:qualityPreference] == 4,
               "the player's own choices are untouched, for the menu and the next launch");
        expect(nativeType(3) == 0 && nativeType(2) == 0 && nativeType(1) == 1 && nativeType(0) == 0,
               "in the menu a MetalFX type now applies as Off, and FSR as FSR");
        selectedScalingMode = 1;
        setGame(1, 2, 0);
        expect(BG3MFXSelectedScalingMode() == 1, "FSR that the player picks stays");
        turn();
        expect(publishes == 4 && isGame(1, 2, 0), "and BG3 is told nothing");
        selectedScalingMode = 0;
        expect(BG3MFXSelectedScalingMode() == 0, "Off stays Off");
        printf(failures ? "%d FAILED\n" : "all passed\n", failures);
        return failures;
    }
}

// bg3mfx: starts Steam's Baldur's Gate 3 with the BG3MFX runtime.
//
// GOG's copy is started directly instead: its CFBundleExecutable only spawns
// the game, "Baldur's Gate 3 GOG", and it doesn't need Steam.
//
// The game is never modified. The launcher finds the Steam copy, checks that
// it is the build the runtime was validated against, and starts it through
// LaunchServices with the runtime injected (DYLD_INSERT_LIBRARIES), so BG3
// keeps its own identity and permissions. From a terminal it prints messages;
// as "BG3MFX.app" (see install-app) it has no window and shows alerts.
#import <AppKit/AppKit.h>
#import <CommonCrypto/CommonDigest.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include <fcntl.h>
#include <mach-o/dyld.h>
#include <spawn.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include "common/native/SupportedBuild.h"

#ifndef BG3MFX_VERSION
#define BG3MFX_VERSION "dev"
#endif

static NSString *const LauncherBundleID = @"io.github.andrewtriestocode.bg3mfx";
static NSString *const GameBundleID = @"com.larian.bg3";
static NSString *const SteamBundleID = @"com.valvesoftware.steam";
static NSString *const SteamAppID = @"1086940";
// The supported Steam builds, each a universal executable identified by its
// SHA-256. The runtime's native hooks are specific to these builds.
#define BG3MFX_SUPPORTED_SHA256_ITEM(version, sha256, uuid) @sha256,
static NSArray<NSString *> *supportedSHA256s(void) { return @[BG3MFX_SUPPORTED_BUILDS(BG3MFX_SUPPORTED_SHA256_ITEM)]; }
static NSString *supportedVersions(void) { return @(BG3MFX_SUPPORTED_VERSIONS); }
static NSString *const RememberedGameKey = @"GamePath";
static NSString *const OfferedAppKey = @"OfferedApp";
static NSString *const AppName = @"BG3MFX";

static BOOL appMode;

#pragma mark - Messages

// Terminal: print. App: alert with optional buttons; returns the index chosen.
static NSInteger tell(NSString *title, NSString *detail, NSArray<NSString *> *buttons) {
    if (!appMode) {
        fprintf(stderr, "bg3mfx: %s\n%s%s", title.UTF8String, detail.length ? detail.UTF8String : "", detail.length ? "\n" : "");
        return -1;
    }
    [NSApp activateIgnoringOtherApps:YES];
    NSAlert *alert = [NSAlert new];
    alert.messageText = title;
    alert.informativeText = detail ?: @"";
    for (NSString *button in buttons.count ? buttons : @[@"OK"]) [alert addButtonWithTitle:button];
    return [alert runModal] - NSAlertFirstButtonReturn;
}

static void say(NSString *message) { if (!appMode) { printf("%s\n", message.UTF8String); fflush(stdout); } }

#pragma mark - Locating things

static NSString *executablePath(void) {
    uint32_t size = 0; _NSGetExecutablePath(NULL, &size);
    NSMutableData *buffer = [NSMutableData dataWithLength:size];
    if (_NSGetExecutablePath(buffer.mutableBytes, &size)) return nil;
    char resolved[PATH_MAX];
    return realpath(buffer.bytes, resolved) ? @(resolved) : nil;
}

// Installed layout: <prefix>/bin/bg3mfx and <prefix>/lib/bg3mfx/libBG3MetalFX.dylib.
static NSString *runtimePath(void) {
    NSString *override = NSProcessInfo.processInfo.environment[@"BG3MFX_RUNTIME"];
    if (override.length) return override;
    NSString *bin = executablePath().stringByDeletingLastPathComponent;
    return [[bin.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"lib/bg3mfx"]
        stringByAppendingPathComponent:@"libBG3MetalFX.dylib"];
}

static NSArray<NSString *> *steamLibraries(void) {
    NSString *steam = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/Steam"];
    NSMutableArray *libraries = [NSMutableArray arrayWithObject:steam];
    NSString *vdf = [NSString stringWithContentsOfFile:[steam stringByAppendingPathComponent:@"steamapps/libraryfolders.vdf"]
        encoding:NSUTF8StringEncoding error:nil];
    if (vdf) {
        NSRegularExpression *path = [NSRegularExpression regularExpressionWithPattern:@"\"path\"\\s+\"([^\"]+)\"" options:0 error:nil];
        for (NSTextCheckingResult *match in [path matchesInString:vdf options:0 range:NSMakeRange(0, vdf.length)]) {
            NSString *library = [[vdf substringWithRange:[match rangeAtIndex:1]] stringByReplacingOccurrencesOfString:@"\\\\" withString:@"\\"];
            if (![libraries containsObject:library]) [libraries addObject:library];
        }
    }
    return libraries;
}

typedef NS_ENUM(NSInteger, GameStore) { GameStoreUnknown, GameStoreSteam, GameStoreAppStore, GameStoreGOG };

static NSString *gameBundleID(NSString *app) {
    return [NSDictionary dictionaryWithContentsOfFile:[app stringByAppendingPathComponent:@"Contents/Info.plist"]][@"CFBundleIdentifier"];
}

static NSString *bundleExecutable(NSString *app) {
    NSString *name = [NSDictionary dictionaryWithContentsOfFile:[app stringByAppendingPathComponent:@"Contents/Info.plist"]][@"CFBundleExecutable"];
    if (!name.length || ![name.lastPathComponent isEqualToString:name]) return nil;
    return [[app stringByAppendingPathComponent:@"Contents/MacOS"] stringByAppendingPathComponent:name];
}

// GOG's game executable, beside the spawner that CFBundleExecutable names.
static NSString *gogExecutable(NSString *app) {
    NSString *game = [bundleExecutable(app) stringByAppendingString:@" GOG"];
    return game && [NSFileManager.defaultManager fileExistsAtPath:game] ? game : nil;
}

static GameStore storeOf(NSString *app) {
    NSFileManager *files = NSFileManager.defaultManager;
    if ([files fileExistsAtPath:[app stringByAppendingPathComponent:@"Contents/_MASReceipt/receipt"]]) return GameStoreAppStore;
    if ([app.stringByStandardizingPath containsString:@"/steamapps/common/"]) return GameStoreSteam;
    if (gogExecutable(app)) return GameStoreGOG;
    for (NSString *name in [files contentsOfDirectoryAtPath:app.stringByDeletingLastPathComponent error:nil])
        if ([name hasPrefix:@"goggame-"]) return GameStoreGOG;
    for (NSString *name in [files contentsOfDirectoryAtPath:[app stringByAppendingPathComponent:@"Contents/Resources"] error:nil])
        if ([name hasPrefix:@"goggame-"]) return GameStoreGOG;
    return GameStoreUnknown;
}

static NSString *findGame(void) {
    NSUserDefaults *defaults = [[NSUserDefaults alloc] initWithSuiteName:LauncherBundleID];
    NSString *remembered = [defaults stringForKey:RememberedGameKey];
    if (remembered && [gameBundleID(remembered) isEqualToString:GameBundleID]) return remembered;
    for (NSString *library in steamLibraries()) {
        NSString *app = [library stringByAppendingPathComponent:@"steamapps/common/Baldurs Gate 3/Baldur's Gate 3.app"];
        if ([gameBundleID(app) isEqualToString:GameBundleID]) return app;
    }
    NSString *gog = @"/Applications/Baldur's Gate 3.app";
    if ([gameBundleID(gog) isEqualToString:GameBundleID] && storeOf(gog) == GameStoreGOG) return gog;
    return nil;
}

static NSString *chooseGame(void) {
    if (!appMode) return nil;
    tell(@"Baldur's Gate 3 wasn't found in your Steam libraries.",
         @"Choose \"Baldur's Gate 3.app\" in your Steam library folder. BG3MFX will remember it.", nil);
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.allowedContentTypes = @[[UTType typeWithIdentifier:@"com.apple.application-bundle"]];
    panel.message = @"Choose Baldur's Gate 3.app";
    if ([panel runModal] != NSModalResponseOK) return nil;
    NSString *app = panel.URL.path;
    if (![gameBundleID(app) isEqualToString:GameBundleID]) {
        tell(@"That isn't Baldur's Gate 3.", @"Choose the game's app, usually in steamapps/common/Baldurs Gate 3.", nil);
        return nil;
    }
    [[[NSUserDefaults alloc] initWithSuiteName:LauncherBundleID] setObject:app forKey:RememberedGameKey];
    return app;
}

#pragma mark - Checks

static NSString *sha256(NSString *path) {
    NSInputStream *stream = [NSInputStream inputStreamWithFileAtPath:path];
    [stream open];
    if (stream.streamStatus != NSStreamStatusOpen) return nil;
    CC_SHA256_CTX context; CC_SHA256_Init(&context);
    NSMutableData *chunk = [NSMutableData dataWithLength:4 << 20];
    NSInteger read;
    while ((read = [stream read:chunk.mutableBytes maxLength:chunk.length]) > 0) CC_SHA256_Update(&context, chunk.bytes, (CC_LONG)read);
    [stream close];
    if (read < 0) return nil;
    unsigned char digest[CC_SHA256_DIGEST_LENGTH]; CC_SHA256_Final(digest, &context);
    NSMutableString *hex = [NSMutableString string];
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; ++i) [hex appendFormat:@"%02x", digest[i]];
    return hex;
}

static NSString *gameExecutable(NSString *app) {
    return storeOf(app) == GameStoreGOG ? gogExecutable(app) : bundleExecutable(app);
}

static NSString *gameVersion(NSString *app) {
    NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:[app stringByAppendingPathComponent:@"Contents/Info.plist"]];
    return info[@"CFBundleVersion"] ?: info[@"CFBundleShortVersionString"] ?: @"unknown";
}

static BOOL running(NSString *bundleID) {
    return [NSRunningApplication runningApplicationsWithBundleIdentifier:bundleID].count > 0;
}

// Starts the game through Steam without MetalFX (normal launch, Larian launcher included).
static void playWithoutMetalFX(void) {
    [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:[@"steam://rungameid/" stringByAppendingString:SteamAppID]]];
}

static BOOL ensureSteam(BOOL dryRun) {
    if (running(SteamBundleID)) return YES;
    if (dryRun) { say(@"Steam: not running (would be started)."); return YES; }
    NSURL *steam = [NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:SteamBundleID];
    if (!steam) {
        tell(@"Steam isn't installed.", @"BG3MFX supports the Steam version of Baldur's Gate 3.", nil);
        return NO;
    }
    say(@"Starting Steam...");
    [NSWorkspace.sharedWorkspace openApplicationAtURL:steam configuration:[NSWorkspaceOpenConfiguration configuration] completionHandler:nil];
    for (int i = 0; i < 120 && !running(SteamBundleID); ++i) [NSThread sleepForTimeInterval:0.5];
    if (!running(SteamBundleID)) {
        tell(@"Steam didn't start.", @"Start Steam, sign in, and try again.", nil);
        return NO;
    }
    // Give Steam time to sign in; the game connects to it at startup.
    [NSThread sleepForTimeInterval:10];
    return YES;
}

// Starts `path` in its own session, so closing the terminal doesn't end the
// game, with its output in `log`. Returns 0 or an errno.
static int spawnDetached(const char *path, char *const argv[], char *const envp[], const char *log) {
    posix_spawnattr_t attributes;
    posix_spawn_file_actions_t actions;
    int error = posix_spawnattr_init(&attributes);
    if (error) return error;
    if ((error = posix_spawn_file_actions_init(&actions))) { posix_spawnattr_destroy(&attributes); return error; }
    pid_t pid = 0;
    if (!(error = posix_spawnattr_setflags(&attributes, POSIX_SPAWN_SETSID)) &&
        !(error = posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)) &&
        !(error = posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, log, O_WRONLY | O_CREAT | O_TRUNC, 0644)) &&
        !(error = posix_spawn_file_actions_adddup2(&actions, STDOUT_FILENO, STDERR_FILENO)))
        error = posix_spawn(&pid, path, &actions, &attributes, argv, envp);
    posix_spawn_file_actions_destroy(&actions);
    posix_spawnattr_destroy(&attributes);
    return error;
}

// GOG's spawner would load the runtime itself and be refused as an unknown
// build, so the game it spawns is started in its place.
static int startGOG(NSString *executable, NSDictionary<NSString *, NSString *> *extra, NSArray<NSString *> *arguments) {
    NSMutableDictionary<NSString *, NSString *> *environment = [NSProcessInfo.processInfo.environment mutableCopy];
    [environment removeObjectForKey:@"__CFBundleIdentifier"]; // the terminal's, or this app's
    [environment addEntriesFromDictionary:extra];
    char **argv = calloc(arguments.count + 2, sizeof *argv), **envp = calloc(environment.count + 1, sizeof *envp);
    if (!argv || !envp) { free(argv); free(envp); return 1; }
    size_t n = 0;
    argv[n++] = strdup(executable.fileSystemRepresentation);
    for (NSString *argument in arguments) argv[n++] = strdup(argument.UTF8String);
    n = 0;
    for (NSString *key in environment) envp[n++] = strdup([NSString stringWithFormat:@"%@=%@", key, environment[key]].UTF8String);
    NSString *log = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Logs/BG3MFX.log"];
    int error = spawnDetached(executable.fileSystemRepresentation, argv, envp, log.fileSystemRepresentation);
    for (char **item = argv; *item; ++item) free(*item);
    for (char **item = envp; *item; ++item) free(*item);
    free(argv); free(envp);
    if (error) {
        tell(@"Baldur's Gate 3 couldn't be started.", @(strerror(error)), nil);
        return 1;
    }
    say(@"Launching Baldur's Gate 3 (GOG) with bg3mfx " BG3MFX_VERSION ". Game output: ~/Library/Logs/BG3MFX.log");
    return 0;
}

#pragma mark - Commands

static int launch(NSString *appOverride, BOOL dryRun) {
    NSString *app = appOverride ?: findGame() ?: chooseGame();
    if (!app) {
        if (!appMode) tell(@"Baldur's Gate 3 wasn't found in your Steam libraries.",
            @"Install it with Steam, or pass its location with --game \"/path/to/Baldur's Gate 3.app\".", nil);
        return 1;
    }
    if (![gameBundleID(app) isEqualToString:GameBundleID]) {
        tell(@"That isn't Baldur's Gate 3.", app, nil); return 1;
    }
    GameStore store = storeOf(app);
    if (store == GameStoreAppStore) {
        tell(@"The Mac App Store version of Baldur's Gate 3 isn't supported.",
             @"macOS doesn't allow add-ons to be loaded into App Store apps.", nil);
        return 1;
    }
    BOOL gog = store == GameStoreGOG;
    NSString *executable = gameExecutable(app);
    NSString *testSHA256 = dryRun ? NSProcessInfo.processInfo.environment[@"BG3MFX_TEST_SUPPORTED_SHA256"] : nil;
    NSArray<NSString *> *expected = testSHA256 ? @[testSHA256] : supportedSHA256s();
    say([NSString stringWithFormat:@"Game: %@ (version %@)", app, gameVersion(app)]);
    NSString *digest = executable ? sha256(executable) : nil;
    if (!digest || ![expected containsObject:digest]) {
        NSString *detail = [NSString stringWithFormat:
            @"This copy is version %@. BG3MFX %s supports versions %@. A game update usually needs a BG3MFX update.",
            gameVersion(app), BG3MFX_VERSION, supportedVersions()];
        if (appMode) {
            if (tell(@"This version of Baldur's Gate 3 isn't supported yet.", detail, @[@"Play Without MetalFX", @"Cancel"]) == 0 && !dryRun) {
                if (gog) [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:app]];
                else playWithoutMetalFX();
            }
        } else tell(@"This version of Baldur's Gate 3 isn't supported yet.",
                    [detail stringByAppendingString:gog ? @"\nStart the game as usual to play without MetalFX."
                                                            : @"\nStart the game from Steam to play without MetalFX."], nil);
        return 1;
    }
    NSString *runtime = runtimePath();
    if (![NSFileManager.defaultManager isReadableFileAtPath:runtime]) {
        tell(@"The BG3MFX runtime is missing.", [@"Reinstall BG3MFX. Expected: " stringByAppendingString:runtime], nil);
        return 1;
    }
    if (running(GameBundleID) && !dryRun) {
        tell(@"Baldur's Gate 3 is already running.", @"Quit the game, then start it with BG3MFX.", nil);
        return 1;
    }
    if (!gog && !ensureSteam(dryRun)) return 1;

    // Metal loads its HUD only when MTL_HUD_ENABLED is set at launch, so the
    // Show Metal HUD checkbox can toggle it in-game. Start hidden unless the
    // checkbox was left on.
    NSNumber *hud = CFBridgingRelease(CFPreferencesCopyAppValue(CFSTR("BG3MFXMetalHUD"), (__bridge CFStringRef)GameBundleID));
    NSMutableDictionary *environment = [@{
        @"DYLD_INSERT_LIBRARIES": runtime,
        @"BG3MFX_ENABLE": @"1",
        @"MTL_HUD_ENABLED": @"1",
        // BG3 reads numbers with the C library, so a decimal comma (Russian and
        // other numeric locales, which a terminal's LANG can pass on) breaks its
        // UI icons, cutscene cameras and lighting. The game is run with the C
        // numeric locale, as it is when Steam starts it.
        @"LC_NUMERIC": @"C",
    } mutableCopy];
    if (![hud isKindOfClass:NSNumber.class] || !hud.boolValue) environment[@"MTL_HUD_HIDDEN"] = @"1";
    if (!gog) { environment[@"SteamAppId"] = SteamAppID; environment[@"SteamGameId"] = SteamAppID; }
    // The runtime enables nothing by default; players get every feature. Set a
    // variable to 0 to turn that feature off.
    for (NSString *key in @[@"BG3MFX_FEATURE_METAL_HUD", @"BG3MFX_FEATURE_METALFX",
            @"BG3MFX_FEATURE_IMPROVED_SHADOWS",
            @"BG3MFX_FEATURE_METAL4_RENDERER", @"BG3MFX_FEATURE_SCRIPTING_ENGINE_IMPROVEMENTS", @"BG3MFX_FEATURE_POWER_MODE",
            @"BG3MFX_FEATURE_REDUCE_LOCKING", @"BG3MFX_FEATURE_SSAO_BLUR_FIX",
            @"BG3MFX_FEATURE_IMPROVED_DRAW_DISTANCE", @"BG3MFX_FEATURE_LARGER_TEXTURE_CACHE", @"BG3MFX_FEATURE_FASTER_TEXTURE_STREAMING", @"BG3MFX_FEATURE_REDUCE_DIALOG_POP_IN",
            @"BG3MFX_FEATURE_ANIMATION_OPTIMIZATIONS", @"BG3MFX_FEATURE_IMPROVED_DISPLAY",
            @"BG3MFX_FEATURE_MAX_FRAME_RATE", @"BG3MFX_FEATURE_SCRIPT_FIXES",
            @"BG3MFX_FEATURE_NOTCH_AREA"])
        environment[key] = NSProcessInfo.processInfo.environment[key] ?: @"1";
    NSArray *arguments = @[@"-NoLauncher", @"1"];
    if (dryRun) {
        say([NSString stringWithFormat:@"Runtime: %@", runtime]);
        for (NSString *key in [environment.allKeys sortedArrayUsingSelector:@selector(compare:)])
            say([NSString stringWithFormat:@"Environment: %@=%@", key, environment[key]]);
        say([@"Arguments: " stringByAppendingString:[arguments componentsJoinedByString:@" "]]);
        say(@"Dry run: the game was not started.");
        return 0;
    }
    if (gog) return startGOG(executable, environment, arguments);
    NSWorkspaceOpenConfiguration *configuration = [NSWorkspaceOpenConfiguration configuration];
    configuration.environment = environment;
    configuration.arguments = arguments;
    configuration.createsNewApplicationInstance = YES;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    __block NSError *failure = nil;
    [NSWorkspace.sharedWorkspace openApplicationAtURL:[NSURL fileURLWithPath:app] configuration:configuration
        completionHandler:^(NSRunningApplication *game, NSError *error) {
            (void)game; failure = error; dispatch_semaphore_signal(done); }];
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    if (failure) {
        tell(@"Baldur's Gate 3 couldn't be started.", failure.localizedDescription, nil);
        return 1;
    }
    say(@"Launching Baldur's Gate 3 with bg3mfx " BG3MFX_VERSION ".");
    return 0;
}

// Homebrew's versioned Cellar path changes on upgrade; its opt path does not.
static NSString *stableExecutable(void) {
    NSString *path = executablePath();
    NSRange cellar = [path rangeOfString:@"/Cellar/bg3mfx/"];
    if (cellar.location == NSNotFound) return path;
    NSString *prefix = [path substringToIndex:cellar.location];
    return [prefix stringByAppendingPathComponent:@"opt/bg3mfx/bin/bg3mfx"];
}

// Installed: <prefix>/share/bg3mfx/BG3MFX.icns. Build tree: beside the launcher.
static NSString *iconPath(void) {
    NSString *bin = executablePath().stringByDeletingLastPathComponent;
    NSString *installed = [bin.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"share/bg3mfx/BG3MFX.icns"];
    NSFileManager *files = NSFileManager.defaultManager;
    if ([files isReadableFileAtPath:installed]) return installed;
    NSString *built = [bin stringByAppendingPathComponent:@"BG3MFX.icns"];
    return [files isReadableFileAtPath:built] ? built : nil;
}

static int installApp(NSString *directory) {
    NSFileManager *files = NSFileManager.defaultManager;
    NSString *folder = directory ?: [NSHomeDirectory() stringByAppendingPathComponent:@"Applications"];
    NSString *app = [folder stringByAppendingPathComponent:[AppName stringByAppendingPathExtension:@"app"]];
    NSString *macOS = [app stringByAppendingPathComponent:@"Contents/MacOS"];
    NSError *error = nil;
    if ([files fileExistsAtPath:app] && ![files removeItemAtPath:app error:&error]) {
        tell(@"Couldn't replace the existing app.", error.localizedDescription, nil); return 1;
    }
    if (![files createDirectoryAtPath:macOS withIntermediateDirectories:YES attributes:nil error:&error]) {
        tell(@"Couldn't create the app.", error.localizedDescription, nil); return 1;
    }
    NSMutableDictionary *info = [@{
        @"CFBundleIdentifier": LauncherBundleID,
        @"CFBundleName": AppName,
        @"CFBundleDisplayName": AppName,
        @"CFBundleExecutable": @"bg3mfx",
        @"CFBundlePackageType": @"APPL",
        @"CFBundleShortVersionString": @BG3MFX_VERSION,
        @"CFBundleVersion": @BG3MFX_VERSION,
        @"LSMinimumSystemVersion": @"26.0",
        @"LSApplicationCategoryType": @"public.app-category.games",
        // No Dock icon or window: the app only launches the game or shows an alert.
        @"LSUIElement": @YES,
    } mutableCopy];
    // The icon is a copy, so the app keeps it if the installed file goes away.
    // Without one the app still works, with macOS's generic icon.
    NSString *icon = iconPath();
    NSString *resources = [app stringByAppendingPathComponent:@"Contents/Resources"];
    if (icon && [files createDirectoryAtPath:resources withIntermediateDirectories:YES attributes:nil error:nil] &&
        [files copyItemAtPath:icon toPath:[resources stringByAppendingPathComponent:@"BG3MFX.icns"] error:nil])
        info[@"CFBundleIconFile"] = @"BG3MFX";
    if (![info writeToURL:[NSURL fileURLWithPath:[app stringByAppendingPathComponent:@"Contents/Info.plist"]] error:&error]) {
        tell(@"Couldn't write the app's Info.plist.", error.localizedDescription, nil); return 1;
    }
    // The app runs the installed command, so `brew upgrade` updates it too.
    NSString *target = stableExecutable();
    if (![files createSymbolicLinkAtPath:[macOS stringByAppendingPathComponent:@"bg3mfx"] withDestinationPath:target error:&error]) {
        tell(@"Couldn't link the app to bg3mfx.", error.localizedDescription, nil); return 1;
    }
    printf("Created %s\nOpen it like any app, or add it to Steam with Games > Add a Non-Steam Game to My Library.\n", app.UTF8String);
    return 0;
}

// Homebrew can't ask questions or write outside its prefix while installing,
// so the first interactive run in Terminal offers the app instead, once.
static void offerApp(void) {
    if (!isatty(STDIN_FILENO) || !isatty(STDOUT_FILENO)) return;
    CFStringRef domain = (__bridge CFStringRef)LauncherBundleID;
    if (CFPreferencesGetAppBooleanValue((__bridge CFStringRef)OfferedAppKey, domain, NULL)) return;
    NSString *app = [[NSHomeDirectory() stringByAppendingPathComponent:@"Applications"]
        stringByAppendingPathComponent:[AppName stringByAppendingPathExtension:@"app"]];
    if (![NSFileManager.defaultManager fileExistsAtPath:app]) {
        printf("Add BG3MFX to your Applications folder, so you can open it from Launchpad,\n"
               "Spotlight or the Dock, or add it to Steam? [Y/n] ");
        fflush(stdout);
        char answer[16];
        if (!fgets(answer, sizeof answer, stdin)) { printf("\n"); return; }  // Ask again next time.
        if (answer[0] == 'n' || answer[0] == 'N') printf("You can add it later with: bg3mfx install-app\n");
        else installApp(nil);
    }
    CFPreferencesSetAppValue((__bridge CFStringRef)OfferedAppKey, kCFBooleanTrue, domain);
    CFPreferencesAppSynchronize(domain);
}

static void usage(void) {
    printf("bg3mfx %s: MetalFX upscaling and frame generation for Baldur's Gate 3 (Steam and GOG)\n\n"
           "Usage:\n"
           "  bg3mfx                 Start Baldur's Gate 3 with MetalFX\n"
           "  bg3mfx install-app     Add \"BG3MFX\" to ~/Applications\n"
           "  bg3mfx --version       Show the version\n\n"
           "Options:\n"
           "  --game PATH            Use this Baldur's Gate 3.app\n"
           "  --dry-run              Check everything, but don't start the game\n\n"
           "The Steam version needs Steam running (bg3mfx starts it if needed). Choose MetalFX options in\n"
           "the game under Options > Video. Supported game versions: %s.\n",
           BG3MFX_VERSION, BG3MFX_SUPPORTED_VERSIONS);
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        // The app's executable is a symlink to the installed command, so the
        // kernel reports the command's path; LaunchServices still identifies
        // the app it opened in __CFBundleIdentifier.
        appMode = [NSBundle.mainBundle.bundleIdentifier isEqualToString:LauncherBundleID] ||
            [NSProcessInfo.processInfo.environment[@"__CFBundleIdentifier"] isEqualToString:LauncherBundleID];
        if (appMode) { [NSApplication sharedApplication]; NSApp.activationPolicy = NSApplicationActivationPolicyAccessory; }
        NSString *game = nil, *destination = nil, *command = nil;
        BOOL dryRun = NO;
        for (int i = 1; i < argc; ++i) {
            NSString *argument = @(argv[i]);
            if ([argument isEqualToString:@"--version"] || [argument isEqualToString:@"-v"]) { printf("bg3mfx %s\n", BG3MFX_VERSION); return 0; }
            else if ([argument isEqualToString:@"--help"] || [argument isEqualToString:@"-h"]) { usage(); return 0; }
            else if ([argument isEqualToString:@"--dry-run"]) dryRun = YES;
            else if ([argument isEqualToString:@"--game"] && i + 1 < argc) game = @(argv[++i]);
            else if ([argument isEqualToString:@"--to"] && i + 1 < argc) destination = @(argv[++i]);
            else if ([argument isEqualToString:@"install-app"] && !command) command = argument;
            else if (appMode && [argument hasPrefix:@"-psn"]) continue;
            else { fprintf(stderr, "bg3mfx: unknown argument %s (see bg3mfx --help)\n", argv[i]); return 2; }
        }
        if ([command isEqualToString:@"install-app"]) return installApp(destination);
        if (!appMode && !dryRun) offerApp();
        return launch(game, dryRun);
    }
}

# BG3MFX

BG3MFX mods Baldur's Gate 3 on Mac to improve performance and reduce power usage. It does not alter any actual game files on disk.

- Framerate improvements anywhere from **50% to 100%** at no visual loss.

- CPU consumption up to **~75% lower**, meaning less heat and fan noise.

## Table of Contents

- [Features](#features)
- [How it works](#how-it-works)
- [Requirements](#requirements)
- [Install](#install)
- [Play](#play)
- [Tips](#tips)
- [Troubleshooting](#troubleshooting)
- [Disabling features](#disabling-features)
- [Uninstall](#uninstall)
- [Building from source and contributing](#building-from-source-and-contributing)
- [License and credits](#license-and-credits)

> **Unofficial and experimental.** BG3MFX is a fan project, not affiliated
> with or endorsed by Larian Studios or Apple. Use it at your own risk. Your
> saves are not touched, but please keep backups as you would with any mod.

> **Built with AI assistance.** Much of BG3MFX's code and documentation was
> written with an AI coding assistant (Claude by Anthropic), directed, reviewed
> and tested in the game by the author. It may still contain mistakes; please
> report anything that looks wrong.

## Features

### GPU features

| Feature | Description |
| --- | --- |
| **Metal 4 Renderer** | Complete replacement of the game's Metal 3 rendering engine with a Metal 4 engine, bringing parallel command encoding and other improvements. Meshes better with MetalFX features, which in prior versions bridged the game's Metal 3 to BG3MFX's Metal 4 MetalFX. The picture stays the game's own. MetalFX, Improved Shadows, Improved Display, Ambient Occlusion Blur Fix and Snap to Native FPS need it. |
| **MetalFX Frame Generation** | Creates extra frames for smoother motion. Requires VSync set to Double or Triple Buffering. |
| **MetalFX Spatial Upscaling** | Upscales a smaller rendered image to the final game resolution. |
| **MetalFX Temporal Upscaling** | Builds an upscaled image from current and earlier frames; better quality than spatial. |
| **Ultra Performance** | An extra MetalFX Temporal quality that renders at the lowest resolution MetalFX accepts on your Mac (1/9 of the pixels on an M5 Pro), for the highest frame rate at the lowest image quality. |
| **CAS Sharpening with MetalFX** | Keeps the game's CAS sharpening tick box and slider working with MetalFX Spatial and Temporal; the game normally allows CAS only with upscaling off. |
| **Improved Shadows** | Draws the sun's shadows once per frame instead of twice, replaces the sun shadow filter to fix dotted lines, diamond patches and dark slopes, and removes the black wedges that torches and other point lights throw around themselves. |
| **Ambient Occlusion Blur Fix** | Fixes the game's ambient occlusion blur, which on Macs smooths only vertically, so it smooths horizontally too. |
| **Improved Draw Distance** | Keeps small props such as lamps, sconces and clutter, and their shadows, drawn about twice as far away (up to about 85–95 m instead of 45–60 m), so they pop in less. Larger objects and level of detail are unchanged. |
| **Reduce Dialog Pop-in** | Keeps the sharpest textures of your party and nearby characters loaded, so clothes, armor and faces are less likely to sharpen in view when a dialogue starts. |
| **Faster Texture Streaming** | Lets the game prepare twice as many texture pieces at once, to shorten the time that surfaces stay blurry before they sharpen. |
| **Larger Texture Cache** | On Macs with more than 16 GB of memory available to graphics, keeps more textures loaded, so fewer have to load again when you return to an area. Uses more memory: up to 8 GB for this cache instead of 2 GB. |
| **Improved Display** | Replaces the game's Windows-style HDR with macOS EDR, which uses your screen's real brightness headroom. Pick the look with **Color Mode** in Options → Video:<br>• **Improved SDR**: the game's SDR look, with accurate color and no banding.<br>• **Vivid SDR**: Improved SDR with stronger color, as saturated as the game's HDR (about 1.4×).<br>• **Improved HDR**: SDR's mid tones and natural color, with P3 color and highlights as bright as your screen allows.<br>• **Vivid HDR**: Improved HDR with the game's stronger HDR color (about 1.4×).<br>Your choice is saved. Until you pick, screens with brightness headroom use Improved HDR, including the Apple Studio Display and MacBook Air below full brightness, and others use Improved SDR. The launcher's HDR option no longer matters, and HDR calibration skips the peak-brightness step. |

### CPU features

| Feature | Description |
| --- | --- |
| **Power Mode** | Choose Improved, Low Power or Eco in Options → Gameplay. In every mode, idle game threads sleep instead of repeatedly checking for work. **Improved** gives the highest frame rate. **Low Power** uses less power, but the frame rate can drop when your Mac is busy. **Eco** uses way less power for about half the frame rate, with longer loading. Pairs well with MetalFX Frame Generation. |
| **Scripting Engine Improvements** | Lets script memory cleanup rest when there is little to clean, and removes two system calls from each protected script call. |
| **Reduced Locking** | Gives each worker its own share of the frame's draw-constant memory instead of taking a shared lock for every draw. |
| **Animation Optimizations** | Replaces the game's slowest animation math with optimized versions that give identical results. |

### Other

| Feature | Description |
| --- | --- |
| **Metal HUD** | Shows Apple's on-screen performance overlay. |
| **Snap to Native FPS** | Keeps Max Frame Rate on rates your display shows evenly, such as 120, 80, 60, 48, 40 and 30 on ProMotion, and paces frames to it. |
| **Notch Area** | On MacBooks with a notch, the picture can fill the screen beside the notch, and the game's menus move out from behind it. Pick **Native** under **Aspect Ratio** in Options → Video. Other shapes such as 16:10 stay below the notch. |
| **Video Options Menu Fix** | Fixes base game bugs that can make the video menu unresponsive in fullscreen, or leave **Resolution** empty after you change **Aspect Ratio**. |
| **Borderless Refresh Rate Fix** | Fixes a base game bug that limits a borderless window to the refresh rate chosen for fullscreen. Part of the Metal 4 Renderer. |
| **Borderless Notch Fix** | Fixes a base game bug that starts borderless mode on a MacBook with a notch with the bottom of the picture off screen until the resolution is changed, and one that stretches the picture in borderless mode. |
| **Character Creation Crash Fix** | Fixes a base game bug that can freeze or crash the game when entering character creation at certain screen resolutions. Part of the Metal 4 Renderer. |
| **Script Fixes** | Corrects 95 of the game's own script files, 90 of them for NPC behavior, and speeds up three often-used spell checks. It changes gameplay: for example, enemies can now use weapon actions such as Topple, so expect tougher fights. Files that another mod replaces are left alone. See the [full list of fixes](src/features/script-fixes/README.md). |

## How it works

The `bg3mfx` launcher verifies your Steam build and loads BG3MFX's runtime into
the game when it starts, without changing the game files on disk. The runtime
draws the game's frames with Metal 4, where it adds MetalFX upscaling, frame
generation and the display and shadow improvements. It also uses hooks (small
interceptors that adjust selected game operations as they run) to reduce processor
and power use, and to keep more and sharper textures loaded. See the
[developer documentation](docs/dev/development.md) for implementation details.

## Requirements

- M1 or newer with macOS Tahoe or newer.
- Baldur's Gate 3 for Mac, most-up-to-date version (only the Steam version has been tested; GOG may work).
- [Homebrew](https://brew.sh/) for installation.

## Install

```sh
brew update
brew trust --formula andrewtriestocode/brews/bg3mfx
brew install andrewtriestocode/brews/bg3mfx
```

Homebrew asks you to trust formulae from outside its official taps before it
will install them; the second command trusts only BG3MFX. Homebrew then
builds BG3MFX on your Mac, which takes a few seconds.

The first time you run `bg3mfx` in Terminal, it offers to add **BG3MFX** to the
Applications folder in your home folder, so you can open it from Launchpad,
Spotlight or the Dock, or add it to Steam with **Games → Add a Non-Steam Game to
My Library**. To add it later, or to give an app made before BG3MFX 0.8.1 its
new icon, run:

```sh
bg3mfx install-app
```

The app runs the installed `bg3mfx`, so `brew upgrade` updates it too.

## Play

- open **BG3MFX** from your Applications folder, or
- run `bg3mfx` in Terminal.

Baldur's Gate 3 starts with features available. In the game, go to
**Options** → **Video** screen to configure applicable features.

## Tips

- Turn on **Show Metal HUD** (Options → Video → General) to see your frame rate.
- Temporal Upscaling is more resource intensive than spatial but produces much better image quality.
- **Ultra Performance** gives the most frame rate but the softest image. Try it at a high output resolution, and tick **CAS** to sharpen the result.
- At lower game resolution higher quality upscaling is needed to get a good result. At higher resolutions even the performance quality option can produce good results.
- **Frame Generation** works best on a high refresh rate display, such as a
  MacBook Pro's 120 Hz ProMotion screen, and it **requires VSync** (Double or Triple Buffering): the
  checkbox is dimmed while VSync is Off, and VSync can't be set to Off while
  it is ticked. Set the game's
  FPS limiter to half the frame rate you want to see (for example, 60 on a
  120 Hz display).
- The frame limiter will significantly reduce cpu and gpu usage. Tick
  **Snap to Native FPS** (under Max Frame Rate) so the limit is one your
  display shows evenly; other limits fall to the next rate it can show.
- After you untick **Frame Generation**, the Metal HUD keeps showing its frame
  interpolation panel until the game restarts. That is the HUD, not Frame
  Generation: when the HUD's FPS matches its rendered FPS, it is off.

## Troubleshooting

**"This version of Baldur's Gate 3 isn't supported yet."** The game was
updated. Run `brew upgrade` to get the latest BG3MFX. If there isn't a
release for the new game version yet, play from Steam as usual in the meantime.

**"Baldur's Gate 3 wasn't found."** BG3MFX looks in your Steam libraries.
If you opened the app, it lets you choose the game's location. In Terminal, use
`bg3mfx --game "/path/to/Baldur's Gate 3.app"`.

**"The game is using Metal 3" or "The game switched to Metal 3."** The Metal 4
Renderer ran into a problem, so the game went on with its own renderer. You can
keep playing. Until you restart the game, the features that need Metal 4 are off:
MetalFX, Improved Shadows, Improved Display, Ambient Occlusion Blur Fix and Snap to
Native FPS. Without upscaling the game runs at full resolution, so it can be
slower. Your settings are kept. If it keeps happening, please
[open an issue](https://github.com/AndrewTriesToCode/bg3mfx/issues) with the
message text, your Mac model, and what you were doing.

**Check your setup without starting the game:** `bg3mfx --dry-run`.

## Disabling features

To turn off an upscaler, set **Upscaling Type** to **Off** in Options → Video.
Untick **MetalFX Frame Generation** or **Show Metal HUD** to turn off those
options.

`bg3mfx` turns every feature on. To turn one off, set its variable to `0` in
the environment used to launch `bg3mfx`:

| Feature | Environment variable |
| --- | --- |
| **Metal 4 Renderer** | `BG3MFX_FEATURE_METAL4_RENDERER=0` also turns off MetalFX, Improved Shadows, Improved Display, Ambient Occlusion Blur Fix, Snap to Native FPS, Borderless Refresh Rate Fix and Character Creation Crash Fix. |
| **MetalFX upscaling and Frame Generation** | `BG3MFX_FEATURE_METALFX=0` removes the MetalFX options from Options → Video, including Ultra Performance. |
| **Improved Shadows** | `BG3MFX_FEATURE_IMPROVED_SHADOWS=0` |
| **Power Mode** | `BG3MFX_FEATURE_POWER_MODE=0` |
| **Scripting Engine Improvements** | `BG3MFX_FEATURE_SCRIPTING_ENGINE_IMPROVEMENTS=0` |
| **Reduced Locking** | `BG3MFX_FEATURE_REDUCE_LOCKING=0` |
| **Ambient Occlusion Blur Fix** | `BG3MFX_FEATURE_SSAO_BLUR_FIX=0` |
| **Improved Draw Distance** | `BG3MFX_FEATURE_IMPROVED_DRAW_DISTANCE=0` |
| **Reduce Dialog Pop-in** | `BG3MFX_FEATURE_REDUCE_DIALOG_POP_IN=0` |
| **Faster Texture Streaming** | `BG3MFX_FEATURE_FASTER_TEXTURE_STREAMING=0` |
| **Larger Texture Cache** | `BG3MFX_FEATURE_LARGER_TEXTURE_CACHE=0` |
| **Improved Display** | `BG3MFX_FEATURE_IMPROVED_DISPLAY=0` |
| **Animation Optimizations** | `BG3MFX_FEATURE_ANIMATION_OPTIMIZATIONS=0` |
| **Notch Area** | `BG3MFX_FEATURE_NOTCH_AREA=0` |
| **Metal HUD** | `BG3MFX_FEATURE_METAL_HUD=0` removes the Show Metal HUD option. |
| **Snap to Native FPS** | `BG3MFX_FEATURE_MAX_FRAME_RATE=0` removes the option. |
| **Script Fixes** | `BG3MFX_FEATURE_SCRIPT_FIXES=0` |

## Uninstall

```sh
brew uninstall bg3mfx
brew untap andrewtriestocode/brews
brew untrust --formula andrewtriestocode/brews/bg3mfx
rm -rf ~/Applications/"BG3MFX.app"   # if you added the app
```

## Building from source and contributing

See [docs/dev/development.md](docs/dev/development.md) for building, testing,
and releasing. Bug reports and pull requests are welcome.

## License and credits

BG3MFX is released under the [MIT License](LICENSE). It contains no game
files or assets, and downloading it doesn't give you the game: you need your own
copy of Baldur's Gate 3 from Steam.

Baldur's Gate 3 is a trademark of Larian Studios. Apple, Mac, Metal, MetalFX and
ProMotion are trademarks of Apple Inc.

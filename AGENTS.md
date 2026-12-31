# BG3MFX project instructions

## Product behavior

- Players install with Homebrew (`packaging/homebrew/bg3mfx.rb`, published in
  the `AndrewTriesToCode/homebrew-brews` tap) and start the game with the
  `bg3mfx` launcher (`src/launcher/`), which supports the Steam build only and
  never modifies the game. Keep README.md player-facing; developer material goes
  in `docs/dev/`.

## Repository layout

- `src/features/<feature>/` contains each feature's runtime code, including
  infrastructure features such as metal4-renderer; every feature registers with
  root. Graphics features depend on metal4-renderer through its `Renderer.h`, never
  the other way around. Keep code that several features share in `src/common/`.
- `src/launcher/` contains the Homebrew-installed player launcher.
- `tests/features/`, `tests/integration/`, `tests/common/`, and
  `tests/launcher/` follow the code boundaries. `tools/analysis/`, `tools/launch/`,
  `tools/probes/`, `tools/reference/`, `tools/release/`, and `tools/build/`
  contain developer tools; they are not installed by Homebrew.
- Feature folders should include a README describing behavior, implementation,
  and measured or estimated improvement. Keep the source map in [architecture](docs/dev/architecture.md) up to date.
- Build outputs go in `build/bin/`; new transient traces, captures, and other
  diagnostic evidence go under `build/evidence/`. Store retained baseline
  evidence for any feature directly under `build/analysis/baseline/`. Put
  feature-specific investigation artifacts that are not baseline evidence in
  sibling folders under `build/analysis/` matching `src/features/` names. Put
  generated current-analysis artifacts under the sibling
  `build/analysis/current/`; every generation there must cover all features,
  not just the feature currently being investigated. Keep downloaded
  references under ignored `build/` paths.

## Development and tests

- Never push commits upstream without first checkign with the user.
- Never edit README.md without first checking with the user.
- Use available skills and capabilities such as gpucapture and gputrace.
- `make` builds the runtime and the `bg3mfx` launcher. `make -j8 test` runs
  the feature and renderer checks, and `make test-present` Frame Generation's
  presenting, in a small window. `make test-python` checks the player launcher and the development
  launch helper. Keep synthetic, offscreen, and displayed results
  distinct in reports.
- `make clean` removes only `build/bin/`; `make clean-evidence` removes only
  `build/evidence/`. Neither command migrates or removes older data elsewhere
  under `build/`.
- The runtime has no diagnostics: no event logs, traces, counters or diagnostic build. Temporary diagnostics are allowed while developing a feature, but must be removed before the feature is committed. Do not add custom diagnostics for data that can be obtained from other tools like gpu capture, Metal logging, or cpu sampling.
- Probes (opt-in checks, captures, forced failures and overrides) are development-time tools. Keep them temporary or under `build/`; do not add them to the runtime or commit them. The only exceptions are the standalone programs in `tools/probes/`, which are never part of the runtime.
- Failures are not diagnostics: report them through `BG3MFXFail` (`src/common/Notice.h`).
- Do not distribute BG3 executables, extracted game assets, or user
  credentials. Modified shaders are acceptable. Local captures and downloaded references stay in ignored
  `build/`.
- When adding a supported Steam build or changing native menu or renderer offsets,
  use the executable validation in step 1 of [Releasing](docs/dev/development.md#releasing).
  See [SupportedBuild.h](src/common/native/SupportedBuild.h) for the supported game
  versions, executable SHA-256s and ARM64 UUIDs, and `src/common/native/builds/`
  for each build's native addresses.
- Read [architecture](docs/dev/architecture.md) when planning implementations.
- Keep feature test lightweight. Any probing or testing needed to determine development issues should be ephemerial or in the build directory.
- Try to build new features taking advantage of other existing features such as custom-render-stages. If a new feature has functionality that might be useful to other existing or future features ask the user if it should be factored out into its own feature.

## Live BG3 tests

- Keep Steam running.
- Skip the launcher and intro if possible.
- Give user instructions on how to interface with app to get the data you need. Do not control the app.
- Choose the launch by what the run is for:
  - Feature development and first live tests: the launch helper
    (`tools/launch/bg3mfx.py launch --feature …`), which keeps its checks, the
    feature environment, the game's stderr and its exit code. The game is a
    child of your shell, so when starting it as a background command run
    `setopt NO_BG_NICE` in the same shell first: zsh otherwise renices
    background jobs (`&`) by +5 (`BG_NICE`), the game inherits nice 5, and
    only root can lower it again, so the game must be relaunched.
  - Performance measurements (frame rate, CPU, power) and GPU captures: `open`
    (or the user launches it), so the game is a child of launchd and inherits
    nothing from your process tree. Pass variables with `open --env`; they are
    ignored if BG3 is already running. Read failures with `log show` (subsystem
    `com.bg3mfx`). Confirm the runtime loads before relying on
    `open --env DYLD_INSERT_LIBRARIES=…`.
- After any launch, verify the running game has no performance penalty, e.g.
  `ps -o nice -p <PID>` is 0 like a user-launched app such as Finder. The only
  expected penalties are overheads we chose for diagnostics, such as
  `MTL_CAPTURE_ENABLED=1` for a GPU capture.
- BG3 caps itself at 30 fps whenever it is not the front app. The cap is
  hard-coded, with no setting. Turn it off for tests after each launch, so that
  results do not depend on which app is in front. This changes only the running
  process, and lasts until the game quits:

  ```sh
  lldb --batch -p "$(pgrep -f "MacOS/Baldur's Gate 3" | head -1)" \
    -o 'expr -- (void)((*(unsigned char **)&Global)[0xf] = 0)' \
    -o 'expr -- (void)(*(unsigned short *)(*(unsigned char **)&_ZN7BaseApp13s_AppInstanceE + 0x146) = *(unsigned short *)(*(unsigned char **)&_ZN7BaseApp13s_AppInstanceE + 0x144))' \
    -o 'expr -- (void)(*(long *)(*(unsigned char **)&_ZN7BaseApp13s_AppInstanceE + 0xd0) = 0)' \
    -o detach
  ```

  The first line clears BG3's own switch for the cap. The other two lift a cap
  already in force, and also clear the game's own frame limit until its next
  focus or video settings change. Offsets are checked on 4.1.1.7854485 only. In
  the background macOS may still composite the game and turn Game Mode off, so
  compare only runs made in the same state, as shown by the Metal HUD.

## Local installation

- The Steam app is
`/Users/acw/Library/Application Support/Steam/steamapps/common/Baldurs Gate 3/Baldur's Gate 3.app`.
- Do not modify its bytes for development; the launch helper leaves the bundle unchanged.

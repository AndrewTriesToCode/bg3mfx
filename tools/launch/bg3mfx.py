#!/usr/bin/env python3
"""Inspect and launch the BG3MFX development runtime."""

import argparse
import hashlib
from datetime import datetime
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys

DEFAULT_APP = (
    Path.home()
    / "Library/Application Support/Steam/steamapps/common/Baldurs Gate 3/Baldur's Gate 3.app"
)
# The development helper runs from this source tree. Installed player builds
# compile these same definitions directly into the launcher.
_BUILD_HEADER = (Path(__file__).resolve().parents[2] / "src/common/native/SupportedBuild.h").read_text()


def supported_builds():
    """{executable SHA-256: version} from BG3MFX_SUPPORTED_BUILDS."""
    builds = dict(
        (sha256, version)
        for version, sha256 in re.findall(
            r'^\s*X\("([^"\n]+)", "([0-9a-f]{64})", "[0-9A-F-]{36}"\)', _BUILD_HEADER, re.MULTILINE
        )
    )
    if not builds:
        raise ValueError("Missing supported-build definitions: BG3MFX_SUPPORTED_BUILDS")
    return builds


SUPPORTED_BUILDS = supported_builds()
# The runtime enables only the features named here (BG3MFX_FEATURE_<NAME>=1),
# with the features they require or want, so a live test exercises one at a time. The
# player launcher enables all of them.
FEATURES = (
    "metal-hud",
    "max-frame-rate",
    "metal4-renderer",
    "metalfx",
    "improved-shadows",
    "scripting-engine-improvements",
    "script-fixes",
    "power-mode",
    "reduce-locking",
    "ssao-blur-fix",
    "improved-draw-distance",
    "larger-texture-cache",
    "faster-texture-streaming",
    "reduce-dialog-pop-in",
    "animation-optimizations",
    "improved-display",
    "notch-area",
)


def feature_variable(name):
    return "BG3MFX_FEATURE_" + name.upper().replace("-", "_")
SUPPORTED_VERSIONS = ", ".join(SUPPORTED_BUILDS.values())
HUD_MENU_WARNING = re.compile(
    rb"NSEventModifierFlagFunction specified to -setKeyEquivalentModifierMask: "
    rb"for item <NSMenuItem: 0x[0-9a-fA-F]+ .+>, "
    rb"but is only supported for system-provided menu items; will not be used\.?$"
)


def digest(path):
    checksum = hashlib.sha256()
    with path.open("rb") as executable:
        for chunk in iter(lambda: executable.read(1024 * 1024), b""):
            checksum.update(chunk)
    return checksum.hexdigest()


def bundle(path):
    path = path.expanduser().resolve()
    with (path / "Contents/Info.plist").open("rb") as plist_file:
        info = plistlib.load(plist_file)
    if info.get("CFBundleIdentifier") != "com.larian.bg3":
        raise ValueError("This is not a Baldur's Gate 3 app bundle")
    name = info["CFBundleExecutable"]
    if Path(name).name != name:
        raise ValueError("Invalid bundle executable name")
    executable = path / "Contents/MacOS" / name
    if executable.is_symlink() or not executable.is_file():
        raise ValueError("Expected a regular game executable")
    return path, info, executable


def metal_hud_preference():
    """The in-game Show Metal HUD checkbox, saved in BG3's preferences."""
    result = subprocess.run(
        ["defaults", "read", "com.larian.bg3", "BG3MFXMetalHUD"],
        capture_output=True, text=True,
    )
    return result.returncode == 0 and result.stdout.strip() == "1"


def require_stopped(executable):
    listing = subprocess.check_output(["ps", "-ww", "-axo", "pid=,comm="], text=True)
    for line in listing.splitlines():
        fields = line.strip().split(None, 1)
        if len(fields) == 2 and (
            fields[1] == str(executable) or Path(fields[1]).name == executable.name
        ):
            raise ValueError("Quit BG3 before launching a development runtime")


def inspect(app_arg):
    app, info, executable = bundle(app_arg)
    checksum = digest(executable)
    print(
        f"App: {app}\nVersion: {info['CFBundleVersion']}\n"
        f"Executable SHA-256: {checksum}\n"
        f"Supported build: {'yes' if checksum in SUPPORTED_BUILDS else 'no'}"
    )


def run_streaming(command, **kwargs):
    """Run a process while forwarding stderr, suppressing only the HUD menu warning."""
    process = subprocess.Popen(command, stderr=subprocess.PIPE, **kwargs)
    try:
        for line in iter(process.stderr.readline, b""):
            if HUD_MENU_WARNING.search(line.rstrip(b"\r\n")):
                continue
            sys.stderr.buffer.write(line)
            sys.stderr.buffer.flush()
    finally:
        process.stderr.close()
    return subprocess.CompletedProcess(command, process.wait())



def launch(app_arg, features=()):
    app, _, executable = bundle(app_arg)
    require_stopped(executable)
    if digest(executable) not in SUPPORTED_BUILDS:
        raise ValueError(f"MetalFX menu integration is validated only on BG3 {SUPPORTED_VERSIONS}")

    project = Path(__file__).resolve().parents[2]
    runtime = project / "build" / "bin" / "libBG3MetalFX.dylib"
    if os.environ.get("BG3MFX_RUNTIME"):
        runtime = Path(os.environ["BG3MFX_RUNTIME"]).expanduser().resolve()
    if not runtime.is_file():
        raise ValueError("Runtime is missing; run make first")

    env = os.environ.copy()
    if env.get("DYLD_INSERT_LIBRARIES"):
        raise ValueError("An injected library is already configured; use a clean launch environment")
    env.update(
        DYLD_INSERT_LIBRARIES=str(runtime),
        SteamAppId="1086940",
        SteamGameId="1086940",
        MTL_HUD_ENABLED="1",
        BG3MFX_ENABLE="1",
        # As the player launcher does: BG3 breaks with a decimal-comma numeric locale.
        LC_NUMERIC="C",
    )
    for name in FEATURES:
        env.pop(feature_variable(name), None)
    for name in features:
        env[feature_variable(name)] = "1"
    # As the player launcher does: Metal loads its HUD only when MTL_HUD_ENABLED
    # is set at launch, so the in-game checkbox can toggle it. Start hidden
    # unless the checkbox was left on.
    hud = metal_hud_preference()
    if hud:
        env.pop("MTL_HUD_HIDDEN", None)
    else:
        env["MTL_HUD_HIDDEN"] = "1"

    shown = "shown" if hud else "hidden until enabled in Options"
    print("Features: " + (", ".join(features) if features else "none"), flush=True)
    print(f"Launching the runtime; Metal HUD {shown}.", flush=True)
    print("Skipping the Larian launcher with -NoLauncher 1; app bundle remains unchanged.", flush=True)
    result = run_streaming(
        [str(executable), "-NoLauncher", "1"], cwd=executable.parent, env=env
    )

    if result.returncode == 78:
        raise ValueError("MetalFX stopped after displaying an error")
    if result.returncode:
        raise ValueError(f"Game exited with code {result.returncode}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    check = commands.add_parser("inspect", help="Report the installed game build")
    check.add_argument("--app", type=Path, default=DEFAULT_APP)
    start = commands.add_parser("launch", help="Run the development runtime")
    start.add_argument("--app", type=Path, default=DEFAULT_APP)
    start.add_argument("--feature", action="append", default=[], choices=FEATURES,
                       help="Enable a feature (repeatable); none are enabled otherwise")
    args = parser.parse_args()

    try:
        if args.command == "inspect":
            inspect(args.app)
        else:
            launch(args.app, features=args.feature)
    except (ValueError, OSError, KeyError, subprocess.CalledProcessError) as error:
        print("bg3mfx: " + str(error), file=sys.stderr)
        if isinstance(error, subprocess.CalledProcessError) and error.stderr:
            print(error.stderr, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())

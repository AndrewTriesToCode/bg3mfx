# Native integration support

`SupportedBuild.h` lists the supported Steam builds (`BG3MFX_SUPPORTED_BUILDS`:
version, universal-executable SHA-256, ARM64 UUID) and owns what they share:
native object layouts, our own patch words, and branch-island reservations.
Each build's ARM64 virtual addresses and the original instructions and data
installers check are in `builds/<version>.h`, as a `BG3MFXBuild::Build`. The
C/Objective-C launcher consumes the build list, runtime C++ code reads the
running build through `BG3MFXBuild::Active()` and the shared values through
feature namespaces, and `tools/launch/bg3mfx.py` reads the same list.

All addresses are unslid; callers add the validated image slide. Root selects
the build whose ARM64 UUID the running executable carries before any feature
installs; no other executable gets native features. Each native installer also
checks its expected instructions and zero island bytes before modifying memory.
`CodePatch.*` supplies branch-range validation and all-or-nothing writable-page
preparation; these mechanisms do not identify or authorize other BG3 versions.

Adding a build requires validating its identity, addresses, original words and
layouts against its executable, and revalidating the guards and fixtures. A
build's table must match its list entry, and a list of the wrong length does
not compile. Compile-time island checks and
`tests/common/supported_build_smoke.cpp` reject overlap, misalignment, empty ranges,
and bounds/overflow errors. See [architecture](../../../docs/dev/architecture.md)
and [development](../../../docs/dev/development.md). No performance gain is claimed
for this maintenance structure.

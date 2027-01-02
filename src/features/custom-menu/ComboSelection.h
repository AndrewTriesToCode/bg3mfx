#pragma once
#include <cstdint>

// Keeps a drop-down's choice when BG3 rebuilds its list: after another Aspect
// Ratio, Resolution often showed nothing. Installed by custom-menu. nullptr
// once installed, else what failed.
const char *BG3MFXInstallComboSelection(intptr_t slide);

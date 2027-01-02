#include "features/custom-menu/ComboSelection.h"
#include "common/native/CodePatch.h"
#include "common/native/SupportedBuild.h"

// A drop-down in BG3's options is a Noesis combo box whose SelectedItem is bound
// both ways to gui::VMComboBoxSetting. Another Aspect Ratio (or Display) fills
// the Resolution list anew and chooses an entry. The combo box, whose old entry
// is gone, then sends that it has none, and BG3, which keeps what the UI sends
// for its next update, applies that after its own choice: the box stays empty.
// A player cannot choose nothing, so nothing is not taken; BG3's choice, which
// it announces after the new list, stays. Part of custom-menu (the Video
// settings repairs).

namespace {
void (*selectFromUI)(void *setting, void *item);
void selectFromUIHook(void *setting, void *item) {
    if (item) selectFromUI(setting, item);
}
}

const char *BG3MFXInstallComboSelection(intptr_t slide) {
    const auto &native = BG3MFXBuild::Active().Menu;
    const uintptr_t island = BG3MFXBuild::HeaderPadding + slide + BG3MFXBuild::Islands::ComboSelection.offset;
    selectFromUI = reinterpret_cast<decltype(selectFromUI)>(island + BG3MFXEntryOriginalOffset);
    return BG3MFXHookEntry(native.SelectFromUI + slide, native.SelectFromUIFirst, island,
                           reinterpret_cast<void *>(selectFromUIHook));
}

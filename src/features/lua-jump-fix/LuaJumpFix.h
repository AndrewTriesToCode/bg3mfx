#pragma once
#import <Foundation/Foundation.h>
#include <cstdint>

// Points BG3's Lua error handling at _setjmp/_longjmp, which skip the signal
// mask and alternate-stack system calls of setjmp/longjmp. Requires the
// UUID-checked ARM64 executable and its own reserved bytes in the header padding
// (Islands::Lua).
BOOL BG3MFXInstallLuaJumpFix(intptr_t slide, NSError **error);

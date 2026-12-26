# Lua System Call Elimination

Technical name: `lua-jump-fix`.

Opt-in with `BG3MFX_FEATURE_LUA_JUMP_FIX=1` (the `bg3mfx` launcher sets it), for the supported BG3 builds. Redirects Lua 5.3's protected
call and error jumps to `_setjmp` and `_longjmp`, avoiding signal-mask and
alternate-stack save/restore work in BG3's Lua calls. The patch is guarded by
the supported executable UUID and instruction checks.

Implementation is in
[`LuaJumpFix.mm`](../../../src/features/lua-jump-fix/LuaJumpFix.mm), installed
by [root](../root/README.md).

On the M5 Pro Lower City CPU sample, the server thread spent 3.5% of samples in
`sigprocmask` and `__sigaltstack` before the change; the protected Lua call
time fell 14% afterward. This is a server-thread CPU reduction, not a measured
frame-rate gain. In an offline loop on the M5 Pro, an empty protected call took
about 200 ns with `setjmp` and 2 ns with `_setjmp`, and one that raises an error
420 ns and 11 ns. In BG3 only Lua uses the two redirected calls: the font and
PNG libraries, its other `setjmp` users, are untouched. NPC and combat behavior remained normal during live play; the
runtime regression suite does not exercise this patch.

# Scripting Engine Improvements

Technical name: `scripting-engine-improvements`.

Opt-in with `BG3MFX_FEATURE_SCRIPTING_ENGINE_IMPROVEMENTS=1` (the `bg3mfx` launcher sets
it), for the supported BG3 builds. Makes BG3's copy of Lua 5.3 do less work, in two ways:

- **Memory cleanup rests** when there is little to clean.
- **Error handling skips two system calls** each time a script is called.

The scripts run as before. Corrections to the scripts themselves are
[Script Fixes](../script-fixes/README.md).

Implementation is in [`ScriptingEngineImprovements.mm`](ScriptingEngineImprovements.mm),
with the cleanup rule in [`ScriptingEngineImprovements.h`](ScriptingEngineImprovements.h).
The install checks the instructions both changes depend on before making either, so on
code it does not recognize it changes nothing.

## Memory cleanup

### Why

After loading, BG3 turns Lua's automatic collector off and steps it by hand: up to 400
steps per client state each frame, and 100 to 128 per server state each tick. A step
asked for between two cycles starts the next cycle at once, and nothing checks whether
the scripts allocated anything. In the Lower City, six of the seven Lua states finish a
cycle 3 to 120 times a second, and five of those six allocate nothing.

### How

An entry hook on `lua_gc`, which every client and server stepping loop calls. When BG3
asks for a step (`LUA_GCSTEP`, 0), the state is between two cycles, and its memory has
grown by less than 512 KB since the last one ended, the hook answers "cycle finished".
That ends BG3's stepping loop. A cycle already running, a full collection and every
other request go to Lua as before.

The limit is small on purpose. Lua finalizes a cycle's dead objects in batches that
double, so a longer rest makes a longer worst frame. Offline, waiting for 50% growth
raised the longest frame from 1.2 to 16 ms.

Objects held by dead script values are released a little later than in BG3. Their
finalizers belong to plain value types that free memory and drop string references, so
none depends on when it runs.

### Measured

Displayed, Lower City, idle party, 120 fps with VSync, M5 Pro, BG3 4.1.1.7854485,
2026-12-25, with the error handling change already on. A temporary probe switched the
same rule off and on in one running game, eight 6 s windows each:

| | Rule off | Rule on |
| --- | --- | --- |
| BG3's CPU | 3.77 cores | 3.55 cores (−6%) |
| BG3's CPU power | 11.66 W | 11.24 W (−4%) |
| Collector, all seven states | 0.185 cores | 0.012 cores |
| Frame rate | 120 fps | 120 fps (VSync limit) |

A separate launch with the hook itself installed, as its own feature, used 3.54 cores at
120 fps and reported no failure. Its power, 11.6 W, was not lower than the rule-off
windows of the earlier launch, so treat the power saving as small and only shown within
one launch.

- **Longest burst of steps:** 2.0 ms instead of 1.8 ms in the busiest server state. With
  the spellbook, inventory and targeting opened, 2.1 ms instead of 1.4 ms in the
  interface's state, whose average cost fell from 0.069 to 0.002 cores.
- **Memory:** up to about 1 MB more in each state that allocates.
- **NPC scripts gain nothing.** Their state holds 181 MB and one cycle takes about 12 s,
  so it never came to a rest.

Offline, over BG3's own Lua code with its 2,857 scripts loaded, an idle frame's steps
fell from about 72–105 µs to 0.01 µs, a workload of tables, strings, coroutines, weak
tables and errors gave the right answers, and every finalizer ran.

## Error handling

### Why

BG3's Lua was built without `LUA_USE_POSIX`, so every protected call uses `setjmp` and
every error `longjmp`. On macOS these also save and restore the signal mask and the
alternate signal stack, which takes two system calls per protected call. Lua never
changes either.

### How

The two calls go to `_setjmp` and `_longjmp` instead, which skip that work, as Lua does
on other POSIX systems. In BG3 only Lua uses them: the font and PNG libraries, its other
`setjmp` users, are untouched.

### Measured

On the M5 Pro Lower City CPU sample, the server thread spent 3.5% of samples in
`sigprocmask` and `__sigaltstack` before the change; the protected Lua call time fell
14% afterward. This is a server-thread CPU reduction, not a measured frame-rate gain. In
an offline loop on the M5 Pro, an empty protected call took about 200 ns with `setjmp`
and 2 ns with `_setjmp`, and one that raises an error 420 ns and 11 ns.

## Validation

`make test` checks the cleanup rule on synthetic states. It does not exercise either
patch in BG3.

- **Error handling:** NPC and combat behavior remained normal during live play.
- **Memory cleanup, not tested:** combat, area changes, saving, a long
  session, or 4.1.1.7631656 in the game (its collector code is identical).
- As one feature, both have run in the game (December 30 and 31, 2026), with some dialogue
  and no error logged.

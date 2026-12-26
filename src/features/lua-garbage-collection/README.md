# Lua Garbage Collection

Technical name: `lua-garbage-collection`.

Opt-in with `BG3MFX_FEATURE_LUA_GARBAGE_COLLECTION=1`, for the supported BG3 builds.
Off by default: the `bg3mfx` launcher does not set it. Lets Lua's memory cleanup rest
when there is little to clean.

## Why

After loading, BG3 turns Lua's automatic collector off and steps it by hand: up to 400
steps per client state each frame, and 100 to 128 per server state each tick. A step
asked for between two cycles starts the next cycle at once, and nothing checks whether
the scripts allocated anything. In the Lower City, six of the seven Lua states finish a
cycle 3 to 120 times a second, and five of those six allocate nothing.

## How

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

Before hooking, the install checks the instructions that show where Lua keeps the
values the rule reads. Implementation is in
[`LuaGarbageCollection.mm`](LuaGarbageCollection.mm) and the rule in
[`LuaGarbageCollection.h`](LuaGarbageCollection.h).

## Measured

Displayed, Lower City, idle party, 120 fps with VSync, M5 Pro, BG3 4.1.1.7854485,
2026-12-25. A temporary probe switched the same rule off and on in one running game,
eight 6 s windows each:

| | Rule off | Rule on |
| --- | --- | --- |
| BG3's CPU | 3.77 cores | 3.55 cores (−6%) |
| BG3's CPU power | 11.66 W | 11.24 W (−4%) |
| Collector, all seven states | 0.185 cores | 0.012 cores |
| Frame rate | 120 fps | 120 fps (VSync limit) |

A separate launch with this feature itself installed used 3.54 cores at 120 fps and
reported no failure. Its power, 11.6 W, was not lower than the rule-off windows of the
earlier launch, so treat the power saving as small and only shown within one launch.

- **Longest burst of steps:** 2.0 ms instead of 1.8 ms in the busiest server state. With
  the spellbook, inventory and targeting opened, 2.1 ms instead of 1.4 ms in the
  interface's state, whose average cost fell from 0.069 to 0.002 cores.
- **Memory:** up to about 1 MB more in each state that allocates.
- **NPC scripts gain nothing.** Their state holds 181 MB and one cycle takes about 12 s,
  so it never came to a rest.

Offline, over BG3's own Lua code with its 2,857 scripts loaded, an idle frame's steps
fell from about 72–105 µs to 0.01 µs, a workload of tables, strings, coroutines, weak
tables and errors gave the right answers, and every finalizer ran.

Not tested: combat, dialogue, area changes, saving, a long session, or
4.1.1.7631656 in the game (its collector code is identical).

# Lua scripting plan

What BG3's Lua scripting costs on Apple silicon, which scripts are wasteful, and
whether to replace them with compiled code. Separate from
[Power Mode](../../src/features/power-mode/README.md) and the
[main loop plan](main-loop-plan.md). **Stages 1 and 2 are built**, as
part of [Scripting Engine Improvements](../../src/features/scripting-engine-improvements/README.md).
The rest is not. Addresses are for BG3 4.1.1.7854485 (arm64), unslid.

## Summary

**Do not rearchitect Lua or compile the scripts.** In the scene measured, most of
the cost is memory cleanup (garbage collection) that BG3 forces every frame,
whether or not there is garbage. One small check removes most of it.

| Approach | CPU it could save, idle Lower City | Risk | Decision |
| --- | --- | --- | --- |
| Start cleanup only after memory has grown | 0.22 cores, 6% of BG3's CPU (measured) | Low to medium | **Built** |
| Speed up three repeated NPC checks | Up to 0.02 cores together | Low to medium | Only if busier scenes show more |
| Native versions of condition helpers | About 0.003 cores when idle; combat unknown | Medium | Only after a combat sample |
| Replace the main NPC script's root | Up to 0.03–0.04 cores | High: behavior and saves | No |
| Compile every script to native code | About 0.03 cores, 0.7% | Very high | No |
| Swap in another Lua runtime | Little beyond the first row | Very high | No |

The other savings are estimates. **No frame rate gain is shown**: the scene already ran at
the 120 fps limit.

## How scripting works

| System | Files | Runs |
| --- | --- | --- |
| Anubis, NPC behavior | 1,588 `.anc`, 1,180 `.ann`, 14 `.anm` | On ServerWorker, every server update |
| Thoth, spell and status conditions | 75 `.khn`, plus condition text in the stats files | When a condition is checked, on the server and client |

Both use Khonsu, Larian's binding to a modified Lua 5.3. Larian added `try`/`catch`
and `debug.copyfunction`, so stock Lua, LuaJIT and Luau cannot run these scripts
unchanged.

Osiris, the story engine, is separate and not Lua. It is roughly 0.016 cores here
(estimated).

## What it costs

Lower City, idle party, 120 fps with VSync, M5 Pro, displayed, 2026-12-25. BG3 used
about 3.8 to 3.9 cores in all.

| Part | Cores | Basis |
| --- | --- | --- |
| Client garbage collection | 0.157 | Measured with a temporary job profiler |
| Server garbage collection | 0.017–0.035 | Estimated; a later probe measured 0.024 |
| Everything else in scripts | About 0.06 | Estimated |
| **Total** | **About 0.24, or 6%** | |

`sample` pauses the game while it looks, which made ServerWorker appear 99% busy. It
is really about 35%. So `sample` is used here only for shares within one thread,
scaled by CPU time measured without it.

### Why cleanup costs so much

- After loading, BG3 turns Lua's automatic collector off and steps it by hand
  instead: up to 400 steps per client state each frame, and 100 to 128 per server
  state each tick.
- When a cycle ends, the next call starts another at once. Nothing checks how much
  memory was allocated. The configured pause of 85 has no effect, because each
  explicit step (`lua_gc`, `0x100760304`) overwrites the counter it sets.
- Seven Lua states are stepped: four on the client, two for server conditions and one
  for Anubis. Two of the client's belong to `ArenaThothSystem`, which is stepped in
  ordinary play as well. Why is not known.
- Little of the work is useful. About 1% of the collector's samples were in freeing
  memory, and neither 15 s sample caught a client thread running a script.
- Offline, with BG3's own Lua code and all its scripts loaded, a 400-step job cost 88 µs
  without garbage and 99 µs with it. The game's jobs average 330 µs, so use this only
  as a trend.

## Are the scripts badly written?

Mostly not. A scan of 12,639 functions found 2,334 that can run every update. Two of
them build a table, and none creates a closure. Three checks stand out, because every
idle NPC repeats them through `DefaultCharacter.ann`. All files are in
`Shared/Mods/Shared/Scripts/anubis/node/`:

| Check | Why it is wasteful | At most |
| --- | --- | --- |
| Special statuses, `StatusOverrides.ann:220` | Asks about six rare statuses one at a time, each looked up by name | 0.011 cores |
| Dangerous surface, `DefaultCharacter.ann` | Works out immunities before looking for a surface | 0.011 cores |
| Combat in sight, `Expressions/GLO_GenericExpressions.ann:97` | Each NPC lists everyone within 30 m once a second, even with no fight | 0.002 cores (measured) |

Some quest scripts look wasteful too, such as `DEN_CapturedGoblin.ann:149` and
`LOW_HouseOfHope_Archivist.ann:84`. None ran in the samples, so their cost is unknown.

**Do they scale badly?** Rarely. Of 16,110 functions in all 2,857 script files, 375 have a
loop and 14 nest one in another, mostly in Larian's loading code, which runs once. None
shifts a list inside a loop, and the four that build text in one are library helpers. The deepest,
`HAV_Torches.ann`, uses a grid to avoid comparing every torch with every guard.

The pattern that does grow with the crowd is each NPC searching everyone nearby, which
is quadratic when many NPCs do it. `GLO_CombatInSightRange` above is the one that runs
on every idle NPC. Timed directly in the calm Lower City with about 70 active characters
(three 15 s windows, displayed), it ran 47 to 54 times a second at 32 to 49 µs each:
**0.002 cores, or 0.05 to 0.06% of BG3's CPU**, and at most 0.5 ms in one server tick.
All other nearby searches took 0.0003 cores. `sample` had suggested 0.011 to 0.018
cores, so treat its other figures for this thread as upper limits too. Turrets, escorts
and the Last Light siege guards also search, but there are few of each.

The engine's side of the search (`GetActiveCharactersOrItems`, `0x102ae0918`) walks
every active character and only then applies the distance, but that is about a quarter
of the cost. The rest is the script's loop over the 31 to 35 characters found. Checking
only characters who are fighting (`eoc::combat::IsInCombatComponent` marks them) would
remove nearly all of it, but at this size it is not worth a feature. Its cost during a
fight is not measured.

In the condition library, 47 of 325 helpers build error objects even on success. That
may matter in combat, which has not been sampled.

## Why not compiled code

- **Little to gain.** Running the scripts, their tables and the calls in and out of
  them is about 0.03 cores. Engine work the scripts ask for would remain. If compiled
  scripts still used the same Lua memory, so would the cleanup.
- **Saves appear to depend on it.** BG3 seems to store NPC script state by variable
  name, judging by its save code's names and `instance.khn`. A full save was not traced.
- **Exact behavior is hard to copy.** The scripts pause and resume, copy functions and
  rebind their variables. Condition operators merge error lists and chances, which
  tooltips and rolls use.
- **Mods replace scripts**, so the interpreter would have to stay anyway.
- **Every BG3 update** could need the translation redone and checked.

## Stages

Each stage stops if its gate fails.

### 0. Measure what is missing

Done in the Lower City: the memory size and cycle length of all seven Lua states (0.24 to
2.9 MB, and 181 MB for the NPC scripts), and BG3's CPU without `sample`. Still missing, with
temporary probes under `build/`: samples of combat, dialogue and loading.

### 1 and 2. Client, server and NPC cleanup: built

One hook on `lua_gc` covers every state, so the two stages became one change. It lets a
state rest until it has grown by 512 KB. This plan first proposed 50% growth, but offline
that raised the longest frame from 1.2 to 16 ms.

- **Result:** 0.22 cores less, past the 0.10 gate. The NPC state never finishes a cycle early
  enough to rest, so it saves nothing there.
- **Gates still open:** the longest burst grew by 0.2 to 0.8 ms, against a gate of no
  worse. A long session with area changes and reloads, combat, dialogue, and saving and
  loading are untested.

### 3. NPC checks, only if Stage 0 supports them

- One native check for the six statuses.
- Look for a surface first, keeping the separate check for dangerous auras.
- Leave the combat search alone unless it proves costly in a fight: it is only 0.002 cores
  when calm.
- **Gate:** at least 0.05 cores in a busy scene, and the same answers as the original
  when both are run and compared.

### 4. Condition helpers, only if combat supports them

Native versions of the hottest helpers, used only when the script file is the one BG3
shipped. In a simplified offline test, a combined condition took 27 ns instead of 173.

- **Gate:** conditions use more than 0.05 cores in combat, and every result, error list
  and chance matches Lua's.

## Script bugs found

These affect gameplay, not speed. The clear ones, in 90 NPC behaviour scripts, are now
corrected by [Script Fixes](../../src/features/script-fixes/README.md#npc-behaviours),
which also lists every known bug that is not fixed, with its likely effect. None has been
tested in the game.

## Fit with BG3MFX

- The cleanup feature uses the per-build address table and exact instruction checks like
  the others.
- It is one feature with the earlier change to Lua's error handling, which was on in every
  measurement, as Script Fixes was.
- It does not depend on Power Mode. Keep the cleanup jobs off the lower-tier cores
  where possible: in Low Power one took 62 ms, though Main and GameThread seldom wait
  for them.

## Not known

- Any scene but an idle Lower City and its menus, and any effect on frame rate.
- Whether client scripts create much garbage in dialogue. In menus and targeting the
  interface's state allocated about 0.4 MB a second.

## Evidence

Samples, scripts and the full report are in `build/evidence/2026-12-25-lua/` (local, not
committed). Its offline test runs Lua code taken from BG3's executable, so it must
never be committed or shared.

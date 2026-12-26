# Script Fixes

Technical name: `script-fixes`.

Opt-in with `BG3MFX_FEATURE_SCRIPT_FIXES=1` (the `bg3mfx` launcher sets it;
development launches: `--feature script-fixes`). It changes gameplay, so a
player can turn it off with `BG3MFX_FEATURE_SCRIPT_FIXES=0 bg3mfx`. Native: it hooks two BG3 functions,
so it needs the supported build.

## Behavior

Script Fixes corrects bugs in BG3's condition scripts, NPC behaviours and AI
archetypes, and removes repeated work from three hot condition helpers. Every
fix is applied in memory as BG3 reads the file. Nothing on disk changes, and
launching without bg3mfx gives BG3's original behavior.

A file is patched only if its SHA-256 matches the version BG3 4.1.1.7631656
and 4.1.1.7854485 ship; these files are the same in both. A file that another
mod replaces, or any other version, loads unchanged. The first such file in a run is logged through `BG3MFXFail`
(subsystem `com.bg3mfx`) and shows no dialog.

### Bug fixes

These change gameplay.

- **NPCs can use weapon actions.** In `CommonConditions.khn`,
  `CanUseWeaponActions` returned
  `not Tagged('AI_BLOCKWEAPONACTIONS') | Player()`. Lua's `not` cannot be
  overloaded, so it returns `false` for any condition result, and the helper
  reduced to `Player()`. No NPC could use the spells that require it, such as
  Topple and Lacerate: 20 entries name it, and 76 have it counting those that
  inherit from them. A few are not weapon actions, such as Booming Blade. The
  fix uses `~`, the condition negation: NPCs now use them unless tagged
  `AI_BLOCKWEAPONACTIONS`. Expect enemies to fight harder. On easy difficulty,
  BG3's `HEALTHREDUCTION_EASYMODE` status adds that tag, so characters with it
  stay blocked.
- **Reapplying Heat Metal makes its saving throw.** In
  `CommonConditions.khn`, `HeatMetalReapplyCheck` checked both hands against
  the global `weaponEntity`, which it never sets. That is undefined, or the
  last weapon another helper looked at, so the Constitution save ran only by
  chance. It also looked only for `HEAT_METAL`, the level 2 status, while a
  cast at level 3 to 6 puts `HEAT_METAL_3` to `HEAT_METAL_6` on the weapon, and
  those reapply spells inherit the same check. It now checks the main-hand and
  off-hand weapons for every level, so a failed save disarms the target
  (`SpellSuccess` DISARM). A target heated only through its armor still makes no
  save, as the check intends.
- **Omen chances follow their DC.** In `CommonConditions.khn`,
  `RollDieAgainstPercent(diceType, DC)` ignored its DC and succeeded on an
  even roll, which is 50% for every die. It now succeeds when the roll is at
  or under the DC:

  | Omen | Before | After |
  | --- | --- | --- |
  | OMEN_ACID (d6, 1) | 1 in 2 | 1 in 6 |
  | OMEN_COLD (d10, 2) | 1 in 2 | 1 in 5 |
  | OMEN_FIRE (d4, 1) | 1 in 2 | 1 in 4 |
  | OMEN_LIGHTNING (d6, 2) | 1 in 2 | 1 in 3 |
  | OMEN_THUNDER (d4, 2) | 1 in 2 | 1 in 2 |

  Each Omen is rolled only when the one before it fails, in this order, so the
  corrected odds make all six outcomes equally likely.

  The two direct `RollDieAgainstPercent(DiceType.d4,2)` rolls (in
  `Interrupt.txt` and `Status_BOOST.txt`) stay at 1 in 2.
- **Greater Invisibility checks the event.** `GreaterInvisibilityCheck_InvisSpellOrRoll`
  appears in `CommonConditionsDev.khn` and in Honour mode's
  `CommonConditions.khn`. It used
  `IsStatusEvent(StatusEvent.OnSpellCast) and HasSpellFlag(SpellFlags.Invisible)`.
  Lua's `and` returns its second operand, so the event test was dropped, and
  any event carrying an invisibility spell skipped the Stealth check. Now only
  casting one does (`&`). This may never show in play: the status's other events
  are picking up, dropping, dragging, lockpicking and disarming, and none is
  known to carry an invisibility spell.
- **Animate Dead zombies check where they stand.** `generateConditionString.khn`
  turns stats conditions into Lua: it rewrites ` and ` and ` or ` into the
  condition operators `&` and `|`, but not a keyword followed directly by
  `(`.
  - **Affected spells:** `Target_AnimateDead_Zombie_4` and
    `Target_MAG_Myrkulites_AnimateDead_Zombie` write `CanStand('…') and((…`.
    That stayed Lua's `and`, which skipped their `CanStand` check, so a zombie
    could be raised where it cannot stand. `Target_AnimateDead_Zombie_4_AI`,
    which combat AI casts, inherits the condition. The base zombie spell has the
    space and is unaffected.
  - **Fix:** the preprocessor now also rewrites ` and(`, `)and(`, ` or(` and
    `)or(`.
  - **Scope:** in the shipped stats, this changes only those two conditions.
    Mods' conditions pass through it too. One that writes a comparison directly
    before `and(` or `or(`, such as `X == 3 and(Y())`, now raises an error, as it
    already does in BG3 with a space after `and`.
- **Gortash prefers buffing himself.** In `act3_WYR_Gortash_ranged.txt`, a
  line commented "buffing self - Gort is really interested" set
  `MULTIPLIER_BOOST_ALLY_POS 2.0`, and the next line set it again to 1.0, so
  the 2.0 was lost. The line now sets `MULTIPLIER_BOOST_SELF_POS 2.0`.

#### NPC behaviours

These correct 90 Anubis behaviour scripts (`Scripts/anubis/node/`), each used by
specific NPCs. They were found by reading the scripts, and the effects below are
what the code implies: none has been checked in the game.

A name that nothing sets reads as `nil`, without a warning. Calling it, or passing
it where the engine needs an entity or a position, raises a script error. What
that does depends on where it happens:

- **In an action:** the rest of the action does not run. The standard root,
  `DefaultCharacter`, catches the error and the character picks again.
- **In `OnInit`:** the character's whole script is switched off.
- **In `OnEnter` or `OnLeave`:** only the rest of that function is skipped.

| Bug | Fix | Scripts |
| --- | --- | --- |
| `not a == b` is always false | `a ~= b`: the second goblin beastmaster plays the feeding line | `GOB_WolfPens_Beastmaster` |
| A flag's GUID looked up in a numbered list | Elfsong patrons add a rumour when its event happens | `LOW_Elfsong_Patrons` |
| `math.random(1.0)` is always 1 | `math.random()`: waits vary by up to a second | `DefaultCrowdCharacter`, `DEN_GeneralGroveStates` |
| `sleep`, `SLeep` | `Sleep` | `LOW_Elfsong_Cats`, `GLO_Elminster`, `ORI_Minsc`, `LOW_MinscHideout_SluiceGuard`, `MOO_TadpoleCat`, `GOB_PainPriest_SelfFlagellation`, `HAV_Prodigy` |
| `GetFag`, `getFlag`, `Getflag`, `setFlag` | `GetFlag`, `SetFlag` | `HAV_FlamingSpy`, `GLO_ArabellaPowers_Arabella`, `LOW_SerialKiller_Cora`, `DEN_TieflingRefugee_RobberKid`, `LOW_Elfsong_Revoor` |
| `lookfrom`, `lookFrom` | `LookFrom` | `CRE_General_MageHandKid`, `HAV_TabbyCat` |
| Module functions without their module | `mod.util.`, `mod.dialog.` and, where missing, the import | `CRE_Brewery_KoboldBarrel`, `EPI_Volo`, `LOW_JaheirasHouse_Fig` |
| `IsInDangerousSurface`, `GetDistance`, `PickUp` | `IsInDangerousSurfaceFor`, `GetDistanceTo`, `PickUpItem` | `GOB_RaiderChieftain`, `WYR_SkeletalDragon`, `PLA_ZhentDungeon_Zhent07` |
| `random`, `DeugText`, `toString` | `math.random`, `DebugText`, `tostring` | `TUT_BackupCambion`, `MOO_DockTadpoles`, `WYR_Posthouse_BroadsheetSeller` |
| `Bool(b)` in `OnInit` | `b`: Foundry Gondians given this list keep their script | `LOW_SteelWatchFoundry_GondianWorking` |
| `Wait` | `Sleep` | `DEN_PetBird`, `DEN_DruidAttack_General` |
| `LookTo`, `LookAt` | `SteerTo`, as the same scripts use elsewhere | `GOB_SecludedSpot_Goblin`, `MOO_Jailbreak_Warden` |
| `waitForCompletion()`, an option's name | `WaitForInterrupt()` | `WYR_RefugeeCamp_Refugee_14`, `WYR_RefugeeCamp_Refugee_14_Patch6`, `WYR_RefugeeCamp_Refugee_15` |
| Misspelled variables | The names the scripts define: the shadow druid leader opens the dormitory door, and Volo pauses only after a failed walk | `DEN_DruidLeader`, `LOW_FishAndGrime_Sailor_01`, `LOW_OskarsBeloved_CookStaff`, `GOB_Volo` |
| `idlePoint`, never set | `activeIdlePoint`, which the event sets: Moonrise fighters go back to their spot | `MOO_Assault_CombatReadyIdle` |
| `BursarSpot`, from another script | `Minsc`: Boo can leave Minsc's body after a long rest | `LOW_Boo` |
| `ignoreDangerousSurfacesTag`, never set | The tag that other scripts give that name | `WYR_GurCamp_GurHunter_004`, `LOW_CountingHouse_DockWatchers`, `WYR_WyrmRock_MessHallBodyguard_009`, `WYR_WyrmRock_AudienceHall_Banite_005` |
| `entity`, a parameter of other scripts' helpers | `me`: the wait after a failed move runs | `DEN_WoundedBird`, `WYR_GithKnight` |
| A goodbye line that is not set | The line is skipped: a Moonrise prisoner told to leave during combat does | `MOO_Jailbreak_Prisoner` |
| `mod.dialog` used in a state that does not import it | The import: Jaheira calls out when Minsc is knocked out, and three tieflings say a line in one of their states | `LOW_Jaheira_MinscKnockedOut`, `DEN_Tiefling_010`, `DEN_TieflingRefugee_001`, `GLO_IrritatedTiefling` |
| `mod.moveto` used in a state that does not import it | The import: at camp, Minthara goes to her map and studies it, and the prodigy's brother goes to his spot for a drink | `CAMP_Minthara`, `HAV_ProdigyBrother` |
| `mod.util` or `mod.math` used in a state that does not import it | The import: a wait runs | `DEN_DruidLeader`, `EPI_Tara`, `LOW_GuildhallEntrance_Guard000_GuardADs`, `LOW_KurwinCoffin_BereavedMother`, `LOW_SWS_BasiliskGate_Criminal`, `LOW_TheLodge_Omeluum` |
| `mod.item`, given an item's component | `mod.items`, given the item: an item can be the speaker of a combat line | `DefaultCombat` |
| `helpers.ADDelay`, `helpers.resetADDelay`, `helpers.restartTimer` | `ResetADDelay`, `startTimer`: a tiefling comforts their lover, a guard inspects the tree after speaking, and the picnic chat repeats | `DEN_AttackOnDen_VictoryStates`, `DEN_TieflingGuard_004`, `WYR_Windmill_Civilian1` |
| `ApplyAbstracion`, `isSpeakerAvailable` | `ApplyAbstraction`, `IsSpeakerAvailable`: the goblin kids' line plays, and a young lover walks back to Bex | `GOB_Festivities_GoblinKid`, `HAV_YoungLover_01` |
| `WanderPos` for `wanderPos` | Civilians given a place to wander do so, instead of standing still | `LOW_OskarsBeloved_Civilian`, `LOW_SorcerousSundries_Civilian` |
| The result of a walk stored under another name, or inside a block | The walk's own result is tested: the kids point and laugh at Gremishka's fight, and the others no longer pause for 2 or 3 seconds after every walk | `CRE_MageHandKids_WatchGremishkaFight`, `CRE_ChainOfCommand_SecurityOfficer`, `GOB_DrowCommander`, `ORI_Gale`, `ORI_Gale_Act3` |
| `catch ex`, but the test reads `e` | `ex`: after a failed chase, the 1-second wait runs | `DEN_GruntingKid`, `DEN_TieflingKid_004`, `DEN_TieflingRefugee_Pickpocket`, `DEN_TieflingRefugee_PickpocketTrader`, `DEN_TieflingRefugee_RobberKid` |
| `error.MovementFaied`, `error.MissingCompenent`, `error.StartAutomatedDialogStartFailed`, `error.ErrorType` | `MovementFailed`, `MissingComponent`, `AutomatedDialogStartFailed`, `PlayAnimationFailed`: the failure is caught and the action goes on | `GOB_GoblinPriestOgre`, `LOW_Elfsong_ExteriorWaiter`, `LOW_Elfsong_Waiter`, `GOB_WarchiefBrave`, `LOW_SerialKiller_WineFestivalCivilian` |
| A line's result compared with an error that does not exist | Compared with `false`: a line that does not start is noticed | `LOW_EastwayWizards_Wizard2`, `SCL_DriderCaravan_OffDuty` |
| `anim_LookAround`, set only in the file's other state | Set in both: people hiding from the ghouls look around | `HAV_GhoulAttackStates` |
| `HAG_Hag_FirePoint`, `HAG_HagFlowerScene` | The points that the script defines: after a failed move, the hag looks at the fire or the flowers and waits | `HAG_Hag` |
| `pos.Name` and `Fallback` in debug messages | The spot's name, and the word in quotes: the wait after the message runs. Gale's next line set a counter to `false`, which would have failed its next comparison; it is now 0 | `EPI_Astarion`, `EPI_Gale`, `HAV_HavenOutcasts_BarricadeGuards` |
| A flag's name tested without `GetFlag`, which is always true | `GetFlag`: civilians in Sorcerous Sundries say their lines, the tiefling pickpocket listens to the storyteller, the robbed adventurer says their camp lines again after the scene with the thief, and Minthara can reach all three of her idle lines at the party | `LOW_SorcerousSundries_Civilian`, `DEN_TieflingRefugee_Pickpocket`, `DEN_RobbedAdventurer`, `EPI_Minthara` |

#### NPC bugs not fixed

These are the other bugs known in the behaviour scripts; none has a clear and safe
correction. They come from reading the scripts and from scans for names that nothing
sets, module and helper functions that do not exist, undefined states, misspelled
error types and flags tested without `GetFlag`. The scans can miss other kinds of
mistake. The effects are what the code implies, not seen in the game.

**Left alone on purpose.** Correcting these could do harm:

- **`shared/character.anm`:** `IsDefeated` misspells its `permanentonly`
  parameter. Honouring it would send Last Light's defenders to a knocked-out
  enemy, and nothing there makes them stop.
- **`EPI_Owlbear`:** its `not a == b` keeps a handler from clearing the petting
  flag. That handler may also run for the petting flag itself.
- **`LOW_Prison_Rat_CustomFleeToHole`:** its `not a == b` lets the rat vanish
  short of its hole. Stopping that would end its escape and send it back to its
  patrol.
- **`CRE_ChainOfCommand_OuterGuard`:** it calls `SleepRandom` without
  `mod.util.`. Past that error it starts a looping animation that nothing may
  stop.
- **`COL_Necromancer`:** it calls the rate-limited dialogue helper without its
  module, with the arguments of another function and no delay.
- **`GOB_AttackOnDen_Raider`:** it tests `ex` where the error is `e`. Corrected, a
  raider whose cheer fails would stand still until the raid ends. Today it tries
  again.
- **`LOW_KurwinCoffin_Priestess_Patrolling`:** `point` and `entity` are unset, so
  she never runs to Morbol or Nina. Past that error she sets the flag that started
  the action, so she might never return to her patrol.
- **`CAMP_CourierDog`:** it calls `Tagged`, which does not exist, with `IsTagged`'s
  arguments swapped, so Scratch never collects the party guests to greet. Correcting
  it would switch on a scene that has never run.

**The intended value is not in the script:**

| Script | Unset | Likely effect |
| --- | --- | --- |
| `MOO_Jailbreak_Prisoner`, the tiefling boat leader | `readyBoatPos`, `readyBoatAnim`, `executionTrigger` | They never say that the boat is ready. The story starts the departure itself |
| `EPI_DivineBard` | `bardSongs`, `i` | When he stops playing, his instrument stance and playing flag are not cleared |
| `EPI_Tara` | `pos`, in `Talking` | She does not relax while waiting to talk |
| `MOO_ScryingEye` | `tauntingAD` | When a criminal gets away, the action breaks off: the eye neither taunts them nor turns hostile |
| `HAV_DockGuard` | `queuedAnim` | The guard never says the spooked line |
| `HAV_Prodigy` | `nervousAnim` | They stand still in the shadowlands instead of looking worried |
| `HAV_TabbyCat` | `mainWanderPoint` | The cat wanders around wherever it is |
| `CAMP_CourierDog`, the night state | `campPoint` | Scratch would wander around wherever he is |
| `LOW_OskarsBeloved_DoubtingArtist` | `bedroomtrigger` | The artist wanders around wherever they are |
| `WYR_Axe_DoppelgangerAssassin_002`, `WYR_Axe_DoppelgangerAssassin_003` | `trigger` | They wander around wherever they are |
| `WYR_Axe_DoppelgangerAssassin_004` | `animation` | No animation while a dangerous surface blocks the way |
| `WYR_Axe_Guard_02` | `trigger` | A 2-second wait is skipped while a dangerous surface covers the guard's post |
| `DEN_DruidLeader` (`DEN_DruidLeader_Persuaded`) | `kagha` | The line for two speakers has one, so it may not play |
| `DEN_TieflingRefugee_Guard008` | `foodtrader` | The same |
| `DEN_TieflingScammer` | `lookTarget` | They do not turn to face anything on arriving at the den |
| `LOW_OskarsBeloved_CookStaff` | `throwPie`, `sousChef`, `opened` | The cook works alone, and an interrupted search can leave the cupboard open |
| `LOW_VaultGuardWaveservant02` | `startAnim`, `loopAnim`, `endAnim` | No animation at the post |
| `LOW_VaultWaveservant` | `moveResult`, `MovementError` | A blocked way to the vault is never counted, so "try again later" is never reached |
| `PLA_ConflictedFlind_GnollCaveGuard` | `sheathed` | The guards do not draw their weapons at the start |
| `PLA_Desire` | `successfulJump`, outside its block | She also runs her other escape route after a successful jump |
| `PLA_StuckHalfElf` | `pathList` | No escape route from the second room |
| `Trap_HiddenPerception` | `minDistance` | A destroyed trap keeps checking whether it is seen |
| `WYR_Jungle_AlioramusIntro` | `patrolSpline` | It does not turn when its intro ends |
| `WYR_KillDirectorGortash_CoronationWitness_Sit` | `bench` | No seat after the ceremony |
| `LOW_SteelWatchFoundry_BaneiteOfficer02`, `LOW_SteelWatchFoundry_BaneiteOfficer_Silent` | The state `TEST_Patrol`, which does not exist | They never patrol |

**No effect in play:** `COL_Butcher_Idle` (`animationTable` is unset wherever it is
read, so its test still works), `DEN_AttackOnDen_FillingOilBarrel` (a stray `aw`),
`EPI_Minthara` (`newWanderPoint`), `GLO_Halsin_HAV` (its `catch` equips the spare
torch), `LOW_ElfsongCardTimeline` (placeholder states), `LOW_JaheirasHouse_Fig`
(`canLook`: nothing uses what it controls), `WYR_RandomAnimationAtTrigger` (`nill` is
also `nil`), `DefaultCharacter` (the undefined test state `NuWorldTester`), and debug
messages in `GOB_DrunkGoblin_Friend`, `LOW_Elfsong_Patrons`,
`LOW_Guildhall_Member_003` and `LOW_Guildhall_Member_Dancing`.

#### Other bug not fixed

- **`convertToChanceString.khn`:** it prepares conditions for the chances that the
  game shows, but does not rewrite `)and ` and `)or `, as
  `generateConditionString.khn` does, nor the forms that Script Fixes adds there. A
  displayed chance could differ from the real one. No spell where that happens is
  known.

### Speed

These keep every result identical and remove repeated engine calls from
helpers that BG3 evaluates often.

- **`AttackedWithPassiveSourceWeapon`** is used by 75 passives. It called
  `GetAttackWeapon()` six times per evaluation and now calls it once: five
  fewer engine calls each time.
- **`IsCurvingShot`** or-ed 56 `SpellId` results, each `|` building a new
  condition result through a metamethod, and used only `.Result`. The same
  chain now ORs plain integers and stops calling `SpellId` after the first
  match. A miss saves 55 result objects; a hit also saves the remaining
  `SpellId` calls.
- **`ArcaneAcuityGlovesCondition`** called `GetActiveWeapon()` nine times and
  `GetActiveWeapon(context.Source, false)` eight times. It now calls each once:
  up to 15 fewer engine calls per evaluation.

These are estimates from call counts. The gains are on BG3's server thread
during combat and have not been measured in frames. Other rewrites would have
changed results:

- **`AnyEntityIsItem` (153 interrupts), `IsAbleToReact` (134) and
  `StatusDoesNotInvokeOnStatusApply` (65 `StatusId` calls):** their callers
  get the whole condition result.
- **Short-circuiting changes that result.** BG3's `|` (`thoth::shared::operator|`)
  does more than OR the two Results. It merges both sides' error lists when
  their Results agree, unions two sets, combines Chance as 1 − (1 − a)(1 − b),
  and ORs a flag. Skipping an operand changes tooltips and roll chances.

### Not bugs

**Mind flayers' hit/miss reasoning.** `mindflayer.txt` sets
`MODIFIER_HIT_CHANCE_STUPIDITY` to an absolute -0.15, where other archetypes
lower it from the 1.0 base with `- MODIFIER_HIT_CHANCE_STUPIDITY 0.15`. Script
Fixes used to make it relative too, giving 0.55. That was wrong. The AI counts a
hit chance as `s + (1 - s) * chance`, limited to 0 to 1
(`esv::AiHelpers::CalculateAiScoreStatsFunctors`). At -0.15, a 20% chance counts
as 8%, so mind flayers avoid poor odds, as the file's comment "Good hit/miss
reasoning" says. At 0.55 it would count as 64%.

Two other suspected problems turned out to change nothing.
`LoadModifiersFromDisk` strips all blanks before parsing, so
`+MULTIPLIER_KILL_ENEMY` in `mindflayer.txt` already reads as
`+ MULTIPLIER_KILL_ENEMY`. The repeated keys in `orthon_melee.txt`,
`orthon_ranged.txt` and `ogre_melee.txt` are absolute settings, and the last
one, which the comments agree with, already wins.

## Implementation

[`ScriptFixes.h`](../../../src/features/script-fixes/ScriptFixes.h) holds the
table and the patching logic:

- **Table:** each file's path suffix and the SHA-256 of the shipped file, plus
  edits that each replace an exact span, once unless the edit gives a count. The
  table carries only those spans and the new text, never a game file.
- **Hooks:** [`ScriptFixes.mm`](../../../src/features/script-fixes/ScriptFixes.mm)
  hooks two function entries (`SupportedBuild.h`, `ScriptFixes`; island
  `Islands::ScriptFixes`).

The two hooks handle the two kinds of file:

- **Scripts:** BG3's Lua 5.3 `lua_load` compiles every Thoth helper, Anubis
  behaviour tree and condition string. A script's chunk name is `@` and its
  path (`thoth::shared::Machine::LoadScript`, `khonsu::Machine::Load` and, for
  Anubis, `khonsu::Machine::Loader::Load`). Behaviours are named in the table by
  file name alone, which is unique in the shipped paks. A
  chunk whose path ends with a table entry is read whole and hashed. A
  patched copy goes to the original `lua_load`, so edits may change length.
- **AI archetypes:** `(anonymous)::LoadModifiersFromDisk` reads them line by
  line from an `ls::FileReader`. Right after the reader's constructor
  (`FileReader(Path const&, EType, EnumFlags)`), a table file is hashed and
  patched in place; these edits keep the file's length.
  - **Shared pak data:** a packaged file's data can be the FileManager's own
    in-memory copy, shared by every reader. A copy that is already patched is
    recognized by reversing the edits and is left alone.
  - **Read-only pages:** they are made copy-on-write for the write and then
    returned to their protection.

Cost for every other file is one path-suffix comparison per chunk compiled or
file opened.

## Validation

- **`make test`:** `script-fixes-smoke` runs synthetic checks:
  - path matching
  - unrelated chunks keeping BG3's reader
  - unknown scripts and archetypes loading unchanged and reported
  - data edits keeping their length

  When the files have been extracted to `build/evidence/game-scripts/`
  (`SCRIPTS_DIR`), it also checks each table entry against the real file. It
  checks the hash, that every edit matches as often as it should, and that scripts are
  patched through the `lua_load` path, read in pieces. For archetypes, it
  checks that they are patched in place once, left alone when already
  patched, and reported when unwritable.
- **Compiled offline:** all 94 patched scripts compile with the game's own Lua
  code, run outside the game. That checks syntax, not behaviour.
- **Condition edits run offline:** the original and patched condition helpers
  ran side by side in the game's own Lua code, with stand-ins for the engine's
  functions:
  - **Bug fixes:** each changed only the cases described above. The Heat Metal
    check was right in 1,008 combinations of level, hand, caster and save.
  - **Speed edits:** all three gave the same results as the originals. Weapon
    lookups fell from 6 to 1 and from 17 to 2, and `IsCurvingShot`'s condition
    results from 112 to 57 on a miss.
  - **Preprocessor:** of 10,600 distinct strings from the shipped stats files,
    only the two zombie conditions changed.
- **Not yet tested live:** it needs a check that NPCs use weapon actions, that
  the corrected behaviours run, and that no `script-fixes` failure is logged.

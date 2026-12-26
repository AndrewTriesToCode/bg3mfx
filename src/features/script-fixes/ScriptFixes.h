#pragma once
// Script fixes: corrections to BG3's scripts and AI data, applied in memory as
// the game reads them. A file named here is read whole and patched only if
// its SHA-256 is the one BG3 4.1.1.7631656 and 4.1.1.7854485 ship (these files
// are the same in both): a mod's replacement, or any other version, loads as
// it is. The edits are the whole of bg3mfx's change; no game file is included.
//
// Two kinds of file, by how BG3 reads them:
// - Script: Thoth helpers, the condition preprocessor and Anubis behaviours,
//   which BG3's Khonsu machine compiles with its Lua 5.3's lua_load. The
//   chunk name is "@" and the path; the hook hands lua_load a patched copy,
//   so edits may change length.
// - Data: AI archetypes, which the archetype loader reads line by line from an
//   ls::FileReader's buffer. The hook patches that buffer in place right after
//   the reader is constructed, so each edit keeps the file's length.
//
// Header-only so the feature test exercises the same code as the runtime.
#include <CommonCrypto/CommonDigest.h>
#include <cstddef>
#include <cstring>
#include <string>
#include <string_view>

namespace BG3MFXScriptFixes {

// Replaces `from`, which must occur exactly `times` times, with `to`.
struct Edit { std::string_view from, to; size_t times = 1; };
enum class Kind { Script, Data };
struct File {
    Kind kind;
    std::string_view path;    // the end of the path, after a '/'
    std::string_view sha256;  // lower-case hex of the shipped file
    const Edit *edits;
    size_t count;
};

// Scripts/thoth/helpers/CommonConditions.khn (Shared).
inline constexpr Edit commonConditions[] = {
    // Bug: CanUseWeaponActions. Lua's `not` is not overloadable, so `not
    // Tagged(...)` is false for any ConditionResult and the helper reduced to
    // Player(): no NPC could use the 76 spells, mostly weapon actions, that
    // require it (20 name it, the rest inherit from those), whether
    // tagged AI_BLOCKWEAPONACTIONS or not. `~` is the condition negation.
    {"return not Tagged('AI_BLOCKWEAPONACTIONS') | Player()",
     "return ~Tagged('AI_BLOCKWEAPONACTIONS') | Player()"},
    // Bug: HeatMetalReapplyCheck. Both hands read the global `weaponEntity`,
    // which it never sets: it is undefined, or the last weapon HasMetalWeapon
    // looked at. So reapplying Heat Metal made its saving throw only by chance.
    // It also looked only for HEAT_METAL, the level 2 status; level 3 to 6
    // casts, whose reapply spells inherit this check, put HEAT_METAL_3 to
    // HEAT_METAL_6 on the weapon.
    {"function HeatMetalReapplyCheck(ability, dc)\r\n",
     "function HeatMetalReapplyCheck(ability, dc)\r\n"
     "    local function heated(weapon)\r\n"
     "        return HasStatus('HEAT_METAL', weapon, context.Source).Result\r\n"
     "            or HasStatus('HEAT_METAL_3', weapon, context.Source).Result\r\n"
     "            or HasStatus('HEAT_METAL_4', weapon, context.Source).Result\r\n"
     "            or HasStatus('HEAT_METAL_5', weapon, context.Source).Result\r\n"
     "            or HasStatus('HEAT_METAL_6', weapon, context.Source).Result\r\n"
     "    end\r\n"},
    {"mainWeapon = HasStatus('HEAT_METAL', weaponEntity,context.Source).Result",
     "mainWeapon = heated(mainWeaponEntity)"},
    {"offWeapon = HasStatus('HEAT_METAL', weaponEntity,context.Source).Result",
     "offWeapon = heated(offWeaponEntity)"},
    // Bug: RollDieAgainstPercent ignored its DC (`roll % 2 == 0`), so every
    // caller succeeded half the time. Its callers pass a die and the highest
    // roll that succeeds: d4 with 2 (unchanged, 1 in 2) and the Omens, d6 with
    // 1, d10 with 2, d4 with 1, d6 with 2 and d4 with 2. Each Omen is rolled
    // when the one before fails, so these odds make all six equally likely.
    {"if roll % 2 == 0 then", "if roll <= DC then"},
    // Speed: AttackedWithPassiveSourceWeapon (75 passives) asked for the
    // attack weapon six times; it now asks once. The getter reads the
    // condition's context, so every call returned the same entity.
    {"function AttackedWithPassiveSourceWeapon()\r\n",
     "function AttackedWithPassiveSourceWeapon()\r\n"
     "    local attackWeapon = GetAttackWeapon()\r\n"
     "    local function GetAttackWeapon() return attackWeapon end\r\n"},
    // Speed: IsCurvingShot or-ed 56 SpellId results, each `|` building a new
    // ConditionResult, and kept only `.Result`. The same chain now ORs
    // integers and stops asking SpellId once one matched.
    {"function IsCurvingShot()\r\n",
     "function IsCurvingShot()\r\n"
     "    local spellId, matched = SpellId, false\r\n"
     "    local function SpellId(id)\r\n"
     "        matched = matched or spellId(id).Result\r\n"
     "        return matched and 1 or 0\r\n"
     "    end\r\n"},
    {"return ConditionResult(res.Result, {ConditionError(\"HasNotMetalWeapon\")}",
     "return ConditionResult(res ~= 0, {ConditionError(\"HasNotMetalWeapon\")}"},
    // Speed: ArcaneAcuityGlovesCondition asked for the main-hand weapon nine
    // times and the off-hand weapon eight times; it now asks once for each.
    {"function ArcaneAcuityGlovesCondition()\r\n",
     "function ArcaneAcuityGlovesCondition()\r\n"
     "    local getActiveWeapon, mainHandWeapon, offHandWeapon = GetActiveWeapon, nil, nil\r\n"
     "    local function GetActiveWeapon(entity, mainHand)\r\n"
     "        if entity == nil and mainHand == nil then\r\n"
     "            if mainHandWeapon == nil then mainHandWeapon = getActiveWeapon() end\r\n"
     "            return mainHandWeapon\r\n"
     "        elseif mainHand == false and entity == context.Source then\r\n"
     "            if offHandWeapon == nil then offHandWeapon = getActiveWeapon(entity, false) end\r\n"
     "            return offHandWeapon\r\n"
     "        end\r\n"
     "        return getActiveWeapon(entity, mainHand)\r\n"
     "    end\r\n"},
};

// Bug: GreaterInvisibilityCheck_InvisSpellOrRoll, in CommonConditionsDev.khn
// and in Honour mode's CommonConditions.khn. Lua's `and` returns its second
// operand for any ConditionResult, so the status-event test was dropped and
// any event carrying an invisibility spell skipped the Stealth check.
inline constexpr Edit greaterInvisibility[] = {
    {"IsStatusEvent(StatusEvent.OnSpellCast) and HasSpellFlag(SpellFlags.Invisible)",
     "IsStatusEvent(StatusEvent.OnSpellCast) & HasSpellFlag(SpellFlags.Invisible)"},
};

// Bug: generateConditionString turns stats conditions into Lua, rewriting
// " and " and " or " into the condition operators. A keyword followed by "("
// stayed Lua's `and`/`or`, which return an operand instead of combining: the
// zombie Animate Dead variants (Target_AnimateDead_Zombie_4 and its _AI copy,
// Target_MAG_Myrkulites_AnimateDead_Zombie) write `CanStand(...) and((`, so
// their CanStand check was skipped. They are the only shipped conditions this
// changes.
inline constexpr Edit conditionPreprocessor[] = {
    {"    result = string.gsub(result, \"%)or \", \")|\")\r\n",
     "    result = string.gsub(result, \"%)or \", \")|\")\r\n"
     "    result = string.gsub(result, \" and%(\", \"&(\")\r\n"
     "    result = string.gsub(result, \"%)and%(\", \")&(\")\r\n"
     "    result = string.gsub(result, \" or%(\", \"|(\")\r\n"
     "    result = string.gsub(result, \"%)or%(\", \")|(\")\r\n"},
};

// Bug: Gortash's ranged archetype. Its comment says "buffing self", but the
// line sets MULTIPLIER_BOOST_ALLY_POS, which the next line sets again to 1.0:
// the 2.0 was lost.
inline constexpr Edit gortashRanged[] = {
    {"MULTIPLIER_BOOST_ALLY_POS\t\t \t\t\t\t2.0", "MULTIPLIER_BOOST_SELF_POS\t\t \t\t\t\t2.0"},
};

// Anubis behaviours (Scripts/anubis/node/**.ann), named by file: names are
// unique in the shipped paks. Calling an undefined name raises a script error.
// Bug: `not me == x` is false for every x, so the second beastmaster never spoke
// while feeding the worgs.
inline constexpr Edit wolfPensBeastmaster[] = {
    {"not me == beastmaster001 then", "me ~= beastmaster001 then"},
};
// Bug: the event looked a flag's GUID up in a list with number keys and called the
// undefined getIndexOf: patrons never added a rumour after they were created.
inline constexpr Edit elfsongPatrons[] = {
    {"        if (globalRumourFlags[e.Flag]) then\r\n"
     "            table.insert(finalCandidateFlags, patronFlags[getIndexOf(globalRumourFlags, e.Flag)])\r\n"
     "            numberOfFlags = #finalCandidateFlags\r\n"
     "        end\r\n",
     "        for iteration, flag in pairs(globalRumourFlags) do\r\n"
     "            if e.Flag == flag.Guid then\r\n"
     "                table.insert(finalCandidateFlags, patronFlags[iteration])\r\n"
     "                numberOfFlags = #finalCandidateFlags\r\n"
     "            end\r\n"
     "        end\r\n"},
};
// Bug: math.random(1.0) is always 1; math.random() is the fraction meant here.
inline constexpr Edit defaultCrowdCharacter[] = {
    {"math.random(1.0)", "math.random()"},
};
inline constexpr Edit groveStates[] = {
    {"math.random(1.0)", "math.random()"},
};
// Bugs: misspelled engine functions (Lua names are case-sensitive).
inline constexpr Edit elfsongCats[] = {
    {" sleep(1.0)", " Sleep(1.0)"},
};
inline constexpr Edit elminster[] = {
    {"end\r\n"
     "            sleep(5.0",
     "end\r\n"
     "            Sleep(5.0"},
    {"magicOutro, false)\r\n"
     "            sleep(5.0",
     "magicOutro, false)\r\n"
     "            Sleep(5.0"},
};
inline constexpr Edit minsc[] = {
    {" sleep(1.0)", " Sleep(1.0)"},
};
inline constexpr Edit sluiceGuard[] = {
    {"MoveTo(oneTimePartner, MovementSpeed.Walk, true, true, 1.0, 3.0)\r\n"
     "            if moveError ~= error.MovementError.None then\r\n"
     "                sleep(5.0)",
     "MoveTo(oneTimePartner, MovementSpeed.Walk, true, true, 1.0, 3.0)\r\n"
     "            if moveError ~= error.MovementError.None then\r\n"
     "                Sleep(5.0)"},
    {"MoveTo(repeatedPartner, MovementSpeed.Walk, true, true, 1.0, 3.0)\r\n"
     "            if moveError ~= error.MovementError.None then\r\n"
     "                sleep(5.0)",
     "MoveTo(repeatedPartner, MovementSpeed.Walk, true, true, 1.0, 3.0)\r\n"
     "            if moveError ~= error.MovementError.None then\r\n"
     "                Sleep(5.0)"},
};
inline constexpr Edit tadpoleCat[] = {
    {" sleep(1.0)", " Sleep(1.0)"},
};
inline constexpr Edit painPriest[] = {
    {"SLeep(1.0)", "Sleep(1.0)"},
};
inline constexpr Edit prodigy[] = {
    {"SLeep(0.5)", "Sleep(0.5)"},
};
inline constexpr Edit flamingSpy[] = {
    {"OnLeave = function()\r\n"
     "            helpers.stopAnim()\r\n"
     "            if GetFag",
     "OnLeave = function()\r\n"
     "            helpers.stopAnim()\r\n"
     "            if GetFlag"},
    {"OnInterrupt = function()\r\n"
     "            helpers.stopAnim()\r\n"
     "            if GetFag",
     "OnInterrupt = function()\r\n"
     "            helpers.stopAnim()\r\n"
     "            if GetFlag"},
};
inline constexpr Edit arabella[] = {
    {"not getFlag(sceneDone)", "not GetFlag(sceneDone)"},
};
inline constexpr Edit cora[] = {
    {"Getflag(", "GetFlag("},
};
inline constexpr Edit robberKid[] = {
    {"Getflag(", "GetFlag("},
    {"catch ex if ls.CheckType(e, error.MovementFailed)", "catch ex if ls.CheckType(ex, error.MovementFailed)"},
};
inline constexpr Edit revoor[] = {
    {"setFlag(restingFlag", "SetFlag(restingFlag"},
};
inline constexpr Edit mageHandKid[] = {
    {"lookfrom(", "LookFrom("},
};
inline constexpr Edit tabbyCat[] = {
    {"lookFrom(", "LookFrom("},
};
// Bugs: module functions called without their module, or without importing it. In
// LOW_JaheirasHouse_Fig a second `modules` line replaced the first.
inline constexpr Edit koboldBarrel[] = {
    {"modules = {\"shared.dialog\"}", "modules = {\"shared.dialog\", \"shared.util\"}"},
    {" SleepRandom(", " mod.util.SleepRandom("},
};
inline constexpr Edit epilogueVolo[] = {
    {" StartCheckedAutomatedDialogRateLimited(",
     " mod.dialog.StartCheckedAutomatedDialogRateLimited("},
};
inline constexpr Edit jaheirasHouseFig[] = {
    {"modules = {\"shared.moveto\"}", "modules = {\"shared.dialog\", \"shared.moveto\"}"},
    {" StartCheckedAutomatedDialogRateLimited(",
     " mod.dialog.StartCheckedAutomatedDialogRateLimited("},
};
// Bugs: functions that do not exist, for the ones that do.
inline constexpr Edit raiderChieftain[] = {
    {"IsInDangerousSurface(boredPoint, me)", "IsInDangerousSurfaceFor(boredPoint, me.Character)"},
    {"IsInDangerousSurface(GOB_RaiderChieftain_ChasmPoint, me)",
     "IsInDangerousSurfaceFor(GOB_RaiderChieftain_ChasmPoint, me.Character)"},
};
inline constexpr Edit skeletalDragon[] = {
    {"GetDistance(me, target) > GetDistance(me, PM)",
     "GetDistanceTo(me, target) > GetDistanceTo(me, PM)"},
};
inline constexpr Edit zhent07[] = {
    {"PickUp(explosive)", "PickUpItem(explosive)"},
};
inline constexpr Edit backupCambion[] = {
    {"Sleep(random(3,5))", "Sleep(math.random(3,5))"},
};
inline constexpr Edit dockTadpoles[] = {
    {"DeugText(", "DebugText("},
};
inline constexpr Edit broadsheetSeller[] = {
    {"toString(e)", "tostring(e)"},
};
// Bugs: names that nothing sets, which read as nil. Used as an argument, a
// function or a table, nil raises a script error; tested, it is just false.
// The Foundry's Gondians: Bool does not exist, and an error in OnInit switches
// the character's whole script off.
inline constexpr Edit gondianWorking[] = {
    {"isWrldBhvr[i] = Bool(b)", "isWrldBhvr[i] = b"},
};
inline constexpr Edit druidLeader[] = {
    {"quartersDoor", "quarterDoor", 4},
    // Its last state uses mod.util without importing it.
    {"alsin when he is nearby.]]\r\n"
     "\r\n"
     "    modules = {\"shared.moveto\"}",
     "alsin when he is nearby.]]\r\n"
     "\r\n"
     "    modules = {\"shared.moveto\", \"shared.util\"}"},
};
// The name is from LOW_Guildhall_Bursar, which this check was copied from.
inline constexpr Edit boo[] = {
    {"GetDistance2DTo(BursarSpot, me)", "GetDistance2DTo(Minsc, me)"},
};
// The event stores the point in activeIdlePoint.
inline constexpr Edit assaultReadyIdle[] = {
    {"if idlePoint ~= nil then\r\n"
     "                if mod.moveto.MoveToPoint(idlePoint, MovementSpeed.Run, me) then\r\n"
     "                    LookFrom(idlePoint)\r\n"
     "                else\r\n"
     "                    SteerTo(Trigger)",
     "if activeIdlePoint ~= nil then\r\n"
     "                if mod.moveto.MoveToPoint(activeIdlePoint, MovementSpeed.Run, me) then\r\n"
     "                    LookFrom(activeIdlePoint)\r\n"
     "                else\r\n"
     "                    SteerTo(activeIdlePoint)"},
};
inline constexpr Edit petBird[] = {
    {" Wait(2.16)", " Sleep(2.16)"},
};
inline constexpr Edit druidAttackGeneral[] = {
    {" Wait(1.0)", " Sleep(1.0)"},
};
inline constexpr Edit jailbreakWarden[] = {
    {"LookAt(tunnelPos)", "SteerTo(tunnelPos)"},
    {"LookAt(officePos)", "SteerTo(officePos)"},
};
inline constexpr Edit secludedSpotGoblin[] = {
    {"LookTo(tr_KidsArea)", "SteerTo(tr_KidsArea)"},
};
inline constexpr Edit fishSailor[] = {
    {"bhvrDialogbhvrDialog.Guid", "bhvrDialog.Guid"},
};
inline constexpr Edit cookStaff[] = {
    {"behaviorDialog.Guid", "BehaviorDialog.Guid"},
};
// waitForCompletion is an option of the dialogue helpers, not a function.
inline constexpr Edit refugeeFallback[] = {
    {"waitForCompletion()", "WaitForInterrupt()"},
};
// Other scripts define this tag as a local first.
inline constexpr Edit dangerousSurfacesTag[] = {
    {"IsTagged(me, ignoreDangerousSurfacesTag)",
     "IsTagged(me, Tag(\"IGNORE_DANGEROUS_SURFACES_bbf62461-4af4-4631-807a-eb0bd988d9a6\"))"},
};
// `entity` is a parameter in the helpers that these lines were copied from.
inline constexpr Edit woundedBird[] = {
    {"DebugText(entity,\"Move Exception\")", "DebugText(me,\"Move Exception\")"},
};
inline constexpr Edit githKnight[] = {
    {"DebugText(entity, \"Taproom move Failed\")", "DebugText(me, \"Taproom move Failed\")"},
};
// The result is stored in MoveToResult, so he paused after every walk, not only
// a failed one.
inline constexpr Edit volo[] = {
    {"if moveToResult ~= error.MovementError.None", "if MoveToResult ~= error.MovementError.None", 2},
};
// The Moonrise prisoners: in combat, the step that sends one away first played
// a line that is not set, and stopped there.
inline constexpr Edit jailbreakPrisoner[] = {
    {"            mod.dialog.StartCheckedAutomatedDialog(\r\n"
     "                leaveMoonriseAD,\r\n"
     "                {\r\n"
     "                    waitForCompletion = true,\r\n"
     "                },\r\n"
     "                me\r\n"
     "            )\r\n"
     "            SetEntityEvent(me, \"MOO_Jailbreak_LeaveMoonrise\")",
     "            SetEntityEvent(me, \"MOO_Jailbreak_LeaveMoonrise\")"},
};
// Bugs: a module used in a state that does not import it. Each state has its own
// `modules` line, so `mod.dialog` is nil there even where another state of the
// file imports it.
inline constexpr Edit minscKnockedOut[] = {
    {"local minscSavedFromAbsolute = Flag(",
     "modules = {\"shared.dialog\"}\r\n"
     "        local minscSavedFromAbsolute = Flag("},
};
inline constexpr Edit tiefling010[] = {
    {"description = [[Helping Kaldani build barricades, or standing in cave if attack started.]]",
     "description = [[Helping Kaldani build barricades, or standing in cave if attack started.]]\r\n"
     "    modules = {\"shared.dialog\"}"},
};
inline constexpr Edit lootingAdventurers[] = {
    {"description = [[The ranger trader is picking through the adventurer's camp following the druid attack.]]",
     "description = [[The ranger trader is picking through the adventurer's camp following the druid attack.]]\r\n"
     "    modules = {\"shared.dialog\"}"},
};
inline constexpr Edit irritatedTiefling[] = {
    {"description = [[Filling oil barrels with Pandirna, or in safe area when attack started.]]",
     "description = [[Filling oil barrels with Pandirna, or in safe area when attack started.]]\r\n"
     "    modules = {\"shared.dialog\"}"},
};
inline constexpr Edit campMinthara[] = {
    {"description = [[Minthara looks at a map and plots her future at her camp tent.]]",
     "description = [[Minthara looks at a map and plots her future at her camp tent.]]\r\n"
     "    modules = {\"shared.moveto\"}"},
};
inline constexpr Edit prodigyBrother[] = {
    {"modules = {\"shared.math\"}\r\n"
     "\r\n"
     "    description = [[Cal is standing by the bar]]",
     "modules = {\"shared.math\", \"shared.moveto\"}\r\n"
     "\r\n"
     "    description = [[Cal is standing by the bar]]"},
};
inline constexpr Edit epilogueTara[] = {
    {"modules = {\"shared.moveto\", \"shared.math\", \"shared.dialog\"}",
     "modules = {\"shared.moveto\", \"shared.math\", \"shared.dialog\", \"shared.util\"}"},
};
inline constexpr Edit importMath[] = {
    {"modules = {\"shared.dialog\"}", "modules = {\"shared.dialog\", \"shared.math\"}"},
};
inline constexpr Edit bereavedMother[] = {
    {"modules = {\"shared.util\", \"shared.dialog\"}",
     "modules = {\"shared.util\", \"shared.dialog\", \"shared.math\"}"},
};
inline constexpr Edit basiliskCriminal[] = {
    {"description = [[A beaten criminal at Basilisk gate]]",
     "description = [[A beaten criminal at Basilisk gate]]\r\n"
     "    modules = {\"shared.util\"}"},
};
// Bugs: misspelled modules and helpers. DefaultCombat also passed the item's
// component, where SafeIsDestroyed takes the item, as its other callers do.
inline constexpr Edit defaultCombat[] = {
    {"mod.item.SafeIsDestroyed(initiator.Item)", "mod.items.SafeIsDestroyed(initiator)"},
};
inline constexpr Edit victoryStates[] = {
    {"helpers.ADDelay(120)", "helpers.ResetADDelay(120)"},
};
inline constexpr Edit tieflingGuard004[] = {
    {"helpers.resetADDelay(30)", "helpers.ResetADDelay(30)", 2},
};
inline constexpr Edit windmillCivilian[] = {
    {"helpers.restartTimer()", "helpers.startTimer()"},
};
inline constexpr Edit festivitiesKid[] = {
    {"ApplyAbstracion(", "ApplyAbstraction("},
};
inline constexpr Edit youngLover[] = {
    {"mod.dialog.isSpeakerAvailable(", "mod.dialog.IsSpeakerAvailable("},
};
// Bug: the parameter is read into wanderPos, but the check asks for WanderPos,
// so these civilians never wandered.
inline constexpr Edit wanderingCivilian[] = {
    {"return WanderPos ~= nil", "return wanderPos ~= nil"},
    {"return WanderPos == nil", "return wanderPos == nil"},
};
// Bugs: the result of a walk stored under another name, or inside a block that
// ends before it is tested, so every walk counted as failed.
inline constexpr Edit watchGremishka[] = {
    {"if GetDistanceTo(me, watchSpot)>2.0 then\r\n"
     "                    local moveResult = MoveTo(",
     "local moveResult = error.MovementError.None\r\n"
     "                if GetDistanceTo(me, watchSpot)>2.0 then\r\n"
     "                    moveResult = MoveTo("},
};
inline constexpr Edit securityOfficer[] = {
    {"if targetPos == warningCaptainPos then\r\n"
     "                local moveResult = MoveTo(targetPos, MovementSpeed.Run, true, false, 2, 3.5, false)\r\n"
     "            else\r\n"
     "                local moveResult = ",
     "local moveResult\r\n"
     "            if targetPos == warningCaptainPos then\r\n"
     "                moveResult = MoveTo(targetPos, MovementSpeed.Run, true, false, 2, 3.5, false)\r\n"
     "            else\r\n"
     "                moveResult = "},
};
inline constexpr Edit drowCommander[] = {
    {"local movementSuccess = MoveTo(GOB_DrowCommander_Home,MovementSpeed.Stroll, true, false, 1.0, 2.0, false)\r\n"
     "                    if moveResult ~=",
     "local moveResult = MoveTo(GOB_DrowCommander_Home,MovementSpeed.Stroll, true, false, 1.0, 2.0, false)\r\n"
     "                    if moveResult ~="},
};
inline constexpr Edit galeWalk[] = {
    {"if moveResult ~= error.MovementError.None", "if moveSuccess ~= error.MovementError.None"},
};
// Bug: the error is caught as `ex`, but the test read `e`.
inline constexpr Edit followPlayer[] = {
    {"catch ex if ls.CheckType(e, error.MovementFailed)",
     "catch ex if ls.CheckType(ex, error.MovementFailed)"},
};
// Bugs: error types that do not exist, so the error was not caught.
inline constexpr Edit priestOgre[] = {
    {"error.MovementFaied", "error.MovementFailed", 3},
};
inline constexpr Edit elfsongWaiter[] = {
    {"error.MissingCompenent", "error.MissingComponent"},
};
inline constexpr Edit warchiefBrave[] = {
    {"error.StartAutomatedDialogStartFailed", "error.AutomatedDialogStartFailed"},
};
inline constexpr Edit wineFestival[] = {
    {"error.ErrorType", "error.PlayAnimationFailed"},
};
// These two compare the result, which is false when the line does not start
// (shared/dialog.anm tests it the same way).
inline constexpr Edit dialogResult[] = {
    {"result == error.StartAutomatedDialogStartFailed", "result == false"},
};
// Bugs: names set only in another state or function of the file.
inline constexpr Edit ghoulAttack[] = {
    {"description = [[Generic state for hiding npcs during Ghoul Attack.]]",
     "description = [[Generic state for hiding npcs during Ghoul Attack.]]\r\n"
     "    local anim_LookAround = { Animation(\"HUM_F_Rig_DFLT_CUST_Investigating_LookingAround_01_16125ef6-c9af-0370-2dbd-efba3786477e\"),\r\n"
     "        Animation(\"HUM_F_Rig_DFLT_CUST_Investigating_LookingAround_02_7e9b0293-8941-c2d5-a234-72cc3455cc39\"),\r\n"
     "        Animation(\"HUM_F_Rig_DFLT_CUST_Investigating_LookingAround_03_e1c79d44-d520-bc15-2ec8-dca788886fb1\") }"},
};
inline constexpr Edit hag[] = {
    {"LookAtEntity(HAG_Hag_FirePoint, 3.0)", "LookAtEntity(HAG_Hag_FirePoint_Hag, 3.0)", 2},
    {"HAG_Hag_FlowerScene_Hag.Trigger, true, me)\r\n"
     "                catch e if ls.CheckType(e, error.MovementFailed) then\r\n"
     "                LookAtEntity(HAG_HagFlowerScene",
     "HAG_Hag_FlowerScene_Hag.Trigger, true, me)\r\n"
     "                catch e if ls.CheckType(e, error.MovementFailed) then\r\n"
     "                LookAtEntity(HAG_Hag_FlowerScene_Hag"},
    {"HAG_Hag_FlowerScene.Trigger, true, me)\r\n"
     "                catch e if ls.CheckType(e, error.MovementFailed) then\r\n"
     "                LookAtEntity(HAG_HagFlowerScene",
     "HAG_Hag_FlowerScene.Trigger, true, me)\r\n"
     "                catch e if ls.CheckType(e, error.MovementFailed) then\r\n"
     "                LookAtEntity(HAG_Hag_FlowerScene"},
};
// Past the message, talkToTara is a count: false would fail its next comparison.
inline constexpr Edit epilogueGale[] = {
    {"pos.Name)\r\n"
     "                    Sleep(3.0)\r\n"
     "                    talkToTara = false",
     "galeCampSpot.Name)\r\n"
     "                    Sleep(3.0)\r\n"
     "                    talkToTara = 0"},
};
inline constexpr Edit epilogueAstarion[] = {
    {"\n"
     "                    DebugText(me, \"Error: can't move to [1]\", pos.Name)",
     "\n"
     "                    DebugText(me, \"Error: can't move to [1]\", astarionCampSpot.Name)", 2},
};
inline constexpr Edit barricadeGuards[] = {
    {"DebugText(me,Fallback)", "DebugText(me,\"Fallback\")"},
};
// Bugs: a flag's name tested, which is always true, instead of GetFlag.
inline constexpr Edit sundriesCivilian[] = {
    {"return WanderPos ~= nil", "return wanderPos ~= nil"},
    {"return WanderPos == nil", "return wanderPos == nil"},
    {"if not FledFlag", "if not GetFlag(FledFlag)", 2},
};
inline constexpr Edit pickpocket[] = {
    {"catch ex if ls.CheckType(e, error.MovementFailed)",
     "catch ex if ls.CheckType(ex, error.MovementFailed)"},
    {"return noStorytellerFlag", "return GetFlag(noStorytellerFlag)"},
};
inline constexpr Edit robbedAdventurer[] = {
    {"and not knockFlag)", "and not GetFlag(knockFlag))"},
};
inline constexpr Edit epilogueMinthara[] = {
    {"if foodAndWineADFlag or gatheringTargetADFlag or neverInvitedADFlag then",
     "if GetFlag(foodAndWineADFlag) or GetFlag(gatheringTargetADFlag) or GetFlag(neverInvitedADFlag) then"},
    {"if foodAndWineADFlag and not (gatheringTargetADFlag and neverInvitedADFlag) then",
     "if GetFlag(foodAndWineADFlag) and not (GetFlag(gatheringTargetADFlag) and GetFlag(neverInvitedADFlag)) then"},
    {"elseif foodAndWineADFlag and (gatheringTargetADFlag or neverInvitedADFlag) then",
     "elseif GetFlag(foodAndWineADFlag) and (GetFlag(gatheringTargetADFlag) or GetFlag(neverInvitedADFlag)) then"},
    {"if gatheringTargetADFlag or neverInvitedADFlag then",
     "if GetFlag(gatheringTargetADFlag) or GetFlag(neverInvitedADFlag) then"},
    {"if not foodAndWineADFlag and (gatheringTargetADFlag or neverInvitedADFlag) then",
     "if not GetFlag(foodAndWineADFlag) and (GetFlag(gatheringTargetADFlag) or GetFlag(neverInvitedADFlag)) then"},
};

template <size_t N> constexpr size_t count(const Edit (&)[N]) { return N; }
inline constexpr File files[] = {
    {Kind::Script, "thoth/helpers/CommonConditions.khn",
     "d57caf2681482156fa20452bff493cbe5d4609ff5ea9c7eeb81f803ea08642b7", commonConditions, count(commonConditions)},
    {Kind::Script, "thoth/helpers/CommonConditionsDev.khn",
     "1821d84b2b6d91dca9747a7870fd1ad4e0ee4f607c7284901375afb976d75eab", greaterInvisibility, count(greaterInvisibility)},
    // Mods/Honour/Scripts/thoth/helpers/CommonConditions.khn.
    {Kind::Script, "thoth/helpers/CommonConditions.khn",
     "c6e3d6a1297e5a07a563f5ea222b5144a190fbfb07341bb5958c0fb456c906b9", greaterInvisibility, count(greaterInvisibility)},
    {Kind::Script, "thoth/generateConditionString.khn",
     "4c18813c60c536859270329c37305a9b03e914fe76fcd37bc1fdb69e3ae400d1", conditionPreprocessor, count(conditionPreprocessor)},
    {Kind::Data, "AI/Archetypes/act3_WYR_Gortash_ranged.txt",
     "3a66e7d6d54e067b5e27d0888f8f27d17f7a333201cde7d1dd0962e8e6efce98", gortashRanged, count(gortashRanged)},
    {Kind::Script, "GOB_WolfPens_Beastmaster.ann",
     "3972f729e599da0ff4c8f26593eb5890512f62a34c97e0b08a378d2b9904efd9", wolfPensBeastmaster, count(wolfPensBeastmaster)},
    {Kind::Script, "LOW_Elfsong_Patrons.ann",
     "69110a0617ed2c34685c6fff0c4211161cf5b89feeb059b21ec7ee515521ff5a", elfsongPatrons, count(elfsongPatrons)},
    {Kind::Script, "DefaultCrowdCharacter.ann",
     "603447a217e29dfc03afa6890ba4263930a6dff0f5eb11604ac2fc69dbb7c05b", defaultCrowdCharacter, count(defaultCrowdCharacter)},
    {Kind::Script, "DEN_GeneralGroveStates.ann",
     "b303426e11cc6ad5228bb08dfb2a3f68212190fe2f95b9d3f878cf30e123dc43", groveStates, count(groveStates)},
    {Kind::Script, "LOW_Elfsong_Cats.ann",
     "288d7b202ae89cc9358752503f3e581652d83afdd9ffdb8027f21d0ba19b5d6c", elfsongCats, count(elfsongCats)},
    {Kind::Script, "GLO_Elminster.ann",
     "0be5154ad449a0930f8f44b1121ab9746e71c77d8ed96bb5c0ed3fedabce6abb", elminster, count(elminster)},
    {Kind::Script, "ORI_Minsc.ann",
     "d568492d79db51981ce46dde7c9f14feab6fe00c2e3b606cd2ea6db9c1f5cfa6", minsc, count(minsc)},
    {Kind::Script, "LOW_MinscHideout_SluiceGuard.ann",
     "8d1ce9c71bd512786048369044e654b01cdec5ea4bedb88b0b6936a11308e518", sluiceGuard, count(sluiceGuard)},
    {Kind::Script, "MOO_TadpoleCat.ann",
     "5efdd3c00a7b3b9d1c9fe72bd49f7327854253d09e90a1e6e637479f5d8cdb6c", tadpoleCat, count(tadpoleCat)},
    {Kind::Script, "GOB_PainPriest_SelfFlagellation.ann",
     "f1c221b0229dd6f6063e4519adb150e07d69998e4bdda702017816fb82740351", painPriest, count(painPriest)},
    {Kind::Script, "HAV_Prodigy.ann",
     "a000ec7f4702722e4f1245fcf11f1199e4048abea21d5501ee9e72aff87aaec1", prodigy, count(prodigy)},
    {Kind::Script, "HAV_FlamingSpy.ann",
     "aa8ef45e7547984b2f818eeb94e11c001e0353cf9bdc74a67065dd76faaefc4d", flamingSpy, count(flamingSpy)},
    {Kind::Script, "GLO_ArabellaPowers_Arabella.ann",
     "046e7a9fe23b5d7014c990bb2c0f5cb5125f01d2d6e8b239f2a0e0b295918a8b", arabella, count(arabella)},
    {Kind::Script, "LOW_SerialKiller_Cora.ann",
     "e7f1b629ca097fcc189de10f67e69a9aaf353b19b20ebb3b63b3f82e260d977f", cora, count(cora)},
    {Kind::Script, "DEN_TieflingRefugee_RobberKid.ann",
     "798ae97bea2bd63dcda0f6c2507f3820c5ac32f5bcf07d56dd5b07c2687c807d", robberKid, count(robberKid)},
    {Kind::Script, "LOW_Elfsong_Revoor.ann",
     "863a4a76a6b08d8a59096853543dde09157080690f710b1689b1c0a6c9fc6805", revoor, count(revoor)},
    {Kind::Script, "CRE_General_MageHandKid.ann",
     "e9df90c89442b04966ff548b2e4319ecd6784d0e4ddff4b1f967a0fd9206a858", mageHandKid, count(mageHandKid)},
    {Kind::Script, "HAV_TabbyCat.ann",
     "bda0193fbf9855d62931511a5564c13aaba460e97d502257e68615b2877d383e", tabbyCat, count(tabbyCat)},
    {Kind::Script, "CRE_Brewery_KoboldBarrel.ann",
     "deaaa63af4e238f79a3068037f33d913bbebf3070aa78c9f719ce5a678409e38", koboldBarrel, count(koboldBarrel)},
    {Kind::Script, "EPI_Volo.ann",
     "02f66ac562dbf86a279d7b5b5dcdd730946b52c0cc6a42fd303bd52e90d5cfb1", epilogueVolo, count(epilogueVolo)},
    {Kind::Script, "LOW_JaheirasHouse_Fig.ann",
     "6bc5e9c9224508e77487b3303f6cb50040292102cb3074d42236fb2a8fb6b7bf", jaheirasHouseFig, count(jaheirasHouseFig)},
    {Kind::Script, "GOB_RaiderChieftain.ann",
     "8be7e48c742e85ce45b9a99725807d43108dc01e41a9a68769732c4ac98d44ca", raiderChieftain, count(raiderChieftain)},
    {Kind::Script, "WYR_SkeletalDragon.ann",
     "8a66e6acaa76a0a6481ea647f3147396b1bc4007d8926a1c48a8300ebf5f7dfb", skeletalDragon, count(skeletalDragon)},
    {Kind::Script, "PLA_ZhentDungeon_Zhent07.ann",
     "54e90cc58930a8988dd729e903c89ff47049b27dae9714cae5a138fb1f30a7d1", zhent07, count(zhent07)},
    {Kind::Script, "TUT_BackupCambion.ann",
     "99c14a39e068654037c78d27e24c1a92b1ef5500d55215a85769269105deae2f", backupCambion, count(backupCambion)},
    {Kind::Script, "MOO_DockTadpoles.ann",
     "5d92ed31eebde92edeb81a232cc58a3d761b367bcb1cfd504651fce9644c04c3", dockTadpoles, count(dockTadpoles)},
    {Kind::Script, "WYR_Posthouse_BroadsheetSeller.ann",
     "f4c56226bfb5cc9047222dccc1d46c4712a1a012f8c08b7ba2b8cc365bb440f7", broadsheetSeller, count(broadsheetSeller)},
    {Kind::Script, "LOW_SteelWatchFoundry_GondianWorking.ann",
     "dc436e44714d06a66a46f7ce3162014b1b32e42137593ce300e3d44b31eff1b0", gondianWorking, count(gondianWorking)},
    {Kind::Script, "DEN_DruidLeader.ann",
     "63a8c03ce5796aae031f3372e13335f20d899ca69bb360c6c16e7130b09027b9", druidLeader, count(druidLeader)},
    {Kind::Script, "LOW_Boo.ann",
     "916d91345fc59514bd853ac503a67e6332745fad6e8aadd795efc2255c37548a", boo, count(boo)},
    {Kind::Script, "MOO_Assault_CombatReadyIdle.ann",
     "f7bcbb06629957eb8efcbe4c91273bdfdf380967f745f78dfd4373741418e4ce", assaultReadyIdle, count(assaultReadyIdle)},
    {Kind::Script, "DEN_PetBird.ann",
     "7f40c52cd1803e14d42af332dbef456a8e78db89690de750b2e5e2879924deff", petBird, count(petBird)},
    {Kind::Script, "DEN_DruidAttack_General.ann",
     "f318a854afc17911f6f7ab06be5e8d709ca66c9cec062933483993145abcb3c4", druidAttackGeneral, count(druidAttackGeneral)},
    {Kind::Script, "MOO_Jailbreak_Warden.ann",
     "53a8867624aeb085f794bd584604f38e171e855db466649827e8e1bc1e3278ec", jailbreakWarden, count(jailbreakWarden)},
    {Kind::Script, "GOB_SecludedSpot_Goblin.ann",
     "714ce66d3a596ae6728ed55f70c7ee63cd8e2bbd2683c43d40e7ffe98e153f4c", secludedSpotGoblin, count(secludedSpotGoblin)},
    {Kind::Script, "LOW_FishAndGrime_Sailor_01.ann",
     "996741720d5530b72949060274e34daf966a35d0df7d04962abe0d89a32dd630", fishSailor, count(fishSailor)},
    {Kind::Script, "LOW_OskarsBeloved_CookStaff.ann",
     "97f5bfc04e8ea9938c6eba7d671b064e75fe6cd680a0e1e30babacb88133f945", cookStaff, count(cookStaff)},
    {Kind::Script, "WYR_RefugeeCamp_Refugee_14.ann",
     "df51829f745c56ca9ce237c85cd6b12f84d347107c6631aa9cd8809fe61d1e47", refugeeFallback, count(refugeeFallback)},
    {Kind::Script, "WYR_RefugeeCamp_Refugee_14_Patch6.ann",
     "1fcd0ff21c7fdeb20a1717a445a0cfa3255b46dfbdf2a7829294763d99223dd7", refugeeFallback, count(refugeeFallback)},
    {Kind::Script, "WYR_RefugeeCamp_Refugee_15.ann",
     "a1f85322d8f49f25651deaf7fad8db78fac11c3539ce7c5fdafda98e1d39a121", refugeeFallback, count(refugeeFallback)},
    {Kind::Script, "WYR_GurCamp_GurHunter_004.ann",
     "284c2378eac440d9e71e243957e2e5eb43bd143ab0f00262a61d59aa4e5a5bd1", dangerousSurfacesTag, count(dangerousSurfacesTag)},
    {Kind::Script, "LOW_CountingHouse_DockWatchers.ann",
     "e236ca26fe920e86c08d548edcb79a5da68df4eb6f05056dac212b3e4c83a394", dangerousSurfacesTag, count(dangerousSurfacesTag)},
    {Kind::Script, "WYR_WyrmRock_MessHallBodyguard_009.ann",
     "7fcc526ff460d2ecfcb7498c1f5511af7e3827fe4c8dc331ea59fb8d88148fe9", dangerousSurfacesTag, count(dangerousSurfacesTag)},
    {Kind::Script, "WYR_WyrmRock_AudienceHall_Banite_005.ann",
     "c66eb825a6dd9dfeb08389158e54bf339c4018dac3570af1a9ae3bf7e52fd101", dangerousSurfacesTag, count(dangerousSurfacesTag)},
    {Kind::Script, "DEN_WoundedBird.ann",
     "f03ecea419602c6dd90f4f0a7b19100c7dda90ba19e2a8ff5f070f451a88114f", woundedBird, count(woundedBird)},
    {Kind::Script, "WYR_GithKnight.ann",
     "5123eebcf347eab767582e110f5a011383c862dd3ca73bc96f55d961429f3717", githKnight, count(githKnight)},
    {Kind::Script, "GOB_Volo.ann",
     "0ef4be1ad022d2e1a8487a0847eac505f93ef35b65d436e7177f23280f83294b", volo, count(volo)},
    {Kind::Script, "MOO_Jailbreak_Prisoner.ann",
     "66348132f91f31e266e61f18ccf2d967a9b98442dea1037d33c489befc07e72d", jailbreakPrisoner, count(jailbreakPrisoner)},
    {Kind::Script, "LOW_Jaheira_MinscKnockedOut.ann",
     "5801158e2e33ba8aeae67dcf7e7a6d6ad65beabe61e20719af43a17b6ba62880", minscKnockedOut, count(minscKnockedOut)},
    {Kind::Script, "DEN_Tiefling_010.ann",
     "19991348b0d79e8dbd7ba97629ea81de7c1f3aacc7998c3a82ca4ba5751e8804", tiefling010, count(tiefling010)},
    {Kind::Script, "DEN_TieflingRefugee_001.ann",
     "2fab303e22121e2628a90011b4c88617d47f605688b33c3a31f0b3d6c3d321b1", lootingAdventurers, count(lootingAdventurers)},
    {Kind::Script, "GLO_IrritatedTiefling.ann",
     "0b3f31b16457260059e916149133b47f30fce8a47595630efc376dac9a34f89d", irritatedTiefling, count(irritatedTiefling)},
    {Kind::Script, "CAMP_Minthara.ann",
     "31669387321b237aa799da1f12a2ffd50adf18c80d4bd4b8878af8697bc80480", campMinthara, count(campMinthara)},
    {Kind::Script, "HAV_ProdigyBrother.ann",
     "11af79e58409334d7283dd577b5650657567c49502764671f82834c7e4204ebe", prodigyBrother, count(prodigyBrother)},
    {Kind::Script, "EPI_Tara.ann",
     "0e77de1022fc333c128560ea59d7a0e01693c5e3a63ffa7ee80547dc75ad0292", epilogueTara, count(epilogueTara)},
    {Kind::Script, "LOW_GuildhallEntrance_Guard000_GuardADs.ann",
     "f0d139dfe48d3dbd9af2e7c4c390f6051ac9cd812d27b0fc92038adedcf02947", importMath, count(importMath)},
    {Kind::Script, "LOW_TheLodge_Omeluum.ann",
     "0090b8d40ef6924634d2802d2d9122ddd97c09e1fd8b6fa2ad19e04603759f8b", importMath, count(importMath)},
    {Kind::Script, "LOW_KurwinCoffin_BereavedMother.ann",
     "60abfe804d4e1e7588da2498e0ed113f24bd882b90f0c41e76e769e0f2b129a8", bereavedMother, count(bereavedMother)},
    {Kind::Script, "LOW_SWS_BasiliskGate_Criminal.ann",
     "296f4b0a53ff8686fdcb3fadb212214aa91fd96c8fcdcb1e08e36737f79dea75", basiliskCriminal, count(basiliskCriminal)},
    {Kind::Script, "DefaultCombat.ann",
     "37b6aa35ac2cac17994705bf0347a79a4b31d6e184af57e670e9097907c33f95", defaultCombat, count(defaultCombat)},
    {Kind::Script, "DEN_AttackOnDen_VictoryStates.ann",
     "aee2ea10b811f5e6fd4efa3b76bcd8fabe257c2564d95e12e28c858d980c6fe5", victoryStates, count(victoryStates)},
    {Kind::Script, "DEN_TieflingGuard_004.ann",
     "3489621ca13b589af25a24f784a6f5dcd5a614ead05ffc696d531596b2e5ac00", tieflingGuard004, count(tieflingGuard004)},
    {Kind::Script, "WYR_Windmill_Civilian1.ann",
     "20390791619b7c32e9a07171771d6e06a868b81f791c99d4d303528f661d2629", windmillCivilian, count(windmillCivilian)},
    {Kind::Script, "GOB_Festivities_GoblinKid.ann",
     "16d083a2094c2a17aa00473ccbbabfe5b2b71b0939bc9626da17c981909bd801", festivitiesKid, count(festivitiesKid)},
    {Kind::Script, "HAV_YoungLover_01.ann",
     "654a068b9c3cf3409bdc83ff5dbf7a3b7b5349aa841cbf09ee1700e5b770e953", youngLover, count(youngLover)},
    {Kind::Script, "LOW_OskarsBeloved_Civilian.ann",
     "1c0de79bf229a8f88c1cb234b260f098ac9db630f86a5b314cb91564b711f366", wanderingCivilian, count(wanderingCivilian)},
    {Kind::Script, "LOW_SorcerousSundries_Civilian.ann",
     "18fcab52014d0901ec58439202ab374f007736d80876a86cd46233cba5a3917e", sundriesCivilian, count(sundriesCivilian)},
    {Kind::Script, "CRE_MageHandKids_WatchGremishkaFight.ann",
     "a73633bf724c0288882958160f8629315f02d7456941f1fa97fc909f013313b3", watchGremishka, count(watchGremishka)},
    {Kind::Script, "CRE_ChainOfCommand_SecurityOfficer.ann",
     "b891fd5ea5bfb052b6506cdd7cee43418f33607f5a8ef61263e737f0c2830c46", securityOfficer, count(securityOfficer)},
    {Kind::Script, "GOB_DrowCommander.ann",
     "e774d07f92dbb144d89674221b7cc6f22e4eaa0ea763704e43a381fc71874832", drowCommander, count(drowCommander)},
    {Kind::Script, "ORI_Gale.ann",
     "6349053aa6cb02b3df45ae70c31d3917f5464fc3f7bf9e5be14152dd4cf832ee", galeWalk, count(galeWalk)},
    {Kind::Script, "ORI_Gale_Act3.ann",
     "00f3f551b9269eb028d0c039d930704abfae358ac637d4e4c270d4136fcd08a3", galeWalk, count(galeWalk)},
    {Kind::Script, "DEN_GruntingKid.ann",
     "5816c3009da421aabdc53cacfcf08990df692ed477665f207547719d9e511450", followPlayer, count(followPlayer)},
    {Kind::Script, "DEN_TieflingKid_004.ann",
     "09f237632c3e8603ce5760826512b79ecfaf43ac41f804989b9bac37ba35da80", followPlayer, count(followPlayer)},
    {Kind::Script, "DEN_TieflingRefugee_Pickpocket.ann",
     "1fef193509f1a0cc97c097833d7a361250f2a80d2f3df0bd10e87e0e03621724", pickpocket, count(pickpocket)},
    {Kind::Script, "DEN_TieflingRefugee_PickpocketTrader.ann",
     "9cf0682212b0c418482a76c71a19de3081355966804ac14dcf4acad3369077f7", followPlayer, count(followPlayer)},
    {Kind::Script, "GOB_GoblinPriestOgre.ann",
     "bcf9884e8b355663779d225c1dc2636f694ac53e08c9ae8330a571c43ae1323d", priestOgre, count(priestOgre)},
    {Kind::Script, "LOW_Elfsong_ExteriorWaiter.ann",
     "d71799b6d7ce757e5d14f374242124824018fb65ead1572c1e195b015bf7bbaf", elfsongWaiter, count(elfsongWaiter)},
    {Kind::Script, "LOW_Elfsong_Waiter.ann",
     "abb2765d2fd7f2346eaaa1e768d3ebf4f7b7e40dfe72a2c62db57a12bdf420f8", elfsongWaiter, count(elfsongWaiter)},
    {Kind::Script, "GOB_WarchiefBrave.ann",
     "b319a228eccf055b22ec250a9499aac2bedbaa07b48300f13eb1f1b55ddf7183", warchiefBrave, count(warchiefBrave)},
    {Kind::Script, "LOW_SerialKiller_WineFestivalCivilian.ann",
     "2e01695aa9504f40d457d9a46f5292706701dfe98445fa764c4b9e803d62144a", wineFestival, count(wineFestival)},
    {Kind::Script, "LOW_EastwayWizards_Wizard2.ann",
     "2baeaf7fb09ca5bc27ec2690c1ca3a9139f44b3feb87ed61f3b17bf8ed624db1", dialogResult, count(dialogResult)},
    {Kind::Script, "SCL_DriderCaravan_OffDuty.ann",
     "b74e1a269ec0b2fc4092a92599e9d32cbb020b9b661d2c4f34e8d6bfea23e267", dialogResult, count(dialogResult)},
    {Kind::Script, "HAV_GhoulAttackStates.ann",
     "e5137fbd208720f20e63f66674556a3ec93e2c9d1a0b8b42166f628239bec644", ghoulAttack, count(ghoulAttack)},
    {Kind::Script, "HAG_Hag.ann",
     "bae24d92a6f742afdfcc531a207262ffb519f80b0fba219d6142fabf0c5dee1d", hag, count(hag)},
    {Kind::Script, "EPI_Gale.ann",
     "f71435b77b64bfefecb8cd063ab601f13cc7e50f419f8738f1a48e5c13893ef5", epilogueGale, count(epilogueGale)},
    {Kind::Script, "EPI_Astarion.ann",
     "b7cfea6c716f1438dc62ad5a6b006c0dc3922f8d7221c44d041e353f8a85b761", epilogueAstarion, count(epilogueAstarion)},
    {Kind::Script, "HAV_HavenOutcasts_BarricadeGuards.ann",
     "a053d9d78376882587aee4e8391f30bdb06514a3bdc3c1358d7cd9380f2e2bbc", barricadeGuards, count(barricadeGuards)},
    {Kind::Script, "DEN_RobbedAdventurer.ann",
     "6a943edbd22b604e8b0b36f06ce44affd13abf03ab942924df76ec172470388e", robbedAdventurer, count(robbedAdventurer)},
    {Kind::Script, "EPI_Minthara.ann",
     "a4d9e16657067177616ad82ca511b11e01f1aba16c606ab042ac576d61448fcb", epilogueMinthara, count(epilogueMinthara)},
};

// The table path `path` ends with (after a '/' or '\'), or empty. Cheap: every
// condition BG3 compiles and every file it reads passes here.
inline std::string_view Candidate(Kind kind, std::string_view path) {
    for (const File &file : files) {
        if (file.kind != kind || path.size() < file.path.size()) continue;
        std::string_view tail = path.substr(path.size() - file.path.size());
        if (tail != file.path) continue;
        if (path.size() == file.path.size()) return file.path;
        char before = path[path.size() - file.path.size() - 1];
        if (before == '/' || before == '\\') return file.path;
    }
    return {};
}
// A lua_load chunk name: "@" and the path.
inline std::string_view ScriptCandidate(const char *chunk) {
    if (!chunk || chunk[0] != '@') return {};
    return Candidate(Kind::Script, chunk + 1);
}

inline std::string Sha256(std::string_view bytes) {
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(bytes.data(), static_cast<CC_LONG>(bytes.size()), digest);
    static const char hex[] = "0123456789abcdef";
    std::string out(2 * sizeof digest, '0');
    for (size_t i = 0; i < sizeof digest; ++i) {
        out[2 * i] = hex[digest[i] >> 4];
        out[2 * i + 1] = hex[digest[i] & 15];
    }
    return out;
}

// Replaces each `from` with `to` (`reverse` swaps them), each matching `times` times.
inline bool ApplyEdits(const File &file, std::string &text, bool reverse = false) {
    for (size_t i = 0; i < file.count; ++i) {
        std::string_view from = reverse ? file.edits[i].to : file.edits[i].from;
        std::string_view to = reverse ? file.edits[i].from : file.edits[i].to;
        if (from.empty()) return false;
        size_t found = 0;
        for (size_t at = 0; (at = text.find(from, at)) != std::string::npos; at += to.size()) {
            text.replace(at, from.size(), to);
            ++found;
        }
        if (found != file.edits[i].times) return false;
    }
    return true;
}

// Patched: `out` holds the fixed file. AlreadyPatched: `source` is the fixed
// file (BG3 hands every reader the same in-memory pak data, patched on its
// first read). Unknown: no shipped file has its hash. EditFailed (a table
// error, which the test rules out): `out` is not to be used. NotWritable: a
// Data file's memory could not be written.
enum class Result { Patched, AlreadyPatched, Unknown, EditFailed, NotWritable };
inline Result Apply(Kind kind, std::string_view path, std::string_view source, std::string &out) {
    const std::string hash = Sha256(source);
    bool named = false;
    for (const File &file : files) {
        if (file.kind != kind || file.path != path) continue;
        named = true;
        if (file.sha256 != hash) continue;
        out.assign(source);
        return ApplyEdits(file, out) ? Result::Patched : Result::EditFailed;
    }
    if (!named) return Result::Unknown;
    for (const File &file : files) {
        if (file.kind != kind || file.path != path) continue;
        std::string original(source);
        if (ApplyEdits(file, original, true) && Sha256(original) == file.sha256) return Result::AlreadyPatched;
    }
    return Result::Unknown;
}

// lua_Reader and lua_load.
using Reader = const char *(*)(void *L, void *data, size_t *size);
using Load = int (*)(void *L, Reader reader, void *data, const char *chunk, const char *mode);

struct Buffer { const char *bytes; size_t size; bool read; };
inline const char *ReadBuffer(void *, void *data, size_t *size) {
    auto *buffer = static_cast<Buffer *>(data);
    if (buffer->read) { *size = 0; return nullptr; }
    buffer->read = true;
    *size = buffer->size;
    return buffer->bytes;
}

// lua_load through `original`, patching a Script file named in `files`.
// `skipped` (path, Result) is called when a named file loads unpatched.
template <typename Skipped>
int LoadFixed(Load original, void *L, Reader reader, void *data, const char *chunk, const char *mode,
    Skipped skipped) {
    std::string_view path = ScriptCandidate(chunk);
    if (path.empty()) return original(L, reader, data, chunk, mode);
    std::string source;
    size_t size = 0;
    while (const char *piece = reader(L, data, &size)) {
        if (!size) break;
        source.append(piece, size);
    }
    std::string patched;
    Result result = Apply(Kind::Script, path, source, patched);
    if (result != Result::Patched && result != Result::AlreadyPatched) skipped(std::string_view(chunk + 1), result);
    const std::string &code = result == Result::Patched ? patched : source;
    Buffer buffer{code.data(), code.size(), false};
    return original(L, ReadBuffer, &buffer, chunk, mode);
}

// Patches a Data file's bytes in place. `write(bytes, patched, size)` copies
// the patched file over them (false: it could not, and left them). `skipped`
// as for LoadFixed.
template <typename Write, typename Skipped>
void PatchData(std::string_view path, char *bytes, size_t size, Write write, Skipped skipped) {
    std::string_view name = Candidate(Kind::Data, path);
    if (name.empty() || !bytes) return;
    std::string patched;
    Result result = Apply(Kind::Data, name, std::string_view(bytes, size), patched);
    if (result == Result::AlreadyPatched) return;
    if (result == Result::Patched && patched.size() != size) result = Result::EditFailed;
    if (result != Result::Patched) { skipped(path, result); return; }
    if (!write(bytes, patched.data(), size)) skipped(path, Result::NotWritable);
}

}  // namespace BG3MFXScriptFixes

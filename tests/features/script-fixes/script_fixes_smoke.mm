// script-fixes: path matching, pass-through of unknown and unrelated files,
// in-place data patching (same length, once), and, when the game's files
// have been extracted locally (argv[1], ignored build/ path), that every table
// entry's hash and edits match them.
#include "features/script-fixes/ScriptFixes.h"
#include <cstdio>
#include <fstream>
#include <sstream>
#include <sys/stat.h>
#include <vector>

namespace Fixes = BG3MFXScriptFixes;
using Fixes::Kind;

static int failures = 0;
#define CHECK(condition, ...) do { if (!(condition)) { ++failures; std::fprintf(stderr, "FAIL: " __VA_ARGS__); std::fputc('\n', stderr); } } while (0)

namespace {
// A reader that yields its pieces one at a time, like a streamed file.
struct Pieces { std::vector<std::string> parts; size_t next = 0; };
const char *readPieces(void *, void *data, size_t *size) {
    auto *pieces = static_cast<Pieces *>(data);
    if (pieces->next == pieces->parts.size()) { *size = 0; return nullptr; }
    const std::string &part = pieces->parts[pieces->next++];
    *size = part.size();
    return part.data();
}

// Stands in for lua_load: records the reader it was given and what it read.
struct Loaded { Fixes::Reader reader = nullptr; void *data = nullptr; std::string bytes; const char *chunk = nullptr; };
Loaded loaded;
int fakeLoad(void *L, Fixes::Reader reader, void *data, const char *chunk, const char *) {
    loaded = Loaded{reader, data, {}, chunk};
    size_t size = 0;
    while (const char *piece = reader(L, data, &size)) {
        if (!size) break;
        loaded.bytes.append(piece, size);
    }
    return 0;
}

Pieces split(const std::string &text, size_t parts) {
    Pieces pieces;
    size_t step = text.size() / parts + 1;
    for (size_t at = 0; at < text.size(); at += step) pieces.parts.push_back(text.substr(at, step));
    return pieces;
}

bool copyOver(char *bytes, const char *patched, size_t size) { memcpy(bytes, patched, size); return true; }

// Where each table entry is in an extraction of the paks (in table order).
const char *const extractedPaths[] = {
    "Shared/Mods/Shared/Scripts/thoth/helpers/CommonConditions.khn",
    "Shared/Mods/Shared/Scripts/thoth/helpers/CommonConditionsDev.khn",
    "Gustav/Mods/Honour/Scripts/thoth/helpers/CommonConditions.khn",
    "Game/Scripts/thoth/generateConditionString.khn",
    "Gustav/Public/GustavDev/AI/Archetypes/act3_WYR_Gortash_ranged.txt",
    "Game/Scripts/anubis/node/Act1/Goblin/GOB_WolfPens_Beastmaster.ann",
    "Game/Scripts/anubis/node/Act3/Lower/ElfsongTavern/LOW_Elfsong_Patrons.ann",
    "Shared/Mods/Shared/Scripts/anubis/node/DefaultCrowdCharacter.ann",
    "Game/Scripts/anubis/node/Act1/DEN/DEN_GeneralGroveStates.ann",
    "Gustav/Mods/GustavDev/Scripts/anubis/node/LOW/ElfsongTavern/LOW_Elfsong_Cats.ann",
    "Gustav/Mods/GustavDev/Scripts/anubis/node/GLO/GLO_Elminster.ann",
    "Game/Scripts/anubis/node/ORI/ORI_Minsc.ann",
    "Game/Scripts/anubis/node/Act3/Lower/Abandoned Cistern/LOW_MinscHideout_SluiceGuard.ann",
    "Game/Scripts/anubis/node/Act2/Moonrise/MOO_TadpoleCat.ann",
    "Game/Scripts/anubis/node/Act1/Goblin/GOB_PainPriest/GOB_PainPriest_SelfFlagellation.ann",
    "Game/Scripts/anubis/node/Act2/Haven/Prodigy's Lament/HAV_Prodigy.ann",
    "Game/Scripts/anubis/node/Act2/Haven/Taking Isobel/HAV_FlamingSpy.ann",
    "Game/Scripts/anubis/node/Act2/Town/GLO_ArabellaPowers_Arabella.ann",
    "Gustav/Mods/GustavDev/Scripts/anubis/node/LOW/SerialKiller/LOW_SerialKiller_Cora.ann",
    "Game/Scripts/anubis/node/Act1/DEN/DEN_Thieflings/DEN_TieflingRefugee_RobberKid.ann",
    "Game/Scripts/anubis/node/Act3/Lower/ElfsongTavern/LOW_Elfsong_Revoor.ann",
    "Gustav/Mods/GustavDev/Scripts/anubis/node/Act1b/CRE/Gith/CRE_General_MageHandKid.ann",
    "Game/Scripts/anubis/node/Act2/Haven/HAV_TabbyCat.ann",
    "Gustav/Mods/GustavDev/Scripts/anubis/node/Act1b/CRE/CRE_Brewery_KoboldBarrel.ann",
    "Gustav/Mods/GustavDev/Scripts/anubis/node/Act3/End/Epilogue/EPI_Volo.ann",
    "Game/Scripts/anubis/node/Act3/Lower/Jaheiras House/LOW_JaheirasHouse_Fig.ann",
    "Game/Scripts/anubis/node/Act1/Goblin/GOB_DrowCommander/Raiders/GOB_RaiderChieftain.ann",
    "Game/Scripts/anubis/node/Act3/Wyrm/WyrmsCrossing/WYR_SkeletalDragon.ann",
    "Game/Scripts/anubis/node/Act1/Plains/PLA_ZhentDungeon_Zhent07.ann",
    "Gustav/Mods/GustavDev/Scripts/anubis/node/Act0/TUT_BackupCambion.ann",
    "Game/Scripts/anubis/node/Act2/Moonrise/Docks/MOO_DockTadpoles.ann",
    "Game/Scripts/anubis/node/Act3/Wyrm/Posthouse/WYR_Posthouse_BroadsheetSeller.ann",
    "Game/Scripts/anubis/node/Act3b/LOW/LOW_SteelWatchFoundry/LOW_SteelWatchFoundry_GondianWorking.ann",
    "Game/Scripts/anubis/node/Act1/DEN/DEN_Apprentice/DEN_DruidLeader.ann",
    "Game/Scripts/anubis/node/Act3/Lower/Abandoned Cistern/LOW_Boo.ann",
    "Game/Scripts/anubis/node/Act2/Moonrise/MOO_Assault/MOO_Assault_CombatReadyIdle.ann",
    "Game/Scripts/anubis/node/Act1/DEN/DEN_Apprentice/DEN_PetBird.ann",
    "Game/Scripts/anubis/node/Act1/DEN/DEN_DruidAttack/DEN_DruidAttack_General.ann",
    "Game/Scripts/anubis/node/Act2/Moonrise/MOO_Jailbreak_Warden.ann",
    "Game/Scripts/anubis/node/Act1/Goblin/GOB_SecludedSpot_Goblin.ann",
    "Game/Scripts/anubis/node/Act3/Lower/LOW_FishAndGrime_Sailor_01.ann",
    "Game/Scripts/anubis/node/Act3/Lower/Oskars Beloved/LOW_OskarsBeloved_CookStaff.ann",
    "Gustav/Mods/GustavDev/Scripts/anubis/node/Act3/Wyrm/RefugeeCamp/WYR_RefugeeCamp_Refugee_14.ann",
    "Gustav/Mods/GustavDev/Scripts/anubis/node/Act3/Wyrm/RefugeeCamp/WYR_RefugeeCamp_Refugee_14_Patch6.ann",
    "Gustav/Mods/GustavDev/Scripts/anubis/node/Act3/Wyrm/RefugeeCamp/WYR_RefugeeCamp_Refugee_15.ann",
    "Gustav/Mods/GustavDev/Scripts/anubis/node/Act3/Wyrm/WYR_GurCamp_GurHunter_004.ann",
    "Gustav/Mods/GustavDev/Scripts/anubis/node/Act3/Lower/Counting House/LOW_CountingHouse_DockWatchers.ann",
    "Game/Scripts/anubis/node/Act3/Wyrm/WyrmRock/WYR_WyrmRock_MessHallBodyguard_009.ann",
    "Game/Scripts/anubis/node/Act3/Wyrm/WyrmRock/WYR_WyrmRock_AudienceHall_Banite_005.ann",
    "Game/Scripts/anubis/node/Act1/DEN/DEN_Apprentice/DEN_WoundedBird.ann",
    "Game/Scripts/anubis/node/Act3/Wyrm/SharessCaress/WYR_GithKnight.ann",
    "Game/Scripts/anubis/node/Act1/Goblin/GOB_Volo.ann",
    "Game/Scripts/anubis/node/Act2/Moonrise/MOO_Jailbreak_Prisoner.ann",
    "Game/Scripts/anubis/node/Act3/Lower/Abandoned Cistern/LOW_Jaheira_MinscKnockedOut.ann",
    "Game/Scripts/anubis/node/Act1/DEN/DEN_Tiefling_010.ann",
    "Game/Scripts/anubis/node/Act1/DEN/DEN_TieflingRefugee_001.ann",
    "Game/Scripts/anubis/node/Act1/DEN/GLO_IrritatedTiefling.ann",
    "Game/Scripts/anubis/node/Act1/CAMP/CAMP_Minthara.ann",
    "Game/Scripts/anubis/node/Act2/Haven/Prodigy's Lament/HAV_ProdigyBrother.ann",
    "Gustav/Mods/GustavDev/Scripts/anubis/node/Act3/End/Epilogue/EPI_Tara.ann",
    "Game/Scripts/anubis/node/Act3/Lower/Guildhall Entrance/LOW_GuildhallEntrance_Guard000_GuardADs.ann",
    "Game/Scripts/anubis/node/Act3/Lower/The Lodge/LOW_TheLodge_Omeluum.ann",
    "Game/Scripts/anubis/node/Act3/Lower/Kurwin Coffin/LOW_KurwinCoffin_BereavedMother.ann",
    "Game/Scripts/anubis/node/Act3/Lower/SteelWatchStreets/LOW_SWS_BasiliskGate_Criminal.ann",
    "Shared/Mods/Shared/Scripts/anubis/node/DefaultCombat.ann",
    "Game/Scripts/anubis/node/Act1/DEN/DEN_AttackOnDen/DEN_AttackOnDen_VictoryStates.ann",
    "Game/Scripts/anubis/node/Act1/DEN/DEN_TieflingGuard_004.ann",
    "Game/Scripts/anubis/node/Act3/Wyrm/Windmill/WYR_Windmill_Civilian1.ann",
    "Game/Scripts/anubis/node/Act1/Goblin/GOB_Festivities_GoblinKid.ann",
    "Game/Scripts/anubis/node/Act2/Haven/Lone Lover/HAV_YoungLover_01.ann",
    "Game/Scripts/anubis/node/Act3/Lower/Oskars Beloved/LOW_OskarsBeloved_Civilian.ann",
    "Gustav/Mods/GustavDev/Scripts/anubis/node/Act3/Lower/Sorcerous Sundries/LOW_SorcerousSundries_Civilian.ann",
    "Gustav/Mods/GustavDev/Scripts/anubis/node/Act1b/CRE/Gith/CRE_MageHandKids_WatchGremishkaFight.ann",
    "Gustav/Mods/GustavDev/Scripts/anubis/node/Act1b/CRE/Gith/CRE_ChainOfCommand_SecurityOfficer.ann",
    "Game/Scripts/anubis/node/Act1/Goblin/GOB_DrowCommander/GOB_DrowCommander.ann",
    "Game/Scripts/anubis/node/ORI/ORI_Gale.ann",
    "Game/Scripts/anubis/node/ORI/ORI_Gale_Act3.ann",
    "Game/Scripts/anubis/node/Act1/DEN/DEN_GruntingKid.ann",
    "Game/Scripts/anubis/node/Act1/DEN/DEN_TieflingKid_004.ann",
    "Game/Scripts/anubis/node/Act1/DEN/DEN_Thieflings/DEN_TieflingRefugee_Pickpocket.ann",
    "Game/Scripts/anubis/node/Act1/DEN/DEN_Thieflings/DEN_TieflingRefugee_PickpocketTrader.ann",
    "Game/Scripts/anubis/node/Act1/Goblin/GOB_GoblinPriestOgre.ann",
    "Gustav/Mods/GustavDev/Scripts/anubis/node/LOW/ElfsongTavern/LOW_Elfsong_ExteriorWaiter.ann",
    "Game/Scripts/anubis/node/Act3/Lower/ElfsongTavern/LOW_Elfsong_Waiter.ann",
    "Game/Scripts/anubis/node/Act1/Goblin/GOB_DrowCommander/Raiders/GOB_WarchiefBrave.ann",
    "Gustav/Mods/GustavDev/Scripts/anubis/node/Act3/Lower/SerialKiller/WineFestival/LOW_SerialKiller_WineFestivalCivilian.ann",
    "Game/Scripts/anubis/node/Act3/Lower City/LOW_EastwayWizards_Wizard2.ann",
    "Game/Scripts/anubis/node/Act2/Shadowland/SCL_DriderCaravan_OffDuty.ann",
    "Game/Scripts/anubis/node/Act2/Haven/HAV_GhoulAttackStates.ann",
    "Game/Scripts/anubis/node/Act1/Swamp/HAG_Hag.ann",
    "Gustav/Mods/GustavDev/Scripts/anubis/node/Act3/End/Epilogue/EPI_Gale.ann",
    "Gustav/Mods/GustavDev/Scripts/anubis/node/Act3/End/Epilogue/EPI_Astarion.ann",
    "Game/Scripts/anubis/node/Act2/Haven/Haven Outcasts/HAV_HavenOutcasts_BarricadeGuards.ann",
    "Game/Scripts/anubis/node/Act1/DEN/DEN_RobbedAdventurer.ann",
    "Gustav/Mods/GustavDev/Scripts/anubis/node/Act3/End/Epilogue/EPI_Minthara.ann",
};
static_assert(sizeof extractedPaths / sizeof *extractedPaths == sizeof Fixes::files / sizeof *Fixes::files,
    "one extracted path per table entry");
}

int main(int argc, char **argv) {
    CHECK(Fixes::ScriptCandidate("@Public/Shared/Scripts/thoth/helpers/CommonConditions.khn") ==
          "thoth/helpers/CommonConditions.khn", "path chunk");
    CHECK(!Fixes::ScriptCandidate("@Mods\\Shared\\Scripts\\thoth/helpers/CommonConditionsDev.khn").empty(), "backslash before the suffix");
    CHECK(!Fixes::ScriptCandidate("@Scripts/thoth/generateConditionString.khn").empty(), "preprocessor");
    CHECK(Fixes::ScriptCandidate("Scripts/thoth/generateConditionString.khn").empty(), "a chunk without '@' is source text");
    CHECK(Fixes::ScriptCandidate("@helpers/MyCommonConditions.khn").empty(), "suffix of another name");
    CHECK(Fixes::ScriptCandidate("@other/CommonConditions.khn").empty(), "same file name in another folder");
    CHECK(Fixes::ScriptCandidate("@thoth/helpers/CommonConditions.khn.bak").empty(), "other extension");
    CHECK(Fixes::ScriptCandidate("@Mods/GustavDev/Scripts/anubis/node/GLO/GLO_Elminster.ann") == "GLO_Elminster.ann", "behaviour named by file");
    CHECK(Fixes::ScriptCandidate("@anubis/node/GLO/MY_GLO_Elminster.ann").empty(), "suffix of another behaviour's name");
    CHECK(Fixes::ScriptCandidate(nullptr).empty(), "null chunk name");
    CHECK(Fixes::Candidate(Kind::Script, "Public/Gustav/AI/Archetypes/act3_WYR_Gortash_ranged.txt").empty(), "data is not a script");
    CHECK(!Fixes::Candidate(Kind::Data, "Public/Gustav/AI/Archetypes/act3_WYR_Gortash_ranged.txt").empty(), "archetype path");
    CHECK(Fixes::Candidate(Kind::Data, "Public/Gustav/Stats/act3_WYR_Gortash_ranged.txt").empty(), "same file name outside AI/Archetypes");

    // Unrelated chunks reach lua_load with BG3's own reader untouched.
    Pieces condition{{"return Tagged('X')"}};
    int skips = 0;
    Fixes::Result reason = Fixes::Result::Patched;
    auto record = [&](std::string_view, Fixes::Result result) { ++skips; reason = result; };
    Fixes::LoadFixed(fakeLoad, nullptr, readPieces, &condition, "=condition", "t", record);
    CHECK(loaded.reader == readPieces && loaded.data == &condition, "unrelated chunk keeps its reader");
    CHECK(skips == 0, "unrelated chunk is not reported");

    // A named script with other contents (a mod's) loads byte for byte, reported.
    const std::string modded = "function CanUseWeaponActions()\r\n    return not Tagged('AI_BLOCKWEAPONACTIONS') | Player()\r\nend\r\n";
    Pieces moddedPieces = split(modded, 4);
    Fixes::LoadFixed(fakeLoad, nullptr, readPieces, &moddedPieces, "@Mods/X/Scripts/thoth/helpers/CommonConditions.khn", "t", record);
    CHECK(loaded.bytes == modded, "unknown contents load unchanged");
    CHECK(skips == 1 && reason == Fixes::Result::Unknown, "unknown contents are reported as Unknown");

    // Data patching leaves unrelated and unknown files alone.
    std::string other = "MODIFIER_HIT_CHANCE_STUPIDITY 1.0\r\n";
    skips = 0;
    Fixes::PatchData("Public/Gustav/AI/Archetypes/melee.txt", other.data(), other.size(), copyOver, record);
    CHECK(skips == 0 && other == "MODIFIER_HIT_CHANCE_STUPIDITY 1.0\r\n", "unrelated archetype untouched");
    Fixes::PatchData("Public/Gustav/AI/Archetypes/act3_WYR_Gortash_ranged.txt", other.data(), other.size(), copyOver, record);
    CHECK(skips == 1 && reason == Fixes::Result::Unknown && other == "MODIFIER_HIT_CHANCE_STUPIDITY 1.0\r\n",
        "unknown archetype untouched and reported");

    for (const Fixes::File &file : Fixes::files)
        for (size_t i = 0; i < file.count; ++i) {
            const Fixes::Edit &edit = file.edits[i];
            CHECK(edit.from != edit.to && !edit.from.empty(), "edit %zu of %.*s changes something", i,
                int(file.path.size()), file.path.data());
            CHECK(file.kind == Kind::Script || edit.from.size() == edit.to.size(),
                "data edit %zu of %.*s keeps the length", i, int(file.path.size()), file.path.data());
        }

    struct stat info;
    const char *root = argc > 1 ? argv[1] : nullptr;
    if (!root || stat(root, &info) != 0) {
        std::printf("Script fixes: matching, pass-through and data patching passed; no extracted files%s%s, table check skipped.\n",
            root ? " at " : "", root ? root : "");
        return failures ? 1 : 0;
    }
    size_t index = 0;
    for (const Fixes::File &file : Fixes::files) {
        const std::string relative = extractedPaths[index++];
        const std::string path = std::string(root) + "/" + relative;
        std::ifstream stream(path, std::ios::binary);
        CHECK(stream.good(), "missing %s", path.c_str());
        if (!stream.good()) continue;
        std::stringstream contents;
        contents << stream.rdbuf();
        const std::string source = contents.str();
        CHECK(Fixes::Sha256(source) == file.sha256, "%s: hash %s", path.c_str(), Fixes::Sha256(source).c_str());
        std::string expected = source;
        CHECK(Fixes::ApplyEdits(file, expected), "%s: every edit matches as often as it should", path.c_str());
        CHECK(expected != source, "%s: edits change it", path.c_str());
        skips = 0;
        if (file.kind == Kind::Script) {
            // Through the hook path, streamed in pieces, as BG3 would load it.
            Pieces pieces = split(source, 3);
            const std::string chunk = "@Public/" + relative;
            Fixes::LoadFixed(fakeLoad, nullptr, readPieces, &pieces, chunk.c_str(), "t", record);
            CHECK(skips == 0, "%s was not patched", path.c_str());
            CHECK(loaded.bytes == expected, "%s: patched bytes", path.c_str());
            CHECK(loaded.chunk == chunk.c_str(), "%s keeps its chunk name", path.c_str());
        } else {
            // In place, then again on the already patched shared copy.
            std::string buffer = source;
            const std::string name = "Public/" + relative;
            Fixes::PatchData(name, buffer.data(), buffer.size(), copyOver, record);
            CHECK(skips == 0 && buffer == expected, "%s: patched in place", path.c_str());
            Fixes::PatchData(name, buffer.data(), buffer.size(), copyOver, record);
            CHECK(skips == 0 && buffer == expected, "%s: a second read is left as patched, unreported", path.c_str());
            Fixes::PatchData(name, buffer.data(), buffer.size(),
                [](char *, const char *, size_t) { return false; }, record);
            CHECK(skips == 0, "%s: already patched needs no write", path.c_str());
            std::string fresh = source;
            Fixes::PatchData(name, fresh.data(), fresh.size(), [](char *, const char *, size_t) { return false; }, record);
            CHECK(skips == 1 && reason == Fixes::Result::NotWritable && fresh == source,
                "%s: unwritable memory is reported and left", path.c_str());
        }
    }
    std::printf("Script fixes: matching, pass-through, data patching and %zu shipped files passed.\n", index);
    return failures ? 1 : 0;
}

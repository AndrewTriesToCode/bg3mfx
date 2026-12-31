#include "features/reduce-dialog-pop-in/ReduceDialogPopIn.h"
#include "common/native/SupportedBuild.h"
#include "common/native/CodePatch.h"
#include <cstdio>

// Checks which characters' textures are kept, which tiles those are, and that
// all are looked at in turn. Synthetic, CPU only.
using namespace ReduceDialogPopIn;

int main() {
    int failures = 0;
    auto check = [&](bool ok, const char *what) { if (!ok) { std::printf("Failed: %s\n", what); ++failures; } };
    // 1024x1024 with 128-pixel tiles, 4 levels: 64, 16, 4 and 1 tiles in 3 layers.
    auto texture = [](uint32_t x) { return Texture{0, x, 0, 1024, 1024, 4, 3, 128, 128}; };
    check(texture(0).cost(0) == 255 && texture(0).cost(1) == 63 && texture(0).cost(9) == 3, "tiles of a texture");
    const Texture odd{1, 100, 130, 100, 1, 2, 1, 128, 128};
    check(odd.columns(0) == std::make_pair(0u, 2u) && odd.rows(0) == std::make_pair(1u, 2u) && odd.rows(1) == std::make_pair(0u, 1u), "tiles partly covered");
    check(!Texture{0, 0, 0, 0, 1, 1, 1, 128, 128}.valid() && texture(0).valid(), "an unusable texture");

    const std::vector<Character> all = {
        {1, false, 9, {texture(0)}}, {2, false, 4, {texture(1024)}}, {3, true, 0, {texture(2048)}}, {4, true, 0, {texture(3072)}}};
    using Choices = std::vector<Choice>;
    check(Choose(all, 5000, 0, {}) == Choices{{3, 0}, {4, 0}, {2, 0}, {1, 0}}, "party, then nearest");
    check(Choose(all, 700, 0, {}) == Choices{{3, 0}, {4, 0}, {2, 1}, {1, 1}}, "others less sharp when there is less room");
    check(Choose(all, 320, 0, {}) == Choices{{3, 0}, {4, 1}}, "the whole party before one is sharp");
    check(Choose(all, 100, 0, {}) == Choices{{3, 1}}, "a party that does not fit");
    check(Choose(all, 5000, 1, {})[0].first == 1 && Choose({}, 100, 0, {}).empty(), "the sharpest level in use");
    const std::vector<Character> close = {{1, false, 10, {texture(0)}}, {2, false, 9, {texture(1024)}}};
    check(Choose(close, 255, 0, {}) == Choices{{2, 0}} && Choose(close, 255, 0, {{1, 0}}) == Choices{{1, 0}}, "the one kept before stays");

    const TileList list = Tiles(all, {{3, 0}, {2, 1}, {99, 0}});
    const std::vector<Tile> &tiles = list.tiles;
    check(tiles.size() == 85 + 21 && tiles[0].level == 3 && tiles[84].level == 0 && tiles[105].level == 1, "each chosen tile, least sharp first");
    check(Tiles(std::vector<Character>{{1, true, 0, {texture(0), texture(0)}}}, {{1, 0}}).tiles.size() == 85, "a shared tile once");

    const TileList together = Tiles({{1, true, 0, {texture(0)}}, {2, true, 0, {texture(1024)}}, {3, false, 1, {texture(2048)}}}, {{1, 0}, {2, 0}, {3, 0}});
    check(together.tiles.size() == 3 * 85 && together.tiles[41].level == 1 && together.tiles[42].level == 0 && together.tiles[169].level == 0 &&
        together.tiles[170].level == 3, "the party sharpens together, before the others");

    Rotation rotation;
    std::vector<int> looked(106), asked(106);
    std::set<size_t> loaded;
    auto index = [&](const Tile &tile) { for (size_t i = 0; i < tiles.size(); ++i) if (tiles[i].x == tile.x && tiles[i].y == tile.y && tiles[i].level == tile.level) return i; return size_t(0); };
    auto frame = [&](size_t touch, size_t first, bool load, bool works) {
        rotation.frame(touch, first, load, [&](const Tile &tile) { ++looked[index(tile)]; return loaded.count(index(tile)) != 0; },
            [&](const Tile &tile) { ++asked[index(tile)]; if (works) loaded.insert(index(tile)); });
    };
    frame(10, 50, true, true);
    check(looked == std::vector<int>(106) && !rotation.missing(), "an empty list");
    rotation.set(list);
    for (int i = 0; i < 3; ++i) frame(10, 50, false, true);
    check(rotation.missing() == 106 && asked == std::vector<int>(106), "nothing is asked for while loading is held");
    frame(10, 50, true, false);
    check(asked[0] == 1 && asked[Rotation::Asking - 1] == 1 && asked[Rotation::Asking] == 0, "a few at a time, in order");
    for (int i = 0; i < Rotation::Patience; ++i) frame(10, 50, true, false);
    check(asked[Rotation::Asking] == 1, "one that never loads does not hold up the rest");
    for (int i = 0; i < 40; ++i) frame(10, 50, true, true);
    check(!rotation.missing() && loaded.size() == 106, "all are loaded");
    looked.assign(106, 0);
    for (int i = 0; i < 11; ++i) frame(10, 50, true, true);
    bool every = true;
    for (int count : looked) every = every && count >= 1 && count <= 2;
    check(every, "every loaded tile is looked at in turn");
    const std::vector<int> before = asked;
    loaded.erase(40);
    for (int i = 0; i < 13; ++i) frame(10, 50, true, true);
    check(loaded.count(40) && asked[40] == before[40] + 1, "a dropped tile is asked for again");
    rotation.set(Tiles(all, {{2, 1}, {3, 0}}));
    for (int i = 0; i < 20; ++i) frame(0, 50, true, true);
    check(!rotation.missing() && rotation.size() == 106, "tiles that move in the list keep their state");
    loaded.erase(40);
    for (int i = 0; i < 12; ++i) frame(10, 0, false, true);
    check(rotation.missing() == 1, "a tile dropped before the list changes");
    rotation.set(Tiles(all, {{3, 0}}));
    const int askedBefore = asked[40];
    frame(0, 0, true, true);
    frame(0, 0, true, true);
    check(!rotation.missing() && asked[40] == askedBefore + 1, "a missing tile is still asked for after it moves");
    Rotation stuck;
    int tries = 0;
    auto wait = [&](int frames) { for (int i = 0; i < frames; ++i) stuck.frame(10, 200, true, [](const Tile &) { return false; }, [&](const Tile &) { ++tries; }); };
    stuck.set(list);
    wait(2 * Rotation::Turns * Rotation::Patience + 10);
    check(!stuck.missing() && tries == int(tiles.size()) * Rotation::Turns * Rotation::Patience, "tiles that never come are left out");
    stuck.set(Tiles(all, {{3, 0}}));
    wait(20);
    check(!stuck.missing(), "and stay out when the list changes");
    rotation.set({});
    frame(10, 50, true, true);
    check(!rotation.size() && !rotation.missing(), "a list that empties");
    for (const BG3MFXBuild::Build *build : BG3MFXBuild::Builds) {
        const auto &sites = build->ReduceDialogPopIn;
        check(BG3MFXRelocatable(sites.UpdateVisualFirst) && BG3MFXRelocatable(sites.UpdateSystemFirst) && BG3MFXRelocatable(sites.TextureLevelFirst), build->Version);
        for (const auto &function : sites.Functions) check(function.address && function.first, build->Version);
    }
    if (!failures) std::printf("Reduce dialog pop-in: choice, tiles and rotation passed.\n");
    return failures ? 1 : 0;
}

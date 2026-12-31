#pragma once
// Which characters' textures reduce-dialog-pop-in keeps loaded, and in what
// order it asks for their tiles. No BG3 state, so the test can run it.
#include <algorithm>
#include <cstddef>
#include <cstdint>
#include <deque>
#include <map>
#include <set>
#include <tuple>
#include <unordered_map>
#include <unordered_set>
#include <utility>
#include <vector>

namespace ReduceDialogPopIn {
// One tile of a streamed texture, as Granite numbers them: a tile set, and a
// column, row and level (0 is the sharpest) in it.
struct Tile {
    uint32_t tileset, x, y, level;
};
// A texture's place in its tile set, in level 0 pixels, and the tiles' size.
struct Texture {
    uint32_t tileset, x, y, width, height, levels, layers, tileWidth, tileHeight;
    bool valid() const { return width && height && levels && levels <= 16 && layers && layers <= 4 && tileWidth && tileHeight; }
    std::pair<uint32_t, uint32_t> columns(uint32_t level) const { return range(x, width, tileWidth, level); }
    std::pair<uint32_t, uint32_t> rows(uint32_t level) const { return range(y, height, tileHeight, level); }
    // Cache tiles at `first` and every less sharp level: each layer has its own.
    uint64_t cost(uint32_t first) const {
        uint64_t total = 0;
        for (uint32_t level = std::min(first, levels - 1); level < levels; ++level)
            total += uint64_t(columns(level).second - columns(level).first) * (rows(level).second - rows(level).first);
        return total * layers;
    }

private:
    // As Granite's GetTextureTiles: from the first tile up to, not including, the second.
    static std::pair<uint32_t, uint32_t> range(uint32_t start, uint32_t size, uint32_t tile, uint32_t level) {
        const uint32_t from = start >> level;
        return {from / tile, (from + std::max(size >> level, 1u) + tile - 1) / tile};
    }
};
struct Character {
    uint64_t entity;
    bool party;
    float distance;  // squared, to the nearest party member
    std::vector<Texture> textures;
};
struct Choice {
    uint64_t entity;
    uint32_t first;  // the sharpest level kept
    bool operator==(const Choice &other) const { return entity == other.entity && first == other.first; }
};

// Whom to keep within `budget` cache tiles. The whole party comes first, one
// level below `sharpest`, so that none is left out for another; then each of
// them at `sharpest` while that fits; then others from the nearest, sharp or
// else one level lower. The first who does not fit ends the list, so a farther
// character is never kept instead. One in `kept` counts as a little nearer, so
// that two at the same distance do not take turns.
inline std::vector<Choice> Choose(const std::vector<Character> &characters, uint64_t budget, uint32_t sharpest,
    const std::vector<Choice> &kept) {
    std::unordered_set<uint64_t> before;
    for (const Choice &choice : kept) before.insert(choice.entity);
    std::vector<const Character *> order;
    for (const Character &character : characters) order.push_back(&character);
    auto distance = [&](const Character *character) { return character->distance * (before.count(character->entity) ? 0.64f : 1.0f); };
    std::sort(order.begin(), order.end(), [&](const Character *a, const Character *b) {
        if (a->party != b->party) return a->party;
        const float x = a->party ? 0 : distance(a), y = b->party ? 0 : distance(b);
        return x != y ? x < y : a->entity < b->entity;
    });
    auto cost = [](const Character *character, uint32_t first) {
        uint64_t total = 0;
        for (const Texture &texture : character->textures) total += texture.cost(first);
        return total;
    };
    std::vector<Choice> result;
    uint64_t used = 0;
    size_t next = 0;
    for (; next < order.size() && order[next]->party; ++next) {
        const uint64_t tiles = cost(order[next], sharpest + 1);
        if (used + tiles > budget) return result;
        used += tiles;
        result.push_back({order[next]->entity, sharpest + 1});
    }
    for (size_t i = 0; i < next; ++i) {
        const uint64_t more = cost(order[i], sharpest) - cost(order[i], sharpest + 1);
        if (used + more > budget) return result;
        used += more;
        result[i].first = sharpest;
    }
    for (; next < order.size(); ++next) {
        uint32_t first = sharpest;
        if (used + cost(order[next], first) > budget) ++first;
        const uint64_t tiles = cost(order[next], first);
        if (used + tiles > budget) return result;
        used += tiles;
        result.push_back({order[next]->entity, first});
    }
    return result;
}

// The chosen textures' tiles, in runs of one level of one texture: the party
// first and then the others in the order chosen. The least sharp levels come
// first, of the whole party and then of each other character, so that they
// sharpen together. A shared texture counts once.
struct Run {
    std::tuple<uint32_t, uint32_t, uint32_t, uint32_t> key;  // tile set, x, y, level
    size_t start, count;
};
struct TileList {
    std::vector<Tile> tiles;
    std::vector<Run> runs;
};
inline TileList Tiles(const std::vector<Character> &characters, const std::vector<Choice> &choices) {
    std::unordered_map<uint64_t, const Character *> byEntity;
    for (const Character &character : characters) byEntity[character.entity] = &character;
    TileList result;
    std::set<decltype(Run::key)> seen;
    std::vector<std::vector<std::pair<const Texture *, uint32_t>>> groups(1);  // each texture with its sharpest level
    for (const Choice &choice : choices) {
        const auto found = byEntity.find(choice.entity);
        if (found == byEntity.end()) continue;
        if (!found->second->party) groups.emplace_back();
        for (const Texture &texture : found->second->textures)
            (found->second->party ? groups.front() : groups.back()).push_back({&texture, std::min(choice.first, texture.levels - 1)});
    }
    for (const auto &group : groups)
        for (uint32_t level = 16; level-- > 0;)
            for (const auto &[wanted, first] : group) {
                const Texture &texture = *wanted;
                if (level >= texture.levels || level < first) continue;
                const auto key = std::make_tuple(texture.tileset, texture.x, texture.y, level);
                if (!seen.insert(key).second) continue;
                const size_t start = result.tiles.size();
                const auto columns = texture.columns(level), rows = texture.rows(level);
                for (uint32_t y = rows.first; y < rows.second; ++y)
                    for (uint32_t x = columns.first; x < columns.second; ++x) result.tiles.push_back({texture.tileset, x, y, level});
                result.runs.push_back({key, start, result.tiles.size() - start});
            }
    return result;
}

// Goes round the tiles. Granite drops the tiles unused for longest and forgets
// a request that it cannot serve at once, so a loaded tile only has to be
// looked at now and then, and a missing one asked for until it is there.
class Rotation {
public:
    static constexpr size_t Asking = 80;      // tiles asked for at a time
    static constexpr int Patience = 120;      // times asked before another gets its turn
    static constexpr int Turns = 3;           // before a tile that never comes is left out
    // Runs that were in the list before keep their state; new ones are looked
    // at first.
    void set(TileList list) {
        std::map<decltype(Run::key), const Run *> before;
        for (const Run &run : list_.runs) before[run.key] = &run;
        std::set<decltype(Run::key)> stillFresh;
        for (const size_t run : fresh_) stillFresh.insert(list_.runs[run].key);
        std::map<size_t, size_t> moved;  // old start to new
        std::deque<size_t> fresh;
        for (size_t i = 0; i < list.runs.size(); ++i) {
            const auto old = before.find(list.runs[i].key);
            if (old != before.end()) moved[old->second->start] = list.runs[i].start;
            if (old == before.end() || stillFresh.count(list.runs[i].key)) fresh.push_back(i);
        }
        std::vector<bool> waiting(list.tiles.size());
        auto move = [&](std::deque<Missing> &entries) {
            std::deque<Missing> kept;
            for (const Missing &entry : entries) {
                const auto run = std::upper_bound(list_.runs.begin(), list_.runs.end(), entry.index,
                    [](size_t index, const Run &other) { return index < other.start; }) - 1;
                const auto to = moved.find(run->start);
                if (to == moved.end()) continue;
                const size_t index = to->second + entry.index - run->start;
                waiting[index] = true;
                kept.push_back({index, entry.frames, entry.turns});
            }
            entries = std::move(kept);
        };
        move(missing_);
        move(leftOut_);
        list_ = std::move(list);
        waiting_ = std::move(waiting);
        fresh_ = std::move(fresh);
        freshTile_ = 0;
        if (next_ >= list_.tiles.size()) next_ = 0;
    }
    // Looks at up to `first` new tiles, and at `touch` others. resident(tile)
    // says whether it is loaded, and marks it as used; ask(tile) asks for it
    // and is called only when `load`.
    template <typename Resident, typename Ask> void frame(size_t touch, size_t first, bool load, Resident resident, Ask ask) {
        auto look = [&](size_t index) {
            if (waiting_[index] || resident(list_.tiles[index])) return;
            waiting_[index] = true;
            missing_.push_back({index, 0, 0});
        };
        for (size_t i = 0; i < first && !fresh_.empty(); ++i) {
            const Run &run = list_.runs[fresh_.front()];
            if (freshTile_ < run.count) look(run.start + freshTile_++);
            if (freshTile_ >= run.count) {
                fresh_.pop_front();
                freshTile_ = 0;
            }
        }
        for (size_t i = 0, count = std::min(touch, list_.tiles.size()); i < count; ++i) {
            look(next_);
            next_ = (next_ + 1) % list_.tiles.size();
        }
        for (size_t i = 0, position = 0, end = std::min(Asking, missing_.size()); i < end; ++i) {
            const Missing entry = missing_[position];
            const Tile &tile = list_.tiles[entry.index];
            if (resident(tile)) {
                waiting_[entry.index] = false;
                missing_.erase(missing_.begin() + position);
                continue;
            }
            if (load) {
                ask(tile);
                if (++missing_[position].frames >= Patience) {
                    missing_.erase(missing_.begin() + position);
                    (entry.turns + 1 < Turns ? missing_ : leftOut_).push_back({entry.index, 0, entry.turns + 1});
                    continue;
                }
            }
            ++position;
        }
    }
    size_t size() const { return list_.tiles.size(); }
    size_t missing() const { return missing_.size(); }

private:
    struct Missing { size_t index; int frames, turns; };
    TileList list_;
    std::vector<bool> waiting_;
    std::deque<Missing> missing_, leftOut_;
    std::deque<size_t> fresh_;  // runs not looked at yet
    size_t freshTile_ = 0, next_ = 0;
};
}

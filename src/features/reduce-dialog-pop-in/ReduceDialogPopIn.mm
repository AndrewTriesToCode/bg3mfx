#include "common/native/CodePatch.h"
#include "common/native/SupportedBuild.h"
#include "common/Feature.h"
#include "features/reduce-dialog-pop-in/ReduceDialogPopIn.h"
#import <Foundation/Foundation.h>
#include <atomic>
#include <cmath>
#include <optional>
#include <os/lock.h>
#include <time.h>

// Keeps the sharpest textures of the party and of characters near it in BG3's
// streamed texture cache. BG3's game thread updates each character's visual:
// there, the textures are read and noted as tile numbers. Once a
// frame, a worker thread updates texture streaming: there, a few of those tiles
// are looked at or asked for. BG3's other textures of these characters are
// ordinary ones, whose level it chooses by distance: there, the sharpest is
// chosen. No pointer into BG3 is used from one frame to the next,
// except Granite's own context, which lasts as long as the game.
static const BG3MFXBuild::Build::ReduceDialogPopInSites &Native() { return BG3MFXBuild::Active().ReduceDialogPopIn; }

namespace {
namespace Layout = BG3MFXBuild::ReduceDialogPopIn::Layout;
using ReduceDialogPopIn::Texture;
using ReduceDialogPopIn::Tile;

template <typename T> T &Field(const void *object, size_t offset) {
    return *reinterpret_cast<T *>(reinterpret_cast<uintptr_t>(object) + offset);
}
template <typename Result, typename... Arguments> Result Call(uintptr_t function, Arguments... arguments) {
    return reinterpret_cast<Result (*)(Arguments...)>(function)(arguments...);
}
template <typename Result, typename... Arguments> Result Virtual(void *object, size_t slot, Arguments... arguments) {
    return Call<Result>(Field<uintptr_t>(Field<void *>(object, 0), slot), object, arguments...);
}

constexpr double SettleSeconds = 3;     // seen this long before anything is loaded for it, so not in a loading screen
constexpr double ForgetSeconds = 5;     // unseen this long before it is forgotten
constexpr double RescanSeconds = 2;     // between readings of a character's textures
constexpr double RechooseSeconds = 0.5;
constexpr double RoundSeconds = 4;      // to look at every tile once
constexpr size_t FirstTiles = 200, MostTiles = 400;  // a frame
constexpr uint32_t SpareSlots = 40;    // decoding slots left for what is on screen; there are 64 or 128
constexpr size_t OthersKept = 8;        // characters outside the party whose ordinary textures stay sharp
constexpr int LookupsPerScan = 2;       // Granite searches its textures by name, one by one

struct Seen {
    double first = 0, last = 0, scan = 0;
    bool party = false;
    float position[3] = {};
    // By texture resource; empty for one that is not streamed.
    std::unordered_map<uint32_t, std::optional<Texture>> textures;
    // The bounds of its visuals and their objects, only to be compared.
    std::vector<uintptr_t> bounds;
};
// Read by any thread without a lock.
struct Sharp {
    static constexpr size_t Slots = 8192, Most = Slots / 2;
    std::atomic<uintptr_t> slots[Slots] = {};
    size_t used = 0;
    static size_t start(uintptr_t bounds) { return bounds * 0x9e3779b97f4a7c15u >> 51; }
    void clear() {
        for (auto &slot : slots) slot.store(0, std::memory_order_relaxed);
        used = 0;
    }
    void add(uintptr_t bounds) {
        size_t slot = start(bounds);
        for (uintptr_t held; (held = slots[slot].load(std::memory_order_relaxed)); slot = (slot + 1) % Slots) if (held == bounds) return;
        if (used == Most) return;
        ++used;
        slots[slot].store(bounds, std::memory_order_relaxed);
    }
    bool has(uintptr_t bounds) const {
        for (size_t slot = start(bounds);; slot = (slot + 1) % Slots) {
            const uintptr_t held = slots[slot].load(std::memory_order_relaxed);
            if (held == bounds) return true;
            if (!held) return false;
        }
    }
};
struct State {
    intptr_t slide = 0;
    std::atomic<void *> manager{nullptr}, context{nullptr};
    std::atomic<uint32_t> frame{0};
    // The one in use is not written; the other one is next in use half a second later.
    Sharp sharp[2];
    std::atomic<uint32_t> sharpInUse{0};
    // Under `lock`: written by the game thread, read by the streaming update.
    os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
    std::unordered_map<uint64_t, Seen> characters;
    uint32_t changes = 0;               // of any character's textures
    // Game thread only.
    uint32_t scanned = 0;
    std::vector<uint32_t> ids;
    std::vector<uintptr_t> bounds;
    // Streaming update only: one a frame, on any worker thread.
    double last = 0, chosenAt = 0;
    uint32_t chosenChanges = 0;
    std::vector<ReduceDialogPopIn::Choice> choices;
    ReduceDialogPopIn::Rotation rotation;
};
State &state = *new State;
using UpdateVisual = void (*)(void *, void *, void *);
using UpdateSystem = void (*)(void *);
using TextureLevel = uint32_t (*)(const void *, const void *, float, float, float, uint8_t);
UpdateVisual originalUpdateVisual;
UpdateSystem originalUpdateSystem;
TextureLevel originalTextureLevel;

double now() { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) * 1e-9; }

struct Locked {
    Locked() { os_unfair_lock_lock(&state.lock); }
    ~Locked() { os_unfair_lock_unlock(&state.lock); }
};
// As Granite's own calls do around its tile functions.
struct GraniteLocked {
    void *context;
    explicit GraniteLocked(void *granite) : context(granite) {
        Field<uint8_t>(context, Layout::ContextBusy) = 1;
        Call<void>(Native().Enter + state.slide, &Field<char>(context, Layout::ContextLock));
    }
    ~GraniteLocked() {
        Field<uint8_t>(context, Layout::ContextBusy) = 0;
        Call<void>(Native().Leave + state.slide, &Field<char>(context, Layout::ContextLock));
    }
};

// The texture resources of a visual's own objects, as BG3's
// CollectVirtualTextureResourceIds lists them, and the bounds of both.
void collect(const void *visual, std::vector<uint32_t> &ids, std::vector<uintptr_t> &bounds) {
    bounds.push_back(reinterpret_cast<uintptr_t>(visual) + Layout::ObjectBounds);
    const auto *objects = Field<const char *>(visual, Layout::VisualObjects);
    const uint32_t count = Field<uint32_t>(visual, Layout::VisualObjectCount);
    for (uint32_t i = 0; objects && i < count; ++i) {
        const void *object = Field<const void *>(objects, i * Layout::ObjectStride);
        if (object) bounds.push_back(reinterpret_cast<uintptr_t>(object) + Layout::ObjectBounds);
        const void *material = object ? Field<const void *>(object, Layout::ObjectMaterial) : nullptr;
        if (!material || Field<uint8_t>(object, Layout::ObjectFlags) & Layout::ObjectSkip) continue;
        const auto *textures = Field<const char *>(material, Layout::MaterialTextures);
        const int32_t textureCount = Field<int32_t>(material, Layout::MaterialTextureCount);
        for (int32_t j = 0; textures && j < textureCount; ++j) {
            const uint32_t id = Field<uint32_t>(textures, j * Layout::TextureStride + Layout::TextureId);
            if (id != UINT32_MAX) ids.push_back(id);
        }
    }
}

// Where a texture resource is in its tile set. `done` is false while BG3 has
// not loaded the resource yet.
std::optional<Texture> locate(void *manager, uint32_t id, bool &done) {
    done = false;
    void *resources = Field<void *>(reinterpret_cast<void *>(Native().ResourceManager + state.slide), 0);
    void *bankVariable = reinterpret_cast<void *>(Native().ResourceBank + state.slide);
    if (!resources) return {};
    const int8_t bank = *Call<const int8_t *>(Field<uintptr_t>(bankVariable, 0), bankVariable);
    void *container = Field<void *>(resources, Layout::ResourceBanks + 8 * bank);
    if (!container) return {};
    const void *resource = Virtual<const void *>(&Field<char>(container, 8), Layout::GetResource, Layout::VirtualTexture, &id);
    if (!resource) return {};
    const uint8_t index = Field<uint8_t>(resource, Layout::ResourceTileSet);
    if (index & 0x80) {  // not in any tile set
        done = true;
        return {};
    }
    const uint32_t name = Field<uint32_t>(resource, Layout::ResourceName);
    if (name == UINT32_MAX) return {};
    struct View { const char *data; uint64_t length; };
    const View view = Call<View>(Native().GetString + state.slide, name);
    const uint32_t length = static_cast<uint32_t>(view.length);
    wchar_t wide[256];
    if (!view.data || !length || length >= 256) return {};
    for (uint32_t i = 0; i < length; ++i) {
        if (static_cast<unsigned char>(view.data[i]) > 127) return {};
        wide[i] = view.data[i];
    }
    wide[length] = 0;

    std::optional<Texture> result;
    void *lock = &Field<char>(manager, Layout::ManagerLock);
    Call<void>(Native().ReadLock + state.slide, lock);
    if (index < Field<int32_t>(manager, Layout::ManagerTileSetCount)) {
        void *tiles = Field<void *>(Field<void *>(manager, Layout::ManagerTileSets), index * Layout::TileSetStride);
        void *found = tiles ? Virtual<void *>(tiles, Layout::FindTexture, static_cast<const wchar_t *>(wide), 1u) : nullptr;
        if (found) {
            const uint32_t border = 2 * Field<uint32_t>(tiles, Layout::TileBorder);
            Texture texture;
            texture.tileset = Field<uint32_t>(tiles, Layout::TileSetId);
            texture.width = Virtual<uint32_t>(found, Layout::TextureWidth);
            texture.height = Virtual<uint32_t>(found, Layout::TextureHeight);
            texture.levels = Virtual<uint32_t>(found, Layout::TextureLevels);
            texture.x = Virtual<uint32_t>(found, Layout::TextureX);
            texture.y = Virtual<uint32_t>(found, Layout::TextureY);
            texture.layers = Field<uint32_t>(tiles, Layout::TileSetLayers);
            texture.tileWidth = Field<uint32_t>(tiles, Layout::TileWidth) - border;
            texture.tileHeight = Field<uint32_t>(tiles, Layout::TileHeight) - border;
            if (texture.valid()) {
                result = texture;
                state.context = Field<void *>(tiles, Layout::TileSetContext);
            }
        }
    }
    Call<void>(Native().ReadUnlock + state.slide, lock);
    done = true;
    return result;
}

void updateVisualHook(void *view, void *visual, void *requests) {
    originalUpdateVisual(view, visual, requests);
    void *manager = state.manager;
    if (!visual || !manager) return;
    void *character = Field<void *>(view, 0);
    const uint64_t entity = Field<uint64_t>(character, Layout::CharacterEntity);
    const float *transform = Call<const float *>(Native().GetTransform + state.slide, character);
    if (!transform) return;
    const bool party = Call<uint32_t>(Native().IsInParty + state.slide, entity, Field<void *>(character, Layout::CharacterWorld)) & 1;
    const double time = now();
    const uint32_t frame = state.frame;
    std::unordered_map<uint32_t, std::optional<Texture>> known;
    {
        Locked locked;
        Seen &seen = state.characters[entity];
        if (time - seen.last > ForgetSeconds) seen = Seen{};
        if (!seen.first) seen.first = time;
        seen.last = time;
        seen.party = party;
        for (int i = 0; i < 3; ++i) seen.position[i] = transform[Layout::TransformPosition / sizeof(float) + i];
        // One character a frame.
        if (time < seen.scan || state.scanned == frame) return;
        state.scanned = frame;
        known = seen.textures;
    }
    if (Virtual<uint32_t>(visual, 0) != Layout::VisualType) return;
    std::vector<uint32_t> &ids = state.ids;
    std::vector<uintptr_t> &bounds = state.bounds;
    ids.clear();
    bounds.clear();
    collect(visual, ids, bounds);
    const auto *attachments = Field<const char *>(visual, Layout::VisualAttachments);
    const uint32_t count = Field<uint32_t>(visual, Layout::VisualAttachmentCount);
    for (uint32_t i = 0; attachments && i < count; ++i) {
        const void *attachment = attachments + i * Layout::AttachmentStride;
        const void *attached = Field<const void *>(attachment, 0);
        if (attached && Field<uint32_t>(attachment, Layout::AttachmentUsed)) collect(attached, ids, bounds);
    }
    std::unordered_map<uint32_t, std::optional<Texture>> textures;
    int lookups = 0;
    bool complete = true, changed = false;
    for (const uint32_t id : ids) {
        if (textures.count(id)) continue;
        if (const auto found = known.find(id); found != known.end()) {
            textures.insert(*found);
            continue;
        }
        if (lookups == LookupsPerScan) {
            complete = false;
            continue;
        }
        bool done;
        const auto texture = locate(manager, id, done);
        if (!done) continue;
        if (texture) ++lookups;
        changed = changed || texture;
        textures.emplace(id, texture);
    }
    for (const auto &old : known) changed = changed || (old.second && !textures.count(old.first));
    Locked locked;
    Seen &seen = state.characters[entity];
    seen.scan = complete ? time + RescanSeconds : 0;
    seen.textures = std::move(textures);
    seen.bounds = bounds;
    if (changed) ++state.changes;
}

// The tile set, if it is still open and has this tile. Under Granite's lock.
void *tileSet(void *context, const Tile &tile) {
    if (tile.tileset >= Field<uint32_t>(context, Layout::ContextTileSetCount)) return nullptr;
    void *tiles = Field<void **>(context, Layout::ContextTileSets)[tile.tileset];
    return tiles && tile.level < Field<uint32_t>(tiles, Layout::TileSetLevels) &&
        tile.x < Field<uint32_t>(tiles, Layout::TileSetColumns + 4 * tile.level) &&
        tile.y < Field<uint32_t>(tiles, Layout::TileSetRows + 4 * tile.level) ? tiles : nullptr;
}

void choose(void *context, double time) {
    std::vector<ReduceDialogPopIn::Character> characters;
    uint32_t changes;
    {
        Locked locked;
        for (auto entry = state.characters.begin(); entry != state.characters.end();)
            entry = time - entry->second.last > ForgetSeconds ? state.characters.erase(entry) : std::next(entry);
        for (const auto &[entity, seen] : state.characters) {
            if (time - seen.first < SettleSeconds) continue;
            ReduceDialogPopIn::Character character{entity, seen.party, INFINITY, {}};
            for (const auto &[id, texture] : seen.textures) if (texture) character.textures.push_back(*texture);
            for (const auto &other : state.characters) {
                if (!other.second.party) continue;
                float distance = 0;
                for (int i = 0; i < 3; ++i) {
                    const float along = seen.position[i] - other.second.position[i];
                    distance += along * along;
                }
                character.distance = std::fmin(character.distance, distance);
            }
            // Nobody to be near, as in character creation.
            if (character.textures.empty() || !std::isfinite(character.distance)) continue;
            characters.push_back(std::move(character));
        }
        changes = state.changes;
    }
    uint64_t capacity = 0;
    if (!characters.empty()) {
        GraniteLocked locked(context);
        void *tiles = tileSet(context, {characters[0].textures[0].tileset, 0, 0, 0});
        const void *cache = tiles ? Field<const void *>(tiles, Layout::TileSetCaches) : nullptr;
        if (cache) capacity = Field<uint32_t>(cache, Layout::CacheCapacity);
    }
    const void *settings = Field<const void *>(reinterpret_cast<const void *>(Native().Settings + state.slide), 0);
    // The lowest Texture Quality never shows level 0.
    const uint32_t sharpest = settings && Field<uint8_t>(settings, Layout::SettingsTextureQuality) == 3 ? 1 : 0;
    auto choices = ReduceDialogPopIn::Choose(characters, capacity / 3, sharpest, state.choices);
    {
        const uint32_t next = 1 - state.sharpInUse;
        Sharp &sharp = state.sharp[next];
        sharp.clear();
        size_t others = 0;
        Locked locked;
        for (const auto &choice : choices) {
            const auto found = state.characters.find(choice.entity);
            if (found == state.characters.end() || (!found->second.party && ++others > OthersKept)) continue;
            for (const uintptr_t bounds : found->second.bounds) sharp.add(bounds);
        }
        state.sharpInUse = next;
    }
    if (choices == state.choices && changes == state.chosenChanges) return;
    state.rotation.set(ReduceDialogPopIn::Tiles(characters, choices));
    state.choices = std::move(choices);
    state.chosenChanges = changes;
}

void updateSystemHook(void *manager) {
    state.manager = manager;
    ++state.frame;
    void *context = state.context;
    if (context) {
        const double time = now(), passed = std::fmin(time - state.last, 0.1);
        state.last = time;
        if (time - state.chosenAt >= RechooseSeconds) {
            state.chosenAt = time;
            choose(context, time);
        }
        const size_t touch = std::min(MostTiles, size_t(std::ceil(state.rotation.size() * passed / RoundSeconds)));
        // Only with decoding slots to spare: what is on screen comes first.
        const bool load = Field<uint32_t>(context, Layout::ContextFreeSlots) >= SpareSlots;
        struct { uint32_t x, y, level; } local;
        auto with = [&](const Tile &tile, uintptr_t function, auto... arguments) {
            GraniteLocked locked(context);
            void *tiles = tileSet(context, tile);
            if (!tiles) return true;  // gone: nothing to ask for
            local = {tile.x, tile.y, tile.level};
            return (Call<uint32_t>(function + state.slide, tiles, static_cast<const void *>(&local), arguments...) & 1) != 0;
        };
        state.rotation.frame(touch, FirstTiles, load,
            [&](const Tile &tile) { return with(tile, Native().IsTileResident); },
            [&](const Tile &tile) { with(tile, Native().MakeTileResident, 1); });
    }
    originalUpdateSystem(manager);
}

// 0 is the sharpest; BG3 still limits what its textures take in all, and
// Texture Quality still applies.
uint32_t textureLevelHook(const void *bounds, const void *camera, float distance, float quality, float scale, uint8_t now) {
    if (state.sharp[state.sharpInUse].has(reinterpret_cast<uintptr_t>(bounds))) return 0;
    return originalTextureLevel(bounds, camera, distance, quality, scale, now);
}

BOOL installReduceDialogPopIn(const BG3MFXFeatureContext &context, NSError **error) {
    auto fail = [&](NSString *what, const char *failure) {
        if (error)
            *error = [NSError errorWithDomain:@"BG3MFXReduceDialogPopIn" code:1 userInfo:@{
                NSLocalizedDescriptionKey: [NSString stringWithFormat:@"Could not hook BG3's %@: %s.", what, failure]}];
        return NO;
    };
    const auto &native = Native();
    state.slide = context.slide;
    const uintptr_t visualIsland = BG3MFXBuild::HeaderPadding + context.slide + BG3MFXBuild::Islands::ReduceDialogPopIn.offset;
    const uintptr_t updateIsland = visualIsland + BG3MFXEntryIslandBytes;
    const uintptr_t levelIsland = updateIsland + BG3MFXEntryIslandBytes;
    originalTextureLevel = reinterpret_cast<TextureLevel>(levelIsland + BG3MFXEntryOriginalOffset);
    originalUpdateVisual = reinterpret_cast<UpdateVisual>(visualIsland + BG3MFXEntryOriginalOffset);
    originalUpdateSystem = reinterpret_cast<UpdateSystem>(updateIsland + BG3MFXEntryOriginalOffset);
    // Every function used is checked before either is hooked.
    for (const auto &function : native.Functions)
        if (*reinterpret_cast<const uint32_t *>(function.address + context.slide) != function.first)
            return fail(@"texture streaming", "unsupported first instruction");
    if (const char *failure = BG3MFXHookEntry(native.UpdateSystem + context.slide, native.UpdateSystemFirst, updateIsland, reinterpret_cast<void *>(updateSystemHook)))
        return fail(@"texture streaming", failure);
    if (const char *failure = BG3MFXHookEntry(native.TextureLevel + context.slide, native.TextureLevelFirst, levelIsland, reinterpret_cast<void *>(textureLevelHook)))
        return fail(@"texture detail", failure);
    // Without this one, the others have nothing to do.
    if (const char *failure = BG3MFXHookEntry(native.UpdateVisual + context.slide, native.UpdateVisualFirst, visualIsland, reinterpret_cast<void *>(updateVisualHook)))
        return fail(@"character visuals", failure);
    return YES;
}
}
BG3MFX_FEATURE(reduceDialogPopInFeature, {"reduce-dialog-pop-in", nullptr, true, installReduceDialogPopIn, nullptr});

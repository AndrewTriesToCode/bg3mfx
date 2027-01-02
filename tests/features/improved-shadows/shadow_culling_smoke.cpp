// Shadow culling's arithmetic (ShadowReach.h), synthetic, CPU only: whatever the
// camera sees of the ground or above it, nothing on the way from there to the
// sun is left out of the map.
#include "features/improved-shadows/ShadowReach.h"
#include <cstdio>
#include <cstring>
#include <random>
#include <vector>

static int failures;
static void expect(bool ok, const char *what) {
    std::printf("%s %s\n", ok ? "ok  " : "FAIL", what);
    if (!ok) failures++;
}
struct V {
    float x, y, z;
};
static V operator+(V a, V b) { return {a.x + b.x, a.y + b.y, a.z + b.z}; }
static V operator*(V a, float s) { return {a.x * s, a.y * s, a.z * s}; }
static float dot(V a, V b) { return a.x * b.x + a.y * b.y + a.z * b.z; }
static V cross(V a, V b) { return {a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x}; }
static V unit(V a) { return a * (1 / std::sqrt(dot(a, a))); }
static BG3MFXCullPlane through(V n, V p) { return {n.x, n.y, n.z, -dot(n, p)}; }
static bool inside(const BG3MFXCullPlane *planes, int n, V p, float slack = 0) {
    for (int i = 0; i < n; i++)
        if (planes[i].x * p.x + planes[i].y * p.y + planes[i].z * p.z + planes[i].w < -slack) return false;
    return true;
}
// A camera's planes, and a map's box around its first metres, as BG3 lays them out.
struct Scene {
    V eye, light;
    BG3MFXCullPlane volume[12];
    Scene(V e, V forward, V l, float half) : eye(e), light(unit(l)) {
        forward = unit(forward);
        const V right = unit(cross({0, 1, 0}, forward)), up = cross(forward, right);
        const V u = unit(cross(std::fabs(light.y) < .9f ? V{0, 1, 0} : V{1, 0, 0}, light)), v = cross(light, u);
        const V middle = eye + forward * (half * .8f);
        volume[0] = through(u * -1, middle + u * half), volume[1] = through(u, middle + u * -half);
        volume[2] = through(v * -1, middle + v * half), volume[3] = through(v, middle + v * -half);
        volume[4] = through(light, middle + light * -150), volume[5] = through(light * -1, middle + light * (half * 1.5f));
        const float x = 1.f, y = .6f; // half the view at depth 1
        volume[6] = through(unit(forward * x + right), eye), volume[7] = through(unit(forward * x + right * -1), eye);
        volume[8] = through(unit(forward * y + up), eye), volume[9] = through(unit(forward * y + up * -1), eye);
        volume[10] = through(forward, eye + forward * .1f), volume[11] = through(forward * -1, eye + forward * 1500);
    }
};
struct Ground {
    std::vector<float> heights;
    BG3MFXTerrain terrain;
    Ground(int width, int depth, V at, float turn, float (*height)(float, float)) : heights((width + 1) * (depth + 1)) {
        for (int z = 0; z <= depth; z++)
            for (int x = 0; x <= width; x++) heights[z * (width + 1) + x] = height(x, z);
        terrain = {heights.data(), width + 1, width, depth, {at.x, at.y, at.z}, std::sin(turn), std::cos(turn)};
    }
    // The ground at a world position; false beside it.
    bool at(V p, float &y) const {
        const auto &t = terrain;
        const float a = p.x - t.position[0], b = p.z - t.position[2], u = a * t.cosine - b * t.sine, v = a * t.sine + b * t.cosine;
        if (!(u >= 0 && v >= 0 && u < t.width && v < t.depth)) return false;
        const float *h = heights.data() + int(v) * t.stride + int(u), i = u - int(u), j = v - int(v);
        y = (h[0] * (1 - i) + h[1] * i) * (1 - j) + (h[t.stride] * (1 - i) + h[t.stride + 1] * i) * j + t.position[1];
        return true;
    }
};
static float hills(float x, float z) { return 4 * std::sin(x * .07f) + 3 * std::cos(z * .11f) + (x > 150 ? 6 : 0); }
static float flat(float, float) { return 0; }
static bool floorOf(const Scene &s, const BG3MFXTerrain *t, int n, float &floor, const BG3MFXCullPlane *drawn = nullptr) {
    BG3MFXCorners c;
    BG3MFXFindCorners(s.volume, 12, c);
    return BG3MFXTerrainFloor(s.volume, 12, c, &s.eye.x, t, n, drawn, floor);
}

int main() {
    std::mt19937 random(7);
    auto pick = [&](float a, float b) { return std::uniform_real_distribution<float>(a, b)(random); };
    {
        int scenes = 0, points = 0, lost = 0, tight = 0, narrower = 0;
        for (int i = 0; i < 400; i++) {
            const float turn = float(i % 4) * 1.57079633f;
            const V corner = i % 4 == 0 ? V{-200, 5, -200} : i % 4 == 1 ? V{-200, 5, 200} : i % 4 == 2 ? V{200, 5, 200} : V{200, 5, -200};
            const Ground ground(400, 400, corner, turn, hills);
            float y = 0;
            V eye{pick(-20, 20), 0, pick(-20, 20)};
            if (!ground.at(eye, y)) continue;
            eye.y = y + pick(2, 25);
            const Scene s(eye, {pick(-1, 1), pick(-1.5f, .1f), pick(-1, 1)}, {pick(-1, 1), pick(-1.5f, -.3f), pick(-1, 1)}, pick(4, 45));
            float floor = 0;
            if (!floorOf(s, &ground.terrain, 1, floor)) continue;
            BG3MFXCullPlane planes[11];
            std::copy(s.volume, s.volume + 6, planes);
            const int n = BG3MFXAddOutline(planes, 6, s.volume + 6, floor - .5f, .5f);
            if (n == 6) continue;
            scenes++;
            tight += n > 11;
            for (int k = 0; k < 6000; k++) { // on the ground, where a floor that is too high shows, and above it
                V p{eye.x + pick(-90, 90), eye.y + pick(-60, 30), eye.z + pick(-90, 90)};
                if (!ground.at(p, y) || (k % 3 && (p.y = y + .001f, false)) || p.y < y || !inside(s.volume, 12, p)) continue;
                points++;
                for (float back : {0.f, 1.f, 10.f, 60.f}) { // on the way to the sun, as far as the map reaches
                    const V caster = p + s.light * -back;
                    if (inside(s.volume, 6, caster) && !inside(planes, n, caster, .01f)) lost++;
                }
            }
            for (int k = 0; k < 200; k++) { // does it leave anything out?
                const V p{eye.x + pick(-90, 90), eye.y + pick(-60, 60), eye.z + pick(-90, 90)};
                if (inside(s.volume, 6, p) && !inside(planes, n, p)) {
                    narrower++;
                    break;
                }
            }
        }
        std::printf("     %d scenes, %d points in sight, %d narrower than the box\n", scenes, points, narrower);
        expect(scenes > 300 && points > 5000, "hilly ground gives a floor from nearly everywhere above it");
        expect(!lost, "nothing between a point in sight and the sun is left out");
        expect(!tight && narrower > scenes / 2, "the planes fit BG3's list, and leave something out");
    }
    {
        const Ground ground(400, 400, {-200, 10, -200}, 0, flat);
        const Scene down({0, 30, 0}, {1, -1, 0}, {.3f, -1, .2f}, 40), under({0, 5, 0}, {1, -1, 0}, {.3f, -1, .2f}, 40);
        float floor = 0;
        expect(floorOf(down, &ground.terrain, 1, floor) && std::fabs(floor - 10) < .01f, "flat ground is the floor");
        expect(!floorOf(under, &ground.terrain, 1, floor), "no floor from below the ground");
        // BG3 draws nothing outside a cull trigger's box: a large one, then one side at a time cutting through the view.
        const BG3MFXCullPlane box[6] = {{-1, 0, 0, 500}, {1, 0, 0, 500}, {0, -1, 0, 500}, {0, 1, 0, 500}, {0, 0, -1, 500}, {0, 0, 1, 500}};
        expect(floorOf(down, &ground.terrain, 1, floor, box) && std::fabs(floor - 10) < .01f, "a cull trigger's box around the view changes nothing");
        const float cuts[6] = {5, -5, 9.5f, -10.5f, 1, 1}; // x up to 5, x from 5, y up to 9.5, y from 10.5, z up to 1, z from -1
        bool refused = true;
        for (int side = 0; side < 6; side++) {
            BG3MFXCullPlane cut[6];
            std::copy(box, box + 6, cut);
            cut[side].w = cuts[side];
            refused &= !floorOf(down, &ground.terrain, 1, floor, cut);
        }
        expect(refused, "no floor where terrain in view is outside the box");
        expect(!floorOf(down, nullptr, 0, floor), "no floor without terrain");
        const Ground small(60, 400, {-30, 10, -200}, 0, flat), lower(400, 400, {-200, -20, -200}, 0, flat);
        expect(!floorOf(down, &small.terrain, 1, floor), "no floor where the terrain ends in view");
        const BG3MFXTerrain two[] = {lower.terrain, ground.terrain};
        expect(floorOf(down, two, 2, floor) && std::fabs(floor - 10) < .01f, "of two terrains the upper one is the floor");
        const Ground roof(400, 400, {-200, 50, -200}, 0, flat);
        const BG3MFXTerrain above[] = {roof.terrain, lower.terrain}, ends[] = {small.terrain, lower.terrain};
        expect(floorOf(down, above, 2, floor) && std::fabs(floor + 20) < .01f, "a terrain above the camera does not hide the one below it");
        expect(floorOf(down, ends, 2, floor) && std::fabs(floor + 20) < .01f, "where the upper terrain ends in view, the lower one is the floor");
        const Ground wide(400, 400, {-200, 10, -200}, 0, [](float x, float) { return x > 230 && x < 232 ? -9.f : 0.f; });
        expect(floorOf(down, &wide.terrain, 1, floor) && floor < 1.01f && floor > .99f, "a narrow ditch in view lowers the floor to its bottom");
        BG3MFXCullPlane planes[11];
        // With a camera plane already there, as BG3 adds those that face away from the sun.
        std::copy(down.volume, down.volume + 7, planes);
        const int n = BG3MFXAddOutline(planes, 7, down.volume + 6, 9.5f, .5f);
        expect(n > 7 && n <= 11 && !std::memcmp(planes, down.volume, 7 * sizeof *planes), "BG3's own planes stay, in place");
        BG3MFXCullPlane full[11];
        for (int i = 0; i < 11; i++) full[i] = down.volume[i % 7];
        expect(BG3MFXAddOutline(full, 11, down.volume + 6, 9.5f, .5f) == 11 && BG3MFXAddOutline(full, 10, down.volume + 6, 9.5f, .5f) == 11,
               "never more planes than BG3's list holds");
        BG3MFXCullPlane bad[11] = {};
        expect(BG3MFXAddOutline(bad, 6, down.volume + 6, 9.5f, .5f) == 6, "a box that is not set yet adds nothing");
    }
    std::printf(failures ? "shadow culling: %d failed\n" : "shadow culling: passed\n", failures);
    return failures != 0;
}

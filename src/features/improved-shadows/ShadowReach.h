#pragma once
#include <algorithm>
#include <cmath>
#include <cstddef>
#include <cstdint>

// Improved shadows' shadow culling, the arithmetic: which part of a sun shadow
// map anything on screen can read, as planes along the light. See README.md.
// Plain code without BG3 or Metal; ShadowCulling.mm feeds it.

// Inside where x*a + y*b + z*c + w >= 0, in world space, as BG3's cull planes.
struct BG3MFXCullPlane {
    float x, y, z, w;
};
// A terrain as BG3 holds it: heights a metre apart, in rows, turned about the
// vertical and moved into place.
struct BG3MFXTerrain {
    const float *heights;
    int stride;             // heights a row
    int width, depth;       // metres covered
    float position[3], sine, cosine; // world = turned(local) + position
};
// The lowest height between two corners in the terrain's own metres. False:
// not covered all over.
inline bool BG3MFXLowestHeight(const BG3MFXTerrain &t, float x0, float z0, float x1, float z1, float &lowest) {
    if (!(x0 >= 0 && z0 >= 0 && x1 <= t.width && z1 <= t.depth)) return false;
    const int left = int(x0), top = int(z0), right = int(std::ceil(x1)), bottom = int(std::ceil(z1));
    for (int z = top; z <= bottom; z++)
        for (int x = left; x <= right; x++) lowest = std::min(lowest, t.heights[size_t(z) * t.stride + x]);
    return std::isfinite(lowest);
}

// The corners of the space inside every plane.
struct BG3MFXCorners {
    static constexpr int Most = 96;
    double at[Most][3];
    int count = 0;
    bool full = false; // more than fit: not usable
};
inline void BG3MFXFindCorners(const BG3MFXCullPlane *planes, int n, BG3MFXCorners &out) {
    out.count = 0;
    out.full = false;
    for (int i = 0; i < n; i++)
        for (int j = i + 1; j < n; j++) {
            const auto &a = planes[i], &b = planes[j];
            const double u[3] = {double(a.y) * b.z - double(a.z) * b.y, double(a.z) * b.x - double(a.x) * b.z,
                                 double(a.x) * b.y - double(a.y) * b.x};
            if (u[0] * u[0] + u[1] * u[1] + u[2] * u[2] < 1e-12) continue; // parallel
            for (int k = j + 1; k < n; k++) {
                const auto &c = planes[k];
                const double d = u[0] * c.x + u[1] * c.y + u[2] * c.z;
                if (std::fabs(d) < 1e-7) continue;
                const double v[3] = {double(a.y) * c.z - double(a.z) * c.y, double(a.z) * c.x - double(a.x) * c.z,
                                     double(a.x) * c.y - double(a.y) * c.x},
                             w[3] = {double(b.y) * c.z - double(b.z) * c.y, double(b.z) * c.x - double(b.x) * c.z,
                                     double(b.x) * c.y - double(b.y) * c.x};
                double p[3];
                for (int m = 0; m < 3; m++) p[m] = (-a.w * w[m] + b.w * v[m] - c.w * u[m]) / d;
                bool inside = true;
                for (int m = 0; m < n && inside; m++)
                    inside = m == i || m == j || m == k ||
                             planes[m].x * p[0] + planes[m].y * p[1] + planes[m].z * p[2] + planes[m].w > -1e-2;
                if (!inside) continue;
                if (out.count == BG3MFXCorners::Most) {
                    out.full = true;
                    return;
                }
                std::copy(p, p + 3, out.at[out.count++]);
            }
        }
}

// How low anything in `volume` (the planes of a shadow map's box and of the
// camera's view) can be lit and seen from `position`, which is inside both, by
// one terrain. It is an unbroken sheet below the camera and throws a shadow
// itself, so what is under it is out of sight, or dark. Light that comes in
// through a hole in it has crossed the hole at the sheet's height, and what stands
// in its way there shades a point that is no lower than the floor. That point can
// be just outside the picture when the hole is at its edge; nothing covers that.
// False, and no floor: the camera is not above the terrain, or it ends somewhere
// under the volume.
inline bool BG3MFXFloorOf(const BG3MFXTerrain &t, const BG3MFXCullPlane *volume, int planes, const double low[3], const double high[3],
                          const float position[3], float &floor) {
    constexpr float Block = 8;
    {
        const float a = position[0] - t.position[0], b = position[2] - t.position[2];
        const float u = a * t.cosine - b * t.sine, v = a * t.sine + b * t.cosine;
        if (!(u >= 0 && v >= 0 && u < t.width && v < t.depth)) return false;
        const float *h = t.heights + size_t(v) * t.stride + size_t(u);
        if (!(std::max({h[0], h[1], h[t.stride], h[t.stride + 1]}) + t.position[1] < position[1])) return false;
    }
    floor = position[1];
    for (float z = std::floor(float(low[2]) / Block) * Block; z <= high[2]; z += Block)
        for (float x = std::floor(float(low[0]) / Block) * Block; x <= high[0]; x += Block) {
            // How low and high the volume reaches over this block.
            float bottom = -INFINITY, top = INFINITY;
            bool out = false;
            for (int i = 0; i < planes && !out; i++) {
                const auto &p = volume[i];
                const float most = std::max(p.x * x, p.x * (x + Block)) + std::max(p.z * z, p.z * (z + Block)) + p.w;
                if (p.y > 1e-4f) bottom = std::max(bottom, -most / p.y);
                else if (p.y < -1e-4f) top = std::min(top, -most / p.y);
                else out = most < 0;
            }
            if (out || bottom > top) continue;
            float x0 = INFINITY, z0 = INFINITY, x1 = -INFINITY, z1 = -INFINITY, height = INFINITY;
            for (int c = 0; c < 4; c++) {
                const float a = x + (c & 1) * Block - t.position[0], b = z + (c >> 1) * Block - t.position[2];
                const float u = a * t.cosine - b * t.sine, v = a * t.sine + b * t.cosine;
                x0 = std::min(x0, u), x1 = std::max(x1, u), z0 = std::min(z0, v), z1 = std::max(z1, v);
            }
            if (!BG3MFXLowestHeight(t, x0, z0, x1, z1, height)) return false;
            height += t.position[1];
            if (height <= top) floor = std::min(floor, std::max(height, bottom));
        }
    return std::isfinite(floor);
}
// The same for all terrains. Each is taken alone: where two meet or lie above
// each other the camera can see in between. The highest floor counts.
inline bool BG3MFXTerrainFloor(const BG3MFXCullPlane *volume, int planes, const BG3MFXCorners &corners, const float position[3],
                               const BG3MFXTerrain *terrains, int count, float &floor) {
    if (corners.full || corners.count < 4) return false;
    double low[3] = {position[0], position[1], position[2]}, high[3] = {position[0], position[1], position[2]};
    for (int i = 0; i < corners.count; i++)
        for (int k = 0; k < 3; k++) low[k] = std::min(low[k], corners.at[i][k]), high[k] = std::max(high[k], corners.at[i][k]);
    if (high[0] - low[0] > 1000 || high[2] - low[2] > 1000) return false;
    bool found = false;
    for (int i = 0; i < count; i++) {
        float one;
        if (!BG3MFXFloorOf(terrains[i], volume, planes, low, high, position, one)) continue;
        floor = found ? std::max(floor, one) : one;
        found = true;
    }
    return found;
}

// BG3's planes for one sun shadow map are its box, in this order: four sides,
// the near plane (its normal is the way the light travels) and the far one.
// Replaces the sides by the outline, seen along the light, of the part of the
// box that is in view (`view`: the camera's six planes) and no lower than
// `floor`. Returns how many planes `out` has, at most 11, near and far last;
// 0: keep BG3's. Nothing that can throw a shadow on that part is left out:
// fewer planes than the outline has edges only keep more.
inline int BG3MFXOutlinePlanes(const BG3MFXCullPlane box[6], const BG3MFXCullPlane view[6], float floor, float margin,
                               BG3MFXCullPlane out[11]) {
    BG3MFXCullPlane all[13];
    std::copy(box, box + 6, all);
    std::copy(view, view + 6, all + 6);
    all[12] = {0, 1, 0, -floor};
    for (auto &p : all) {
        const float length = std::sqrt(p.x * p.x + p.y * p.y + p.z * p.z);
        if (!(length > 1e-6f) || !std::isfinite(p.w)) return 0;
        p = {p.x / length, p.y / length, p.z / length, p.w / length};
    }
    BG3MFXCorners corners;
    BG3MFXFindCorners(all, 13, corners);
    if (corners.full || corners.count < 3) return 0;
    const double light[3] = {all[4].x, all[4].y, all[4].z};
    const int axis = std::fabs(light[0]) < .9 ? 0 : 1;
    double u[3] = {}, v[3];
    u[(axis + 1) % 3] = light[(axis + 2) % 3];
    u[(axis + 2) % 3] = -light[(axis + 1) % 3];
    const double length = std::sqrt(u[0] * u[0] + u[1] * u[1] + u[2] * u[2]);
    for (auto &x : u) x /= length;
    for (int i = 0; i < 3; i++) v[i] = light[(i + 1) % 3] * u[(i + 2) % 3] - light[(i + 2) % 3] * u[(i + 1) % 3];
    struct Point {
        double x, y;
        bool operator<(const Point &o) const { return x < o.x || (x == o.x && y < o.y); }
    } points[BG3MFXCorners::Most], hull[2 * BG3MFXCorners::Most];
    for (int i = 0; i < corners.count; i++) {
        const double *p = corners.at[i];
        points[i] = {p[0] * u[0] + p[1] * u[1] + p[2] * u[2], p[0] * v[0] + p[1] * v[1] + p[2] * v[2]};
    }
    std::sort(points, points + corners.count);
    auto left = [](const Point &a, const Point &b, const Point &c) { return (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x); };
    int n = 0;
    for (int pass = 0, keep = 2; pass < 2; pass++, keep = n + 1)
        for (int i = pass; i < corners.count; i++) {
            const Point &p = points[pass ? corners.count - 1 - i : i];
            while (n >= keep && left(hull[n - 2], hull[n - 1], p) <= 1e-9) n--;
            hull[n++] = p;
        }
    n--; // the first point again
    if (n < 3) return 0;
    struct Edge {
        double length;
        BG3MFXCullPlane plane;
    } edges[2 * BG3MFXCorners::Most];
    int count = 0;
    for (int i = 0; i < n; i++) {
        const Point &a = hull[i], &b = hull[(i + 1) % n];
        const double x = b.x - a.x, y = b.y - a.y, size = std::sqrt(x * x + y * y);
        if (size < 1e-3) continue;
        const double p = -y / size, q = x / size; // anticlockwise: the inside is on the left
        edges[count++] = {size,
                          {float(p * u[0] + q * v[0]), float(p * u[1] + q * v[1]), float(p * u[2] + q * v[2]),
                           float(margin - p * a.x - q * a.y)}};
    }
    if (count < 3) return 0;
    std::sort(edges, edges + count, [](const Edge &a, const Edge &b) { return a.length > b.length; });
    count = std::min(count, 9);
    for (int i = 0; i < count; i++) out[i] = edges[i].plane;
    out[count++] = box[4];
    out[count++] = box[5];
    return count;
}

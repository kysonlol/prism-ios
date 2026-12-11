#pragma once

#include <algorithm>
#include <cmath>
#include <limits>

namespace prism_esp {
    inline constexpr float nearDepth = 0.1f;
    inline constexpr int boxEdges[12][2] = {
        {0, 1}, {2, 3}, {4, 5}, {6, 7},
        {0, 2}, {1, 3}, {4, 6}, {5, 7},
        {0, 4}, {1, 5}, {2, 6}, {3, 7}
    };

    struct ClipPoint { float x, y, w; };
    struct PartHull { float points[24][2]; int count = 0; };

    inline ClipPoint worldToClip(const float world[3], const float matrix[16]) {
        return {
            matrix[0] * world[0] + matrix[1] * world[1] + matrix[2] * world[2] + matrix[3],
            matrix[4] * world[0] + matrix[5] * world[1] + matrix[6] * world[2] + matrix[7],
            matrix[12] * world[0] + matrix[13] * world[1] + matrix[14] * world[2] + matrix[15]
        };
    }

    inline bool project(const float world[3], const float matrix[16], float &x, float &y) {
        const ClipPoint point = worldToClip(world, matrix);
        if (!std::isfinite(point.x) || !std::isfinite(point.y) ||
            !std::isfinite(point.w) || point.w < nearDepth) return false;
        x = point.x / point.w;
        y = point.y / point.w;
        return std::isfinite(x) && std::isfinite(y);
    }

    inline void partCorners(const float cframe[12], const float size[3], float corners[8][3]) {
        for (int bits = 0; bits < 8; ++bits) {
            const float x = ((bits & 4) ? 0.5f : -0.5f) * size[0];
            const float y = ((bits & 2) ? 0.5f : -0.5f) * size[1];
            const float z = ((bits & 1) ? 0.5f : -0.5f) * size[2];
            for (int axis = 0; axis < 3; ++axis) {
                corners[bits][axis] = cframe[9 + axis] + cframe[axis * 3] * x +
                    cframe[axis * 3 + 1] * y + cframe[axis * 3 + 2] * z;
            }
        }
    }

    inline bool projectBounds(const float corners[8][3], const float matrix[16], float bounds[4]) {
        ClipPoint points[8];
        bounds[0] = bounds[1] = std::numeric_limits<float>::infinity();
        bounds[2] = bounds[3] = -std::numeric_limits<float>::infinity();
        bool found = false;
        auto include = [&](const ClipPoint &point) {
            const float x = point.x / point.w, y = point.y / point.w;
            if (!std::isfinite(x) || !std::isfinite(y)) return;
            bounds[0] = std::min(bounds[0], x);
            bounds[1] = std::min(bounds[1], y);
            bounds[2] = std::max(bounds[2], x);
            bounds[3] = std::max(bounds[3], y);
            found = true;
        };
        for (int index = 0; index < 8; ++index) {
            points[index] = worldToClip(corners[index], matrix);
            if (!std::isfinite(points[index].x) || !std::isfinite(points[index].y) ||
                !std::isfinite(points[index].w)) return false;
            if (points[index].w >= nearDepth) include(points[index]);
        }

        for (const auto &edge : boxEdges) {
            const ClipPoint &a = points[edge[0]], &b = points[edge[1]];
            if ((a.w >= nearDepth) == (b.w >= nearDepth)) continue;
            const float t = (nearDepth - a.w) / (b.w - a.w);
            include({a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t, nearDepth});
        }
        return found;
    }

    inline bool projectPartHull(const float corners[8][3], const float matrix[16], PartHull &out) {
        out.count = 0;
        struct Point { float x, y; };
        ClipPoint clips[8];
        Point points[20], hull[40], clipped[24];
        int count = 0;
        auto include = [&](const ClipPoint &point) {
            const float x = point.x / point.w, y = point.y / point.w;
            if (!std::isfinite(x) || !std::isfinite(y)) return false;
            points[count++] = {x, y};
            return true;
        };
        for (int index = 0; index < 8; ++index) {
            clips[index] = worldToClip(corners[index], matrix);
            const ClipPoint &point = clips[index];
            if (!std::isfinite(point.x) || !std::isfinite(point.y) || !std::isfinite(point.w)) return false;
            if (point.w >= nearDepth && !include(point)) return false;
        }
        for (const auto &edge : boxEdges) {
            const ClipPoint &a = clips[edge[0]], &b = clips[edge[1]];
            if ((a.w >= nearDepth) == (b.w >= nearDepth)) continue;
            const double t = ((double)nearDepth - a.w) / ((double)b.w - a.w);
            if (!include({(float)(a.x + ((double)b.x - a.x) * t),
                          (float)(a.y + ((double)b.y - a.y) * t), nearDepth})) return false;
        }
        if (count < 3) return false;
        std::sort(points, points + count, [](const Point &a, const Point &b) {
            return a.x < b.x || (a.x == b.x && a.y < b.y);
        });
        auto cross = [](const Point &a, const Point &b, const Point &c) {
            return ((double)b.x - a.x) * ((double)c.y - a.y) -
                ((double)b.y - a.y) * ((double)c.x - a.x);
        };
        int hullCount = 0;
        for (int index = 0; index < count; ++index) {
            while (hullCount >= 2 && cross(hull[hullCount - 2], hull[hullCount - 1], points[index]) <= 0) --hullCount;
            hull[hullCount++] = points[index];
        }
        const int upperStart = hullCount + 1;
        for (int index = count - 2; index >= 0; --index) {
            while (hullCount >= upperStart && cross(hull[hullCount - 2], hull[hullCount - 1], points[index]) <= 0) --hullCount;
            hull[hullCount++] = points[index];
        }
        if (--hullCount < 3) return false;


        for (int plane = 0; plane < 4; ++plane) {
            auto distance = [plane](const Point &point) -> double {
                if (plane == 0) return (double)point.x + 1;
                if (plane == 1) return 1 - (double)point.x;
                if (plane == 2) return (double)point.y + 1;
                return 1 - (double)point.y;
            };
            int clippedCount = 0;
            Point a = hull[hullCount - 1];
            double da = distance(a);
            for (int index = 0; index < hullCount; ++index) {
                const Point b = hull[index];
                const double db = distance(b);
                if ((da >= 0) != (db >= 0)) {
                    if (clippedCount >= 24) return false;
                    const double t = da / (da - db);
                    Point intersection = {(float)(a.x + ((double)b.x - a.x) * t),
                                          (float)(a.y + ((double)b.y - a.y) * t)};
                    if (plane < 2) intersection.x = plane == 0 ? -1.f : 1.f;
                    else intersection.y = plane == 2 ? -1.f : 1.f;
                    clipped[clippedCount++] = intersection;
                }
                if (db >= 0) {
                    if (clippedCount >= 24) return false;
                    clipped[clippedCount++] = b;
                }
                a = b; da = db;
            }
            if (clippedCount < 3) return false;
            std::copy(clipped, clipped + clippedCount, hull);
            hullCount = clippedCount;
        }
        double area = 0;
        for (int index = 0; index < hullCount; ++index) {
            const Point &a = hull[index], &b = hull[(index + 1) % hullCount];
            area += (double)a.x * b.y - (double)a.y * b.x;
        }
        if (!std::isfinite(area) || area <= 0) return false;
        for (int index = 0; index < hullCount; ++index) {
            out.points[index][0] = hull[index].x;
            out.points[index][1] = hull[index].y;
        }
        out.count = hullCount;
        return true;
    }
}

#include "logo.h"

#include <math.h>

#include "color.h"
#include "config.h"

namespace {

struct Box { int x0, y0, x1, y1; };
struct P3 { float x, y, z; };

constexpr int TOP = GLOW_LEVELS - 1;

inline void plot(Canvas& c, const Box& b, int x, int y, int v) {
    if (x < b.x0 || x >= b.x1 || y < b.y0 || y >= b.y1 || v <= 0) return;
    uint8_t& p = c.rows[y][x];
    if (p < v) p = (uint8_t)(v > TOP ? TOP : v);
}

// Two pixels wide, the second softer, so the edges read on a CRT.
void line(Canvas& c, const Box& b, float x0, float y0, float x1, float y1, int v) {
    const float dx = x1 - x0, dy = y1 - y0;
    const bool flat = fabsf(dx) >= fabsf(dy);
    const int n = (int)fmaxf(fabsf(dx), fabsf(dy)) + 1;
    for (int i = 0; i <= n; i++) {
        const float t = (float)i / n, x = x0 + dx * t, y = y0 + dy * t;
        const int xi = (int)floorf(x + 0.5f), yi = (int)floorf(y + 0.5f);
        plot(c, b, xi, yi, v);
        if (flat) plot(c, b, xi, yi + 1, v * 5 / 10);
        else plot(c, b, xi + 1, yi, v * 5 / 10);
    }
}

struct View {
    float cx, cy, scale, ca, sa, ct, st;
    // Turned about the vertical, tipped back, in perspective; pixels are wider than tall.
    P3 project(P3 p) const {
        const float x = p.x * ca + p.z * sa, z1 = -p.x * sa + p.z * ca;
        const float y = p.y * ct - z1 * st, z = p.y * st + z1 * ct;
        const float k = 6.0f / (6.0f + z);
        return {cx + x * k * scale / DISPLAY_PIXEL_ASPECT, cy - y * k * scale, z};
    }
    int bright(float z) const {  // nearer is brighter
        const float n = 0.85f - z * 0.6f;
        return (int)(TOP * (n < 0.35f ? 0.35f : n > 1 ? 1 : n));
    }
};

void edge(Canvas& c, const Box& b, const View& v, P3 a, P3 d, float lift) {
    const P3 p = v.project(a), q = v.project(d);
    line(c, b, p.x, p.y, q.x, q.y, (int)(v.bright((p.z + q.z) / 2) * lift));
}

// "1113" in blocky outlines, a unit tall, extruded.
struct Glyph { float x; const float (*pts)[2]; int n; };
const float ONE[][2] = {{1, 0}, {3, 0}, {3, 10}, {1.6f, 10}, {0, 8.4f}, {0, 7.4f}, {1, 8}};
const float THREE[][2] = {{0, 0}, {6, 0}, {6, 10}, {0, 10}, {0, 8}, {4, 8}, {4, 6}, {1.5f, 6}, {1.5f, 4}, {4, 4}, {4, 2}, {0, 2}};

void draw1113(Canvas& c, const Box& b, const View& v, float lift) {
    const Glyph glyphs[] = {{0, ONE, 7}, {4.5f, ONE, 7}, {9, ONE, 7}, {13.5f, THREE, 12}};
    constexpr float W = 19.5f, H = 10, U = 1.0f / H, D = 0.12f;
    for (const Glyph& g : glyphs)
        for (int i = 0; i < g.n; i++) {
            const float* a = g.pts[i];
            const float* e = g.pts[(i + 1) % g.n];
            auto at = [&](const float* p, float z) { return P3{(g.x + p[0] - W / 2) * U, (p[1] - H / 2) * U, z}; };
            edge(c, b, v, at(a, -D), at(e, -D), lift);
            edge(c, b, v, at(a, D), at(e, D), lift);
            edge(c, b, v, at(a, -D), at(a, D), lift * 0.8f);
        }
}

// A wire globe with a ring round it.
void drawGlobe(Canvas& c, const Box& b, const View& v, float lift) {
    constexpr int SEG = 28;
    constexpr float R = 0.62f, PI2 = 6.2831853f;
    for (int m = 0; m < 6; m++) {  // meridians
        const float lon = m * PI2 / 12;
        for (int i = 0; i < SEG; i++) {
            auto at = [&](int k) {
                const float lat = k * PI2 / SEG;
                return P3{R * cosf(lat) * cosf(lon), R * sinf(lat), R * cosf(lat) * sinf(lon)};
            };
            edge(c, b, v, at(i), at(i + 1), lift);
        }
    }
    for (int p = -2; p <= 2; p++) {  // parallels
        const float lat = p * 0.5f, y = R * sinf(lat), r = R * cosf(lat);
        for (int i = 0; i < SEG; i++) {
            const float a0 = i * PI2 / SEG, a1 = (i + 1) * PI2 / SEG;
            edge(c, b, v, P3{r * cosf(a0), y, r * sinf(a0)}, P3{r * cosf(a1), y, r * sinf(a1)}, lift);
        }
    }
    for (int i = 0; i < SEG * 2; i++) {  // the ring, tipped
        const float a0 = i * PI2 / (SEG * 2), a1 = (i + 1) * PI2 / (SEG * 2), Q = 0.88f, T = 0.35f;
        auto at = [&](float a) { return P3{Q * cosf(a), Q * sinf(a) * sinf(T), Q * sinf(a) * cosf(T)}; };
        edge(c, b, v, at(a0), at(a1), lift * 0.7f);
    }
}

// The Sentia E: a block with two zigzag cuts running out of its right side. Points are the
// artwork's (1175 tall), each cut's top and bottom edges.
const float E_TOP[][2] = {{521, 486}, {601, 564}, {708, 471}, {817, 560}, {924, 469}, {1032, 557}, {1095, 494}};
const float E_BOTTOM[][2] = {{475, 533}, {601, 637}, {708, 548}, {817, 637}, {924, 545}, {1032, 634}, {1095, 588}};

void drawSentia(Canvas& c, const Box& b, const View& v, float lift) {
    constexpr float CX = 676, CY = 718, U = 1.0f / 1175, D = 0.08f, L = 258, R = 1095, T = 131, B = 1306;
    auto at = [&](float x, float y, float z) { return P3{(x - CX) * U, (CY - y) * U, z}; };
    auto seg = [&](float x0, float y0, float x1, float y1) {
        edge(c, b, v, at(x0, y0, -D), at(x1, y1, -D), lift);
        edge(c, b, v, at(x0, y0, D), at(x1, y1, D), lift);
    };
    auto deep = [&](float x, float y) { edge(c, b, v, at(x, y, -D), at(x, y, D), lift * 0.8f); };
    seg(L, T, R, T);
    seg(L, T, L, B);
    seg(L, B, R, B);
    deep(L, T), deep(R, T), deep(L, B), deep(R, B);
    float from = T;
    for (int cut = 0; cut < 2; cut++) {
        const float dy = cut * 322;
        for (int i = 0; i < 6; i++) {
            seg(E_TOP[i][0], E_TOP[i][1] + dy, E_TOP[i + 1][0], E_TOP[i + 1][1] + dy);
            seg(E_BOTTOM[i][0], E_BOTTOM[i][1] + dy, E_BOTTOM[i + 1][0], E_BOTTOM[i + 1][1] + dy);
        }
        seg(E_TOP[0][0], E_TOP[0][1] + dy, E_BOTTOM[0][0], E_BOTTOM[0][1] + dy);  // the cut's rounded-off start
        deep(E_TOP[0][0], E_TOP[0][1] + dy);
        deep(E_BOTTOM[0][0], E_BOTTOM[0][1] + dy);
        seg(R, from, R, E_TOP[6][1] + dy);  // the right side, between the cuts
        deep(R, E_TOP[6][1] + dy);
        deep(R, E_BOTTOM[6][1] + dy);
        from = E_BOTTOM[6][1] + dy;
    }
    seg(R, from, R, B);
}

}  // namespace

void drawLogo(int kind, Canvas& c, int x0, int y0, int w, int h, float spin, float tilt, float punch) {
    for (int y = y0; y < y0 + h; y++)
        for (int x = x0; x < x0 + w; x++)
            if (y >= 0 && y < Canvas::H && x >= 0 && x < Canvas::W) c.rows[y][x] = 0;
    const Box b{x0, y0, x0 + w, y0 + h};
    // 1113 (two units wide) fits the square's width face on; the globe its height.
    const float size = kind == COVER_1113 ? w * DISPLAY_PIXEL_ASPECT * 0.42f : kind == COVER_SENTIA ? h * 0.82f : h * 0.56f;
    View v{x0 + w / 2.0f, y0 + h / 2.0f, size * (1 + 0.1f * punch), cosf(spin), sinf(spin), cosf(tilt), sinf(tilt)};
    const float lift = 0.85f + 0.15f * punch;
    if (kind == COVER_GLOBE) drawGlobe(c, b, v, lift);
    else if (kind == COVER_SENTIA) drawSentia(c, b, v, lift);
    else draw1113(c, b, v, lift);
}

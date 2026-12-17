#include "pris.h"

#include <string.h>

#include "draw.h"
#include "fonts.h"
#include "pris_avatar.h"
#include "text.h"

namespace {

// A lower third: a black band from BAND_Y down, a violet-to-pink line along its top that runs out
// with her time, her whole at the left gliding in, PRIS, the headline, and the action fading in
// after it. All inside the safe area (nothing below row 228).
constexpr int BAND_Y = 150;
constexpr int SLIDE_MS = 320;
constexpr int AVATAR_X = 18, AVATAR_Y = BAND_Y + 4;
constexpr int TEXT_X = AVATAR_X + PRIS_W + 14, TEXT_R = Canvas::W - 16, TEXT_W = TEXT_R - TEXT_X;
constexpr RGB VIOLET{176, 72, 255}, PINK{255, 64, 200}, LABEL{196, 132, 255}, ACTION{196, 196, 212};

bool on(const PrisCue& q, uint32_t ms) { return q.untilMs && (int32_t)(q.untilMs - ms) > 0 && (int32_t)(ms - q.startMs) >= 0; }

// 0..256 eased out over `span` ms from `from` ms into the cue.
int ease(uint32_t in, int from, int span) {
    if ((int)in <= from) return 0;
    if ((int)in >= from + span) return 256;
    const int t = 256 - ((int)in - from) * 256 / span;
    return 256 - t * t / 256;
}

// How much of `text` fits `w` px in `font`, broken at a space when it can.
int fit(const Font& font, const char* text, int w) {
    char buf[100];
    int n = (int)strlen(text), best = 0;
    if (n > 99) n = 99;
    for (int i = 1; i <= n; i++) {
        if (i < n && (text[i] & 0xC0) == 0x80) continue;  // not mid-character
        memcpy(buf, text, i);
        buf[i] = 0;
        if (textWidth16(font, buf) > w * 16) break;
        if (i == n || text[i] == ' ') best = i;
    }
    if (!best) {  // one long word: as much as fits
        for (int i = n; i > 0; i--) {
            memcpy(buf, text, i);
            buf[i] = 0;
            if (textWidth16(font, buf) <= w * 16) return i;
        }
    }
    return best;
}

void line(Canvas& c, const Font& font, const char* text, int n, int x, int baseline, RGB colour, int opacity, bool more) {
    if (opacity <= 0 || n <= 0) return;
    char buf[104];
    if (n > 96) n = 96;
    memcpy(buf, text, n);
    buf[n] = 0;
    if (more) strcat(buf, "\xE2\x80\xA6");  // an ellipsis: there was more
    TextStyle s;
    s.color = colour;
    s.opacity = opacity;
    s.clipLeft = TEXT_X;
    s.clipRight = TEXT_R;
    drawText(c, font, buf, x * 16, baseline, s);
}

}  // namespace

int prisTop(const PrisCue& q, uint32_t ms) {
    if (!on(q, ms)) return Canvas::H;
    const int in = (int)(ms - q.startMs), out = (int)(q.untilMs - ms);
    const int t = in < out ? in : out;  // nearer edge of its time, ms
    if (t >= SLIDE_MS) return BAND_Y;
    const int e = 256 - (256 - t * 256 / SLIDE_MS) * (256 - t * 256 / SLIDE_MS) / 256;  // eased
    return BAND_Y + (Canvas::H - BAND_Y) * (256 - e) / 256;
}

void drawPris(Canvas& c, const PrisCue& q, uint32_t ms) {
    const int top = prisTop(q, ms);
    if (top >= Canvas::H) return;
    const int dy = top - BAND_Y;
    const uint32_t in = ms - q.startMs;
    for (int y = top; y < Canvas::H; y++) memset(c.rows[y], 0, Canvas::W);

    // The line along the top, violet into pink, bright for the time she has left and dim after.
    const int total = (int)(q.untilMs - q.startMs), left = (int)(q.untilMs - ms);
    const int lit = total > 0 ? Canvas::W * left / total : 0;
    for (int x = 0; x < Canvas::W; x++) {
        const RGB col = lerp(VIOLET, PINK, x * 256 / Canvas::W);
        const int k = x < lit ? 256 : 80;
        c.rows[top][x] = toRGB332Clean(RGB{(uint8_t)(col.r * k >> 8), (uint8_t)(col.g * k >> 8), (uint8_t)(col.b * k >> 8)});
        if (top + 1 < Canvas::H) c.rows[top + 1][x] = toRGB332Clean(RGB{(uint8_t)(col.r * k / 768), (uint8_t)(col.g * k / 768), (uint8_t)(col.b * k / 768)});
    }

    // Her, gliding in from the left.
    const int glide = ease(in, 60, 520);
    const int ax = AVATAR_X - (AVATAR_X + PRIS_W) * (256 - glide) / 256, ay = AVATAR_Y + dy;
    for (int y = 0; y < PRIS_H; y++) {
        const int sy = ay + y;
        if (sy < top + 2 || sy >= Canvas::H) continue;
        for (int x = 0; x < PRIS_W; x++) {
            const int sx = ax + x;
            const uint8_t p = PRIS_AVATAR[y * PRIS_W + x];
            if (p && sx >= 0 && sx < Canvas::W) c.rows[sy][sx] = p;
        }
    }

    // PRIS, spaced out; the headline; the action on up to two lines.
    const int labelIn = ease(in, 120, 300), headIn = ease(in, 200, 360), actIn = ease(in, 380, 420);
    int x = TEXT_X;
    for (const char* p = "PRIS"; *p; p++) {
        const char ch[2] = {*p, 0};
        line(c, sora_micro, ch, 1, x, BAND_Y + 21 + dy, LABEL, labelIn, false);
        x += textWidth16(sora_micro, ch) / 16 + 3;
    }
    const char* head = q.headline;
    const Font& big = textWidth16(sora_headline, head) <= TEXT_W * 16 ? sora_headline : sora_title;
    const int hn = fit(big, head, TEXT_W);
    line(c, big, head, hn, TEXT_X, BAND_Y + 45 + dy, RGB{255, 255, 255}, headIn, head[hn] != 0);
    const char* act = q.action;
    const int first = act[0] ? fit(sora_artist, act, TEXT_W) : 0;
    const char* rest = act + first;
    while (*rest == ' ') rest++;
    const int second = *rest ? fit(sora_artist, rest, TEXT_W) : 0;
    line(c, sora_artist, act, first, TEXT_X, BAND_Y + 61 + dy, ACTION, actIn, false);
    line(c, sora_artist, rest, second, TEXT_X, BAND_Y + 74 + dy, ACTION, actIn, rest[second] != 0);
}

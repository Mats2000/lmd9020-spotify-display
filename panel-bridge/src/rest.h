// The show the bridge plays on its own: Show Control's resting pages and loops from rest.bin,
// with the time and the weather drawn here. No Arduino in it, so rest/test.cpp runs it on the Mac.
#pragma once

#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <algorithm>
#include <string>
#include <vector>

typedef std::vector<uint8_t> Bytes;

// A picture: the start (02, CRC, length, 00 01 01: 12 bytes) and the program already packed.
struct Picture {
    Bytes start, packed;
    bool empty() const { return start.empty(); }
};

static Picture picture(const uint8_t* p, size_t n) {
    Picture out;
    if (n < 12) return out;
    out.start.assign(p, p + 12);
    out.packed.assign(p + 12, p + n);
    return out;
}

// MARK: Drawing

struct Ink { uint8_t r, g, b; };
static const Ink CYAN = {0, 255, 255}, MAGENTA = {255, 0, 255}, WHITE = {255, 255, 255};
struct Row { std::string word; Ink ink; };

// What rest.bin holds (written by rest/main.swift): sets of pictures, and words 16 wide.
class Art {
public:
    bool open(const uint8_t* data) {
        if (memcmp(data, "RST1", 4) != 0) return false;
        at = data;
        sets = u16(4); loops = u16(6); pictures = u16(8); words = u16(10);
        setsAt = 12; picturesAt = setsAt + sets * 4; wordsAt = picturesAt + pictures * 8;
        blob = (wordsAt + words * 16 + 3) / 4 * 4;
        return true;
    }
    int sets = 0, loops = 0;
    int count(int set) const { return u16(setsAt + set * 4 + 2); }
    Picture get(int set, int i) const {
        size_t e = picturesAt + (u16(setsAt + set * 4) + i) * 8;
        return picture(at + blob + u32(e), u32(e + 4));
    }
    struct Cell { const uint8_t* px = nullptr; int height = 17; bool colour = false; };
    Cell find(const std::string& name) const {
        for (int i = 0; i < words; i++) {
            const uint8_t* e = at + wordsAt + i * 16;
            if (strncmp((const char*)e, name.c_str(), 10) != 0) continue;
            Cell c;
            c.px = at + blob + u32(wordsAt + i * 16 + 12);
            c.height = e[11];
            c.colour = e[10] != 0;
            return c;
        }
        return Cell();
    }

private:
    const uint8_t* at = nullptr;
    int pictures = 0, words = 0;
    size_t setsAt = 0, picturesAt = 0, wordsAt = 0, blob = 0;
    int u16(size_t i) const { return at[i] | at[i + 1] << 8; }
    uint32_t u32(size_t i) const { return (uint32_t)u16(i) | (uint32_t)u16(i + 2) << 16; }
};

// The panel's CRC-32 and LZSS, as in Panel.swift (crc, lzss).
static uint32_t panelCrc(const Bytes& b) {
    uint32_t crc = 0xFFFFFFFF;
    for (uint8_t byte : b) {
        uint32_t bit = 0x80000000;
        for (int i = 0; i < 32; i++) {
            crc = crc & 0x80000000 ? (crc << 1) ^ 0x04C11DB7 : crc << 1;
            if (byte & bit) crc ^= 0x04C11DB7;
            bit >>= 1;
        }
    }
    return crc;
}

static Bytes panelPack(const Bytes& b) {
    const int n = 512, most = 18, size = (int)b.size();
    Bytes out, group;
    uint8_t flags = 0;
    int bits = 0;
    for (int q = 0; q < size;) {
        int best = 0, at = 0;
        for (int p = q - 1; p >= 0 && q - p <= n - most && best < most; p--) {
            int l = 0;
            while (l < most && q + l < size && b[p + l] == b[q + l]) l++;
            if (l > best) { best = l; at = p; }
        }
        if (best >= 3) {
            int pos = (n - most + at) & (n - 1);
            group.push_back(pos & 0xff);
            group.push_back(((pos >> 4) & 0xf0) | (best - 3));
            q += best;
        } else {
            flags |= 1 << bits;
            group.push_back(b[q++]);
        }
        if (++bits == 8 || q >= size) {
            out.push_back(flags);
            out.insert(out.end(), group.begin(), group.end());
            group.clear();
            flags = 0;
            bits = 0;
        }
    }
    return out;
}

// Its unpacking: the window zeroed, writing from 494.
static Bytes panelUnpack(const Bytes& b, size_t count) {
    Bytes window(512, 0), out;
    out.reserve(count);
    size_t r = 494, i = 0;
    auto put = [&](uint8_t v) { out.push_back(v); window[r] = v; r = (r + 1) & 511; };
    while (i < b.size() && out.size() < count) {
        uint8_t flags = b[i++];
        for (int bit = 0; bit < 8 && i < b.size() && out.size() < count; bit++) {
            if (flags & (1 << bit)) { put(b[i++]); continue; }
            if (i + 1 >= b.size()) return out;
            int pos = b[i] | (b[i + 1] & 0xf0) << 4, len = (b[i + 1] & 15) + 3;
            i += 2;
            for (int k = 0; k < len && out.size() < count; k++) put(window[(pos + k) & 511]);
        }
    }
    return out;
}

static const int W = 96, H = 16;

// A still's program round its 12-bit pixels (two bytes each, column by column), ready to send.
static Picture still(const Bytes& pixels) {
    // 8 zeros, 01 00, one block: size, 02, position, size, mode, speed, stay, length.
    Bytes prog = {0, 0, 0, 0, 0, 0, 0, 0, 1, 0};
    auto be = [&](uint32_t v, int n) { for (int i = n - 1; i >= 0; i--) prog.push_back(v >> (8 * i)); };
    prog.reserve(38 + pixels.size());
    be(28 + pixels.size(), 4);
    prog.push_back(2);
    prog.insert(prog.end(), 8, 0);
    be(0, 2); be(0, 2); be(W, 2); be(H, 2);
    prog.push_back(1); prog.push_back(127); prog.push_back(0);
    be(pixels.size(), 4);
    prog.insert(prog.end(), pixels.begin(), pixels.end());
    Picture out;
    uint32_t crc = panelCrc(prog), size = prog.size();
    out.start = {2, uint8_t(crc >> 24), uint8_t(crc >> 16), uint8_t(crc >> 8), uint8_t(crc),
                 uint8_t(size >> 24), uint8_t(size >> 16), uint8_t(size >> 8), uint8_t(size), 0, 1, 1};
    out.packed = panelPack(prog);
    return out;
}

// Rows of words and drawings down the standing panel, centred, as a picture to send.
static Picture page(const Art& art, const std::vector<Row>& rows) {
    std::vector<Art::Cell> cells;
    int total = 0;
    for (const Row& r : rows) { cells.push_back(art.find(r.word)); total += cells.back().height; }
    Bytes px(W * H * 2, 0);
    auto four = [](int v) { return v >= 238 ? 15 : v <= 47 ? 0 : (v - 47) / 14 + 1; };
    int y = std::max(0, (W - total) / 2);
    for (size_t k = 0; k < rows.size(); k++) {
        const Art::Cell& c = cells[k];
        for (int cy = 0; c.px && cy < c.height && y + cy < W; cy++) {
            for (int cx = 0; cx < H; cx++) {
                int r, g, b;
                if (c.colour) {
                    const uint8_t* p = c.px + (cy * H + cx) * 3;
                    r = p[0]; g = p[1]; b = p[2];
                } else {
                    int v = c.px[cy * H + cx];
                    r = v * rows[k].ink.r / 255; g = v * rows[k].ink.g / 255; b = v * rows[k].ink.b / 255;
                }
                size_t i = ((y + cy) * H + (H - 1 - cx)) * 2;
                px[i] = four(r);
                px[i + 1] = four(g) << 4 | four(b);
            }
        }
        y += c.height;
    }
    return still(px);
}

// An event from the Mac's calendar: when it starts, how long it is, and its title drawn there, 16 rows by `width`
// columns in greys of 4 bits, packed.
struct Event {
    uint32_t start = 0;
    int minutes = 0, width = 0;
    Bytes title;
};

// The title in cyan running up the panel, `at` columns in (`greys` unpacked).
static Picture running(const Bytes& greys, int width, int at) {
    Bytes px(W * H * 2, 0);
    for (int x = 0; x < W; x++) {
        int sx = at + x - W;
        if (sx < 0 || sx >= width) continue;
        for (int y = 0; y < H; y++) {
            size_t i = sx * H + y;
            px[(x * H + y) * 2 + 1] = (i / 2 < greys.size() ? (i & 1 ? greys[i / 2] & 15 : greys[i / 2] >> 4) : 0) * 0x11;
        }
    }
    return still(px);
}

// MARK: Daylight

// How much daylight in Atlanta: 0 with the sun 6 degrees under, 1 from 6 over (about an hour from
// one to the other). Worked out, not fetched. The same sum is in Panel.swift.
static double sunUp(time_t utc) {  // the sun's height, in degrees
    const double rad = M_PI / 180, lat = 33.749 * rad, lon = -84.388;
    double days = utc / 86400.0, day = fmod(days - 10957, 365.25), hour = fmod(days, 1) * 24;
    double b = (day - 80) * 360 / 365 * rad;
    double late = 9.87 * sin(2 * b) - 7.53 * cos(b) - 1.5 * sin(b);  // sundial against clock, minutes
    double tilt = 23.44 * sin(b) * rad, turned = (hour + late / 60 + lon / 15 - 12) * 15 * rad;
    return asin(sin(lat) * sin(tilt) + cos(lat) * cos(tilt) * cos(turned)) / rad;
}
static float sunlight(time_t utc) {
    double v = std::min(1.0, std::max(0.0, (sunUp(utc) + 6) / 12));
    return v * v * (3 - 2 * v);
}

// MARK: The weather

struct Weather {
    bool known = false, air = false;
    int temp = 0, code = 0, high = 0, low = 0, rain = 0, rainHour = 0, aqi = 0, uv = 0;
    int rise[2] = {0, 0}, set[2] = {0, 0};  // minutes into today and tomorrow
    uint32_t wet = 0;    // today's coming hours when rain is likelier than not, a bit each
    int rainStart = -1;  // the minute of the day a dry spell ends, in the next three hours
};

static int nearest(double v) { return (int)(v < 0 ? v - 0.5 : v + 0.5); }

// The numbers or times after "key": in an Open-Meteo answer (a value, or a list's values).
static std::vector<std::string> values(const std::string& json, const char* section, const char* key) {
    std::vector<std::string> out;
    size_t s = json.find(std::string("\"") + section + "\":{");
    if (s == std::string::npos) return out;
    size_t end = json.find('}', s), k = json.find(std::string("\"") + key + "\":", s);
    if (k == std::string::npos || k > end) return out;
    k += strlen(key) + 3;
    bool list = json[k] == '[';
    size_t stop = list ? json.find(']', k) : json.find_first_of(",}", k);
    if (stop == std::string::npos) return out;
    for (size_t i = k + (list ? 1 : 0); i < stop;) {
        size_t c = std::min(json.find(',', i), stop);
        std::string v = json.substr(i, c - i);
        v.erase(std::remove(v.begin(), v.end(), '"'), v.end());
        if (v != "null" && !v.empty()) out.push_back(v);
        i = c + 1;
    }
    return out;
}

static int minutes(const std::string& t) {  // "2026-12-14T07:34"
    int h = 0, m = 0;
    size_t at = t.find('T');
    return at != std::string::npos && sscanf(t.c_str() + at + 1, "%d:%d", &h, &m) == 2 ? h * 60 + m : 0;
}

static bool readWeather(const std::string& json, Weather& w) {
    auto temp = values(json, "current", "temperature_2m"), code = values(json, "current", "weather_code");
    auto high = values(json, "daily", "temperature_2m_max"), low = values(json, "daily", "temperature_2m_min");
    auto rise = values(json, "daily", "sunrise"), set = values(json, "daily", "sunset");
    if (temp.empty() || code.empty() || high.empty() || low.empty() || rise.size() < 2 || set.size() < 2) return false;
    w.temp = nearest(atof(temp[0].c_str()));
    w.code = atoi(code[0].c_str());
    w.high = nearest(atof(high[0].c_str()));
    w.low = nearest(atof(low[0].c_str()));
    for (int i = 0; i < 2; i++) { w.rise[i] = minutes(rise[i]); w.set[i] = minutes(set[i]); }
    auto times = values(json, "hourly", "time"), chance = values(json, "hourly", "precipitation_probability");
    w.rain = 0;
    w.wet = 0;
    for (size_t i = 0; i < chance.size() && i < times.size(); i++) {
        int c = atoi(chance[i].c_str());
        if (c >= 50 && times[i].substr(0, 10) == times[0].substr(0, 10)) w.wet |= 1u << (minutes(times[i]) / 60);
        if (i >= 8) continue;  // the rain page is about the next 8 hours
        if (i == 0 || c > w.rain) { w.rain = c; w.rainHour = minutes(times[i]) / 60; }
    }
    // Each quarter hour's rain (mm) is of the 15 minutes before its time.
    auto quarters = values(json, "minutely_15", "time"), mm = values(json, "minutely_15", "precipitation");
    w.rainStart = -1;
    if (quarters.size() == mm.size()) {
        size_t i = 0;
        while (i < mm.size() && atof(mm[i].c_str()) < 0.1) i++;
        if (i > 0 && i < mm.size()) w.rainStart = (minutes(quarters[i]) + 1440 - 15) % 1440;
    }
    return w.known = true;
}

static bool readAir(const std::string& json, Weather& w) {
    auto aqi = values(json, "current", "us_aqi"), uv = values(json, "current", "uv_index");
    if (aqi.empty() || uv.empty()) return false;
    w.aqi = nearest(atof(aqi[0].c_str()));
    w.uv = nearest(atof(uv[0].c_str()));
    return w.air = true;
}

// MARK: The day

// The whole of today down the panel, midnight to midnight, a quarter of an hour a row: the sky by
// the sun's height, rain falling through its hours, events as blocks, a line for now and what's
// behind it dark. Panel.swift draws the same (day); rest/test.cpp compares them.
class DayView {
public:
    static const int FRAMES = 26;

    Picture frame(int f, time_t now, const tm& t, const std::vector<Event>& events, uint32_t wet) {
        if (made != t.tm_year * 366 + t.tm_yday) skies(t);
        static const uint8_t drops[H] = {0, 8, 3, 10, 1, 6, 12, 4, 9, 2, 7, 11, 5, 0, 8, 3};  // where each column's drops are
        const int line = t.tm_hour * 4 + t.tm_min / 15;
        tm m = t;
        m.tm_hour = m.tm_min = m.tm_sec = 0;
        m.tm_isdst = -1;
        const time_t midnight = mktime(&m);
        auto row = [&](time_t at) {
            tm e;
            localtime_r(&at, &e);
            return at < midnight ? 0 : e.tm_yday == t.tm_yday && e.tm_year == t.tm_year ? e.tm_hour * 4 + e.tm_min / 15 : W;
        };
        bool block[W] = {};
        for (const Event& e : events) {
            time_t end = (time_t)e.start + e.minutes * 60;
            int from = row(e.start), to = row(end);
            if (from >= W || end <= midnight) continue;
            to = to - from > 2 ? to - 1 : from + 2;  // a row's gap before the next
            for (int r = from; r < to && r < W; r++) block[r] = true;
        }
        const float glow = 0.35f + 0.25f * sinf(f / 26.0f * 2 * (float)M_PI);
        Bytes px(W * H * 2, 0);
        for (int r = 0; r < W; r++) {
            for (int x = 0; x < H; x++) {
                Level c = fade(sky[r], r < line ? 0.2f : 0.75f);
                if (r >= line && (wet >> (r / 4) & 1) && (r + 26 - f + drops[x]) % 13 < 2) c = {3, 13, 15};
                if (x > 2 && x < 13 && block[r]) c = fade(x == 3 || x == 12 ? Level{15, 0, 15} : WHITEST, r < line ? 0.25f : 1);
                if (r == line) c = WHITEST;
                else if (abs(r - line) == 1) c = mix(c, WHITEST, glow);
                size_t i = (r * H + H - 1 - x) * 2;
                px[i] = (int)(c.r + 0.5f);
                px[i + 1] = (int)(c.g + 0.5f) << 4 | (int)(c.b + 0.5f);
            }
        }
        return still(px);
    }

private:
    struct Level { float r, g, b; };  // of the panel's 16 shades
    const Level WHITEST = {15, 15, 15};
    Level sky[W];
    int made = -1;

    static Level mix(Level a, Level b, float t) { return {a.r + (b.r - a.r) * t, a.g + (b.g - a.g) * t, a.b + (b.b - a.b) * t}; }
    static Level fade(Level c, float t) { return {c.r * t, c.g * t, c.b * t}; }

    void skies(const tm& t) {
        const Level night = {0, 0, 2}, purple = {6, 2, 11}, pink = {15, 4, 11}, blue = {8, 10, 15};
        for (int r = 0; r < W; r++) {
            tm m = t;
            m.tm_hour = r / 4;
            m.tm_min = r % 4 * 15;
            m.tm_sec = 0;
            m.tm_isdst = -1;
            float up = sunUp(mktime(&m));
            sky[r] = up < -12 ? night : up < -3 ? mix(night, purple, (up + 12) / 9) : up < 3 ? mix(purple, pink, (up + 3) / 6) : up < 14 ? mix(pink, blue, (up - 3) / 11) : blue;
        }
        made = t.tm_year * 366 + t.tm_yday;
    }
};

// MARK: The turns

// The day for 40 s between every few pages, each page for 10 s (a meal 15, a title as long as it
// takes), a loop for a minute at the end, as Show Control rests. Rain on its way and an event within the hour come round twice. Without the time
// yet, loop after loop.
class Rest {
public:
    Art art;
    Weather weather;
    std::vector<Event> events;

    enum Turn { DAY, CLOCK, SOON, NEXT, TITLE, MEAL, DATE, SKY, HIGHLOW, RAIN, SUN, MOON, AIR, LOOP };

    bool started() const { return place >= 0; }
    Turn turn() const { return order(place < 0 ? 0 : place); }
    bool holds() const { Turn t = turn(); return t != MEAL && t != LOOP && t != TITLE && t != DAY; }  // a page that stays still
    void again() { key = -1; }
    void restart() { place = -1; again(); }

    // The picture for now (`clock`: seconds since 1970, 0 when not known yet), when it isn't the
    // one given last.
    bool next(uint32_t ms, time_t clock, Picture& out) {
        now = clock;
        if (now) localtime_r(&now, &t);
        if (place < 0 || ms - since >= length()) {
            if (place >= 0 && turn() == LOOP) loop = (loop + 5) % art.loops;  // 5 and 14 share no factor: every loop gets its turn
            do place = (place + 1) % PLACES; while (!ready());
            since = ms;
            key = -1;
            if (turn() == TITLE) { const Event& e = *coming(); width = e.width; greys = panelUnpack(e.title, width * H / 2); }
            else Bytes().swap(greys);
        }
        Turn on = turn();
        uint32_t in = ms - since;
        int k = on == DAY ? (t.tm_hour * 4 + t.tm_min / 15) * 32 + in / 100 % DayView::FRAMES : on == LOOP || on == MEAL ? in / 80 % art.count(set()) : on == TITLE ? in / 100 : on == CLOCK || on == SOON || on == NEXT ? t.tm_min : 0;
        if (k == key) return false;
        key = k;
        if (on == DAY) out = day.frame(k % 32, now, t, events, weather.known ? weather.wet : 0);
        else if (on == LOOP || on == MEAL) out = art.get(set(), k);
        else if (on == MOON) out = art.get(art.loops + 3, phase());
        else if (on == TITLE) out = running(greys, width, k * 2);
        else {
            std::vector<Row> r = rows();
            if (r.empty()) return false;  // it has just begun: the page before stays up
            out = page(art, r);
        }
        return true;
    }

    // The event to show: the next to start, within 16 hours (tonight's, or tomorrow morning's).
    const Event* coming() const {
        const Event* best = nullptr;
        for (const Event& e : events) {
            if (e.width && (time_t)e.start > now && e.start - now <= 16 * 3600 && (!best || e.start < best->start)) best = &e;
        }
        return best;
    }
    // Minutes till rain starts, to the nearest 5, when that's within two hours; else 0.
    int rainIn() const {
        if (!weather.known || weather.rainStart < 0) return 0;
        int m = (weather.rainStart - (t.tm_hour * 60 + t.tm_min) + 1440) % 1440;
        return m > 0 && m <= 120 ? std::max(5, (m + 2) / 5 * 5) : 0;
    }

    std::vector<Row> rows() const {
        char a[8], b[8];
        auto two = [](char* s, const char* f, int v) { snprintf(s, 8, f, v); return std::string(s); };
        const Weather& w = weather;
        switch (turn()) {
        case CLOCK: {
            std::vector<Row> r = {{"ATL", CYAN}};
            if (w.known) r.push_back({std::to_string(w.temp) + "°", MAGENTA});
            r.push_back({two(a, "%02d", t.tm_hour), WHITE});
            r.push_back({two(b, "%02d", t.tm_min), WHITE});
            return r;
        }
        case SOON: {
            int m = rainIn();
            if (!m) return {};
            return {{"@drop", WHITE}, {"RAIN", CYAN}, {std::to_string(m), WHITE}, {"MIN", MAGENTA}};
        }
        case NEXT: {
            const Event* e = coming();
            if (!e) return {};
            time_t at = e->start;
            tm s;
            localtime_r(&at, &s);
            int left = (e->start - now + 59) / 60, h = s.tm_hour % 12 ? s.tm_hour % 12 : 12;
            std::vector<Row> r = {{"NEXT", CYAN}};
            if (s.tm_min) { r.push_back({std::to_string(h), WHITE}); r.push_back({two(a, ":%02d", s.tm_min), WHITE}); }
            else r.push_back({std::to_string(h) + (s.tm_hour < 12 ? "AM" : "PM"), WHITE});
            r.push_back({"IN", CYAN});
            r.push_back({left < 60 ? std::to_string(left) + "M" : std::to_string((left + 30) / 60) + "H", MAGENTA});
            return r;
        }
        case DATE: {
            static const char* months[] = {"JAN", "FEB", "MAR", "APR", "MAY", "JUN", "JUL", "AUG", "SEP", "OCT", "NOV", "DEC"};
            static const char* days[] = {"SUN", "MON", "TUE", "WED", "THU", "FRI", "SAT"};
            return {{months[t.tm_mon], MAGENTA}, {std::to_string(t.tm_mday), WHITE}, {days[t.tm_wday], CYAN}};
        }
        case SKY: {
            int c = w.code;
            const char* word = c <= 1 ? "CLEAR" : c <= 3 ? "CLOUD" : c == 45 || c == 48 ? "FOG"
                : (c >= 71 && c <= 77) || c == 85 || c == 86 ? "SNOW" : c >= 95 ? "STORM" : "RAIN";
            std::vector<Row> r;
            for (; *word; word++) r.push_back({std::string(1, *word), CYAN});
            return r;
        }
        case HIGHLOW: return {{"HI", MAGENTA}, {std::to_string(w.high), WHITE}, {"LO", CYAN}, {std::to_string(w.low), WHITE}};
        case RAIN: {
            int h = w.rainHour % 12;
            std::string when = w.rain >= 20 ? std::to_string(h ? h : 12) + (w.rainHour < 12 ? "AM" : "PM") : "DRY";
            return {{"@drop", WHITE}, {std::to_string(w.rain) + "%", w.rain >= 50 ? CYAN : WHITE}, {when, MAGENTA}};
        }
        case SUN: {
            int now = t.tm_hour * 60 + t.tm_min;
            bool rise = now < w.rise[0] || now >= w.set[0];
            int at = now < w.rise[0] ? w.rise[0] : now < w.set[0] ? w.set[0] : w.rise[1], h = at / 60 % 12;
            return {{rise ? "@rise" : "@set", WHITE}, {rise ? "RISE" : "SET", MAGENTA}, {std::to_string(h ? h : 12), WHITE}, {two(a, ":%02d", at % 60), WHITE}};
        }
        case AIR: return {{"AQI", WHITE}, {std::to_string(w.aqi), level(w.aqi, 50, 100, 150, 200)}, {"UV", WHITE}, {std::to_string(w.uv), level(w.uv, 2, 5, 7, 10)}};
        default: return {};
        }
    }

private:
    static const int PLACES = 19;
    static Turn order(int i) {
        static const Turn turns[PLACES] = {DAY, CLOCK, SOON, NEXT, TITLE, DAY, MEAL, DATE, SKY, HIGHLOW, DAY, SOON, NEXT, RAIN, SUN, MOON, AIR, DAY, LOOP};
        return turns[i];
    }
    uint32_t since = 0;
    int place = -1, loop = 0, key = -1, width = 0;
    Bytes greys;  // the title running now
    DayView day;
    time_t now = 0;
    tm t = {};

    uint32_t length() const {
        Turn on = turn();
        return on == LOOP ? 60000 : on == DAY ? 40000 : on == MEAL ? 15000 : on == TITLE ? (width + W) / 2 * 100 : 10000;
    }
    bool ready() const {
        switch (turn()) {
        case LOOP: return true;
        case DAY: case CLOCK: case MEAL: case DATE: case MOON: return now != 0;
        case SOON: return now && rainIn();
        case NEXT: return now && coming() && (place < 10 || coming()->start - now <= 3600);
        case TITLE: return now && coming();
        case AIR: return now && weather.air;
        default: return now && weather.known;
        }
    }
    int set() const {
        if (turn() == LOOP) return loop;
        return art.loops + (t.tm_hour >= 5 && t.tm_hour < 11 ? 0 : t.tm_hour >= 11 && t.tm_hour < 16 ? 1 : 2);
    }
    // The moon's age in pictures, from a known new moon (2000-01-06 18:14 UTC).
    int phase() const {
        int n = art.count(art.loops + 3);
        double months = (now - 947182440) / 86400.0 / 29.530588853;
        return (int)((months - (long)months) * n + 0.5) % n;
    }
    // Green, yellow, orange, red, violet by the thresholds.
    static Ink level(int v, int a, int b, int c, int d) {
        return v <= a ? Ink{0, 230, 90} : v <= b ? Ink{255, 220, 0} : v <= c ? Ink{255, 130, 0} : v <= d ? Ink{255, 30, 30} : Ink{190, 60, 255};
    }
};

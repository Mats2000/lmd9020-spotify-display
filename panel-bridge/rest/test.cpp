// Checks the bridge's own show on the Mac (make.sh runs it): pages pack to what Show Control makes
// and what the panel unpacks, every turn comes round, no word is missing. Writes pages.ppm to look at.

#include "rest.h"
#include <fstream>
#include <iterator>
#include <set>
#include <algorithm>

static int bad = 0;
#define CHECK(c, ...) do { if (!(c)) { bad++; printf("FAILED line %d: %s ", __LINE__, #c); printf(__VA_ARGS__); printf("\n"); } } while (0)

static Bytes file(const std::string& path) {
    std::ifstream f(path, std::ios::binary);
    return Bytes(std::istreambuf_iterator<char>(f), {});
}
static Bytes program(const Picture& p) {
    CHECK(p.start.size() == 12, "%zu", p.start.size());
    size_t size = p.start[7] << 8 | p.start[8];
    Bytes out = panelUnpack(p.packed, size);
    uint32_t crc = panelCrc(out);
    CHECK(out.size() == size, "%zu of %zu", out.size(), size);
    CHECK(p.start[1] == uint8_t(crc >> 24) && p.start[4] == uint8_t(crc), "checksum");
    return out;
}

static std::vector<Bytes> strips;  // 16 x 96 as it stands
static void strip(const Picture& p) {
    Bytes g = program(p), s(16 * 96 * 3);
    if (g.size() != 10 + 28 + 3072) { CHECK(false, "size %zu", g.size()); return; }
    for (int y = 0; y < 96; y++) for (int x = 0; x < 16; x++) {
        const uint8_t* v = &g[38 + (y * 16 + 15 - x) * 2];
        uint8_t* o = &s[(y * 16 + x) * 3];
        o[0] = v[0] * 17; o[1] = (v[1] >> 4) * 17; o[2] = (v[1] & 15) * 17;
    }
    strips.push_back(s);
}

int main(int, char** argv) {
    static Bytes data = file(argv[1]);
    std::string out = argv[2];
    Rest rest;
    CHECK(rest.art.open(data.data()), "not rest.bin");
    CHECK(rest.art.sets == rest.art.loops + 4, "%d sets", rest.art.sets);

    Bytes ref = file(out + "/clock.ref");
    Picture app = picture(ref.data(), ref.size()), ours = page(rest.art, {{"ATL", CYAN}, {"--", MAGENTA}, {"14", WHITE}, {"05", WHITE}});
    Bytes a = program(app), b = program(ours);
    CHECK(a.size() == b.size() && std::equal(a.begin(), a.begin() + 38, b.begin()), "the app's header isn't ours");
    int off = 0;  // inked here, an edge may be a shade out of 16 away (the "--", never shown here, more)
    for (size_t i = 38; i < a.size() && i < b.size(); i++) if ((i - 38) / 32 < 31 || (i - 38) / 32 >= 48) off = std::max({off, abs((a[i] >> 4) - (b[i] >> 4)), abs((a[i] & 15) - (b[i] & 15))});
    CHECK(off <= 1, "%d shades off the app's clock page", off);

    // Atlanta's sun, 2026-12-14 (rise 7:34, set 17:30 EST) and 2026-06-21 (6:27, 20:51 EDT).
    auto near = [](time_t t) { float v = sunlight(t); return v > 0.3 && v < 0.55; };
    CHECK(near(1797251640) && near(1797287400), "%f %f", sunlight(1797251640), sunlight(1797287400));
    CHECK(near(1782037620) && near(1782089460), "%f %f", sunlight(1782037620), sunlight(1782089460));
    CHECK(sunlight(1797269400) == 1 && sunlight(1797224400) == 0, "noon or midnight");

    // The app's day, frame by frame.
    ref = file(out + "/day.ref");
    DayView view;
    time_t noon = 1797224400 + (14 * 60 + 5) * 60;
    tm lt;
    localtime_r(&noon, &lt);
    std::vector<Event> booked(3);
    int hours[3][2] = {{600, 60}, {930, 90}, {1020, 20}};
    for (int i = 0; i < 3; i++) { booked[i].start = 1797224400 + hours[i][0] * 60; booked[i].minutes = hours[i][1]; }
    size_t at = 0, biggest = 0;
    for (int f = 0; f < DayView::FRAMES; f++) {
        size_t n = ref[at] << 8 | ref[at + 1];
        Bytes theirs = program(picture(&ref[at + 2], n));
        Picture mine = view.frame(f, noon, lt, booked, 7u << 20);
        Bytes m = program(mine);
        biggest = std::max(biggest, mine.packed.size());
        at += 2 + n;
        int away = 0;
        for (size_t i = 38; i < m.size() && i < theirs.size(); i++) away += m[i] != theirs[i];
        CHECK(m.size() == theirs.size() && away <= 4, "day frame %d: %d bytes apart", f, away);
        if (f == 0) strip(mine);
    }
    CHECK(at == ref.size(), "day.ref has more");
    printf("day frames up to %zu bytes packed\n", biggest);

    size_t most = 0;
    for (int s = 0; s < rest.art.sets; s++) for (int i = 0; i < rest.art.count(s); i++) { Picture p = rest.art.get(s, i); program(p); most = std::max(most, p.packed.size()); }

    const char* sky = R"({"current_units":{"temperature_2m":"F"},"current":{"time":"2026-12-14T16:00","interval":900,"temperature_2m":64.3,"weather_code":3},"minutely_15_units":{"time":"iso"},"minutely_15":{"time":["2026-12-14T16:15","2026-12-14T16:30","2026-12-14T16:45"],"precipitation":[0.00,0.05,0.40]},"hourly_units":{"time":"iso"},"hourly":{"time":["2026-12-14T16:00","2026-12-14T23:00"],"precipitation_probability":[11,52]},"daily_units":{"time":"iso"},"daily":{"time":["2026-12-14","2026-12-15"],"temperature_2m_max":[66.2,59.8],"temperature_2m_min":[54.1,32.7],"sunrise":["2026-12-14T07:34","2026-12-15T07:35"],"sunset":["2026-12-14T17:30","2026-12-15T17:31"]}})";
    Weather& w = rest.weather;
    CHECK(!readWeather("<html>busy</html>", w) && !w.known, "took rubbish");
    CHECK(readWeather(sky, w), "weather");
    CHECK(w.temp == 64 && w.code == 3 && w.high == 66 && w.low == 54 && w.rain == 52 && w.rainHour == 23, "%d %d %d %d %d %d", w.temp, w.code, w.high, w.low, w.rain, w.rainHour);
    CHECK(w.rise[1] == 455 && w.set[0] == 1050, "%d %d", w.rise[1], w.set[0]);
    CHECK(w.wet == (1u << 23), "%x", w.wet);
    CHECK(w.rainStart == 16 * 60 + 30, "rain at %d", w.rainStart);
    CHECK(readAir(R"({"current_units":{"us_aqi":"USAQI"},"current":{"time":"x","us_aqi":34,"uv_index":0.25}})", w) && w.aqi == 34 && w.uv == 0, "air");

    // No time yet: only loops, and every one of them.
    Rest blind;
    blind.art.open(data.data());
    std::set<Bytes> seen;
    Picture p;
    for (uint32_t ms = 0; ms < 14 * 60000; ms += 40) { if (blind.next(ms, 0, p)) seen.insert(p.start); CHECK(blind.turn() == Rest::LOOP, "turn %d", blind.turn()); if (bad) break; }
    size_t all = 0;
    { std::set<Bytes> u; for (int s = 0; s < rest.art.loops; s++) for (int i = 0; i < rest.art.count(s); i++) u.insert(rest.art.get(s, i).start); all = u.size(); }
    CHECK(seen.size() == all, "%zu of %zu loop pictures", seen.size(), all);

    // Two days on the clock, across the millis() wrap: each turn, every word there. Two events, one
    // at 15:30 and one at 9:00 the next day, their titles as Show Control sends them.
    Bytes title = file(out + "/title.ref");
    time_t day = 1797224400;
    for (int at : {33 * 60, 15 * 60 + 30}) {
        Event e;
        e.start = day + at * 60;
        e.minutes = 60;
        e.width = title[0] << 8 | title[1];
        e.title.assign(title.begin() + 2, title.end());
        rest.events.push_back(e);
    }
    std::set<int> turns;
    std::set<std::string> left;
    int first = -1, soons = 0;
    uint32_t base = 0xFFFFFFFF - 3600000;
    for (uint32_t s = 0; s < 2 * 86400; s += 1) {
        time_t at = day + s;
        bool fresh = rest.next(base + s * 1000, at, p);
        Rest::Turn on = rest.turn();
        if (s == 0) first = on;
        if (fresh && on == Rest::TITLE && turns.count(on) == 0) { Picture q; rest.next(base + s * 1000 + 9000, at, q); strip(q); turns.insert(on); }
        else if (fresh && turns.insert(on).second) strip(p);
        if (fresh && on == Rest::SOON) { soons++; CHECK(s % 86400 > 14 * 3600 + 1700 && s % 86400 < 16 * 3600 + 1860, "rain soon at %u", s); }
        if (fresh && rest.holds() && on != Rest::MOON) for (auto& r : rest.rows()) { CHECK(rest.art.find(r.word).px, "no word %s", r.word.c_str()); if (on == Rest::NEXT) left.insert(r.word); }
        if (on == Rest::NEXT || on == Rest::TITLE) CHECK(s < 33 * 3600 + 60 , "an event over at %u", s);
        if (bad > 5) break;
    }
    CHECK(soons > 10, "%d", soons);
    CHECK(left.count("9AM") && left.count(":30") && left.count("16H") && left.count("1H"), "countdown words");
    CHECK(first == Rest::DAY, "starts on %d", first);
    CHECK(turns.size() == Rest::LOOP + 1, "%zu turns", turns.size());
    for (int v = -20; v <= 120; v++) CHECK(rest.art.find(std::to_string(v) + "°").px, "%d", v);
    for (int s = 0; s < rest.art.loops + 3; s++) strip(rest.art.get(s, rest.art.count(s) / 2));

    const int z = 5, gap = 3, n = strips.size(), W = n * (16 + gap) * z, H = 96 * z;
    std::ofstream f(out + "/pages.ppm", std::ios::binary);
    f << "P6 " << W << " " << H << " 255\n";
    for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) {
        int k = x / z / (16 + gap), c = x / z % (16 + gap);
        uint8_t px[3] = {60, 60, 60};
        if (c < 16) memcpy(px, &strips[k][(y / z * 16 + c) * 3], 3);
        f.write((char*)px, 3);
    }
    printf("%s; biggest picture %zu bytes packed\n", bad ? "FAILED" : "all good", most);
    return bad ? 1 : 0;
}

// The LED panel's bridge: an ESP32-C3 beside the CoolLEDUX panel, holding its Bluetooth link
// close and fast, fed by Show Control over Wi-Fi (UDP). Live, it plays what the Mac streams;
// resting (the Mac says so, goes quiet for 10 s, or was never there) it plays its own show
// (rest.h). See README.md.

#include <Arduino.h>
#include <BLEDevice.h>
#include <HTTPClient.h>
#include <WiFi.h>
#include <WiFiUdp.h>
#include <esp_task_wdt.h>
#include <stdarg.h>
#include <vector>

#include "rest.h"
#include "secrets.h"

static const uint16_t LISTEN = 4215;    // from the Mac
static const uint16_t ANNOUNCE = 4216;  // "PANEL1 ..." to the Mac, every 2 s
static const uint16_t LOGS = 4212;      // log lines to the Mac (display.log)
static const uint32_t QUIET_MS = 10000;            // the Mac this long silent: resting
static const uint32_t LOST_MS = 10UL * 60 * 1000;  // no panel this long: start over
static const uint32_t SLEEP_MS = 20UL * 60 * 1000; // after midnight, this long without the Mac: the sign sleeps till dawn
static const int DAY = 230, NIGHT = 179;            // its own brightness: 90% by day, 70% by night

static WiFiUDP udp;
static IPAddress macIP;
static bool macKnown = false;
static uint32_t heardAt = 0;

static void say(const char* fmt, ...) {
    char b[200];
    va_list a;
    va_start(a, fmt);
    vsnprintf(b, sizeof b, fmt, a);
    va_end(a);
    Serial.println(b);
    if (macKnown) {
        udp.beginPacket(macIP, LOGS);
        udp.print("[panel] ");
        udp.print(b);
        udp.endPacket();
    }
}

// MARK: Frames

// 01, the length and body with 01/02/03 escaped as 02 05/06/07, then 03.
static Bytes frame(const uint8_t* body, size_t n) {
    Bytes out;
    out.reserve(n + 8);
    out.push_back(0x01);
    auto put = [&](uint8_t b) {
        if (b >= 1 && b <= 3) { out.push_back(2); out.push_back(b + 4); } else out.push_back(b);
    };
    put(n >> 8);
    put(n & 0xff);
    for (size_t i = 0; i < n; i++) put(body[i]);
    out.push_back(0x03);
    return out;
}

// Its frames: the start, the data in 420-byte pieces (03 00, total, piece, size, data, XOR of
// all but the 03), then play (1A 00).
static std::vector<Bytes> parts(const Picture& p, int& lastPiece) {
    std::vector<Bytes> out;
    out.push_back(frame(p.start.data(), p.start.size()));
    const size_t size = 420, total = p.packed.size();
    int i = 0;
    for (size_t at = 0; at < total; at += size, i++) {
        size_t n = min(size, total - at);
        Bytes body = {0x03, 0x00, uint8_t(total >> 24), uint8_t(total >> 16), uint8_t(total >> 8), uint8_t(total),
                      uint8_t(i >> 8), uint8_t(i), uint8_t(n >> 8), uint8_t(n)};
        body.insert(body.end(), p.packed.begin() + at, p.packed.begin() + at + n);
        uint8_t x = 0;
        for (size_t k = 1; k < body.size(); k++) x ^= body[k];
        body.push_back(x);
        out.push_back(frame(body.data(), body.size()));
    }
    lastPiece = i - 1;
    static const uint8_t play[] = {0x1A, 0x00};
    out.push_back(frame(play, 2));
    return out;
}

// MARK: The panel over Bluetooth

static BLEClient* client = nullptr;
static BLERemoteCharacteristic* chr = nullptr;
static BLEAdvertisedDevice* found = nullptr;
static bool linked = false, scanning = false;
static uint32_t scanAt = 0;

// Waiting for the answer to a frame's last data piece (03 00 piece status), and the pace that
// settles where the panel keeps up: longer after a miss, shorter after an answer.
static volatile bool waiting = false, answered = false;
static volatile int expectPiece = -1;
static uint32_t sentAt = 0, breathUntil = 0, nextFrameAt = 0;
static float framePace = 70;  // ms between frames
static int missed = 0, silences = 0;

// A cue from Pris (Show Control's "Q"): the next live picture's answer from the panel is logged.
static uint32_t cueID = 0;
static bool cueNext = false, cueArmed = false;  // told; its picture sent and awaiting the answer

static volatile uint32_t notifies = 0, framesSent = 0, framesAnswered = 0;
static char firstReply[64] = "";
// One reply's body (the length off): a data answer (03 00, piece, status) for the frame's last
// piece ends the wait; so does a start answered 02 01, which never gets one (the panel won't take
// the data: it has the picture already, it seems), unlike 02 00.
static void reply(const uint8_t* b, size_t m) {
    if (!waiting || m < 2) return;
    bool done = (m >= 4 && b[0] == 0x03 && ((b[2] << 8) | b[3]) == expectPiece) || (b[0] == 0x02 && b[1] == 0x01);
    if (done) { answered = true; framesAnswered++; }
}

// A notification can carry several replies, each 01 ... 03.
static void onNotify(BLERemoteCharacteristic*, uint8_t* d, size_t n, bool) {
    if (notifies++ == 0) {
        size_t k = 0;
        for (size_t i = 0; i < n && k + 3 < sizeof firstReply; i++) k += snprintf(firstReply + k, sizeof firstReply - k, "%02x ", d[i]);
    }
    size_t i = 0;
    while (i < n) {
        while (i < n && d[i] != 0x01) i++;
        size_t j = i + 1;
        while (j < n && d[j] != 0x03) j++;
        if (j >= n) return;
        uint8_t body[16];
        size_t k = 0;
        for (size_t x = i + 1; x < j && k < sizeof body; x++) {
            if (d[x] == 0x02 && x + 1 < j) { body[k++] = d[x + 1] - 4; x++; } else body[k++] = d[x];
        }
        if (k >= 3) reply(body + 2, k - 2);
        i = j + 1;
    }
}

class Finder : public BLEAdvertisedDeviceCallbacks {
    void onResult(BLEAdvertisedDevice d) override {
        if (found || !d.haveName() || d.getName().rfind("CoolLEDUX", 0) != 0) return;
        found = new BLEAdvertisedDevice(d);
        BLEDevice::getScan()->stop();
    }
};

class Watch : public BLEClientCallbacks {
    void onConnect(BLEClient*) override {}
    void onDisconnect(BLEClient*) override { linked = false; waiting = false; }
};

static void scanDone(BLEScanResults) { scanning = false; }

static bool write(const Bytes& b) {
    if (!linked || !chr) return false;
    chr->writeValue((uint8_t*)b.data(), b.size(), false);
    return true;
}

// Frames packed into writes, never one split across two (split, the panel took about one in
// twelve wrong).
static void writeParts(const std::vector<Bytes>& ps) {
    size_t most = client ? max(20, client->getMTU() - 3) : 20;
    Bytes now;
    for (const Bytes& p : ps) {
        if (!now.empty() && now.size() + p.size() > most) { write(now); now.clear(); delay(3); }
        if (p.size() > most) {
            for (size_t at = 0; at < p.size(); at += most) {
                write(Bytes(p.begin() + at, p.begin() + min(p.size(), at + most)));
                delay(3);
            }
        } else now.insert(now.end(), p.begin(), p.end());
    }
    if (!now.empty()) write(now);
}

static void freshLink();

static void link() {
    if (linked) return;
    if (!found) {
        if (!scanning && millis() - scanAt > 3000) {
            scanning = true;
            scanAt = millis();
            BLEDevice::getScan()->start(5, scanDone, false);
        }
        return;
    }
    say("connecting to %s", found->getName().c_str());
    if (!client) {
        client = BLEDevice::createClient();
        client->setClientCallbacks(new Watch());
    }
    if (!client->connect(found)) {
        say("couldn't connect");
        delete found;
        found = nullptr;
        return;
    }
    client->setMTU(517);
    // The fastest timing the panel takes (7.5-15 ms), which macOS never let the Mac ask for.
    esp_ble_conn_update_params_t cp = {};
    memcpy(cp.bda, *client->getPeerAddress().getNative(), 6);
    cp.min_int = 6;
    cp.max_int = 12;
    cp.latency = 0;
    cp.timeout = 400;
    esp_ble_gap_update_conn_params(&cp);
    BLERemoteService* svc = client->getService(BLEUUID((uint16_t)0xFFF0));
    chr = svc ? svc->getCharacteristic(BLEUUID((uint16_t)0xFFF1)) : nullptr;
    if (!chr) {
        say("no FFF1 on it");
        client->disconnect();
        return;
    }
    if (chr->canNotify()) chr->registerForNotify(onNotify);
    linked = true;
    freshLink();
    say("linked, MTU %d", client->getMTU());
}

// MARK: What it plays

static Picture live;            // the Mac's newest live picture
static bool liveNew = false;
static bool resting = true;     // the Mac said rest (or went quiet)
static int brightnessWanted = -1, powerWanted = -1;
static int macLevel = -1, ownLevel = -1;  // the Mac's last brightness, and ours while resting
static bool heldOff = false;  // the Mac's Blackout: off until it says on, whatever else comes
static bool panelOff = false;

static Bytes lastStart;         // the start of the picture up now: the same again isn't sent

// Its own show, from the firmware (rest/rest.bin).
extern const uint8_t restArt[] asm("_binary_rest_rest_bin_start");
static Rest rest;

static time_t clockNow() {  // 0 until the time has come from the network
    time_t now = time(nullptr);
    return now > 1700000000 ? now : 0;
}

// Whatever should be up now, sent again.
static void redraw() {
    lastStart.clear();
    rest.again();
    liveNew = !live.empty();
}

// A panel just linked may be off, at any brightness, showing anything.
static void freshLink() {
    if (!heldOff) powerWanted = 1;
    ownLevel = -1;
    if (!resting) brightnessWanted = macLevel;
    missed = silences = 0;
    redraw();
}

static void setResting(bool on) {
    if (on == resting) return;
    resting = on;
    ownLevel = -1;
    if (on) rest.restart();
    else brightnessWanted = macLevel;  // the Mac only sends changes
    redraw();
}

static void sendPicture(const Picture& p) {
    if (p.empty()) return;
    if (p.start == lastStart) return;
    int last = 0;
    std::vector<Bytes> ps = parts(p, last);
    if (cueNext && !resting) { cueNext = false; cueArmed = true; }
    expectPiece = last;
    answered = false;
    waiting = true;
    sentAt = millis();
    framesSent++;
    writeParts(ps);
    lastStart = p.start;
}

static void pump() {
    if (!linked) return;
    uint32_t now = millis();
    // A brightness (the kick) goes at once, right behind a picture's writes, not after its answer:
    // the panel's kick lands in tens of ms instead of waiting out a frame.
    if (brightnessWanted >= 0 && (!waiting || now - sentAt > 15)) {
        uint8_t b[] = {0x04, uint8_t(brightnessWanted)};
        write(frame(b, 2));
        brightnessWanted = -1;
    }
    if (waiting) {
        if (answered) {
            waiting = false;
            missed = silences = 0;
            framePace = max(70.0f, framePace * 0.96f);
            if (cueArmed && !resting) { say("cue %08x drawn", (unsigned)cueID); cueArmed = false; }
            breathUntil = now + 40;
        } else if (now - sentAt > 400) {
            waiting = false;
            framePace = min(500.0f, framePace * 1.4f);
            if (resting) redraw();  // a page that holds must land
            if (++missed >= 6) {
                say("the panel stopped answering: resting 2 s");
                breathUntil = now + 2000;
                missed = 0;
                if (++silences >= 5) { say("still silent: linking again"); silences = 0; client->disconnect(); return; }
            }
        } else return;
    }
    if ((int32_t)(now - breathUntil) < 0) return;
    // Small commands first, between pictures.
    if (powerWanted >= 0) {
        uint8_t b[] = {0x05, uint8_t(powerWanted)};
        write(frame(b, 2));
        panelOff = powerWanted == 0;
        powerWanted = -1;
        if (!panelOff) {  // after it's back on, the brightness and the picture again
            ownLevel = -1;
            if (!resting) brightnessWanted = macLevel;
            redraw();
        }
        return;
    }
    if (brightnessWanted >= 0) {
        uint8_t b[] = {0x04, uint8_t(brightnessWanted)};
        write(frame(b, 2));
        brightnessWanted = -1;
        return;
    }
    if (panelOff || (int32_t)(now - nextFrameAt) < 0) return;
    if (!resting) {
        if (liveNew) { liveNew = false; sendPicture(live); nextFrameAt = now + (uint32_t)framePace; }
        return;
    }
    Picture p;
    if (rest.next(now, clockNow(), p)) {
        sendPicture(p);
        nextFrameAt = now + (uint32_t)framePace;
    }
}

// MARK: From the Mac

static uint16_t be16(const uint8_t* p) { return (p[0] << 8) | p[1]; }
static uint32_t be32(const uint8_t* p) { return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) | ((uint32_t)p[2] << 8) | p[3]; }

static void receive() {
    static uint8_t buf[1500];
    int n;
    while ((n = udp.parsePacket()) > 0) {
        n = udp.read(buf, sizeof buf);
        if (n < 4 || memcmp(buf, "PNL", 3) != 0) continue;
        macIP = udp.remoteIP();
        if (!macKnown) say("Show Control at %s", macIP.toString().c_str());
        macKnown = true;
        heardAt = millis();
        if (panelOff && !heldOff) powerWanted = 1;  // the Mac is back
        const uint8_t* p = buf + 4;
        size_t m = n - 4;
        switch (buf[3]) {
        case 'S': live = picture(p, m); liveNew = true; break;         // a live picture
        case 'Q': if (m >= 4) { cueID = be32(p); cueNext = true; cueArmed = false; } break;  // the next picture is a cue's
        case 'M': if (m >= 1) { setResting(p[0] == 0); if (!resting) lastStart.clear(); } break;  // 1 live, 0 rest
        case 'B': if (m >= 1) { macLevel = p[0]; if (!resting) brightnessWanted = macLevel; } break;
        case 'O': if (m >= 1) { heldOff = !p[0]; powerWanted = p[0] ? 1 : 0; } break;
        case 'E':                                                     // a coming event, or none
            if (m >= 2 && p[1] == 0) rest.events.clear();
            else if (m > 10 && p[0] < p[1] && p[1] <= 8) {
                rest.events.resize(p[1]);
                Event& e = rest.events[p[0]];
                e.start = be32(p + 2);
                e.minutes = be16(p + 6);
                e.width = min<int>(be16(p + 8), 600);
                e.title.assign(p + 10, p + m);
            }
            break;
        default: break;  // 'H': only hello
        }
    }
}

// MARK: On its own

// Resting, the brightness follows the sun, a few steps at a time; without the time yet, halfway.
static void followSun() {
    static uint32_t at = 0;
    if (!resting || !linked || (ownLevel >= 0 && millis() - at < 10000)) return;
    at = millis();
    int want = clockNow() ? NIGHT + (int)((DAY - NIGHT) * sunlight(time(nullptr)) + 0.5f) : (DAY + NIGHT) / 2;
    if (ownLevel >= 0 && abs(want - ownLevel) < 3 && want != DAY && want != NIGHT) return;
    if (want != ownLevel) brightnessWanted = ownLevel = want;
}

static std::string fetch(const char* url) {
    HTTPClient http;
    http.setConnectTimeout(3000);
    http.setTimeout(4000);
    std::string out;
    if (http.begin(url)) {
        if (http.GET() == 200) out = http.getString().c_str();
        http.end();
    }
    return out;
}

// Atlanta's weather and air from Open-Meteo (free, no key), every 15 minutes while resting. It
// holds the loop a moment, so only under a page that isn't moving.
static void lookOutside() {
    static uint32_t at = 0, wait = 0, gotAt = 0;
    if (rest.weather.known && millis() - gotAt > 3UL * 3600 * 1000) rest.weather = Weather();  // too old to show
    if (!resting || WiFi.status() != WL_CONNECTED || !clockNow() || millis() - at < wait) return;
    if (rest.started() && !rest.holds()) return;
    at = millis();
    bool ok = readWeather(fetch("http://api.open-meteo.com/v1/forecast?latitude=33.749&longitude=-84.388&timezone=America%2FNew_York"
                                "&current=temperature_2m,weather_code&hourly=precipitation_probability&forecast_hours=8"
                                "&minutely_15=precipitation&forecast_minutely_15=12"
                                "&daily=temperature_2m_max,temperature_2m_min,sunrise,sunset&temperature_unit=fahrenheit&forecast_days=2"), rest.weather);
    if (ok) {
        gotAt = millis();
        readAir(fetch("http://air-quality-api.open-meteo.com/v1/air-quality?latitude=33.749&longitude=-84.388&timezone=America%2FNew_York&current=us_aqi,uv_index"), rest.weather);
    }
    wait = (ok ? 15 : 2) * 60000;
    say(ok ? "weather: %d degrees, code %d" : "no weather", rest.weather.temp, rest.weather.code);
}

// After midnight, 20 minutes without Show Control puts the sign to sleep until dawn (the sun 6
// degrees under); Show Control coming back wakes it.
static void nightSleep() {
    static bool asleep = false;
    time_t now = clockNow();
    tm t;
    bool night = now && localtime_r(&now, &t) && t.tm_hour < 12 && sunlight(now) == 0;
    bool want = resting && night && millis() - heardAt >= SLEEP_MS;
    if (want == asleep) return;
    asleep = want;
    say(want ? "night: the sign sleeps till dawn" : "the sign wakes");
    if (want) powerWanted = 0;
    else if (!heldOff) powerWanted = 1;
}

// Left alone for weeks: Wi-Fi asked again each minute it's down, and a fresh start when the panel
// can't be found (the watchdog does the same for a Bluetooth call that never comes back).
static void lookAfter() {
    static uint32_t wifiAt = 0, linkedAt = 0;
    uint32_t now = millis();
    if (WiFi.status() == WL_CONNECTED) wifiAt = now;
    else if (now - wifiAt > 60000) { wifiAt = now; WiFi.reconnect(); }
    if (linked) linkedAt = now;
    else if (now - linkedAt > LOST_MS) { say("no panel for 10 minutes: starting over"); delay(100); ESP.restart(); }
}

// MARK: Setup and loop

void setup() {
    Serial.begin(115200);
    WiFi.mode(WIFI_STA);
    // Wi-Fi's modem sleep stays on: with Bluetooth sharing the radio, the chip aborts at start
    // without it (coex_core_enable).
    WiFi.begin(WIFI_SSID, WIFI_PASSWORD);
    configTzTime("EST5EDT,M3.2.0,M11.1.0", "pool.ntp.org", "time.google.com");
    if (!rest.art.open(restArt)) say("no show of its own in this firmware");
    udp.begin(LISTEN);
    BLEDevice::init("TILES panel bridge");
    BLEScan* scan = BLEDevice::getScan();
    scan->setAdvertisedDeviceCallbacks(new Finder());
    scan->setActiveScan(true);
    esp_task_wdt_init(120, true);
    enableLoopWDT();
    say("panel bridge up");
}

void loop() {
    static uint32_t announced = 0;
    uint32_t now = millis();
    if (WiFi.status() == WL_CONNECTED) {
        receive();
        if (now - announced > 2000) {
            announced = now;
            char a[48];
            snprintf(a, sizeof a, "PANEL1 96 16 %d", linked ? 1 : 0);
            udp.beginPacket(IPAddress(255, 255, 255, 255), ANNOUNCE);
            udp.print(a);
            udp.endPacket();
        }
    }
    // The Mac quiet: rest. Timed from now, after receive() (a packet just in would make an earlier
    // `now` wrap round).
    if (!resting && millis() - heardAt > QUIET_MS) setResting(true);
    link();
    followSun();
    nightSleep();
    lookOutside();
    lookAfter();
    pump();
    static uint32_t told = 0;
    if (now - told > 5000) {
        told = now;
        say("status: linked %d, MTU %d, replies %u, frames sent %u, answered %u, heap %u, first reply %s", linked, client ? client->getMTU() : 0,
            (unsigned)notifies, (unsigned)framesSent, (unsigned)framesAnswered, (unsigned)ESP.getFreeHeap(), firstReply);
    }
    delay(2);
}

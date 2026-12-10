// The LED panel's bridge: an ESP32-C3 beside the CoolLEDUX panel, holding its Bluetooth link
// close and fast, fed by Show Control over Wi-Fi (UDP). Live, it plays what the Mac streams;
// resting (the Mac says so, or goes quiet for 10 s) it plays the 30-minute timeline the Mac
// keeps it stocked with; 30 minutes with nothing from the Mac, it switches the panel off until
// the Mac is back. The protocol and its pacing: tools/showcontrol/panel/README.md.

#include <Arduino.h>
#include <BLEDevice.h>
#include <WiFi.h>
#include <WiFiUdp.h>
#include <stdarg.h>
#include <vector>

#include "secrets.h"

static const uint16_t LISTEN = 4215;    // from the Mac
static const uint16_t ANNOUNCE = 4216;  // "PANEL1 ..." to the Mac, every 2 s
static const uint16_t LOGS = 4212;      // log lines to the Mac (display.log)
static const uint32_t QUIET_MS = 10000;            // the Mac this long silent: resting
static const uint32_t ALONE_MS = 30UL * 60 * 1000; // this long: the panel off
static const size_t POOL_MAX = 140 * 1024;         // timeline frames kept, in bytes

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

typedef std::vector<uint8_t> Bytes;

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

// A picture as the Mac sends it: the start (02, CRC, length, 00 01 01: 12 bytes) and the program
// already packed.
struct Picture {
    Bytes start, packed;
    bool empty() const { return start.empty(); }
};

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
static int missed = 0;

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
    say("linked, MTU %d", client->getMTU());
}

// MARK: What it plays

static Picture live;            // the Mac's newest live picture
static bool liveNew = false;
static bool resting = true;     // the Mac said rest (or went quiet)
static int brightnessWanted = -1, powerWanted = -1;
static bool heldOff = false;  // the Mac's Blackout: off until it says on, whatever else comes
static bool panelOff = false;

// The timeline: pictures by number, and stretches of time each looping some of them.
static std::vector<Picture> pool;
static size_t poolBytes = 0;
struct Stretch { uint32_t start, length; uint16_t first; uint8_t count; uint16_t every; };
static std::vector<Stretch> timeline;
static uint32_t timelineAt = 0;
static int lastShown = -1;      // pool index up now (-2: a live picture)
static Bytes lastStart;         // the start of the picture up now: the same again isn't sent

static void sendPicture(const Picture& p) {
    if (p.empty()) return;
    if (p.start == lastStart) return;
    int last = 0;
    std::vector<Bytes> ps = parts(p, last);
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
            missed = 0;
            framePace = max(70.0f, framePace * 0.96f);
            breathUntil = now + 40;
        } else if (now - sentAt > 400) {
            waiting = false;
            framePace = min(500.0f, framePace * 1.4f);
            if (++missed >= 6) { say("the panel stopped answering: resting 2 s"); breathUntil = now + 2000; missed = 0; }
        } else return;
    }
    if ((int32_t)(now - breathUntil) < 0) return;
    // Small commands first, between pictures.
    if (powerWanted >= 0) {
        uint8_t b[] = {0x05, uint8_t(powerWanted)};
        write(frame(b, 2));
        panelOff = powerWanted == 0;
        powerWanted = -1;
        lastStart.clear();  // after it's back on, the picture again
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
    // Resting: the timeline's picture for now.
    uint32_t t = now - timelineAt;
    for (const Stretch& s : timeline) {
        if (t < s.start || t >= s.start + s.length || s.count == 0) continue;
        int id = s.first + (s.every ? (t - s.start) / s.every % s.count : 0);
        if (id < (int)pool.size() && id != lastShown) {
            lastShown = id;
            sendPicture(pool[id]);
            nextFrameAt = now + (uint32_t)framePace;
        }
        return;
    }
}

// MARK: From the Mac

static uint16_t be16(const uint8_t* p) { return (p[0] << 8) | p[1]; }
static uint32_t be32(const uint8_t* p) { return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) | ((uint32_t)p[2] << 8) | p[3]; }

static Picture picture(const uint8_t* p, size_t n) {
    Picture out;
    if (n < 12) return out;
    out.start.assign(p, p + 12);
    out.packed.assign(p + 12, p + n);
    return out;
}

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
        case 'M': if (m >= 1) { resting = p[0] == 0; lastShown = -1; if (!resting) lastStart.clear(); } break;  // 1 live, 0 rest
        case 'B': if (m >= 1) brightnessWanted = p[0]; break;
        case 'O': if (m >= 1) { heldOff = !p[0]; powerWanted = p[0] ? 1 : 0; } break;
        case 'C': pool.clear(); poolBytes = 0; timeline.clear(); break; // a new timeline coming
        case 'F':                                                     // one of its pictures
            if (m >= 14) {
                uint16_t id = be16(p);
                Picture pic = picture(p + 2, m - 2);
                if (poolBytes + pic.packed.size() > POOL_MAX) break;
                if (pool.size() <= id) pool.resize(id + 1);
                poolBytes += pic.packed.size();
                pool[id] = pic;
            }
            break;
        case 'T':                                                     // stretches of it
            for (size_t at = 2; at + 13 <= m; at += 13) {
                const uint8_t* e = p + at;
                timeline.push_back({be32(e), be32(e + 4), be16(e + 8), e[10], be16(e + 11)});
            }
            break;
        case 'G': {                                                   // starting now
            timelineAt = millis();
            lastShown = -1;
            uint8_t ack[8] = {'P', 'N', 'L', 'K', uint8_t(pool.size() >> 8), uint8_t(pool.size()), uint8_t(timeline.size() >> 8), uint8_t(timeline.size())};
            udp.beginPacket(macIP, ANNOUNCE);
            udp.write(ack, sizeof ack);
            udp.endPacket();
            say("timeline: %u pictures (%u KB), %u stretches", (unsigned)pool.size(), (unsigned)(poolBytes / 1024), (unsigned)timeline.size());
            break;
        }
        default: break;  // 'H': only hello
        }
    }
}

// MARK: Setup and loop

void setup() {
    Serial.begin(115200);
    WiFi.mode(WIFI_STA);
    // Wi-Fi's modem sleep stays on: with Bluetooth sharing the radio, the chip aborts at start
    // without it (coex_core_enable).
    WiFi.begin(WIFI_SSID, WIFI_PASSWORD);
    udp.begin(LISTEN);
    BLEDevice::init("TILES panel bridge");
    BLEScan* scan = BLEDevice::getScan();
    scan->setAdvertisedDeviceCallbacks(new Finder());
    scan->setActiveScan(true);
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
    // The Mac quiet: rest; quiet half an hour: the panel off (it comes back with the Mac). Timed
    // from now, after receive() (a packet just in would make an earlier `now` wrap round).
    uint32_t quiet = millis() - heardAt;
    if (!resting && quiet > QUIET_MS) { resting = true; lastShown = -1; }
    if (!panelOff && powerWanted < 0 && quiet > ALONE_MS) {
        say("no Show Control for 30 minutes: panel off");
        powerWanted = 0;
    }
    link();
    pump();
    static uint32_t told = 0;
    if (now - told > 5000) {
        told = now;
        say("status: linked %d, MTU %d, replies %u, frames sent %u, answered %u, first reply %s", linked, client ? client->getMTU() : 0,
            (unsigned)notifies, (unsigned)framesSent, (unsigned)framesAnswered, firstReply);
    }
    delay(2);
}

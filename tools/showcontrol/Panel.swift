// The CoolLED Bluetooth LED panel (27" x 5", P6, standing on its end). Its protocol is the
// CoolLEDX one, as decoded by the open-source coolledx driver: frames 01 + escaped(len16 + body) + 03
// on characteristic FFF1. Every write and every reply goes to ~/Library/Logs/Show Control/panel.log,
// for the first time it's on the desk. See panel/README.md.

import AppKit
import CoreBluetooth

final class LEDPanel: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    enum Mode: UInt8 { case still = 1, left = 2, right = 3, up = 4, down = 5, snow = 6, picture = 7, laser = 8 }
    enum Colours: UInt8 { case one = 0, seven = 1, full = 2 }

    struct Found: Equatable {
        var id: UUID, name: String, rssi: Int
        var width = 0, height = 0, colours = Colours.seven, firmware = 0
    }

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var char: CBCharacteristic?
    private(set) var found: [UUID: Found] = [:]
    private(set) var connected = false
    private(set) var bluetooth = "Off"  // what CoreBluetooth says
    private(set) var writeSize = 0
    var size: (w: Int, h: Int) {  // as the panel lies in its own frame: width along the long side
        guard let id = wanted, let f = found[id], f.width > 0, f.height > 0 else { return fallbackSize }
        return (f.width, f.height)
    }
    var fallbackSize = (w: 112, h: 20)
    var onChange: (() -> Void)?
    var onReply: ((String) -> Void)?

    private(set) var wanted: UUID? = UserDefaults.standard.string(forKey: "panelID").flatMap(UUID.init) {
        didSet { UserDefaults.standard.set(wanted?.uuidString, forKey: "panelID") }
    }

    override init() {
        super.init()
        if wanted != nil { start() }  // no Bluetooth prompt until there's a panel to look for
    }

    // MARK: Finding it

    func start() {
        if central == nil { central = CBCentralManager(delegate: self, queue: .main) }
        else { scan() }
    }

    private func scan() {
        guard let c = central, c.state == .poweredOn, !connected else { return }
        c.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
    }

    func use(_ id: UUID) {
        wanted = id
        if let p = peripheral, p.identifier != id { central?.cancelPeripheralConnection(p) }
        connect()
    }

    func forget() {
        if let p = peripheral { central?.cancelPeripheralConnection(p) }
        wanted = nil
        peripheral = nil
        char = nil
        connected = false
        onChange?()
    }

    private func connect() {
        guard let c = central, c.state == .poweredOn, let id = wanted else { return }
        let p = peripheral?.identifier == id ? peripheral : c.retrievePeripherals(withIdentifiers: [id]).first
        guard let p else { scan(); return }
        peripheral = p
        p.delegate = self
        log("connecting to \(p.name ?? id.uuidString)")
        c.connect(p)
    }

    func centralManagerDidUpdateState(_ c: CBCentralManager) {
        bluetooth = [.poweredOn: "On", .poweredOff: "Off", .unauthorized: "Not allowed", .unsupported: "Not on this Mac"][c.state] ?? "Starting"
        onChange?()
        guard c.state == .poweredOn else { return }
        scan()
        connect()
    }

    func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral, advertisementData ad: [String: Any], rssi: NSNumber) {
        let name = ad[CBAdvertisementDataLocalNameKey] as? String ?? p.name ?? ""
        guard name.hasPrefix("CoolLED") || name == "iLedBike" else { return }
        var f = Found(id: p.identifier, name: name, rssi: rssi.intValue)
        // The maker data: MAC (6), height, width (2, big-endian), colour mode, firmware.
        if let m = ad[CBAdvertisementDataManufacturerDataKey] as? Data, m.count >= 11 {
            let b = [UInt8](m)
            f.height = Int(b[6])
            f.width = Int(b[7]) << 8 | Int(b[8])
            f.colours = Colours(rawValue: b[9]) ?? .seven
            f.firmware = Int(b[10])
            if found[p.identifier] == nil { log("found \(name) \(rssi) dBm maker data \(hex(b))") }
        } else if found[p.identifier] == nil {
            log("found \(name) \(rssi) dBm, no maker data")
        }
        found[p.identifier] = f
        if wanted == p.identifier, !connected { peripheral = p; connect() }
        onChange?()
    }

    func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) {
        c.stopScan()
        log("connected")
        p.discoverServices(nil)
    }

    func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        log("couldn't connect: \(error?.localizedDescription ?? "?")")
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self.connect() }
    }

    func centralManager(_ c: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        log("disconnected \(error?.localizedDescription ?? "")")
        connected = false
        char = nil
        queue.removeAll()
        busy = false
        onChange?()
        if wanted == p.identifier { DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.connect() } }
    }

    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        for s in p.services ?? [] { p.discoverCharacteristics(nil, for: s) }
    }

    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        for ch in s.characteristics ?? [] {
            log("service \(s.uuid.uuidString) characteristic \(ch.uuid.uuidString) properties \(ch.properties.rawValue)")
            guard ch.uuid == CBUUID(string: "FFF1") else { continue }
            char = ch
            if ch.properties.contains(.notify) { p.setNotifyValue(true, for: ch) }
            writeSize = p.maximumWriteValueLength(for: .withoutResponse)
            log("write size \(writeSize) without reply, \(p.maximumWriteValueLength(for: .withResponse)) with")
            connected = true
            onChange?()
            send([0x23, 0x01])  // hello
            onReady?()
        }
    }
    var onReady: (() -> Void)?

    func peripheral(_ p: CBPeripheral, didUpdateValueFor ch: CBCharacteristic, error: Error?) {
        let b = [UInt8](ch.value ?? Data())
        log("reply \(hex(b))")
        onReply?(hex(b))
        if busy { finish() }
    }

    func peripheral(_ p: CBPeripheral, didWriteValueFor ch: CBCharacteristic, error: Error?) {
        if let error { log("write failed: \(error.localizedDescription)") }
    }

    // MARK: Frames

    // 01, then the length and body with 01/02/03 escaped as 02 05/06/07, then 03.
    static func frame(_ body: [UInt8]) -> [UInt8] {
        let n = body.count
        var out: [UInt8] = [0x01]
        for b in [UInt8(n >> 8), UInt8(n & 0xff)] + body {
            if b >= 1 && b <= 3 { out += [0x02, b + 4] } else { out.append(b) }
        }
        return out + [0x03]
    }

    // A picture, a text or an animation goes in 128-byte pieces, each answered before the next:
    // cmd, 00, total length, piece number, piece length, data, XOR of all but cmd.
    static func pieces(_ cmd: UInt8, _ payload: [UInt8]) -> [[UInt8]] {
        stride(from: 0, to: max(payload.count, 1), by: 128).enumerated().map { i, start in
            let data = Array(payload[start..<min(start + 128, payload.count)])
            var body: [UInt8] = [0x00, UInt8(payload.count >> 8), UInt8(payload.count & 0xff), UInt8(i >> 8), UInt8(i & 0xff), UInt8(data.count)] + data
            body.append(body.reduce(0, ^))
            return [cmd] + body
        }
    }

    // Writes in order; one that wants an answer holds the rest until it comes (or 1 s goes by).
    private struct Write { var bytes: [UInt8]; var answered: Bool; var live: Bool }
    private var queue: [Write] = []
    private var busy = false
    private var waitID = 0

    private func enqueue(_ w: Write) {
        if w.live {  // only the newest of each live command matters; it goes between whole frames of a picture
            queue.removeAll { $0.live && $0.bytes.count > 3 && w.bytes.count > 3 && $0.bytes[3] == w.bytes[3] }
            queue.insert(w, at: 0)
        } else { queue.append(w) }
        pump()
    }

    private func pump() {
        guard !busy, let p = peripheral, let ch = char, !queue.isEmpty else { return }
        let w = queue.removeFirst()
        let withReply = w.answered && ch.properties.contains(.write)
        if !w.live { log("send \(hex(w.bytes))") }
        // Long frames go in pieces the link can carry; the panel joins them by the 01 ... 03.
        let step = max(20, p.maximumWriteValueLength(for: withReply ? .withResponse : .withoutResponse))
        for i in stride(from: 0, to: w.bytes.count, by: step) {
            p.writeValue(Data(w.bytes[i..<min(i + step, w.bytes.count)]), for: ch, type: withReply ? .withResponse : .withoutResponse)
        }
        guard w.answered, ch.properties.contains(.notify) else { pump(); return }
        busy = true
        waitID += 1
        let id = waitID
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            guard self.busy, self.waitID == id else { return }
            self.log("no answer in 1 s")
            self.finish()
        }
    }

    private func finish() {
        busy = false
        pump()
    }

    var idle: Bool { !busy && queue.isEmpty }

    // MARK: Commands

    func send(_ body: [UInt8], answered: Bool = true, live: Bool = false) {
        guard connected else { return }
        enqueue(Write(bytes: Self.frame(body), answered: answered, live: live))
    }
    func power(_ on: Bool) { send([0x09, on ? 1 : 0]) }
    func brightness(_ v: Int, live: Bool = false) { send([0x08, UInt8(max(0, min(255, v)))], answered: !live, live: live) }
    func speed(_ v: Int) { send([0x07, UInt8(max(0, min(255, v)))]) }
    func mode(_ m: Mode) { send([0x06, m.rawValue], answered: false) }
    func invert(_ on: Bool) { send([0x0C, on ? 1 : 0], answered: false, live: true) }
    // The panel's own bars: 8 heights and 8 colours (1-7: the panel's seven).
    func bars(_ heights: [UInt8], colours: [UInt8]) {
        send([0x01] + heights.prefix(8) + colours.prefix(8), answered: false, live: true)
    }
    // A picture in the panel's own frame: rgb rows of `width` x panel height.
    func picture(_ rgb: [UInt8], width: Int) {
        guard connected else { return }
        let planes = Self.planes(rgb, width: width, height: size.h)
        let payload = [UInt8](repeating: 0, count: 24) + [UInt8(planes.count >> 8), UInt8(planes.count & 0xff)] + planes
        queue.removeAll { $0.live }
        for piece in Self.pieces(0x03, payload) { enqueue(Write(bytes: Self.frame(piece), answered: true, live: false)) }
    }

    // Frames the panel loops by itself: every frame's red plane, then every green, then every blue.
    func animation(_ frames: [[UInt8]], speed: Int = 512) {
        guard connected, !frames.isEmpty else { return }
        let all = frames.map { Self.planes($0, width: size.w, height: size.h) }, third = all[0].count / 3
        let planes = (0..<3).flatMap { c in all.flatMap { $0[c * third..<(c + 1) * third] } }
        let payload = [UInt8](repeating: 0, count: 24) + [UInt8(frames.count), UInt8(speed >> 8), UInt8(speed & 0xff)] + planes
        queue.removeAll { $0.live }
        for piece in Self.pieces(0x04, payload) { enqueue(Write(bytes: Self.frame(piece), answered: true, live: false)) }
    }

    // Red, then green, then blue, one bit a pixel; column by column, 8 rows a byte, top row the high bit.
    static func planes(_ rgb: [UInt8], width: Int, height: Int) -> [UInt8] {
        let groups = (height + 7) / 8
        var out = [UInt8](repeating: 0, count: 3 * width * groups)
        for c in 0..<3 {
            for x in 0..<width {
                for y in 0..<height where rgb[(y * width + x) * 3 + c] >= 128 {
                    out[c * width * groups + x * groups + y / 8] |= 0x80 >> (y % 8)
                }
            }
        }
        return out
    }

    // MARK: Log

    private let logFile: FileHandle? = {
        let dir = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("Logs/Show Control")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("panel.log")
        if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: nil) }
        let f = try? FileHandle(forWritingTo: url)
        f?.seekToEndOfFile()
        return f
    }()
    private let stamp: DateFormatter = { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"; return f }()
    private(set) var lastLines: [String] = []

    func log(_ s: String) {
        let line = stamp.string(from: Date()) + "  " + s
        logFile?.write(Data((line + "\n").utf8))
        if let f = logFile, f.offsetInFile > 2_000_000 { f.truncateFile(atOffset: 0) }
        lastLines = Array((lastLines + [s]).suffix(6))
    }
}

func hex(_ b: [UInt8]) -> String { b.map { String(format: "%02x", $0) }.joined(separator: " ") }

// MARK: - What the panel shows

// The panel's part of the show: the song running along it, a short loop the panel plays by
// itself at the song's tempo, the cover's colours, or its own bars fed the music live. Pictures
// take a few tenths of a second to go over (loops a few seconds), so they change with the song.
// With nothing playing it shows Atlanta's weather, the time and the date.
// The panel's live state for the window (kept apart so 20 updates a second redraw only the
// pictures): brightness 0-1, turned inside out, which loop frame, and the bars when they show.
final class PanelLive: ObservableObject {
    @Published private(set) var level = 1.0
    @Published private(set) var inverted = false
    @Published private(set) var frame = 0
    private(set) var start = 0  // where a ride began: it plays from here once
    func restart() { start = frame }
    @Published private(set) var bars: NSImage?
    func update(level: Double, inverted: Bool, frame: Int, bars: NSImage?) {
        if abs(level - self.level) > 0.01 { self.level = level }
        if inverted != self.inverted { self.inverted = inverted }
        if frame != self.frame { self.frame = frame }
        if bars != nil || self.bars != nil { self.bars = bars }
    }
}

final class PanelShow: ObservableObject {
    enum Content: String, CaseIterable {
        case title, neon, plasma, rise, number, drip, sweep, tunnel, fire, helix, warp, ripple, checker, elevator, lightning, colours, bars, text, off
    }
    static let once: Set<Content> = [.elevator]  // play through once and hold the last frame
    static let loops: [Content] = [.neon, .plasma, .rise, .number, .elevator, .lightning, .drip, .sweep, .tunnel, .fire, .helix, .warp, .ripple, .checker]
    let panel = LEDPanel()

    private let d = UserDefaults.standard
    @Published var content: Content { didSet { d.set(content.rawValue, forKey: "panelContent"); redraw() } }
    // Shuffle: a different loop with each song.
    @Published var shuffle: Bool { didSet { d.set(shuffle, forKey: "panelShuffle"); if shuffle { reshuffle() } else { shuffled = nil } } }
    @Published private(set) var shuffled: Content? { didSet { if shuffled != oldValue { redraw() } } }
    // The Live page's autopilot lays its own pick over both while it runs (never saved).
    @Published var autopilot: Content? { didSet { if autopilot != oldValue { redraw() } } }
    // A pin from the Live desk lies over everything (never saved).
    @Published var pinned: Content? { didSet { if pinned != oldValue { redraw() } } }
    var showing: Content { pinned ?? unpinned }
    var unpinned: Content { autopilot ?? shuffled ?? content }
    @Published var standing: Bool { didSet { d.set(standing, forKey: "panelStanding"); redraw() } }
    @Published var flipped: Bool { didSet { d.set(flipped, forKey: "panelFlipped"); redraw() } }
    @Published var upright: Bool { didSet { d.set(upright, forKey: "panelUpright"); redraw() } }  // letters one above the next
    @Published var brightness: Int { didSet { d.set(brightness, forKey: "panelBrightness") } }
    @Published var speed: Int { didSet { d.set(speed, forKey: "panelSpeed") } }
    @Published var followTempo: Bool { didSet { d.set(followTempo, forKey: "panelTempo") } }
    let live = PanelLive()
    // The window shows the panel tab: the live part runs for the preview even with no panel.
    var previewing = false { didSet { if previewing != oldValue { liveLoop() } } }
    @Published var text: String { didSet { d.set(text, forKey: "panelText") } }
    // The panel's own colours, for when the autopilot is off (it brings its own).
    @Published var own: Bool { didSet { d.set(own, forKey: "panelOwn"); redraw() } }
    @Published var ownColours: [RGB] { didSet { d.set(ownColours.map(\.hex), forKey: "panelOwnColours"); if own { redraw() } } }
    private var palette: [RGB] { own && autopilot == nil ? ownColours : colours }
    @Published var idleInfo: Bool { didSet { d.set(idleInfo, forKey: "panelIdle"); if !playing { redraw() } } }
    @Published private(set) var idle = false  // showing the weather and time
    @Published private(set) var weather: Weather.Now?
    @Published private(set) var shown: [NSImage] = []  // what's on it (a loop's frames), as it stands in the room
    @Published private(set) var scroll: NSImage?  // the whole of a picture that runs along it
    @Published private(set) var gallery: [Content: [NSImage]] = [:]  // every loop, to pick from
    @Published private(set) var state = ""  // one line: found, connected, size
    @Published private(set) var found: [LEDPanel.Found] = []
    @Published private(set) var lines: [String] = []
    var reading: (() -> Analyzer.Reading)?

    private var title = "", artist = "", colours: [RGB] = []
    private var blackout = false, flash = false, master = 100

    init() {
        content = Content(rawValue: d.string(forKey: "panelContent") ?? "") ?? .neon
        shuffle = d.bool(forKey: "panelShuffle")
        standing = d.object(forKey: "panelStanding") as? Bool ?? true
        flipped = d.bool(forKey: "panelFlipped")
        upright = d.bool(forKey: "panelUpright")
        brightness = d.object(forKey: "panelBrightness") as? Int ?? 70
        speed = d.object(forKey: "panelSpeed") as? Int ?? 50
        followTempo = d.object(forKey: "panelTempo") as? Bool ?? true
        text = d.string(forKey: "panelText") ?? "SENTIA"
        own = d.bool(forKey: "panelOwn")
        let saved = (d.stringArray(forKey: "panelOwnColours") ?? []).compactMap(RGB.init(hex:))
        ownColours = saved.isEmpty ? [RGB(255, 0, 255), RGB(0, 255, 255)] : saved
        idleInfo = d.object(forKey: "panelIdle") as? Bool ?? true
        weatherFeed.onNow = { [weak self] w in
            self?.weather = w
            if self?.idle == true { self?.redraw() }
        }
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        panel.onChange = { [weak self] in self?.refresh() }
        panel.onReply = { [weak self] _ in self?.refresh() }
        panel.onReady = { [weak self] in
            guard let self else { return }
            self.panel.power(!self.blackout)
            (self.sentLevel, self.sentInverted, self.sentSpeed) = (-1, nil, -1)
            self.liveLoop()
            self.redraw()
        }
        refresh()
        if shuffle { reshuffle() }
        redraw()
    }

    // With no song to change it, Shuffle moves on every 3 minutes by itself.
    private var shuffledAt = Date()
    private func reshuffle() {
        shuffledAt = Date()
        shuffled = Self.loops.filter { $0 != shuffled }.randomElement()
    }

    var connected: Bool { panel.connected }
    func find() { panel.start(); refresh() }
    func use(_ id: UUID) { panel.use(id); refresh() }
    func forget() { panel.forget(); refresh() }
    func sendRaw(_ hexText: String) {
        let bytes = hexText.split(whereSeparator: { $0 == " " || $0 == "," }).compactMap { UInt8($0, radix: 16) }
        if !bytes.isEmpty { panel.send(bytes) }
    }

    private func refresh() {
        found = panel.found.values.sorted { $0.rssi > $1.rssi }
        lines = panel.lastLines
        let s = panel.size
        if panel.connected {
            let f = panel.wanted.flatMap { panel.found[$0] }
            let kind = [LEDPanel.Colours.one: "one colour", .seven: "seven colours", .full: "full colour"][f?.colours ?? .seven] ?? ""
            state = "\(f?.name ?? "Panel") · \(s.w) × \(s.h) · \(kind)"
        } else if panel.wanted != nil {
            state = panel.bluetooth == "On" ? "Looking for the panel…" : "Bluetooth: \(panel.bluetooth)"
        } else {
            state = "No panel yet"
        }
        objectWillChange.send()
        liveLoop()
    }

    // MARK: From the show

    private let weatherFeed = Weather()
    private var playing = true, quietSince: Date?, page = -1
    func playing(_ on: Bool) {
        playing = on
        quietSince = on ? nil : (quietSince ?? Date())
    }

    // Idle after 20 s of quiet; its pages turn every 20 s, which also keeps the clock right.
    // Idle after 20 s of quiet: the weather pages (20 s each), then a loop for a minute, by turns.
    private func tick() {
        let wantIdle = idleInfo && !playing && Date().timeIntervalSince(quietSince ?? Date()) > 20
        if wantIdle != idle {
            idle = wantIdle
            (page, idleLoop, idleSince) = (-1, nil, Date())
            if idle { weatherFeed.want() }
            redraw()
            return
        }
        if shuffle && !playing && !idle && Date().timeIntervalSince(shuffledAt) > 180 { reshuffle() }
        guard idle else { return }
        let at = Date().timeIntervalSince(idleSince).truncatingRemainder(dividingBy: 140)
        if at < 80 {
            if idleLoop != nil { (idleLoop, page) = (nil, -1) }
            let p = Int(at / 20)
            if p != page { page = p; draw() }
        } else if idleLoop == nil {
            // Shuffle's next, or the chosen loop (any loop when a still show is chosen).
            let last = lastIdleLoop
            idleLoop = shuffle ? Self.loops.filter { $0 != last }.randomElement() : (Self.loops.contains(showing) ? showing : Self.loops.randomElement())
            lastIdleLoop = idleLoop
            draw()
        }
        weatherFeed.want()
    }
    private var idleSince = Date(), lastIdleLoop: Content?
    @Published private(set) var idleLoop: Content?  // the loop taking its turn while nothing plays
    // What's going to the panel: the show, or while idle its loop (nil: a weather page).
    var onPanel: Content? { idle ? idleLoop : showing }

    func song(title: String, artist: String, colours: [RGB]) {
        guard title != self.title || artist != self.artist || colours != self.colours else { return }
        let newSong = title != self.title || artist != self.artist
        (self.title, self.artist, self.colours) = (title, artist, colours)
        if newSong && shuffle && !title.isEmpty { reshuffle() }
        if showing != .text && showing != .bars && !idle { redraw() }
    }

    func desk(blackout: Bool, flash: Bool, master: Int) {
        let was = self.blackout
        (self.blackout, self.flash, self.master) = (blackout, flash, master)
        if was != blackout { panel.power(!blackout) }
        step()  // Flash lands at once, not on the next tick
    }

    // MARK: Live: loops at the tempo, Flash

    private var top: Double { showing == .off || blackout ? 0 : Double(brightness * master) * 2.55 / 100 }
    private var phase = 0.0, period = 0.0
    private var eq: [Double] = [], peaks: [Double] = [], peakHeld: [Double] = []
    // A ride's last frame, sent as a still once the panel has it and has played it through
    // (its frame count at our guess of the panel's pace).
    private var hold: (frame: [UInt8], count: Int, at: Date?)?
    private var sentLevel = -1, sentInverted: Bool?, sentSpeed = -1
    private var liveTimer: Timer?

    func tempo(_ p: Double) { period = p }

    // How fast a loop plays, 0-1: the Speed slider, scaled by the tempo against 120 BPM.
    var pace: Double {
        let base = Double(speed) / 100
        guard followTempo, period > 0.25, !idle else { return base }
        return max(0.05, min(1, base * 60 / period / 120))
    }

    private func liveLoop() {
        let want = panel.connected || previewing
        guard want != (liveTimer != nil) else { return }
        liveTimer?.invalidate()
        liveTimer = want ? Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in self?.step() } : nil
    }

    // 20 times a second: the brightness, Flash as the panel turned inside out at full, a loop's
    // speed, the bars; sent to the panel when they change, and shown in the window the same way.
    private func step() {
        let dt = 0.05, r = reading?() ?? Analyzer.Reading(), music = r.playing && !idle
        let inverted = flash && !blackout
        var level = top
        if inverted { level = 255 }
        let radio = showing == .bars && !idle ? radioFrame(r, music: music, dt: dt) : nil

        if panel.connected {
            let v = Int(level.rounded())
            if abs(v - sentLevel) >= 3 || (v != sentLevel && (v == 0 || v == 255)) {
                sentLevel = v
                panel.brightness(v, live: true)
            }
            if inverted != sentInverted {
                sentInverted = inverted
                panel.invert(inverted)
            }
            let sp = Int(pace * 255)
            if abs(sp - sentSpeed) > 6 {
                sentSpeed = sp
                panel.speed(sp)
            }
            // The radio goes over as pictures, the newest each time the last has landed.
            if let radio, panel.idle {
                panel.picture(flipped ? Self.turned(radio, w: panel.size.w, h: panel.size.h) : radio, width: panel.size.w)
            }
        }
        if var h = hold, panel.connected {
            if h.at == nil, panel.idle { h.at = Date().addingTimeInterval(Double(h.count) / (3 + 12 * pace)); hold = h }
            if let at = h.at, Date() >= at {
                hold = nil
                panel.picture(h.frame, width: panel.size.w)
                panel.mode(.still)
            }
        }
        guard previewing else { return }
        phase += (3 + 12 * pace) * dt
        live.update(level: level / 255, inverted: inverted, frame: Int(phase),
                    bars: radio.flatMap { Self.view($0, w: panel.size.w, h: panel.size.h, standing: standing, length: panel.size.w) })
    }

    // MARK: The radio (Bars)

    // A car stereo's display from about 2000: segmented columns rising with the music in the
    // theme's colours, white at the tips, each peak hanging a moment then dropping, the unlit
    // segments a faint dotted grid, the BPM read out on top in a small pixel face.
    static let tiny: [Character: String] = [
        "0": "111101101101111", "1": "010110010010111", "2": "111001111100111", "3": "111001111001111", "4": "101101111001001",
        "5": "111100111001111", "6": "111100111101111", "7": "111001001001001", "8": "111101111101111", "9": "111101111001111",
        "M": "101111111101101", "L": "100100100100111", "P": "111101111100100", "B": "110101110101110", "-": "000000111000000",
    ]
    static func tinyText(_ s: String, x: Int, y: Int, at lx: Int, _ ly: Int) -> Bool {
        for (i, c) in s.enumerated() {
            let dx = lx - x - i * 4, dy = ly - y
            if dx >= 0, dx < 3, dy >= 0, dy < 5, Array(tiny[c] ?? "")[dy * 3 + dx] == "1" { return true }
        }
        return false
    }

    private func radioFrame(_ r: Analyzer.Reading, music: Bool, dt: Double) -> [UInt8] {
        let (sw, sh) = stand
        let columns = standing ? 5 : 16, width = standing ? 3 : 6
        let groups = (0..<columns).map { i in (i * 16 / columns, max(i * 16 / columns + 1, (i + 1) * 16 / columns)) }
        if eq.count != columns { eq = [Double](repeating: 0, count: columns); peaks = eq; peakHeld = eq }
        for (i, g) in groups.enumerated() {
            let v = music ? Double(r.bands[g.0..<g.1].max() ?? 0) / 255 : 0
            eq[i] = v > eq[i] ? v : max(0, eq[i] - dt * 1.6)  // up at once, down smoothly
            if eq[i] >= peaks[i] { peaks[i] = eq[i]; peakHeld[i] = 0.45 }
            else if peakHeld[i] > 0 { peakHeld[i] -= dt }
            else { peaks[i] = max(eq[i], peaks[i] - dt * 0.9) }
        }
        let ink = palette.map(Self.pure).filter { $0 != .black }
        let (low, mid) = (ink.first ?? Self.magenta, ink.dropFirst().first { $0 != ink.first } ?? Self.cyan)
        let header = standing ? 16 : 0, seg = standing ? 4 : 3  // a segment and its gap
        let segments = (sh - header) / seg, bpm = period > 0.25 && music ? "\(Int((60 / period).rounded()))" : "---"
        return scene { lx, ly, _, _ in
            if standing && ly < header {  // the readout
                if Self.tinyText(bpm, x: (sw - bpm.count * 4 + 1) / 2, y: 1, at: lx, ly) { return mid }
                if Self.tinyText("BPM", x: (sw - 11) / 2, y: 8, at: lx, ly) { return low }
                return ly == header - 2 && lx % 2 == 0 ? Self.blue : .black
            }
            let col = lx / (width + 1), inCol = lx % (width + 1)
            guard col < columns, inCol < width else { return .black }
            let fromBottom = sh - 1 - ly, k = fromBottom / seg
            guard fromBottom % seg < seg - 1, k < segments else { return .black }
            let lit = Int((eq[col] * Double(segments)).rounded()), peak = Int((peaks[col] * Double(segments)).rounded()) - 1
            let up = Double(k) / Double(segments)
            if k < lit { return up > 0.82 ? Self.white : (up > 0.55 ? mid : low) }
            if k == peak && peak >= lit { return Self.white }
            return inCol == width / 2 && fromBottom % seg == 0 ? Self.blue : .black  // the unlit grid
        }
    }

    // MARK: Drawing

    private var redrawSoon: DispatchWorkItem?
    func redraw() {
        redrawSoon?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.draw() }
        redrawSoon = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: w)
    }
    // The seven colours and white in eight bands, still: shows the size, the colour order and
    // which end is the first column.
    func test() {
        let (w, h) = panel.size
        let seven: [RGB] = [RGB(255, 0, 0), RGB(255, 255, 0), RGB(0, 255, 0), RGB(0, 255, 255), RGB(0, 0, 255), RGB(255, 0, 255), RGB(255, 255, 255)]
        var image = [UInt8](repeating: 0, count: w * h * 3)
        for x in 0..<w {
            let c = x < 2 ? RGB(255, 255, 255) : seven[min(6, x * 7 / w)]
            for y in 0..<h where x < 2 || (y > 0 && y < h - 1) {
                let i = (y * w + x) * 3
                (image[i], image[i + 1], image[i + 2]) = (c.r, c.g, c.b)
            }
        }
        shown = Self.view(image, w: w, h: h, standing: standing, length: w).map { [$0] } ?? []
        panel.picture(image, width: w)
        panel.mode(.still)
    }
    func sendText() { if content == .text { draw() } else { content = .text }; shuffle = false }

    private func draw() {
        let (w, h) = panel.size
        var (frames, width, mode) = make(onPanel)
        shown = frames.compactMap { Self.view($0, w: width, h: h, standing: standing, length: w) }
        scroll = mode == .left ? Self.view(frames[0], w: width, h: h, standing: standing, length: width) : nil
        drawGallery()
        // Turned round, a picture goes over turned half a turn and scrolls the other way, so in
        // the room it reads and moves as the window shows it.
        if flipped {
            frames = frames.map { Self.turned($0, w: width, h: h) }
            if mode == .left { mode = .right }
        }
        live.restart()
        hold = nil
        guard panel.connected else { return }
        if frames.count > 1 {
            panel.animation(frames)
            if let c = onPanel, Self.once.contains(c) { hold = (frames[frames.count - 1], frames.count, nil) }
        } else {
            panel.picture(frames[0], width: width)
            panel.mode(mode)
        }
        refresh()
    }

    // What to send for a content (nil: the idle page): its frames, their width, the mode.
    private func make(_ c: Content?) -> ([[UInt8]], Int, LEDPanel.Mode) {
        let (w, h) = panel.size
        let ink = palette.map(Self.pure).filter { $0 != .black }
        guard let c else {
            let page = idlePage(), pw = page.count / 3 / h
            return ([page], pw, pw > w ? .left : .still)
        }
        switch c {
        case .off, .bars: return ([[UInt8](repeating: 0, count: w * h * 3)], w, .still)
        case .colours: return ([Self.bands(palette.isEmpty ? [RGB(255, 0, 255), RGB(148, 171, 249)] : palette, w: w, h: h)], w, .still)
        case .title, .text:
            let words = c == .text ? text : (title.isEmpty ? "SENTIA" : artist.isEmpty ? title : "\(title) · \(artist)")
            let one = ink.first ?? RGB(255, 0, 255)
            let (image, iw) = upright && standing ? Self.cells(Array(words.uppercased()).map { (String($0), one) }, rows: h) : Self.line(words, rows: h, ink: one)
            return ([image], iw, .left)
        case .neon: return (neon(ink), w, .still)
        case .plasma: return (plasma(ink), w, .still)
        case .rise: return (rise(ink), w, .still)
        case .number: return (number(ink), w, .still)
        case .drip: return (drip(ink), w, .still)
        case .sweep: return (sweep(ink), w, .still)
        case .tunnel: return (tunnel(ink), w, .still)
        case .fire: return (fire(), w, .still)
        case .helix: return (helix(ink), w, .still)
        case .warp: return (warp(ink), w, .still)
        case .ripple: return (ripple(ink), w, .still)
        case .checker: return (checker(ink), w, .still)
        case .elevator: return (elevator(ink), w, .still)
        case .lightning: return (lightning(ink), w, .still)
        }
    }

    // Every loop in this song's colours, for the window to play side by side (never sent).
    private var galleryKey = ""
    private func drawGallery() {
        let key = "\(title)|\(artist)|\(palette)|\(standing)|\(panel.size)"
        guard key != galleryKey else { return }
        galleryKey = key
        let (w, h) = panel.size
        var all: [Content: [NSImage]] = [:]
        for c in Self.loops {
            all[c] = make(c).0.compactMap { Self.view($0, w: w, h: h, standing: standing, length: w) }
        }
        gallery = all
    }

    // MARK: Pictures (rgb rows in the panel's own frame)

    // The nearest of the panel's seven: each channel on if it's at least half the brightest.
    static func pure(_ c: RGB) -> RGB {
        let m = max(c.level, 1)
        return RGB(Int(c.r) * 2 >= m ? 255 : 0, Int(c.g) * 2 >= m ? 255 : 0, Int(c.b) * 2 >= m ? 255 : 0)
    }

    // The colours in solid bands along the length, each the nearest of the panel's seven,
    // dithered one into the next only where they meet.
    static func bands(_ c: [RGB], w: Int, h: Int) -> [UInt8] {
        let bayer: [Double] = [0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5].map { ($0 + 0.5) / 16 }
        let pc = c.map(pure)
        var out = [UInt8](repeating: 0, count: w * h * 3)
        for x in 0..<w {
            let t = Double(x) / Double(max(w - 1, 1)) * Double(max(pc.count - 1, 1))
            let i0 = min(Int(t), pc.count - 1), f = max(0, min(1, (t - Double(i0) - 0.3) / 0.4))
            for y in 0..<h {
                let px = f > bayer[(y % 4) * 4 + x % 4] ? pc[min(i0 + 1, pc.count - 1)] : pc[i0], i = (y * w + x) * 3
                (out[i], out[i + 1], out[i + 2]) = (px.r, px.g, px.b)
            }
        }
        return out
    }

    // Words along the panel, one pixel at a time (no smoothing: the panel has no greys); Exo 2,
    // as Sora's strokes vanish at 16 px.
    static func line(_ s: String, rows: Int, ink: RGB) -> ([UInt8], Int) {
        let text = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: fromContext(font(for: s, size: CGFloat(rows) * 0.8))))
        let width = Int(CTLineGetTypographicBounds(text, nil, nil, nil).rounded(.up)) + rows
        return (render(width: width, height: rows, ink: ink) { ctx in
            ctx.textPosition = CGPoint(x: CGFloat(rows) / 2, y: CGFloat(rows) * 0.22)
            CTLineDraw(text, ctx)
        }, width)
    }

    static func font(for s: String, size: CGFloat) -> CTFont { CTFontCreateWithName("Exo2.0-SemiBold" as CFString, size, nil) }

    // Upright cells one above the next, for the panel standing (a letter, "72°", "NOV"), each
    // shrunk to fit the width: drawn as it stands, then turned into the panel's frame (its first
    // column at the top, as view() shows it).
    static func cells(_ items: [(String, RGB)], rows: Int, gap: Int = 0, scale: CGFloat = 0.75) -> ([UInt8], Int) {
        let step = rows + gap, tall = items.count * step + rows
        var upright = [UInt8](repeating: 0, count: rows * tall * 3)
        for (i, (text, ink)) in items.enumerated() where !text.isEmpty {
            var size = CGFloat(rows) * scale
            var l = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: fromContext(font(for: text, size: size))))
            var lw = CGFloat(CTLineGetTypographicBounds(l, nil, nil, nil))
            if lw > CGFloat(rows) {
                size *= CGFloat(rows) / lw
                l = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: fromContext(font(for: text, size: size))))
                lw = CGFloat(CTLineGetTypographicBounds(l, nil, nil, nil))
            }
            let cell = render(width: rows, height: tall, ink: ink) { ctx in
                ctx.textPosition = CGPoint(x: (CGFloat(rows) - lw) / 2, y: CGFloat(tall - (i + 1) * step) + (CGFloat(rows) - size * 0.75) / 2)
                CTLineDraw(l, ctx)
            }
            for j in 0..<upright.count where cell[j] > 0 { upright[j] = cell[j] }
        }
        var out = [UInt8](repeating: 0, count: tall * rows * 3)
        for ly in 0..<tall {
            for lx in 0..<rows {
                let s = (ly * rows + lx) * 3, t = ((rows - 1 - lx) * tall + ly) * 3
                (out[t], out[t + 1], out[t + 2]) = (upright[s], upright[s + 1], upright[s + 2])
            }
        }
        return (out, tall)
    }

    // CoreText draws in the attributes' colour (black) unless told to use the context's.
    private static func fromContext(_ font: CTFont) -> [NSAttributedString.Key: Any] {
        [.font: font, NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true]
    }

    private static func render(width: Int, height: Int, ink: RGB, _ draw: (CGContext) -> Void) -> [UInt8] {
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        rgba.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return }
            ctx.setShouldAntialias(false)
            ctx.setShouldSmoothFonts(false)
            ctx.setFillColor(CGColor(red: CGFloat(ink.r) / 255, green: CGFloat(ink.g) / 255, blue: CGFloat(ink.b) / 255, alpha: 1))
            draw(ctx)
        }
        var out = [UInt8](repeating: 0, count: width * height * 3)
        for i in 0..<(width * height) {
            for c in 0..<3 { out[i * 3 + c] = rgba[i * 4 + c] >= 128 ? 255 : 0 }
        }
        return out
    }

    static func turned(_ p: [UInt8], w: Int, h: Int) -> [UInt8] {
        var out = p
        for i in 0..<(w * h) {
            let j = w * h - 1 - i
            (out[j * 3], out[j * 3 + 1], out[j * 3 + 2]) = (p[i * 3], p[i * 3 + 1], p[i * 3 + 2])
        }
        return out
    }

    // The picture as it stands in the room (first column at the top when standing), the panel's
    // length of it; a longer one scrolls along there.
    static func view(_ p: [UInt8], w: Int, h: Int, standing: Bool, length: Int) -> NSImage? {
        let shown = min(w, length)
        let (vw, vh) = standing ? (h, shown) : (shown, h)
        var rgb = [UInt8](repeating: 0, count: vw * vh * 3)
        for x in 0..<shown {
            for y in 0..<h {
                let (vx, vy) = standing ? (h - 1 - y, x) : (x, y)
                let s = (y * w + x) * 3, t = (vy * vw + vx) * 3
                (rgb[t], rgb[t + 1], rgb[t + 2]) = (p[s], p[s + 1], p[s + 2])
            }
        }
        guard let provider = CGDataProvider(data: Data(rgb) as CFData),
              let image = CGImage(width: vw, height: vh, bitsPerComponent: 8, bitsPerPixel: 24, bytesPerRow: vw * 3,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: 0), provider: provider,
                                  decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: vw, height: vh))
    }
}

// MARK: - Loops and the idle pages

extension PanelShow {
    static let bayer: [Double] = [0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5].map { ($0 + 0.5) / 16 }
    static let magenta = RGB(255, 0, 255), cyan = RGB(0, 255, 255), blue = RGB(0, 0, 255), white = RGB(255, 255, 255)
    static let frameCount = 12

    // The size as it stands in the room.
    private var stand: (w: Int, h: Int) { let s = panel.size; return standing ? (s.h, s.w) : (s.w, s.h) }

    // A frame drawn as it stands ((0, 0) top left), given the panel's own (x, y) too.
    private func scene(_ px: (_ lx: Int, _ ly: Int, _ x: Int, _ y: Int) -> RGB) -> [UInt8] {
        let (w, h) = panel.size
        var out = [UInt8](repeating: 0, count: w * h * 3)
        for y in 0..<h {
            for x in 0..<w {
                let (lx, ly) = standing ? (h - 1 - y, x) : (x, y)
                let c = px(lx, ly, x, y), i = (y * w + x) * 3
                (out[i], out[i + 1], out[i + 2]) = (c.r, c.g, c.b)
            }
        }
        return out
    }

    // An image of any length centred on the panel's length (cut if longer).
    private func fit(_ p: [UInt8], width iw: Int) -> [UInt8] {
        let (w, h) = panel.size
        var lo = iw, hi = -1
        for x in 0..<iw { for y in 0..<h where p[(y * iw + x) * 3 ..< (y * iw + x) * 3 + 3].contains(where: { $0 > 0 }) { lo = min(lo, x); hi = max(hi, x) } }
        var out = [UInt8](repeating: 0, count: w * h * 3)
        guard hi >= lo else { return out }
        let off = (w - (hi - lo + 1)) / 2 - lo
        for y in 0..<h {
            for x in 0..<w where x - off >= 0 && x - off < iw {
                let s = (y * iw + x - off) * 3, t = (y * w + x) * 3
                (out[t], out[t + 1], out[t + 2]) = (p[s], p[s + 1], p[s + 2])
            }
        }
        return out
    }

    private var seed: Int { (title + artist).unicodeScalars.reduce(7) { $0 &* 31 &+ Int($1.value) } & 0x7fff_ffff }
    private func pair(_ ink: [RGB], _ a: RGB, _ b: RGB) -> (RGB, RGB) {
        let first = ink.first ?? a
        return (first, ink.dropFirst().first { $0 != first } ?? (first == b ? a : b))
    }

    // A neon sign in the rain: the word (picked by the song) lit in the cover's colour with a
    // dotted glow in the second, one letter flickering out now and then, rain falling past.
    func neon(_ ink: [RGB]) -> [[UInt8]] {
        let words = ["NIGHT", "OPEN", "HOTEL", "NEON", "DREAM", "CITY", "RAIN", "LIVE", "BAR", "24H", "LOVE", "DRIVE"]
        let word = words[seed % words.count], (w, h) = panel.size
        let (tube, glow) = pair(ink, Self.magenta, Self.cyan)
        let (raw, rw) = standing ? Self.cells(word.map { (String($0), Self.white) }, rows: h, gap: 1) : Self.line(word, rows: h, ink: Self.white)
        let sign = fit(raw, width: rw)
        let lit = { (x: Int, y: Int) in x >= 0 && x < w && y >= 0 && y < h && sign[(y * w + x) * 3] > 0 }
        // Which character a column belongs to, for the flicker (standing: one per cell).
        var first = w
        for x in 0..<w { for y in 0..<h where lit(x, y) { first = min(first, x) } }
        let out = standing ? (seed / 7) % max(1, word.count) : -1, (sw, sh) = stand
        let drops = (0..<9).map { i in ((seed / (i + 3)) % sw, (seed / (i + 11)) % sh, 1 + i % 2) }
        return (0..<Self.frameCount).map { f in
            let dark = f == 7 || f == 9
            return scene { lx, ly, x, y in
                if lit(x, y) {
                    if dark && (out < 0 || (x - first) / (h + 1) == out) { return .black }
                    return tube
                }
                let near = lit(x - 1, y) || lit(x + 1, y) || lit(x, y - 1) || lit(x, y + 1)
                if near && !dark && (x + y) % 2 == 0 { return glow }
                for (dx, dy, k) in drops where lx == dx {
                    let head = (dy + f * k * sh / Self.frameCount) % sh
                    if ly <= head && head - ly < 3 { return Self.blue }
                }
                return .black
            }
        }
    }

    // The old consoles' plasma, the cover's colours dithered into the panel's seven.
    func plasma(_ ink: [RGB]) -> [[UInt8]] {
        let pal = [RGB.black] + (ink.isEmpty ? [Self.blue, Self.magenta, Self.cyan] : ink), (sw, sh) = stand
        let cx = Double(sw) / 2, cy = Double(sh) / 2
        return (0..<Self.frameCount).map { f in
            let t = Double(f) / Double(Self.frameCount) * 2 * .pi
            return scene { lx, ly, _, _ in
                let x = Double(lx), y = Double(ly), r = ((x - cx) * (x - cx) + (y - cy) * (y - cy)).squareRoot()
                let v = (sin(x * 0.4 + t) + sin(y * 0.13 - t) + sin(r * 0.3 - 2 * t) + 3) / 6
                let at = pow(v, 1.8) * Double(pal.count - 1), i = Int(at)  // more dark, so the shapes read
                return at - Double(i) > Self.bayer[(ly % 4) * 4 + lx % 4] ? pal[min(i + 1, pal.count - 1)] : pal[i]
            }
        }
    }

    // 1113 up the panel: a scan line draws it in, a band of colour runs down through it, it
    // glitches (slices shoved aside, red and blue split apart), then holds lit with its glow.
    func number(_ ink: [RGB]) -> [[UInt8]] {
        let (w, h) = panel.size, (sw, sh) = stand
        let (raw, rw) = standing ? Self.cells("1113".map { (String($0), Self.white) }, rows: h, gap: 6, scale: 1.05) : Self.line("1113", rows: h, ink: Self.white)
        let sign = fit(raw, width: rw)
        // The number as it stands.
        let lit = { (lx: Int, ly: Int) -> Bool in
            guard lx >= 0, lx < sw, ly >= 0, ly < sh else { return false }
            let (x, y) = self.standing ? (ly, h - 1 - lx) : (lx, ly)
            return sign[(y * w + x) * 3] > 0
        }
        let (a, b) = pair(ink, Self.magenta, Self.cyan)
        let wave = [a, b, Self.white, b]
        return (0..<16).map { f in
            scene { lx, ly, _, _ in
                let on = lit(lx, ly), edge = !on && (lit(lx - 1, ly) || lit(lx + 1, ly) || lit(lx, ly - 1) || lit(lx, ly + 1))
                switch f {
                case 0...3:  // drawn in from the top
                    let scan = (f + 1) * sh / 4
                    if abs(ly - scan) < 1 { return Self.white }
                    return on && ly < scan ? a : .black
                case 4...9:  // a band of colour runs down it
                    if on { return wave[((ly / 5 - (f - 4) * 2) % wave.count + wave.count) % wave.count] }
                    return edge && (lx + ly) % 2 == 0 ? b : .black
                case 10, 11:  // slices shoved aside, red and blue apart
                    let shove = (ly / 7) % 3 == (f == 10 ? 1 : 2) ? (f == 10 ? 2 : -3) : 0
                    let r = lit(lx - shove - 1, ly), bl = lit(lx - shove + 1, ly)
                    return RGB(r ? 255 : 0, 0, bl ? 255 : 0)
                default:  // held, lit, the glow breathing
                    if on { return a }
                    return edge && (f % 2 == 0 || (lx + ly) % 2 == 0) ? b : .black
                }
            }
        }
    }

    // Motes of light rising through a low blue haze.
    func rise(_ ink: [RGB]) -> [[UInt8]] {
        let (a, b) = pair(ink, Self.white, Self.cyan), (sw, sh) = stand
        let motes = (0..<16).map { i in ((seed / (i + 2) + i * 5) % max(1, sw - 1), (seed / (i + 5) + i * 37) % sh, 1 + i % 2, i % 3 == 0 ? b : a) }
        return (0..<Self.frameCount).map { f in
            scene { lx, ly, _, _ in
                for (mx, my, k, c) in motes {
                    let y = ((my - f * k * sh / Self.frameCount) % sh + sh) % sh
                    if lx >= mx && lx <= mx + 1 && ly >= y && ly <= y + 1 { return c }
                    if lx == mx && ly > y + 2 && ly < y + 2 + 4 * k && (ly - y) % 2 == 1 { return c }
                }
                let haze = Double(ly) / Double(sh)
                return Self.bayer[(ly % 4) * 4 + lx % 4] < haze * haze * 0.35 ? Self.blue : .black
            }
        }
    }

    // With nothing playing: Atlanta's temperature and the time, the date, the sky, then today's
    // high and low.
    func idlePage() -> [UInt8] {
        let (w, h) = panel.size, now = Date(), cal = Calendar.current
        let two = { (n: Int) in String(format: "%02d", n) }
        let c = cal.dateComponents([.hour, .minute, .month, .day, .weekday], from: now)
        let wx = weather
        let items: [(String, RGB)]
        switch max(page, 0) {
        case 0: items = [("ATL", Self.cyan), (wx.map { "\($0.temp)°" } ?? "--", Self.magenta), (two(c.hour ?? 0), Self.white), (two(c.minute ?? 0), Self.white)]
        case 1: items = [(cal.shortMonthSymbols[(c.month ?? 1) - 1].uppercased(), Self.magenta), ("\(c.day ?? 1)", Self.white),
                         (cal.shortWeekdaySymbols[(c.weekday ?? 1) - 1].uppercased(), Self.cyan)]
        case 2: items = (wx.map { Weather.word($0.code) } ?? "SKY").map { (String($0), Self.cyan) }
        default: items = [("HI", Self.magenta), (wx.map { "\($0.high)" } ?? "--", Self.white), ("LO", Self.cyan), (wx.map { "\($0.low)" } ?? "--", Self.white)]
        }
        if standing {
            let (p, pw) = Self.cells(items, rows: h, gap: max(page, 0) == 2 ? 0 : 3)
            return fit(p, width: pw)
        }
        let words = items.map(\.0).joined(separator: " ")
        let (p, pw) = Self.line(words, rows: h, ink: Self.cyan)
        return pw <= w ? fit(p, width: pw) : p
    }
}

// Atlanta's weather from Open-Meteo (free, no key), asked at most every 15 minutes and only
// while the panel shows it.
final class Weather {
    struct Now: Equatable { var temp: Int, code: Int, high: Int, low: Int }
    var onNow: ((Now) -> Void)?
    private var askedAt = Date.distantPast

    func want() {
        guard Date().timeIntervalSince(askedAt) > 900 else { return }
        askedAt = Date()
        let url = URL(string: "https://api.open-meteo.com/v1/forecast?latitude=33.749&longitude=-84.388&current=temperature_2m,weather_code"
                      + "&daily=temperature_2m_max,temperature_2m_min&temperature_unit=fahrenheit&timezone=America%2FNew_York&forecast_days=1")!
        URLSession.shared.dataTask(with: url) { data, _, _ in
            guard let data, let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let c = j["current"] as? [String: Any], let d = j["daily"] as? [String: Any],
                  let t = c["temperature_2m"] as? Double, let code = c["weather_code"] as? Int,
                  let hi = (d["temperature_2m_max"] as? [Double])?.first, let lo = (d["temperature_2m_min"] as? [Double])?.first else {
                DispatchQueue.main.async { self.askedAt = Date().addingTimeInterval(-840) }  // try again in a minute
                return
            }
            let now = Now(temp: Int(t.rounded()), code: code, high: Int(hi.rounded()), low: Int(lo.rounded()))
            DispatchQueue.main.async { self.onNow?(now) }
        }.resume()
    }

    // The weather code as one short word, five letters at most (one a cell up the panel).
    static func word(_ code: Int) -> String {
        switch code {
        case 0, 1: return "CLEAR"
        case 2, 3: return "CLOUD"
        case 45, 48: return "FOG"
        case 71...77, 85, 86: return "SNOW"
        case 95...99: return "STORM"
        default: return "RAIN"
        }
    }
}

// MARK: - More loops (to pick from)

extension PanelShow {
    private func loop(_ n: Int = PanelShow.frameCount, _ px: (_ f: Int, _ t: Double, _ lx: Int, _ ly: Int, _ sw: Int, _ sh: Int) -> RGB) -> [[UInt8]] {
        let (sw, sh) = stand
        return (0..<n).map { f in
            let t = Double(f) / Double(n) * 2 * .pi
            return scene { lx, ly, _, _ in px(f, t, lx, ly, sw, sh) }
        }
    }
    private func dither(_ lx: Int, _ ly: Int, _ v: Double) -> Bool { v > Self.bayer[(ly % 4) * 4 + lx % 4] }

    // Streams falling down the panel: a white head, a tail fading out behind it.
    func drip(_ ink: [RGB]) -> [[UInt8]] {
        let (a, _) = pair(ink, Self.cyan, Self.blue), (sw, sh) = stand
        let streams = (0..<9).map { i in ((seed / (i + 2) + i * 7) % sw, (seed / (i + 9) + i * 41) % sh, 1 + (i % 3 == 0 ? 1 : 0)) }
        return loop { f, _, lx, ly, _, _ in
            for (x, y0, k) in streams where lx == x {
                let head = (y0 + f * k * sh / Self.frameCount) % sh, back = (head - ly + sh) % sh
                if back == 0 { return Self.white }
                if back < 5 { return a }
                if back < 22 && dither(lx, ly, 1 - Double(back) / 22) { return a }
            }
            return .black
        }
    }

    // A bar of light sweeping up and down, its trail dithered out behind.
    func sweep(_ ink: [RGB]) -> [[UInt8]] {
        let (a, b) = pair(ink, Self.magenta, Self.blue)
        return loop(16) { f, _, lx, ly, _, sh in
            let span = Double(sh - 6), p = Double(f) / 8, pos = (p < 1 ? p : 2 - p) * span, down = p < 1
            let d = (Double(ly) - pos) * (down ? -1 : 1)  // how far behind the bar
            if d >= -3 && d <= 3 { return abs(d) < 1.5 ? Self.white : a }
            if d > 3 && d < 30 && dither(lx, ly, 1 - (d - 3) / 27) { return b }
            return .black
        }
    }

    // Rings rushing out of the middle, the old tunnel.
    func tunnel(_ ink: [RGB]) -> [[UInt8]] {
        let (a, b) = pair(ink, Self.magenta, Self.cyan)
        return loop { f, _, lx, ly, sw, sh in
            let dx = abs(Double(lx) - Double(sw - 1) / 2) * 2.5, dy = abs(Double(ly) - Double(sh - 1) / 2)
            let r = max(dx, dy), v = log(r + 2) * 5 - Double(f) / Double(Self.frameCount) * 4
            let ring = Int(v.rounded(.down)), part = v - Double(ring)
            guard part < 0.45 else { return .black }
            return ((ring % 4) + 4) % 4 == 0 ? Self.white : (ring % 2 == 0 ? b : a)
        }
    }

    // Fire licking up from the bottom, in fire's own colours.
    func fire() -> [[UInt8]] {
        let pal = [RGB.black, RGB(255, 0, 0), RGB(255, 255, 0), Self.white]
        return loop { _, t, lx, ly, sw, sh in
            let x = Double(lx), y = Double(ly), up = y / Double(sh)
            let lick = sin(x * 0.9 + y * 0.32 + 2 * t) + sin(x * 0.45 - y * 0.21 + 3 * t) + sin(y * 0.13 + t)
            let heat = pow(up, 1.6) * 1.25 + lick * 0.16 - 0.1 - abs(x - Double(sw) / 2) / Double(sw) * 0.3
            let at = max(0, min(0.999, heat)) * Double(pal.count - 1), i = Int(at)
            return dither(lx, ly, at - Double(i)) ? pal[min(i + 1, pal.count - 1)] : pal[i]
        }
    }

    // Two strands twisting up the panel, rungs between, the far side dimmer.
    func helix(_ ink: [RGB]) -> [[UInt8]] {
        let (a, b) = pair(ink, Self.magenta, Self.cyan)
        return loop { _, t, lx, ly, sw, _ in
            let c = Double(sw - 1) / 2, amp = Double(sw) * 0.38, ph = Double(ly) * 0.13 - t
            let x1 = c + amp * sin(ph), x2 = c - amp * sin(ph), front1 = cos(ph) > 0
            let x = Double(lx)
            for (sx, col, front) in [(x1, a, front1), (x2, b, !front1)] where abs(x - sx) < 1.3 {
                return front || (lx + ly) % 2 == 0 ? col : .black
            }
            if ly % 7 == 0 && x > min(x1, x2) && x < max(x1, x2) && (lx % 2 == 0) { return Self.white }
            return .black
        }
    }

    // Stars streaking out from the middle, both ways along the panel.
    func warp(_ ink: [RGB]) -> [[UInt8]] {
        let (a, _) = pair(ink, Self.cyan, Self.magenta), (sw, sh) = stand
        let stars = (0..<22).map { i in ((seed / (i + 3) + i * 3) % sw, Double((seed / (i + 13) + i * 29) % 100) / 100, i % 2 == 0) }
        return loop { f, _, lx, ly, _, _ in
            let half = Double(sh) / 2
            for (x, p0, upward) in stars where lx == x {
                let p = (p0 + Double(f) / Double(Self.frameCount)).truncatingRemainder(dividingBy: 1)
                let dist = p * p * half, tail = 1 + p * 9
                let off = upward ? half - Double(ly) : Double(ly) - half
                if off >= dist - tail && off <= dist { return off > dist - 1.5 ? Self.white : a }
            }
            return .black
        }
    }

    // Rings spreading from two drops, where they cross brighter.
    func ripple(_ ink: [RGB]) -> [[UInt8]] {
        let (a, b) = pair(ink, Self.blue, Self.cyan)
        return loop { _, t, lx, ly, sw, sh in
            let x = Double(lx) - Double(sw) / 2
            let r1 = (x * x + pow(Double(ly) - Double(sh) * 0.3, 2)).squareRoot(), r2 = (x * x + pow(Double(ly) - Double(sh) * 0.72, 2)).squareRoot()
            let v = sin(r1 * 0.45 - t) + sin(r2 * 0.45 - t)
            if v > 1.3 { return Self.white }
            if v > 0.6 { return b }
            return dither(lx, ly, (v + 0.2) * 0.6) ? a : .black
        }
    }

    // The old consoles' checkerboard, rolling along the panel and swaying.
    func checker(_ ink: [RGB]) -> [[UInt8]] {
        let (a, b) = pair(ink, Self.magenta, Self.blue)
        return loop { f, t, lx, ly, _, _ in
            let u = Double(lx) + 3 * sin(Double(ly) * 0.09 + t), v = Double(ly) + Double(f) * 10 / Double(Self.frameCount)
            let cell = Int((u / 5).rounded(.down)) + Int((v / 5).rounded(.down))
            return cell % 2 == 0 ? a : (dither(lx, ly, 0.25) ? b : .black)
        }
    }

    // A lit car riding up its shaft at night, floors streaming down past it, its display
    // reading ML, P3 to P6, 7 to 11; it pulls away slowly, slows into 11 and stops there.
    static let floorNames = ["ML", "P3", "P4", "P5", "P6", "7", "8", "9", "10", "11"]
    func elevator(_ ink: [RGB]) -> [[UInt8]] {
        let (floors, car) = pair(ink, Self.magenta, Self.cyan)
        let font: [Character: String] = ["0": "111101101101111", "1": "010110010010111", "2": "111001111100111", "3": "111001111001111",
                                         "4": "101101111001001", "5": "111100111001111", "6": "111100111101111", "7": "111001001001001",
                                         "8": "111101111101111", "9": "111101111001111", "M": "101111111101101", "L": "100100100100111",
                                         "P": "111101111100100"]
        let glyph = { (c: Character, x: Int, y: Int) in x >= 0 && x < 3 && y >= 0 && y < 5 && Array(font[c] ?? "")[y * 3 + x] == "1" }
        let gap = 28, n = 20, last = Double(Self.floorNames.count - 1)
        return loop(n) { f, _, lx, ly, sw, sh in
            let t = Double(f) / Double(n - 1), at = last * (1 - cos(t * .pi)) / 2  // floors gone by, eased
            if lx <= 1 || lx >= sw - 2 { return dither(lx, ly, 0.35) ? Self.blue : .black }  // the shaft
            let top = sh * 34 / 100, bottom = top + 36, cx = sw / 2
            if ly >= top && ly <= bottom && lx >= 3 && lx <= sw - 4 {
                if ly == top || ly == bottom || lx == 3 || lx == sw - 4 { return Self.white }
                if ly >= top + 3 && ly <= top + 9 {  // the floor display
                    let name = Array(Self.floorNames[Int(at.rounded())]), x0 = name.count == 1 ? cx - 2 : cx - 4
                    for (i, c) in name.enumerated() where glyph(c, lx - x0 - i * 4, ly - top - 4) { return RGB(255, 0, 0) }
                    return .black
                }
                if lx == cx && ly > top + 11 { return car }  // the doors' seam
                return dither(lx, ly, 0.22) ? car : .black
            }
            let off = (ly + Int(at * Double(gap))) % gap
            if off == 0 || (off == 1 && lx % 2 == 0) { return floors }
            return .black
        }
    }

    // A bolt crawling down and branching, the sky flashing, the bolt fading through to the
    // clouds; a new bolt with each song.
    func lightning(_ ink: [RGB]) -> [[UInt8]] {
        let (glow, clouds) = pair(ink, Self.cyan, Self.blue), (sw, sh) = stand
        var r = UInt64(seed) | 1
        let next = { (n: Int) -> Int in r = r &* 6364136223846793005 &+ 1442695040888963407; return Int((r >> 33) % UInt64(n)) }
        var path = [Int](repeating: sw / 2, count: sh)
        for y in 1..<sh { path[y] = max(2, min(sw - 3, path[y - 1] + next(3) - 1 + (next(9) == 0 ? (next(2) == 0 ? -2 : 2) : 0))) }
        let fork = sh * 36 / 100 + next(max(1, sh / 5))
        var branch = [Int](repeating: -1, count: sh)
        branch[fork] = path[fork]
        let away = path[fork] < sw / 2 ? 1 : -1  // the fork leans towards the open side
        for y in (fork + 1)..<min(sh, fork + 22) { branch[y] = max(0, min(sw - 1, branch[y - 1] + (next(3) == 0 ? away : 0))) }
        return loop { f, _, lx, ly, _, _ in
            let grown = f < 4 ? (f + 1) * sh / 4 : sh
            let bolt = ly < grown && (lx == path[ly] || (f == 4 && abs(lx - path[ly]) == 1) || (f >= 2 && ly > fork && lx == branch[ly]))
            let sky = ly < 14 && dither(lx, ly, 0.5 - Double(ly) / 28)
            switch f {
            case 0...3: return bolt ? (ly > grown - 4 ? Self.white : glow) : (sky ? clouds : .black)
            case 4: return bolt || dither(lx, ly, 0.55) ? Self.white : .black  // the sky lights up
            case 5: return bolt || sky ? Self.white : .black
            case 6, 7: return bolt ? glow : (sky ? clouds : .black)
            case 8, 9: return bolt && dither(lx, ly, f == 8 ? 0.8 : 0.4) ? clouds : (sky ? clouds : .black)
            default: return sky ? clouds : .black
            }
        }
    }
}

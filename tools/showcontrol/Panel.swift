// The CoolLED Bluetooth LED panel (27" x 5", P6, standing on its end). Its protocol is the
// CoolLEDX one, as decoded by the open-source coolledx driver: frames 01 + escaped(len16 + body) + 03
// on characteristic FFF1. Every write and every reply goes to ~/Library/Logs/Show Control/panel.log,
// for the first time it's on the desk. See panel/README.md.

import AppKit
import CoreBluetooth
import EventKit

final class LEDPanel: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    enum Mode: UInt8 { case still = 1, left = 2, right = 3, up = 4, down = 5, snow = 6, picture = 7, laser = 8 }
    enum Colours: UInt8 { case one = 0, seven = 1, full = 2, ux = 3, clock = 4 }

    struct Found: Equatable {
        var id: UUID, name: String, rssi: Int
        var width = 0, height = 0, colours = Colours.seven, firmware = 0
    }

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var char: CBCharacteristic?
    private(set) var found: [UUID: Found] = [:]
    private(set) var bleConnected = false  // our own Bluetooth link
    // Through the bridge (an ESP32 beside the panel, on Wi-Fi) when it's heard; else Bluetooth.
    let bridge = PanelBridge()
    var viaBridge: Bool { Date().timeIntervalSince(bridge.heardAt) < 6 }
    var connected: Bool { bleConnected || viaBridge }
    private(set) var bluetooth = "Off"  // what CoreBluetooth says
    private(set) var writeSize = 0
    var size: (w: Int, h: Int) {  // as the panel lies in its own frame: width along the long side
        if viaBridge { return bridge.size }
        guard let id = wanted, let f = found[id], f.width > 0, f.height > 0 else { return fallbackSize }
        return (f.width, f.height)
    }
    var fallbackSize = (w: 96, h: 16)
    // The UX panels (CoolLEDUX and kin) take the other protocol: commands 04 brightness, 05 on/off,
    // and everything drawn goes as one compressed program in 12-bit colour, then 1A to play it.
    var ux: Bool {
        if viaBridge { return true }
        guard let id = wanted, let f = found[id] else { return false }
        return f.colours == .ux || ["CoolLEDUX", "iLedClock", "iLedOpen", "iLedHat", "iDevilEyes"].contains { f.name.hasPrefix($0) }
    }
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
        guard let c = central, c.state == .poweredOn, !bleConnected, !viaBridge else { return }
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
        bleConnected = false
        onChange?()
    }

    private func connect() {
        guard !viaBridge, let c = central, c.state == .poweredOn, let id = wanted else { return }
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
        // The maker data, after its 2-byte company ID: MAC (6), height, width (2, big-endian),
        // colour mode, firmware.
        if let m = ad[CBAdvertisementDataManufacturerDataKey] as? Data, m.count >= 13 {
            let b = Array([UInt8](m).dropFirst(2))
            f.height = Int(b[6])
            f.width = Int(b[7]) << 8 | Int(b[8])
            f.colours = Colours(rawValue: b[9]) ?? .seven
            f.firmware = Int(b[10])
            if found[p.identifier] == nil { log("found \(name) \(rssi) dBm maker data \(hex(b)): \(f.width) x \(f.height), colour mode \(b[9])") }
        } else if found[p.identifier] == nil {
            log("found \(name) \(rssi) dBm, no maker data")
        }
        found[p.identifier] = f
        if wanted == p.identifier, !bleConnected, !viaBridge { peripheral = p; connect() }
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
        bleConnected = false
        char = nil
        queue.removeAll()
        resume = nil
        lastBlock = []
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
            bleConnected = true
            onChange?()
            if !ux { send([0x23, 0x01]) }  // hello (the UX panels don't answer it)
            onReady?()
        }
    }
    var onReady: (() -> Void)?

    func peripheral(_ p: CBPeripheral, didUpdateValueFor ch: CBCharacteristic, error: Error?) {
        let b = [UInt8](ch.value ?? Data())
        log("reply \(hex(b))")
        onReply?(hex(b))
        let body = Self.unframe(b)
        if body == [ux ? 0x05 : 0x09, 0], let d = darkDone { darkDone = nil; d() }  // it's off
        if body.count > 1 && body[0] == 0x03 && body.last == 0x04 { corrupt += 1 }
        // A data answer is 03, 00, the piece (2), the status.
        let piece = body.count >= 4 ? Int(body[2]) << 8 | Int(body[3]) : -1
        // A start answered 02 01 gets no data answer (the panel won't take the data): done too.
        let refused = expectingPiece != nil && body.count >= 2 && body[0] == 0x02 && body[1] == 0x01
        let matches = refused || (expecting == nil || body.first == expecting) && (expectingPiece == nil || piece == expectingPiece)
        if waiting && matches {
            unanswered = 0
            if expectingPiece != nil { framePace = max(0.07, framePace * 0.96) }
            if writing { answeredEarly = true } else { settle() }
        }
    }

    func peripheral(_ p: CBPeripheral, didWriteValueFor ch: CBCharacteristic, error: Error?) {
        if let error { log("write failed: \(error.localizedDescription)") }
    }

    // MARK: Frames

    private(set) var corrupt = 0  // data pieces the panel said came wrong
    private var fullCount = 0, fullLogged = Date.distantPast  // writes that found the link full

    // A reply's body: the 01 and 03 off, unescaped, the length off.
    static func unframe(_ b: [UInt8]) -> [UInt8] {
        guard b.count >= 4, b.first == 0x01, b.last == 0x03 else { return [] }
        var out = [UInt8](), i = 1
        while i < b.count - 1 {
            if b[i] == 0x02, i + 1 < b.count - 1 { out.append(b[i + 1] - 4); i += 2 } else { out.append(b[i]); i += 1 }
        }
        return Array(out.dropFirst(2))
    }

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
    private struct Write {
        var bytes: [UInt8]; var answered: Bool; var live: Bool; var wait = 1.0, after = 0.0, expect: UInt8? = nil
        var parts: [[UInt8]]? = nil  // whole frames, packed into writes without splitting one
        var expectPiece: Int? = nil  // a data answer for this piece (the last) only
    }
    private var queue: [Write] = []
    private var busy = false
    private var waitID = 0

    private func enqueue(_ w: Write) {
        if w.live {  // only the newest of each live command matters; it goes between whole frames of a picture
            queue.removeAll { $0.live && $0.bytes.count > 3 && w.bytes.count > 3 && $0.bytes[3] == w.bytes[3] }
            if ux { queue.append(w) } else { queue.insert(w, at: 0) }  // never inside a UX program
        } else { queue.append(w) }
        pump()
    }

    private func pump() {
        guard !busy, let p = peripheral, let ch = char, !queue.isEmpty else { return }
        let w = queue.removeFirst()
        let withReply = w.answered && ch.properties.contains(.write) && !ux
        if !w.live { log("send \(hex(Array(w.bytes.prefix(48))))\(w.bytes.count > 48 ? " … (\(w.bytes.count) bytes)" : "")") }
        // Long frames go in pieces the link can carry; the panel joins them by the 01 ... 03. Fast:
        // as big as the link takes, each as soon as it's ready; careful (the decoded app's way):
        // 180 at a time, 15 ms apart.
        let most = p.maximumWriteValueLength(for: withReply ? .withResponse : .withoutResponse)
        let careful = ux && !fast
        let step = careful ? min(180, max(20, most)) : max(20, most), gap = careful ? 0.015 : 0
        var pieces = stride(from: 0, to: w.bytes.count, by: step).map { Data(w.bytes[$0..<min($0 + step, w.bytes.count)]) }
        if let parts = w.parts {  // as many whole frames as fit in each write (one too big still goes in pieces)
            pieces = []
            var now = [UInt8]()
            for part in parts {
                if !now.isEmpty && now.count + part.count > step { pieces.append(Data(now)); now = [] }
                if part.count > step {
                    pieces += stride(from: 0, to: part.count, by: step).map { Data(part[$0..<min($0 + step, part.count)]) }
                } else { now += part }
            }
            if !now.isEmpty { pieces.append(Data(now)) }
        }
        busy = true
        // Listening from the first write: a quick panel answers before the last piece is out.
        let listening = w.answered && ch.properties.contains(.notify)
        (waiting, answeredEarly, expecting, expectingPiece) = (listening, false, w.expect, w.expectPiece)
        breath = listening ? w.after : 0
        func write(_ i: Int) {
            guard i < pieces.count else { return done() }
            if !withReply && gap == 0 && !p.canSendWriteWithoutResponse {
                // The link is full (a write now would be dropped): wait for it to say it has room.
                // If it doesn't within a second, this frame is dropped whole rather than half sent.
                fullCount += 1
                let go = { write(i) }
                resume = go
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                    guard let self, self.resume != nil else { return }
                    self.resume = nil
                    self.log("the link stayed full for 1 s: frame dropped")
                    self.finish()
                }
                return
            }
            p.writeValue(pieces[i], for: ch, type: withReply ? .withResponse : .withoutResponse)
            if gap > 0 { DispatchQueue.main.asyncAfter(deadline: .now() + gap) { write(i + 1) } } else { write(i + 1) }
        }
        func done() {
            guard listening else {
                if w.after > 0 { DispatchQueue.main.asyncAfter(deadline: .now() + w.after) { self.finish() } } else { finish() }
                return
            }
            if answeredEarly { return settle() }
            writing = false
            waitID += 1
            let id = waitID
            DispatchQueue.main.asyncAfter(deadline: .now() + w.wait) {
                guard self.waiting, self.waitID == id else { return }
                self.log("no answer in \(w.wait) s")
                if w.expectPiece != nil {
                    self.unanswered += 1
                    self.framePace = min(0.5, self.framePace * 1.4)
                    if self.unanswered >= 6 {  // it's choking: two seconds to itself
                        self.log("the panel stopped answering: resting 2 s")
                        self.restUntil = Date().addingTimeInterval(2)
                        self.unanswered = 0
                    }
                }
                self.finish()
            }
        }
        writing = true
        write(0)
    }
    private var waiting = false  // a sent frame waits for its answer
    private var expecting: UInt8?  // ...an answer to this command only (else any)
    private var expectingPiece: Int?
    private var unanswered = 0  // frames in a row the panel didn't answer
    // The time between streamed frames the panel keeps up with: a little longer after each frame it
    // misses, a little shorter after each it answers, so the stream settles instead of stalling.
    private(set) var framePace = 0.08
    private(set) var restUntil = Date.distantPast  // a panel that stopped answering gets a rest
    private var resume: (() -> Void)?  // a write held until the link has room
    private var lastBlock: [UInt8] = []  // the UX panel's picture now
    func peripheralIsReady(toSendWriteWithoutResponse p: CBPeripheral) {
        let r = resume
        resume = nil
        r?()
    }
    var onIdle: (() -> Void)?  // everything sent: the next streamed frame can go
    // Fast sending (big writes as the link allows), or careful (the decoded app's pace).
    var fast = UserDefaults.standard.object(forKey: "panelFast") as? Bool ?? true {
        didSet { UserDefaults.standard.set(fast, forKey: "panelFast") }
    }
    private var writing = false, answeredEarly = false

    // Answered: a breath for the panel (to play what it just took), then the next.
    private var breath = 0.0
    private func settle() {
        waiting = false
        if breath > 0 { DispatchQueue.main.asyncAfter(deadline: .now() + breath) { self.finish() } } else { finish() }
    }

    private func finish() {
        if fullCount > 0 && Date().timeIntervalSince(fullLogged) > 5 {
            log("the link was full \(fullCount) times in the last few seconds")
            (fullCount, fullLogged) = (0, Date())
        }
        busy = false
        waiting = false
        writing = false
        pump()
        if !busy && queue.isEmpty { onIdle?() }
    }

    var idle: Bool { viaBridge || (!busy && queue.isEmpty && Date() >= restUntil) }

    // The bridge heard: our own Bluetooth link let go (the panel takes one at a time), and the
    // bridge told we're live, every 2 s.
    private var toldLive = Date.distantPast
    func keepBridge() {
        guard viaBridge else { return }
        if bleConnected, let p = peripheral {
            log("the panel bridge is on the network: letting go of Bluetooth")
            central?.cancelPeripheralConnection(p)
        }
        central?.stopScan()
        if !dark && Date().timeIntervalSince(toldLive) > 2 {
            toldLive = Date()
            bridge.send("M", [1])
        }
    }

    // MARK: Commands

    func send(_ body: [UInt8], answered: Bool = true, live: Bool = false) {
        guard connected, !dark || body.first == (ux ? 0x05 : 0x09) else { return }
        if viaBridge {  // the bridge takes brightness and on/off; the rest it does itself
            if body.count >= 2 && body[0] == 0x04 { bridge.send("B", [body[1]]) }
            if body.count >= 2 && body[0] == 0x05 { bridge.send("O", [body[1]]) }
            return
        }
        enqueue(Write(bytes: Self.frame(body), answered: answered, live: live))
    }
    func power(_ on: Bool) { send([ux ? 0x05 : 0x09, on ? 1 : 0], answered: !ux) }

    // Switched off at once, ahead of anything queued, for Show Control quitting or the Mac going to
    // sleep (else the last picture stays lit all night); `done` once the panel says so, or after
    // 0.6 s. Nothing more goes until it's woken.
    private(set) var dark = false
    private var darkDone: (() -> Void)?
    func goDark(_ done: @escaping () -> Void = {}) {
        dark = true
        queue.removeAll()
        // Through the bridge the panel stays on: the bridge plays its own show.
        if viaBridge { bridge.send("M", [0]); return done() }
        guard bleConnected, let p = peripheral, let ch = char else { return done() }
        log("going dark")
        darkDone = done
        p.writeValue(Data(Self.frame([ux ? 0x05 : 0x09, 0])), for: ch, type: ch.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            let d = self?.darkDone
            self?.darkDone = nil
            d?()
        }
    }
    func wake() {
        guard dark else { return }
        dark = false
        if viaBridge { bridge.send("M", [1]); return }
        log("awake")
        power(true)
    }
    func brightness(_ v: Int, live: Bool = false) {
        send([ux ? 0x04 : 0x08, UInt8(max(0, min(255, v)))], answered: !live && !ux, live: live)
    }
    // Speed and mode: commands of their own, or on a UX panel kept for the next program's header.
    private var uxSpeed: UInt8 = 127, uxMode = Mode.still
    func speed(_ v: Int) {
        uxSpeed = UInt8(max(0, min(255, v)))
        if !ux { send([0x07, uxSpeed]) }
    }
    func mode(_ m: Mode) {
        uxMode = m
        if !ux { send([0x06, m.rawValue], answered: false) }
    }
    // Turned inside out; a UX panel's 0C mirrors instead, so it has none.
    func invert(_ on: Bool) { if !ux { send([0x0C, on ? 1 : 0], answered: false, live: true) } }
    // The panel's own bars: 8 heights and 8 colours (1-7: the panel's seven).
    func bars(_ heights: [UInt8], colours: [UInt8]) {
        send([0x01] + heights.prefix(8) + colours.prefix(8), answered: false, live: true)
    }
    // A picture in the panel's own frame: rgb rows of `width` x panel height.
    func picture(_ rgb: [UInt8], width: Int, quick: Bool = false) {
        guard connected, !dark else { return }
        if ux {
            // The same picture as the one up already (a quiet radio, a held frame): nothing to send.
            let block = Self.drawBlock(rgb, width: width, height: size.h, mode: uxMode, speed: uxSpeed)
            if quick && block == lastBlock { return }
            lastBlock = block
            if viaBridge {
                let (start, packed) = Self.programParts(block)
                if start.count + packed.count <= 1400 { bridge.send("S", start + packed) }  // one UDP packet
                return
            }
            return program(block, quick: quick)
        }
        let planes = Self.planes(rgb, width: width, height: size.h)
        let payload = [UInt8](repeating: 0, count: 24) + [UInt8(planes.count >> 8), UInt8(planes.count & 0xff)] + planes
        queue.removeAll { $0.live }
        for piece in Self.pieces(0x03, payload) { enqueue(Write(bytes: Self.frame(piece), answered: true, live: false)) }
    }

    // Frames the panel loops by itself: every frame's red plane, then every green, then every blue.
    func animation(_ frames: [[UInt8]], speed: Int = 512, frameMs: Int = 120) {
        guard connected, !frames.isEmpty else { return }
        if ux { return program(Self.loopBlock(frames, width: size.w, height: size.h, frameMs: frameMs, oneBit: oneBitLoops)) }
        let all = frames.map { Self.planes($0, width: size.w, height: size.h) }, third = all[0].count / 3
        let planes = (0..<3).flatMap { c in all.flatMap { $0[c * third..<(c + 1) * third] } }
        let payload = [UInt8](repeating: 0, count: 24) + [UInt8(frames.count), UInt8(speed >> 8), UInt8(speed & 0xff)] + planes
        queue.removeAll { $0.live }
        for piece in Self.pieces(0x04, payload) { enqueue(Write(bytes: Self.frame(piece), answered: true, live: false)) }
    }

    // MARK: The UX panels' program

    // Loops as one-bit frames instead of 12-bit colour (the decoded app sends them so; which the
    // panel wants is for the bench to show).
    var oneBitLoops = UserDefaults.standard.object(forKey: "panelOneBitLoops") as? Bool ?? true {
        didSet { UserDefaults.standard.set(oneBitLoops, forKey: "panelOneBitLoops") }
    }

    // Pictures packed for real (else every byte a literal), for the bench to switch if the panel
    // ever shows them garbled.
    var pack = UserDefaults.standard.object(forKey: "panelPack") as? Bool ?? true {
        didSet { UserDefaults.standard.set(pack, forKey: "panelPack") }
    }

    // A start (02: checksum and length of the program, answered), the program compressed in
    // 1024-byte pieces (03 00, total, piece, size, data, XOR), a breath, then play (1A 00).
    private func program(_ block: [UInt8], quick: Bool = false) {
        if !quick { lastBlock = block }
        let program = [UInt8](repeating: 0, count: 8) + [1, 0] + block
        let packed = pack ? Self.lzss(program) : Self.literals(program)
        queue.removeAll { !$0.live }  // a newer program replaces any not yet sent
        let start: [UInt8] = [0x02] + Self.be32(Int(Self.crc(program))) + Self.be32(program.count) + [0, 1, 1]
        // Streamed fast, pieces small enough that each frame fits in one write (a frame split across
        // two came out wrong about one time in twelve); else the decoded app's 1024.
        let size = quick && fast ? 420 : 1024
        let pieces = stride(from: 0, to: packed.count, by: size).enumerated().map { i, at in Array(packed[at..<min(at + size, packed.count)]) }
        let data = pieces.enumerated().map { i, piece -> [UInt8] in
            let body: [UInt8] = [0x00] + Self.be32(packed.count) + Self.be16(i) + Self.be16(piece.count) + piece
            return Self.frame([0x03] + body + [body.reduce(0, ^)])
        }
        // A streamed frame, fast: start, data and play in one run of writes (the panel reads them
        // apart by their 01 ... 03), so a frame costs two or three writes, not four or five.
        // Nothing more goes until the panel answers the data (or a quarter second passes): it sets the pace.
        if quick && fast {
            let parts = [Self.frame(start)] + data + [Self.frame([0x1A, 0x00])]
            enqueue(Write(bytes: parts.flatMap { $0 }, answered: true, live: false, wait: 0.4, after: 0.04, expect: 0x03, parts: parts,
                          expectPiece: data.count - 1))
            return
        }
        // Careful: the start waits for its answer, the data goes after it, play last.
        enqueue(Write(bytes: Self.frame(start), answered: true, live: false, wait: 3))
        for (i, frame) in data.enumerated() {
            enqueue(Write(bytes: frame, answered: false, live: false,
                          after: i == pieces.count - 1 ? (quick ? (fast ? 0.008 : 0.03) : 0.1) : (fast ? 0.002 : 0.015)))
        }
        enqueue(Write(bytes: Self.frame([0x1A, 0x00]), answered: false, live: false))
    }

    // A block as its start (02, CRC, length, 00 01 01) and its program packed, as the bridge takes them.
    static func programParts(_ block: [UInt8]) -> ([UInt8], [UInt8]) {
        let program = [UInt8](repeating: 0, count: 8) + [1, 0] + block
        let start: [UInt8] = [0x02] + be32(Int(crc(program))) + be32(program.count) + [0, 1, 1]
        return (start, lzss(program))
    }

    // A still (or a scrolling picture wider than the panel): 02, header, mode, speed, stay, pixels.
    static func drawBlock(_ rgb: [UInt8], width: Int, height: Int, mode: Mode, speed: UInt8) -> [UInt8] {
        let data = rgb444(rgb, width: width, height: height)
        return block(0x02, width: width, height: height, [mode.rawValue, speed, 0] + be32(data.count) + data)
    }
    // A loop: 03, header, 00, the time a frame shows (ms), the frames one after another.
    static func loopBlock(_ frames: [[UInt8]], width: Int, height: Int, frameMs: Int, oneBit: Bool) -> [UInt8] {
        let data = frames.flatMap { oneBit ? planes($0, width: width, height: height, only: 1) : rgb444($0, width: width, height: height) }
        return block(0x03, width: width, height: height, [0] + be16(frameMs) + be32(data.count) + data)
    }
    private static func block(_ type: UInt8, width: Int, height: Int, _ rest: [UInt8]) -> [UInt8] {
        let inner = [type] + [UInt8](repeating: 0, count: 7) + [0] + be16(0) + be16(0) + be16(width) + be16(height) + rest
        return be32(inner.count + 4) + inner
    }

    // 12-bit colour, two bytes a pixel (R, then G and B), column by column from the top.
    static func rgb444(_ rgb: [UInt8], width: Int, height: Int) -> [UInt8] {
        let four = { (v: UInt8) -> UInt8 in v >= 238 ? 15 : v <= 47 ? 0 : UInt8((Int(v) - 47) / 14 + 1) }
        var out = [UInt8]()
        out.reserveCapacity(width * height * 2)
        for x in 0..<width {
            for y in 0..<height {
                let i = (y * width + x) * 3
                out.append(four(rgb[i]))
                out.append(four(rgb[i + 1]) << 4 | four(rgb[i + 2]))
            }
        }
        return out
    }

    // The panel's LZSS with every byte a literal: a flag byte (a bit per literal, low first), then
    // up to eight bytes. Bigger by an eighth, but nothing to get wrong about its window.
    static func literals(_ b: [UInt8]) -> [UInt8] {
        var out = [UInt8]()
        for at in stride(from: 0, to: b.count, by: 8) {
            let n = min(8, b.count - at)
            out.append(UInt8((1 << n) - 1))
            out += b[at..<at + n]
        }
        return out
    }

    // Its CRC-32: polynomial 04C11DB7 from all ones, each byte 32 shifts with its bits fed in
    // over the last eight, no reflection, no final XOR.
    static func crc(_ b: [UInt8]) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in b {
            var bit: UInt32 = 0x8000_0000
            for _ in 0..<32 {
                crc = crc & 0x8000_0000 != 0 ? (crc << 1) ^ 0x04C1_1DB7 : crc << 1
                if UInt32(byte) & bit != 0 { crc ^= 0x04C1_1DB7 }
                bit >>= 1
            }
        }
        return crc
    }

    // The panel's LZSS for real: a 512-byte window where byte n of the program sits at 494 + n;
    // a match is its window position (9 bits) and length less 3 (3-18). Matches only reach back
    // into bytes already sent (never the window's untouched start), so how the panel fills it
    // doesn't matter. Mostly-dark frames shrink to a fraction.
    static func lzss(_ b: [UInt8]) -> [UInt8] {
        let n = 512, f = 18, start = n - f
        var out = [UInt8](), flags = 0, group = [UInt8](), bits = 0
        var heads = [Int: [Int]]()  // three bytes -> where they began (newest last)
        func key(_ i: Int) -> Int { Int(b[i]) << 16 | Int(b[i + 1]) << 8 | Int(b[i + 2]) }
        func flush() {
            out.append(UInt8(flags))
            out += group
            (flags, group, bits) = (0, [], 0)
        }
        var q = 0
        while q < b.count {
            var best = 0, at = 0
            if q + 2 < b.count, let seen = heads[key(q)] {
                for p in seen.reversed() where q - p <= n - f {
                    var l = 0
                    while l < f, q + l < b.count, b[p + l] == b[q + l] { l += 1 }
                    if l > best { (best, at) = (l, p); if l == f { break } }
                }
            }
            let take = best >= 3 ? best : 1
            if best >= 3 {
                let pos = (start + at) & (n - 1)
                group += [UInt8(pos & 0xff), UInt8((pos >> 4) & 0xf0) | UInt8(best - 3)]
            } else {
                flags |= 1 << bits
                group.append(b[q])
            }
            bits += 1
            for i in q..<q + take where i + 2 < b.count {
                heads[key(i), default: []].append(i)
                if heads[key(i)]!.count > 48 { heads[key(i)]!.removeFirst() }
            }
            q += take
            if bits == 8 { flush() }
        }
        if bits > 0 { flush() }
        return out
    }

    // Its unpacking, for the tests: the window zeroed, writing from 494.
    static func unlzss(_ b: [UInt8], count: Int) -> [UInt8] {
        var window = [UInt8](repeating: 0, count: 512), r = 494, out = [UInt8](), i = 0
        while i < b.count, out.count < count {
            let flags = b[i]; i += 1
            for bit in 0..<8 where i < b.count && out.count < count {
                if flags & (1 << bit) != 0 {
                    out.append(b[i]); window[r] = b[i]; r = (r + 1) & 511; i += 1
                } else {
                    let pos = Int(b[i]) | (Int(b[i + 1] & 0xf0) << 4), len = Int(b[i + 1] & 0x0f) + 3
                    i += 2
                    for k in 0..<len { let c = window[(pos + k) & 511]; out.append(c); window[r] = c; r = (r + 1) & 511 }
                }
            }
        }
        return out
    }

    static func be16(_ v: Int) -> [UInt8] { [UInt8(v >> 8 & 0xff), UInt8(v & 0xff)] }
    static func be32(_ v: Int) -> [UInt8] { [UInt8(v >> 24 & 0xff), UInt8(v >> 16 & 0xff), UInt8(v >> 8 & 0xff), UInt8(v & 0xff)] }

    // Red, then green, then blue, one bit a pixel; column by column, 8 rows a byte, top row the high bit.
    // (`only` 1: a single plane, lit wherever any colour is.)
    static func planes(_ rgb: [UInt8], width: Int, height: Int, only: Int = 3) -> [UInt8] {
        let groups = (height + 7) / 8
        var out = [UInt8](repeating: 0, count: only * width * groups)
        for c in 0..<only {
            for x in 0..<width {
                for y in 0..<height {
                    let i = (y * width + x) * 3
                    let lit = only == 1 ? max(rgb[i], rgb[i + 1], rgb[i + 2]) >= 128 : rgb[i + c] >= 128
                    if lit { out[c * width * groups + x * groups + y / 8] |= 0x80 >> (y % 8) }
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
        case title, neon, plasma, rise, number, drip, sweep, tunnel, fire, helix, warp, ripple, checker, elevator, lightning, bars, text, off
    }
    static let once: Set<Content> = []  // play through once and hold the last frame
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
    @Published var kickDepth: Int { didSet { d.set(kickDepth, forKey: "panelKick") } }  // how far it dips between kicks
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
    // A countdown among the resting pages: days to a date, with a word for it.
    @Published var countdownDate: Date? { didSet { d.set(countdownDate?.timeIntervalSince1970, forKey: "panelCountdown") } }
    @Published var countdownLabel: String { didSet { d.set(countdownLabel, forKey: "panelCountdownLabel") } }
    private(set) var lastSong = ""
    let calendar = NextEvent()
    @Published private(set) var idle = false  // showing the weather and time
    @Published private(set) var weather: Weather.Now?
    @Published private(set) var shown: [NSImage] = []  // what's on it (a loop's frames), as it stands in the room
    @Published private(set) var scroll: NSImage?  // the whole of a picture that runs along it
    @Published private(set) var gallery: [Content: [NSImage]] = [:]  // every loop, to pick from
    @Published private(set) var state = ""  // one line: found, connected, size
    @Published private(set) var found: [LEDPanel.Found] = []
    @Published private(set) var lines: [String] = []
    var reading: (() -> Analyzer.Reading)?
    var beatGrid: (() -> (Double, Double))?  // the last kick as it lands, and the beat's period

    private var title = "", artist = "", colours: [RGB] = []
    private var blackout = false, flash = false, master = 100

    init() {
        let savedShow = Content(rawValue: d.string(forKey: "panelContent") ?? "") ?? .neon
        content = savedShow == .title ? .neon : savedShow  // the song is the display's; the panel doesn't show it
        shuffle = d.bool(forKey: "panelShuffle")
        standing = d.object(forKey: "panelStanding") as? Bool ?? true
        flipped = d.bool(forKey: "panelFlipped")
        upright = d.bool(forKey: "panelUpright")
        brightness = d.object(forKey: "panelBrightness") as? Int ?? 70
        speed = d.object(forKey: "panelSpeed") as? Int ?? 50
        kickDepth = d.object(forKey: "panelKick") as? Int ?? 50
        followTempo = d.object(forKey: "panelTempo") as? Bool ?? true
        text = d.string(forKey: "panelText") ?? "SENTIA"
        own = d.bool(forKey: "panelOwn")
        let saved = (d.stringArray(forKey: "panelOwnColours") ?? []).compactMap(RGB.init(hex:))
        ownColours = saved.isEmpty ? [RGB(255, 0, 255), RGB(0, 255, 255)] : saved
        idleInfo = d.object(forKey: "panelIdle") as? Bool ?? true
        countdownDate = (d.object(forKey: "panelCountdown") as? Double).map(Date.init(timeIntervalSince1970:))
        countdownLabel = d.string(forKey: "panelCountdownLabel") ?? ""
        lastSong = d.string(forKey: "panelLastSong") ?? ""
        weatherFeed.onNow = { [weak self] w in
            self?.weather = w
            if self?.idle == true { self?.redraw() }
        }
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        panel.onChange = { [weak self] in self?.refresh() }
        panel.onReply = { [weak self] _ in self?.refresh() }
        panel.onIdle = { [weak self] in self?.pushStream() }
        calendar.onLook = { [weak self] s in
            self?.panel.log(s)
            if self?.panel.viaBridge == true { self?.sendEvents() }
        }
        // The Mac going to sleep switches the panel off; waking puts it back as it was.
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in self?.panel.goDark() }
        ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.panel.wake()
            (self.sentLevel, self.sentInverted, self.sentSpeed) = (-1, nil, -1)
            self.redraw()
        }
        panel.onReady = { [weak self] in
            guard let self, !self.panel.dark else { return }  // reconnected while the Mac sleeps: stay off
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
        if panel.viaBridge {
            state = "Through the bridge at \(panel.bridge.address ?? "?") · \(panel.bridge.linked ? "sign linked" : "looking for the sign") · \(s.w) × \(s.h)"
        } else if panel.connected {
            let f = panel.wanted.flatMap { panel.found[$0] }
            let kind = [LEDPanel.Colours.one: "one colour", .seven: "seven colours", .full: "full colour", .ux: "12-bit colour (UX)",
                        .clock: "clock"][f?.colours ?? .seven] ?? ""
            state = "\(f?.name ?? "Panel") · \(s.w) × \(s.h) · \(kind)"
        } else if panel.wanted != nil {
            state = panel.bluetooth == "On" ? "Looking for the sign…" : "Bluetooth: \(panel.bluetooth)"
        } else {
            state = "No sign yet"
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

    // Idle after 20 s of quiet: its pages (10 s each; a meal 15, a long line as long as it takes to
    // run past), then a loop for a minute, by turns. The clock's page redraws each minute.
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
        if cue != nil { return panel.keepBridge() }  // Pris has it
        panel.keepBridge()
        if idle || panel.viaBridge { calendar.want() }
        if panel.viaBridge && Date().timeIntervalSince(eventsSent) > 300 { sendEvents() }
        guard idle else { return }
        let pages = idlePages(), lengths = pages.map(idleLength), info = lengths.reduce(0, +)
        let at = Date().timeIntervalSince(idleSince).truncatingRemainder(dividingBy: info + 60)
        if at < info {
            var start = 0.0, i = 0
            while i < pages.count - 1 && at >= start + lengths[i] { start += lengths[i]; i += 1 }
            let minute = Calendar.current.component(.minute, from: Date())
            let key = "\(pages[i])\([.clock, .soon, .next].contains(pages[i]) ? "\(minute)" : "")"
            if idleLoop != nil || key != pageKey {
                (idleLoop, idlePage, pageKey) = (nil, pages[i], key)
                draw()
            }
        } else if idleLoop == nil {
            pageKey = ""
            // Shuffle's next, or the chosen loop (any loop when a still show is chosen).
            let last = lastIdleLoop
            idleLoop = shuffle ? Self.loops.filter { $0 != last }.randomElement() : (Self.loops.contains(showing) ? showing : Self.loops.randomElement())
            lastIdleLoop = idleLoop
            draw()
        }
        weatherFeed.want()
    }
    private var idleSince = Date(), lastIdleLoop: Content?, pageKey = ""
    private var eventsSent = Date.distantPast

    // MARK: For the bridge's own show

    // Today's events and the next ones, every 5 minutes, for the sign to show with the Mac closed:
    // a number, how many, the start (seconds since 1970), the minutes it lasts, the title's width,
    // then its greys (4 bits, column by column) packed. The bridge keeps them in memory only.
    func sendEvents() {
        guard calendar.allowed else { return }
        eventsSent = Date()
        let h = panel.size.h, over = max(0, min(calendar.events.count - 8, calendar.events.filter { $0.end < Date() }.count))
        let events = calendar.events.dropFirst(over).prefix(8)
        if events.isEmpty { return panel.bridge.send("E", [0, 0]) }
        for (i, e) in events.enumerated() {
            var title = e.title, body: [UInt8] = []
            repeat {
                let (p, width) = words(title, ink: Self.white)
                let grey = (0..<width).flatMap { x in (0..<h).map { y in p[(y * width + x) * 3] >> 4 } }
                let pairs = stride(from: 0, to: grey.count, by: 2).map { grey[$0] << 4 | grey[$0 + 1] }
                body = [UInt8(i), UInt8(events.count)] + LEDPanel.be32(Int(e.start.timeIntervalSince1970)) + LEDPanel.be16(e.minutes) + LEDPanel.be16(width) + LEDPanel.lzss(pairs)
                title = String(title.dropLast(2))
            } while body.count > 1380 && !title.isEmpty
            panel.bridge.send("E", body)
        }
    }

    // Words to run along the panel: upright letters on a standing panel when that's chosen.
    private func words(_ s: String, ink: RGB) -> ([UInt8], Int) {
        let h = panel.size.h
        return upright && standing ? Self.cells(Array(s).map { (String($0), ink) }, rows: h) : Self.line(s, rows: h, ink: ink)
    }
    @Published private(set) var idlePage = IdlePage.clock
    @Published private(set) var cue: [[UInt8]]?  // Pris's frames while she's on
    private var cueStarted = false, cueSent = false, cueID: UInt32 = 0, cueEnd: DispatchWorkItem?
    var onCueFrame: (() -> Void)?
    @Published private(set) var idleLoop: Content?  // the loop taking its turn while nothing plays
    // What's going to the panel: the show, or while idle its loop (nil: a weather page).
    var onPanel: Content? { idle ? idleLoop : showing }

    func song(title: String, artist: String, colours: [RGB]) {
        guard title != self.title || artist != self.artist || colours != self.colours else { return }
        let newSong = title != self.title || artist != self.artist
        (self.title, self.artist, self.colours) = (title, artist, colours)
        if newSong && !title.isEmpty {
            lastSong = artist.isEmpty ? title : "\(title) · \(artist)"
            d.set(lastSong, forKey: "panelLastSong")
        }
        if newSong && shuffle && !title.isEmpty { reshuffle() }
        if showing != .text && showing != .bars && !idle { redraw() }
    }

    func desk(blackout: Bool, flash: Bool, master: Int) {
        let was = self.blackout
        (self.blackout, self.flash, self.master) = (blackout, flash, master)
        if was != blackout { panel.power(!blackout) }
        step()  // Flash lands at once, not on the next tick
    }

    // MARK: Live: a punch on each kick, loops at the tempo, Flash

    // The slider is the night's brightness; by day it's 9/7 of it, to hold against the sun (70%
    // by night, 90% by day).
    private var top: Double {
        showing == .off || blackout ? 0 : min(100, Double(brightness) * (1 + sun * 2 / 7)) * Double(master) * 2.55 / 100
    }
    private var sun = Sun.light(), sunAt = Date()
    private var phase = 0.0, period = 0.0, kickHit = 0.0
    // A kick: full brightness, falling back to the dip over about a quarter second.
    func kick(_ s: Float) { if !idle { kickHit = max(kickHit, Double(min(1, s))) } }
    private var eq: [Double] = [], peaks: [Double] = [], peakHeld: [Double] = []
    private var bpmText = "", bpmImage: [UInt8] = [], bpmWidth = 0
    // A ride's last frame, sent as a still once the panel has it and has played it through
    // (its frame count at our guess of the panel's pace).
    private var hold: (frame: [UInt8], count: Int, at: Date?)?
    private var stream: [[UInt8]] = [], streamAt = 0, streamOnce = false, streamScroll = false, streamNext = Date.distantPast
    private var streamTimer: DispatchWorkItem?

    // The streamed loop: the next frame the moment the last has landed and its time has come
    // (the tempo's pace; a scroll a steady crawl), timed to the frame, not to the 20 Hz tick.
    private func pushStream() {
        guard !stream.isEmpty, panel.connected, panel.idle, streamAt < stream.count, showing != .bars || idle || cue != nil else { return }
        let wait = streamNext.timeIntervalSinceNow
        if wait > 0.002 {
            streamTimer?.cancel()
            let t = DispatchWorkItem { [weak self] in self?.pushStream() }
            streamTimer = t
            DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: t)
            return
        }
        // Locked to the beat when the tempo's sure: a 24- or 32-frame loop spans two beats, and the
        // frame is where the beat will be when it shows (its own delay on), so it moves in time
        // with the music (a bolt on every other beat) whatever frames the link has to drop.
        let (kick, period) = beatGrid?() ?? (0, 0)
        if followTempo, period > 0.25, !streamScroll, !streamOnce, stream.count == Self.frameCount || stream.count == 32 {
            let showsAt = Sync.now + (panel.viaBridge ? 0.06 : 0.12)
            let beats = (showsAt - kick) / period
            let at = Int((beats / 2 - (beats / 2).rounded(.down)) * Double(stream.count)) % stream.count
            if at != streamAt {
                streamAt = at
                panel.picture(stream[at], width: panel.size.w, quick: true)
            }
            streamNext = Date().addingTimeInterval(max(panel.framePace, 1.0 / 14))
            return
        }
        if cue != nil && !cueSent {  // Pris's first frame: the board is told which cue, and says when the sign has it
            cueSent = true
            panel.bridge.send("Q", LEDPanel.be32(Int(cueID)))
            onCueFrame?()
        }
        panel.picture(stream[streamAt], width: panel.size.w, quick: true)
        streamNext = Date().addingTimeInterval(max(panel.framePace, streamScroll ? 0.07 + 0.05 * (1 - pace) : 1 / (6 + 24 * pace)))
        streamAt += 1
        if streamAt >= stream.count && !streamOnce { streamAt = 0 }
    }
    private var sentLevel = -1, sentInverted: Bool?, sentSpeed = -1, levelSentAt = Date.distantPast
    private var liveTimer: Timer?

    func tempo(_ p: Double) { period = p }

    // How fast a loop plays, 0-1: the Speed slider, scaled by the tempo against 120 BPM.
    var pace: Double {
        let base = Double(speed) / 100 * speedFactor
        guard followTempo, period > 0.25, !idle else { return min(1, base) }
        return max(0.05, min(1, base * 60 / period / 120))
    }
    var speedFactor = 1.0  // TILES' desk: half, normal or double time

    private func liveLoop() {
        let want = panel.connected || previewing
        guard want != (liveTimer != nil) else { return }
        liveTimer?.invalidate()
        liveTimer = want ? Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in self?.step() } : nil
    }

    // 20 times a second: the brightness (dipped by the Kick amount, back up on each kick), Flash
    // at full, a loop's speed, the bars; sent to the panel when they change (a brightness goes
    // between two frames), and shown in the window the same way.
    private var blackSaid = Date.distantPast
    private func step() {
        if blackout, Date().timeIntervalSince(blackSaid) > 2 { blackSaid = Date(); panel.power(false) }
        let dt = 0.05, r = reading?() ?? Analyzer.Reading(), music = r.playing && !idle
        let inverted = flash && !blackout && !panel.ux  // a UX panel has no invert: Flash is full brightness
        let k = music && cue == nil ? Double(kickDepth) / 100 : 0
        if Date().timeIntervalSince(sunAt) > 10 { (sun, sunAt) = (Sun.light(), Date()) }
        var level = top * (1 - k * (1 - kickHit))
        kickHit *= exp(-dt / 0.11)
        if flash && !blackout { level = 255 }
        let radio = showing == .bars && !idle && cue == nil ? radioFrame(r, music: music, dt: dt) : nil

        if panel.connected {
            let v = Int(level.rounded())
            // A UX panel chokes on a stream of them: a step of 12 or more, at most every 120 ms.
            let enough = panel.ux ? abs(v - sentLevel) >= 12 && Date().timeIntervalSince(levelSentAt) > 0.12 : abs(v - sentLevel) >= 3
            if enough || (v != sentLevel && (v == 0 || v == 255)) {
                (sentLevel, levelSentAt) = (v, Date())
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
                panel.picture(flipped ? Self.turned(radio, w: panel.size.w, h: panel.size.h) : radio, width: panel.size.w, quick: true)
            }
        }
        if radio == nil { pushStream() }
        if var h = hold, panel.connected {
            if h.at == nil, panel.idle { h.at = Date().addingTimeInterval(Double(h.count) / (6 + 24 * pace)); hold = h }
            if let at = h.at, Date() >= at {
                hold = nil
                panel.picture(h.frame, width: panel.size.w)
                panel.mode(.still)
            }
        }
        guard previewing else { return }
        phase += (6 + 24 * pace) * dt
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
        let width = standing ? 3 : 6, columns = standing ? max(1, (sw + 1) / (width + 1)) : 16
        let groups = (0..<columns).map { i in (i * 16 / columns, max(i * 16 / columns + 1, (i + 1) * 16 / columns)) }
        if eq.count != columns { eq = [Double](repeating: 0, count: columns); peaks = eq; peakHeld = eq }
        for (i, g) in groups.enumerated() {
            let v = music ? Double(r.bands[g.0..<g.1].max() ?? 0) / 255 : 0
            eq[i] = v > eq[i] ? v : max(0, eq[i] - dt * 1.6)  // up at once, down smoothly
            if eq[i] >= peaks[i] { peaks[i] = eq[i]; peakHeld[i] = 0.45 }
            else if peakHeld[i] > 0 { peakHeld[i] -= dt }
            else { peaks[i] = max(eq[i], peaks[i] - dt * 0.9) }
        }
        let ink = palette.map { panel.ux ? $0 : Self.pure($0) }.filter { $0 != .black }
        let (low, mid) = (ink.first ?? Self.magenta, ink.dropFirst().first { $0 != ink.first } ?? Self.cyan)
        // The BPM read along the panel in Exo 2 at its full height, across the top.
        let bpm = period > 0.25 && music ? "\(Int((60 / period).rounded()))" : "--"
        if bpm != bpmText {
            let (img, iw) = Self.line(bpm, rows: panel.size.h, ink: mid)
            (bpmText, bpmImage, bpmWidth) = (bpm, img, iw)
        }
        let rows = panel.size.h, text = max(0, bpmWidth - rows)  // the line's padding off
        let header = standing ? text + 4 : 0, seg = standing ? 4 : 3  // a segment and its gap
        let segments = (sh - header) / seg
        return scene { lx, ly, x, y in
            if standing && ly < header {  // the readout
                let sx = x + rows / 2
                if ly < text, sx < bpmWidth {
                    let i = (y * bpmWidth + sx) * 3
                    return RGB(Int(bpmImage[i]), Int(bpmImage[i + 1]), Int(bpmImage[i + 2]))
                }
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
    var fast: Bool {
        get { panel.fast }
        set { panel.fast = newValue; objectWillChange.send() }
    }
    var pack: Bool {
        get { panel.pack }
        set { panel.pack = newValue; objectWillChange.send(); redraw() }
    }
    func sendText() { if content == .text { draw() } else { content = .text }; shuffle = false }

    private func draw() {
        Self.smooth = panel.ux
        let (w, h) = panel.size
        if let c = cue {  // Pris's frames, once, a still at a time; nothing else until they're done
            guard !cueStarted else { return }
            cueStarted = true
            let frames = flipped ? c.map { Self.turned($0, w: w, h: h) } : c
            shown = c.compactMap { Self.view($0, w: w, h: h, standing: standing, length: w) }
            (scroll, hold) = (nil, nil)
            live.restart()
            stream = []
            guard panel.connected else { return }
            (stream, streamAt, streamOnce, streamScroll, streamNext) = (frames, 0, true, true, .distantPast)
            panel.mode(.still)
            return refresh()
        }
        var (frames, width, mode) = make(onPanel)
        shown = frames.compactMap { Self.view($0, w: width, h: h, standing: standing, length: w) }
        scroll = mode == .left ? Self.view(frames[0], w: width, h: h, standing: standing, length: width) : nil
        drawGallery()
        // Turned round, a picture goes over turned half a turn and scrolls the other way, so in
        // the room it reads and moves as the window shows it.
        // A UX panel takes only pictures its own size: anything longer runs along it as a loop
        // made here (turned round below with the rest).
        if panel.ux && width > w {
            frames = Self.marquee(frames[0], width: width, w: w, h: h)
            (width, mode) = (w, .still)
        }
        if flipped {
            frames = frames.map { Self.turned($0, w: width, h: h) }
            if mode == .left { mode = .right }
        }
        live.restart()
        hold = nil
        stream = []
        guard panel.connected else { return }
        // A UX panel's own loops don't run: Show Control plays them, a still at a time.
        if panel.ux && frames.count > 1 {
            let scrolling = onPanel == nil || onPanel == .title || onPanel == .text
            (stream, streamAt, streamOnce, streamScroll, streamNext) = (frames, 0, onPanel.map { Self.once.contains($0) } ?? false, scrolling, .distantPast)
            panel.mode(.still)
            return refresh()
        }
        if frames.count > 1 {
            let scrolling = panel.ux && (onPanel == nil || onPanel == .title || onPanel == .text) && frames.count > 20
            panel.animation(frames, frameMs: scrolling ? Int(25 + 75 * (1 - pace)) : Int(1000 / (6 + 24 * pace)))
            if let c = onPanel, Self.once.contains(c) { hold = (frames[frames.count - 1], frames.count, nil) }
        } else {
            panel.mode(mode)
            panel.picture(frames[0], width: width)
        }
        refresh()
    }

    // What to send for a content (nil: the idle page): its frames, their width, the mode.
    private func make(_ c: Content?) -> ([[UInt8]], Int, LEDPanel.Mode) {
        let (w, h) = panel.size
        let ink = palette.map { panel.ux ? $0 : Self.pure($0) }.filter { $0 != .black }
        guard let c else {
            let frames = idleFrames(), pw = frames[0].count / 3 / h
            return (frames, pw, pw > w ? .left : .still)
        }
        switch c {
        case .off, .bars: return ([[UInt8](repeating: 0, count: w * h * 3)], w, .still)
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
        case .fire: return (fire(ink), w, .still)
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
        Self.smooth = panel.ux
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

    // Words along the panel: smooth-edged on a panel with colour depth, else a pixel at a time
    // (the seven have no greys); Exo 2, as Sora's strokes vanish at 16 px.
    static func line(_ s: String, rows: Int, ink: RGB) -> ([UInt8], Int) {
        let text = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: fromContext(font(for: s, size: CGFloat(rows) * (smooth ? 0.86 : 0.8)))))
        let width = Int(CTLineGetTypographicBounds(text, nil, nil, nil).rounded(.up)) + rows
        return (render(width: width, height: rows, ink: ink) { ctx in
            ctx.textPosition = CGPoint(x: CGFloat(rows) / 2, y: CGFloat(rows) * (smooth ? 0.19 : 0.22))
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
            ctx.setShouldAntialias(smooth)
            ctx.setShouldSmoothFonts(false)
            ctx.setFillColor(CGColor(red: CGFloat(ink.r) / 255, green: CGFloat(ink.g) / 255, blue: CGFloat(ink.b) / 255, alpha: 1))
            draw(ctx)
        }
        var out = [UInt8](repeating: 0, count: width * height * 3)
        for i in 0..<(width * height) {
            for c in 0..<3 { out[i * 3 + c] = smooth ? rgba[i * 4 + c] : rgba[i * 4 + c] >= 128 ? 255 : 0 }
        }
        return out
    }

    // A long picture as frames of the panel's width, entering at its far end and running off
    // its first column, a few columns a frame (at most 240 frames).
    static func marquee(_ p: [UInt8], width: Int, w: Int, h: Int, step most: Int = 2) -> [[UInt8]] {
        let run = width + w, step = max(most, (run + 239) / 240)
        return stride(from: 0, to: run, by: step).map { at in
            var out = [UInt8](repeating: 0, count: w * h * 3)
            for x in 0..<w {
                let sx = at + x - w
                guard sx >= 0, sx < width else { continue }
                for y in 0..<h {
                    let s = (y * width + sx) * 3, t = (y * w + x) * 3
                    (out[t], out[t + 1], out[t + 2]) = (p[s], p[s + 1], p[s + 2])
                }
            }
            return out
        }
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
    // A panel with colour depth (UX): smooth text edges and real blends; the others get the
    // panel's seven by threshold and dither. Set before each drawing.
    static var smooth = false
    private func blend(_ lx: Int, _ ly: Int, _ v: Double, _ a: RGB, _ b: RGB) -> RGB {
        Self.smooth ? RGB.mix(a, b, max(0, min(1, v))) : (dither(lx, ly, v) ? b : a)
    }
    static let bayer: [Double] = [0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5].map { ($0 + 0.5) / 16 }
    static let magenta = RGB(255, 0, 255), cyan = RGB(0, 255, 255), blue = RGB(0, 0, 255), white = RGB(255, 255, 255)
    static let frameCount = 24  // played at twice the old pace: the same loops, twice as smooth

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
        let lit = { (x: Int, y: Int) in x >= 0 && x < w && y >= 0 && y < h && sign[(y * w + x) * 3] >= 128 }
        // Which character a column belongs to, for the flicker (standing: one per cell).
        var first = w
        for x in 0..<w { for y in 0..<h where lit(x, y) { first = min(first, x) } }
        let out = standing ? (seed / 7) % max(1, word.count) : -1, (sw, sh) = stand
        let drops = (0..<9).map { i in ((seed / (i + 3)) % sw, (seed / (i + 11)) % sh, 1 + i % 2) }
        return (0..<Self.frameCount).map { f in
            let dark = f / 2 == 7 || f / 2 == 9
            return scene { lx, ly, x, y in
                if lit(x, y) {
                    if dark && (out < 0 || (x - first) / (h + 1) == out) { return .black }
                    return tube
                }
                let near = lit(x - 1, y) || lit(x + 1, y) || lit(x, y - 1) || lit(x, y + 1)
                if near && !dark && (Self.smooth || (x + y) % 2 == 0) { return Self.smooth ? glow.scaled(0.4) : glow }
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
                var at = pow(v, 1.8) * Double(pal.count - 1)  // more dark, so the shapes read
                if Self.smooth { at = (at * 3).rounded(.down) / 3 }  // three shades between colours: it packs small
                let i = Int(at)
                return blend(lx, ly, at - Double(i), pal[i], pal[min(i + 1, pal.count - 1)])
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
            return sign[(y * w + x) * 3] >= 128
        }
        let (a, b) = pair(ink, Self.magenta, Self.cyan)
        let wave = [a, b, Self.white, b]
        return (0..<32).map { frame in
            let f = frame / 2
            return scene { lx, ly, _, _ in
                let on = lit(lx, ly), edge = !on && (lit(lx - 1, ly) || lit(lx + 1, ly) || lit(lx, ly - 1) || lit(lx, ly + 1))
                switch f {
                case 0...3:  // drawn in from the top
                    let scan = (frame + 1) * sh / 8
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
                return blend(lx, ly, haze * haze * 0.35, .black, Self.blue)
            }
        }
    }

    // MARK: Pris

    // Her head, a word up the sign (still if it fits, else running), and a line if there is one:
    // played once, a still at a time, then the lane as it is by then.
    func pris(_ c: PrisCue) -> TimeInterval {
        let frames = prisFrames(c)
        (cue, cueStarted, cueSent, cueID) = (frames, false, false, Pris.hash(c.id))
        let seconds = Double(frames.count) * max(panel.framePace, cuePace) + 0.4  // as prisFrames counted them
        cueEnd?.cancel()
        let end = DispatchWorkItem { [weak self] in self?.endPris() }
        cueEnd = end
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: end)
        redraw()
        return seconds
    }

    func endPris() {
        cueEnd?.cancel()
        cueEnd = nil
        guard cue != nil else { return }
        (cue, cueStarted) = (nil, false)
        redraw()
    }

    private var cuePace: Double { 0.07 + 0.05 * (1 - pace) }  // as pushStream paces a scroll

    // Her head, then the headline (or its LED: line) running up the sign, then the SCROLL: line.
    func prisFrames(_ c: PrisCue) -> [[UInt8]] {
        Self.smooth = panel.ux
        let (w, h) = panel.size, step = max(panel.framePace, cuePace)
        var pass: [[UInt8]] = []
        let hold = { (f: [UInt8], s: Double) in pass += Array(repeating: f, count: max(1, Int(s / step))) }
        hold(prisHead(), 2)
        let (p, pw) = words((c.led.isEmpty ? c.headline : c.led).uppercased(), ink: Self.white)
        pass += Self.marquee(p, width: pw, w: w, h: h, step: 4)
        if !c.scroll.isEmpty {
            let (s, sw) = words(c.scroll.uppercased(), ink: Self.cyan)
            pass += Self.marquee(s, width: sw, w: w, h: h, step: 4)
        }
        // Round again until her time is up, ending on a whole pass where it can.
        let most = Int(Pris.showFor / step)
        var out = pass
        while out.count + pass.count <= most { out += pass }
        return Array(out.prefix(most))
    }

    // The head, from tools/make_pris.py (pris/led-head.png), in the middle of the sign as it stands.
    private func prisHead() -> [UInt8] {
        guard let (px, hw, hh) = Self.prisHeadImage else { return [UInt8](repeating: 0, count: panel.size.w * panel.size.h * 3) }
        let (sw, sh) = stand, x0 = (sw - hw) / 2, y0 = (sh - hh) / 2
        return scene { lx, ly, _, _ in
            let x = lx - x0, y = ly - y0
            guard x >= 0, x < hw, y >= 0, y < hh else { return .black }
            let i = (y * hw + x) * 4
            return RGB(Int(px[i]), Int(px[i + 1]), Int(px[i + 2]))
        }
    }

    static let prisHeadImage: ([UInt8], Int, Int)? = {
        guard let url = Bundle.main.url(forResource: "led-head", withExtension: "png", subdirectory: "pris") ?? URL(string: ProcessInfo.processInfo.environment["PRIS_HEAD"] ?? ""),
              let cg = NSImage(contentsOf: url)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let (w, h) = (cg.width, cg.height)
        var px = [UInt8](repeating: 0, count: w * h * 4)
        px.withUnsafeMutableBytes { b in  // on black, as the sign shows it: premultiplied is the colour
            CGContext(data: b.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return (px, w, h)
    }()

    // MARK: Resting pages

    enum IdlePage: String { case clock, soon, next, meal, date, sky, highLow, rain, sun, moon, air, last, event, countdown }

    // The pages there's something for, in turn. Rain on its way and an event within the hour come
    // round twice.
    func idlePages(at now: Date = Date()) -> [IdlePage] {
        let event = calendar.next(at: now), rain = rainIn(at: now) != nil
        var out: [IdlePage] = [.clock] + (rain ? [.soon] : []) + (event != nil ? [.next, .event] : []) + [.meal, .date, .sky, .highLow]
        if rain { out.append(.soon) }
        if let event, event.start.timeIntervalSince(now) <= 3600 { out.append(.next) }
        if weather != nil { out += [.rain, .sun] }
        out.append(.moon)
        if weather?.aqi != nil { out.append(.air) }
        if let c = countdownDate, c > Date().addingTimeInterval(-86_400) { out.append(.countdown) }
        return out
    }

    // Seconds a page stays: a line that runs along as long as it takes to pass.
    func idleLength(_ p: IdlePage) -> Double { idleLength(p, at: Date()) }
    func idleLength(_ p: IdlePage, at now: Date) -> Double {
        if p == .meal { return 15 }
        guard let line = idleLine(p, at: now) else { return 10 }
        let width = words(line, ink: Self.white).1
        return max(10, Double(width + panel.size.w) / 2 * (0.07 + 0.05 * (1 - pace)) + 1)
    }

    // The pages that run along the panel as a line of words.
    private func idleLine(_ p: IdlePage, at now: Date = Date()) -> String? {
        switch p {
        case .last: return "LAST PLAYED · \(lastSong)"
        case .event: return calendar.next(at: now)?.title
        case .countdown:
            guard let c = countdownDate, !countdownLabel.isEmpty else { return nil }
            let days = Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: Date()), to: Calendar.current.startOfDay(for: c)).day ?? 0
            return days == 0 ? "TODAY · \(countdownLabel)" : "\(days) DAY\(days == 1 ? "" : "S") TO \(countdownLabel)"
        default: return nil
        }
    }

    // Minutes till rain starts, to the nearest 5, when that's within two hours.
    func rainIn(at now: Date) -> Int? {
        guard let s = weather?.rainStart?.timeIntervalSince(now), s > 0, s <= 7200 else { return nil }
        return max(5, Int((s / 300).rounded()) * 5)
    }

    // The idle page's frames: one still, a line to run along, or the meal's dance.
    func idleFrames(_ which: IdlePage? = nil, at now: Date = Date()) -> [[UInt8]] {
        let page = which ?? idlePage
        let (w, h) = panel.size, cal = Calendar.current
        let two = { (n: Int) in String(format: "%02d", n) }
        let c = cal.dateComponents([.hour, .minute, .month, .day, .weekday], from: now)
        let wx = weather
        if let line = idleLine(page, at: now) { return [words(line.uppercased(), ink: Self.cyan).0] }
        if page == .meal { return meal(c.hour ?? 12) }
        // Upright words and drawings, top to bottom.
        var rows: [Poster.Row] = []
        switch page {
        case .clock: rows = [.text("ATL", Self.cyan), .text(wx.map { "\($0.temp)°" } ?? "--", Self.magenta), .text(two(c.hour ?? 0), Self.white), .text(two(c.minute ?? 0), Self.white)]
        case .soon: rows = [.art(18, Self.drop), .text("RAIN", Self.cyan), .text("\(rainIn(at: now) ?? 5)", Self.white), .text("MIN", Self.magenta)]
        case .next:
            guard let e = calendar.next(at: now) else { break }
            let left = Int((e.start.timeIntervalSince(now) / 60).rounded(.up)), (hour, minute) = Self.hourMinute(e.start)
            rows = [.text("NEXT", Self.cyan)] + (minute == ":00" ? [.text(Self.hourWord(e.start), Self.white)] : [.text(hour, Self.white), .text(minute, Self.white)])
                + [.text("IN", Self.cyan), .text(left < 60 ? "\(left)M" : "\((left + 30) / 60)H", Self.magenta)]
        case .date: rows = [.text(cal.shortMonthSymbols[(c.month ?? 1) - 1].uppercased(), Self.magenta), .text("\(c.day ?? 1)", Self.white),
                            .text(cal.shortWeekdaySymbols[(c.weekday ?? 1) - 1].uppercased(), Self.cyan)]
        case .sky: rows = (wx.map { Weather.word($0.code) } ?? "SKY").map { .text(String($0), Self.cyan) }
        case .highLow: rows = [.text("HI", Self.magenta), .text(wx.map { "\($0.high)" } ?? "--", Self.white), .text("LO", Self.cyan), .text(wx.map { "\($0.low)" } ?? "--", Self.white)]
        case .rain:
            let chance = wx?.rain ?? 0
            rows = [.art(18, Self.drop), .text("\(chance)%", chance >= 50 ? Self.cyan : Self.white),
                    .text(chance >= 20 ? (wx?.rainAt.map { Self.hourWord($0) } ?? "") : "DRY", Self.magenta)]
        case .sun:
            let (rise, at) = Self.nextSun(wx)
            rows = [.art(20, { ctx, w, y in Self.sun(ctx, w, y, rising: rise) }), .text(rise ? "RISE" : "SET", Self.magenta),
                    .text(at.map { Self.hourMinute($0).0 } ?? "--", Self.white), .text(at.map { Self.hourMinute($0).1 } ?? "", Self.white)]
        case .moon:
            let f = Self.moonAge(now)
            let lit = Int(((1 - cos(f * 2 * .pi)) / 2 * 100).rounded())
            let name = f < 0.03 || f > 0.97 ? "NEW" : abs(f - 0.5) < 0.03 ? "FULL" : f < 0.5 ? "WAX" : "WANE"
            rows = [.art(20, { ctx, w, y in Self.moon(ctx, w, y, f) }), .text(name, Self.white), .text("\(lit)%", Self.cyan)]
        case .air:
            let aqi = wx?.aqi ?? 0, uv = Int((wx?.uv ?? 0).rounded())
            rows = [.text("AQI", Self.white), .text("\(aqi)", Self.level(aqi, [50, 100, 150, 200])), .text("UV", Self.white), .text("\(uv)", Self.level(uv, [2, 5, 7, 10]))]
        default: break
        }
        if !standing {
            let words = rows.compactMap { if case .text(let t, _) = $0 { return t } else { return nil } }.joined(separator: " ")
            let (p, pw) = Self.line(words, rows: h, ink: Self.cyan)
            return [pw <= w ? fit(p, width: pw) : p]
        }
        return [poster { Poster.stack(rows, in: $0, w: $1, h: $2) }]
    }

    // Green, yellow, orange, red, violet by the thresholds.
    static func level(_ v: Int, _ steps: [Int]) -> RGB {
        let colours = [RGB(0, 230, 90), RGB(255, 220, 0), RGB(255, 130, 0), RGB(255, 30, 30), RGB(190, 60, 255)]
        return colours[steps.firstIndex { v <= $0 } ?? steps.count]
    }
    static func hourWord(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "ha"
        return f.string(from: d).uppercased()
    }
    static func hourMinute(_ d: Date) -> (String, String) {
        let c = Calendar.current.dateComponents([.hour, .minute], from: d)
        let h = (c.hour ?? 0) % 12
        return ("\(h == 0 ? 12 : h)", String(format: ":%02d", c.minute ?? 0))
    }
    // The next of sunrise or sunset.
    static func nextSun(_ wx: Weather.Now?) -> (Bool, Date?) {
        let now = Date()
        let rise = wx?.sunrise.first { $0 > now }, set = wx?.sunset.first { $0 > now }
        if let set, rise == nil || set < rise! { return (false, set) }
        return (true, rise)
    }
    // The moon's age as a fraction of its month (0 new, 0.5 full), from a known new moon.
    static func moonAge(_ d: Date) -> Double {
        let days = d.timeIntervalSince(Date(timeIntervalSince1970: 947_182_440)) / 86_400  // 2000-01-06 18:14 UTC
        let f = (days / 29.530588853).truncatingRemainder(dividingBy: 1)
        return f < 0 ? f + 1 : f
    }

    // MARK: Drawing as it stands (smooth on a UX panel)

    // A picture drawn as it stands (top left first), into the panel's frame.
    func poster(crisp: Bool = false, _ draw: (CGContext, CGFloat, CGFloat) -> Void) -> [UInt8] {
        let (w, h) = panel.size, (sw, sh) = stand
        var rgba = [UInt8](repeating: 0, count: sw * sh * 4)
        rgba.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: sw, height: sh, bitsPerComponent: 8, bytesPerRow: sw * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return }
            ctx.translateBy(x: 0, y: CGFloat(sh))
            ctx.scaleBy(x: 1, y: -1)
            ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
            ctx.setShouldAntialias(Self.smooth && !crisp)
            draw(ctx, CGFloat(sw), CGFloat(sh))
        }
        var out = [UInt8](repeating: 0, count: w * h * 3)
        for y in 0..<h {
            for x in 0..<w {
                let (lx, ly) = standing ? (h - 1 - y, x) : (x, y)
                let s = (ly * sw + lx) * 4, t = (y * w + x) * 3
                for c in 0..<3 { out[t + c] = Self.smooth ? rgba[s + c] : rgba[s + c] >= 128 ? 255 : 0 }  // crisp keeps colours, edges hard
            }
        }
        return out
    }

    static func fill(_ ctx: CGContext, _ c: RGB) { ctx.setFillColor(CGColor(red: CGFloat(c.r) / 255, green: CGFloat(c.g) / 255, blue: CGFloat(c.b) / 255, alpha: 1)) }
    static func stroke(_ ctx: CGContext, _ c: RGB, _ width: CGFloat = 1) {
        ctx.setStrokeColor(CGColor(red: CGFloat(c.r) / 255, green: CGFloat(c.g) / 255, blue: CGFloat(c.b) / 255, alpha: 1))
        ctx.setLineWidth(width)
    }

    // A raindrop.
    static func drop(_ ctx: CGContext, _ w: CGFloat, _ y: CGFloat) {
        let c = w / 2
        fill(ctx, RGB(60, 160, 255))
        ctx.move(to: CGPoint(x: c, y: y + 2))
        ctx.addQuadCurve(to: CGPoint(x: c + 5, y: y + 12), control: CGPoint(x: c + 5, y: y + 7))
        ctx.addArc(center: CGPoint(x: c, y: y + 12), radius: 5, startAngle: 0, endAngle: .pi, clockwise: false)
        ctx.addQuadCurve(to: CGPoint(x: c, y: y + 2), control: CGPoint(x: c - 5, y: y + 7))
        ctx.fillPath()
    }

    // The sun half over the horizon, its rays out.
    static func sun(_ ctx: CGContext, _ w: CGFloat, _ y: CGFloat, rising: Bool) {
        let c = w / 2, horizon = y + 14
        fill(ctx, RGB(255, rising ? 200 : 120, rising ? 40 : 20))
        ctx.addArc(center: CGPoint(x: c, y: horizon), radius: 5, startAngle: .pi, endAngle: 0, clockwise: false)
        ctx.fillPath()
        stroke(ctx, RGB(255, 170, 30))
        for a in stride(from: Double.pi * 1.1, through: Double.pi * 1.9, by: Double.pi * 0.2) {
            ctx.move(to: CGPoint(x: c + 7 * cos(a), y: horizon + 7 * sin(a)))
            ctx.addLine(to: CGPoint(x: c + 9.5 * cos(a), y: horizon + 9.5 * sin(a)))
        }
        ctx.strokePath()
        stroke(ctx, RGB(255, 90, 160))
        ctx.move(to: CGPoint(x: 1, y: horizon + 0.5))
        ctx.addLine(to: CGPoint(x: w - 1, y: horizon + 0.5))
        ctx.strokePath()
    }

    // The moon, lit as it is tonight (age 0 new, 0.5 full).
    static func moon(_ ctx: CGContext, _ w: CGFloat, _ y: CGFloat, _ age: Double) {
        let r = 7.0, cx = Double(w) / 2, cy = Double(y) + 9
        let k = cos(age * 2 * .pi)
        for py in Int(cy - r)...Int(cy + r) {
            for px in Int(cx - r)...Int(cx + r) {
                let dx = Double(px) + 0.5 - cx, dy = Double(py) + 0.5 - cy
                guard dx * dx + dy * dy <= r * r else { continue }
                let half = (r * r - dy * dy).squareRoot()
                let lit = age < 0.5 ? dx > half * k : dx < -half * k
                fill(ctx, lit ? RGB(250, 240, 200) : RGB(40, 40, 70))
                ctx.fill(CGRect(x: px, y: py, width: 1, height: 1))
            }
        }
    }

    // MARK: Meals

    // Breakfast (5 to 11): milk pouring; lunch (11 to 4): ramen; then martinis till morning. All
    // tilting back and forth.
    func meal(_ hour: Int) -> [[UInt8]] {
        let n = 24
        return (0..<n).map { f in
            let tilt = 0.22 * sin(Double(f) / Double(n) * 2 * .pi)
            // Crisp pixel art: hard edges pack to a third of soft ones, so the dance keeps its pace.
            return poster(crisp: true) { ctx, w, h in
                switch hour {
                case 5..<11: Self.milk(ctx, w, h, tilt, f)
                case 11..<16: Self.ramen(ctx, w, h, tilt, f)
                default: Self.martinis(ctx, w, h, tilt, f)
                }
            }
        }
    }

    private static func turned(_ ctx: CGContext, about p: CGPoint, by a: Double, _ draw: () -> Void) {
        ctx.saveGState()
        ctx.translateBy(x: p.x, y: p.y)
        ctx.rotate(by: CGFloat(a))
        ctx.translateBy(x: -p.x, y: -p.y)
        draw()
        ctx.restoreGState()
    }

    // The carton upside down over the glass, its spout down, swaying as it pours; the milk
    // falling in a stream, the glass leaning a little the other way.
    static func milk(_ ctx: CGContext, _ w: CGFloat, _ h: CGFloat, _ tilt: Double, _ f: Int) {
        let c = w / 2, top = h * 0.08
        turned(ctx, about: CGPoint(x: c, y: top + 14), by: tilt) {
            // Body (its bottom at the top now), the blue band, a heart, then the gable pointing down.
            fill(ctx, RGB(245, 245, 255))
            ctx.fill(CGRect(x: c - 5, y: top, width: 10, height: 24))
            fill(ctx, RGB(60, 120, 255))
            ctx.fill(CGRect(x: c - 5, y: top + 10, width: 10, height: 5))
            fill(ctx, RGB(255, 80, 120))
            ctx.fill(CGRect(x: c - 1, y: top + 4, width: 2, height: 2))
            fill(ctx, RGB(245, 245, 255))
            ctx.move(to: CGPoint(x: c - 5, y: top + 24)); ctx.addLine(to: CGPoint(x: c, y: top + 31)); ctx.addLine(to: CGPoint(x: c + 5, y: top + 24))
            ctx.fillPath()
        }
        // The stream from the spout, swaying with the carton, broken into falling drops.
        let spoutX = c - CGFloat(17 * sin(tilt)), glass = h * 0.62
        fill(ctx, RGB(255, 255, 255))
        for y in stride(from: top + 32, to: glass + 8, by: 1) {
            let t = (y - (top + 32)) / (glass + 8 - top - 32)
            let x = spoutX + (c - spoutX) * t
            if (Int(y) + f * 2) % 5 != 0 { ctx.fill(CGRect(x: x - 0.5, y: y, width: 1, height: 1)) }
        }
        turned(ctx, about: CGPoint(x: c, y: glass + 26), by: -tilt * 0.4) {
            fill(ctx, RGB(250, 250, 255))
            ctx.fill(CGRect(x: c - 4.5, y: glass + 10, width: 9, height: 15))
            stroke(ctx, RGB(140, 200, 255))
            ctx.move(to: CGPoint(x: c - 6, y: glass)); ctx.addLine(to: CGPoint(x: c - 4.5, y: glass + 26))
            ctx.addLine(to: CGPoint(x: c + 4.5, y: glass + 26)); ctx.addLine(to: CGPoint(x: c + 6, y: glass))
            ctx.strokePath()
        }
    }

    // A wide bowl from the side: broth, a half egg, a fishcake swirl, nori at the back, noodles
    // at the surface; chopsticks across the rim lifting a short loop in and out; steam curling up.
    static func ramen(_ ctx: CGContext, _ w: CGFloat, _ h: CGFloat, _ tilt: Double, _ f: Int) {
        let c = w / 2, rim = h * 0.56, lift = CGFloat(3 * max(0, sin(Double(f) / 24 * 2 * .pi)))
        // Steam over the bowl.
        stroke(ctx, RGB(150, 150, 180))
        for k in 0..<2 {
            let x0 = c - 3.5 + CGFloat(k) * 7, phase = Double(f) / 24 * 2 * .pi + Double(k) * 2
            ctx.move(to: CGPoint(x: x0, y: rim - 36))
            for i in 1...9 {
                ctx.addLine(to: CGPoint(x: x0 + CGFloat(1.5 * sin(phase + Double(i) * 0.9)), y: rim - 36 + CGFloat(i) * 2.4))
            }
        }
        ctx.strokePath()
        turned(ctx, about: CGPoint(x: c, y: rim + 16), by: tilt * 0.35) {
            // Nori standing up at the back.
            fill(ctx, RGB(30, 80, 45))
            ctx.fill(CGRect(x: w - 6, y: rim - 9, width: 4, height: 9))
            // The broth.
            fill(ctx, RGB(255, 165, 70))
            ctx.fillEllipse(in: CGRect(x: 0.5, y: rim - 2, width: w - 1, height: 4))
            // Noodles at the surface.
            fill(ctx, RGB(255, 225, 110))
            for x in stride(from: 3, to: Int(w) - 3, by: 3) { ctx.fill(CGRect(x: CGFloat(x), y: rim - 1, width: 2, height: 1)) }
            // A half egg and a fishcake swirl.
            fill(ctx, RGB(255, 255, 245))
            ctx.fillEllipse(in: CGRect(x: 1.5, y: rim - 4, width: 5, height: 4))
            fill(ctx, RGB(255, 170, 0))
            ctx.fillEllipse(in: CGRect(x: 3, y: rim - 3, width: 2, height: 2))
            fill(ctx, RGB(255, 255, 255))
            ctx.fillEllipse(in: CGRect(x: c + 1, y: rim - 4, width: 4, height: 4))
            fill(ctx, RGB(255, 90, 160))
            ctx.fill(CGRect(x: c + 2.5, y: rim - 3, width: 1, height: 2))
            // The bowl: red with a white band, on its foot.
            fill(ctx, RGB(225, 45, 40))
            ctx.move(to: CGPoint(x: 0, y: rim + 1))
            ctx.addLine(to: CGPoint(x: w, y: rim + 1))
            ctx.addQuadCurve(to: CGPoint(x: c + 3, y: rim + 15), control: CGPoint(x: w - 0.5, y: rim + 13))
            ctx.addLine(to: CGPoint(x: c - 3, y: rim + 15))
            ctx.addQuadCurve(to: CGPoint(x: 0, y: rim + 1), control: CGPoint(x: 0.5, y: rim + 13))
            ctx.fillPath()
            fill(ctx, RGB(255, 255, 255))
            ctx.fill(CGRect(x: 1.5, y: rim + 5, width: w - 3, height: 1))
            fill(ctx, RGB(150, 25, 25))
            ctx.fill(CGRect(x: c - 3, y: rim + 15, width: 6, height: 2))
            // A loop of noodles lifted by the chopsticks.
            fill(ctx, RGB(255, 225, 110))
            for k in 0..<2 {
                let x = c - 3 + CGFloat(k) * 2
                ctx.fill(CGRect(x: x, y: rim - 5 - lift, width: 1, height: 5 + lift))
            }
            // The chopsticks, across the rim, lifting.
            stroke(ctx, RGB(205, 150, 95), 1)
            ctx.move(to: CGPoint(x: 0.5, y: rim - 11 - lift)); ctx.addLine(to: CGPoint(x: w - 0.5, y: rim - 5 - lift * 0.3))
            ctx.move(to: CGPoint(x: 0.5, y: rim - 7.5 - lift)); ctx.addLine(to: CGPoint(x: w - 0.5, y: rim - 2 - lift * 0.3))
            ctx.strokePath()
        }
    }

    static func martinis(_ ctx: CGContext, _ w: CGFloat, _ h: CGFloat, _ tilt: Double, _ f: Int) {
        let c = w / 2
        func glass(_ y: CGFloat, _ drink: RGB, _ a: Double) {
            turned(ctx, about: CGPoint(x: c, y: y + 26), by: a) {
                fill(ctx, drink)
                ctx.move(to: CGPoint(x: c - 6, y: y + 2)); ctx.addLine(to: CGPoint(x: c + 6, y: y + 2)); ctx.addLine(to: CGPoint(x: c, y: y + 12))
                ctx.fillPath()
                stroke(ctx, RGB(210, 235, 255))
                ctx.move(to: CGPoint(x: c - 7, y: y)); ctx.addLine(to: CGPoint(x: c, y: y + 13)); ctx.addLine(to: CGPoint(x: c + 7, y: y))
                ctx.move(to: CGPoint(x: c, y: y + 13)); ctx.addLine(to: CGPoint(x: c, y: y + 25))
                ctx.move(to: CGPoint(x: c - 4, y: y + 25.5)); ctx.addLine(to: CGPoint(x: c + 4, y: y + 25.5))
                ctx.strokePath()
                fill(ctx, RGB(90, 200, 60))
                ctx.fillEllipse(in: CGRect(x: c - 1, y: y + 4, width: 3, height: 3))
                stroke(ctx, RGB(255, 200, 120))
                ctx.move(to: CGPoint(x: c + 0.5, y: y + 5)); ctx.addLine(to: CGPoint(x: c + 5, y: y - 3))
                ctx.strokePath()
            }
        }
        glass(h * 0.1, RGB(120, 200, 255), tilt)
        glass(h * 0.55, RGB(255, 110, 190), -tilt)
    }
}

// Upright rows down the panel: words (each shrunk to fit the width) and drawings.
enum Poster {
    enum Row { case text(String, RGB); case art(CGFloat, (CGContext, CGFloat, CGFloat) -> Void) }

    static func stack(_ rows: [Row], in ctx: CGContext, w: CGFloat, h: CGFloat) {
        let heights = rows.map { row -> CGFloat in if case .art(let a, _) = row { return a } else { return 17 } }
        var y = max(0, (h - heights.reduce(0, +)) / 2)
        for (row, height) in zip(rows, heights) {
            switch row {
            case .art(_, let draw): draw(ctx, w, y)
            case .text(let s, let ink):
                var size: CGFloat = 13
                var font = PanelShow.font(for: s, size: size)
                var line = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [.font: font, NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true]))
                var lw = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
                if lw > w - 1 {
                    size *= (w - 1) / lw
                    font = PanelShow.font(for: s, size: size)
                    line = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [.font: font, NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true]))
                    lw = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
                }
                PanelShow.fill(ctx, ink)
                ctx.textPosition = CGPoint(x: (w - lw) / 2, y: y + 8 + size * 0.36)
                CTLineDraw(line, ctx)
            }
            y += height
        }
    }
}

// Today's events and the next two days', from the Mac's calendars (macOS asks once for access).
final class NextEvent {
    struct Event {
        var start: Date, minutes: Int, title: String
        var end: Date { start.addingTimeInterval(Double(minutes) * 60) }
    }
    private let store = EKEventStore()
    private(set) var events: [Event] = [], allowed = false
    // The one to show: the next to start, within 16 hours (tonight's, or tomorrow morning's).
    func next(at now: Date) -> Event? { events.first { $0.start > now && $0.start.timeIntervalSince(now) <= 16 * 3600 } }
    var onLook: ((String) -> Void)?
    private var asked = false, lookedAt = Date.distantPast

    func want() {
        if !asked {
            asked = true
            let done: (Bool, Error?) -> Void = { [weak self] ok, _ in if ok { DispatchQueue.main.async { self?.look() } } }
            if #available(macOS 14, *) { store.requestFullAccessToEvents(completion: done) } else { store.requestAccess(to: .event, completion: done) }
        }
        if Date().timeIntervalSince(lookedAt) > 300 { look() }
    }

    private func look() {
        let ok: Bool, had = (allowed, events.count), first = lookedAt == .distantPast
        lookedAt = Date()
        defer { if first || had != (allowed, events.count) { onLook?(allowed ? "calendar: \(events.count) events today and the next two days" : "calendar: no access") } }
        if #available(macOS 14, *) { ok = EKEventStore.authorizationStatus(for: .event) == .fullAccess } else { ok = EKEventStore.authorizationStatus(for: .event) == .authorized }
        allowed = ok
        guard ok else { events = []; return }
        let now = Date(), end = now.addingTimeInterval(2 * 86_400)
        events = store.events(matching: store.predicateForEvents(withStart: Calendar.current.startOfDay(for: now), end: end, calendars: nil))
            .filter { !$0.isAllDay && $0.calendar.title != Pris.calendarName }.sorted { $0.startDate < $1.startDate }
            .map { Event(start: $0.startDate, minutes: max(1, Int($0.endDate.timeIntervalSince($0.startDate) / 60)), title: String(($0.title ?? "").uppercased().prefix(24))) }
    }
}

// How much daylight in Atlanta: 0 with the sun 6 degrees under, 1 from 6 over (about an hour from
// one to the other). Worked out, not fetched. The same sum is in the bridge's rest.h.
enum Sun {
    static func light(_ d: Date = Date()) -> Double {
        let v = min(1, max(0, (up(d) + 6) / 12))
        return v * v * (3 - 2 * v)
    }
    // The sun's height, in degrees.
    static func up(_ d: Date) -> Double {
        let rad = Double.pi / 180, lat = 33.749 * rad, lon = -84.388
        let days = d.timeIntervalSince1970 / 86_400
        let day = (days - 10_957).truncatingRemainder(dividingBy: 365.25), hour = days.truncatingRemainder(dividingBy: 1) * 24
        let b = (day - 80) * 360 / 365 * rad
        let late = 9.87 * sin(2 * b) - 7.53 * cos(b) - 1.5 * sin(b)  // sundial against clock, minutes
        let tilt = 23.44 * sin(b) * rad, turned = (hour + late / 60 + lon / 15 - 12) * 15 * rad
        return asin(sin(lat) * sin(tilt) + cos(lat) * cos(tilt) * cos(turned)) / rad
    }
}

// Atlanta's weather from Open-Meteo (free, no key): now, today's high and low, the chance of rain
// over the next 8 hours, sunrise and sunset, and the air (US AQI, UV). Asked at most every 15
// minutes and only while the panel shows it.
final class Weather {
    struct Now: Equatable {
        var temp: Int, code: Int, high: Int, low: Int
        var rain = 0, rainAt: Date?  // the highest chance (%) in the next hours, and when
        var rainStart: Date?  // when a dry spell ends in the next three hours
        var sunrise: [Date] = [], sunset: [Date] = []  // today's and tomorrow's
        var aqi: Int?, uv: Double?
    }
    var onNow: ((Now) -> Void)?
    private var askedAt = Date.distantPast, now: Now?
    private static let place = "latitude=33.749&longitude=-84.388&timezone=America%2FNew_York"

    func want() {
        guard Date().timeIntervalSince(askedAt) > 900 else { return }
        askedAt = Date()
        let url = URL(string: "https://api.open-meteo.com/v1/forecast?\(Self.place)&current=temperature_2m,weather_code"
                      + "&hourly=precipitation_probability&forecast_hours=8&minutely_15=precipitation&forecast_minutely_15=12&daily=temperature_2m_max,temperature_2m_min,sunrise,sunset"
                      + "&temperature_unit=fahrenheit&forecast_days=2")!
        URLSession.shared.dataTask(with: url) { data, _, _ in
            guard let data, let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let c = j["current"] as? [String: Any], let d = j["daily"] as? [String: Any],
                  let t = c["temperature_2m"] as? Double, let code = c["weather_code"] as? Int,
                  let hi = (d["temperature_2m_max"] as? [Double])?.first, let lo = (d["temperature_2m_min"] as? [Double])?.first else {
                DispatchQueue.main.async { self.askedAt = Date().addingTimeInterval(-840) }  // try again in a minute
                return
            }
            var now = Now(temp: Int(t.rounded()), code: code, high: Int(hi.rounded()), low: Int(lo.rounded()))
            let local = DateFormatter()
            local.dateFormat = "yyyy-MM-dd'T'HH:mm"
            local.timeZone = TimeZone(identifier: "America/New_York")
            if let h = j["hourly"] as? [String: Any], let times = h["time"] as? [String], let chance = h["precipitation_probability"] as? [Int],
               let top = chance.indices.max(by: { chance[$0] < chance[$1] }), times.count == chance.count {
                now.rain = chance[top]
                now.rainAt = local.date(from: times[top])
            }
            // Each quarter hour's rain (mm) is of the 15 minutes before its time.
            if let q = j["minutely_15"] as? [String: Any], let times = q["time"] as? [String], let mm = (q["precipitation"] as? [Any])?.map({ ($0 as? NSNumber)?.doubleValue ?? 0 }),
               let wet = mm.firstIndex(where: { $0 >= 0.1 }), wet > 0, wet < times.count {
                now.rainStart = local.date(from: times[wet])?.addingTimeInterval(-900)
            }
            now.sunrise = (d["sunrise"] as? [String] ?? []).compactMap(local.date)
            now.sunset = (d["sunset"] as? [String] ?? []).compactMap(local.date)
            DispatchQueue.main.async { self.got(now) }
        }.resume()
        let air = URL(string: "https://air-quality-api.open-meteo.com/v1/air-quality?\(Self.place)&current=us_aqi,uv_index")!
        URLSession.shared.dataTask(with: air) { data, _, _ in
            guard let data, let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let c = j["current"] as? [String: Any] else { return }
            let aqi = (c["us_aqi"] as? NSNumber)?.intValue, uv = (c["uv_index"] as? NSNumber)?.doubleValue
            DispatchQueue.main.async { self.gotAir(aqi, uv) }
        }.resume()
    }
    private var air: (Int?, Double?) = (nil, nil)
    private func got(_ n: Now) {
        var n = n
        (n.aqi, n.uv) = air
        now = n
        onNow?(n)
    }
    private func gotAir(_ aqi: Int?, _ uv: Double?) {
        air = (aqi, uv)
        if var n = now { (n.aqi, n.uv) = air; now = n; onNow?(n) }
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
                if back < 22 { return blend(lx, ly, 1 - Double(back) / 22, .black, a) }
            }
            return .black
        }
    }

    // A bar of light sweeping up and down, its trail dithered out behind.
    func sweep(_ ink: [RGB]) -> [[UInt8]] {
        let (a, b) = pair(ink, Self.magenta, Self.blue)
        return loop(32) { f, _, lx, ly, _, sh in
            let span = Double(sh - 6), p = Double(f) / 16, pos = (p < 1 ? p : 2 - p) * span, down = p < 1
            let d = (Double(ly) - pos) * (down ? -1 : 1)  // how far behind the bar
            if d >= -3 && d <= 3 { return abs(d) < 1.5 ? Self.white : a }
            if d > 3 && d < 30 { return blend(lx, ly, 1 - (d - 3) / 27, .black, b) }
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
    // Flames in the look's colours (red and yellow without any): its first for the body, its second
    // for the tips, white at the hottest.
    func fire(_ ink: [RGB]) -> [[UInt8]] {
        let (body, tips) = pair(ink, RGB(255, 0, 0), RGB(255, 255, 0))
        let pal = [RGB.black, body, tips, Self.white]
        return loop { _, t, lx, ly, sw, sh in
            let x = Double(lx), y = Double(ly), up = y / Double(sh)
            let lick = sin(x * 0.9 + y * 0.32 + 2 * t) + sin(x * 0.45 - y * 0.21 + 3 * t) + sin(y * 0.13 + t)
            let heat = pow(up, 1.6) * 1.25 + lick * 0.16 - 0.1 - abs(x - Double(sw) / 2) / Double(sw) * 0.3
            var at = max(0, min(0.999, heat)) * Double(pal.count - 1)
            if Self.smooth { at = (at * 3).rounded(.down) / 3 }  // three shades between colours: it packs small
            let i = Int(at)
            return blend(lx, ly, at - Double(i), pal[i], pal[min(i + 1, pal.count - 1)])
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
            return blend(lx, ly, (v + 0.2) * 0.6, .black, a)
        }
    }

    // The old consoles' checkerboard, rolling along the panel and swaying.
    func checker(_ ink: [RGB]) -> [[UInt8]] {
        let (a, b) = pair(ink, Self.magenta, Self.blue)
        return loop { f, t, lx, ly, _, _ in
            let u = Double(lx) + 3 * sin(Double(ly) * 0.09 + t), v = Double(ly) + Double(f) * 10 / Double(Self.frameCount)
            let cell = Int((u / 5).rounded(.down)) + Int((v / 5).rounded(.down))
            return cell % 2 == 0 ? a : blend(lx, ly, 0.25, .black, b)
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
        // A moment at ML, the ride, a while at 11 (repeated frames cost nothing to send), again.
        let gap = 28, wait = 12, ride = 72, stop = 36, n = wait + ride + stop, last = Double(Self.floorNames.count - 1)
        return loop(n) { f, _, lx, ly, sw, sh in
            let t = Double(max(0, min(ride - 1, f - wait))) / Double(ride - 1), at = last * (1 - cos(t * .pi)) / 2  // floors gone by, eased
            if lx <= 1 || lx >= sw - 2 { return blend(lx, ly, 0.35, .black, Self.blue) }  // the shaft
            let top = sh * 34 / 100, bottom = top + 36, cx = sw / 2
            if ly >= top && ly <= bottom && lx >= 3 && lx <= sw - 4 {
                if ly == top || ly == bottom || lx == 3 || lx == sw - 4 { return Self.white }
                if ly >= top + 3 && ly <= top + 9 {  // the floor display
                    let name = Array(Self.floorNames[Int(at.rounded())]), x0 = name.count == 1 ? cx - 2 : cx - 4
                    for (i, c) in name.enumerated() where glyph(c, lx - x0 - i * 4, ly - top - 4) { return RGB(255, 0, 0) }
                    return .black
                }
                if lx == cx && ly > top + 11 { return car }  // the doors' seam
                return blend(lx, ly, 0.22, .black, car)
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
        return loop { frame, _, lx, ly, _, _ in
            let f = frame / 2
            let grown = frame < 8 ? (frame + 1) * sh / 8 : sh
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

// The panel's bridge on the network (panel-bridge/): heard by its "PANEL1 <w> <h> <linked>" every
// 2 s on port 4216; sent "PNL" + a letter + its bytes on port 4215.
final class PanelBridge {
    private let sock: Int32
    private var target: sockaddr_in?
    private let lock = NSLock()
    private(set) var heardAt = Date.distantPast
    private(set) var address: String?
    private(set) var linked = false  // the bridge has the panel over Bluetooth
    private(set) var size = (w: 96, h: 16)

    init() {
        sock = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        var yes: Int32 = 1
        setsockopt(sock, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(sock, SOL_SOCKET, SO_REUSEPORT, &yes, socklen_t(MemoryLayout<Int32>.size))
        var local = sockaddr_in()
        local.sin_family = sa_family_t(AF_INET)
        local.sin_port = UInt16(4216).bigEndian
        local.sin_addr.s_addr = INADDR_ANY
        _ = withUnsafePointer(to: &local) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(sock, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        Thread { self.listen() }.start()
    }

    private func listen() {
        var buf = [UInt8](repeating: 0, count: 256)
        while true {
            var from = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = withUnsafeMutablePointer(to: &from) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(sock, &buf, buf.count, 0, $0, &len) }
            }
            guard n >= 6 else { continue }
            if String(decoding: buf[0..<6], as: UTF8.self) == "PANEL1" {
                let words = String(decoding: buf[0..<n], as: UTF8.self).split(separator: " ")
                from.sin_port = UInt16(4215).bigEndian
                var text = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                inet_ntop(AF_INET, &from.sin_addr, &text, socklen_t(INET_ADDRSTRLEN))
                lock.lock()
                target = from
                address = String(cString: text)
                heardAt = Date()
                if words.count >= 4 { size = (Int(words[1]) ?? 96, Int(words[2]) ?? 16); linked = words[3] == "1" }
                lock.unlock()
            }
        }
    }

    func send(_ letter: Character, _ bytes: [UInt8]) {
        lock.lock()
        guard var t = target else { lock.unlock(); return }
        lock.unlock()
        let packet = Array("PNL".utf8) + [letter.asciiValue ?? 0] + bytes
        _ = withUnsafePointer(to: &t) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                sendto(sock, packet, packet.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
    }
}

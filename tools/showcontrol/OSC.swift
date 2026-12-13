// The show as OSC over UDP, for Notch (or anything that takes OSC) to drive a projection from:
// the three bands' levels 60 times a second, every hit as it's heard (sent early by the delay
// setting, for Notch's own frame and the projector), and the show's state. Addresses: README.

import Foundation

final class OSCOut {
    private let d = UserDefaults.standard
    var enabled: Bool { didSet { d.set(enabled, forKey: "oscOn"); target = nil; levels() } }
    var host: String { didSet { d.set(host, forKey: "oscHost"); target = nil } }
    var port: Int { didSet { d.set(port, forKey: "oscPort"); target = nil } }
    var delayMs: Int { didSet { d.set(delayMs, forKey: "oscDelay") } }  // Notch and the projector's lag
    var reading: (() -> Analyzer.Reading)?

    private let sock = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
    private var target: sockaddr_in?
    private let queue = DispatchQueue(label: "osc", qos: .userInteractive)
    private var timer: DispatchSourceTimer?

    init() {
        enabled = d.bool(forKey: "oscOn")
        host = d.string(forKey: "oscHost") ?? "127.0.0.1"
        port = d.object(forKey: "oscPort") as? Int ?? 7000
        delayMs = d.integer(forKey: "oscDelay")
        levels()
        hear()
    }

    // Projectors running processing/TilesBelt announce themselves ("SCOSC <port>" by broadcast to
    // 4217 every 2 s): each heard in the last 10 s gets the show too, whether or not Notch is on.
    // Each also says what it's showing and how it's set, for its screen here (Projector.swift).
    struct Projector: Decodable, Equatable {
        var name = "Projector", look = 0, scheme = 0, auto = false, across = 3, speed: Float = 0.5
        var reverse = false, upright = true, flipX = false, flipY = false, low = false, guides = false
        var w = 1280, h = 720, fps = 0
        var looks: [String] = [], schemes: [String] = [], shape: [Float] = [], pins: [Float]?
        var lens: [Float]?, grid: Bool?  // k1, k2, centre x, y; straight lines shown (newer sketches)
        var kick: Float?                 // how hard it hits on the kick, 0-2
        // TILES Belt, the autopilot's to run; any other projection is a thing of its own (its looks
        // are its own): it takes the music, the colours, Flash and Blackout, and nobody picks its
        // look but its own lane and page.
        var belt: Bool { looks.contains("Keys") && looks.contains("1113") }
        var lookName: String { looks.indices.contains(look) ? looks[look] : "" }
        var shortName: String { name.components(separatedBy: " (").first ?? name }
    }
    private let lock = NSLock()
    private var heard: [String: (to: sockaddr_in, at: Date, state: Projector?)] = [:]  // by "address:port"
    private var listen: DispatchSourceRead?

    private func current() -> [sockaddr_in] {
        lock.lock()
        defer { lock.unlock() }
        return heard.values.filter { Date().timeIntervalSince($0.at) < 10 }.map(\.to)
    }
    var projectors: [String] { current().map { String(cString: inet_ntoa($0.sin_addr)) } }
    // The projectors heard, by address, with what each last said.
    var projectorStates: [(ip: String, state: Projector)] {
        lock.lock()
        defer { lock.unlock() }
        return heard.filter { Date().timeIntervalSince($0.value.at) < 10 }.compactMap { k, v in v.state.map { (k, $0) } }.sorted { $0.ip < $1.ip }
    }
    var belts: [(ip: String, state: Projector)] { projectorStates.filter { $0.state.belt } }
    var others: [(ip: String, state: Projector)] { projectorStates.filter { !$0.state.belt } }
    var active: Bool { enabled || !current().isEmpty }

    // A command for one projector's sketch (/tb/...).
    func control(_ ip: String, _ address: String, _ args: [Arg]) {
        lock.lock()
        let t = heard[ip]?.to
        lock.unlock()
        guard let t else { return }
        let b = Self.packet(address, args)
        queue.async { [sock] in
            var to = t
            _ = withUnsafePointer(to: &to) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(sock, b, b.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
        }
    }

    private func hear() {
        let s = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        var yes: Int32 = 1
        setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &yes, 4)
        setsockopt(s, SOL_SOCKET, SO_REUSEPORT, &yes, 4)
        var a = sockaddr_in()
        a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        a.sin_family = sa_family_t(AF_INET)
        a.sin_port = UInt16(4217).bigEndian
        a.sin_addr.s_addr = INADDR_ANY
        let bound = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard bound == 0 else { close(s); return }
        let src = DispatchSource.makeReadSource(fileDescriptor: s, queue: queue)
        src.setEventHandler { [weak self] in
            var buf = [UInt8](repeating: 0, count: 2048)
            var from = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = withUnsafeMutablePointer(to: &from) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(s, &buf, buf.count, 0, $0, &len) }
            }
            // "SCOSC <port>", then the sketch's state as JSON.
            guard n > 6, let text = String(bytes: buf[0..<n], encoding: .utf8), text.hasPrefix("SCOSC "), let self else { return }
            let rest = text.dropFirst(6)
            let portText = rest.prefix { $0 != " " }
            guard let port = UInt16(portText.trimmingCharacters(in: .whitespacesAndNewlines)) else { return }
            let json = rest.dropFirst(portText.count).trimmingCharacters(in: .whitespaces)
            let state = json.isEmpty ? nil : try? JSONDecoder().decode(Projector.self, from: Data(json.utf8))
            from.sin_port = port.bigEndian
            let ip = String(cString: inet_ntoa(from.sin_addr)) + ":\(port)"  // a computer can run several
            self.lock.lock()
            self.heard[ip] = (from, Date(), state ?? self.heard[ip]?.state)
            self.lock.unlock()
        }
        src.resume()
        listen = src
    }

    // MARK: What it sends

    // A hit: /sc/kick, /sc/snare or /sc/hat with its strength, as close to when it's heard as the
    // delay allows.
    func hit(_ band: Analyzer.Band, _ strength: Float, played: Double) {
        guard active else { return }
        let address = band == .lows ? "/sc/kick" : band == .mids ? "/sc/snare" : "/sc/hat"
        Sync.later(own: Double(delayMs) / 1000, hit: true) { [weak self] in self?.send(address, [.float(strength)]) }
    }
    func bass(_ strength: Float, played: Double) {
        guard active else { return }
        Sync.later(own: Double(delayMs) / 1000, hit: true) { [weak self] in self?.send("/sc/bass", [.float(strength)]) }
    }

    // The state: when it changes, and every 2 s for a Notch that started late.
    private var lastState: [String: [Arg]] = [:], stateAt = Date.distantPast
    func state(bpm: Double, playing: Bool, flash: Bool, blackout: Bool, look: String, colours: [RGB]) {
        guard active else { return }
        var now: [String: [Arg]] = [
            "/sc/bpm": [.float(Float(bpm))], "/sc/playing": [.int(playing ? 1 : 0)], "/sc/flash": [.int(flash ? 1 : 0)],
            "/sc/blackout": [.int(blackout ? 1 : 0)], "/sc/look": [.string(look)],
        ]
        for (i, c) in colours.prefix(3).enumerated() {
            now["/sc/colour\(i + 1)"] = [.float(Float(c.r) / 255), .float(Float(c.g) / 255), .float(Float(c.b) / 255)]
        }
        let all = Date().timeIntervalSince(stateAt) > 2
        if all { stateAt = Date() }
        for (address, args) in now where all || lastState[address] != args { send(address, args) }
        lastState = now
    }

    // The three bands' levels, 60 times a second, while it's on.
    private func levels() {
        guard timer == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: 1.0 / 60)
        t.setEventHandler { [weak self] in
            guard let self, self.active, let r = self.reading?() else { return }
            for b in Analyzer.Band.allCases { self.send("/sc/\(b.rawValue)", [.float(Float(r.level(b)))]) }
        }
        t.resume()
        timer = t
    }

    // MARK: OSC

    enum Arg: Equatable { case float(Float), int(Int32), string(String) }

    func send(_ address: String, _ args: [Arg]) {
        var targets = current()
        if enabled, let t = resolve() { targets.append(t) }
        guard !targets.isEmpty else { return }
        let b = Self.packet(address, args)
        for t in targets {
            var to = t
            _ = withUnsafePointer(to: &to) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(sock, b, b.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
        }
    }

    private static func packet(_ address: String, _ args: [Arg]) -> [UInt8] {
        var b = Self.text(address) + Self.text("," + args.map { a -> String in
            switch a { case .float: return "f"; case .int: return "i"; case .string: return "s" }
        }.joined())
        for a in args {
            switch a {
            case .float(let f): b += withUnsafeBytes(of: f.bitPattern.bigEndian) { Array($0) }
            case .int(let i): b += withUnsafeBytes(of: i.bigEndian) { Array($0) }
            case .string(let s): b += Self.text(s)
            }
        }
        return b
    }

    // A string, its zero and padding to four bytes.
    private static func text(_ s: String) -> [UInt8] {
        var b = Array(s.utf8) + [0]
        while b.count % 4 != 0 { b.append(0) }
        return b
    }

    private func resolve() -> sockaddr_in? {
        if let target { return target }
        var hints = addrinfo(ai_flags: 0, ai_family: AF_INET, ai_socktype: SOCK_DGRAM, ai_protocol: 0, ai_addrlen: 0,
                             ai_canonname: nil, ai_addr: nil, ai_next: nil)
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &res) == 0, let r = res, let a = r.pointee.ai_addr else { return nil }
        defer { freeaddrinfo(res) }
        let t = a.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
        target = t
        return t
    }
}

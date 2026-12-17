// The LMD-9020 display (found by its broadcast, sent the music as packets), Spotify's song and
// cover, and keeping every output in time with what you actually hear.

import AppKit
import CoreAudio
import CoreMedia
import Foundation

// Learns the display's address from its broadcast ("LMD9020 1" every 2 s), then sends it
// packets: "LMDV", version 1, flags (bit 0: music playing), level, beat, 16 bands, style, colour
// scheme, then 64 samples of the waveform (signed bytes, about 5 ms, scaled to fill), then the
// colour for the one-colour scheme (5).
final class Link {
    private let sock: Int32
    private var target: sockaddr_in?
    private let lock = NSLock()
    private(set) var address: String?
    private(set) var heardAt = Date.distantPast  // its last announcement

    init(host: String?) {
        sock = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        var yes: Int32 = 1
        setsockopt(sock, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(sock, SOL_SOCKET, SO_REUSEPORT, &yes, socklen_t(MemoryLayout<Int32>.size))
        var local = sockaddr_in()
        local.sin_family = sa_family_t(AF_INET)
        local.sin_port = (displayPort + 1).bigEndian
        local.sin_addr.s_addr = INADDR_ANY
        _ = withUnsafePointer(to: &local) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(sock, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        if let host, !host.isEmpty {
            var a = sockaddr_in()
            a.sin_family = sa_family_t(AF_INET)
            a.sin_port = displayPort.bigEndian
            inet_pton(AF_INET, host, &a.sin_addr)
            target = a
            address = host
        }
        Thread { self.listen() }.start()
    }

    private func listen() {
        var buf = [UInt8](repeating: 0, count: 64)
        while true {
            var from = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = withUnsafeMutablePointer(to: &from) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(sock, &buf, buf.count, 0, $0, &len) }
            }
            guard n >= 7, String(decoding: buf[0..<7], as: UTF8.self) == "LMD9020" else { continue }
            from.sin_port = displayPort.bigEndian
            var text = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            inet_ntop(AF_INET, &from.sin_addr, &text, socklen_t(INET_ADDRSTRLEN))
            let ip = String(cString: text)
            lock.lock()
            target = from
            let moved = address != ip
            address = ip
            heardAt = Date()
            lock.unlock()
            if moved { UserDefaults.standard.set(ip, forKey: "host") }  // sent to at once after a restart
        }
    }

    func send(_ packet: [UInt8]) {
        lock.lock()
        guard var t = target else {
            lock.unlock()
            return
        }
        lock.unlock()
        _ = withUnsafePointer(to: &t) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                sendto(sock, packet, packet.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
    }
}

// MARK: - In time with what you hear

// The music is captured before it reaches the speakers; Bluetooth ones add 150-250 ms. Each
// output is held back by the speakers' delay (from Core Audio) plus the trim, less its own delay
// (the bulb's own ~150 ms means it is held back least), so the light lands on the sound.
enum Sync {
    static var trim = 0.0  // seconds, the user's adjustment
    private static var speakers = 0.0
    private static var checked = Date.distantPast
    private static let queue = DispatchQueue(label: "sync", qos: .userInteractive)

    static var live = false  // the music is from a sound card, already in the room: no speakers to wait for
    static var speakerDelay: Double {
        if live { return 0 }
        if Date().timeIntervalSince(checked) > 2 {
            checked = Date()
            speakers = outputLatency()
        }
        return speakers
    }

    // How long the captured sound takes to reach the app (measured on every buffer).
    static var captureLag = 0.0
    static var bufferLength = 0.0  // each captured buffer's length: a sound can wait up to this long in it
    // The clock capture timestamps are on, in seconds.
    static var now: Double { CMClockGetTime(CMClockGetHostTimeClock()).seconds }

    // Runs `work` once the sound has caught up, given how long this output takes itself. A hit (a
    // kick, snare, hat, swell, flash) takes the hits' shared extra, a feed (the display's bands, the
    // lamps' running frames) the feeds'.
    static func later(own: Double, hit: Bool = false, _ work: @escaping () -> Void) {
        let wait = speakerDelay + trim - own - captureLag + (hit ? hitExtra : feedExtra)
        if wait <= 0.002 {
            work()
        } else {
            queue.asyncAfter(deadline: .now() + wait, execute: work)
        }
    }

    // When a sound Spotify played at `played` (capture clock) is heard, as the hits land.
    static func heard(_ played: Double) -> Double { played + speakerDelay + trim + hitExtra }

    // MARK: Every output together

    // Each output's own delay (s) while it's in the show; nil when it isn't.
    private static let lock = NSLock()
    private static var owns: [String: Double] = [:]
    static func own(_ name: String, _ seconds: Double?) {
        lock.lock()
        owns[name] = seconds
        lock.unlock()
    }
    static var together = UserDefaults.standard.object(forKey: "together") as? Bool ?? true {
        didSet { UserDefaults.standard.set(together, forKey: "together") }
    }
    static var beat = 0.0  // the beat's period while the tempo is sure (else 0)
    // How much later than the sound everything lands so the slowest output keeps up: the hits, and
    // the feeds (which never move by beats, so they don't trail the music).
    private(set) static var hitExtra = 0.0, feedExtra = 0.0
    private(set) static var slowest = (name: "", seconds: 0.0)

    // Once a second: the slowest output against the time the speakers give. Short of it by 60 ms or
    // less, everything waits that much (not to be seen); more (a Matter bulb), the hits land whole
    // beats later instead, two at a time so a snare stays on the backbeat: displaced, but in time
    // with the music, and all together. Without a sure tempo, they just wait for the slowest.
    static func settle() {
        lock.lock()
        let top = owns.max { $0.value < $1.value }
        lock.unlock()
        slowest = (top?.key ?? "", top?.value ?? 0)
        let late = slowest.seconds - (speakerDelay + trim - captureLag)
        var feed = 0.0, hit = 0.0
        if together && late > 0.005 {
            feed = min(late, 0.06)
            hit = late <= 0.06 ? late : beat > 0.25 ? (late / (2 * beat)).rounded(.up) * 2 * beat : late
        }
        // Only a real change moves it, so the lights don't wander with every measurement.
        guard abs(hit - hitExtra) > 0.015 || abs(feed - feedExtra) > 0.015 else { return }
        (hitExtra, feedExtra) = (hit, feed)
        Capture.note(String(format: "together: slowest %@ %.0f ms, the speakers give %.0f ms; hits +%.0f ms, feeds +%.0f ms (beat %.0f ms)",
                            slowest.name, slowest.seconds * 1000, (speakerDelay + trim - captureLag) * 1000, hit * 1000, feed * 1000, beat * 1000))
    }

    private static func outputLatency() -> Double {
        var device = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &device) == noErr else { return 0 }
        func frames(_ selector: AudioObjectPropertySelector) -> UInt32 {
            var value: UInt32 = 0
            var s = UInt32(MemoryLayout<UInt32>.size)
            var a = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
            return AudioObjectGetPropertyData(device, &a, 0, nil, &s, &value) == noErr ? value : 0
        }
        var rate = 48000.0
        var rs = UInt32(MemoryLayout<Double>.size)
        var ra = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate,
                                            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectGetPropertyData(device, &ra, 0, nil, &rs, &rate)
        // The first output stream's own latency.
        var streamLatency: UInt32 = 0
        var sa = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioDevicePropertyScopeOutput,
                                            mElement: kAudioObjectPropertyElementMain)
        var ss: UInt32 = 0
        if AudioObjectGetPropertyDataSize(device, &sa, 0, nil, &ss) == noErr, ss >= UInt32(MemoryLayout<AudioStreamID>.size) {
            var streams = [AudioStreamID](repeating: 0, count: Int(ss) / MemoryLayout<AudioStreamID>.size)
            AudioObjectGetPropertyData(device, &sa, 0, nil, &ss, &streams)
            var la = AudioObjectPropertyAddress(mSelector: kAudioStreamPropertyLatency, mScope: kAudioObjectPropertyScopeGlobal,
                                                mElement: kAudioObjectPropertyElementMain)
            var ls = UInt32(MemoryLayout<UInt32>.size)
            AudioObjectGetPropertyData(streams[0], &la, 0, nil, &ls, &streamLatency)
        }
        let total = frames(kAudioDevicePropertyLatency) + frames(kAudioDevicePropertySafetyOffset) +
            frames(kAudioDevicePropertyBufferFrameSize) + streamLatency
        return rate > 0 ? Double(total) / rate : 0
    }
}

// MARK: - Spotify's song and cover

final class NowPlayingWatcher {
    struct Track: Equatable {
        var title = "", artist = "", artwork = ""
    }
    private(set) var track = Track()
    private(set) var playing = false, paused = false
    private(set) var reachable = true  // false: not allowed to ask Spotify
    private(set) var position = 0.0, length = 0.0  // seconds into the song, and its length
    var onNewTrack: ((Track, CGImage?) -> Void)?

    private static let source = """
        if application "Spotify" is running then
            tell application "Spotify"
                if player state is stopped then return "stopped"
                return (player state as string) & linefeed & (name of current track) & linefeed & ¬
                    (artist of current track) & linefeed & (artwork url of current track) & linefeed & ¬
                    (player position as string) & linefeed & ((duration of current track) as string)
            end tell
        end if
        return "stopped"
        """

    // Asked off the main thread (osascript), so the app never freezes while macOS waits on you to
    // let it control Spotify; `askingSince` says a question is still out.
    private let asking = DispatchQueue(label: "spotify")
    private(set) var askingSince: Date?
    func poll() {
        guard askingSince == nil else { return }
        askingSince = Date()
        asking.async {
            let (text, ok) = Self.ask()
            DispatchQueue.main.async {
                self.askingSince = nil
                self.apply(text, ok)
            }
        }
    }

    private static func ask() -> (String?, Bool) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = source.components(separatedBy: "\n").flatMap { ["-e", $0] }
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        do { try p.run() } catch { return (nil, false) }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines), p.terminationStatus == 0)
    }

    private func apply(_ result: String?, _ ok: Bool) {
        reachable = ok
        guard let text = result else { return }
        let parts = text.components(separatedBy: "\n")
        playing = parts.first == "playing"
        paused = parts.first == "paused"
        guard parts.count >= 4 else { return }
        if parts.count >= 6 {
            let n = { (s: String) in Double(s.replacingOccurrences(of: ",", with: ".")) ?? 0 }  // some locales write 1,5
            position = n(parts[4])
            length = n(parts[5]) / 1000
        }
        let next = Track(title: parts[1], artist: parts[2], artwork: parts[3])
        guard next != track else { return }
        track = next
        guard let url = URL(string: next.artwork) else {
            onNewTrack?(next, nil)
            return
        }
        URLSession.shared.dataTask(with: url) { data, _, _ in
            let image = data.flatMap { NSImage(data: $0)?.cgImage(forProposedRect: nil, context: nil, hints: nil) }
            DispatchQueue.main.async { if self.track == next { self.onNewTrack?(next, image) } }
        }.resume()
    }
}

func rgb(_ image: CGImage, size: Int) -> [UInt8] {
    var rgba = [UInt8](repeating: 0, count: size * size * 4)
    rgba.withUnsafeMutableBytes { buf in
        let ctx = CGContext(data: buf.baseAddress, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
    }
    var out = [UInt8](repeating: 0, count: size * size * 3)
    for i in 0..<(size * size) {
        out[i * 3] = rgba[i * 4]
        out[i * 3 + 1] = rgba[i * 4 + 1]
        out[i * 3 + 2] = rgba[i * 4 + 2]
    }
    return out
}

// The cover's strongest colours (up to three, 40 degrees apart), bright, for the lights.
func coverColours(_ image: CGImage) -> [RGB] {
    let size = 24
    let px = rgb(image, size: size)
    var weight = [Double](repeating: 0, count: 36), sat = [Double](repeating: 0, count: 36)
    for i in 0..<(size * size) {
        let r = Double(px[i * 3]) / 255, g = Double(px[i * 3 + 1]) / 255, b = Double(px[i * 3 + 2]) / 255
        let mx = max(r, g, b), mn = min(r, g, b), c = mx - mn
        guard c > 0.1, mx > 0.15 else { continue }
        var h = mx == r ? (g - b) / c : (mx == g ? (b - r) / c + 2 : (r - g) / c + 4)
        h = (h * 60).truncatingRemainder(dividingBy: 360)
        if h < 0 { h += 360 }
        let bin = Int(h / 10) % 36
        weight[bin] += c * c
        sat[bin] += c * c * c / mx
    }
    var picked: [Int] = []
    while picked.count < 3 {
        var best = -1
        for i in 0..<36 where !picked.contains(where: { min(abs($0 - i), 36 - abs($0 - i)) < 4 }) {
            if best < 0 || weight[i] > weight[best] { best = i }
        }
        guard best >= 0, weight[best] > 0, picked.isEmpty || weight[best] > weight[picked[0]] / 6 else { break }
        picked.append(best)
    }
    if picked.isEmpty { return [RGB(255, 236, 210)] }  // a grey cover: warm white
    return picked.map { bin in
        RGB(hue: Double(bin) * 10 + 5, saturation: max(0.6, min(1, sat[bin] / max(weight[bin], 1e-6))))
    }
}

// The display's log lines, sent over Wi-Fi to whichever Mac drives its visualizer (on port 4212),
// kept in ~/Library/Logs/Show Control/display.log (last 2 MB) for when a cover won't come.
final class DisplayLog {
    static var onLine: ((String) -> Void)?  // each line as it comes, on the listening thread
    init() { Thread { self.listen() }.start() }

    private func listen() {
        let sock = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        var local = sockaddr_in()
        local.sin_family = sa_family_t(AF_INET)
        local.sin_port = (displayPort + 2).bigEndian
        local.sin_addr.s_addr = INADDR_ANY
        _ = withUnsafePointer(to: &local) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(sock, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        let dir = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("Logs/Show Control")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("display.log")
        if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: nil) }
        guard let file = try? FileHandle(forWritingTo: url) else { return }
        file.seekToEndOfFile()
        let stamp = DateFormatter()
        stamp.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        var buf = [UInt8](repeating: 0, count: 512)
        while true {
            let n = recv(sock, &buf, buf.count, 0)
            guard n > 0 else { continue }
            let text = String(decoding: buf[0..<n], as: UTF8.self)
            Self.onLine?(text)
            let line = stamp.string(from: Date()) + "  " + text
            file.write(Data((line.hasSuffix("\n") ? line : line + "\n").utf8))
            if file.offsetInFile > 2_000_000 {  // start again rather than grow without end
                file.truncateFile(atOffset: 0)
            }
        }
    }
}

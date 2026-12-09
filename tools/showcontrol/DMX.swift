// DMX through an ENTTEC Open DMX USB: a plain FTDI serial chip, so the Mac makes the signal
// itself, about 40 times a second: a break, a mark, then the start code and 512 channels at
// 250 kbaud, 8N2. Found by the chip's maker (FTDI, 0403), never another USB serial port (the
// LMD's ESP32 is one too); looked for again every 2 s while it's missing.

import Foundation
import IOKit
import IOKit.serial

// A DMX light: where it starts and what its channels are, one letter each.
//   D dimmer  R G B W A U colours  S strobe rate  F always full  X unused (0)
struct DMXLight: Codable, Equatable, Identifiable {
    var id = UUID().uuidString
    var name: String
    var address: Int  // 1-512
    var layout: String

    static let layouts: [(String, String)] = [
        ("RGB", "RGB"), ("DRGB", "Dimmer + RGB"), ("RGBW", "RGBW"), ("DRGBW", "Dimmer + RGBW"),
        ("DRGBS", "Dimmer + RGB + strobe"), ("DRGBWS", "Dimmer + RGBW + strobe"), ("D", "Dimmer only"),
        ("DS", "Strobe (intensity + rate)"),
    ]
    var channels: [Character] { Array(layout.uppercased()).filter { "DRGBWAUSFX".contains($0) } }
}

final class DMXOut {
    private let lock = NSLock()
    private var universe = [UInt8](repeating: 0, count: 512)
    private var fd: Int32 = -1
    private(set) var port: String?  // the interface's device, while it's open
    var lights: [String: DMXLight] = [:] {  // by fixture id ("dmx:<id>")
        didSet { lock.lock(); universe = [UInt8](repeating: 0, count: 512); lock.unlock() }
    }
    var strobing = false  // Strobe held: the strobe channels run fast

    init() { Thread { self.run() }.start() }

    // A light's colour (its brightness already in it) onto its channels.
    func show(_ c: RGB, id: String) {
        guard let l = lights[id] else { return }
        let ch = l.channels, level = c.level
        var (r, g, b) = (Double(c.r), Double(c.g), Double(c.b))
        // With a dimmer, the dimmer takes the level and the colours stay full, for finer fades.
        if ch.contains("D"), level > 0, ch.contains(where: { "RGBW".contains($0) }) {
            let k = 255 / Double(level)
            (r, g, b) = (r * k, g * k, b * k)
        }
        var w = 0.0
        if ch.contains("W") { w = min(r, g, b); (r, g, b) = (r - w, g - w, b - w) }
        let value: (Character) -> UInt8 = { c in
            switch c {
            case "D": return UInt8(level)
            case "R": return UInt8(min(255, r.rounded()))
            case "G": return UInt8(min(255, g.rounded()))
            case "B": return UInt8(min(255, b.rounded()))
            case "W": return UInt8(min(255, w.rounded()))
            case "S": return self.strobing && level > 0 ? 230 : 0
            case "F": return 255
            default: return 0
            }
        }
        lock.lock()
        for (i, c) in ch.enumerated() where l.address - 1 + i < 512 && l.address >= 1 {
            universe[l.address - 1 + i] = value(c)
        }
        lock.unlock()
    }

    func blank(_ id: String) { show(.black, id: id) }
    // A light's channel values now (for tests and a readout).
    func values(_ id: String) -> [UInt8] {
        guard let l = lights[id], l.address >= 1 else { return [] }
        lock.lock(); defer { lock.unlock() }
        return Array(universe[(l.address - 1)..<min(512, l.address - 1 + l.channels.count)])
    }
    func blackout() { lock.lock(); universe = [UInt8](repeating: 0, count: 512); lock.unlock() }

    // MARK: The signal

    private func run() {
        var packet = [UInt8](repeating: 0, count: 513)  // start code 0, then the channels
        var lookedAt = Date.distantPast
        while true {
            if fd < 0 {
                if Date().timeIntervalSince(lookedAt) > 2 { lookedAt = Date(); open() }
                if fd < 0 { Thread.sleep(forTimeInterval: 0.2); continue }
            }
            let start = Date()
            lock.lock()
            packet.replaceSubrange(1...512, with: universe)
            lock.unlock()
            // Break (at least 88 us), mark after break (at least 8 us), then the frame.
            dmx_break(fd, 1)
            usleep(120)
            dmx_break(fd, 0)
            usleep(16)
            let sent = packet.withUnsafeBytes { write(fd, $0.baseAddress, 513) }
            if sent != 513 { close(); continue }
            tcdrain(fd)
            let left = 0.025 - Date().timeIntervalSince(start)
            if left > 0 { Thread.sleep(forTimeInterval: left) }
        }
    }

    private func open() {
        guard let path = Self.findFTDI() else { return }
        let f = Darwin.open(path, O_RDWR | O_NOCTTY | O_NONBLOCK)
        guard f >= 0 else { return }
        _ = fcntl(f, F_SETFL, 0)
        var t = termios()
        tcgetattr(f, &t)
        cfmakeraw(&t)
        t.c_cflag |= tcflag_t(CLOCAL | CREAD | CS8 | CSTOPB)
        t.c_cflag &= ~tcflag_t(PARENB | CRTSCTS)
        tcsetattr(f, TCSANOW, &t)
        guard dmx_speed(f, 250_000) == 0 else { Darwin.close(f); return }
        fd = f
        port = path
    }

    private func close() {
        if fd >= 0 { Darwin.close(fd) }
        fd = -1
        port = nil
    }

    // The first serial port whose USB device is FTDI's (vendor 0x0403).
    static func findFTDI() -> String? {
        guard let matching = IOServiceMatching(kIOSerialBSDServiceValue) as NSMutableDictionary? else { return nil }
        matching[kIOSerialBSDTypeKey] = kIOSerialBSDAllTypes
        var iter: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iter) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iter) }
        while true {
            let s = IOIteratorNext(iter)
            guard s != 0 else { return nil }
            defer { IOObjectRelease(s) }
            let vendor = IORegistryEntrySearchCFProperty(s, kIOServicePlane, "idVendor" as CFString, kCFAllocatorDefault,
                                                         IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)) as? Int
            guard vendor == 0x0403,
                  let path = IORegistryEntryCreateCFProperty(s, kIOCalloutDeviceKey as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String
            else { continue }
            return path
        }
    }
}

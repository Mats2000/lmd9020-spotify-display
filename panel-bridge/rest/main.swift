// Draws what the panel shows when the bridge is on its own, with Show Control's own drawing code,
// into rest.bin (built into the firmware). Run it with make.sh; the layout is read by src/rest.h.

import AppKit

let show = PanelShow()
PanelShow.smooth = true
let ink = schemeLampColours[0]  // Sentia
let (W, H) = (96, 16)

func frames(_ c: PanelShow.Content) -> [[UInt8]] {
    switch c {
    case .neon: return show.neon(ink)
    case .plasma: return show.plasma(ink)
    case .rise: return show.rise(ink)
    case .number: return show.number(ink)
    case .elevator: return show.elevator(ink)
    case .lightning: return show.lightning(ink)
    case .drip: return show.drip(ink)
    case .sweep: return show.sweep(ink)
    case .tunnel: return show.tunnel(ink)
    case .fire: return show.fire(ink)
    case .helix: return show.helix(ink)
    case .warp: return show.warp(ink)
    case .ripple: return show.ripple(ink)
    case .checker: return show.checker(ink)
    default: fatalError("no loop \(c)")
    }
}
func packed(_ f: [UInt8]) -> [UInt8] {
    let (start, data) = LEDPanel.programParts(LEDPanel.drawBlock(f, width: W, height: H, mode: .still, speed: 127))
    return start + data
}

// Sets: the loops, the three meals, the moon's month.
var sets: [[[UInt8]]] = PanelShow.loops.map(frames)
for hour in [6, 12, 20] { sets.append(show.meal(hour)) }
let phases = 60
sets.append((0..<phases).map { i in
    let f = Double(i) / Double(phases), lit = Int(((1 - cos(f * 2 * .pi)) / 2 * 100).rounded())
    let name = f < 0.03 || f > 0.97 ? "NEW" : abs(f - 0.5) < 0.03 ? "FULL" : f < 0.5 ? "WAX" : "WANE"
    return show.poster {
        Poster.stack([.art(20, { PanelShow.moon($0, $1, $2, f) }), .text(name, PanelShow.white), .text("\(lit)%", PanelShow.cyan)], in: $0, w: $1, h: $2)
    }
})

// A cell 16 wide, as it stands: drawn at the top of the panel, then cut out.
func cell(_ height: Int, _ draw: (CGContext, CGFloat, CGFloat) -> Void) -> [UInt8] {
    let p = show.poster(draw)
    return (0..<height).flatMap { ly in (0..<H).flatMap { lx -> [UInt8] in let i = ((H - 1 - lx) * W + ly) * 3; return [p[i], p[i + 1], p[i + 2]] } }
}
var words = (0...59).map { String(format: "%02d", $0) } + (0...59).map { String(format: ":%02d", $0) }
words += (-20...300).map(String.init) + (-20...120).map { "\($0)°" } + (0...100).map { "\($0)%" }
words += Calendar.current.shortMonthSymbols.map { $0.uppercased() } + Calendar.current.shortWeekdaySymbols.map { $0.uppercased() }
words += ["AM", "PM"].flatMap { half in (1...12).map { "\($0)\(half)" } }
words += (0...59).map { "\($0)M" } + (1...16).map { "\($0)H" } + ["RAIN", "MIN", "NEXT", "IN"]
words += ["ATL", "--", "HI", "LO", "DRY", "RISE", "SET", "AQI", "UV"] + Set("CLEARCLOUDFOGSNOWSTORMRAIN").map(String.init).sorted()
words = NSOrderedSet(array: words).array as! [String]

var out = [UInt8](), blob = [UInt8]()
func le16(_ v: Int) -> [UInt8] { [UInt8(v & 255), UInt8(v >> 8)] }
func le32(_ v: Int) -> [UInt8] { le16(v & 0xffff) + le16(v >> 16) }
var table = [UInt8](), cells = [UInt8](), setTable = [UInt8](), n = 0
for s in sets {
    setTable += le16(n) + le16(s.count)
    for f in s { let p = packed(f); table += le32(blob.count) + le32(p.count); blob += p; n += 1 }
}
// Words are grey (the bridge inks them), drawings in their own colours.
func add(_ name: String, colour: Bool, height: Int, _ bytes: [UInt8]) {
    let key = Array(name.utf8)
    precondition(key.count <= 9, name)
    cells += key + [UInt8](repeating: 0, count: 10 - key.count) + [colour ? 1 : 0, UInt8(height)] + le32(blob.count)
    blob += bytes
}
for w in words {
    let c = cell(17) { c, width, _ in Poster.stack([.text(w, PanelShow.white)], in: c, w: width, h: 17) }
    add(w, colour: false, height: 17, stride(from: 0, to: c.count, by: 3).map { c[$0] })
}
add("@drop", colour: true, height: 18, cell(18) { c, w, _ in PanelShow.drop(c, w, 0) })
add("@rise", colour: true, height: 20, cell(20) { c, w, _ in PanelShow.sun(c, w, 0, rising: true) })
add("@set", colour: true, height: 20, cell(20) { c, w, _ in PanelShow.sun(c, w, 0, rising: false) })

let count = cells.count / 16
out = Array("RST1".utf8) + le16(sets.count) + le16(PanelShow.loops.count) + le16(n) + le16(count) + setTable + table + cells
out += [UInt8](repeating: 0, count: (4 - out.count % 4) % 4)
let here = URL(fileURLWithPath: CommandLine.arguments[1])
try! Data(out + blob).write(to: here.appendingPathComponent("rest.bin"))

// For the test: the app's own clock page at 14:05 with no weather, to match byte for byte.
var at = DateComponents(); (at.year, at.month, at.day, at.hour, at.minute) = (2026, 12, 14, 14, 5)
try! Data(packed(show.idleFrames(.clock, at: Calendar.current.date(from: at)!)[0])).write(to: URL(fileURLWithPath: CommandLine.arguments[2]).appendingPathComponent("clock.ref"))
// And a title as sendEvents sends it.
let name = PanelShow.cells(Array("DENTIST").map { (String($0), PanelShow.white) }, rows: H)
let grey = (0..<name.1).flatMap { x in (0..<H).map { y in name.0[(y * name.1 + x) * 3] >> 4 } }
try! Data(LEDPanel.be16(name.1) + LEDPanel.lzss(stride(from: 0, to: grey.count, by: 2).map { grey[$0] << 4 | grey[$0 + 1] }))
    .write(to: URL(fileURLWithPath: CommandLine.arguments[2]).appendingPathComponent("title.ref"))
// And a day: an hour's event gone by, two to come, rain from 8 in the evening.
let cal = Calendar.current, noon = cal.date(from: at)!
func today(_ h: Int, _ m: Int) -> Date { cal.date(bySettingHour: h, minute: m, second: 0, of: noon)! }
let events = [(10, 0, 60), (15, 30, 90), (17, 0, 20)].map { NextEvent.Event(start: today($0.0, $0.1), minutes: $0.2, title: "") }
try! Data(show.day(at: noon, events: events, wet: [20, 21, 22].map { today($0, 0) }).map(packed).flatMap { LEDPanel.be16($0.count) + $0 })
    .write(to: URL(fileURLWithPath: CommandLine.arguments[2]).appendingPathComponent("day.ref"))
print("\(sets.count) sets, \(n) pictures, \(count) words, \((out.count + blob.count) / 1024) KB; biggest picture \(sets.flatMap { $0 }.map { packed($0).count }.max()!) bytes")
exit(0)

// TILES unit 4 as a show desk, while it's in its Show desk mode (the menu's column 4, row 3,
// controller mode); the frames go out regardless and TILES only takes them then. Row 1: six
// projector hot cues; row 2: six light hot cues (both chosen on the TILES page); row 3: the
// autopilot off, club, lounge, rave, dubstep, and the colours stepping from Sentia to one colour;
// row 4: Flash, Strobe, Blackout, the LMD's hologram (1113, the globe, the E), Freeze, Tap. A projector cue brings its pair
// on the LED panel with it. The keys stay TILES' own. Pads come in as
// notes, each one's pressure as a CC; every pad's colour goes back 15 times a second (Tiles.swift;
// the firmware's side: services/README.md, "Show desk").

import Foundation

final class TilesDesk {
    private weak var show: Show?
    var enabled = UserDefaults.standard.bool(forKey: "tilesDesk") {
        didSet { UserDefaults.standard.set(enabled, forKey: "tilesDesk"); if !enabled { send(on: false) } }
    }
    // The hot cues: projector looks by name, light patterns by movement.
    var cues: [String] = UserDefaults.standard.stringArray(forKey: "deskCues") ?? ["Keys", "1113", "Lightning", "Stars", "Tunnel", "Radar"] {
        didSet { UserDefaults.standard.set(cues, forKey: "deskCues") }
    }
    var lights: [LampLook.Movement] = TilesDesk.savedLights() {
        didSet { UserDefaults.standard.set(lights.map(\.rawValue), forKey: "deskLights") }
    }
    private static func savedLights() -> [LampLook.Movement] {
        let saved = (UserDefaults.standard.stringArray(forKey: "deskLights") ?? []).compactMap(LampLook.Movement.init)
        return saved.count == 6 ? saved : [.chase, .pulse, .strike, .gradient, .twinkle, .flow]
    }
    // Every projector look, for the cues (TILES Belt's, in its order).
    static let projectorLooks = ["Keys", "E", "1113", "Chevrons", "Pads", "Flip", "Rings", "Waves", "Shards", "Lightning",
                                 "Cubes", "Relief", "Scanner", "Pop", "Snake", "Glitch", "Stars", "Sonar", "Tunnel", "Radar"]
    static let patternNames: [LampLook.Movement: String] = [.chase: "Chase", .pulse: "Pulse", .strike: "Strobe", .gradient: "Wash",
                                                            .twinkle: "Twinkle", .flow: "Flow", .flexing: "Breathe", .stacking: "Stack",
                                                            .progress: "Progress", .wobble: "Wobble"]
    // The colours, stepping from Sentia to one colour.
    static let palettes: [Autopilot.Palette] = [.sentia, .ice, .sunset, .cover, .single]

    var kick: Double { 1 }           // the projector's kick, by the desk (the scene's own as it is)
    private var down = [Date?](repeating: nil, count: 24)
    private var pressure = [Double](repeating: 0, count: 24)
    private var lastTap = [Int: Date]()  // each pad's last hit, for double hits
    private var taps: [Double] = []
    private var timer: Timer?
    private var fading: Timer?
    private var logged = 0  // the first hits go in capture.log, to see the link working

    init(show: Show) {
        self.show = show
        let link = show.rig.tiles
        link.onDesk = { [weak self] n, d, v in DispatchQueue.main.async { self?.hit(n, down: d, velocity: v) } }
        link.onDeskPressure = { [weak self] p, v in DispatchQueue.main.async { self?.press(p, v) } }
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 15, repeats: true) { [weak self] _ in self?.tick() }
    }

    var connected: Bool { show?.rig.tiles.deskName != nil }

    // MARK: In

    private func press(_ pad: Int, _ v: Int) {
        pressure[pad] = Double(v) / 127
        guard let show else { return }
        switch pad {
        case 18 where show.flash: show.rig.flashLevel = 0.35 + 0.65 * pressure[18]
        case 19 where show.strobe: show.rig.strobeDivide = pressure[19] < 0.4 ? 1 : pressure[19] < 0.75 ? 2 : 4
        default: break
        }
    }

    private func hit(_ n: Int, down isDown: Bool, velocity: Int) {
        if logged < 5 { logged += 1; Capture.note("desk: pad \(n + 1) \(isDown ? "down" : "up") from \(show?.rig.tiles.deskName ?? "?")\(enabled ? "" : " (desk off)")") }
        guard enabled, let show, (0..<24).contains(n) else { return }
        let now = Date(), was = down[n]
        down[n] = isDown ? now : nil
        if isDown { pressure[n] = max(pressure[n], Double(velocity) / 127) }
        let held = was.map { now.timeIntervalSince($0) } ?? 0
        let double = isDown && (lastTap[n].map { now.timeIntervalSince($0) < 0.35 } ?? false)
        if isDown { lastTap[n] = now }
        if n >= 18 { perform(n, isDown, held: held, double: double, velocity: velocity); return }
        guard isDown else { return }
        switch n {
        case 0..<6: cue(cues[n])
        case 6..<12: pattern(lights[n - 6])
        case 12..<17: show.autopilot = Show.deskStyles[n - 12]
        default:  // 17: the colours, Sentia to one colour
            let all = Self.palettes, i = show.palette.flatMap { all.firstIndex(of: $0) } ?? -1
            let next = all[(i + 1) % all.count]
            show.palette = next
            let scheme: [Autopilot.Palette: String] = [.sentia: "Sentia", .ice: "Ice", .sunset: "Amber", .cover: "Cover Colours"]
            if let s = scheme[next] { show.schemeName = s }  // with the autopilot off too
        }
    }

    // The performance row.
    private func perform(_ n: Int, _ isDown: Bool, held: Double, double: Bool, velocity: Int) {
        guard let show else { return }
        switch n {
        case 18:  // Flash, harder brighter
            if isDown { show.rig.flashLevel = 0.35 + 0.65 * Double(velocity) / 127 }
            show.flash = isDown
        case 19:  // Strobe, harder faster
            if isDown { show.rig.strobeDivide = 1 }
            show.strobe = isDown
        case 20:  // Blackout: a hit toggles, a double hit fades out over a bar
            guard isDown else { return }
            if double { fadeOut() } else if fading != nil { endFade() } else { show.blackout.toggle() }  // a hit mid-fade brings it back
        case 21:  // the LMD's hologram in the cover's place: 1113, the globe, the E, round (never the album art)
            guard isDown else { return }
            show.lmdCover = show.lmdCover >= 1 && show.lmdCover < 3 ? show.lmdCover + 1 : 1
        case 22:  // Freeze the look: the autopilot holds what it shows
            if isDown { show.freeze.toggle() }
        case 23: tap(isDown, held: held)
        default: break
        }
    }

    // MARK: Doing

    // The LED panel's loop paired with each projector look (as the autopilot pairs them).
    static let panelPair: [String: PanelShow.Content] = [
        "1113": .number, "Keys": .checker, "Lightning": .lightning, "Stars": .warp, "Sonar": .ripple, "Tunnel": .tunnel,
        "Radar": .sweep, "Snake": .elevator, "Pop": .rise, "Glitch": .neon, "Scanner": .bars, "Waves": .plasma,
        "Rings": .drip, "Cubes": .helix, "Shards": .lightning,
    ]

    // A projector cue, its panel pair with it; again, both let go.
    private func cue(_ look: String) {
        guard let show else { return }
        var p = show.pins
        if p["projector"] == look {
            p["projector"] = nil
            if let pair = Self.panelPair[look], p["panel"] == pair.rawValue { p["panel"] = nil }
        } else {
            p["projector"] = look
            p["panel"] = Self.panelPair[look]?.rawValue ?? p["panel"]
        }
        show.pins = p
    }

    // The desk's own look for a movement, in the master colour scheme (a saved preset may carry
    // colours of its own), made the first time.
    private func deskLook(_ m: LampLook.Movement) -> LampLook? {
        guard let show else { return nil }
        let name = "Desk " + (Self.patternNames[m] ?? m.rawValue.capitalized)
        if let l = show.looks.first(where: { $0.name == name && $0.movement == m && $0.source == .scheme }) { return l }
        let made = LampLook(name: name, movement: m, source: .scheme)
        show.looks.append(made)
        return made
    }

    // A pattern on every light that plays looks (the bulbs keep their own); again, let go.
    private func pattern(_ m: LampLook.Movement) {
        guard let show, let look = deskLook(m) else { return }
        let lights = show.fixtures.filter { $0.kind != .matter && show.main(of: $0) == nil }
        let pin = "look:" + look.id.uuidString
        let on = !lights.isEmpty && lights.allSatisfy { show.pins["f:" + $0.id] == pin }
        var p = show.pins
        for f in lights { p["f:" + f.id] = on ? nil : pin }
        show.pins = p
    }

    private func patternOn(_ m: LampLook.Movement) -> Bool {
        let name = "Desk " + (Self.patternNames[m] ?? m.rawValue.capitalized)
        guard let show, let look = show.looks.first(where: { $0.name == name && $0.movement == m && $0.source == .scheme }) else { return false }
        let lights = show.fixtures.filter { $0.kind != .matter && show.main(of: $0) == nil }
        return !lights.isEmpty && lights.allSatisfy { show.pins["f:" + $0.id] == "look:" + look.id.uuidString }
    }

    private func fadeOut() {
        guard let show else { return }
        endFade()
        show.blackout = false
        let bar = 4 * ((show.rig.beatGrid.1 > 0.25) ? show.rig.beatGrid.1 : 0.5), began = Date()
        fading = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] t in
            let f = Date().timeIntervalSince(began) / bar
            if f >= 1 { t.invalidate(); show.blackout = true; self?.endFade() }
            else { show.deskFade = 1 - f }
        }
    }

    private func endFade() {
        fading?.invalidate()
        fading = nil
        show?.deskFade = 1
    }

    // Tap tempo: four or more taps set the beat, landing on the last; held 2 s, the music's again.
    private func tap(_ isDown: Bool, held: Double) {
        guard let show else { return }
        if !isDown { if held >= 2 { show.rig.tapped = nil; taps = [] }; return }
        let now = Sync.now
        if let last = taps.last, now - last > 2 { taps = [] }
        taps.append(now)
        if taps.count > 8 { taps.removeFirst() }
        guard taps.count >= 4 else { return }
        let gaps = zip(taps.dropFirst(), taps).map { $0 - $1 }
        let period = gaps.reduce(0, +) / Double(gaps.count)
        guard period > 0.25, period < 1.5 else { return }
        show.rig.tapped = (now, period)
    }

    // MARK: Out

    private func tick() {
        guard enabled, connected else { return }
        send(on: true)
    }

    private func send(on: Bool) {
        guard let show else { return }
        show.rig.tiles.sendDesk(on: on, glow: on ? glow() : .black, pads: on ? colours() : [])
    }

    private static let magenta = RGB(255, 0, 255), teal = RGB(0, 220, 190), coral = RGB(255, 80, 30)
    private static let violet = RGB(150, 60, 255), amber = RGB(255, 150, 0), grey = RGB(110, 110, 130), white = RGB(255, 255, 255)
    private static let styleColours: [RGB] = [RGB(110, 110, 130), RGB(255, 0, 255), RGB(255, 150, 40), RGB(0, 220, 255), RGB(130, 40, 255)]

    // The beat on the underglow, falling away after each.
    private func glow() -> RGB {
        guard let show else { return .black }
        let (at, period) = show.rig.beatGrid
        guard period > 0.25 else { return Self.magenta.scaled(0.15) }
        let since = (Sync.now - at).truncatingRemainder(dividingBy: period)
        return Self.magenta.scaled(0.15 + 0.85 * exp(-max(0, since) / 0.12))
    }

    private func paletteColour(_ p: Autopilot.Palette?) -> RGB {
        switch p {
        case .sentia?: return Self.magenta
        case .ice?: return RGB(0, 200, 255)
        case .sunset?: return RGB(255, 90, 20)
        case .cover?: return Self.white
        case .single?: return show?.paletteColour ?? Self.magenta
        case nil: return Self.grey
        }
    }

    private func colours() -> [RGB] {
        guard let show else { return [] }
        let dim = 0.1
        var c = [RGB](repeating: .black, count: 24)
        let beatOn: Bool = {
            let (at, period) = show.rig.beatGrid
            return period > 0.25 && (Sync.now - at).truncatingRemainder(dividingBy: period) < 0.12
        }()
        let showing = show.projectorLook
        for i in 0..<6 {
            c[i] = Self.violet.scaled(show.pins["projector"] == cues[i] ? 1 : showing == cues[i] ? 0.4 : dim)
            c[6 + i] = Self.teal.scaled(patternOn(lights[i]) ? 1 : dim)
        }
        let style = Show.deskStyles.firstIndex(of: show.autopilot) ?? 0
        for i in 0..<5 { c[12 + i] = Self.styleColours[i].scaled(i == style ? 1 : dim) }
        c[17] = paletteColour(show.palette).scaled(0.8)
        c[18] = show.flash ? Self.white : Self.coral.scaled(dim)
        c[19] = show.strobe ? (beatOn ? Self.white : Self.white.scaled(0.2)) : Self.coral.scaled(dim)
        c[20] = show.blackout ? RGB(255, 0, 0) : Self.coral.scaled(dim)
        c[21] = [Self.magenta, RGB(0, 200, 255), Self.violet][max(0, min(2, show.lmdCover - 1))].scaled(show.lmdCover >= 1 ? 0.9 : 0.15)
        c[22] = show.freeze ? Self.white : Self.grey.scaled(dim * 2)
        c[23] = Self.amber.scaled(beatOn ? 1 : (show.rig.tapped != nil ? 0.3 : dim))
        return c
    }
}

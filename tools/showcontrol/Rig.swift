// The rig: every light in the show, each driven by its own engine and look, 30 times a second
// on its own queue. Kicks are timed to when they're heard; once the kick pattern repeats, the next
// ones are sent ahead to each light by its own delay (and 10 ms more) so even a slow one lands on
// them. A light someone else takes (Alexa turns it off, a routine changes it) is let go and left
// alone until it's taken back.

import Foundation

final class Rig {
    struct Plan {
        var fixtures: [Fixture] = []
        var preview = LampLook.builtIn[0]  // the look open on the Lights page
        var previewSegments = 14
        var lampsOn = true
        // The desk's overrides: every light dark, every light white while held, or house lights (every
        // light warm white at `houseLevel`, music or not, Lights on or off).
        var blackout = false
        var flash = false
        var strobe = false  // held: every light white on each beat, dark between
        // The bands the lights follow unless a light chooses its own (the autopilot's, or the usual).
        var punch: Analyzer.Band? = .lows
        var sparkle: Set<Analyzer.Band> = [.mids, .highs]
        var house = false
        var houseLevel = 1.0
        var master = 1.0  // already in every light's brightness
    }
    struct Timing: Equatable {
        var captureMs = 0, bufferMs = 0
        var lampMs = 0, bulbMs = 0  // how late kicks reach each kind of light, its own delay included
        var ahead = false           // kicks sent ahead, from the pattern
        var hitPercent = 0          // how many guessed kicks came true lately
        var songSteps = 0           // times the song changed character
        // What the music is doing, for the autopilot: loudness (0-1, smoothed), how bright or
        // bassy it sounds (0-1, against the song's range), the beat (s, 0 unknown), kicks a second.
        var energy = 0.0, brightness = 0.5, period = 0.0, kicksPerSecond = 0.0
        var playing = false
    }

    let govee = GoveeLamps()
    let dmx = DMXOut()
    private let dmxOwn = 0.03  // a DMX frame (25 ms) and the USB
    let matter = MatterLights()
    let tiles = TilesLink()
    let launchkey = LaunchkeyLink()
    // The show's colours: the palette of the lamp it's lighting (a Govee first), on the main queue when
    // they change, for everything else to wear (the screen, TILES, the Launchkey).
    var onPalette: (([RGB]) -> Void)?
    private var showPalette: [RGB] = []
    private var track = (title: "", artist: "")
    func setTrack(_ title: String, _ artist: String) { queue.async { self.track = (title, artist) } }
    private let tilesOwn = 0.012  // USB MIDI and one LED chain write
    var onFrames: (([String: [RGB]], [RGB]) -> Void)?  // each light's colours now, and the open look's preview
    var onHeld: ((String) -> Void)?                     // someone else took this light
    var onTiming: ((Timing) -> Void)?
    var onKickHeard: (() -> Void)?  // each kick, on the main queue: the Live page's kick lamp
    var wantsFrames = false

    private let analyzer: Analyzer
    private let queue = DispatchQueue(label: "lamps", qos: .userInteractive)
    private var timer: DispatchSourceTimer?
    private var plan = Plan()
    private var engines: [String: LampEngine] = [:]
    private var preview = LampEngine(count: 14, look: LampLook.builtIn[0])
    private var driving = Set<String>()
    private var lastStep: [String: Int] = [:], levelAt: [String: Date] = [:], kickedAt: [String: Date] = [:]
    private var matterColour: [String: RGB] = [:], matterLevel: [String: Double] = [:]
    private var cover: [RGB] = [RGB(255, 236, 210)]
    private var bassPeak = 0.2, subPeak = 0.2
    private var energy = 0.0, quietFor = 0.0, lastTick = Date(), statusAt = Date(), timingAt = Date()
    private var live: [String: [RGB]] = [:]

    // The song's character: how its energy spreads over the bands, and how loud, over ~1.5 s against
    // ~10 s. When they part much further than they usually do in this song (a drop, a breakdown, a
    // new section), at least 8 s after the last, it's a new step.
    private var fastShape = [Double](repeating: 0, count: bandCount + 1), slowShape = [Double](repeating: 0, count: bandCount + 1)
    private var songStep = 0, songChangedAt = Date()
    // How bright the sound is: where its energy sits across the bands (0 bass-heavy, 1 bright),
    // against this song's own range lately.
    private var brightness = 0.5, centre = 0.5, centreLow = 0.4, centreHigh = 0.6
    private var lastPeriod = 0.0
    private(set) var songChange = 0.0  // how far apart
    private var changeMean = 0.15, changeDev = 0.05  // how far apart they usually are, over ~20 s

    private func followSong(_ r: Analyzer.Reading, dt: Double, now: Date) {
        guard r.playing else { return }
        let total = Double(r.bands.reduce(0) { $0 + Int($1) })
        guard total > 0 else { return }
        var shape = r.bands.map { Double($0) / total }
        shape.append(energy * 0.5)
        for i in shape.indices {
            fastShape[i] += (shape[i] - fastShape[i]) * min(1, dt / 1.5)
            slowShape[i] += (shape[i] - slowShape[i]) * min(1, dt / 10)
        }
        songChange = zip(fastShape, slowShape).reduce(0) { $0 + abs($1.0 - $1.1) }
        let c = r.bands.enumerated().reduce(0.0) { $0 + Double($1.offset) * Double($1.element) } / total / Double(bandCount - 1)
        centre += (c - centre) * min(1, dt / 1.2)
        centreLow = min(centre, centreLow + (centre - centreLow) * min(1, dt / 30))
        centreHigh = max(centre, centreHigh + (centre - centreHigh) * min(1, dt / 30))
        brightness = max(0, min(1, (centre - centreLow) / max(0.05, centreHigh - centreLow)))
        let a = min(1, dt / 20)
        changeMean += (songChange - changeMean) * a
        changeDev += (abs(songChange - changeMean) - changeDev) * a
        if songChange > max(0.3, changeMean + 3 * changeDev) && now.timeIntervalSince(songChangedAt) > 8 {
            songStep += 1
            songChangedAt = now
            kickLog?.write(Data(String(format: "song %.4f %d %.3f\n", Sync.now, songStep, songChange).utf8))
            slowShape = fastShape  // the new section is the measure from here
        }
    }

    // Kicks ahead, for every light (a Matter bulb can't keep up otherwise, and the lamp's Wi-Fi is
    // often late): a beat grid is fitted through
    // the last 8 s of kicks (which averages out their few tens of ms of wobble), and each sixteenth
    // of it that had a kick in both of the last two bars is guessed to have one again. Guesses are
    // scored as they come true or not, and sent only while most do.
    private struct Guess { var at: Double; var sent: Bool; var id: Int }
    private var heardKicks: [Double] = [], guesses: [Guess] = [], guessID = 0
    private var hits = 0.0, scored = 0, lastStrength: Float = 0.8
    private var lateLamp = 0.0, lateBulb = 0.0, lastKickFrame = Date.distantPast
    private var sendingAhead: Bool { scored >= 8 && hits >= 0.7 }
    // Sent ahead, a guess goes this much earlier still than a light's own delay.
    private let spare = 0.01

    private let goveeOwn = 0.03
    // `defaults write com.sentiainstruments.lmd-visualizer logKicks -bool true`: every kick to
    // ~/Library/Logs/Show Control/kicks.log (heard, period, strength, found at, played), to study the timing.
    private lazy var kickLog: FileHandle? = {
        guard UserDefaults.standard.bool(forKey: "logKicks") else { return nil }
        let url = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("Logs/Show Control/kicks.log")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        return try? FileHandle(forWritingTo: url)
    }()

    init(analyzer: Analyzer) {
        self.analyzer = analyzer
        govee.onStatus = { [weak self] ip, data in
            // Turned off by someone else, or dimmed from the full brightness the show set.
            let off = data["onOff"] as? Int == 0
            let dimmed = (data["brightness"] as? Int).map { $0 > 0 && $0 < 95 } ?? false
            if off || dimmed { DispatchQueue.main.async { self?.onHeld?("govee:\(ip)") } }
        }
        matter.onReleased = { [weak self] name in self?.onHeld?("matter:\(name)") }
        // A new helper drives no light yet: the next tick hands it the ones in the show again.
        matter.onStarted = { [weak self] in self?.queue.async { self?.driving = self?.driving.filter { !$0.hasPrefix("matter:") } ?? [] } }
        matter.start()
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: 1.0 / 30, leeway: .milliseconds(2))
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    func set(_ p: Plan) { queue.async { self.plan = p } }
    // Asleep (no music, nobody looking): once a second instead of 30 times.
    func asleep(_ on: Bool) {
        queue.async { self.timer?.schedule(deadline: .now(), repeating: on ? 1 : 1.0 / 30, leeway: .milliseconds(on ? 200 : 2)) }
    }
    func setCover(_ colours: [RGB]) { queue.async { self.cover = colours } }

    // Where the song is (from Spotify, every second), carried on between reports while it plays.
    private var song = (at: Date(), position: 0.0, length: 0.0, playing: false)
    func setSong(position: Double, length: Double, playing: Bool) {
        let now = Date()
        queue.async { self.song = (now, position, length, playing) }
    }
    private var progress: Double {
        guard song.length > 0 else { return 0 }
        return (song.position + (song.playing ? Date().timeIntervalSince(song.at) : 0)) / song.length
    }

    // An impact: lightning on every light, a double flicker over 0.45 s.
    private var impactAt = Date.distantPast
    func impact() { queue.async { self.impactAt = Date(); self.launchkey.impact() } }
    private func lightning(_ t: Double) -> Double {
        t < 0.06 ? 1 : t < 0.14 ? 0.08 : t < 0.26 ? 0.85 : max(0, 0.85 * (1 - (t - 0.26) / 0.19))
    }

    // Let go of a light (someone else has it), or take it back for the show.
    func hold(_ f: Fixture) {
        queue.async {
            self.driving.remove(f.id)
            switch f.kind {
            case .govee: self.govee.release(f.address)
            case .matter: self.matter.release(f.address)
            case .dmx: self.dmx.blank(f.id)
            }
        }
    }
    func takeBack(_ f: Fixture) {
        if f.kind == .matter { matter.take(f.address) }
    }

    func shutDown() {
        queue.sync {
            launchkey.release()
            govee.stopAll()
            dmx.blackout()
            driving.removeAll()
        }
        matter.stop()  // the helper puts the Matter lights back as it exits
    }

    // A frame of one length as another: each new segment the colour under it.
    static func stretch(_ c: [RGB], to n: Int) -> [RGB] {
        guard !c.isEmpty, n > 0 else { return [RGB](repeating: .black, count: max(n, 0)) }
        return (0..<n).map { c[min(c.count - 1, $0 * c.count / n)] }
    }
    // A light mirroring a leader that's lit: the leader's frames drive it, not its own look.
    private func mirroring(_ f: Fixture) -> Bool {
        guard let id = f.settings.mirror, id != f.id, f.kind != .matter else { return false }
        return plan.fixtures.contains { $0.id == id && driving.contains(id) }
    }

    private func own(_ f: Fixture) -> Double {
        switch f.kind {
        case .govee: return goveeOwn
        case .dmx: return dmxOwn
        case .matter: return matter.own(f.address)
        }
    }

    private func palette(for l: LampLook) -> [RGB] {
        switch l.source {
        case .own: return l.colours.isEmpty ? cover : l.colours
        case .cover: return cover
        case .scheme:
            let s = Int(analyzer.scheme)
            return s > 0 && s <= schemeLampColours.count ? schemeLampColours[s - 1] : cover
        }
    }

    private func engine(for f: Fixture) -> LampEngine {
        if let e = engines[f.id] { return e }
        let e = LampEngine(count: f.kind == .govee ? f.segments : 1, look: f.settings.look)
        engines[f.id] = e
        return e
    }

    // A bulb between kicks: the loudness takes it under half way up the rhythm, so a kick always
    // stands out; a kick over 100% darkens it further, for a strobe.
    private func level(_ f: Fixture) -> Double {
        let l = f.settings.look, k = Double(f.settings.kick) / 100
        let base = (Double(l.rhythmLow) + Double(l.rhythmHigh - l.rhythmLow) * 0.45 * min(1, energy * 1.5)) / 100
        return base * Double(f.settings.brightness) / 100 * (k > 1 && f.settings.bulbStyle != .wash && f.settings.bulbStyle != .drift ? max(0.15, 1 - (k - 1) * 1.4) : 1)
    }

    // MARK: Kicks

    // A kick, from the audio thread: played is when Spotify played it, period the beat's (0: not sure yet).
    func kick(_ strength: Float, played: Double, period: Double) {
        queue.async {
            self.preview.kick(strength)
            let heard = Sync.heard(played)
            if period > 0 { self.lastPeriod = period }
            self.lastHeard = heard
            self.kickLog?.write(Data(String(format: "%.4f %.4f %.3f %.4f %.4f\n", heard, period, strength, Sync.now, played).utf8))
            self.lastStrength = strength
            var covered = false  // every light already had it, sent ahead
            for g in self.guesses where abs(g.at - heard) < 0.05 {
                covered = covered || g.sent
                self.score(true)
            }
            self.guesses.removeAll { abs($0.at - heard) < 0.05 }
            if !covered { self.flashAll(strength, heard: heard) }
            DispatchQueue.main.async { self.onKickHeard?() }
            self.tilesKick(strength, heard: heard)
            let wait = heard - 0.012 - Sync.now  // the Launchkey: USB MIDI and its LEDs
            if wait <= 0.003 { self.launchkey.kick(strength) } else { self.queue.asyncAfter(deadline: .now() + wait) { self.launchkey.kick(strength) } }
            self.heardKicks.removeAll { heard - $0 > 8 }
            self.heardKicks.append(heard)
            if period > 0.25 && period < 1.1, let grid = self.fit(period) { self.guessAhead(grid, from: heard) }
        }
    }

    // The beat grid (a beat's time and the period) through the kicks near its beats, by least squares.
    private func fit(_ seed: Double) -> (t0: Double, period: Double)? {
        guard heardKicks.count >= 6, let last = heardKicks.last else { return nil }
        var t0 = last, p = seed
        for _ in 0..<3 {
            var n = 0.0, sk = 0.0, st = 0.0, skk = 0.0, skt = 0.0
            for t in heardKicks {
                let k = ((t - t0) / p).rounded()
                guard abs(t - t0 - k * p) < p * 0.15 else { continue }
                n += 1; sk += k; st += t; skk += k * k; skt += k * t
            }
            let v = n * skk - sk * sk
            guard n >= 4, v > 0 else { return nil }
            p = (n * skt - sk * st) / v
            t0 = (st - p * sk) / n
            guard p > 0.25 && p < 1.1 else { return nil }
        }
        return (t0, p)
    }

    // The next half second's sixteenths where both bars before had a kick.
    private func guessAhead(_ grid: (t0: Double, period: Double), from heard: Double) {
        let step = grid.period / 4
        func kicked(_ t: Double) -> Bool { heardKicks.contains { abs($0 - t) < 0.05 } }
        var s = ((heard - grid.t0) / step).rounded(.down) + 1
        while true {
            let at = grid.t0 + s * step
            s += 1
            if at <= heard + 0.03 { continue }
            if at > heard + 0.6 { break }
            guard kicked(at - 16 * step) && kicked(at - 32 * step), !guesses.contains(where: { abs($0.at - at) < 0.03 }) else { continue }
            guessID += 1
            let g = Guess(at: at, sent: sendingAhead && plan.lampsOn, id: guessID)
            guesses.append(g)
            guard g.sent else { continue }
            for f in plan.fixtures where driving.contains(f.id) && !mirroring(f) && reacts(f).punch == .lows {
                let wait = at - own(f) - spare - Sync.now
                guard wait > 0.005 else { continue }
                let id = f.id
                queue.asyncAfter(deadline: .now() + wait) { [weak self] in
                    guard let self, self.guesses.contains(where: { $0.id == g.id }),
                          let f = self.plan.fixtures.first(where: { $0.id == id }), self.driving.contains(id) else { return }
                    self.flash(f, self.lastStrength)
                }
            }
        }
    }

    private func score(_ hit: Bool) {
        scored += 1
        hits += ((hit ? 1 : 0) - hits) * 0.1
    }

    // Guesses no kick came for (allowing for the time a kick takes to be found).
    private func expireGuesses() {
        let late = Sync.now - 0.12
        for g in guesses where g.at < late { score(false) }
        guesses.removeAll { $0.at < late }
    }

    // TILES (when the show has its LEDs): the strobe, as close to the kick as its delay allows.
    private func tilesKick(_ strength: Float, heard: Double) {
        guard plan.lampsOn, tiles.on else { return }
        let wait = heard - tilesOwn - Sync.now
        let send = { [weak self] in
            guard let self else { return }
            self.tiles.frame(kick: max(0.05, strength), level: self.energy, bands: self.analyzer.reading.bands)
        }
        if wait <= 0.003 { send() } else { queue.asyncAfter(deadline: .now() + wait, execute: send) }
    }

    // A kick heard at `heard`: each light flashed as close to it as its own delay allows.
    private func flashAll(_ strength: Float, heard: Double) {
        guard plan.lampsOn else { return }
        for f in plan.fixtures where driving.contains(f.id) && !mirroring(f) {
            // Only the lights that follow the lows: a punch, or (sparkling on them) a little detail.
            let r = reacts(f)
            guard r.punch == .lows || r.sparkle.contains(.lows) else { continue }
            let wait = heard - own(f) - Sync.now
            if f.kind == .govee { lateLamp += (max(0, -wait) - lateLamp) * 0.2 } else { lateBulb += (max(0, -wait) - lateBulb) * 0.2 }
            let id = f.id
            let work = { [weak self] in
                guard let self, let f = self.plan.fixtures.first(where: { $0.id == id }), self.driving.contains(id) else { return }
                if r.punch == .lows { self.flash(f, strength) } else if f.settings.kick > 0 { self.engine(for: f).accent(strength) }
            }
            if wait <= 0.003 { work() } else { queue.asyncAfter(deadline: .now() + wait, execute: work) }
        }
    }

    private func flash(_ f: Fixture, _ strength: Float) {
        guard !plan.blackout, !plan.flash, !plan.strobe, !plan.house else { return }
        let amount = Double(f.settings.kick) / 100
        // A Matter bulb takes a kick as two commands of a round trip each: closer together than about
        // two round trips and they queue in it, run together (it looks like fading) and fall behind.
        if f.kind == .matter, Date().timeIntervalSince(kickedAt[f.id] ?? .distantPast) < max(0.3, 2.2 * matter.trip(f.address)) { return }
        let e = engine(for: f)
        e.kick(strength, amount: amount)
        kickedAt[f.id] = Date()
        switch f.kind {
        case .govee, .dmx:
            lastKickFrame = Date()
            send(f, e.frame(dt: 0, energy: energy))
        case .matter:
            let style = f.settings.bulbStyle
            guard amount > 0, style != .wash, style != .drift else { return }
            let l = f.settings.look, top = Double(l.rhythmHigh) / 100 * Double(f.settings.brightness) / 100
            let base = level(f), high = min(1, base + (top - base) * min(1, amount))
            // Strobe: straight off after the flash. Pulse: down to the base over most of the beat,
            // the bulb's own slow fade making the shape.
            let beat = lastPeriod > 0.25 ? lastPeriod : 0.5
            matter.kick(f.address, level: high, then: base, fall: style == .strobe ? 0.05 : beat * 0.75, off: style == .strobe)
            matterLevel[f.id] = base
            live[f.id] = [(matterColour[f.id] ?? .black).scaled(high)]
        }
    }

    // A bass note: the lamps swell with it, as close to when it's heard as their delay allows.
    func bass(_ strength: Float, played: Double) {
        queue.async {
            self.preview.bass(strength)
            guard self.plan.lampsOn, !self.plan.blackout, !self.plan.flash, !self.plan.strobe, !self.plan.house else { return }
            let heard = Sync.heard(played)
            for f in self.plan.fixtures where self.driving.contains(f.id) && !self.mirroring(f) {
                let id = f.id, work = { [weak self] in
                    guard let self, let f = self.plan.fixtures.first(where: { $0.id == id }), self.driving.contains(id) else { return }
                    if f.kind != .matter { self.engine(for: f).bass(strength) } else { self.swell(f, strength) }
                }
                let wait = heard - self.own(f) - Sync.now
                if wait <= 0.003 { work() } else { self.queue.asyncAfter(deadline: .now() + wait, execute: work) }
            }
        }
    }

    // A bulb's swell: half way up its rhythm (with the note's strength), rising and falling slowly.
    // In pulse and wash; never on a bulb still busy with a kick (its commands would queue).
    private func swell(_ f: Fixture, _ strength: Float) {
        let style = f.settings.bulbStyle, amount = Double(f.settings.kick) / 100
        guard amount > 0, style == .pulse || style == .wash,
              Date().timeIntervalSince(kickedAt[f.id] ?? .distantPast) > max(0.3, 2.2 * matter.trip(f.address)) else { return }
        let l = f.settings.look, top = Double(l.rhythmHigh) / 100 * Double(f.settings.brightness) / 100
        let base = level(f), high = min(1, base + (top - base) * min(1, amount) * (0.3 + 0.3 * Double(strength)))
        matter.kick(f.address, level: high, then: base, fall: 0.9, rise: 0.2)
        matterLevel[f.id] = base
        live[f.id] = [(matterColour[f.id] ?? .black).scaled(high)]
    }

    // What a light follows: the band that flashes it and the bands that add sparkle.
    func reacts(_ f: Fixture) -> (punch: Analyzer.Band?, sparkle: Set<Analyzer.Band>) {
        let punch: Analyzer.Band? = f.settings.punch.map { $0 == "none" ? nil : Analyzer.Band(rawValue: $0) } ?? plan.punch
        let sparkle = f.settings.sparkle.map { Set($0.compactMap(Analyzer.Band.init)) } ?? plan.sparkle
        return (punch, sparkle)
    }

    // A snare (mids) or hat (highs): the lights that punch on that band flash, those that sparkle on
    // it get a little detail; each as close to when it's heard as its own delay allows.
    func hit(_ band: Analyzer.Band, _ strength: Float, played: Double) {
        queue.async {
            self.preview.accent(strength)
            self.tiles.noteAccent(strength)
            self.launchkey.accent(strength)
            guard self.plan.lampsOn else { return }
            let heard = Sync.heard(played)
            for f in self.plan.fixtures where self.driving.contains(f.id) && !self.mirroring(f) {
                let r = self.reacts(f), id = f.id
                guard r.punch == band || r.sparkle.contains(band) else { continue }
                let work = { [weak self] in
                    guard let self, let f = self.plan.fixtures.first(where: { $0.id == id }), self.driving.contains(id) else { return }
                    if r.punch == band { self.flash(f, strength) } else if f.settings.kick > 0 { self.engine(for: f).accent(strength) }
                }
                let wait = heard - self.own(f) - Sync.now
                if wait <= 0.003 { work() } else { self.queue.asyncAfter(deadline: .now() + wait, execute: work) }
            }
        }
    }

    // MARK: Frames

    private func send(_ f: Fixture, _ frame: [RGB], raw: Bool = false) {
        let colours = raw ? frame : frame.map { $0.scaled(Double(f.settings.brightness) / 100) }
        put(f, colours)
        // Its family (the lights mirroring it) shows the same, stretched to their own segments, at
        // their own brightness (the master is in the colours already).
        for m in plan.fixtures where m.settings.mirror == f.id && m.id != f.id && driving.contains(m.id) && m.kind != .matter {
            let own = raw ? 1 : min(1, Double(m.settings.brightness) / 100 / max(0.01, plan.master))
            put(m, Self.stretch(colours, to: m.kind == .govee ? m.segments : 1).map { $0.scaled(own) })
        }
    }
    private func put(_ f: Fixture, _ colours: [RGB]) {
        if f.kind == .dmx { dmx.show(colours.first ?? .black, id: f.id) } else { govee.show(colours, to: f.address) }
        live[f.id] = colours
    }

    // Blackout (black), Flash (white) or house lights (warm white), over the look. Black and white:
    // the lamp streams them every tick, the bulb gets them once (off with no fade, or white at full).
    // House lights go to each light once as its own white, which it holds.
    enum Override { case black, white, house, idle }
    // With no music the lights stay with the show as a dim glow in its colours, breathing slowly,
    // instead of going back to how they were (often bright white).
    var idleGlow = UserDefaults.standard.object(forKey: "idleGlow") as? Bool ?? true {
        didSet { UserDefaults.standard.set(idleGlow, forKey: "idleGlow") }
    }
    // Strobe: lit for 50 ms on each beat, counted on from the last kick at the song's beat.
    private var lastHeard = 0.0
    // The beat as the hits land: when the last kick lands and the beat's period (0 unknown).
    var beatGrid: (Double, Double) {
        if let t = tapped { return t }
        return (lastHeard, lastPeriod > 0.25 ? lastPeriod : 0)
    }
    // From TILES' desk: a tapped tempo (a tap's time on Sync's clock, the beat) over the music's;
    // Flash's level, Strobe's flashes a beat, and the light patterns' speed (½, 1, 2).
    var tapped: (Double, Double)?
    var flashLevel = 1.0, strobeDivide = 1.0, speed = 1.0
    private var strobeLit: Bool {
        let (at, period) = beatGrid
        let beat = (period > 0.25 ? period : 0.5) / max(1, strobeDivide)
        return (Sync.now - at).truncatingRemainder(dividingBy: beat) < min(0.05, beat / 3)
    }
    static let houseKelvin = 2700, houseColour = RGB(255, 180, 110)
    private var overridden: [String: Override] = [:]
    private func override(_ f: Fixture, _ o: Override) {
        let was = overridden[f.id]
        overridden[f.id] = o
        let level = plan.houseLevel
        switch (f.kind, o) {
        case (.govee, .house):
            guard was != .house || houseSent[f.id] != level else { return }
            govee.house(f.address, on: true, kelvin: Self.houseKelvin, level: Int((level * 100).rounded()))
            houseSent[f.id] = level
            live[f.id] = [RGB](repeating: Self.houseColour.scaled(level), count: f.segments)
        case (.dmx, _):
            let c = o == .white ? RGB(255, 255, 255).scaled(flashLevel) : o == .black ? .black : Self.houseColour.scaled(level)
            send(f, [c], raw: true)
        case (.govee, _):
            if was == .house { govee.house(f.address, on: false) }
            if mirroring(f) { return }  // its main's frames reach it: twice would queue in the lamp
            let c = o == .white ? RGB(255, 255, 255).scaled(flashLevel) : .black
            send(f, [RGB](repeating: c, count: f.segments), raw: true)
        case (.matter, _):
            guard was != o || (o == .house && houseSent[f.id] != level) else { return }
            switch o {
            case .white: matter.look(f.address, RGB(255, 255, 255), level: flashLevel, fade: 0)
            case .black: matter.off(f.address)
            case .house:
                matter.white(f.address, kelvin: Self.houseKelvin, level: max(0.01, level), fade: 0.6)
                houseSent[f.id] = level
            case .idle: break  // idle(_:) sets it
            }
            live[f.id] = [o == .white ? RGB(255, 255, 255) : o == .black ? .black : Self.houseColour.scaled(level)]
        }
        if o != .house { houseSent[f.id] = nil }
    }
    private var houseSent: [String: Double] = [:]  // the level a bulb was last given for house lights

    // The glow while the music's away: the look's first colour at a few percent, breathing over 8 s
    // (a bulb holds it still: it can't take a frame a tick).
    private func idle(_ f: Fixture, now: Date) {
        let c = palette(for: f.settings.look).first ?? RGB(255, 0, 255)
        let breath = 0.05 + 0.04 * (0.5 + 0.5 * sin(now.timeIntervalSince1970 * 2 * .pi / 8))
        let lit = c.scaled(breath * Double(f.settings.brightness) / 100)
        switch f.kind {
        case .govee:
            if overridden[f.id] == .house { govee.house(f.address, on: false) }
            overridden[f.id] = .idle
            if mirroring(f) { return }
            send(f, [RGB](repeating: lit, count: f.segments), raw: true)
        case .dmx:
            overridden[f.id] = .idle
            if mirroring(f) { return }
            send(f, [lit], raw: true)
        case .matter:
            guard overridden[f.id] != .idle else { return }
            overridden[f.id] = .idle
            matter.look(f.address, c, level: 0.07, fade: 2)
            live[f.id] = [c.scaled(0.07)]
        }
    }

    private func start(_ f: Fixture) {
        switch f.kind {
        case .govee: govee.start(f.address)
        case .matter: matter.save(f.address)
        case .dmx: break
        }
        lastStep[f.id] = -1
    }

    private func stop(_ f: Fixture) {
        switch f.kind {
        case .govee: govee.stop(f.address)
        case .matter: matter.restore(f.address)
        case .dmx: dmx.blank(f.id)
        }
        live[f.id] = nil
        overridden[f.id] = nil
        houseSent[f.id] = nil
    }

    private func tick() {
        let now = Date(), dt = now.timeIntervalSince(lastTick)
        lastTick = now
        dmx.strobing = plan.strobe && !plan.blackout
        // The slowest light in the show, and TILES, for Sync to land every output together.
        Sync.own("the lights", plan.lampsOn ? plan.fixtures.filter { driving.contains($0.id) }.map(own).max() : nil)
        Sync.own("TILES", plan.lampsOn && tiles.on ? tilesOwn : nil)
        let r = analyzer.reading
        quietFor = r.playing ? 0 : quietFor + dt
        let loud = r.playing ? Double(r.bands.reduce(0) { $0 + Int($1) }) / Double(255 * r.bands.count) : 0
        energy += (loud - energy) * min(1, dt * 6)
        followSong(r, dt: dt, now: now)
        // The wobble: the low mids (85-550 Hz, where a wobble bass's filter swings) against their loud lately.
        let low = r.playing ? Double(r.bands[2...7].reduce(0) { $0 + Int($1) }) / (255 * 6) : 0
        bassPeak = max(low, bassPeak * exp(-dt / 6))
        let wobble = max(0, min(1, (low / max(0.12, bassPeak) - 0.35) / 0.65))
        // The sub (40-120 Hz) against its own loud lately: how a bass note's swell rides and fades.
        let subNow = r.playing ? Double(r.bands[0...2].reduce(0) { $0 + Int($1) }) / (255 * 3) : 0
        subPeak = max(subNow, subPeak * exp(-dt / 6))
        let sub = max(0, min(1, subNow / max(0.12, subPeak)))

        if preview.count != plan.previewSegments { preview = LampEngine(count: plan.previewSegments, look: plan.preview) }
        preview.look = plan.preview
        preview.palette = palette(for: plan.preview)
        preview.songStep = songStep
        preview.progress = progress
        preview.wobble = wobble
        preview.sub = sub
        let shown = preview.frame(dt: dt, energy: r.playing ? energy : 0.35)

        let resting = idleGlow && plan.lampsOn && !plan.house && !r.playing && quietFor >= 10
        for f in plan.fixtures {
            let on = (plan.lampsOn || plan.house) && f.settings.on && !f.held
            // Ten quiet seconds, then a dim glow (or, with that off, back as they were).
            let want = on && (plan.house || r.playing || resting || (driving.contains(f.id) && quietFor < 10))
            if !want {
                if driving.remove(f.id) != nil && !f.held { stop(f) }
                continue
            }
            if driving.insert(f.id).inserted { start(f) }
            if plan.blackout || plan.flash || plan.strobe || plan.house {
                override(f, plan.blackout ? .black : plan.flash ? .white : plan.strobe ? (strobeLit ? .white : .black) : .house)
                continue
            }
            if resting {
                idle(f, now: now)
                continue
            }
            if let was = overridden.removeValue(forKey: f.id) {  // back from an override: the look's colour and level again
                if was == .house && f.kind == .govee { govee.house(f.address, on: false) }
                matterColour[f.id] = nil
                matterLevel[f.id] = nil
                lastStep[f.id] = -1
            }
            if mirroring(f) { continue }  // its leader's frames drive it
            let e = engine(for: f), l = f.settings.look
            e.look = l
            e.palette = palette(for: l)
            e.songStep = songStep
            e.progress = progress
            e.wobble = wobble
            e.sub = sub
            let struck = now.timeIntervalSince(impactAt)
            if struck < 0.45 {
                if f.kind != .matter {
                    let w = lightning(struck), frame = e.frame(dt: dt * speed, energy: energy).map { $0.scaled(Double(f.settings.brightness) / 100) }
                    send(f, frame.map { RGB.mix($0, RGB(255, 255, 255), w) }, raw: true)
                } else {
                    override(f, .white)
                }
                continue
            }
            switch f.kind {
            case .govee:
                let frame = e.frame(dt: dt * speed, energy: energy)
                // Right after a kick's own frame, this one waits: more than the lamp takes would queue in it.
                guard now.timeIntervalSince(lastKickFrame) > 0.025 else { continue }
                Sync.later(own: goveeOwn) { [weak self] in self?.send(f, frame) }
            case .dmx:
                let frame = e.frame(dt: dt * speed, energy: energy)
                Sync.later(own: dmxOwn) { [weak self] in self?.queue.async { self?.send(f, frame) } }
            case .matter:
                tickMatter(f, e, now: now, dt: dt)
            }
        }
        expireGuesses()
        // TILES: a frame each tick while the music plays (and the ten quiet seconds after).
        let lead = plan.fixtures.first { driving.contains($0.id) && $0.kind == .govee } ?? plan.fixtures.first { driving.contains($0.id) }
        if let lead {
            let p = palette(for: lead.settings.look)
            if p != showPalette { showPalette = p; DispatchQueue.main.async { self.onPalette?(p) } }
        }
        if plan.lampsOn && (r.playing || quietFor < 10) {
            tiles.frame(kick: 0, level: energy, bands: r.bands)
            launchkey.frame(dt: dt, bands: r.bands, level: energy, colours: showPalette.isEmpty ? palette(for: plan.preview) : showPalette, flash: plan.flash,
                            blackout: plan.blackout, title: track.title, artist: track.artist)
        } else {
            launchkey.release()
        }
        if !driving.isEmpty && now.timeIntervalSince(statusAt) > 3 {  // has anyone else taken a lamp?
            statusAt = now
            govee.checkStatus()
        }
        if now.timeIntervalSince(timingAt) > 1 {
            timingAt = now
            let t = Timing(captureMs: Int(Sync.captureLag * 1000), bufferMs: Int(Sync.bufferLength * 1000),
                           lampMs: Int(lateLamp * 1000), bulbMs: Int(lateBulb * 1000), ahead: sendingAhead,
                           hitPercent: Int(hits * 100), songSteps: songStep,
                           energy: (energy * 100).rounded() / 100, brightness: (brightness * 20).rounded() / 20,
                           period: (lastPeriod * 100).rounded() / 100,
                           kicksPerSecond: Double(heardKicks.filter { Sync.now + 0.1 - $0 < 4 }.count) / 4,
                           playing: r.playing)
            DispatchQueue.main.async { self.onTiming?(t) }
        }
        if wantsFrames {
            let frames = live
            DispatchQueue.main.async { self.onFrames?(frames, shown) }
        }
    }

    // A Matter light: a new colour every few beats (faster with the look's speed), and its level
    // following the music between kicks.
    private func tickMatter(_ f: Fixture, _ e: LampEngine, now: Date, dt: Double) {
        _ = e.frame(dt: dt * speed, energy: energy)
        let l = f.settings.look, base = level(f), id = f.address
        if f.settings.bulbStyle == .wash { return washMatter(f, e, now: now) }
        if f.settings.bulbStyle == .drift { return driftMatter(f, e, now: now) }
        let strobe = f.settings.bulbStyle == .strobe  // only hard changes: kicks, and colours landing while it's off
        let every = [8, 4, 2, 1, 1][max(0, min(4, l.speed - 1))]
        let step = l.bySong ? songStep : e.beats / every
        if step != lastStep[f.id] {
            lastStep[f.id] = step
            let colours = e.palette.isEmpty ? [RGB(255, 236, 210)] : e.palette
            let c = l.random ? colours.randomElement()! : colours[step % colours.count]
            if c != matterColour[f.id] { matter.colour(id, c, fade: strobe ? 0 : l.bySong ? 1.5 : l.speed >= 4 ? 0 : 0.2) }
            matterColour[f.id] = c
        } else if !strobe, now.timeIntervalSince(levelAt[f.id] ?? .distantPast) > 0.3,
                  now.timeIntervalSince(kickedAt[f.id] ?? .distantPast) > 1.0,  // the kicks set it meanwhile
                  abs(base - (matterLevel[f.id] ?? -1)) > 0.03 {
            levelAt[f.id] = now
            matterLevel[f.id] = base
            matter.level(id, base, fade: 0.25)
        }
        if now.timeIntervalSince(kickedAt[f.id] ?? .distantPast) > 0.2 {
            live[f.id] = [(matterColour[f.id] ?? .black).scaled(base)]
        }
    }

    // Wash: no kicks. Every ~0.8 s the bulb fades (over about as long) to the music's energy, and to
    // a colour along the look's colours by the sound's character: the first when it's bass-heavy,
    // the last when it's bright; each change of the song's character moves them along by one.
    static let warmDrift = [RGB(255, 140, 40), RGB(255, 100, 55), RGB(255, 175, 95), RGB(255, 115, 90), RGB(255, 195, 125)]

    // Drift: one colour sliding into the next (a minute each at speed 1), low and barely moving
    // with the music; a command every 3 s, the bulb's own fade joining them up.
    private func driftMatter(_ f: Fixture, _ e: LampEngine, now: Date) {
        guard now.timeIntervalSince(levelAt[f.id] ?? .distantPast) > 3 else { return }
        levelAt[f.id] = now
        let colours = e.palette.isEmpty ? Rig.warmDrift : e.palette
        let at = now.timeIntervalSinceReferenceDate / (60 / Double(max(1, f.settings.look.speed)))
        let k = Int(at) % colours.count
        let c = RGB.mix(colours[k], colours[(k + 1) % colours.count], at - at.rounded(.down))
        let glow = (0.28 + 0.14 * min(1, energy * 1.4)) * Double(f.settings.brightness) / 100
        matterColour[f.id] = c
        matterLevel[f.id] = glow
        matter.look(f.address, c, level: glow, fade: 3.2)
        live[f.id] = [c.scaled(glow)]
    }

    private func washMatter(_ f: Fixture, _ e: LampEngine, now: Date) {
        guard now.timeIntervalSince(levelAt[f.id] ?? .distantPast) > 0.8 else { return }
        levelAt[f.id] = now
        let l = f.settings.look, id = f.address
        var colours = e.palette.isEmpty ? [RGB(255, 236, 210)] : e.palette
        let turn = songStep % colours.count
        colours = Array(colours[turn...] + colours[..<turn])
        let at = brightness * Double(colours.count - 1), k = min(colours.count - 1, Int(at))
        let c = RGB.mix(colours[k], colours[min(colours.count - 1, k + 1)], at - Double(k))
        let swell = (Double(l.rhythmLow) + Double(l.rhythmHigh - l.rhythmLow) * min(1, energy * 1.6)) / 100 * Double(f.settings.brightness) / 100
        let moved = matterColour[f.id].map { abs(Int($0.r) - Int(c.r)) + abs(Int($0.g) - Int(c.g)) + abs(Int($0.b) - Int(c.b)) } ?? 999
        if moved >= 18 {  // smaller steps aren't worth a command
            matterColour[f.id] = c
            matter.colour(id, c, fade: 1.0)
        }
        if abs(swell - (matterLevel[f.id] ?? -1)) > 0.04 {
            matterLevel[f.id] = swell
            matter.level(id, swell, fade: 0.9)
        }
        live[f.id] = [c.scaled(swell)]
    }
}

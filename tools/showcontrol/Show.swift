// The show: what the window (and the phone page) shows and changes. The display's style and
// colours, every light with its own look and settings, the saved looks (presets), and scenes.

import AppKit
import ServiceManagement
import SwiftUI

let styles = ["Classic Glow", "Spectrum", "Pulse Halo", "Lava", "Rave", "Fractal"]  // VizStyle order
let schemes = ["Cover Colours", "Sentia", "Ice", "Amber", "Soft Club"]  // ColourScheme order
let oneColourScheme = "One Colour"  // the display's scheme 5, in Show.paletteColour

final class Show: ObservableObject {
    // The window's places: the room at a glance, the show, each device, then Pris and Setup (Hits opens from Setup).
    enum Page: String, CaseIterable {
        case now = "Now", show = "Show", lights = "Lights", lmd = "LMD-9020", sign = "LED sign", projector = "Projector", mac = "This Mac",
             tiles = "TILES", pris = "Pris", setup = "Setup", hits = "Sound"
        var screen: ScreenTab? { [.lmd: .lmd, .sign: .panel, .mac: .mac, .projector: .projector][self] }
    }
    // The phone page's House and Show (the window has one way through).
    enum Mode: String, CaseIterable { case house, show }
    @Published var mode = Mode(rawValue: UserDefaults.standard.string(forKey: "mode") ?? "") ?? .house {
        didSet {
            UserDefaults.standard.set(mode.rawValue, forKey: "mode")
        }
    }
    let pages: [[Page]] = [[.now, .show, .hits], [.lights, .lmd, .sign, .projector, .mac, .tiles], [.pris, .setup]]

    @Published var page: Page = Page(rawValue: UserDefaults.standard.string(forKey: "page") ?? "") ?? .now {
        didSet {
            UserDefaults.standard.set(page.rawValue, forKey: "page")
            if let s = page.screen { screenTab = s }
            wantFrames()
            previewTimer()
        }
    }
    @Published var styleName: String { didSet { UserDefaults.standard.set(styleName, forKey: "styleName"); applyStyle() } }
    @Published var schemeName: String { didSet { UserDefaults.standard.set(schemeName, forKey: "schemeName"); applyStyle() } }
    @Published var lampsOn: Bool { didSet { UserDefaults.standard.set(lampsOn, forKey: "lights"); pushPlan() } }
    @Published var looks: [LampLook] { didSet { LookStore.save(looks) } }  // the presets
    @Published var selected: String? { didSet { UserDefaults.standard.set(selected, forKey: "light"); pushPlan() } }
    @Published var fixtures: [Fixture] = [] { didSet { saveVenue(); pushPlan() } }
    @Published var scenes: [ShowScene] { didSet { saveVenue() } }
    @Published var trimMs: Int { didSet { UserDefaults.standard.set(trimMs, forKey: "trim"); Sync.trim = Double(trimMs) / 1000 } }
    @Published var previewSegments = [RGB](repeating: .black, count: 14)
    @Published var live: [String: [RGB]] = [:]
    @Published var preview: NSImage?
    @Published var title = ""
    @Published var artist = ""
    @Published var status = "Starting…"
    @Published var needsPermission = false
    @Published var displayAddress: String?
    @Published var displayHeard = false  // announced itself in the last 10 s
    @Published var webAddress: String?
    @Published var hasPassword = WebAuth.shared.hasPassword
    @Published var phonesSignedIn = WebAuth.shared.keys.count
    let publicAddress = UserDefaults.standard.string(forKey: "relayURL")
    @Published var speakerMs = 0
    @Published var timing = Rig.Timing()
    // TILES' LEDs in the show (the TILES page).
    @Published var tiles: TilesLink.Mode { didSet { saveTiles(); applyTiles() } }
    // The autopilot (nil: off) and what it's running now; it lies over the settings, unsaved.
    @Published var autopilot: Autopilot.Style? {
        didSet {
            UserDefaults.standard.set(autopilot?.rawValue, forKey: "autopilot")
            if let s = autopilot {
                pilot.macros = macros[s.rawValue] ?? [50, 50, 50, 50]
                pilot.set(s)
                if autoRecipe == nil { pilot.newSong(title + " ") }
            } else { autoRecipe = nil }
            applyAutopilot()
        }
    }
    @Published var autoRecipe: Autopilot.Recipe?
    // The desk: a master over every light's brightness (kept), Blackout, Flash while held, and
    // Freeze for the autopilot's look (none kept: a restart never comes up dark or frozen).
    @Published var master: Int = UserDefaults.standard.object(forKey: "master") as? Int ?? 100 {
        didSet { UserDefaults.standard.set(master, forKey: "master"); pushPlan(); applyTiles(); panelDesk() }
    }
    // The TILES desk's fade to blackout, over the master: never saved, so a fade cut short can't leave
    // the master down.
    var deskFade = 1.0 { didSet { pushPlan(); applyTiles(); panelDesk() } }
    private var level: Int { Int((Double(master) * deskFade).rounded()) }
    // Blackout: everything dark, the screens too (the display and this Mac's screen); over Flash and Strobe.
    @Published var blackout = false { didSet { wake(); pushPlan(); applyTiles(); panelDesk(); blackOthers() } }
    // Strobe, held: every light white on each beat, dark between.
    @Published var strobe = false { didSet { wake(); pushPlan() } }
    private var blackTimer: Timer?
    // The display goes black while told so every 100 ms (it lets go by itself 0.4 s after the last).
    private func blackOthers() {
        blackTimer?.invalidate()
        blackTimer = nil
        let link = link, on = blackout
        link.send(Array("LMDB".utf8) + [on ? 1 : 0])
        screen.black(on)
        guard on else { return }
        blackTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in link.send(Array("LMDB".utf8) + [1]) }
    }
    // Strobe from a phone: let go after 5 s on its own, like Flash.
    func phoneStrobe(_ on: Bool) {
        strobe = on
        guard on else { return }
        let at = Date()
        strobeAt = at
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            if self?.strobeAt == at { self?.strobe = false }
        }
    }
    private var strobeAt = Date.distantPast

    // MARK: The desk's lanes

    // Each output pinned over the autopilot (or over your own settings while it's off): "lmd" a
    // visualizer, "panel" a panel show, "mac" a screen scene, "tiles" a TILES animation (its
    // number), "projector" a TILES Belt look (its name), "projector:<name>" another projection's own
    // look, "f:<light>" a preset look ("look:<id>")
    // or a bulb's style ("bulb:<style>"). Not
    // kept: a restart comes up unpinned.
    @Published var pins: [String: String] = [:] {
        didSet {
            guard pins != oldValue else { return }
            pushPlan()
            applyStyle()
            applyTiles()
            panel.pinned = pins["panel"].flatMap(PanelShow.Content.init)
            screenSettings()
            projectorSync()
        }
    }
    // Scenes fire now, or on the next beat, bar or four bars: counted in kicks (the app doesn't
    // know where a bar starts), with a fallback in time if the kicks stop.
    enum FireOn: String, CaseIterable { case now, beat, bar, bars4 }
    @Published var fireOn = FireOn(rawValue: UserDefaults.standard.string(forKey: "fireOn") ?? "") ?? .bar {
        didSet { UserDefaults.standard.set(fireOn.rawValue, forKey: "fireOn") }
    }
    @Published private(set) var pendingScene: UUID?
    private var pendingKicks = 0, pendingBy = Date.distantFuture

    func fire(_ id: UUID) {
        let kicks = [FireOn.now: 0, .beat: 1, .bar: 4, .bars4: 16][fireOn] ?? 0
        guard kicks > 0, timing.playing else { pendingScene = nil; recall(id); return }
        pendingScene = id
        pendingKicks = kicks
        let beat = timing.period > 0.25 ? timing.period : 0.5
        pendingBy = Date().addingTimeInterval(Double(kicks) * beat * 1.5 + 0.5)
    }
    private func sceneKick() {
        guard let id = pendingScene else { return }
        pendingKicks -= 1
        if pendingKicks <= 0 { pendingScene = nil; recall(id) }
    }
    @Published var flash = false { didSet { wake(); pushPlan(); applyTiles(); flashOthers(); screen.flash(flash); panelDesk() } }
    // The phone page on the web (the Vercel relay): off, the Mac sends it nothing at all. Kept.
    @Published var webOn: Bool = UserDefaults.standard.object(forKey: "relayOn") as? Bool ?? true {
        didSet { UserDefaults.standard.set(webOn, forKey: "relayOn") }
    }
    // House lights: every light warm white (at the master), music or not, until turned off.
    @Published var house = false { didSet { wake(); pushPlan() } }
    private var flashTimer: Timer?
    // The display and TILES go white too, told again every 50 ms while held: each lets go by
    // itself soon after the last (the display in 0.4 s, TILES as its hit fades).
    private func flashOthers() {
        flashTimer?.invalidate()
        flashTimer = nil
        let link = link, tiles = rig.tiles, on = flash
        link.send(Array("LMDF".utf8) + [on ? 1 : 0])
        tiles.flash(on)
        guard on else { return }
        flashTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { _ in
            link.send(Array("LMDF".utf8) + [1])
            tiles.flash(true)
        }
    }
    // Flash from a phone: let go after 5 s on its own, in case the phone loses the connection mid-hold.
    func phoneFlash(_ on: Bool) {
        flash = on
        guard on else { return }
        let at = Date()
        flashAt = at
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            if self?.flashAt == at { self?.flash = false }
        }
    }
    private var flashAt = Date.distantPast
    @Published var freeze = false { didSet { pilot.frozen = freeze } }
    @Published var impacts = UserDefaults.standard.bool(forKey: "impacts") {
        didSet { UserDefaults.standard.set(impacts, forKey: "impacts") }
    }
    // Lightning: the lights (Rig.impact), the display's white twice and a hit on TILES.
    private func strike() {
        guard impacts, !blackout else { return }
        rig.impact()
        screen.impact()
        let link = link, tiles = rig.tiles, white: [UInt8] = Array("LMDF".utf8) + [1], dark: [UInt8] = Array("LMDF".utf8) + [0]
        link.send(white)
        tiles.flash(true)
        for (t, p) in [(0.06, dark), (0.14, white), (0.26, dark)] {
            DispatchQueue.main.asyncAfter(deadline: .now() + t) { if !self.flash { link.send(p) } }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { if !self.flash { tiles.flash(false) } }
    }
    @Published var kicks = 0  // counts up on each kick (the kick lamp)
    @Published var midHits = 0  // each snare (its lamp)
    @Published var highHits = 0  // each hat
    let osc = OSCOut()  // the show's feed to Notch (or anything that takes OSC)
    lazy var desk = TilesDesk(show: self)  // TILES unit 4 as a desk (TilesDesk.swift)
    // Each style's four macros (Autopilot.macroNames), 0-100.
    @Published var macros: [String: [Int]] {
        didSet {
            UserDefaults.standard.set(macros, forKey: "autopilotMacros")
            if let s = autopilot { pilot.macros = macros[s.rawValue] ?? [50, 50, 50, 50] }
            applyAutopilot()
        }
    }
    @Published var palette: Autopilot.Palette? {
        didSet { UserDefaults.standard.set(palette?.rawValue, forKey: "autopilotPalette"); applyAutopilot(); screenPalette() }
    }
    @Published var paletteColour = RGB(255, 0, 255) {
        didSet {
            UserDefaults.standard.set(paletteColour.hex, forKey: "autopilotColour")
            if palette == .single { applyAutopilot(); screenPalette() }
        }
    }
    // What's running, as the macros turn it, in the palette if one's picked.
    var liveRecipe: Autopilot.Recipe? {
        guard var r = autoRecipe.map(pilot.tuned) else { return nil }
        switch palette {
        case nil: break
        case .cover?: r.source = .cover; r.scheme = Autopilot.Palette.cover.scheme
        case .single?: r.source = .own; r.scheme = oneColourScheme
        case let p?: r.source = .scheme; r.scheme = p.scheme
        }
        return r
    }
    @Published var autoTier = Autopilot.Tier.groove
    let pilot: Autopilot
    @Published var tilesName: String?
    // DMX lights through the ENTTEC Open DMX (DMX.swift), set up by hand and kept with the venue.
    @Published var dmxLights: [DMXLight] = [] {
        didSet {
            venue.dmx = dmxLights
            VenueStore.save(venue)
            rig.dmx.lights = Dictionary(uniqueKeysWithValues: dmxLights.map { ("dmx:" + $0.id, $0) })
            for l in dmxLights where fixtures.contains(where: { $0.id == "dmx:" + l.id && $0.name != l.name }) {
                update("dmx:" + l.id) { $0.name = l.name }
            }
            refreshFixtures()
        }
    }
    @Published var dmxPort: String?  // the interface, while it's plugged in
    func addDMX(name: String, address: Int, layout: String) {
        let l = DMXLight(name: name.isEmpty ? "DMX \(dmxLights.count + 1)" : String(name.prefix(40)), address: max(1, min(512, address)), layout: layout)
        dmxLights.append(l)
        selected = "dmx:" + l.id
    }
    func updateDMX(_ id: String, _ change: (inout DMXLight) -> Void) {
        guard let k = dmxLights.firstIndex(where: { "dmx:" + $0.id == id }) else { return }
        change(&dmxLights[k])
    }
    // Takes a light out: handed back to its own control first (as "Hand to Alexa"), then forgotten,
    // and not listed again even when it answers, until it's added again by its address.
    func removeLight(_ id: String) {
        if id.hasPrefix("dmx:") { return removeDMX(id) }
        heldIDs.insert(id)
        if fixtures.contains(where: { $0.id == id }) { hold(id) }
        venue.removed = Array(Set((venue.removed ?? []) + [id]))
        venue.fixtures[id] = nil
        venue.names[id] = nil
        if selected == id { selected = nil }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.refreshFixtures(); self?.saveVenue() }
    }
    var removedLights: [String] { (venue.removed ?? []).sorted() }
    func restoreLight(_ id: String) {
        guard venue.removed?.contains(id) == true else { return }
        venue.removed?.removeAll { $0 == id }
        heldIDs.remove(id)
        saveVenue()
    }

    func removeDMX(_ id: String) {
        dmxLights.removeAll { "dmx:" + $0.id == id }
        venue.fixtures[id] = nil
        venue.names[id] = nil
    }
    @Published var launchkeyName: String?
    @Published var launchkeyOn = UserDefaults.standard.object(forKey: "launchkey") as? Bool ?? true {
        didSet { rig.launchkey.enabled = launchkeyOn }
    }
    @Published var launchkeyDesk = UserDefaults.standard.object(forKey: "launchkeyDesk") as? Bool ?? true {
        didSet { UserDefaults.standard.set(launchkeyDesk, forKey: "launchkeyDesk"); deskSync() }
    }
    static let deskStyles: [Autopilot.Style?] = [nil, .club, .lounge, .rave, .dubstep]

    // A Launchkey pad: the bottom row is the desk (Flash held, Blackout, Freeze, Impacts, Next look,
    // the autopilot's style, the screen visualizer, Lights); the top row, or every pad with the desk
    // off, pokes the screen visualizer.
    private func pad(_ p: Int, _ down: Bool) {
        guard launchkeyDesk, p >= 8 else { if down { screen.hit(p) }; return }
        let k = p - 8
        if k == 0 { flash = down; deskSync(); return }
        guard down else { return }
        let lk = rig.launchkey, onOff = { (b: Bool) in b ? "On" : "Off" }
        switch k {
        case 1: blackout.toggle(); lk.notice("Blackout", onOff(blackout))
        case 2: freeze.toggle(); lk.notice("Freeze", onOff(freeze))
        case 3: impacts.toggle(); lk.notice("Impacts", onOff(impacts))
        case 4:
            if autopilot != nil { pilot.next(); lk.notice("Next look", liveRecipe?.name ?? "") } else { lk.notice("Next look", "Autopilot is off") }
        case 5:
            let i = Self.deskStyles.firstIndex(of: autopilot) ?? 0
            autopilot = Self.deskStyles[(i + 1) % Self.deskStyles.count]
            lk.notice("Autopilot", autopilot.map { $0.rawValue.capitalized } ?? "Off")
        case 6:
            if !screenOpen { toggleScreen(); lk.notice("Screen", "Full screen") } else {
                let all = DisplayPage.screenScenes.map(\.0), i = all.firstIndex(of: screenScene) ?? 0
                screenScene = all[(i + 1) % all.count]
                lk.notice("Screen", DisplayPage.screenScenes[(i + 1) % all.count].1)
            }
        case 7: lampsOn.toggle(); lk.notice("Lights", onOff(lampsOn))
        default: break
        }
        deskSync()
    }
    private func deskSync() {
        rig.launchkey.setDesk(.init(on: launchkeyDesk, flash: flash, blackout: blackout, freeze: freeze, impacts: impacts, lights: lampsOn,
                                    screen: screenOpen, style: Self.deskStyles.firstIndex(of: autopilot) ?? 0))
    }
    @Published var openAtLogin = SMAppService.mainApp.status == .enabled

    // The light open on the Lights page, and its look.
    var light: Fixture? { fixtures.first { $0.id == selected } ?? fixtures.first }
    var look: LampLook {
        get { light?.settings.look ?? LampLook.builtIn[0] }
        set { if let id = light?.id { update(id) { $0.settings.look = newValue } } }
    }

    private let link: Link
    private let analyzer: Analyzer
    // This Mac's own screen (Screen.swift): scene "auto" or one of screen/index.html's; 240 or 480 lines, 0 native.
    let screen: ScreenShow
    @Published private(set) var screenOpen = false
    @Published var screenScene = UserDefaults.standard.string(forKey: "screenScene") ?? "auto" {
        didSet { UserDefaults.standard.set(screenScene, forKey: "screenScene"); screenSettings() }
    }
    // Where the music comes from: Spotify on this Mac, or a sound card's input (its unique ID).
    @Published var soundInput: String? = UserDefaults.standard.string(forKey: "soundInput") {
        didSet { UserDefaults.standard.set(soundInput, forKey: "soundInput"); inputFailedAt = .distantPast }
    }
    @Published var soundInputs: [SoundInput] = []
    struct SoundInput: Identifiable, Equatable { let id: String, name: String }
    func refreshInputs() { soundInputs = Capture.inputs().map { SoundInput(id: $0.id, name: $0.name) } }
    var inputName: String { soundInputs.first { $0.id == soundInput }?.name ?? "the sound card" }
    private var inputFailedAt = Date.distantPast
    // What stands in the cover's place on the display while the visualizer runs (a CoverKind).
    @Published var lmdCover = UserDefaults.standard.integer(forKey: "lmdCover") {
        didSet { UserDefaults.standard.set(lmdCover, forKey: "lmdCover") }
    }
    // The album art in the cover's place whatever's picked there and whatever the autopilot does.
    @Published var alwaysArt = UserDefaults.standard.bool(forKey: "lmdAlwaysArt") {
        didSet { UserDefaults.standard.set(alwaysArt, forKey: "lmdAlwaysArt") }
    }
    @Published var screenRes = UserDefaults.standard.object(forKey: "screenRes") as? Int ?? 240 {
        didSet { UserDefaults.standard.set(screenRes, forKey: "screenRes"); screenSettings() }
    }
    @Published var screenCaption = UserDefaults.standard.object(forKey: "screenCaption") as? Bool ?? true {
        didSet { UserDefaults.standard.set(screenCaption, forKey: "screenCaption"); screenSettings() }
    }
    private func screenSettings() { screen.apply(["scene": pins["mac"] ?? screenScene, "res": screenRes, "caption": screenCaption]) }
    // The screen with the menu bar (the main display) unless another is picked.
    func toggleScreen(on index: Int = 0) {
        if screenOpen { screen.close(); return }
        let all = NSScreen.screens
        guard !all.isEmpty else { return }
        screenSettings()
        screen.open(on: all[min(index, all.count - 1)])
        screen.setSong(title: title, artist: artist, colours: screenColours)
    }
    private var cover: [RGB] = []
    private func screenPalette() {
        if screenOpen { screen.setSong(title: "", artist: "", colours: screenColours) }
        panelSong()
    }
    // The LED panel on Bluetooth (Panel.swift), and which screen the Screens page has open.
    let panel = PanelShow()
    let pris = Pris()
    enum ScreenTab: String, CaseIterable { case lmd, panel, mac, projector }
    @Published var projectorChosen: String?  // which one's page is open ("address:port"; nil: the L's)
    @Published var screenTab = ScreenTab(rawValue: UserDefaults.standard.string(forKey: "screenTab") ?? "") ?? .lmd {
        didSet { UserDefaults.standard.set(screenTab.rawValue, forKey: "screenTab"); previewTimer() }
    }
    // The bands the lights follow by the autopilot's style (each light may choose its own): Club
    // punches on the kick and sparkles on the hats, Lounge never punches, Rave sparkles on
    // everything above the kick, Dubstep on the snares; without the autopilot, the usual.
    var autoBands: (Analyzer.Band?, Set<Analyzer.Band>) {
        switch autopilot {
        case .club: return (.lows, [.highs])
        case .lounge: return (nil, [.highs])
        case .rave: return (.lows, [.mids, .highs])
        case .dubstep: return (.lows, [.mids])
        case nil: return (.lows, [.mids, .highs])
        }
    }

    private func panelDesk() { panel.desk(blackout: blackout, flash: flash, master: level) }
    private func panelSong() { panel.song(title: title, artist: artist, colours: screenColours) }
    private var screenColours: [RGB] {
        if let p = pilotColours { return Self.three(p) }
        return showColours.isEmpty ? Self.three(palette == .single ? [paletteColour] : cover) : showColours
    }
    // The autopilot's colours, lamps or none: its palette if one's picked, else its look's
    // scheme when the look wears one (nil: the cover's).
    private var pilotColours: [RGB]? {
        guard autopilot != nil, let r = liveRecipe else { return nil }
        if palette == .single { return [paletteColour] }
        let scheme = palette.flatMap { $0 == .cover ? nil : $0.scheme } ?? (r.source == .scheme ? r.scheme : nil)
        guard let scheme, let i = schemes.firstIndex(of: scheme), i > 0, i <= schemeLampColours.count else { return nil }
        return schemeLampColours[i - 1]
    }
    // The lit lamp's palette (Rig.onPalette), as three colours: one becomes dark, itself and pale.
    private var showColours: [RGB] = []
    private static func three(_ c: [RGB]) -> [RGB] {
        switch c.count {
        case 0: return []
        case 1: return [c[0], c[0].scaled(0.45), RGB.mix(c[0], RGB(255, 255, 255), 0.5)]
        case 2: return [c[0], c[1], RGB.mix(c[0], c[1], 0.5)]
        default: return c
        }
    }
    @Published var tilesMatch = UserDefaults.standard.object(forKey: "tilesMatch") as? Bool ?? true {
        didSet { UserDefaults.standard.set(tilesMatch, forKey: "tilesMatch"); applyTiles() }
    }
    private let capture: Capture
    private let watcher = NowPlayingWatcher()
    let rig: Rig
    private var venue = VenueStore.load()
    private var heldIDs: Set<String>
    private var frameBuffer = [UInt8](repeating: 0, count: 256 * 240 * 3)
    private let started = Date()
    var windowVisible = true {
        didSet {
            guard windowVisible != oldValue else { return }
            if windowVisible { wake() }
            wantFrames()
            previewTimer()
        }
    }
    var phoneWatching = Date.distantPast { didSet { wake() } }  // the phone page asks for live colours too

    // Asleep: three minutes with no music, no window and no phone. The lights tick once a second,
    // Spotify is asked every 5 s (its own play notice wakes the show at once) and App Nap may slow us.
    @Published private(set) var asleep = false {
        didSet {
            guard asleep != oldValue else { return }
            rig.asleep(asleep)
            if asleep, let a = activity {
                ProcessInfo.processInfo.endActivity(a)
                activity = nil
            } else if !asleep && activity == nil {
                activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
                                                                 reason: "Running the show")
            }
        }
    }
    private var busyAt = Date(), sleptPolls = 0
    private var activity: NSObjectProtocol?
    func wake() {
        busyAt = Date()
        if asleep {
            asleep = false
            update()
        }
    }
    private var drawTimer: Timer?
    private func previewTimer() {
        panel.previewing = windowVisible && page == .sign
        let want = windowVisible && page == .lmd
        if want == (drawTimer != nil) { return }
        drawTimer?.invalidate()
        drawTimer = want ? Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.drawPreview() } : nil
    }

    private let displayOwn = 0.045
    private static let panelOwn = 0.09  // a brightness waits up to a frame between pictures
    private let screenOwn = 0.04  // a frame to draw, a frame for the compositor

    init() {
        let d = UserDefaults.standard
        styleName = d.string(forKey: "styleName") ?? styles[0]
        schemeName = d.string(forKey: "schemeName") ?? schemes[0]
        lampsOn = d.object(forKey: "lights") as? Bool ?? true
        looks = LookStore.load()
        selected = d.string(forKey: "light")
        let style = d.string(forKey: "autopilot").flatMap(Autopilot.Style.init)
        palette = d.string(forKey: "autopilotPalette").flatMap(Autopilot.Palette.init)
        paletteColour = d.string(forKey: "autopilotColour").flatMap(RGB.init(hex:)) ?? RGB(255, 0, 255)
        let savedMacros = d.dictionary(forKey: "autopilotMacros") as? [String: [Int]] ?? [:]
        macros = savedMacros
        pilot = Autopilot(style: style ?? .club)
        pilot.macros = savedMacros[(style ?? .club).rawValue] ?? [50, 50, 50, 50]
        autopilot = style
        tiles = d.data(forKey: "tiles").flatMap { try? JSONDecoder().decode(TilesLink.Mode.self, from: $0) } ?? TilesLink.Mode()
        trimMs = d.integer(forKey: "trim")
        Sync.trim = Double(d.integer(forKey: "trim")) / 1000
        scenes = venue.scenes
        heldIDs = Set(venue.held)
        let link = Link(host: d.string(forKey: "host"))
        self.link = link
        let displayOwn = self.displayOwn
        let screen = ScreenShow(), screenOwn = self.screenOwn
        self.screen = screen
        analyzer = Analyzer { packet in
            Sync.later(own: displayOwn) { link.send(packet) }
            if screen.wanted { Sync.later(own: screenOwn) { DispatchQueue.main.async { screen.feed(packet) } } }
        }
        capture = Capture(analyzer: analyzer)
        rig = Rig(analyzer: analyzer)
        analyzer.onKick = { [weak self] s, played, period in
            if screen.wanted { Sync.later(own: screenOwn, hit: true) { DispatchQueue.main.async { screen.kick(s) } } }
            // The panel's brightness lands between two frames: up to one late, so it's sent ahead.
            Sync.later(own: Self.panelOwn, hit: true) { DispatchQueue.main.async { self?.panel.kick(s) } }
            // The display's kick goes in time with the rest (it used to go the moment it was found).
            Sync.later(own: displayOwn, hit: true) { self?.analyzer.sendKick() }
            self?.osc.hit(.lows, s, played: played)
            Sync.later(own: 0.05, hit: true) { DispatchQueue.main.async { self?.sceneKick() } }
            self?.rig.kick(s, played: played, period: period)
        }
        analyzer.onBass = { [weak self] s, played in
            self?.osc.bass(s, played: played)
            if screen.wanted { Sync.later(own: screenOwn, hit: true) { DispatchQueue.main.async { screen.swell(s) } } }
            self?.rig.bass(s, played: played)
        }
        // Snares (mids) and hats (highs): their own hits for the lights, the screen and Notch.
        for (band, hook) in [(Analyzer.Band.mids, \Analyzer.onMid), (.highs, \Analyzer.onHigh)] as [(Analyzer.Band, ReferenceWritableKeyPath<Analyzer, ((Float, Double) -> Void)?>)] {
            analyzer[keyPath: hook] = { [weak self] s, played in
                if screen.wanted { Sync.later(own: screenOwn, hit: true) { DispatchQueue.main.async { screen.accent(band == .highs ? s * 0.6 : s) } } }
                self?.rig.hit(band, s, played: played)
                self?.osc.hit(band, s, played: played)
                Sync.later(own: 0) { DispatchQueue.main.async { if band == .mids { self?.midHits &+= 1 } else { self?.highHits &+= 1 } } }
            }
        }
        // A Launchkey pad hit pokes the screen visualizer where it sits on the pads.
        rig.onPalette = { [weak self] p in
            guard let self else { return }
            self.showColours = Self.three(p)
            self.screenPalette()
            self.applyTiles()
        }
        rig.launchkey.onPad = { [weak self] pad, down in DispatchQueue.main.async { self?.pad(pad, down) } }
        screen.onOpen = { [weak self] open in self?.screenOpen = open; if open { self?.wake() } }
        screen.onSettings = { [weak self] m in
            guard let self else { return }
            if let v = m["scene"] as? String, v != self.screenScene { self.screenScene = v }
            if let v = m["res"] as? Int, v != self.screenRes { self.screenRes = v }
            if let v = m["caption"] as? Bool, v != self.screenCaption { self.screenCaption = v }
        }
        analyzer.onImpact = { [weak self] in
            guard let self else { return }
            Sync.later(own: self.displayOwn, hit: true) { DispatchQueue.main.async { self.strike() } }
        }
        applyStyle()
        panel.reading = { [weak self] in self?.analyzer.reading ?? Analyzer.Reading() }
        panel.beatGrid = { [weak self] in self?.rig.beatGrid ?? (0, 0) }
        osc.reading = { [weak self] in self?.analyzer.reading ?? Analyzer.Reading() }
        panelDesk()

        rig.onFrames = { [weak self] frames, preview in
            self?.live = frames
            self?.previewSegments = preview
        }
        rig.onHeld = { [weak self] id in self?.hold(id) }
        rig.onTiming = { [weak self] t in
            guard let self else { return }
            if self.timing != t { self.timing = t }
            self.panel.tempo(self.rig.tapped?.1 ?? t.period)
            if self.autopilot != nil {
                self.pilot.step(t)
                if self.autoTier != self.pilot.tier { self.autoTier = self.pilot.tier }
            }
        }
        rig.onKickHeard = { [weak self] in self?.kicks &+= 1 }
        _ = desk  // listening for unit 4 from the start
        pilot.onChange = { [weak self] r in
            guard let self, self.autopilot != nil else { return }
            self.autoRecipe = r
            self.applyAutopilot()
        }
        rig.tiles.set(tiles)
        dmxLights = venue.dmx ?? []
        rig.dmx.lights = Dictionary(uniqueKeysWithValues: dmxLights.map { ("dmx:" + $0.id, $0) })
        rig.govee.onFound = { [weak self] in self?.refreshFixtures() }
        watcher.onNewTrack = { [weak self] track, image in
            guard let self else { return }
            self.title = track.title
            self.artist = track.artist
            if self.autopilot != nil { self.pilot.newSong(track.title + "\n" + track.artist) }
            if self.shuffling { self.shuffle() }
            if let image { self.rig.setCover(coverColours(image)) }
            self.cover = image.map(coverColours) ?? []
            self.rig.setTrack(track.title, track.artist)
            self.screen.setSong(title: track.title, artist: track.artist, colours: self.screenColours)
            self.panelSong()
            if let image {
                let cover = rgb(image, size: 320), thumb = rgb(image, size: 64)
                cover.withUnsafeBufferPointer { c in
                    thumb.withUnsafeBufferPointer { t in lmd_demo_set_track(c.baseAddress, t.baseAddress, track.title, track.artist) }
                }
            } else {
                lmd_demo_set_track(nil, nil, track.title, track.artist)
            }
        }
        rig.govee.discover()
        if !CGPreflightScreenCaptureAccess() { CGRequestScreenCaptureAccess() }
        pushPlan()

        // No App Nap while awake: kicks keep their timing with the window closed.
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
                                                         reason: "Running the show")
        DistributedNotificationCenter.default().addObserver(forName: Notification.Name("com.spotify.client.PlaybackStateChanged"),
                                                            object: nil, queue: .main) { [weak self] _ in self?.wake() }
        update()
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.update() }
        previewTimer()
        var scans = 0
        Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in  // until a lamp answers, then each minute
            guard let self else { return }
            scans += 1
            if self.rig.govee.lamps.isEmpty || scans % 6 == 0 { self.rig.govee.discover() }
        }
        wirePris()
    }

    // Pris reaches the LMD-9020 by its own packet and the LED sign through the panel's show. A
    // pinned look, Flash or Strobe on a screen keeps her off it; Blackout keeps her off both.
    private func wirePris() {
        let link = link, panel = panel
        pris.blackout = { [weak self] in self?.blackout ?? true }
        pris.overridden = { [weak self] s in
            guard let self else { return true }
            return self.flash || self.strobe || self.pins[s == .lmd ? "lmd" : "panel"] != nil
        }
        pris.ready = { [weak self] s in
            guard let self else { return false }
            let sign = panel.panel.viaBridge ? panel.panel.bridge.linked : panel.panel.bleConnected  // the sign itself, not just its board
            return s == .lmd ? self.displayHeard : sign && !panel.panel.dark && panel.showing != .off
        }
        pris.sendLMD = { link.send($0) }
        pris.showLED = { panel.pris($0) }
        pris.stopLED = { panel.endPris() }
        panel.onCueFrame = { [weak self] in self?.pris.ledFirstFrame() }
    }

    func shutDown() { rig.shutDown() }

    // MARK: Display

    private var shuffling = false
    private var shuffledAt = Date.distantPast

    private func shuffle() {
        var next = Int.random(in: 0..<styles.count)
        if styles.count > 1 && next == Int(analyzer.style) { next = (next + 1 + Int.random(in: 0..<styles.count - 1)) % styles.count }
        analyzer.style = UInt8(next)
        shuffledAt = Date()
    }

    private func applyAutopilot() {
        applyStyle()
        applyTiles()
        pushPlan()
        panel.autopilot = autopilot == nil ? nil : liveRecipe.map { Self.panelShow(for: $0, song: title) }
        screenPalette()  // the screens take the look's colours
        projectorSync()
    }

    // The autopilot's look on the projector (TILES Belt), in step with the panel's: 1113 with 1113,
    // the checkerboard with the keys, lightning with lightning... Nil while the autopilot's off.
    var projectorLook: String? {
        if let pinned = pins["projector"] { return pinned }  // the desk's pin, over everything
        guard autopilot != nil, let shows = panel.pinned ?? panel.autopilot else { return nil }
        // Mostly the sparse looks: on the ceiling they read better than full belts.
        switch shows {
        case .number: return "1113"
        case .checker: return "Keys"
        case .lightning: return "Lightning"
        case .warp: return "Stars"
        case .ripple: return "Sonar"
        case .tunnel: return "Tunnel"
        case .sweep: return "Radar"
        case .elevator: return "Snake"
        case .rise: return "Pop"
        case .neon: return "Glitch"
        case .bars: return "Scanner"
        case .drip: return "Rings"
        case .plasma, .fire: return "Waves"
        case .helix: return "Cubes"
        default: return "E"
        }
    }

    // While the autopilot runs it has every projector: its look, Show Control's colours, its own
    // changing off, the scene's pace and way round; put back whenever it drifts.
    // The other projections (the eyes): only their own lane's pin moves them, and letting it go puts
    // back the look they had.
    private var lookBefore: [String: Int] = [:]
    private func ownProjections() {
        for (ip, s) in osc.others {
            if let pin = pins["projector:" + s.name], let i = s.looks.firstIndex(of: pin) {
                guard i != s.look else { continue }
                if lookBefore[s.name] == nil { lookBefore[s.name] = s.look }
                osc.control(ip, "/tb/look", [.int(Int32(i))])
            } else if let was = lookBefore.removeValue(forKey: s.name), was != s.look {
                osc.control(ip, "/tb/look", [.int(Int32(was))])
            }
        }
    }
    func unpinnedLook(_ s: OSCOut.Projector) -> String {
        lookBefore[s.name].flatMap { s.looks.indices.contains($0) ? s.looks[$0] : nil } ?? s.lookName
    }

    // A pinned look with the autopilot off: just the look, the rest as set on its screen.
    func projectorSync() {
        ownProjections()
        guard let want = projectorLook else { return }
        for (ip, s) in osc.belts {
            if let i = s.looks.firstIndex(of: want), i != s.look { osc.control(ip, "/tb/look", [.int(Int32(i))]) }
            if s.auto { osc.control(ip, "/tb/auto", [.int(0)]) }
        }
        guard autopilot != nil, let r = liveRecipe else { return }
        let speed: Float = [0.25, 0.25, 0.5, 0.5, 1, 1][max(0, min(5, r.speed))] * Float(rig.speed)
        let out = r.direction == .outward
        for (ip, s) in osc.belts {
            if s.scheme != 0 { osc.control(ip, "/tb/scheme", [.int(0)]) }
            if abs(s.speed - speed) > 0.01 { osc.control(ip, "/tb/speed", [.float(speed)]) }
            if s.reverse != out { osc.control(ip, "/tb/reverse", [.int(out ? 1 : 0)]) }
            let kick = Float(r.kick) / 100 * Float(desk.kick)  // the scene's own kick, by the desk's
            if let k = s.kick, abs(k - kick) > 0.01 { osc.control(ip, "/tb/kick", [.float(kick)]) }
        }
    }

    // The autopilot's look on the panel: one of a few shows (loops, the song, the colours, the
    // bars) that suit its display style, by the look and the song.
    static func panelShow(for r: Autopilot.Recipe, song: String) -> PanelShow.Content {
        let pools: [String: [PanelShow.Content]] = [
            "Lava": [.plasma, .fire, .ripple], "Fractal": [.tunnel, .helix, .ripple],
            "Classic Glow": [.rise, .neon, .drip], "Spectrum": [.sweep, .bars, .checker, .drip],
            "Pulse Halo": [.ripple, .tunnel, .warp, .elevator], "Rave": [.warp, .checker, .number, .fire, .lightning, .bars],
        ]
        let pool = pools[r.display] ?? PanelShow.loops
        let pick = (r.name + song).unicodeScalars.reduce(7) { $0 &* 31 &+ Int($1.value) } & 0x7fff_ffff
        return pool[pick % pool.count]
    }

    private func applyTiles() {
        var t = tiles
        if autopilot != nil, let r = liveRecipe {
            t.animation = r.tiles
            t.glow = r.glow
            // A scheme palette gives TILES its three colours too (the cover's: TILES' own).
            if let p = palette, p != .cover, let i = schemes.firstIndex(of: p.scheme), i > 0, i <= schemeLampColours.count {
                let c = schemeLampColours[i - 1]
                t.main = c[0]
                t.second = c[min(1, c.count - 1)]
                t.accent = c[min(2, c.count - 1)]
            }
            if palette == .single { (t.main, t.second, t.accent) = (paletteColour, paletteColour, paletteColour) }
        }
        if tilesMatch, showColours.count >= 3 { (t.main, t.second, t.accent) = (showColours[0], showColours[1], showColours[2]) }
        t.brightness = blackout ? 0 : t.brightness * level / 100
        if blackout { t.glow = .off }
        if flash {
            let white = RGB(255, 255, 255)
            (t.on, t.animation, t.glow, t.brightness) = (true, .pulse, .white, 100)
            (t.main, t.second, t.accent) = (white, white, white)
        }
        if let a = pins["tiles"].flatMap(Int.init).flatMap(TilesLink.Animation.init), !flash { t.animation = a }
        rig.tiles.set(t)
    }

    private func applyStyle() {
        styleUnpinned()
        if let s = pins["lmd"], let i = styles.firstIndex(of: s) {
            analyzer.enabled = true
            shuffling = false
            analyzer.style = UInt8(i)
        }
    }
    private func styleUnpinned() {
        if autopilot != nil, let r = liveRecipe, styleName != "Off" {
            analyzer.enabled = true
            shuffling = false
            analyzer.style = UInt8(styles.firstIndex(of: r.display) ?? 0)
            analyzer.scheme = r.scheme == oneColourScheme ? 5 : UInt8(schemes.firstIndex(of: r.scheme) ?? 0)
            analyzer.one = paletteColour
            return
        }
        analyzer.enabled = styleName != "Off"
        shuffling = styleName == "Shuffle"
        if shuffling { shuffle() } else { analyzer.style = UInt8(styles.firstIndex(of: styleName) ?? 0) }
        analyzer.scheme = UInt8(schemes.firstIndex(of: schemeName) ?? 0)
    }

    // Capture only while Spotify plays and something wants the music, so macOS's recording
    // indicator goes away with it; a short grace keeps it through track changes and quick pauses.
    private var quietSince: Date?
    private var starting = false, startingSince = Date()

    private func update() {
        sleptPolls = asleep ? sleptPolls + 1 : 0
        if sleptPolls % 5 == 0 { watcher.poll() }
        rig.setSong(position: watcher.position, length: watcher.length, playing: watcher.playing)
        if shuffling && Date().timeIntervalSince(shuffledAt) > 60 { shuffle() }
        // A sound card instead of Spotify: listened to whenever something wants the music.
        let line = soundInput != nil
        capture.input = soundInput
        analyzer.lineIn = line
        // 1113 on the panel: the display's cover spins 1113 with it (and the projector shows 1113).
        analyzer.cover = alwaysArt ? 0 : autopilot != nil && panel.autopilot == .number ? 1 : UInt8(max(0, min(3, lmdCover)))
        Sync.live = line
        if capture.running && capture.listening != soundInput {
            Task { await capture.stop() }
        }
        if line && soundInputs.isEmpty { refreshInputs() }
        let musicOn = line ? analyzer.reading.playing : watcher.playing
        let wanted = (analyzer.enabled || lampsOn) && (line || watcher.playing || !watcher.reachable)
        if wanted {
            quietSince = nil
            startCapture()
        } else if capture.running {
            let since = quietSince ?? Date()
            quietSince = since
            if Date().timeIntervalSince(since) > 10 {
                quietSince = nil
                Task {
                    await capture.stop()
                    analyzer.quiet()
                }
            }
        }
        panel.playing(musicOn)
        if let id = pendingScene, Date() > pendingBy { pendingScene = nil; recall(id) }  // the kicks stopped
        displayAddress = link.address
        displayHeard = Date().timeIntervalSince(link.heardAt) < 10
        refreshFixtures()
        wantFrames()
        speakerMs = Int(Sync.speakerDelay * 1000)
        if tilesName != rig.tiles.name { tilesName = rig.tiles.name }
        if dmxPort != rig.dmx.port { dmxPort = rig.dmx.port }
        // Every output's own delay while it's in the show, for Sync to land them together.
        Sync.own("the display", displayHeard && analyzer.enabled ? displayOwn : nil)
        Sync.own("this Mac's screen", screenOpen ? screenOwn : nil)
        Sync.own("the LED sign", panel.connected && panel.kickDepth > 0 ? (panel.panel.viaBridge ? 0.04 : Self.panelOwn) : nil)
        Sync.own("Notch", osc.active ? Double(osc.delayMs) / 1000 : nil)
        let beat = rig.tapped?.1 ?? timing.period
        Sync.beat = beat > 0.25 ? beat : 0
        Sync.settle()
        projectorSync()
        osc.state(bpm: beat > 0.25 ? 60 / beat : 0, playing: timing.playing, flash: flash, blackout: blackout,
                  look: liveRecipe?.name ?? styleName, colours: screenColours)
        if launchkeyName != rig.launchkey.name { launchkeyName = rig.launchkey.name }
        deskSync()  // what the window or the phone changed, on the desk pads within a second
        openAtLogin = SMAppService.mainApp.status == .enabled
        let now = Date()
        if watcher.playing || capture.running || flash || windowVisible || screenOpen || now.timeIntervalSince(phoneWatching) < 60 { busyAt = now }
        let rest = now.timeIntervalSince(busyAt) > 180
        if rest != asleep { asleep = rest }
        let r = analyzer.reading
        if line {
            status = needsPermission ? "Needs permission to use the sound card (Privacy & Security → Microphone)"
                : !capture.running ? (starting ? "Starting…" : wanted ? "\(inputName) isn't connected" : "Not listening: the visualizer and the lights are off")
                : r.playing ? "Listening to \(inputName)" : "\(inputName) is quiet"
        }
        else if needsPermission { status = "Needs permission to record system audio" }
        else if asleep { status = "Asleep until Spotify plays" }
        else if r.playing { status = "Listening to Spotify" }
        else if let asked = watcher.askingSince, Date().timeIntervalSince(asked) > 4 {
            // macOS holds the question while it asks you (often behind other windows).
            status = "Waiting on macOS: allow Show Control to control Spotify (Privacy & Security → Automation)"
        }
        else if starting && Date().timeIntervalSince(startingSince) > 6 {
            // macOS holds the capture while it asks (often behind other windows), and an app rebuilt
            // with a new signature can lose its permission.
            status = "Waiting on macOS: allow Show Control under Privacy & Security → Screen & System Audio Recording"
        }
        else { status = watcher.paused ? "Spotify is paused" : (watcher.playing ? "Starting…" : "Spotify is quiet") }
    }

    private func startCapture() {
        guard !capture.running, !starting, Date().timeIntervalSince(inputFailedAt) > 5 else { return }
        starting = true
        startingSince = Date()
        Task {
            defer { Task { @MainActor in self.starting = false } }
            do {
                try await capture.start()
                await MainActor.run { self.needsPermission = false }
            } catch CaptureError.noSpotify, CaptureError.noDisplay {
            } catch CaptureError.noInput {
                await MainActor.run { self.inputFailedAt = Date() }
            } catch {
                await MainActor.run { self.inputFailedAt = Date() }
                await MainActor.run { self.needsPermission = true }
            }
        }
    }

    // The window's preview of the display, drawn by the firmware's own scene code.
    private func drawPreview() {
        guard windowVisible, page == .lmd else { return }
        let r = analyzer.reading
        lmd_demo_set_playing(watcher.playing ? 1 : 0, watcher.paused ? 1 : 0)
        lmd_demo_set_cover(alwaysArt ? 0 : Int32(max(0, min(3, lmdCover))), soundInput != nil ? 1 : 0)
        let now = Date(), c = Calendar.current.dateComponents([.hour, .minute, .weekday, .month, .day], from: now)
        let ms = UInt32(truncatingIfNeeded: Int(now.timeIntervalSince(started) * 1000))
        r.bands.withUnsafeBufferPointer { b in
            r.wave.withUnsafeBufferPointer { w in
                frameBuffer.withUnsafeMutableBufferPointer { out in
                    lmd_demo_render(b.baseAddress, UnsafeRawPointer(w.baseAddress!).assumingMemoryBound(to: Int8.self), r.beat,
                                    r.playing && analyzer.enabled ? 1 : 0, Int32(analyzer.style), Int32(analyzer.scheme), ms,
                                    Int32(c.hour ?? 0), Int32(c.minute ?? 0), Int32((c.weekday ?? 1) - 1), Int32((c.month ?? 1) - 1),
                                    Int32(c.day ?? 1), out.baseAddress)
                }
            }
        }
        let provider = CGDataProvider(data: Data(frameBuffer) as CFData)!
        if let image = CGImage(width: 256, height: 240, bitsPerComponent: 8, bitsPerPixel: 24, bytesPerRow: 256 * 3,
                               space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: 0), provider: provider,
                               decode: nil, shouldInterpolate: true, intent: .defaultIntent) {
            preview = NSImage(cgImage: image, size: NSSize(width: 512, height: 384))
        }
    }

    private func saveTiles() {
        if let data = try? JSONEncoder().encode(tiles) { UserDefaults.standard.set(data, forKey: "tiles") }
    }

    // MARK: Phone page

    func setPassword(_ p: String) -> Bool {
        let ok = WebAuth.shared.setPassword(p)
        refreshWeb()
        return ok
    }
    func signOutPhones() {
        WebAuth.shared.signOutAll()
        refreshWeb()
    }
    func refreshWeb() {
        hasPassword = WebAuth.shared.hasPassword
        phonesSignedIn = WebAuth.shared.keys.count
    }

    func setOpenAtLogin(_ on: Bool) {
        if on { try? SMAppService.mainApp.register() } else { try? SMAppService.mainApp.unregister() }
        openAtLogin = SMAppService.mainApp.status == .enabled
    }

    // MARK: Looks (presets): copied into a light, saved from one

    func loadPreset(_ preset: UUID, into id: String? = nil) {
        guard let p = looks.first(where: { $0.id == preset }), let id = id ?? light?.id else { return }
        update(id) { $0.settings.look = p }
    }

    func savePreset(from id: String? = nil) {
        guard let f = id.flatMap({ i in fixtures.first { $0.id == i } }) ?? light else { return }
        var copy = f.settings.look
        copy.id = UUID()
        if looks.contains(where: { $0.name == copy.name }) { copy.name = "\(copy.name) \(looks.count + 1)" }
        looks.append(copy)
        update(f.id) { $0.settings.look = copy }
    }

    func deletePreset(_ id: UUID) {
        guard looks.count > 1 else { return }
        looks.removeAll { $0.id == id }
    }

    // This light's look on every light.
    func sameOnAll(from id: String? = nil) {
        guard let f = id.flatMap({ i in fixtures.first { $0.id == i } }) ?? light else { return }
        for k in fixtures.indices { fixtures[k].settings.look = f.settings.look }
    }

    // Which preset a look is, if it's one unchanged.
    func preset(of l: LampLook) -> UUID? { looks.first { $0 == l }?.id }

    // MARK: Venue

    private func wantFrames() {
        rig.wantsFrames = (windowVisible && page == .lights) || Date().timeIntervalSince(phoneWatching) < 5
    }

    // The lights found so far, each with its saved settings.
    private func refreshFixtures() {
        // Several of one model told apart by their address's last number.
        let models = rig.govee.lamps.values.map(\.model)
        var found: [Fixture] = rig.govee.lamps.map { ip, lamp in
            let twin = models.filter { $0 == lamp.model }.count > 1
            return Fixture(id: "govee:\(ip)", name: "Govee \(lamp.model)" + (twin ? " · " + (ip.split(separator: ".").last.map(String.init) ?? ip) : ""),
                           kind: .govee, segments: lamp.segments)
        }
        found += rig.matter.names.map { Fixture(id: "matter:\($0)", name: $0, kind: .matter, segments: 1) }
        found += dmxLights.map { Fixture(id: "dmx:" + $0.id, name: $0.name, kind: .dmx, segments: 1) }
        let removed = Set(venue.removed ?? [])
        found.removeAll { removed.contains($0.id) }
        found.sort { ($0.kind.rawValue, $0.name) < ($1.kind.rawValue, $1.name) }
        for k in found.indices {
            let id = found[k].id
            if let old = fixtures.first(where: { $0.id == id }) {
                found[k] = old
            } else {
                found[k].settings = venue.fixtures[id] ?? {
                    var s = FixtureSettings()
                    s.look = looks.first ?? LampLook.builtIn[0]
                    // A new Govee joins the family of the one already here.
                    if found[k].kind == .govee {
                        s.mirror = found.first { $0.kind == .govee && $0.id != id && venue.fixtures[$0.id] != nil && venue.fixtures[$0.id]?.mirror == nil }?.id
                    }
                    return s
                }()
                found[k].name = venue.names[id] ?? found[k].name
                found[k].held = heldIDs.contains(id)
            }
        }
        if found != fixtures { fixtures = found }
    }

    // Govee lamps set up here before but not answering now.
    var missingLights: [String] {
        let here = Set(fixtures.map(\.id))
        let removed = Set(venue.removed ?? [])
        return venue.fixtures.keys.filter { $0.hasPrefix("govee:") && !here.contains($0) && !removed.contains($0) }.sorted()
    }
    // A light's name as people say it: "Govee lamp · 91" by its address's last number, "Bulb", a DMX light's own.
    func lightName(_ id: String) -> String {
        if id.hasPrefix("govee:") { return "Govee lamp · " + (id.split(separator: ".").last.map(String.init) ?? "") }
        if id.hasPrefix("matter:") { return "Bulb" }
        return fixtures.first { $0.id == id }?.name ?? id
    }

    func update(_ id: String, _ change: (inout Fixture) -> Void) {
        guard let k = fixtures.firstIndex(where: { $0.id == id }) else { return }
        change(&fixtures[k])
    }

    // Someone else (Alexa) has this light: the show lets go and stays off it until it's taken back.
    func hold(_ id: String) {
        guard let k = fixtures.firstIndex(where: { $0.id == id }), !fixtures[k].held else { return }
        fixtures[k].held = true
        heldIDs.insert(id)
        rig.hold(fixtures[k])
        saveVenue()
    }

    // The light this one follows (nil: it's its own, or the main of its family), and a main's family.
    func main(of f: Fixture) -> Fixture? { f.settings.mirror.flatMap { m in fixtures.first { $0.id == m && m != f.id } } }
    func family(of f: Fixture) -> [Fixture] { fixtures.filter { $0.settings.mirror == f.id && $0.id != f.id } }

    func takeBack(_ id: String) {
        guard let k = fixtures.firstIndex(where: { $0.id == id }), fixtures[k].held else { return }
        rig.takeBack(fixtures[k])
        heldIDs.remove(id)
        fixtures[k].held = false
    }

    // A scene is the pinned lanes as they are now (pins only: the rest keeps following the autopilot).
    func saveScene(_ name: String) {
        let settings = Dictionary(uniqueKeysWithValues: fixtures.map { ($0.id, $0.settings) })
        scenes.append(ShowScene(name: name.isEmpty ? "Scene \(scenes.count + 1)" : name, fixtures: settings, style: styleName, scheme: schemeName,
                                pins: pins))
    }

    func recall(_ id: UUID) {
        guard let s = scenes.first(where: { $0.id == id }) else { return }
        if let p = s.pins { pins = p; return }
        for k in fixtures.indices { if let f = s.fixtures[fixtures[k].id] { fixtures[k].settings = f } }
        styleName = s.style
        schemeName = s.scheme
    }

    func deleteScene(_ id: UUID) { scenes.removeAll { $0.id == id } }

    private func saveVenue() {
        for f in fixtures {
            venue.fixtures[f.id] = f.settings
            venue.names[f.id] = f.name
        }
        venue.scenes = scenes
        venue.held = Array(heldIDs)
        VenueStore.save(venue)
    }

    private func pushPlan() {
        var p = Rig.Plan()
        p.fixtures = fixtures
        if autopilot != nil, let r = liveRecipe {
            p.fixtures = fixtures.map { f in
                var f = f
                var l = f.settings.look
                l.movement = r.movement
                l.speed = r.speed
                l.source = r.source
                if palette == .single { l.colours = [paletteColour] }
                // Lounge: the bulb drifts through warm hues unless a palette of its own is picked.
                if autopilot == .lounge, f.kind == .matter, palette == nil || palette == .cover {
                    l.source = .own
                    l.colours = Rig.warmDrift
                }
                l.direction = r.direction
                l.rhythmLow = r.rhythm.0
                l.rhythmHigh = r.rhythm.1
                l.random = r.random
                l.followsSong = false
                f.settings.look = l
                f.settings.kick = f.kind == .matter ? r.kick : min(r.kick, 120)
                if f.kind == .matter { f.settings.bulb = r.bulb }
                return f
            }
        }
        // Pinned lights: their own preset look, or a bulb's own style, over the autopilot.
        p.fixtures = p.fixtures.map { f in
            guard let pin = pins["f:" + f.id] else { return f }
            var f = f
            if pin.hasPrefix("look:"), let id = UUID(uuidString: String(pin.dropFirst(5))), let l = looks.first(where: { $0.id == id }) {
                f.settings.look = l
            }
            if pin.hasPrefix("bulb:"), let b = BulbStyle(rawValue: String(pin.dropFirst(5))) { f.settings.bulb = b }
            return f
        }
        p.master = Double(level) / 100
        p.preview = fixtures.first { $0.id == light?.settings.mirror }?.settings.look ?? look  // a family's is its main's
        p.previewSegments = light.map { $0.kind == .govee ? $0.segments : 1 } ?? 14
        p.lampsOn = lampsOn
        p.blackout = blackout
        p.flash = flash
        p.strobe = strobe
        (p.punch, p.sparkle) = autoBands
        p.house = house
        p.houseLevel = Double(level) / 100
        if level < 100 {
            p.fixtures = p.fixtures.map { f in
                var f = f
                f.settings.brightness = f.settings.brightness * level / 100
                return f
            }
        }
        rig.set(p)
    }
}


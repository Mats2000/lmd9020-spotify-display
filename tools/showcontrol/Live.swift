// Live: the one page to run a show from, laid out like a festival desk. The music across the top;
// the desk (master, Blackout, Freeze, House lights) and the autopilot; a lane per output, each
// following the autopilot or pinned to a look of its own; scenes as pads that fire on the beat;
// the hold keys. Settings holds what's set once and left.

import SwiftUI

struct LivePage: View {
    @ObservedObject var show: Show
    @State private var naming = false
    @State private var sceneName = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack(alignment: .lastTextBaseline) {
                    PageHeader(title: "Live")
                    Spacer()
                    outputs
                }
                .padding(.bottom, -18)
                music
                HStack(alignment: .top, spacing: 22) {
                    desk.frame(width: 250)
                    autopilot.frame(maxWidth: .infinity)
                }
                lanes
                HStack(alignment: .top, spacing: 22) {
                    scenes.frame(maxWidth: .infinity)
                    hold.frame(width: 250)
                }
            }
            .padding(.horizontal, 40)
            .padding(.bottom, 40)
        }
    }

    // MARK: Outputs: what's connected and following the show

    private var outputs: some View {
        HStack(spacing: 18) {
            status("Display", show.displayHeard)
            ForEach(show.fixtures.filter { $0.kind != .dmx }) { f in status(f.kind == .govee ? "Lamp" : "Bulb", f.settings.on && !f.held && show.lampsOn, note: f.held ? "Alexa" : nil) }
            if !show.dmxLights.isEmpty { status("DMX", show.dmxPort != nil && show.lampsOn, note: show.dmxPort == nil ? "unplugged" : nil) }
            if show.panel.panel.wanted != nil { status("Panel", show.panel.connected) }
            if show.tilesName != nil { status("TILES", show.tiles.on) }
            if show.launchkeyName != nil { status("Launchkey", show.launchkeyOn) }
        }
    }

    private func status(_ name: String, _ on: Bool, note: String? = nil) -> some View {
        HStack(spacing: 6) {
            Circle().fill(on ? Sentia.periwinkle : Sentia.line).frame(width: 7, height: 7)
            Text(note.map { "\(name) · \($0)" } ?? name).font(.sora(12)).foregroundColor(on ? Sentia.inkLight : Sentia.ink2)
        }
    }

    // MARK: The music

    private var music: some View {
        HStack(spacing: 28) {
            VStack(alignment: .leading, spacing: 3) {
                Text(show.title.isEmpty ? "Nothing playing" : show.title).font(.sora(15)).lineLimit(1)
                Text(show.artist.isEmpty ? show.status : show.artist).font(.soraLight(12)).foregroundColor(Sentia.ink2).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            readout("BPM", show.timing.period > 0.25 ? "\(Int((60 / show.timing.period).rounded()))" : "–")
            readout("Moment", show.timing.playing ? show.autoTier.rawValue.capitalized : "Paused")
            VStack(alignment: .leading, spacing: 8) {
                SectionLabel(text: "Level")
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Sentia.line).frame(height: 4)
                        Capsule().fill(Sentia.periwinkle).frame(width: g.size.width * min(1, show.timing.energy * 1.4), height: 4)
                    }
                }
                .frame(width: 120, height: 6)
            }
            HStack(spacing: 14) {
                KickLamp(label: "Lows", count: show.kicks)
                KickLamp(label: "Mids", count: show.midHits)
                KickLamp(label: "Highs", count: show.highHits)
            }
        }
        .padding(18)
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Sentia.line, lineWidth: 1))
    }

    private func readout(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            SectionLabel(text: label)
            Text(value).font(.exo(20))
        }
        .frame(width: 84, alignment: .leading)
    }

    // MARK: The desk

    private var desk: some View {
        VStack(alignment: .leading, spacing: 16) {
            SectionLabel(text: "Desk")
            SentiaSlider(label: "Master", low: .constant(0), high: $show.master, bounds: 0...100, range: false, unit: "%")
            HStack(spacing: 10) {
                DeskButton(title: "Blackout", lit: show.blackout) { show.blackout.toggle() }
                DeskButton(title: show.freeze ? "Frozen" : "Freeze", lit: show.freeze) { show.freeze.toggle() }
                    .opacity(show.autopilot == nil ? 0.45 : 1)
                    .disabled(show.autopilot == nil)
            }
            HStack(spacing: 10) {
                DeskButton(title: "House lights", lit: show.house) { show.house.toggle() }
                DeskButton(title: "Impacts", lit: show.impacts) { show.impacts.toggle() }
            }
            Text("Blackout: everything dark, the screens too. Freeze holds the autopilot's look. House lights: every light warm white at the master, music or not. Impacts: lightning on a sudden hit after a quiet stretch.")
                .font(.soraLight(11)).foregroundColor(Sentia.ink2)
        }
        .padding(18)
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Sentia.line, lineWidth: 1))
    }

    // MARK: The autopilot

    private static let styles: [(Autopilot.Style?, String)] = [(nil, "Off"), (.club, "Club"), (.lounge, "Lounge"), (.rave, "Rave"), (.dubstep, "Dubstep")]

    private var autopilot: some View {
        VStack(alignment: .leading, spacing: 16) {
            SectionLabel(text: "Autopilot")
            HStack(spacing: 0) {
                ForEach(Self.styles, id: \.1) { s in
                    Button { show.autopilot = s.0 } label: {
                        Text(s.1).font(.sora(13))
                            .frame(maxWidth: .infinity).frame(height: 36)
                            .background(show.autopilot == s.0 ? Sentia.panel : Color.clear)
                            .foregroundColor(show.autopilot == s.0 ? Sentia.inkLight : Sentia.ink2)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if s.1 != Self.styles.last?.1 { Rectangle().fill(Sentia.line).frame(width: 1, height: 36) }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Sentia.line, lineWidth: 1))

            if let style = show.autopilot {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(show.liveRecipe?.name ?? "Waiting for the music").font(.exo(22))
                        if let r = show.liveRecipe {
                            Text("\(r.movement.rawValue.capitalized) · bulb \(r.bulb.rawValue) · \(r.display)\(show.tiles.on ? " · TILES \(r.tiles)" : "")")
                                .font(.soraLight(11.5)).foregroundColor(Sentia.ink2).lineLimit(1)
                        }
                    }
                    Spacer()
                    Chip(title: "Next look", chosen: false) { show.pilot.next() }
                }
                HStack(spacing: 8) {
                    ForEach(Autopilot.Palette.allCases, id: \.self) { p in
                        Chip(title: p.name, chosen: show.palette == p) { show.palette = show.palette == p ? nil : p }
                    }
                    Swatches(colours: Binding(get: { [show.paletteColour] }, set: { show.paletteColour = $0[0] }), fixed: true)
                }
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 22), GridItem(.flexible())], alignment: .leading, spacing: 18) {
                    ForEach(Array((Autopilot.macroNames[style] ?? []).enumerated()), id: \.offset) { i, m in
                        SentiaSlider(label: m.0, low: .constant(0), high: macro(style, i), bounds: 0...100, range: false)
                            .help(m.1)
                    }
                }
            } else {
                Text("Off: every light, the display and TILES as you set them. Pick a style to hand the room over.")
                    .font(.soraLight(12)).foregroundColor(Sentia.ink2)
            }
        }
        .padding(18)
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Sentia.line, lineWidth: 1))
    }

    private func macro(_ s: Autopilot.Style, _ i: Int) -> Binding<Int> {
        Binding(get: { show.macros[s.rawValue]?[i] ?? 50 },
                set: { v in
                    var four = show.macros[s.rawValue] ?? [50, 50, 50, 50]
                    four[i] = v
                    show.macros[s.rawValue] = four
                })
    }

    // MARK: Lanes

    private var lanes: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                SectionLabel(text: "Lanes")
                Text("Click a lane to pin a look of its own over the autopilot; the rest keep following it.")
                    .font(.soraLight(11)).foregroundColor(Sentia.ink2)
                Spacer()
                if !show.pins.isEmpty { Chip(title: "Release all lanes", chosen: false) { show.pins = [:] } }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(show.lanes) { lane in LaneCard(show: show, lane: lane) }
                }
            }
        }
        .padding(18)
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Sentia.line, lineWidth: 1))
    }

    // MARK: Scenes as pads

    private static let fireNames: [(Show.FireOn, String)] = [(.now, "Now"), (.beat, "Beat"), (.bar, "Bar"), (.bars4, "4 bars")]

    private var scenes: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                SectionLabel(text: "Scenes")
                Spacer()
                Text("Fire on").font(.soraLight(11)).foregroundColor(Sentia.ink2)
                ForEach(Self.fireNames, id: \.1) { f, n in Chip(title: n, chosen: show.fireOn == f) { show.fireOn = f } }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                ForEach(show.scenes) { sc in
                    ScenePad(name: sc.name, waiting: show.pendingScene == sc.id) { show.fire(sc.id) }
                        .contextMenu { Button("Delete") { show.deleteScene(sc.id) } }
                }
                Button { naming = true } label: {
                    Image(systemName: "plus").font(.system(size: 13, weight: .light)).foregroundColor(Sentia.ink2)
                        .frame(maxWidth: .infinity).frame(height: 56)
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Sentia.line, style: StrokeStyle(lineWidth: 1, dash: [4])))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if naming {
                TextField("Name this scene", text: $sceneName, onCommit: save)
                    .textFieldStyle(.plain).font(.sora(13))
                    .padding(.horizontal, 10).frame(height: 32)
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Sentia.periwinkle, lineWidth: 1))
            }
            Text(show.scenes.isEmpty ? "+ saves the lanes pinned now as a scene; firing it pins them again, on the beat you pick."
                 : "Click to fire (a waiting pad blinks until its beat); right-click to delete. + saves the lanes pinned now.")
                .font(.soraLight(11)).foregroundColor(Sentia.ink2)
        }
        .padding(18)
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Sentia.line, lineWidth: 1))
    }

    private func save() {
        show.saveScene(sceneName)
        sceneName = ""
        naming = false
    }

    // MARK: Hold keys

    private var hold: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionLabel(text: "Hold")
            HStack(spacing: 10) {
                DeskButton(title: "Flash", lit: show.flash, momentary: { show.flash = $0 })
                DeskButton(title: "Strobe", lit: show.strobe, momentary: { show.strobe = $0 })
            }
            Text("Flash: everything white while held. Strobe: every light white on each beat, dark between.")
                .font(.soraLight(11)).foregroundColor(Sentia.ink2)
        }
        .padding(18)
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Sentia.line, lineWidth: 1))
    }
}

// One output on the desk: its name, Auto or what it's pinned to; click for its looks.
struct LaneCard: View {
    @ObservedObject var show: Show
    let lane: DeskLane
    @State private var open = false

    var body: some View {
        let pinned = show.pinLabel(lane)
        Button { open = true } label: {
            VStack(alignment: .leading, spacing: 8) {
                Text(lane.name).font(.sora(13)).lineLimit(1)
                Text(pinned.map { "Pinned · \($0)" } ?? "\(show.autopilot == nil ? "Yours" : "Auto") · \(lane.now)")
                    .font(.sora(11)).lineLimit(1)
                    .foregroundColor(pinned != nil ? Sentia.ink : Sentia.ink2)
                    .padding(.horizontal, 8).frame(height: 20)
                    .background(Capsule().fill(pinned != nil ? Sentia.periwinkle : Sentia.panel))
            }
            .padding(14)
            .frame(width: 170, alignment: .leading)
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(pinned != nil ? Sentia.periwinkle : Sentia.line, lineWidth: pinned != nil ? 1.4 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .popover(isPresented: $open, arrowEdge: .bottom) {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ListRow(title: show.autopilot == nil ? "Your own setting (\(lane.now))" : "Follow the autopilot (\(lane.now))",
                            chosen: pinned == nil) { show.pins[lane.id] = nil; open = false }
                    Rectangle().fill(Sentia.line).frame(height: 1).padding(.vertical, 4)
                    ForEach(lane.options, id: \.value) { o in
                        ListRow(title: o.label, chosen: show.pins[lane.id] == o.value) { show.pins[lane.id] = o.value; open = false }
                    }
                }
                .padding(10)
            }
            .frame(width: 260, height: min(420, CGFloat(lane.options.count) * 34 + 70))
            .background(Sentia.ink)
        }
    }
}

// A scene pad; blinks magenta while it waits for its beat.
struct ScenePad: View {
    let name: String
    let waiting: Bool
    let action: () -> Void
    @State private var blink = false

    var body: some View {
        Button(action: action) {
            Text(name).font(.sora(12.5)).multilineTextAlignment(.center).lineLimit(2)
                .frame(maxWidth: .infinity).frame(height: 56)
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(waiting && blink ? Sentia.magenta : Sentia.line, lineWidth: waiting ? 1.6 : 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onReceive(Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()) { _ in blink = waiting ? !blink : false }
    }
}

// A desk key: magenta while lit (on, or held), as on the hardware.
struct DeskButton: View {
    let title: String
    let lit: Bool
    var action: (() -> Void)? = nil
    var momentary: ((Bool) -> Void)? = nil
    @State private var held = false

    var body: some View {
        let on = lit || held
        Text(title).font(.sora(13.5))
            .frame(maxWidth: .infinity).frame(height: 48)
            .foregroundColor(on ? Sentia.ink : Sentia.inkLight)
            .background(RoundedRectangle(cornerRadius: 12).fill(on ? Sentia.magenta : Color.clear))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(on ? Sentia.magenta : Sentia.line, lineWidth: 1.2))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    guard !held else { return }
                    held = true
                    momentary?(true)
                }
                .onEnded { _ in
                    held = false
                    if let m = momentary { m(false) } else { action?() }
                })
    }
}

// Lights up on each kick and falls away, so the show's beat can be seen at a glance.
struct KickLamp: View {
    var label = "Kick"
    let count: Int
    @State private var lit = 0.0

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(text: label)
            Circle().fill(Sentia.magenta.opacity(0.15 + 0.85 * lit)).frame(width: 18, height: 18)
                .overlay(Circle().stroke(Sentia.line, lineWidth: 1))
        }
        .onChange(of: count) { _ in
            lit = 1
            withAnimation(.easeOut(duration: 0.25)) { lit = 0 }
        }
    }
}

// MARK: - Settings

// What's set once and left: the phone remote and its password, timing, start at login.
struct SettingsPage: View {
    @ObservedObject var show: Show
    @State private var password = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                PageHeader(title: "Settings")
                HStack(alignment: .top, spacing: 56) {
                    VStack(alignment: .leading, spacing: 6) {
                        SectionLabel(text: "Phone remote").padding(.bottom, 6)
                        SentiaToggle(title: show.webOn ? "On the web" : "Off the web (home Wi-Fi only)", on: $show.webOn)
                            .padding(.bottom, 8)
                        Text(show.publicAddress ?? "Not on the web yet").font(.sora(13)).textSelection(.enabled)
                        Text("At home also \(show.webAddress ?? "—")").font(.soraLight(12)).foregroundColor(Sentia.ink2).textSelection(.enabled)
                        Text(show.hasPassword ? "Phones sign in with the password set here." : "Set a password before a phone can sign in.")
                            .font(.soraLight(11.5)).foregroundColor(Sentia.ink2).padding(.top, 10)
                        SecureField(show.hasPassword ? "New password" : "Password (4 characters or more)", text: $password)
                            .textFieldStyle(.plain).font(.sora(13))
                            .padding(.horizontal, 10).frame(height: 32)
                            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Sentia.line, lineWidth: 1))
                            .padding(.top, 8)
                        HStack(spacing: 8) {
                            Chip(title: "Set password", chosen: false) { if show.setPassword(password) { password = "" } }
                            Chip(title: "Sign out every phone", chosen: false) { show.signOutPhones() }
                        }
                        .padding(.top, 8)
                    }
                    .frame(width: 340, alignment: .leading)
                    VStack(alignment: .leading, spacing: 22) {
                        VStack(alignment: .leading, spacing: 4) {
                            SectionLabel(text: "Listening to").padding(.bottom, 6)
                            ListRow(title: "Spotify on this Mac", chosen: show.soundInput == nil) { show.soundInput = nil }
                            ForEach(show.soundInputs) { i in
                                ListRow(title: i.name, chosen: show.soundInput == i.id) { show.soundInput = i.id }
                            }
                            Text("A sound card's input (a mixer, a turntable) is already in the room, so nothing waits for the speakers.")
                                .font(.soraLight(11.5)).foregroundColor(Sentia.ink2).fixedSize(horizontal: false, vertical: true)
                                .padding(.top, 4)
                        }
                        .onAppear { show.refreshInputs() }
                        VStack(alignment: .leading, spacing: 10) {
                            SectionLabel(text: "Timing")
                            SentiaSlider(label: "In time with the speakers", low: .constant(-100), high: $show.trimMs,
                                         bounds: -100...400, range: false, unit: " ms")
                            Text(timingText).font(.soraLight(11.5)).foregroundColor(Sentia.ink2).fixedSize(horizontal: false, vertical: true)
                            SentiaToggle(title: "Every output together", on: Binding(get: { Sync.together }, set: { Sync.together = $0; Sync.settle() }))
                            Text(togetherText).font(.soraLight(11.5)).foregroundColor(Sentia.ink2).fixedSize(horizontal: false, vertical: true)
                        }
                        OSCSettings(osc: show.osc)
                        SentiaToggle(title: "A dim glow when the music stops", on: Binding(get: { show.rig.idleGlow }, set: { show.rig.idleGlow = $0 }))
                        SentiaToggle(title: "Open at login", on: Binding(get: { show.openAtLogin }, set: { show.setOpenAtLogin($0) }))
                    }
                    .frame(width: 420, alignment: .leading)
                }
                .padding(.bottom, 40)
            }
            .padding(.horizontal, 40)
        }
    }

    // What "together" is doing now (read each time the page draws, about once a second).
    private var togetherText: String {
        _ = show.speakerMs  // redrawn with the timing
        let slow = Sync.slowest, ms = { (s: Double) in "\(Int((s * 1000).rounded())) ms" }
        guard Sync.together else { return "Off: each output as fast as it can, so the slower ones land after the faster." }
        if Sync.hitExtra < 0.005 { return "Everything lands with the sound: the slowest, \(slow.name.isEmpty ? "–" : slow.name) (\(ms(slow.seconds))), keeps up." }
        if Sync.beat > 0.25 && Sync.hitExtra > 0.06 {
            let beats = Int((Sync.hitExtra / Sync.beat).rounded())
            return "\(slow.name.capitalized) needs \(ms(slow.seconds)): every hit lands \(beats) beats later, together and in time with the music; the running feeds wait \(ms(Sync.feedExtra))."
        }
        return "\(slow.name.capitalized) needs \(ms(slow.seconds)): everything waits \(ms(Sync.hitExtra)) so it all lands together."
    }

    private var timingText: String {
        let t = show.timing
        var text = "The speakers add \(show.speakerMs) ms; everything is held back to match, plus this. The music reaches the app \(t.captureMs) ms after Spotify plays it; kicks reach the lamp \(t.lampMs) ms after you hear them"
        if show.fixtures.contains(where: { $0.kind == .matter }) { text += ", the bulb \(t.bulbMs) ms" }
        text += "."
        if t.ahead { text += " The kick pattern repeats (\(t.hitPercent)% guessed right): kicks go out ahead." }
        return text
    }
}

// The show as OSC, for Notch: on or off, where to, and how early (Notch and the projector's own lag).
struct OSCSettings: View {
    let osc: OSCOut
    @State private var on = false
    @State private var host = ""
    @State private var port = ""
    @State private var delay = 0
    @State private var projectors: [String] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionLabel(text: "OSC (Notch)")
            SentiaToggle(title: on ? "Sending the show" : "Off", on: Binding(get: { on }, set: { on = $0; osc.enabled = $0 }))
            HStack(spacing: 8) {
                TextField("Notch's address (127.0.0.1)", text: $host, onCommit: { osc.host = host.trimmingCharacters(in: .whitespaces) })
                    .textFieldStyle(.plain).font(.sora(13)).padding(.horizontal, 10).frame(width: 220, height: 30)
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Sentia.line, lineWidth: 1))
                TextField("port", text: $port, onCommit: { if let p = Int(port), (1...65535).contains(p) { osc.port = p } })
                    .textFieldStyle(.plain).font(.sora(13)).padding(.horizontal, 10).frame(width: 80, height: 30)
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Sentia.line, lineWidth: 1))
            }
            SentiaSlider(label: "Sent early, for Notch and the projector", low: .constant(0),
                         high: Binding(get: { delay }, set: { delay = $0; osc.delayMs = $0 }), bounds: 0...300, range: false, unit: " ms")
            Text(projectors.isEmpty ? "No projector laptop heard (TILES Belt finds Show Control by itself)."
                 : "Also sending to the projector at \(projectors.joined(separator: ", ")).")
                .font(.sora(12)).foregroundColor(Sentia.ink2)
                .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in projectors = osc.projectors }
            Text("/sc/lows, /sc/mids, /sc/highs: levels 0-1, 60 a second. /sc/kick, /sc/snare, /sc/hat, /sc/bass: each hit's strength as it's heard. /sc/bpm, /sc/playing, /sc/flash, /sc/blackout, /sc/look, /sc/colour1-3 (r g b 0-1): when they change and every 2 s.")
                .font(.soraLight(11)).foregroundColor(Sentia.ink2).fixedSize(horizontal: false, vertical: true)
        }
        .onAppear { (on, host, port, delay) = (osc.enabled, osc.host, String(osc.port), osc.delayMs) }
    }
}

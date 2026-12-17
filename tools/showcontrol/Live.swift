// Show: what you play with during a set. The music across the top; the keys (Freeze, Impacts,
// Flash, Strobe) and the autopilot's look; a lane per output, each following the autopilot or
// pinned to a look of its own; scenes as pads that fire on the beat. The master, Blackout, House
// lights and the autopilot's mood are on Now.

import SwiftUI

struct LivePage: View {
    @ObservedObject var show: Show
    @State private var naming = false
    @State private var sceneName = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                PageHeader(title: "Show").padding(.bottom, -18)
                music
                HStack(alignment: .top, spacing: 22) {
                    desk.frame(width: 250)
                    autopilot.frame(maxWidth: .infinity)
                }
                lanes
                scenes
            }
            .padding(.horizontal, 40)
            .padding(.bottom, 40)
        }
    }

    // MARK: The music

    private var music: some View {
        HStack(spacing: 28) {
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
        .card()
    }

    private func readout(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            SectionLabel(text: label)
            Text(value).font(.exo(20))
        }
        .frame(width: 84, alignment: .leading)
    }

    // MARK: The keys

    private var desk: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionLabel(text: "Keys")
            HStack(spacing: 10) {
                DeskButton(title: show.freeze ? "Frozen" : "Freeze", lit: show.freeze) { show.freeze.toggle() }
                    .opacity(show.autopilot == nil ? 0.45 : 1)
                    .disabled(show.autopilot == nil)
                DeskButton(title: "Impacts", lit: show.impacts) { show.impacts.toggle() }
            }
            HStack(spacing: 10) {
                DeskButton(title: "Flash", lit: show.flash, momentary: { show.flash = $0 })
                DeskButton(title: "Strobe", lit: show.strobe, momentary: { show.strobe = $0 })
            }
        }
        .card()
    }

    // MARK: The autopilot's look (its mood and colours are on Now)

    private var autopilot: some View {
        VStack(alignment: .leading, spacing: 16) {
            AutopilotLook(show: show, label: show.autopilot.map { "Autopilot · \($0.rawValue.capitalized)" } ?? "Autopilot")
        }
        .card()
    }

    // MARK: Lanes

    private var lanes: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                SectionLabel(text: "Lanes")
                Spacer()
                if !show.pins.isEmpty { Chip(title: "Release all lanes", chosen: false) { show.pins = [:] } }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(show.lanes) { lane in LaneCard(show: show, lane: lane) }
                }
            }
        }
        .card()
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
        }
        .card()
    }

    private func save() {
        show.saveScene(sceneName)
        sceneName = ""
        naming = false
    }
}

// The autopilot's look now (with Next look), its colours and its four sliders: on Show and on Now.
struct AutopilotLook: View {
    @ObservedObject var show: Show
    var label = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    if !label.isEmpty { SectionLabel(text: label) }
                    Text(show.autopilot == nil ? "Off" : show.liveRecipe?.name ?? "Waiting for the music").font(.exo(22))
                }
                Spacer()
                if show.autopilot != nil { Chip(title: "Next look", chosen: false) { show.pilot.next() } }
            }
            if let style = show.autopilot {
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
            }
        }
    }

    private func macro(_ s: Autopilot.Style, _ i: Int) -> Binding<Int> {
        Binding(get: { show.macros[s.rawValue]?[i] ?? 50 },
                set: { v in
                    var four = show.macros[s.rawValue] ?? [50, 50, 50, 50]
                    four[i] = v
                    show.macros[s.rawValue] = four
                })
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
// Setup: what's set once and left. Sound, the phone remote and Pris; the devices' own pages
// (TILES, the hit detector); timing and the rest under Advanced.
struct SettingsPage: View {
    @ObservedObject var show: Show
    @State private var password = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                PageHeader(title: "Setup")
                HStack(alignment: .top, spacing: 48) {
                    VStack(alignment: .leading, spacing: 34) {
                        VStack(alignment: .leading, spacing: 8) {
                            SectionLabel(text: "Phone remote")
                            SentiaToggle(title: "Reach it from anywhere", on: $show.webOn)
                            Text(show.webOn ? show.publicAddress ?? "Not on the web yet" : "Home Wi-Fi: \(show.webAddress ?? "—")")
                                .font(.sora(12.5)).foregroundColor(Sentia.ink2).textSelection(.enabled)
                            SecureField(show.hasPassword ? "New password" : "Password (4 characters or more)", text: $password)
                                .textFieldStyle(.plain).font(.sora(13))
                                .padding(.horizontal, 10).frame(height: 32)
                                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Sentia.line, lineWidth: 1))
                            HStack(spacing: 8) {
                                Chip(title: "Set password", chosen: false) { if show.setPassword(password) { password = "" } }
                                Chip(title: "Sign out every phone", chosen: false) { show.signOutPhones() }
                            }
                        }
                        VStack(alignment: .leading, spacing: 14) {
                            SectionLabel(text: "Advanced")
                            SentiaToggle(title: "Every output together", on: Binding(get: { Sync.together }, set: { Sync.together = $0; Sync.settle() }))
                                .help(togetherText)
                            SentiaToggle(title: "A dim glow when the music stops", on: Binding(get: { show.rig.idleGlow }, set: { show.rig.idleGlow = $0 }))
                            SentiaToggle(title: "Open at login", on: Binding(get: { show.openAtLogin }, set: { show.setOpenAtLogin($0) }))
                            OSCSettings(osc: show.osc).padding(.top, 8)
                        }
                    }
                    .frame(width: 400, alignment: .leading)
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

// Pris's own page.
struct PrisPage: View {
    @ObservedObject var show: Show
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                PageHeader(title: "Pris")
                PrisSettings(pris: show.pris).frame(width: 420, alignment: .leading)
            }
            .padding(.horizontal, 40).padding(.bottom, 40)
        }
    }
}

// Pris on the LMD-9020 and the LED sign: off until switched on; what holds her back; a test.
struct PrisSettings: View {
    @ObservedObject var pris: Pris
    @State private var address = ""
    @State private var refused = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SentiaToggle(title: "Pris can pop in", on: $pris.on)
            SentiaToggle(title: "Guests over: hold her cues", on: $pris.guests)
            SentiaSlider(label: "Quiet from", low: .constant(0), high: $pris.quietFrom, bounds: 0...23, range: false, unit: ":00")
            SentiaSlider(label: "Quiet until", low: .constant(0), high: $pris.quietTo, bounds: 0...23, range: false, unit: ":00")
            SentiaSlider(label: "At least between cues", low: .constant(0), high: $pris.cooldown, bounds: 0...30, range: false, unit: " min")
            HStack(spacing: 8) {
                Chip(title: "Test: PRIS ONLINE", chosen: false) { pris.test() }
                Chip(title: "Dismiss", chosen: pris.current != nil) { pris.dismiss() }
            }
            Text(pris.calendarState).font(.soraLight(11.5)).foregroundColor(Sentia.ink2).fixedSize(horizontal: false, vertical: true)
            // The fast reader: Pris Display's secret iCal address (Google Calendar → Pris Display's
            // settings → Integrate calendar), kept in the keychain, never shown again.
            SecureField(pris.feed.configured ? "Saved. Paste a new one to replace it" : "Pris Display's secret address in iCal format", text: $address)
                .textFieldStyle(.plain).font(.sora(12)).padding(.horizontal, 10).frame(height: 30)
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Sentia.line, lineWidth: 1))
            HStack(spacing: 8) {
                Chip(title: "Save to keychain", chosen: false) { refused = !pris.feed.set(address); if !refused { address = "" } }
                Chip(title: "Paste and save", chosen: false) {  // straight from the clipboard, never shown
                    refused = !pris.feed.set(NSPasteboard.general.string(forType: .string) ?? "")
                }
                if pris.feed.configured { Chip(title: "Forget it", chosen: false) { pris.feed.forget() } }
            }
            Text(refused ? "That isn't a Google Calendar secret iCal address." : pris.feedState)
                .font(.soraLight(11.5)).foregroundColor(Sentia.ink2).fixedSize(horizontal: false, vertical: true)
        }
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
            SentiaToggle(title: "Send the show to Notch", on: Binding(get: { on }, set: { on = $0; osc.enabled = $0 }))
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
        }
        .onAppear { (on, host, port, delay) = (osc.enabled, osc.host, String(osc.port), osc.delayMs) }
    }
}

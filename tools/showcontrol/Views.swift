// The window: a sidebar of places (the room, the show, each device, Pris, Setup), a live strip
// across the top, and the page.

import AppKit
import SwiftUI

struct RootView: View {
    @ObservedObject var show: Show
    var body: some View {
        HStack(spacing: 0) {
            Sidebar(show: show).frame(width: 220)
            Rectangle().fill(Sentia.line).frame(width: 1)
            VStack(spacing: 0) {
                if show.page != .now { LiveStrip(show: show) }
                Group {
                    switch show.page {
                    case .now: NowPage(show: show)
                    case .show: LivePage(show: show)
                    case .lights: LightsPage(show: show)
                    case .lmd, .sign, .mac, .projector: DisplayPage(show: show)
                    case .tiles: TilesPage(show: show)
                    case .pris: PrisPage(show: show)
                    case .setup: SettingsPage(show: show)
                    case .hits: HitsPage(show: show)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .background(Sentia.ink)
        .foregroundColor(Sentia.inkLight)
    }
}

struct Sidebar: View {
    @ObservedObject var show: Show
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Show Control").font(.exo(20))
                Text("by Sentia").font(.soraLight(12)).foregroundColor(Sentia.ink2)
            }
            .padding(.top, 44).padding(.bottom, 26)
            ForEach(Array(show.pages.enumerated()), id: \.offset) { _, group in
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(group, id: \.self) { p in NavRow(show: show, page: p) }
                }
                .padding(.bottom, 14)
            }
            Spacer()
            // What needs you, a click from Now; and Blackout, always in reach.
            let needs = RoomHealth(show: show).items.filter { $0.problem != nil }.count
            Button { show.page = .now } label: {
                HStack(spacing: 8) {
                    Circle().fill(needs > 0 ? Color.orange.opacity(0.85) : Sentia.periwinkle).frame(width: 7, height: 7)
                    Text(needs > 0 ? "\(needs) need\(needs == 1 ? "s" : "") you" : "All good").font(.sora(12)).foregroundColor(Sentia.ink2)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.bottom, 14)
            DeskButton(title: "Blackout", lit: show.blackout) { show.blackout.toggle() }
                .padding(.bottom, 24)
        }
        .padding(.horizontal, 18)
    }
}

// TILES and Hits: opened from Setup, with the way back.
struct SubPage<Content: View>: View {
    @ObservedObject var show: Show
    @ViewBuilder let content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { show.page = .setup } label: {
                Text("‹ Setup").font(.sora(12.5)).foregroundColor(Sentia.ink2).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.leading, 40).padding(.top, 18)
            content()
        }
    }
}

// A place in the sidebar: its icon, its name, and a dot for how it is (orange: it needs you).
struct NavRow: View {
    @ObservedObject var show: Show
    let page: Show.Page

    static let icons: [Show.Page: String] = [
        .now: "circle.circle", .show: "slider.horizontal.3", .lights: "lightbulb", .lmd: "tv", .sign: "rectangle.portrait",
        .projector: "video", .mac: "laptopcomputer", .tiles: "square.grid.3x3", .pris: "sparkles", .setup: "gearshape", .hits: "waveform",
    ]

    // nil: no dot; true: fine; false: needs you.
    private var state: Bool? {
        switch page {
        case .lights:
            let needs = show.fixtures.contains { $0.held || !$0.settings.on } || !show.missingLights.isEmpty
            return show.fixtures.isEmpty && show.missingLights.isEmpty ? nil : !needs
        case .lmd: return show.displayHeard
        case .sign:
            let p = show.panel.panel
            guard p.wanted != nil || p.viaBridge else { return nil }
            return p.viaBridge ? p.bridge.linked : p.bleConnected
        case .projector: return show.osc.belts.isEmpty && show.osc.others.isEmpty ? nil : true
        case .mac: return show.screenOpen ? true : nil
        case .tiles: return show.tilesName == nil ? nil : true
        case .pris: return show.pris.on ? true : nil
        default: return nil
        }
    }

    var body: some View {
        let here = show.page == page
        Button { show.page = page } label: {
            HStack(spacing: 10) {
                Image(systemName: Self.icons[page] ?? "circle").font(.system(size: 13, weight: .light)).frame(width: 18)
                Text(page.rawValue).font(.sora(13))
                Spacer()
                if let s = state { Circle().fill(s ? Sentia.periwinkle : Color.orange.opacity(0.85)).frame(width: 6, height: 6) }
            }
            .foregroundColor(here ? Sentia.inkLight : Sentia.ink2)
            .padding(.horizontal, 10).frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 9).fill(here ? Sentia.panel : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// Across the top of every page but Now: the song, the tempo, and the level, lit magenta on each kick.
struct LiveStrip: View {
    @ObservedObject var show: Show
    @State private var kick = 0.0

    var body: some View {
        HStack(spacing: 16) {
            Text(show.title.isEmpty ? show.status : show.artist.isEmpty ? show.title : "\(show.title) · \(show.artist)")
                .font(.sora(12.5)).foregroundColor(Sentia.ink2).lineLimit(1)
            Spacer()
            if show.timing.period > 0.25 {
                Text("\(Int((60 / show.timing.period).rounded())) BPM").font(.sora(12)).foregroundColor(Sentia.ink2)
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Sentia.line).frame(height: 4)
                    Capsule().fill(kick > 0.05 ? Sentia.magenta.opacity(0.4 + 0.6 * kick) : Sentia.periwinkle)
                        .frame(width: g.size.width * min(1, show.timing.energy * 1.4), height: 4)
                }
                .frame(maxHeight: .infinity)
            }
            .frame(width: 140, height: 12)
        }
        .padding(.horizontal, 40)
        .frame(height: 44)
        .overlay(Rectangle().fill(Sentia.line).frame(height: 1), alignment: .bottom)
        .onChange(of: show.kicks) { _ in
            kick = 1
            withAnimation(.easeOut(duration: 0.3)) { kick = 0 }
        }
    }
}

struct PageHeader: View {
    let title: String
    var body: some View {
        Text(title).font(.exo(28)).padding(.top, 28).padding(.bottom, 24)
    }
}

// MARK: - Screens

// One screen's page (the LMD-9020, the LED sign, this Mac, the projector), chosen in the sidebar.
struct DisplayPage: View {
    @ObservedObject var show: Show
    @ObservedObject var panel: PanelShow
    init(show: Show) {
        self.show = show
        panel = show.panel
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                PageHeader(title: show.page.rawValue)
                let belts = show.osc.belts, others = show.osc.others
                if show.screenTab == .projector && belts.count + others.count > 1 {
                    let own = show.projectorChosen.flatMap { k in others.first { $0.ip == k } }
                    HStack(spacing: 12) {
                        if !belts.isEmpty {
                            ScreenCard(name: belts.count > 1 ? "TILES Belt · \(belts.count)" : "TILES Belt", on: true, line: belts.first?.state.lookName ?? "",
                                       chosen: own == nil) { show.projectorChosen = nil }
                        }
                        ForEach(others, id: \.ip) { o in
                            ScreenCard(name: o.state.shortName, on: true, line: o.state.lookName, chosen: own?.ip == o.ip) { show.projectorChosen = o.ip }
                        }
                    }
                    .padding(.bottom, 28)
                }
                switch show.screenTab {
                case .lmd: lmd
                case .panel: PanelPage(panel: panel)
                case .mac: screen
                case .projector: ProjectorPage(osc: show.osc, only: show.projectorChosen, autopilotLook: show.projectorLook)
                }
                Color.clear.frame(height: 40)
            }
            .padding(.horizontal, 40)
        }
    }

    private var lmd: some View {
        HStack(alignment: .top, spacing: 40) {
            VStack(alignment: .leading, spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14).fill(Color.black)
                    if let image = show.preview {
                        Image(nsImage: image).resizable().interpolation(.medium)
                    }
                }
                .frame(width: 512, height: 384)
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(Sentia.line, lineWidth: 1))
                Text(displayLine).font(.soraLight(12)).foregroundColor(Sentia.ink2)
                    .frame(width: 512, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                if show.needsPermission {
                    Text("Allow Show Control under Privacy & Security → Screen & System Audio Recording.")
                        .font(.sora(12)).foregroundColor(Sentia.inkLight)
                }
            }
            VStack(alignment: .leading, spacing: 28) {
                VStack(alignment: .leading, spacing: 4) {
                    SectionLabel(text: "Visualizer").padding(.bottom, 6)
                    ForEach(["Shuffle"] + styles + ["Off"], id: \.self) { s in
                        ListRow(title: s, chosen: show.styleName == s) { show.styleName = s }
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    SectionLabel(text: "In the cover's place").padding(.bottom, 6)
                    SentiaToggle(title: "Always the album art", on: $show.alwaysArt).padding(.bottom, 8)
                    ForEach(Array(["The album art", "1113, spinning", "A wire globe", "The Sentia E"].enumerated()), id: \.offset) { i, s in
                        ListRow(title: s, chosen: show.alwaysArt ? i == 0 : show.lmdCover == i) { show.lmdCover = i }
                    }
                    .opacity(show.alwaysArt ? 0.45 : 1)
                    .disabled(show.alwaysArt)
                }
                VStack(alignment: .leading, spacing: 4) {
                    SectionLabel(text: "Colours").padding(.bottom, 6)
                    ForEach(Array(schemes.enumerated()), id: \.offset) { i, s in
                        ListRow(title: s, chosen: show.schemeName == s, trailing: { SchemeDots(index: i) }) { show.schemeName = s }
                    }
                }
            }
            .frame(width: 260)
        }
    }
}

// What the panel would show: a loop's frames stepped at its pace, turned inside out by Flash;
// `still` shows one picture (the bars); `scroll` runs a long one along it, up when standing.
struct Playing: View {
    let frames: [NSImage]
    let px: CGFloat
    @ObservedObject var live: PanelLive
    var bars = false  // the live bars instead of the frames
    var once = false  // play through once and hold the last frame
    var scroll: NSImage? = nil
    var standing = true
    var pace = 0.5

    var body: some View {
        let still = bars ? live.bars : nil
        let first = frames.first ?? still
        let size = first?.size ?? NSSize(width: 20, height: 112)
        ZStack {
            Color.black
            if let scroll {
                TimelineView(.animation) { ctx in
                    let long = standing ? scroll.size.height : scroll.size.width, shortSide = standing ? size.height : size.width
                    let run = (long + shortSide) * px, speed = (12 + 30 * pace) * px
                    let at = shortSide * px - CGFloat(ctx.date.timeIntervalSinceReferenceDate * speed).truncatingRemainder(dividingBy: run)
                    lit(Image(nsImage: scroll).resizable().interpolation(.none))
                        .frame(width: scroll.size.width * px, height: scroll.size.height * px)
                        .offset(x: standing ? 0 : at, y: standing ? at : 0)
                        .frame(width: size.width * px, height: size.height * px, alignment: .topLeading)
                }
            } else if let picture = still ?? (frames.isEmpty ? nil : frames[once ? min(max(0, live.frame - live.start), frames.count - 1) : live.frame % frames.count]) {
                lit(Image(nsImage: picture).resizable().interpolation(.none))
            }
        }
        .frame(width: size.width * px, height: size.height * px)
        .clipped()
    }

    @ViewBuilder private func lit(_ image: Image) -> some View {
        Group { if live.inverted { image.colorInvert() } else { image } }
            .opacity(pow(max(0, min(1, live.level)), 0.7))  // LEDs look brighter than their duty
    }
}

// A loop held still at a telling frame (a third of the way in), for picking: only the main
// preview plays.
struct Miniature: View {
    let frames: [NSImage]
    let px: CGFloat
    var body: some View {
        let size = frames.first?.size ?? NSSize(width: 20, height: 112)
        ZStack {
            Color.black
            if !frames.isEmpty { Image(nsImage: frames[frames.count / 3]).resizable().interpolation(.none) }
        }
        .frame(width: size.width * px, height: size.height * px)
    }
}

struct ScreenCard: View {
    let name: String
    let on: Bool
    let line: String
    let chosen: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(name).font(.sora(13)).lineLimit(1)
                    Spacer()
                    Circle().fill(on ? Sentia.periwinkle : Sentia.line).frame(width: 6, height: 6)
                }
                Text(line).font(.soraLight(11)).foregroundColor(Sentia.ink2).lineLimit(1)
            }
            .padding(14)
            .frame(width: 200)
            .background(RoundedRectangle(cornerRadius: 16).fill(chosen ? Sentia.panel : Color.clear))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(chosen ? Sentia.periwinkle : Sentia.line, lineWidth: chosen ? 1.2 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// The LED panel: finding it, what it shows, and a bench for its first days (the log, a test
// picture, raw commands).
struct PanelPage: View {
    @ObservedObject var panel: PanelShow
    @State private var raw = ""

    static let contentNames: [PanelShow.Content: String] = [
        .title: "Song", .neon: "Neon", .plasma: "Plasma", .rise: "Rise", .number: "1113",
        .drip: "Drip", .sweep: "Sweep", .tunnel: "Tunnel", .fire: "Fire", .helix: "Helix", .warp: "Warp", .ripple: "Ripple", .checker: "Checker",
        .elevator: "Elevator", .lightning: "Lightning",
        .bars: "Bars", .text: "Text", .off: "Off",
    ]
    static let contentNotes: [PanelShow.Content: String] = [
        .title: "The song and artist running along the panel in the cover's colour.",
        .neon: "A neon sign in the rain, a new word with each song; a letter flickers out now and then.",
        .plasma: "The old consoles' plasma in the cover's colours.",
        .rise: "Motes of light rising through a low blue haze.",
        .number: "1113 up the panel: drawn in by a scan line, a band of colour running through it, a glitch, then lit.",
        .drip: "Streams falling down the panel, a white head and a fading tail.",
        .sweep: "A bar of light sweeping up and down, its trail behind it.",
        .tunnel: "Rings rushing out of the middle.",
        .fire: "Fire licking up from the bottom, in fire's own colours.",
        .helix: "Two strands twisting up the panel, rungs between them.",
        .warp: "Stars streaking out from the middle, both ways.",
        .ripple: "Rings spreading from two drops, brighter where they cross.",
        .checker: "A checkerboard rolling along the panel and swaying.",
        .elevator: "A lit car riding up its shaft, floors streaming past, its display counting 10 to 13.",
        .lightning: "A bolt crawling down and branching, the sky flashing, the bolt fading back into the clouds.",
        .bars: "A car stereo's display from about 2000: segmented columns, peaks that hang and drop, the BPM on top.",
        .text: "Your own words running along it.",
        .off: "Dark.",
    ]
    static let idleNames: [PanelShow.IdlePage: String] = [
        .clock: "the time", .soon: "rain on its way", .next: "the time to your next event", .meal: "a meal", .date: "the date", .sky: "the sky", .highLow: "the high and low", .rain: "the rain chance",
        .sun: "sunrise or sunset", .moon: "the moon", .air: "air and UV", .last: "the last song", .event: "your next event's name", .countdown: "your countdown",
    ]
    static let still: [PanelShow.Content] = [.bars, .text, .off]

    @State private var more = false

    var body: some View {
        VStack(alignment: .leading, spacing: 34) {
            HStack(alignment: .top, spacing: 40) {
                drawing
                VStack(alignment: .leading, spacing: 30) {
                    header
                    content
                    Button { withAnimation(.easeOut(duration: 0.15)) { more.toggle() } } label: {
                        HStack(spacing: 6) {
                            Image(systemName: more ? "chevron.down" : "chevron.right").font(.system(size: 10, weight: .light))
                            Text(more ? "Less" : "More").font(.sora(12.5))
                        }
                        .foregroundColor(Sentia.ink2).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if more {
                        extra
                        bench
                    }
                }
                .frame(maxWidth: 520, alignment: .leading)
            }
            loops
        }
    }

    // Every loop in this song's colours, held still: click one to put it on the panel.
    private var loops: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                SectionLabel(text: "Loops")
                Chip(title: "Shuffle", chosen: panel.shuffle) { panel.shuffle.toggle() }
                if let a = panel.autopilot {
                    Text("The autopilot has the panel: \(Self.contentNames[a] ?? "").").font(.soraLight(11)).foregroundColor(Sentia.ink2)
                } else if panel.shuffle {
                }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(PanelShow.loops, id: \.self) { c in
                        Button { panel.content = c; panel.shuffle = false } label: {
                            VStack(spacing: 8) {
                                Miniature(frames: panel.gallery[c] ?? [], px: 2)
                                    .padding(6)
                                    .background(RoundedRectangle(cornerRadius: 10).fill(panel.showing == c ? Sentia.panel : Color.black.opacity(0.35)))
                                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(panel.showing == c ? Sentia.periwinkle : Sentia.line, lineWidth: panel.showing == c ? 1.4 : 1))
                                Text(Self.contentNames[c] ?? "").font(.sora(11.5)).foregroundColor(panel.showing == c ? Sentia.inkLight : Sentia.ink2)
                            }
                        }.buttonStyle(.plain)
                    }
                }
            }
        }
    }

    // What's on the panel as it stands, 4 points a pixel, a loop playing.
    private var drawing: some View {
        Playing(frames: panel.shown, px: 4, live: panel.live, bars: panel.showing == .bars, once: panel.onPanel.map { PanelShow.once.contains($0) } ?? false,
                scroll: panel.scroll, standing: panel.standing, pace: panel.pace)
            .padding(14)
        .background(RoundedRectangle(cornerRadius: 18).fill(Color.black.opacity(0.35)))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Sentia.line, lineWidth: 1))
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 16) {
                Text(panel.state).font(.soraLight(12)).foregroundColor(Sentia.ink2)
                Spacer()
                if panel.panel.wanted != nil { Chip(title: "Forget", chosen: false) { panel.forget() } }
                else { Chip(title: "Find the sign", chosen: false) { panel.find() } }
            }
            if panel.panel.wanted == nil {
                if panel.found.isEmpty {
                    Text("Turn the sign on near this Mac and press Find. Close the CoolLED app on the phone first.")
                        .font(.soraLight(12)).foregroundColor(Sentia.ink2).fixedSize(horizontal: false, vertical: true)
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(panel.found, id: \.id) { f in
                            ListRow(title: f.name, chosen: false, trailing: {
                                Text(f.width > 0 ? "\(f.width) × \(f.height) · \(f.rssi) dBm" : "\(f.rssi) dBm")
                                    .font(.soraLight(11)).foregroundColor(Sentia.ink2)
                            }) { panel.use(f.id) }
                        }
                    }
                }
            }
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 26) {
            VStack(alignment: .leading, spacing: 12) {
                SectionLabel(text: "Shows")
                HStack(spacing: 8) {
                    ForEach(Self.still, id: \.self) { c in
                        Chip(title: Self.contentNames[c] ?? "", chosen: panel.showing == c) { panel.content = c; panel.shuffle = false }
                    }
                }
                if panel.content == .text {
                    HStack(spacing: 8) {
                        TextField("Words for the panel", text: $panel.text, onCommit: panel.sendText)
                            .textFieldStyle(.plain).font(.sora(13))
                            .padding(.horizontal, 10).frame(height: 32)
                            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Sentia.line, lineWidth: 1))
                        Chip(title: "Send", chosen: false) { panel.sendText() }
                    }
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 16) {
                    SentiaToggle(title: "Own colours", on: $panel.own)
                    if panel.own { Swatches(colours: $panel.ownColours) }
                }
            }
            SentiaSlider(label: "Brightness", low: .constant(0), high: $panel.brightness, bounds: 0...100, range: false, unit: "%")
        }
    }

    // Set once: how it moves with the music, how it stands, what it rests on.
    private var extra: some View {
        VStack(alignment: .leading, spacing: 26) {
            SentiaSlider(label: "Kick", low: .constant(0), high: $panel.kickDepth, bounds: 0...100, range: false, unit: "%")
                .help("How far the panel dips between kicks; each kick brings it back to full.")
            SentiaSlider(label: "Speed", low: .constant(0), high: $panel.speed, bounds: 0...100, range: false, unit: "%")
            SentiaToggle(title: "Loops follow the tempo", on: $panel.followTempo)
            HStack(spacing: 22) {
                SentiaToggle(title: "Standing", on: $panel.standing)
                if panel.standing { SentiaToggle(title: "Upright letters", on: $panel.upright) }
                SentiaToggle(title: "Turn round", on: $panel.flipped)
            }
            VStack(alignment: .leading, spacing: 8) {
                SentiaToggle(title: "Weather and time when nothing plays", on: $panel.idleInfo)
                    .help(panel.idle ? (panel.idleLoop.map { "Nothing playing: \(Self.contentNames[$0] ?? "") takes its turn, then the pages again." }
                                   ?? "Nothing playing: showing \(Self.idleNames[panel.idlePage] ?? "")\(panel.weather.map { ", Atlanta \($0.temp)°" } ?? "").")
                     : "After 20 s of quiet, by turns: the time and temperature, a meal (milk, ramen or martinis by the hour), the date, the sky, the high and low, rain, sunrise or sunset, the moon, air and UV, your next event, your countdown; then a loop for a minute.")
                HStack(spacing: 10) {
                    Text("Countdown").font(.sora(12)).foregroundColor(Sentia.ink2)
                    DatePicker("", selection: Binding(get: { panel.countdownDate ?? Date().addingTimeInterval(7 * 86_400) },
                                                      set: { panel.countdownDate = $0 }), displayedComponents: .date)
                        .labelsHidden().frame(width: 120)
                    TextField("to what (a show, a trip)", text: $panel.countdownLabel)
                        .textFieldStyle(.plain).font(.sora(13))
                        .padding(.horizontal, 10).frame(height: 30)
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Sentia.line, lineWidth: 1))
                    if panel.countdownDate != nil { Chip(title: "Clear", chosen: false) { panel.countdownDate = nil; panel.countdownLabel = "" } }
                }
            }
        }
    }

    private var bench: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionLabel(text: "Bench")
            HStack(spacing: 8) {
                Chip(title: "Test picture", chosen: false) { panel.test() }
                TextField("Command bytes, e.g. 08 ff", text: $raw, onCommit: { panel.sendRaw(raw) })
                    .textFieldStyle(.plain).font(.sora(13))
                    .padding(.horizontal, 10).frame(height: 32)
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Sentia.line, lineWidth: 1))
                Chip(title: "Send", chosen: false) { panel.sendRaw(raw) }
            }
            if panel.panel.ux {
                SentiaToggle(title: "Pack pictures (faster; turn off if the panel shows garbage)", on: $panel.pack)
                SentiaToggle(title: "Fast sending (turn off if frames tear or drop)", on: $panel.fast)
            }
            ForEach(Array(panel.lines.enumerated()), id: \.offset) { _, l in
                Text(l).font(.soraLight(10.5)).foregroundColor(Sentia.ink2).lineLimit(1).truncationMode(.middle)
            }
        }
    }
}

extension DisplayPage {
    static let screenScenes = [("auto", "Auto"), ("sea", "Sea"), ("towers", "Towers"), ("tunnel", "Tunnel"), ("crystal", "Crystal"),
                               ("field", "Dither"), ("grid", "Grid"), ("voxel", "Voxel"), ("roto", "Roto"), ("raster", "Raster")]

    // The visualizer on this Mac's own screen.
    var screen: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionLabel(text: "This Mac's screen")
            HStack(spacing: 8) {
                Chip(title: show.screenOpen ? "Close" : "Full screen", chosen: show.screenOpen) { show.toggleScreen() }
                Chip(title: "240p", chosen: show.screenRes == 240) { show.screenRes = 240 }
                Chip(title: "480p", chosen: show.screenRes == 480) { show.screenRes = 480 }
                Chip(title: "Native", chosen: show.screenRes == 0) { show.screenRes = 0 }
                Chip(title: "Title", chosen: show.screenCaption) { show.screenCaption.toggle() }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 5), alignment: .leading, spacing: 8) {
                ForEach(Self.screenScenes, id: \.0) { k, name in
                    Chip(title: name, chosen: show.screenScene == k) { show.screenScene = k }
                }
            }
        }
        .frame(width: 512, alignment: .leading)
    }

    // The display announces itself every 2 s; not hearing it means it's off or off the network, or
    // macOS is keeping the app off the network.
    var displayLine: String {
        guard let ip = show.displayAddress else {
            return "Looking for the display… If it's on and on the Wi-Fi, allow Show Control under System Settings → Privacy & Security → Local Network."
        }
        if show.displayHeard { return "LMD-9020 at \(ip)" }
        return "Not hearing the LMD-9020 (last at \(ip); still sending there). Check it's on, or allow Show Control under System Settings → Privacy & Security → Local Network."
    }
}

struct SchemeDots: View {
    let index: Int
    var body: some View {
        HStack(spacing: 4) {
            if index == 0 {
                Text("from the cover").font(.soraLight(10.5)).foregroundColor(Sentia.ink2)
            } else {
                ForEach(Array(schemeLampColours[index - 1].enumerated()), id: \.offset) { _, c in
                    Circle().fill(c.color).frame(width: 9, height: 9)
                }
            }
        }
    }
}

// MARK: - Lights

// Every light on its own: pick one, then its switch, brightness, kick and its own look. Presets
// are looks saved to reuse: one click copies a preset into the open light.
struct LightsPage: View {
    @ObservedObject var show: Show
    @State private var more = false  // spots, size and direction
    @State private var removing: String?  // a light waiting on "Remove it?"

    private func bind<T>(_ kp: WritableKeyPath<LampLook, T>) -> Binding<T> {
        Binding(get: { show.look[keyPath: kp] }, set: { var l = show.look; l[keyPath: kp] = $0; show.look = l })
    }
    private func setting(_ kp: WritableKeyPath<FixtureSettings, Int>) -> Binding<Int> {
        Binding(get: { show.light?.settings[keyPath: kp] ?? 0 },
                set: { v in if let id = show.light?.id { show.update(id) { $0.settings[keyPath: kp] = v } } })
    }

    static let movementNames: [LampLook.Movement: String] = [
        .flow: "Flow", .twinkle: "Twinkle", .flexing: "Flexing", .stacking: "Stacking",
        .strike: "Strike", .gradient: "Gradient", .chase: "Chase", .pulse: "Pulse",
        .progress: "Progress", .wobble: "Wobble",
    ]
    static let sourceNames: [LampLook.Source: String] = [.own: "These colours", .cover: "Cover", .scheme: "Display colours"]
    static let directionNames: [LampLook.Direction: String] = [
        .up: "Up", .down: "Down", .inward: "Inward", .outward: "Outward", .random: "Random",
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .lastTextBaseline) {
                    PageHeader(title: "Lights")
                    Spacer()
                    AddGoveeButton(show: show)
                    AddDMXButton(show: show)
                }
                // Every light: the ones here, the ones set up but not answering, and TILES' pads.
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 196), spacing: 12)], alignment: .leading, spacing: 12) {
                    ForEach(show.fixtures) { f in LightTab(show: show, fixture: f, chosen: f.id == show.light?.id) }
                    ForEach(show.missingLights, id: \.self) { id in
                        LightCard(name: show.lightName(id), line: "Not on the Wi-Fi", away: true, remove: { removing = id }) {}
                    }
                    LightCard(name: "TILES pads", line: show.tilesName == nil ? "Not plugged in" : show.tiles.on ? "With the show" : "Their own lights",
                              away: show.tilesName == nil) { show.page = .tiles }
                }
                .padding(.bottom, 32)
                if show.fixtures.isEmpty {
                    Text("Looking for lights…").font(.soraLight(12)).foregroundColor(Sentia.ink2)
                } else if let f = show.light {
                    panel(f)
                }
                Color.clear.frame(height: 40)
            }
            .padding(.horizontal, 40)
        }
        .alert("Remove \(removing.map(show.lightName) ?? "this light")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button("Remove", role: .destructive) { if let id = removing { show.removeLight(id) }; removing = nil }
            Button("Cancel", role: .cancel) { removing = nil }
        } message: {
            Text(removing?.hasPrefix("dmx:") == true ? "Its settings go with it." : "The show lets go of it and forgets it. You can add it back from Add a light.")
        }
    }

    @ViewBuilder private func panel(_ f: Fixture) -> some View {
        HStack(alignment: .top, spacing: 40) {
            if f.kind == .govee { LampDrawing(segments: show.previewSegments) } else { BulbDrawing(colour: show.previewSegments.first ?? .black) }
            VStack(alignment: .leading, spacing: 30) {
                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(show.lightName(f.id)).font(.sora(16))
                        Text(f.kind == .govee ? "\(f.segments) segments" : f.kind == .dmx ? "DMX light" : "Matter bulb")
                            .font(.soraLight(11)).foregroundColor(Sentia.ink2)
                    }
                    Spacer()
                    if f.kind == .dmx {
                        Chip(title: "Remove", chosen: false) { removing = f.id }
                        SentiaToggle(title: "", on: Binding(get: { f.settings.on }, set: { v in show.update(f.id) { $0.settings.on = v } }))
                    } else if f.held {
                        Chip(title: "Take back", chosen: false) { show.takeBack(f.id) }
                        Chip(title: "Remove", chosen: false) { removing = f.id }
                    } else {
                        Chip(title: "Hand to Alexa", chosen: false) { show.hold(f.id) }
                        Chip(title: "Remove", chosen: false) { removing = f.id }
                        SentiaToggle(title: "", on: Binding(get: { f.settings.on }, set: { v in show.update(f.id) { $0.settings.on = v } }))
                    }
                }
                if f.held {
                    Text("Alexa has it.").font(.soraLight(12.5)).foregroundColor(Sentia.ink2)
                } else {
                    if f.kind == .matter { bulbStyle(f) }
                    if f.kind == .dmx { DMXSettings(show: show, id: f.id) }
                    if f.settings.mirror == nil { BandChoice(show: show, f: f) }
                    if f.kind != .matter {
                        let leaders = show.fixtures.filter { $0.id != f.id && $0.kind != .matter && $0.settings.mirror == nil }
                        if !leaders.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                SectionLabel(text: "Family")
                                HStack(spacing: 8) {
                                    Chip(title: "On its own", chosen: f.settings.mirror == nil) { show.update(f.id) { $0.settings.mirror = nil } }
                                    ForEach(leaders) { l in
                                        Chip(title: show.lightName(l.id), chosen: f.settings.mirror == l.id) { show.update(f.id) { $0.settings.mirror = l.id } }
                                    }
                                }
                                if let m = f.settings.mirror, let l = show.fixtures.first(where: { $0.id == m }) {
                                    Text("Follows \(show.lightName(l.id)); only its brightness is its own.")
                                        .font(.soraLight(11)).foregroundColor(Sentia.ink2).fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                    }
                    VStack(alignment: .leading, spacing: 26) {
                        SentiaSlider(label: "Brightness", low: .constant(0), high: setting(\.brightness), bounds: 0...100, range: false, unit: "%")
                        if show.main(of: f) == nil, f.kind != .matter || f.settings.bulbStyle != .wash && f.settings.bulbStyle != .drift {
                            SentiaSlider(label: "Kick", low: .constant(0), high: setting(\.kick), bounds: 0...150, range: false, unit: "%")
                        }
                    }
                    if show.main(of: f) == nil { lookControls(f) }
                }
            }
            .frame(maxWidth: 520)
            if show.main(of: f) == nil && !f.held { presets(f).frame(width: 230) }
        }
    }

    static let bulbStyles: [(BulbStyle, String, String)] = [
        (.strobe, "Strobe", "A hard flash on each kick, straight off between them. Best on sparse beats."),
        (.pulse, "Pulse", "Up on each kick, fading back down through the beat: the bulb's slow fade as the shape."),
        (.wash, "Wash", "No kicks: brightness with the music's energy, colour along the look's colours with how bright or bassy it sounds, in long fades."),
        (.drift, "Drift", "No kicks: one colour sliding slowly into the next (warm hues unless the look has its own), kept low and cozy."),
    ]

    private func bulbStyle(_ f: Fixture) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionLabel(text: "Style")
            HStack(spacing: 8) {
                ForEach(Self.bulbStyles, id: \.0) { s in
                    Chip(title: s.1, chosen: f.settings.bulbStyle == s.0) { show.update(f.id) { $0.settings.bulb = s.0 } }
                }
            }
        }
    }

    @ViewBuilder private func lookControls(_ f: Fixture) -> some View {
        let strip = f.kind == .govee
        if strip {
            VStack(alignment: .leading, spacing: 12) {
                SectionLabel(text: "Movement")
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(118), spacing: 8), count: 4), alignment: .leading, spacing: 8) {
                    ForEach(LampLook.Movement.allCases, id: \.self) { m in
                        Chip(title: Self.movementNames[m]!, chosen: show.look.movement == m, width: 118) { bind(\.movement).wrappedValue = m }
                    }
                }
            }
        }
        VStack(alignment: .leading, spacing: 12) {
            SectionLabel(text: "Colours")
            HStack(spacing: 8) {
                ForEach(LampLook.Source.allCases, id: \.self) { s in
                    Chip(title: Self.sourceNames[s]!, chosen: show.look.source == s) { bind(\.source).wrappedValue = s }
                }
            }
            Swatches(colours: bind(\.colours)) { if show.look.source != .own { bind(\.source).wrappedValue = .own } }
                .opacity(show.look.source == .own ? 1 : 0.55)
            HStack(spacing: 8) {
                Chip(title: "In order", chosen: !show.look.random) { bind(\.random).wrappedValue = false }
                Chip(title: "Random", chosen: show.look.random) { bind(\.random).wrappedValue = true }
            }
            HStack(spacing: 8) {
                Chip(title: "With the beat", chosen: !show.look.bySong) { bind(\.followsSong).wrappedValue = false }
                Chip(title: "With the song", chosen: show.look.bySong) { bind(\.followsSong).wrappedValue = true }
            }
            if show.look.bySong {
            }
        }
        VStack(alignment: .leading, spacing: 26) {
            if strip && more {
                SentiaSlider(label: "Spots", low: bind(\.spotsLow), high: bind(\.spotsHigh), bounds: 1...8, range: true)
                SentiaSlider(label: "Size", low: bind(\.sizeLow), high: bind(\.sizeHigh), bounds: 1...10, range: true)
            }
            SentiaSlider(label: strip ? "Speed" : "Colour changes", low: .constant(1), high: bind(\.speed), bounds: 1...5, range: false)
            SentiaSlider(label: "Rhythm", low: bind(\.rhythmLow), high: bind(\.rhythmHigh), bounds: 0...100, range: true, unit: "%")
        }
        if strip {
            Button { withAnimation(.easeOut(duration: 0.15)) { more.toggle() } } label: {
                HStack(spacing: 6) {
                    Image(systemName: more ? "chevron.down" : "chevron.right").font(.system(size: 10, weight: .light))
                    Text(more ? "Less" : "More: spots, size, direction").font(.sora(12))
                }
                .foregroundColor(Sentia.ink2)
            }
            .buttonStyle(.plain)
        }
        if strip && more {
            VStack(alignment: .leading, spacing: 12) {
                SectionLabel(text: "Direction")
                HStack(spacing: 8) {
                    ForEach(LampLook.Direction.allCases, id: \.self) { d in
                        Chip(title: Self.directionNames[d]!, chosen: show.look.direction == d) { bind(\.direction).wrappedValue = d }
                    }
                }
            }
        }
    }

    private func presets(_ f: Fixture) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            SectionLabel(text: "Presets").padding(.bottom, 6)
            let current = show.preset(of: f.settings.look)
            ForEach(show.looks) { l in
                ListRow(title: l.name, chosen: l.id == current, trailing: {
                    if show.looks.count > 1 {
                        Button { show.deletePreset(l.id) } label: {
                            Image(systemName: "xmark").font(.system(size: 10, weight: .light)).foregroundColor(Sentia.ink2)
                        }.buttonStyle(.plain)
                    }
                }) { show.loadPreset(l.id) }
            }
            TextField("Look name", text: bind(\.name))
                .textFieldStyle(.plain).font(.sora(13))
                .padding(.horizontal, 10).frame(height: 32)
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Sentia.line, lineWidth: 1))
                .padding(.top, 14)
            Chip(title: "Save as a preset", chosen: false) { show.savePreset() }.padding(.top, 8)
            Chip(title: "Same on every light", chosen: false) { show.sameOnAll() }.padding(.top, 8)
        }
    }
}

// A light in the row at the top: its name, its colours now, and whether it's in the show.
// What a light follows: the band that flashes it (punch) and the bands that add sparkle; Auto
// leaves it to the autopilot (or the usual).
struct BandChoice: View {
    @ObservedObject var show: Show
    let f: Fixture
    private static let names: [(Analyzer.Band, String)] = [(.lows, "Lows"), (.mids, "Mids"), (.highs, "Highs")]

    var body: some View {
        let (autoPunch, autoSparkle) = show.autoBands
        let auto = "Auto (\(autoPunch.map { $0.rawValue.capitalized } ?? "none") · \(autoSparkle.isEmpty ? "no" : Self.names.filter { autoSparkle.contains($0.0) }.map(\.1).joined(separator: " + ")) sparkle)"
        VStack(alignment: .leading, spacing: 10) {
            SectionLabel(text: "Reacts to")
            HStack(spacing: 8) {
                Text("Punch").font(.sora(12)).foregroundColor(Sentia.ink2).frame(width: 56, alignment: .leading)
                Chip(title: "Auto", chosen: f.settings.punch == nil) { show.update(f.id) { $0.settings.punch = nil } }
                ForEach(Self.names, id: \.1) { b, n in
                    Chip(title: n, chosen: f.settings.punch == b.rawValue) { show.update(f.id) { $0.settings.punch = b.rawValue } }
                }
                Chip(title: "None", chosen: f.settings.punch == "none") { show.update(f.id) { $0.settings.punch = "none" } }
            }
            HStack(spacing: 8) {
                Text("Sparkle").font(.sora(12)).foregroundColor(Sentia.ink2).frame(width: 56, alignment: .leading)
                Chip(title: "Auto", chosen: f.settings.sparkle == nil) { show.update(f.id) { $0.settings.sparkle = nil } }
                ForEach(Self.names, id: \.1) { b, n in
                    let on = f.settings.sparkle?.contains(b.rawValue) ?? false
                    Chip(title: n, chosen: on) {
                        show.update(f.id) { x in
                            var set = Set(x.settings.sparkle ?? [])
                            if on { set.remove(b.rawValue) } else { set.insert(b.rawValue) }
                            x.settings.sparkle = Self.names.map(\.0.rawValue).filter(set.contains)
                        }
                    }
                }
            }
            Text(f.settings.punch == nil && f.settings.sparkle == nil ? auto : "Its own choice; Auto would be \(auto.dropFirst(5))")
                .font(.soraLight(11)).foregroundColor(Sentia.ink2)
        }
    }
}

// A DMX light's own settings: its name, where it starts, and its channel layout.
struct DMXSettings: View {
    @ObservedObject var show: Show
    let id: String
    @State private var custom = ""

    var body: some View {
        let light = show.dmxLights.first { "dmx:" + $0.id == id }
        VStack(alignment: .leading, spacing: 12) {
            if let l = light {
                HStack(spacing: 10) {
                    TextField("Name", text: Binding(get: { l.name }, set: { v in show.updateDMX(id) { $0.name = String(v.prefix(40)) } }))
                        .textFieldStyle(.plain).font(.sora(13)).padding(.horizontal, 10).frame(width: 160, height: 30)
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Sentia.line, lineWidth: 1))
                    Text("Address").font(.sora(12)).foregroundColor(Sentia.ink2)
                    Stepper(value: Binding(get: { l.address }, set: { v in show.updateDMX(id) { $0.address = max(1, min(512, v)) } }), in: 1...512) {
                        Text("\(l.address)").font(.sora(13)).frame(width: 34, alignment: .trailing)
                    }
                    Text("to \(l.address + max(0, l.channels.count - 1))").font(.soraLight(11)).foregroundColor(Sentia.ink2)
                }
                DMXLayoutPicker(layout: Binding(get: { l.layout }, set: { v in show.updateDMX(id) { $0.layout = v } }))
            }
        }
    }
}

// The channel layouts to pick from, or your own order in letters.
struct DMXLayoutPicker: View {
    @Binding var layout: String
    @State private var own = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(text: "Channels")
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 2), alignment: .leading, spacing: 6) {
                ForEach(DMXLight.layouts, id: \.0) { code, name in
                    Chip(title: name, chosen: layout == code) { layout = code }
                }
            }
            HStack(spacing: 8) {
                TextField("Your own, e.g. XDRGBWS", text: $own, onCommit: { if !own.isEmpty { layout = own.uppercased() } })
                    .textFieldStyle(.plain).font(.sora(13)).padding(.horizontal, 10).frame(width: 190, height: 30)
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Sentia.line, lineWidth: 1))
                Chip(title: "Use", chosen: !DMXLight.layouts.contains { $0.0 == layout }) { if !own.isEmpty { layout = own.uppercased() } }
            }
            Text("Now: \(layout). Letters, one a channel: D dimmer, R G B W colours, A amber and U UV (left off), S strobe rate, F always full, X unused.")
                .font(.soraLight(11)).foregroundColor(Sentia.ink2).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// Adding a DMX light: a name, its start address, its channel layout.
struct AddDMXButton: View {
    @ObservedObject var show: Show
    @State private var open = false
    @State private var name = ""
    @State private var address = 1
    @State private var layout = "DRGB"

    var body: some View {
        Chip(title: "Add a DMX light", chosen: false) {
            address = (show.dmxLights.map { $0.address + $0.channels.count }.max() ?? 1)
            open = true
        }
        .popover(isPresented: $open, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 14) {
                Text("A DMX light").font(.sora(15))
                TextField("Name (Left par)", text: $name)
                    .textFieldStyle(.plain).font(.sora(13)).padding(.horizontal, 10).frame(height: 30)
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Sentia.line, lineWidth: 1))
                Stepper(value: $address, in: 1...512) { Text("Start address \(address)").font(.sora(13)) }
                DMXLayoutPicker(layout: $layout)
                HStack {
                    Spacer()
                    Chip(title: "Add", chosen: true) {
                        show.addDMX(name: name, address: address, layout: layout)
                        (name, open) = ("", false)
                    }
                }
            }
            .padding(18)
            .frame(width: 360)
            .background(Sentia.ink)
            .foregroundColor(Sentia.inkLight)
        }
    }
}

struct LightTab: View {
    @ObservedObject var show: Show
    let fixture: Fixture
    let chosen: Bool
    var body: some View {
        Button { show.selected = fixture.id } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(show.lightName(fixture.id)).font(.sora(13)).lineLimit(1)
                    Spacer()
                    Circle().fill(fixture.held ? Sentia.line : (fixture.settings.on ? Sentia.periwinkle : Sentia.line)).frame(width: 6, height: 6)
                }
                HStack(spacing: 2) {
                    ForEach(Array((fixture.held ? [RGB.black] : show.live[fixture.id] ?? [.black]).enumerated()), id: \.offset) { _, c in
                        RoundedRectangle(cornerRadius: 2).fill(fixture.held ? Sentia.line.opacity(0.5) : c.color).frame(height: 10)
                    }
                }
                Text(fixture.held ? "Alexa has it" : !fixture.settings.on ? "Off"
                     : show.main(of: fixture).map { "With \(show.lightName($0.id))" }
                     ?? fixture.settings.look.name + (show.family(of: fixture).isEmpty ? "" : " · leads \(show.family(of: fixture).count)"))
                    .font(.soraLight(11)).foregroundColor(Sentia.ink2).lineLimit(1)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 16).fill(chosen ? Sentia.panel : Color.clear))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(chosen ? Sentia.periwinkle : Sentia.line, lineWidth: chosen ? 1.2 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// A light that isn't one of the show's own (not answering, or TILES): its name and a line.
struct LightCard: View {
    let name: String, line: String
    let away: Bool
    var remove: (() -> Void)? = nil
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(name).font(.sora(13)).lineLimit(1)
                    Spacer()
                    if let remove {
                        Button(action: remove) { Image(systemName: "xmark").font(.system(size: 10, weight: .light)).foregroundColor(Sentia.ink2) }
                            .buttonStyle(.plain).help("Remove")
                    } else {
                        Circle().fill(away ? Sentia.line : Sentia.periwinkle).frame(width: 6, height: 6)
                    }
                }
                RoundedRectangle(cornerRadius: 2).fill(Sentia.line.opacity(0.5)).frame(height: 10)
                Text(line).font(.soraLight(11)).foregroundColor(Sentia.ink2).lineLimit(1)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Sentia.line, lineWidth: 1))
            .opacity(away ? 0.6 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// A single bulb, as it looks now.
struct BulbDrawing: View {
    let colour: RGB
    var body: some View {
        Circle().fill(colour.color)
            .shadow(color: colour.color.opacity(Double(colour.level) / 255 * 0.8), radius: 18)
            .frame(width: 72, height: 72)
            .padding(18)
            .background(RoundedRectangle(cornerRadius: 22).fill(Color.black.opacity(0.35)))
            .overlay(RoundedRectangle(cornerRadius: 22).stroke(Sentia.line, lineWidth: 1))
    }
}

// The lamp as it looks now: its segments stacked, the first at the bottom.
struct LampDrawing: View {
    let segments: [RGB]
    var body: some View {
        VStack(spacing: 3) {
            ForEach(Array(segments.enumerated().reversed()), id: \.offset) { _, c in
                RoundedRectangle(cornerRadius: 3).fill(c.color)
                    .shadow(color: c.color.opacity(Double(c.level) / 255 * 0.8), radius: 8)
                    .frame(width: 30, height: 30)
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 22).fill(Color.black.opacity(0.35)))
        .overlay(RoundedRectangle(cornerRadius: 22).stroke(Sentia.line, lineWidth: 1))
    }
}

// The look's own colours: click one to change it, its x (on hover) to remove it, + to add (up to six).
// The look's own colours: click one to change it in the colour panel (it keeps changing as you
// drag), its × (on hover) to remove it, + to add one (up to six) and change it straight away.
struct Swatches: View {
    @Binding var colours: [RGB]
    var fixed = false  // a set number of colours: no adding or removing
    var edited: () -> Void = {}  // a colour was chosen: the look uses its own colours from now on
    @State private var hovered: Int?
    @State private var editing: Int?

    private func open(_ i: Int) {
        editing = i
        ColourPanel.shared.open(colours[i]) { c in
            guard i < colours.count else { return }
            colours[i] = c
            edited()
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            ForEach(colours.indices, id: \.self) { i in
                Button { open(i) } label: {
                    Circle().fill(colours[i].color).frame(width: 26, height: 26)
                        .overlay(Circle().stroke(editing == i ? Sentia.periwinkle : Sentia.line, lineWidth: editing == i ? 2 : 1))
                        .padding(2)
                }
                .buttonStyle(.plain)
                .overlay(alignment: .topTrailing) {
                    if !fixed && colours.count > 1 && hovered == i {
                        Button {
                            if editing == i { ColourPanel.shared.close(); editing = nil }
                            colours.remove(at: i)
                            edited()
                        } label: {
                            Image(systemName: "xmark").font(.system(size: 7, weight: .semibold)).foregroundColor(Sentia.ink2)
                                .frame(width: 14, height: 14).background(Circle().fill(Sentia.ink)).overlay(Circle().stroke(Sentia.line, lineWidth: 1))
                        }.buttonStyle(.plain).offset(x: 4, y: -4)
                    }
                }
                .onHover { hovered = $0 ? i : (hovered == i ? nil : hovered) }
                .contextMenu { if !fixed && colours.count > 1 { Button("Remove") { colours.remove(at: i); edited() } } }
            }
            if !fixed && colours.count < 6 {
                Button {
                    colours.append((colours.last ?? RGB(255, 0, 255)).turned(by: 60))
                    edited()
                    open(colours.count - 1)
                } label: {
                    Image(systemName: "plus").font(.system(size: 11, weight: .light)).foregroundColor(Sentia.ink2)
                        .frame(width: 26, height: 26).overlay(Circle().stroke(Sentia.line, lineWidth: 1)).padding(2)
                }.buttonStyle(.plain)
            }
        }
        .onDisappear { ColourPanel.shared.close() }
    }
}

// The system colour panel, aimed at one colour at a time.
final class ColourPanel: NSObject {
    static let shared = ColourPanel()
    private var change: ((RGB) -> Void)?

    func open(_ c: RGB, _ change: @escaping (RGB) -> Void) {
        let p = NSColorPanel.shared
        self.change = nil  // setting the panel's colour below mustn't count as a choice
        p.showsAlpha = false
        p.isContinuous = true
        p.color = NSColor(srgbRed: CGFloat(c.r) / 255, green: CGFloat(c.g) / 255, blue: CGFloat(c.b) / 255, alpha: 1)
        p.setTarget(self)
        p.setAction(#selector(changed(_:)))
        self.change = change
        p.orderFront(nil)
    }

    func close() {
        change = nil
        NSColorPanel.shared.orderOut(nil)
    }

    @objc private func changed(_ p: NSColorPanel) {
        let n = p.color.usingColorSpace(.sRGB) ?? .white
        change?(RGB(Int(n.redComponent * 255), Int(n.greenComponent * 255), Int(n.blueComponent * 255)))
    }
}

extension RGB {
    // The same colour with its hue turned, for a new swatch that isn't a copy of the last.
    func turned(by degrees: Double) -> RGB {
        let r = Double(self.r) / 255, g = Double(self.g) / 255, b = Double(self.b) / 255
        let mx = max(r, g, b), mn = min(r, g, b), c = mx - mn
        var h = 0.0
        if c > 0 { h = mx == r ? ((g - b) / c).truncatingRemainder(dividingBy: 6) : mx == g ? (b - r) / c + 2 : (r - g) / c + 4 }
        h = (h * 60 + degrees + 720).truncatingRemainder(dividingBy: 360)
        return RGB(hue: h, saturation: mx > 0 && c > 0 ? c / mx : 1, value: max(mx, 0.6))
    }
}

// MARK: - TILES

// TILES' LEDs as part of the show: while on, its underglow strobes on the kicks and the pads play
// an animation from the music (TilesLink, and the firmware's show link).
struct TilesPage: View {
    @ObservedObject var show: Show

    static let animations: [(TilesLink.Animation, String, String)] = [
        (.meter, "Meter", "Each column a level bar from its part of the sound, bass on the left, like the TILES screensaver."),
        (.spectrum, "Spectrum", "The meter's bars coloured across the grid, main colour to second, peaks in the accent."),
        (.pulse, "Pulse", "The whole grid flashes the main colour on each kick, over a dim bed of the second."),
        (.ripple, "Ripple", "A ring spreads from the centre on each kick."),
        (.rain, "Rain", "Drops fall from the top row: kicks in the main colour, snares and hats in the accent."),
        (.chase, "Chase", "A lit column steps across the grid on each kick, its trail fading."),
        (.sparkle, "Sparkle", "Pads spark in the accent colour on snares and hats; kicks wash the grid in the main colour."),
    ]
    static let glows: [(TilesLink.Glow, String)] = [(.white, "White"), (.main, "Main"), (.second, "Second"), (.off, "Off")]

    private func set(_ change: (inout TilesLink.Mode) -> Void) {
        var t = show.tiles
        change(&t)
        show.tiles = t
    }
    private func int(_ kp: WritableKeyPath<TilesLink.Mode, Int>) -> Binding<Int> {
        Binding(get: { show.tiles[keyPath: kp] }, set: { v in set { $0[keyPath: kp] = v } })
    }
    private var colours: Binding<[RGB]> {
        Binding(get: { [show.tiles.main, show.tiles.second, show.tiles.accent] },
                set: { c in set { t in
                    if c.count > 0 { t.main = c[0] }
                    if c.count > 1 { t.second = c[1] }
                    if c.count > 2 { t.accent = c[2] }
                } })
    }

    var body: some View {
        let t = show.tiles, a = t.animation
        let meterLike = a == .meter || a == .spectrum, moving = a == .ripple || a == .rain || a == .chase
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .lastTextBaseline) {
                    PageHeader(title: "TILES")
                    Spacer()
                    SentiaToggle(title: t.on ? "TILES' lights are the show's" : "Take over TILES' lights",
                                 on: Binding(get: { show.tiles.on }, set: { v in set { $0.on = v } }))
                }
                Text(show.tilesName.map { "\($0) connected." } ?? "No TILES connected: plug one in by USB.")
                    .font(.soraLight(12)).foregroundColor(Sentia.ink2).padding(.bottom, 16)
                TilesDeskSettings(desk: show.desk).padding(.bottom, 28)
                HStack(alignment: .top, spacing: 48) {
                    VStack(alignment: .leading, spacing: 30) {
                        VStack(alignment: .leading, spacing: 12) {
                            SectionLabel(text: "Pads")
                            LazyVGrid(columns: Array(repeating: GridItem(.fixed(112), spacing: 8), count: 4), alignment: .leading, spacing: 8) {
                                ForEach(Self.animations, id: \.0) { an in
                                    Chip(title: an.1, chosen: a == an.0, width: 112) { set { $0.animation = an.0 } }
                                }
                            }
                        }
                        VStack(alignment: .leading, spacing: 26) {
                            SentiaSlider(label: "Brightness", low: .constant(0), high: int(\.brightness), bounds: 0...100, range: false, unit: "%")
                            SentiaSlider(label: "Tail", low: .constant(0), high: int(\.tail), bounds: 0...100, range: false)
                            SentiaSlider(label: "Background", low: .constant(0), high: int(\.bed), bounds: 0...100, range: false)
                            if meterLike {
                                SentiaSlider(label: "Sensitivity", low: .constant(0), high: int(\.sensitivity), bounds: 0...100, range: false)
                            }
                            if moving {
                                SentiaSlider(label: "Speed", low: .constant(0), high: int(\.speed), bounds: 0...100, range: false)
                            }
                        }
                        if a == .meter {
                            HStack(spacing: 8) {
                                Chip(title: "White, yellow, red", chosen: !t.meterColours) { set { $0.meterColours = false } }
                                Chip(title: "My colours", chosen: t.meterColours) { set { $0.meterColours = true } }
                            }
                        }
                    }
                    .frame(maxWidth: 500, alignment: .leading)
                    VStack(alignment: .leading, spacing: 30) {
                        VStack(alignment: .leading, spacing: 12) {
                            SectionLabel(text: "Colours")
                            SentiaToggle(title: show.tilesMatch ? "The show's colours" : "Its own colours", on: $show.tilesMatch)
                            if !show.tilesMatch { Swatches(colours: colours, fixed: true) }
                            Text(show.tilesMatch ? "The same colours as the lamps, the screen and the Launchkey." : "Main, second, accent.")
                                .font(.soraLight(11.5)).foregroundColor(Sentia.ink2)
                        }
                        VStack(alignment: .leading, spacing: 12) {
                            SectionLabel(text: "Underglow")
                            HStack(spacing: 8) {
                                ForEach(Self.glows, id: \.0) { g in
                                    Chip(title: g.1, chosen: t.glow == g.0) { set { $0.glow = g.0 } }
                                }
                            }
                            if t.glow != .off {
                                SentiaSlider(label: "Strobe length", low: .constant(0), high: int(\.strobe), bounds: 0...100, range: false)
                            }
                            Text(t.glow == .white ? "A white strobe on each kick, falling toward the main colour." : t.glow == .off ? "Dark." : "A strobe in that colour on each kick.")
                                .font(.soraLight(11.5)).foregroundColor(Sentia.ink2)
                        }
                    }
                    .frame(width: 360, alignment: .leading)
                }
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .lastTextBaseline) {
                        SectionLabel(text: show.launchkeyName ?? "Launchkey MK4")
                        Spacer()
                        SentiaToggle(title: show.launchkeyOn ? "Its pads are the show's" : "Take over its pads", on: $show.launchkeyOn)
                    }
                    .frame(maxWidth: 520)
                    if show.launchkeyName != nil {
                        SentiaToggle(title: show.launchkeyDesk ? "Bottom row: the desk" : "Bottom row: the show", on: $show.launchkeyDesk)
                    }
                    Text(show.launchkeyName == nil
                         ? "Not connected. Plug in a Launchkey MK4 and its 16 pads join the show."
                         : "Its 16 pads play patterns from the music in the lamps' colours and its screen shows the song, while the music plays; ten quiet seconds after, it's back to normal. A hit pad flashes and pokes the screen visualizer. With the desk, the bottom row is, left to right: Flash (hold), Blackout, Freeze, Impacts, Next look, the autopilot's style, the screen visualizer (open, then next scene), Lights; each lit when on, dim when off, and its screen says what changed. Keys and knobs play as always; the pads don't send notes while the show has them.")
                        .font(.soraLight(11.5)).foregroundColor(Sentia.ink2).frame(maxWidth: 520, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 32).padding(.bottom, 40)
            }
            .padding(.horizontal, 40)
        }
    }
}

struct SoonPage: View {
    let title: String, text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PageHeader(title: title)
            Text(text).font(.soraLight(14)).foregroundColor(Sentia.ink2).frame(maxWidth: 420, alignment: .leading)
        }
        .padding(.horizontal, 40)
    }
}

// TILES unit 4 as the show's desk: on or off, whether unit 4 is here, and its hot cues.
struct TilesDeskSettings: View {
    let desk: TilesDesk
    @State private var on = false
    @State private var here = false
    @State private var cues: [String] = []
    @State private var lights: [LampLook.Movement] = []
    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SentiaToggle(title: "Unit 4 can be the desk", on: Binding(get: { on }, set: { on = $0; desk.enabled = $0 }))
            Text(!here ? "TILES unit 4 isn't connected." : on
                 ? "Pick Show desk on unit 4 (mode menu: column 4, row 3). Row 1: projector cues; row 2: light cues; row 3: autopilot off, club, lounge, rave, dubstep, colours; row 4: Flash, Strobe, Blackout, Speed, Freeze, Tap."
                 : "Off: Show desk on unit 4 waits, breathing violet.")
                .font(.soraLight(11.5)).foregroundColor(Sentia.ink2).frame(width: 640, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            if cues.count == 6 && lights.count == 6 {
                SectionLabel(text: "Row 1 · projector cues").padding(.top, 6)
                HStack(spacing: 6) {
                    ForEach(0..<6, id: \.self) { i in
                        Picker("", selection: Binding(get: { cues[i] }, set: { cues[i] = $0; desk.cues = cues })) {
                            ForEach(TilesDesk.projectorLooks, id: \.self) { Text($0).tag($0) }
                        }
                        .labelsHidden().frame(width: 104)
                    }
                }
                SectionLabel(text: "Row 2 · light cues").padding(.top, 6)
                HStack(spacing: 6) {
                    ForEach(0..<6, id: \.self) { i in
                        Picker("", selection: Binding(get: { lights[i] }, set: { lights[i] = $0; desk.lights = lights })) {
                            ForEach(LampLook.Movement.allCases, id: \.self) { Text(TilesDesk.patternNames[$0] ?? $0.rawValue.capitalized).tag($0) }
                        }
                        .labelsHidden().frame(width: 104)
                    }
                }
            }
        }
        .onAppear { (on, here, cues, lights) = (desk.enabled, desk.connected, desk.cues, desk.lights) }
        .onReceive(tick) { _ in (on, here) = (desk.enabled, desk.connected) }
    }
}

// Govee lamps answer a scan on the network by themselves (LAN Control on, in the Govee Home app):
// look for them now, or ask one address the scan doesn't reach.
struct AddGoveeButton: View {
    let show: Show
    private var govee: GoveeLamps { show.rig.govee }
    @State private var open = false
    @State private var ip = ""
    var body: some View {
        Chip(title: "Add a light", chosen: open) { open.toggle() }
            .popover(isPresented: $open) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Turn on LAN Control for each light in the Govee Home app; Show Control finds them on the Wi-Fi.")
                        .font(.soraLight(11.5)).foregroundColor(Sentia.ink2).frame(width: 280, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                    Chip(title: "Look for lights now", chosen: false) { govee.discover() }
                    // Removed lights, to pair again in one click.
                    ForEach(show.removedLights, id: \.self) { id in
                        HStack {
                            Text(show.lightName(id)).font(.sora(12.5))
                            Spacer()
                            Chip(title: "Add back", chosen: false) {
                                show.restoreLight(id)
                                if id.hasPrefix("govee:") { govee.discover(at: String(id.dropFirst(6))) }
                            }
                        }
                        .frame(width: 280)
                    }
                    HStack(spacing: 8) {
                        TextField("Its address (192.168.1.x)", text: $ip, onCommit: { add() })
                            .textFieldStyle(.plain).font(.sora(13)).padding(.horizontal, 10).frame(width: 190, height: 30)
                            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Sentia.line, lineWidth: 1))
                        Chip(title: "Add", chosen: false) { add() }
                    }
                }
                .padding(16)
            }
    }
    private func add() {
        let a = ip.trimmingCharacters(in: .whitespaces)
        guard a.split(separator: ".").count == 4 else { return }
        show.restoreLight("govee:\(a)")  // added again by hand: back in the list
        govee.discover(at: a)
        ip = ""
    }
}

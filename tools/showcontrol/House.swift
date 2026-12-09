// House mode's one page: the room for every day. The lights on or off, warm house light,
// Blackout, a brightness for everything, the scenes, each light at a glance, and the screens'
// basics. Everything else lives in Show mode.

import SwiftUI

struct HousePage: View {
    @ObservedObject var show: Show
    @ObservedObject var panel: PanelShow
    init(show: Show) {
        self.show = show
        panel = show.panel
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                HStack(alignment: .lastTextBaseline) {
                    PageHeader(title: "Home")
                    Spacer()
                    Text(show.title.isEmpty ? show.status : "\(show.title) · \(show.artist)").font(.soraLight(12)).foregroundColor(Sentia.ink2).lineLimit(1)
                }
                .padding(.bottom, -18)
                room
                HStack(alignment: .top, spacing: 22) {
                    lights.frame(maxWidth: .infinity)
                    screens.frame(width: 330)
                }
                if !show.scenes.isEmpty { scenes }
            }
            .padding(.horizontal, 40)
            .padding(.bottom, 40)
        }
    }

    // The three big keys and one brightness for all.
    private var room: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                DeskButton(title: show.lampsOn ? "Lights with the music" : "Lights off", lit: show.lampsOn) { show.lampsOn.toggle() }
                DeskButton(title: "House lights", lit: show.house) { show.house.toggle() }
                DeskButton(title: "Blackout", lit: show.blackout) { show.blackout.toggle() }
            }
            SentiaSlider(label: "Brightness", low: .constant(0), high: $show.master, bounds: 0...100, range: false, unit: "%")
        }
        .padding(18)
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Sentia.line, lineWidth: 1))
    }

    // Each light: on or off, and its brightness.
    private var lights: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionLabel(text: "Lights")
            if show.fixtures.isEmpty {
                Text("Looking for lights…").font(.soraLight(12)).foregroundColor(Sentia.ink2)
            }
            ForEach(show.fixtures) { f in
                HStack(spacing: 14) {
                    Circle().fill((show.live[f.id]?.first ?? .black).color).frame(width: 12, height: 12)
                        .overlay(Circle().stroke(Sentia.line, lineWidth: 1))
                    Text(f.name).font(.sora(13)).lineLimit(1).frame(width: 150, alignment: .leading)
                    SentiaSlider(label: "", low: .constant(0),
                                 high: Binding(get: { f.settings.brightness }, set: { v in show.update(f.id) { $0.settings.brightness = v } }),
                                 bounds: 0...100, range: false, unit: "%")
                    SentiaToggle(title: "", on: Binding(get: { f.settings.on }, set: { v in show.update(f.id) { $0.settings.on = v } }))
                }
                .opacity(f.held ? 0.45 : 1)
            }
        }
        .padding(18)
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Sentia.line, lineWidth: 1))
    }

    // The screens: the display's visualizer, the panel's show and brightness, this Mac's screen.
    private var screens: some View {
        VStack(alignment: .leading, spacing: 16) {
            SectionLabel(text: "Screens")
            SentiaToggle(title: "LMD-9020 visualizer", on: Binding(get: { show.styleName != "Off" },
                                                                    set: { show.styleName = $0 ? "Shuffle" : "Off" }))
            SentiaToggle(title: "This Mac's screen", on: Binding(get: { show.screenOpen }, set: { _ in show.toggleScreen() }))
            VStack(alignment: .leading, spacing: 10) {
                Text("LED panel").font(.sora(13))
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), alignment: .leading, spacing: 6) {
                    ForEach([PanelShow.Content.neon, .plasma, .rise, .fire, .elevator, .bars], id: \.self) { c in
                        Chip(title: PanelPage.contentNames[c] ?? "", chosen: panel.showing == c) { panel.content = c; panel.shuffle = false }
                    }
                    Chip(title: "Shuffle", chosen: panel.shuffle) { panel.shuffle.toggle() }
                    Chip(title: "Off", chosen: panel.showing == .off) { panel.content = .off; panel.shuffle = false }
                }
                SentiaSlider(label: "Panel brightness", low: .constant(0), high: $panel.brightness, bounds: 0...100, range: false, unit: "%")
            }
        }
        .padding(18)
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Sentia.line, lineWidth: 1))
    }

    private var scenes: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionLabel(text: "Scenes")
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                ForEach(show.scenes) { sc in ScenePad(name: sc.name, waiting: show.pendingScene == sc.id) { show.fire(sc.id) } }
            }
        }
        .padding(18)
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Sentia.line, lineWidth: 1))
    }
}

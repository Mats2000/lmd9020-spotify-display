// Now: the room at a glance. The song, the three things you reach for (music, house lights,
// Blackout) and the master, the autopilot's mood and colours, and what in the room needs you.

import SwiftUI

struct NowPage: View {
    @ObservedObject var show: Show

    static let moods: [(Autopilot.Style?, String)] = [(nil, "Off"), (.club, "Club"), (.lounge, "Lounge"), (.rave, "Rave"), (.dubstep, "Dubstep")]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                song.padding(.top, 40)
                room
                mood
                RoomHealth(show: show)
            }
            .padding(.horizontal, 40)
            .padding(.bottom, 40)
        }
    }

    private var song: some View {
        HStack(alignment: .lastTextBaseline) {
            VStack(alignment: .leading, spacing: 6) {
                Text(show.title.isEmpty ? "Nothing playing" : show.title).font(.exo(30)).lineLimit(1)
                Text(show.artist.isEmpty ? show.status : "\(show.artist) · \(show.timing.playing ? "playing" : "paused")")
                    .font(.soraLight(13)).foregroundColor(Sentia.ink2).lineLimit(1)
            }
            Spacer()
        }
    }

    // The three keys and the master.
    private var room: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 12) {
                DeskButton(title: "Lights with the music", lit: show.lampsOn && !show.house && !show.blackout) { show.lampsOn.toggle() }
                DeskButton(title: "House lights", lit: show.house) { show.house.toggle() }
                DeskButton(title: "Blackout", lit: show.blackout) { show.blackout.toggle() }
            }
            SentiaSlider(label: "Master", low: .constant(0), high: $show.master, bounds: 0...100, range: false, unit: "%")
        }
        .card()
    }

    // The autopilot: a mood, its colours, and on to the next look.
    private var mood: some View {
        VStack(alignment: .leading, spacing: 16) {
            SectionLabel(text: "Autopilot")
            HStack(spacing: 10) {
                ForEach(Self.moods, id: \.1) { s in
                    MoodTile(title: s.1, chosen: show.autopilot == s.0) { show.autopilot = s.0 }
                }
            }
            if show.autopilot != nil { AutopilotLook(show: show).padding(.top, 6) }
        }
        .card()
    }
}

// One of the autopilot's moods, big enough to hit without looking.
struct MoodTile: View {
    let title: String
    let chosen: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title).font(.sora(14))
                .frame(maxWidth: .infinity).frame(height: 56)
                .foregroundColor(chosen ? Sentia.inkLight : Sentia.ink2)
                .background(RoundedRectangle(cornerRadius: 12).fill(chosen ? Sentia.panel : Color.clear))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(chosen ? Sentia.periwinkle : Sentia.line, lineWidth: chosen ? 1.6 : 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// Every output in the room: what needs you first (with the one thing to do about it), then the
// rest as a line of dots.
struct RoomHealth: View {
    @ObservedObject var show: Show

    struct Item: Identifiable {
        let id: String, name: String, problem: String?
        var fix: (String, () -> Void)? = nil
        var away = false  // not here, and that's fine (TILES unplugged)
    }

    var items: [Item] {
        var out: [Item] = []
        out.append(Item(id: "lmd", name: "LMD-9020", problem: show.displayHeard ? nil : "Not on the Wi-Fi"))
        let sign = show.panel.panel
        if sign.wanted != nil || sign.viaBridge {
            let linked = sign.viaBridge ? sign.bridge.linked : sign.bleConnected
            out.append(Item(id: "sign", name: "LED sign", problem: linked ? nil : "Can't reach the sign"))
        }
        for f in show.fixtures {
            let name = show.lightName(f.id)
            if f.held { out.append(Item(id: f.id, name: name, problem: "Alexa has it", fix: ("Take back", { show.takeBack(f.id) }))) }
            else if !f.settings.on { out.append(Item(id: f.id, name: name, problem: "Switched off", fix: ("Turn on", { show.update(f.id) { $0.settings.on = true } }))) }
            else { out.append(Item(id: f.id, name: name, problem: nil)) }
        }
        for m in show.missingLights { out.append(Item(id: m, name: show.lightName(m), problem: "Not on the Wi-Fi")) }
        out.append(Item(id: "tiles", name: "TILES", problem: nil, away: show.tilesName == nil))
        return out
    }

    var body: some View {
        let all = items, needs = all.filter { $0.problem != nil }, fine = all.filter { $0.problem == nil }
        return VStack(alignment: .leading, spacing: 12) {
            SectionLabel(text: needs.isEmpty ? "Your room" : "Your room · \(needs.count) need\(needs.count == 1 ? "s" : "") you")
            ForEach(needs) { i in
                HStack(spacing: 12) {
                    Circle().fill(Color.orange.opacity(0.85)).frame(width: 8, height: 8)
                    Text(i.name).font(.sora(13.5))
                    Text(i.problem ?? "").font(.soraLight(13)).foregroundColor(Sentia.ink2)
                    Spacer()
                    if let fix = i.fix { Chip(title: fix.0, chosen: false, action: fix.1) }
                }
                .frame(minHeight: 30)
            }
            if !fine.isEmpty {
                HStack(spacing: 18) {
                    ForEach(fine) { i in
                        HStack(spacing: 6) {
                            Circle().fill(i.away ? Sentia.line : Sentia.periwinkle).frame(width: 7, height: 7)
                            Text(i.name).font(.sora(12.5)).foregroundColor(i.away ? Sentia.ink2 : Sentia.inkLight)
                        }
                    }
                }
                .padding(.top, needs.isEmpty ? 0 : 6)
            }
        }
        .card()
    }
}

extension View {
    // A group of controls on a page: an outlined, rounded card.
    func card() -> some View {
        padding(20).frame(maxWidth: .infinity, alignment: .leading)
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(Sentia.line, lineWidth: 1))
    }
}

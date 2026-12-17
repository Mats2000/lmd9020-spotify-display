// The Live desk's lanes: one per output, each showing what drives it now and the looks it can be
// pinned to (Show.pins), for the window and the phone page alike.

import Foundation

struct DeskLane: Identifiable {
    let id: String      // the pin's key
    let name: String
    let now: String     // what it shows unpinned: the autopilot's pick, or your own setting
    let options: [(value: String, label: String)]
}

extension Show {
    var lanes: [DeskLane] {
        let r = autopilot != nil ? liveRecipe : nil
        var out: [DeskLane] = []
        out.append(DeskLane(id: "lmd", name: "LMD-9020", now: r?.display ?? styleName, options: styles.map { ($0, $0) }))
        out.append(DeskLane(id: "panel", name: "LED sign", now: PanelPage.contentNames[panel.unpinned] ?? "",
                            options: PanelShow.Content.allCases.filter { $0 != .title }.map { ($0.rawValue, PanelPage.contentNames[$0] ?? $0.rawValue) }))
        let scene = { (k: String) in DisplayPage.screenScenes.first { $0.0 == k }?.1 ?? k }
        out.append(DeskLane(id: "mac", name: "This Mac", now: screenOpen ? scene(screenScene) : "Closed · \(scene(screenScene))",
                            options: DisplayPage.screenScenes.map { ($0.0, $0.1) }))
        if let p = osc.belts.first?.state {
            out.append(DeskLane(id: "projector", name: "Projector", now: projectorLook ?? p.lookName, options: p.looks.map { ($0, $0) }))
        }
        for (_, p) in osc.others {  // the eyes and any other projection: a lane each, outside the autopilot
            out.append(DeskLane(id: "projector:" + p.name, name: p.shortName, now: unpinnedLook(p), options: p.looks.map { ($0, $0) }))
        }
        if tilesName != nil {
            let name = { (a: TilesLink.Animation) in TilesPage.animations.first { $0.0 == a }?.1 ?? "" }
            out.append(DeskLane(id: "tiles", name: "TILES", now: !tiles.on ? "Off" : name(r?.tiles ?? tiles.animation),
                                options: TilesPage.animations.map { ("\($0.0.rawValue)", $0.1) }))
        }
        for f in fixtures where !f.held && main(of: f) == nil {  // a family is one lane, its main's
            if f.kind == .matter {
                out.append(DeskLane(id: "f:" + f.id, name: lightName(f.id), now: (r?.bulb ?? f.settings.bulbStyle).rawValue.capitalized,
                                    options: BulbStyle.allCases.map { ("bulb:" + $0.rawValue, $0.rawValue.capitalized) }))
            } else {
                let family = family(of: f)
                out.append(DeskLane(id: "f:" + f.id, name: family.isEmpty ? lightName(f.id) : "\(lightName(f.id)) + \(family.count)", now: r.map { $0.movement.rawValue.capitalized } ?? f.settings.look.name,
                                    options: looks.map { ("look:" + $0.id.uuidString, $0.name) }))
            }
        }
        return out
    }

    // What a lane is pinned to, by name (nil: not pinned).
    func pinLabel(_ lane: DeskLane) -> String? {
        guard let v = pins[lane.id] else { return nil }
        return lane.options.first { $0.value == v }?.label ?? v
    }
}

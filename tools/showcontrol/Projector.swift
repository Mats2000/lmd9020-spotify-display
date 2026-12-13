// The projector's screen: TILES Belt (processing/TilesBelt) running on a computer on the network,
// set from here: its look, colours, motion, and the warp onto the roof, dragged on a map of the
// projector's picture (with the pins shown on the roof meanwhile).

import SwiftUI

struct ProjectorPage: View {
    let osc: OSCOut
    var only: String?           // a projection of its own ("address:port"); nil: the L's projectors
    var autopilotLook: String?  // the autopilot's look, while it's running the projector
    @State private var list: [(ip: String, state: OSCOut.Projector)] = []
    @State private var chosen: String?
    @State private var dragPins: [CGPoint]?  // while dragging, ahead of what the sketch says
    private let tick = Timer.publish(every: 0.4, on: .main, in: .common).autoconnect()

    private var current: (ip: String, state: OSCOut.Projector)? { list.first { $0.ip == chosen } ?? list.first }

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            if let p = current {
                if list.count > 1 {
                    HStack(spacing: 8) {
                        ForEach(list, id: \.ip) { q in Chip(title: q.state.name, chosen: q.ip == p.ip) { chosen = q.ip } }
                    }
                }
                Text("\(p.state.name) at \(p.ip) · \(p.state.w)×\(p.state.h) · \(p.state.fps) fps")
                    .font(.soraLight(12)).foregroundColor(Sentia.ink2)
                if !p.state.belt {
                    Text("Its own thing: the autopilot and the projector cues leave its look alone. It takes the kicks, the tempo, the colours, Flash and Blackout, and it has its own lane on the Live page.")
                        .font(.sora(12)).foregroundColor(Sentia.inkLight).frame(width: 560, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                } else if let a = autopilotLook {
                    Text("The autopilot is running the projector (now \(a)), in step with the other screens. Turn it off on the Live page to choose here.")
                        .font(.sora(12)).foregroundColor(Sentia.inkLight)
                }
                HStack(alignment: .top, spacing: 40) {
                    VStack(alignment: .leading, spacing: 4) {
                        SectionLabel(text: "Look").padding(.bottom, 6)
                        ForEach(Array(p.state.looks.enumerated()), id: \.offset) { i, name in
                            ListRow(title: name, chosen: p.state.look == i, trailing: { EmptyView() }) { send(p.ip, "/tb/look", [.int(Int32(i))]) }
                        }
                    }
                    .frame(width: 200)
                    VStack(alignment: .leading, spacing: 4) {
                        SectionLabel(text: "Colours").padding(.bottom, 6)
                        ForEach(Array(p.state.schemes.enumerated()), id: \.offset) { i, name in
                            ListRow(title: name, chosen: p.state.scheme == i, trailing: { EmptyView() }) { send(p.ip, "/tb/scheme", [.int(Int32(i))]) }
                        }
                        SectionLabel(text: "Motion").padding(.top, 22).padding(.bottom, 6)
                        toggle(p.state.belt ? "A new look every 32 beats" : "Change its look by itself", p.state.auto) { send(p.ip, "/tb/auto", [.int($0 ? 1 : 0)]) }
                        if p.state.belt {
                            toggle("Out of the corner", p.state.reverse) { send(p.ip, "/tb/reverse", [.int($0 ? 1 : 0)]) }
                            toggle("Shapes upright", p.state.upright) { send(p.ip, "/tb/upright", [.int($0 ? 1 : 0)]) }
                        }
                        toggle("Low power (a slow computer)", p.state.low) { send(p.ip, "/tb/low", [.int($0 ? 1 : 0)]) }
                        SectionLabel(text: p.state.belt ? "Tiles a beat" : "Speed").padding(.top, 14).padding(.bottom, 6)
                        HStack(spacing: 6) {
                            ForEach([0.125, 0.25, 0.5, 1, 2, 4] as [Float], id: \.self) { v in
                                Chip(title: v < 1 ? "1/\(Int(1 / v))" : "\(Int(v))", chosen: abs(p.state.speed - v) < 0.01) { send(p.ip, "/tb/speed", [.float(v)]) }
                            }
                        }
                        if let k = p.state.kick {
                            SentiaSlider(label: "Kick", low: .constant(0),
                                         high: Binding(get: { Int((k * 100).rounded()) }, set: { send(p.ip, "/tb/kick", [.float(Float($0) / 100)]) }),
                                         bounds: 0...200, range: false, unit: "%").padding(.top, 14)
                        }
                        if p.state.belt {
                            SentiaSlider(label: "Tiles across an arm", low: .constant(0),
                                         high: Binding(get: { p.state.across }, set: { send(p.ip, "/tb/across", [.int(Int32($0))]) }),
                                         bounds: 1...8, range: false).padding(.top, 14)
                        }
                    }
                    .frame(width: 300)
                }
                if p.state.shape.count == 5 { mapping(p) }  // it says where it lies: it can be warped
            } else {
                Text("No projector heard. Run TILES Belt (tools/showcontrol/processing) on a computer on this network: it finds Show Control by itself.")
                    .font(.sora(13)).foregroundColor(Sentia.ink2).frame(width: 520, alignment: .leading)
            }
        }
        .onReceive(tick) { _ in refresh() }
        .onAppear { refresh() }
        .onChange(of: only) { _, _ in refresh() }
    }

    private func refresh() {
        let belts = osc.belts, others = osc.others
        let own = others.filter { $0.ip == only }
        let l = !own.isEmpty ? own : !belts.isEmpty ? belts : Array(others.prefix(1))
        if l.map(\.ip) != list.map(\.ip) || l.map(\.state) != list.map(\.state) { list = l }
    }

    private func send(_ ip: String, _ address: String, _ args: [OSCOut.Arg]) {
        osc.control(ip, address, args)
    }

    private func toggle(_ title: String, _ on: Bool, _ set: @escaping (Bool) -> Void) -> some View {
        SentiaToggle(title: title, on: Binding(get: { on }, set: set))
    }

    // MARK: The warp

    // The L's six corners in the projector's picture (0-1), as set flat.
    private static let pinNames = ["corner", "top", "top in", "inner", "end in", "end"]
    private func lPoints(_ s: OSCOut.Projector) -> [CGPoint] {
        guard s.shape.count == 5 else { return [] }
        let cx = CGFloat(s.shape[0]), cy = CGFloat(s.shape[1]), v = CGFloat(s.shape[2]), h = CGFloat(s.shape[3]), t = CGFloat(s.shape[4])
        let dx: CGFloat = s.flipX ? -1 : 1, dy: CGFloat = s.flipY ? 1 : -1, tx = t * CGFloat(s.h) / CGFloat(s.w)
        let l: [(CGFloat, CGFloat)] = [(0, 0), (0, v), (tx, v), (tx, t), (h, t), (h, 0)]
        return l.map { CGPoint(x: cx + dx * $0.0, y: cy + dy * $0.1) }
    }

    private func pins(_ s: OSCOut.Projector) -> [CGPoint] {
        if let d = dragPins { return d }
        if let p = s.pins, p.count == 12 { return (0..<6).map { CGPoint(x: CGFloat(p[2 * $0]), y: CGFloat(p[2 * $0 + 1])) } }
        return lPoints(s)
    }

    // The whole picture turned or flipped: its pins moved together round their middle (in the
    // picture's own proportions), then shrunk to fit the frame if that took them out of it.
    private func turn(_ p: (ip: String, state: OSCOut.Projector), _ f: (CGPoint) -> CGPoint) {
        let s = p.state, a = CGFloat(s.w) / CGFloat(max(1, s.h)), old = pins(s)
        guard old.count == 6 else { return }
        let px = old.map { CGPoint(x: $0.x * a, y: $0.y) }
        let c = CGPoint(x: px.map(\.x).reduce(0, +) / CGFloat(px.count), y: px.map(\.y).reduce(0, +) / CGFloat(px.count))
        var out = px.map { q -> CGPoint in
            let d = f(CGPoint(x: q.x - c.x, y: q.y - c.y))
            return CGPoint(x: (c.x + d.x) / a, y: c.y + d.y)
        }
        let inside = old.allSatisfy { (0...1).contains($0.x) && (0...1).contains($0.y) }
        if inside {
            let mid = CGPoint(x: c.x / a, y: c.y)
            var k: CGFloat = 1
            for q in out {
                for (v, m) in [(q.x, mid.x), (q.y, mid.y)] where v < 0 || v > 1 {
                    k = min(k, abs(((v < 0 ? 0.02 : 0.98) - m) / (v - m)))
                }
            }
            out = out.map { CGPoint(x: mid.x + ($0.x - mid.x) * k, y: mid.y + ($0.y - mid.y) * k) }
        }
        send(p.ip, "/tb/pins", out.flatMap { [OSCOut.Arg.float(Float($0.x)), .float(Float($0.y))] })
    }

    private func mapping(_ p: (ip: String, state: OSCOut.Projector)) -> some View {
        // The projector's frame in the middle of a margin, so pins can go past its edges for a
        // steep slant.
        let s = p.state, margin: CGFloat = 0.3, W: CGFloat = 760, fw = W / (1 + 2 * margin)
        let fh = fw * CGFloat(s.h) / CGFloat(max(1, s.w)), Hh = fh * (1 + 2 * margin)
        let ox = margin * fw, oy = margin * fh, w = W
        let flat = lPoints(s), pin = pins(s)
        return VStack(alignment: .leading, spacing: 10) {
            SectionLabel(text: "Onto the roof")
            Text("Turn or flip the picture until the L lies the right way, then drag each corner's pin onto that corner on the ceiling (past the frame's edge if the slant needs it). The picture is fitted as one perspective, so the tiles come out even however steep the angle, and bent gently so every corner lands on its pin. With the pins shown on the projector you can match them by eye.")
                .font(.soraLight(11.5)).foregroundColor(Sentia.ink2).frame(width: w, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.03))
                Rectangle().fill(Color.black).frame(width: fw, height: fh).overlay(Rectangle().stroke(Sentia.line, lineWidth: 1))
                    .offset(x: ox, y: oy)
                Canvas { ctx, _ in
                    guard pin.count == 6 else { return }
                    let at = { (q: CGPoint) in CGPoint(x: ox + q.x * fw, y: oy + q.y * fh) }
                    // The L as the pins have it.
                    var path = Path()
                    for i in 0..<6 { if i == 0 { path.move(to: at(pin[i])) } else { path.addLine(to: at(pin[i])) } }
                    path.closeSubpath()
                    ctx.fill(path, with: .color(Sentia.magenta.opacity(0.35)))
                    ctx.stroke(path, with: .color(Sentia.magenta), lineWidth: 1.5)
                }
                ForEach(0..<6, id: \.self) { i in
                    let q = pin.indices.contains(i) ? pin[i] : .zero
                    // A wide grab area round a small ring: a stroke alone only catches the mouse on its line.
                    ZStack {
                        Circle().fill(Color.white.opacity(0.08)).frame(width: 34, height: 34)
                        Circle().stroke(Color.white, lineWidth: 1.5).frame(width: 18, height: 18)
                        Circle().fill(Sentia.magenta).frame(width: 5, height: 5)
                    }
                    .contentShape(Circle())
                    .overlay(Text(Self.pinNames[i]).font(.sora(10)).foregroundColor(.white).fixedSize().offset(x: 36, y: -14))
                        .position(x: ox + q.x * fw, y: oy + q.y * fh)
                        .gesture(DragGesture(coordinateSpace: .named("map")).onChanged { g in
                            var d = dragPins ?? pin
                            d[i] = CGPoint(x: min(1 + margin, max(-margin, (g.location.x - ox) / fw)),
                                           y: min(1 + margin, max(-margin, (g.location.y - oy) / fh)))
                            dragPins = d
                            send(p.ip, "/tb/pins", d.flatMap { [OSCOut.Arg.float(Float($0.x)), .float(Float($0.y))] })
                        }.onEnded { _ in DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { dragPins = nil } })
                }
            }
            .coordinateSpace(name: "map")
            .frame(width: W, height: Hh)
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Sentia.line, lineWidth: 1))
            HStack(spacing: 10) {
                toggle("Show the pins on the projector", s.guides) { send(p.ip, "/tb/guides", [.int($0 ? 1 : 0)]) }.frame(width: 300)
                Chip(title: "Flat (no warp)", chosen: false) { send(p.ip, "/tb/flat", []) }
            }
            HStack(spacing: 8) {
                Chip(title: "Rotate ⟲", chosen: false) { turn(p) { CGPoint(x: $0.y, y: -$0.x) } }
                Chip(title: "Rotate ⟳", chosen: false) { turn(p) { CGPoint(x: -$0.y, y: $0.x) } }
                Chip(title: "Mirror ↔", chosen: false) { turn(p) { CGPoint(x: -$0.x, y: $0.y) } }
                Chip(title: "Mirror ↕", chosen: false) { turn(p) { CGPoint(x: $0.x, y: -$0.y) } }
            }
            lens(p)
            if s.shape.count == 5 {
                HStack(spacing: 24) {
                    shapeSlider("Arm width", s, 4, 5...60)
                    shapeSlider("Tall arm", s, 2, 20...100)
                    shapeSlider("Bottom arm", s, 3, 20...100)
                }
                .frame(width: w)
            }
        }
    }

    // The lens's bend, undone: tuned by eye against straight lines on the ceiling, the corners staying
    // on their pins.
    @ViewBuilder private func lens(_ p: (ip: String, state: OSCOut.Projector)) -> some View {
        if let l = p.state.lens, l.count == 4 {
            let set = { (i: Int, v: Float) in
                var n = l
                n[i] = v
                send(p.ip, "/tb/lens", n.map { .float($0) })
            }
            VStack(alignment: .leading, spacing: 12) {
                SectionLabel(text: "Lens").padding(.top, 8)
                Text("Turn on the grid, then move Bend until its lines run straight on the ceiling (Edges for the far corners). If one side straightens before the other, move the lens centre toward it; a projector's lens is usually near the bottom or top edge of its picture. The corners stay on their pins.")
                    .font(.soraLight(11.5)).foregroundColor(Sentia.ink2).frame(width: 640, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    toggle("Grid lines on the projector", p.state.grid ?? false) { send(p.ip, "/tb/grid", [.int($0 ? 1 : 0)]) }.frame(width: 300)
                    Chip(title: "Straight (no lens fix)", chosen: false) { send(p.ip, "/tb/lens", [.float(0), .float(0), .float(0.5), .float(0.5)]) }
                }
                HStack(spacing: 24) {
                    SentiaSlider(label: "Bend", low: .constant(0), high: Binding(get: { Int((l[0] * 1000).rounded()) }, set: { set(0, Float($0) / 1000) }),
                                 bounds: -300...300, range: false)
                    SentiaSlider(label: "Edges", low: .constant(0), high: Binding(get: { Int((l[1] * 1000).rounded()) }, set: { set(1, Float($0) / 1000) }),
                                 bounds: -300...300, range: false)
                }
                .frame(width: 640)
                HStack(spacing: 24) {
                    SentiaSlider(label: "Lens centre across", low: .constant(0), high: Binding(get: { Int((l[2] * 100).rounded()) }, set: { set(2, Float($0) / 100) }),
                                 bounds: 0...100, range: false, unit: "%")
                    SentiaSlider(label: "Lens centre up and down", low: .constant(0), high: Binding(get: { Int((l[3] * 100).rounded()) }, set: { set(3, Float($0) / 100) }),
                                 bounds: -50...150, range: false, unit: "%")
                }
                .frame(width: 640)
            }
        } else {
            Text("Lens correction needs the newest TILES Belt on the projector's computer.").font(.soraLight(11.5)).foregroundColor(Sentia.ink2)
        }
    }

    // The L's proportions (as a share of the picture), before the warp.
    private func shapeSlider(_ label: String, _ s: OSCOut.Projector, _ k: Int, _ bounds: ClosedRange<Int>) -> some View {
        SentiaSlider(label: label, low: .constant(0), high: Binding(get: { Int((s.shape[k] * 100).rounded()) }, set: { v in
            var shape = s.shape
            shape[k] = Float(v) / 100
            if let ip = current?.ip { send(ip, "/tb/shape", shape.map { .float($0) }) }
        }), bounds: bounds, range: false, unit: "%")
    }
}

// The perspective taking four points to four others.
struct Homography {
    let h: [Double]
    init?(from a: [CGPoint], to b: [CGPoint]) {
        guard a.count == 4, b.count == 4 else { return nil }
        var m = [[Double]](repeating: [Double](repeating: 0, count: 9), count: 8)
        for i in 0..<4 {
            let x = Double(a[i].x), y = Double(a[i].y), u = Double(b[i].x), v = Double(b[i].y)
            m[2 * i] = [x, y, 1, 0, 0, 0, -u * x, -u * y, u]
            m[2 * i + 1] = [0, 0, 0, x, y, 1, -v * x, -v * y, v]
        }
        for c in 0..<8 {
            let best = (c..<8).max { abs(m[$0][c]) < abs(m[$1][c]) }!
            m.swapAt(c, best)
            guard abs(m[c][c]) > 1e-12 else { return nil }
            for r in 0..<8 where r != c {
                let f = m[r][c] / m[c][c]
                for k in c..<9 { m[r][k] -= f * m[c][k] }
            }
        }
        h = (0..<8).map { m[$0][8] / m[$0][$0] } + [1]
    }
    func apply(_ p: CGPoint) -> CGPoint {
        let x = Double(p.x), y = Double(p.y), w = h[6] * x + h[7] * y + h[8]
        return CGPoint(x: (h[0] * x + h[1] * y + h[2]) / w, y: (h[3] * x + h[4] * y + h[5]) / w)
    }
}

// Sound: where the music comes from, how it lines up with the speakers, and tuning the detector by eye. Each band's last 6 s: the model's confidence (the line), the
// threshold it must cross (magenta), and each hit it called (a mark; a bass note on the lows in
// periwinkle); beside it the threshold, the shortest gap between hits and whether the band
// counts at all. Changes apply at once and are kept (Drums.tuning).

import SwiftUI

struct HitsPage: View {
    @ObservedObject var show: Show
    @State private var tuning = Drums.tuning
    @State private var scope = Drums.scope.snapshot()
    @State private var rates = [Double](repeating: 0, count: 4)
    @State private var lastCounts: [Int]?
    @State private var countedAt = Date()
    private let tick = Timer.publish(every: 1.0 / 30, on: .main, in: .common).autoconnect()

    private static let bands: [(String, String)] = [("Lows", "kick"), ("Mids", "snare, clap"), ("Highs", "hats, cymbals")]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                PageHeader(title: "Sound").padding(.bottom, -18)
                HStack(alignment: .top, spacing: 40) {
                    VStack(alignment: .leading, spacing: 8) {
                        SectionLabel(text: "Listening to")
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 8)], alignment: .leading, spacing: 8) {
                            Chip(title: "Spotify on this Mac", chosen: show.soundInput == nil) { show.soundInput = nil }
                            ForEach(show.soundInputs) { i in
                                Chip(title: i.name, chosen: show.soundInput == i.id) { show.soundInput = i.id }
                            }
                        }
                        .onAppear { show.refreshInputs() }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .card()
                SentiaSlider(label: "In time with the speakers", low: .constant(-100), high: $show.trimMs, bounds: -100...400, range: false, unit: " ms")
                    .card()
                HStack {
                    SectionLabel(text: "Hits")
                    Spacer()
                    Chip(title: "Back to the usual", chosen: false) { tuning = Drums.Tuning(); Drums.tuning = tuning }
                }
                .padding(.top, 6)
                ForEach(0..<3, id: \.self) { b in lane(b) }
            }
            .padding(.horizontal, 40)
            .padding(.bottom, 40)
        }
        .onReceive(tick) { _ in
            scope = Drums.scope.snapshot()
            // Hits a minute, over the last few seconds.
            let now = Date()
            if now.timeIntervalSince(countedAt) > 3 {
                if let last = lastCounts {
                    let minutes = now.timeIntervalSince(countedAt) / 60
                    rates = (0..<4).map { Double(scope.counts[$0] - last[$0]) / minutes }
                }
                (lastCounts, countedAt) = (scope.counts, now)
            }
        }
    }

    private func lane(_ b: Int) -> some View {
        HStack(alignment: .top, spacing: 22) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(Self.bands[b].0).font(.sora(14))
                    Text(Self.bands[b].1).font(.soraLight(11)).foregroundColor(Sentia.ink2)
                    Spacer()
                    Text(b == 0 ? "\(Int(rates[0].rounded())) a minute · bass notes \(Int(rates[3].rounded()))" : "\(Int(rates[b].rounded())) a minute")
                        .font(.soraLight(11)).foregroundColor(Sentia.ink2)
                }
                graph(b).frame(height: 96)
            }
            .frame(maxWidth: .infinity)
            VStack(alignment: .leading, spacing: 16) {
                SentiaToggle(title: tuning.on[b] ? "Counts" : "Left out", on: Binding(get: { tuning.on[b] }, set: { tuning.on[b] = $0; Drums.tuning = tuning }))
                SentiaSlider(label: "Threshold", low: .constant(0),
                             high: Binding(get: { Int((tuning.threshold[b] * 100).rounded()) }, set: { tuning.threshold[b] = Float($0) / 100; Drums.tuning = tuning }),
                             bounds: 50...99, range: false, unit: "%")
                SentiaSlider(label: "Gap", low: .constant(0),
                             high: Binding(get: { Int((tuning.gap[b] * 1000).rounded()) }, set: { tuning.gap[b] = Double($0) / 1000; Drums.tuning = tuning }),
                             bounds: 20...400, range: false, unit: " ms")
                if b == 0 {
                    SentiaSlider(label: "Click to go at once", low: .constant(0),
                                 high: Binding(get: { Int(tuning.click.rounded()) }, set: { tuning.click = Float($0); Drums.tuning = tuning }),
                                 bounds: 0...20, range: false, unit: " dB")
                }
            }
            .frame(width: 260)
        }
        .padding(18)
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Sentia.line, lineWidth: 1))
        .opacity(tuning.on[b] ? 1 : 0.5)
    }

    // The confidence line, the threshold, and the hits, oldest on the left.
    private func graph(_ b: Int) -> some View {
        Canvas { ctx, size in
            let c = scope.chances[b], h = scope.hits[b], n = c.count
            guard n > 1 else { return }
            let x = { (i: Int) in CGFloat(i) / CGFloat(n - 1) * size.width }
            let y = { (v: Float) in size.height * (1 - CGFloat(max(0, min(1, v)))) }
            for i in 0..<n where h[i] != 0 {
                let mark = Path(CGRect(x: x(i) - 1, y: 0, width: 2, height: size.height))
                ctx.fill(mark, with: .color(h[i] == 2 ? Sentia.periwinkle.opacity(0.7) : Sentia.magenta))
            }
            var line = Path()
            line.move(to: CGPoint(x: 0, y: y(c[0])))
            for i in 1..<n { line.addLine(to: CGPoint(x: x(i), y: y(c[i]))) }
            ctx.stroke(line, with: .color(Sentia.inkLight.opacity(0.85)), lineWidth: 1.2)
            var bar = Path()
            let ty = y(tuning.threshold[b])
            bar.move(to: CGPoint(x: 0, y: ty))
            bar.addLine(to: CGPoint(x: size.width, y: ty))
            ctx.stroke(bar, with: .color(Sentia.magenta.opacity(0.8)), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
        }
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.black.opacity(0.35)))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }
}

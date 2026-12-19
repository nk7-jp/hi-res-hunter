import SwiftUI

/// How the level is spread over time, after MusicScope's level histogram: a vertical dB scale
/// with one horizontal bar per 1 dB step, and a bracket over the loudness range (LRA).
struct LoudnessHistogramView: View {
    enum Mode: String, CaseIterable, Identifiable {
        case shortTerm = "S", momentary = "M", peak = "TPL"
        var id: Self { self }
    }

    let shortTerm: [Float]
    let momentary: [Float]
    let peak: [Float]
    let integrated: Double
    @AppStorage("histogramMode") private var mode: Mode = .shortTerm

    /// Scale marks, top to bottom; the spacing is not linear so loud levels get more room.
    private static let marks: [Float] = [3, 0, -3, -6, -12, -20, -30, -40, -50, -60]
    private static let markPositions: [CGFloat] = [0, 0.09, 0.17, 0.25, 0.39, 0.54, 0.69, 0.81, 0.91, 1.0]

    static func y(_ db: Float) -> CGFloat {
        if db >= marks[0] { return 0 }
        for i in 1..<marks.count where db >= marks[i] {
            let t = CGFloat((marks[i - 1] - db) / (marks[i - 1] - marks[i]))
            return markPositions[i - 1] + t * (markPositions[i] - markPositions[i - 1])
        }
        return 1
    }

    private var values: [Float] {
        switch mode {
        case .shortTerm: shortTerm
        case .momentary: momentary
        case .peak: peak
        }
    }

    private var color: Color {
        switch mode {
        case .shortTerm: RadarCanvas.loudnessColor
        case .momentary: RadarCanvas.plrColor
        case .peak: RadarCanvas.peakColor
        }
    }

    /// 10th to 95th percentile of the gated short-term loudness, as EBU Tech 3342 defines LRA.
    private var loudnessRange: (Float, Float)? {
        let gate = Float(integrated) - 20
        let v = shortTerm.filter { $0.isFinite && $0 > -70 && $0 > gate }.sorted()
        guard v.count > 10 else { return nil }
        return (v[Int(Double(v.count - 1) * 0.10)], v[Int(Double(v.count - 1) * 0.95)])
    }

    var body: some View {
        VStack(spacing: 4) {
            Picker("", selection: $mode) {
                ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.mini)
            .help("S: 3 秒平均のラウドネス / M: 0.4 秒 / TPL: ピーク")

            Canvas { context, size in
                let labelWidth: CGFloat = 22
                let plot = CGRect(x: labelWidth, y: 4, width: size.width - labelWidth - 26, height: size.height - 8)
                func y(_ db: Float) -> CGFloat { plot.minY + Self.y(db) * plot.height }

                for m in Self.marks {
                    let yy = y(m)
                    context.stroke(Path { $0.move(to: CGPoint(x: plot.minX, y: yy)); $0.addLine(to: CGPoint(x: plot.maxX, y: yy)) },
                                   with: .color(m >= 0 ? Theme.warning.opacity(0.5) : Theme.grid))
                    context.draw(Text("\(Int(m))").font(.system(size: 8, design: .monospaced))
                                    .foregroundStyle(m > 0 ? Theme.warning : Theme.label),
                                 at: CGPoint(x: labelWidth - 3, y: yy), anchor: .trailing)
                }

                // 1 dB bins from +3 down to -60.
                var counts = [Int](repeating: 0, count: 64)
                for v in values where v.isFinite && v > -60.5 {
                    let i = Int((3 - min(3, v)).rounded())
                    if i < counts.count { counts[i] += 1 }
                }
                let top = CGFloat(counts.max() ?? 0)
                if top > 0 {
                    for (i, c) in counts.enumerated() where c > 0 {
                        let db = 3 - Float(i)
                        let y0 = y(db + 0.5), y1 = y(db - 0.5)
                        let w = CGFloat(c) / top * plot.width
                        context.fill(Path(CGRect(x: plot.minX, y: y0, width: w, height: max(1, y1 - y0 - 0.5))),
                                     with: .color(color.opacity(0.85)))
                    }
                }

                // LRA bracket on the right.
                if mode == .shortTerm, let range = loudnessRange {
                    let (lo, hi) = range
                    let x = plot.maxX + 12
                    var b = Path()
                    b.move(to: CGPoint(x: x - 4, y: y(hi))); b.addLine(to: CGPoint(x: x + 4, y: y(hi)))
                    b.move(to: CGPoint(x: x, y: y(hi))); b.addLine(to: CGPoint(x: x, y: y(lo)))
                    b.move(to: CGPoint(x: x - 4, y: y(lo))); b.addLine(to: CGPoint(x: x + 4, y: y(lo)))
                    context.stroke(b, with: .color(Theme.value), lineWidth: 1)
                    context.draw(Text(String(format: "%.1f", hi - lo)).font(.system(size: 8, design: .monospaced))
                                    .foregroundStyle(Theme.value),
                                 at: CGPoint(x: x, y: y(hi) - 2), anchor: .bottom)
                }
            }
        }
    }
}

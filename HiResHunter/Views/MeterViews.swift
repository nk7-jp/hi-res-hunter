import SwiftUI

/// L/R level meter: RMS bar, peak tick, and numeric readouts.
struct LevelMeterView: View {
    let snapshot: AnalysisSnapshot
    private let floor: Float = -60

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                bar(snapshot.left, "L")
                bar(snapshot.right, "R")
                scale
            }
            VStack(alignment: .leading, spacing: 4) {
                row("Peak", snapshot.left.peak.dBFS, snapshot.right.peak.dBFS)
                row("RMS", snapshot.left.rms.dBFS, snapshot.right.rms.dBFS)
                row("True Peak", snapshot.left.truePeak.dBFS, snapshot.right.truePeak.dBFS)
                Divider().overlay(Theme.grid)
                row("Max Peak", snapshot.left.maxPeak.dBFS, snapshot.right.maxPeak.dBFS)
                row("Max TP", snapshot.left.maxTruePeak.dBFS, snapshot.right.maxTruePeak.dBFS,
                    warn: max(snapshot.left.maxTruePeak, snapshot.right.maxTruePeak) > 1)
                HStack {
                    Text("Clips").foregroundStyle(Theme.label)
                    Spacer()
                    Text("\(snapshot.left.clips) / \(snapshot.right.clips)")
                        .foregroundStyle(snapshot.left.clips + snapshot.right.clips > 0 ? Theme.warning : Theme.value)
                }
            }
            .font(.system(size: 11, design: .monospaced))
            // In a narrow window the numbers shrink instead of being cut off at the right edge.
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .frame(minWidth: 0)
            .layoutPriority(1)
        }
    }

    private func fraction(_ v: Float) -> CGFloat {
        guard v.isFinite else { return 0 }
        return CGFloat(min(1, max(0, (v - floor) / -floor)))
    }

    private func bar(_ ch: LevelMeter.Channel, _ name: String) -> some View {
        VStack(spacing: 2) {
            GeometryReader { geo in
                ZStack(alignment: .bottom) {
                    Rectangle().fill(Color.black.opacity(0.4))
                    Rectangle()
                        .fill(LinearGradient(colors: [Theme.accent, .yellow, Theme.warning], startPoint: .bottom, endPoint: .top))
                        .mask(alignment: .bottom) {
                            Rectangle().frame(height: geo.size.height * fraction(ch.rms.dBFS))
                        }
                    Rectangle()
                        .fill(Color.white)
                        .frame(height: 2)
                        .offset(y: -geo.size.height * fraction(ch.peak.dBFS))
                }
            }
            .frame(width: 14)
            Text(name).font(.system(size: 9)).foregroundStyle(Theme.label)
        }
    }

    private var scale: some View {
        GeometryReader { geo in
            ForEach([0, -6, -12, -20, -30, -40, -60], id: \.self) { db in
                Text("\(db)")
                    .font(.system(size: 8))
                    .foregroundStyle(Theme.label)
                    .position(x: 10, y: geo.size.height * (1 - fraction(Float(db))))
            }
        }
        .frame(width: 20)
        .padding(.bottom, 14)
    }

    private func row(_ label: String, _ l: Float, _ r: Float, warn: Bool = false) -> some View {
        HStack {
            Text(label).foregroundStyle(Theme.label)
            Spacer()
            Text("\(Format.dB(l)) / \(Format.dB(r))")
                .foregroundStyle(warn ? Theme.warning : Theme.value)
        }
        .explained(label)
    }
}

/// EBU R128 loudness readouts and streaming-target comparison.
struct LoudnessView: View {
    let snapshot: AnalysisSnapshot
    let onReset: () -> Void

    private struct Target: Identifiable {
        let name: String
        let lufs: Double
        let maxTruePeak: Double
        var id: String { name }
    }

    private let targets = [
        Target(name: "Spotify", lufs: -14, maxTruePeak: -1),
        Target(name: "Apple Music", lufs: -16, maxTruePeak: -1),
        Target(name: "YouTube", lufs: -14, maxTruePeak: -1),
        Target(name: "EBU R128", lufs: -23, maxTruePeak: -1),
    ]

    var body: some View {
        let l = snapshot.loudness
        VStack(alignment: .leading, spacing: 8) {
            // Narrow blocks (the standard layout gives loudness the radar's width) put I and LRA on a second row.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    big("M", l.momentary)
                    big("S", l.shortTerm)
                    big("I", l.integrated, highlight: true)
                    lra(l.range)
                    Spacer(minLength: 0)
                    resetButton
                }
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        big("M", l.momentary)
                        big("S", l.shortTerm)
                        Spacer(minLength: 0)
                        resetButton
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        big("I", l.integrated, highlight: true)
                        lra(l.range)
                    }
                }
            }
            HStack(spacing: 16) {
                small("Max M", l.maxMomentary)
                small("Max S", l.maxShortTerm)
            }
            Divider().overlay(Theme.grid)
            let tp = Double(max(snapshot.left.maxTruePeak, snapshot.right.maxTruePeak).dBFS)
            ForEach(targets) { t in
                HStack {
                    Text(t.name).foregroundStyle(Theme.label)
                    Spacer()
                    if l.integrated.isFinite {
                        let diff = l.integrated - t.lufs
                        Text(String(format: "%+.1f LU", diff))
                            .foregroundStyle(diff > 0.5 ? Theme.peak : Theme.value)
                    } else {
                        Text("—").foregroundStyle(Theme.label)
                    }
                    Image(systemName: tp > t.maxTruePeak ? "exclamationmark.triangle.fill" : "checkmark.circle")
                        .foregroundStyle(tp > t.maxTruePeak ? Theme.warning : Theme.accent)
                        .help("トゥルーピーク上限 \(Int(t.maxTruePeak)) dBTP")
                }
                .font(.system(size: 11, design: .monospaced))
            }
            Text("差はインテグレーテッドと各サービスの基準の差。プラスなら再生時に下げられます。")
                .font(.system(size: 9))
                .foregroundStyle(Theme.label)
        }
    }

    private var resetButton: some View {
        Button(action: onReset) {
            Image(systemName: "arrow.counterclockwise")
        }
        .controlSize(.small)
        .help("インテグレーテッド、最大値、クリップ数をリセット")
    }

    private func lra(_ range: Double) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("LRA").font(.system(size: 10)).foregroundStyle(Theme.label)
            Text(String(format: "%.1f LU", range)).font(.system(size: 15, design: .monospaced)).foregroundStyle(Theme.value)
                .lineLimit(1).fixedSize()
        }
    }

    private func big(_ label: String, _ v: Double, highlight: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.system(size: 10)).foregroundStyle(Theme.label)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(Format.dB(v))
                    .font(.system(size: highlight ? 22 : 15, weight: highlight ? .semibold : .regular, design: .monospaced))
                    .foregroundStyle(highlight ? Theme.accent : Theme.value)
                Text("LUFS").font(.system(size: 9)).foregroundStyle(Theme.label)
            }
            .lineLimit(1)
            .fixedSize()
        }
    }

    private func small(_ label: String, _ v: Double) -> some View {
        HStack(spacing: 4) {
            Text(label).foregroundStyle(Theme.label)
            Text(Format.dB(v)).foregroundStyle(Theme.value)
        }
        .font(.system(size: 11, design: .monospaced))
    }
}

/// Goniometer, phase correlation and L/R, M/S balance.
struct StereoView: View {
    let snapshot: AnalysisSnapshot

    var body: some View {
        HStack(spacing: 12) {
            Canvas { context, size in
                let side = min(size.width, size.height)
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                let r = side / 2
                // Guides: diamond (full scale) and the L / R / M / S axes.
                var guide = Path()
                guide.move(to: CGPoint(x: center.x, y: center.y - r))
                guide.addLine(to: CGPoint(x: center.x + r, y: center.y))
                guide.addLine(to: CGPoint(x: center.x, y: center.y + r))
                guide.addLine(to: CGPoint(x: center.x - r, y: center.y))
                guide.closeSubpath()
                guide.move(to: CGPoint(x: center.x, y: center.y - r)); guide.addLine(to: CGPoint(x: center.x, y: center.y + r))
                guide.move(to: CGPoint(x: center.x - r, y: center.y)); guide.addLine(to: CGPoint(x: center.x + r, y: center.y))
                context.stroke(guide, with: .color(Theme.grid))
                context.draw(Text("L").font(.system(size: 9)).foregroundStyle(Theme.label), at: CGPoint(x: center.x - r / 2 - 6, y: center.y - r / 2 - 6))
                context.draw(Text("R").font(.system(size: 9)).foregroundStyle(Theme.label), at: CGPoint(x: center.x + r / 2 + 6, y: center.y - r / 2 - 6))

                var dots = Path()
                for p in snapshot.vectorscope {
                    let g = snapshot.vectorscopeGain
                    let x = center.x + CGFloat(max(-1, min(1, p.x * g))) * r
                    let y = center.y - CGFloat(max(-1, min(1, p.y * g))) * r
                    dots.addRect(CGRect(x: x, y: y, width: 1.2, height: 1.2))
                }
                context.fill(dots, with: .color(Theme.accent.opacity(0.55)))
                let gainDB = 20 * log10(Double(snapshot.vectorscopeGain))
                context.draw(Text(String(format: "AGC +%.0f dB", gainDB)).font(.system(size: 9)).foregroundStyle(Theme.label),
                             at: CGPoint(x: 0, y: size.height), anchor: .bottomLeading)
            }
            .aspectRatio(1, contentMode: .fit)

            VStack(alignment: .leading, spacing: 10) {
                correlationBar
                balance("L / R", snapshot.stereo.leftRMS, snapshot.stereo.rightRMS)
                balance("M / S", snapshot.stereo.midRMS, snapshot.stereo.sideRMS)
                Spacer()
            }
            .font(.system(size: 11, design: .monospaced))
            .frame(width: 150) // the goniometer takes whatever is left
        }
    }

    private var correlationBar: some View {
        let c = CGFloat(snapshot.stereo.correlation)
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("位相相関").foregroundStyle(Theme.label)
                Spacer()
                Text(String(format: "%+.2f", snapshot.stereo.correlation))
                    .foregroundStyle(c < 0 ? Theme.warning : Theme.value)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.black.opacity(0.4))
                    Rectangle().fill(Theme.grid).frame(width: 1).offset(x: geo.size.width / 2)
                    Circle()
                        .fill(c < 0 ? Theme.warning : Theme.accent)
                        .frame(width: 8, height: 8)
                        .offset(x: (c + 1) / 2 * (geo.size.width - 8))
                }
            }
            .frame(height: 8)
            HStack {
                Text("-1"); Spacer(); Text("0"); Spacer(); Text("+1")
            }
            .font(.system(size: 8))
            .foregroundStyle(Theme.label)
        }
    }

    private func balance(_ label: String, _ a: Float, _ b: Float) -> some View {
        HStack {
            Text(label).foregroundStyle(Theme.label)
            Spacer()
            Text("\(Format.dB(a.dBFS)) / \(Format.dB(b.dBFS))").foregroundStyle(Theme.value)
        }
    }
}

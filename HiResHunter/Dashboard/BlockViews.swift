import AppKit
import SwiftUI

/// Draws one block's content. Each case reads only its own model, so SwiftUI
/// redraws a block only when that model changes.
struct BlockContent: View {
    let kind: BlockKind
    var compact = false
    @Environment(AnalysisEngine.self) private var engine

    var body: some View {
        switch kind {
        case .spectrum: SpectrumBlock(model: engine.spectrumModel)
        case .spectrogram: SpectrogramOrWaterfallBlock(model: engine.spectrogramModel)
        case .level:
            if compact { CompactLevelBlock(model: engine.meterModel) } else { LevelBlock(model: engine.meterModel) }
        case .loudness:
            if compact {
                CompactLoudnessBlock(model: engine.meterModel)
            } else {
                LoudnessBlock(model: engine.meterModel) { engine.resetStatistics() }
            }
        case .stereo: StereoBlock(model: engine.stereoModel)
        case .oscilloscope: OscilloscopeView(model: engine.waveformModel)
        case .spectrumWaterfall:
            VStack(spacing: 4) {
                SpectrumBlock(model: engine.spectrumModel)
                    .frame(maxHeight: .infinity)
                WaterfallBlock(model: engine.spectrogramModel)
                    .frame(maxHeight: .infinity)
            }
        case .radar: RadarBlock(model: engine.radarModel)
        }
    }
}

/// Lower end of the spectrum's dB axis, like MusicScope's "-200dB Mode". Remembered between launches.
enum SpectrumRange {
    static let key = "jp.nk7.HiResHunter.spectrumFloor"
    static let choices = [-60, -90, -120, -200]
}

struct SpectrumBlock: View {
    let model: SpectrumModel
    @AppStorage(SpectrumRange.key) private var floor = -120

    var body: some View {
        var s = AnalysisSnapshot()
        s.spectrum = model.spectrum
        s.spectrumPeak = model.peak
        s.sampleRate = model.sampleRate
        s.fftSize = model.fftSize
        let current = SpectrumRange.choices.contains(floor) ? floor : -120
        return SpectrumView(snapshot: s, floorDB: Float(current))
            .overlay(alignment: .topTrailing) {
                // Text toggles like MusicScope's "-200dB Mode": the chosen one is green.
                TextToggles(choices: SpectrumRange.choices.map { ($0, "\($0) dB") }, selection: $floor,
                            help: "縦軸の下限。-200 dB にすると、とても小さい音やノイズの床まで見える")
                    .padding(4)
            }
    }
}

/// A row of words that work as switches; the chosen one is drawn in the accent colour.
struct TextToggles<Value: Hashable>: View {
    let choices: [(Value, String)]
    @Binding var selection: Value
    var help = ""

    var body: some View {
        HStack(spacing: 8) {
            ForEach(choices, id: \.0) { item in
                let value = item.0
                Button { selection = value } label: {
                    Text(item.1)
                        .font(.system(size: 10, weight: selection == value ? .semibold : .regular))
                        .foregroundStyle(selection == value ? Theme.accent : Theme.label)
                }
                .buttonStyle(.plain)
                .onHover { inside in if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() } }
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(Color.black.opacity(0.35), in: Capsule())
        .help(help)
    }
}

/// The spectrogram block, switchable in place to the waterfall (remembered between launches).
struct SpectrogramOrWaterfallBlock: View {
    let model: SpectrogramModel
    @AppStorage("jp.nk7.HiResHunter.spectrogramWaterfall") private var waterfall = false

    var body: some View {
        Group {
            if waterfall { WaterfallBlock(model: model) } else { SpectrogramBlock(model: model) }
        }
        .overlay(alignment: .topTrailing) {
            TextToggles(choices: [(false, "スペクトログラム"), (true, "ウォーターフォール")], selection: $waterfall,
                        help: "スペクトログラム（縦が周波数で左へ流れる）と、ウォーターフォール（横が周波数で下へ流れる）を切り替える")
                .padding(4)
        }
    }
}

struct SpectrogramBlock: View {
    let model: SpectrogramModel
    var body: some View {
        var s = AnalysisSnapshot()
        s.spectrogram = model.image
        s.sampleRate = model.sampleRate
        return SpectrogramView(snapshot: s)
            .viewing(.spectrogram)
    }
}

struct WaterfallBlock: View {
    let model: SpectrogramModel
    var body: some View {
        WaterfallView(image: model.waterfall, sampleRate: model.sampleRate)
            .viewing(.waterfall)
    }
}

extension View {
    /// Tells the engine this view shows the image, so it is only built while someone looks at it.
    func viewing(_ image: AnalysisEngine.ImageKind) -> some View {
        modifier(ViewingModifier(image: image))
    }
}

private struct ViewingModifier: ViewModifier {
    @Environment(AnalysisEngine.self) private var engine
    let image: AnalysisEngine.ImageKind
    func body(content: Content) -> some View {
        content
            .onAppear { engine.setViewing(image, 1) }
            .onDisappear { engine.setViewing(image, -1) }
    }
}

struct LevelBlock: View {
    let model: MeterModel
    var body: some View {
        var s = AnalysisSnapshot()
        s.left = model.left
        s.right = model.right
        return LevelMeterView(snapshot: s, crest: model.crest, plr: model.plr, balance: model.balance, bitrate: model.bitrate)
    }
}

struct LoudnessBlock: View {
    let model: MeterModel
    let onReset: () -> Void
    var body: some View {
        var s = AnalysisSnapshot()
        s.left = model.left
        s.right = model.right
        s.loudness = model.loudness
        return LoudnessView(snapshot: s, onReset: onReset)
    }
}

struct StereoBlock: View {
    let model: StereoModel
    var body: some View {
        var s = AnalysisSnapshot()
        s.stereo = model.values
        s.vectorscope = model.points
        s.vectorscopeGain = model.gain
        return StereoView(snapshot: s)
    }
}

/// L and R waveforms of the most recent ~2048 samples, overlaid.
struct OscilloscopeView: View {
    let model: WaveformModel

    var body: some View {
        let left = model.left, right = model.right
        Canvas { context, size in
            let mid = size.height / 2
            context.stroke(Path { $0.move(to: CGPoint(x: 0, y: mid)); $0.addLine(to: CGPoint(x: size.width, y: mid)) },
                           with: .color(Theme.grid))
            for db in [-6.0, -20.0] {
                let a = CGFloat(pow(10, db / 20)) * mid
                for yy in [mid - a, mid + a] {
                    context.stroke(Path { $0.move(to: CGPoint(x: 0, y: yy)); $0.addLine(to: CGPoint(x: size.width, y: yy)) },
                                   with: .color(Theme.grid.opacity(0.5)))
                }
            }
            context.stroke(wave(left, size), with: .color(Theme.accent.opacity(0.85)), lineWidth: 1)
            context.stroke(wave(right, size), with: .color(Theme.peak.opacity(0.7)), lineWidth: 1)
            context.draw(Text("L").font(.system(size: 9)).foregroundStyle(Theme.accent), at: CGPoint(x: 4, y: 4), anchor: .topLeading)
            context.draw(Text("R").font(.system(size: 9)).foregroundStyle(Theme.peak), at: CGPoint(x: 16, y: 4), anchor: .topLeading)
        }
    }

    /// One min/max pair per horizontal pixel.
    private func wave(_ samples: [Float], _ size: CGSize) -> Path {
        var p = Path()
        guard samples.count > 1 else { return p }
        let mid = size.height / 2
        let columns = max(1, Int(size.width))
        let perColumn = Double(samples.count) / Double(columns)
        for x in 0..<columns {
            let start = Int(Double(x) * perColumn)
            let end = min(samples.count, max(start + 1, Int(Double(x + 1) * perColumn)))
            var lo: Float = 1, hi: Float = -1
            for i in start..<end { lo = min(lo, samples[i]); hi = max(hi, samples[i]) }
            let top = CGPoint(x: CGFloat(x), y: mid - CGFloat(max(-1, min(1, hi))) * mid)
            let bottom = CGPoint(x: CGFloat(x), y: mid - CGFloat(max(-1, min(1, lo))) * mid)
            if x == 0 { p.move(to: top) } else { p.addLine(to: top) }
            p.addLine(to: bottom)
        }
        return p
    }
}

// MARK: - Compact blocks for the mini panel

struct CompactLevelBlock: View {
    let model: MeterModel
    private let floor: Float = -60

    var body: some View {
        let l = model.left, r = model.right
        VStack(spacing: 3) {
            bar("L", l)
            bar("R", r)
            HStack {
                Text("TP max").foregroundStyle(Theme.label)
                Spacer()
                Text(Format.dB(max(l.maxTruePeak, r.maxTruePeak).dBFS) + " dBTP")
                    .foregroundStyle(max(l.maxTruePeak, r.maxTruePeak) > 1 ? Theme.warning : Theme.value)
            }
            .font(.system(size: 10, design: .monospaced))
        }
    }

    private func fraction(_ v: Float) -> CGFloat {
        guard v.isFinite else { return 0 }
        return CGFloat(min(1, max(0, (v - floor) / -floor)))
    }

    private func bar(_ name: String, _ ch: LevelMeter.Channel) -> some View {
        HStack(spacing: 4) {
            Text(name).font(.system(size: 9)).foregroundStyle(Theme.label).frame(width: 8)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Rectangle().fill(Color.black.opacity(0.4))
                    Rectangle()
                        .fill(LinearGradient(colors: [Theme.accent, .yellow, Theme.warning], startPoint: .leading, endPoint: .trailing))
                        .mask(alignment: .leading) { Rectangle().frame(width: geo.size.width * fraction(ch.rms.dBFS)) }
                    Rectangle().fill(Color.white).frame(width: 2)
                        .offset(x: geo.size.width * fraction(ch.peak.dBFS))
                }
            }
            .frame(height: 6)
            Text(Format.dB(ch.peak.dBFS)).font(.system(size: 9, design: .monospaced)).foregroundStyle(Theme.value)
                .frame(width: 34, alignment: .trailing)
        }
    }
}

struct CompactLoudnessBlock: View {
    let model: MeterModel

    var body: some View {
        let l = model.loudness
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            item("M", l.momentary)
            item("S", l.shortTerm)
            item("I", l.integrated, highlight: true)
            VStack(alignment: .leading, spacing: 0) {
                Text("LRA").font(.system(size: 9)).foregroundStyle(Theme.label)
                Text(String(format: "%.1f", l.range)).font(.system(size: 12, design: .monospaced)).foregroundStyle(Theme.value)
            }
        }
        .lineLimit(1)
        .fixedSize()
    }

    private func item(_ label: String, _ v: Double, highlight: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(label).font(.system(size: 9)).foregroundStyle(Theme.label)
            Text(Format.dB(v))
                .font(.system(size: highlight ? 16 : 12, weight: highlight ? .semibold : .regular, design: .monospaced))
                .foregroundStyle(highlight ? Theme.accent : Theme.value)
        }
    }
}

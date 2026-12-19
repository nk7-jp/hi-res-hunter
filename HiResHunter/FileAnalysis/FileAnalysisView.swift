import SwiftUI
import UniformTypeIdentifiers

/// File mode: drop a file, get a one-screen report.
struct FileAnalysisView: View {
    @Environment(FileAnalysisModel.self) private var model
    @State private var dropTargeted = false
    @State private var importing = false

    var body: some View {
        Group {
            switch model.state {
            case .idle:
                dropZone
            case let .analyzing(name, progress):
                analyzing(name, progress)
            case let .done(report):
                FileReportView(report: report, onOpen: { importing = true })
            case let .failed(message):
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 28)).foregroundStyle(Theme.warning)
                    Text(message).foregroundStyle(Theme.value)
                    Button("別のファイルを開く") { importing = true }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            guard let provider = providers.first else { return false }
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                if let url { DispatchQueue.main.async { model.analyze(url) } }
            }
            return true
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.audio, .data]) { result in
            if case let .success(url) = result { model.analyze(url) }
        }
    }

    private var dropZone: some View {
        VStack(spacing: 14) {
            Image(systemName: "waveform.badge.magnifyingglass")
                .font(.system(size: 44))
                .foregroundStyle(dropTargeted ? Theme.accent : Theme.label)
            Text("ここに音声ファイルをドロップ")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Theme.value)
            Text("WAV・AIFF・FLAC・ALAC・MP3・AAC・DSD（DSF / DFF）")
                .font(.system(size: 11))
                .foregroundStyle(Theme.label)
            Button("ファイルを選ぶ…") { importing = true }
                .keyboardShortcut("o", modifiers: .command)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(dropTargeted ? Theme.accent : Theme.grid, style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
        )
        .padding(24)
    }

    private func analyzing(_ name: String, _ progress: Double) -> some View {
        VStack(spacing: 12) {
            Text(name).foregroundStyle(Theme.value)
            ProgressView(value: progress).frame(width: 320)
            Text("解析中… \(Int(progress * 100))%").font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.label)
            Button("中止") { model.reset() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// One-screen report for an analysed file.
struct FileReportView: View {
    let report: FileReport
    let onOpen: () -> Void
    /// Below this height the cards would overlap, so the report scrolls instead.
    private let minimumHeight: CGFloat = 720

    var body: some View {
        GeometryReader { geo in
            ScrollView(.vertical) {
                content.frame(height: max(geo.size.height, minimumHeight))
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private var content: some View {
        VStack(spacing: 8) {
            header
            HStack(spacing: 8) {
                BlockPanel(title: "Spectrogram（全体・リニア周波数）",
                           explanation: "曲の最初から最後までの周波数の変化。横が時間、縦が周波数。点線が高域の境目。") {
                    FileSpectrogramView(report: report)
                }
                VStack(spacing: 8) {
                    verdictCard
                    bitsCard
                }
                .frame(width: 340)
            }
            .frame(maxHeight: .infinity)
            HStack(spacing: 8) {
                BlockPanel(title: "平均スペクトラム",
                           explanation: "曲全体の平均（緑）と最大（黄）の周波数分布。点線が検出した高域の境目。") { FileSpectrumView(report: report) }
                BlockPanel(title: "ラウドネス・ダイナミクス",
                           explanation: "曲全体の音量と抑揚。数値にカーソルを合わせると意味が出る。") { levelsCard }
                    .frame(width: 300)
                BlockPanel(title: "ステレオ", explanation: Explain.block(.stereo)) { stereoCard }
                    .frame(width: 200)
                BlockPanel(title: "ラウドネスレーダー（1周＝曲全体）", explanation: Explain.block(.radar)) {
                    RadarCanvas(peak: report.peakHistory, shortTerm: report.shortTermHistory,
                                momentary: report.momentaryHistory, head: nil,
                                slotSeconds: report.historyInterval, integrated: report.loudness.integrated)
                }
                .frame(width: 250)
            }
            .frame(height: 250)
            BlockPanel(title: "波形") { WaveformOverview(report: report) }
                .frame(height: 90)
        }
    }

    // MARK: Header

    private var header: some View {
        let i = report.info
        return HStack(spacing: 14) {
            Image(systemName: "doc.waveform").foregroundStyle(Theme.accent)
            Text(i.url.lastPathComponent).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
            Group {
                tag(i.formatName)
                tag(i.isDSD ? String(format: "%.4f MHz", i.fileSampleRate / 1_000_000) : String(format: "%.1f kHz", i.sampleRate / 1000))
                if let b = i.bitsPerSample { tag("\(b) bit") }
                tag(i.channels == 1 ? "モノラル" : "\(i.channels) ch")
                tag(timeString(i.duration))
                tag(String(format: "%.0f kbps", i.bitrateKbps))
            }
            Spacer()
            Text(String(format: "解析 %.1f 秒", report.elapsed)).font(.system(size: 10)).foregroundStyle(Theme.label)
            Button("別のファイル…", action: onOpen)
        }
        .padding(.horizontal, 4)
    }

    private func tag(_ s: String) -> some View {
        Text(s)
            .font(.system(size: 10, design: .monospaced))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Theme.panel, in: Capsule())
            .foregroundStyle(Theme.value)
    }

    private func timeString(_ t: Double) -> String {
        let s = Int(t.rounded())
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    // MARK: Cards

    private var verdictCard: some View {
        let v = report.verdict
        let color: Color = switch v.level {
        case .genuine: Theme.accent
        case .suspicious: Theme.peak
        case .lossy: Theme.warning
        case .unknown: Theme.label
        }
        let icon = switch v.level {
        case .genuine: "checkmark.seal.fill"
        case .suspicious: "questionmark.diamond.fill"
        case .lossy: "xmark.octagon.fill"
        case .unknown: "minus.circle"
        }
        return BlockPanel(title: "ハイレゾ判定",
                          explanation: "高域がどこまで入っているかと、その切れ方から、圧縮音源や低いサンプルレートからの変換を見分ける。目安なので、最後は耳とスペクトログラムで判断する。") {
            VStack(alignment: .leading, spacing: 8) {
                Label(v.title, systemImage: icon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(color)
                Text(v.detail).font(.system(size: 11)).foregroundStyle(Theme.value).fixedSize(horizontal: false, vertical: true)
                if let c = report.cutoffHz {
                    row("高域の境目", String(format: "%.2f kHz", c / 1000))
                    row("落ち込み", report.cutoffSteepness > 0 ? String(format: "%.0f dB", report.cutoffSteepness) : "なだらか")
                }
                Spacer(minLength: 0)
            }
        }
    }

    private var bitsCard: some View {
        BlockPanel(title: "有効ビット数", explanation: Explain.metrics["有効ビット数"]) {
            VStack(alignment: .leading, spacing: 6) {
                if let eff = report.effectiveBits {
                    HStack(alignment: .firstTextBaseline) {
                        Text("\(eff)").font(.system(size: 26, weight: .semibold, design: .monospaced))
                            .foregroundStyle(eff < report.bitsChecked ? Theme.peak : Theme.accent)
                        Text("/ \(report.bitsChecked) bit").foregroundStyle(Theme.label)
                    }
                    Text(eff < report.bitsChecked
                         ? "下位 \(report.bitsChecked - eff) bit が常に 0 です。\(eff) bit の音源を水増しした可能性があります。"
                         : "全ビットが使われています。")
                        .font(.system(size: 10)).foregroundStyle(Theme.value)
                    BitUsageView(usage: report.bitUsage)
                } else {
                    Text(report.info.isDSD ? "DSD は 1 bit なので対象外です。" : "非可逆圧縮なので対象外です。")
                        .font(.system(size: 11)).foregroundStyle(Theme.label)
                    Spacer()
                }
            }
        }
    }

    private var levelsCard: some View {
        let l = report.loudness
        return VStack(alignment: .leading, spacing: 4) {
            row("インテグレーテッド", Format.dB(l.integrated) + " LUFS", highlight: true)
            row("LRA", String(format: "%.1f LU", l.range))
            row("最大モーメンタリ", Format.dB(l.maxMomentary) + " LUFS")
            row("最大ショートターム", Format.dB(l.maxShortTerm) + " LUFS")
            Divider().overlay(Theme.grid)
            row("DR", report.dynamicRange.map { "DR\($0)" } ?? "—", highlight: true)
            row("サンプルピーク", Format.dB(report.samplePeak.dBFS) + " dBFS")
            row("トゥルーピーク", Format.dB(report.truePeak.dBFS) + " dBTP", warn: report.truePeak > 1)
            row("RMS", Format.dB(report.rms.dBFS) + " dBFS")
            row("クレストファクタ", String(format: "%.1f dB", report.crestFactorDB))
            row("クリップ", "\(report.clippedRuns) か所", warn: report.clippedRuns > 0)
        }
    }

    private var stereoCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            row("位相相関", String(format: "%+.2f", report.correlation), warn: report.correlation < 0)
            row("S / M", Format.dB(report.sideToMidDB) + " dB")
            row("L − R", String(format: "%+.2f dB", report.balanceDB))
            Spacer()
        }
    }

    private func row(_ label: String, _ value: String, highlight: Bool = false, warn: Bool = false) -> some View {
        HStack {
            Text(label).foregroundStyle(Theme.label)
            Spacer()
            Text(value).foregroundStyle(warn ? Theme.warning : highlight ? Theme.accent : Theme.value)
        }
        .font(.system(size: 11, design: .monospaced))
        .lineLimit(1)
        .explained(label)
    }
}

/// Bit-by-bit activity, MSB on the left. Used bits sit near 50 %, unused ones at 0.
struct BitUsageView: View {
    let usage: [Double]

    var body: some View {
        Canvas { context, size in
            guard !usage.isEmpty else { return }
            let w = size.width / CGFloat(usage.count)
            for (i, u) in usage.enumerated() {
                let h = CGFloat(min(1, u * 2)) * (size.height - 12)
                let rect = CGRect(x: CGFloat(i) * w + 1, y: size.height - 12 - h, width: max(1, w - 2), height: h)
                context.fill(Path(rect), with: .color(u < 0.001 ? Theme.warning : Theme.accent.opacity(0.8)))
            }
            for i in stride(from: 0, to: usage.count, by: 4) {
                context.draw(Text("\(usage.count - i)").font(.system(size: 8)).foregroundStyle(Theme.label),
                             at: CGPoint(x: CGFloat(i) * w + w / 2, y: size.height), anchor: .bottom)
            }
        }
        .frame(minHeight: 50)
    }
}

/// Whole-file spectrogram with a linear frequency axis and the detected cutoff.
struct FileSpectrogramView: View {
    let report: FileReport

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                SpectrogramLayer(image: report.spectrogram)
                let nyquist = report.info.sampleRate / 2
                let step: Double = nyquist > 50_000 ? 10_000 : 5_000
                ForEach(Array(stride(from: step, to: nyquist, by: step)), id: \.self) { f in
                    let y = geo.size.height * (1 - f / nyquist)
                    Text(Format.hz(f)).font(.system(size: 9)).foregroundStyle(.white.opacity(0.75))
                        .position(x: 18, y: y)
                }
                if let c = report.cutoffHz {
                    let y = geo.size.height * (1 - c / nyquist)
                    Path { $0.move(to: CGPoint(x: 0, y: y)); $0.addLine(to: CGPoint(x: geo.size.width, y: y)) }
                        .stroke(Theme.accent, style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    Text(String(format: "%.1f kHz", c / 1000))
                        .font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.accent)
                        .padding(.horizontal, 4).background(Color.black.opacity(0.6))
                        .position(x: geo.size.width - 40, y: max(10, y - 10))
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 4))
    }
}

/// Average and max spectrum, linear frequency, with the cutoff marked.
struct FileSpectrumView: View {
    let report: FileReport
    private let floorDB: Float = -140

    var body: some View {
        Canvas { context, size in
            let nyquist = report.info.sampleRate / 2
            for db in stride(from: 0, through: Int(floorDB), by: -20) {
                let y = yFor(Float(db), size.height)
                context.stroke(Path { $0.move(to: CGPoint(x: 0, y: y)); $0.addLine(to: CGPoint(x: size.width, y: y)) }, with: .color(Theme.grid))
                context.draw(Text("\(db)").font(.system(size: 9)).foregroundStyle(Theme.label), at: CGPoint(x: 2, y: y + 2), anchor: .topLeading)
            }
            let step: Double = nyquist > 50_000 ? 10_000 : 5_000
            for f in stride(from: step, to: nyquist, by: step) {
                let x = size.width * f / nyquist
                context.stroke(Path { $0.move(to: CGPoint(x: x, y: 0)); $0.addLine(to: CGPoint(x: x, y: size.height)) }, with: .color(Theme.grid))
                context.draw(Text(Format.hz(f)).font(.system(size: 9)).foregroundStyle(Theme.label), at: CGPoint(x: x + 2, y: size.height - 2), anchor: .bottomLeading)
            }
            context.stroke(curve(report.maxSpectrum, size), with: .color(Theme.peak.opacity(0.6)), lineWidth: 1)
            context.stroke(curve(report.averageSpectrum, size), with: .color(Theme.accent), lineWidth: 1.3)
            if let c = report.cutoffHz {
                let x = size.width * c / nyquist
                context.stroke(Path { $0.move(to: CGPoint(x: x, y: 0)); $0.addLine(to: CGPoint(x: x, y: size.height)) },
                               with: .color(Theme.accent), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
            }
        }
    }

    private func yFor(_ db: Float, _ h: CGFloat) -> CGFloat {
        CGFloat(1 - (min(0, max(floorDB, db)) - floorDB) / -floorDB) * h
    }

    private func curve(_ mags: [Float], _ size: CGSize) -> Path {
        var p = Path()
        guard mags.count > 1 else { return p }
        let columns = max(1, Int(size.width))
        for x in 0...columns {
            let lo = x * mags.count / (columns + 1)
            let hi = max(lo + 1, (x + 1) * mags.count / (columns + 1))
            var v: Float = -200
            for b in lo..<min(hi, mags.count) { v = max(v, mags[b]) }
            let pt = CGPoint(x: CGFloat(x), y: yFor(v, size.height))
            if x == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
        }
        return p
    }
}

struct WaveformOverview: View {
    let report: FileReport

    var body: some View {
        Canvas { context, size in
            let n = report.waveformMax.count
            guard n > 0 else { return }
            let mid = size.height / 2
            var p = Path()
            for i in 0..<n {
                let x = CGFloat(i) / CGFloat(n) * size.width
                p.move(to: CGPoint(x: x, y: mid - CGFloat(report.waveformMax[i]) * mid))
                p.addLine(to: CGPoint(x: x, y: mid - CGFloat(report.waveformMin[i]) * mid))
            }
            context.stroke(p, with: .color(Theme.accent.opacity(0.8)), lineWidth: max(1, size.width / CGFloat(n)))
        }
    }
}

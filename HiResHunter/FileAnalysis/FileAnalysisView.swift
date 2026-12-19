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
    @Environment(\.explainMode) private var explain
    /// Below this height the cards would overlap; explanations need more room.
    private var minimumHeight: CGFloat { explain ? 980 : 720 }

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
                BlockPanel(title: "スペクトラム＋スペクトログラム（周波数連動）",
                           explanation: "上は曲全体の平均（緑）と最大（黄）の周波数分布。下はその時間変化で、上から下へ時間が進む。横軸の周波数は上下で共通。点線が高域の境目。カーソルを当てると周波数・レベル・時刻が出る。") {
                    FileLinkedSpectrumView(report: report)
                }
                VStack(spacing: 8) {
                    verdictCard
                    bitsCard
                }
                .frame(width: 340)
            }
            .frame(maxHeight: .infinity)
            HStack(spacing: 8) {
                BlockPanel(title: "ラウドネス・ダイナミクス",
                           explanation: "曲全体の音量と抑揚。数値にカーソルを合わせると意味が出る。") { levelsCard }
                    .frame(minWidth: 280, maxWidth: .infinity)
                BlockPanel(title: "ラウドネス分布",
                           explanation: "曲の中でどの音量がどれだけ続いたか。横に長いほどその音量の時間が長い。S は 3 秒平均、M は 0.4 秒、TPL はピーク。右の括弧が LRA（音量差の幅）。") {
                    LoudnessHistogramView(shortTerm: report.shortTermHistory, momentary: report.momentaryHistory,
                                          peak: report.peakHistory, integrated: report.loudness.integrated)
                }
                .frame(width: 170)
                BlockPanel(title: "ステレオ", explanation: "曲全体の左右の広がり。縦が中央（ミッド）、横が左右の差（サイド）。縦長なら中央に集まった音、丸く広がるほどステレオ感が強い。明るいほどその位置に音が多い。位相相関がマイナスだとモノラルで聴いたときに音が消えやすい。") { stereoCard }
                    .frame(width: 210)
                BlockPanel(title: "ラウドネスレーダー（1周＝曲全体）", explanation: Explain.block(.radar)) {
                    FileRadar(report: report)
                }
                .frame(width: 250)
            }
            .frame(height: explain ? 360 : 250)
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
            row("PLR", String(format: "%.1f dB", report.plrDB))
            row("クリップ", "\(report.clippedRuns) か所", warn: report.clippedRuns > 0)
        }
    }

    private var stereoCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            ZStack {
                SpectrogramLayer(image: report.stereoDensity)
                // Guides: L and R diagonals, as on the realtime goniometer.
                GeometryReader { g in
                    Path { p in
                        p.move(to: .zero); p.addLine(to: CGPoint(x: g.size.width, y: g.size.height))
                        p.move(to: CGPoint(x: g.size.width, y: 0)); p.addLine(to: CGPoint(x: 0, y: g.size.height))
                    }
                    .stroke(Color.white.opacity(0.15), lineWidth: 1)
                    Text("L").position(x: 8, y: 8)
                    Text("R").position(x: g.size.width - 8, y: 8)
                }
                .font(.system(size: 9))
                .foregroundStyle(Theme.label)
            }
            .aspectRatio(1, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .frame(maxWidth: .infinity, maxHeight: 140)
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

/// Average and max spectrum, linear frequency, with the cutoff marked.
struct FileSpectrumView: View {
    let report: FileReport
    /// Shared cursor, 0…1 across the frequency axis.
    var hoverX: CGFloat? = nil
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
            if let hoverX {
                let x = hoverX * size.width
                context.stroke(Path { $0.move(to: CGPoint(x: x, y: 0)); $0.addLine(to: CGPoint(x: x, y: size.height)) },
                               with: .color(Color.white.opacity(0.6)), lineWidth: 1)
                let f = Double(hoverX) * nyquist
                let avg = Self.level(report.averageSpectrum, at: Double(hoverX))
                let mx = Self.level(report.maxSpectrum, at: Double(hoverX))
                let text = Text(FileLinkedSpectrumView.frequency(f) + "\n").foregroundStyle(Theme.value)
                    + Text("平均 " + Format.dB(avg) + " dB\n").foregroundStyle(Theme.accent)
                    + Text("最大 " + Format.dB(mx) + " dB").foregroundStyle(Theme.peak)
                let right = x > size.width - 110
                context.draw(text.font(.system(size: 10, design: .monospaced)),
                             at: CGPoint(x: right ? x - 6 : x + 6, y: 6), anchor: right ? .topTrailing : .topLeading)
            }
        }
    }

    /// Value of a spectrum at 0…1 of the frequency axis, the loudest bin within ±0.25 %.
    static func level(_ mags: [Float], at x: Double) -> Float {
        guard !mags.isEmpty else { return -.infinity }
        let c = Int(x * Double(mags.count))
        let r = max(1, mags.count / 400)
        let lo = max(0, c - r), hi = min(mags.count, c + r + 1)
        return lo < hi ? mags[lo..<hi].max()! : -.infinity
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

/// Spectrum on top and the spectrogram below with frequency across, sharing one frequency axis
/// and one cursor, like MusicScope.
struct FileLinkedSpectrumView: View {
    let report: FileReport
    @State private var hover: CGPoint?   // x: 0…1 frequency, y: 0…1 time (only over the spectrogram)
    @State private var overSpectrogram = false

    var body: some View {
        VStack(spacing: 4) {
            GeometryReader { geo in
                FileSpectrumView(report: report, hoverX: hover?.x)
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        if case .active(let p) = phase {
                            hover = CGPoint(x: min(1, max(0, p.x / max(1, geo.size.width))), y: 0)
                        } else {
                            hover = nil
                        }
                        overSpectrogram = false
                    }
            }
            .frame(maxHeight: .infinity)
            GeometryReader { geo in
                ZStack(alignment: .topLeading) {
                    SpectrogramLayer(image: report.waterfall)
                    if let c = report.cutoffHz {
                        let x = geo.size.width * c / (report.info.sampleRate / 2)
                        Path { $0.move(to: CGPoint(x: x, y: 0)); $0.addLine(to: CGPoint(x: x, y: geo.size.height)) }
                            .stroke(Theme.accent, style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    }
                    if let hover {
                        let x = hover.x * geo.size.width
                        Path { $0.move(to: CGPoint(x: x, y: 0)); $0.addLine(to: CGPoint(x: x, y: geo.size.height)) }
                            .stroke(Color.white.opacity(0.6), lineWidth: 1)
                        if overSpectrogram {
                            let y = hover.y * geo.size.height
                            Path { $0.move(to: CGPoint(x: 0, y: y)); $0.addLine(to: CGPoint(x: geo.size.width, y: y)) }
                                .stroke(Color.white.opacity(0.35), lineWidth: 1)
                            let right = x > geo.size.width - 110
                            readout(at: hover)
                                .position(x: right ? x - 60 : x + 60, y: min(max(26, y), geo.size.height - 26))
                        }
                    }
                }
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    if case .active(let p) = phase {
                        hover = CGPoint(x: min(1, max(0, p.x / max(1, geo.size.width))),
                                        y: min(1, max(0, p.y / max(1, geo.size.height))))
                        overSpectrogram = true
                    } else {
                        hover = nil; overSpectrogram = false
                    }
                }
            }
            .frame(maxHeight: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 4))
        }
    }

    private func readout(at p: CGPoint) -> some View {
        let f = Double(p.x) * report.info.sampleRate / 2
        let t = Double(p.y) * report.info.duration
        let db = report.spectrogramLevel(time: Double(p.y), frequency: Double(p.x))
        return VStack(alignment: .leading, spacing: 1) {
            Text(Self.frequency(f)).foregroundStyle(Theme.value)
            Text(RadarCanvas.clock(t)).foregroundStyle(Theme.value)
            Text((db.map { Format.dB($0) } ?? "-∞") + " dB").foregroundStyle(Theme.peak)
        }
        .font(.system(size: 10, design: .monospaced))
        .padding(4)
        .background(Color.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 3))
    }

    static func frequency(_ f: Double) -> String {
        f >= 1000 ? String(format: "%.2f kHz", f / 1000) : String(format: "%.0f Hz", f)
    }
}

/// The file's radar, with the same line toggles as the realtime block.
struct FileRadar: View {
    let report: FileReport
    @AppStorage("radarShowPLR") private var showPLR = true
    @AppStorage("radarShowMomentary") private var showMomentary = false

    var body: some View {
        RadarCanvas(peak: report.peakHistory, shortTerm: report.shortTermHistory,
                    momentary: report.momentaryHistory, head: nil,
                    slotSeconds: report.historyInterval, integrated: report.loudness.integrated,
                    showPLR: showPLR, showMomentary: showMomentary)
            .contextMenu {
                Toggle("PLR の線", isOn: $showPLR)
                Toggle("モーメンタリの線", isOn: $showMomentary)
            }
    }
}

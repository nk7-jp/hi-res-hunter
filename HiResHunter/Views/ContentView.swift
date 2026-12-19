import SwiftUI

/// Phase 1: a fixed dashboard. Phase 2 replaces this with user-arranged blocks.
struct ContentView: View {
    @Environment(AnalysisEngine.self) private var engine

    var body: some View {
        let snap = engine.snapshot
        VStack(spacing: 8) {
            header
            HStack(spacing: 8) {
                BlockPanel(title: "Spectrum") { SpectrumView(snapshot: snap) }
                BlockPanel(title: "Level") { LevelMeterView(snapshot: snap) }
                    .frame(width: 300)
            }
            .frame(maxHeight: .infinity)
            HStack(spacing: 8) {
                BlockPanel(title: "Spectrogram") { SpectrogramView(snapshot: snap) }
                BlockPanel(title: "Loudness (EBU R128)") {
                    LoudnessView(snapshot: snap) { engine.resetStatistics() }
                }
                .frame(width: 410)
                BlockPanel(title: "Stereo") { StereoView(snapshot: snap) }
                    .frame(width: 360)
            }
            .frame(maxHeight: .infinity)
        }
        .padding(8)
        .background(Theme.background)
        .preferredColorScheme(.dark)
        .frame(minWidth: 1200, minHeight: 640)
        .onAppear { engine.start() }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Text("Hi-Res Hunter")
                .font(.system(size: 13, weight: .bold))
            statusBadge
            if engine.state == .running {
                Text(String(format: "%.1f kHz", engine.snapshot.sampleRate / 1000))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Theme.label)
                    .help("Mac の出力デバイスのサンプルレート")
            }
            Spacer()
            Button(engine.state == .running ? "停止" : "開始") {
                engine.state == .running ? engine.stop() : engine.start()
            }
            .keyboardShortcut(.space, modifiers: [])
        }
        .padding(.horizontal, 4)
    }

    @ViewBuilder private var statusBadge: some View {
        switch engine.state {
        case .running:
            Label("システム音声を解析中", systemImage: "waveform")
                .font(.system(size: 11)).foregroundStyle(Theme.accent)
        case .stopped:
            Label("停止中", systemImage: "pause.circle")
                .font(.system(size: 11)).foregroundStyle(Theme.label)
        case let .failed(message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 11)).foregroundStyle(Theme.warning)
                .help("システム設定 › プライバシーとセキュリティ › 画面収録とシステムオーディオ録音 で許可されているか確認してください")
        }
    }
}

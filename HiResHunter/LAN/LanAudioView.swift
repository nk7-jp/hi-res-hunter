import SwiftUI

/// Popover for sending the Mac's sound to another PC and playing sound from the LAN (VBAN).
struct LanAudioView: View {
    @Environment(LanAudio.self) private var lan
    @Environment(AnalysisEngine.self) private var engine

    var body: some View {
        @Bindable var lan = lan
        VStack(alignment: .leading, spacing: 14) {
            Text("LAN").font(.headline)
            Text("Windows版 Hi-Res Hunter とは解析を、VoiceMeeter とも音（VBAN、圧縮なし）をやりとりできます。")
                .font(.caption).foregroundStyle(.secondary)

            GroupBox("解析を見る・共有する") {
                VStack(alignment: .leading, spacing: 8) {
                    Picker("表示する解析", selection: Binding(get: { engine.viewing?.id ?? "" },
                                                        set: { id in engine.view(engine.remotes.first { $0.id == id }) })) {
                        Text("このMac").tag("")
                        if let v = engine.viewing, !engine.remotes.contains(where: { $0.id == v.id }) {
                            Text("\(v.name)（届いていません）").tag(v.id)
                        }
                        ForEach(engine.remotes) { r in
                            Text("\(r.name)（\(String(format: "%g", r.sampleRate / 1000)) kHz）").tag(r.id)
                        }
                    }
                    .frame(width: 360)
                    .help("同じ LAN で Hi-Res Hunter を開いている PC（「解析を共有」がオン）の解析を、この画面に出す。音は送らない")
                    Toggle("このMacの解析を共有する", isOn: Binding(get: { engine.shareSending }, set: { engine.shareSending = $0 }))
                        .toggleStyle(.switch)
                        .help("数値とグラフを同じ LAN のほかの PC に見せる（音そのものは送らない）")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(4)
            }

            GroupBox("このMacの音を送る") {
                VStack(alignment: .leading, spacing: 8) {
                    Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                        GridRow {
                            Text("宛先")
                            TextField("例 10.0.0.10", text: $lan.sendTo)
                                .frame(width: 160)
                                .onSubmit { lan.restartSending() }
                                .help("送る相手の IP。Windows版なら、ミキサーの「入力を追加」に LAN として出てくる")
                        }
                        GridRow {
                            Text("名前")
                            TextField("Mac", text: $lan.sendName)
                                .frame(width: 160)
                                .onSubmit { lan.restartSending() }
                                .help("ストリーム名（16 文字まで）。受け取る側はこの名前で選ぶ")
                        }
                    }
                    Toggle("送る", isOn: Binding(get: { lan.isSending }, set: { $0 ? lan.startSending() : lan.stopSending() }))
                        .toggleStyle(.switch)
                    status(lan.sendStatus)
                    Text("Mac で鳴っている音（このアプリが受け取って鳴らしている音は除く）を送ります。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(4)
            }

            GroupBox("LANの音を受け取って鳴らす") {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle("受け取る", isOn: Binding(get: { lan.isReceiving }, set: { $0 ? lan.startReceiving() : lan.stopReceiving() }))
                        .toggleStyle(.switch)
                    if lan.isReceiving {
                        Picker("流れ", selection: $lan.selected) {
                            if !lan.streams.contains(where: { $0.id == lan.selected }) {
                                Text(lan.selected.isEmpty ? "まだ届いていません" : "\(lan.selected)（届いていません）").tag(lan.selected)
                            }
                            ForEach(lan.streams) { Text($0.label).tag($0.id) }
                        }
                        .frame(width: 360)
                    }
                    Picker("遅れ", selection: $lan.latency) {
                        ForEach(LanAudio.Latency.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 280)
                    .help("受け取った音をためる時間。短いほど映像とずれないが、Wi-Fi だと途切れやすい")
                    HStack {
                        Text("音量")
                        Slider(value: $lan.volume, in: 0...1).frame(width: 160)
                        meter(lan.receivePeak)
                    }
                    status(lan.receiveStatus)
                    Text("Windows版ではミキサーの「LANに送る 宛先」に、この Mac の IP を入れてください。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(4)
            }
        }
        .padding(16)
        .frame(width: 440)
    }

    @ViewBuilder private func status(_ text: String) -> some View {
        if !text.isEmpty {
            Text(text).font(.caption).foregroundStyle(Theme.label).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func meter(_ peak: Float) -> some View {
        let db = peak > 0 ? 20 * log10(peak) : -60
        let fraction = CGFloat(max(0, min(1, 1 + db / 60)))
        return GeometryReader { g in
            ZStack(alignment: .leading) {
                Rectangle().fill(Color.white.opacity(0.08))
                Rectangle().fill(db > -0.1 ? Theme.warning : Theme.accent).frame(width: g.size.width * fraction)
            }
        }
        .frame(width: 100, height: 6)
    }
}

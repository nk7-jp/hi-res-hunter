import SwiftUI

extension EnvironmentValues {
    /// Show plain-language explanations under each block's title.
    @Entry var explainMode = false
    /// Spectrum views react to hover / zoom / pan (off in the mini panel, where dragging moves the panel).
    @Entry var interactiveFrequencyViews = true
}

/// Plain-language explanations for blocks and numbers (shown in explain mode and as tooltips).
enum Explain {
    static func block(_ kind: BlockKind) -> String {
        switch kind {
        case .spectrum:
            "音を周波数ごとに分けた強さ。左が低音、右が高音。黄色い線は少し前までの最大値。⌥+スクロールかピンチで拡大、ドラッグで移動、ダブルクリックで元に戻る。"
        case .spectrogram:
            "スペクトラムの時間変化。横が時間（右が今）、縦が周波数、明るいほど強い。上のほうが急に暗くなる高さが、その音源の高域の限界。"
        case .spectrumWaterfall:
            "上がスペクトラム、下が時間の流れ（上が今）。横軸の周波数は上下でそろっていて、拡大や移動も連動する。"
        case .level:
            "左右それぞれの音量の針。ピークは一瞬の最大、RMS は平均的な大きさ。0 dBFS を超えると音が割れる。"
        case .loudness:
            "人の耳に近い重み付けで測った音量（LUFS）。M は 0.4 秒、S は 3 秒、I は曲全体の平均。配信サービスは I をおよそ -14 LUFS にそろえる。"
        case .stereo:
            "左右の広がり。中央に縦長なら真ん中に集まった音、横に広がるほどステレオ感が強い。位相相関がマイナスだとモノラルで聴いたときに音が消えやすい。"
        case .oscilloscope:
            "音の波形そのもの。上下の振れ幅が音量。L が緑、R が黄。"
        case .radar:
            "音量の時間変化を 12 時から時計回りに描いたもの。外側ほど大きい音。緑がピーク（0 dB に届くと赤）、橙が 3 秒平均のラウドネス（ショートターム）、水色が PLR（ピークとラウドネスの差。内側ほど差が大きく、メリハリがある）。カーソルを当てるとその時刻の値が出る。右クリックで線の表示を変えられる（リアルタイムでは 1 周の長さも）。"
        }
    }

    static let metrics: [String: String] = [
        "Peak": "サンプルの最大値。0 dBFS が上限。",
        "RMS": "平均的な音の大きさ。リアルタイムでは直近 0.3 秒、ファイル解析では曲全体の値。",
        "True Peak": "サンプルの間の本当の山の高さ。再生時に 0 dBTP を超えると割れることがある。",
        "Max Peak": "測り始めてからのピークの最大。",
        "Max TP": "測り始めてからのトゥルーピークの最大。-1 dBTP 以下が配信の目安。",
        "Clips": "0 dBFS に張り付いたサンプルの数。多いと音割れの可能性。",
        "LRA": "ラウドネスレンジ。曲の中の音量差の大きさ。小さいほど音量が一定。",
        "DR": "ダイナミックレンジ（TT DR 方式）。大きいほど抑揚が残っている。DR6 以下は音圧競争で潰れ気味。",
        "クレストファクタ": "ピークと平均（RMS）の差を 0.05 秒ごとに測った平均。大きいほどメリハリがある。MusicScope と同じ考え方。",
        "PLR": "ピークとラウドネスの差（Peak to Loudness Ratio）の平均。大きいほど音圧で潰されていない。8 以下は詰め込み気味。",
        "位相相関": "+1 は左右が同じ（モノラル）、0 は無関係、マイナスは逆相。",
        "S / M": "サイド（左右の差）とミッド（中央）の比。大きいほど広がりが強い。",
        "有効ビット数": "実際に使われているビット数。24 bit ファイルでも下位が全部 0 なら、中身は 16 bit。",
        "インテグレーテッド": "曲全体の平均ラウドネス。配信サービスはこれを -14 LUFS 前後にそろえて再生する。",
        "最大モーメンタリ": "0.4 秒ごとのラウドネスの最大。一瞬の大きさ。",
        "最大ショートターム": "3 秒ごとのラウドネスの最大。サビなどの大きさ。",
        "サンプルピーク": "サンプルの最大値。0 dBFS が上限。",
        "トゥルーピーク": "サンプルの間の本当の山の高さ。0 dBTP を超えると再生時に割れることがある。",
        "クリップ": "0 dBFS に 3 サンプル以上張り付いた箇所の数。音割れの可能性。",
        "L − R": "左右の音量差。プラスなら左が大きい。",
        "落ち込み": "境目の前後 1 kHz での音量の落ち方。大きいほどスパッと切れている（圧縮やフィルターの跡）。",
        "直近Crest": "直近 3 秒のピークと RMS の差。大きいほど音の強弱（アタック）が残っている。強く圧縮された曲は 6〜8 dB 前後。",
        "直近PLR": "直近 3 秒のトゥルーピークとショートタームラウドネスの差。大きいほどダイナミクスが豊か。8 LU を下回ると音圧を上げた曲。",
        "バランス": "直近 3 秒の左右の RMS の差。3 dB 以上ずれていると色が変わる。",
        "推定音源": "直近 30 秒の高域の切れ方から、元の音源の圧縮の度合いを推定。MP3・AAC はビットレートが低いほど低い周波数から上を捨てる（128 kbps で約 16 kHz、320 kbps で約 20 kHz）。音の中身からの推定なので、320 kbps とロスレスの見分けや、高域の少ない曲では外れることがある。",
        "高域の境目": "平均スペクトルで信号がある一番高い周波数。16 kHz や 20 kHz でスパッと切れるのは圧縮音源の特徴。",
    ]
}

extension View {
    /// Shows the explanation for `label` in a small bubble while the pointer rests on the row.
    /// The system tooltip (`help`) proved unreliable inside the scrolling report, so this draws its own.
    @ViewBuilder func explained(_ label: String) -> some View {
        if let text = Explain.metrics[label] {
            modifier(ExplainedModifier(text: text))
        } else {
            self
        }
    }
}

private struct ExplainedModifier: ViewModifier {
    let text: String
    @State private var hovering = false
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .background(hovering ? Color.white.opacity(0.05) : .clear)
            .onHover { inside in
                hovering = inside
                if inside {
                    // A short delay, so moving the pointer across the card doesn't flash bubbles.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        if hovering { shown = true }
                    }
                } else {
                    shown = false
                }
            }
            .popover(isPresented: $shown, arrowEdge: .leading) {
                Text(text)
                    .font(.system(size: 12))
                    // The popover inherits the row's one-line, shrink-to-fit settings; undo them.
                    .lineLimit(nil)
                    .minimumScaleFactor(1)
                    .frame(width: 260, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(10)
            }
    }
}

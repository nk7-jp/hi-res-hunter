using HiResHunter.Core;

namespace HiResHunter.App.Views;

/// <summary>説明モードとカーソルの説明に出す文。Mac 版と同じ。</summary>
public static class Explanations
{
    public static string Title(BlockKind kind) => kind switch
    {
        BlockKind.Spectrum => "スペクトラム",
        BlockKind.Radar => "ラウドネスの履歴",
        BlockKind.Level => "レベル",
        BlockKind.Spectrogram => "スペクトログラム",
        BlockKind.Loudness => "ラウドネス",
        BlockKind.Stereo => "ステレオ",
        BlockKind.Apps => "アプリごとの音量",
        _ => kind.ToString(),
    };

    public static string Block(BlockKind kind) => kind switch
    {
        BlockKind.Spectrum => "音を周波数ごとに分けた強さ。左が低音、右が高音。黄色い線は少し前までの最大値。右クリックで対数とリニアを切り替え。",
        BlockKind.Spectrogram => "スペクトラムの時間変化。横が時間（右が今）、縦が周波数、明るいほど強い。上のほうが急に暗くなる高さが、その音源の高域の限界。",
        BlockKind.Level => "左右それぞれの音量の針。ピークは一瞬の最大、RMS は平均的な大きさ。0 dBFS を超えると音が割れる。",
        BlockKind.Loudness => "人の耳に近い重み付けで測った音量（LUFS）。M は 0.4 秒、S は 3 秒、I は曲全体の平均。配信サービスは I をおよそ -14 LUFS にそろえる。",
        BlockKind.Stereo => "左右の広がり。中央に縦長なら真ん中に集まった音、横に広がるほどステレオ感が強い。位相相関がマイナスだとモノラルで聴いたときに音が消えやすい。",
        BlockKind.Apps => "取り込んでいる出力デバイスに音を出しているアプリと、それぞれの音量・ミュート。Windows の音量ミキサーと同じ設定なので、ここで変えるとそちらも変わる。メーターは各アプリの音の大きさ。",
        BlockKind.Radar => "音量の時間変化を 12 時から時計回りに描いたもの。外側ほど大きい音。緑がピーク（0 dB に届くと赤）、橙が 3 秒平均のラウドネス（ショートターム）、水色が PLR（ピークとラウドネスの差。内側ほど差が大きく、メリハリがある）。カーソルを当てるとその時刻の値が出る。右クリックで線の表示と 1 周の長さを変えられる。",
        _ => "",
    };

    public const string Capture =
        "Windows が混ぜたあとの音（共有モード）を取り込んでいます。周波数の上限は、取り込むデバイスの形式（サウンド設定の「既定の形式」）で決まります。" +
        "排他モードや ASIO で再生した音は Windows を通らないので取り込めません。VB-Audio などの仮想デバイスに流している場合は、そのデバイスを選んでください。";

    public static readonly Dictionary<string, string> Metrics = new()
    {
        ["Peak"] = "サンプルの最大値。0 dBFS が上限。",
        ["RMS"] = "平均的な音の大きさ（直近 0.3 秒）。",
        ["True Peak"] = "サンプルの間の本当の山の高さ。再生時に 0 dBTP を超えると割れることがある。",
        ["Max Peak"] = "測り始めてからのピークの最大。",
        ["Max TP"] = "測り始めてからのトゥルーピークの最大。-1 dBTP 以下が配信の目安。",
        ["Clips"] = "0 dBFS に張り付いたサンプルの数。多いと音割れの可能性。",
        ["LRA"] = "ラウドネスレンジ。曲の中の音量差の大きさ。小さいほど音量が一定。",
        ["M"] = "モーメンタリ。直近 0.4 秒のラウドネス。",
        ["S"] = "ショートターム。直近 3 秒のラウドネス。",
        ["I"] = "インテグレーテッド。測り始めてからの平均ラウドネス。配信サービスはこれを -14 LUFS 前後にそろえて再生する。",
        ["Max M"] = "0.4 秒ごとのラウドネスの最大。一瞬の大きさ。",
        ["Max S"] = "3 秒ごとのラウドネスの最大。サビなどの大きさ。",
        ["位相相関"] = "+1 は左右が同じ（モノラル）、0 は無関係、マイナスは逆相。",
        ["L / R"] = "左右それぞれの平均の大きさ（直近 0.3 秒）。",
        ["M / S"] = "ミッド（中央）とサイド（左右の差）の大きさ。サイドが大きいほど広がりが強い。",
        ["配信"] = "差はインテグレーテッドと各サービスの基準の差。プラスなら再生時に下げられる。印はトゥルーピークが -1 dBTP 以下か。",
    };
}

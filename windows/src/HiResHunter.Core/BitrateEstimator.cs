namespace HiResHunter.Core;

/// <summary>直近 30 秒の音から推定した、元の音源の圧縮の度合い。</summary>
/// <param name="Title">「MP3 / AAC 192〜256 kbps 相当」など。</param>
/// <param name="Detail">根拠をひとことで。</param>
/// <param name="CutoffHz">高域の上限（音がなければ null）。</param>
/// <param name="Confidence">0 = 測定中・判定できない、1 = 低、2 = 中、3 = 高。</param>
/// <param name="Seconds">推定に使った、音のあった秒数（最大 30）。</param>
/// <param name="Lossy">非可逆圧縮らしければ true、ロスレスらしければ false、分からなければ null。</param>
public sealed record BitrateGuess(string Title, string Detail, double? CutoffHz, int Confidence, int Seconds, bool? Lossy)
{
    public static readonly BitrateGuess Waiting = new("測定中…", "音が鳴ると、直近 30 秒から推定します。", null, 0, 0, null);

    public string ConfidenceText => Confidence switch { 3 => "確からしさ 高", 2 => "確からしさ 中", 1 => "確からしさ 低", _ => "" };
}

/// <summary>
/// 再生中の音の直近 30 秒から、元の音源のビットレートを推定する。
///
/// MP3・AAC などの非可逆圧縮は、ビットレートが低いほど低い周波数から上を捨てる（LAME なら 128 kbps で約 16 kHz、
/// 192 kbps で約 19 kHz、320 kbps で約 20 kHz）。そこで、1 秒ごとに平均したスペクトルを 30 秒ぶん持ち、
/// 高域が壁のように落ちる位置と、その壁の高さ・ぶれの少なさから推定する。
/// 音の中身からの推定なので、320 kbps とロスレスの見分けや、もともと高域の少ない曲では外れることがある。
/// </summary>
public sealed class BitrateEstimator
{
    public const int WindowSeconds = 30;
    private const double BandHz = 100;
    private const int MinSeconds = 5;

    private sealed class Slot
    {
        public double[] Sum = [];
        public int Count;
        public double SampleRate;
    }

    private readonly Queue<Slot> _slots = new();
    private Slot _current = new();
    private double _slotStarted = double.NaN;
    private double _sampleRate;

    /// <summary>スペクトルを 1 列足す。</summary>
    /// <param name="spectrumDb">0 Hz からナイキストまでの dBFS（FFT のビンでも、間引いたものでもよい）。</param>
    /// <param name="sampleRate">サンプリング周波数。</param>
    /// <param name="timeSeconds">単調に増える時刻（秒）。</param>
    public void Add(ReadOnlySpan<float> spectrumDb, double sampleRate, double timeSeconds)
    {
        if (spectrumDb.Length < 32 || sampleRate <= 0) return;
        if (sampleRate != _sampleRate) { Reset(); _sampleRate = sampleRate; }

        double binHz = sampleRate / 2 / spectrumDb.Length;
        int bands = (int)(sampleRate / 2 / BandHz);
        if (_current.Sum.Length != bands) _current = new Slot { Sum = new double[bands], SampleRate = sampleRate };

        // 帯域ごとの平均（dB）。中域が鳴っていない列（無音・曲間）は数えない。
        Span<double> col = bands <= 1024 ? stackalloc double[bands] : new double[bands];
        for (int b = 0; b < bands; b++)
        {
            int lo = (int)(b * BandHz / binHz), hi = Math.Max(lo + 1, (int)((b + 1) * BandHz / binHz));
            hi = Math.Min(hi, spectrumDb.Length);
            if (lo >= hi) { col[b] = b > 0 ? col[b - 1] : -200; continue; }
            double s = 0;
            for (int i = lo; i < hi; i++) s += Math.Max(-200, spectrumDb[i]);
            col[b] = s / (hi - lo);
        }
        double mid = 0;
        int m0 = (int)(1000 / BandHz), m1 = (int)(4000 / BandHz);
        for (int b = m0; b < m1; b++) mid += col[b];
        mid /= m1 - m0;

        if (double.IsNaN(_slotStarted)) _slotStarted = timeSeconds;
        if (mid > -90)
        {
            for (int b = 0; b < bands; b++) _current.Sum[b] += col[b];
            _current.Count++;
        }
        if (timeSeconds - _slotStarted >= 1)
        {
            if (_current.Count > 0)
            {
                _slots.Enqueue(_current);
                while (_slots.Count > WindowSeconds) _slots.Dequeue();
            }
            _current = new Slot { Sum = new double[bands], SampleRate = sampleRate };
            _slotStarted = timeSeconds;
        }
    }

    public void Reset()
    {
        _slots.Clear();
        _current = new Slot();
        _slotStarted = double.NaN;
    }

    /// <summary>いまの推定。</summary>
    public BitrateGuess Estimate()
    {
        int seconds = _slots.Count;
        if (seconds < MinSeconds)
            return seconds == 0 ? BitrateGuess.Waiting
                : BitrateGuess.Waiting with { Detail = $"音のあった {seconds} 秒ぶん。{MinSeconds} 秒たまると推定します。", Seconds = seconds };

        int bands = _slots.Peek().Sum.Length;
        var avg = new double[bands];
        int total = 0;
        foreach (var s in _slots)
        {
            if (s.Sum.Length != bands) continue;
            for (int b = 0; b < bands; b++) avg[b] += s.Sum[b];
            total += s.Count;
        }
        for (int b = 0; b < bands; b++) avg[b] /= total;

        var (cutoff, drop) = DetectCutoff(avg, BandHz);
        if (cutoff is null) return BitrateGuess.Waiting with { Seconds = seconds };

        // 1 秒ごとの壁の位置のぶれ。非可逆圧縮の壁はほぼ動かない。
        var perSlot = new List<double>();
        foreach (var s in _slots)
        {
            if (s.Sum.Length != bands || s.Count == 0) continue;
            var one = new double[bands];
            for (int b = 0; b < bands; b++) one[b] = s.Sum[b] / s.Count;
            var (c, d) = DetectCutoff(one, BandHz);
            if (c is { } v && d > 0) perSlot.Add(v);
        }
        double spread = perSlot.Count >= 3 ? Spread(perSlot) : double.PositiveInfinity;
        double steadyShare = (double)perSlot.Count / seconds;

        return Classify(cutoff.Value, drop, _sampleRate, seconds, spread, steadyShare);
    }

    internal static BitrateGuess Classify(double cutoff, double drop, double sampleRate, int seconds, double spread, double steadyShare)
    {
        double nyquist = sampleRate / 2;
        string kHz = $"{cutoff / 1000:0.0} kHz";
        bool wall = drop >= 20;
        int conf = !wall ? 2 : drop >= 35 && spread < 400 && steadyShare > 0.6 ? 3 : drop >= 25 ? 2 : 1;
        if (seconds < 15) conf = Math.Min(conf, wall ? 2 : 1);

        if (wall && cutoff < 21_200)
        {
            // 16 kHz より上は、エンコーダーによって同じビットレートでも残す高さが違う（Apple の AAC 128 kbps は
            // 約 17.6 kHz まで残す）。非可逆なのは確かでも、ビットレートの数字は「中」までにする。
            if (cutoff >= 16_400) conf = Math.Min(conf, 2);
            string rate = cutoff switch
            {
                < 11_500 => "96 kbps 以下",
                < 14_500 => "96〜128 kbps",
                < 16_400 => "128 kbps 前後",
                < 18_200 => "128〜192 kbps",
                < 19_400 => "192〜256 kbps",
                < 20_300 => "256〜320 kbps",
                _ => "320 kbps 前後",
            };
            return new($"MP3 / AAC {rate} 相当", $"{kHz} より上が壁のように切れています（{drop:0} dB）。非可逆圧縮の典型的な形です。",
                cutoff, conf, seconds, true);
        }
        if (wall && cutoff < nyquist - 600)
        {
            // 44.1 / 48 kHz の音源を高いレートで鳴らすと、元のナイキストの手前に壁ができる。
            double? source = new[] { 44_100.0, 48_000, 88_200, 96_000 }.Where(r => r < sampleRate * 0.95)
                .Cast<double?>().FirstOrDefault(r => cutoff <= r!.Value / 2 * 1.02 && cutoff >= r.Value / 2 * 0.9);
            string from = source is { } s ? $"{s / 1000:0.#} kHz の音源" : $"{kHz} までの音源";
            return new($"ロスレスらしい（{from}）", $"{kHz} まで音があり、そこで切れています。{from}を {sampleRate / 1000:0.#} kHz で鳴らしている形です。",
                cutoff, Math.Min(conf, 2), seconds, false);
        }
        if (cutoff >= 21_000)
        {
            bool hiRes = cutoff > 24_500;
            return new(hiRes ? "ハイレゾ（ロスレス）らしい" : "ロスレスらしい（320 kbps の可能性も）",
                hiRes ? $"{kHz} まで音があります。ハイレゾの音源らしい形です。"
                      : $"{kHz} まで音があり、はっきりした切れ目がありません。高いビットレートの圧縮とは見分けにくいことがあります。",
                cutoff, hiRes ? Math.Min(conf, 2) : 1, seconds, false);
        }
        return new("判定しにくい曲", $"{kHz} あたりで自然に小さくなっています。高域の少ない曲で、切れ目が見えません。", cutoff, 0, seconds, null);
    }

    private static double Spread(List<double> v)
    {
        var s = v.OrderBy(x => x).ToArray();
        return s[(int)(s.Length * 0.8)] - s[(int)(s.Length * 0.2)];
    }

    /// <summary>
    /// 高域の止まる位置を探す（ファイル解析の判定と同じ考え方）。壁（約 1 kHz で 20 dB 以上落ち、上はずっと低い）が
    /// あればその位置と高さ、なければ信号がノイズに埋もれる位置と 0 を返す。
    /// </summary>
    internal static (double? Hz, double Drop) DetectCutoff(double[] bandsDb, double bandHz)
    {
        int n = bandsDb.Length;
        if (n < 40) return (null, 0);
        var sums = new double[n + 1];
        for (int i = 0; i < n; i++) sums[i + 1] = sums[i] + bandsDb[i];
        int Bin(double hz) => Math.Clamp((int)(hz / bandHz), 0, n);
        double Mean(double from, double to)
        {
            int lo = Math.Min(Bin(from), n - 1), hi = Math.Max(lo + 1, Bin(to));
            return (sums[hi] - sums[lo]) / (hi - lo);
        }

        double nyquist = n * bandHz;
        double reference = Mean(1000, 4000);
        if (reference < -110) return (null, 0);

        (double Hz, double Drop)? wall = null;
        double loudestAbove = double.NegativeInfinity;
        for (double f = Math.Floor((nyquist - 1100) / 100) * 100; f >= 8000; f -= 100)
        {
            double below = Mean(f - 1000, f - 200), above = Mean(f + 200, f + 1000);
            loudestAbove = Math.Max(loudestAbove, above);
            double drop = below - above;
            if (drop >= 20 && below - loudestAbove >= 15 && drop > (wall?.Drop ?? 0)) wall = (f, drop);
        }
        if (wall is { } w) return (w.Hz, w.Drop);

        var levels = new List<(double Hz, double Level)>();
        for (double f = 1000; f < nyquist - 250; f += 250) levels.Add((f, Mean(f, f + 250)));
        double floor = levels.Select(l => l.Level).OrderBy(x => x).ElementAt(levels.Count / 20);
        bool dense = reference > -100;
        var top = levels.LastOrDefault(l => l.Level > floor + 3 || (dense && l.Level > reference - 40));
        return (Math.Min(nyquist, (top.Hz == 0 ? nyquist : top.Hz) + 250), 0);
    }
}

namespace HiResHunter.Core;

/// <summary>入力 1 本の設定。保存するので、値だけを持つ。</summary>
public sealed class StripSettings
{
    /// <summary>Windows のデバイス ID</summary>
    public string DeviceId { get; set; } = "";
    public string Name { get; set; } = "";
    /// <summary>出力デバイスで鳴っている音を取り込む（ループバック）か、入力デバイス（マイク・VB-CABLE Output など）か</summary>
    public bool Loopback { get; set; }
    public double GainDb { get; set; }
    public bool Mute { get; set; }
    public double LowDb { get; set; }
    public double MidDb { get; set; }
    public double HighDb { get; set; }
    public bool Compressor { get; set; }
    public double ThresholdDb { get; set; } = -18;
    public double Ratio { get; set; } = 4;
    /// <summary>LAN から VBAN で受け取る入力（DeviceId は使わず、StreamName と送り元で選ぶ）</summary>
    public bool Vban { get; set; }
    public string StreamName { get; set; } = "";
    /// <summary>送り元の IP。空ならどこからでも</summary>
    public string Source { get; set; } = "";
}

/// <summary>
/// 入力 1 本ぶんの音の加工: 音量、3 バンドの EQ（100 Hz・1 kHz・8 kHz）、コンプ（左右連動）、ミュート。
/// 設定はいつ書き換えてもよく、次の処理から反映する。
/// </summary>
public sealed class StripProcessor
{
    private readonly double _rate;
    private Biquad _lowL, _lowR, _midL, _midR, _highL, _highR;
    private (double, double, double) _eqKey = (double.NaN, 0, 0);
    private double _env; // コンプの検出値（線形）

    public StripProcessor(double sampleRate, StripSettings settings)
    {
        _rate = sampleRate;
        Settings = settings;
    }

    public StripSettings Settings { get; }
    /// <summary>直近の処理での加工後のピーク（線形）</summary>
    public float Peak { get; private set; }
    /// <summary>直近の処理でのコンプの下げ幅（dB、0 以下）</summary>
    public float GainReductionDb { get; private set; }

    public void Process(Span<float> left, Span<float> right)
    {
        var s = Settings;
        if (_eqKey != (s.LowDb, s.MidDb, s.HighDb)) RebuildEq();
        bool eq = s.LowDb != 0 || s.MidDb != 0 || s.HighDb != 0;
        double gain = s.Mute ? 0 : Math.Pow(10, s.GainDb / 20);
        double attack = Math.Exp(-1 / (0.010 * _rate)), release = Math.Exp(-1 / (0.150 * _rate));
        double threshold = Math.Pow(10, s.ThresholdDb / 20), slope = 1 - 1 / Math.Max(1, s.Ratio);
        float peak = 0, minGain = 1;
        for (int i = 0; i < left.Length; i++)
        {
            double l = left[i], r = right[i];
            if (eq)
            {
                l = _highL.Process(_midL.Process(_lowL.Process(l)));
                r = _highR.Process(_midR.Process(_lowR.Process(r)));
            }
            double g = gain;
            if (s.Compressor)
            {
                double x = Math.Max(Math.Abs(l), Math.Abs(r));
                _env = x > _env ? attack * _env + (1 - attack) * x : release * _env + (1 - release) * x;
                if (_env > threshold)
                {
                    double over = 20 * Math.Log10(_env / threshold);
                    double cg = Math.Pow(10, -over * slope / 20);
                    g *= cg;
                    if (cg < minGain) minGain = (float)cg;
                }
            }
            l *= g; r *= g;
            left[i] = (float)l;
            right[i] = (float)r;
            peak = Math.Max(peak, (float)Math.Max(Math.Abs(l), Math.Abs(r)));
        }
        Peak = peak;
        GainReductionDb = (float)(20 * Math.Log10(minGain));
    }

    private void RebuildEq()
    {
        var s = Settings;
        _eqKey = (s.LowDb, s.MidDb, s.HighDb);
        _lowL = _lowR = Shelf(100, s.LowDb, low: true);
        _midL = _midR = Peaking(1000, s.MidDb, 0.7);
        _highL = _highR = Shelf(8000, s.HighDb, low: false);
    }

    // RBJ Audio EQ Cookbook
    private Biquad Peaking(double f0, double db, double q)
    {
        double a = Math.Pow(10, db / 40), w = 2 * Math.PI * f0 / _rate, alpha = Math.Sin(w) / (2 * q), c = Math.Cos(w);
        double a0 = 1 + alpha / a;
        return new Biquad((1 + alpha * a) / a0, -2 * c / a0, (1 - alpha * a) / a0, -2 * c / a0, (1 - alpha / a) / a0);
    }

    private Biquad Shelf(double f0, double db, bool low)
    {
        double a = Math.Pow(10, db / 40), w = 2 * Math.PI * Math.Min(f0, _rate * 0.45) / _rate, c = Math.Cos(w);
        double alpha = Math.Sin(w) / 2 * Math.Sqrt(2), sq = 2 * Math.Sqrt(a) * alpha;
        if (low)
        {
            double a0 = (a + 1) + (a - 1) * c + sq;
            return new Biquad(a * ((a + 1) - (a - 1) * c + sq) / a0, 2 * a * ((a - 1) - (a + 1) * c) / a0, a * ((a + 1) - (a - 1) * c - sq) / a0,
                -2 * ((a - 1) + (a + 1) * c) / a0, ((a + 1) + (a - 1) * c - sq) / a0);
        }
        else
        {
            double a0 = (a + 1) - (a - 1) * c + sq;
            return new Biquad(a * ((a + 1) + (a - 1) * c + sq) / a0, -2 * a * ((a - 1) + (a + 1) * c) / a0, a * ((a + 1) + (a - 1) * c - sq) / a0,
                2 * ((a - 1) - (a + 1) * c) / a0, ((a + 1) - (a - 1) * c - sq) / a0);
        }
    }
}

/// <summary>
/// 入力デバイスから出力デバイスへ音を渡す入れ物。2 つのデバイスの時計は少しずつずれるので、
/// たまっている量が目標から外れたら、読み出す速さを最大 ±0.5 % 変えて（線形補間）目標に戻す。
/// 入力と出力のサンプリング周波数が違うときは <see cref="RateRatio"/> で変換する（線形補間なので音質は少し落ちる）。
/// </summary>
public sealed class DriftBuffer
{
    private readonly float[] _l, _r;
    private readonly int _capacity, _target;
    private long _written;
    private double _readPos; // 読み出し位置（書き込み位置と同じ数え方）
    private bool _primed;
    private readonly Lock _lock = new();

    /// <param name="targetFrames">ためておく量（遅れ）。48 kHz で 2400 なら 50 ms</param>
    public DriftBuffer(int targetFrames)
    {
        _target = targetFrames;
        _capacity = targetFrames * 8;
        _l = new float[_capacity];
        _r = new float[_capacity];
    }

    public int Fill { get { lock (_lock) return (int)(_written - (long)_readPos); } }
    public double Ratio { get; private set; } = 1;
    /// <summary>入力の周波数 ÷ 出力の周波数</summary>
    public double RateRatio { get; set; } = 1;

    public void Write(ReadOnlySpan<float> l, ReadOnlySpan<float> r)
    {
        lock (_lock)
        {
            for (int i = 0; i < l.Length; i++)
            {
                int idx = (int)(_written % _capacity);
                _l[idx] = l[i]; _r[idx] = r[i];
                _written++;
            }
            // あふれたら古いものを捨てて目標の量に戻す
            if (_written - (long)_readPos > _capacity - 2) _readPos = _written - _target;
        }
    }

    /// <summary>出力側から frames 個ぶん読む。足りなければ無音で埋め、たまるまで待つ。</summary>
    public void Read(Span<float> l, Span<float> r)
    {
        lock (_lock)
        {
            double fill = _written - _readPos;
            if (!_primed)
            {
                if (fill < _target) { l.Clear(); r.Clear(); return; }
                _primed = true;
            }
            Ratio = RateRatio + RateRatio * Math.Clamp((fill - _target) / _target * 0.01, -0.005, 0.005);
            for (int i = 0; i < l.Length; i++)
            {
                long i0 = (long)Math.Floor(_readPos);
                if (i0 + 1 >= _written)
                {
                    // 入力が止まった（無音で埋めて、またたまるのを待つ）
                    l[i..].Clear(); r[i..].Clear();
                    _primed = false;
                    return;
                }
                float t = (float)(_readPos - i0);
                int a = (int)(i0 % _capacity), b = (int)((i0 + 1) % _capacity);
                l[i] = _l[a] + (_l[b] - _l[a]) * t;
                r[i] = _r[a] + (_r[b] - _r[a]) * t;
                _readPos += Ratio;
            }
        }
    }
}

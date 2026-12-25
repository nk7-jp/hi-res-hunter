namespace HiResHunter.Core;

/// <summary>Direct form I biquad in double precision.</summary>
public struct Biquad(double b0, double b1, double b2, double a1, double a2)
{
    private double _x1, _x2, _y1, _y2;

    public double Process(double x)
    {
        double y = b0 * x + b1 * _x1 + b2 * _x2 - a1 * _y1 - a2 * _y2;
        _x2 = _x1; _x1 = x;
        _y2 = _y1; _y1 = y;
        return y;
    }
}

public record struct LoudnessValues(
    double Momentary, double ShortTerm, double Integrated, double Range, double MaxMomentary, double MaxShortTerm)
{
    public static LoudnessValues Empty => new(double.NegativeInfinity, double.NegativeInfinity, double.NegativeInfinity, 0,
        double.NegativeInfinity, double.NegativeInfinity);
}

/// <summary>
/// ITU-R BS.1770-4 / EBU R128 loudness: momentary (400 ms), short-term (3 s), integrated (gated)
/// and loudness range (EBU Tech 3342). Stereo, L/R weights 1.0. Ported from the Mac version.
/// </summary>
public sealed class LoudnessMeter
{
    private Biquad _shelfL, _shelfR, _hpL, _hpR;
    private readonly int _blockLength; // 100 ms
    private double _blockSum;
    private int _blockCount;
    private readonly Queue<double> _recent = new(); // mean square per 100 ms block, newest last (max 30)
    private double _recentSum;
    private readonly List<double> _momentaryPowers = [];
    private readonly List<double> _shortTermPowers = [];

    public LoudnessMeter(double sampleRate)
    {
        _blockLength = Math.Max(1, (int)Math.Round(sampleRate * 0.1));
        (var shelf, var hp) = KWeighting(sampleRate);
        _shelfL = shelf; _shelfR = shelf; _hpL = hp; _hpR = hp;
    }

    public LoudnessValues Values { get; private set; } = LoudnessValues.Empty;

    /// <summary>Raised once per 100 ms block with the momentary and short-term loudness (LUFS).</summary>
    public event Action<double, double>? BlockFinished;

    public void Reset()
    {
        Values = LoudnessValues.Empty;
        _recent.Clear(); _recentSum = 0;
        _momentaryPowers.Clear();
        _shortTermPowers.Clear();
        _blockSum = 0; _blockCount = 0;
    }

    public void Process(ReadOnlySpan<float> left, ReadOnlySpan<float> right)
    {
        int n = Math.Min(left.Length, right.Length);
        for (int i = 0; i < n; i++)
        {
            double l = _hpL.Process(_shelfL.Process(left[i]));
            double r = _hpR.Process(_shelfR.Process(right[i]));
            _blockSum += l * l + r * r;
            if (++_blockCount == _blockLength) FinishBlock();
        }
    }

    private void FinishBlock()
    {
        double p = _blockSum / _blockLength;
        _blockSum = 0; _blockCount = 0;
        _recent.Enqueue(p); _recentSum += p;
        if (_recent.Count > 30) _recentSum -= _recent.Dequeue();

        var v = Values;
        if (_recent.Count >= 4)
        {
            double m = _recent.Skip(_recent.Count - 4).Sum() / 4;
            _momentaryPowers.Add(m);
            v = v with { Momentary = Lufs(m), MaxMomentary = Math.Max(v.MaxMomentary, Lufs(m)) };
        }
        // Before 3 s have passed, the missing part of the window counts as silence, so the
        // short-term value rises from the start like MusicScope's.
        double st = _recentSum / 30;
        if (_recent.Count >= 30) _shortTermPowers.Add(st);
        v = v with { ShortTerm = Lufs(st) };
        if (_recent.Count >= 30) v = v with { MaxShortTerm = Math.Max(v.MaxShortTerm, v.ShortTerm) };
        // Gated values are recomputed once per second to keep the cost low.
        if (_momentaryPowers.Count % 10 == 0)
            v = v with { Integrated = GatedLoudness(_momentaryPowers, -10), Range = LoudnessRange(_shortTermPowers) };
        Values = v;
        BlockFinished?.Invoke(v.Momentary, v.ShortTerm);
    }

    /// <summary>Integrated loudness and range from everything so far (otherwise refreshed once per second).</summary>
    public LoudnessValues FinalValues() =>
        Values with { Integrated = GatedLoudness(_momentaryPowers, -10), Range = LoudnessRange(_shortTermPowers) };

    public static double Lufs(double power) => power > 0 ? -0.691 + 10 * Math.Log10(power) : double.NegativeInfinity;

    private static double PowerOfLufs(double l) => Math.Pow(10, (l + 0.691) / 10);

    private static double GatedLoudness(List<double> powers, double relativeGate)
    {
        double absGate = PowerOfLufs(-70);
        var aboveAbs = powers.Where(p => p > absGate).ToList();
        if (aboveAbs.Count == 0) return double.NegativeInfinity;
        double relGate = PowerOfLufs(Lufs(aboveAbs.Average()) + relativeGate);
        var gated = aboveAbs.Where(p => p > relGate).ToList();
        return gated.Count == 0 ? double.NegativeInfinity : Lufs(gated.Average());
    }

    private static double LoudnessRange(List<double> powers)
    {
        double absGate = PowerOfLufs(-70);
        var aboveAbs = powers.Where(p => p > absGate).ToList();
        if (aboveAbs.Count < 2) return 0;
        double relGate = PowerOfLufs(Lufs(aboveAbs.Average()) - 20);
        var gated = aboveAbs.Where(p => p > relGate).Select(Lufs).Order().ToList();
        if (gated.Count < 2) return 0;
        double Percentile(double q) => gated[Math.Clamp((int)Math.Round((gated.Count - 1) * q), 0, gated.Count - 1)];
        return Percentile(0.95) - Percentile(0.10);
    }

    /// <summary>K-weighting filters for any sample rate (same derivation as libebur128).</summary>
    private static (Biquad Shelf, Biquad Hp) KWeighting(double fs)
    {
        double f0 = 1681.974450955533, g = 3.999843853973347, q = 0.7071752369554196;
        double k = Math.Tan(Math.PI * f0 / fs);
        double vh = Math.Pow(10, g / 20), vb = Math.Pow(vh, 0.4996667741545416);
        double a0 = 1 + k / q + k * k;
        var shelf = new Biquad((vh + vb * k / q + k * k) / a0, 2 * (k * k - vh) / a0, (vh - vb * k / q + k * k) / a0,
            2 * (k * k - 1) / a0, (1 - k / q + k * k) / a0);
        f0 = 38.13547087602444; q = 0.5003270373238773;
        k = Math.Tan(Math.PI * f0 / fs);
        a0 = 1 + k / q + k * k;
        var hp = new Biquad(1, -2, 1, 2 * (k * k - 1) / a0, (1 - k / q + k * k) / a0);
        return (shelf, hp);
    }
}

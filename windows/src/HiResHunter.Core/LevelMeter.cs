namespace HiResHunter.Core;

public record struct ChannelLevels(float Peak, float Rms, float TruePeak, float MaxPeak, float MaxTruePeak, int Clips)
{
    public static ChannelLevels Empty => default;
}

/// <summary>Sample peak, RMS (300 ms), true peak (4x oversampling) and clip count per channel.</summary>
public sealed class LevelMeter
{
    private readonly int _rmsLength;
    private readonly float[] _rmsL, _rmsR;
    private int _rmsIndex;
    private double _sumL, _sumR;
    private readonly TruePeakDetector _tpL = new(), _tpR = new();

    public LevelMeter(double sampleRate)
    {
        _rmsLength = Math.Max(1, (int)(sampleRate * 0.3));
        _rmsL = new float[_rmsLength];
        _rmsR = new float[_rmsLength];
    }

    public ChannelLevels Left { get; private set; }
    public ChannelLevels Right { get; private set; }

    public void Reset()
    {
        Left = default;
        Right = default;
    }

    /// <summary>Processes one batch. Peak and TruePeak describe this batch only.</summary>
    public void Process(ReadOnlySpan<float> l, ReadOnlySpan<float> r)
    {
        int n = Math.Min(l.Length, r.Length);
        float peakL = 0, peakR = 0;
        int clipsL = 0, clipsR = 0;
        for (int i = 0; i < n; i++)
        {
            float a = l[i], b = r[i];
            float absA = Math.Abs(a), absB = Math.Abs(b);
            if (absA > peakL) peakL = absA;
            if (absB > peakR) peakR = absB;
            if (absA >= 1) clipsL++;
            if (absB >= 1) clipsR++;
            float oldA = _rmsL[_rmsIndex], oldB = _rmsR[_rmsIndex];
            _sumL += (double)a * a - (double)oldA * oldA;
            _sumR += (double)b * b - (double)oldB * oldB;
            _rmsL[_rmsIndex] = a;
            _rmsR[_rmsIndex] = b;
            if (++_rmsIndex == _rmsLength)
            {
                _rmsIndex = 0;
                // Guard against drift from the running sum.
                _sumL = 0; _sumR = 0;
                for (int k = 0; k < _rmsLength; k++) { _sumL += (double)_rmsL[k] * _rmsL[k]; _sumR += (double)_rmsR[k] * _rmsR[k]; }
            }
        }
        float tpL = Math.Max(_tpL.Process(l[..n]), peakL);
        float tpR = Math.Max(_tpR.Process(r[..n]), peakR);
        Left = Update(Left, peakL, tpL, _sumL, clipsL);
        Right = Update(Right, peakR, tpR, _sumR, clipsR);
    }

    private ChannelLevels Update(ChannelLevels c, float peak, float tp, double sum, int clips) => new(
        peak, (float)Math.Sqrt(Math.Max(0, sum) / _rmsLength), tp,
        Math.Max(c.MaxPeak, peak), Math.Max(c.MaxTruePeak, tp), c.Clips + clips);

    /// <summary>Linear amplitude to dBFS (−∞ for silence).</summary>
    public static double DBFS(double linear) => linear > 0 ? 20 * Math.Log10(linear) : double.NegativeInfinity;
}

/// <summary>
/// 4x polyphase interpolator (48 taps, Kaiser-windowed sinc, beta 8). Returns the largest absolute
/// inter-sample value in each batch. Same filter as the Mac version.
/// </summary>
public sealed class TruePeakDetector
{
    private const int Phases = 4, TapsPerPhase = 12;
    private static readonly float[][] Kernels = BuildKernels();
    private readonly float[] _history = new float[TapsPerPhase - 1];

    private static float[][] BuildKernels()
    {
        int n = Phases * TapsPerPhase;
        const double beta = 8;
        static double BesselI0(double x)
        {
            double sum = 1, term = 1;
            for (int k = 1; k < 30; k++) { term *= x / (2 * k) * (x / (2 * k)); sum += term; }
            return sum;
        }
        var h = new double[n];
        double center = (n - 1) / 2.0;
        for (int i = 0; i < n; i++)
        {
            double t = (i - center) / Phases;
            double sinc = t == 0 ? 1 : Math.Sin(Math.PI * t) / (Math.PI * t);
            double r = (i - center) / center;
            h[i] = sinc * BesselI0(beta * Math.Sqrt(Math.Max(0, 1 - r * r))) / BesselI0(beta);
        }
        return Enumerable.Range(0, Phases)
            .Select(p => Enumerable.Range(0, TapsPerPhase).Select(k => (float)h[k * Phases + p]).ToArray()).ToArray();
    }

    public float Process(ReadOnlySpan<float> samples)
    {
        if (samples.IsEmpty) return 0;
        int h = TapsPerPhase - 1;
        var ext = new float[h + samples.Length];
        _history.CopyTo(ext, 0);
        samples.CopyTo(ext.AsSpan(h));
        float peak = 0;
        // One output per input sample: output j uses ext[j .. j + TapsPerPhase - 1]
        // (correlation, equal to convolution because the prototype is symmetric).
        for (int j = 0; j + TapsPerPhase <= ext.Length + 1 && j < samples.Length; j++)
        {
            foreach (var kernel in Kernels)
            {
                float acc = 0;
                for (int k = 0; k < TapsPerPhase; k++)
                {
                    int idx = j + k;
                    if (idx < ext.Length) acc += ext[idx] * kernel[k];
                }
                float a = Math.Abs(acc);
                if (a > peak) peak = a;
            }
        }
        Array.Copy(ext, ext.Length - h, _history, 0, h);
        return peak;
    }
}

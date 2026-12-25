namespace HiResHunter.Core;

/// <summary>
/// Hann-windowed FFT of the most recent samples (mono sum of L and R). Magnitudes are in dBFS,
/// scaled so a full-scale sine reads 0 dB. Same as the Mac version.
/// </summary>
public sealed class SpectrumAnalyzer
{
    private readonly Fft _fft;
    private readonly double[] _window, _re, _im;
    private readonly float[] _history;
    private int _head; // next write position in the ring
    private readonly double _scale;

    public SpectrumAnalyzer(double sampleRate, int size = 0)
    {
        SampleRate = sampleRate;
        Size = size > 0 ? size : DefaultSize(sampleRate);
        _fft = new Fft(Size);
        _window = new double[Size];
        for (int i = 0; i < Size; i++) _window[i] = 0.5 - 0.5 * Math.Cos(2 * Math.PI * i / Size);
        _scale = 2 / _window.Sum();
        _re = new double[Size];
        _im = new double[Size];
        _history = new float[Size];
    }

    /// <summary>About 5 Hz per bin whatever the rate: 8192 at 44.1/48 kHz, 16384 at 88.2/96, 32768 at 176.4/192.</summary>
    public static int DefaultSize(double sampleRate) => sampleRate > 100_000 ? 32768 : sampleRate > 50_000 ? 16384 : 8192;

    public int Size { get; }
    public double SampleRate { get; }
    public int BinCount => Size / 2;
    public double Frequency(int bin) => bin * SampleRate / Size;

    public void Push(ReadOnlySpan<float> left, ReadOnlySpan<float> right)
    {
        int n = Math.Min(left.Length, right.Length);
        for (int i = Math.Max(0, n - Size); i < n; i++)
        {
            _history[_head] = (left[i] + right[i]) * 0.5f;
            if (++_head == Size) _head = 0;
        }
    }

    /// <summary>Current magnitude spectrum, <see cref="BinCount"/> values in dBFS.</summary>
    public void Magnitudes(float[] result)
    {
        for (int i = 0; i < Size; i++)
        {
            _re[i] = _history[(_head + i) % Size] * _window[i];
            _im[i] = 0;
        }
        _fft.Forward(_re, _im);
        for (int i = 0; i < BinCount; i++)
        {
            double m = Math.Sqrt(_re[i] * _re[i] + _im[i] * _im[i]) * _scale;
            result[i] = m > 1e-10 ? (float)(20 * Math.Log10(m)) : -200f;
        }
    }
}

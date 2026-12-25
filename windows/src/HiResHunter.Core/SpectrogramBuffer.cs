namespace HiResHunter.Core;

/// <summary>
/// Scrolling spectrogram image in BGRA32 (0xAARRGGBB little-endian), frequency on the y axis
/// (top = Nyquist), newest column on the right.
/// </summary>
public sealed class SpectrogramBuffer
{
    public const float FloorDb = -120;
    private (int Lo, int Hi)[] _ranges = [];
    private (double Rate, int Size, FrequencyScale Scale) _key;

    public SpectrogramBuffer(int width = 600, int height = 300)
    {
        Width = width;
        Height = height;
        Pixels = new uint[width * height];
        Clear();
    }

    public int Width { get; }
    public int Height { get; }
    public uint[] Pixels { get; }
    public FrequencyScale Scale { get; set; } = FrequencyScale.Log;

    public void Clear() => Array.Fill(Pixels, 0xFF000000u);

    public void Add(float[] mags, int bins, double sampleRate, int fftSize)
    {
        if (_key != (sampleRate, fftSize, Scale)) Rebuild(sampleRate, fftSize, bins);
        for (int y = 0; y < Height; y++)
            Array.Copy(Pixels, y * Width + 1, Pixels, y * Width, Width - 1);
        for (int p = 0; p < Height; p++)
        {
            var (lo, hi) = _ranges[p];
            float db = mags[lo];
            for (int b = lo + 1; b < hi; b++) if (mags[b] > db) db = mags[b];
            Pixels[(Height - 1 - p) * Width + Width - 1] = Color((db - FloorDb) / -FloorDb);
        }
    }

    private void Rebuild(double sampleRate, int fftSize, int bins)
    {
        if (_key.Scale != Scale) Clear();
        _key = (sampleRate, fftSize, Scale);
        var axis = new FrequencyAxis(Scale, sampleRate / 2);
        double binHz = sampleRate / fftSize;
        _ranges = new (int, int)[Height];
        for (int p = 0; p < Height; p++)
        {
            double f0 = axis.Frequency((double)p / Height), f1 = axis.Frequency((double)(p + 1) / Height);
            int lo = Math.Min(bins - 1, Math.Max(0, (int)(f0 / binHz)));
            int hi = Math.Min(bins, Math.Max(lo + 1, (int)(f1 / binHz)));
            _ranges[p] = (lo, hi);
        }
    }

    private static readonly (float R, float G, float B)[] Stops =
        [(0, 0, 0), (0.05f, 0.05f, 0.35f), (0.45f, 0.05f, 0.55f), (0.9f, 0.35f, 0.1f), (1, 0.85f, 0.2f), (1, 1, 1)];

    /// <summary>Dark → blue → magenta → orange → yellow → white.</summary>
    public static uint Color(float value)
    {
        float v = Math.Clamp(value, 0, 1);
        float pos = v * (Stops.Length - 1);
        int i = Math.Min(Stops.Length - 2, (int)pos);
        float f = pos - i;
        var a = Stops[i]; var b = Stops[i + 1];
        uint r = (uint)((a.R + (b.R - a.R) * f) * 255), g = (uint)((a.G + (b.G - a.G) * f) * 255), bl = (uint)((a.B + (b.B - a.B) * f) * 255);
        return 0xFF000000u | (r << 16) | (g << 8) | bl;
    }
}

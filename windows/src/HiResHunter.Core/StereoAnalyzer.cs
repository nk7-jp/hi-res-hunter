namespace HiResHunter.Core;

public record struct StereoValues(float Correlation, float LeftRms, float RightRms, float MidRms, float SideRms);

/// <summary>Phase correlation, L/R and M/S balance, and goniometer points over a 300 ms window.</summary>
public sealed class StereoAnalyzer
{
    private const int MaxPoints = 1024;
    private readonly int _window;
    private readonly float[] _l, _r;
    private int _head, _count;
    private float _scopeLevel;

    public StereoAnalyzer(double sampleRate)
    {
        _window = Math.Max(1, (int)(sampleRate * 0.3));
        _l = new float[_window];
        _r = new float[_window];
    }

    public StereoValues Values { get; private set; }
    /// <summary>Recent points for the vectorscope: X = (R − L)/√2 (side), Y = (L + R)/√2 (mid).</summary>
    public (float X, float Y)[] Points { get; private set; } = [];
    /// <summary>Auto gain so quiet material still fills the display (1 … 32).</summary>
    public float ScopeGain { get; private set; } = 1;

    public void Process(ReadOnlySpan<float> left, ReadOnlySpan<float> right)
    {
        int n = Math.Min(left.Length, right.Length);
        for (int i = Math.Max(0, n - _window); i < n; i++)
        {
            _l[_head] = left[i]; _r[_head] = right[i];
            if (++_head == _window) _head = 0;
        }
        _count = Math.Min(_window, _count + n);

        double sLL = 0, sRR = 0, sLR = 0, sM = 0, sS = 0;
        for (int i = 0; i < _count; i++)
        {
            int idx = (_head - 1 - i + _window) % _window;
            double l = _l[idx], r = _r[idx];
            sLL += l * l; sRR += r * r; sLR += l * r;
            double m = (l + r) * 0.5, s = (l - r) * 0.5;
            sM += m * m; sS += s * s;
        }
        double cnt = Math.Max(_count, 1);
        double denom = Math.Sqrt(sLL * sRR);
        Values = new StereoValues(denom > 1e-12 ? (float)(sLR / denom) : 0,
            (float)Math.Sqrt(sLL / cnt), (float)Math.Sqrt(sRR / cnt), (float)Math.Sqrt(sM / cnt), (float)Math.Sqrt(sS / cnt));

        const float k = 0.70710678f;
        int start = Math.Max(0, n - MaxPoints);
        var pts = new (float, float)[n - start];
        float level = 0;
        for (int i = start; i < n; i++)
        {
            var p = ((right[i] - left[i]) * k, (left[i] + right[i]) * k);
            pts[i - start] = p;
            level = Math.Max(level, Math.Max(Math.Abs(p.Item1), Math.Abs(p.Item2)));
        }
        Points = pts;
        // Fast attack, slow release on the largest point radius.
        _scopeLevel = level > _scopeLevel ? level : _scopeLevel * 0.98f + level * 0.02f;
        if (_scopeLevel > 1e-4f) ScopeGain = Math.Min(32, Math.Max(1, 0.8f / _scopeLevel));
    }
}

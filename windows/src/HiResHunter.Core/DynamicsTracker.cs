namespace HiResHunter.Core;

/// <summary>
/// 100 ms ごとの数値から、直近 3 秒のクレストファクター・PLR・左右のバランスを出す。
/// 自分の解析にも、LAN で届いた数値にも同じように使う。
/// </summary>
public sealed class DynamicsTracker
{
    private const int Size = 30; // 3 秒
    private readonly float[] _peak = new float[Size], _truePeak = new float[Size], _powL = new float[Size], _powR = new float[Size];
    private int _count, _next;

    public void Push(ChannelLevels left, ChannelLevels right)
    {
        _peak[_next] = Math.Max(left.Peak, right.Peak);
        _truePeak[_next] = Math.Max(left.TruePeak, right.TruePeak);
        _powL[_next] = left.Rms * left.Rms;
        _powR[_next] = right.Rms * right.Rms;
        _next = (_next + 1) % Size;
        _count = Math.Min(Size, _count + 1);
    }

    public void Reset() { _count = 0; _next = 0; }

    private (double Peak, double TruePeak, double PowL, double PowR) Window()
    {
        double p = 0, tp = 0, l = 0, r = 0;
        for (int i = 0; i < _count; i++)
        {
            p = Math.Max(p, _peak[i]); tp = Math.Max(tp, _truePeak[i]);
            l += _powL[i]; r += _powR[i];
        }
        return (p, tp, l / Math.Max(1, _count), r / Math.Max(1, _count));
    }

    private static double Db(double v) => v > 1e-10 ? 20 * Math.Log10(v) : double.NegativeInfinity;
    private static double PowDb(double p) => p > 1e-20 ? 10 * Math.Log10(p) : double.NegativeInfinity;

    /// <summary>直近 3 秒のピークと RMS の差（dB）。無音なら NaN。</summary>
    public double Crest
    {
        get
        {
            var w = Window();
            double rms = PowDb((w.PowL + w.PowR) / 2);
            return double.IsFinite(rms) && rms > -70 ? Db(w.Peak) - rms : double.NaN;
        }
    }

    /// <summary>直近 3 秒のトゥルーピークとショートタームの差（LU）。無音なら NaN。</summary>
    public double Plr(double shortTermLufs)
    {
        var w = Window();
        double tp = Db(w.TruePeak);
        return double.IsFinite(tp) && double.IsFinite(shortTermLufs) && shortTermLufs > -70 ? tp - shortTermLufs : double.NaN;
    }

    /// <summary>直近 3 秒の左右の RMS の差（dB、プラスなら L が大きい）。無音なら NaN。</summary>
    public double Balance
    {
        get
        {
            var w = Window();
            double l = PowDb(w.PowL), r = PowDb(w.PowR);
            return double.IsFinite(l) && double.IsFinite(r) && Math.Max(l, r) > -70 ? l - r : double.NaN;
        }
    }
}

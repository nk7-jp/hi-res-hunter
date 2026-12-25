using HiResHunter.Core;
using Xunit;

public class BitrateTests
{
    /// <summary>Music-like spectrum: falls ~4 dB/octave from -30 dB at 1 kHz, wobbles, and stops at a wall or fades out.</summary>
    private static float[] Column(Random rng, double rate, int bins, double? wallHz, double fadeHz = double.PositiveInfinity, double floorDb = -135)
    {
        var c = new float[bins];
        double binHz = rate / 2 / bins;
        for (int i = 0; i < bins; i++)
        {
            double f = Math.Max(20, i * binHz);
            double db = -30 - 4 * Math.Log2(f / 1000) + rng.NextDouble() * 12 - 6;
            if (f > fadeHz) db -= (f - fadeHz) / 1000 * 12;
            if (wallHz is { } w && f > w) db = floorDb + rng.NextDouble() * 4;
            c[i] = (float)Math.Max(db, floorDb + rng.NextDouble() * 4);
        }
        return c;
    }

    private static BitrateGuess Run(double rate, double? wallHz, double seconds = 30, double fadeHz = double.PositiveInfinity, int bins = 2048)
    {
        var rng = new Random(1);
        var e = new BitrateEstimator();
        for (double t = 0; t < seconds; t += 1.0 / 15)
            e.Add(Column(rng, rate, bins, wallHz, fadeHz), rate, t);
        return e.Estimate();
    }

    [Theory]
    [InlineData(16_000, "128 kbps")]
    [InlineData(19_000, "192〜256 kbps")]
    [InlineData(20_000, "256〜320 kbps")]
    [InlineData(20_500, "320 kbps")]
    [InlineData(13_000, "96〜128 kbps")]
    [InlineData(17_600, "128〜192 kbps")] // Apple AAC 128 kbps
    public void WallGivesBitrate(double wall, string expected)
    {
        var g = Run(48_000, wall);
        Assert.Equal(true, g.Lossy);
        Assert.Contains(expected, g.Title);
        Assert.InRange(g.CutoffHz!.Value, wall - 400, wall + 400);
        Assert.Equal(wall < 16_400 ? 3 : 2, g.Confidence);
    }

    [Fact]
    public void FullBandAt48kIsLossless()
    {
        var g = Run(48_000, null);
        Assert.Equal(false, g.Lossy);
        Assert.Contains("ロスレス", g.Title);
    }

    [Fact]
    public void HiResContent()
    {
        var g = Run(96_000, null, bins: 4096);
        Assert.Equal(false, g.Lossy);
        Assert.Contains("ハイレゾ", g.Title);
    }

    [Fact]
    public void CdPlayedAt96k()
    {
        var g = Run(96_000, 21_900, bins: 4096);
        Assert.Equal(false, g.Lossy);
        Assert.Contains("44.1 kHz", g.Title);
    }

    [Fact]
    public void Mp3PlayedAt96kIsStillLossy()
    {
        var g = Run(96_000, 16_000, bins: 4096);
        Assert.Equal(true, g.Lossy);
        Assert.Contains("128 kbps", g.Title);
    }

    [Fact]
    public void WaitsForFiveSeconds()
    {
        Assert.Equal(0, Run(48_000, 16_000, seconds: 3).Confidence);
        Assert.Equal(BitrateGuess.Waiting.Title, Run(48_000, 16_000, seconds: 3).Title);
    }

    [Fact]
    public void SilenceIsNotCounted()
    {
        var e = new BitrateEstimator();
        var silent = Enumerable.Repeat(-200f, 2048).ToArray();
        for (double t = 0; t < 20; t += 1.0 / 15) e.Add(silent, 48_000, t);
        Assert.Equal(0, e.Estimate().Seconds);
    }

    [Fact]
    public void GentleFadeIsNotLossy()
    {
        var g = Run(48_000, null, fadeHz: 12_000);
        Assert.NotEqual(true, g.Lossy);
    }
}

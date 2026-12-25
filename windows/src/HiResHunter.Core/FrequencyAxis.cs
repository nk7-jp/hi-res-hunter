namespace HiResHunter.Core;

public enum FrequencyScale { Log, Linear }

/// <summary>Maps frequency ⇄ a normalized position 0…1 across the axis (20 Hz or 0 Hz … Nyquist).</summary>
public readonly record struct FrequencyAxis(FrequencyScale Scale, double Nyquist)
{
    public const double LogMin = 20;

    public double Position(double f) => Scale == FrequencyScale.Log
        ? (f > 0 ? Math.Log(f / LogMin) / Math.Log(Nyquist / LogMin) : 0)
        : f / Nyquist;

    public double Frequency(double t) => Scale == FrequencyScale.Log ? LogMin * Math.Pow(Nyquist / LogMin, t) : t * Nyquist;

    public IEnumerable<double> GridFrequencies()
    {
        if (Scale == FrequencyScale.Log)
        {
            double nyq = Nyquist;
            return new double[] { 20, 50, 100, 200, 500, 1000, 2000, 5000, 10000, 20000, 40000, 80000 }.Where(f => f <= nyq);
        }
        double step = Nyquist > 50_000 ? 10_000 : Nyquist > 30_000 ? 5_000 : 2_000;
        var list = new List<double>();
        for (double f = step; f < Nyquist; f += step) list.Add(f);
        return list;
    }

    public static string FormatHz(double f) => f >= 1000 ? $"{f / 1000:0.#}k" : $"{f:0}";
}

public static class NoteName
{
    private static readonly string[] Names = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"];

    /// <summary>"A4 +3¢" style name (A4 = 440 Hz).</summary>
    public static string Of(double f)
    {
        if (f <= 8) return "";
        double midi = 69 + 12 * Math.Log2(f / 440);
        int nearest = (int)Math.Round(midi);
        int cents = (int)Math.Round((midi - nearest) * 100);
        string name = Names[((nearest % 12) + 12) % 12] + (nearest / 12 - 1);
        return cents == 0 ? name : $"{name} {cents:+0;-0}¢";
    }
}

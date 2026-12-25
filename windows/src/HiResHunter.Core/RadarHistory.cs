namespace HiResHunter.Core;

/// <summary>Loudness history for the radar: one slot every 100 ms, wrapping after one revolution.</summary>
public sealed class RadarHistory
{
    public static readonly int[] RevolutionSeconds = [60, 180, 300, 600];
    private int _revolution = 60;

    public RadarHistory() => Reset();

    public int Revolution
    {
        get => _revolution;
        set { _revolution = value; Reset(); }
    }

    public int Slots => _revolution * 10;
    public float[] Momentary { get; private set; } = [];
    public float[] ShortTerm { get; private set; } = [];
    public float[] Peak { get; private set; } = [];
    /// <summary>Slot that will be written next.</summary>
    public int Head { get; private set; }

    public void Reset()
    {
        Momentary = Filled(Slots);
        ShortTerm = Filled(Slots);
        Peak = Filled(Slots);
        Head = 0;
    }

    private static float[] Filled(int n) { var a = new float[n]; Array.Fill(a, float.NegativeInfinity); return a; }

    public void Push(double momentary, double shortTerm, float peakDb)
    {
        Momentary[Head] = (float)momentary;
        ShortTerm[Head] = (float)shortTerm;
        Peak[Head] = peakDb;
        Head = (Head + 1) % Slots;
    }

    /// <summary>Peak minus momentary loudness (MusicScope's PLR line). −∞ when either is missing or quiet.</summary>
    public float Plr(int i)
    {
        float p = Peak[i], m = Momentary[i];
        return float.IsFinite(p) && float.IsFinite(m) && m > -70 ? p - m : float.NegativeInfinity;
    }

    public static readonly float[] Rings = [-60, -40, -24, -12, -6, 0, 3];
    public static readonly double[] RingPositions = [0.16, 0.34, 0.55, 0.73, 0.84, 0.95, 1.0];

    /// <summary>0…1 of the radius for a level, piecewise linear between the rings.</summary>
    public static double Position(float db)
    {
        if (!float.IsFinite(db)) return RingPositions[0] * 0.5;
        if (db <= Rings[0]) return RingPositions[0] * Math.Max(0, 1 + (db - Rings[0]) / 40.0);
        for (int i = 1; i < Rings.Length; i++)
        {
            if (db <= Rings[i])
            {
                double t = (db - Rings[i - 1]) / (Rings[i] - Rings[i - 1]);
                return RingPositions[i - 1] + t * (RingPositions[i] - RingPositions[i - 1]);
            }
        }
        return 1;
    }
}

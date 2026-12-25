using HiResHunter.Core;

namespace HiResHunter.App.Audio;

/// <summary>
/// LAN のほかの PC から届いた解析結果。スペクトログラムとピークホールド、円形グラフの履歴はこちらで組み立てる。
/// 届くのは受信スレッド、読むのは画面のスレッド。
/// </summary>
public sealed class RemoteSource(Guid id, string name) : IGraphSource
{
    private readonly Lock _lock = new();
    private readonly GraphFrame _frame = new();
    private readonly SpectrogramBuffer _spectrogram = new(600, 300);
    private uint _lastSeq;
    private readonly BitrateEstimator _bitrate = new();
    private BitrateGuess _bitrateGuess = BitrateGuess.Waiting;
    private readonly System.Diagnostics.Stopwatch _clock = System.Diagnostics.Stopwatch.StartNew();
    private double _lastEstimate;

    public Guid Id { get; } = id;
    public string Name { get; private set; } = name;
    public string Format { get; private set; } = "";
    public double SampleRate { get; private set; } = 48000;
    public DateTime LastSeen { get; private set; } = DateTime.UtcNow;
    public NumberFrame? Numbers { get; private set; }
    public RadarHistory Radar { get; } = new();
    public FrequencyScale Scale { get; set; } = FrequencyScale.Log;

    /// <returns>新しい値として受け取ったか（同じものが別の口から重ねて届くことがある）</returns>
    public bool Accept(SharePacket p, int revolution)
    {
        lock (_lock)
        {
            if (p.Sequence <= _lastSeq && _lastSeq - p.Sequence < 1000) return false;
            _lastSeq = p.Sequence;
            Name = p.Name;
            LastSeen = DateTime.UtcNow;
            if (p.Numbers is { } n)
            {
                SampleRate = n.SampleRate;
                Format = n.Format;
                double now = _clock.Elapsed.TotalSeconds;
                if (now - _lastEstimate >= 1) { _bitrateGuess = _bitrate.Estimate(); _lastEstimate = now; }
                Numbers = new NumberFrame(n.Left, n.Right, n.Loudness, n.Stereo, n.SlotPeakDb, _bitrateGuess);
                if (Radar.Revolution != revolution) Radar.Revolution = revolution;
                Radar.Push(n.Loudness.Momentary, n.Loudness.ShortTerm, n.SlotPeakDb);
            }
            if (p.Graph is { } g)
            {
                var f = _frame;
                _bitrate.Add(g.Spectrum, g.SampleRate, _clock.Elapsed.TotalSeconds);
                f.SampleRate = g.SampleRate;
                f.FftSize = g.FftSize;
                f.Spectrum = g.Spectrum;
                if (f.PeakHold.Length != g.Spectrum.Length) f.PeakHold = (float[])g.Spectrum.Clone();
                else for (int i = 0; i < g.Spectrum.Length; i++) f.PeakHold[i] = Math.Max(g.Spectrum[i], f.PeakHold[i] - 2f); // 15 fps で約 30 dB/s
                _spectrogram.Scale = Scale;
                for (int i = 0; i < 4; i++) _spectrogram.Add(g.Spectrum, g.Spectrum.Length, g.SampleRate, g.FftSize); // one packet = 4 local ticks
                f.Spectrogram = _spectrogram.Pixels;
                f.SpectrogramWidth = _spectrogram.Width;
                f.SpectrogramHeight = _spectrogram.Height;
                f.Points = g.Points;
                f.ScopeGain = g.ScopeGain;
            }
            return true;
        }
    }

    public void Read(Action<GraphFrame> read)
    {
        lock (_lock) read(_frame);
    }

    public override string ToString() => $"{Name}（LAN）";
}

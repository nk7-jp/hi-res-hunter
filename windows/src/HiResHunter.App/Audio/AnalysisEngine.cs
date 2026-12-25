using System.Diagnostics;
using System.Runtime.InteropServices;
using Avalonia.Threading;
using HiResHunter.Core;

namespace HiResHunter.App.Audio;

/// <summary>グラフ用の値。解析スレッドが裏側に書き、入れ替えてから画面が読む。</summary>
public sealed class GraphFrame
{
    public double SampleRate = 48000;
    public int FftSize = 8192;
    public float[] Spectrum = [];
    public float[] PeakHold = [];
    public uint[] Spectrogram = [];
    public int SpectrogramWidth, SpectrogramHeight;
    public (float X, float Y)[] Points = [];
    public float ScopeGain = 1;
}

/// <summary>グラフを描く側が読む元。このPCの解析か、LAN のほかの PC から届いたもの。</summary>
public interface IGraphSource
{
    void Read(Action<GraphFrame> read);
}

/// <summary>数値用の値（100 ms ごと）。</summary>
/// <param name="Bitrate">直近 30 秒から推定した元の音源のビットレート（約 1 秒ごとに更新）。</param>
public sealed record NumberFrame(ChannelLevels Left, ChannelLevels Right, LoudnessValues Loudness, StereoValues Stereo, float SlotPeakDb,
    BitrateGuess? Bitrate = null);

/// <summary>
/// 取り込んだ音を別スレッドで解析し、グラフは約 30 fps、数値は約 10 fps で画面に渡す。
/// WASAPI のループバックは無音のあいだ何も届かないので、そのときは無音を足して時間を進める。
/// </summary>
public sealed class AnalysisEngine : IGraphSource, IDisposable
{
    private readonly StereoFifo _fifo;
    private readonly Lock _frameLock = new();
    private GraphFrame _front = new(), _back = new();
    private Thread? _thread;
    private volatile bool _running;
    private volatile bool _resetRequested;
    private volatile FrequencyScale _scale = FrequencyScale.Log;

    private double _rate;
    private SpectrumAnalyzer? _spectrum;
    private LevelMeter? _levels;
    private LoudnessMeter? _loudness;
    private StereoAnalyzer? _stereo;
    private readonly SpectrogramBuffer _spectrogram = new(600, 300);
    private float[] _mags = [], _peakHold = [];
    private readonly List<float> _l = [], _r = [];
    private float _radarPeak;
    private readonly BitrateEstimator _bitrate = new();
    private BitrateGuess _bitrateGuess = BitrateGuess.Waiting;
    private readonly Stopwatch _clock = Stopwatch.StartNew();
    private int _tick;

    public AnalysisEngine(StereoFifo fifo) => _fifo = fifo;

    public event Action? GraphsUpdated;
    public event Action<NumberFrame>? NumbersUpdated;

    public FrequencyScale Scale { get => _scale; set => _scale = value; }

    /// <summary>LAN のほかの PC に送る先。null なら送らない。</summary>
    public LanShare? Share { get; set; }

    /// <summary>送るときに添える、取り込み中の形式の説明。</summary>
    public volatile string FormatText = "";

    /// <summary>画面の側から、最新のグラフ用の値を読む。</summary>
    public void Read(Action<GraphFrame> read)
    {
        lock (_frameLock) read(_front);
    }

    public void Start(double sampleRate)
    {
        Stop();
        _rate = sampleRate;
        _spectrum = new SpectrumAnalyzer(sampleRate);
        _levels = new LevelMeter(sampleRate);
        _loudness = new LoudnessMeter(sampleRate);
        _stereo = new StereoAnalyzer(sampleRate);
        _spectrogram.Clear();
        _mags = new float[_spectrum.BinCount];
        _peakHold = [];
        _bitrate.Reset();
        _bitrateGuess = BitrateGuess.Waiting;
        _fifo.Reset();
        _running = true;
        _thread = new Thread(Run) { IsBackground = true, Name = "Analysis", Priority = ThreadPriority.AboveNormal };
        _thread.Start();
    }

    public void Stop()
    {
        _running = false;
        _thread?.Join();
        _thread = null;
    }

    /// <summary>インテグレーテッド、最大値、クリップ数を消す。</summary>
    public void ResetStatistics() => _resetRequested = true;

    private void Run()
    {
        var clock = Stopwatch.StartNew();
        var lastFed = clock.Elapsed;
        var next = clock.Elapsed;
        while (_running)
        {
            var now = clock.Elapsed;
            _fifo.Drain(_l, _r);
            if (_l.Count > 0) lastFed = now;
            else if (now - lastFed > TimeSpan.FromMilliseconds(120))
            {
                // 無音のあいだ。経った時間ぶんの 0 を足す
                int n = (int)Math.Min(_rate * 0.5, (now - lastFed).TotalSeconds * _rate);
                for (int i = 0; i < n; i++) { _l.Add(0); _r.Add(0); }
                lastFed = now;
            }
            if (_l.Count > 0) Tick();
            next += TimeSpan.FromMilliseconds(16);
            var wait = next - clock.Elapsed;
            if (wait > TimeSpan.Zero) Thread.Sleep(wait);
            else next = clock.Elapsed;
        }
    }

    private void Tick()
    {
        var l = CollectionsMarshal.AsSpan(_l);
        var r = CollectionsMarshal.AsSpan(_r);
        if (_resetRequested)
        {
            _resetRequested = false;
            _levels!.Reset();
            _loudness!.Reset();
            _peakHold = [];
        }
        _levels!.Process(l, r);
        _radarPeak = Math.Max(_radarPeak, Math.Max(_levels.Left.TruePeak, _levels.Right.TruePeak));
        _loudness!.Process(l, r);
        _stereo!.Process(l, r);
        _spectrum!.Push(l, r);
        _spectrum.Magnitudes(_mags);
        if (_peakHold.Length != _mags.Length) _peakHold = (float[])_mags.Clone();
        else for (int i = 0; i < _mags.Length; i++) _peakHold[i] = Math.Max(_mags[i], _peakHold[i] - 0.5f); // 約 30 dB/s で下がる
        _spectrogram.Scale = _scale;
        _spectrogram.Add(_mags, _mags.Length, _spectrum.SampleRate, _spectrum.Size);

        _tick++;
        if (_tick % 2 == 0) _bitrate.Add(_mags, _spectrum.SampleRate, _clock.Elapsed.TotalSeconds);
        if (_tick % 60 == 0) _bitrateGuess = _bitrate.Estimate();
        if (_tick % 2 == 0) PublishGraphs();
        if (_tick % 4 == 0) Share?.Send(_spectrum.SampleRate, _mags, _stereo.Points, _stereo.ScopeGain);
        if (_tick % 6 == 0)
        {
            var frame = new NumberFrame(_levels.Left, _levels.Right, _loudness.Values, _stereo.Values,
                (float)LevelMeter.DBFS(_radarPeak), _bitrateGuess);
            _radarPeak = 0;
            Share?.Send(new ShareNumbers(_rate, FormatText, frame.Left, frame.Right, frame.Loudness, frame.Stereo, frame.SlotPeakDb));
            Dispatcher.UIThread.Post(() => NumbersUpdated?.Invoke(frame));
        }
    }

    private void PublishGraphs()
    {
        var b = _back;
        b.SampleRate = _spectrum!.SampleRate;
        b.FftSize = _spectrum.Size;
        Copy(ref b.Spectrum, _mags);
        Copy(ref b.PeakHold, _peakHold);
        Copy(ref b.Spectrogram, _spectrogram.Pixels);
        b.SpectrogramWidth = _spectrogram.Width;
        b.SpectrogramHeight = _spectrogram.Height;
        b.Points = _stereo!.Points;
        b.ScopeGain = _stereo.ScopeGain;
        lock (_frameLock) (_front, _back) = (_back, _front);
        Dispatcher.UIThread.Post(() => GraphsUpdated?.Invoke(), DispatcherPriority.Render);
    }

    private static void Copy<T>(ref T[] to, T[] from)
    {
        if (to.Length != from.Length) to = new T[from.Length];
        Array.Copy(from, to, from.Length);
    }

    public void Dispose() => Stop();
}

using System.Runtime.InteropServices;
using System.Runtime.Versioning;
using HiResHunter.Core;
using NAudio.CoreAudioApi;
using NAudio.Wave;

namespace HiResHunter.App.Audio;

public sealed record MixerInput(string Id, string Name, bool Loopback)
{
    public override string ToString() => Loopback ? $"{Name}（再生中の音）" : Name;
}

/// <summary>
/// ミキサー: 入力デバイス（マイク、VB-CABLE Output など）や、出力デバイスで鳴っている音（ループバック）を何本か取り込み、
/// それぞれに音量・EQ・コンプをかけて混ぜ、選んだ出力デバイスへ流す。すべて共有モードで、Windows に新しいデバイスは作らない。
/// </summary>
[SupportedOSPlatform("windows")]
public sealed class MixerEngine : IDisposable
{
    private readonly MMDeviceEnumerator _enumerator = new();
    private readonly List<Strip> _strips = [];
    private readonly Lock _lock = new();
    private WasapiPlayer? _player;
    private int _rate = 48000;
    private float[] _mixL = [], _mixR = [], _tmpL = [], _tmpR = [];

    public bool IsRunning => _player != null;
    public string? Error { get; private set; }
    public string OutputName { get; private set; } = "";
    public int SampleRate => _rate;
    public float MasterPeak { get; private set; }

    /// <summary>止まったとき（デバイスが外れたなど）。画面のスレッドで呼ぶ。</summary>
    public event Action? StateChanged;

    public IReadOnlyList<MixerInput> Inputs()
    {
        var list = new List<MixerInput>();
        foreach (var d in _enumerator.EnumerateAudioEndPoints(DataFlow.Capture, DeviceState.Active)) { list.Add(new(d.ID, d.FriendlyName, false)); d.Dispose(); }
        foreach (var d in _enumerator.EnumerateAudioEndPoints(DataFlow.Render, DeviceState.Active)) { list.Add(new(d.ID, d.FriendlyName, true)); d.Dispose(); }
        return list;
    }

    public IReadOnlyList<OutputDevice> Outputs()
    {
        var list = new List<OutputDevice>();
        foreach (var d in _enumerator.EnumerateAudioEndPoints(DataFlow.Render, DeviceState.Active)) { list.Add(new(d.ID, d.FriendlyName)); d.Dispose(); }
        return list;
    }

    /// <summary>出力を開いて、渡した入力をすべて取り込み始める。</summary>
    public void Start(string outputId, IEnumerable<StripSettings> strips)
    {
        Stop();
        Error = null;
        MMDevice? device = null;
        try
        {
            device = _enumerator.GetDevice(outputId);
            OutputName = device.FriendlyName;
            var player = new WasapiPlayerBuilder().WithDevice(device).WithLatency(40).Build();
            _rate = player.DeviceMixFormat.SampleRate;
            player.Init(new MixProvider(this, _rate));
            player.PlaybackStopped += OnStopped;
            _player = player;
            foreach (var s in strips) AddStrip(s, outputId);
            player.Play();
        }
        catch (Exception e) when (e is COMException or InvalidOperationException or ArgumentException)
        {
            Error = "ミキサーの出力を開けませんでした: " + e.Message;
            Stop();
        }
        finally { device?.Dispose(); }
        StateChanged?.Invoke();
    }

    public void Stop()
    {
        if (_player is { } p)
        {
            _player = null;
            p.PlaybackStopped -= OnStopped;
            try { p.Stop(); } catch (COMException) { }
            p.Dispose();
        }
        lock (_lock)
        {
            foreach (var s in _strips) s.Dispose();
            _strips.Clear();
        }
    }

    /// <summary>動いている間に入力を足す。</summary>
    public void Add(StripSettings s, string outputId)
    {
        if (_player != null) AddStrip(s, outputId);
    }

    public void Remove(StripSettings s)
    {
        lock (_lock)
        {
            var strip = _strips.FirstOrDefault(x => x.Processor.Settings == s);
            if (strip == null) return;
            _strips.Remove(strip);
            strip.Dispose();
        }
    }

    /// <summary>入力ごとのメーターとコンプの下げ幅、取り込めているか。</summary>
    public (float Peak, float GainReduction, string? Error) StripState(StripSettings s)
    {
        lock (_lock)
        {
            var strip = _strips.FirstOrDefault(x => x.Processor.Settings == s);
            return strip == null ? (0, 0, null) : (strip.Processor.Peak, strip.Processor.GainReductionDb, strip.Error);
        }
    }

    private void AddStrip(StripSettings s, string outputId)
    {
        var strip = new Strip(new StripProcessor(_rate, s), new DriftBuffer(_rate / 20)); // 50 ms ためる
        if (s.Loopback && s.DeviceId == outputId)
            strip.Error = "出力先と同じデバイスの音は、ハウリングするので取り込めません。";
        else
        {
            MMDevice? device = null;
            try
            {
                device = _enumerator.GetDevice(s.DeviceId);
                var b = new WasapiRecorderBuilder().WithDevice(device).WithBufferLength(30)
                    .WithFormat(WaveFormat.CreateIeeeFloatWaveFormat(_rate, 2));
                if (s.Loopback) b = b.WithLoopbackCapture();
                var rec = b.Build();
                var wf = rec.WaveFormat;
                if (wf.SampleRate != _rate || wf.Channels != 2 || wf.BitsPerSample != 32)
                {
                    rec.Dispose();
                    throw new InvalidOperationException($"形式をそろえられませんでした（{wf.SampleRate} Hz・{wf.Channels} ch）");
                }
                strip.Recorder = rec;
                rec.DataAvailable += (buf, flags, _, _) => strip.OnData(buf, flags);
                rec.RecordingStopped += (_, e) => strip.Error = e.Exception == null ? null : "取り込みが止まりました: " + e.Exception.Message;
                rec.StartRecording();
            }
            catch (Exception e) when (e is COMException or InvalidOperationException or ArgumentException)
            {
                strip.Error = "取り込めませんでした: " + e.Message;
            }
            finally { device?.Dispose(); }
        }
        lock (_lock) _strips.Add(strip);
    }

    private void OnStopped(object? sender, StoppedEventArgs e)
    {
        if (!ReferenceEquals(sender, _player)) return;
        Error = e.Exception == null ? null : "ミキサーの出力が止まりました: " + e.Exception.Message;
        Stop();
        StateChanged?.Invoke();
    }

    /// <summary>出力の再生スレッドから呼ばれる。全部の入力を読んで混ぜる。</summary>
    private void Mix(Span<float> interleaved)
    {
        int frames = interleaved.Length / 2;
        if (_mixL.Length < frames) { _mixL = new float[frames]; _mixR = new float[frames]; _tmpL = new float[frames]; _tmpR = new float[frames]; }
        var mixL = _mixL.AsSpan(0, frames); var mixR = _mixR.AsSpan(0, frames);
        var l = _tmpL.AsSpan(0, frames); var r = _tmpR.AsSpan(0, frames);
        mixL.Clear(); mixR.Clear();
        lock (_lock)
        {
            foreach (var s in _strips)
            {
                if (s.Recorder == null) continue;
                s.Buffer.Read(l, r);
                s.Processor.Process(l, r);
                for (int i = 0; i < frames; i++) { mixL[i] += l[i]; mixR[i] += r[i]; }
            }
        }
        float peak = 0;
        for (int i = 0; i < frames; i++)
        {
            interleaved[2 * i] = mixL[i];
            interleaved[2 * i + 1] = mixR[i];
            peak = Math.Max(peak, Math.Max(Math.Abs(mixL[i]), Math.Abs(mixR[i])));
        }
        MasterPeak = peak;
    }

    public void Dispose()
    {
        Stop();
        _enumerator.Dispose();
    }

    private sealed class Strip(StripProcessor processor, DriftBuffer buffer) : IDisposable
    {
        public readonly StripProcessor Processor = processor;
        public readonly DriftBuffer Buffer = buffer;
        public WasapiRecorder? Recorder;
        public volatile string? Error;
        private float[] _l = [], _r = [];

        public void OnData(ReadOnlySpan<byte> data, AudioClientBufferFlags flags)
        {
            int frames = data.Length / 8;
            if (_l.Length < frames) { _l = new float[frames]; _r = new float[frames]; }
            if (flags.HasFlag(AudioClientBufferFlags.Silent)) { Array.Clear(_l, 0, frames); Array.Clear(_r, 0, frames); }
            else
            {
                var f = MemoryMarshal.Cast<byte, float>(data);
                for (int i = 0; i < frames; i++) { _l[i] = f[2 * i]; _r[i] = f[2 * i + 1]; }
            }
            Buffer.Write(_l.AsSpan(0, frames), _r.AsSpan(0, frames));
        }

        public void Dispose()
        {
            if (Recorder is not { } r) return;
            Recorder = null;
            try { r.StopRecording(); } catch (COMException) { }
            r.Dispose();
        }
    }

    private sealed class MixProvider(MixerEngine owner, int rate) : IWaveProvider
    {
        public WaveFormat WaveFormat { get; } = WaveFormat.CreateIeeeFloatWaveFormat(rate, 2);

        public int Read(Span<byte> buffer)
        {
            owner.Mix(MemoryMarshal.Cast<byte, float>(buffer));
            return buffer.Length;
        }
    }
}

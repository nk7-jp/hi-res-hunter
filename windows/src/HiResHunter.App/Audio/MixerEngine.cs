using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Runtime.Versioning;
using HiResHunter.Core;
using NAudio.CoreAudioApi;
using NAudio.Wave;

namespace HiResHunter.App.Audio;

public sealed record MixerInput(string Id, string Name, bool Loopback, VbanStream? Lan = null)
{
    public override string ToString() => Lan != null ? "LAN: " + Lan.Describe() : Loopback ? $"{Name}（再生中の音）" : Name;
}

/// <summary>
/// ミキサー: 入力デバイス（マイク、VB-CABLE Output など）や、出力デバイスで鳴っている音（ループバック）を何本か取り込み、
/// それぞれに音量・EQ・コンプをかけて混ぜ、選んだ出力デバイスへ流す。すべて共有モードで、Windows に新しいデバイスは作らない。
/// LAN からは VBAN で受け取った音も入力にでき、混ぜた音を VBAN で別の PC へ送ることもできる。
/// 出力を「なし」にすると、自前の時計で混ぜて LAN に送るだけにする。
/// </summary>
[SupportedOSPlatform("windows")]
public sealed class MixerEngine : IDisposable
{
    private readonly MMDeviceEnumerator _enumerator = new();
    private readonly List<Strip> _strips = [];
    private readonly Lock _lock = new();
    private WasapiPlayer? _player;
    private Thread? _clock;
    private volatile bool _clockStop;
    private VbanReceiver? _receiver;
    private VbanSender? _sender;
    private int _rate = 48000;
    private float[] _mixL = [], _mixR = [], _tmpL = [], _tmpR = [];

    public bool IsRunning => _player != null || _clock != null;

    /// <summary>出力を開かずに LAN に送るだけのときの出力 ID</summary>
    public const string NoOutput = "";
    /// <summary>混ぜた音を VBAN で送る宛先（空なら送らない）。Start の前に決める</summary>
    public string SendTo { get; set; } = "";
    public string SendName { get; set; } = "HiResHunter";
    /// <summary>LAN から受け取る音をためる時間（ms）。音楽は 100、動画は 30 くらい</summary>
    public int LanLatencyMs { get; set; } = 100;
    /// <summary>VBAN の受け取り・送りの状態（画面に出す）</summary>
    public string? LanStatus { get; private set; }
    public IReadOnlyList<VbanStream> LanStreams => _receiver?.Streams ?? [];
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
        foreach (var v in LanStreams) list.Add(new("", v.Name, false, v));
        return list;
    }

    public IReadOnlyList<OutputDevice> Outputs()
    {
        var list = new List<OutputDevice> { new(NoOutput, "なし（LANに送るだけ）") };
        foreach (var d in _enumerator.EnumerateAudioEndPoints(DataFlow.Render, DeviceState.Active)) { list.Add(new(d.ID, d.FriendlyName)); d.Dispose(); }
        return list;
    }

    /// <summary>出力を開いて、渡した入力をすべて取り込み始める。</summary>
    public void Start(string outputId, IEnumerable<StripSettings> strips)
    {
        Stop();
        Error = null;
        MMDevice? device = null;
        var list = strips.ToList();
        try
        {
            WasapiPlayer? player = null;
            if (outputId == NoOutput)
            {
                OutputName = "出力なし";
                _rate = LocalRate(list) ?? 48000;
            }
            else
            {
                device = _enumerator.GetDevice(outputId);
                OutputName = device.FriendlyName;
                player = new WasapiPlayerBuilder().WithDevice(device).WithLatency(40).Build();
                _rate = player.DeviceMixFormat.SampleRate;
                player.Init(new MixProvider(this, _rate));
                player.PlaybackStopped += OnStopped;
                _player = player;
            }
            StartLan();
            foreach (var s in list) AddStrip(s, outputId);
            if (player != null) player.Play();
            else
            {
                _clockStop = false;
                _clock = new Thread(ClockLoop) { IsBackground = true, Name = "ミキサーの時計", Priority = ThreadPriority.Highest };
                _clock.Start();
            }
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
        if (_clock is { } c)
        {
            _clockStop = true;
            c.Join(1000);
            _clock = null;
        }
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
        _receiver?.Dispose(); _receiver = null;
        lock (_lock) { _sender?.Dispose(); _sender = null; }
        LanStatus = null;
    }

    /// <summary>出力なしのとき、取り込むデバイスの周波数に合わせる（変換しないで済むように）。</summary>
    private int? LocalRate(List<StripSettings> strips)
    {
        foreach (var s in strips.Where(s => !s.Vban))
        {
            try
            {
                using var d = _enumerator.GetDevice(s.DeviceId);
                using var client = d.CreateAudioClient();
                return client.MixFormat.SampleRate;
            }
            catch (Exception e) when (e is COMException or ArgumentException) { }
        }
        return null;
    }

    private void StartLan()
    {
        var notes = new List<string>();
        try
        {
            var rx = new VbanReceiver();
            rx.Packet += OnLanPacket;
            _receiver = rx;
        }
        catch (System.Net.Sockets.SocketException e)
        {
            notes.Add($"LAN の受け取り（UDP {Vban.Port}）を開けませんでした。VoiceMeeter の VBAN が同じ番号を使っていませんか？（{e.Message}）");
        }
        if (!string.IsNullOrWhiteSpace(SendTo))
        {
            try
            {
                _sender = new VbanSender(SendTo, SendName, _rate);
                notes.Add($"LAN へ送信中: {_sender.Target}・「{SendName}」・{_rate / 1000.0:0.0##} kHz・24 bit");
            }
            catch (Exception e) when (e is ArgumentException or System.Net.Sockets.SocketException)
            {
                notes.Add("LAN へ送れません: " + e.Message);
            }
        }
        LanStatus = notes.Count == 0 ? null : string.Join("\n", notes);
    }

    /// <summary>VBAN のパケットを、名前と送り元が合う入力へ入れる。</summary>
    private void OnLanPacket(byte[] data, Vban.Header h, string source)
    {
        lock (_lock)
        {
            foreach (var s in _strips)
            {
                var st = s.Processor.Settings;
                if (!st.Vban || st.StreamName != h.StreamName || (st.Source != "" && st.Source != source)) continue;
                s.OnLan(data, h, _rate);
            }
        }
    }

    /// <summary>出力なしのとき、実時間に合わせて少しずつ混ぜる。</summary>
    private void ClockLoop()
    {
        var sw = Stopwatch.StartNew();
        long produced = 0;
        var buf = new float[2 * 4800];
        while (!_clockStop)
        {
            long due = (long)(sw.Elapsed.TotalSeconds * _rate) - produced;
            if (due > _rate / 2) { produced += due - 256; due = 256; } // 止まっていた（スリープなど）なら飛ばす
            while (due >= 64)
            {
                int n = (int)Math.Min(due, 4800);
                Mix(buf.AsSpan(0, n * 2));
                produced += n; due -= n;
            }
            Thread.Sleep(2);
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
            if (strip == null) return (0, 0, null);
            string? err = strip.Error;
            if (s.Vban && strip.LanSilent && err == null) err = "LAN から届いていません（送り側の宛先とストリーム名を確かめてください）";
            return (strip.LanSilent && s.Vban ? 0 : strip.Processor.Peak, strip.Processor.GainReductionDb, err);
        }
    }

    private void AddStrip(StripSettings s, string outputId)
    {
        int target = s.Vban ? Math.Max(_rate * LanLatencyMs / 1000, 512) : _rate / 20; // 端末どうしは 50 ms ためる
        var strip = new Strip(new StripProcessor(_rate, s), new DriftBuffer(target));
        if (s.Vban)
        {
            strip.Active = true;
            if (_receiver == null) strip.Error = "LAN の受け取りを開けていません。";
        }
        else if (s.Loopback && s.DeviceId == outputId)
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
                strip.Active = true;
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
                if (!s.Active) continue;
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
        _sender?.Write(mixL, mixR);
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
        public volatile bool Active;
        public volatile string? Error;
        private float[] _l = [], _r = [];
        private uint _nextCounter;
        private long _lastLan;

        /// <summary>LAN から届いた 1 パケットを入れる。抜けたパケットは無音で埋めて時間をそろえる。</summary>
        public void OnLan(byte[] data, Vban.Header h, int outputRate)
        {
            int n = h.Samples;
            if (_l.Length < Math.Max(n, 256)) { _l = new float[Math.Max(n, 256)]; _r = new float[Math.Max(n, 256)]; }
            long now = Environment.TickCount64;
            uint lost = h.Counter - _nextCounter;
            if (now - _lastLan < 500 && lost is > 0 and < 8)
            {
                Array.Clear(_l, 0, n); Array.Clear(_r, 0, n);
                for (uint k = 0; k < lost; k++) Buffer.Write(_l.AsSpan(0, n), _r.AsSpan(0, n));
            }
            _nextCounter = h.Counter + 1;
            _lastLan = now;
            Buffer.RateRatio = (double)h.SampleRate / outputRate;
            Vban.Decode(data, h, _l, _r);
            Buffer.Write(_l.AsSpan(0, n), _r.AsSpan(0, n));
            Error = h.SampleRate == outputRate ? null : $"{h.SampleRate / 1000.0:0.0##} kHz を {outputRate / 1000.0:0.0##} kHz に変換中（音質は少し落ちます。送り側と出力の周波数をそろえると変換しません）";
        }

        /// <summary>LAN の入力が届いているか。</summary>
        public bool LanSilent => Environment.TickCount64 - _lastLan > 1000;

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

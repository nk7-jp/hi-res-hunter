using System.Runtime.InteropServices;
using System.Runtime.Versioning;
using HiResHunter.Core;
using NAudio.CoreAudioApi;
using NAudio.Wave;

namespace HiResHunter.App.Audio;

/// <summary>
/// 「LAN音声」: 出力デバイスで鳴っている音を VBAN で別の PC へ送る・LAN の音を受け取って既定の出力で鳴らす。
/// Mac 版の「LAN音声」と同じ使い方。細かく混ぜたいときはミキサーを使う。
/// </summary>
[SupportedOSPlatform("windows")]
public sealed class LanAudio : IDisposable
{
    private readonly MMDeviceEnumerator _enumerator = new();
    private WasapiRecorder? _recorder;
    private VbanSender? _sender;
    private float[] _l = [], _r = [];

    private IDisposable? _subscription;
    private WasapiPlayer? _player;
    private DriftBuffer? _buffer;
    private int _outputRate = 48000;
    private uint _nextCounter;
    private long _lastPacket;
    private float[] _rl = new float[256], _rr = new float[256];
    private volatile float _peak;

    public bool IsSending => _sender != null;
    public bool IsReceiving => _subscription != null;
    public string SendStatus { get; private set; } = "";
    public string? ReceiveError { get; private set; }
    /// <summary>鳴らす流れ（"名前@IP"）。空なら最初に届いたもの</summary>
    public string Selected { get; set; } = "";
    public int? SourceRate { get; private set; }
    public int OutputRate => _outputRate;
    public float Volume { get; set; } = 1;
    public bool Arriving => Environment.TickCount64 - Interlocked.Read(ref _lastPacket) < 1000;

    /// <summary>メーター用。前に読んでからのピーク</summary>
    public float TakePeak() { float p = _peak; _peak = 0; return p; }

    public static string Id(VbanStream s) => $"{s.Name}@{s.Source}";

    // MARK: 送る

    /// <param name="deviceId">送る音の出力デバイス。null なら既定の出力</param>
    public void StartSending(string? deviceId, string to, string name)
    {
        StopSending();
        if (string.IsNullOrWhiteSpace(to)) { SendStatus = "宛先の IP を入れてください。"; return; }
        MMDevice? device = null;
        try
        {
            device = deviceId == null ? _enumerator.GetDefaultAudioEndpoint(DataFlow.Render, Role.Multimedia) : _enumerator.GetDevice(deviceId);
            int rate;
            using (var client = device.CreateAudioClient()) rate = client.MixFormat.SampleRate;
            var sender = new VbanSender(to, string.IsNullOrWhiteSpace(name) ? Environment.MachineName : name.Trim(), rate);
            var rec = new WasapiRecorderBuilder().WithDevice(device).WithLoopbackCapture().WithBufferLength(20)
                .WithFormat(WaveFormat.CreateIeeeFloatWaveFormat(rate, 2)).Build();
            rec.DataAvailable += (buf, flags, _, _) =>
            {
                int frames = buf.Length / 8;
                if (_l.Length < frames) { _l = new float[frames]; _r = new float[frames]; }
                if (flags.HasFlag(AudioClientBufferFlags.Silent)) { Array.Clear(_l, 0, frames); Array.Clear(_r, 0, frames); }
                else
                {
                    var f = MemoryMarshal.Cast<byte, float>(buf);
                    for (int i = 0; i < frames; i++) { _l[i] = f[2 * i]; _r[i] = f[2 * i + 1]; }
                }
                sender.Write(_l.AsSpan(0, frames), _r.AsSpan(0, frames));
            };
            rec.StartRecording();
            _recorder = rec;
            _sender = sender;
            SendStatus = $"{device.FriendlyName} の音を {sender.Target} へ送信中（{rate / 1000.0:0.0##} kHz・24 bit）";
        }
        catch (Exception e) when (e is COMException or InvalidOperationException or ArgumentException or System.Net.Sockets.SocketException)
        {
            StopSending();
            SendStatus = "送れませんでした: " + e.Message;
        }
        finally { device?.Dispose(); }
    }

    public void StopSending()
    {
        if (_recorder is { } r)
        {
            _recorder = null;
            try { r.StopRecording(); } catch (COMException) { }
            r.Dispose();
        }
        _sender?.Dispose();
        _sender = null;
        SendStatus = "";
    }

    // MARK: 受け取る

    /// <param name="latencyMs">ためる時間。音楽 100・動画 30</param>
    public void StartReceiving(int latencyMs)
    {
        StopReceiving();
        ReceiveError = null;
        MMDevice? device = null;
        try
        {
            device = _enumerator.GetDefaultAudioEndpoint(DataFlow.Render, Role.Multimedia);
            var player = new WasapiPlayerBuilder().WithDevice(device).WithLatency(Math.Min(40, latencyMs)).Build();
            _outputRate = player.DeviceMixFormat.SampleRate;
            _buffer = new DriftBuffer(Math.Max(512, _outputRate * latencyMs / 1000));
            player.Init(new Provider(this, _outputRate));
            player.Play();
            _player = player;
        }
        catch (Exception e) when (e is COMException or InvalidOperationException or ArgumentException)
        {
            ReceiveError = "鳴らす出力を開けませんでした: " + e.Message;
            StopReceiving();
            return;
        }
        finally { device?.Dispose(); }
        _subscription = VbanHub.Subscribe(OnPacket);
        if (_subscription == null) { ReceiveError = VbanHub.Error; StopReceiving(keepError: true); }
    }

    public void StopReceiving(bool keepError = false)
    {
        _subscription?.Dispose();
        _subscription = null;
        if (_player is { } p)
        {
            _player = null;
            try { p.Stop(); } catch (COMException) { }
            p.Dispose();
        }
        _buffer = null;
        SourceRate = null;
        if (!keepError) ReceiveError = null;
    }

    private void OnPacket(byte[] data, Vban.Header h, string source)
    {
        var buffer = _buffer;
        if (buffer == null) return;
        string id = $"{h.StreamName}@{source}";
        if (Selected == "") Selected = id;
        if (id != Selected) return;
        int n = h.Samples;
        if (_rl.Length < n) { _rl = new float[n]; _rr = new float[n]; }
        long now = Environment.TickCount64;
        uint lost = h.Counter - _nextCounter;
        if (now - _lastPacket < 500 && lost is > 0 and < 8)
        {
            Array.Clear(_rl, 0, n); Array.Clear(_rr, 0, n);
            for (uint k = 0; k < lost; k++) buffer.Write(_rl.AsSpan(0, n), _rr.AsSpan(0, n));
        }
        _nextCounter = h.Counter + 1;
        Interlocked.Exchange(ref _lastPacket, now);
        SourceRate = h.SampleRate;
        buffer.RateRatio = (double)h.SampleRate / _outputRate;
        Vban.Decode(data, h, _rl, _rr);
        float peak = _peak;
        for (int i = 0; i < n; i++) peak = Math.Max(peak, Math.Max(Math.Abs(_rl[i]), Math.Abs(_rr[i])));
        _peak = peak;
        buffer.Write(_rl.AsSpan(0, n), _rr.AsSpan(0, n));
    }

    private sealed class Provider(LanAudio owner, int rate) : IWaveProvider
    {
        private float[] _l = [], _r = [];
        public WaveFormat WaveFormat { get; } = WaveFormat.CreateIeeeFloatWaveFormat(rate, 2);

        public int Read(Span<byte> buffer)
        {
            var f = MemoryMarshal.Cast<byte, float>(buffer);
            int frames = f.Length / 2;
            if (_l.Length < frames) { _l = new float[frames]; _r = new float[frames]; }
            var b = owner._buffer;
            if (b == null) { f.Clear(); return buffer.Length; }
            b.Read(_l.AsSpan(0, frames), _r.AsSpan(0, frames));
            float v = owner.Volume;
            for (int i = 0; i < frames; i++) { f[2 * i] = _l[i] * v; f[2 * i + 1] = _r[i] * v; }
            return buffer.Length;
        }
    }

    public void Dispose()
    {
        StopSending();
        StopReceiving();
        _enumerator.Dispose();
    }
}

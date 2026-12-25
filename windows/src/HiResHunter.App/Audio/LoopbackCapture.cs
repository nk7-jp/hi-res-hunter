using System.Runtime.InteropServices;
using System.Runtime.Versioning;
using HiResHunter.Core;
using NAudio.CoreAudioApi;
using NAudio.Wave;

namespace HiResHunter.App.Audio;

public sealed record OutputDevice(string? Id, string Name)
{
    public override string ToString() => Name;
}

/// <summary>
/// 出力デバイスで再生中の音を WASAPI のループバックで取り込む（共有モード）。
/// 取り込めるのは Windows のミックス後の音で、形式はそのデバイスの「既定の形式」になる。
/// 排他モードや ASIO で鳴らしている音は Windows のミキサーを通らないので取り込めない。
/// </summary>
[SupportedOSPlatform("windows")]
public sealed class LoopbackCapture : IDisposable
{
    private static readonly Guid IeeeFloat = new("00000003-0000-0010-8000-00aa00389b71");
    private readonly MMDeviceEnumerator _enumerator = new();
    private readonly MMDeviceNotificationClient _notifications;
    private readonly StereoFifo _fifo;
    private WasapiRecorder? _recorder;
    private float[] _l = new float[4096], _r = new float[4096];
    private string? _requestedId;
    private bool _stopping;

    public LoopbackCapture(StereoFifo fifo)
    {
        _fifo = fifo;
        _notifications = _enumerator.CreateNotificationClient();
        _notifications.DefaultDeviceChanged += (_, e) =>
        {
            if (_requestedId == null && e.Flow == DataFlow.Render && e.Role == Role.Multimedia) Restart("既定の出力が変わりました");
        };
        _notifications.DeviceAdded += (_, _) => DevicesChanged?.Invoke();
        _notifications.DeviceRemoved += (_, _) => DevicesChanged?.Invoke();
        _notifications.DeviceStateChanged += (_, _) => DevicesChanged?.Invoke();
    }

    public CaptureFormat? Format { get; private set; }
    public string DeviceName { get; private set; } = "";
    public bool IsRunning => _recorder != null;

    /// <summary>始まった・止まった・形式が変わったとき。止まった理由（エラーなら）を渡す</summary>
    public event Action<string?>? StateChanged;
    public event Action? DevicesChanged;

    public IReadOnlyList<OutputDevice> Devices()
    {
        var list = new List<OutputDevice>();
        string defaultName = _enumerator.TryGetDefaultAudioEndpoint(DataFlow.Render, Role.Multimedia, out var d) ? d.FriendlyName : "なし";
        d?.Dispose();
        list.Add(new OutputDevice(null, $"既定の出力（{defaultName}）"));
        foreach (var device in _enumerator.EnumerateAudioEndPoints(DataFlow.Render, DeviceState.Active))
        {
            list.Add(new OutputDevice(device.ID, device.FriendlyName));
            device.Dispose();
        }
        return list;
    }

    public void Start(string? deviceId)
    {
        Stop();
        _requestedId = deviceId;
        MMDevice? device = null;
        try
        {
            if (deviceId == null)
            {
                if (!_enumerator.TryGetDefaultAudioEndpoint(DataFlow.Render, Role.Multimedia, out device))
                    throw new InvalidOperationException("出力デバイスが見つかりません。");
            }
            else device = _enumerator.GetDevice(deviceId);
            DeviceName = device.FriendlyName;
            var recorder = new WasapiRecorderBuilder().WithDevice(device).WithLoopbackCapture().WithBufferLength(50).Build();
            var wf = recorder.WaveFormat;
            bool isFloat = wf.Encoding == WaveFormatEncoding.IeeeFloat || (wf is WaveFormatExtensible ext && ext.SubFormat == IeeeFloat);
            Format = new CaptureFormat(wf.SampleRate, wf.BitsPerSample, wf.Channels, isFloat ? SampleEncoding.Float : SampleEncoding.Pcm,
                wf is WaveFormatExtensible e2 ? e2.ValidBitsPerSample : 0);
            if (!Format.IsSupported) { recorder.Dispose(); throw new InvalidOperationException($"この形式には対応していません: {Format.Describe()}"); }
            recorder.DataAvailable += OnData;
            recorder.RecordingStopped += OnStopped;
            _recorder = recorder;
            _stopping = false;
            recorder.StartRecording();
            StateChanged?.Invoke(null);
        }
        catch (Exception e) when (e is COMException or InvalidOperationException or ArgumentException or UnauthorizedAccessException)
        {
            _recorder?.Dispose();
            _recorder = null;
            Format = null;
            StateChanged?.Invoke(Describe(e));
        }
        finally { device?.Dispose(); }
    }

    public void Stop()
    {
        if (_recorder is not { } r) return;
        _stopping = true;
        _recorder = null;
        r.DataAvailable -= OnData;
        r.RecordingStopped -= OnStopped;
        try { r.StopRecording(); } catch (Exception e) when (e is COMException or InvalidOperationException) { }
        r.Dispose();
        StateChanged?.Invoke(null);
    }

    private void Restart(string _)
    {
        if (_recorder == null && Format == null) return;
        Start(_requestedId);
    }

    private void OnData(ReadOnlySpan<byte> buffer, AudioClientBufferFlags flags, long _, long __)
    {
        var f = Format;
        if (f == null) return;
        int frames = buffer.Length / f.BlockAlign;
        if (_l.Length < frames) { _l = new float[frames * 2]; _r = new float[frames * 2]; }
        if (flags.HasFlag(AudioClientBufferFlags.Silent))
        {
            Array.Clear(_l, 0, frames);
            Array.Clear(_r, 0, frames);
        }
        else SampleDecoder.Decode(buffer, f, _l, _r);
        _fifo.Write(_l.AsSpan(0, frames), _r.AsSpan(0, frames));
    }

    /// <summary>デバイスが外れた、形式が変わったなどで止まったら、少し待って取り込み直す。</summary>
    private async void OnStopped(object? sender, StoppedEventArgs e)
    {
        if (_stopping || !ReferenceEquals(sender, _recorder)) return;
        _recorder?.Dispose();
        _recorder = null;
        StateChanged?.Invoke(e.Exception is { } ex ? Describe(ex) : null);
        await Task.Delay(700);
        if (_recorder == null && !_stopping) Start(_requestedId);
    }

    private static string Describe(Exception e) => (uint)e.HResult switch
    {
        0x8889000A => "ほかのアプリが排他モードでこのデバイスを使っているため、取り込めません。",   // AUDCLNT_E_DEVICE_IN_USE
        0x88890004 => "デバイスが外れたか、設定が変わりました。取り込み直しています…",           // AUDCLNT_E_DEVICE_INVALIDATED
        0x80070490 => "選んだデバイスが見つかりません。",                                       // E_NOTFOUND
        _ => e.Message,
    };

    public void Dispose()
    {
        Stop();
        _notifications.Dispose();
        _enumerator.Dispose();
    }
}

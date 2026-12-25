using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Runtime.Versioning;
using NAudio.CoreAudioApi;
using NAudio.CoreAudioApi.Interfaces;

namespace HiResHunter.App.Audio;

/// <summary>音を出しているアプリ 1 つ分（同じプロセスの複数のセッションはまとめる）。</summary>
public sealed class AppSession(uint processId, string name)
{
    internal readonly List<AudioSessionControl> Controls = [];
    public uint ProcessId { get; } = processId;
    public string Name { get; set; } = name;
    /// <summary>0〜1</summary>
    public float Peak { get; internal set; }
    public float Volume { get; internal set; } = 1;
    public bool Mute { get; internal set; }
    public bool Active { get; internal set; }
}

/// <summary>
/// 出力デバイスに音を出しているアプリの一覧と、それぞれの音量・ミュート（Windows の音量ミキサーと同じ仕組み）。
/// COM のオブジェクトを扱うので、画面のスレッドからだけ呼ぶ。
/// </summary>
[SupportedOSPlatform("windows")]
public sealed class AppSessions : IDisposable
{
    private readonly MMDeviceEnumerator _enumerator = new();
    private MMDevice? _device;
    private AudioSessionManager? _manager;
    private readonly Dictionary<uint, AppSession> _apps = [];
    private readonly Dictionary<uint, string> _names = [];

    public string DeviceName => _device?.FriendlyName ?? "";
    public IReadOnlyList<AppSession> Apps => _apps.Values.OrderBy(a => a.ProcessId == 0).ThenBy(a => a.Name, StringComparer.CurrentCultureIgnoreCase).ToList();

    /// <summary>見る出力デバイスを決める。null は既定の出力。</summary>
    public void SetDevice(string? deviceId)
    {
        Release();
        try
        {
            if (deviceId == null)
            {
                if (!_enumerator.TryGetDefaultAudioEndpoint(DataFlow.Render, Role.Multimedia, out var d)) return;
                _device = d;
            }
            else _device = _enumerator.GetDevice(deviceId);
            _manager = _device.AudioSessionManager;
            Refresh();
        }
        catch (Exception e) when (e is COMException or ArgumentException or InvalidOperationException) { Release(); }
    }

    /// <summary>アプリの増減を読み直す（1 秒に 1 回ほど）。</summary>
    /// <returns>一覧が変わったか</returns>
    public bool Refresh()
    {
        if (_manager == null) return false;
        var before = _apps.Keys.ToHashSet();
        foreach (var a in _apps.Values) { foreach (var c in a.Controls) c.Dispose(); a.Controls.Clear(); }
        try
        {
            _manager.RefreshSessions();
            var sessions = _manager.Sessions;
            for (int i = 0; i < sessions.Count; i++)
            {
                var s = sessions[i];
                if (s.State == AudioSessionState.AudioSessionStateExpired) { s.Dispose(); continue; }
                uint pid = s.IsSystemSoundsSession ? 0 : s.GetProcessID;
                if (!_apps.TryGetValue(pid, out var app)) _apps[pid] = app = new AppSession(pid, NameOf(pid, s));
                app.Controls.Add(s);
            }
        }
        catch (COMException) { }
        foreach (var pid in _apps.Where(kv => kv.Value.Controls.Count == 0).Select(kv => kv.Key).ToList()) _apps.Remove(pid);
        Update();
        return !before.SetEquals(_apps.Keys);
    }

    /// <summary>メーターと音量を読み直す（10 回/秒ほど）。</summary>
    public void Update()
    {
        foreach (var a in _apps.Values)
        {
            try
            {
                float peak = 0;
                bool active = false;
                foreach (var c in a.Controls)
                {
                    peak = Math.Max(peak, c.AudioMeterInformation.MasterPeakValue);
                    active |= c.State == AudioSessionState.AudioSessionStateActive;
                }
                a.Peak = peak;
                a.Active = active;
                if (a.Controls.Count > 0)
                {
                    a.Volume = a.Controls[0].SimpleAudioVolume.Volume;
                    a.Mute = a.Controls[0].SimpleAudioVolume.Mute;
                }
            }
            catch (COMException) { }
        }
    }

    public void SetVolume(AppSession app, float volume)
    {
        app.Volume = Math.Clamp(volume, 0, 1);
        foreach (var c in app.Controls)
            try { c.SimpleAudioVolume.Volume = app.Volume; } catch (COMException) { }
    }

    public void SetMute(AppSession app, bool mute)
    {
        app.Mute = mute;
        foreach (var c in app.Controls)
            try { c.SimpleAudioVolume.Mute = mute; } catch (COMException) { }
    }

    private string NameOf(uint pid, AudioSessionControl s)
    {
        if (pid == 0) return "システムの音";
        if (_names.TryGetValue(pid, out var cached)) return cached;
        string name = "";
        try
        {
            using var p = Process.GetProcessById((int)pid);
            try { name = p.MainModule?.FileVersionInfo.FileDescription ?? ""; } catch (Exception e) when (e is System.ComponentModel.Win32Exception or InvalidOperationException) { }
            if (string.IsNullOrWhiteSpace(name)) name = p.ProcessName;
        }
        catch (ArgumentException) { }
        if (string.IsNullOrWhiteSpace(name))
        {
            try { name = s.DisplayName; } catch (COMException) { }
        }
        if (string.IsNullOrWhiteSpace(name)) name = $"プロセス {pid}";
        return _names[pid] = name;
    }

    private void Release()
    {
        foreach (var a in _apps.Values) foreach (var c in a.Controls) c.Dispose();
        _apps.Clear();
        _manager?.Dispose();
        _manager = null;
        _device?.Dispose();
        _device = null;
    }

    public void Dispose()
    {
        Release();
        _enumerator.Dispose();
    }
}

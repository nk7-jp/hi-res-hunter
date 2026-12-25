using System.Text.Json;
using HiResHunter.Core;

namespace HiResHunter.App.Services;

/// <summary>画面の設定。%APPDATA%\HiResHunter\settings.json に保存する。</summary>
public sealed class Settings
{
    /// <summary>取り込む出力デバイスの ID。null は「Windows の既定の出力」に合わせる</summary>
    public string? DeviceId { get; set; }
    public string Layout { get; set; } = DashboardLayout.Standard.Name;
    public FrequencyScale Scale { get; set; } = FrequencyScale.Log;
    public int RadarRevolution { get; set; } = 60;
    public int RadarCenter { get; set; } = -60;
    public int SpectrumFloor { get; set; } = -120;
    public bool RadarShowPlr { get; set; } = true;
    public bool RadarShowMomentary { get; set; }
    public bool Explain { get; set; }
    public bool TopMost { get; set; }
    public bool MiniPanel { get; set; }
    /// <summary>このPCの解析結果を同じ LAN のほかの PC に送る</summary>
    public bool ShareSend { get; set; } = false;
    public string? MixerOutputId { get; set; }
    public List<StripSettings> MixerStrips { get; set; } = [];
    public bool MixerOn { get; set; }
    /// <summary>ミキサーの音を VBAN で送る宛先（IP かホスト名）。空なら送らない</summary>
    public string MixerSendTo { get; set; } = "";
    public string MixerSendName { get; set; } = "HiResHunter";
    /// <summary>LAN から受け取る音をためる時間（ms）: 音楽 100・動画 30</summary>
    public int MixerLanLatency { get; set; } = 100;
    /// <summary>「LAN音声」の送り先・名前・受け取る流れ・遅れ・音量</summary>
    public string LanSendTo { get; set; } = "";
    public string LanSendName { get; set; } = Environment.MachineName;
    public string LanStream { get; set; } = "";
    public int LanLatency { get; set; } = 100;
    public double LanVolume { get; set; } = 1;
    public double? MiniX { get; set; }
    public double? MiniY { get; set; }
    public double? WindowWidth { get; set; }
    public double? WindowHeight { get; set; }

    private static readonly JsonSerializerOptions Options = new() { WriteIndented = true };
    private static string FilePath => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "HiResHunter", "settings.json");

    public static Settings Load()
    {
        try { return JsonSerializer.Deserialize<Settings>(File.ReadAllText(FilePath), Options) ?? new(); }
        catch (Exception e) when (e is IOException or JsonException or UnauthorizedAccessException) { return new(); }
    }

    public void Save()
    {
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(FilePath)!);
            File.WriteAllText(FilePath, JsonSerializer.Serialize(this, Options));
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }
}

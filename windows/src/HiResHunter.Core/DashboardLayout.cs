namespace HiResHunter.Core;

public enum BlockKind { Spectrum, Radar, Level, Spectrogram, Loudness, Stereo, Apps }

/// <summary>A block on the 12 × 8 grid.</summary>
public readonly record struct BlockPlacement(BlockKind Kind, int Column, int Row, int ColumnSpan, int RowSpan);

public sealed record DashboardLayout(string Name, BlockPlacement[] Blocks)
{
    public const int Columns = 12, Rows = 8;

    /// <summary>Same as the Mac version's standard layout, with the loudness radar on it.</summary>
    public static readonly DashboardLayout Standard = new("リアルタイム監視",
    [
        new(BlockKind.Spectrum, 0, 0, 6, 4), new(BlockKind.Radar, 6, 0, 3, 4), new(BlockKind.Level, 9, 0, 3, 4),
        new(BlockKind.Spectrogram, 0, 4, 6, 4), new(BlockKind.Loudness, 6, 4, 3, 4), new(BlockKind.Stereo, 9, 4, 3, 4),
    ]);

    public static readonly DashboardLayout Loudness = new("ラウドネス",
    [
        new(BlockKind.Radar, 0, 0, 6, 8), new(BlockKind.Loudness, 6, 0, 3, 5), new(BlockKind.Level, 9, 0, 3, 5),
        new(BlockKind.Spectrum, 6, 5, 6, 3),
    ]);

    public static readonly DashboardLayout Spectrum = new("周波数",
    [
        new(BlockKind.Spectrum, 0, 0, 9, 4), new(BlockKind.Level, 9, 0, 3, 4),
        new(BlockKind.Spectrogram, 0, 4, 9, 4), new(BlockKind.Stereo, 9, 4, 3, 4),
    ]);

    /// <summary>アプリごとの音量を操作しながら見る画面（Windows）。</summary>
    public static readonly DashboardLayout Mixer = new("音量ミキサー",
    [
        new(BlockKind.Apps, 0, 0, 6, 8), new(BlockKind.Radar, 6, 0, 3, 4), new(BlockKind.Level, 9, 0, 3, 4),
        new(BlockKind.Spectrum, 6, 4, 6, 4),
    ]);

    public static readonly DashboardLayout[] Presets = [Standard, Loudness, Spectrum, Mixer];

    public override string ToString() => Name;
}

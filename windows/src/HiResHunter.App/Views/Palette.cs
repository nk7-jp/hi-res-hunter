using System.Globalization;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Media;

namespace HiResHunter.App.Views;

/// <summary>色と文字。Mac 版と同じ配色。</summary>
public static class Palette
{
    public static readonly Color Background = Color.FromRgb(15, 18, 20);
    public static readonly Color Panel = Color.FromRgb(26, 28, 33);
    public static readonly IBrush PanelBrush = new SolidColorBrush(Panel).ToImmutable();
    public static readonly IBrush Grid = new SolidColorBrush(Color.FromArgb(20, 255, 255, 255)).ToImmutable();
    public static readonly IBrush Label = new SolidColorBrush(Color.FromArgb(115, 255, 255, 255)).ToImmutable();
    public static readonly IBrush Value = new SolidColorBrush(Color.FromArgb(235, 255, 255, 255)).ToImmutable();
    public static readonly Color AccentColor = Color.FromRgb(64, 217, 191);
    public static readonly IBrush Accent = new SolidColorBrush(AccentColor).ToImmutable();
    public static readonly IBrush Peak = new SolidColorBrush(Color.FromRgb(255, 191, 64)).ToImmutable();
    public static readonly Color WarningColor = Color.FromRgb(255, 89, 77);
    public static readonly IBrush Warning = new SolidColorBrush(WarningColor).ToImmutable();
    public static readonly Color RadarPeak = Color.FromRgb(89, 204, 77);
    public static readonly Color RadarLoudness = Color.FromRgb(255, 158, 51);
    public static readonly Color RadarPlr = Color.FromRgb(115, 209, 255);
    public static readonly Color LeftColor = Color.FromRgb(89, 217, 115);
    public static readonly Color RightColor = Color.FromRgb(242, 204, 77);

    public static readonly Typeface Sans = new("Yu Gothic UI, Segoe UI, Noto Sans CJK JP, $Default");
    public static readonly Typeface SansBold = new("Yu Gothic UI, Segoe UI, Noto Sans CJK JP, $Default", FontStyle.Normal, FontWeight.SemiBold);
    public static readonly Typeface Mono = new("Cascadia Mono, Consolas, DejaVu Sans Mono, $Default");
    public static readonly Typeface MonoBold = new("Cascadia Mono, Consolas, DejaVu Sans Mono, $Default", FontStyle.Normal, FontWeight.SemiBold);

    public static IBrush Brush(Color c, double opacity = 1) =>
        new SolidColorBrush(Color.FromArgb((byte)(c.A * opacity), c.R, c.G, c.B)).ToImmutable();

    public static FormattedText Text(string s, double size, IBrush brush, Typeface? face = null) =>
        new(s, CultureInfo.CurrentCulture, FlowDirection.LeftToRight, face ?? Sans, size, brush);

    /// <summary>"-12.3" 形式。無音は "—"。</summary>
    public static string DB(double v) => double.IsFinite(v) && v > -200 ? v.ToString("0.0", CultureInfo.InvariantCulture) : "—";
}

/// <summary>
/// 自分で描くブロックの土台。数値の行を覚えておき、カーソルを当てるとその説明を出す。
/// </summary>
public abstract class MeterControl : Control
{
    private readonly List<(Rect Rect, string Key)> _rows = [];
    private string? _tipKey;

    protected MeterControl() => ClipToBounds = true;

    /// <summary>描くたびに最初に呼ぶ。</summary>
    protected void BeginRows() => _rows.Clear();

    /// <summary>説明のある数値の行。</summary>
    protected void Row(Rect r, string key)
    {
        if (Explanations.Metrics.ContainsKey(key)) _rows.Add((r, key));
    }

    /// <summary>文字を描く。align は 0 = 左、0.5 = 中央、1 = 右。</summary>
    protected static Size Draw(DrawingContext ctx, string s, double x, double y, double size, IBrush brush, Typeface? face = null, double align = 0)
    {
        var t = Palette.Text(s, size, brush, face);
        ctx.DrawText(t, new Point(x - t.Width * align, y));
        return new Size(t.Width, t.Height);
    }

    protected override void OnPointerMoved(PointerEventArgs e)
    {
        base.OnPointerMoved(e);
        var p = e.GetPosition(this);
        string? key = null;
        foreach (var (rect, k) in _rows) if (rect.Contains(p)) { key = k; break; }
        if (key == _tipKey) return;
        _tipKey = key;
        ToolTip.SetTip(this, key == null ? null : Explanations.Metrics[key]);
        ToolTip.SetIsOpen(this, key != null);
    }

    protected override void OnPointerExited(PointerEventArgs e)
    {
        base.OnPointerExited(e);
        _tipKey = null;
        ToolTip.SetIsOpen(this, false);
    }
}

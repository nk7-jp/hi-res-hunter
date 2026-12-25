using Avalonia;
using Avalonia.Input;
using Avalonia.Media;
using HiResHunter.Core;

namespace HiResHunter.App.Views;

/// <summary>
/// ラウドネスの履歴を円に描く（MusicScope の History のような図）。12 時から時計回りに時間が進む。
/// 緑がピーク（0 dB に届くと赤）、橙がショートターム、水色が PLR（ピーク − モーメンタリ）をマイナスにした値。
/// </summary>
public sealed class RadarView : MeterControl
{
    private const int AgeSteps = 5;
    private double? _hoverAngle;

    public RadarHistory History { get; set; } = new();
    public double Integrated { get; set; } = double.NegativeInfinity;
    public bool ShowPlr { get; set; } = true;
    public bool ShowMomentary { get; set; }

    public override void Render(DrawingContext ctx)
    {
        BeginRows();
        var size = Bounds.Size;
        var c = new Point(size.Width / 2, size.Height / 2);
        double R = Math.Min(size.Width, size.Height) / 2 - 12;
        if (R < 20) return;
        var h = History;
        int n = h.Slots, head = h.Head;
        double Angle(int i) => -Math.PI / 2 + 2 * Math.PI * i / n;
        Point P(int i, float db) { double a = Angle(i), r = RadarHistory.Position(db) * R; return new Point(c.X + Math.Cos(a) * r, c.Y + Math.Sin(a) * r); }

        // 目盛りの円。0 と +3 は赤
        for (int k = 0; k < RadarHistory.Rings.Length; k++)
        {
            float l = RadarHistory.Rings[k];
            double r = RadarHistory.Position(l) * R;
            bool hot = l >= 0;
            ctx.DrawEllipse(null, new Pen(hot ? Palette.Brush(Palette.WarningColor, 0.55) : Palette.Brush(Colors.White, 0.16), hot ? 1.2 : 1), c, r, r);
            if (l != 3 || R > 150)
                Draw(ctx, ((int)l).ToString(), c.X, c.Y - r - 6, 8, hot ? Palette.Warning : Palette.Label, Palette.Mono, 0.5);
        }

        if (ShowMomentary) Lines(ctx, i => h.Momentary[i], _ => false, Palette.Brush(Colors.White, 0.35).ToColor(), Colors.Transparent, 0.8);
        Lines(ctx, i => h.Peak[i], v => v >= -0.1f, Palette.RadarPeak, Palette.WarningColor, 1);
        Lines(ctx, i => h.ShortTerm[i], _ => false, Palette.RadarLoudness, Colors.Transparent, 1.2);
        if (ShowPlr) Lines(ctx, i => -h.Plr(i), _ => false, Palette.RadarPlr, Colors.Transparent, 1);

        // 今の位置
        double ha = Angle(head);
        ctx.DrawLine(new Pen(Palette.Brush(Colors.White, 0.5), 1), c, new Point(c.X + Math.Cos(ha) * R, c.Y + Math.Sin(ha) * R));

        // 中央: インテグレーテッド
        double inner = RadarHistory.RingPositions[0] * R * 0.7;
        ctx.DrawEllipse(Palette.PanelBrush, null, c, inner, inner);
        if (R > 50)
        {
            double fs = Math.Max(9, inner * 0.55);
            var t = Palette.Text(Palette.DB(Integrated), fs, Palette.Brush(Palette.RadarLoudness), Palette.MonoBold);
            ctx.DrawText(t, new Point(c.X - t.Width / 2, c.Y - t.Height / 2));
            if (inner > 16) Draw(ctx, "LUFS I", c.X, c.Y + inner * 0.6 - 5, 7, Palette.Label, null, 0.5);
            Row(new Rect(c.X - inner, c.Y - inner, inner * 2, inner * 2), "I");
        }

        // 凡例と 1 周の長さ
        double x = size.Width - 2;
        var legend = new (string, Color)[] { ("PLR", Palette.RadarPlr), ("ショートターム", Palette.RadarLoudness), ("ピーク", Palette.RadarPeak) };
        foreach (var (name, color) in legend)
        {
            if (name == "PLR" && !ShowPlr) continue;
            var s = Draw(ctx, name, x, size.Height - 14, 9, Palette.Label, null, 1);
            x -= s.Width + 3;
            var m = Draw(ctx, "━", x, size.Height - 14, 9, Palette.Brush(color), null, 1);
            x -= m.Width + 8;
        }
        Draw(ctx, $"1周 {h.Revolution / 60} 分", 2, 2, 9, Palette.Label);

        // カーソル: 針とその時刻の値
        if (_hoverAngle is { } ang)
        {
            int i = Math.Min(n - 1, (int)(ang * n));
            double a = Angle(i);
            ctx.DrawLine(new Pen(Palette.Brush(Colors.White, 0.7), 1), c, new Point(c.X + Math.Cos(a) * R, c.Y + Math.Sin(a) * R));
            double ago = (head - i + n) % n * 0.1;
            double y = 2;
            foreach (var (s, brush) in new (string, IBrush)[]
                     {
                         ($"-{(int)ago / 60}:{(int)ago % 60:00}", Palette.Value),
                         ("ピーク " + Palette.DB(h.Peak[i]), Palette.Brush(Palette.RadarPeak)),
                         ("S " + Palette.DB(h.ShortTerm[i]), Palette.Brush(Palette.RadarLoudness)),
                         ("PLR " + Palette.DB(h.Plr(i)), Palette.Brush(Palette.RadarPlr)),
                     })
            {
                y += Draw(ctx, s, size.Width - 2, y, 9, brush, Palette.Mono, 1).Height;
            }
        }

        // 線: データの切れ目と今の位置で途切れる。色と古さごとに 1 本のパスにまとめる
        void Lines(DrawingContext dc, Func<int, float> values, Func<float, bool> hot, Color color, Color hotColor, double width)
        {
            var geos = new StreamGeometry[AgeSteps, 2];
            var gcs = new StreamGeometryContext?[AgeSteps, 2];
            Point? prev = null;
            for (int i = 0; i < n; i++)
            {
                if (i == head) { prev = null; continue; }
                float v = values(i);
                if (!float.IsFinite(v) || v <= RadarHistory.Rings[0] - 20) { prev = null; continue; }
                var p = P(i, v);
                if (prev is { } q)
                {
                    int step = Math.Min(AgeSteps - 1, (head - i + n) % n * AgeSteps / n);
                    int hh = hot(v) ? 1 : 0;
                    if (gcs[step, hh] == null) { geos[step, hh] = new StreamGeometry(); gcs[step, hh] = geos[step, hh].Open(); }
                    var g = gcs[step, hh]!;
                    g.BeginFigure(q, false);
                    g.LineTo(p);
                    g.EndFigure(false);
                }
                prev = p;
            }
            for (int s = 0; s < AgeSteps; s++)
            {
                double alpha = 1 - 0.6 * s / (AgeSteps - 1);
                for (int k = 0; k < 2; k++)
                {
                    if (gcs[s, k] is not { } g) continue;
                    g.Dispose();
                    dc.DrawGeometry(null, new Pen(Palette.Brush(k == 0 ? color : hotColor, alpha), width), geos[s, k]);
                }
            }
        }
    }

    protected override void OnPointerMoved(PointerEventArgs e)
    {
        base.OnPointerMoved(e);
        var p = e.GetPosition(this);
        var size = Bounds.Size;
        double dx = p.X - size.Width / 2, dy = p.Y - size.Height / 2;
        double R = Math.Min(size.Width, size.Height) / 2 - 12;
        if (Math.Sqrt(dx * dx + dy * dy) > R + 8) _hoverAngle = null;
        else
        {
            double a = Math.Atan2(dx, -dy) / (2 * Math.PI);
            _hoverAngle = a < 0 ? a + 1 : a;
        }
        InvalidateVisual();
    }

    protected override void OnPointerExited(PointerEventArgs e)
    {
        base.OnPointerExited(e);
        _hoverAngle = null;
        InvalidateVisual();
    }
}

internal static class BrushExtensions
{
    public static Color ToColor(this IBrush b) => b is ISolidColorBrush s ? Color.FromArgb((byte)(s.Color.A * s.Opacity), s.Color.R, s.Color.G, s.Color.B) : Colors.White;
}

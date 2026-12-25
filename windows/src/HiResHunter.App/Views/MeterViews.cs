using Avalonia;
using Avalonia.Media;
using HiResHunter.App.Audio;
using HiResHunter.Core;

namespace HiResHunter.App.Views;

/// <summary>左右のレベルメーター（-60〜0 dBFS）と数値、直近 3 秒のダイナミクス、推定した元の音源。</summary>
public sealed class LevelView : MeterControl
{
    private const double Floor = -60;
    private const double RowH = 15;
    private static readonly Pen Tick = new(Palette.Grid, 1);
    public NumberFrame? Frame { get; set; }
    public DynamicsTracker? Dynamics { get; set; }

    public override void Render(DrawingContext ctx)
    {
        BeginRows();
        var b = Bounds;
        var f = Frame;
        // 行の数: 6 + 3、区切り 3 本、推定の欄（見出し・結果・根拠）
        const double rowsHeight = 9 * RowH + 3 * 7 + 68;
        // 幅があればメーターの右に数値を並べ、なければメーターの下に並べる。
        bool side = b.Width >= 300;
        double meterTop = 4;
        double meterBottom = side ? b.Height - 14 : Math.Max(meterTop + 20, b.Height - rowsHeight - 14);
        double barW = side ? 16 : Math.Min(22, (b.Width - 40) / 2 - 6);
        double x0 = 30;
        double meterRight = x0 + 2 * barW + 12;
        double Y(double db) => meterTop + (Math.Clamp(db, Floor, 0) / Floor) * (meterBottom - meterTop);
        foreach (int db in new[] { 0, -6, -12, -20, -30, -40, -60 })
        {
            double y = Y(db);
            ctx.DrawLine(Tick, new Point(x0 - 3, y), new Point(meterRight, y));
            Draw(ctx, db.ToString(), x0 - 5, y - 6, 8, Palette.Label, Palette.Mono, 1);
        }
        for (int ch = 0; ch < 2; ch++)
        {
            var c = f == null ? default : ch == 0 ? f.Left : f.Right;
            double x = x0 + 2 + ch * (barW + 8);
            var bar = new Rect(x, meterTop, barW, meterBottom - meterTop);
            ctx.FillRectangle(Palette.Brush(Colors.White, 0.04), bar);
            double rms = LevelMeter.DBFS(c.Rms), peak = LevelMeter.DBFS(c.Peak), max = LevelMeter.DBFS(c.MaxTruePeak);
            if (double.IsFinite(rms)) ctx.FillRectangle(Palette.Brush(Palette.AccentColor, 0.8), new Rect(x, Y(rms), barW, meterBottom - Y(rms)));
            if (double.IsFinite(peak)) ctx.FillRectangle(peak >= -0.1 ? Palette.Warning : Palette.Peak, new Rect(x, Y(peak) - 1, barW, 2));
            if (double.IsFinite(max)) ctx.FillRectangle(max > 0 ? Palette.Warning : Palette.Value, new Rect(x, Y(max) - 0.5, barW, 1));
            Draw(ctx, ch == 0 ? "L" : "R", x + barW / 2, meterBottom + 1, 9, Palette.Label, null, 0.5);
        }

        double left = side ? meterRight + 16 : 4, right = b.Width - 4;
        double ry = side ? Math.Max(4, (b.Height - rowsHeight) / 2) : meterBottom + 16;
        void R(string label, string value, IBrush? brush = null)
        {
            Draw(ctx, label, left, ry, 11, Palette.Label, Palette.Mono);
            Draw(ctx, value, right, ry, 11, brush ?? Palette.Value, Palette.Mono, 1);
            Row(new Rect(left, ry, right - left, RowH), label);
            ry += RowH;
        }
        void Divider()
        {
            ctx.DrawLine(Tick, new Point(left, ry + 3), new Point(right, ry + 3));
            ry += 7;
        }
        string Pair(Func<ChannelLevels, float> v) =>
            f == null ? "— / —" : $"{Palette.DB(LevelMeter.DBFS(v(f.Left)))} / {Palette.DB(LevelMeter.DBFS(v(f.Right)))}";
        R("Peak", Pair(c => c.Peak));
        R("RMS", Pair(c => c.Rms));
        R("True Peak", Pair(c => c.TruePeak));
        Divider();
        R("Max Peak", Pair(c => c.MaxPeak));
        double maxTp = f == null ? double.NaN : LevelMeter.DBFS(Math.Max(f.Left.MaxTruePeak, f.Right.MaxTruePeak));
        R("Max TP", Pair(c => c.MaxTruePeak), maxTp > -1 ? Palette.Warning : null);
        R("Clips", f == null ? "0 / 0" : $"{f.Left.Clips} / {f.Right.Clips}", f != null && f.Left.Clips + f.Right.Clips > 0 ? Palette.Warning : null);
        Divider();
        var d = Dynamics;
        string Num(double v, string unit) => double.IsFinite(v) ? $"{v.ToString("0.0", System.Globalization.CultureInfo.InvariantCulture)} {unit}" : "—";
        R("Crest", Num(d?.Crest ?? double.NaN, "dB"));
        R("PLR", Num(f == null || d == null ? double.NaN : d.Plr(f.Loudness.ShortTerm), "LU"));
        double bal = d?.Balance ?? double.NaN;
        R("バランス", !double.IsFinite(bal) ? "—" : Math.Abs(bal) < 0.05 ? "中央" : $"{(bal > 0 ? "L" : "R")} +{Math.Abs(bal).ToString("0.0", System.Globalization.CultureInfo.InvariantCulture)} dB",
            Math.Abs(bal) >= 3 ? Palette.Peak : null);
        Divider();

        // 推定した元の音源
        var g = f?.Bitrate ?? BitrateGuess.Waiting;
        Draw(ctx, "推定音源（直近30秒）", left, ry, 10, Palette.Label, Palette.Sans);
        Row(new Rect(left, ry, right - left, 50), "推定音源");
        ry += 15;
        var color = g.Lossy switch { true => Palette.Peak, false => Palette.Accent, _ => Palette.Value };
        // 「ロスレスらしい（44.1 kHz の音源）」は括弧の中を小さく 2 行目に
        string title = g.Title, sub = "";
        int open = title.IndexOf('（');
        if (open > 0 && title.EndsWith('）')) { sub = title[(open + 1)..^1]; title = title[..open]; }
        DrawFit(ctx, title, left, ry, right - left, 14, color, Palette.SansBold);
        ry += 20;
        if (sub != "") { DrawFit(ctx, sub, left, ry, right - left, 11, Palette.Value, Palette.Sans); ry += 16; }
        var parts = new List<string>();
        if (g.CutoffHz is { } hz) parts.Add($"上限 {hz / 1000:0.0} kHz");
        if (g.ConfidenceText != "") parts.Add(g.ConfidenceText);
        parts.Add($"{g.Seconds}/{BitrateEstimator.WindowSeconds} 秒");
        DrawFit(ctx, string.Join(" ・ ", parts), left, ry, right - left, 10, Palette.Label, Palette.Sans);
    }

    /// <summary>幅に収まるよう文字を小さくして描く。</summary>
    private static void DrawFit(DrawingContext ctx, string s, double x, double y, double width, double size, IBrush brush, Typeface face)
    {
        var t = Palette.Text(s, size, brush, face);
        if (t.Width > width && width > 20) t = Palette.Text(s, Math.Max(8, size * width / t.Width), brush, face);
        ctx.DrawText(t, new Point(x, y));
    }
}

/// <summary>ラウドネス（M・S・I・LRA）と配信サービスの基準との差。</summary>
public sealed class LoudnessView : MeterControl
{
    private static readonly (string Name, double Lufs)[] Targets =
        [("Spotify", -14), ("Apple Music", -16), ("YouTube", -14), ("EBU R128", -23)];
    public NumberFrame? Frame { get; set; }

    public override void Render(DrawingContext ctx)
    {
        BeginRows();
        var b = Bounds;
        var l = Frame?.Loudness ?? LoudnessValues.Empty;
        // 狭いとき（標準の画面では円と同じ幅）は I と LRA を 2 段目に回す
        bool narrow = b.Width < 330;
        double x = 4, rowY = 2;
        void Big(string label, double v, bool highlight = false)
        {
            Draw(ctx, label, x, rowY, 10, Palette.Label);
            var s = Draw(ctx, Palette.DB(v), x, rowY + 13, highlight ? 22 : 15, highlight ? Palette.Accent : Palette.Value, highlight ? Palette.MonoBold : Palette.Mono);
            Draw(ctx, "LUFS", x + s.Width + 3, rowY + 13 + s.Height - 13, 9, Palette.Label);
            Row(new Rect(x, rowY, s.Width + 30, 42), label);
            x += s.Width + 40;
        }
        Big("M", l.Momentary);
        Big("S", l.ShortTerm);
        if (narrow) { x = 4; rowY = 44; }
        Big("I", l.Integrated, true);
        Draw(ctx, "LRA", x, rowY, 10, Palette.Label);
        var lra = Draw(ctx, $"{l.Range:0.0} LU", x, rowY + 13, 15, Palette.Value, Palette.Mono);
        Row(new Rect(x, rowY, lra.Width, 42), "LRA");

        double y = rowY + 48;
        var mm = Draw(ctx, $"Max M {Palette.DB(l.MaxMomentary)}", 4, y, 11, Palette.Value, Palette.Mono);
        Row(new Rect(4, y, mm.Width, 15), "Max M");
        var ms = Draw(ctx, $"Max S {Palette.DB(l.MaxShortTerm)}", 4 + mm.Width + 16, y, 11, Palette.Value, Palette.Mono);
        Row(new Rect(4 + mm.Width + 16, y, ms.Width, 15), "Max S");
        y += 20;
        ctx.DrawLine(new Pen(Palette.Grid, 1), new Point(4, y), new Point(b.Width - 4, y));
        y += 5;
        double tp = Frame == null ? double.NegativeInfinity : LevelMeter.DBFS(Math.Max(Frame.Left.MaxTruePeak, Frame.Right.MaxTruePeak));
        double top = y;
        foreach (var (name, lufs) in Targets)
        {
            Draw(ctx, name, 4, y, 11, Palette.Label, Palette.Mono);
            string diff = double.IsFinite(l.Integrated) ? $"{l.Integrated - lufs:+0.0;-0.0} LU" : "—";
            bool loud = double.IsFinite(l.Integrated) && l.Integrated - lufs > 0.5;
            Draw(ctx, diff, b.Width - 24, y, 11, loud ? Palette.Peak : Palette.Value, Palette.Mono, 1);
            bool over = tp > -1;
            Draw(ctx, over ? "▲" : "✓", b.Width - 6, y, 11, over ? Palette.Warning : Palette.Accent, null, 1);
            y += 16;
        }
        Row(new Rect(0, top, b.Width, y - top), "配信");
    }
}

/// <summary>ゴニオメーター、位相相関、L/R と M/S の大きさ。</summary>
public sealed class StereoView : MeterControl
{
    private static readonly IBrush Dot = Palette.Brush(Palette.AccentColor, 0.55);
    private static readonly Pen Frame1 = new(Palette.Brush(Colors.White, 0.12), 1);
    public IGraphSource? Engine { get; set; }
    public NumberFrame? Frame { get; set; }

    public override void Render(DrawingContext ctx)
    {
        BeginRows();
        var b = Bounds;
        const double rows = 60;
        double side = Math.Max(10, Math.Min(b.Width - 8, b.Height - rows - 8));
        var c = new Point(b.Width / 2, 4 + side / 2);
        double r = side / 2;
        // 菱形の枠（L と R の軸）と中心の十字
        var diamond = new StreamGeometry();
        using (var g = diamond.Open())
        {
            g.BeginFigure(new Point(c.X, c.Y - r), false);
            g.LineTo(new Point(c.X + r, c.Y)); g.LineTo(new Point(c.X, c.Y + r)); g.LineTo(new Point(c.X - r, c.Y));
            g.EndFigure(true);
        }
        ctx.DrawGeometry(null, Frame1, diamond);
        ctx.DrawLine(Frame1, new Point(c.X, c.Y - r), new Point(c.X, c.Y + r));
        ctx.DrawLine(Frame1, new Point(c.X - r, c.Y), new Point(c.X + r, c.Y));
        Draw(ctx, "L", c.X - r / 2 - 10, c.Y - r / 2 - 12, 9, Palette.Label);
        Draw(ctx, "R", c.X + r / 2 + 4, c.Y - r / 2 - 12, 9, Palette.Label);
        float gain = 1;
        Engine?.Read(f =>
        {
            gain = f.ScopeGain;
            foreach (var (px, py) in f.Points)
            {
                double x = c.X + Math.Clamp(px * gain, -1, 1) * r, y = c.Y - Math.Clamp(py * gain, -1, 1) * r;
                ctx.FillRectangle(Dot, new Rect(x - 0.75, y - 0.75, 1.5, 1.5));
            }
        });
        if (gain > 1.01) Draw(ctx, $"AGC +{20 * Math.Log10(gain):0} dB", 2, 2, 9, Palette.Label);

        double y0 = 4 + side + 6;
        var v = Frame?.Stereo ?? default;
        Draw(ctx, "位相相関", 4, y0, 11, Palette.Label);
        Draw(ctx, $"{v.Correlation:+0.00;-0.00}", b.Width - 4, y0, 11, v.Correlation < 0 ? Palette.Warning : Palette.Value, Palette.Mono, 1);
        Row(new Rect(0, y0, b.Width, 15), "位相相関");
        var bar = new Rect(4, y0 + 17, b.Width - 8, 4);
        ctx.FillRectangle(Palette.Brush(Colors.White, 0.08), bar);
        double cx = bar.Left + (v.Correlation + 1) / 2 * bar.Width;
        ctx.FillRectangle(v.Correlation < 0 ? Palette.Warning : Palette.Accent, new Rect(cx - 2, bar.Top - 2, 4, 8));
        double y1 = y0 + 26;
        Draw(ctx, "L / R", 4, y1, 11, Palette.Label);
        Draw(ctx, $"{Palette.DB(LevelMeter.DBFS(v.LeftRms))} / {Palette.DB(LevelMeter.DBFS(v.RightRms))}", b.Width - 4, y1, 11, Palette.Value, Palette.Mono, 1);
        Row(new Rect(0, y1, b.Width, 15), "L / R");
        Draw(ctx, "M / S", 4, y1 + 15, 11, Palette.Label);
        Draw(ctx, $"{Palette.DB(LevelMeter.DBFS(v.MidRms))} / {Palette.DB(LevelMeter.DBFS(v.SideRms))}", b.Width - 4, y1 + 15, 11, Palette.Value, Palette.Mono, 1);
        Row(new Rect(0, y1 + 15, b.Width, 15), "M / S");
    }
}

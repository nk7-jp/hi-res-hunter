using Avalonia;
using Avalonia.Input;
using Avalonia.Media;
using HiResHunter.App.Audio;
using HiResHunter.Core;

namespace HiResHunter.App.Views;

/// <summary>周波数ごとの強さ（dBFS）。塗りが今の値、黄色い線がピークホールド。</summary>
public sealed class SpectrumView : MeterControl
{
    private const float Top = 0;
    /// <summary>縦軸の下限（-60 / -90 / -120 / -200 dB）。</summary>
    public float Bottom { get; set; } = -120;
    private static readonly IBrush Fill = Palette.Brush(Palette.AccentColor, 0.25);
    private static readonly Pen Line = new(Palette.Accent, 1.2);
    private static readonly Pen PeakLine = new(Palette.Peak, 1);
    private static readonly Pen GridPen = new(Palette.Grid, 1);
    private static readonly Pen CursorPen = new(Palette.Brush(Colors.White, 0.5), 1);
    private Point? _hover;
    private float[] _col = [], _peakCol = [];

    public IGraphSource? Engine { get; set; }
    public FrequencyScale Scale { get; set; } = FrequencyScale.Log;

    public override void Render(DrawingContext ctx)
    {
        BeginRows();
        var b = Bounds;
        const double left = 34, bottom = 16;
        var plot = new Rect(left, 4, Math.Max(1, b.Width - left - 4), Math.Max(1, b.Height - bottom - 4));
        double rate = 48000;
        int width = (int)plot.Width;
        bool has = false;
        Engine?.Read(f =>
        {
            rate = f.SampleRate;
            if (f.Spectrum.Length == 0) return;
            has = true;
            var axis = new FrequencyAxis(Scale, rate / 2);
            if (_col.Length != width) { _col = new float[width]; _peakCol = new float[width]; }
            double binHz = rate / f.FftSize;
            for (int x = 0; x < width; x++)
            {
                double f0 = axis.Frequency((double)x / width), f1 = axis.Frequency((double)(x + 1) / width);
                int lo = Math.Clamp((int)(f0 / binHz), 1, f.Spectrum.Length - 1);
                int hi = Math.Clamp((int)Math.Ceiling(f1 / binHz), lo + 1, f.Spectrum.Length);
                if (hi - lo <= 1 && lo + 1 < f.Spectrum.Length && f.PeakHold.Length == f.Spectrum.Length)
                {
                    // 1 ビンより細い列（対数軸の低音側）は、隣のビンとの間をつないで階段にしない
                    double pos = (f0 + f1) / 2 / binHz;
                    int i0 = Math.Clamp((int)pos, 1, f.Spectrum.Length - 2);
                    float t = (float)Math.Clamp(pos - i0, 0, 1);
                    _col[x] = f.Spectrum[i0] + (f.Spectrum[i0 + 1] - f.Spectrum[i0]) * t;
                    _peakCol[x] = f.PeakHold[i0] + (f.PeakHold[i0 + 1] - f.PeakHold[i0]) * t;
                    continue;
                }
                float m = float.NegativeInfinity, p = float.NegativeInfinity;
                for (int i = lo; i < hi; i++)
                {
                    if (f.Spectrum[i] > m) m = f.Spectrum[i];
                    if (i < f.PeakHold.Length && f.PeakHold[i] > p) p = f.PeakHold[i];
                }
                _col[x] = m; _peakCol[x] = p;
            }
        });
        var ax = new FrequencyAxis(Scale, rate / 2);
        double Y(float db) => plot.Top + (Top - Math.Clamp(db, Bottom, Top)) / (Top - Bottom) * plot.Height;

        int step = Bottom < -150 ? 40 : Bottom > -70 ? 10 : 20;
        for (int db = 0; db >= Bottom; db -= step)
        {
            double y = Y(db);
            ctx.DrawLine(GridPen, new Point(plot.Left, y), new Point(plot.Right, y));
            Draw(ctx, db.ToString(), left - 4, y - 6, 9, Palette.Label, Palette.Mono, 1);
        }
        foreach (var f in ax.GridFrequencies())
        {
            double x = plot.Left + ax.Position(f) * plot.Width;
            ctx.DrawLine(GridPen, new Point(x, plot.Top), new Point(x, plot.Bottom));
            Draw(ctx, FrequencyAxis.FormatHz(f), x, plot.Bottom + 2, 9, Palette.Label, Palette.Mono, 0.5);
        }
        if (!has) return;

        var area = new StreamGeometry();
        using (var g = area.Open())
        {
            g.BeginFigure(new Point(plot.Left, plot.Bottom), true);
            for (int x = 0; x < width; x++) g.LineTo(new Point(plot.Left + x + 0.5, Y(_col[x])));
            g.LineTo(new Point(plot.Left + width, plot.Bottom));
            g.EndFigure(true);
        }
        ctx.DrawGeometry(Fill, null, area);
        ctx.DrawGeometry(null, Line, Polyline(_col, plot, Y));
        ctx.DrawGeometry(null, PeakLine, Polyline(_peakCol, plot, Y));

        if (_hover is { } h && plot.Contains(h))
        {
            ctx.DrawLine(CursorPen, new Point(h.X, plot.Top), new Point(h.X, plot.Bottom));
            int x = Math.Clamp((int)(h.X - plot.Left), 0, width - 1);
            double freq = ax.Frequency((h.X - plot.Left) / plot.Width);
            string text = $"{freq:0} Hz  {NoteName.Of(freq)}  {Palette.DB(_col[x])} dB";
            Draw(ctx, text, plot.Right - 4, plot.Top + 2, 10, Palette.Value, Palette.Mono, 1);
        }
    }

    private static StreamGeometry Polyline(float[] values, Rect plot, Func<float, double> y)
    {
        var geo = new StreamGeometry();
        using var g = geo.Open();
        for (int x = 0; x < values.Length; x++)
        {
            var p = new Point(plot.Left + x + 0.5, y(values[x]));
            if (x == 0) g.BeginFigure(p, false); else g.LineTo(p);
        }
        if (values.Length > 0) g.EndFigure(false);
        return geo;
    }

    protected override void OnPointerMoved(PointerEventArgs e)
    {
        base.OnPointerMoved(e);
        _hover = e.GetPosition(this);
        InvalidateVisual();
    }

    protected override void OnPointerExited(PointerEventArgs e)
    {
        base.OnPointerExited(e);
        _hover = null;
        InvalidateVisual();
    }
}

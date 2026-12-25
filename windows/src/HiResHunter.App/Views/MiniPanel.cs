using Avalonia;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Media;
using HiResHunter.App.Audio;
using HiResHunter.Core;

namespace HiResHunter.App.Views;

/// <summary>いつも手前に出す小さなパネル。ドラッグで好きな場所に動かせて、画面の端に吸い付く。</summary>
public sealed class MiniPanel : Window
{
    private const double Snap = 16;
    private readonly MiniView _view = new();
    private bool _dragging;

    public MiniPanel()
    {
        Width = 260;
        Height = 120;
        CanResize = false;
        Topmost = true;
        ShowInTaskbar = false;
        WindowDecorations = Avalonia.Controls.WindowDecorations.None;
        Background = Palette.PanelBrush;
        Opacity = 0.93;
        Title = "Hi-Res Hunter ミニパネル";
        Content = new Border { Padding = new Thickness(10, 8), Child = _view };
        PointerPressed += (_, e) =>
        {
            if (!e.GetCurrentPoint(this).Properties.IsLeftButtonPressed) return;
            _dragging = true;
            BeginMoveDrag(e);
        };
        PointerReleased += (_, _) => SnapToEdges();
        PositionChanged += (_, _) => { if (_dragging) Moved?.Invoke(Position); };
    }

    /// <summary>動かし終えたとき（保存用）。</summary>
    public event Action<PixelPoint>? Moved;

    public void Update(NumberFrame frame, double sampleRate)
    {
        _view.Frame = frame;
        _view.SampleRate = sampleRate;
        _view.InvalidateVisual();
    }

    /// <summary>画面の端から Snap 以内なら端にそろえる。</summary>
    public void SnapToEdges()
    {
        _dragging = false;
        var screen = Screens.ScreenFromWindow(this) ?? Screens.Primary;
        if (screen == null) return;
        var area = screen.WorkingArea;
        double scale = screen.Scaling;
        int w = (int)(Bounds.Width * scale), h = (int)(Bounds.Height * scale), snap = (int)(Snap * scale);
        var p = Position;
        int x = Math.Clamp(p.X, area.X, area.Right - w), y = Math.Clamp(p.Y, area.Y, area.Bottom - h);
        if (x - area.X < snap) x = area.X;
        if (area.Right - (x + w) < snap) x = area.Right - w;
        if (y - area.Y < snap) y = area.Y;
        if (area.Bottom - (y + h) < snap) y = area.Bottom - h;
        Position = new PixelPoint(x, y);
        Moved?.Invoke(Position);
    }

    private sealed class MiniView : MeterControl
    {
        public NumberFrame? Frame;
        public double SampleRate;

        public override void Render(DrawingContext ctx)
        {
            BeginRows();
            var b = Bounds;
            var l = Frame?.Loudness ?? LoudnessValues.Empty;
            Draw(ctx, "Hi-Res Hunter", 0, 0, 10, Palette.Label, Palette.SansBold);
            Draw(ctx, $"{SampleRate / 1000:0.0##} kHz", b.Width, 0, 10, Palette.Label, Palette.Mono, 1);
            double x = 0;
            foreach (var (label, v, hi) in new[] { ("M", l.Momentary, false), ("S", l.ShortTerm, false), ("I", l.Integrated, true) })
            {
                Draw(ctx, label, x, 18, 10, Palette.Label);
                var s = Draw(ctx, Palette.DB(v), x, 30, hi ? 22 : 16, hi ? Palette.Accent : Palette.Value, hi ? Palette.MonoBold : Palette.Mono);
                Row(new Rect(x, 18, s.Width, 40), label);
                x += Math.Max(s.Width, 50) + 14;
            }
            double tp = Frame == null ? double.NegativeInfinity : LevelMeter.DBFS(Math.Max(Frame.Left.MaxTruePeak, Frame.Right.MaxTruePeak));
            Draw(ctx, $"Max TP {Palette.DB(tp)}  LRA {l.Range:0.0}", 0, 64, 11, tp > -1 ? Palette.Warning : Palette.Value, Palette.Mono);
            Row(new Rect(0, 64, b.Width, 15), "Max TP");
            // 左右の RMS とピークの細いバー
            for (int ch = 0; ch < 2; ch++)
            {
                var c = Frame == null ? default : ch == 0 ? Frame.Left : Frame.Right;
                var bar = new Rect(0, 84 + ch * 7, b.Width, 4);
                ctx.FillRectangle(Palette.Brush(Colors.White, 0.06), bar);
                double rms = LevelMeter.DBFS(c.Rms), peak = LevelMeter.DBFS(c.Peak);
                double X(double db) => Math.Clamp(1 + db / 60, 0, 1) * bar.Width;
                if (double.IsFinite(rms)) ctx.FillRectangle(Palette.Accent, new Rect(0, bar.Top, X(rms), 4));
                if (double.IsFinite(peak)) ctx.FillRectangle(peak >= -0.1 ? Palette.Warning : Palette.Peak, new Rect(X(peak) - 1, bar.Top, 2, 4));
            }
        }
    }
}

using System.Runtime.InteropServices;
using Avalonia;
using Avalonia.Input;
using Avalonia.Media;
using Avalonia.Media.Imaging;
using Avalonia.Platform;
using HiResHunter.App.Audio;
using HiResHunter.Core;

namespace HiResHunter.App.Views;

/// <summary>スペクトラムの時間変化。横が時間（右が今）、縦が周波数。</summary>
public sealed class SpectrogramView : MeterControl
{
    private static readonly Pen GridPen = new(Palette.Brush(Colors.White, 0.12), 1);
    private WriteableBitmap? _bitmap;
    private Point? _hover;

    public AnalysisEngine? Engine { get; set; }
    public FrequencyScale Scale { get; set; } = FrequencyScale.Log;

    public override void Render(DrawingContext ctx)
    {
        var b = Bounds;
        const double left = 34;
        var plot = new Rect(left, 2, Math.Max(1, b.Width - left - 2), Math.Max(1, b.Height - 4));
        double rate = 48000;
        Engine?.Read(f =>
        {
            rate = f.SampleRate;
            if (f.Spectrogram.Length == 0) return;
            if (_bitmap == null || _bitmap.PixelSize.Width != f.SpectrogramWidth || _bitmap.PixelSize.Height != f.SpectrogramHeight)
            {
                _bitmap?.Dispose();
                _bitmap = new WriteableBitmap(new PixelSize(f.SpectrogramWidth, f.SpectrogramHeight), new Vector(96, 96),
                    PixelFormat.Bgra8888, AlphaFormat.Opaque);
            }
            using var fb = _bitmap.Lock();
            var src = MemoryMarshal.AsBytes(f.Spectrogram.AsSpan());
            int row = f.SpectrogramWidth * 4;
            unsafe
            {
                for (int y = 0; y < f.SpectrogramHeight; y++)
                    src.Slice(y * row, row).CopyTo(new Span<byte>((byte*)fb.Address + y * fb.RowBytes, row));
            }
        });
        ctx.FillRectangle(Brushes.Black, plot);
        if (_bitmap != null)
        {
            using (ctx.PushRenderOptions(new RenderOptions { BitmapInterpolationMode = BitmapInterpolationMode.LowQuality }))
                ctx.DrawImage(_bitmap, new Rect(_bitmap.Size), plot);
        }
        var ax = new FrequencyAxis(Scale, rate / 2);
        foreach (var f in ax.GridFrequencies())
        {
            double y = plot.Bottom - ax.Position(f) * plot.Height;
            ctx.DrawLine(GridPen, new Point(plot.Left, y), new Point(plot.Left + 6, y));
            Draw(ctx, FrequencyAxis.FormatHz(f), left - 4, y - 6, 9, Palette.Label, Palette.Mono, 1);
        }
        if (_hover is { } h && plot.Contains(h))
        {
            double freq = ax.Frequency((plot.Bottom - h.Y) / plot.Height);
            ctx.DrawLine(new Pen(Palette.Brush(Colors.White, 0.5), 1), new Point(plot.Left, h.Y), new Point(plot.Right, h.Y));
            Draw(ctx, $"{freq:0} Hz  {NoteName.Of(freq)}", plot.Right - 4, plot.Top + 2, 10, Palette.Value, Palette.Mono, 1);
        }
    }

    protected override void OnPointerMoved(PointerEventArgs e)
    {
        base.OnPointerMoved(e);
        _hover = e.GetPosition(this);
    }

    protected override void OnPointerExited(PointerEventArgs e)
    {
        base.OnPointerExited(e);
        _hover = null;
    }
}

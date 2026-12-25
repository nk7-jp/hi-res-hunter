using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Layout;
using Avalonia.Media;
using HiResHunter.App.Audio;

namespace HiResHunter.App.Views;

/// <summary>アプリごとの音量・ミュートとメーター（Windows の音量ミキサーと同じもの）。</summary>
public sealed class AppMixerView : DockPanel
{
    private readonly StackPanel _rows = new() { Spacing = 2 };
    private readonly TextBlock _device = new() { Foreground = Palette.Label, FontSize = 10, Margin = new Thickness(0, 0, 0, 4), TextTrimming = TextTrimming.CharacterEllipsis };
    private readonly TextBlock _empty = new() { Text = "音を出しているアプリはありません。", Foreground = Palette.Label, FontSize = 11, Margin = new Thickness(0, 6) };
    private readonly List<Row> _list = [];

    public AppMixerView()
    {
        SetDock(_device, Dock.Top);
        Children.Add(_device);
        Children.Add(new ScrollViewer { Content = _rows, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled });
    }

    /// <summary>音量やミュートを変えたとき。</summary>
    public event Action<AppSession, float>? VolumeChanged;
    public event Action<AppSession, bool>? MuteChanged;

    public void SetApps(IReadOnlyList<AppSession> apps, string deviceName)
    {
        _device.Text = deviceName.Length > 0 ? $"出力: {deviceName}" : "";
        _rows.Children.Clear();
        _list.Clear();
        if (apps.Count == 0) { _rows.Children.Add(_empty); return; }
        foreach (var a in apps)
        {
            var row = new Row(a, this);
            _list.Add(row);
            _rows.Children.Add(row.Panel);
        }
    }

    /// <summary>メーターと、ほかで変えられた音量・ミュートを表示に反映する。</summary>
    public void Refresh()
    {
        foreach (var r in _list) r.Refresh();
    }

    private sealed class Row
    {
        public readonly Grid Panel = new() { ColumnDefinitions = new ColumnDefinitions("*,90,130,40,Auto"), Height = 26 };
        private readonly AppSession _app;
        private readonly Meter _meter = new() { Height = 6, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(6, 0) };
        private readonly Slider _slider = new() { Minimum = 0, Maximum = 100, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(4, -8) };
        private readonly TextBlock _value = new() { Foreground = Palette.Value, FontSize = 11, VerticalAlignment = VerticalAlignment.Center, TextAlignment = TextAlignment.Right };
        private readonly ToggleButton _mute = new() { Content = "ミュート", FontSize = 10, Padding = new Thickness(6, 1), Margin = new Thickness(6, 0, 0, 0), VerticalAlignment = VerticalAlignment.Center };
        private readonly TextBlock _name;
        private bool _updating;

        public Row(AppSession app, AppMixerView owner)
        {
            _app = app;
            _name = new TextBlock { Text = app.Name, FontSize = 12, VerticalAlignment = VerticalAlignment.Center, TextTrimming = TextTrimming.CharacterEllipsis };
            ToolTip.SetTip(_name, app.ProcessId == 0 ? "Windows の通知音など" : $"{app.Name}（プロセス {app.ProcessId}）");
            Grid.SetColumn(_meter, 1);
            Grid.SetColumn(_slider, 2);
            Grid.SetColumn(_value, 3);
            Grid.SetColumn(_mute, 4);
            Panel.Children.Add(_name);
            Panel.Children.Add(_meter);
            Panel.Children.Add(_slider);
            Panel.Children.Add(_value);
            Panel.Children.Add(_mute);
            _slider.PropertyChanged += (_, e) =>
            {
                if (e.Property != RangeBase.ValueProperty || _updating) return;
                _value.Text = $"{_slider.Value:0}";
                owner.VolumeChanged?.Invoke(_app, (float)(_slider.Value / 100));
            };
            _mute.IsCheckedChanged += (_, _) => { if (!_updating) owner.MuteChanged?.Invoke(_app, _mute.IsChecked == true); };
            Refresh();
        }

        public void Refresh()
        {
            _updating = true;
            if (!_slider.IsPointerOver) _slider.Value = Math.Round(_app.Volume * 100); // つまみを動かしている間は上書きしない
            _value.Text = $"{_app.Volume * 100:0}";
            _mute.IsChecked = _app.Mute;
            _updating = false;
            _meter.Level = _app.Mute ? 0 : _app.Peak;
            _name.Foreground = _app.Active ? Palette.Value : Palette.Label;
            _meter.InvalidateVisual();
        }
    }

    /// <summary>横向きの細いメーター（-60〜0 dBFS）。</summary>
    private sealed class Meter : Control
    {
        public float Level;

        public override void Render(DrawingContext ctx)
        {
            var b = new Rect(Bounds.Size);
            ctx.FillRectangle(Palette.Brush(Colors.White, 0.07), b);
            if (Level <= 0) return;
            double db = 20 * Math.Log10(Level);
            double w = Math.Clamp(1 + db / 60, 0, 1) * b.Width;
            ctx.FillRectangle(db >= -0.1 ? Palette.Warning : Palette.Accent, new Rect(0, 0, w, b.Height));
        }
    }
}

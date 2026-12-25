using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Layout;
using Avalonia.Media;
using HiResHunter.App.Audio;
using HiResHunter.Core;

namespace HiResHunter.App.Views;

/// <summary>ミキサーの画面: 出力の選択、入力ごとの音量・ミュート・EQ・コンプ、メーター。</summary>
public sealed class MixerView : DockPanel
{
    private readonly StackPanel _rows = new() { Spacing = 4 };
    private readonly List<StripRow> _list = [];

    public readonly ComboBox Output = new() { MinWidth = 180, MaxWidth = 300 };
    public readonly Button StartStop = new() { Content = "開始" };
    public readonly ComboBox AddInput = new() { PlaceholderText = "入力を追加…", MinWidth = 160, MaxWidth = 300 };
    public readonly TextBlock Status = new() { Foreground = Palette.Label, FontSize = 10, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 4, 0, 4) };
    private readonly HMeter _master = new() { Height = 5, Margin = new Thickness(0, 2, 0, 0) };
    public readonly TextBox SendTo = new() { PlaceholderText = "送らない", Width = 130, FontSize = 11 };
    public readonly TextBox SendName = new() { Width = 110, FontSize = 11, MaxLength = 16 };
    public readonly ComboBox Latency = new() { ItemsSource = new[] { "音楽（0.1 秒）", "動画（0.03 秒）" }, FontSize = 11 };
    public readonly TextBlock LanStatus = new() { Foreground = Palette.Label, FontSize = 10, TextWrapping = TextWrapping.Wrap };

    public MixerView()
    {
        var top = new WrapPanel { Orientation = Orientation.Horizontal };
        top.Children.Add(new TextBlock { Text = "出力", Foreground = Palette.Label, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 6, 0) });
        top.Children.Add(Output);
        top.Children.Add(new Border { Width = 6 });
        top.Children.Add(StartStop);
        top.Children.Add(new Border { Width = 12 });
        top.Children.Add(AddInput);
        ToolTip.SetTip(Output, "混ぜた音を流す先。スピーカーやヘッドホン、VB-CABLE Input など");
        ToolTip.SetTip(AddInput, "マイクや VB-CABLE Output などの入力、または「再生中の音」（出力デバイスで鳴っている音）を足す");
        var lan = new WrapPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(0, 4, 0, 0) };
        TextBlock L(string t) => new() { Text = t, Foreground = Palette.Label, FontSize = 11, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 4, 0) };
        lan.Children.Add(L("LANに送る 宛先"));
        lan.Children.Add(SendTo);
        lan.Children.Add(L("  名前"));
        lan.Children.Add(SendName);
        lan.Children.Add(L("  受け取りの遅れ"));
        lan.Children.Add(Latency);
        ToolTip.SetTip(SendTo, "混ぜた音を VBAN で送る相手の IP（例 10.0.0.102）。空なら送らない。VoiceMeeter の VBAN でも受け取れる");
        ToolTip.SetTip(SendName, "ストリーム名（16 文字まで）。受け取る側はこの名前で選ぶ");
        ToolTip.SetTip(Latency, "LAN から受け取った音をためる時間。短いほど映像とずれないが、Wi-Fi だと途切れやすい");
        var head = new StackPanel();
        head.Children.Add(top);
        head.Children.Add(lan);
        head.Children.Add(LanStatus);
        head.Children.Add(_master);
        head.Children.Add(Status);
        SetDock(head, Dock.Top);
        Children.Add(head);
        Children.Add(new ScrollViewer { Content = _rows, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled });
    }

    public event Action<StripSettings>? Changed;
    public event Action<StripSettings>? Removed;

    public void SetStrips(IEnumerable<StripSettings> strips)
    {
        _rows.Children.Clear();
        _list.Clear();
        foreach (var s in strips)
        {
            var row = new StripRow(s, this);
            _list.Add(row);
            _rows.Children.Add(row.Panel);
        }
        if (_list.Count == 0)
            _rows.Children.Add(new TextBlock { Text = "「入力を追加」から、混ぜたい入力を選んでください。", Foreground = Palette.Label, FontSize = 11, Margin = new Thickness(0, 6) });
    }

    public void Refresh(Func<StripSettings, (float Peak, float GainReduction, string? Error)> state, float master)
    {
        _master.Level = master;
        _master.InvalidateVisual();
        foreach (var r in _list) r.Refresh(state(r.Settings));
    }

    private sealed class StripRow
    {
        public readonly StripSettings Settings;
        public readonly StackPanel Panel = new() { Margin = new Thickness(0, 0, 0, 2) };
        private readonly HMeter _meter = new() { Height = 6, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(6, 0) };
        private readonly TextBlock _gr = new() { FontSize = 10, Foreground = Palette.Peak, VerticalAlignment = VerticalAlignment.Center, Width = 54, TextAlignment = TextAlignment.Right };
        private readonly TextBlock _error = new() { FontSize = 10, Foreground = Palette.Warning, TextWrapping = TextWrapping.Wrap, IsVisible = false };

        public StripRow(StripSettings s, MixerView owner)
        {
            Settings = s;
            void Changed() => owner.Changed?.Invoke(s);
            var grid = new Grid { ColumnDefinitions = new ColumnDefinitions("*,80,54,120,Auto,Auto,Auto"), Height = 26 };
            var name = new TextBlock { Text = s.Vban ? $"LAN: {s.StreamName}（{(s.Source == "" ? "どこからでも" : s.Source)}）" : s.Loopback ? $"{s.Name}（再生中の音）" : s.Name, FontSize = 12, VerticalAlignment = VerticalAlignment.Center, TextTrimming = TextTrimming.CharacterEllipsis };
            ToolTip.SetTip(name, name.Text);
            var gain = Knob(-30, 12, s.GainDb, v => { s.GainDb = v; Changed(); }, "音量 {0:+0.0;-0.0;0} dB");
            var mute = new ToggleButton { Content = "ミュート", FontSize = 10, Padding = new Thickness(6, 1), Margin = new Thickness(4, 0, 0, 0), IsChecked = s.Mute, VerticalAlignment = VerticalAlignment.Center };
            mute.IsCheckedChanged += (_, _) => { s.Mute = mute.IsChecked == true; Changed(); };
            var more = new ToggleButton { Content = "EQ・コンプ", FontSize = 10, Padding = new Thickness(6, 1), Margin = new Thickness(4, 0, 0, 0), VerticalAlignment = VerticalAlignment.Center };
            var remove = new Button { Content = "×", FontSize = 11, Padding = new Thickness(6, 0), Margin = new Thickness(4, 0, 0, 0), VerticalAlignment = VerticalAlignment.Center };
            ToolTip.SetTip(remove, "この入力を外す");
            remove.Click += (_, _) => owner.Removed?.Invoke(s);
            Grid.SetColumn(_meter, 1); Grid.SetColumn(_gr, 2); Grid.SetColumn(gain, 3); Grid.SetColumn(mute, 4); Grid.SetColumn(more, 5); Grid.SetColumn(remove, 6);
            grid.Children.Add(name); grid.Children.Add(_meter); grid.Children.Add(_gr); grid.Children.Add(gain);
            grid.Children.Add(mute); grid.Children.Add(more); grid.Children.Add(remove);

            var detail = new Grid { ColumnDefinitions = new ColumnDefinitions("Auto,*,Auto,*,Auto,*"), RowDefinitions = new RowDefinitions("Auto,Auto"), Margin = new Thickness(12, 2, 0, 4), IsVisible = false };
            void Cell(Control c, int col, int row) { Grid.SetColumn(c, col); Grid.SetRow(c, row); detail.Children.Add(c); }
            Cell(Label("低音"), 0, 0); Cell(Knob(-12, 12, s.LowDb, v => { s.LowDb = v; Changed(); }, "100 Hz {0:+0.0;-0.0;0} dB"), 1, 0);
            Cell(Label("中音"), 2, 0); Cell(Knob(-12, 12, s.MidDb, v => { s.MidDb = v; Changed(); }, "1 kHz {0:+0.0;-0.0;0} dB"), 3, 0);
            Cell(Label("高音"), 4, 0); Cell(Knob(-12, 12, s.HighDb, v => { s.HighDb = v; Changed(); }, "8 kHz {0:+0.0;-0.0;0} dB"), 5, 0);
            var comp = new CheckBox { Content = "コンプ", FontSize = 11, IsChecked = s.Compressor };
            ToolTip.SetTip(comp, "しきい値を超えた分を、比率に合わせて小さくする（大きい音をならす）");
            comp.IsCheckedChanged += (_, _) => { s.Compressor = comp.IsChecked == true; Changed(); };
            Cell(comp, 0, 1);
            Cell(Knob(-40, 0, s.ThresholdDb, v => { s.ThresholdDb = v; Changed(); }, "しきい値 {0:0} dB"), 1, 1);
            Cell(Label("比率"), 2, 1);
            var ratio = new ComboBox { ItemsSource = new[] { 2.0, 3.0, 4.0, 6.0, 10.0 }, SelectedItem = s.Ratio, FontSize = 11, Margin = new Thickness(4, 0) };
            ratio.SelectionChanged += (_, _) => { if (ratio.SelectedItem is double d) { s.Ratio = d; Changed(); } };
            Cell(ratio, 3, 1);
            more.IsCheckedChanged += (_, _) => detail.IsVisible = more.IsChecked == true;

            Panel.Children.Add(grid);
            Panel.Children.Add(_error);
            Panel.Children.Add(detail);
        }

        private static TextBlock Label(string s) => new() { Text = s, FontSize = 11, Foreground = Palette.Label, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 4, 0) };

        /// <summary>つまみ代わりの横スライダー。値はツールチップと右の数字で見せる。</summary>
        private static Control Knob(double min, double max, double value, Action<double> set, string format)
        {
            var slider = new Slider { Minimum = min, Maximum = max, Value = value, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(4, -8), SmallChange = 0.5, LargeChange = 3 };
            ToolTip.SetTip(slider, string.Format(format, value));
            slider.PropertyChanged += (_, e) =>
            {
                if (e.Property != RangeBase.ValueProperty) return;
                double v = Math.Round(slider.Value * 2) / 2;
                ToolTip.SetTip(slider, string.Format(format, v));
                set(v);
            };
            // ダブルクリックで 0 に戻す
            slider.DoubleTapped += (_, _) => slider.Value = Math.Clamp(0, min, max);
            return slider;
        }

        public void Refresh((float Peak, float GainReduction, string? Error) st)
        {
            _meter.Level = Settings.Mute ? 0 : st.Peak;
            _meter.InvalidateVisual();
            _gr.Text = Settings.Compressor && st.GainReduction < -0.1 ? $"{st.GainReduction:0.0} dB" : "";
            _error.Text = st.Error ?? "";
            _error.IsVisible = st.Error != null;
        }
    }
}

/// <summary>横向きの細いメーター（-60〜0 dBFS）。</summary>
public sealed class HMeter : Control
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

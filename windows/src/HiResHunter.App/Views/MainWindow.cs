using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.ApplicationLifetimes;
using Avalonia.Controls.Primitives;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Media.Imaging;
using Avalonia.Platform;
using HiResHunter.App.Audio;
using HiResHunter.App.Services;
using HiResHunter.Core;

namespace HiResHunter.App.Views;

public sealed class MainWindow : Window
{
    private readonly Settings _settings;
    private readonly Updater _updater;
    private readonly StereoFifo _fifo = new();
    private readonly AnalysisEngine _engine;
    private readonly LoopbackCapture? _capture;
    private double _engineRate;
    private bool _userStopped;
    private string? _captureError;

    private readonly SpectrumView _spectrum = new();
    private readonly SpectrogramView _spectrogram = new();
    private readonly RadarView _radar = new();
    private readonly LevelView _level = new();
    private readonly LoudnessView _loudness = new();
    private readonly StereoView _stereo = new();
    private readonly Dictionary<BlockKind, BlockPanel> _blocks = [];
    private readonly Grid _grid = new();

    private readonly ComboBox _devices = new() { MinWidth = 260, MaxWidth = 380 };
    private readonly Button _startStop = new();
    private readonly ComboBox _layouts = new() { ItemsSource = DashboardLayout.Presets, MinWidth = 140 };
    private readonly ToggleButton _explain = new() { Content = "説明" };
    private readonly ToggleButton _topmost = new() { Content = "最前面" };
    private readonly ToggleButton _mini = new() { Content = "ミニパネル" };
    private readonly Button _updateNow = new() { IsVisible = false, Classes = { "accent" } };
    private readonly TextBlock _status = new() { Foreground = Palette.Label, VerticalAlignment = VerticalAlignment.Center, TextTrimming = TextTrimming.CharacterEllipsis };
    private readonly TextBlock _updateStatus = new() { Foreground = Palette.Label, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 8, 0) };
    private MiniPanel? _miniPanel;
    private AppUpdate? _update;
    private bool _updating;
    private bool _loadingDevices;

    public MainWindow(Settings settings, Updater updater)
    {
        _settings = settings;
        _updater = updater;
        _engine = new AnalysisEngine(_fifo) { Scale = settings.Scale };
        Title = "Hi-Res Hunter";
        Width = settings.WindowWidth ?? 1280;
        Height = settings.WindowHeight ?? 800;
        MinWidth = 900;
        MinHeight = 560;
        try { Icon = new WindowIcon(new Bitmap(AssetLoader.Open(new Uri("avares://HiResHunter/Assets/icon.png")))); } catch (Exception) { }

        _spectrum.Engine = _engine;
        _spectrum.Scale = settings.Scale;
        _spectrogram.Engine = _engine;
        _spectrogram.Scale = settings.Scale;
        _stereo.Engine = _engine;
        _radar.History.Revolution = RadarHistory.RevolutionSeconds.Contains(settings.RadarRevolution) ? settings.RadarRevolution : 60;
        _radar.ShowPlr = settings.RadarShowPlr;
        _radar.ShowMomentary = settings.RadarShowMomentary;
        foreach (var (kind, view) in new (BlockKind, Control)[]
                 {
                     (BlockKind.Spectrum, _spectrum), (BlockKind.Spectrogram, _spectrogram), (BlockKind.Radar, _radar),
                     (BlockKind.Level, _level), (BlockKind.Loudness, _loudness), (BlockKind.Stereo, _stereo),
                 })
            _blocks[kind] = new BlockPanel(kind, view);
        _spectrum.ContextMenu = ScaleMenu();
        _spectrogram.ContextMenu = ScaleMenu();
        _radar.ContextMenu = RadarMenu();
        _loudness.ContextMenu = Menu(("リセット（I・最大値・クリップ数）", ResetStatistics));
        _level.ContextMenu = Menu(("リセット（I・最大値・クリップ数）", ResetStatistics));

        for (int i = 0; i < DashboardLayout.Columns; i++) _grid.ColumnDefinitions.Add(new ColumnDefinition(1, GridUnitType.Star));
        for (int i = 0; i < DashboardLayout.Rows; i++) _grid.RowDefinitions.Add(new RowDefinition(1, GridUnitType.Star));
        _grid.Margin = new Thickness(5, 0, 5, 0);

        Content = BuildLayout();
        _layouts.SelectedItem = DashboardLayout.Presets.FirstOrDefault(l => l.Name == settings.Layout) ?? DashboardLayout.Standard;
        ApplyLayout((DashboardLayout)_layouts.SelectedItem!);
        _layouts.SelectionChanged += (_, _) =>
        {
            if (_layouts.SelectedItem is not DashboardLayout l) return;
            ApplyLayout(l);
            _settings.Layout = l.Name;
            _settings.Save();
        };
        _explain.IsChecked = settings.Explain;
        _explain.IsCheckedChanged += (_, _) => { SetExplain(_explain.IsChecked == true); _settings.Explain = _explain.IsChecked == true; _settings.Save(); };
        SetExplain(settings.Explain);
        _topmost.IsChecked = settings.TopMost;
        Topmost = settings.TopMost;
        _topmost.IsCheckedChanged += (_, _) => { Topmost = _topmost.IsChecked == true; _settings.TopMost = Topmost; _settings.Save(); };
        _mini.IsCheckedChanged += (_, _) => { ShowMini(_mini.IsChecked == true); _settings.MiniPanel = _mini.IsChecked == true; _settings.Save(); };

        _engine.GraphsUpdated += () =>
        {
            foreach (var b in _blocks.Values) if (b.IsVisible && b.Content is SpectrumView or SpectrogramView or StereoView) b.Content.InvalidateVisual();
        };
        _engine.NumbersUpdated += OnNumbers;

        if (OperatingSystem.IsWindows())
        {
            _capture = new LoopbackCapture(_fifo);
            _capture.StateChanged += OnCaptureState;
            _capture.DevicesChanged += LoadDevices;
            LoadDevices();
            _devices.SelectionChanged += (_, _) =>
            {
                if (_loadingDevices || _devices.SelectedItem is not OutputDevice d || !OperatingSystem.IsWindows()) return;
                _settings.DeviceId = d.Id;
                _settings.Save();
                _userStopped = false;
                _capture.Start(d.Id);
            };
            _capture.Start(settings.DeviceId);
        }
        else if (Environment.GetEnvironmentVariable("HIRESHUNTER_DEMO") == "1") StartDemo();
        else _status.Text = "再生中の音の取り込みは Windows でだけ動きます。";
        _startStop.Click += (_, _) => ToggleCapture();
        _updateNow.Click += async (_, _) => await UpdateNowAsync();
        UpdateStartStop();

        Opened += (_, _) => { if (settings.MiniPanel) _mini.IsChecked = true; };
        Closing += (_, _) =>
        {
            _settings.WindowWidth = Width;
            _settings.WindowHeight = Height;
            _settings.Save();
            _miniPanel?.Close();
            if (OperatingSystem.IsWindows()) _capture?.Dispose();
            _engine.Dispose();
        };
        _ = WatchUpdatesAsync();
    }

    private Control BuildLayout()
    {
        var reset = new Button { Content = "リセット" };
        ToolTip.SetTip(reset, "インテグレーテッド、最大値、クリップ数、円形グラフを消す");
        reset.Click += (_, _) => ResetStatistics();
        ToolTip.SetTip(_devices, Explanations.Capture);
        ToolTip.SetTip(_explain, "各ブロックに説明を出す。数値はカーソルを当てるといつでも説明が出る");
        ToolTip.SetTip(_topmost, "このウインドウをいつも手前に出す");
        ToolTip.SetTip(_mini, "いつも手前に出る小さなパネル。ドラッグで動かせて、画面の端に吸い付く");

        var left = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
        left.Children.Add(new TextBlock { Text = "取り込む出力", Foreground = Palette.Label, VerticalAlignment = VerticalAlignment.Center });
        left.Children.Add(_devices);
        left.Children.Add(_startStop);
        left.Children.Add(reset);
        left.Children.Add(new Border { Width = 12 });
        left.Children.Add(new TextBlock { Text = "画面", Foreground = Palette.Label, VerticalAlignment = VerticalAlignment.Center });
        left.Children.Add(_layouts);
        left.Children.Add(_explain);
        left.Children.Add(_topmost);
        left.Children.Add(_mini);
        var top = new DockPanel { Margin = new Thickness(8, 6), LastChildFill = false };
        DockPanel.SetDock(_updateNow, Dock.Right);
        top.Children.Add(_updateNow);
        top.Children.Add(left);

        var check = new Button { Content = "更新を確認", Padding = new Thickness(8, 2) };
        check.Click += async (_, _) => await CheckUpdateAsync();
        var right = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        right.Children.Add(_updateStatus);
        right.Children.Add(new TextBlock { Text = $"Hi-Res Hunter {_updater.Current}", Foreground = Palette.Label, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 8, 0) });
        right.Children.Add(check);
        var bottom = new DockPanel { Margin = new Thickness(10, 4, 8, 6) };
        DockPanel.SetDock(right, Dock.Right);
        bottom.Children.Add(right);
        bottom.Children.Add(_status);

        var root = new DockPanel();
        DockPanel.SetDock(top, Dock.Top);
        DockPanel.SetDock(bottom, Dock.Bottom);
        root.Children.Add(top);
        root.Children.Add(bottom);
        root.Children.Add(_grid);
        return root;
    }

    private void ApplyLayout(DashboardLayout layout)
    {
        _grid.Children.Clear();
        foreach (var b in _blocks.Values) b.IsVisible = false;
        foreach (var p in layout.Blocks)
        {
            var block = _blocks[p.Kind];
            Grid.SetColumn(block, p.Column);
            Grid.SetRow(block, p.Row);
            Grid.SetColumnSpan(block, p.ColumnSpan);
            Grid.SetRowSpan(block, p.RowSpan);
            block.IsVisible = true;
            _grid.Children.Add(block);
        }
    }

    private void SetExplain(bool on)
    {
        foreach (var b in _blocks.Values) b.Explain = on;
    }

    private void OnNumbers(NumberFrame f)
    {
        _level.Frame = f;
        _loudness.Frame = f;
        _stereo.Frame = f;
        _radar.History.Push(f.Loudness.Momentary, f.Loudness.ShortTerm, f.SlotPeakDb);
        _radar.Integrated = f.Loudness.Integrated;
        foreach (var b in _blocks.Values) if (b.IsVisible && b.Content is LevelView or LoudnessView or RadarView) b.Content.InvalidateVisual();
        _miniPanel?.Update(f, _engineRate);
    }

    private void ResetStatistics()
    {
        _engine.ResetStatistics();
        _radar.History.Reset();
        _radar.InvalidateVisual();
    }

    // MARK: 取り込み

    private void LoadDevices()
    {
        if (!OperatingSystem.IsWindows() || _capture == null) return;
        _loadingDevices = true;
        try
        {
            var list = _capture.Devices();
            _devices.ItemsSource = list;
            _devices.SelectedItem = list.FirstOrDefault(d => d.Id == _settings.DeviceId) ?? list[0];
        }
        catch (Exception e) { _status.Text = "出力デバイスの一覧を読めませんでした: " + e.Message; }
        finally { _loadingDevices = false; }
    }

    private void ToggleCapture()
    {
        if (!OperatingSystem.IsWindows() || _capture == null) return;
        if (_capture.IsRunning)
        {
            _userStopped = true;
            _capture.Stop();
        }
        else
        {
            _userStopped = false;
            _capture.Start(_settings.DeviceId);
        }
    }

    private void OnCaptureState(string? error)
    {
        if (!OperatingSystem.IsWindows() || _capture == null) return;
        _captureError = error;
        if (_capture.IsRunning && _capture.Format is { } f)
        {
            if (_engineRate != f.SampleRate) { _engine.Start(f.SampleRate); _engineRate = f.SampleRate; }
            _status.Text = $"取り込み中: {_capture.DeviceName} · {f.Describe()}";
            _status.Foreground = Palette.Label;
        }
        else
        {
            if (_userStopped) { _engine.Stop(); _engineRate = 0; }
            _status.Text = error ?? "停止中";
            _status.Foreground = error != null ? Palette.Warning : Palette.Label;
        }
        UpdateStartStop();
    }

    private void UpdateStartStop()
    {
        bool running = OperatingSystem.IsWindows() && _capture?.IsRunning == true;
        _startStop.Content = running ? "停止" : "開始";
        _startStop.IsEnabled = _capture != null;
    }

    /// <summary>開発用: Windows 以外で画面を確かめるため、作った音を流す（HIRESHUNTER_DEMO=1）。</summary>
    private void StartDemo()
    {
        const int rate = 48000;
        _engine.Start(rate);
        _engineRate = rate;
        _status.Text = "デモ: 作った音を解析しています · " + new CaptureFormat(rate, 32, 2, SampleEncoding.Float).Describe();
        new Thread(() =>
        {
            var rnd = new Random(1);
            float[] l = new float[480], r = new float[480];
            double phase = 0, b0 = 0, b1 = 0, b2 = 0;
            long n = 0;
            while (true)
            {
                for (int i = 0; i < l.Length; i++, n++)
                {
                    double t = n / (double)rate;
                    double white = rnd.NextDouble() * 2 - 1;
                    b0 = 0.99765 * b0 + white * 0.0990460; b1 = 0.96300 * b1 + white * 0.2965164; b2 = 0.57000 * b2 + white * 1.0526913;
                    double pink = (b0 + b1 + b2 + white * 0.1848) * 0.05;
                    double env = 0.6 + 0.4 * Math.Sin(2 * Math.PI * t / 7);
                    phase += 2 * Math.PI * 440 / rate;
                    double tone = 0.2 * Math.Sin(phase) * (Math.Sin(2 * Math.PI * t / 3) > 0 ? 1 : 0.2);
                    l[i] = (float)((pink + tone) * env);
                    r[i] = (float)((pink * 0.8 + tone + white * 0.01) * env);
                }
                _fifo.Write(l, r);
                Thread.Sleep(10);
            }
        }) { IsBackground = true }.Start();
    }

    // MARK: メニュー

    private static ContextMenu Menu(params (string Header, Action Action)[] items)
    {
        var menu = new ContextMenu();
        foreach (var (header, action) in items)
        {
            var item = new MenuItem { Header = header };
            item.Click += (_, _) => action();
            menu.Items.Add(item);
        }
        return menu;
    }

    private ContextMenu ScaleMenu()
    {
        var menu = new ContextMenu();
        foreach (var (scale, name) in new[] { (FrequencyScale.Log, "対数"), (FrequencyScale.Linear, "リニア") })
        {
            var item = new MenuItem { Header = "周波数軸: " + name, ToggleType = MenuItemToggleType.Radio, GroupName = "scale" };
            item.Click += (_, _) => SetScale(scale);
            menu.Items.Add(item);
        }
        menu.Opening += (_, _) =>
        {
            int i = 0;
            foreach (var o in menu.Items) if (o is MenuItem m) m.IsChecked = (i++ == 0) == (_settings.Scale == FrequencyScale.Log);
        };
        return menu;
    }

    private void SetScale(FrequencyScale scale)
    {
        _settings.Scale = scale;
        _settings.Save();
        _engine.Scale = scale;
        _spectrum.Scale = scale;
        _spectrogram.Scale = scale;
        _spectrum.InvalidateVisual();
    }

    private ContextMenu RadarMenu()
    {
        var menu = new ContextMenu();
        var revs = new List<(MenuItem, int)>();
        foreach (int s in RadarHistory.RevolutionSeconds)
        {
            var item = new MenuItem { Header = $"1周 {s / 60} 分", ToggleType = MenuItemToggleType.Radio, GroupName = "rev" };
            item.Click += (_, _) =>
            {
                _radar.History.Revolution = s;
                _settings.RadarRevolution = s;
                _settings.Save();
                _radar.InvalidateVisual();
            };
            revs.Add((item, s));
            menu.Items.Add(item);
        }
        menu.Items.Add(new Separator());
        var plr = new MenuItem { Header = "PLR の線", ToggleType = MenuItemToggleType.CheckBox };
        plr.Click += (_, _) => { _radar.ShowPlr = !_radar.ShowPlr; _settings.RadarShowPlr = _radar.ShowPlr; _settings.Save(); _radar.InvalidateVisual(); };
        var mom = new MenuItem { Header = "モーメンタリの線", ToggleType = MenuItemToggleType.CheckBox };
        mom.Click += (_, _) => { _radar.ShowMomentary = !_radar.ShowMomentary; _settings.RadarShowMomentary = _radar.ShowMomentary; _settings.Save(); _radar.InvalidateVisual(); };
        menu.Items.Add(plr);
        menu.Items.Add(mom);
        menu.Items.Add(new Separator());
        var clear = new MenuItem { Header = "消去" };
        clear.Click += (_, _) => { _radar.History.Reset(); _radar.InvalidateVisual(); };
        menu.Items.Add(clear);
        menu.Opening += (_, _) =>
        {
            foreach (var (item, s) in revs) item.IsChecked = _radar.History.Revolution == s;
            plr.IsChecked = _radar.ShowPlr;
            mom.IsChecked = _radar.ShowMomentary;
        };
        return menu;
    }

    private void ShowMini(bool show)
    {
        if (!show) { _miniPanel?.Close(); _miniPanel = null; return; }
        if (_miniPanel != null) return;
        var panel = new MiniPanel();
        if (_settings.MiniX is { } x && _settings.MiniY is { } y)
        {
            panel.WindowStartupLocation = WindowStartupLocation.Manual;
            panel.Position = new PixelPoint((int)x, (int)y);
        }
        else panel.WindowStartupLocation = WindowStartupLocation.CenterScreen;
        panel.Moved += p => { _settings.MiniX = p.X; _settings.MiniY = p.Y; _settings.Save(); };
        panel.Closed += (_, _) => { if (_miniPanel == panel) { _miniPanel = null; _mini.IsChecked = false; } };
        panel.Opened += (_, _) => panel.SnapToEdges();
        _miniPanel = panel;
        panel.Show();
    }

    // MARK: 更新

    /// <summary>起動したときと、開いている間は 6 時間ごとに確かめる。失敗しても邪魔をしない。</summary>
    private async Task WatchUpdatesAsync()
    {
        _ = _updater.CleanUpAsync();
        using var timer = new PeriodicTimer(TimeSpan.FromHours(6));
        do { await CheckUpdateAsync(); } while (_update == null && await timer.WaitForNextTickAsync());
    }

    private async Task CheckUpdateAsync()
    {
        if (_updating) return;
        _updateStatus.Text = "更新を確認しています…";
        try
        {
            _update = await _updater.CheckAsync();
            _updateStatus.Text = _update == null ? "最新の版です" : $"新しい版 {_update.Version} があります";
            _updateNow.Content = _update == null ? null : $"{_update.Version} に更新";
            _updateNow.IsVisible = _update != null;
        }
        catch (UpdateException e) { _updateStatus.Text = e.Message; }
    }

    private async Task UpdateNowAsync()
    {
        if (_update is not { } update || _updating) return;
        _updating = true;
        _updateNow.IsEnabled = false;
        try
        {
            await _updater.DownloadAsync(update, new Progress<int>(p => _updateStatus.Text = $"新しい版をダウンロードしています… {p}%"));
            _updateStatus.Text = "新しい版に入れ替えています…";
            if (await _updater.InstallAsync())
            {
                (Application.Current?.ApplicationLifetime as IClassicDesktopStyleApplicationLifetime)?.Shutdown();
                return;
            }
            _update = null;
            _updateNow.IsVisible = false;
            _updateStatus.Text = "新しい版に入れ替えました。アプリを閉じて開き直してください。";
        }
        catch (UpdateException e) { _updateStatus.Text = e.Message; }
        finally
        {
            _updating = false;
            _updateNow.IsEnabled = true;
        }
    }
}

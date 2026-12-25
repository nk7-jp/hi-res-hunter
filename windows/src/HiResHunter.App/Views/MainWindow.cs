using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.ApplicationLifetimes;
using Avalonia.Controls.Primitives;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Media.Imaging;
using Avalonia.Platform;
using Avalonia.Threading;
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
    private readonly AppMixerView _apps = new();
    private readonly MixerView _mixerView = new();
    private MixerEngine? _mixer;
    private bool _settingsDirty;
    private AppSessions? _sessions;
    private readonly DispatcherTimer _appsTimer = new() { Interval = TimeSpan.FromMilliseconds(100) };
    private int _appsTick;
    private readonly Dictionary<BlockKind, BlockPanel> _blocks = [];
    private readonly Grid _grid = new();

    private readonly ComboBox _devices = new() { MinWidth = 220, MaxWidth = 340 };
    private readonly ComboBox _sources = new() { MinWidth = 150, MaxWidth = 240 };
    private readonly ToggleButton _send = new() { Content = "解析を共有" };
    private readonly Button _lanButton = new() { Content = "LAN音声" };
    private readonly ToggleButton _mixerButton = new() { Content = "ミキサー" };
    private DashboardLayout _beforeMixer = DashboardLayout.Standard;
    private readonly LanAudioPanel _lanPanel = new();
    private readonly LanShare _share = new(Environment.MachineName);
    private readonly Dictionary<Guid, RemoteSource> _remotes = [];
    private readonly Lock _remotesLock = new();
    private readonly DispatcherTimer _sourceTimer = new() { Interval = TimeSpan.FromSeconds(1) };
    private readonly RadarHistory _localRadar = new();
    private RemoteSource? _viewing;
    private NumberFrame? _localNumbers;
    private bool _loadingSources;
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
        _radar.History = _localRadar;
        _radar.History.Revolution = RadarHistory.RevolutionSeconds.Contains(settings.RadarRevolution) ? settings.RadarRevolution : 60;
        _radar.ShowPlr = settings.RadarShowPlr;
        _radar.ShowMomentary = settings.RadarShowMomentary;
        foreach (var (kind, view) in new (BlockKind, Control)[]
                 {
                     (BlockKind.Spectrum, _spectrum), (BlockKind.Spectrogram, _spectrogram), (BlockKind.Radar, _radar),
                     (BlockKind.Level, _level), (BlockKind.Loudness, _loudness), (BlockKind.Stereo, _stereo),
                     (BlockKind.Apps, _apps), (BlockKind.Mixer, _mixerView),
                 })
            _blocks[kind] = new BlockPanel(kind, view);
        _spectrum.ContextMenu = ScaleMenu(spectrum: true);
        _spectrum.Bottom = new[] { -60, -90, -120, -200 }.Contains(settings.SpectrumFloor) ? settings.SpectrumFloor : -120;
        RadarHistory.SetCenter(settings.RadarCenter);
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
        _mixerButton.IsChecked = ReferenceEquals(_layouts.SelectedItem, DashboardLayout.Mixer);
        _layouts.SelectionChanged += (_, _) =>
        {
            if (_layouts.SelectedItem is not DashboardLayout l) return;
            _mixerButton.IsChecked = l == DashboardLayout.Mixer;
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
        SetupSharing();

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
                _sessions?.SetDevice(d.Id);
                if (_sessions != null) _apps.SetApps(_sessions.Apps, _sessions.DeviceName);
            };
            _capture.Start(settings.DeviceId);
            SetupApps();
            SetupMixer();
            SetupLanAudio();
        }
        else if (Environment.GetEnvironmentVariable("HIRESHUNTER_DEMO") == "1") { StartDemo(); _mixerView.SetStrips(settings.MixerStrips); }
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
            if (OperatingSystem.IsWindows()) { _capture?.Dispose(); _sessions?.Dispose(); _mixer?.Dispose(); _lanAudio?.Dispose(); }
            _engine.Dispose();
            _share.Dispose();
        };
#if !STORE_BUILD
        _ = WatchUpdatesAsync();
#endif
    }

    private Control BuildLayout()
    {
        var reset = new Button { Content = "リセット" };
        ToolTip.SetTip(reset, "インテグレーテッド、最大値、クリップ数、円形グラフを消す");
        reset.Click += (_, _) => ResetStatistics();
        ToolTip.SetTip(_devices, Explanations.Capture);
        ToolTip.SetTip(_sources, "このPCの音か、同じ LAN のほかの PC（Hi-Res Hunter を開いていて「解析を共有」がオン）の音かを選ぶ");
        ToolTip.SetTip(_send, "このPCの解析結果（数値とグラフ）を同じ LAN のほかの PC に見せる。音そのものは送らない（音は「LAN音声」で）");
        ToolTip.SetTip(_explain, "各ブロックに説明を出す。数値はカーソルを当てるといつでも説明が出る");
        ToolTip.SetTip(_topmost, "このウインドウをいつも手前に出す");
        ToolTip.SetTip(_mini, "いつも手前に出る小さなパネル。ドラッグで動かせて、画面の端に吸い付く");

        // Three groups that wrap onto a second row when the window is narrow, instead of overlapping.
        StackPanel Group() => new() { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 2, 18, 2) };
        var left = Group();
        left.Children.Add(new TextBlock { Text = "取り込む出力", Foreground = Palette.Label, VerticalAlignment = VerticalAlignment.Center });
        left.Children.Add(_devices);
        left.Children.Add(_startStop);
        left.Children.Add(reset);
        var share = Group();
        share.Children.Add(new TextBlock { Text = "表示する音", Foreground = Palette.Label, VerticalAlignment = VerticalAlignment.Center });
        share.Children.Add(_sources);
        share.Children.Add(_send);
        share.Children.Add(_lanButton);
        share.Children.Add(_mixerButton);
        ToolTip.SetTip(_mixerButton, "ミキサーの画面にする（もう一度押すと元の画面に戻る）。入力を何本か混ぜて、音量・EQ・コンプをかけて流す");
        _mixerButton.IsCheckedChanged += (_, _) =>
        {
            bool on = _mixerButton.IsChecked == true;
            if (on == (ReferenceEquals(_layouts.SelectedItem, DashboardLayout.Mixer))) return;
            if (on) _beforeMixer = _layouts.SelectedItem as DashboardLayout ?? DashboardLayout.Standard;
            _layouts.SelectedItem = on ? DashboardLayout.Mixer : _beforeMixer == DashboardLayout.Mixer ? DashboardLayout.Standard : _beforeMixer;
        };
        ToolTip.SetTip(_lanButton, "このPCの音を LAN で別の PC へ送る・LAN の音を受け取って鳴らす（VBAN。Mac 版や VoiceMeeter と互換）");
        _lanButton.Flyout = new Flyout { Content = _lanPanel, Placement = PlacementMode.BottomEdgeAlignedLeft };
        var view = Group();
        view.Children.Add(new TextBlock { Text = "画面", Foreground = Palette.Label, VerticalAlignment = VerticalAlignment.Center });
        view.Children.Add(_layouts);
        view.Children.Add(_explain);
        view.Children.Add(_topmost);
        view.Children.Add(_mini);
        var groups = new WrapPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        groups.Children.Add(left);
        groups.Children.Add(share);
        groups.Children.Add(view);
        var top = new DockPanel { Margin = new Thickness(8, 4) };
        DockPanel.SetDock(_updateNow, Dock.Right);
        _updateNow.VerticalAlignment = VerticalAlignment.Top;
        _updateNow.Margin = new Thickness(6, 2, 0, 2);
        top.Children.Add(_updateNow);
        top.Children.Add(groups);

        var check = new Button { Content = "更新を確認", Padding = new Thickness(8, 2) };
        check.Click += async (_, _) => await CheckUpdateAsync();
        var right = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        right.Children.Add(_updateStatus);
        right.Children.Add(new TextBlock { Text = $"Hi-Res Hunter {_updater.Current}", Foreground = Palette.Label, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 8, 0) });
#if STORE_BUILD
        check.IsVisible = false; // ストア版の更新は Microsoft Store が配る
#endif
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
        _localNumbers = f;
        _localRadar.Push(f.Loudness.Momentary, f.Loudness.ShortTerm, f.SlotPeakDb);
        if (_viewing == null) ShowNumbers(f, _engineRate);
    }

    private readonly DynamicsTracker _dynamics = new();

    private void ShowNumbers(NumberFrame f, double rate)
    {
        _dynamics.Push(f.Left, f.Right);
        _level.Dynamics = _dynamics;
        _level.Frame = f;
        _loudness.Frame = f;
        _stereo.Frame = f;
        _radar.Integrated = f.Loudness.Integrated;
        foreach (var b in _blocks.Values) if (b.IsVisible && b.Content is LevelView or LoudnessView or RadarView) b.Content.InvalidateVisual();
        _miniPanel?.Update(f, rate);
    }

    // MARK: アプリごとの音量

    private void SetupApps()
    {
        if (!OperatingSystem.IsWindows()) return;
        _sessions = new AppSessions();
        _sessions.SetDevice(_settings.DeviceId);
        _apps.SetApps(_sessions.Apps, _sessions.DeviceName);
        _apps.VolumeChanged += (a, v) => { if (OperatingSystem.IsWindows()) _sessions.SetVolume(a, v); };
        _apps.MuteChanged += (a, m) => { if (OperatingSystem.IsWindows()) _sessions.SetMute(a, m); };
        _appsTimer.Tick += (_, _) =>
        {
            if (!OperatingSystem.IsWindows()) return;
            if (_mixer != null && _blocks[BlockKind.Mixer].IsVisible) _mixerView.Refresh(_mixer.StripState, _mixer.MasterPeak);
            if (_settingsDirty && _appsTick % 10 == 0) { _settingsDirty = false; _settings.Save(); }
            if (!_blocks[BlockKind.Apps].IsVisible) { _appsTick++; return; }
            // 10 回に 1 回（1 秒ごと）アプリの増減を読み直し、ほかはメーターだけ
            if (++_appsTick % 10 == 0 && _sessions.Refresh()) _apps.SetApps(_sessions.Apps, _sessions.DeviceName);
            else _sessions.Update();
            _apps.Refresh();
        };
        _appsTimer.Start();
    }

    // MARK: LAN音声

    private LanAudio? _lanAudio;
    private readonly DispatcherTimer _lanTimer = new() { Interval = TimeSpan.FromMilliseconds(200) };

    private void SetupLanAudio()
    {
        if (!OperatingSystem.IsWindows()) return;
        var lan = _lanAudio = new LanAudio { Selected = _settings.LanStream, Volume = (float)_settings.LanVolume };
        var p = _lanPanel;
        p.SendTo.Text = _settings.LanSendTo;
        p.SendName.Text = _settings.LanSendName;
        p.Latency.SelectedIndex = _settings.LanLatency <= 50 ? 1 : 0;
        p.Volume.Value = _settings.LanVolume;
        void Save()
        {
            _settings.LanSendTo = p.SendTo.Text?.Trim() ?? "";
            _settings.LanSendName = p.SendName.Text?.Trim() ?? "";
            _settings.LanLatency = p.Latency.SelectedIndex == 1 ? 30 : 100;
            _settings.Save();
        }
        void StartSend()
        {
            if (!OperatingSystem.IsWindows()) return;
            lan.StartSending(_settings.DeviceId, _settings.LanSendTo, _settings.LanSendName);
            p.SendStatus.Text = lan.SendStatus;
            if (!lan.IsSending) p.Send.IsChecked = false;
            ShowLanState();
        }
        void StartReceive()
        {
            if (!OperatingSystem.IsWindows()) return;
            lan.StartReceiving(_settings.LanLatency);
            if (!lan.IsReceiving) p.Receive.IsChecked = false;
            ShowLanState();
        }
        p.Send.IsCheckedChanged += (_, _) =>
        {
            if (!OperatingSystem.IsWindows()) return;
            Save();
            if (p.Send.IsChecked == true) { if (!lan.IsSending) StartSend(); }
            else { lan.StopSending(); p.SendStatus.Text = ""; ShowLanState(); }
        };
        void ApplySend() { if (!OperatingSystem.IsWindows()) return; Save(); if (lan.IsSending) StartSend(); }
        p.SendTo.LostFocus += (_, _) => ApplySend();
        p.SendName.LostFocus += (_, _) => ApplySend();
        p.SendTo.KeyDown += (_, e) => { if (e.Key == Avalonia.Input.Key.Enter) ApplySend(); };
        p.SendName.KeyDown += (_, e) => { if (e.Key == Avalonia.Input.Key.Enter) ApplySend(); };
        // 取り込む出力を変えたら、送る音もそれに合わせる
        _devices.SelectionChanged += (_, _) => Dispatcher.UIThread.Post(() => { if (OperatingSystem.IsWindows() && lan.IsSending) StartSend(); });
        p.Receive.IsCheckedChanged += (_, _) =>
        {
            if (!OperatingSystem.IsWindows()) return;
            if (p.Receive.IsChecked == true) { if (!lan.IsReceiving) StartReceive(); }
            else { lan.StopReceiving(); ShowLanState(); }
        };
        p.Latency.SelectionChanged += (_, _) => { if (!OperatingSystem.IsWindows()) return; Save(); if (lan.IsReceiving) StartReceive(); };
        p.Volume.PropertyChanged += (_, e) =>
        {
            if (e.Property != Avalonia.Controls.Primitives.RangeBase.ValueProperty || !OperatingSystem.IsWindows()) return;
            lan.Volume = (float)p.Volume.Value;
            _settings.LanVolume = p.Volume.Value;
            _settingsDirty = true;
        };
        p.Streams.SelectionChanged += (_, _) =>
        {
            if (!OperatingSystem.IsWindows() || p.Streams.SelectedItem is not VbanStreamItem item || item.Id == lan.Selected) return;
            lan.Selected = item.Id;
            _settings.LanStream = item.Id;
            _settings.Save();
        };
        _lanTimer.Tick += (_, _) =>
        {
            if (!OperatingSystem.IsWindows() || !lan.IsReceiving) return;
            // ラムダの中は OperatingSystem.IsWindows() の判定が届かない（CA1416）ので、先に取り出しておく
            var selected = lan.Selected;
            var items = new List<VbanStreamItem>();
            foreach (var s in VbanHub.Streams) items.Add(new VbanStreamItem(LanAudio.Id(s), s.Describe()));
            if (selected != "" && items.All(i => i.Id != selected)) items.Insert(0, new VbanStreamItem(selected, selected + "（届いていません）"));
            var current = p.Streams.ItemsSource as List<VbanStreamItem>;
            if (current == null || !current.SequenceEqual(items)) p.Streams.ItemsSource = items;
            p.Streams.SelectedItem = items.FirstOrDefault(i => i.Id == selected);
            if (_settings.LanStream != selected) { _settings.LanStream = selected; _settingsDirty = true; }
            p.Meter.Level = lan.TakePeak();
            p.Meter.InvalidateVisual();
            p.ReceiveStatus.Text = lan.ReceiveError
                ?? (items.Count == 0 ? "LAN から届いていません。送る側の宛先がこのPCの IP になっているか、ファイアウォールで止められていないか確かめてください。"
                : !lan.Arriving ? "選んだ流れが届いていません。"
                : lan.SourceRate is { } r && r != lan.OutputRate ? $"{r / 1000.0:0.0##} kHz を {lan.OutputRate / 1000.0:0.0##} kHz に変換して再生中（送る側と出力の周波数をそろえると変換しません）"
                : "再生中");
        };
        _lanTimer.Start();
    }

    private void ShowLanState()
    {
        if (!OperatingSystem.IsWindows() || _lanAudio is not { } lan) return;
        _lanButton.Content = lan.IsSending || lan.IsReceiving ? "LAN音声 ●" : "LAN音声";
        _lanPanel.ReceiveStatus.Text = lan.ReceiveError ?? (lan.IsReceiving ? "受け取りを待っています…" : "");
    }

    private sealed record VbanStreamItem(string Id, string Label)
    {
        public override string ToString() => Label;
    }

    // MARK: ミキサー

    private void SetupMixer()
    {
        if (!OperatingSystem.IsWindows()) return;
        var mixer = _mixer = new MixerEngine();
        void LoadLists()
        {
            if (!OperatingSystem.IsWindows()) return;
            try
            {
                var outs = mixer.Outputs();
                _mixerView.Output.ItemsSource = outs;
                _mixerView.Output.SelectedItem = outs.FirstOrDefault(o => o.Id == _settings.MixerOutputId);
                _mixerView.AddInput.ItemsSource = mixer.Inputs();
            }
            catch (Exception e) { _mixerView.Status.Text = "デバイスの一覧を読めませんでした: " + e.Message; }
        }
        void ShowState()
        {
            if (!OperatingSystem.IsWindows()) return;
            _mixerView.StartStop.Content = mixer.IsRunning ? "停止" : "開始";
            _mixerView.LanStatus.Text = mixer.LanStatus ?? "";
            _mixerView.LanStatus.IsVisible = mixer.LanStatus != null;
            _mixerView.Status.Text = mixer.Error ?? (!mixer.IsRunning ? "停止中" : _settings.MixerOutputId == MixerEngine.NoOutput ? $"出力なしで混ぜています（{mixer.SampleRate / 1000.0:0.0##} kHz）" : $"{mixer.OutputName} へ流しています（{mixer.SampleRate / 1000.0:0.0##} kHz）");
            _mixerView.Status.Foreground = mixer.Error != null ? Palette.Warning : Palette.Label;
        }
        void Start()
        {
            if (!OperatingSystem.IsWindows()) return;
            if (_settings.MixerOutputId is null) { _mixerView.Status.Text = "先に出力を選んでください。"; return; }
            mixer.SendTo = _settings.MixerSendTo;
            mixer.SendName = string.IsNullOrWhiteSpace(_settings.MixerSendName) ? "HiResHunter" : _settings.MixerSendName.Trim();
            mixer.LanLatencyMs = _settings.MixerLanLatency;
            mixer.Start(_settings.MixerOutputId, _settings.MixerStrips);
            _settings.MixerOn = mixer.IsRunning;
            _settings.Save();
            ShowState();
        }
        LoadLists();
        _mixerView.SetStrips(_settings.MixerStrips);
        _mixerView.SendTo.Text = _settings.MixerSendTo;
        _mixerView.SendName.Text = _settings.MixerSendName;
        _mixerView.Latency.SelectedIndex = _settings.MixerLanLatency <= 50 ? 1 : 0;
        // 宛先と名前は、入力欄を離れたときに反映する（動いていれば開き直す）
        void ApplyLan()
        {
            string to = _mixerView.SendTo.Text?.Trim() ?? "", name = _mixerView.SendName.Text?.Trim() ?? "";
            int lat = _mixerView.Latency.SelectedIndex == 1 ? 30 : 100;
            if (to == _settings.MixerSendTo && name == _settings.MixerSendName && lat == _settings.MixerLanLatency) return;
            _settings.MixerSendTo = to; _settings.MixerSendName = name; _settings.MixerLanLatency = lat;
            _settings.Save();
            if (OperatingSystem.IsWindows() && mixer.IsRunning) Start();
        }
        _mixerView.SendTo.LostFocus += (_, _) => ApplyLan();
        _mixerView.SendName.LostFocus += (_, _) => ApplyLan();
        _mixerView.SendTo.KeyDown += (_, e) => { if (e.Key == Avalonia.Input.Key.Enter) ApplyLan(); };
        _mixerView.SendName.KeyDown += (_, e) => { if (e.Key == Avalonia.Input.Key.Enter) ApplyLan(); };
        _mixerView.Latency.SelectionChanged += (_, _) => ApplyLan();
        // 「入力を追加」を開いたときに、LAN で見つかっている流れも並べ直す
        _mixerView.AddInput.DropDownOpened += (_, _) => { if (OperatingSystem.IsWindows()) _mixerView.AddInput.ItemsSource = mixer.Inputs(); };
        if (_capture != null) _capture.DevicesChanged += LoadLists;
        mixer.StateChanged += ShowState;
        _mixerView.Output.SelectionChanged += (_, _) =>
        {
            if (_mixerView.Output.SelectedItem is not OutputDevice d || d.Id == _settings.MixerOutputId) return;
            _settings.MixerOutputId = d.Id;
            _settings.Save();
            if (OperatingSystem.IsWindows() && mixer.IsRunning) Start();
        };
        _mixerView.StartStop.Click += (_, _) =>
        {
            if (!OperatingSystem.IsWindows()) return;
            if (mixer.IsRunning) { mixer.Stop(); _settings.MixerOn = false; _settings.Save(); ShowState(); }
            else Start();
        };
        _mixerView.AddInput.SelectionChanged += (_, _) =>
        {
            if (_mixerView.AddInput.SelectedItem is not MixerInput input || !OperatingSystem.IsWindows()) return;
            _mixerView.AddInput.SelectedItem = null;
            var s = input.Lan is { } lan
                ? new StripSettings { Vban = true, Name = lan.Name, StreamName = lan.Name, Source = lan.Source }
                : new StripSettings { DeviceId = input.Id, Name = input.Name, Loopback = input.Loopback };
            _settings.MixerStrips.Add(s);
            _settings.Save();
            _mixerView.SetStrips(_settings.MixerStrips);
            if (_settings.MixerOutputId != null) mixer.Add(s, _settings.MixerOutputId);
        };
        _mixerView.Changed += _ => _settingsDirty = true;
        _mixerView.Removed += s =>
        {
            if (!OperatingSystem.IsWindows()) return;
            mixer.Remove(s);
            _settings.MixerStrips.Remove(s);
            _settings.Save();
            _mixerView.SetStrips(_settings.MixerStrips);
        };
        if (_settings.MixerOn) Start(); else ShowState();
    }

    // MARK: LAN の共有

    private sealed record SourceItem(RemoteSource? Remote)
    {
        public override string ToString() => Remote == null ? "このPC" : $"{Remote.Name}（LAN）";
    }

    private void SetupSharing()
    {
        _share.Sending = _settings.ShareSend;
        _send.IsChecked = _settings.ShareSend;
        _send.IsCheckedChanged += (_, _) => { _share.Sending = _send.IsChecked == true; _settings.ShareSend = _share.Sending; _settings.Save(); };
        _engine.Share = _share;
        _share.Received += OnShared;
        _share.Start();
        _sources.ItemsSource = new List<SourceItem> { new(null) };
        _sources.SelectedIndex = 0;
        _sources.SelectionChanged += (_, _) =>
        {
            if (_loadingSources || _sources.SelectedItem is not SourceItem item) return;
            View(item.Remote);
        };
        _sourceTimer.Tick += (_, _) => RefreshSources();
        _sourceTimer.Start();
    }

    /// <summary>受信スレッドから呼ばれる。</summary>
    private void OnShared(SharePacket p)
    {
        RemoteSource remote;
        bool added = false;
        lock (_remotesLock)
        {
            if (!_remotes.TryGetValue(p.Sender, out remote!))
            {
                remote = new RemoteSource(p.Sender, p.Name) { Scale = _settings.Scale };
                _remotes[p.Sender] = remote;
                added = true;
            }
        }
        if (!remote.Accept(p, _localRadar.Revolution)) return;
        if (added) Dispatcher.UIThread.Post(RefreshSources);
        if (_viewing != remote) return;
        Dispatcher.UIThread.Post(() =>
        {
            if (_viewing != remote) return;
            if (p.Graph != null)
                foreach (var b in _blocks.Values) if (b.IsVisible && b.Content is SpectrumView or SpectrogramView or StereoView) b.Content.InvalidateVisual();
            if (p.Numbers != null && remote.Numbers is { } n)
            {
                ShowNumbers(n, remote.SampleRate);
                ShowViewingStatus();
            }
        }, DispatcherPriority.Render);
    }

    /// <summary>一覧を作り直す。5 秒届かない PC は消す。</summary>
    private void RefreshSources()
    {
        List<RemoteSource> list;
        lock (_remotesLock)
        {
            foreach (var id in _remotes.Where(kv => DateTime.UtcNow - kv.Value.LastSeen > TimeSpan.FromSeconds(5)).Select(kv => kv.Key).ToList())
                _remotes.Remove(id);
            list = _remotes.Values.OrderBy(r => r.Name).ToList();
        }
        var items = new List<SourceItem> { new(null) };
        items.AddRange(list.Select(r => new SourceItem(r)));
        var current = (_sources.ItemsSource as List<SourceItem>)?.Select(i => i.Remote).ToList() ?? [];
        if (_viewing != null && !list.Contains(_viewing))
        {
            View(null);
            _status.Text = "表示していた PC から届かなくなったので、このPCの音に戻しました。";
        }
        if (current.SequenceEqual(items.Select(i => i.Remote))) return;
        _loadingSources = true;
        _sources.ItemsSource = items;
        _sources.SelectedItem = items.First(i => i.Remote == _viewing);
        _loadingSources = false;
    }

    private void View(RemoteSource? remote)
    {
        _viewing = remote;
        _dynamics.Reset();
        IGraphSource source = remote == null ? _engine : remote;
        _spectrum.Engine = source;
        _spectrogram.Engine = source;
        _stereo.Engine = source;
        _radar.History = remote?.Radar ?? _localRadar;
        if (remote == null)
        {
            if (_localNumbers is { } f) ShowNumbers(f, _engineRate);
            if (OperatingSystem.IsWindows()) OnCaptureState(_captureError);
        }
        else
        {
            if (remote.Numbers is { } n) ShowNumbers(n, remote.SampleRate);
            ShowViewingStatus();
        }
        foreach (var b in _blocks.Values) b.Content.InvalidateVisual();
    }

    private void ShowViewingStatus()
    {
        if (_viewing is not { } r) return;
        _status.Text = $"表示中: {r.Name} の音（LAN） · {r.Format}";
        _status.Foreground = Palette.Accent;
    }

    private void ResetStatistics()
    {
        _engine.ResetStatistics();
        _localRadar.Reset();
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
            _engine.FormatText = f.Describe();
            UpdateStartStop();
            if (_viewing != null) return;
            _status.Text = $"取り込み中: {_capture.DeviceName} · {f.Describe()}";
            _status.Foreground = Palette.Label;
        }
        else
        {
            if (_userStopped) { _engine.Stop(); _engineRate = 0; }
            UpdateStartStop();
            if (_viewing != null) return;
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
        _engine.FormatText = "デモ · " + new CaptureFormat(rate, 32, 2, SampleEncoding.Float).Describe();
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

    private ContextMenu ScaleMenu(bool spectrum = false)
    {
        var menu = new ContextMenu();
        foreach (var (scale, name) in new[] { (FrequencyScale.Log, "対数"), (FrequencyScale.Linear, "リニア") })
        {
            var item = new MenuItem { Header = "周波数軸: " + name, ToggleType = MenuItemToggleType.Radio, GroupName = "scale" };
            item.Click += (_, _) => SetScale(scale);
            menu.Items.Add(item);
        }
        var floors = new List<(MenuItem, int)>();
        if (spectrum)
        {
            menu.Items.Add(new Separator());
            foreach (int db in new[] { -60, -90, -120, -200 })
            {
                var item = new MenuItem { Header = $"縦軸の下限: {db} dB", ToggleType = MenuItemToggleType.Radio, GroupName = "floor" };
                item.Click += (_, _) => { _settings.SpectrumFloor = db; _settings.Save(); _spectrum.Bottom = db; _spectrum.InvalidateVisual(); };
                floors.Add((item, db));
                menu.Items.Add(item);
            }
        }
        menu.Opening += (_, _) =>
        {
            int i = 0;
            foreach (var o in menu.Items) if (o is MenuItem m && m.GroupName == "scale") m.IsChecked = (i++ == 0) == (_settings.Scale == FrequencyScale.Log);
            foreach (var (m, db) in floors) m.IsChecked = db == (int)_spectrum.Bottom;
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
        lock (_remotesLock) foreach (var r in _remotes.Values) r.Scale = scale;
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
                _localRadar.Revolution = s;
                _radar.History.Revolution = s;
                _settings.RadarRevolution = s;
                _settings.Save();
                _radar.InvalidateVisual();
            };
            revs.Add((item, s));
            menu.Items.Add(item);
        }
        menu.Items.Add(new Separator());
        var centers = new List<(MenuItem, int)>();
        foreach (int c in RadarHistory.Centers)
        {
            var item = new MenuItem { Header = $"中心 {c} dB", ToggleType = MenuItemToggleType.Radio, GroupName = "center" };
            item.Click += (_, _) => { RadarHistory.SetCenter(c); _settings.RadarCenter = c; _settings.Save(); _radar.InvalidateVisual(); };
            centers.Add((item, c));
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
            foreach (var (item, c) in centers) item.IsChecked = RadarHistory.Center == c;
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
        if ((Application.Current?.ApplicationLifetime as IClassicDesktopStyleApplicationLifetime)?.Args is ["--update-failed", var reason])
            _updateStatus.Text = "新しい版に入れ替えられなかったため、前の版に戻しました: " + reason;
        using var timer = new PeriodicTimer(TimeSpan.FromHours(6));
        if (_updateStatus.Text?.StartsWith("新しい版に入れ替えられなかった") == true) await Task.Delay(TimeSpan.FromSeconds(30));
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
            _updater.Install();
            (Application.Current?.ApplicationLifetime as IClassicDesktopStyleApplicationLifetime)?.Shutdown();
            return;
        }
        catch (UpdateException e) { _updateStatus.Text = e.Message; }
        finally
        {
            _updating = false;
            _updateNow.IsEnabled = true;
        }
    }
}

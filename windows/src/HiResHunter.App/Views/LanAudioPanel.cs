using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Layout;
using Avalonia.Media;

namespace HiResHunter.App.Views;

/// <summary>「LAN音声」のポップアップ。Mac 版と同じく、送る・受け取るをスイッチ 1 つずつで。</summary>
public sealed class LanAudioPanel : StackPanel
{
    public readonly TextBox SendTo = new() { PlaceholderText = "例 10.0.0.101", Width = 170 };
    public readonly TextBox SendName = new() { Width = 170, MaxLength = 16 };
    public readonly ToggleSwitch Send = new() { OnContent = "送っています", OffContent = "送る" };
    public readonly TextBlock SendStatus = Note();

    public readonly ToggleSwitch Receive = new() { OnContent = "受け取っています", OffContent = "受け取る" };
    public readonly ComboBox Streams = new() { Width = 340, PlaceholderText = "まだ届いていません" };
    public readonly ComboBox Latency = new() { ItemsSource = new[] { "音楽（0.1 秒）", "動画（0.03 秒）" }, Width = 170 };
    public readonly Slider Volume = new() { Minimum = 0, Maximum = 1, Width = 170, Margin = new Thickness(0, -8) };
    public readonly HMeter Meter = new() { Width = 120, Height = 6, VerticalAlignment = VerticalAlignment.Center };
    public readonly TextBlock ReceiveStatus = Note();

    public LanAudioPanel()
    {
        Spacing = 10;
        Width = 420;
        Margin = new Thickness(6);
        Children.Add(new TextBlock { Text = "LANで音を送る・受け取る（VBAN）", FontWeight = FontWeight.Bold, FontSize = 14 });
        Children.Add(Note("Mac 版 Hi-Res Hunter や VoiceMeeter と、圧縮しない音でやりとりします。何本か混ぜたいときは画面の「ミキサー」へ。"));

        var send = new StackPanel { Spacing = 6 };
        send.Children.Add(Row("宛先", SendTo));
        send.Children.Add(Row("名前", SendName));
        send.Children.Add(Send);
        send.Children.Add(SendStatus);
        send.Children.Add(Note("上の「取り込む出力」で鳴っている音を送ります。"));
        Children.Add(Group("このPCの音を送る", send));

        var recv = new StackPanel { Spacing = 6 };
        recv.Children.Add(Receive);
        recv.Children.Add(Row("流れ", Streams));
        recv.Children.Add(Row("遅れ", Latency));
        var vol = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        vol.Children.Add(Volume);
        vol.Children.Add(Meter);
        recv.Children.Add(Row("音量", vol));
        recv.Children.Add(ReceiveStatus);
        recv.Children.Add(Note("既定の出力で鳴らします。送る側の宛先には、このPCの IP を入れてください。"));
        Children.Add(Group("LANの音を受け取って鳴らす", recv));

        ToolTip.SetTip(SendTo, "送る相手の IP。Mac なら、Mac の Hi-Res Hunter の「LAN音声」で受け取る");
        ToolTip.SetTip(SendName, "ストリーム名（16 文字まで）。受け取る側はこの名前で選ぶ");
        ToolTip.SetTip(Latency, "受け取った音をためる時間。短いほど映像とずれないが、Wi-Fi だと途切れやすい");
    }

    private static TextBlock Note(string text = "") => new() { Text = text, Foreground = Palette.Label, FontSize = 11, TextWrapping = TextWrapping.Wrap };

    private static Control Row(string label, Control c)
    {
        var p = new DockPanel();
        var t = new TextBlock { Text = label, Width = 40, VerticalAlignment = VerticalAlignment.Center, Foreground = Palette.Label };
        DockPanel.SetDock(t, Dock.Left);
        p.Children.Add(t);
        p.Children.Add(c);
        c.HorizontalAlignment = HorizontalAlignment.Left;
        return p;
    }

    private static Control Group(string title, Control content)
    {
        var s = new StackPanel { Spacing = 6 };
        s.Children.Add(new TextBlock { Text = title, FontWeight = FontWeight.SemiBold });
        s.Children.Add(content);
        return new Border { Child = s, Padding = new Thickness(10), CornerRadius = new CornerRadius(6), Background = Palette.Brush(Colors.White, 0.04) };
    }
}

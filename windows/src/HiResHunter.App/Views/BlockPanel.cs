using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using HiResHunter.Core;

namespace HiResHunter.App.Views;

/// <summary>ブロックの入れ物: 見出し、説明モードの説明、中身。</summary>
public sealed class BlockPanel : Border
{
    private readonly TextBlock _explain;

    public BlockPanel(BlockKind kind, Control content)
    {
        Kind = kind;
        Content = content;
        Background = Palette.PanelBrush;
        CornerRadius = new CornerRadius(8);
        Padding = new Thickness(10, 8);
        Margin = new Thickness(3);
        ClipToBounds = true;
        var title = new TextBlock
        {
            Text = Explanations.Title(kind), FontSize = 10, FontWeight = FontWeight.SemiBold, LetterSpacing = 1.2,
            Foreground = Palette.Label, Margin = new Thickness(0, 0, 0, 4),
        };
        _explain = new TextBlock
        {
            Text = Explanations.Block(kind), FontSize = 10, TextWrapping = TextWrapping.Wrap, Foreground = Palette.Value,
            Background = Palette.Brush(Palette.AccentColor, 0.12), Padding = new Thickness(6), Margin = new Thickness(0, 0, 0, 6),
            IsVisible = false,
        };
        var dock = new DockPanel();
        DockPanel.SetDock(title, Dock.Top);
        DockPanel.SetDock(_explain, Dock.Top);
        dock.Children.Add(title);
        dock.Children.Add(_explain);
        dock.Children.Add(content);
        content.HorizontalAlignment = HorizontalAlignment.Stretch;
        content.VerticalAlignment = VerticalAlignment.Stretch;
        Child = dock;
    }

    public BlockKind Kind { get; }
    public Control Content { get; }

    public bool Explain
    {
        get => _explain.IsVisible;
        set => _explain.IsVisible = value;
    }
}

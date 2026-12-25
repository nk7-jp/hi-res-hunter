using Avalonia;
using Avalonia.Controls.ApplicationLifetimes;
using Avalonia.Markup.Xaml;
using HiResHunter.App.Services;
using HiResHunter.App.Views;

namespace HiResHunter.App;

public class App : Application
{
    public override void Initialize() => AvaloniaXamlLoader.Load(this);

    public override void OnFrameworkInitializationCompleted()
    {
        if (ApplicationLifetime is IClassicDesktopStyleApplicationLifetime desktop)
        {
            var window = new MainWindow(Settings.Load(), Updater.Default());
            desktop.MainWindow = window;
        }
        base.OnFrameworkInitializationCompleted();
    }
}

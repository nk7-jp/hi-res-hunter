using Avalonia;
using HiResHunter.App.Services;

namespace HiResHunter.App;

internal static class Program
{
    [STAThread]
    public static int Main(string[] args) =>
        args switch
        {
            ["--update"] => UpdateAsync().GetAwaiter().GetResult(),
            // 前の版から起動された、入れ替え役
            ["--install", var target, var pid] => Updater.SwapAsync(Environment.ProcessPath!, target, int.Parse(pid)).GetAwaiter().GetResult() ? 0 : 1,
            _ => BuildAvaloniaApp().StartWithClassicDesktopLifetime(args),
        };

    public static AppBuilder BuildAvaloniaApp() => AppBuilder.Configure<App>().UsePlatformDetect();

    /// <summary>画面を出さずに新しい版を取り、入れ替え役を起動する。終了コードは 0 = 起動した、2 = 最新、1 = 失敗。</summary>
    private static async Task<int> UpdateAsync()
    {
        try
        {
            var updater = Updater.Default();
            if (await updater.CheckAsync() is not { } update) return 2;
            await updater.DownloadAsync(update);
            updater.Install();
            return 0;
        }
        catch (UpdateException e) { Console.Error.WriteLine(e); return 1; }
    }
}

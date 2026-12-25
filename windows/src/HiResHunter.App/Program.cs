using Avalonia;
using HiResHunter.App.Services;

namespace HiResHunter.App;

internal static class Program
{
    [STAThread]
    public static int Main(string[] args) =>
        args is ["--update"] ? UpdateAsync().GetAwaiter().GetResult() : BuildAvaloniaApp().StartWithClassicDesktopLifetime(args);

    public static AppBuilder BuildAvaloniaApp() => AppBuilder.Configure<App>().UsePlatformDetect();

    /// <summary>画面を出さずに更新し、新しい版を起動する。終了コードは 0 = 更新した、2 = 最新、3 = 入れ替えたが起動できなかった、1 = 失敗。</summary>
    private static async Task<int> UpdateAsync()
    {
        try
        {
            var updater = Updater.Default();
            if (await updater.CheckAsync() is not { } update) return 2;
            await updater.DownloadAsync(update);
            return await updater.InstallAsync() ? 0 : 3;
        }
        catch (UpdateException e) { Console.Error.WriteLine(e); return 1; }
    }
}

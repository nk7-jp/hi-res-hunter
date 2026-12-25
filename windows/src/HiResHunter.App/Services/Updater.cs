using System.ComponentModel;
using System.Diagnostics;
using System.Net;
using System.Net.Http.Headers;
using System.Reflection;
using System.Security.Cryptography;
using System.Text.Json;

namespace HiResHunter.App.Services;

public sealed record AppUpdate(Version Version, Uri Url, string Sha256);

public sealed class UpdateException(string message, Exception? inner = null) : Exception(message, inner);

/// <summary>GitHub の Releases から新しい版を取り、いま動いているアプリと入れ替える。</summary>
/// <remarks>
/// api.github.com は使わない。認証なしだと IP アドレスごとに1時間60回までで、IPv4 をほかの家と共有する回線（v6プラスなど）では
/// 自分が使っていなくても断られることがある。代わりに、各 Release に置いた「ファイル名.json」を読む。
/// </remarks>
/// <param name="releases">Releases のページの URL。最後は / にする</param>
/// <param name="current">いまの版</param>
/// <param name="target">入れ替える exe。開発中など入れ替えられないときは null</param>
/// <param name="assetName">Releases に置くファイル名</param>
public sealed class Updater(Uri releases, Version current, string? target, string assetName)
{
    private static readonly HttpClient Http = CreateClient();
    private static readonly TimeSpan Stall = TimeSpan.FromSeconds(30);

    public Version Current => current;
    public bool CanInstall => target != null;
    private string Staged => target + ".new";
    private string Old => target + ".old";

    public static Updater Default()
    {
        var assembly = typeof(Updater).Assembly;
        var feed = assembly.GetCustomAttributes<AssemblyMetadataAttribute>().First(a => a.Key == "UpdateFeed").Value!;
        return new Updater(new Uri(feed), Normalize(assembly.GetName().Version!), WindowsExe(), "HiResHunter.exe");
    }

    // 1つの exe にまとめた版だけが対象。dotnet run で動かしたときは、部品が別のファイルになっている
    private static string? WindowsExe() =>
        OperatingSystem.IsWindows() && !File.Exists(Path.Combine(AppContext.BaseDirectory, "HiResHunter.dll")) ? Environment.ProcessPath : null;

    private static HttpClient CreateClient()
    {
        var http = new HttpClient { Timeout = Timeout.InfiniteTimeSpan };
        http.DefaultRequestHeaders.UserAgent.Add(new ProductInfoHeaderValue("HiResHunter", null));
        return http;
    }

    private static Version Normalize(Version v) => new(v.Major, v.Minor, Math.Max(0, v.Build));

    /// <returns>新しい版。なければ null</returns>
    public async Task<AppUpdate?> CheckAsync()
    {
        try
        {
            using var cts = new CancellationTokenSource(TimeSpan.FromSeconds(15));
            using var res = await Http.GetAsync(new Uri(releases, $"latest/download/{assetName}.json"), cts.Token);
            // まだ公開していない
            if (res.StatusCode == HttpStatusCode.NotFound) return null;
            res.EnsureSuccessStatusCode();
            using var json = JsonDocument.Parse(await res.Content.ReadAsStringAsync(cts.Token));
            var version = Normalize(Version.Parse(json.RootElement.GetProperty("version").GetString()!));
            if (version <= current) return null;
            var sha256 = json.RootElement.GetProperty("sha256").GetString()!;
            if (sha256.Length != 64) throw new FormatException();
            return new AppUpdate(version, new Uri(releases, $"download/v{version}/{assetName}"), sha256);
        }
        catch (HttpRequestException e) when (e.StatusCode is { } code)
        {
            throw new UpdateException($"更新の確認先が応答しませんでした（HTTP {(int)code}）。しばらくしてからもう一度試してください。", e);
        }
        catch (Exception e) when (e is HttpRequestException or OperationCanceledException)
        {
            throw new UpdateException("更新を確認できませんでした。ネットの接続を確かめてください。", e);
        }
        catch (Exception e) when (e is JsonException or KeyNotFoundException or InvalidOperationException or FormatException or ArgumentException or OverflowException)
        {
            throw new UpdateException("更新の情報を読み取れませんでした。", e);
        }
    }

    /// <summary>となりに新しい版を置く。いまの版にはまだ触らない。</summary>
    public async Task DownloadAsync(AppUpdate update, IProgress<int>? progress = null)
    {
        if (target == null) throw new UpdateException("この起動方法では更新できません。");
        await _cleanUp; // これから置くファイルを、前の更新の片付けが消さないように
        var file = target + ".download";
        try
        {
            Remove(Staged);
            await FetchAsync(update, file, progress);
            File.Move(file, Staged);
        }
        catch (Exception e) when (e is HttpRequestException or OperationCanceledException)
        {
            throw new UpdateException("新しい版をダウンロードできませんでした。もう一度試してください。", e);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or Win32Exception)
        {
            throw new UpdateException("新しい版を置けませんでした: " + e.Message, e);
        }
        finally { TryRemove(file); }
    }

    private static async Task FetchAsync(AppUpdate update, string file, IProgress<int>? progress)
    {
        using var stall = new CancellationTokenSource(Stall);
        using var res = await Http.GetAsync(update.Url, HttpCompletionOption.ResponseHeadersRead, stall.Token);
        res.EnsureSuccessStatusCode();
        using var hash = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
        await using (var from = await res.Content.ReadAsStreamAsync(stall.Token))
        await using (var to = File.Create(file))
        {
            var buffer = new byte[1 << 17];
            long done = 0;
            for (int n, last = -1; (n = await from.ReadAsync(buffer, stall.Token)) > 0;)
            {
                stall.CancelAfter(Stall);
                hash.AppendData(buffer, 0, n);
                await to.WriteAsync(buffer.AsMemory(0, n), stall.Token);
                done += n;
                if (res.Content.Headers.ContentLength is > 0 and var total && (int)(done * 100 / total) is var percent && percent != last)
                    progress?.Report(last = percent);
            }
        }
        if (!Convert.ToHexString(hash.GetHashAndReset()).Equals(update.Sha256, StringComparison.OrdinalIgnoreCase))
            throw new UpdateException("ダウンロードしたファイルが壊れていたため、更新をやめました。もう一度試してください。");
    }

    /// <summary>
    /// となりに置いた新しい版を、入れ替え役として起動する。このあとすぐにアプリを終えること。
    /// いまの版の終わりを待って、新しい版の側が <see cref="SwapAsync"/> で入れ替える。
    /// </summary>
    /// <remarks>
    /// 動いている間に自分の exe を入れ替えてはいけない。1つにまとめた exe は、部品を使うときに初めて自分のファイルから読むので、
    /// 中身が変わると残りの部品を読めなくなる（0.2.0 までは、このため新しい版を起動できずに更新が失敗することがあった）。
    /// </remarks>
    public void Install(Action<string, string[]>? start = null)
    {
        if (target == null) throw new InvalidOperationException();
        try { (start ?? Start)(Staged, ["--install", target, Environment.ProcessId.ToString()]); }
        catch (Exception e) when (IsFileError(e)) { throw new UpdateException("新しい版に入れ替えられませんでした。今の版のまま使えます: " + Reason(e), e); }
    }

    /// <summary>入れ替え役として起動されたときの処理。source（自分）を target に置き、起動する。だめなら元の版に戻して起動する。</summary>
    /// <returns>入れ替えられたか</returns>
    public static async Task<bool> SwapAsync(string source, string target, int waitFor, Action<string, string[]>? launch = null, TimeSpan? retryDelay = null)
    {
        if (!await WaitExitAsync(waitFor)) return false; // まだ使われているので、何も変えない
        launch ??= Start;
        var delay = retryDelay ?? TimeSpan.FromSeconds(1);
        string copy = target + ".copy", old = target + ".old";
        try
        {
            // 自分は動いているので動かさず、写しを置く
            await RetryAsync(() => { Remove(copy); File.Copy(source, copy); }, delay);
            await RetryAsync(() => Remove(old), delay);
            await RetryAsync(() => File.Move(target, old), delay);
            try
            {
                await RetryAsync(() => File.Move(copy, target), delay);
                await RetryAsync(() => launch(target, []), delay);
                return true;
            }
            catch (Exception e) when (IsFileError(e))
            {
                await RetryAsync(() => { if (File.Exists(target)) Remove(target); }, delay);
                await RetryAsync(() => File.Move(old, target), delay);
                throw;
            }
        }
        catch (Exception e) when (IsFileError(e))
        {
            TryRemove(copy);
            if (File.Exists(target)) launch(target, ["--update-failed", Reason(e)]);
            return false;
        }
    }

    private static async Task<bool> WaitExitAsync(int pid)
    {
        try
        {
            using var p = Process.GetProcessById(pid);
            await p.WaitForExitAsync().WaitAsync(TimeSpan.FromMinutes(1));
        }
        catch (Exception e) when (e is ArgumentException or InvalidOperationException) { } // もう終わっている
        catch (TimeoutException) { return false; }
        return true;
    }

    private static bool IsFileError(Exception e) => e is IOException or UnauthorizedAccessException or Win32Exception;

    private static string Reason(Exception e) => e.Message.Length > 0 ? e.Message : $"{e.GetType().Name} 0x{e.HResult:X8}";

    /// <summary>置いたばかりのファイルは、ウイルス対策ソフトが調べ終わるまで開けないことがあるので、少し待って繰り返す。</summary>
    private static async Task RetryAsync(Action action, TimeSpan delay)
    {
        for (var i = 0; ; i++)
        {
            try { action(); return; }
            catch (Exception e) when (IsFileError(e) && i < 10) { await Task.Delay(delay); }
        }
    }

    private static void Start(string file, string[] args) => Process.Start(new ProcessStartInfo(file, args))?.Dispose();

    private Task _cleanUp = Task.CompletedTask;

    /// <summary>更新で残った前の版と入れ替え役を消す。どちらも終わりきるまで少し待つ。</summary>
    public Task CleanUpAsync() => _cleanUp = target == null ? Task.CompletedTask : CleanUp();

    private async Task CleanUp()
    {
        for (var i = 0; i < 20 && !(TryRemove(Old) & TryRemove(Staged)); i++) await Task.Delay(1000);
    }

    private static void Remove(string path)
    {
        if (Directory.Exists(path)) Directory.Delete(path, true); else File.Delete(path);
    }

    private static bool TryRemove(string path)
    {
        try { Remove(path); return true; }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return false; }
    }
}

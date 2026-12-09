using System.Text.Json;

namespace PrintShop.Services;

public sealed record UpdateInfo(string Version, string Notes, string ApkUrl, long Size);

public class UpdateService(IPlatformService platform)
{
    // ▼▼ CHANGE THESE to the PUBLIC GitHub repository where you publish releases ▼▼
    public const string Owner = "iichika504";
    public const string Repo = "PrintBMS";

    private static readonly HttpClient Http = new()
    {
        Timeout = TimeSpan.FromMinutes(10),
        DefaultRequestHeaders = { { "User-Agent", "PrintShop-Updater" } }
    };

    /// <summary>Set by the last check; the header bell uses it to show "Update available".</summary>
    public UpdateInfo? Available { get; private set; }

    public async Task<UpdateInfo?> CheckAsync(CancellationToken ct = default)
    {
        using var resp = await Http.GetAsync($"https://api.github.com/repos/{Owner}/{Repo}/releases/latest", ct);
        if (!resp.IsSuccessStatusCode)
            throw new InvalidOperationException($"Update server answered {(int)resp.StatusCode}.");

        using var doc = JsonDocument.Parse(await resp.Content.ReadAsStringAsync(ct));
        var root = doc.RootElement;

        var tag = (root.GetProperty("tag_name").GetString() ?? "").TrimStart('v', 'V');
        if (!Version.TryParse(tag, out var latest) || !Version.TryParse(platform.AppVersion, out var current) || latest <= current)
        {
            Available = null;
            return null;
        }

        var notes = root.TryGetProperty("body", out var body) ? body.GetString() ?? "" : "";
        foreach (var asset in root.GetProperty("assets").EnumerateArray())
        {
            var name = asset.GetProperty("name").GetString() ?? "";
            if (!name.EndsWith(".apk", StringComparison.OrdinalIgnoreCase)) continue;

            Available = new UpdateInfo(latest.ToString(), notes,
                asset.GetProperty("browser_download_url").GetString() ?? "", asset.GetProperty("size").GetInt64());
            return Available;
        }

        Available = null;
        return null;
    }

    public async Task<string> DownloadAsync(UpdateInfo info, IProgress<double>? progress = null, CancellationToken ct = default)
    {
        var dir = Path.Combine(platform.CacheDirectory, "updates");
        Directory.CreateDirectory(dir);
        foreach (var old in Directory.GetFiles(dir, "*.apk"))
        {
            try { File.Delete(old); } catch (IOException) { }
        }

        var path = Path.Combine(dir, $"printshop-{info.Version}.apk");
        using var resp = await Http.GetAsync(info.ApkUrl, HttpCompletionOption.ResponseHeadersRead, ct);
        resp.EnsureSuccessStatusCode();
        var total = resp.Content.Headers.ContentLength ?? info.Size;

        await using var src = await resp.Content.ReadAsStreamAsync(ct);
        await using var dst = File.Create(path);
        var buffer = new byte[81920];
        long done = 0;
        int n;
        while ((n = await src.ReadAsync(buffer, ct)) > 0)
        {
            await dst.WriteAsync(buffer.AsMemory(0, n), ct);
            done += n;
            if (total > 0) progress?.Report((double)done / total);
        }
        return path;
    }

    /// <returns>false when Android still needs the user to allow "Install unknown apps" for PrintShop.</returns>
    public Task<bool> InstallAsync(string apkPath) => platform.InstallApkAsync(apkPath);
}
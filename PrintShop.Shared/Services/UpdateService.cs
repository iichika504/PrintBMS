using System.Globalization;
using System.Text.Json;
using System.Text.RegularExpressions;
using Microsoft.EntityFrameworkCore;
using PrintShop.Data;

namespace PrintShop.Services;

public sealed record UpdateInfo(string Version, string Notes, string ApkUrl, long Size);

public sealed class UpdateSettings
{
    public string Owner { get; set; } = "";
    public string Repo { get; set; } = "";
    public bool Prerelease { get; set; } = true;
}

public sealed class UpdateNotified
{
    public string Version { get; set; } = "";
}

/// <summary>
/// Looks through the recent GitHub releases (any branch, pre-releases optional) and picks the highest version that has an APK.
/// The version is read from the tag, the release name or the APK file name.
/// </summary>
public class UpdateService(IPlatformService platform, IDbContextFactory<AppDbContext> factory)
{
    // defaults (can be changed in Settings > About without touching code)
    public const string Owner = "iichika504";
    public const string Repo = "BloomShop";
    public const string ApkPrefix = "bloomshop-";

    private static readonly Regex VersionRx = new(@"(\d+)\.(\d+)(?:\.(\d+))?(?:\.(\d+))?", RegexOptions.Compiled);

    private static readonly HttpClient Http = new()
    {
        Timeout = TimeSpan.FromMinutes(10),
        DefaultRequestHeaders = { { "User-Agent", "PrintShop-Updater" }, { "Accept", "application/vnd.github+json" } }
    };

    public UpdateInfo? Available { get; private set; }
    public string Diagnostics { get; private set; } = "";

    public async Task<UpdateSettings> GetSettingsAsync()
    {
        var s = await JsonStore.LoadAsync<UpdateSettings>(factory, "update-settings");
        if (string.IsNullOrWhiteSpace(s.Owner)) s.Owner = Owner;
        if (string.IsNullOrWhiteSpace(s.Repo)) s.Repo = Repo;
        return s;
    }

    public Task SaveSettingsAsync(UpdateSettings s) => JsonStore.SaveAsync(factory, "update-settings", s);

    private static Version? ParseVersion(string? text)
    {
        if (string.IsNullOrWhiteSpace(text)) return null;
        var m = VersionRx.Match(text);
        if (!m.Success) return null;
        try
        {
            int G(int i) => m.Groups[i].Success ? int.Parse(m.Groups[i].Value, CultureInfo.InvariantCulture) : 0;
            return new Version(G(1), G(2), G(3), G(4));
        }
        catch (Exception) { return null; }
    }

    private static string Str(JsonElement e, string name) =>
        e.TryGetProperty(name, out var p) && p.ValueKind == JsonValueKind.String ? p.GetString() ?? "" : "";

    private static bool Flag(JsonElement e, string name) =>
        e.TryGetProperty(name, out var p) && p.ValueKind == JsonValueKind.True;

    public async Task<UpdateInfo?> CheckAsync(CancellationToken ct = default)
    {
        var cfg = await GetSettingsAsync();
        var url = "https://api.github.com/repos/" + cfg.Owner.Trim() + "/" + cfg.Repo.Trim() + "/releases?per_page=30";

        using var resp = await Http.GetAsync(url, ct);
        if (!resp.IsSuccessStatusCode)
        {
            var hint = (int)resp.StatusCode switch
            {
                404 => "Repository not found, or it is private. Check the owner and repo name in Settings > About.",
                403 => "GitHub is limiting requests right now. Try again in a few minutes.",
                _ => "The update server answered " + (int)resp.StatusCode + "."
            };
            Diagnostics = hint;
            throw new InvalidOperationException(hint);
        }

        using var doc = JsonDocument.Parse(await resp.Content.ReadAsStringAsync(ct));
        var current = ParseVersion(platform.AppVersion) ?? new Version(0, 0, 0, 0);

        var log = new List<string> { "Installed version: " + platform.AppVersion, "Looking in " + cfg.Owner + "/" + cfg.Repo };
        UpdateInfo? best = null;
        Version? bestVersion = null;

        foreach (var rel in doc.RootElement.EnumerateArray())
        {
            var tag = Str(rel, "tag_name");
            var relName = Str(rel, "name");
            var title = tag.Length > 0 ? tag : relName;

            if (Flag(rel, "draft")) continue;
            if (Flag(rel, "prerelease") && !cfg.Prerelease) { log.Add(title + ": skipped (pre-release, turned off)"); continue; }

            string? apkUrl = null, apkName = null;
            long apkSize = 0;
            if (rel.TryGetProperty("assets", out var assets) && assets.ValueKind == JsonValueKind.Array)
            {
                foreach (var a in assets.EnumerateArray())
                {
                    var n = Str(a, "name");
                    if (!n.EndsWith(".apk", StringComparison.OrdinalIgnoreCase)) continue;
                    if (ApkPrefix.Length > 0 && !n.StartsWith(ApkPrefix, StringComparison.OrdinalIgnoreCase)) continue;
                    var preferred = apkUrl is null || n.Contains("signed", StringComparison.OrdinalIgnoreCase);
                    if (!preferred) continue;
                    apkName = n;
                    apkUrl = Str(a, "browser_download_url");
                    apkSize = a.TryGetProperty("size", out var sz) && sz.TryGetInt64(out var v) ? v : 0;
                }
            }

            if (apkUrl is null || apkUrl.Length == 0) { log.Add(title + ": skipped (no APK file attached)"); continue; }

            var version = ParseVersion(tag) ?? ParseVersion(relName) ?? ParseVersion(apkName);
            if (version is null) { log.Add(title + ": skipped (no version number in the tag, name or file name)"); continue; }

            log.Add(title + ": APK " + apkName + " = version " + version.ToString(3));
            if (bestVersion is null || version > bestVersion)
            {
                bestVersion = version;
                best = new UpdateInfo(version.ToString(3), Str(rel, "body"), apkUrl, apkSize);
            }
        }

        if (best is not null && bestVersion is not null && bestVersion > current)
        {
            log.Add("=> Update available: " + best.Version);
            Available = best;
            Diagnostics = string.Join("\n", log);
            try { await NotifyOnceAsync(best); } catch (Exception) { /* a missing notification must never break the check */ }
            return best;
        }

        log.Add(best is null ? "=> No release with an APK was found." : "=> You already have the newest version (" + best.Version + ").");
        Available = null;
        Diagnostics = string.Join("\n", log);
        return null;
    }

    private async Task NotifyOnceAsync(UpdateInfo info)
    {
        var done = await JsonStore.LoadAsync<UpdateNotified>(factory, "update-notified");
        if (done.Version == info.Version) return;

        var (color, _) = ThemeExtras.Colors(ThemeExtras.Current, new AppPreferences());
        await platform.NotifyAsync("BloomShop " + info.Version + " is ready", "Open the app and tap Update to install it. Your data is kept.", color);
        await JsonStore.SaveAsync(factory, "update-notified", new UpdateNotified { Version = info.Version });
    }

    public async Task<string> DownloadAsync(UpdateInfo info, IProgress<double>? progress = null, CancellationToken ct = default)
    {
        var dir = Path.Combine(platform.CacheDirectory, "updates");
        Directory.CreateDirectory(dir);
        foreach (var old in Directory.GetFiles(dir, "*.apk"))
        {
            try { File.Delete(old); } catch (IOException) { }
        }

        var path = Path.Combine(dir, "printshop-" + info.Version + ".apk");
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
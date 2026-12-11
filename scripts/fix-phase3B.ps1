$ErrorActionPreference = "Stop"
$root   = $PSScriptRoot
$shared = Join-Path $root "PrintShop.Shared"
$web    = Join-Path $root "PrintShop"
$maui   = Join-Path $root "PrintShop.Maui"
foreach ($f in "$shared\Services\ThemeExtras.cs", "$shared\Services\LayoutPrefs.cs", "$shared\Services\UpdateService.cs", "$shared\Components\Layout\MainLayout.razor", "$shared\Components\Pages\NavLayoutPage.razor", "$shared\Components\Shared\SettingsAbout.razor", "$shared\Data\Entities\Models.cs", "$web\Services\WebPlatformService.cs", "$maui\Services\MauiPlatformService.cs") {
    if (-not (Test-Path $f)) { throw "Missing $f - apply the Phase 3 script first." }
}
if (Get-Process devenv -ErrorAction SilentlyContinue) { throw "Close Visual Studio first." }

$backupDir = Join-Path $root ("_backup\phase3b-" + (Get-Date -Format "yyyyMMdd-HHmmss"))
$notes = New-Object System.Collections.Generic.List[string]
$utf8 = New-Object System.Text.UTF8Encoding($false)
$single = [System.Text.RegularExpressions.RegexOptions]::Singleline

function Backup($path) {
    if (Test-Path $path) {
        $dest = Join-Path $backupDir $path.Substring($root.Length + 1)
        New-Item -ItemType Directory -Force (Split-Path $dest) | Out-Null
        Copy-Item $path $dest -Force
    }
}
function Write-File($path, $text) {
    New-Item -ItemType Directory -Force (Split-Path $path) | Out-Null
    Backup $path
    [System.IO.File]::WriteAllText($path, $text, $utf8)
    Write-Host ("  wrote   " + $path.Substring($root.Length + 1))
}
# applies every replacement or none (so a half-edited file can never break the build)
function PatchAll($path, $items, $label) {
    if (-not (Test-Path $path)) { $script:notes.Add("$label (file not found)"); return $false }
    $t = [System.IO.File]::ReadAllText($path)
    $orig = $t
    foreach ($it in $items) {
        if ($it.Done -and $t.Contains($it.Done)) { continue }
        $rx = New-Object System.Text.RegularExpressions.Regex($it.P, $single)
        if (-not $rx.IsMatch($t)) { $script:notes.Add("$label (text not found - nothing was changed)"); return $false }
        $t = $rx.Replace($t, $it.R, 1)
    }
    if ($t -ne $orig) { Backup $path; [System.IO.File]::WriteAllText($path, $t, $utf8); Write-Host "  patched $label" }
    else { Write-Host "  ok      $label (already done)" }
    return $true
}

# =====================================================================
Write-Host "`n[1/7] Bottom bar options"
# =====================================================================
Write-File "$shared\Services\LayoutPrefs.cs" @'
using Microsoft.EntityFrameworkCore;
using PrintShop.Data;

namespace PrintShop.Services;

public sealed class NavSettings
{
    public string Desktop { get; set; } = "sidebar";   // sidebar | rail | top | drawer
    public string Tablet { get; set; } = "drawer";     // drawer | top | bottom | rail | sidebar
    public string Phone { get; set; } = "bottom";      // bottom | drawer | top
    public bool ShowFab { get; set; } = true;
    public string BarStyle { get; set; } = "bar";      // bar | compact | pill
    public string BarLabels { get; set; } = "text";    // text | icons
}

/// <summary>How navigation looks on each screen size. One shared copy for the whole app.</summary>
public static class LayoutPrefs
{
    private const string Key = "layout-prefs";
    private static readonly string[] DesktopModes = ["sidebar", "rail", "top", "drawer"];
    private static readonly string[] TabletModes = ["sidebar", "rail", "top", "drawer", "bottom"];
    private static readonly string[] PhoneModes = ["bottom", "drawer", "top"];
    private static readonly string[] BarStyles = ["bar", "compact", "pill"];
    private static readonly string[] BarLabelModes = ["text", "icons"];
    private static bool _loaded;

    public static NavSettings Current { get; private set; } = new();
    public static event Action? Changed;

    public static async Task EnsureLoadedAsync(IDbContextFactory<AppDbContext> factory)
    {
        if (_loaded) return;
        Current = Normalize(await JsonStore.LoadAsync<NavSettings>(factory, Key));
        _loaded = true;
    }

    public static async Task UpdateAsync(IDbContextFactory<AppDbContext> factory, Action<NavSettings> change)
    {
        await EnsureLoadedAsync(factory);
        var next = new NavSettings
        {
            Desktop = Current.Desktop,
            Tablet = Current.Tablet,
            Phone = Current.Phone,
            ShowFab = Current.ShowFab,
            BarStyle = Current.BarStyle,
            BarLabels = Current.BarLabels
        };
        change(next);
        next = Normalize(next);
        await JsonStore.SaveAsync(factory, Key, next);
        Current = next;
        Changed?.Invoke();
    }

    private static NavSettings Normalize(NavSettings n)
    {
        if (!DesktopModes.Contains(n.Desktop)) n.Desktop = "sidebar";
        if (!TabletModes.Contains(n.Tablet)) n.Tablet = "drawer";
        if (!PhoneModes.Contains(n.Phone)) n.Phone = "bottom";
        if (!BarStyles.Contains(n.BarStyle)) n.BarStyle = "bar";
        if (!BarLabelModes.Contains(n.BarLabels)) n.BarLabels = "text";
        return n;
    }
}
'@

Write-File "$shared\Components\Pages\NavLayoutPage.razor" @'
@page "/layout"
@implements IDisposable
@inject IDbContextFactory<AppDbContext> Factory

<PageTitle>Layout</PageTitle>
<PageHeader Title="Navigation &amp; layout" Subtitle="Choose how you move around on each kind of screen" />

<div class="ps-stack">

    <div class="ps-card">
        <div class="ps-card-head"><b>Computer</b><span class="ps-cell-sub">Screens 1200px wide and up</span></div>
        <div class="ps-opts">
            @foreach (var o in DesktopOptions)
            {
                <button type="button" class="@Cls(S.Desktop == o.Key)" @onclick="@(() => SetAsync(n => n.Desktop = o.Key))">
                    <span class="ps-opt-pic ps-pic-@o.Key"></span>
                    <b>@o.Name</b>
                    @if (o.Rec) { <span class="ps-opt-rec">Recommended</span> }
                    <small>@o.Help</small>
                </button>
            }
        </div>
    </div>

    <div class="ps-card">
        <div class="ps-card-head"><b>Tablet</b><span class="ps-cell-sub">Screens 600px to 1199px wide</span></div>
        <div class="ps-opts">
            @foreach (var o in TabletOptions)
            {
                <button type="button" class="@Cls(S.Tablet == o.Key)" @onclick="@(() => SetAsync(n => n.Tablet = o.Key))">
                    <span class="ps-opt-pic ps-pic-@o.Key"></span>
                    <b>@o.Name</b>
                    @if (o.Rec) { <span class="ps-opt-rec">Recommended</span> }
                    <small>@o.Help</small>
                </button>
            }
        </div>
    </div>

    <div class="ps-card">
        <div class="ps-card-head"><b>Phone</b><span class="ps-cell-sub">Screens under 600px wide</span></div>
        <div class="ps-opts">
            @foreach (var o in PhoneOptions)
            {
                <button type="button" class="@Cls(S.Phone == o.Key)" @onclick="@(() => SetAsync(n => n.Phone = o.Key))">
                    <span class="ps-opt-pic ps-pic-@o.Key"></span>
                    <b>@o.Name</b>
                    @if (o.Rec) { <span class="ps-opt-rec">Recommended</span> }
                    <small>@o.Help</small>
                </button>
            }
        </div>
    </div>

    <div class="ps-card">
        <div class="ps-card-head"><b>Bottom bar style</b><span class="ps-cell-sub">Used wherever the bottom bar is shown</span></div>
        <div class="ps-opts">
            @foreach (var o in BarOptions)
            {
                <button type="button" class="@Cls(S.BarStyle == o.Key)" @onclick="@(() => SetAsync(n => n.BarStyle = o.Key))">
                    <span class="ps-opt-pic ps-pic-@o.Key"></span>
                    <b>@o.Name</b>
                    @if (o.Rec) { <span class="ps-opt-rec">Recommended</span> }
                    <small>@o.Help</small>
                </button>
            }
        </div>
        <div class="ps-cell-sub" style="margin:14px 0 6px">Buttons show</div>
        <div class="ps-seg-group">
            <button type="button" class="@(S.BarLabels == "text" ? "ps-seg is-on" : "ps-seg")" @onclick="@(() => SetAsync(n => n.BarLabels = "text"))">Icons and text</button>
            <button type="button" class="@(S.BarLabels == "icons" ? "ps-seg is-on" : "ps-seg")" @onclick="@(() => SetAsync(n => n.BarLabels = "icons"))">Icons only</button>
        </div>
    </div>

    <div class="ps-card">
        <div class="ps-card-head"><b>Quick-add button</b><span class="ps-cell-sub">The round + button on phones and tablets</span></div>
        <div class="ps-seg-group">
            <button type="button" class="@(S.ShowFab ? "ps-seg is-on" : "ps-seg")" @onclick="@(() => SetAsync(n => n.ShowFab = true))">Show</button>
            <button type="button" class="@(!S.ShowFab ? "ps-seg is-on" : "ps-seg")" @onclick="@(() => SetAsync(n => n.ShowFab = false))">Hide</button>
        </div>
        <p class="ps-help" style="margin:10px 0 0">It slides away when you scroll down and returns when you scroll up. It never appears in Settings or Import.</p>
        <div class="ps-form-actions">
            <MudButton Variant="Variant.Text" OnClick="ResetAsync">Reset to recommended</MudButton>
        </div>
    </div>
</div>

@code {
    private sealed record Opt(string Key, string Name, string Help, bool Rec = false);

    private static readonly Opt[] DesktopOptions =
    [
        new Opt("sidebar", "Sidebar", "Full menu with labels, always visible on the left.", true),
        new Opt("rail", "Icon rail", "A slim strip of icons. Saves space but shows no labels."),
        new Opt("top", "Top tabs", "Menu across the top and the whole screen for your work."),
        new Opt("drawer", "Hamburger menu", "Hidden until you tap the menu button."),
    ];

    private static readonly Opt[] TabletOptions =
    [
        new Opt("drawer", "Hamburger menu", "Uses no screen space. The menu slides in when you tap the menu button.", true),
        new Opt("top", "Top tabs", "Scrollable tabs under the header."),
        new Opt("bottom", "Bottom bar", "Thumb-friendly bar at the bottom of the screen."),
        new Opt("rail", "Icon rail", "A slim strip of icons on the left."),
        new Opt("sidebar", "Sidebar", "Full menu with labels on the left."),
    ];

    private static readonly Opt[] PhoneOptions =
    [
        new Opt("bottom", "Bottom bar", "Home, Sales, Expenses, Stock and More always within reach.", true),
        new Opt("drawer", "Hamburger menu", "Menu slides in from the left."),
        new Opt("top", "Top tabs", "Scrollable tabs under the header."),
    ];

    private static readonly Opt[] BarOptions =
    [
        new Opt("bar", "Standard", "Full-width bar attached to the bottom edge.", true),
        new Opt("compact", "Compact", "A shorter bar that leaves more room for your work."),
        new Opt("pill", "Floating pill", "A rounded bar that floats above the content."),
    ];

    private NavSettings S => LayoutPrefs.Current;

    private static string Cls(bool on) => on ? "ps-opt is-on" : "ps-opt";

    protected override async Task OnInitializedAsync()
    {
        await LayoutPrefs.EnsureLoadedAsync(Factory);
        LayoutPrefs.Changed += OnChanged;
    }

    private void OnChanged() => _ = InvokeAsync(StateHasChanged);

    private Task SetAsync(Action<NavSettings> change) => LayoutPrefs.UpdateAsync(Factory, change);

    private Task ResetAsync() => LayoutPrefs.UpdateAsync(Factory, n =>
    {
        n.Desktop = "sidebar";
        n.Tablet = "drawer";
        n.Phone = "bottom";
        n.ShowFab = true;
        n.BarStyle = "bar";
        n.BarLabels = "text";
    });

    public void Dispose() => LayoutPrefs.Changed -= OnChanged;
}
'@

$ml = "$shared\Components\Layout\MainLayout.razor"
$shellNew = @'
if (ShowFab) c += " fab-on";
            c += " bs-" + n.BarStyle + " bl-" + n.BarLabels;
'@
[void](PatchAll $ml @(@{ P = 'if \(ShowFab\) c \+= " fab-on";'; R = $shellNew.TrimEnd(); Done = 'n.BarStyle' }) "Layout: bar style classes")

Write-Host "`n[2/7] Floating More and Quick-add menus"
$morePop = @'
@if (_moreOpen)
        {
            <div class="ps-pop-backdrop" @onclick="CloseAll"></div>
            <div class="ps-more-pop" role="menu" aria-label="More">
                @foreach (var item in MoreItems)
                {
                    <a class="@(CurrentPath.StartsWith(item.Href, StringComparison.OrdinalIgnoreCase) ? "ps-more-item is-current" : "ps-more-item")" href="@item.Href" @onclick="CloseAll">
                        <MudIcon Icon="@item.Icon" Size="Size.Small" /><span>@item.Title</span>
                    </a>
                }
            </div>
        }
'@
$quickPop = @'
@if (_quickOpen)
        {
            <div class="ps-pop-backdrop" @onclick="CloseAll"></div>
            <div class="ps-more-pop is-fab" role="menu" aria-label="Quick add">
                @foreach (var q in Quick)
                {
                    <a class="ps-more-item" href="@q.Href" @onclick="CloseAll">
                        <MudIcon Icon="@q.Icon" Size="Size.Small" /><span>@q.Title</span>
                    </a>
                }
            </div>
        }
'@
[void](PatchAll $ml @(
    @{ P = '<Sheet @bind-Open="_moreOpen" Title="More">.*?</Sheet>'; R = $morePop.TrimEnd(); Done = 'ps-more-pop' },
    @{ P = '<Sheet @bind-Open="_quickOpen" Title="Quick add">.*?</Sheet>'; R = $quickPop.TrimEnd(); Done = 'ps-more-pop is-fab' }
) "Layout: floating More and Quick-add menus")

# =====================================================================
Write-Host "`n[3/7] Notifications"
# =====================================================================
Write-File "$shared\Services\IPlatformService.cs" @'
namespace PrintShop.Services;

public sealed record PickedFile(string Name, byte[] Data);

/// <summary>Things that work differently in the browser and in the Android app.</summary>
public interface IPlatformService
{
    bool IsNative { get; }
    string AppVersion { get; }
    string CacheDirectory { get; }

    Task SaveFileAsync(string fileName, byte[] data, string mimeType);
    Task<bool> SaveToDeviceAsync(string fileName, byte[] data, string mimeType);
    Task<PickedFile?> PickFileAsync(string title);
    Task<(bool Ok, string Message)> CreateHomeShortcutAsync(string name, string color1, string color2, string style);

    /// <summary>Shows a system notification tinted with your accent colour (Android only).</summary>
    Task NotifyAsync(string title, string text, string colorHex);

    Task PrintAsync();
    Task<bool> InstallApkAsync(string apkPath);
}
'@

Write-File "$web\Services\WebPlatformService.cs" @'
using Microsoft.JSInterop;

namespace PrintShop.Services;

public sealed class WebPlatformService(IJSRuntime js) : IPlatformService
{
    public bool IsNative => false;
    public string AppVersion => typeof(IPlatformService).Assembly.GetName().Version?.ToString(3) ?? "1.0.0";
    public string CacheDirectory => Path.GetTempPath();

    public async Task SaveFileAsync(string fileName, byte[] data, string mimeType)
    {
        using var stream = new MemoryStream(data);
        using var reference = new DotNetStreamReference(stream);
        await js.InvokeVoidAsync("psDownloadStream", fileName, reference);
    }

    public async Task<bool> SaveToDeviceAsync(string fileName, byte[] data, string mimeType)
    {
        using var stream = new MemoryStream(data);
        using var reference = new DotNetStreamReference(stream);
        return await js.InvokeAsync<bool>("psSaveAs", fileName, reference);
    }

    public Task<PickedFile?> PickFileAsync(string title) => Task.FromResult<PickedFile?>(null);

    public Task<(bool Ok, string Message)> CreateHomeShortcutAsync(string name, string color1, string color2, string style) =>
        Task.FromResult((false, "Home-screen shortcuts are only available in the Android app."));

    public Task NotifyAsync(string title, string text, string colorHex) => Task.CompletedTask;

    public async Task PrintAsync() => await js.InvokeVoidAsync("psPrint");

    public Task<bool> InstallApkAsync(string apkPath) => Task.FromResult(false);
}
'@

Write-File "$maui\Services\MauiPlatformService.cs" @'
using PrintShop.Services;

namespace PrintShop.Maui;

public sealed class MauiPlatformService : IPlatformService
{
    public bool IsNative => true;
    public string AppVersion => AppInfo.Current.VersionString;
    public string CacheDirectory => FileSystem.CacheDirectory;

    public async Task SaveFileAsync(string fileName, byte[] data, string mimeType)
    {
        var path = Path.Combine(FileSystem.CacheDirectory, fileName);
        await File.WriteAllBytesAsync(path, data);

        await MainThread.InvokeOnMainThreadAsync(() => Share.Default.RequestAsync(new ShareFileRequest
        {
            Title = fileName,
            File = new ShareFile(path, mimeType)
        }));
    }

    public Task<bool> SaveToDeviceAsync(string fileName, byte[] data, string mimeType) =>
        AndroidFileSaver.SaveAsync(fileName, data, mimeType);

    public async Task<PickedFile?> PickFileAsync(string title)
    {
        var options = new PickOptions
        {
            PickerTitle = title,
            FileTypes = new FilePickerFileType(new Dictionary<DevicePlatform, IEnumerable<string>>
            {
                { DevicePlatform.Android, new[] { "*/*" } }
            })
        };

        var result = await MainThread.InvokeOnMainThreadAsync(() => FilePicker.Default.PickAsync(options));
        if (result is null) return null;

        await using var stream = await result.OpenReadAsync();
        using var ms = new MemoryStream();
        await stream.CopyToAsync(ms);
        return new PickedFile(result.FileName, ms.ToArray());
    }

    public Task<(bool Ok, string Message)> CreateHomeShortcutAsync(string name, string color1, string color2, string style) =>
        AppIdentity.PinAsync(name, color1, color2, style);

    public Task NotifyAsync(string title, string text, string colorHex) =>
        AndroidNotifier.ShowAsync(title, text, colorHex);

    public Task PrintAsync() => Task.CompletedTask;

    public Task<bool> InstallApkAsync(string apkPath) => Task.FromResult(ApkInstaller.Install(apkPath));
}
'@

Write-File "$maui\Platforms\Android\AndroidNotifier.cs" @'
using Android.App;
using Android.Content;
using Android.Content.PM;
using Microsoft.Maui.ApplicationModel;

namespace PrintShop.Maui;

/// <summary>A system notification tinted with the app accent colour.</summary>
public static class AndroidNotifier
{
    private const string ChannelId = "printshop-updates";

    public static Task ShowAsync(string title, string text, string colorHex)
    {
        return MainThread.InvokeOnMainThreadAsync(() =>
        {
            var context = Android.App.Application.Context;
            if (context.GetSystemService(Context.NotificationService) is not NotificationManager manager) return;

            if (OperatingSystem.IsAndroidVersionAtLeast(33) &&
                context.CheckSelfPermission("android.permission.POST_NOTIFICATIONS") != Permission.Granted)
            {
                // ask once; the next check will show the notification
                Platform.CurrentActivity?.RequestPermissions(new[] { "android.permission.POST_NOTIFICATIONS" }, 4102);
                return;
            }
            if (!manager.AreNotificationsEnabled()) return;

            if (OperatingSystem.IsAndroidVersionAtLeast(26))
            {
                var channel = new NotificationChannel(ChannelId, "App updates", NotificationImportance.Default)
                {
                    Description = "Tells you when a new PrintShop version is ready"
                };
                manager.CreateNotificationChannel(channel);
            }

            var launch = context.PackageManager?.GetLaunchIntentForPackage(context.PackageName ?? "");
            var pending = launch is null ? null :
                PendingIntent.GetActivity(context, 0, launch, PendingIntentFlags.Immutable | PendingIntentFlags.UpdateCurrent);

            var builder = OperatingSystem.IsAndroidVersionAtLeast(26)
                ? new Notification.Builder(context, ChannelId)
                : new Notification.Builder(context);

            builder.SetContentTitle(title)!.SetContentText(text)!.SetSmallIcon(Android.Resource.Drawable.IcDialogInfo)!.SetAutoCancel(true)!;
            try { builder.SetColor(Android.Graphics.Color.ParseColor(colorHex)); } catch (Exception) { /* default colour */ }
            if (pending is not null) builder.SetContentIntent(pending);

            manager.Notify(4101, builder.Build());
        });
    }
}
'@

$manifest = "$maui\Platforms\Android\AndroidManifest.xml"
[void](PatchAll $manifest @(@{ P = '</manifest>'; R = '<uses-permission android:name="android.permission.POST_NOTIFICATIONS" />' + "`r`n" + '</manifest>'; Done = 'POST_NOTIFICATIONS' }) "Manifest: notification permission")

# =====================================================================
Write-Host "`n[4/7] Updater that finds your releases"
# =====================================================================
$owner = "your-github-username"; $repo = "your-repo"
$oldUpdate = [System.IO.File]::ReadAllText("$shared\Services\UpdateService.cs")
$mo = [regex]::Match($oldUpdate, 'public const string Owner = "([^"]*)"'); if ($mo.Success) { $owner = $mo.Groups[1].Value }
$mr = [regex]::Match($oldUpdate, 'public const string Repo = "([^"]*)"'); if ($mr.Success) { $repo = $mr.Groups[1].Value }

$updateCode = @'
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
    public const string Owner = "__OWNER__";
    public const string Repo = "__REPO__";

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
        await platform.NotifyAsync("PrintShop " + info.Version + " is ready", "Open the app and tap Update to install it. Your data is kept.", color);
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
'@
Write-File "$shared\Services\UpdateService.cs" ($updateCode.Replace("__OWNER__", $owner).Replace("__REPO__", $repo))

Write-File "$shared\Components\Shared\SettingsAbout.razor" @'
@inject IPlatformService Platform
@inject UpdateService Updates
@inject ISnackbar Snackbar

<div class="ps-dash" style="margin-top:0">
    <div class="ps-s8 ps-stack">
        <div class="ps-card">
            <div class="ps-card-head"><b>About PrintShop</b><span class="ps-cell-sub">Version @Platform.AppVersion</span></div>

            @if (!Platform.IsNative)
            {
                <p class="ps-help">You're using the web version. It updates whenever the server is updated, so there's nothing to install here.</p>
            }
            else
            {
                <p class="ps-help">Your data lives on this device and is <b>kept</b> when the app updates. Updates download from your GitHub releases, then Android asks you to confirm the install.</p>

                <MudButton Variant="Variant.Outlined" Color="Color.Primary" StartIcon="@Icons.Material.Rounded.Refresh"
                           OnClick="CheckAsync" Disabled="_busy">Check for updates</MudButton>

                @if (_busy && _info is null)
                {
                    <div style="margin-top:12px"><MudProgressLinear Indeterminate="true" Color="Color.Primary" /></div>
                }
                @if (_message is not null)
                {
                    <div class="ps-hint" style="margin-top:12px">@_message</div>
                }
                @if (_info is not null)
                {
                    <div class="ps-card" style="margin-top:12px">
                        <div class="ps-card-head"><b>Version @_info.Version is available</b><span class="ps-cell-sub">@Size(_info.Size)</span></div>
                        @if (!string.IsNullOrWhiteSpace(_info.Notes))
                        {
                            <p class="ps-help" style="white-space:pre-line">@_info.Notes</p>
                        }
                        @if (_downloading)
                        {
                            <MudProgressLinear Value="@(_progress * 100)" Color="Color.Primary" />
                        }
                        <MudButton Variant="Variant.Filled" Color="Color.Primary" StartIcon="@Icons.Material.Rounded.SystemUpdate"
                                   OnClick="InstallAsync" Disabled="_busy">Download &amp; install</MudButton>
                    </div>
                }
            }
        </div>

        @if (Platform.IsNative)
        {
            <div class="ps-card">
                <div class="ps-card-head"><b>Where updates come from</b><span class="ps-cell-sub">GitHub releases</span></div>
                <MudGrid Spacing="2">
                    <MudItem xs="12" sm="6"><MudTextField T="string" @bind-Value="_owner" Label="GitHub owner" Variant="Variant.Outlined" Margin="Margin.Dense" MaxLength="60" /></MudItem>
                    <MudItem xs="12" sm="6"><MudTextField T="string" @bind-Value="_repo" Label="Repository" Variant="Variant.Outlined" Margin="Margin.Dense" MaxLength="80" /></MudItem>
                </MudGrid>
                <MudSwitch T="bool" @bind-Value="_pre" Color="Color.Primary" Label="Include pre-releases" />
                <p class="ps-help" style="margin:6px 0 0">Every recent release is checked, whichever branch it was built from. The release needs an .apk file attached, and a version number in its tag (v1.2.0), name or file name (PrintShop-1.2.0.apk).</p>
                <div class="ps-form-actions">
                    <MudButton Variant="Variant.Filled" Color="Color.Primary" OnClick="SaveSettingsAsync">Save and check</MudButton>
                </div>
            </div>

            @if (!string.IsNullOrWhiteSpace(Updates.Diagnostics))
            {
                <div class="ps-card">
                    <div class="ps-card-head"><b>What was checked</b></div>
                    <span class="ps-code" style="white-space:pre-wrap">@Updates.Diagnostics</span>
                </div>
            }
        }
    </div>
</div>

@code {
    private UpdateInfo? _info;
    private string? _message;
    private string _owner = "", _repo = "";
    private bool _busy, _downloading, _pre = true;
    private double _progress;

    protected override async Task OnInitializedAsync()
    {
        _info = Updates.Available;
        var s = await Updates.GetSettingsAsync();
        _owner = s.Owner;
        _repo = s.Repo;
        _pre = s.Prerelease;
    }

    private async Task SaveSettingsAsync()
    {
        await Updates.SaveSettingsAsync(new UpdateSettings { Owner = (_owner ?? "").Trim(), Repo = (_repo ?? "").Trim(), Prerelease = _pre });
        await CheckAsync();
    }

    private async Task CheckAsync()
    {
        _busy = true;
        _message = null;
        try
        {
            _info = await Updates.CheckAsync();
            if (_info is null) _message = "You're up to date (version " + Platform.AppVersion + "). See below for what was checked.";
        }
        catch (Exception ex)
        {
            _message = "Couldn't check for updates: " + ex.Message;
        }
        finally
        {
            _busy = false;
        }
    }

    private async Task InstallAsync()
    {
        if (_info is null) return;
        _busy = true;
        _downloading = true;
        _progress = 0;
        try
        {
            var progress = new Progress<double>(p =>
            {
                _progress = p;
                _ = InvokeAsync(StateHasChanged);
            });

            var path = await Updates.DownloadAsync(_info, progress);
            _downloading = false;

            var launched = await Updates.InstallAsync(path);
            if (!launched)
                Snackbar.Add("Allow \"Install unknown apps\" for PrintShop in the screen that just opened, come back and tap Install again.", Severity.Warning);
        }
        catch (Exception ex)
        {
            Snackbar.Add("Update failed: " + ex.Message, Severity.Error);
        }
        finally
        {
            _busy = false;
            _downloading = false;
        }
    }

    private static string Size(long bytes) => bytes <= 0 ? "" : (bytes / 1048576.0).ToString("0.#") + " MB";
}
'@

# =====================================================================
Write-Host "`n[5/7] Styles"
# =====================================================================
$cssPath = "$shared\wwwroot\ps.css"
$css = [System.IO.File]::ReadAllText($cssPath)
$marker = "/* ==== PHASE3B ==== */"
$at = $css.IndexOf($marker)
if ($at -ge 0) { $css = $css.Substring(0, $at) }
Backup $cssPath
$add = @'
/* ==== PHASE3B ==== */

/* floating More / Quick-add menus */
.ps-pop-backdrop{position:fixed;inset:0;z-index:70;background:rgba(0,0,0,.16)}
.ps-more-pop{position:fixed;z-index:71;right:12px;bottom:calc(var(--ps-bottom-h) + env(safe-area-inset-bottom) + 10px);display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:4px;width:min(300px,calc(100vw - 24px));padding:8px;border:1px solid var(--mud-palette-lines-default);border-radius:18px;background:var(--mud-palette-surface);box-shadow:0 18px 40px -12px rgba(0,0,0,.42);transform-origin:bottom right;animation:ps-pop-up .16s var(--ps-ease)}
.ps-more-pop.is-fab{grid-template-columns:1fr;width:min(210px,calc(100vw - 24px));bottom:calc(var(--ps-bottom-h) + env(safe-area-inset-bottom) + 84px)}
@keyframes ps-pop-up{from{opacity:0;transform:translateY(8px) scale(.96)}to{opacity:1;transform:none}}
.ps-more-item{display:flex;align-items:center;gap:10px;min-width:0;padding:10px 12px;border-radius:12px;color:inherit;font-size:.875rem;font-weight:600;text-decoration:none;white-space:nowrap;transition:background-color .16s ease,transform .12s var(--ps-ease)}
.ps-more-item:active{background:color-mix(in srgb,var(--ps-g1) 14%,transparent);transform:scale(.97)}
.ps-more-item.is-current{background:color-mix(in srgb,var(--ps-g1) 14%,transparent);color:var(--ps-g1)}

/* bottom bar styles and label modes */
.ps-shell.bs-compact{--ps-bnav-h:50px}
.ps-shell.bs-compact .ps-bn{gap:0;font-size:.625rem}
.ps-shell.bs-compact.bl-icons{--ps-bnav-h:46px}
.ps-shell.bs-pill{--ps-bnav-h:70px}
.ps-shell.bs-pill .ps-bnav{left:0;right:0;bottom:calc(10px + env(safe-area-inset-bottom));width:min(480px,calc(100% - 24px));height:58px;margin:0 auto;padding:6px;gap:4px;border:1px solid var(--mud-palette-lines-default);border-radius:999px;background:color-mix(in srgb,var(--mud-palette-surface) 96%,transparent);box-shadow:0 14px 34px -12px rgba(0,0,0,.4)}
.ps-shell.bs-pill .ps-bn{border-radius:999px}
.ps-shell.bs-pill .ps-bn.active{background:color-mix(in srgb,var(--ps-g1) 16%,transparent)}
.ps-shell.bs-pill .ps-bn.active::before{display:none}
.ps-shell.bl-icons .ps-bn>span{display:none}
.ps-shell.bl-icons .ps-bn.active:not(.x){background:color-mix(in srgb,var(--ps-g1) 12%,transparent)}
.ps-shell.bl-icons.bs-bar .ps-bn.active::before{left:34%;right:34%}
.ps-pic-bar::before{left:0;right:0;bottom:0;height:14px;border-radius:0;background:var(--mud-palette-primary)}
.ps-pic-bar::after{left:8px;right:8px;top:10px;height:10px}
.ps-pic-compact::before{left:0;right:0;bottom:0;height:9px;border-radius:0;background:var(--mud-palette-primary)}
.ps-pic-compact::after{left:8px;right:8px;top:10px;height:10px}
.ps-pic-pill::before{left:16%;right:16%;bottom:6px;height:13px;border-radius:99px;background:var(--mud-palette-primary)}
.ps-pic-pill::after{left:8px;right:8px;top:10px;height:10px}

/* themed in-app notifications (toasts) */
.mud-snackbar{border-radius:14px!important;box-shadow:0 16px 36px -14px rgba(0,0,0,.5)!important;font-weight:600}
.mud-snackbar.mud-alert-filled-normal,.mud-snackbar.mud-alert-filled-info{background:linear-gradient(135deg,var(--ps-g1),var(--ps-g2))!important;color:#fff!important}
.mud-snackbar.mud-alert-filled-success{background:linear-gradient(135deg,#15803D,#16A34A)!important;color:#fff!important}
.mud-snackbar.mud-alert-filled-warning{background:linear-gradient(135deg,#B45309,#F59E0B)!important;color:#fff!important}
.mud-snackbar.mud-alert-filled-error{background:linear-gradient(135deg,#B91C1C,#EF4444)!important;color:#fff!important}

/* multi-item sale receipt */
.ps-ms{display:flex;flex-direction:column;gap:10px}
.ps-ms-head{display:flex;align-items:baseline;justify-content:space-between;gap:8px}
.ps-lines{display:flex;flex-direction:column;gap:8px}
.ps-lcard{padding:10px;border:1px solid var(--mud-palette-lines-default);border-radius:14px;background:color-mix(in srgb,var(--mud-palette-text-primary) 3%,transparent)}
.ps-lcard-top{display:flex;align-items:center;gap:8px}
.ps-lnum{display:grid;place-items:center;flex:none;width:24px;height:24px;border-radius:50%;background:linear-gradient(135deg,var(--ps-g1),var(--ps-g2));color:#fff;font-size:.75rem;font-weight:700}
.ps-lname{flex:1;min-width:0}
.ps-lcard-row{display:grid;grid-template-columns:92px minmax(0,1fr) auto;gap:8px;align-items:center;margin-top:8px}
.ps-lsum{min-width:84px;text-align:right;font-weight:700;font-variant-numeric:tabular-nums}
@media (max-width:420px){.ps-lcard-row{grid-template-columns:84px minmax(0,1fr)}.ps-lsum{grid-column:1/-1;text-align:right}}
'@
[System.IO.File]::WriteAllText($cssPath, ($css.TrimEnd() + "`r`n`r`n" + $add), $utf8)
Write-Host "  updated wwwroot\ps.css"
foreach ($p in "$web\Components\App.razor", "$maui\wwwroot\index.html") {
    if (Test-Path $p) {
        $t = [System.IO.File]::ReadAllText($p)
        $n = [regex]::Replace($t, 'ps\.css\?v=\d+', 'ps.css?v=10')
        if ($n -ne $t) { Backup $p; [System.IO.File]::WriteAllText($p, $n, $utf8); Write-Host ("  refreshed cache in " + $p.Substring($root.Length + 1)) }
    }
}

# =====================================================================
Write-Host "`n[6/7] Multi-item sales (adds one database column, safely)"
# =====================================================================
$models = "$shared\Data\Entities\Models.cs"
$salesPage = "$shared\Components\Pages\Sales.razor"
$multiOk = $false
$modelsText = [System.IO.File]::ReadAllText($models)

if ($modelsText -match 'ReceiptId' -and (Get-ChildItem "$shared\Migrations" -Filter "*ReceiptId*.cs" -ErrorAction SilentlyContinue)) {
    Write-Host "  ok      receipt column and migration already exist"
    $multiOk = $true
}
else {
    $receiptNew = @'
$1[MaxLength(40)] public string? ReceiptId { get; set; }   // groups the items of one receipt
    $2
'@
    $ok1 = PatchAll $models @(@{ P = '(public class Sale : EntityBase.*?)(\[MaxLength\(500\)\] public string\? Remark \{ get; set; \})'; R = '$1$2' + "`r`n    " + '[MaxLength(40)] public string? ReceiptId { get; set; }   // groups the items of one receipt'; Done = 'ReceiptId' }) "Models: Sale.ReceiptId"
    if ($ok1) {
        Push-Location $root
        try {
            & dotnet ef --version *> $null
            if ($LASTEXITCODE -ne 0) {
                Write-Host "  installing the dotnet-ef tool..."
                & dotnet tool install --global dotnet-ef --version "9.*" 2>&1 | Out-Host
            }
            Write-Host "  creating the database migration (this builds the projects, about a minute)..."
            & dotnet ef migrations add AddReceiptId --project PrintShop.Shared --startup-project PrintShop --output-dir Migrations 2>&1 | Out-Host
            $made = Get-ChildItem "$shared\Migrations" -Filter "*AddReceiptId*.cs" -ErrorAction SilentlyContinue | Where-Object { $_.Name -notlike "*Designer*" }
            if ($LASTEXITCODE -eq 0 -and $made) { $multiOk = $true }
        }
        catch { Write-Host ("  migration step failed: " + $_.Exception.Message) -ForegroundColor Yellow }
        finally { Pop-Location }

        if (-not $multiOk) {
            # undo: without the migration the app would crash on startup
            $bk = Join-Path $backupDir "PrintShop.Shared\Data\Entities\Models.cs"
            if (Test-Path $bk) { Copy-Item $bk $models -Force }
            $notes.Add("Multi-item sales NOT installed: the database migration could not be created (the model change was undone, so your app is unaffected). Fix any build errors, then run:  dotnet tool install --global dotnet-ef   and re-run this script.")
        }
    }
}

if ($multiOk) {
    Write-File "$shared\Components\Dialogs\MultiSaleDialog.razor" @'
@inject IDbContextFactory<AppDbContext> Factory
@inject LookupService Lookups
@inject SettingsService Prefs
@inject ISnackbar Snackbar

<MudDialog>
    <DialogContent>
        <div class="ps-ms">
            <div class="ps-ms-head">
                <b>@(_receiptId is null ? "Items" : "Receipt " + _receiptId)</b>
                <span class="ps-cell-sub">@_lines.Count item(s) &middot; @Cur(Total)</span>
            </div>

            @if (_quick.Count > 0)
            {
                <div class="ps-cell-sub">Tap to add</div>
                <div class="ps-chipwrap">
                    @foreach (var p in _quick)
                    {
                        <button type="button" class="ps-chipbtn" @onclick="@(() => AddFromPrice(p))">@p.Name &middot; @Cur(p.Price)</button>
                    }
                </div>
            }

            <div class="ps-lines">
                @for (var i = 0; i < _lines.Count; i++)
                {
                    var line = _lines[i];
                    var number = i + 1;
                    <div class="ps-lcard" @key="line">
                        <div class="ps-lcard-top">
                            <span class="ps-lnum">@number</span>
                            <div class="ps-lname">
                                <SuggestField Label="Item" Value="line.Name" ValueChanged="@(v => OnName(line, v))" Options="_labels" />
                            </div>
                            <MudIconButton Icon="@Icons.Material.Rounded.Close" Size="Size.Small" OnClick="@(() => Remove(line))" aria-label="Remove item" />
                        </div>
                        <div class="ps-lcard-row">
                            <MudNumericField T="int" @bind-Value="line.Qty" Label="Qty" Variant="Variant.Outlined" Margin="Margin.Dense" Min="1" Immediate="true" />
                            <MudNumericField T="decimal" @bind-Value="line.Price" Label="Price each" Variant="Variant.Outlined" Margin="Margin.Dense" Immediate="true"
                                             Adornment="Adornment.Start" AdornmentText="@Prefs.Current.Currency" />
                            <div class="ps-lsum">@Cur(line.Qty * line.Price)</div>
                        </div>
                    </div>
                }
            </div>

            <MudButton Variant="Variant.Outlined" Color="Color.Primary" StartIcon="@Icons.Material.Rounded.Add" OnClick="AddBlank">Add another item</MudButton>
            @if (_error is not null) { <div class="ps-hint ps-hint-err">@_error</div> }

            <div class="ps-total"><span>Total</span><span>@Cur(Total)</span></div>

            <MudGrid Spacing="2">
                <MudItem xs="12" sm="6"><SuggestField Label="Customer (blank = WALK-IN)" @bind-Value="_common.CustomerName" Options="_customers" /></MudItem>
                <MudItem xs="12" sm="6">
                    <MudDatePicker Label="Date" @bind-Date="DateValue" Variant="Variant.Outlined" Margin="Margin.Dense" Editable="true" DateFormat="dd MMM yyyy" />
                </MudItem>
                <MudItem xs="12">
                    <div class="ps-seg-group is-full">
                        <button type="button" class="@(_common.Status == PaymentStatus.Paid ? "ps-seg is-on" : "ps-seg")" @onclick="@(() => _common.Status = PaymentStatus.Paid)">Paid</button>
                        <button type="button" class="@(_common.Status == PaymentStatus.NotPaid ? "ps-seg is-on" : "ps-seg")" @onclick="@(() => _common.Status = PaymentStatus.NotPaid)">Not paid</button>
                    </div>
                </MudItem>
                <MudItem xs="6" sm="4">
                    <MudSelect T="string" @bind-Value="_common.PaymentMode" Label="Payment mode" Variant="Variant.Outlined" Margin="Margin.Dense" Dense="true">
                        <MudSelectItem T="string" Value="@("")">-</MudSelectItem>
                        @foreach (var v in _modes) { <MudSelectItem T="string" Value="@v">@v</MudSelectItem> }
                    </MudSelect>
                </MudItem>
                <MudItem xs="6" sm="4">
                    <MudSelect T="string" @bind-Value="_common.Seller" Label="Seller" Variant="Variant.Outlined" Margin="Margin.Dense" Dense="true">
                        <MudSelectItem T="string" Value="@("")">-</MudSelectItem>
                        @foreach (var v in _sellers) { <MudSelectItem T="string" Value="@v">@v</MudSelectItem> }
                    </MudSelect>
                </MudItem>
                <MudItem xs="12" sm="4">
                    <MudSelect T="string" @bind-Value="_common.ProductType" Label="Product type" Variant="Variant.Outlined" Margin="Margin.Dense" Dense="true">
                        <MudSelectItem T="string" Value="@("")">-</MudSelectItem>
                        @foreach (var v in _types) { <MudSelectItem T="string" Value="@v">@v</MudSelectItem> }
                    </MudSelect>
                </MudItem>
                <MudItem xs="12">
                    <MudTextField T="string" @bind-Value="_common.Remark" Label="Remark" Variant="Variant.Outlined" Margin="Margin.Dense" Lines="2" MaxLength="500" />
                </MudItem>
            </MudGrid>
        </div>
    </DialogContent>
    <DialogActions>
        <MudButton OnClick="Cancel">Cancel</MudButton>
        @if (Source is null)
        {
            <MudButton OnClick="@(() => SaveAsync(true))">Save &amp; new</MudButton>
        }
        <MudButton Color="Color.Primary" Variant="Variant.Filled" OnClick="@(() => SaveAsync(false))">Save</MudButton>
    </DialogActions>
</MudDialog>

@code {
    [CascadingParameter] public IMudDialogInstance MudDialog { get; set; } = default!;
    [Parameter] public Sale? Source { get; set; }

    private sealed class Line
    {
        public int Id { get; set; }
        public string Name { get; set; } = "";
        public int Qty { get; set; } = 1;
        public decimal Price { get; set; }
    }

    private readonly List<Line> _lines = new();
    private readonly HashSet<int> _originalIds = new();
    private List<ServicePrice> _prices = new(), _quick = new();
    private List<string> _labels = new(), _customers = new(), _modes = new(), _sellers = new(), _types = new();
    private Sale _common = new();
    private string? _receiptId, _error;

    private decimal Total => _lines.Sum(l => l.Qty * l.Price);

    private DateTime? DateValue
    {
        get => _common.Date;
        set => _common.Date = (value ?? DateTime.Today).Date;
    }

    protected override async Task OnInitializedAsync()
    {
        await Prefs.EnsureLoadedAsync();
        var modes = await Lookups.ValuesAsync(LookupGroups.PaymentMode);
        var sellers = await Lookups.ValuesAsync(LookupGroups.Seller);
        var types = await Lookups.ValuesAsync(LookupGroups.ProductType);

        await using var db = await Factory.CreateDbContextAsync();
        _prices = await db.ServicePrices.AsNoTracking().Where(p => p.IsActive).OrderBy(p => p.SortOrder).ThenBy(p => p.Name).ToListAsync();
        _quick = _prices.Take(8).ToList();

        var recent = await db.Sales.AsNoTracking().OrderByDescending(s => s.Date).ThenByDescending(s => s.Id).Take(400)
            .Select(s => new { s.CustomerName, s.OrderName }).ToListAsync();
        _customers = recent.Select(r => r.CustomerName).Where(c => c != "WALK-IN").Distinct(StringComparer.OrdinalIgnoreCase).Take(100).ToList();
        _labels = _prices.Select(p => p.Label()).Concat(recent.Select(r => r.OrderName)).Distinct(StringComparer.OrdinalIgnoreCase).ToList();

        if (Source is not null)
        {
            List<Sale> group;
            if (!string.IsNullOrEmpty(Source.ReceiptId))
            {
                _receiptId = Source.ReceiptId;
                group = await db.Sales.AsNoTracking().Where(s => s.ReceiptId == Source.ReceiptId).OrderBy(s => s.Id).ToListAsync();
                if (group.Count == 0) group.Add(Source);
            }
            else
            {
                group = new List<Sale> { Source };
            }

            var first = group[0];
            _common = new Sale
            {
                CustomerName = first.CustomerName, Date = first.Date, Status = first.Status, PaymentMode = first.PaymentMode,
                Seller = first.Seller, ProductType = first.ProductType, Remark = first.Remark
            };
            foreach (var s in group)
            {
                _lines.Add(new Line { Id = s.Id, Name = s.OrderName, Qty = s.Quantity, Price = s.UnitPrice });
                _originalIds.Add(s.Id);
            }
        }
        else
        {
            _common.PaymentMode = modes.FirstOrDefault();
            _common.Seller = sellers.FirstOrDefault();
            _common.ProductType = types.FirstOrDefault();
            _lines.Add(new Line());
        }

        _modes = FormHelp.With(modes, _common.PaymentMode);
        _sellers = FormHelp.With(sellers, _common.Seller);
        _types = FormHelp.With(types, _common.ProductType);
    }

    private void AddBlank() => _lines.Add(new Line());

    private void AddFromPrice(ServicePrice p)
    {
        var label = p.Label();
        var same = _lines.FirstOrDefault(l => string.Equals(l.Name, label, StringComparison.OrdinalIgnoreCase));
        if (same is not null) { same.Qty++; return; }

        var blank = _lines.FirstOrDefault(l => string.IsNullOrWhiteSpace(l.Name) && l.Price == 0);
        if (blank is not null) { blank.Name = label; blank.Price = p.Price; blank.Qty = 1; return; }
        _lines.Add(new Line { Name = label, Price = p.Price, Qty = 1 });
    }

    private void OnName(Line line, string? value)
    {
        line.Name = value ?? "";
        var match = _prices.FirstOrDefault(p => string.Equals(p.Label(), line.Name, StringComparison.OrdinalIgnoreCase));
        if (match is not null && line.Price == 0) line.Price = match.Price;
    }

    private void Remove(Line line)
    {
        _lines.Remove(line);
        if (_lines.Count == 0) _lines.Add(new Line());
    }

    private bool Validate()
    {
        var filled = _lines.Where(l => !string.IsNullOrWhiteSpace(l.Name)).ToList();
        if (filled.Count == 0) { _error = "Add at least one item."; return false; }
        if (filled.Any(l => l.Qty < 1)) { _error = "Every quantity must be at least 1."; return false; }
        if (filled.Any(l => l.Price < 0)) { _error = "Prices cannot be negative."; return false; }
        _error = null;
        return true;
    }

    private static string NewReceiptId() =>
        "R" + DateTime.Now.ToString("yyMMdd") + "-" + Guid.NewGuid().ToString("N")[..4].ToUpperInvariant();

    private void Apply(Sale s, Line l, string? receipt)
    {
        s.CustomerName = string.IsNullOrWhiteSpace(_common.CustomerName) ? "WALK-IN" : _common.CustomerName.Trim();
        s.OrderName = l.Name.Trim();
        s.Quantity = Math.Max(1, l.Qty);
        s.UnitPrice = l.Price;
        s.Status = _common.Status;
        s.PaymentMode = FormHelp.N(_common.PaymentMode);
        s.Date = _common.Date.Date;
        s.Seller = FormHelp.N(_common.Seller);
        s.ProductType = FormHelp.N(_common.ProductType);
        s.Remark = FormHelp.N(_common.Remark);
        s.ReceiptId = receipt;
    }

    private async Task SaveAsync(bool again)
    {
        if (!Validate()) return;
        var valid = _lines.Where(l => !string.IsNullOrWhiteSpace(l.Name)).ToList();

        try
        {
            await using var db = await Factory.CreateDbContextAsync();
            var receipt = valid.Count > 1 ? (_receiptId ?? NewReceiptId()) : null;

            if (Source is null)
            {
                foreach (var l in valid)
                {
                    var s = new Sale();
                    Apply(s, l, receipt);
                    db.Sales.Add(s);
                }
            }
            else
            {
                var existing = await db.Sales.Where(s => _originalIds.Contains(s.Id)).ToListAsync();
                foreach (var l in valid)
                {
                    var found = l.Id > 0 ? existing.FirstOrDefault(e => e.Id == l.Id) : null;
                    if (found is not null) Apply(found, l, receipt);
                    else { var s = new Sale(); Apply(s, l, receipt); db.Sales.Add(s); }
                }
                var keep = valid.Where(l => l.Id > 0).Select(l => l.Id).ToHashSet();
                foreach (var gone in existing.Where(e => !keep.Contains(e.Id))) db.Sales.Remove(gone);
            }

            await db.SaveChangesAsync();
            Snackbar.Add(valid.Count > 1 ? "Receipt saved - " + valid.Count + " items" : "Sale saved", Severity.Success);
            MudDialog.Close(DialogResult.Ok(again ? "again" : "saved"));
        }
        catch (DbUpdateException ex)
        {
            Snackbar.Add("Could not save: " + ex.GetBaseException().Message, Severity.Error);
        }
    }

    private void Cancel() => MudDialog.Cancel();
    private string Cur(decimal d) => FormHelp.Cur(Prefs.Current.Currency, d);
}
'@

    $swap = @(
        @{ P = 'DialogParameters<SaleDialog>'; R = 'DialogParameters<MultiSaleDialog>'; Done = 'DialogParameters<MultiSaleDialog>' },
        @{ P = 'ShowAsync<SaleDialog>'; R = 'ShowAsync<MultiSaleDialog>'; Done = 'ShowAsync<MultiSaleDialog>' },
        @{ P = 'MaxWidth = MaxWidth\.Small'; R = 'MaxWidth = MaxWidth.Medium'; Done = 'MaxWidth = MaxWidth.Medium' }
    )
    if (-not (PatchAll $salesPage $swap "Sales page: use the multi-item receipt")) {
        $notes.Add("Sales page was edited, so it still opens the single-item form. The database change is in place and harmless; send me Sales.razor and I will connect the new receipt form.")
    }
}

# =====================================================================
Write-Host "`n[7/7] Cleaning build output"
# =====================================================================
Get-ChildItem $root -Recurse -Directory -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -in 'bin','obj','.vs' } |
    ForEach-Object { Remove-Item $_.FullName -Recurse -Force -ErrorAction SilentlyContinue }

Write-Host ""
if ($notes.Count -gt 0) { Write-Host "Notes:" -ForegroundColor Yellow; $notes | ForEach-Object { Write-Host "  - $_" -ForegroundColor Yellow } }
Write-Host "Done. Backups: $backupDir" -ForegroundColor Green
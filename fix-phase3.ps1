$ErrorActionPreference = "Stop"
$root   = $PSScriptRoot
$shared = Join-Path $root "PrintShop.Shared"
$web    = Join-Path $root "PrintShop"
$maui   = Join-Path $root "PrintShop.Maui"
foreach ($f in "$shared\Services\IPlatformService.cs", "$shared\Components\Shared\MonthlyChart.razor", "$shared\Components\Shared\BreakdownCard.razor", "$shared\Components\Layout\MainLayout.razor", "$shared\Services\JsonStore.cs", "$web\Services\WebPlatformService.cs", "$maui\Services\MauiPlatformService.cs") {
    if (-not (Test-Path $f)) { throw "Missing $f - apply the earlier fix scripts first." }
}
if (Get-Process devenv -ErrorAction SilentlyContinue) { throw "Close Visual Studio first." }

$backupDir = Join-Path $root ("_backup\phase3-" + (Get-Date -Format "yyyyMMdd-HHmmss"))
$notes = New-Object System.Collections.Generic.List[string]
$utf8 = New-Object System.Text.UTF8Encoding($false)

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
function Patch($path, $pattern, $replacement, $label, $alreadyDone) {
    if (-not (Test-Path $path)) { $script:notes.Add("$label (file not found)"); return }
    $t = [System.IO.File]::ReadAllText($path)
    if ($alreadyDone -and $t.Contains($alreadyDone)) { Write-Host "  ok      $label (already done)"; return }
    $rx = New-Object System.Text.RegularExpressions.Regex($pattern, [System.Text.RegularExpressions.RegexOptions]::Singleline)
    if (-not $rx.IsMatch($t)) { $script:notes.Add("$label (text not found - see the note at the end)"); return }
    Backup $path
    [System.IO.File]::WriteAllText($path, $rx.Replace($t, $replacement, 1), $utf8)
    Write-Host "  patched $label"
}

# =====================================================================
Write-Host "`n[1/6] Theme settings"
# =====================================================================
Write-File "$shared\Services\ThemeExtras.cs" @'
using System.Text.RegularExpressions;
using Microsoft.EntityFrameworkCore;
using PrintShop.Data;

namespace PrintShop.Services;

public sealed class ThemeSettings
{
    public string Gradient { get; set; } = "accent";   // accent | custom | a preset key
    public string C1 { get; set; } = "#0F766E";
    public string C2 { get; set; } = "#F59E0B";
    public string Motion { get; set; } = "full";       // full | reduced | off
    public string IconName { get; set; } = "";
    public string IconStyle { get; set; } = "printer"; // printer | initials
}

/// <summary>Gradient colours and motion level. One shared copy for the whole app.</summary>
public static class ThemeExtras
{
    public sealed record Preset(string Key, string Name, string C1, string C2);

    public static readonly Preset[] Presets =
    [
        new Preset("accent", "My accent colours", "", ""),
        new Preset("gold", "Teal and gold", "#0F766E", "#F59E0B"),
        new Preset("ocean", "Ocean", "#0369A1", "#0D9488"),
        new Preset("sunset", "Sunset", "#C2410C", "#DB2777"),
        new Preset("violet", "Violet and rose", "#6D28D9", "#DB2777"),
        new Preset("forest", "Forest", "#166534", "#65A30D"),
        new Preset("royal", "Royal", "#1E3A8A", "#7C3AED"),
        new Preset("berry", "Berry", "#9D174D", "#F97316"),
        new Preset("slate", "Slate and sky", "#1E293B", "#0EA5E9"),
    ];

    private const string Key = "theme-extras";
    private static readonly Regex Hex = new("^#[0-9A-Fa-f]{6}$");
    private static readonly string[] Motions = ["full", "reduced", "off"];
    private static bool _loaded;

    public static ThemeSettings Current { get; private set; } = new();
    public static event Action? Changed;

    public static bool IsHex(string? v) => v is not null && Hex.IsMatch(v);

    public static async Task EnsureLoadedAsync(IDbContextFactory<AppDbContext> factory)
    {
        if (_loaded) return;
        Current = Normalize(await JsonStore.LoadAsync<ThemeSettings>(factory, Key));
        _loaded = true;
    }

    public static async Task UpdateAsync(IDbContextFactory<AppDbContext> factory, Action<ThemeSettings> change)
    {
        await EnsureLoadedAsync(factory);
        var next = new ThemeSettings
        {
            Gradient = Current.Gradient, C1 = Current.C1, C2 = Current.C2,
            Motion = Current.Motion, IconName = Current.IconName, IconStyle = Current.IconStyle
        };
        change(next);
        next = Normalize(next);
        await JsonStore.SaveAsync(factory, Key, next);
        Current = next;
        Changed?.Invoke();
    }

    /// <summary>The two gradient colours currently in effect.</summary>
    public static (string C1, string C2) Colors(ThemeSettings t, AppPreferences p)
    {
        if (t.Gradient == "custom" && IsHex(t.C1) && IsHex(t.C2)) return (t.C1, t.C2);
        var preset = Presets.FirstOrDefault(x => x.Key == t.Gradient);
        if (preset is not null && preset.Key != "accent" && preset.C1.Length > 0) return (preset.C1, preset.C2);
        return (IsHex(p.Primary) ? p.Primary : "#0F766E", IsHex(p.Secondary) ? p.Secondary : "#F59E0B");
    }

    private static ThemeSettings Normalize(ThemeSettings t)
    {
        if (!Motions.Contains(t.Motion)) t.Motion = "full";
        if (!IsHex(t.C1)) t.C1 = "#0F766E";
        if (!IsHex(t.C2)) t.C2 = "#F59E0B";
        if (t.Gradient != "custom" && !Presets.Any(x => x.Key == t.Gradient)) t.Gradient = "accent";
        if (t.IconStyle != "initials") t.IconStyle = "printer";
        t.IconName ??= "";
        return t;
    }
}
'@

# =====================================================================
Write-Host "`n[2/6] Platform: home-screen shortcut with a gradient icon"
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

    /// <summary>Share (Android share sheet) or download (browser).</summary>
    Task SaveFileAsync(string fileName, byte[] data, string mimeType);

    /// <summary>Let the user choose where to save the file (folder picker). Returns false if cancelled.</summary>
    Task<bool> SaveToDeviceAsync(string fileName, byte[] data, string mimeType);

    /// <summary>Android's own file picker (shows every file). Returns null when cancelled; always null in the browser.</summary>
    Task<PickedFile?> PickFileAsync(string title);

    /// <summary>Adds a home-screen shortcut with your own name and a gradient icon (Android only).</summary>
    Task<(bool Ok, string Message)> CreateHomeShortcutAsync(string name, string color1, string color2, string style);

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

    public Task PrintAsync() => Task.CompletedTask;

    public Task<bool> InstallApkAsync(string apkPath) => Task.FromResult(ApkInstaller.Install(apkPath));
}
'@

Write-File "$maui\Platforms\Android\AppIdentity.cs" @'
using Android.Content;
using Android.Content.PM;
using Android.OS;
using Microsoft.Maui.ApplicationModel;

namespace PrintShop.Maui;

/// <summary>Adds a home-screen shortcut with a custom name and a gradient icon drawn on the fly.</summary>
public static class AppIdentity
{
    public static Task<(bool Ok, string Message)> PinAsync(string name, string color1, string color2, string style)
    {
        return MainThread.InvokeOnMainThreadAsync<(bool Ok, string Message)>(() =>
        {
            var label = string.IsNullOrWhiteSpace(name) ? "PrintShop" : name.Trim();
            if (label.Length > 24) label = label[..24];
            var context = Android.App.Application.Context;

            try { Platform.CurrentActivity?.SetTaskDescription(new Android.App.ActivityManager.TaskDescription(label)); }
            catch (Exception) { /* the recent-apps title is a bonus */ }

            if (!OperatingSystem.IsAndroidVersionAtLeast(26))
                return (false, "This Android version can't add custom shortcuts. Use your launcher's own rename option instead.");

            var manager = context.GetSystemService(Context.ShortcutService) as ShortcutManager;
            if (manager is null) return (false, "Your launcher doesn't allow adding shortcuts.");

            var launch = context.PackageManager?.GetLaunchIntentForPackage(context.PackageName ?? "");
            if (launch is null) return (false, "Couldn't find the app's launch screen.");
            launch.SetAction(Intent.ActionMain);

            using var bitmap = Render(label, color1, color2, style);
            var id = "printshop-" + Guid.NewGuid().ToString("N")[..8];
            var info = new ShortcutInfo.Builder(context, id)
                .SetShortLabel(label)!
                .SetLongLabel(label)!
                .SetIcon(Android.Graphics.Drawables.Icon.CreateWithBitmap(bitmap))!
                .SetIntent(launch)!
                .Build()!;

            return manager.RequestPinShortcut(info, null)
                ? (true, "Confirm on the screen that appears to add it to your home screen.")
                : (false, "Your launcher refused the shortcut. Try long-pressing the app icon instead.");
        });
    }

    private static Android.Graphics.Color Parse(string hex, string fallback)
    {
        try { return Android.Graphics.Color.ParseColor(hex); }
        catch (Exception) { return Android.Graphics.Color.ParseColor(fallback); }
    }

    private static Android.Graphics.Bitmap Render(string label, string color1, string color2, string style)
    {
        const int size = 192;
        var bmp = Android.Graphics.Bitmap.CreateBitmap(size, size, Android.Graphics.Bitmap.Config.Argb8888!)!;
        var canvas = new Android.Graphics.Canvas(bmp);

        using var bg = new Android.Graphics.Paint(Android.Graphics.PaintFlags.AntiAlias);
        var a = Parse(color1, "#0F766E");
        var b = Parse(color2, "#F59E0B");
        bg.SetShader(new Android.Graphics.LinearGradient(0f, 0f, size, size, a, b, Android.Graphics.Shader.TileMode.Clamp!));
        canvas.DrawRoundRect(new Android.Graphics.RectF(0f, 0f, size, size), 44f, 44f, bg);

        using var fg = new Android.Graphics.Paint(Android.Graphics.PaintFlags.AntiAlias);
        fg.Color = Android.Graphics.Color.White;

        if (style == "initials")
        {
            var parts = label.Split(' ', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
            var text = parts.Length == 0 ? "P" : parts.Length == 1 ? parts[0][..1] : parts[0][..1] + parts[^1][..1];
            fg.TextAlign = Android.Graphics.Paint.Align.Center;
            fg.TextSize = 92f;
            fg.FakeBoldText = true;
            var y = size / 2f - (fg.Descent() + fg.Ascent()) / 2f;
            canvas.DrawText(text.ToUpperInvariant(), size / 2f, y, fg);
        }
        else
        {
            canvas.DrawRoundRect(new Android.Graphics.RectF(62f, 36f, 130f, 84f), 8f, 8f, fg);      // paper in
            canvas.DrawRoundRect(new Android.Graphics.RectF(34f, 72f, 158f, 138f), 16f, 16f, fg);    // printer body
            using var cut = new Android.Graphics.Paint(Android.Graphics.PaintFlags.AntiAlias);
            cut.SetShader(new Android.Graphics.LinearGradient(0f, 0f, size, size, a, b, Android.Graphics.Shader.TileMode.Clamp!));
            canvas.DrawRoundRect(new Android.Graphics.RectF(54f, 112f, 138f, 164f), 10f, 10f, cut); // slot
            canvas.DrawRoundRect(new Android.Graphics.RectF(60f, 118f, 132f, 160f), 8f, 8f, fg);    // paper out
            canvas.DrawCircle(140f, 90f, 5f, cut);                                                   // light
        }
        return bmp;
    }
}
'@

# =====================================================================
Write-Host "`n[3/6] Charts"
# =====================================================================
Write-File "$shared\Components\Shared\MonthlyChart.razor" @'
@using System.Globalization
@using System.Text

<div class="ps-ch">
    <div class="ps-ch-head">
        <b>@MonthFull(_sel)</b>
        <div class="ps-ch-vals">
            <span class="ps-ch-v"><i class="ps-ch-dot s"></i>Sales @Fmt(V(Sales, _sel))</span>
            <span class="ps-ch-v"><i class="ps-ch-dot e"></i>Expenses @Fmt(V(Expenses, _sel))</span>
            <span class="@(Net >= 0 ? "ps-ch-v ps-pos" : "ps-ch-v ps-neg")">@(Net >= 0 ? "+" : "-")@Fmt(Math.Abs(Net))</span>
        </div>
    </div>

    <div class="ps-ch-plot">
        <svg viewBox="0 0 120 48" preserveAspectRatio="none" aria-hidden="true">
            <defs>
                <linearGradient id="@GradId" x1="0" y1="0" x2="0" y2="1">
                    <stop offset="0" style="stop-color:var(--ps-g1);stop-opacity:.4" />
                    <stop offset="1" style="stop-color:var(--ps-g1);stop-opacity:0" />
                </linearGradient>
            </defs>
            <line class="ps-ch-grid" x1="0" y1="12" x2="120" y2="12" />
            <line class="ps-ch-grid" x1="0" y1="28" x2="120" y2="28" />
            @if (_hasData)
            {
                <path d="@_areaPath" fill="@FillUrl" />
                <path d="@_salesPath" class="ps-ch-line s" />
                <path d="@_expPath" class="ps-ch-line e" />
            }
        </svg>
        <div class="ps-ch-cols">
            @for (var i = 0; i < 12; i++)
            {
                var idx = i;
                <button type="button" class="@(idx == _sel ? "ps-ch-col sel" : "ps-ch-col")" @onclick="@(() => Select(idx))" aria-label="@MonthFull(idx)">
                    @if (idx == _sel && _hasData)
                    {
                        <i class="ps-ch-pt s" style="top:@Pct(V(Sales, idx))%"></i>
                        <i class="ps-ch-pt e" style="top:@Pct(V(Expenses, idx))%"></i>
                    }
                </button>
            }
        </div>
    </div>

    <div class="ps-ch-axis">
        @for (var i = 0; i < 12; i++)
        {
            <span class="@(i == _sel ? "sel" : "")">@MonthShort(i)</span>
        }
    </div>
</div>

@code {
    private static readonly CultureInfo Inv = CultureInfo.InvariantCulture;

    [Parameter] public decimal[] Sales { get; set; } = new decimal[12];
    [Parameter] public decimal[] Expenses { get; set; } = new decimal[12];
    [Parameter] public string Currency { get; set; } = "";

    private readonly string _id = Guid.NewGuid().ToString("N")[..6];
    private int _sel = -1;
    private bool _hasData;
    private double _max;
    private string _areaPath = "", _salesPath = "", _expPath = "";

    private string GradId => "psg" + _id;
    private string FillUrl => "url(#" + GradId + ")";
    private decimal Net => V(Sales, _sel) - V(Expenses, _sel);

    private static string F(FormattableString s) => s.ToString(Inv);
    private static decimal V(decimal[] a, int i) => i >= 0 && i < a.Length ? a[i] : 0m;
    private static decimal MaxOf(decimal[] a) => a.Length == 0 ? 0m : a.Max();
    private string Fmt(decimal v) => Currency + v.ToString("N0", Inv);
    private static string MonthFull(int i) => Inv.DateTimeFormat.GetMonthName(Math.Clamp(i, 0, 11) + 1);
    private static string MonthShort(int i) => Inv.DateTimeFormat.GetAbbreviatedMonthName(i + 1);
    private void Select(int i) => _sel = i;

    private double Y(decimal v) => Math.Clamp(46.0 - (double)v / _max * 40.0, 4.0, 46.0);
    private string Pct(decimal v) => (Y(v) / 48.0 * 100.0).ToString("0.#", Inv);

    protected override void OnParametersSet()
    {
        _max = (double)Math.Max(MaxOf(Sales), MaxOf(Expenses));
        _hasData = _max > 0;

        if (_sel < 0)
        {
            var last = -1;
            for (var i = 0; i < 12; i++)
                if (V(Sales, i) != 0 || V(Expenses, i) != 0) last = i;
            _sel = last >= 0 ? last : Math.Clamp(DateTime.Today.Month - 1, 0, 11);
        }

        if (!_hasData) return;
        var s = Points(Sales);
        var e = Points(Expenses);
        _salesPath = Smooth(s);
        _expPath = Smooth(e);
        _areaPath = _salesPath + F($" L{s[^1].X:0.##},46 L{s[0].X:0.##},46 Z");
    }

    private List<(double X, double Y)> Points(decimal[] a)
    {
        var list = new List<(double X, double Y)>(12);
        for (var i = 0; i < 12; i++) list.Add((5.0 + 10.0 * i, Y(V(a, i))));
        return list;
    }

    private static double Clamp(double y) => Math.Clamp(y, 2.0, 46.0);

    /// <summary>Smooth curve through the points (Catmull-Rom converted to Bezier).</summary>
    private static string Smooth(List<(double X, double Y)> p)
    {
        var sb = new StringBuilder();
        sb.Append(F($"M{p[0].X:0.##},{p[0].Y:0.##}"));
        for (var i = 0; i < p.Count - 1; i++)
        {
            var p0 = p[Math.Max(i - 1, 0)];
            var p1 = p[i];
            var p2 = p[i + 1];
            var p3 = p[Math.Min(i + 2, p.Count - 1)];
            var c1x = p1.X + (p2.X - p0.X) / 6.0;
            var c1y = Clamp(p1.Y + (p2.Y - p0.Y) / 6.0);
            var c2x = p2.X - (p3.X - p1.X) / 6.0;
            var c2y = Clamp(p2.Y - (p3.Y - p1.Y) / 6.0);
            sb.Append(F($" C{c1x:0.##},{c1y:0.##} {c2x:0.##},{c2y:0.##} {p2.X:0.##},{p2.Y:0.##}"));
        }
        return sb.ToString();
    }
}
'@

Write-File "$shared\Components\Shared\BreakdownCard.razor" @'
@using System.Globalization
@using System.Text

<div class="ps-card @Class">
    <div class="ps-card-head">
        <b>@Title</b>
        @if (!string.IsNullOrWhiteSpace(Hint))
        {
            <span class="ps-cell-sub">@Hint</span>
        }
    </div>

    @if (_rows.Count == 0)
    {
        <div class="ps-empty-inline">@EmptyText</div>
    }
    else
    {
        <div class="ps-donut-wrap">
            <div class="ps-donut" style="@_donut"><span><b>@Short(_total)</b><small>total</small></span></div>
            <ul class="ps-legend-list">
                @for (var i = 0; i < _rows.Count; i++)
                {
                    var r = _rows[i];
                    <li>
                        <i style="background:@Palette[i % Palette.Length]"></i>
                        <span class="n" title="@r.Label">@r.Label</span>
                        <span class="v">@Pct(r.Value)</span>
                    </li>
                }
            </ul>
        </div>
    }
</div>

@code {
    private static readonly CultureInfo Inv = CultureInfo.InvariantCulture;
    private static readonly string[] Palette = ["var(--ps-g1)", "var(--ps-g2)", "#38BDF8", "#A78BFA", "#34D399", "#94A3B8"];

    [Parameter, EditorRequired] public string Title { get; set; } = "";
    [Parameter] public string? Hint { get; set; }
    [Parameter] public string? Class { get; set; }
    [Parameter] public string Currency { get; set; } = "";
    [Parameter] public string EmptyText { get; set; } = "No data for this period.";
    [Parameter] public List<(string Label, decimal Value)> Items { get; set; } = new();

    private List<(string Label, decimal Value)> _rows = new();
    private decimal _total;
    private string _donut = "";

    private static string F(FormattableString s) => s.ToString(Inv);

    protected override void OnParametersSet()
    {
        _rows = new List<(string Label, decimal Value)>();
        _total = Items.Where(x => x.Value > 0).Sum(x => x.Value);
        if (_total <= 0) return;

        var positive = Items.Where(x => x.Value > 0).ToList();
        _rows.AddRange(positive.Take(5));
        if (positive.Count > 5) _rows.Add(("Other", positive.Skip(5).Sum(x => x.Value)));

        var sb = new StringBuilder("background:conic-gradient(");
        decimal from = 0;
        for (var i = 0; i < _rows.Count; i++)
        {
            var to = i == _rows.Count - 1 ? 100m : from + _rows[i].Value / _total * 100m;
            if (i > 0) sb.Append(',');
            sb.Append(F($"{Palette[i % Palette.Length]} {from:0.##}% {to:0.##}%"));
            from = to;
        }
        sb.Append(')');
        _donut = sb.ToString();
    }

    private string Pct(decimal v) => _total > 0 ? (v / _total * 100m).ToString("0", Inv) + "%" : "-";

    private string Short(decimal v)
    {
        if (v >= 1_000_000m) return Currency + (v / 1_000_000m).ToString("0.#", Inv) + "M";
        if (v >= 10_000m) return Currency + (v / 1_000m).ToString("0.#", Inv) + "K";
        return Currency + v.ToString("N0", Inv);
    }
}
'@

# =====================================================================
Write-Host "`n[4/6] Theme page and theme style"
# =====================================================================
Write-File "$shared\Components\Shared\ThemeStyle.razor" @'
@implements IDisposable
@inject IDbContextFactory<AppDbContext> Factory
@inject SettingsService Prefs
@inject IJSRuntime JS

<style>@Css</style>

@code {
    private string _c1 = "#0F766E", _c2 = "#F59E0B", _motion = "full";

    private MarkupString Css => new MarkupString(":root{--ps-g1:" + _c1 + ";--ps-g2:" + _c2 + "}");

    protected override async Task OnInitializedAsync()
    {
        await Prefs.EnsureLoadedAsync();
        await ThemeExtras.EnsureLoadedAsync(Factory);
        Apply();
        ThemeExtras.Changed += OnChanged;
        Prefs.Changed += OnChanged;
    }

    protected override async Task OnAfterRenderAsync(bool firstRender)
    {
        if (firstRender) await PushAsync();
    }

    private void Apply()
    {
        var (a, b) = ThemeExtras.Colors(ThemeExtras.Current, Prefs.Current);
        _c1 = a;
        _c2 = b;
        _motion = ThemeExtras.Current.Motion;
    }

    private void OnChanged() => _ = InvokeAsync(async () =>
    {
        Apply();
        StateHasChanged();
        await PushAsync();
    });

    /// <summary>Tells the page about the motion level and remembers the colours for the next startup screen.</summary>
    private async Task PushAsync()
    {
        try { await JS.InvokeVoidAsync("psSetTheme", _c1, _c2, _motion); }
        catch (Exception) { /* cosmetic only */ }
    }

    public void Dispose()
    {
        ThemeExtras.Changed -= OnChanged;
        Prefs.Changed -= OnChanged;
    }
}
'@

Write-File "$shared\Components\Pages\ThemePage.razor" @'
@page "/theme"
@implements IDisposable
@inject IDbContextFactory<AppDbContext> Factory
@inject SettingsService Prefs
@inject IPlatformService Platform
@inject ISnackbar Snackbar

<PageTitle>Theme</PageTitle>
<PageHeader Title="Theme &amp; motion" Subtitle="Gradient colours, animations and your home-screen icon" />

<div class="ps-stack">

    <div class="ps-card">
        <div class="ps-card-head">
            <b>Gradient</b>
            <span class="ps-cell-sub">Sidebar, dashboard header, buttons, charts and the startup screen</span>
        </div>
        <div class="ps-gpick">
            @foreach (var p in ThemeExtras.Presets)
            {
                <button type="button" class="@(T.Gradient == p.Key ? "ps-gp is-on" : "ps-gp")" @onclick="@(() => PickAsync(p.Key))">
                    <span class="ps-gswatch" style="@SwatchStyle(p)"></span>
                    <span>@p.Name</span>
                </button>
            }
            <button type="button" class="@(T.Gradient == "custom" ? "ps-gp is-on" : "ps-gp")" @onclick="@(() => PickAsync("custom"))">
                <span class="ps-gswatch" style="@CustomSwatch"></span>
                <span>Custom</span>
            </button>
        </div>

        @if (T.Gradient == "custom")
        {
            <div class="ps-colors">
                <MudTextField T="string" Value="T.C1" ValueChanged="OnColor1" Label="Start colour (#RRGGBB)" Variant="Variant.Outlined"
                              Margin="Margin.Dense" MaxLength="7" Style="max-width:190px" />
                <MudTextField T="string" Value="T.C2" ValueChanged="OnColor2" Label="End colour (#RRGGBB)" Variant="Variant.Outlined"
                              Margin="Margin.Dense" MaxLength="7" Style="max-width:190px" />
            </div>
        }
        <p class="ps-help" style="margin:10px 0 0">Tip: darker colours keep white text easy to read. "My accent colours" follows Settings &rarr; Appearance.</p>
    </div>

    <div class="ps-card">
        <div class="ps-card-head"><b>Motion</b><span class="ps-cell-sub">Animations and transitions</span></div>
        <div class="ps-seg-group is-full">
            <button type="button" class="@(T.Motion == "full" ? "ps-seg is-on" : "ps-seg")" @onclick="@(() => SetMotionAsync("full"))">Smooth</button>
            <button type="button" class="@(T.Motion == "reduced" ? "ps-seg is-on" : "ps-seg")" @onclick="@(() => SetMotionAsync("reduced"))">Reduced</button>
            <button type="button" class="@(T.Motion == "off" ? "ps-seg is-on" : "ps-seg")" @onclick="@(() => SetMotionAsync("off"))">Off</button>
        </div>
        <p class="ps-help" style="margin:10px 0">
            <b>Smooth</b> uses short fades and slides. <b>Reduced</b> keeps only quick fades. <b>Off</b> stops every animation and transition, which also saves battery on older phones.
        </p>
        <div class="ps-motion-demo"><i></i></div>
    </div>

    <div class="ps-card">
        <div class="ps-card-head"><b>Home-screen icon</b><span class="ps-cell-sub">@(Platform.IsNative ? "Adds a shortcut with your name and gradient" : "Available in the Android app")</span></div>
        <div class="ps-ident">
            <div class="ps-iconprev" style="@IconStyle">
                @if (_style == "initials") { <span>@Initials</span> } else { <AppIcon Size="48" /> }
            </div>
            <div class="ps-ident-form">
                <MudTextField T="string" @bind-Value="_name" Label="Name under the icon" Variant="Variant.Outlined" Margin="Margin.Dense" MaxLength="24" Immediate="true" />
                <div class="ps-seg-group">
                    <button type="button" class="@(_style == "printer" ? "ps-seg is-on" : "ps-seg")" @onclick="@(() => _style = "printer")">Printer</button>
                    <button type="button" class="@(_style == "initials" ? "ps-seg is-on" : "ps-seg")" @onclick="@(() => _style = "initials")">Initials</button>
                </div>
            </div>
        </div>
        <p class="ps-help" style="margin:12px 0">Android doesn't let an app rename its own installed icon, so this adds a second icon. To remove the original, long-press it and choose Remove. That does not uninstall the app or delete any data.</p>
        <MudButton Variant="Variant.Filled" Color="Color.Primary" StartIcon="@Icons.Material.Rounded.AddToHomeScreen"
                   OnClick="AddShortcutAsync" Disabled="@(!Platform.IsNative)">Add to home screen</MudButton>
    </div>
</div>

@code {
    private string _name = "", _style = "printer";

    private ThemeSettings T => ThemeExtras.Current;

    private string IconStyle
    {
        get
        {
            var (a, b) = ThemeExtras.Colors(T, Prefs.Current);
            return "background:linear-gradient(135deg," + a + "," + b + ")";
        }
    }

    private string CustomSwatch => "background:linear-gradient(135deg," + T.C1 + "," + T.C2 + ")";

    private string Initials
    {
        get
        {
            var parts = (_name ?? "").Split(' ', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
            if (parts.Length == 0) return "P";
            return parts.Length == 1 ? parts[0][..1].ToUpperInvariant() : (parts[0][..1] + parts[^1][..1]).ToUpperInvariant();
        }
    }

    protected override async Task OnInitializedAsync()
    {
        await Prefs.EnsureLoadedAsync();
        await ThemeExtras.EnsureLoadedAsync(Factory);
        _name = string.IsNullOrWhiteSpace(T.IconName) ? Prefs.Current.BusinessName : T.IconName;
        _style = T.IconStyle;
        ThemeExtras.Changed += OnChanged;
        Prefs.Changed += OnChanged;
    }

    private void OnChanged() => _ = InvokeAsync(StateHasChanged);

    private string SwatchStyle(ThemeExtras.Preset p)
    {
        if (p.Key == "accent") return "background:linear-gradient(135deg," + Prefs.Current.Primary + "," + Prefs.Current.Secondary + ")";
        return "background:linear-gradient(135deg," + p.C1 + "," + p.C2 + ")";
    }

    private Task PickAsync(string key) => ThemeExtras.UpdateAsync(Factory, t => t.Gradient = key);
    private Task SetMotionAsync(string mode) => ThemeExtras.UpdateAsync(Factory, t => t.Motion = mode);

    private Task OnColor1(string? v) => SetCustom(true, v);
    private Task OnColor2(string? v) => SetCustom(false, v);

    private Task SetCustom(bool first, string? v)
    {
        if (!ThemeExtras.IsHex(v))
        {
            Snackbar.Add("Use a colour like #0F766E", Severity.Warning);
            return Task.CompletedTask;
        }
        return ThemeExtras.UpdateAsync(Factory, t =>
        {
            t.Gradient = "custom";
            if (first) t.C1 = v!; else t.C2 = v!;
        });
    }

    private async Task AddShortcutAsync()
    {
        var name = (_name ?? "").Trim();
        if (name.Length == 0) { Snackbar.Add("Type a name first.", Severity.Warning); return; }

        await ThemeExtras.UpdateAsync(Factory, t => { t.IconName = name; t.IconStyle = _style; });
        var (a, b) = ThemeExtras.Colors(T, Prefs.Current);
        var (ok, message) = await Platform.CreateHomeShortcutAsync(name, a, b, _style);
        Snackbar.Add(message, ok ? Severity.Success : Severity.Warning);
    }

    public void Dispose()
    {
        ThemeExtras.Changed -= OnChanged;
        Prefs.Changed -= OnChanged;
    }
}
'@

Patch "$shared\Components\Layout\MainLayout.razor" '<style>@_themeCss</style>' ('<style>@_themeCss</style>' + "`r`n" + '<ThemeStyle />') "Layout: apply the gradient theme" '<ThemeStyle />'
Patch "$shared\Components\Layout\MainLayout.razor" 'new NavItem\("Layout", "/layout", Icons\.Material\.Rounded\.ViewQuilt\),' ('new NavItem("Layout", "/layout", Icons.Material.Rounded.ViewQuilt),' + "`r`n            " + 'new NavItem("Theme", "/theme", Icons.Material.Rounded.Palette),') "Layout: Theme menu item" '"/theme"'

# =====================================================================
Write-Host "`n[5/6] Styles, motion script, startup screen, icon"
# =====================================================================
$cssPath = "$shared\wwwroot\ps.css"
$css = [System.IO.File]::ReadAllText($cssPath)
$marker = "/* ==== PHASE3 ==== */"
$at = $css.IndexOf($marker)
if ($at -ge 0) { $css = $css.Substring(0, $at) }
Backup $cssPath
$add = @'
/* ==== PHASE3 ==== */
:root{--ps-g1:var(--mud-palette-primary);--ps-g2:var(--mud-palette-secondary)}

/* gradient theme */
.ps-sb,.ps-drawer{background:
  radial-gradient(280px 220px at 0% 0%,color-mix(in srgb,var(--ps-g2) 32%,transparent),transparent 70%),
  radial-gradient(320px 280px at 100% 100%,color-mix(in srgb,var(--ps-g1) 55%,transparent),transparent 70%),
  linear-gradient(175deg,color-mix(in srgb,var(--ps-g1) 42%,#07151a),color-mix(in srgb,var(--ps-g2) 22%,#050b0e))}
.ps-hero{background:
  radial-gradient(440px 240px at 100% 0%,color-mix(in srgb,var(--ps-g2) 55%,transparent),transparent 70%),
  linear-gradient(125deg,color-mix(in srgb,var(--ps-g1) 90%,#000),color-mix(in srgb,var(--ps-g2) 60%,#06121a));box-shadow:0 24px 44px -26px var(--ps-g1)}
.ps-ring::before{background:color-mix(in srgb,var(--ps-g1) 70%,#06121a)}
.ps-logo-box{background:linear-gradient(135deg,var(--ps-g1),var(--ps-g2));color:#fff;box-shadow:0 10px 20px -10px var(--ps-g1)}
.ps-qa,.ps-fab,.ps-tile-ico{background:linear-gradient(135deg,var(--ps-g1),var(--ps-g2));color:#fff}
.ps-avatar-c{background-image:linear-gradient(135deg,var(--ps-g2),var(--ps-g1))}
.ps-wz-progress>i,.ps-sb-prog>i{background:linear-gradient(90deg,var(--ps-g1),var(--ps-g2))}
.mud-button-filled.mud-button-filled-primary{background-color:var(--ps-g1)!important;background-image:linear-gradient(135deg,var(--ps-g1),var(--ps-g2))!important;color:#fff}
.ps-gpick{display:grid;grid-template-columns:repeat(auto-fill,minmax(130px,1fr));gap:10px}
.ps-gp{display:flex;flex-direction:column;gap:6px;padding:8px;border:1.5px solid var(--mud-palette-lines-default);border-radius:14px;background:var(--mud-palette-surface);color:inherit;font:inherit;font-size:.8125rem;font-weight:600;text-align:left;cursor:pointer;transition:border-color .16s ease,transform .12s var(--ps-ease)}
.ps-gp:active{transform:scale(.97)}
.ps-gp.is-on{border-color:var(--ps-g1);box-shadow:0 0 0 3px color-mix(in srgb,var(--ps-g1) 22%,transparent)}
.ps-gswatch{display:block;height:34px;border-radius:9px}
.ps-ident{display:flex;gap:16px;align-items:flex-start;flex-wrap:wrap}
.ps-iconprev{display:grid;place-items:center;flex:none;width:84px;height:84px;border-radius:22px;color:#fff;font-size:2rem;font-weight:800;box-shadow:0 14px 28px -14px rgba(0,0,0,.5)}
.ps-ident-form{flex:1;min-width:220px;display:flex;flex-direction:column;gap:10px}

/* compact charts */
.ps-ch{display:flex;flex-direction:column;gap:6px}
.ps-ch-head{display:flex;flex-wrap:wrap;align-items:baseline;justify-content:space-between;gap:4px 12px}
.ps-ch-head b{font-size:.8125rem}
.ps-ch-vals{display:flex;flex-wrap:wrap;gap:4px 12px;font-size:.75rem;font-variant-numeric:tabular-nums;color:var(--mud-palette-text-secondary)}
.ps-ch-v{display:inline-flex;align-items:center;gap:5px;white-space:nowrap}
.ps-ch-dot{display:inline-block;width:8px;height:8px;border-radius:50%}
.ps-ch-dot.s{background:var(--ps-g1)}
.ps-ch-dot.e{background:var(--ps-g2)}
.ps-ch-plot{position:relative;height:150px}
.ps-ch-plot svg{position:absolute;inset:0;width:100%;height:100%;overflow:visible}
.ps-ch-grid{stroke:var(--mud-palette-lines-default);stroke-width:1;stroke-dasharray:3 4;vector-effect:non-scaling-stroke}
.ps-ch-line{fill:none;stroke-width:2.2;stroke-linecap:round;stroke-linejoin:round;vector-effect:non-scaling-stroke}
.ps-ch-line.s{stroke:var(--ps-g1)}
.ps-ch-line.e{stroke:var(--ps-g2);stroke-width:1.8;stroke-dasharray:5 4}
.ps-ch-cols{position:absolute;inset:0;display:grid;grid-template-columns:repeat(12,1fr)}
.ps-ch-col{position:relative;padding:0;border:0;background:transparent;cursor:pointer}
.ps-ch-col.sel{background:linear-gradient(180deg,transparent,color-mix(in srgb,var(--ps-g1) 10%,transparent))}
.ps-ch-col.sel::before{content:"";position:absolute;top:0;bottom:0;left:50%;width:1px;background:color-mix(in srgb,var(--ps-g1) 45%,transparent)}
.ps-ch-pt{position:absolute;left:50%;width:9px;height:9px;margin:-4.5px 0 0 -4.5px;border:2px solid var(--mud-palette-surface);border-radius:50%}
.ps-ch-pt.s{background:var(--ps-g1)}
.ps-ch-pt.e{background:var(--ps-g2)}
.ps-ch-axis{display:grid;grid-template-columns:repeat(12,1fr);font-size:.625rem;text-align:center;color:var(--mud-palette-text-secondary)}
.ps-ch-axis span.sel{color:var(--mud-palette-text-primary);font-weight:700}
.ps-donut-wrap{display:flex;align-items:center;gap:14px;min-width:0}
.ps-donut{position:relative;flex:none;width:96px;height:96px;border-radius:50%}
.ps-donut::after{content:"";position:absolute;inset:14px;border-radius:50%;background:var(--mud-palette-surface)}
.ps-donut>span{position:absolute;inset:0;z-index:1;display:grid;place-content:center;text-align:center;line-height:1.1}
.ps-donut b{font-size:.8125rem}
.ps-donut small{color:var(--mud-palette-text-secondary);font-size:.625rem}
.ps-legend-list{flex:1;min-width:0;margin:0;padding:0;list-style:none;display:flex;flex-direction:column;gap:5px}
.ps-legend-list li{display:flex;align-items:center;gap:8px;min-width:0;font-size:.8125rem}
.ps-legend-list i{flex:none;width:9px;height:9px;border-radius:3px}
.ps-legend-list .n{flex:1;min-width:0;overflow:hidden;white-space:nowrap;text-overflow:ellipsis}
.ps-legend-list .v{flex:none;color:var(--mud-palette-text-secondary);font-variant-numeric:tabular-nums}
@media (max-width:599.98px){.ps-ch-plot{height:118px}.ps-ch-axis span:nth-child(even){visibility:hidden}.ps-donut{width:84px;height:84px}}

/* motion: compositor-only animation, hints only where they pay off */
.ps-sheet,.ps-drawer,.ps-dd,.ps-fab{will-change:transform}
@keyframes ps-demo{from{transform:translateX(0)}to{transform:translateX(150px)}}
.ps-motion-demo{padding:10px;overflow:hidden;border-radius:var(--ps-radius);background:color-mix(in srgb,var(--mud-palette-text-primary) 5%,transparent)}
.ps-motion-demo i{display:block;width:34px;height:34px;border-radius:11px;background:linear-gradient(135deg,var(--ps-g1),var(--ps-g2));animation:ps-demo 1.4s var(--ps-ease) infinite alternate}
.ps-motion-reduced :is(.ps-sheet,.ps-drawer,.ps-dd,.ps-backdrop,.ps-wz-card,.ps-content>*,.ps-stats,.ps-dash,.ps-tablewrap,.ps-mlist,.ps-cards,.ps-rowlist){animation:ps-fade .08s linear both!important}
.ps-motion-reduced *{transition-duration:.06s!important}
.ps-motion-off *,.ps-motion-off *::before,.ps-motion-off *::after{animation:none!important;transition:none!important;scroll-behavior:auto!important}
.ps-motion-off :is(.ps-sheet,.ps-drawer,.ps-dd,.ps-fab){will-change:auto}
.ps-motion-off .ps-skel{background:color-mix(in srgb,var(--mud-palette-text-primary) 8%,transparent)}
'@
[System.IO.File]::WriteAllText($cssPath, ($css.TrimEnd() + "`r`n`r`n" + $add), $utf8)
Write-Host "  updated wwwroot\ps.css"

$jsPath = "$shared\wwwroot\app.js"
$js = [System.IO.File]::ReadAllText($jsPath)
if ($js.Contains("psSetTheme")) { Write-Host "  ok      app.js already has the theme function" }
else {
    Backup $jsPath
    $fn = @'

// motion level + remember the gradient so the next startup screen uses it
window.psSetTheme = (c1, c2, motion) => {
  const b = document.body;
  b.classList.remove('ps-motion-reduced', 'ps-motion-off');
  if (motion === 'reduced') b.classList.add('ps-motion-reduced');
  if (motion === 'off') b.classList.add('ps-motion-off');
  try { localStorage.setItem('ps-g', c1 + ',' + c2); } catch (e) {}
};
'@
    [System.IO.File]::WriteAllText($jsPath, ($js.TrimEnd() + "`r`n" + $fn), $utf8)
    Write-Host "  updated wwwroot\app.js"
}

Write-File "$maui\wwwroot\index.html" @'
<!DOCTYPE html>
<html lang="en">
<head>
    <meta charset="utf-8" />
    <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no, viewport-fit=cover" />
    <title>PrintShop</title>
    <base href="/" />
    <script>
        try {
            var g = (localStorage.getItem('ps-g') || '').split(',');
            if (g.length === 2) { var s = document.documentElement.style; s.setProperty('--g1', g[0]); s.setProperty('--g2', g[1]); }
        } catch (e) {}
    </script>
    <style>
        html,body{margin:0;height:100%;background:var(--g1,#0F766E)}
        .boot{position:fixed;inset:0;display:grid;place-items:center;align-content:center;gap:22px;color:#fff;font-family:system-ui,Roboto,sans-serif;
              background:linear-gradient(160deg,var(--g1,#0F766E) 0%,color-mix(in srgb,var(--g2,#F59E0B) 55%,#000) 100%)}
        .boot svg{width:84px;height:84px;filter:drop-shadow(0 10px 24px rgba(0,0,0,.35))}
        .boot-bar{width:120px;height:4px;overflow:hidden;border-radius:4px;background:rgba(255,255,255,.22)}
        .boot-bar i{display:block;width:40%;height:100%;border-radius:4px;background:#fff;animation:boot 1s ease-in-out infinite}
        @keyframes boot{0%{transform:translateX(-100%)}100%{transform:translateX(300%)}}
    </style>
    <link href="_content/MudBlazor/MudBlazor.min.css" rel="stylesheet" />
    <link href="_content/PrintShop.Shared/ps.css?v=9" rel="stylesheet" />
</head>
<body class="ps-native">
    <div id="app">
        <div class="boot">
            <svg viewBox="14 22 68 56" fill="#fff" aria-hidden="true"><path d="M30 34h36v-8H30zM24 38h48a6 6 0 0 1 6 6v20H66v10H30V64H18V44a6 6 0 0 1 6-6zm12 22v8h24v-8z"/></svg>
            <div class="boot-bar"><i></i></div>
        </div>
    </div>

    <div id="blazor-error-ui">
        An unhandled error has occurred.
        <a href="." class="reload">Reload</a>
        <span class="dismiss">x</span>
    </div>

    <script src="_framework/blazor.webview.js" autostart="false"></script>
    <script src="_content/MudBlazor/MudBlazor.min.js"></script>
    <script src="_content/PrintShop.Shared/app.js"></script>
</body>
</html>
'@

# installed app icon and native splash: gradient (changes after the next Android build)
Write-File "$maui\Resources\AppIcon\appicon.svg" @'
<svg xmlns="http://www.w3.org/2000/svg" width="456" height="456" viewBox="0 0 456 456"><defs><linearGradient id="g" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="#0F766E"/><stop offset="1" stop-color="#F59E0B"/></linearGradient></defs><rect width="456" height="456" fill="url(#g)"/></svg>
'@
Write-File "$maui\Resources\Splash\splash.svg" @'
<svg xmlns="http://www.w3.org/2000/svg" width="456" height="456" viewBox="0 0 456 456"><defs><linearGradient id="g" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="#0F766E"/><stop offset="1" stop-color="#0a3d3a"/></linearGradient></defs><rect width="456" height="456" fill="url(#g)"/><g transform="translate(74.4 68) scale(3.2)"><path d="M30 34h36v-8H30zM24 38h48a6 6 0 0 1 6 6v20H66v10H30V64H18V44a6 6 0 0 1 6-6zm12 22v8h24v-8z" fill="#FFFFFF"/></g></svg>
'@

Patch "$web\Components\App.razor" 'ps\.css\?v=\d+' 'ps.css?v=9' "Web page: refresh cached stylesheet" 'ps.css?v=9'

# =====================================================================
Write-Host "`n[6/6] Cleaning build output"
# =====================================================================
Get-ChildItem $root -Recurse -Directory -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -in 'bin','obj','.vs' } |
    ForEach-Object { Remove-Item $_.FullName -Recurse -Force -ErrorAction SilentlyContinue }

Write-Host ""
if ($notes.Count -gt 0) {
    Write-Host "Not applied:" -ForegroundColor Yellow
    $notes | ForEach-Object { Write-Host "  - $_" -ForegroundColor Yellow }
    Write-Host "If a MainLayout line was skipped, add it by hand: <ThemeStyle /> on the line below <style>@_themeCss</style>, and" -ForegroundColor Yellow
    Write-Host "new NavItem(`"Theme`", `"/theme`", Icons.Material.Rounded.Palette), under the Layout item in the Tools section." -ForegroundColor Yellow
}
Write-Host "Done. Backups: $backupDir" -ForegroundColor Green
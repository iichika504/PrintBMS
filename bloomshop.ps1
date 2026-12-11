param(
    [Parameter(Mandatory = $true)][string]$AppName,
    [Parameter(Mandatory = $true)][string]$Slug,
    [string]$Primary = "#BE185D",
    [string]$Secondary = "#F59E0B",
    [string]$ReleaseRepo = ""
)
$ErrorActionPreference = "Stop"
$root   = $PSScriptRoot
$shared = Join-Path $root "PrintShop.Shared"
$web    = Join-Path $root "PrintShop"
$maui   = Join-Path $root "PrintShop.Maui"
if (Get-Process devenv -ErrorAction SilentlyContinue) { throw "Close Visual Studio first." }
if ($Slug -cnotmatch '^[a-z][a-z0-9]{2,20}$') { throw "Slug must be 3-21 lowercase letters or numbers, starting with a letter (e.g. bloomco)." }
if ($Primary -notmatch '^#[0-9A-Fa-f]{6}$' -or $Secondary -notmatch '^#[0-9A-Fa-f]{6}$') { throw "Colours must look like #BE185D." }
if ($ReleaseRepo -and $ReleaseRepo -notmatch '^[\w.-]+/[\w.-]+$') { throw "ReleaseRepo must look like owner/repo." }
foreach ($f in "$maui\PrintShop.Maui.csproj", "$shared\Data\DbInit.cs", "$shared\Services\UpdateService.cs") {
    if (-not (Test-Path $f)) { throw "Missing $f - this must run inside your PrintShop solution folder." }
}
if (-not (Select-String -Path "$shared\Services\AuthService.cs" -Pattern "class AuthService" -Quiet -ErrorAction SilentlyContinue)) {
    Write-Host "Note: fix-auth.ps1 hasn't been applied on this branch. The flower app will work, but without sign-in." -ForegroundColor Yellow
}

$backupDir = Join-Path $root ("_backup\flower-" + (Get-Date -Format "yyyyMMdd-HHmmss"))
$notes = New-Object System.Collections.Generic.List[string]
$utf8 = New-Object System.Text.UTF8Encoding($false)
$appId = "com.$Slug.app"
$xmlName = [System.Security.SecurityElement]::Escape($AppName)
$csName = $AppName.Replace('\', '\\').Replace('"', '\"')
$htmlName = [System.Net.WebUtility]::HtmlEncode($AppName)
$jsonName = $AppName.Replace('\', '\\').Replace('"', '\"')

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
function PatchFile($path, $items, $label, [switch]$Quiet) {
    if (-not (Test-Path $path)) { if (-not $Quiet) { $script:notes.Add("$label (file not found)") }; return $false }
    $t = [System.IO.File]::ReadAllText($path)
    $orig = $t
    foreach ($it in $items) {
        if ($it.Done -and $t.Contains($it.Done)) { continue }
        $rx = New-Object System.Text.RegularExpressions.Regex($it.P, 'Singleline')
        $m = $rx.Match($t)
        if (-not $m.Success) { if (-not $Quiet) { $script:notes.Add("$label (text not found - nothing was changed)") }; return $false }
        $rep = $it.R.Replace('<<M>>', $m.Value).Replace('<<1>>', $m.Groups[1].Value).Replace('<<2>>', $m.Groups[2].Value)
        $t = $t.Substring(0, $m.Index) + $rep + $t.Substring($m.Index + $m.Length)
    }
    if ($t -ne $orig) { Backup $path; [System.IO.File]::WriteAllText($path, $t, $utf8); Write-Host "  patched $label" }
    else { Write-Host "  ok      $label (already done)" }
    return $true
}
function ReplaceText($path, $old, $new, $label) {
    if (-not (Test-Path $path)) { return }
    $t = [System.IO.File]::ReadAllText($path)
    if ($t.Contains($old)) { Backup $path; [System.IO.File]::WriteAllText($path, $t.Replace($old, $new), $utf8); Write-Host "  patched $label" }
}

$petals = (0, 60, 120, 180, 240, 300 | ForEach-Object { '<ellipse cx="0" cy="-74" rx="40" ry="66" transform="rotate(' + $_ + ')"/>' }) -join ''
$petalsSmall = (0, 60, 120, 180, 240, 300 | ForEach-Object { '<ellipse cx="0" cy="-48" rx="26" ry="44" transform="rotate(' + $_ + ')"/>' }) -join ''
$petalsIcon = (0, 60, 120, 180, 240, 300 | ForEach-Object { '<ellipse cx="0" cy="-19" rx="10" ry="17" transform="rotate(' + $_ + ')"/>' }) -join ''
$gradient = '<defs><linearGradient id="g" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="' + $Primary + '"/><stop offset="1" stop-color="' + $Secondary + '"/></linearGradient></defs>'

# =====================================================================
Write-Host "`n[1/6] App name, app ID and icon"
# =====================================================================
$csproj = "$maui\PrintShop.Maui.csproj"
[void](PatchFile $csproj @(
    @{ P = '<ApplicationTitle>[^<]*</ApplicationTitle>'; R = "<ApplicationTitle>$xmlName</ApplicationTitle>" },
    @{ P = '<ApplicationId>[^<]*</ApplicationId>'; R = "<ApplicationId>$appId</ApplicationId>" }) "csproj: app name and ID ($appId)")
$cs = [System.IO.File]::ReadAllText($csproj)
if ($cs -match '#0F766E') { Backup $csproj; [System.IO.File]::WriteAllText($csproj, $cs.Replace('#0F766E', $Primary), $utf8); Write-Host "  patched csproj: icon and splash colour" }

Write-File "$maui\Resources\AppIcon\appicon.svg" ('<svg xmlns="http://www.w3.org/2000/svg" width="456" height="456" viewBox="0 0 456 456">' + $gradient + '<rect width="456" height="456" fill="url(#g)"/></svg>')
Write-File "$maui\Resources\AppIcon\appiconfg.svg" ('<svg xmlns="http://www.w3.org/2000/svg" width="456" height="456" viewBox="0 0 456 456"><g transform="translate(228 228)"><g fill="#FFFFFF">' + $petals + '</g><circle r="34" fill="' + $Secondary + '"/></g></svg>')
Write-File "$maui\Resources\Splash\splash.svg" ('<svg xmlns="http://www.w3.org/2000/svg" width="456" height="456" viewBox="0 0 456 456">' + $gradient + '<rect width="456" height="456" fill="url(#g)"/><g transform="translate(228 228) scale(.8)"><g fill="#FFFFFF">' + $petals + '</g><circle r="34" fill="' + $Secondary + '"/></g></svg>')

# =====================================================================
Write-Host "`n[2/6] Colours, name and web identity"
# =====================================================================
$sp = "$shared\Services\SettingsService.cs"
[void](PatchFile $sp @(
    @{ P = '(public string BusinessName \{ get; set; \} = )"[^"]*";'; R = '<<1>>"' + $csName + '";' },
    @{ P = '(public string Primary \{ get; set; \} = )"#[0-9A-Fa-f]{6}";'; R = '<<1>>"' + $Primary + '";' },
    @{ P = '(public string Secondary \{ get; set; \} = )"#[0-9A-Fa-f]{6}";'; R = '<<1>>"' + $Secondary + '";' }) "Default business name and colours")

$te = "$shared\Services\ThemeExtras.cs"
if (Test-Path $te) {
    $x = [System.IO.File]::ReadAllText($te)
    $x = $x.Replace('"Teal and gold", "#0F766E"', '"Rose and gold", "#BE185D"').Replace('"#0F766E"', '"' + $Primary + '"')
    Backup $te; [System.IO.File]::WriteAllText($te, $x, $utf8); Write-Host "  patched theme defaults"
}

foreach ($f in "$maui\wwwroot\index.html", "$web\Components\App.razor", "$web\wwwroot\manifest.webmanifest", "$maui\Platforms\Android\Resources\values\colors.xml") {
    ReplaceText $f '#0F766E' $Primary ("colour in " + (Split-Path $f -Leaf))
}
ReplaceText "$maui\wwwroot\index.html" '#F59E0B' $Secondary "boot-screen second colour"
[void](PatchFile "$maui\wwwroot\index.html" @(
    @{ P = '<title>[^<]*</title>'; R = "<title>$htmlName</title>" },
    @{ P = '<svg viewBox="14 22 68 56"[^>]*>.*?</svg>'; R = '<svg viewBox="-100 -100 200 200" fill="#fff" aria-hidden="true"><g>' + $petalsSmall + '</g><circle r="22" fill="' + $Secondary + '"/></svg>' }) "Boot screen: name and flower" -Quiet)

Write-File "$web\wwwroot\icon.svg" ('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 96 96">' + $gradient + '<rect width="96" height="96" rx="22" fill="url(#g)"/><g transform="translate(48 48)"><g fill="#fff" transform="scale(1.45)">' + $petalsIcon + '</g><circle r="9" fill="' + $Secondary + '"/></g></svg>')
Write-File "$web\wwwroot\manifest.webmanifest" ('{' + "`r`n" + '  "name": "' + $jsonName + '",' + "`r`n" + '  "short_name": "' + $jsonName + '",' + "`r`n" + '  "start_url": "/",' + "`r`n" + '  "display": "standalone",' + "`r`n" + '  "background_color": "#0b1115",' + "`r`n" + '  "theme_color": "' + $Primary + '",' + "`r`n" + '  "icons": [{ "src": "icon.svg", "sizes": "any", "type": "image/svg+xml", "purpose": "any" }]' + "`r`n" + '}')

$ml = "$shared\Components\Layout\MainLayout.razor"
ReplaceText $ml 'Icons.Material.Rounded.Print' 'Icons.Material.Rounded.LocalFlorist' "MainLayout: flower logo"
ReplaceText $ml 'Print shop manager' 'Flower shop manager' "MainLayout: tagline"

$flowerMark = '<g transform="translate(48 48)"><g fill="#fff">' + $petalsIcon + '</g><circle r="8" fill="' + $Secondary + '"/></g>'
$iconOk = PatchFile "$shared\Components\Shared\AppIcon.razor" @(
    @{ P = '<path d="M30 34h36v-8H30z[^"]*"[^>]*>'; R = $flowerMark; Done = 'rotate(60)' },
    @{ P = 'viewBox="[^"]*"'; R = 'viewBox="0 0 96 96"' }) "AppIcon: flower logo" -Quiet
if (-not $iconOk) { $notes.Add("AppIcon.razor still draws a printer (the file differs from what I expected). Send it to me and I will swap the drawing.") }

[void](PatchFile "$shared\Components\Pages\ThemePage.razor" @(@{ P = '>Printer</button>'; R = '>Flower</button>' }) "Theme page: icon style label" -Quiet)

$idf = "$maui\Platforms\Android\AppIdentity.cs"
$flowerDraw = @'
using var center = new Android.Graphics.Paint(Android.Graphics.PaintFlags.AntiAlias);
            center.SetShader(new Android.Graphics.LinearGradient(0f, 0f, size, size, a, b, Android.Graphics.Shader.TileMode.Clamp!));
            for (var i = 0; i < 6; i++)
            {
                var angle = i * Math.PI / 3.0;
                canvas.DrawCircle(96f + (float)Math.Cos(angle) * 36f, 96f + (float)Math.Sin(angle) * 36f, 26f, fg);
            }
            canvas.DrawCircle(96f, 96f, 22f, fg);
            canvas.DrawCircle(96f, 96f, 14f, center);
'@
[void](PatchFile $idf @(@{ P = 'canvas\.DrawRoundRect\(new Android\.Graphics\.RectF\(62f, 36f, 130f, 84f\).*?canvas\.DrawCircle\(140f, 90f, 5f, cut\);[^\r\n]*'; R = $flowerDraw; Done = 'angle = i * Math.PI' }) "Home-screen shortcut icon: flower" -Quiet)

# =====================================================================
Write-Host "`n[3/6] Starting lists and price list for a flower shop"
# =====================================================================
Write-File "$shared\Data\FlowerSeed.cs" @'
using Microsoft.EntityFrameworkCore;
using PrintShop.Data.Entities;

namespace PrintShop.Data;

/// <summary>Starting dropdown lists and a sample price list for a flower shop. Everything can be edited in Settings and Price List.</summary>
public static class FlowerSeed
{
    public static async Task SeedLookupsAsync(AppDbContext db)
    {
        if (await db.LookupItems.AnyAsync()) return;

        var lookups = new Dictionary<string, string[]>
        {
            [LookupGroups.Seller] = ["OWNER", "STAFF"],
            [LookupGroups.PaymentMode] = ["CASH", "GCASH", "BANK TRANSFER"],
            [LookupGroups.ProductType] = ["BOUQUET", "ARRANGEMENT", "GIFT BOX", "PLANT", "ADD-ON"],
            [LookupGroups.ExpenseType] =
            [
                "Fresh Flowers", "Foliage & Fillers", "Wrapping & Packaging", "Vases & Containers", "Delivery Fee",
                "Utilities", "Labor", "Tools", "Rent", "Marketing", "Miscellaneous"
            ],
            [LookupGroups.MaterialCategory] = ["FRESH FLOWERS", "FOLIAGE & FILLERS", "WRAPPERS", "RIBBONS", "FLORAL FOAM & TOOLS", "VASES & BASKETS", "CARDS & ADD-ONS"],
            [LookupGroups.MaterialType] = ["STEM", "BUNCH", "ROLL", "PACK", "PIECE", "SET"],
            [LookupGroups.PaperSize] = ["MINI", "SMALL", "MEDIUM", "LARGE", "XL", "STANDARD"],
            [LookupGroups.PurchasedFrom] = ["FLOWER MARKET", "SUPPLIER", "SHOPEE", "LAZADA", "TIKTOK SHOP", "LOCAL STORE"],
            [LookupGroups.ServiceCategory] = ["BOUQUETS", "ARRANGEMENTS", "GIFT BOXES", "WEDDING", "FUNERAL & SYMPATHY", "ADD-ONS"],
        };

        foreach (var (group, values) in lookups)
            for (var i = 0; i < values.Length; i++)
                db.LookupItems.Add(new LookupItem { GroupName = group, Value = values[i], SortOrder = i });

        await db.SaveChangesAsync();
    }

    public static async Task SeedPricesAsync(AppDbContext db)
    {
        if (await db.ServicePrices.AnyAsync()) return;

        var order = 0;
        void Add(string category, string name, string? size, string? pieces, decimal price) =>
            db.ServicePrices.Add(new ServicePrice { Category = category, Name = name, Size = size, Pieces = pieces, Price = price, SortOrder = order++ });

        Add("BOUQUETS", "Classic Rose Bouquet", "SMALL", "6 stems", 450);
        Add("BOUQUETS", "Classic Rose Bouquet", "MEDIUM", "12 stems", 850);
        Add("BOUQUETS", "Classic Rose Bouquet", "LARGE", "24 stems", 1600);
        Add("BOUQUETS", "Sunflower Bouquet", "SMALL", "5 stems", 500);
        Add("BOUQUETS", "Tulip Bouquet", "MEDIUM", "10 stems", 1100);
        Add("BOUQUETS", "Mixed Seasonal Bouquet", "MEDIUM", null, 750);
        Add("BOUQUETS", "Baby's Breath Bouquet", "SMALL", null, 380);
        Add("ARRANGEMENTS", "Vase Arrangement", "SMALL", null, 900);
        Add("ARRANGEMENTS", "Vase Arrangement", "MEDIUM", null, 1500);
        Add("ARRANGEMENTS", "Basket Arrangement", "LARGE", null, 2400);
        Add("GIFT BOXES", "Flower Box", "SMALL", null, 1200);
        Add("GIFT BOXES", "Flower Box", "MEDIUM", null, 1900);
        Add("WEDDING", "Bridal Bouquet", "STANDARD", null, 2500);
        Add("WEDDING", "Boutonniere", "MINI", null, 150);
        Add("WEDDING", "Corsage", "MINI", null, 250);
        Add("FUNERAL & SYMPATHY", "Standing Wreath", "XL", null, 3500);
        Add("FUNERAL & SYMPATHY", "Sympathy Spray", "LARGE", null, 2800);
        Add("ADD-ONS", "Greeting Card", null, null, 50);
        Add("ADD-ONS", "Ribbon Upgrade", null, null, 80);
        Add("ADD-ONS", "Delivery (nearby)", null, null, 100);
        Add("ADD-ONS", "Chocolates", null, null, 250);
        Add("ADD-ONS", "Balloon", null, null, 120);

        await db.SaveChangesAsync();
    }
}
'@

Write-File "$shared\Data\DbInit.cs" @'
using Microsoft.EntityFrameworkCore;
using PrintShop.Data.Entities;

namespace PrintShop.Data;

public static class DbInit
{
    /// <summary>Creates or upgrades the database. After the first successful run the seed checks are skipped.</summary>
    public static async Task RunAsync(IDbContextFactory<AppDbContext> factory, bool demo)
    {
        await using var db = await factory.CreateDbContextAsync();
        await db.Database.MigrateAsync();

        var latest = db.Database.GetMigrations().LastOrDefault() ?? "none";
        var stamp = "v1:flower:" + latest;
        var marker = await db.AppSettings.FirstOrDefaultAsync(a => a.Key == "db-ready");
        if (marker?.Value == stamp) return;

        await FlowerSeed.SeedLookupsAsync(db);      // first, so the printing defaults are never added
        await DbSeeder.SeedAsync(db, false);
        await FlowerSeed.SeedPricesAsync(db);

        if (marker is null) db.AppSettings.Add(new AppSetting { Key = "db-ready", Value = stamp });
        else marker.Value = stamp;
        await db.SaveChangesAsync();
    }
}
'@

$flowerOps = @'
DefaultOps =
        ["Water & flower food", "Cold storage / electricity", "Wrapping & ribbon wastage", "Delivery", "Arrangement tools", "Other"];
'@
[void](PatchFile "$shared\Components\Pages\CostingEditor.razor" @(@{ P = 'DefaultOps =\s*\[.*?\];'; R = $flowerOps.TrimEnd(); Done = 'Water & flower food' }) "Costing: flower operation items" -Quiet)

foreach ($f in "$web\appsettings.json", "$web\appsettings.Development.json") {
    if (Test-Path $f) {
        $j = [System.IO.File]::ReadAllText($f)
        $n = [regex]::Replace($j, '("Demo"\s*:\s*)true', '${1}false')
        if ($n -ne $j) { Backup $f; [System.IO.File]::WriteAllText($f, $n, $utf8); Write-Host ("  patched " + (Split-Path $f -Leaf) + ": no printing demo data") }
    }
}

# =====================================================================
Write-Host "`n[4/6] Updates: this app only looks for its own APKs"
# =====================================================================
$us = "$shared\Services\UpdateService.cs"
$items = @()
if ($ReleaseRepo) {
    $o, $r = $ReleaseRepo.Split('/')
    $items += @{ P = '(public const string Owner = )"[^"]*";'; R = '<<1>>"' + $o + '";' }
    $items += @{ P = '(public const string Repo = )"[^"]*";'; R = '<<1>>"' + $r + '";' }
}
$items += @{ P = '(public const string Repo = "[^"]*";)'; R = '<<M>>' + "`r`n    " + 'public const string ApkPrefix = "' + $Slug + '-";'; Done = 'ApkPrefix' }
$items += @{ P = 'if \(!n\.EndsWith\("\.apk", StringComparison\.OrdinalIgnoreCase\)\) continue;'
             R = '<<M>>' + "`r`n                    " + 'if (ApkPrefix.Length > 0 && !n.StartsWith(ApkPrefix, StringComparison.OrdinalIgnoreCase)) continue;'; Done = 'n.StartsWith(ApkPrefix' }
$items += @{ P = '"PrintShop " \+ info\.Version'; R = '"' + $csName + ' " + info.Version'; Done = ('"' + $csName + ' " + info.Version') }
[void](PatchFile $us $items "UpdateService: repo, APK filter and notification title")

$rel = "$root\release.ps1"
if (Test-Path $rel) {
    $x = [System.IO.File]::ReadAllText($rel)
    $y = $x.Replace('PrintShop-$Version', $Slug + '-$Version').Replace('"v$Version"', '"' + $Slug + '-v$Version"').Replace('"PrintShop $Version"', '"' + $csName + ' $Version"')
    if ($ReleaseRepo) { $y = [regex]::Replace($y, '\$repo\s*=\s*"[^"]*"', '$repo = "' + $ReleaseRepo + '"') }
    if ($y -ne $x) { Backup $rel; [System.IO.File]::WriteAllText($rel, $y, $utf8); Write-Host "  patched release.ps1: APK name, tag and repo" }
}

# =====================================================================
Write-Host "`n[5/6] Cache bump and cleanup"
# =====================================================================
foreach ($p in "$web\Components\App.razor", "$maui\wwwroot\index.html") {
    if (Test-Path $p) {
        $tx = [System.IO.File]::ReadAllText($p)
        $nx = [regex]::Replace($tx, 'ps\.css\?v=\d+', 'ps.css?v=13')
        if ($nx -ne $tx) { Backup $p; [System.IO.File]::WriteAllText($p, $nx, $utf8) }
    }
}
Get-ChildItem $root -Recurse -Directory -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -in 'bin','obj','.vs' } |
    ForEach-Object { Remove-Item $_.FullName -Recurse -Force -ErrorAction SilentlyContinue }

Write-Host "`n[6/6] Done" -ForegroundColor Green
Write-Host "  App name: $AppName   App ID: $appId   APK files: $Slug-<version>.apk"
if ($notes.Count -gt 0) { Write-Host "Notes:" -ForegroundColor Yellow; $notes | ForEach-Object { Write-Host "  - $_" -ForegroundColor Yellow } }
Write-Host "Backups: $backupDir"
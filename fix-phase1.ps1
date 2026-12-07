$ErrorActionPreference = "Stop"
$root   = $PSScriptRoot
$shared = Join-Path $root "PrintShop.Shared"
$web    = Join-Path $root "PrintShop"
$maui   = Join-Path $root "PrintShop.Maui"
foreach ($d in $shared, $web, $maui) { if (-not (Test-Path $d)) { throw "Folder not found: $d (put this script next to PrintShop.sln)" } }
foreach ($f in "$shared\Services\ReportEngine.cs", "$shared\Components\Layout\MainLayout.razor", "$shared\Components\Pages\Reports.razor") {
    if (-not (Test-Path $f)) { throw "Missing $f - the ux3 update must be applied first." }
}
if (Get-Process devenv -ErrorAction SilentlyContinue) { throw "Close Visual Studio first." }

$backupDir = Join-Path $root ("_backup\phase1-" + (Get-Date -Format "yyyyMMdd-HHmmss"))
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
    if (-not $rx.IsMatch($t)) { $script:notes.Add("$label (text not found - file was edited; send it to me)"); return }
    Backup $path
    [System.IO.File]::WriteAllText($path, $rx.Replace($t, $replacement, 1), $utf8)
    Write-Host "  patched $label"
}

Write-Host "`n[1/6] Report layout (no more overlapping text)"
Write-File "$shared\Services\ReportHtml.cs" @'
using System.Globalization;
using System.Net;
using System.Text;
using System.Text.RegularExpressions;
using PrintShop.Data.Entities;

namespace PrintShop.Services;

/// <summary>Builds the printable report page. Layout rules: everything wraps, nothing is fixed-width, bars instead of a scaled chart.</summary>
public static class ReportHtml
{
    private static readonly CultureInfo Inv = CultureInfo.InvariantCulture;
    private static string F(FormattableString s) => s.ToString(Inv);

    private const string Css =
        "*{box-sizing:border-box;-webkit-print-color-adjust:exact;print-color-adjust:exact}" +
        "body{margin:0;background:#eef1f4;color:#111827;font-family:'Segoe UI',Roboto,Arial,sans-serif;font-size:14px;line-height:1.5;-webkit-text-size-adjust:100%}" +
        ".page{max-width:900px;margin:0 auto;padding:28px;background:#fff}" +
        "header{border-bottom:3px solid #ACCENT;padding-bottom:14px;margin-bottom:18px}" +
        ".brand{color:#ACCENT;font-weight:700;letter-spacing:.08em;text-transform:uppercase;font-size:12px;overflow-wrap:anywhere}" +
        "h1{margin:4px 0;font-size:26px;line-height:1.2;overflow-wrap:anywhere}" +
        "h2{margin:26px 0 10px;font-size:16px;line-height:1.3;color:#ACCENT;border-bottom:1px solid #e5e7eb;padding-bottom:6px;break-after:avoid}" +
        ".sub{margin:0;color:#4b5563;overflow-wrap:anywhere}.meta{margin:6px 0 0;color:#6b7280;font-size:12px;overflow-wrap:anywhere}" +
        ".kpis{display:grid;grid-template-columns:repeat(auto-fit,minmax(170px,1fr));gap:10px}" +
        ".kpi{min-width:0;border:1px solid #e5e7eb;border-radius:10px;padding:10px 12px;break-inside:avoid}" +
        ".kpi span{display:block;color:#6b7280;font-size:12px;line-height:1.3}" +
        ".kpi b{display:block;margin-top:2px;font-size:17px;line-height:1.25;overflow-wrap:anywhere}" +
        ".tw{overflow-x:auto}" +
        "table{width:100%;border-collapse:collapse;margin-top:6px}" +
        "th,td{padding:7px 8px;text-align:left;vertical-align:top;border-bottom:1px solid #eef0f3;overflow-wrap:anywhere}" +
        "th{font-size:11px;text-transform:uppercase;letter-spacing:.04em;color:#6b7280;background:#f8fafc;white-space:nowrap}" +
        "td.r,th.r{text-align:right;white-space:nowrap}tr{break-inside:avoid}" +
        "tfoot td{font-weight:700;border-top:2px solid #d1d5db;border-bottom:0}" +
        ".neg{color:#dc2626}.pos{color:#16a34a}" +
        ".bars{margin-top:6px}" +
        ".bar{display:grid;grid-template-columns:78px minmax(0,1fr);gap:8px;align-items:center;padding:5px 0;border-bottom:1px solid #f1f3f5;break-inside:avoid}" +
        ".bar>span{font-size:12px;color:#4b5563;white-space:nowrap}" +
        ".tracks{display:flex;flex-direction:column;gap:3px;min-width:0}" +
        ".track{display:flex;align-items:center;gap:6px;min-width:0}" +
        ".fill{display:block;flex:none;height:9px;min-width:2px;border-radius:5px}" +
        ".val{font-style:normal;font-size:11px;color:#374151;white-space:nowrap}" +
        ".legend{margin:8px 0 0;font-size:12px;color:#6b7280}" +
        ".legend i{display:inline-block;width:10px;height:10px;margin:0 4px 0 10px;border-radius:2px;vertical-align:middle}" +
        ".notes{margin-top:22px;padding:12px;border-radius:10px;background:#f8fafc;overflow-wrap:anywhere}" +
        "footer{margin-top:28px;color:#9ca3af;font-size:11px;text-align:center}" +
        "@media print{body{background:#fff}.page{padding:0;max-width:none}.kpis{grid-template-columns:repeat(3,1fr)}}" +
        "@media (max-width:560px){.page{padding:16px}h1{font-size:22px}}";

    public static string Build(ReportData d, ReportOptions o, string currency, string business, string accent)
    {
        if (!Regex.IsMatch(accent ?? "", "^#[0-9A-Fa-f]{6}$")) accent = "#0F766E";
        var color = accent.TrimStart('#');

        string M(decimal v) => (v < 0 ? "-" : "") + currency + Math.Abs(v).ToString("N2", Inv);
        string E(string? s) => WebUtility.HtmlEncode(s ?? "");

        var sb = new StringBuilder();
        sb.Append("<!DOCTYPE html><html lang='en'><head><meta charset='utf-8'/>");
        sb.Append("<meta name='viewport' content='width=device-width,initial-scale=1'/><title>").Append(E(o.Title)).Append("</title>");
        sb.Append("<style>").Append(Css.Replace("#ACCENT", accent)).Append("</style></head><body><div class='page'>");

        sb.Append("<header><div class='brand'>").Append(E(business)).Append("</div><h1>").Append(E(o.Title)).Append("</h1>");
        if (!string.IsNullOrWhiteSpace(o.Subtitle)) sb.Append("<p class='sub'>").Append(E(o.Subtitle)).Append("</p>");
        sb.Append("<p class='meta'>").Append(E(ReportEngine.PeriodText(d)));
        sb.Append(" &middot; Generated ").Append(E(DateTime.Now.ToString("MMM d, yyyy h:mm tt", Inv)));
        if (!string.IsNullOrWhiteSpace(o.PreparedBy)) sb.Append(" &middot; Prepared by ").Append(E(o.PreparedBy));
        sb.Append("</p></header>");

        void Kpi(string label, string value, string cls = "")
            => sb.Append("<div class='kpi'><span>").Append(E(label)).Append("</span><b class='").Append(cls).Append("'>").Append(E(value)).Append("</b></div>");

        void Table(string title, string[] heads, IEnumerable<string[]> rows, params int[] right)
        {
            sb.Append("<h2>").Append(E(title)).Append("</h2><div class='tw'><table><thead><tr>");
            for (var i = 0; i < heads.Length; i++) sb.Append(right.Contains(i) ? "<th class='r'>" : "<th>").Append(E(heads[i])).Append("</th>");
            sb.Append("</tr></thead><tbody>");
            foreach (var row in rows)
            {
                sb.Append("<tr>");
                for (var i = 0; i < row.Length; i++) sb.Append(right.Contains(i) ? "<td class='r'>" : "<td>").Append(E(row[i])).Append("</td>");
                sb.Append("</tr>");
            }
            sb.Append("</tbody></table></div>");
        }

        void Breakdown(string title, List<(string Label, decimal Value)> items)
        {
            if (items.Count == 0) return;
            var total = items.Sum(x => x.Value);
            Table(title, new[] { "Name", "Amount", "Share" },
                items.Select(x => new[] { x.Label, M(x.Value), total > 0 ? (x.Value / total * 100m).ToString("0.#", Inv) + "%" : "-" }), 1, 2);
        }

        if (o.Summary)
        {
            sb.Append("<h2>Summary</h2><div class='kpis'>");
            Kpi("Sales", M(d.SalesTotal));
            Kpi("Collected", M(d.Collected));
            Kpi("Still unpaid (this period)", M(d.PeriodUnpaid));
            Kpi("Expenses", M(d.ExpensesTotal));
            Kpi(d.Profit >= 0 ? "Profit" : "Loss", M(Math.Abs(d.Profit)), d.Profit >= 0 ? "pos" : "neg");
            Kpi("Orders", d.Sales.Count.ToString(Inv));
            Kpi("Average order", M(d.Sales.Count == 0 ? 0m : d.SalesTotal / d.Sales.Count));
            sb.Append("</div>");
        }

        if (o.Chart && d.Monthly.Count > 0)
        {
            var shown = d.Monthly.Count > 36 ? d.Monthly.Skip(d.Monthly.Count - 36).ToList() : d.Monthly;
            var max = shown.Max(r => Math.Max(r.Sales, r.Expenses));
            if (max > 0)
            {
                sb.Append("<h2>Sales vs expenses by month</h2><div class='bars'>");
                foreach (var r in shown)
                {
                    var ws = Math.Max(0.5, (double)(r.Sales / max) * 68.0);
                    var we = Math.Max(0.5, (double)(r.Expenses / max) * 68.0);
                    sb.Append("<div class='bar'><span>").Append(E(r.Month.ToString("MMM yyyy", Inv))).Append("</span><div class='tracks'>");
                    sb.Append(F($"<div class='track'><i class='fill' style='width:{ws:0.##}%;background:#{color}'></i><em class='val'>")).Append(E(M(r.Sales))).Append("</em></div>");
                    sb.Append(F($"<div class='track'><i class='fill' style='width:{we:0.##}%;background:#F59E0B'></i><em class='val'>")).Append(E(M(r.Expenses))).Append("</em></div>");
                    sb.Append("</div></div>");
                }
                sb.Append("</div><p class='legend'><i style='background:#").Append(color).Append("'></i>Sales<i style='background:#F59E0B'></i>Expenses</p>");
            }
        }

        if (o.Monthly && d.Monthly.Count > 0)
        {
            sb.Append("<h2>Monthly summary</h2><div class='tw'><table><thead><tr><th>Month</th><th class='r'>Sales</th><th class='r'>Expenses</th><th class='r'>Profit / Loss</th></tr></thead><tbody>");
            foreach (var m in d.Monthly)
            {
                sb.Append("<tr><td>").Append(E(m.Month.ToString("MMMM yyyy", Inv))).Append("</td><td class='r'>").Append(E(M(m.Sales)));
                sb.Append("</td><td class='r'>").Append(E(M(m.Expenses))).Append("</td><td class='r ").Append(m.Net >= 0 ? "pos" : "neg").Append("'>").Append(E(M(m.Net))).Append("</td></tr>");
            }
            sb.Append("</tbody><tfoot><tr><td>Total</td><td class='r'>").Append(E(M(d.SalesTotal))).Append("</td><td class='r'>").Append(E(M(d.ExpensesTotal)));
            sb.Append("</td><td class='r ").Append(d.Profit >= 0 ? "pos" : "neg").Append("'>").Append(E(M(d.Profit))).Append("</td></tr></tfoot></table></div>");
        }

        if (o.PaymentModes) Breakdown("Sales by payment mode", d.ByMode);
        if (o.Sellers) Breakdown("Sales by seller", d.BySeller);
        if (o.ProductTypes) Breakdown("Sales by product type", d.ByType);
        if (o.TopServices) Breakdown("Top services", d.TopServices);
        if (o.TopCustomers) Breakdown("Top customers", d.TopCustomers);
        if (o.ExpenseCategories) Breakdown("Expenses by category", d.ExpByCategory);

        if (o.UnpaidOrders && d.UnpaidSales.Count > 0)
            Table("Unpaid orders (all time, " + M(d.Outstanding) + " to collect)", new[] { "Date", "Customer", "Order", "Total" },
                d.UnpaidSales.Take(200).Select(s => new[] { s.Date.ToString("MMM d, yyyy", Inv), s.CustomerName, s.OrderName, M(s.Total) }), 3);

        if (o.LowStock && d.LowStockMaterials.Count > 0)
            Table("Low and out-of-stock materials", new[] { "Material", "Remaining", "Status" },
                d.LowStockMaterials.Select(m => new[] { m.Name, m.Remaining.ToString("0.##", Inv), m.Remaining <= 0 ? "NO STOCK" : "LOW" }), 1);

        if (o.SalesList && d.Sales.Count > 0)
            Table("Sales" + (d.Sales.Count > 500 ? " (first 500)" : ""), new[] { "Date", "Customer", "Order", "Qty", "Total", "Status" },
                d.Sales.Take(500).Select(s => new[] { s.Date.ToString("MMM d, yyyy", Inv), s.CustomerName, s.OrderName, s.Quantity.ToString(Inv), M(s.Total), s.Status == PaymentStatus.Paid ? "Paid" : "Unpaid" }), 3, 4);

        if (o.ExpensesList && d.Expenses.Count > 0)
            Table("Expenses" + (d.Expenses.Count > 500 ? " (first 500)" : ""), new[] { "Date", "Item", "Type", "Qty", "Total" },
                d.Expenses.Take(500).Select(e => new[] { e.Date.ToString("MMM d, yyyy", Inv), e.Name, e.ExpenseType ?? "", e.Quantity.ToString(Inv), M(e.Total) }), 3, 4);

        if (!string.IsNullOrWhiteSpace(o.Notes))
            sb.Append("<div class='notes'><b>Notes</b><br/>").Append(E(o.Notes).Replace("\n", "<br/>")).Append("</div>");

        sb.Append("<footer>").Append(E(business)).Append(" &middot; generated with PrintShop</footer></div></body></html>");
        return sb.ToString();
    }
}
'@

# Reports page: use the new layout (one-word change)
$rp = "$shared\Components\Pages\Reports.razor"
$t = [System.IO.File]::ReadAllText($rp)
if ($t.Contains("ReportHtml.Build(")) { Write-Host "  ok      Reports page already uses the new layout" }
elseif ($t.Contains("ReportEngine.BuildHtml(")) { Backup $rp; [System.IO.File]::WriteAllText($rp, $t.Replace("ReportEngine.BuildHtml(", "ReportHtml.Build("), $utf8); Write-Host "  patched Reports page" }
else { $notes.Add("Reports page: could not find ReportEngine.BuildHtml( - send me Reports.razor") }

Write-Host "`n[2/6] More button"
$ml = "$shared\Components\Layout\MainLayout.razor"
Patch $ml '<MudIcon Icon="@\(MoreActive\?\.Icon \?\? Icons\.Material\.Rounded\.GridView\)" />' '<MudIcon Icon="@Icons.Material.Rounded.GridView" />' "More button icon" 'Icon="@Icons.Material.Rounded.GridView" />'
Patch $ml '<span>@\(MoreActive\?\.Title \?\? "More"\)</span>' '<span>More</span>' "More button label" '<span>More</span>'
Patch $ml '<a class="ps-tile" href="@item\.Href"' '<a class="@(CurrentPath.StartsWith(item.Href, StringComparison.OrdinalIgnoreCase) ? "ps-tile is-current" : "ps-tile")" href="@item.Href"' "More sheet current-page highlight" 'ps-tile is-current'

Write-Host "`n[3/6] Status bar (system default, no violet)"
Write-File "$maui\Platforms\Android\MainActivity.cs" @'
using Android.App;
using Android.Content;
using Android.Content.PM;
using Android.Content.Res;
using Android.OS;
using Android.Runtime;
using AndroidX.Core.View;

namespace PrintShop.Maui;

[Activity(Theme = "@style/Maui.SplashTheme", MainLauncher = true, LaunchMode = LaunchMode.SingleTop,
    ConfigurationChanges = ConfigChanges.ScreenSize | ConfigChanges.Orientation | ConfigChanges.UiMode |
                           ConfigChanges.ScreenLayout | ConfigChanges.SmallestScreenSize | ConfigChanges.Density)]
public class MainActivity : MauiAppCompatActivity
{
    protected override void OnCreate(Bundle? savedInstanceState)
    {
        base.OnCreate(savedInstanceState);
        UseSystemStatusBar();
    }

    public override void OnConfigurationChanged(Configuration newConfig)
    {
        base.OnConfigurationChanged(newConfig);
        UseSystemStatusBar();
    }

    protected override void OnActivityResult(int requestCode, [GeneratedEnum] Result resultCode, Intent? data)
    {
        base.OnActivityResult(requestCode, resultCode, data);
        AndroidFileSaver.OnResult(requestCode, resultCode, data);
    }

    /// <summary>No custom colour: the bar is transparent and its icons follow the phone's light/dark theme.</summary>
    private void UseSystemStatusBar()
    {
        var window = Window;
        if (window is null) return;

#pragma warning disable CA1422, CS0618
        window.SetStatusBarColor(Android.Graphics.Color.Transparent);
#pragma warning restore CA1422, CS0618

        var ui = Resources?.Configuration?.UiMode ?? 0;
        var night = (ui & UiMode.NightMask) == UiMode.NightYes;
        var controller = WindowCompat.GetInsetsController(window, window.DecorView);
        if (controller is not null) controller.AppearanceLightStatusBars = !night;
    }
}
'@
Write-File "$maui\Platforms\Android\Resources\values\colors.xml" @'
<?xml version="1.0" encoding="utf-8"?>
<resources>
	<color name="colorPrimary">#0F766E</color>
	<color name="colorPrimaryDark">#00000000</color>
	<color name="colorAccent">#0F766E</color>
</resources>
'@

Write-Host "`n[4/6] Styles"
$cssPath = "$shared\wwwroot\ps.css"
$css = [System.IO.File]::ReadAllText($cssPath)
$marker = "/* ==== PHASE1 ==== */"
$at = $css.IndexOf($marker)
if ($at -ge 0) { $css = $css.Substring(0, $at) }
Backup $cssPath
$add = @'
/* ==== PHASE1 ==== */
.ps-tile.is-current{background:color-mix(in srgb,var(--mud-palette-primary) 14%,transparent);box-shadow:inset 0 0 0 2px var(--mud-palette-primary);color:var(--mud-palette-primary)}
.ps-report-frame{background:#fff}
'@
[System.IO.File]::WriteAllText($cssPath, ($css.TrimEnd() + "`r`n`r`n" + $add), $utf8)
Write-Host "  updated wwwroot\ps.css"

Write-Host "`n[5/6] Warning noise and cache"
if (-not (Test-Path "$root\Directory.Build.props")) {
    Write-File "$root\Directory.Build.props" @'
<Project>
  <PropertyGroup>
    <NoWarn>$(NoWarn);CA1822;IDE0130;CA2012</NoWarn>
  </PropertyGroup>
</Project>
'@
} else { $notes.Add("Directory.Build.props already exists - left unchanged (add CA1822;IDE0130;CA2012 to NoWarn if you want those hidden)") }
Patch "$maui\wwwroot\index.html" 'ps\.css\?v=\d+' 'ps.css?v=8' "Android page: refresh cached stylesheet" 'ps.css?v=8'
Patch "$web\Components\App.razor" 'ps\.css\?v=\d+' 'ps.css?v=8' "Web page: refresh cached stylesheet" 'ps.css?v=8'

Write-Host "`n[6/6] Cleaning build output"
Get-ChildItem $root -Recurse -Directory -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -in 'bin','obj','.vs' } |
    ForEach-Object { Remove-Item $_.FullName -Recurse -Force -ErrorAction SilentlyContinue }

Write-Host ""
if ($notes.Count -gt 0) { Write-Host "Not applied (not fatal):" -ForegroundColor Yellow; $notes | ForEach-Object { Write-Host "  - $_" -ForegroundColor Yellow } }
Write-Host "Done. Backups: $backupDir" -ForegroundColor Green
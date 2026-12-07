# ux3-upgrade.ps1 - run from the folder that contains PrintShop.sln, with Visual Studio CLOSED
$ErrorActionPreference = "Stop"
$root   = $PSScriptRoot
$shared = Join-Path $root "PrintShop.Shared"
$web    = Join-Path $root "PrintShop"
$maui   = Join-Path $root "PrintShop.Maui"
foreach ($d in $shared, $web, $maui) { if (-not (Test-Path $d)) { throw "Folder not found: $d (put this script next to PrintShop.sln)" } }
foreach ($f in "$shared\Components\Shared\Dropdown.razor", "$shared\Components\Shared\Avatar.razor", "$shared\Services\Accents.cs", "$shared\Services\Rollups.cs", "$shared\Services\CsvExport.cs") {
    if (-not (Test-Path $f)) { throw "Missing $f - the previous update (ux2-upgrade.ps1) must be applied first." }
}
if (Get-Process devenv -ErrorAction SilentlyContinue) { throw "Close Visual Studio first, then run this again." }

$stamp = Get-Date -Format "yyyyMMdd-HHmmss"
$backupDir = Join-Path $root "_backup\ux3-$stamp"

function Write-File($path, $text) {
    $dir = Split-Path $path
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Force $dir | Out-Null }
    $verb = "wrote  "
    if (Test-Path $path) {
        $rel = $path.Substring($root.Length + 1)
        $dest = Join-Path $backupDir $rel
        New-Item -ItemType Directory -Force (Split-Path $dest) | Out-Null
        Copy-Item $path $dest -Force
        $verb = "replaced"
    }
    [System.IO.File]::WriteAllText($path, $text, (New-Object System.Text.UTF8Encoding($false)))
    Write-Host ("  " + $verb + " " + $path.Substring($root.Length + 1))
}

# =====================================================================
Write-Host "`n[1/5] New services"
# =====================================================================
Write-File "$shared\Services\JsonStore.cs" @'
using System.Text.Json;
using Microsoft.EntityFrameworkCore;
using PrintShop.Data;
using PrintShop.Data.Entities;

namespace PrintShop.Services;

/// <summary>Stores small JSON documents in the AppSettings table.</summary>
internal static class JsonStore
{
    public static async Task<T> LoadAsync<T>(IDbContextFactory<AppDbContext> factory, string key) where T : class, new()
    {
        await using var db = await factory.CreateDbContextAsync();
        var row = await db.AppSettings.AsNoTracking().FirstOrDefaultAsync(x => x.Key == key);
        if (row is null) return new T();
        try { return JsonSerializer.Deserialize<T>(row.Value) ?? new T(); }
        catch (JsonException) { return new T(); }
    }

    public static async Task SaveAsync<T>(IDbContextFactory<AppDbContext> factory, string key, T value) where T : class
    {
        var json = JsonSerializer.Serialize(value);
        await using var db = await factory.CreateDbContextAsync();
        var row = await db.AppSettings.FirstOrDefaultAsync(x => x.Key == key);
        if (row is null) db.AppSettings.Add(new AppSetting { Key = key, Value = json });
        else row.Value = json;
        await db.SaveChangesAsync();
    }
}
'@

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
}

/// <summary>How navigation looks on each screen size. One shared copy for the whole app.</summary>
public static class LayoutPrefs
{
    private const string Key = "layout-prefs";
    private static readonly string[] DesktopModes = ["sidebar", "rail", "top", "drawer"];
    private static readonly string[] TabletModes = ["sidebar", "rail", "top", "drawer", "bottom"];
    private static readonly string[] PhoneModes = ["bottom", "drawer", "top"];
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
            ShowFab = Current.ShowFab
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
        return n;
    }
}
'@

Write-File "$shared\Services\ReportEngine.cs" @'
using System.Globalization;
using System.Net;
using System.Text;
using System.Text.RegularExpressions;
using Microsoft.EntityFrameworkCore;
using MiniExcelLibs;
using PrintShop.Data;
using PrintShop.Data.Entities;

namespace PrintShop.Services;

public sealed class ReportOptions
{
    public DateTime From { get; set; } = new DateTime(DateTime.Today.Year, 1, 1);
    public DateTime To { get; set; } = DateTime.Today;
    public string Title { get; set; } = "Business Report";
    public string Subtitle { get; set; } = "";
    public string PreparedBy { get; set; } = "";
    public string Notes { get; set; } = "";
    public bool Summary { get; set; } = true;
    public bool Monthly { get; set; } = true;
    public bool Chart { get; set; } = true;
    public bool PaymentModes { get; set; } = true;
    public bool Sellers { get; set; } = true;
    public bool ProductTypes { get; set; }
    public bool TopServices { get; set; } = true;
    public bool TopCustomers { get; set; } = true;
    public bool ExpenseCategories { get; set; } = true;
    public bool UnpaidOrders { get; set; } = true;
    public bool LowStock { get; set; } = true;
    public bool SalesList { get; set; }
    public bool ExpensesList { get; set; }
}

public sealed record MonthRow(DateTime Month, decimal Sales, decimal Expenses)
{
    public decimal Net => Sales - Expenses;
}

public sealed class ReportData
{
    public DateTime From { get; init; }
    public DateTime To { get; init; }
    public List<Sale> Sales { get; init; } = new();
    public List<Expense> Expenses { get; init; } = new();
    public List<Sale> UnpaidSales { get; init; } = new();
    public List<Material> LowStockMaterials { get; init; } = new();
    public decimal SalesTotal { get; init; }
    public decimal ExpensesTotal { get; init; }
    public decimal Collected { get; init; }
    public decimal Outstanding { get; init; }
    public List<MonthRow> Monthly { get; init; } = new();
    public List<(string Label, decimal Value)> ByMode { get; init; } = new();
    public List<(string Label, decimal Value)> BySeller { get; init; } = new();
    public List<(string Label, decimal Value)> ByType { get; init; } = new();
    public List<(string Label, decimal Value)> TopServices { get; init; } = new();
    public List<(string Label, decimal Value)> TopCustomers { get; init; } = new();
    public List<(string Label, decimal Value)> ExpByCategory { get; init; } = new();
    public decimal Profit => SalesTotal - ExpensesTotal;
    public decimal PeriodUnpaid => SalesTotal - Collected;
}

public static class ReportEngine
{
    private static readonly CultureInfo Inv = CultureInfo.InvariantCulture;

    private static string F(FormattableString s) => s.ToString(Inv);

    // ------------------------------------------------------------ data
    public static async Task<ReportData> BuildAsync(IDbContextFactory<AppDbContext> factory, DateTime fromDate, DateTime toDate, decimal lowStockThreshold)
    {
        var periodStart = fromDate.Date;
        var periodLast = toDate.Date;
        if (periodLast < periodStart) (periodStart, periodLast) = (periodLast, periodStart);
        var periodEnd = periodLast.AddDays(1);
        var startCopy = periodStart;

        await using var db = await factory.CreateDbContextAsync();

        var sales = await db.Sales.AsNoTracking()
            .Where(s => s.Date >= startCopy && s.Date < periodEnd)
            .OrderBy(s => s.Date).ThenBy(s => s.Id).ToListAsync();

        var expenses = await db.Expenses.AsNoTracking()
            .Where(e => e.Date >= startCopy && e.Date < periodEnd)
            .OrderBy(e => e.Date).ThenBy(e => e.Id).ToListAsync();

        var unpaid = await db.Sales.AsNoTracking()
            .Where(s => s.Status == PaymentStatus.NotPaid).OrderBy(s => s.Date).ToListAsync();

        var materials = await db.Materials.AsNoTracking().ToListAsync();
        var low = materials.Where(m => m.GetLevel(lowStockThreshold) != StockLevel.Ok).OrderBy(m => m.Remaining).ToList();

        var months = new List<MonthRow>();
        var cursor = new DateTime(periodStart.Year, periodStart.Month, 1);
        var lastMonth = new DateTime(periodLast.Year, periodLast.Month, 1);
        while (cursor <= lastMonth && months.Count < 60)
        {
            var m = cursor;
            months.Add(new MonthRow(
                m,
                sales.Where(s => s.Date.Year == m.Year && s.Date.Month == m.Month).Sum(s => s.Total),
                expenses.Where(e => e.Date.Year == m.Year && e.Date.Month == m.Month).Sum(e => e.Total)));
            cursor = cursor.AddMonths(1);
        }

        return new ReportData
        {
            From = periodStart,
            To = periodLast,
            Sales = sales,
            Expenses = expenses,
            UnpaidSales = unpaid,
            LowStockMaterials = low,
            SalesTotal = sales.Sum(s => s.Total),
            ExpensesTotal = expenses.Sum(e => e.Total),
            Collected = sales.Where(s => s.Status == PaymentStatus.Paid).Sum(s => s.Total),
            Outstanding = unpaid.Sum(s => s.Total),
            Monthly = months,
            ByMode = Rollups.Group(sales, s => s.PaymentMode, s => s.Total, 12),
            BySeller = Rollups.Group(sales, s => s.Seller, s => s.Total, 12),
            ByType = Rollups.Group(sales, s => s.ProductType, s => s.Total, 12),
            TopServices = Rollups.Group(sales, s => s.OrderName, s => s.Total, 10),
            TopCustomers = Rollups.Group(sales.Where(s => s.CustomerName != "WALK-IN"), s => s.CustomerName, s => s.Total, 10),
            ExpByCategory = Rollups.Group(expenses, e => e.ExpenseType, e => e.Total, 12, "Uncategorized")
        };
    }

    public static string PeriodText(ReportData d) =>
        d.From.ToString("MMM d, yyyy", Inv) + " - " + d.To.ToString("MMM d, yyyy", Inv);

    // ------------------------------------------------------------ excel
    private static Dictionary<string, object> R(string item, object value) =>
        new Dictionary<string, object> { ["Item"] = item, ["Value"] = value };

    private static List<Dictionary<string, object>> Break(List<(string Label, decimal Value)> items) =>
        items.Select(x => new Dictionary<string, object> { ["Name"] = x.Label, ["Amount"] = x.Value }).ToList();

    public static byte[] BuildExcel(ReportData d, ReportOptions o, string currency)
    {
        var sheets = new Dictionary<string, object>();

        var summary = new List<Dictionary<string, object>>
        {
            R("Report", o.Title),
            R("Period", PeriodText(d)),
            R("Prepared by", o.PreparedBy ?? ""),
            R("Currency", currency),
            R("Sales", d.SalesTotal),
            R("Collected", d.Collected),
            R("Unpaid (this period)", d.PeriodUnpaid),
            R("Expenses", d.ExpensesTotal),
            R("Profit / Loss", d.Profit),
            R("Orders", d.Sales.Count),
            R("Unpaid orders (all time)", d.Outstanding)
        };
        if (!string.IsNullOrWhiteSpace(o.Notes)) summary.Add(R("Notes", o.Notes));
        sheets["Summary"] = summary;

        if (o.Monthly)
            sheets["Monthly"] = d.Monthly.Select(m => new Dictionary<string, object>
            {
                ["Month"] = m.Month.ToString("yyyy-MM", Inv),
                ["Sales"] = m.Sales,
                ["Expenses"] = m.Expenses,
                ["Profit / Loss"] = m.Net
            }).ToList();

        if (o.PaymentModes && d.ByMode.Count > 0) sheets["By payment mode"] = Break(d.ByMode);
        if (o.Sellers && d.BySeller.Count > 0) sheets["By seller"] = Break(d.BySeller);
        if (o.ProductTypes && d.ByType.Count > 0) sheets["By product type"] = Break(d.ByType);
        if (o.TopServices && d.TopServices.Count > 0) sheets["Top services"] = Break(d.TopServices);
        if (o.TopCustomers && d.TopCustomers.Count > 0) sheets["Top customers"] = Break(d.TopCustomers);
        if (o.ExpenseCategories && d.ExpByCategory.Count > 0) sheets["Expense categories"] = Break(d.ExpByCategory);

        if (o.UnpaidOrders && d.UnpaidSales.Count > 0)
            sheets["Unpaid orders"] = d.UnpaidSales.Select(s => new Dictionary<string, object>
            {
                ["Date"] = s.Date.ToString("yyyy-MM-dd", Inv),
                ["Customer"] = s.CustomerName,
                ["Order"] = s.OrderName,
                ["Total"] = s.Total
            }).ToList();

        if (o.LowStock && d.LowStockMaterials.Count > 0)
            sheets["Low stock"] = d.LowStockMaterials.Select(m => new Dictionary<string, object>
            {
                ["Material"] = m.Name,
                ["Remaining"] = m.Remaining,
                ["Initial stock"] = m.InitialStock
            }).ToList();

        if (o.SalesList && d.Sales.Count > 0)
            sheets["Sales"] = d.Sales.Select(s => new Dictionary<string, object>
            {
                ["Date"] = s.Date.ToString("yyyy-MM-dd", Inv),
                ["Customer"] = s.CustomerName,
                ["Order"] = s.OrderName,
                ["Qty"] = s.Quantity,
                ["Price"] = s.UnitPrice,
                ["Total"] = s.Total,
                ["Status"] = s.Status == PaymentStatus.Paid ? "PAID" : "UNPAID",
                ["Payment mode"] = s.PaymentMode ?? "",
                ["Seller"] = s.Seller ?? ""
            }).ToList();

        if (o.ExpensesList && d.Expenses.Count > 0)
            sheets["Expenses"] = d.Expenses.Select(e => new Dictionary<string, object>
            {
                ["Date"] = e.Date.ToString("yyyy-MM-dd", Inv),
                ["Item"] = e.Name,
                ["Type"] = e.ExpenseType ?? "",
                ["Qty"] = e.Quantity,
                ["Cost"] = e.UnitCost,
                ["Total"] = e.Total,
                ["Supplier"] = e.Supplier ?? ""
            }).ToList();

        using var ms = new MemoryStream();
        ms.SaveAs(sheets);
        return ms.ToArray();
    }

    // ------------------------------------------------------------ html
    private const string Css =
        "body{margin:0;background:#eef1f4;color:#111827;font-family:'Segoe UI',Roboto,Arial,sans-serif;font-size:14px;line-height:1.45}" +
        ".page{max-width:900px;margin:0 auto;padding:28px;background:#fff}" +
        "header{border-bottom:3px solid #ACCENT;padding-bottom:14px;margin-bottom:18px}" +
        ".brand{color:#ACCENT;font-weight:700;letter-spacing:.08em;text-transform:uppercase;font-size:12px}" +
        "h1{margin:4px 0 2px;font-size:26px}" +
        "h2{margin:24px 0 8px;font-size:16px;color:#ACCENT;border-bottom:1px solid #e5e7eb;padding-bottom:4px}" +
        ".sub{margin:0;color:#4b5563}.meta{margin:6px 0 0;color:#6b7280;font-size:12px}" +
        ".kpis{display:grid;grid-template-columns:repeat(3,1fr);gap:10px}" +
        ".kpi{border:1px solid #e5e7eb;border-radius:10px;padding:10px 12px}" +
        ".kpi span{display:block;color:#6b7280;font-size:12px}.kpi b{font-size:18px}" +
        "table{width:100%;border-collapse:collapse;margin-top:6px}" +
        "th,td{padding:6px 8px;text-align:left;border-bottom:1px solid #eef0f3}" +
        "th{font-size:11px;text-transform:uppercase;letter-spacing:.04em;color:#6b7280;background:#f8fafc}" +
        ".r{text-align:right}.neg{color:#dc2626}.pos{color:#16a34a}" +
        "tfoot td{font-weight:700;border-top:2px solid #d1d5db}" +
        ".notes{margin-top:22px;padding:12px;border-radius:10px;background:#f8fafc}" +
        "footer{margin-top:28px;color:#9ca3af;font-size:11px;text-align:center}" +
        "@media print{body{background:#fff}.page{padding:0;max-width:none}h2,table,.kpis{break-inside:avoid}}" +
        "@media (max-width:560px){.page{padding:16px}.kpis{grid-template-columns:repeat(2,1fr)}}";

    private static string ChartSvg(List<MonthRow> rows, string accent)
    {
        var max = rows.Count == 0 ? 0m : rows.Max(r => Math.Max(r.Sales, r.Expenses));
        if (max <= 0) return "";

        const int w = 760, h = 230, padX = 10, padTop = 12, padBottom = 30;
        var plotH = h - padTop - padBottom;
        var slot = (double)(w - padX * 2) / rows.Count;
        var bar = Math.Min(24.0, slot * 0.36);
        var step = rows.Count > 14 ? 2 : 1;

        var sb = new StringBuilder();
        sb.Append(F($"<svg viewBox='0 0 {w} {h}' width='100%' role='img' aria-label='Monthly sales and expenses'>"));
        sb.Append(F($"<line x1='{padX}' y1='{padTop + plotH}' x2='{w - padX}' y2='{padTop + plotH}' stroke='#d1d5db'/>"));
        for (var i = 0; i < rows.Count; i++)
        {
            var cx = padX + slot * i + slot / 2;
            var hs = (double)(rows[i].Sales / max) * plotH;
            var he = (double)(rows[i].Expenses / max) * plotH;
            var xs = cx - bar - 1;
            var xe = cx + 1;
            var ys = padTop + plotH - hs;
            var ye = padTop + plotH - he;
            sb.Append(F($"<rect x='{xs:0.##}' y='{ys:0.##}' width='{bar:0.##}' height='{hs:0.##}' rx='3' fill='{accent}'/>"));
            sb.Append(F($"<rect x='{xe:0.##}' y='{ye:0.##}' width='{bar:0.##}' height='{he:0.##}' rx='3' fill='#F59E0B'/>"));
            if (i % step == 0)
            {
                var label = rows[i].Month.ToString("MMM yy", Inv);
                var ty = h - 10;
                sb.Append(F($"<text x='{cx:0.##}' y='{ty}' font-size='10' text-anchor='middle' fill='#6b7280'>{label}</text>"));
            }
        }
        sb.Append("</svg>");
        sb.Append("<p style='font-size:12px;color:#6b7280'><span style='color:" + accent + "'>&#9632;</span> Sales &nbsp; <span style='color:#F59E0B'>&#9632;</span> Expenses</p>");
        return sb.ToString();
    }

    public static string BuildHtml(ReportData d, ReportOptions o, string currency, string business, string accent)
    {
        if (!Regex.IsMatch(accent ?? "", "^#[0-9A-Fa-f]{6}$")) accent = "#0F766E";

        string M(decimal v) => (v < 0 ? "-" : "") + currency + Math.Abs(v).ToString("N2", Inv);
        string E(string? s) => WebUtility.HtmlEncode(s ?? "");

        var sb = new StringBuilder();
        sb.Append("<!DOCTYPE html><html lang='en'><head><meta charset='utf-8'/>");
        sb.Append("<meta name='viewport' content='width=device-width,initial-scale=1'/>");
        sb.Append("<title>").Append(E(o.Title)).Append("</title><style>").Append(Css.Replace("#ACCENT", accent)).Append("</style></head><body><div class='page'>");

        sb.Append("<header><div class='brand'>").Append(E(business)).Append("</div><h1>").Append(E(o.Title)).Append("</h1>");
        if (!string.IsNullOrWhiteSpace(o.Subtitle)) sb.Append("<p class='sub'>").Append(E(o.Subtitle)).Append("</p>");
        sb.Append("<p class='meta'>").Append(E(PeriodText(d)));
        sb.Append(" &middot; Generated ").Append(E(DateTime.Now.ToString("MMM d, yyyy h:mm tt", Inv)));
        if (!string.IsNullOrWhiteSpace(o.PreparedBy)) sb.Append(" &middot; Prepared by ").Append(E(o.PreparedBy));
        sb.Append("</p></header>");

        void Kpi(string label, string value, string cls = "")
        {
            sb.Append("<div class='kpi'><span>").Append(E(label)).Append("</span><b class='").Append(cls).Append("'>").Append(E(value)).Append("</b></div>");
        }

        void Table(string title, string[] heads, IEnumerable<string[]> rows, params int[] right)
        {
            sb.Append("<h2>").Append(E(title)).Append("</h2><table><thead><tr>");
            for (var i = 0; i < heads.Length; i++)
                sb.Append(right.Contains(i) ? "<th class='r'>" : "<th>").Append(E(heads[i])).Append("</th>");
            sb.Append("</tr></thead><tbody>");
            foreach (var row in rows)
            {
                sb.Append("<tr>");
                for (var i = 0; i < row.Length; i++)
                    sb.Append(right.Contains(i) ? "<td class='r'>" : "<td>").Append(E(row[i])).Append("</td>");
                sb.Append("</tr>");
            }
            sb.Append("</tbody></table>");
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
            var avg = d.Sales.Count == 0 ? 0m : d.SalesTotal / d.Sales.Count;
            Kpi("Orders", d.Sales.Count.ToString(Inv) + "  (avg " + M(avg) + ")");
            sb.Append("</div>");
        }

        if (o.Chart && d.Monthly.Count > 0) sb.Append("<h2>Sales vs expenses</h2>").Append(ChartSvg(d.Monthly, accent));

        if (o.Monthly && d.Monthly.Count > 0)
        {
            sb.Append("<h2>Monthly summary</h2><table><thead><tr><th>Month</th><th class='r'>Sales</th><th class='r'>Expenses</th><th class='r'>Profit / Loss</th></tr></thead><tbody>");
            foreach (var m in d.Monthly)
            {
                sb.Append("<tr><td>").Append(E(m.Month.ToString("MMMM yyyy", Inv))).Append("</td><td class='r'>").Append(E(M(m.Sales)));
                sb.Append("</td><td class='r'>").Append(E(M(m.Expenses))).Append("</td><td class='r ").Append(m.Net >= 0 ? "pos" : "neg").Append("'>").Append(E(M(m.Net))).Append("</td></tr>");
            }
            sb.Append("</tbody><tfoot><tr><td>Total</td><td class='r'>").Append(E(M(d.SalesTotal))).Append("</td><td class='r'>").Append(E(M(d.ExpensesTotal)));
            sb.Append("</td><td class='r ").Append(d.Profit >= 0 ? "pos" : "neg").Append("'>").Append(E(M(d.Profit))).Append("</td></tr></tfoot></table>");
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

# =====================================================================
Write-Host "`n[2/5] New pages"
# =====================================================================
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
    });

    public void Dispose() => LayoutPrefs.Changed -= OnChanged;
}
'@

Write-File "$shared\Components\Pages\Reports.razor" @'
@page "/reports"
@using System.Globalization
@using System.Text
@inject IDbContextFactory<AppDbContext> Factory
@inject SettingsService Prefs
@inject IPlatformService Platform
@inject IJSRuntime JS
@inject ISnackbar Snackbar

<PageTitle>Reports</PageTitle>
<PageHeader Title="Reports" Subtitle="@HeaderText" />

<div class="ps-tabs ps-noprint" role="tablist">
    @foreach (var t in Tabs)
    {
        <button type="button" role="tab" class="@(_tab == t.Key ? "ps-tab is-on" : "ps-tab")" @onclick="@(() => SetTab(t.Key))">
            <MudIcon Icon="@t.Icon" Size="Size.Small" />@t.Title
        </button>
    }
</div>

@if (_tab == "overview")
{
    @if (_loading)
    {
        <PageSkeleton Cards="3" Rows="6" />
    }
    else
    {
        <div class="ps-toolbar ps-noprint">
            <PeriodPicker @bind-Year="_year" @bind-Year:after="LoadAsync" ShowMonth="false" AvailableYears="_years" />
            <span class="ps-spacer"></span>
            <MudButton Variant="Variant.Outlined" Size="Size.Small" StartIcon="@Icons.Material.Rounded.Download" OnClick="ExportSalesAsync">Sales CSV</MudButton>
            <MudButton Variant="Variant.Outlined" Size="Size.Small" StartIcon="@Icons.Material.Rounded.Download" OnClick="ExportExpensesAsync">Expenses CSV</MudButton>
            @if (!Platform.IsNative)
            {
                <MudButton Variant="Variant.Filled" Color="Color.Primary" Size="Size.Small" StartIcon="@Icons.Material.Rounded.Print" OnClick="PrintPageAsync">Print</MudButton>
            }
        </div>

        <div class="ps-stats">
            <StatCard Title="Sales" Value="@Prefs.Money(_tSales)" Hint="@OrdersHint" Icon="@Icons.Material.Rounded.Payments" Tone="primary" />
            <StatCard Title="Expenses" Value="@Prefs.Money(_tExp)" Icon="@Icons.Material.Rounded.ReceiptLong" Tone="warning" />
            <StatCard Title="@ResultTitle" Value="@Prefs.Money(_tSales - _tExp)" Hint="@MarginHint" Icon="@Icons.Material.Rounded.TrendingUp" Tone="@(_tSales >= _tExp ? "success" : "error")" />
        </div>

        <div class="ps-card ps-scroll" style="margin-top:12px">
            <div class="ps-card-head"><b>Monthly summary</b><span class="ps-cell-sub">@_year</span></div>
            <table class="ps-table">
                <thead>
                    <tr><th>Month</th><th class="num">Sales</th><th class="num">Expenses</th><th class="num">Profit / Loss</th><th class="num">Margin</th></tr>
                </thead>
                <tbody>
                    @for (var i = 0; i < 12; i++)
                    {
                        var m = i;
                        var net = _mSales[m] - _mExp[m];
                        <tr class="@(_mSales[m] == 0 && _mExp[m] == 0 ? "is-zero" : "")">
                            <td>@MonthName(m + 1)</td>
                            <td class="num">@Prefs.Money(_mSales[m])</td>
                            <td class="num">@Prefs.Money(_mExp[m])</td>
                            <td class="num @PL(net)">@Prefs.Money(net)</td>
                            <td class="num">@Margin(_mSales[m], net)</td>
                        </tr>
                    }
                </tbody>
                <tfoot>
                    <tr>
                        <td>Total</td>
                        <td class="num">@Prefs.Money(_tSales)</td>
                        <td class="num">@Prefs.Money(_tExp)</td>
                        <td class="num @PL(_tSales - _tExp)">@Prefs.Money(_tSales - _tExp)</td>
                        <td class="num">@Margin(_tSales, _tSales - _tExp)</td>
                    </tr>
                </tfoot>
            </table>
        </div>

        <div class="ps-dash">
            <BreakdownCard Class="ps-s4" Title="Sales by payment mode" Currency="@Prefs.Current.Currency" Items="_byMode" />
            <BreakdownCard Class="ps-s4" Title="Sales by seller" Currency="@Prefs.Current.Currency" Items="_bySeller" />
            <BreakdownCard Class="ps-s4" Title="Sales by product type" Currency="@Prefs.Current.Currency" Items="_byType" />
            <BreakdownCard Class="ps-s4" Title="Expenses by category" Currency="@Prefs.Current.Currency" Items="_expByCat" />
            <BreakdownCard Class="ps-s4" Title="Top 10 services" Currency="@Prefs.Current.Currency" Items="_topServices" />
            <BreakdownCard Class="ps-s4" Title="Top 10 customers" Currency="@Prefs.Current.Currency" Items="_topCustomers" />
        </div>
    }
}
else
{
    <div class="ps-builder">
        <div class="ps-stack ps-noprint">

            <div class="ps-card">
                <div class="ps-card-head"><b>Period</b></div>
                <div class="ps-chipwrap">
                    @foreach (var p in Presets)
                    {
                        <button type="button" class="@(_preset == p.Key ? "ps-chipbtn is-on" : "ps-chipbtn")" @onclick="@(() => ApplyPreset(p.Key))">@p.Title</button>
                    }
                </div>
                <MudGrid Spacing="2" Class="ps-mt">
                    <MudItem xs="6">
                        <MudDatePicker Label="From" @bind-Date="FromValue" Variant="Variant.Outlined" Margin="Margin.Dense" Editable="true" DateFormat="dd MMM yyyy" />
                    </MudItem>
                    <MudItem xs="6">
                        <MudDatePicker Label="To" @bind-Date="ToValue" Variant="Variant.Outlined" Margin="Margin.Dense" Editable="true" DateFormat="dd MMM yyyy" />
                    </MudItem>
                </MudGrid>
            </div>

            <div class="ps-card">
                <div class="ps-card-head"><b>Title and notes</b></div>
                <MudGrid Spacing="2">
                    <MudItem xs="12"><MudTextField T="string" @bind-Value="_o.Title" Label="Report title" Variant="Variant.Outlined" Margin="Margin.Dense" MaxLength="80" /></MudItem>
                    <MudItem xs="12"><MudTextField T="string" @bind-Value="_o.Subtitle" Label="Subtitle (optional)" Variant="Variant.Outlined" Margin="Margin.Dense" MaxLength="120" /></MudItem>
                    <MudItem xs="12"><MudTextField T="string" @bind-Value="_o.PreparedBy" Label="Prepared by" Variant="Variant.Outlined" Margin="Margin.Dense" MaxLength="60" /></MudItem>
                    <MudItem xs="12"><MudTextField T="string" @bind-Value="_o.Notes" Label="Notes at the end (optional)" Variant="Variant.Outlined" Margin="Margin.Dense" Lines="3" MaxLength="600" /></MudItem>
                </MudGrid>
            </div>

            <div class="ps-card">
                <div class="ps-card-head">
                    <b>What to include</b>
                    <span>
                        <button type="button" class="ps-linkbtn" @onclick="@(() => AllSections(true))">All</button>
                        <button type="button" class="ps-linkbtn" @onclick="@(() => AllSections(false))">None</button>
                    </span>
                </div>
                <div class="ps-chipwrap">
                    @foreach (var s in Secs)
                    {
                        <button type="button" class="@(s.Get(_o) ? "ps-chipbtn is-on" : "ps-chipbtn")" @onclick="@(() => Flip(s))">@s.Label</button>
                    }
                </div>
            </div>

            <div class="ps-card">
                <div class="ps-card-head"><b>Save your report</b><span class="ps-cell-sub">@(Platform.IsNative ? "Pick a folder or share it" : "Save or download")</span></div>

                <MudButton Variant="Variant.Outlined" Color="Color.Primary" FullWidth="true" StartIcon="@Icons.Material.Rounded.Refresh"
                           OnClick="GenerateAsync" Disabled="_busy">Update preview</MudButton>

                <div class="ps-cell-sub" style="margin-top:14px">Web page (print it or save as PDF)</div>
                <div class="ps-btnrow">
                    <MudButton Variant="Variant.Filled" Color="Color.Primary" StartIcon="@Icons.Material.Rounded.FolderOpen"
                               OnClick="@(() => SaveAsync(false, true))" Disabled="_busy">Save to folder</MudButton>
                    <MudButton Variant="Variant.Outlined" Color="Color.Primary" StartIcon="@Icons.Material.Rounded.Share"
                               OnClick="@(() => SaveAsync(false, false))" Disabled="_busy">@(Platform.IsNative ? "Share" : "Download")</MudButton>
                    @if (!Platform.IsNative)
                    {
                        <MudButton Variant="Variant.Outlined" StartIcon="@Icons.Material.Rounded.Print" OnClick="PrintFrameAsync" Disabled="_busy">Print</MudButton>
                    }
                </div>

                <div class="ps-cell-sub" style="margin-top:14px">Excel workbook (one sheet per section)</div>
                <div class="ps-btnrow">
                    <MudButton Variant="Variant.Filled" Color="Color.Primary" StartIcon="@Icons.Material.Rounded.FolderOpen"
                               OnClick="@(() => SaveAsync(true, true))" Disabled="_busy">Save to folder</MudButton>
                    <MudButton Variant="Variant.Outlined" Color="Color.Primary" StartIcon="@Icons.Material.Rounded.Share"
                               OnClick="@(() => SaveAsync(true, false))" Disabled="_busy">@(Platform.IsNative ? "Share" : "Download")</MudButton>
                </div>
                @if (Platform.IsNative)
                {
                    <p class="ps-help" style="margin:12px 0 0">To get a PDF: save the web page, open it in Chrome, then choose Print and Save as PDF.</p>
                }
            </div>
        </div>

        <div class="ps-card ps-preview-card">
            <div class="ps-card-head"><b>Preview</b><span class="ps-cell-sub">What you save is exactly this</span></div>
            @if (_html is null)
            {
                <div class="ps-empty-inline">Building the preview...</div>
            }
            else
            {
                <iframe id="ps-report-frame" class="ps-report-frame" srcdoc="@_html" title="Report preview"></iframe>
            }
        </div>
    </div>
}

@code {
    private sealed record Sec(string Label, Func<ReportOptions, bool> Get, Action<ReportOptions, bool> Set);

    private static readonly (string Key, string Title, string Icon)[] Tabs =
    [
        ("overview", "Overview", Icons.Material.Rounded.Assessment),
        ("build", "Build a report", Icons.Material.Rounded.Tune),
    ];

    private static readonly (string Key, string Title)[] Presets =
    [
        ("month", "This month"),
        ("lastmonth", "Last month"),
        ("year", "This year"),
        ("lastyear", "Last year"),
        ("12m", "Last 12 months"),
        ("custom", "Custom"),
    ];

    private static readonly Sec[] Secs =
    [
        new Sec("Summary", o => o.Summary, (o, v) => o.Summary = v),
        new Sec("Chart", o => o.Chart, (o, v) => o.Chart = v),
        new Sec("Monthly table", o => o.Monthly, (o, v) => o.Monthly = v),
        new Sec("Payment modes", o => o.PaymentModes, (o, v) => o.PaymentModes = v),
        new Sec("Sellers", o => o.Sellers, (o, v) => o.Sellers = v),
        new Sec("Product types", o => o.ProductTypes, (o, v) => o.ProductTypes = v),
        new Sec("Top services", o => o.TopServices, (o, v) => o.TopServices = v),
        new Sec("Top customers", o => o.TopCustomers, (o, v) => o.TopCustomers = v),
        new Sec("Expense categories", o => o.ExpenseCategories, (o, v) => o.ExpenseCategories = v),
        new Sec("Unpaid orders", o => o.UnpaidOrders, (o, v) => o.UnpaidOrders = v),
        new Sec("Low stock", o => o.LowStock, (o, v) => o.LowStock = v),
        new Sec("Sales list", o => o.SalesList, (o, v) => o.SalesList = v),
        new Sec("Expenses list", o => o.ExpensesList, (o, v) => o.ExpensesList = v),
    ];

    private string _tab = "overview";

    // overview
    private List<Sale> _sales = new();
    private List<Expense> _expenses = new();
    private List<int> _years = new();
    private int _year = DateTime.Today.Year;
    private bool _loading = true;
    private decimal _tSales, _tExp;
    private decimal[] _mSales = new decimal[12], _mExp = new decimal[12];
    private List<(string Label, decimal Value)> _byMode = new(), _bySeller = new(), _byType = new(),
        _expByCat = new(), _topServices = new(), _topCustomers = new();

    // builder
    private ReportOptions _o = new();
    private ReportData? _data;
    private string? _html;
    private string _preset = "year";
    private bool _busy;

    private DateTime? FromValue
    {
        get => _o.From;
        set { _o.From = (value ?? _o.From).Date; _preset = "custom"; }
    }

    private DateTime? ToValue
    {
        get => _o.To;
        set { _o.To = (value ?? _o.To).Date; _preset = "custom"; }
    }

    private string HeaderText => _tab == "overview" ? "Sales and expense summary " + _year : "Build and save a customised business report";
    private string OrdersHint => _sales.Count + " orders";
    private string ResultTitle => _tSales >= _tExp ? "Profit" : "Loss";
    private string MarginHint => _tSales > 0 ? Margin(_tSales, _tSales - _tExp) + " margin" : "No sales yet";

    protected override async Task OnInitializedAsync()
    {
        await Prefs.EnsureLoadedAsync();
        _o = await JsonStore.LoadAsync<ReportOptions>(Factory, "report-prefs");
        if (string.IsNullOrWhiteSpace(_o.Title)) _o.Title = "Business Report";
        if (string.IsNullOrWhiteSpace(_o.PreparedBy)) _o.PreparedBy = Prefs.Current.UserName ?? "";
        ApplyPreset("year");
        await LoadAsync();
    }

    private async Task SetTab(string key)
    {
        _tab = key;
        if (key == "build" && _html is null) await GenerateAsync();
    }

    // ------------------------------------------------------------ overview
    private async Task LoadAsync()
    {
        await using var db = await Factory.CreateDbContextAsync();

        var sd = await db.Sales.AsNoTracking().Select(s => s.Date).ToListAsync();
        var ed = await db.Expenses.AsNoTracking().Select(e => e.Date).ToListAsync();
        _years = sd.Concat(ed).Select(d => d.Year).Distinct().ToList();

        var start = new DateTime(_year, 1, 1);
        var end = start.AddYears(1);
        _sales = await db.Sales.AsNoTracking().Where(s => s.Date >= start && s.Date < end).ToListAsync();
        _expenses = await db.Expenses.AsNoTracking().Where(e => e.Date >= start && e.Date < end).ToListAsync();

        _mSales = Enumerable.Range(1, 12).Select(m => _sales.Where(x => x.Date.Month == m).Sum(x => x.Total)).ToArray();
        _mExp = Enumerable.Range(1, 12).Select(m => _expenses.Where(x => x.Date.Month == m).Sum(x => x.Total)).ToArray();
        _tSales = _mSales.Sum();
        _tExp = _mExp.Sum();

        _byMode = Rollups.Group(_sales, x => x.PaymentMode, x => x.Total);
        _bySeller = Rollups.Group(_sales, x => x.Seller, x => x.Total);
        _byType = Rollups.Group(_sales, x => x.ProductType, x => x.Total);
        _expByCat = Rollups.Group(_expenses, x => x.ExpenseType, x => x.Total, 12, "Uncategorized");
        _topServices = Rollups.Group(_sales, x => x.OrderName, x => x.Total, 10);
        _topCustomers = Rollups.Group(_sales.Where(x => x.CustomerName != "WALK-IN"), x => x.CustomerName, x => x.Total, 10);

        _loading = false;
    }

    private Task ExportSalesAsync() =>
        Platform.SaveFileAsync("sales-" + _year + ".csv", Encoding.UTF8.GetBytes(CsvExport.Sales(_sales)), "text/csv");

    private Task ExportExpensesAsync() =>
        Platform.SaveFileAsync("expenses-" + _year + ".csv", Encoding.UTF8.GetBytes(CsvExport.Expenses(_expenses)), "text/csv");

    private Task PrintPageAsync() => Platform.PrintAsync();

    private static string MonthName(int m) => CultureInfo.InvariantCulture.DateTimeFormat.GetMonthName(m);
    private static string PL(decimal d) => d > 0 ? "ps-pos" : d < 0 ? "ps-neg" : "";

    private static string Margin(decimal sales, decimal net) =>
        sales > 0 ? (net / sales * 100).ToString("0.#", CultureInfo.InvariantCulture) + "%" : "-";

    // ------------------------------------------------------------ builder
    private void ApplyPreset(string key)
    {
        _preset = key;
        var t = DateTime.Today;
        switch (key)
        {
            case "month":
                _o.From = new DateTime(t.Year, t.Month, 1);
                _o.To = t;
                break;
            case "lastmonth":
                var lastMonthStart = new DateTime(t.Year, t.Month, 1).AddMonths(-1);
                _o.From = lastMonthStart;
                _o.To = lastMonthStart.AddMonths(1).AddDays(-1);
                break;
            case "year":
                _o.From = new DateTime(t.Year, 1, 1);
                _o.To = t;
                break;
            case "lastyear":
                _o.From = new DateTime(t.Year - 1, 1, 1);
                _o.To = new DateTime(t.Year - 1, 12, 31);
                break;
            case "12m":
                _o.From = new DateTime(t.Year, t.Month, 1).AddMonths(-11);
                _o.To = t;
                break;
        }
    }

    private void Flip(Sec s) => s.Set(_o, !s.Get(_o));

    private void AllSections(bool on)
    {
        foreach (var s in Secs) s.Set(_o, on);
    }

    private async Task BuildNowAsync()
    {
        _data = await ReportEngine.BuildAsync(Factory, _o.From, _o.To, Prefs.Current.LowStockThreshold);
        _html = ReportEngine.BuildHtml(_data, _o, Prefs.Current.Currency, Prefs.Current.BusinessName, Prefs.Current.Primary);
        await JsonStore.SaveAsync(Factory, "report-prefs", _o);
    }

    private async Task GenerateAsync()
    {
        _busy = true;
        try { await BuildNowAsync(); }
        catch (Exception ex) { Snackbar.Add("Couldn't build the report: " + ex.Message, Severity.Error); }
        finally { _busy = false; }
    }

    private async Task SaveAsync(bool excel, bool toFolder)
    {
        _busy = true;
        try
        {
            await BuildNowAsync();

            var stamp = _o.From.ToString("yyyyMMdd", CultureInfo.InvariantCulture) + "-" + _o.To.ToString("yyyyMMdd", CultureInfo.InvariantCulture);
            byte[] bytes;
            string name;
            string mime;
            if (excel)
            {
                bytes = ReportEngine.BuildExcel(_data!, _o, Prefs.Current.Currency);
                name = "PrintShop-report-" + stamp + ".xlsx";
                mime = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet";
            }
            else
            {
                bytes = Encoding.UTF8.GetBytes(_html ?? "");
                name = "PrintShop-report-" + stamp + ".html";
                mime = "text/html";
            }

            if (toFolder)
            {
                if (await Platform.SaveToDeviceAsync(name, bytes, mime)) Snackbar.Add("Report saved", Severity.Success);
            }
            else
            {
                await Platform.SaveFileAsync(name, bytes, mime);
            }
        }
        catch (Exception ex)
        {
            Snackbar.Add("Couldn't save the report: " + ex.Message, Severity.Error);
        }
        finally
        {
            _busy = false;
        }
    }

    private async Task PrintFrameAsync()
    {
        try { await JS.InvokeVoidAsync("psPrintFrame", "ps-report-frame"); }
        catch (Exception ex) { Snackbar.Add("Couldn't print: " + ex.Message, Severity.Error); }
    }
}
'@

# =====================================================================
Write-Host "`n[3/5] Layout"
# =====================================================================
Write-File "$shared\Components\Layout\MainLayout.razor" @'
@inherits LayoutComponentBase
@implements IDisposable
@using System.Globalization
@inject SettingsService Prefs
@inject AlertsService Alerts
@inject UpdateService Updates
@inject IPlatformService Platform
@inject DataService BackupSvc
@inject IDbContextFactory<AppDbContext> DbFactory
@inject NavigationManager Nav
@inject IJSRuntime JS
@inject ISnackbar Snackbar

<MudThemeProvider Theme="_theme" IsDarkMode="Prefs.Current.DarkMode" />
<MudPopoverProvider />
<MudDialogProvider />
<MudSnackbarProvider />
<style>@_themeCss</style>

@if (IsWelcome)
{
    <main class="ps-welcome-host">@Body</main>
}
else
{
    <div class="@ShellClass" style="--ps-radius:@(Prefs.Current.Radius)px" data-compact="@(Prefs.Current.Compact ? "true" : "false")">

        @* ---------- sidebar / icon rail ---------- *@
        <aside class="ps-sb ps-noprint">
            <a class="ps-sb-brand" href="/">
                <AppIcon Boxed="true" Size="40" />
                <span class="ps-sb-name"><b>@Prefs.Current.BusinessName</b><small>Print shop manager</small></span>
            </a>

            <nav class="ps-sb-nav" aria-label="Main">
                @foreach (var section in Sections)
                {
                    <span class="ps-sb-label">@section.Title</span>
                    @foreach (var item in section.Items)
                    {
                        <NavLink class="ps-nl" href="@item.Href" Match="@item.Match" title="@item.Title">
                            <span class="ps-nl-ico"><MudIcon Icon="@item.Icon" Size="Size.Small" /></span>
                            <span class="ps-nl-text">@item.Title</span>
                            @if (Badge(item) > 0)
                            {
                                <span class="ps-nl-badge">@Badge(item)</span>
                            }
                        </NavLink>
                    }
                }
            </nav>

            <div class="ps-sb-today">
                <span class="ps-sb-today-label">Today</span>
                <b class="ps-sb-today-amt">@Prefs.Money(_alerts.TodaySales)</b>
                <div class="ps-sb-prog"><i style="width:@(GoalPct)%"></i></div>
                <span class="ps-sb-today-sub">@_alerts.TodayOrders order(s) &middot; goal @Prefs.Money(Prefs.Current.DailyGoal)</span>
            </div>

            <button type="button" class="ps-sb-collapse" @onclick="ToggleCollapse" title="Collapse sidebar">
                <MudIcon Icon="@(_collapsed ? Icons.Material.Rounded.ChevronRight : Icons.Material.Rounded.ChevronLeft)" Size="Size.Small" />
                <span class="ps-sb-collapse-text">Collapse</span>
            </button>
        </aside>

        <div class="ps-main">

            <header class="ps-hdr ps-noprint">
                <button type="button" class="ps-burger" @onclick="OpenDrawer" aria-label="Open menu">
                    <MudIcon Icon="@Icons.Material.Rounded.Menu" />
                </button>
                <a class="ps-hdr-brand" href="/"><AppIcon Boxed="true" Size="34" /></a>
                <div class="ps-hdr-title">
                    <b>@CurrentTitle</b>
                    <span>@DateTime.Now.ToString("ddd, MMM d")</span>
                </div>
                <span class="ps-spacer"></span>

                @* ---- quick add (computer and tablet) ---- *@
                <div class="ps-dd-wrap ps-hide-phone">
                    <button type="button" class="ps-qa" @onclick="ToggleQuickMenu">
                        <MudIcon Icon="@Icons.Material.Rounded.Add" Size="Size.Small" /><span>New</span>
                    </button>
                    <Dropdown @bind-Open="_qaOpen" Title="Quick add">
                        <div class="ps-dd-head"><b>Quick add</b></div>
                        @foreach (var q in Quick)
                        {
                            <a class="ps-dd-item" href="@q.Href" @onclick="CloseAll">
                                <MudIcon Icon="@q.Icon" Size="Size.Small" /><span>@q.Title</span>
                            </a>
                        }
                    </Dropdown>
                </div>

                @* ---- notifications ---- *@
                <div class="ps-dd-wrap">
                    <button type="button" class="ps-iconbtn" aria-label="Notifications" @onclick="ToggleBell">
                        <MudIcon Icon="@Icons.Material.Rounded.Notifications" />
                        @if (_notes.Count > 0)
                        {
                            <span class="ps-bell-dot">@(_notes.Count > 9 ? "9+" : _notes.Count.ToString())</span>
                        }
                    </button>
                    <Dropdown @bind-Open="_bellOpen" Title="Notifications">
                        <div class="ps-dd-head">
                            <b>Notifications</b>
                            <span class="ps-cell-sub">@(_notes.Count == 0 ? "All clear" : _notes.Count + " need attention")</span>
                        </div>
                        @if (_notes.Count == 0)
                        {
                            <div class="ps-dd-empty">
                                <MudIcon Icon="@Icons.Material.Rounded.CheckCircle" Color="Color.Success" />
                                <b>You're all caught up</b>
                                <span class="ps-cell-sub">No unpaid orders, stock alerts or updates right now.</span>
                            </div>
                        }
                        @foreach (var n in _notes)
                        {
                            <div class="ps-note ps-tone-@n.Tone">
                                <span class="ps-note-ico"><MudIcon Icon="@n.Icon" Size="Size.Small" /></span>
                                <div class="ps-note-body">
                                    <b>@n.Title</b>
                                    @if (!string.IsNullOrEmpty(n.Detail))
                                    {
                                        <span class="ps-cell-sub">@n.Detail</span>
                                    }
                                </div>
                                @if (n.Href is not null)
                                {
                                    <a class="ps-note-act" href="@n.Href" @onclick="CloseAll">@n.Action</a>
                                }
                                else
                                {
                                    <button type="button" class="ps-note-act" @onclick="@(() => RunNoteAsync(n))">@n.Action</button>
                                }
                            </div>
                        }
                    </Dropdown>
                </div>

                <MudIconButton Icon="@(Prefs.Current.DarkMode ? Icons.Material.Rounded.LightMode : Icons.Material.Rounded.DarkMode)"
                               OnClick="ToggleDark" aria-label="Toggle dark mode" Class="ps-hide-phone" />

                @* ---- profile ---- *@
                <div class="ps-dd-wrap">
                    <button type="button" class="ps-avatar-btn" aria-label="Profile" @onclick="ToggleProfile"><Avatar Size="34" /></button>
                    <Dropdown @bind-Open="_profOpen" Title="Profile">
                        <div class="ps-prof-head">
                            <Avatar Size="52" />
                            <div class="ps-prof-who">
                                <b>@(string.IsNullOrWhiteSpace(Prefs.Current.UserName) ? "Your profile" : Prefs.Current.UserName)</b>
                                <span class="ps-cell-sub">@Prefs.Current.UserRole &middot; @Prefs.Current.BusinessName</span>
                            </div>
                        </div>
                        <div class="ps-dd-sep"></div>
                        <a class="ps-dd-item" href="/settings?tab=profile" @onclick="CloseAll"><MudIcon Icon="@Icons.Material.Rounded.Person" Size="Size.Small" /><span>Edit profile</span></a>
                        <a class="ps-dd-item" href="/settings?tab=look" @onclick="CloseAll"><MudIcon Icon="@Icons.Material.Rounded.Palette" Size="Size.Small" /><span>Appearance &amp; font</span></a>
                        <a class="ps-dd-item" href="/layout" @onclick="CloseAll"><MudIcon Icon="@Icons.Material.Rounded.ViewQuilt" Size="Size.Small" /><span>Navigation &amp; layout</span></a>
                        <button type="button" class="ps-dd-item" @onclick="BackupNowAsync"><MudIcon Icon="@Icons.Material.Rounded.Backup" Size="Size.Small" /><span>Back up now</span></button>
                        <button type="button" class="ps-dd-item" @onclick="ToggleDarkAndClose">
                            <MudIcon Icon="@(Prefs.Current.DarkMode ? Icons.Material.Rounded.LightMode : Icons.Material.Rounded.DarkMode)" Size="Size.Small" />
                            <span>Dark mode</span><span class="ps-dd-state">@(Prefs.Current.DarkMode ? "On" : "Off")</span>
                        </button>
                        <div class="ps-dd-sep"></div>
                        <a class="ps-dd-item" href="/settings" @onclick="CloseAll"><MudIcon Icon="@Icons.Material.Rounded.Settings" Size="Size.Small" /><span>Settings</span></a>
                        <a class="ps-dd-item" href="/settings?tab=about" @onclick="CloseAll"><MudIcon Icon="@Icons.Material.Rounded.SystemUpdate" Size="Size.Small" /><span>About &amp; updates</span></a>
                    </Dropdown>
                </div>
            </header>

            @* ---------- top tabs ---------- *@
            <nav class="ps-topnav ps-noprint" aria-label="Sections">
                @foreach (var item in AllItems)
                {
                    <NavLink class="ps-tn" href="@item.Href" Match="@item.Match">
                        <MudIcon Icon="@item.Icon" Size="Size.Small" />
                        <span>@item.Title</span>
                        @if (Badge(item) > 0)
                        {
                            <span class="ps-tn-badge">@Badge(item)</span>
                        }
                    </NavLink>
                }
            </nav>

            <main class="ps-content">
                <ErrorBoundary @ref="_boundary">
                    <ChildContent>@Body</ChildContent>
                    <ErrorContent Context="ex">
                        <div class="ps-empty">
                            <MudIcon Icon="@Icons.Material.Rounded.ErrorOutline" Size="Size.Large" />
                            <b>Something went wrong on this screen</b>
                            <span class="ps-cell-sub">@ex.Message</span>
                            <MudButton Variant="Variant.Filled" Color="Color.Primary" OnClick="Recover">Try again</MudButton>
                        </div>
                    </ErrorContent>
                </ErrorBoundary>
            </main>
        </div>

        @* ---------- bottom bar ---------- *@
        <nav class="ps-bnav ps-noprint" aria-label="Primary">
            @foreach (var item in BottomItems)
            {
                <NavLink class="ps-bn" href="@item.Href" Match="@item.Match">
                    <MudIcon Icon="@item.Icon" />
                    <span>@item.Title</span>
                    @if (Badge(item) > 0)
                    {
                        <i class="ps-bn-dot"></i>
                    }
                </NavLink>
            }
            <button type="button" class="@(MoreActive is null ? "ps-bn" : "ps-bn active")" @onclick="OpenMore" aria-label="More">
                <MudIcon Icon="@(MoreActive?.Icon ?? Icons.Material.Rounded.GridView)" />
                <span>@(MoreActive?.Title ?? "More")</span>
            </button>
        </nav>

        @if (ShowFab)
        {
            <button type="button" class="ps-fab ps-noprint" @onclick="OpenQuick" aria-label="Quick add">
                <MudIcon Icon="@Icons.Material.Rounded.Add" />
            </button>
        }

        @* ---------- hamburger drawer ---------- *@
        @if (_drawerOpen)
        {
            <div class="ps-backdrop" @onclick="CloseAll"></div>
            <aside class="ps-drawer ps-noprint" role="dialog" aria-label="Navigation">
                <div class="ps-drawer-head">
                    <a class="ps-sb-brand" href="/">
                        <AppIcon Boxed="true" Size="40" />
                        <span class="ps-sb-name"><b>@Prefs.Current.BusinessName</b><small>Print shop manager</small></span>
                    </a>
                    <button type="button" class="ps-drawer-close" @onclick="CloseAll" aria-label="Close menu">
                        <MudIcon Icon="@Icons.Material.Rounded.Close" />
                    </button>
                </div>

                <nav class="ps-sb-nav" aria-label="Main">
                    @foreach (var section in Sections)
                    {
                        <span class="ps-sb-label">@section.Title</span>
                        @foreach (var item in section.Items)
                        {
                            <NavLink class="ps-nl" href="@item.Href" Match="@item.Match">
                                <span class="ps-nl-ico"><MudIcon Icon="@item.Icon" Size="Size.Small" /></span>
                                <span class="ps-nl-text">@item.Title</span>
                                @if (Badge(item) > 0)
                                {
                                    <span class="ps-nl-badge">@Badge(item)</span>
                                }
                            </NavLink>
                        }
                    }
                </nav>

                <div class="ps-sb-today">
                    <span class="ps-sb-today-label">Today</span>
                    <b class="ps-sb-today-amt">@Prefs.Money(_alerts.TodaySales)</b>
                    <div class="ps-sb-prog"><i style="width:@(GoalPct)%"></i></div>
                    <span class="ps-sb-today-sub">@_alerts.TodayOrders order(s) &middot; goal @Prefs.Money(Prefs.Current.DailyGoal)</span>
                </div>
            </aside>
        }

        <Sheet @bind-Open="_moreOpen" Title="More">
            <div class="ps-sheet-grid">
                @foreach (var item in MoreItems)
                {
                    <a class="ps-tile" href="@item.Href" @onclick="CloseAll">
                        <span class="ps-tile-ico"><MudIcon Icon="@item.Icon" /></span>
                        <span>@item.Title</span>
                    </a>
                }
            </div>
        </Sheet>

        <Sheet @bind-Open="_quickOpen" Title="Quick add">
            <div class="ps-sheet-grid">
                @foreach (var q in Quick)
                {
                    <a class="ps-tile" href="@q.Href" @onclick="CloseAll">
                        <span class="ps-tile-ico"><MudIcon Icon="@q.Icon" /></span>
                        <span>@q.Title</span>
                    </a>
                }
            </div>
        </Sheet>
    </div>
}

<div id="blazor-error-ui" data-nosnippet>
    An unhandled error has occurred.
    <a href="." class="reload">Reload</a>
    <span class="dismiss">x</span>
</div>

@code {
    private sealed record NavItem(string Title, string Href, string Icon, NavLinkMatch Match = NavLinkMatch.Prefix);
    private sealed record Section(string Title, NavItem[] Items);
    private sealed record Note(string Icon, string Tone, string Title, string Detail, string Action, string? Href, Func<Task>? Click);

    private static readonly Section[] Sections =
    [
        new Section("Overview",
        [
            new NavItem("Dashboard", "/", Icons.Material.Rounded.Dashboard, NavLinkMatch.All),
            new NavItem("Reports", "/reports", Icons.Material.Rounded.Assessment),
        ]),
        new Section("Operations",
        [
            new NavItem("Sales", "/sales", Icons.Material.Rounded.Payments),
            new NavItem("Expenses", "/expenses", Icons.Material.Rounded.ReceiptLong),
            new NavItem("Inventory", "/inventory", Icons.Material.Rounded.Inventory2),
        ]),
        new Section("Tools",
        [
            new NavItem("Price List", "/prices", Icons.Material.Rounded.Sell),
            new NavItem("Costing", "/costing", Icons.Material.Rounded.Calculate),
            new NavItem("Import", "/import", Icons.Material.Rounded.CloudUpload),
            new NavItem("Layout", "/layout", Icons.Material.Rounded.ViewQuilt),
            new NavItem("Settings", "/settings", Icons.Material.Rounded.Settings),
        ]),
    ];

    private static readonly NavItem[] BottomItems =
    [
        new NavItem("Home", "/", Icons.Material.Rounded.Dashboard, NavLinkMatch.All),
        new NavItem("Sales", "/sales", Icons.Material.Rounded.Payments),
        new NavItem("Expenses", "/expenses", Icons.Material.Rounded.ReceiptLong),
        new NavItem("Stock", "/inventory", Icons.Material.Rounded.Inventory2),
    ];

    private static readonly NavItem[] Quick =
    [
        new NavItem("New sale", "/sales?new=1", Icons.Material.Rounded.Payments),
        new NavItem("New expense", "/expenses?new=1", Icons.Material.Rounded.ReceiptLong),
        new NavItem("New material", "/inventory?new=1", Icons.Material.Rounded.Inventory2),
        new NavItem("New costing", "/costing/0", Icons.Material.Rounded.Calculate),
    ];

    // the quick-add button is only shown on these pages (never in Settings, Import, Layout or the setup wizard)
    private static readonly string[] FabPaths = ["/", "/sales", "/expenses", "/inventory", "/prices", "/reports", "/costing"];

    private static IEnumerable<NavItem> AllItems => Sections.SelectMany(s => s.Items);
    private static NavItem[] MoreItems =>
        AllItems.Where(i => i.Href is not ("/" or "/sales" or "/expenses" or "/inventory")).ToArray();

    private MudTheme _theme = new();
    private MarkupString _themeCss;
    private AlertSummary _alerts = new(0, 0, 0, 0, 0, 0);
    private List<Note> _notes = new();
    private ErrorBoundary? _boundary;
    private bool _collapsed, _moreOpen, _quickOpen, _qaOpen, _bellOpen, _profOpen, _drawerOpen;

    private string CurrentPath => "/" + Nav.ToBaseRelativePath(Nav.Uri).Split('?', '#')[0].Trim('/');
    private bool IsWelcome => CurrentPath.StartsWith("/welcome", StringComparison.OrdinalIgnoreCase);
    private bool ShowFab => LayoutPrefs.Current.ShowFab && FabPaths.Contains(CurrentPath, StringComparer.OrdinalIgnoreCase);

    private string ShellClass
    {
        get
        {
            var n = LayoutPrefs.Current;
            var c = "ps-shell nd-" + n.Desktop + " nt-" + n.Tablet + " np-" + n.Phone;
            if (_collapsed) c += " is-collapsed";
            if (ShowFab) c += " fab-on";
            return c;
        }
    }

    private int GoalPct
    {
        get
        {
            var goal = Prefs.Current.DailyGoal;
            return goal <= 0 ? 0 : (int)Math.Min(100m, Math.Round(_alerts.TodaySales / goal * 100m));
        }
    }

    private int Badge(NavItem i) => i.Href switch
    {
        "/inventory" => _alerts.LowStock + _alerts.OutOfStock,
        "/sales" => _alerts.UnpaidCount,
        _ => 0
    };

    private NavItem? ItemFor(IEnumerable<NavItem> items)
    {
        var path = CurrentPath;
        return items.FirstOrDefault(i => i.Href != "/" &&
            (path.Equals(i.Href, StringComparison.OrdinalIgnoreCase) ||
             path.StartsWith(i.Href + "/", StringComparison.OrdinalIgnoreCase)));
    }

    private NavItem? MoreActive => ItemFor(MoreItems);
    private string CurrentTitle => ItemFor(AllItems)?.Title ?? (CurrentPath == "/" ? "Dashboard" : Prefs.Current.BusinessName);

    protected override async Task OnInitializedAsync()
    {
        await Prefs.EnsureLoadedAsync();
        await LayoutPrefs.EnsureLoadedAsync(DbFactory);
        _theme = BuildTheme();
        Prefs.Changed += OnPrefsChanged;
        LayoutPrefs.Changed += OnLayoutChanged;
        Nav.LocationChanged += OnLocationChanged;

        if (!IsWelcome && await Prefs.NeedsSetupAsync())
        {
            Nav.NavigateTo("/welcome", replace: true);
            return;
        }

        await RefreshAlertsAsync();
        if (Platform.IsNative) _ = CheckUpdateQuietlyAsync();
    }

    private void OnPrefsChanged() => _ = InvokeAsync(() =>
    {
        _theme = BuildTheme();
        StateHasChanged();
    });

    private void OnLayoutChanged() => _ = InvokeAsync(StateHasChanged);

    private void OnLocationChanged(object? sender, LocationChangedEventArgs e) => _ = InvokeAsync(async () =>
    {
        CloseAll();
        if (!IsWelcome && await Prefs.NeedsSetupAsync())
        {
            Nav.NavigateTo("/welcome", replace: true);
            return;
        }
        _boundary?.Recover();
        await RefreshAlertsAsync();
        try { await JS.InvokeVoidAsync("psScrollTop"); } catch (Exception) { }
    });

    private async Task RefreshAlertsAsync()
    {
        if (!IsWelcome)
        {
            try { _alerts = await Alerts.GetAsync(force: true); }
            catch (Exception) { /* the bell is optional; never break a page because of it */ }
            RebuildNotes();
        }
        StateHasChanged();
    }

    private async Task CheckUpdateQuietlyAsync()
    {
        try { await Updates.CheckAsync(); }
        catch (Exception) { /* offline or no release yet */ }
        RebuildNotes();
        await InvokeAsync(StateHasChanged);
    }

    private void RebuildNotes()
    {
        var list = new List<Note>();
        var a = _alerts;

        if (a.OutOfStock > 0)
            list.Add(new Note(Icons.Material.Rounded.Block, "error", a.OutOfStock + " material(s) out of stock", Names(a.OutNames), "Restock", "/inventory", null));
        if (a.LowStock > 0)
            list.Add(new Note(Icons.Material.Rounded.Warning, "warning", a.LowStock + " material(s) running low", Names(a.LowNames), "Review", "/inventory", null));
        if (a.UnpaidCount > 0)
        {
            var detail = Prefs.Money(a.UnpaidAmount) + " to collect";
            if (a.OldestUnpaid is { } oldest) detail += ", oldest from " + oldest.ToString("MMM d", CultureInfo.InvariantCulture);
            list.Add(new Note(Icons.Material.Rounded.Schedule, "warning", a.UnpaidCount + " unpaid order(s)", detail, "Collect", "/sales", null));
        }
        if (a.BackupDue)
        {
            var detail = a.LastBackupUtc is null
                ? "You have never backed up."
                : "Last backup " + (int)(DateTime.UtcNow - a.LastBackupUtc.Value).TotalDays + " days ago.";
            list.Add(new Note(Icons.Material.Rounded.Backup, "info", "Back up your data", detail, "Back up now", null, BackupNowAsync));
        }
        if (Updates.Available is { } update)
            list.Add(new Note(Icons.Material.Rounded.SystemUpdate, "primary", "Version " + update.Version + " is available", FirstLine(update.Notes), "Update", "/settings?tab=about", null));

        _notes = list;
    }

    private static string Names(IReadOnlyList<string> names) =>
        names.Count == 0 ? "" : string.Join(", ", names.Take(3)) + (names.Count > 3 ? " +" + (names.Count - 3) + " more" : "");

    private static string FirstLine(string? s)
    {
        if (string.IsNullOrWhiteSpace(s)) return "Open About to download and install it.";
        var line = s.Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries).FirstOrDefault() ?? "";
        return line.Length > 90 ? line[..90] + "..." : line;
    }

    private async Task RunNoteAsync(Note n)
    {
        CloseAll();
        if (n.Click is not null) await n.Click();
    }

    private async Task BackupNowAsync()
    {
        CloseAll();
        try
        {
            if (await BackupSvc.BackupToDeviceAsync(Platform))
            {
                Snackbar.Add("Backup saved", Severity.Success);
                await RefreshAlertsAsync();
            }
        }
        catch (Exception ex)
        {
            Snackbar.Add("Backup failed: " + ex.Message, Severity.Error);
        }
    }

    private void ToggleCollapse() => _collapsed = !_collapsed;
    private Task ToggleDark() => Prefs.UpdateAsync(p => p.DarkMode = !p.DarkMode);
    private async Task ToggleDarkAndClose() { CloseAll(); await ToggleDark(); }
    private void Recover() => _boundary?.Recover();

    private void ToggleQuickMenu() { var open = !_qaOpen; CloseAll(); _qaOpen = open; }
    private void ToggleBell() { var open = !_bellOpen; CloseAll(); _bellOpen = open; }
    private void ToggleProfile() { var open = !_profOpen; CloseAll(); _profOpen = open; }
    private void OpenMore() { CloseAll(); _moreOpen = true; }
    private void OpenQuick() { CloseAll(); _quickOpen = true; }
    private void OpenDrawer() { CloseAll(); _drawerOpen = true; }
    private void CloseAll() { _moreOpen = _quickOpen = _qaOpen = _bellOpen = _profOpen = _drawerOpen = false; }

    private MudTheme BuildTheme()
    {
        var p = Prefs.Current;
        var scale = (Math.Clamp(p.FontScale, 85, 140) / 100.0).ToString("0.###", CultureInfo.InvariantCulture);
        _themeCss = new MarkupString(":root{--ps-font:" + Fonts.Get(p.FontKey).Stack + ";--ps-scale:" + scale + "}");

        return new MudTheme
        {
            PaletteLight = new PaletteLight
            {
                Primary = p.Primary,
                Secondary = p.Secondary,
                Background = "#F3F5F7",
                Surface = "#FFFFFF",
                AppbarBackground = "#FFFFFF",
                DrawerBackground = "#FFFFFF",
                TextPrimary = "#111827",
                TextSecondary = "#6B7280",
                LinesDefault = "#E5E7EB",
                TableLines = "#E5E7EB",
                Success = "#16A34A",
                Warning = "#F59E0B",
                Error = "#DC2626",
                Info = "#0284C7"
            },
            PaletteDark = new PaletteDark
            {
                Primary = p.Primary,
                Secondary = p.Secondary,
                Background = "#0B1115",
                Surface = "#121A20",
                AppbarBackground = "#121A20",
                DrawerBackground = "#121A20",
                TextPrimary = "#E5E7EB",
                TextSecondary = "#9CA3AF",
                LinesDefault = "#223039",
                TableLines = "#223039",
                Success = "#22C55E",
                Warning = "#FBBF24",
                Error = "#F87171",
                Info = "#38BDF8"
            },
            LayoutProperties = new LayoutProperties { DefaultBorderRadius = p.Radius + "px" }
        };
    }

    public void Dispose()
    {
        Prefs.Changed -= OnPrefsChanged;
        LayoutPrefs.Changed -= OnLayoutChanged;
        Nav.LocationChanged -= OnLocationChanged;
    }
}
'@

# =====================================================================
Write-Host "`n[4/5] JavaScript"
# =====================================================================
Write-File "$shared\wwwroot\app.js" @'
window.psDownload = (filename, content) => {
  const blob = new Blob([content], { type: 'text/csv;charset=utf-8' });
  const url = URL.createObjectURL(blob);
  const a = document.createElement('a');
  a.href = url; a.download = filename;
  document.body.appendChild(a); a.click(); a.remove();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
};

window.psDownloadStream = async (filename, streamRef) => {
  const buffer = await streamRef.arrayBuffer();
  const blob = new Blob([buffer], { type: 'application/octet-stream' });
  const url = URL.createObjectURL(blob);
  const a = document.createElement('a');
  a.href = url; a.download = filename;
  document.body.appendChild(a); a.click(); a.remove();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
};

// browser "Save as": lets the user pick the folder (Chrome/Edge on https or localhost); otherwise a normal download
window.psSaveAs = async (filename, streamRef) => {
  const buffer = await streamRef.arrayBuffer();
  const blob = new Blob([buffer], { type: 'application/octet-stream' });
  if (window.showSaveFilePicker) {
    try {
      const handle = await window.showSaveFilePicker({ suggestedName: filename });
      const writable = await handle.createWritable();
      await writable.write(blob);
      await writable.close();
      return true;
    } catch (e) {
      if (e && e.name === 'AbortError') return false;
    }
  }
  const url = URL.createObjectURL(blob);
  const a = document.createElement('a');
  a.href = url; a.download = filename;
  document.body.appendChild(a); a.click(); a.remove();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
  return true;
};

// crop to a square and shrink, returns a small JPEG data URL for the profile photo
window.psImageToDataUrl = async (streamRef, max) => {
  const buffer = await streamRef.arrayBuffer();
  const bitmap = await createImageBitmap(new Blob([buffer]));
  const side = Math.min(bitmap.width, bitmap.height);
  const sx = (bitmap.width - side) / 2;
  const sy = (bitmap.height - side) / 2;
  const out = Math.min(max, side);
  const canvas = document.createElement('canvas');
  canvas.width = out; canvas.height = out;
  canvas.getContext('2d').drawImage(bitmap, sx, sy, side, side, 0, 0, out, out);
  return canvas.toDataURL('image/jpeg', 0.85);
};

window.psPrint = () => window.print();
window.psPrintFrame = (id) => {
  const f = document.getElementById(id);
  if (f && f.contentWindow) { f.contentWindow.focus(); f.contentWindow.print(); }
};
window.psBack = () => history.back();
window.psScrollTop = () => window.scrollTo({ top: 0, behavior: 'instant' });

// hide the bottom bar / quick-add button while the on-screen keyboard is up
(() => {
  let t;
  const field = 'input:not([type=checkbox]):not([type=radio]):not([type=range]):not([type=color]):not([type=file]),textarea,select';
  addEventListener('focusin', e => {
    if (e.target && e.target.matches && e.target.matches(field)) {
      clearTimeout(t);
      document.body.classList.add('ps-kb');
    }
  });
  addEventListener('focusout', () => {
    t = setTimeout(() => document.body.classList.remove('ps-kb'), 150);
  });
})();

// quick-add button: slides away when scrolling down, comes back when scrolling up
(() => {
  let last = window.scrollY, ticking = false;
  addEventListener('scroll', () => {
    if (ticking) return;
    ticking = true;
    requestAnimationFrame(() => {
      const y = window.scrollY;
      const d = y - last;
      if (Math.abs(d) > 8) {
        document.body.classList.toggle('ps-hide-fab', d > 0 && y > 80);
        last = y;
      }
      ticking = false;
    });
  }, { passive: true });
})();
'@

# =====================================================================
Write-Host "`n[5/5] Stylesheet (full rewrite: one consistent system)"
# =====================================================================
Write-File "$shared\wwwroot\ps.css" @'
/* PrintShop stylesheet v6 - ONE file for the web app and the Android app */
@font-face{font-family:'Inter';src:url('fonts/InterVariable.woff2') format('woff2');font-weight:100 900;font-style:normal;font-display:swap}

:root{--ps-side-w:264px;--ps-rail-w:72px;--ps-top-h:60px;--ps-bnav-h:62px;--ps-radius:12px;--ps-card-radius:calc(var(--ps-radius) + 4px);
  --ps-ease:cubic-bezier(.2,.8,.2,1);--ps-shadow:0 1px 2px rgba(16,24,40,.04),0 14px 30px -20px rgba(16,24,40,.22);--ps-bottom-h:0px;--ps-pad-b:16px}
*,*::before,*::after{box-sizing:border-box}
html{font-size:calc(100% * var(--ps-scale,1));background-color:var(--mud-palette-background)!important}
html,body{margin:0;min-height:100%}
body{font-family:var(--ps-font,'Inter','Segoe UI',Roboto,system-ui,sans-serif);color:var(--mud-palette-text-primary);background:transparent!important;-webkit-font-smoothing:antialiased;overflow-x:hidden;-webkit-tap-highlight-color:transparent;overscroll-behavior-y:none}
/* the soft colour glow lives on a fixed layer, so it can never be cut off or tiled when the page scrolls */
body::before{content:"";position:fixed;inset:0;z-index:-1;pointer-events:none;background:
  radial-gradient(900px 420px at 92% -8%,color-mix(in srgb,var(--mud-palette-primary) 11%,transparent),transparent 70%),
  radial-gradient(700px 380px at -5% 105%,color-mix(in srgb,var(--mud-palette-secondary) 9%,transparent),transparent 70%)}
h1:focus{outline:none}
a{color:inherit}
.ps-spacer{flex:1}
.ps-hidden{position:absolute;width:1px;height:1px;overflow:hidden;opacity:0;pointer-events:none}
.ps-mt{margin-top:8px}
:is(.mud-typography,.mud-button-root,.mud-input,.mud-input-slot,.mud-input-label,.mud-table,.mud-menu,.mud-list-item,.mud-select,.mud-popover,.mud-dialog,.mud-chip,.mud-picker,.mud-tabs){font-family:var(--ps-font,inherit)!important}

/* ---------- MudBlazor polish ---------- */
.mud-button-root{text-transform:none!important;letter-spacing:0!important;font-weight:600}
.mud-button-filled.mud-button-filled-primary{box-shadow:0 8px 18px -8px color-mix(in srgb,var(--mud-palette-primary) 80%,transparent)}
.mud-input-numeric-spin{display:none}
.mud-table-head .mud-table-cell{font-size:.6875rem;font-weight:700;letter-spacing:.05em;text-transform:uppercase;color:var(--mud-palette-text-secondary);background:color-mix(in srgb,var(--mud-palette-text-primary) 3.5%,transparent)}
.mud-table-hover .mud-table-row:hover{background:color-mix(in srgb,var(--mud-palette-primary) 6%,transparent)!important}
[data-compact="true"] .mud-table-cell{padding:6px 12px}
[data-compact="true"] .ps-card{padding:10px 14px}
.ps-sel{min-width:140px;max-width:100%}
@media (pointer:coarse){.mud-list-item,.mud-menu-item{min-height:44px}}

/* ---------- shell (navigation mode is chosen per screen size: classes nd-* / nt-* / np-*) ---------- */
.ps-shell{display:block;min-height:100dvh}
.ps-main{min-width:0;display:flex;flex-direction:column;min-height:100dvh}
.ps-content{width:100%;max-width:1680px;margin:0 auto;padding:16px 16px var(--ps-pad-b)}
@keyframes ps-fade{from{opacity:0}to{opacity:1}}
.ps-content>*{animation:ps-fade .12s ease both}
.ps-sb,.ps-topnav,.ps-burger,.ps-bnav,.ps-fab{display:none}

/* sidebar + drawer share one look */
.ps-sb,.ps-drawer{flex-direction:column;gap:4px;padding:16px 12px 14px;overflow:hidden auto;scrollbar-width:none;color:rgba(255,255,255,.78);
  background:
    radial-gradient(280px 220px at 0% 0%,color-mix(in srgb,var(--mud-palette-secondary) 30%,transparent),transparent 70%),
    radial-gradient(320px 280px at 100% 100%,color-mix(in srgb,var(--mud-palette-primary) 60%,transparent),transparent 70%),
    linear-gradient(180deg,color-mix(in srgb,var(--mud-palette-primary) 40%,#07151a),color-mix(in srgb,var(--mud-palette-primary) 18%,#050b0e))}
.ps-sb{position:sticky;top:0;height:100dvh;border-right:1px solid rgba(255,255,255,.07)}
.ps-sb::-webkit-scrollbar,.ps-drawer::-webkit-scrollbar{display:none}
.ps-drawer{position:fixed;inset:0 auto 0 0;z-index:81;display:flex;width:min(320px,86vw);animation:ps-drawer-in .24s var(--ps-ease)}
@keyframes ps-drawer-in{from{transform:translateX(-100%)}to{transform:none}}
.ps-drawer-head{display:flex;align-items:center;justify-content:space-between;gap:8px}
.ps-drawer-close{display:grid;place-items:center;width:40px;height:40px;border:0;border-radius:12px;background:rgba(255,255,255,.08);color:#fff;cursor:pointer}
.ps-sb-brand{display:flex;align-items:center;gap:12px;padding:6px 8px 12px;color:#fff;text-decoration:none}
.ps-logo-box{display:grid;place-items:center;flex:none;border-radius:28%;color:#111;background:linear-gradient(135deg,var(--mud-palette-secondary),color-mix(in srgb,var(--mud-palette-secondary) 55%,#fff));box-shadow:0 10px 20px -10px var(--mud-palette-secondary)}
.ps-sb-name{display:flex;flex-direction:column;min-width:0;line-height:1.15}
.ps-sb-name b{overflow:hidden;font-size:1rem;letter-spacing:-.01em;white-space:nowrap;text-overflow:ellipsis}
.ps-sb-name small{font-size:.6875rem;opacity:.6}
.ps-sb-nav{display:flex;flex-direction:column;gap:3px;flex:1}
.ps-sb-label{margin:14px 10px 4px;font-size:.625rem;font-weight:700;letter-spacing:.14em;text-transform:uppercase;opacity:.45}
.ps-nl{position:relative;display:flex;align-items:center;gap:12px;padding:6px 10px 6px 6px;border-radius:calc(var(--ps-radius) + 2px);color:rgba(255,255,255,.74);font-size:.875rem;font-weight:500;text-decoration:none;transition:background .18s,color .18s}
.ps-nl:hover{background:rgba(255,255,255,.07);color:#fff}
.ps-nl-ico{display:grid;place-items:center;flex:none;width:34px;height:34px;border-radius:11px;background:rgba(255,255,255,.07);transition:background .18s,transform .18s}
.ps-nl:hover .ps-nl-ico{transform:scale(1.07)}
.ps-nl.active{background:rgba(255,255,255,.12);color:#fff;font-weight:600;box-shadow:inset 0 0 0 1px rgba(255,255,255,.1)}
.ps-nl.active .ps-nl-ico{color:#111;background:linear-gradient(135deg,var(--mud-palette-secondary),color-mix(in srgb,var(--mud-palette-secondary) 60%,#fff));box-shadow:0 10px 18px -10px var(--mud-palette-secondary)}
.ps-sb .ps-nl.active::before{content:"";position:absolute;left:-12px;top:22%;bottom:22%;width:4px;border-radius:0 4px 4px 0;background:var(--mud-palette-secondary)}
.ps-nl-text{flex:1;min-width:0;overflow:hidden;white-space:nowrap;text-overflow:ellipsis}
.ps-nl-badge{display:grid;place-items:center;min-width:22px;height:22px;padding:0 7px;border-radius:999px;background:var(--mud-palette-secondary);color:#111;font-size:.6875rem;font-weight:800}
.ps-sb-today{display:flex;flex-direction:column;gap:6px;margin-top:8px;padding:12px 14px;border:1px solid rgba(255,255,255,.12);border-radius:calc(var(--ps-radius) + 4px);background:rgba(255,255,255,.07)}
.ps-sb-today-label{font-size:.625rem;font-weight:700;letter-spacing:.14em;text-transform:uppercase;opacity:.6}
.ps-sb-today-amt{font-size:1.375rem;letter-spacing:-.02em;color:#fff}
.ps-sb-prog{height:6px;overflow:hidden;border-radius:999px;background:rgba(255,255,255,.14)}
.ps-sb-prog>i{display:block;height:100%;border-radius:inherit;background:linear-gradient(90deg,var(--mud-palette-secondary),#fff)}
.ps-sb-today-sub{font-size:.6875rem;opacity:.65}
.ps-sb-collapse{display:flex;align-items:center;justify-content:center;gap:8px;height:36px;margin-top:6px;border:1px solid rgba(255,255,255,.12);border-radius:var(--ps-radius);background:transparent;color:rgba(255,255,255,.7);font:inherit;font-size:.75rem;cursor:pointer}
.ps-sb-collapse:hover{background:rgba(255,255,255,.08);color:#fff}

/* header */
.ps-hdr{position:sticky;top:0;z-index:65;display:flex;align-items:center;gap:8px;height:var(--ps-top-h);padding:0 12px;background:color-mix(in srgb,var(--mud-palette-background) 94%,transparent);border-bottom:1px solid color-mix(in srgb,var(--mud-palette-lines-default) 70%,transparent)}
.ps-hdr-brand{display:grid;text-decoration:none}
.ps-hdr-title{display:flex;flex-direction:column;min-width:0;line-height:1.15}
.ps-hdr-title b{overflow:hidden;font-size:1.0625rem;letter-spacing:-.01em;white-space:nowrap;text-overflow:ellipsis}
.ps-hdr-title span{color:var(--mud-palette-text-secondary);font-size:.75rem}
.ps-burger{place-items:center;width:40px;height:40px;border:0;border-radius:12px;background:transparent;color:inherit;cursor:pointer}
.ps-burger:hover{background:color-mix(in srgb,var(--mud-palette-text-primary) 7%,transparent)}
.ps-qa{display:inline-flex;align-items:center;gap:6px;height:38px;padding:0 15px 0 11px;border:0;border-radius:999px;color:var(--mud-palette-primary-text);background:linear-gradient(135deg,var(--mud-palette-primary),color-mix(in srgb,var(--mud-palette-primary) 70%,#000));font:inherit;font-size:.8125rem;font-weight:700;cursor:pointer;box-shadow:0 10px 18px -10px var(--mud-palette-primary)}
.ps-iconbtn{position:relative;display:grid;place-items:center;width:40px;height:40px;padding:0;border:0;border-radius:50%;background:transparent;color:var(--mud-palette-text-secondary);font:inherit;cursor:pointer}
.ps-iconbtn:hover{background:color-mix(in srgb,var(--mud-palette-text-primary) 7%,transparent)}
.ps-bell-dot{position:absolute;top:3px;right:2px;min-width:17px;height:17px;padding:0 4px;border-radius:999px;background:var(--mud-palette-error);color:#fff;font-size:.625rem;font-weight:700;line-height:17px;text-align:center}
.ps-avatar-btn{display:grid;place-items:center;padding:0;border:2px solid transparent;border-radius:50%;background:transparent;cursor:pointer}
.ps-avatar-btn:hover{border-color:color-mix(in srgb,var(--mud-palette-primary) 50%,transparent)}
.ps-avatar-c{display:inline-grid;place-items:center;flex:none;overflow:hidden;border-radius:50%;color:#fff;font-weight:700;line-height:1;user-select:none}
.ps-avatar-c img{width:100%;height:100%;object-fit:cover}

/* top tabs */
.ps-topnav{position:sticky;top:var(--ps-top-h);z-index:19;gap:6px;padding:8px 12px;overflow-x:auto;scrollbar-width:none;background:var(--mud-palette-surface);border-bottom:1px solid var(--mud-palette-lines-default)}
.ps-topnav::-webkit-scrollbar{display:none}
.ps-tn{display:inline-flex;align-items:center;gap:8px;flex:none;height:38px;padding:0 14px;border-radius:999px;color:var(--mud-palette-text-secondary);font-size:.875rem;font-weight:600;text-decoration:none;white-space:nowrap;transition:background-color .16s ease,color .16s ease}
.ps-tn:hover{background:color-mix(in srgb,var(--mud-palette-text-primary) 6%,transparent)}
.ps-tn.active{background:color-mix(in srgb,var(--mud-palette-primary) 14%,transparent);color:var(--mud-palette-primary)}
.ps-tn-badge{display:grid;place-items:center;min-width:18px;height:18px;padding:0 5px;border-radius:999px;background:var(--mud-palette-error);color:#fff;font-size:.625rem;font-weight:700}

/* bottom bar + quick-add button */
.ps-bnav{position:fixed;left:0;right:0;bottom:0;z-index:40;height:calc(var(--ps-bnav-h) + env(safe-area-inset-bottom));padding-bottom:env(safe-area-inset-bottom);background:var(--mud-palette-surface);border-top:1px solid var(--mud-palette-lines-default);grid-template-columns:repeat(5,1fr)}
.ps-bn{position:relative;display:flex;flex-direction:column;align-items:center;justify-content:center;gap:2px;min-width:0;border:0;background:transparent;color:var(--mud-palette-text-secondary);font:inherit;font-size:.6875rem;font-weight:600;text-decoration:none;cursor:pointer;transition:transform .12s var(--ps-ease),background-color .16s ease,color .16s ease}
.ps-bn:active{background:color-mix(in srgb,var(--mud-palette-primary) 8%,transparent);transform:scale(.97)}
.ps-bn.active{color:var(--mud-palette-primary)}
.ps-bn.active::before{content:"";position:absolute;top:0;left:28%;right:28%;height:3px;border-radius:0 0 3px 3px;background:var(--mud-palette-primary)}
.ps-bn-dot{position:absolute;top:8px;left:calc(50% + 8px);width:9px;height:9px;border-radius:50%;background:var(--mud-palette-error);border:2px solid var(--mud-palette-surface)}
.ps-fab{position:fixed;right:16px;bottom:calc(var(--ps-bottom-h) + 16px + env(safe-area-inset-bottom));z-index:39;width:56px;height:56px;place-items:center;border:0;border-radius:18px;color:var(--mud-palette-primary-text);background:var(--mud-palette-primary);box-shadow:0 10px 24px -8px color-mix(in srgb,var(--mud-palette-primary) 70%,#000);cursor:pointer;transition:transform .28s var(--ps-ease),opacity .2s ease;will-change:transform}
.ps-fab:active{transform:scale(.95)}
body.ps-hide-fab .ps-fab{transform:translateY(calc(100% + 40px));opacity:0;pointer-events:none}
.ps-kb .ps-bnav,.ps-kb .ps-fab{display:none!important}

/* sheets, dropdowns, notifications */
.ps-backdrop{position:fixed;inset:0;z-index:80;background:rgba(0,0,0,.45);animation:ps-fade .15s ease}
.ps-sheet{position:fixed;left:0;right:0;bottom:0;z-index:81;max-height:80dvh;overflow:auto;padding:8px 16px calc(20px + env(safe-area-inset-bottom));border-radius:20px 20px 0 0;background:var(--mud-palette-surface);box-shadow:0 -12px 40px rgba(0,0,0,.3);animation:ps-sheet-up .22s var(--ps-ease)}
@keyframes ps-sheet-up{from{transform:translateY(100%)}to{transform:none}}
.ps-sheet-grip{width:40px;height:4px;margin:4px auto 10px;border-radius:4px;background:var(--mud-palette-lines-default)}
.ps-sheet-title{margin-bottom:10px;font-size:1rem;font-weight:700}
.ps-sheet-grid{display:grid;grid-template-columns:repeat(3,1fr);gap:10px}
.ps-tile{display:flex;flex-direction:column;align-items:center;gap:8px;padding:14px 6px;border-radius:16px;background:color-mix(in srgb,var(--mud-palette-text-primary) 5%,transparent);color:inherit;font-size:.8125rem;font-weight:600;text-decoration:none;text-align:center;transition:transform .12s var(--ps-ease),background-color .16s ease}
.ps-tile:active{background:color-mix(in srgb,var(--mud-palette-primary) 14%,transparent);transform:scale(.97)}
.ps-tile-ico{display:grid;place-items:center;width:44px;height:44px;border-radius:14px;color:#fff;background:linear-gradient(140deg,var(--mud-palette-primary),color-mix(in srgb,var(--mud-palette-primary) 60%,#000))}
.ps-dd-wrap{position:relative;display:inline-flex;align-items:center}
.ps-dd-backdrop{position:fixed;inset:0;z-index:70;background:transparent}
.ps-dd{position:absolute;z-index:71;top:calc(100% + 8px);right:0;width:min(380px,92vw);max-height:min(72dvh,580px);overflow:auto;padding:8px;border:1px solid var(--mud-palette-lines-default);border-radius:16px;background:var(--mud-palette-surface);box-shadow:0 24px 48px -16px rgba(0,0,0,.35);transform-origin:top right;animation:ps-pop .16s var(--ps-ease)}
.ps-dd.left{right:auto;left:0;transform-origin:top left}
@keyframes ps-pop{from{opacity:0;transform:scale(.96) translateY(-4px)}to{opacity:1;transform:none}}
.ps-dd-head{display:flex;align-items:baseline;justify-content:space-between;gap:8px;padding:8px 10px 6px}
.ps-dd-head b{font-size:.9375rem}
.ps-dd-item{display:flex;align-items:center;gap:12px;width:100%;padding:11px 12px;border:0;border-radius:12px;background:transparent;color:inherit;font:inherit;font-size:.875rem;font-weight:500;text-align:left;text-decoration:none;cursor:pointer;transition:background-color .16s ease,transform .12s var(--ps-ease)}
.ps-dd-item:hover{background:color-mix(in srgb,var(--mud-palette-text-primary) 6%,transparent)}
.ps-dd-item:active{transform:scale(.98)}
.ps-dd-item>span:first-of-type{flex:1}
.ps-dd-state{margin-left:auto;color:var(--mud-palette-text-secondary);font-size:.75rem}
.ps-dd-sep{height:1px;margin:6px 4px;background:var(--mud-palette-lines-default)}
.ps-dd-empty{display:flex;flex-direction:column;align-items:center;gap:6px;padding:22px 12px;text-align:center}
.ps-note{display:flex;align-items:flex-start;gap:12px;padding:10px;border-radius:12px}
.ps-note+.ps-note{border-top:1px solid var(--mud-palette-lines-default)}
.ps-note-ico{display:grid;place-items:center;flex:none;width:34px;height:34px;border-radius:11px;color:#fff;background:linear-gradient(140deg,var(--tone,var(--mud-palette-primary)),color-mix(in srgb,var(--tone,var(--mud-palette-primary)) 60%,#000))}
.ps-note-body{display:flex;flex-direction:column;flex:1;min-width:0;gap:2px}
.ps-note-body b{font-size:.875rem}
.ps-note-act{flex:none;align-self:center;padding:7px 12px;border:1px solid color-mix(in srgb,var(--mud-palette-primary) 45%,transparent);border-radius:999px;background:color-mix(in srgb,var(--mud-palette-primary) 8%,transparent);color:var(--mud-palette-primary);font:inherit;font-size:.75rem;font-weight:700;text-decoration:none;white-space:nowrap;cursor:pointer}
.ps-note-act:hover{background:color-mix(in srgb,var(--mud-palette-primary) 16%,transparent)}
.ps-prof-head{display:flex;align-items:center;gap:12px;padding:10px}
.ps-prof-who{display:flex;flex-direction:column;min-width:0}
.ps-prof-who b{overflow:hidden;font-size:1rem;text-overflow:ellipsis;white-space:nowrap}

/* ---------- design tokens for every card-like surface (one radius, one border, one shadow) ---------- */
.ps-card,.ps-tablewrap,.ps-rowlist,.ps-mcard{border:1px solid color-mix(in srgb,var(--mud-palette-lines-default) 85%,transparent);border-radius:var(--ps-card-radius);background:var(--mud-palette-surface);box-shadow:var(--ps-shadow)}
.ps-card{padding:14px 16px}
.ps-card-head{display:flex;align-items:baseline;justify-content:space-between;gap:8px;margin-bottom:8px}
.ps-card-head b{font-size:.9375rem}
.ps-pagehead{display:flex;align-items:flex-end;justify-content:space-between;flex-wrap:wrap;gap:12px;margin-bottom:16px}
.ps-pagehead-actions{display:flex;align-items:center;gap:8px;flex-wrap:wrap}
.ps-title{margin:0;font-size:1.5rem;font-weight:800;letter-spacing:-.02em}
.ps-subtitle{margin:2px 0 0;color:var(--mud-palette-text-secondary);font-size:.8125rem}
.ps-hint{padding:8px 12px;border-radius:var(--ps-radius);background:color-mix(in srgb,var(--mud-palette-info) 12%,transparent);font-size:.8125rem}
.ps-hint-err{background:color-mix(in srgb,var(--mud-palette-error) 12%,transparent);color:var(--mud-palette-error)}
.ps-remind{display:flex;align-items:center;gap:10px;flex-wrap:wrap;margin-top:12px}
.ps-remind>span{flex:1;min-width:160px}
.ps-money{font-variant-numeric:tabular-nums;font-weight:600;white-space:nowrap}
.ps-pos{color:var(--mud-palette-success)}
.ps-neg{color:var(--mud-palette-error)}
.ps-cell-main{display:flex;flex-direction:column;min-width:160px}
.ps-cell-main b{font-weight:600}
.ps-cell-sub{color:var(--mud-palette-text-secondary);font-size:.75rem}

/* ---------- stat (KPI) cards: identical height, radius, padding and icon chip ---------- */
.ps-stats{display:grid;grid-template-columns:repeat(auto-fit,minmax(172px,1fr));grid-auto-rows:1fr;gap:12px}
.ps-stats>*{min-width:0}
.ps-stats>.ps-card{height:100%}
.ps-stat-link{display:flex;min-width:0;color:inherit;text-decoration:none}
.ps-stat-link>.ps-card{flex:1;transition:border-color .15s,transform .15s}
.ps-stat-link:hover>.ps-card{border-color:var(--mud-palette-primary);transform:translateY(-1px)}
.ps-tone-primary{--tone:var(--mud-palette-primary)}
.ps-tone-success{--tone:var(--mud-palette-success)}
.ps-tone-warning{--tone:var(--mud-palette-warning)}
.ps-tone-error{--tone:var(--mud-palette-error)}
.ps-tone-info{--tone:var(--mud-palette-info)}
.ps-stat{position:relative;overflow:hidden;display:flex;align-items:center;gap:12px;min-height:92px;padding:14px 16px;container-type:inline-size;background:linear-gradient(135deg,color-mix(in srgb,var(--tone,var(--mud-palette-primary)) 10%,var(--mud-palette-surface)),var(--mud-palette-surface) 58%)}
.ps-stat-icon{display:grid;place-items:center;flex:none;width:44px;height:44px;border-radius:14px;color:#fff;background:linear-gradient(140deg,var(--tone,var(--mud-palette-primary)),color-mix(in srgb,var(--tone,var(--mud-palette-primary)) 60%,#000));box-shadow:0 10px 18px -10px var(--tone,var(--mud-palette-primary))}
.ps-stat-body{display:flex;flex-direction:column;flex:1;min-width:0;gap:1px}
.ps-stat-title{color:var(--mud-palette-text-secondary);font-size:.75rem;font-weight:500}
.ps-stat-value{overflow:hidden;font-size:1.25rem;font-weight:700;letter-spacing:-.015em;white-space:nowrap;text-overflow:ellipsis}
.ps-stat-hint{color:var(--mud-palette-text-secondary);font-size:.6875rem}
.ps-spark{position:absolute;right:12px;bottom:10px;width:26%;height:22px;pointer-events:none}
.ps-spark polyline{fill:none;stroke:var(--tone,var(--mud-palette-primary));stroke-width:2;stroke-linejoin:round;stroke-linecap:round;vector-effect:non-scaling-stroke;opacity:.75}
@container (max-width:215px){.ps-spark{display:none}}

/* dashboard hero */
.ps-hero{position:relative;overflow:hidden;display:flex;align-items:center;justify-content:space-between;gap:20px;padding:22px 26px;border-radius:calc(var(--ps-card-radius) + 4px);color:#fff;
  background:radial-gradient(440px 240px at 100% 0%,color-mix(in srgb,var(--mud-palette-secondary) 55%,transparent),transparent 70%),linear-gradient(120deg,color-mix(in srgb,var(--mud-palette-primary) 92%,#000),color-mix(in srgb,var(--mud-palette-primary) 55%,#06121a));
  box-shadow:0 24px 44px -26px var(--mud-palette-primary)}
.ps-hero::after{content:"";position:absolute;right:-70px;bottom:-90px;width:250px;height:250px;border:40px solid rgba(255,255,255,.06);border-radius:50%}
.ps-hero-main{position:relative;z-index:1;min-width:0}
.ps-hero-eyebrow{font-size:.75rem;font-weight:600;letter-spacing:.08em;text-transform:uppercase;opacity:.75}
.ps-hero-title{margin:4px 0 14px;font-size:1.75rem;font-weight:800;letter-spacing:-.025em}
.ps-hero-actions{display:flex;flex-wrap:wrap;gap:8px}
.ps-hbtn{display:inline-flex;align-items:center;gap:6px;height:40px;padding:0 16px;border-radius:999px;background:#fff;color:#0f172a;font-size:.875rem;font-weight:700;text-decoration:none;transition:transform .12s var(--ps-ease)}
.ps-hbtn:active{transform:scale(.97)}
.ps-hbtn.ghost{background:rgba(255,255,255,.14);color:#fff;box-shadow:inset 0 0 0 1px rgba(255,255,255,.22)}
.ps-hero-side{position:relative;z-index:1;display:flex;align-items:center;gap:14px}
.ps-ring{--p:0;position:relative;display:grid;place-items:center;flex:none;width:92px;height:92px;border-radius:50%;background:conic-gradient(#fff calc(var(--p)*1%),rgba(255,255,255,.22) 0)}
.ps-ring::before{content:"";position:absolute;inset:9px;border-radius:50%;background:color-mix(in srgb,var(--mud-palette-primary) 72%,#06121a)}
.ps-ring span{position:relative;font-size:1.0625rem;font-weight:800}
.ps-hero-goal{display:flex;flex-direction:column;line-height:1.3}
.ps-hero-goal b{font-size:1.4rem;letter-spacing:-.02em}
.ps-hero-goal-sub{font-size:.8125rem;opacity:.8}

/* dashboard grid and small lists */
.ps-dash{display:grid;grid-template-columns:repeat(12,minmax(0,1fr));gap:12px;margin-top:12px}
.ps-s8{grid-column:span 8;min-width:0}
.ps-s4{grid-column:span 4;min-width:0}
.ps-stack{display:flex;flex-direction:column;gap:12px}
.ps-sticky{position:sticky;top:calc(var(--ps-top-h) + 12px);align-self:start}
.ps-dash-toolbar{margin:14px 0 12px}
.ps-mini{display:flex;align-items:center;justify-content:space-between;gap:10px;padding:8px 0;border-bottom:1px solid var(--mud-palette-lines-default)}
.ps-mini:last-child{border-bottom:0}
.ps-mini .ps-cell-main{flex:1;min-width:0}
.ps-mini .ps-cell-main b,.ps-mini .ps-cell-main span{overflow:hidden;white-space:nowrap;text-overflow:ellipsis}
.ps-mini-right{display:flex;align-items:center;gap:6px;flex:none}
.ps-phone-only{display:none}
.ps-more-toggle{display:none;align-items:center;justify-content:center;gap:6px;width:100%;height:44px;margin-top:12px;border:1px dashed var(--mud-palette-lines-default);border-radius:var(--ps-radius);background:transparent;color:var(--mud-palette-primary);font:inherit;font-size:.875rem;font-weight:700;cursor:pointer}
.ps-chart{display:grid;grid-template-columns:repeat(12,minmax(0,1fr));gap:6px;margin-top:12px}
.ps-chart-col{display:flex;flex-direction:column;min-width:0}
.ps-chart-bars{display:flex;align-items:flex-end;justify-content:center;gap:3px;height:150px}
.ps-chart-bars i{display:block;flex:1;max-width:16px;border-radius:5px 5px 2px 2px}
.ps-bar-s{background:var(--mud-palette-primary)}
.ps-bar-e{background:var(--mud-palette-secondary)}
.ps-chart-lab{margin-top:6px;text-align:center;font-size:.6875rem;color:var(--mud-palette-text-secondary)}
.ps-legend{display:flex;gap:16px;margin-top:10px;font-size:.75rem;color:var(--mud-palette-text-secondary)}
.ps-dot{display:inline-block;width:9px;height:9px;margin-right:6px;border-radius:50%}
.ps-dot-s{background:var(--mud-palette-primary)}
.ps-dot-e{background:var(--mud-palette-secondary)}
@keyframes ps-shimmer{0%{background-position:100% 50%}100%{background-position:0 50%}}
.ps-skel{border-radius:var(--ps-card-radius);background:linear-gradient(90deg,color-mix(in srgb,var(--mud-palette-text-primary) 6%,transparent) 25%,color-mix(in srgb,var(--mud-palette-text-primary) 12%,transparent) 37%,color-mix(in srgb,var(--mud-palette-text-primary) 6%,transparent) 63%);background-size:400% 100%;animation:ps-shimmer 1.4s ease infinite}
.ps-skel-card{height:92px}
.ps-skel-row{height:48px;margin-top:10px}

/* ---------- toolbars, filters, badges ---------- */
.ps-toolbar{display:flex;flex-wrap:wrap;align-items:center;gap:10px;margin:16px 0 12px}
.ps-toolbar .ps-search{flex:1 1 240px;min-width:0}
.ps-select{height:40px;padding:0 12px;border:1px solid var(--mud-palette-lines-default);border-radius:var(--ps-radius);background:var(--mud-palette-surface);color:var(--mud-palette-text-primary);font:inherit;font-size:.875rem;min-width:0;max-width:100%}
.ps-seg-group{display:inline-flex;gap:2px;padding:3px;max-width:100%;overflow-x:auto;border:1px solid var(--mud-palette-lines-default);border-radius:calc(var(--ps-radius) + 2px);background:var(--mud-palette-surface)}
.ps-seg-group.is-full{display:flex;width:100%}
.ps-seg-group.is-full .ps-seg{flex:1}
.ps-seg{padding:7px 12px;border:0;border-radius:var(--ps-radius);background:transparent;color:var(--mud-palette-text-secondary);font:inherit;font-size:.8125rem;font-weight:500;white-space:nowrap;cursor:pointer;transition:background-color .16s ease,color .16s ease,transform .12s var(--ps-ease)}
.ps-seg:active{transform:scale(.97)}
.ps-seg.is-on{background:color-mix(in srgb,var(--mud-palette-primary) 14%,transparent);color:var(--mud-palette-primary);font-weight:600}
.ps-period{display:flex;gap:8px;flex-wrap:nowrap}
.ps-badge{display:inline-block;padding:2px 9px;border-radius:999px;font-size:.6875rem;font-weight:700;letter-spacing:.02em;white-space:nowrap}
.ps-badge-ok{background:color-mix(in srgb,var(--mud-palette-success) 16%,transparent);color:var(--mud-palette-success)}
.ps-badge-low{background:color-mix(in srgb,var(--mud-palette-warning) 20%,transparent);color:var(--mud-palette-warning)}
.ps-badge-out{background:color-mix(in srgb,var(--mud-palette-error) 16%,transparent);color:var(--mud-palette-error)}
.ps-meter{height:6px;border-radius:999px;overflow:hidden;background:color-mix(in srgb,var(--mud-palette-text-primary) 10%,transparent)}
.ps-meter>i{display:block;height:100%;border-radius:inherit;background:var(--mud-palette-success)}
.ps-meter.is-low>i{background:var(--mud-palette-warning)}
.ps-meter.is-out>i{background:var(--mud-palette-error)}
.ps-chipwrap{display:flex;flex-wrap:wrap;gap:6px}
.ps-btnrow{display:flex;flex-wrap:wrap;gap:8px;margin-top:6px}
.ps-linkbtn{padding:2px 8px;border:0;background:transparent;color:var(--mud-palette-primary);font:inherit;font-size:.8125rem;font-weight:700;cursor:pointer}

/* ---------- tables and lists ---------- */
.ps-tablewrap{overflow-x:auto}
.ps-tablewrap .mud-table{background:transparent;box-shadow:none}
.ps-stock{display:flex;flex-direction:column;gap:4px;min-width:120px}
.ps-stock span{font-size:.8125rem;font-variant-numeric:tabular-nums}
.ps-actions{display:flex;justify-content:flex-end;white-space:nowrap}
.ps-amount{display:flex;flex-direction:column;align-items:flex-end;gap:4px;flex:none}
.ps-amount b{font-variant-numeric:tabular-nums}
.ps-mlist{display:none;flex-direction:column;gap:10px}
.ps-mcard{display:flex;flex-direction:column;gap:10px;padding:12px 14px;content-visibility:auto;contain-intrinsic-size:auto 96px}
.ps-mcard-top{display:flex;align-items:flex-start;justify-content:space-between;gap:10px}
.ps-mcard .ps-cell-main{min-width:0}
.ps-mcard-grid{display:grid;grid-template-columns:repeat(3,1fr);gap:8px}
.ps-mcard-grid>div{display:flex;flex-direction:column;min-width:0}
.ps-mcard-grid b{overflow:hidden;font-size:.875rem;font-weight:600;white-space:nowrap;text-overflow:ellipsis}
.ps-empty{display:flex;flex-direction:column;align-items:center;gap:10px;padding:40px 16px;text-align:center;color:var(--mud-palette-text-secondary);border:1px dashed var(--mud-palette-lines-default);border-radius:var(--ps-card-radius);background:var(--mud-palette-surface)}
.ps-empty-inline{padding:24px;text-align:center;color:var(--mud-palette-text-secondary)}
.ps-showmore{width:100%;height:44px;margin-top:6px;border:1px dashed var(--mud-palette-lines-default);border-radius:var(--ps-radius);background:transparent;color:var(--mud-palette-primary);font:inherit;font-size:.875rem;font-weight:700;cursor:pointer}
.ps-group{margin-top:16px}
.ps-group-head{display:flex;align-items:center;gap:10px;margin-bottom:8px}
.ps-group-head h2{margin:0;font-size:.9375rem;font-weight:700;letter-spacing:.01em}
.ps-rowlist{overflow:hidden}
.ps-row{display:flex;align-items:center;justify-content:space-between;gap:12px;padding:10px 14px;border-bottom:1px solid var(--mud-palette-lines-default);content-visibility:auto;contain-intrinsic-size:auto 60px}
.ps-row:last-child{border-bottom:0}
.ps-row.is-off{opacity:.5}
.ps-row .ps-cell-main{min-width:0}
.ps-row-right{display:flex;align-items:center;gap:10px;flex:none}
.ps-breakdown{display:flex;flex-direction:column;gap:2px;margin-top:6px}
.ps-bar{display:grid;grid-template-columns:minmax(90px,160px) 1fr auto;align-items:center;gap:10px;width:100%;padding:6px 8px;border:0;border-radius:var(--ps-radius);background:transparent;color:inherit;font:inherit;font-size:.8125rem;text-align:left;cursor:pointer}
.ps-bar:hover,.ps-bar.is-on{background:color-mix(in srgb,var(--mud-palette-primary) 9%,transparent)}
.ps-bar .ps-meter{height:8px}
.ps-bar-name{overflow:hidden;white-space:nowrap;text-overflow:ellipsis}
.ps-bar-static{cursor:default}
.ps-bar-static:hover{background:transparent}
.ps-scroll{overflow-x:auto}
.ps-table{width:100%;border-collapse:collapse;font-size:.875rem;font-variant-numeric:tabular-nums}
.ps-table th,.ps-table td{padding:9px 12px;text-align:left;white-space:nowrap;border-bottom:1px solid var(--mud-palette-lines-default)}
.ps-table th{font-size:.6875rem;font-weight:600;letter-spacing:.04em;text-transform:uppercase;color:var(--mud-palette-text-secondary)}
.ps-table .num{text-align:right}
.ps-table tr.is-zero td{opacity:.55}
.ps-table tfoot td{border-top:2px solid var(--mud-palette-lines-default);border-bottom:0;font-weight:700}
.ps-pick tbody tr{cursor:pointer}
.ps-pick tbody tr:hover td{background:color-mix(in srgb,var(--mud-palette-text-primary) 5%,transparent)}
.ps-pick tr.is-sel td{background:color-mix(in srgb,var(--mud-palette-primary) 13%,transparent);font-weight:600}

/* ---------- forms ---------- */
.ps-field{display:flex;flex-direction:column;gap:4px;min-width:0}
.ps-field>label{font-size:.75rem;font-weight:500;color:var(--mud-palette-text-secondary)}
.ps-input,.ps-field .ps-select{width:100%;height:40px;padding:0 12px;border:1px solid var(--mud-palette-lines-default);border-radius:var(--ps-radius);background:var(--mud-palette-surface);color:var(--mud-palette-text-primary);font:inherit;font-size:.875rem}
.ps-input:focus,.ps-select:focus{outline:2px solid color-mix(in srgb,var(--mud-palette-primary) 55%,transparent);outline-offset:-1px;border-color:var(--mud-palette-primary)}
.ps-check{display:flex;align-items:center;gap:8px;font-size:.875rem;cursor:pointer}
.ps-check input{width:18px;height:18px;accent-color:var(--mud-palette-primary)}
.ps-checks{display:flex;flex-wrap:wrap;gap:16px;margin:12px 0}
.ps-total{display:flex;align-items:center;justify-content:space-between;padding:10px 14px;border-radius:var(--ps-radius);background:color-mix(in srgb,var(--mud-palette-primary) 10%,transparent);font-size:1.0625rem;font-weight:700;font-variant-numeric:tabular-nums}
.ps-total span:first-child{font-size:.8125rem;font-weight:500;color:var(--mud-palette-text-secondary)}

/* ---------- costing ---------- */
.ps-cards{display:grid;grid-template-columns:repeat(auto-fill,minmax(290px,1fr));gap:12px}
.ps-ccard{display:flex;flex-direction:column;gap:10px}
.ps-ccard-head{display:flex;align-items:center;justify-content:space-between;gap:8px;color:inherit;text-decoration:none}
.ps-ccard-head b{font-size:1rem}
.ps-section-title{display:flex;align-items:center;justify-content:space-between;margin-bottom:6px}
.ps-section-title b{font-size:.9375rem}
.ps-line{display:grid;grid-template-columns:minmax(0,1fr) 110px 130px 40px;gap:8px;align-items:center;padding:8px 0;border-bottom:1px dashed var(--mud-palette-lines-default)}
.ps-line-op{grid-template-columns:minmax(0,1fr) 140px 40px}
.ps-line-calc{text-align:right;font-size:.8125rem;line-height:1.3;color:var(--mud-palette-text-secondary);font-variant-numeric:tabular-nums}
.ps-line-calc b{color:var(--mud-palette-text-primary)}
.ps-sum{display:flex;justify-content:space-between;gap:10px;padding:6px 0;font-size:.875rem}
.ps-sum.is-total{margin-top:4px;padding-top:10px;border-top:1px solid var(--mud-palette-lines-default);font-size:1.0625rem;font-weight:700}
.ps-costbar{display:none}

/* ---------- settings, layout options, avatar pickers ---------- */
.ps-tabs{display:flex;gap:6px;width:max-content;max-width:100%;margin-bottom:14px;padding:5px;overflow-x:auto;border:1px solid var(--mud-palette-lines-default);border-radius:999px;background:var(--mud-palette-surface)}
.ps-tab{display:inline-flex;align-items:center;gap:7px;height:38px;padding:0 16px;border:0;border-radius:999px;background:transparent;color:var(--mud-palette-text-secondary);font:inherit;font-size:.875rem;font-weight:600;white-space:nowrap;cursor:pointer;transition:background-color .16s ease,color .16s ease}
.ps-tab.is-on{background:var(--mud-palette-primary);color:var(--mud-palette-primary-text)}
.ps-help{margin:0 0 12px;color:var(--mud-palette-text-secondary);font-size:.8125rem;line-height:1.55}
.ps-filebtn{position:relative;display:inline-flex;align-items:center;gap:8px;height:42px;padding:0 18px;border:1px dashed color-mix(in srgb,var(--mud-palette-primary) 65%,transparent);border-radius:var(--ps-radius);background:color-mix(in srgb,var(--mud-palette-primary) 6%,transparent);color:var(--mud-palette-primary);font-size:.875rem;font-weight:700;cursor:pointer}
.ps-filebtn:hover{background:color-mix(in srgb,var(--mud-palette-primary) 11%,transparent)}
.ps-groups{display:flex;flex-wrap:wrap;gap:6px;margin-bottom:12px}
.ps-chipbtn{height:34px;padding:0 14px;border:1px solid var(--mud-palette-lines-default);border-radius:999px;background:var(--mud-palette-surface);color:var(--mud-palette-text-secondary);font:inherit;font-size:.8125rem;font-weight:600;cursor:pointer;transition:background-color .16s ease,color .16s ease,transform .12s var(--ps-ease)}
.ps-chipbtn:active{transform:scale(.97)}
.ps-chipbtn.is-on{border-color:transparent;background:var(--mud-palette-primary);color:var(--mud-palette-primary-text)}
.ps-addrow{display:flex;gap:8px;margin-bottom:8px}
.ps-litem{display:flex;align-items:center;gap:4px;padding:5px 2px;border-bottom:1px solid var(--mud-palette-lines-default)}
.ps-litem:last-child{border-bottom:0}
.ps-litem.is-off .ps-litem-name{text-decoration:line-through;opacity:.45}
.ps-litem-name{flex:1;min-width:0;overflow:hidden;padding-left:6px;font-size:.9rem;font-weight:500;text-overflow:ellipsis}
.ps-swatches{display:flex;flex-wrap:wrap;gap:8px}
.ps-swatch{width:28px;height:28px;border:2px solid transparent;border-radius:50%;cursor:pointer;outline:0}
.ps-swatch.is-on{border-color:var(--mud-palette-text-primary);box-shadow:0 0 0 2px var(--mud-palette-surface) inset}
.ps-swatch-lg{width:40px;height:40px}
.ps-colors{display:flex;flex-wrap:wrap;gap:18px;margin:16px 0}
.ps-form-actions{display:flex;justify-content:flex-end;margin-top:14px}
.ps-danger{border-color:color-mix(in srgb,var(--mud-palette-error) 45%,transparent)}
.ps-code{display:block;padding:6px 10px;margin-bottom:6px;border-radius:8px;background:color-mix(in srgb,var(--mud-palette-text-primary) 7%,transparent);font:.8125rem ui-monospace,Menlo,Consolas,monospace;word-break:break-all}
.ps-fontprev{margin-top:12px;padding:12px 14px;border:1px dashed var(--mud-palette-lines-default);border-radius:var(--ps-radius);font-size:1rem}
.ps-iconpick{display:flex;flex-wrap:wrap;gap:8px}
.ps-iconpick button{display:grid;place-items:center;width:46px;height:46px;border:1.5px solid var(--mud-palette-lines-default);border-radius:14px;background:var(--mud-palette-surface);color:var(--mud-palette-text-secondary);cursor:pointer}
.ps-iconpick button.is-on{border-color:var(--mud-palette-primary);color:var(--mud-palette-primary);background:color-mix(in srgb,var(--mud-palette-primary) 10%,transparent)}
.ps-onboard{display:flex;align-items:center;gap:16px;flex-wrap:wrap;margin-top:12px}
.ps-onboard .grow{flex:1;min-width:200px;display:flex;flex-direction:column;gap:2px}
.ps-onboard-actions{display:flex;gap:8px;flex-wrap:wrap}
.ps-opts{display:grid;grid-template-columns:repeat(auto-fill,minmax(160px,1fr));gap:10px}
.ps-opt{display:flex;flex-direction:column;align-items:flex-start;gap:4px;padding:10px;border:1.5px solid var(--mud-palette-lines-default);border-radius:14px;background:var(--mud-palette-surface);color:inherit;font:inherit;text-align:left;cursor:pointer;transition:border-color .16s ease,background-color .16s ease,transform .12s var(--ps-ease)}
.ps-opt:active{transform:scale(.98)}
.ps-opt.is-on{border-color:var(--mud-palette-primary);background:color-mix(in srgb,var(--mud-palette-primary) 8%,var(--mud-palette-surface))}
.ps-opt small{color:var(--mud-palette-text-secondary);font-size:.75rem;line-height:1.35}
.ps-opt-rec{padding:1px 8px;border-radius:999px;background:color-mix(in srgb,var(--mud-palette-success) 16%,transparent);color:var(--mud-palette-success);font-size:.625rem;font-weight:700;letter-spacing:.03em;text-transform:uppercase}
.ps-opt-pic{position:relative;display:block;width:100%;height:58px;margin-bottom:6px;overflow:hidden;border-radius:8px;background:color-mix(in srgb,var(--mud-palette-text-primary) 6%,transparent)}
.ps-opt-pic::before,.ps-opt-pic::after{content:"";position:absolute;border-radius:4px}
.ps-opt-pic::after{background:color-mix(in srgb,var(--mud-palette-text-primary) 18%,transparent)}
.ps-pic-sidebar::before{left:0;top:0;bottom:0;width:30%;border-radius:0;background:var(--mud-palette-primary)}
.ps-pic-sidebar::after{left:38%;right:8px;top:10px;height:10px}
.ps-pic-rail::before{left:0;top:0;bottom:0;width:11%;border-radius:0;background:var(--mud-palette-primary)}
.ps-pic-rail::after{left:20%;right:8px;top:10px;height:10px}
.ps-pic-top::before{left:0;right:0;top:0;height:16px;border-radius:0;background:var(--mud-palette-primary)}
.ps-pic-top::after{left:8px;right:8px;top:26px;height:10px}
.ps-pic-drawer::before{left:7px;top:6px;width:16px;height:10px;background:var(--mud-palette-primary)}
.ps-pic-drawer::after{left:8px;right:8px;top:26px;height:10px}
.ps-pic-bottom::before{left:0;right:0;bottom:0;height:14px;border-radius:0;background:var(--mud-palette-primary)}
.ps-pic-bottom::after{left:8px;right:8px;top:10px;height:10px}

/* ---------- report builder ---------- */
.ps-builder{display:grid;grid-template-columns:minmax(300px,390px) minmax(0,1fr);gap:12px;align-items:start;margin-top:12px}
.ps-preview-card{position:sticky;top:calc(var(--ps-top-h) + 12px)}
.ps-report-frame{display:block;width:100%;height:72dvh;border:1px solid var(--mud-palette-lines-default);border-radius:var(--ps-radius);background:#fff}

/* ---------- welcome setup ---------- */
.ps-welcome-host{min-height:100dvh}
.ps-wz{max-width:560px;margin:0 auto;min-height:100dvh;display:flex;flex-direction:column;padding:16px 16px calc(16px + env(safe-area-inset-bottom))}
.ps-wz-top{display:flex;align-items:center;gap:10px;padding:4px 0 12px}
.ps-wz-skip{border:0;background:transparent;color:var(--mud-palette-text-secondary);font:inherit;font-size:.875rem;font-weight:600;cursor:pointer;padding:8px}
.ps-wz-progress{height:4px;margin-bottom:18px;overflow:hidden;border-radius:4px;background:var(--mud-palette-lines-default)}
.ps-wz-progress>i{display:block;height:100%;border-radius:4px;background:linear-gradient(90deg,var(--mud-palette-primary),var(--mud-palette-secondary));transition:width .35s var(--ps-ease)}
.ps-wz-card{flex:1;display:flex;flex-direction:column;gap:14px;animation:ps-fade .25s var(--ps-ease) both}
.ps-wz-hero{flex:1;display:flex;flex-direction:column;align-items:center;justify-content:center;gap:12px;text-align:center}
.ps-wz-title{margin:0;font-size:1.625rem;font-weight:800;letter-spacing:-.02em}
.ps-wz-sub{margin:4px 0 0;color:var(--mud-palette-text-secondary);font-size:.9375rem;line-height:1.5}
.ps-wz-actions{display:flex;gap:10px;margin-top:auto;padding-top:14px}
.ps-wz-actions .mud-button-root{flex:1;height:48px}
.ps-wz-done{display:grid;place-items:center;width:84px;height:84px;border-radius:50%;color:#fff;background:linear-gradient(140deg,var(--mud-palette-success),color-mix(in srgb,var(--mud-palette-success) 60%,#000));box-shadow:0 16px 30px -14px var(--mud-palette-success)}
.ps-choice{display:flex;align-items:center;gap:12px;width:100%;padding:12px 14px;border:1.5px solid var(--mud-palette-lines-default);border-radius:14px;background:var(--mud-palette-surface);color:inherit;font:inherit;text-align:left;cursor:pointer;transition:border-color .16s ease,background-color .16s ease,transform .12s var(--ps-ease)}
.ps-choice:active{transform:scale(.98)}
.ps-choice.is-on{border-color:var(--mud-palette-primary);background:color-mix(in srgb,var(--mud-palette-primary) 8%,var(--mud-palette-surface))}
.ps-choice>span{display:flex;flex-direction:column;gap:2px}
.ps-choice small{color:var(--mud-palette-text-secondary);font-size:.75rem}

/* ---------- error bar ---------- */
#blazor-error-ui{color-scheme:light only;background:lightyellow;color:#000;bottom:0;box-shadow:0 -1px 2px rgba(0,0,0,.2);display:none;left:0;padding:.6rem 1.25rem .7rem;position:fixed;width:100%;z-index:1000}
#blazor-error-ui .dismiss{cursor:pointer;position:absolute;right:.75rem;top:.5rem}

/* ================= DESKTOP (1200px and up) ================= */
@media (min-width:1200px){
  .ps-content{padding:24px 24px var(--ps-pad-b)}
  .ps-shell:is(.nd-sidebar,.nd-rail){display:grid;grid-template-columns:var(--ps-side-w) minmax(0,1fr)}
  .ps-shell:is(.nd-rail,.nd-sidebar.is-collapsed){grid-template-columns:var(--ps-rail-w) minmax(0,1fr)}
  .ps-shell:is(.nd-sidebar,.nd-rail) .ps-sb{display:flex}
  .ps-shell:is(.nd-sidebar,.nd-rail) .ps-hdr-brand{display:none}
  .ps-shell:is(.nd-rail,.nd-sidebar.is-collapsed) .ps-sb :is(.ps-sb-name,.ps-nl-text,.ps-sb-label,.ps-sb-today,.ps-sb-collapse-text){display:none}
  .ps-shell:is(.nd-rail,.nd-sidebar.is-collapsed) .ps-sb .ps-nl{justify-content:center;padding:6px}
  .ps-shell:is(.nd-rail,.nd-sidebar.is-collapsed) .ps-sb .ps-sb-brand{justify-content:center;padding-inline:0}
  .ps-shell:is(.nd-rail,.nd-sidebar.is-collapsed) .ps-sb .ps-nl-badge{position:absolute;top:1px;right:4px;min-width:16px;height:16px;padding:0 4px;font-size:.5625rem}
  .ps-shell.nd-rail .ps-sb-collapse{display:none}
  .ps-shell.nd-top .ps-topnav{display:flex}
  .ps-shell.nd-drawer .ps-burger{display:grid}
  .ps-hdr{padding:0 22px}
}

/* ================= TABLET (600px to 1199px) ================= */
@media (min-width:600px) and (max-width:1199.98px){
  .ps-content{padding:18px 18px var(--ps-pad-b)}
  .ps-col-lg{display:none}
  .ps-s8{grid-column:span 12}
  .ps-s4{grid-column:span 6}
  .ps-sticky{position:static}
  .ps-builder{grid-template-columns:minmax(0,1fr)}
  .ps-preview-card{position:static}
  .ps-shell:is(.nt-sidebar,.nt-rail){display:grid;grid-template-columns:var(--ps-side-w) minmax(0,1fr)}
  .ps-shell:is(.nt-rail,.nt-sidebar.is-collapsed){grid-template-columns:var(--ps-rail-w) minmax(0,1fr)}
  .ps-shell:is(.nt-sidebar,.nt-rail) .ps-sb{display:flex}
  .ps-shell:is(.nt-sidebar,.nt-rail) .ps-hdr-brand{display:none}
  .ps-shell:is(.nt-rail,.nt-sidebar.is-collapsed) .ps-sb :is(.ps-sb-name,.ps-nl-text,.ps-sb-label,.ps-sb-today,.ps-sb-collapse-text){display:none}
  .ps-shell:is(.nt-rail,.nt-sidebar.is-collapsed) .ps-sb .ps-nl{justify-content:center;padding:6px}
  .ps-shell:is(.nt-rail,.nt-sidebar.is-collapsed) .ps-sb .ps-sb-brand{justify-content:center;padding-inline:0}
  .ps-shell:is(.nt-rail,.nt-sidebar.is-collapsed) .ps-sb .ps-nl-badge{position:absolute;top:1px;right:4px;min-width:16px;height:16px;padding:0 4px;font-size:.5625rem}
  .ps-shell.nt-rail .ps-sb-collapse{display:none}
  .ps-shell.nt-top .ps-topnav{display:flex}
  .ps-shell.nt-drawer .ps-burger{display:grid}
  .ps-shell.nt-bottom{--ps-bottom-h:var(--ps-bnav-h);--ps-pad-b:calc(var(--ps-bnav-h) + env(safe-area-inset-bottom) + 24px)}
  .ps-shell.nt-bottom .ps-bnav{display:grid}
  .ps-shell.nt-bottom.fab-on .ps-fab{display:grid}
  .ps-shell.nt-bottom.fab-on{--ps-pad-b:calc(var(--ps-bnav-h) + env(safe-area-inset-bottom) + 90px)}
}

/* ================= PHONE (under 600px) ================= */
@media (max-width:599.98px){
  .ps-hide-phone{display:none!important}
  .ps-col-lg{display:none}
  .ps-s8,.ps-s4{grid-column:span 12}
  .ps-sticky{position:static}
  .ps-builder{grid-template-columns:minmax(0,1fr)}
  .ps-preview-card{position:static}
  .ps-report-frame{height:62dvh}
  .ps-shell.np-bottom{--ps-bottom-h:var(--ps-bnav-h);--ps-pad-b:calc(var(--ps-bnav-h) + env(safe-area-inset-bottom) + 16px)}
  .ps-shell.np-bottom .ps-bnav{display:grid}
  .ps-shell.np-bottom.fab-on{--ps-pad-b:calc(var(--ps-bnav-h) + env(safe-area-inset-bottom) + 90px)}
  .ps-shell:not(.np-bottom).fab-on{--ps-pad-b:calc(env(safe-area-inset-bottom) + 90px)}
  .ps-shell.fab-on .ps-fab{display:grid}
  .ps-shell.np-top .ps-topnav{display:flex}
  .ps-shell.np-drawer .ps-burger{display:grid}
  .ps-content{padding:12px 12px var(--ps-pad-b)}
  .ps-title{font-size:1.25rem}
  .ps-hdr-title span{display:none}
  .ps-hdr-title b{font-size:1rem}

  /* dropdowns become bottom sheets on phones */
  .ps-dd-backdrop{background:rgba(0,0,0,.45)}
  .ps-dd,.ps-dd.left{position:fixed;left:0;right:0;top:auto;bottom:0;width:auto;max-height:82dvh;padding:8px 12px calc(16px + env(safe-area-inset-bottom));border-width:1px 0 0;border-radius:20px 20px 0 0;transform-origin:bottom;animation:ps-sheet-up .24s var(--ps-ease)}

  /* tables become cards */
  .ps-tablewrap{display:none}
  .ps-mlist{display:flex}
  .ps-toolbar .ps-sel,.ps-toolbar .ps-seg-group,.ps-toolbar .ps-period{flex:1 1 100%}
  .ps-sel{min-width:0;flex:1 1 0}
  .ps-seg{flex:1}
  .ps-input,.ps-field .ps-select{font-size:16px}
  .mud-input>input.mud-input-root,.mud-input>textarea.mud-input-root{font-size:16px}
  .ps-bar{grid-template-columns:90px 1fr auto}
  .ps-row{padding:10px 12px}
  .ps-row-right{flex-direction:column;align-items:flex-end;gap:0}
  .ps-chart{gap:3px}
  .ps-chart-bars{height:104px}
  .ps-line{grid-template-columns:minmax(0,1fr) 96px 40px}
  .ps-line .ps-line-main{grid-column:1/-1}
  .ps-line-op{grid-template-columns:minmax(0,1fr) 110px 40px}
  .ps-has-costbar{padding-bottom:72px}
  .ps-costbar{display:flex;justify-content:space-between;gap:12px;position:fixed;left:8px;right:8px;z-index:25;bottom:calc(var(--ps-bottom-h) + env(safe-area-inset-bottom) + 8px);padding:10px 14px;border:1px solid var(--mud-palette-lines-default);border-radius:var(--ps-radius);background:var(--mud-palette-surface);box-shadow:0 8px 24px rgba(0,0,0,.18);font-size:.875rem}
  .mud-dialog-container{align-items:flex-end}
  .mud-dialog{margin:0!important;width:100%!important;max-width:100%!important;max-height:92dvh;border-radius:calc(var(--ps-radius) + 6px) calc(var(--ps-radius) + 6px) 0 0}

  /* dashboard on phones: slim hero, swipeable KPI cards, optional extra insights */
  .ps-phone-only{display:flex}
  .ps-more-toggle{display:flex}
  .ps-insights:not(.is-open){display:none}
  .ps-hero{flex-direction:row;align-items:center;gap:12px;padding:14px 16px}
  .ps-hero-title{margin:2px 0 10px;font-size:1.2rem}
  .ps-hero-actions{gap:6px}
  .ps-hbtn{height:36px;padding:0 12px;font-size:.8125rem}
  .ps-hero-side{flex-direction:column;gap:6px}
  .ps-ring{width:64px;height:64px}
  .ps-ring::before{inset:7px}
  .ps-ring span{font-size:.8125rem}
  .ps-hero-goal{align-items:center;text-align:center}
  .ps-hero-goal b{font-size:.9375rem}
  .ps-hero-goal .ps-hero-eyebrow,.ps-hero-goal-sub{display:none}
  .ps-kpis{display:flex;grid-auto-rows:auto;gap:10px;margin:0 -12px;padding:2px 12px 8px;overflow-x:auto;scroll-snap-type:x mandatory;scrollbar-width:none}
  .ps-kpis::-webkit-scrollbar{display:none}
  .ps-kpis>*{flex:0 0 66%;scroll-snap-align:start}
  .ps-dash{gap:10px}
  .ps-card{padding:12px 14px}
  .ps-wz-title{font-size:1.4rem}
}

/* ================= extras ================= */
@media (max-width:1199.98px){.ps-hero-side{flex-shrink:0}}
.ps-native .ps-card,.ps-native .ps-tablewrap,.ps-native .ps-rowlist,.ps-native .ps-mcard{box-shadow:0 1px 2px rgba(16,24,40,.06)}
.ps-native .ps-content>*{animation-duration:.1s}
@media (hover:hover){.ps-card{transition:box-shadow .2s ease,border-color .2s ease}}
@media (prefers-reduced-motion:reduce){
  .ps-content>*,.ps-skel,.ps-dd,.ps-sheet,.ps-backdrop,.ps-drawer,.ps-wz-card{animation:none}
  .ps-fab,.ps-wz-progress>i{transition:none}
}

/* ---------- print ---------- */
@media print{
  .ps-sb,.ps-hdr,.ps-bnav,.ps-topnav,.ps-drawer,.ps-fab,.ps-noprint,#blazor-error-ui{display:none!important}
  .ps-shell{display:block!important}
  .ps-content{max-width:none;padding:0}
  .ps-content>*{animation:none}
  html,body{background:#fff!important;color:#000!important}
  body::before{display:none}
  .ps-card{background:#fff!important;color:#000!important;border-color:#ccc!important;break-inside:avoid;box-shadow:none}
  .ps-dash{display:block}
  .ps-dash>*{margin-bottom:10px}
}
'@

# keep the backup folder out of Git
$gi = Join-Path $root ".gitignore"
if ((Test-Path $gi) -and -not ((Get-Content $gi -Raw) -match "_backup")) { Add-Content $gi "`n_backup/" }

Get-ChildItem $root -Recurse -Directory -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -in 'bin','obj','.vs' } |
    ForEach-Object { Remove-Item $_.FullName -Recurse -Force -ErrorAction SilentlyContinue }

Write-Host "`nDone. Your previous versions of the replaced files are in: $backupDir" -ForegroundColor Green
Write-Host "Next: build from the command line (Step 3 in the guide), then open the solution." -ForegroundColor Green
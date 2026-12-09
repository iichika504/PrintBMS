$ErrorActionPreference = "Stop"
$root   = $PSScriptRoot
$shared = Join-Path $root "PrintShop.Shared"
foreach ($f in "$shared\Services\ReportHtml.cs", "$shared\Services\ImportTools.cs", "$shared\Components\Pages\Import.razor", "$shared\Data\AppDbContext.cs") {
    if (-not (Test-Path $f)) { throw "Missing $f - apply fix-phase1.ps1 (and earlier updates) first." }
}
if (Get-Process devenv -ErrorAction SilentlyContinue) { throw "Close Visual Studio first." }

$backupDir = Join-Path $root ("_backup\phase2-" + (Get-Date -Format "yyyyMMdd-HHmmss"))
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

Write-Host "`n[1/5] Streaming Excel reader"
Write-File "$shared\Services\XlsxWorkbook.cs" @'
using System.Globalization;
using System.IO.Compression;
using System.Text;
using System.Xml;

namespace PrintShop.Services;

/// <summary>
/// Minimal streaming .xlsx reader. It reads rows one at a time and the caller stops when it has enough,
/// so a sheet saved with a million empty formatted rows costs nothing.
/// </summary>
public sealed class XlsxWorkbook : IDisposable
{
    private const string RelNs = "http://schemas.openxmlformats.org/officeDocument/2006/relationships";
    private readonly ZipArchive _zip;
    private readonly Dictionary<string, string> _sheets = new(StringComparer.OrdinalIgnoreCase);
    private List<string>? _shared;

    public XlsxWorkbook(Stream stream)
    {
        _zip = new ZipArchive(stream, ZipArchiveMode.Read, leaveOpen: true);

        var rels = new Dictionary<string, string>();
        var relEntry = _zip.GetEntry("xl/_rels/workbook.xml.rels");
        if (relEntry is not null)
        {
            using var rs = relEntry.Open();
            using var rr = XmlReader.Create(rs, Settings());
            while (rr.Read())
            {
                if (rr.NodeType != XmlNodeType.Element || rr.LocalName != "Relationship") continue;
                var id = rr.GetAttribute("Id");
                var target = rr.GetAttribute("Target");
                if (id is not null && target is not null) rels[id] = target;
            }
        }

        var wb = _zip.GetEntry("xl/workbook.xml") ?? throw new InvalidDataException("This is not an Excel (.xlsx) file.");
        using var ws = wb.Open();
        using var wr = XmlReader.Create(ws, Settings());
        while (wr.Read())
        {
            if (wr.NodeType != XmlNodeType.Element || wr.LocalName != "sheet") continue;
            var name = wr.GetAttribute("name");
            var rid = wr.GetAttribute("id", RelNs);
            if (name is null || rid is null || !rels.TryGetValue(rid, out var target)) continue;
            _sheets[name.Trim()] = target.StartsWith('/') ? target.TrimStart('/') : "xl/" + target;
        }
    }

    public bool HasSheet(string name) => _sheets.ContainsKey(name.Trim());

    private static XmlReaderSettings Settings() => new() { DtdProcessing = DtdProcessing.Prohibit };

    private static string ColumnOf(string? cellRef)
    {
        if (string.IsNullOrEmpty(cellRef)) return "";
        var i = 0;
        while (i < cellRef.Length && char.IsLetter(cellRef[i])) i++;
        return cellRef[..i].ToUpperInvariant();
    }

    private static List<string> LoadShared(ZipArchive zip)
    {
        var list = new List<string>();
        var entry = zip.GetEntry("xl/sharedStrings.xml");
        if (entry is null) return list;

        using var s = entry.Open();
        using var r = XmlReader.Create(s, Settings());
        StringBuilder? sb = null;
        r.Read();
        while (!r.EOF)
        {
            if (r.NodeType == XmlNodeType.Element)
            {
                if (r.LocalName == "si")
                {
                    if (r.IsEmptyElement) list.Add("");
                    else sb = new StringBuilder();
                    r.Read();
                    continue;
                }
                if (r.LocalName == "rPh") { r.Skip(); continue; }          // phonetic helper text
                if (r.LocalName == "t" && sb is not null) { sb.Append(r.ReadElementContentAsString()); continue; }
            }
            else if (r.NodeType == XmlNodeType.EndElement && r.LocalName == "si" && sb is not null)
            {
                list.Add(sb.ToString());
                sb = null;
            }
            r.Read();
        }
        return list;
    }

    private object? ToValue(string type, string text)
    {
        switch (type)
        {
            case "s": return int.TryParse(text, out var idx) && idx >= 0 && idx < _shared!.Count ? _shared[idx] : null;
            case "str": return text;
            case "e": return null;
            case "b": return text == "1";
            default: return double.TryParse(text, NumberStyles.Float, CultureInfo.InvariantCulture, out var d) ? d : text;
        }
    }

    /// <summary>Rows of one sheet as column-letter to value. Dates arrive as Excel serial numbers (double).</summary>
    public IEnumerable<Dictionary<string, object?>> ReadRows(string sheetName)
    {
        if (!_sheets.TryGetValue(sheetName.Trim(), out var path)) yield break;
        var entry = _zip.GetEntry(path);
        if (entry is null) yield break;
        _shared ??= LoadShared(_zip);

        using var stream = entry.Open();
        using var r = XmlReader.Create(stream, Settings());

        Dictionary<string, object?>? row = null;
        var col = "";
        var type = "";
        object? value = null;
        var hasValue = false;
        var inCell = false;
        var inline = new StringBuilder();

        r.Read();
        while (!r.EOF)
        {
            if (r.NodeType == XmlNodeType.Element)
            {
                var name = r.LocalName;
                if (name == "row")
                {
                    row = new Dictionary<string, object?>();
                    if (r.IsEmptyElement) { yield return row; row = null; }
                }
                else if (name == "c" && row is not null)
                {
                    col = ColumnOf(r.GetAttribute("r"));
                    type = r.GetAttribute("t") ?? "";
                    inline.Clear();
                    value = null;
                    hasValue = false;
                    inCell = !r.IsEmptyElement;
                }
                else if (name == "f") { r.Skip(); continue; }              // formula text is not a value
                else if (name == "v" && inCell)
                {
                    value = ToValue(type, r.ReadElementContentAsString());
                    hasValue = true;
                    continue;
                }
                else if (name == "t" && inCell && type == "inlineStr")
                {
                    inline.Append(r.ReadElementContentAsString());
                    hasValue = true;
                    continue;
                }
            }
            else if (r.NodeType == XmlNodeType.EndElement)
            {
                if (r.LocalName == "c" && inCell)
                {
                    if (type == "inlineStr") value = inline.ToString();
                    if (hasValue && row is not null && col.Length > 0 && !(value is string s && s.Length == 0)) row[col] = value;
                    inCell = false;
                }
                else if (r.LocalName == "row" && row is not null)
                {
                    yield return row;
                    row = null;
                }
            }
            r.Read();
        }
    }

    public void Dispose() => _zip.Dispose();
}
'@

Write-Host "`n[2/5] Importer (reads your template)"
Write-File "$shared\Services\ExcelImportService.cs" @'
using System.Globalization;
using System.Text.RegularExpressions;
using Microsoft.EntityFrameworkCore;
using PrintShop.Data;
using PrintShop.Data.Entities;

namespace PrintShop.Services;

public sealed record ImportPreview(List<Material> Materials, List<Sale> Sales, List<Expense> Expenses, List<string> Notes)
{
    public int Total => Materials.Count + Sales.Count + Expenses.Count;
}

public sealed record ImportResult(int Materials, int Sales, int Expenses, int Skipped);

public class ExcelImportService(IDbContextFactory<AppDbContext> factory)
{
    private const int IdleLimit = 100;      // stop after this many rows without any key data
    private const int RowLimit = 50000;

    private sealed class SheetData
    {
        public List<Dictionary<string, object?>> Rows { get; init; } = new();
        public Dictionary<string, string> Cols { get; init; } = new();   // normalized header -> column letter
    }

    private static readonly (string Canon, string[] Others)[] MaterialAliases =
        { ("MATERIAL'S NAME", new[] { "MATERIAL NAME", "MATERIALS NAME", "ITEM NAME" }) };
    private static readonly (string Canon, string[] Others)[] SaleAliases =
    {
        ("NAME", new[] { "CUSTOMER", "CUSTOMER NAME" }),
        ("ORDER", new[] { "ORDER NAME", "PRODUCT", "SERVICE" }),
        ("DATE", new[] { "ORDER DATE", "DATE OF SALE" })
    };
    private static readonly (string Canon, string[] Others)[] ExpenseAliases =
    {
        ("EXPENSE NAME", new[] { "ITEM", "ITEM NAME", "DESCRIPTION" }),
        ("COST", new[] { "UNIT COST" })
    };

    // ---------------------------------------------------------------- parse
    public Task<ImportPreview> ParseAsync(byte[] data) => Task.Run(() => Parse(data));

    private static ImportPreview Parse(byte[] data)
    {
        var notes = new List<string>();
        var materials = new List<Material>();
        var sales = new List<Sale>();
        var expenses = new List<Expense>();

        using var ms = new MemoryStream(data);
        XlsxWorkbook? wb = null;
        try
        {
            wb = new XlsxWorkbook(ms);

            var m = Load(wb, new[] { "LIST OF MATERIALS", "MATERIALS", "MATERIAL LIST" },
                new[] { "MATERIAL'S NAME", "QTY", "PRICE" }, MaterialAliases, notes);
            if (m is not null)
            {
                foreach (var row in m.Rows)
                {
                    var name = Str(Cell(row, m.Cols, "MATERIAL'S NAME"));
                    if (name is null) continue;
                    var qty = Dec(Cell(row, m.Cols, "QTY"));
                    materials.Add(new Material
                    {
                        Name = name,
                        Category = Str(Cell(row, m.Cols, "CATEGORY")),
                        Type = Str(Cell(row, m.Cols, "TYPE")),
                        Size = Str(Cell(row, m.Cols, "SIZE")),
                        Brand = Str(Cell(row, m.Cols, "BRAND")),
                        PackQty = qty > 0 ? qty : 1,
                        PackPrice = Dec(Cell(row, m.Cols, "PRICE")),
                        InitialStock = Dec(Cell(row, m.Cols, "INITIAL STOCK")),
                        UsedStock = Dec(Cell(row, m.Cols, "USED STOCK")),
                        WhereBought = Str(Cell(row, m.Cols, "WYP")),
                        SupplierLink = Str(Cell(row, m.Cols, "SUPPLIER LINK"))
                    });
                }
            }

            var s = Load(wb, new[] { "SALES" }, new[] { "NAME", "ORDER", "DATE" }, SaleAliases, notes);
            if (s is not null)
            {
                var skipped = 0;
                foreach (var row in s.Rows)
                {
                    var customer = Str(Cell(row, s.Cols, "NAME"));
                    var order = Str(Cell(row, s.Cols, "ORDER"));
                    if (customer is null && order is null) continue;          // empty template row

                    var date = ToDate(Cell(row, s.Cols, "DATE"));
                    if (date is null || order is null) { skipped++; continue; }

                    sales.Add(new Sale
                    {
                        CustomerName = customer ?? "WALK-IN",
                        OrderName = order,
                        Quantity = (int)Math.Max(1, Math.Round(Dec(Cell(row, s.Cols, "QTY")))),
                        UnitPrice = Dec(Cell(row, s.Cols, "PRICE")),
                        Status = ToStatus(Str(Cell(row, s.Cols, "NP/P"))),
                        PaymentMode = Str(Cell(row, s.Cols, "MOP")),
                        Date = date.Value,
                        Seller = Str(Cell(row, s.Cols, "SELLER")),
                        ProductType = Str(Cell(row, s.Cols, "PRODUCT TYPE")),
                        Remark = Str(Cell(row, s.Cols, "REMARK"))
                    });
                }
                if (skipped > 0) notes.Add(skipped + " sales row(s) had no date or order and were skipped.");
            }

            var e = Load(wb, new[] { "EXPENSES", "EXPENSE" }, new[] { "EXPENSE NAME", "COST", "DATE" }, ExpenseAliases, notes);
            if (e is not null)
            {
                var skipped = 0;
                foreach (var row in e.Rows)
                {
                    var name = Str(Cell(row, e.Cols, "EXPENSE NAME"));
                    if (name is null) continue;
                    if (name.StartsWith("TOTAL", StringComparison.OrdinalIgnoreCase)) continue;   // the TOTAL line of the sheet

                    var date = ToDate(Cell(row, e.Cols, "DATE"));
                    if (date is null) { skipped++; continue; }

                    expenses.Add(new Expense
                    {
                        Name = name,
                        ExpenseType = Str(Cell(row, e.Cols, "EXPENSE TYPE")),
                        Quantity = (int)Math.Max(1, Math.Round(Dec(Cell(row, e.Cols, "QTY")))),
                        UnitCost = Dec(Cell(row, e.Cols, "COST")),
                        Date = date.Value,
                        PaymentMode = Str(Cell(row, e.Cols, "MOP")),
                        PurchasedBy = Str(Cell(row, e.Cols, "PURCHASED BY")),
                        Supplier = Str(Cell(row, e.Cols, "SUPPLIER")),
                        Remark = Str(Cell(row, e.Cols, "REMARK"))
                    });
                }
                if (skipped > 0) notes.Add(skipped + " expense row(s) had no date and were skipped.");
            }
        }
        catch (Exception ex) when (ex is InvalidDataException or System.Xml.XmlException or IOException)
        {
            notes.Add("That file couldn't be read as an Excel (.xlsx) workbook: " + ex.Message);
        }
        finally
        {
            wb?.Dispose();
        }

        return new ImportPreview(materials, sales, expenses, notes);
    }

    // ---------------------------------------------------------------- commit
    public async Task<ImportResult> CommitAsync(ImportPreview p, bool doMaterials, bool doSales, bool doExpenses)
    {
        await using var db = await factory.CreateDbContextAsync();
        int nm = 0, ns = 0, ne = 0, skipped = 0;

        var lookups = (await db.LookupItems.ToListAsync())
            .GroupBy(x => x.GroupName).ToDictionary(g => g.Key, g => g.ToList());

        string? Canon(string group, string? value)
        {
            if (string.IsNullOrWhiteSpace(value)) return null;
            value = value.Trim();
            if (!lookups.TryGetValue(group, out var list)) { list = new List<LookupItem>(); lookups[group] = list; }
            var hit = list.FirstOrDefault(x => string.Equals(x.Value, value, StringComparison.OrdinalIgnoreCase));
            if (hit is not null) return hit.Value;

            var item = new LookupItem { GroupName = group, Value = value, SortOrder = list.Count == 0 ? 0 : list.Max(x => x.SortOrder) + 1 };
            list.Add(item);
            db.LookupItems.Add(item);
            return value;
        }

        if (doMaterials)
        {
            var have = (await db.Materials.AsNoTracking().Select(x => x.Name).ToListAsync())
                .Select(n => n.Trim().ToUpperInvariant()).ToHashSet();

            foreach (var x in p.Materials)
            {
                if (!have.Add(x.Name.Trim().ToUpperInvariant())) { skipped++; continue; }
                x.Category = Canon(LookupGroups.MaterialCategory, x.Category);
                x.Type = Canon(LookupGroups.MaterialType, x.Type);
                x.Size = Canon(LookupGroups.PaperSize, x.Size);
                x.WhereBought = Canon(LookupGroups.PurchasedFrom, x.WhereBought);
                db.Materials.Add(x);
                nm++;
            }
        }

        if (doSales)
        {
            var rows = await db.Sales.AsNoTracking()
                .Select(x => new { x.Date, x.CustomerName, x.OrderName, x.Quantity, x.UnitPrice }).ToListAsync();
            var have = rows.Select(x => Key(x.Date, x.CustomerName, x.OrderName, x.Quantity, x.UnitPrice)).ToHashSet();

            foreach (var x in p.Sales)
            {
                if (!have.Add(Key(x.Date, x.CustomerName, x.OrderName, x.Quantity, x.UnitPrice))) { skipped++; continue; }
                x.Seller = Canon(LookupGroups.Seller, x.Seller);
                x.PaymentMode = Canon(LookupGroups.PaymentMode, x.PaymentMode);
                x.ProductType = Canon(LookupGroups.ProductType, x.ProductType);
                db.Sales.Add(x);
                ns++;
            }
        }

        if (doExpenses)
        {
            var rows = await db.Expenses.AsNoTracking()
                .Select(x => new { x.Date, x.Name, x.Quantity, x.UnitCost }).ToListAsync();
            var have = rows.Select(x => Key(x.Date, x.Name, "", x.Quantity, x.UnitCost)).ToHashSet();

            foreach (var x in p.Expenses)
            {
                if (!have.Add(Key(x.Date, x.Name, "", x.Quantity, x.UnitCost))) { skipped++; continue; }
                x.ExpenseType = Canon(LookupGroups.ExpenseType, x.ExpenseType);
                x.PaymentMode = Canon(LookupGroups.PaymentMode, x.PaymentMode);
                x.PurchasedBy = Canon(LookupGroups.Seller, x.PurchasedBy);
                x.Supplier = Canon(LookupGroups.PurchasedFrom, x.Supplier);
                db.Expenses.Add(x);
                ne++;
            }
        }

        if (nm + ns + ne > 0 && !await db.AppSettings.AnyAsync(a => a.Key == "demo-off"))
            db.AppSettings.Add(new AppSetting { Key = "demo-off", Value = "1" });

        await db.SaveChangesAsync();
        return new ImportResult(nm, ns, ne, skipped);
    }

    // ---------------------------------------------------------------- helpers
    private static string Key(DateTime date, string a, string b, int qty, decimal price) =>
        string.Join("|", date.ToString("yyyyMMdd", CultureInfo.InvariantCulture), a.Trim().ToUpperInvariant(),
            b.Trim().ToUpperInvariant(), qty, price.ToString("0.##", CultureInfo.InvariantCulture));

    private static SheetData? Load(XlsxWorkbook wb, string[] sheetNames, string[] required,
        (string Canon, string[] Others)[] aliases, List<string> notes)
    {
        var found = sheetNames.FirstOrDefault(wb.HasSheet);
        if (found is null)
        {
            notes.Add("Sheet \"" + sheetNames[0] + "\" was not found - skipped.");
            return null;
        }

        Dictionary<string, string>? cols = null;
        var rows = new List<Dictionary<string, object?>>();
        var idle = 0;
        var scanned = 0;

        foreach (var row in wb.ReadRows(found))
        {
            if (cols is null)
            {
                if (row.Count == 0) continue;
                if (++scanned > 25) break;                       // header must be near the top
                var map = HeaderMap(row, aliases);
                if (required.All(map.ContainsKey)) cols = map;
                continue;
            }

            var meaningful = required.Any(h => cols.TryGetValue(h, out var letter) && row.TryGetValue(letter, out var v) && !IsBlank(v));
            if (meaningful) idle = 0;
            else if (++idle >= IdleLimit) break;                 // empty template rows: stop reading

            if (row.Count > 0) rows.Add(row);
            if (rows.Count >= RowLimit) break;
        }

        if (cols is null)
        {
            notes.Add("Sheet \"" + found + "\": couldn't find the header row - skipped.");
            return null;
        }
        return new SheetData { Rows = rows, Cols = cols };
    }

    private static Dictionary<string, string> HeaderMap(Dictionary<string, object?> row, (string Canon, string[] Others)[] aliases)
    {
        var map = new Dictionary<string, string>();
        foreach (var (letter, value) in row)
        {
            if (value is not string s) continue;
            var h = Norm(s);
            if (h.Length > 0 && !map.ContainsKey(h)) map[h] = letter;
        }
        foreach (var (canon, others) in aliases)
        {
            if (map.ContainsKey(canon)) continue;
            foreach (var other in others)
            {
                if (map.TryGetValue(other, out var letter)) { map[canon] = letter; break; }
            }
        }
        return map;
    }

    private static bool IsBlank(object? v) => v is null || (v is string s && string.IsNullOrWhiteSpace(s));

    private static string Norm(string? s) =>
        s is null ? "" : Regex.Replace(s.Replace('\u2019', '\'').Trim().ToUpperInvariant(), @"\s+", " ");

    private static object? Cell(Dictionary<string, object?> row, Dictionary<string, string> cols, string name) =>
        cols.TryGetValue(name, out var letter) && row.TryGetValue(letter, out var v) ? v : null;

    private static string? Str(object? v)
    {
        var s = v is double d ? d.ToString("0.########", CultureInfo.InvariantCulture) : Convert.ToString(v, CultureInfo.InvariantCulture);
        s = s?.Trim();
        return string.IsNullOrEmpty(s) ? null : s;
    }

    private static decimal Dec(object? v)
    {
        switch (v)
        {
            case null: return 0;
            case double d: return double.IsFinite(d) ? (decimal)d : 0;
            case bool b: return b ? 1 : 0;
            case string s:
                var clean = Regex.Replace(s, @"[^\d.\-]", "");
                return decimal.TryParse(clean, NumberStyles.Number | NumberStyles.AllowLeadingSign,
                    CultureInfo.InvariantCulture, out var parsed) ? parsed : 0;
            default: return 0;
        }
    }

    private static DateTime? ToDate(object? v)
    {
        switch (v)
        {
            case double d when d > 20000 && d < 80000: return DateTime.FromOADate(d).Date;
            case string s when DateTime.TryParse(s, CultureInfo.InvariantCulture, DateTimeStyles.None, out var p): return p.Date;
            default: return null;
        }
    }

    private static PaymentStatus ToStatus(string? s)
    {
        var t = (s ?? "").Trim().ToUpperInvariant();
        return t is "NP" or "N/P" or "NOT PAID" or "NOTPAID" or "UNPAID" ? PaymentStatus.NotPaid : PaymentStatus.Paid;
    }
}
'@

Write-Host "`n[3/5] Excel export (same sheets and columns as your workbook)"
Write-File "$shared\Services\ExcelExport.cs" @'
using System.Globalization;
using Microsoft.EntityFrameworkCore;
using MiniExcelLibs;
using PrintShop.Data;
using PrintShop.Data.Entities;

namespace PrintShop.Services;

/// <summary>Writes your data into a workbook with the same sheet names and column order as the original template.</summary>
public static class ExcelExport
{
    private static readonly CultureInfo Inv = CultureInfo.InvariantCulture;

    private static string ColumnName(int i) => ((char)('A' + i)).ToString();

    private static Dictionary<string, object> Row(int width, params object[] values)
    {
        var d = new Dictionary<string, object>();
        for (var i = 0; i < width; i++) d[ColumnName(i)] = i < values.Length ? values[i] : "";
        return d;
    }

    public static async Task<byte[]> BuildOriginalLayoutAsync(IDbContextFactory<AppDbContext> factory, decimal lowStockThreshold)
    {
        await using var db = await factory.CreateDbContextAsync();
        var materials = await db.Materials.AsNoTracking().OrderBy(m => m.Id).ToListAsync();
        var sales = await db.Sales.AsNoTracking().OrderBy(s => s.Date).ThenBy(s => s.Id).ToListAsync();
        var expenses = await db.Expenses.AsNoTracking().OrderBy(e => e.Date).ThenBy(e => e.Id).ToListAsync();
        var prices = await db.ServicePrices.AsNoTracking().OrderBy(p => p.SortOrder).ThenBy(p => p.Name).ToListAsync();

        // ---- SALES & EXPENSE SUMMARY (monthly, per year)
        var summary = new List<Dictionary<string, object>> { Row(5, "SALES & EXPENSE SUMMARY") };
        summary.Add(Row(5, "YEAR", "MONTH", "SALES", "EXPENSES", "PROFIT / LOSS"));
        var years = sales.Select(s => s.Date.Year).Concat(expenses.Select(e => e.Date.Year)).Distinct().OrderBy(y => y).ToList();
        foreach (var y in years)
        {
            for (var m = 1; m <= 12; m++)
            {
                var s = sales.Where(x => x.Date.Year == y && x.Date.Month == m).Sum(x => x.Total);
                var e = expenses.Where(x => x.Date.Year == y && x.Date.Month == m).Sum(x => x.Total);
                if (s == 0 && e == 0) continue;
                summary.Add(Row(5, y, Inv.DateTimeFormat.GetMonthName(m).ToUpperInvariant(), s, e, s - e));
            }
        }

        // ---- LIST OF MATERIALS
        var mats = new List<Dictionary<string, object>>
        {
            Row(14, "MATERIAL'S NAME", "CATEGORY", "TYPE", "SIZE", "QTY", "PRICE ", "PRICE PER PC", "BRAND",
                "Initial Stock", "Used Stock", "Remaining", "STOCKS", "WYP", "SUPPLIER LINK")
        };
        foreach (var m in materials)
        {
            var level = m.GetLevel(lowStockThreshold);
            mats.Add(Row(14, m.Name, m.Category ?? "", m.Type ?? "", m.Size ?? "", m.PackQty, m.PackPrice, m.PricePerPiece, m.Brand ?? "",
                m.InitialStock, m.UsedStock, m.Remaining,
                level == StockLevel.Out ? "NO STOCK" : level == StockLevel.Low ? "LOW STOCK" : "OK",
                m.WhereBought ?? "", m.SupplierLink ?? ""));
        }

        // ---- SALES
        var saleRows = new List<Dictionary<string, object>>
        {
            Row(13, "NUMBER", "MONTH", "NAME", "ORDER", "QTY", "PRICE", "TOTAL PRICE", "NP/P", "MOP", "DATE", "SELLER", "PRODUCT TYPE", "REMARK")
        };
        var n = 0;
        foreach (var s in sales)
        {
            n++;
            saleRows.Add(Row(13, n, Inv.DateTimeFormat.GetMonthName(s.Date.Month).ToUpperInvariant(), s.CustomerName, s.OrderName, s.Quantity,
                s.UnitPrice, s.Total, s.Status == PaymentStatus.Paid ? "PAID" : "NP", s.PaymentMode ?? "", s.Date.Date,
                s.Seller ?? "", s.ProductType ?? "", s.Remark ?? ""));
        }

        // ---- EXPENSES (row 1 is a title, row 2 the headings, like the original)
        var expRows = new List<Dictionary<string, object>>
        {
            Row(12, "EXPENSES"),
            Row(12, "NO.", "EXPENSE NAME", "EXPENSE TYPE", "QTY", "COST", "TOTAL PRICE", "MONTH", "DATE", "MOP", "PURCHASED BY", "SUPPLIER", "REMARK")
        };
        n = 0;
        foreach (var e in expenses)
        {
            n++;
            expRows.Add(Row(12, n, e.Name, e.ExpenseType ?? "", e.Quantity, e.UnitCost, e.Total,
                Inv.DateTimeFormat.GetMonthName(e.Date.Month).ToUpperInvariant(), e.Date.Date, e.PaymentMode ?? "",
                e.PurchasedBy ?? "", e.Supplier ?? "", e.Remark ?? ""));
        }
        expRows.Add(Row(12, "", "TOTAL", "", "", "", expenses.Sum(e => e.Total)));

        // ---- PRODUCT PRICING (one simple table)
        var priceRows = new List<Dictionary<string, object>> { Row(9, "CATEGORY", "NAME", "PAPER TYPE", "SIZE", "COLOR", "LAYOUT", "PIECES", "MICRONS", "PRICE") };
        foreach (var p in prices)
            priceRows.Add(Row(9, p.Category, p.Name, p.PaperType ?? "", p.Size ?? "", p.ColorMode ?? "", p.Layout ?? "", p.Pieces ?? "",
                p.Microns?.ToString(Inv) ?? "", p.Price));

        var sheets = new Dictionary<string, object>
        {
            ["SALES & EXPENSE SUMMARY"] = summary,
            ["LIST OF MATERIALS"] = mats,
            ["SALES"] = saleRows,
            ["EXPENSES"] = expRows,
            ["PRODUCT PRICING"] = priceRows
        };

        using var ms = new MemoryStream();
        ms.SaveAs(sheets, printHeader: false);
        return ms.ToArray();
    }
}
'@

Write-Host "`n[4/5] Import and export page"
Write-File "$shared\Components\Pages\Import.razor" @'
@page "/import"
@using System.Globalization
@inject ExcelImportService Importer
@inject IDbContextFactory<AppDbContext> Factory
@inject IPlatformService Platform
@inject SettingsService Prefs
@inject ISnackbar Snackbar

<PageTitle>Import</PageTitle>
<PageHeader Title="Import &amp; export Excel" Subtitle="Bring your spreadsheet in, or take your records out">
    <MudButton Variant="Variant.Outlined" Color="Color.Primary" StartIcon="@Icons.Material.Rounded.Download" OnClick="TemplateAsync">Blank template</MudButton>
</PageHeader>

<div class="ps-dash" style="margin-top:0">
    <div class="ps-s8 ps-stack">

        <div class="ps-card">
            <div class="ps-card-head"><b>1. Choose your spreadsheet</b><span class="ps-cell-sub">.xlsx</span></div>
            <p class="ps-help">Use your original printing-business workbook. It reads the sheets LIST OF MATERIALS, SALES and EXPENSES. Large files are fine: only the rows with data are read.</p>
            <label class="ps-filebtn">
                <MudIcon Icon="@Icons.Material.Rounded.CloudUpload" Size="Size.Small" />
                Choose .xlsx file
                <InputFile OnChange="OnFile" accept=".xlsx" class="ps-hidden" />
            </label>
            @if (_fileName is not null) { <span class="ps-cell-sub" style="margin-left:10px">@_fileName</span> }
            @if (_busy) { <div style="margin-top:12px"><MudProgressLinear Indeterminate="true" Color="Color.Primary" /></div> }
        </div>

        @if (_preview is not null)
        {
            <div class="ps-card">
                <div class="ps-card-head"><b>2. Review</b><span class="ps-cell-sub">Duplicates are skipped automatically</span></div>

                <div class="ps-stats">
                    <StatCard Title="Materials" Value="@_new.Materials.ToString()" Hint="@($"of {_preview.Materials.Count} found")" Icon="@Icons.Material.Rounded.Inventory2" Tone="primary" />
                    <StatCard Title="Sales" Value="@_new.Sales.ToString()" Hint="@($"of {_preview.Sales.Count} found")" Icon="@Icons.Material.Rounded.Payments" Tone="success" />
                    <StatCard Title="Expenses" Value="@_new.Expenses.ToString()" Hint="@($"of {_preview.Expenses.Count} found")" Icon="@Icons.Material.Rounded.ReceiptLong" Tone="warning" />
                </div>

                @foreach (var n in _preview.Notes) { <div class="ps-hint" style="margin-top:8px">@n</div> }

                <div class="ps-checks">
                    <MudCheckBox T="bool" @bind-Value="_doM" Color="Color.Primary" Label="Materials" />
                    <MudCheckBox T="bool" @bind-Value="_doS" Color="Color.Primary" Label="Sales" />
                    <MudCheckBox T="bool" @bind-Value="_doE" Color="Color.Primary" Label="Expenses" />
                </div>

                @if (_preview.Sales.Count > 0)
                {
                    <div class="ps-cell-sub">Sample sales</div>
                    <div class="ps-scroll"><table class="ps-table"><thead><tr><th>Date</th><th>Customer</th><th>Order</th><th class="num">Total</th></tr></thead><tbody>
                        @foreach (var s in _preview.Sales.Take(4)) { <tr><td>@s.Date.ToString("dd MMM yyyy")</td><td>@s.CustomerName</td><td>@s.OrderName</td><td class="num">@Prefs.Money(s.Quantity * s.UnitPrice)</td></tr> }
                    </tbody></table></div>
                }
                @if (_preview.Expenses.Count > 0)
                {
                    <div class="ps-cell-sub" style="margin-top:8px">Sample expenses</div>
                    <div class="ps-scroll"><table class="ps-table"><thead><tr><th>Date</th><th>Item</th><th>Type</th><th class="num">Total</th></tr></thead><tbody>
                        @foreach (var x in _preview.Expenses.Take(4)) { <tr><td>@x.Date.ToString("dd MMM yyyy")</td><td>@x.Name</td><td>@x.ExpenseType</td><td class="num">@Prefs.Money(x.Quantity * x.UnitCost)</td></tr> }
                    </tbody></table></div>
                }
                @if (_preview.Materials.Count > 0)
                {
                    <div class="ps-cell-sub" style="margin-top:8px">Sample materials</div>
                    <div class="ps-scroll"><table class="ps-table"><thead><tr><th>Material</th><th>Size</th><th class="num">Pack</th><th class="num">Price</th></tr></thead><tbody>
                        @foreach (var m in _preview.Materials.Take(4)) { <tr><td>@m.Name</td><td>@m.Size</td><td class="num">@m.PackQty.ToString("0.##")</td><td class="num">@Prefs.Money(m.PackPrice)</td></tr> }
                    </tbody></table></div>
                }

                <div class="ps-form-actions">
                    <MudButton Variant="Variant.Filled" Color="Color.Primary" StartIcon="@Icons.Material.Rounded.Check" OnClick="CommitAsync"
                               Disabled="@(_busy || !(_doM || _doS || _doE) || _preview.Total == 0)">Import now</MudButton>
                </div>
            </div>
        }
        else if (_fileName is not null && !_busy && _failed)
        {
            <div class="ps-hint ps-hint-err">Nothing could be read from that file. Check that it is the printing-business workbook (.xlsx).</div>
        }

        @if (_result is not null)
        {
            <div class="ps-card">
                <div class="ps-card-head"><b>Done</b></div>
                <p class="ps-help" style="margin:0 0 10px">Imported <b>@_result.Materials</b> material(s), <b>@_result.Sales</b> sale(s) and <b>@_result.Expenses</b> expense(s). @_result.Skipped duplicate(s) were skipped.</p>
                <div style="display:flex;gap:8px;flex-wrap:wrap">
                    <MudButton Href="/sales" Variant="Variant.Outlined" Color="Color.Primary">View sales</MudButton>
                    <MudButton Href="/expenses" Variant="Variant.Outlined" Color="Color.Primary">View expenses</MudButton>
                    <MudButton Href="/inventory" Variant="Variant.Outlined" Color="Color.Primary">View inventory</MudButton>
                </div>
            </div>
        }

        <div class="ps-card">
            <div class="ps-card-head"><b>Export to Excel</b><span class="ps-cell-sub">Same sheets and columns as your original workbook</span></div>
            <p class="ps-help">Creates SALES &amp; EXPENSE SUMMARY, LIST OF MATERIALS, SALES, EXPENSES and PRODUCT PRICING with all your current records. The file can be imported back here.</p>
            <div class="ps-btnrow">
                <MudButton Variant="Variant.Filled" Color="Color.Primary" StartIcon="@Icons.Material.Rounded.FolderOpen"
                           OnClick="@(() => ExportAsync(true))" Disabled="_busy">Save to folder</MudButton>
                <MudButton Variant="Variant.Outlined" Color="Color.Primary" StartIcon="@Icons.Material.Rounded.Share"
                           OnClick="@(() => ExportAsync(false))" Disabled="_busy">@(Platform.IsNative ? "Share" : "Download")</MudButton>
            </div>
        </div>
    </div>

    <div class="ps-s4 ps-stack">
        <div class="ps-card">
            <div class="ps-card-head"><b>How it works</b></div>
            <p class="ps-help">Columns are matched by their heading, so extra columns are fine. Seller, store and category names found in the file are added to your lists. A blank paid/unpaid cell counts as paid. Rows without a date are skipped, and the TOTAL line is ignored.</p>
            <p class="ps-help" style="margin:0">Starting over? Use <b>Settings &rarr; Data &rarr; Clear business data</b> first, then import.</p>
        </div>
    </div>
</div>

@code {
    private ImportPreview? _preview;
    private ImportResult? _result;
    private (int Materials, int Sales, int Expenses) _new;
    private string? _fileName;
    private bool _busy, _failed, _doM = true, _doS = true, _doE = true;

    protected override async Task OnInitializedAsync() => await Prefs.EnsureLoadedAsync();

    private async Task OnFile(InputFileChangeEventArgs e)
    {
        _result = null;
        _preview = null;
        _failed = false;
        _fileName = e.File.Name;
        _busy = true;
        try
        {
            await using var stream = e.File.OpenReadStream(maxAllowedSize: 60 * 1024 * 1024);
            using var ms = new MemoryStream();
            await stream.CopyToAsync(ms);
            var parsed = await Importer.ParseAsync(ms.ToArray());
            if (parsed.Total == 0 && parsed.Notes.Count > 0 && parsed.Notes.Any(n => n.Contains("couldn't be read"))) { _failed = true; }
            _preview = parsed.Total == 0 && _failed ? null : parsed;
            if (_preview is not null)
            {
                _new = await ImportTools.CountNewAsync(Factory, _preview);
                _doM = _preview.Materials.Count > 0;
                _doS = _preview.Sales.Count > 0;
                _doE = _preview.Expenses.Count > 0;
            }
        }
        catch (Exception ex) { Snackbar.Add("Couldn't read that file: " + ex.Message, Severity.Error); }
        finally { _busy = false; }
    }

    private async Task CommitAsync()
    {
        if (_preview is null) return;
        _busy = true;
        try
        {
            _result = await Importer.CommitAsync(_preview, _doM, _doS, _doE);
            _preview = null;
            Snackbar.Add("Import finished", Severity.Success);
        }
        catch (Exception ex) { Snackbar.Add("Import failed: " + ex.GetBaseException().Message, Severity.Error); }
        finally { _busy = false; }
    }

    private async Task ExportAsync(bool toFolder)
    {
        _busy = true;
        try
        {
            var bytes = await ExcelExport.BuildOriginalLayoutAsync(Factory, Prefs.Current.LowStockThreshold);
            var name = "PrintShop-export-" + DateTime.Now.ToString("yyyyMMdd-HHmm", CultureInfo.InvariantCulture) + ".xlsx";
            const string mime = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet";
            if (toFolder)
            {
                if (await Platform.SaveToDeviceAsync(name, bytes, mime)) Snackbar.Add("Excel file saved", Severity.Success);
            }
            else
            {
                await Platform.SaveFileAsync(name, bytes, mime);
            }
        }
        catch (Exception ex) { Snackbar.Add("Couldn't export: " + ex.Message, Severity.Error); }
        finally { _busy = false; }
    }

    private Task TemplateAsync() =>
        Platform.SaveFileAsync("PrintShop-import-template.xlsx", ImportTools.BuildTemplate(),
            "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet");
}
'@

Write-Host "`n[5/5] Speed: fewer database calls"
Write-File "$shared\Services\DataEvents.cs" @'
namespace PrintShop.Services;

/// <summary>Raised after data is saved so cached numbers (alerts, today's total) refresh at once.</summary>
public static class DataEvents
{
    public static event Action? Saved;

    public static void Notify()
    {
        try { Saved?.Invoke(); }
        catch (Exception) { /* a screen refresh must never break a save */ }
    }
}
'@

Write-File "$shared\Services\AlertsService.cs" @'
using System.Globalization;
using Microsoft.EntityFrameworkCore;
using PrintShop.Data;
using PrintShop.Data.Entities;

namespace PrintShop.Services;

public record AlertSummary(int LowStock, int OutOfStock, int UnpaidCount, decimal UnpaidAmount, decimal TodaySales, int TodayOrders)
{
    public int Total => LowStock + OutOfStock + UnpaidCount;
    public IReadOnlyList<string> OutNames { get; init; } = Array.Empty<string>();
    public IReadOnlyList<string> LowNames { get; init; } = Array.Empty<string>();
    public DateTime? OldestUnpaid { get; init; }
    public bool HasData { get; init; }
    public DateTime? LastBackupUtc { get; init; }
    public bool BackupDue => HasData && (LastBackupUtc is null || (DateTime.UtcNow - LastBackupUtc.Value).TotalDays >= 14);
}

public sealed class AlertsService : IDisposable
{
    private static readonly TimeSpan Ttl = TimeSpan.FromSeconds(8);

    private readonly IDbContextFactory<AppDbContext> _factory;
    private readonly SettingsService _prefs;
    private readonly SemaphoreSlim _gate = new(1, 1);
    private AlertSummary? _cache;
    private DateTime _at;
    private int _version;

    public AlertsService(IDbContextFactory<AppDbContext> factory, SettingsService prefs)
    {
        _factory = factory;
        _prefs = prefs;
        DataEvents.Saved += Invalidate;
    }

    private void Invalidate()
    {
        Interlocked.Increment(ref _version);
        _cache = null;
    }

    public void Dispose() => DataEvents.Saved -= Invalidate;

    /// <summary>The cache clears itself whenever data is saved, so "force" is kept only for older callers.</summary>
    public async Task<AlertSummary> GetAsync(bool force = false)
    {
        if (_cache is { } hit && DateTime.UtcNow - _at < Ttl) return hit;

        await _gate.WaitAsync();
        try
        {
            if (_cache is { } again && DateTime.UtcNow - _at < Ttl) return again;

            var version = _version;
            await _prefs.EnsureLoadedAsync();
            var threshold = _prefs.Current.LowStockThreshold;
            await using var db = await _factory.CreateDbContextAsync();

            var stock = await db.Materials.AsNoTracking().Select(m => new { m.Name, m.InitialStock, m.UsedStock }).ToListAsync();
            var outNames = new List<string>();
            var lowNames = new List<string>();
            foreach (var m in stock.OrderBy(x => x.Name))
            {
                var remaining = m.InitialStock - m.UsedStock;
                if (remaining <= 0) outNames.Add(m.Name);
                else if (remaining <= threshold) lowNames.Add(m.Name);
            }

            var unpaid = await db.Sales.AsNoTracking().Where(s => s.Status == PaymentStatus.NotPaid)
                .Select(s => new { s.Total, s.Date }).ToListAsync();

            var today = DateTime.Today;
            var tomorrow = today.AddDays(1);
            var todays = await db.Sales.AsNoTracking().Where(s => s.Date >= today && s.Date < tomorrow).Select(s => s.Total).ToListAsync();

            var hasData = await db.Sales.AnyAsync() || await db.Expenses.AnyAsync();
            var backupRow = await db.AppSettings.AsNoTracking().FirstOrDefaultAsync(a => a.Key == "last-backup");
            DateTime? last = backupRow is not null && DateTime.TryParse(backupRow.Value, null, DateTimeStyles.RoundtripKind, out var parsed) ? parsed : null;

            var result = new AlertSummary(lowNames.Count, outNames.Count, unpaid.Count, unpaid.Sum(x => x.Total), todays.Sum(), todays.Count)
            {
                OutNames = outNames,
                LowNames = lowNames,
                OldestUnpaid = unpaid.Count == 0 ? null : unpaid.Min(x => x.Date),
                HasData = hasData,
                LastBackupUtc = last
            };

            if (version == _version)       // nothing was saved while we were reading
            {
                _cache = result;
                _at = DateTime.UtcNow;
            }
            return result;
        }
        finally
        {
            _gate.Release();
        }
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
        var stamp = "v1:" + latest + (demo ? ":demo" : "");
        var marker = await db.AppSettings.FirstOrDefaultAsync(a => a.Key == "db-ready");
        if (marker?.Value == stamp) return;

        var demoOn = demo && !await db.AppSettings.AnyAsync(a => a.Key == "demo-off");
        await DbSeeder.SeedAsync(db, demoOn);
        await PriceListSeed.SeedAsync(db);
        if (demoOn) await CostingSeed.SeedAsync(db);

        if (marker is null) db.AppSettings.Add(new AppSetting { Key = "db-ready", Value = stamp });
        else marker.Value = stamp;
        await db.SaveChangesAsync();
    }
}
'@

# tell the app whenever data is saved (so the cached numbers refresh immediately)
$ctx = "$shared\Data\AppDbContext.cs"
$t = [System.IO.File]::ReadAllText($ctx)
if ($t.Contains("DataEvents.Notify")) { Write-Host "  ok      AppDbContext already notifies" }
else {
    $opt = [System.Text.RegularExpressions.RegexOptions]::Singleline
    $syncRx  = New-Object System.Text.RegularExpressions.Regex('public override int SaveChanges\(bool acceptAllChangesOnSuccess\)\s*\{\s*Stamp\(\);\s*return base\.SaveChanges\(acceptAllChangesOnSuccess\);\s*\}', $opt)
    $asyncRx = New-Object System.Text.RegularExpressions.Regex('public override Task<int> SaveChangesAsync\(bool acceptAllChangesOnSuccess, CancellationToken cancellationToken = default\)\s*\{\s*Stamp\(\);\s*return base\.SaveChangesAsync\(acceptAllChangesOnSuccess, cancellationToken\);\s*\}', $opt)
    if ($syncRx.IsMatch($t) -and $asyncRx.IsMatch($t)) {
        Backup $ctx
        $syncNew = @'
public override int SaveChanges(bool acceptAllChangesOnSuccess)
    {
        Stamp();
        var rows = base.SaveChanges(acceptAllChangesOnSuccess);
        if (rows > 0) PrintShop.Services.DataEvents.Notify();
        return rows;
    }
'@
        $asyncNew = @'
public override async Task<int> SaveChangesAsync(bool acceptAllChangesOnSuccess, CancellationToken cancellationToken = default)
    {
        Stamp();
        var rows = await base.SaveChangesAsync(acceptAllChangesOnSuccess, cancellationToken);
        if (rows > 0) PrintShop.Services.DataEvents.Notify();
        return rows;
    }
'@
        $t = $syncRx.Replace($t, $syncNew.TrimEnd(), 1)
        $t = $asyncRx.Replace($t, $asyncNew.TrimEnd(), 1)
        [System.IO.File]::WriteAllText($ctx, $t, $utf8)
        Write-Host "  patched AppDbContext (saves now refresh the alerts at once)"
    } else { $notes.Add("AppDbContext: save methods look different from the original - skipped (alerts then refresh within 8 seconds instead of instantly)") }
}

Get-ChildItem $root -Recurse -Directory -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -in 'bin','obj','.vs' } |
    ForEach-Object { Remove-Item $_.FullName -Recurse -Force -ErrorAction SilentlyContinue }

Write-Host ""
if ($notes.Count -gt 0) { Write-Host "Not applied (not fatal):" -ForegroundColor Yellow; $notes | ForEach-Object { Write-Host "  - $_" -ForegroundColor Yellow } }
Write-Host "Done. Backups: $backupDir" -ForegroundColor Green
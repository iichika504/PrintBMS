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

        if (materials.Count + sales.Count + expenses.Count == 0 && wb is not null) notes.Add("Sheets in this file: " + string.Join(", ", wb.SheetNames));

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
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
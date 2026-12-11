namespace PrintShop.Services;

public sealed record ModuleDef(string Key, string Title, string Href, string Help, bool CashierDefault);

public sealed class AccessSettings
{
    public Dictionary<string, bool> Cashier { get; set; } = new();
    public bool AllowSignUp { get; set; } = true;
    public int SessionDays { get; set; } = 30;
}

public static class AppModules
{
    public static readonly ModuleDef[] All =
    [
        new("dashboard", "Dashboard", "/", "Totals, charts and alerts", true),
        new("sales", "Sales", "/sales", "Record and edit sales and receipts", true),
        new("expenses", "Expenses", "/expenses", "Purchases and running costs", false),
        new("inventory", "Inventory", "/inventory", "Materials and stock levels", true),
        new("prices", "Price list", "/prices", "Services and their prices", true),
        new("costing", "Costing", "/costing", "Product costing and selling prices", false),
        new("reports", "Reports", "/reports", "Monthly summaries and exports", false),
    ];

    /// <summary>Only a superadmin can open these.</summary>
    public static readonly string[] AdminOnly = ["/admin", "/settings", "/import", "/theme", "/layout"];

    public static ModuleDef? Find(string key) => All.FirstOrDefault(m => m.Key == key);

    public static string Normalize(string? path)
    {
        var p = (path ?? "/").Split('?', '#')[0].Trim().ToLowerInvariant();
        if (!p.StartsWith('/')) p = "/" + p;
        if (p.Length > 1) p = p.TrimEnd('/');
        return p.Length == 0 ? "/" : p;
    }

    public static bool Matches(string path, string prefix) =>
        path == prefix || path.StartsWith(prefix + "/", StringComparison.Ordinal);

    public static ModuleDef? ForPath(string path) =>
        All.FirstOrDefault(m => m.Href == "/" ? path == "/" : Matches(path, m.Href));
}
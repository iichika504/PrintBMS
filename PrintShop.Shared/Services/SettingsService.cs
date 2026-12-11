using System.Globalization;
using System.Text.Json;
using Microsoft.EntityFrameworkCore;
using PrintShop.Data;
using PrintShop.Data.Entities;

namespace PrintShop.Services;

public class AppPreferences
{
    public string BusinessName { get; set; } = "BloomShop";
    public string Currency { get; set; } = "\u20B1";
    public int LowStockThreshold { get; set; } = 5;
    public string Primary { get; set; } = "#BE185D";
    public string Secondary { get; set; } = "#F59E0B";
    public bool DarkMode { get; set; }
    public bool Compact { get; set; } = true;
    public int Radius { get; set; } = 12;
    public decimal DailyGoal { get; set; } = 500;
    public string FontKey { get; set; } = "inter";
    public int FontScale { get; set; } = 100;

    public bool SetupDone { get; set; }
    public string UserName { get; set; } = "";
    public string UserRole { get; set; } = "Owner";
    public string AvatarKind { get; set; } = "initials";   // initials | icon | photo
    public string AvatarColor { get; set; } = "";
    public string AvatarIcon { get; set; } = "person";
    public string? AvatarPhoto { get; set; }
}

public class SettingsService(IDbContextFactory<AppDbContext> factory)
{
    private const string Key = "preferences";
    private bool _loaded, _setupChecked;

    public AppPreferences Current { get; private set; } = new();
    public event Action? Changed;

    public async Task EnsureLoadedAsync()
    {
        if (_loaded) return;

        await using var db = await factory.CreateDbContextAsync();
        var row = await db.AppSettings.AsNoTracking().FirstOrDefaultAsync(x => x.Key == Key);
        if (row is not null)
        {
            try { Current = JsonSerializer.Deserialize<AppPreferences>(row.Value) ?? new(); }
            catch (JsonException) { Current = new(); }
        }
        _loaded = true;
    }

    public async Task UpdateAsync(Action<AppPreferences> change)
    {
        await EnsureLoadedAsync();

        var next = JsonSerializer.Deserialize<AppPreferences>(JsonSerializer.Serialize(Current)) ?? new();
        change(next);
        var json = JsonSerializer.Serialize(next);

        await using var db = await factory.CreateDbContextAsync();
        var row = await db.AppSettings.FirstOrDefaultAsync(x => x.Key == Key);
        if (row is null) db.AppSettings.Add(new AppSetting { Key = Key, Value = json });
        else row.Value = json;
        await db.SaveChangesAsync();

        Current = next;
        Changed?.Invoke();
    }

    /// <summary>True on a brand-new install. If the database already has records, setup is marked done automatically.</summary>
    public async Task<bool> NeedsSetupAsync()
    {
        await EnsureLoadedAsync();
        if (Current.SetupDone) return false;
        if (_setupChecked) return true;
        _setupChecked = true;

        await using var db = await factory.CreateDbContextAsync();
        var hasData = await db.Sales.AnyAsync() || await db.Expenses.AnyAsync() || await db.Materials.AnyAsync();
        if (hasData)
        {
            await UpdateAsync(p => p.SetupDone = true);
            return false;
        }
        return true;
    }

    public string Money(decimal value) =>
        (value < 0 ? "-" : "") + Current.Currency + Math.Abs(value).ToString("N2", CultureInfo.InvariantCulture);
}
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
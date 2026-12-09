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
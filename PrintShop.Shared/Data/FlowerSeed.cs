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
using PrintShop.Data.Entities;

namespace PrintShop.Services;

public static class CostMath
{
    public static decimal Materials(CostingSheet s) => s.Materials.Sum(l => l.Quantity * (l.Material?.PricePerPiece ?? 0));

    /// <summary>Operations cost that follows the materials used (handling, water, cold storage, wastage per piece).</summary>
    public static decimal MaterialOperations(CostingSheet s) => s.Materials.Sum(l => l.Quantity * (l.Material?.OpsCostPerPiece ?? 0));

    public static decimal Operations(CostingSheet s) => s.Operations.Sum(o => o.Amount) + MaterialOperations(s);
    public static decimal Labor(CostingSheet s) => s.LaborRatePerHour * (s.LaborHours + s.LaborMinutes / 60m);
    public static decimal Total(CostingSheet s) => Materials(s) + Operations(s) + Labor(s);
    public static decimal Price(decimal cost, decimal profitPercent) => cost * (1 + profitPercent / 100m);
}
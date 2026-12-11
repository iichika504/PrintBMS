using System.ComponentModel.DataAnnotations;
using System.ComponentModel.DataAnnotations.Schema;

namespace PrintShop.Data.Entities;

public enum PaymentStatus { Paid, NotPaid }
public enum StockLevel { Ok, Low, Out }

public abstract class EntityBase
{
    public int Id { get; set; }
    public DateTime CreatedAt { get; set; } = DateTime.UtcNow;
    public DateTime? UpdatedAt { get; set; }
}

public static class LookupGroups
{
    public const string Seller = "Seller";
    public const string PaymentMode = "PaymentMode";
    public const string ProductType = "ProductType";
    public const string ExpenseType = "ExpenseType";
    public const string MaterialCategory = "MaterialCategory";
    public const string MaterialType = "MaterialType";
    public const string PaperSize = "PaperSize";
    public const string PurchasedFrom = "PurchasedFrom";
    public const string ServiceCategory = "ServiceCategory";
}

/// <summary>Editable dropdown values (sellers, payment modes, categories...).</summary>
public class LookupItem : EntityBase
{
    [Required, MaxLength(40)] public string GroupName { get; set; } = "";
    [Required, MaxLength(120)] public string Value { get; set; } = "";
    public int SortOrder { get; set; }
    public bool IsActive { get; set; } = true;
}

public class AppSetting
{
    [Key, MaxLength(60)] public string Key { get; set; } = "";
    public string Value { get; set; } = "";
}

/// <summary>LIST OF MATERIALS sheet.</summary>
public class Material : EntityBase
{
    [Required, MaxLength(200)] public string Name { get; set; } = "";
    [MaxLength(80)] public string? Category { get; set; }
    [MaxLength(80)] public string? Type { get; set; }
    [MaxLength(40)] public string? Size { get; set; }
    [MaxLength(80)] public string? Brand { get; set; }
    public decimal PackQty { get; set; } = 1;       // QTY per pack
    public decimal PackPrice { get; set; }          // PRICE of the pack
    public decimal InitialStock { get; set; }
    public decimal UsedStock { get; set; }
    [MaxLength(80)] public string? WhereBought { get; set; }   // WYP
    [MaxLength(300)] public string? SupplierLink { get; set; }
    public decimal OpsCostPerPiece { get; set; }   // operations cost added to a costing for every piece used

    [NotMapped] public decimal PricePerPiece => PackQty > 0 ? Math.Round(PackPrice / PackQty, 4) : 0;
    [NotMapped] public decimal Remaining => InitialStock - UsedStock;

    public StockLevel GetLevel(decimal lowThreshold) =>
        Remaining <= 0 ? StockLevel.Out : Remaining <= lowThreshold ? StockLevel.Low : StockLevel.Ok;
}

/// <summary>SALES sheet. Total is stamped automatically on save.</summary>
public class Sale : EntityBase
{
    [Required, MaxLength(150)] public string CustomerName { get; set; } = "";
    [Required, MaxLength(150)] public string OrderName { get; set; } = "";
    public int Quantity { get; set; } = 1;
    public decimal UnitPrice { get; set; }
    public decimal Total { get; set; }
    public PaymentStatus Status { get; set; } = PaymentStatus.Paid;   // NP/P
    [MaxLength(60)] public string? PaymentMode { get; set; }          // MOP
    public DateTime Date { get; set; } = DateTime.Today;
    [MaxLength(60)] public string? Seller { get; set; }
    [MaxLength(60)] public string? ProductType { get; set; }
    [MaxLength(500)] public string? Remark { get; set; }
    [MaxLength(40)] public string? ReceiptId { get; set; }   // groups the items of one receipt
}

/// <summary>EXPENSES sheet. Total is stamped automatically on save.</summary>
public class Expense : EntityBase
{
    [Required, MaxLength(200)] public string Name { get; set; } = "";
    [MaxLength(60)] public string? ExpenseType { get; set; }
    public int Quantity { get; set; } = 1;
    public decimal UnitCost { get; set; }
    public decimal Total { get; set; }
    public DateTime Date { get; set; } = DateTime.Today;
    [MaxLength(60)] public string? PaymentMode { get; set; }
    [MaxLength(60)] public string? PurchasedBy { get; set; }
    [MaxLength(120)] public string? Supplier { get; set; }
    [MaxLength(500)] public string? Remark { get; set; }
}

/// <summary>PRODUCT PRICING sheet (all six sections in one table).</summary>
public class ServicePrice : EntityBase
{
    [Required, MaxLength(60)] public string Category { get; set; } = "";   // PHOTO PRINT, XEROX...
    [Required, MaxLength(150)] public string Name { get; set; } = "";
    [MaxLength(60)] public string? PaperType { get; set; }
    [MaxLength(60)] public string? Size { get; set; }
    [MaxLength(60)] public string? ColorMode { get; set; }   // BLACK AND WHITE / COLORED
    [MaxLength(80)] public string? Layout { get; set; }
    [MaxLength(40)] public string? Pieces { get; set; }
    public int? Microns { get; set; }
    public decimal Price { get; set; }
    public int SortOrder { get; set; }
    public bool IsActive { get; set; } = true;
}

/// <summary>PRODUCT COSTING CALCULATOR sheet.</summary>
public class CostingSheet : EntityBase
{
    [Required, MaxLength(150)] public string ProductName { get; set; } = "";
    [MaxLength(60)] public string? Size { get; set; }
    public decimal LaborRatePerHour { get; set; }
    public int LaborHours { get; set; }
    public int LaborMinutes { get; set; }
    public decimal ProfitPercent { get; set; } = 50;
    public decimal BulkDiscount { get; set; }
    [MaxLength(500)] public string? Notes { get; set; }
    public List<CostingMaterialLine> Materials { get; set; } = new();
    public List<CostingOperationLine> Operations { get; set; } = new();
}

public class CostingMaterialLine : EntityBase
{
    public int SheetId { get; set; }
    public CostingSheet? Sheet { get; set; }
    public int MaterialId { get; set; }
    public Material? Material { get; set; }
    public decimal Quantity { get; set; } = 1;
}

public class CostingOperationLine : EntityBase
{
    public int SheetId { get; set; }
    public CostingSheet? Sheet { get; set; }
    [Required, MaxLength(120)] public string Item { get; set; } = "";
    public decimal Amount { get; set; }
}
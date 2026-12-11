using System.ComponentModel.DataAnnotations;
using Microsoft.EntityFrameworkCore;

namespace PrintShop.Data.Entities;

public static class Roles
{
    public const string SuperAdmin = "superadmin";
    public const string Cashier = "cashier";
}

[Index(nameof(UsernameKey), IsUnique = true)]
public class AppUser : EntityBase
{
    [Required, MaxLength(30)] public string Username { get; set; } = "";
    [Required, MaxLength(30)] public string UsernameKey { get; set; } = "";
    [Required, MaxLength(60)] public string DisplayName { get; set; } = "";
    [Required, MaxLength(20)] public string Role { get; set; } = Roles.Cashier;
    [Required, MaxLength(100)] public string PasswordHash { get; set; } = "";
    [Required, MaxLength(40)] public string PasswordSalt { get; set; } = "";
    public int Iterations { get; set; }
    public bool IsActive { get; set; } = true;
    public bool MustChangePassword { get; set; }
    public int FailedAttempts { get; set; }
    public DateTime? LockedUntilUtc { get; set; }
    public DateTime? LastLoginUtc { get; set; }
    public DateTime? PasswordChangedUtc { get; set; }
}

[Index(nameof(CodeHash), IsUnique = true)]
public class InvitePasskey : EntityBase
{
    [Required, MaxLength(64)] public string CodeHash { get; set; } = "";
    [MaxLength(8)] public string Hint { get; set; } = "";
    [Required, MaxLength(20)] public string Role { get; set; } = Roles.Cashier;
    [MaxLength(120)] public string? Note { get; set; }
    public DateTime? ExpiresUtc { get; set; }
    public DateTime? RevokedUtc { get; set; }
    public DateTime? UsedUtc { get; set; }
    public int? UsedByUserId { get; set; }
    public int? CreatedByUserId { get; set; }
}

[Index(nameof(TokenHash), IsUnique = true)]
[Index(nameof(UserId))]
public class AuthSession : EntityBase
{
    public int UserId { get; set; }
    [Required, MaxLength(64)] public string TokenHash { get; set; } = "";
    public DateTime ExpiresUtc { get; set; }
    [MaxLength(40)] public string? Device { get; set; }
}
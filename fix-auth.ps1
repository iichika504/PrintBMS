$ErrorActionPreference = "Stop"
$root   = $PSScriptRoot
$shared = Join-Path $root "PrintShop.Shared"
$web    = Join-Path $root "PrintShop"
$maui   = Join-Path $root "PrintShop.Maui"
if (Get-Process devenv -ErrorAction SilentlyContinue) { throw "Close Visual Studio first." }

$need = @("$shared\Data\AppDbContext.cs", "$shared\Data\Entities\Models.cs", "$shared\Services\IPlatformService.cs",
          "$shared\Services\CostMath.cs", "$shared\Components\Layout\MainLayout.razor", "$shared\Components\Shared\ThemeStyle.razor",
          "$web\Program.cs", "$web\Services\WebPlatformService.cs", "$maui\MauiProgram.cs", "$maui\Services\MauiPlatformService.cs")
foreach ($f in $need) { if (-not (Test-Path $f)) { throw "Missing $f - apply the earlier fix scripts first." } }
foreach ($type in "static class JsonStore", "record DbInfo") {
    if (-not (Get-ChildItem $shared -Recurse -Filter *.cs | Select-String -Pattern $type -SimpleMatch -Quiet)) {
        throw "Couldn't find '$type' in PrintShop.Shared - apply the earlier fix scripts first."
    }
}
$regRx = '(?m)^([ \t]*)(\S+?)\.Add(?:Scoped|Singleton|Transient)<(?:ExcelImportService|UpdateService|AlertsService)>\(\);[^\r\n]*'
foreach ($f in "$web\Program.cs", "$maui\MauiProgram.cs") {
    $t = [System.IO.File]::ReadAllText($f)
    if ($t -notmatch 'AuthService' -and $t -notmatch $regRx) {
        throw "Couldn't find where services are registered in $f. Add this line next to the other AddScoped lines and run again:  builder.Services.AddScoped<AuthService>();"
    }
}

$backupDir = Join-Path $root ("_backup\auth-" + (Get-Date -Format "yyyyMMdd-HHmmss"))
$notes = New-Object System.Collections.Generic.List[string]
$utf8 = New-Object System.Text.UTF8Encoding($false)

function Backup($path) {
    if (Test-Path $path) {
        $dest = Join-Path $backupDir $path.Substring($root.Length + 1)
        New-Item -ItemType Directory -Force (Split-Path $dest) | Out-Null
        Copy-Item $path $dest -Force
    }
}
function Write-File($path, $text) {
    New-Item -ItemType Directory -Force (Split-Path $path) | Out-Null
    Backup $path
    [System.IO.File]::WriteAllText($path, $text, $utf8)
    Write-Host ("  wrote   " + $path.Substring($root.Length + 1))
}
# Applies every edit or none. Tokens in R: <<M>> whole match, <<1>> and <<2>> groups.
function PatchFile($path, $items, $label, [switch]$Quiet) {
    if (-not (Test-Path $path)) { if (-not $Quiet) { $script:notes.Add("$label (file not found)") }; return $false }
    $t = [System.IO.File]::ReadAllText($path)
    $orig = $t
    foreach ($it in $items) {
        if ($it.Done -and $t.Contains($it.Done)) { continue }
        $rx = New-Object System.Text.RegularExpressions.Regex($it.P, 'Singleline')
        $m = $rx.Match($t)
        if (-not $m.Success) { if (-not $Quiet) { $script:notes.Add("$label (text not found - nothing was changed)") }; return $false }
        $rep = $it.R.Replace('<<M>>', $m.Value).Replace('<<1>>', $m.Groups[1].Value).Replace('<<2>>', $m.Groups[2].Value)
        $t = $t.Substring(0, $m.Index) + $rep + $t.Substring($m.Index + $m.Length)
    }
    if ($t -ne $orig) { Backup $path; [System.IO.File]::WriteAllText($path, $t, $utf8); Write-Host "  patched $label" }
    else { Write-Host "  ok      $label (already done)" }
    return $true
}

# =====================================================================
Write-Host "`n[1/8] Database: users, passkeys, sessions and operations cost per material"
# =====================================================================
Write-File "$shared\Data\Entities\AuthModels.cs" @'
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
'@

$ctxOk = PatchFile "$shared\Data\AppDbContext.cs" @(@{
    P = '(?m)^([ \t]*)public DbSet<AppSetting>[^\r\n]*'
    R = '<<M>>' + "`r`n" + '<<1>>public DbSet<AppUser> AppUsers => Set<AppUser>();' + "`r`n" + '<<1>>public DbSet<InvitePasskey> InvitePasskeys => Set<InvitePasskey>();' + "`r`n" + '<<1>>public DbSet<AuthSession> AuthSessions => Set<AuthSession>();'
    Done = 'DbSet<AppUser>' }) "AppDbContext: auth tables"
$modOk = PatchFile "$shared\Data\Entities\Models.cs" @(@{
    P = '(\[MaxLength\(300\)\] public string\? SupplierLink \{ get; set; \})'
    R = '<<M>>' + "`r`n" + '    public decimal OpsCostPerPiece { get; set; }   // operations cost added to a costing for every piece used'
    Done = 'OpsCostPerPiece' }) "Models: Material.OpsCostPerPiece"

function Revert-Model {
    foreach ($rel in "PrintShop.Shared\Data\AppDbContext.cs", "PrintShop.Shared\Data\Entities\Models.cs") {
        $b = Join-Path $backupDir $rel
        if (Test-Path $b) { Copy-Item $b (Join-Path $root $rel) -Force }
    }
    Remove-Item "$shared\Data\Entities\AuthModels.cs" -Force -ErrorAction SilentlyContinue
}
if (-not ($ctxOk -and $modOk)) { Revert-Model; throw "Couldn't update the database model (see the note above). Nothing was installed." }

$haveMig = [bool](Get-ChildItem "$shared\Migrations" -Filter "*AddAuthAndOps*.cs" -ErrorAction SilentlyContinue)
if (-not $haveMig) {
    Push-Location $root
    $prev = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        & dotnet ef --version *> $null
        if ($LASTEXITCODE -ne 0) {
            Write-Host "  installing the dotnet-ef tool..."
            & dotnet tool install --global dotnet-ef --version "9.*" 2>&1 | Out-Host
        }
        Write-Host "  creating the database migration (builds the projects, about a minute)..."
        & dotnet ef migrations add AddAuthAndOps --project PrintShop.Shared --startup-project PrintShop --output-dir Migrations 2>&1 | Out-Host
    }
    finally { $ErrorActionPreference = $prev; Pop-Location }
    $haveMig = [bool](Get-ChildItem "$shared\Migrations" -Filter "*AddAuthAndOps*.cs" -ErrorAction SilentlyContinue | Where-Object { $_.Name -notlike "*Designer*" })
}
if (-not $haveMig) {
    Revert-Model
    throw "The database migration could not be created, so your files were put back as they were. Make sure the solution builds, that 'dotnet ef' works (dotnet tool install --global dotnet-ef), then run this script again."
}

# =====================================================================
Write-Host "`n[2/8] Security helpers and module list"
# =====================================================================
Write-File "$shared\Services\AuthCrypto.cs" @'
using System.Security.Cryptography;
using System.Text;

namespace PrintShop.Services;

public static class AuthCrypto
{
    public const int CurrentIterations = 210_000;
    private const string Alphabet = "0123456789ABCDEFGHJKMNPQRSTVWXYZ";      // no I, L, O or U: nothing to mix up when typing
    private const string TempAlphabet = "ABCDEFGHJKMNPQRSTUVWXYZabcdefghjkmnpqrstuvwxyz23456789";

    public static (string Hash, string Salt) HashPassword(string password, int iterations = CurrentIterations)
    {
        var salt = RandomNumberGenerator.GetBytes(16);
        var hash = Rfc2898DeriveBytes.Pbkdf2(Encoding.UTF8.GetBytes(password), salt, iterations, HashAlgorithmName.SHA256, 32);
        return (Convert.ToBase64String(hash), Convert.ToBase64String(salt));
    }

    public static bool Verify(string password, string hash, string salt, int iterations)
    {
        try
        {
            var expected = Convert.FromBase64String(hash);
            var actual = Rfc2898DeriveBytes.Pbkdf2(Encoding.UTF8.GetBytes(password), Convert.FromBase64String(salt),
                Math.Max(1, iterations), HashAlgorithmName.SHA256, expected.Length);
            return CryptographicOperations.FixedTimeEquals(expected, actual);
        }
        catch (FormatException) { return false; }
    }

    public static string Sha256Hex(string text) => Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(text)));

    public static string NewToken() =>
        Convert.ToBase64String(RandomNumberGenerator.GetBytes(32)).Replace('+', '-').Replace('/', '_').TrimEnd('=');

    /// <summary>16 characters (80 bits of randomness) shown as XXXX-XXXX-XXXX-XXXX.</summary>
    public static string NewPasskey()
    {
        var c = new char[16];
        for (var i = 0; i < c.Length; i++) c[i] = Alphabet[RandomNumberGenerator.GetInt32(Alphabet.Length)];
        return string.Join("-", new string(c, 0, 4), new string(c, 4, 4), new string(c, 8, 4), new string(c, 12, 4));
    }

    public static string NewTempPassword()
    {
        var c = new char[12];
        for (var i = 0; i < c.Length; i++) c[i] = TempAlphabet[RandomNumberGenerator.GetInt32(TempAlphabet.Length)];
        return new string(c);
    }

    /// <summary>Upper-case, no spaces or dashes, look-alike letters fixed. Returns "" when the text can't be a passkey.</summary>
    public static string NormalizePasskey(string? input)
    {
        var sb = new StringBuilder();
        foreach (var ch in (input ?? "").ToUpperInvariant())
        {
            if (ch is ' ' or '-' or '_') continue;
            var c = ch switch { 'O' => '0', 'I' => '1', 'L' => '1', _ => ch };
            if (Alphabet.IndexOf(c) < 0) return "";
            sb.Append(c);
        }
        return sb.Length == 16 ? sb.ToString() : "";
    }

    public static string CleanKey(string? text) =>
        new((text ?? "").Where(c => c is not (' ' or '-' or '\t' or '\r' or '\n')).Select(char.ToUpperInvariant).ToArray());
}
'@

Write-File "$shared\Services\AppModules.cs" @'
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
'@

# =====================================================================
Write-Host "`n[3/8] Sign-in service"
# =====================================================================
Write-File "$shared\Services\AuthService.cs" @'
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection;
using PrintShop.Data;
using PrintShop.Data.Entities;

namespace PrintShop.Services;

public sealed record AuthUser(int Id, string Username, string DisplayName, string Role, bool MustChangePassword)
{
    public bool IsSuperAdmin => Role == Roles.SuperAdmin;
}

public sealed record AuthResult(bool Ok, string? Error = null)
{
    public static AuthResult Success { get; } = new(true);
    public static AuthResult Fail(string error) => new(false, error);
}

public sealed record UserRow(int Id, string Username, string DisplayName, string Role, bool IsActive, bool IsLocked, DateTime CreatedUtc, DateTime? LastLoginUtc);
public sealed record PasskeyRow(int Id, string Hint, string Role, string? Note, string Status, DateTime CreatedUtc, DateTime? ExpiresUtc, string? UsedBy);

/// <summary>Accounts, sessions, one-time passkeys and module access. One instance per browser tab / per app.</summary>
public sealed class AuthService
{
    private const string TokenKey = "session";
    private const string AccessKey = "access-settings";
    private static readonly Regex UserRx = new(@"^[A-Za-z0-9._-]{3,30}$", RegexOptions.Compiled);
    private static readonly string[] Weak = ["password", "12345678", "123456789", "qwerty123", "11111111", "iloveyou", "admin123", "password1"];
    private static readonly Lazy<(string Hash, string Salt)> Dummy = new(() => AuthCrypto.HashPassword("not-a-real-password"));

    private readonly IDbContextFactory<AppDbContext> _factory;
    private readonly IPlatformService _platform;
    private readonly IServiceProvider _services;
    private AccessSettings _access = new();
    private string? _token;

    public AuthService(IDbContextFactory<AppDbContext> factory, IPlatformService platform, IServiceProvider services)
    {
        _factory = factory;
        _platform = platform;
        _services = services;
    }

    public AuthUser? Current { get; private set; }
    public bool IsReady { get; private set; }
    public bool IsSignedIn => Current is not null;
    public bool IsSuperAdmin => Current?.IsSuperAdmin == true;
    public AccessSettings Access => _access;
    public event Action? Changed;

    // ------------------------------------------------------------ startup
    public async Task InitializeAsync()
    {
        if (IsReady) return;
        try
        {
            await LoadAccessAsync();
            var token = await _platform.GetSecureAsync(TokenKey);
            if (!string.IsNullOrWhiteSpace(token))
            {
                var hash = AuthCrypto.Sha256Hex(token);
                await using var db = await _factory.CreateDbContextAsync();
                var session = await db.AuthSessions.FirstOrDefaultAsync(s => s.TokenHash == hash);
                if (session is not null)
                {
                    var user = session.ExpiresUtc > DateTime.UtcNow
                        ? await db.AppUsers.AsNoTracking().FirstOrDefaultAsync(u => u.Id == session.UserId) : null;
                    if (user is not null && user.IsActive) { Current = ToUser(user); _token = token; }
                    else
                    {
                        db.AuthSessions.Remove(session);
                        await db.SaveChangesAsync();
                        await _platform.RemoveSecureAsync(TokenKey);
                    }
                }
            }
        }
        catch (Exception) { Current = null; }
        finally { IsReady = true; Changed?.Invoke(); }
    }

    public async Task<bool> NeedsSetupAsync()
    {
        try
        {
            await using var db = await _factory.CreateDbContextAsync();
            return !await db.AppUsers.AnyAsync();
        }
        catch (Exception) { return false; }
    }

    /// <summary>Called on every page change: picks up module toggles and signs out accounts that were turned off.</summary>
    public async Task RefreshAsync()
    {
        if (Current is null) return;
        try
        {
            await LoadAccessAsync();
            await using var db = await _factory.CreateDbContextAsync();
            var user = await db.AppUsers.AsNoTracking().FirstOrDefaultAsync(u => u.Id == Current.Id);
            var hash = _token is null ? "" : AuthCrypto.Sha256Hex(_token);
            var session = await db.AuthSessions.AsNoTracking().FirstOrDefaultAsync(s => s.TokenHash == hash);
            if (user is null || !user.IsActive || session is null || session.ExpiresUtc <= DateTime.UtcNow)
            {
                await SignOutAsync();
                return;
            }
            Current = ToUser(user);
            Changed?.Invoke();
        }
        catch (Exception) { /* a failed refresh must never lock someone out */ }
    }

    // ------------------------------------------------------------ first-run setup (web needs a key from the server's disk)
    public bool SetupKeyRequired => !_platform.IsNative;

    private string? DataDirectory()
    {
        var info = _services.GetService<DbInfo>();
        var dir = info is null ? null : Path.GetDirectoryName(info.FilePath);
        return string.IsNullOrEmpty(dir) ? null : dir;
    }

    private string? GetSetupKey(bool create)
    {
        var env = Environment.GetEnvironmentVariable("PRINTSHOP_SETUP_KEY");
        if (!string.IsNullOrWhiteSpace(env)) return env.Trim();
        var dir = DataDirectory();
        if (dir is null) return null;
        var file = Path.Combine(dir, "setup-key.txt");
        try
        {
            if (File.Exists(file)) return File.ReadAllText(file).Trim();
            if (!create) return null;
            Directory.CreateDirectory(dir);
            var key = AuthCrypto.NewPasskey();
            File.WriteAllText(file, key);
            return key;
        }
        catch (IOException) { return null; }
        catch (UnauthorizedAccessException) { return null; }
    }

    public string SetupHelp()
    {
        if (!SetupKeyRequired) return "";
        GetSetupKey(create: true);
        return "On the computer that runs the app, open the file App_Data\\setup-key.txt (or set the PRINTSHOP_SETUP_KEY environment variable) and type the key it contains.";
    }

    private bool SetupKeyMatches(string? typed)
    {
        var expected = GetSetupKey(create: false);
        if (expected is null) return false;
        var a = Encoding.UTF8.GetBytes(AuthCrypto.CleanKey(expected));
        var b = Encoding.UTF8.GetBytes(AuthCrypto.CleanKey(typed));
        return a.Length == b.Length && CryptographicOperations.FixedTimeEquals(a, b);
    }

    private void DeleteSetupKeyFile()
    {
        try
        {
            var dir = DataDirectory();
            if (dir is not null) File.Delete(Path.Combine(dir, "setup-key.txt"));
        }
        catch (Exception) { /* best effort */ }
    }

    // ------------------------------------------------------------ validation
    public static string? ValidateUsername(string? u)
    {
        if (string.IsNullOrWhiteSpace(u)) return "Choose a username.";
        return UserRx.IsMatch(u.Trim()) ? null : "Use 3 to 30 letters, numbers, dots, dashes or underscores (no spaces).";
    }

    public static string? ValidatePassword(string? p, string? username)
    {
        if (string.IsNullOrEmpty(p) || p.Length < 8) return "Use at least 8 characters.";
        if (p.Length > 128) return "That password is too long (128 characters at most).";
        var name = (username ?? "").Trim();
        if (name.Length >= 3 && p.Contains(name, StringComparison.OrdinalIgnoreCase)) return "Your password shouldn't contain your username.";
        if (Weak.Contains(p.ToLowerInvariant())) return "That password is too easy to guess.";
        return null;
    }

    private static string Clip(string? s, int max)
    {
        var t = (s ?? "").Trim();
        return t.Length <= max ? t : t[..max];
    }

    private static AuthUser ToUser(AppUser u) => new(u.Id, u.Username, u.DisplayName, u.Role, u.MustChangePassword);

    private static AppUser NewUser(string username, string display, string password, string role, bool mustChange)
    {
        var (hash, salt) = AuthCrypto.HashPassword(password);
        var name = username.Trim();
        return new AppUser
        {
            Username = name, UsernameKey = name.ToLowerInvariant(),
            DisplayName = string.IsNullOrWhiteSpace(display) ? name : Clip(display, 60),
            Role = role, PasswordHash = hash, PasswordSalt = salt, Iterations = AuthCrypto.CurrentIterations,
            MustChangePassword = mustChange, PasswordChangedUtc = DateTime.UtcNow
        };
    }

    // ------------------------------------------------------------ sign up / in / out
    public async Task<AuthResult> SetupSuperAdminAsync(string? setupKey, string? username, string? display, string? password, bool remember = true)
    {
        if (SetupKeyRequired && !SetupKeyMatches(setupKey)) { await Task.Delay(400); return AuthResult.Fail("That setup key isn't right."); }
        var err = ValidateUsername(username) ?? ValidatePassword(password, username);
        if (err is not null) return AuthResult.Fail(err);

        AppUser user;
        await using (var db = await _factory.CreateDbContextAsync())
        await using (var tx = await db.Database.BeginTransactionAsync())
        {
            if (await db.AppUsers.AnyAsync()) return AuthResult.Fail("Setup was already completed. Sign in instead.");
            user = NewUser(username!, display ?? "", password!, Roles.SuperAdmin, false);
            db.AppUsers.Add(user);
            await db.SaveChangesAsync();
            await tx.CommitAsync();
        }
        DeleteSetupKeyFile();
        return await StartSessionAsync(user, remember);
    }

    public async Task<AuthResult> SignUpAsync(string? passkey, string? username, string? display, string? password, bool remember)
    {
        await LoadAccessAsync();
        if (!_access.AllowSignUp) return AuthResult.Fail("Creating accounts is turned off. Ask your superadmin.");

        var norm = AuthCrypto.NormalizePasskey(passkey);
        if (norm.Length != 16) return AuthResult.Fail("That passkey doesn't look right. It has 16 letters and numbers.");
        var err = ValidateUsername(username) ?? ValidatePassword(password, username);
        if (err is not null) return AuthResult.Fail(err);

        var hash = AuthCrypto.Sha256Hex(norm);
        var now = DateTime.UtcNow;
        AppUser user;
        await using (var db = await _factory.CreateDbContextAsync())
        await using (var tx = await db.Database.BeginTransactionAsync())
        {
            var pk = await db.InvitePasskeys.AsNoTracking().FirstOrDefaultAsync(p => p.CodeHash == hash);
            if (pk is null || pk.RevokedUtc is not null || pk.UsedUtc is not null || (pk.ExpiresUtc is { } exp && exp < now))
            {
                await Task.Delay(400);
                return AuthResult.Fail("This passkey isn't valid. It may have been used, expired or revoked.");
            }

            var key = username!.Trim().ToLowerInvariant();
            if (await db.AppUsers.AnyAsync(u => u.UsernameKey == key)) return AuthResult.Fail("That username is taken. Try another one.");

            // claim the passkey first: only one person can win this, even if two try at the same moment
            var claimed = await db.InvitePasskeys.Where(p => p.Id == pk.Id && p.UsedUtc == null && p.RevokedUtc == null)
                .ExecuteUpdateAsync(s => s.SetProperty(p => p.UsedUtc, (DateTime?)now));
            if (claimed == 0) return AuthResult.Fail("This passkey was just used by someone else.");

            user = NewUser(username, display ?? "", password!, pk.Role, false);
            db.AppUsers.Add(user);
            await db.SaveChangesAsync();
            await db.InvitePasskeys.Where(p => p.Id == pk.Id).ExecuteUpdateAsync(s => s.SetProperty(p => p.UsedByUserId, (int?)user.Id));
            await tx.CommitAsync();
        }
        return await StartSessionAsync(user, remember);
    }

    public async Task<AuthResult> SignInAsync(string? username, string? password, bool remember)
    {
        var key = (username ?? "").Trim().ToLowerInvariant();
        if (key.Length == 0 || string.IsNullOrEmpty(password)) return AuthResult.Fail("Enter your username and password.");
        await LoadAccessAsync();

        await using var db = await _factory.CreateDbContextAsync();
        var user = await db.AppUsers.FirstOrDefaultAsync(u => u.UsernameKey == key);
        var now = DateTime.UtcNow;

        if (user is null)
        {
            AuthCrypto.Verify(password, Dummy.Value.Hash, Dummy.Value.Salt, AuthCrypto.CurrentIterations);   // same time as a real check
            await Task.Delay(300);
            return AuthResult.Fail("Incorrect username or password.");
        }

        if (user.LockedUntilUtc is { } until && until > now)
            return AuthResult.Fail("Too many attempts. Try again in " + Math.Max(1, (int)Math.Ceiling((until - now).TotalMinutes)) + " minute(s).");

        if (!AuthCrypto.Verify(password, user.PasswordHash, user.PasswordSalt, user.Iterations))
        {
            user.FailedAttempts++;
            if (user.FailedAttempts >= 5 && user.FailedAttempts % 5 == 0)
                user.LockedUntilUtc = now + (user.FailedAttempts >= 15 ? TimeSpan.FromMinutes(30) : user.FailedAttempts >= 10 ? TimeSpan.FromMinutes(15) : TimeSpan.FromMinutes(5));
            await db.SaveChangesAsync();
            await Task.Delay(300);
            var left = 5 - user.FailedAttempts % 5;
            return AuthResult.Fail("Incorrect username or password." + (left <= 2 && left > 0 ? " " + left + " more tries before a short lock." : ""));
        }

        if (!user.IsActive) return AuthResult.Fail("This account is turned off. Ask your superadmin.");

        user.FailedAttempts = 0;
        user.LockedUntilUtc = null;
        user.LastLoginUtc = now;
        if (user.Iterations < AuthCrypto.CurrentIterations)
        {
            var (h, s) = AuthCrypto.HashPassword(password);
            user.PasswordHash = h;
            user.PasswordSalt = s;
            user.Iterations = AuthCrypto.CurrentIterations;
        }
        await db.SaveChangesAsync();
        return await StartSessionAsync(user, remember);
    }

    private async Task<AuthResult> StartSessionAsync(AppUser user, bool remember)
    {
        var token = AuthCrypto.NewToken();
        var days = remember ? Math.Clamp(_access.SessionDays, 1, 365) : 1;
        await using (var db = await _factory.CreateDbContextAsync())
        {
            var now = DateTime.UtcNow;
            await db.AuthSessions.Where(s => s.ExpiresUtc < now).ExecuteDeleteAsync();
            db.AuthSessions.Add(new AuthSession
            {
                UserId = user.Id, TokenHash = AuthCrypto.Sha256Hex(token), ExpiresUtc = now.AddDays(days),
                Device = _platform.IsNative ? "App" : "Web"
            });
            await db.SaveChangesAsync();
        }
        if (remember) await _platform.SetSecureAsync(TokenKey, token);
        else await _platform.RemoveSecureAsync(TokenKey);

        _token = token;
        Current = ToUser(user);
        Changed?.Invoke();
        return AuthResult.Success;
    }

    public async Task SignOutAsync()
    {
        try
        {
            if (_token is not null)
            {
                var hash = AuthCrypto.Sha256Hex(_token);
                await using var db = await _factory.CreateDbContextAsync();
                await db.AuthSessions.Where(s => s.TokenHash == hash).ExecuteDeleteAsync();
            }
        }
        catch (Exception) { /* signing out must always succeed locally */ }
        await _platform.RemoveSecureAsync(TokenKey);
        _token = null;
        Current = null;
        Changed?.Invoke();
    }

    // ------------------------------------------------------------ own account
    public async Task<AuthResult> ChangePasswordAsync(string? current, string? next)
    {
        if (Current is null) return AuthResult.Fail("Sign in first.");
        var err = ValidatePassword(next, Current.Username);
        if (err is not null) return AuthResult.Fail(err);
        if (current == next) return AuthResult.Fail("Choose a password that is different from the current one.");

        await using var db = await _factory.CreateDbContextAsync();
        var user = await db.AppUsers.FirstOrDefaultAsync(u => u.Id == Current.Id);
        if (user is null || !user.IsActive) return AuthResult.Fail("This account is no longer available.");
        if (!AuthCrypto.Verify(current ?? "", user.PasswordHash, user.PasswordSalt, user.Iterations))
        {
            await Task.Delay(300);
            return AuthResult.Fail("Your current password isn't right.");
        }

        var (hash, salt) = AuthCrypto.HashPassword(next!);
        user.PasswordHash = hash;
        user.PasswordSalt = salt;
        user.Iterations = AuthCrypto.CurrentIterations;
        user.MustChangePassword = false;
        user.PasswordChangedUtc = DateTime.UtcNow;

        var keep = _token is null ? "" : AuthCrypto.Sha256Hex(_token);
        await db.AuthSessions.Where(s => s.UserId == user.Id && s.TokenHash != keep).ExecuteDeleteAsync();   // other devices must sign in again
        await db.SaveChangesAsync();

        Current = ToUser(user);
        Changed?.Invoke();
        return AuthResult.Success;
    }

    public async Task<AuthResult> UpdateDisplayNameAsync(string? display)
    {
        if (Current is null) return AuthResult.Fail("Sign in first.");
        var name = Clip(display, 60);
        if (name.Length == 0) return AuthResult.Fail("Your name can't be empty.");
        await using var db = await _factory.CreateDbContextAsync();
        var user = await db.AppUsers.FirstOrDefaultAsync(u => u.Id == Current.Id);
        if (user is null) return AuthResult.Fail("This account is no longer available.");
        user.DisplayName = name;
        await db.SaveChangesAsync();
        Current = ToUser(user);
        Changed?.Invoke();
        return AuthResult.Success;
    }

    // ------------------------------------------------------------ module access
    public async Task<AccessSettings> LoadAccessAsync()
    {
        _access = await JsonStore.LoadAsync<AccessSettings>(_factory, AccessKey);
        _access.Cashier ??= new Dictionary<string, bool>();
        return _access;
    }

    public async Task<AuthResult> SaveAccessAsync(AccessSettings next)
    {
        await using var db = await _factory.CreateDbContextAsync();
        if (!await AdminOkAsync(db)) return AuthResult.Fail("Only a superadmin can change this.");
        next.SessionDays = Math.Clamp(next.SessionDays, 1, 365);
        await JsonStore.SaveAsync(_factory, AccessKey, next);
        _access = next;
        Changed?.Invoke();
        return AuthResult.Success;
    }

    public bool IsModuleOn(string key) =>
        _access.Cashier.TryGetValue(key, out var on) ? on : AppModules.Find(key)?.CashierDefault ?? false;

    public bool CanAccess(string? rawPath)
    {
        if (Current is null) return false;
        var path = AppModules.Normalize(rawPath);
        if (AppModules.Matches(path, "/account")) return true;
        if (Current.IsSuperAdmin) return true;
        if (AppModules.AdminOnly.Any(p => AppModules.Matches(path, p))) return false;
        var module = AppModules.ForPath(path);
        return module is null || IsModuleOn(module.Key);
    }

    public string FirstAllowedPath()
    {
        foreach (var m in AppModules.All)
            if (IsSuperAdmin || IsModuleOn(m.Key)) return m.Href;
        return "/account";
    }

    /// <summary>CSS that hides the menu links a cashier can't use.</summary>
    public string NavCss()
    {
        if (Current is null || Current.IsSuperAdmin) return "";
        var sb = new StringBuilder();
        foreach (var m in AppModules.All)
        {
            if (IsModuleOn(m.Key)) continue;
            if (m.Href == "/") sb.Append("a.ps-nl[href=\"/\"],a.ps-pi[href=\"/\"],a.ps-bn[href=\"/\"]{display:none!important}");
            else sb.Append("a[href^=\"").Append(m.Href).Append("\"]{display:none!important}");
        }
        foreach (var p in AppModules.AdminOnly) sb.Append("a[href^=\"").Append(p).Append("\"]{display:none!important}");
        return sb.ToString();
    }

    // ------------------------------------------------------------ superadmin tools
    private async Task<bool> AdminOkAsync(AppDbContext db)
    {
        if (Current is null || !Current.IsSuperAdmin) return false;
        var user = await db.AppUsers.AsNoTracking().FirstOrDefaultAsync(u => u.Id == Current.Id);
        return user is not null && user.IsActive && user.Role == Roles.SuperAdmin;
    }

    public async Task<(AuthResult Result, string? Code)> CreatePasskeyAsync(string? note, string role, int? validDays)
    {
        await using var db = await _factory.CreateDbContextAsync();
        if (!await AdminOkAsync(db)) return (AuthResult.Fail("Only a superadmin can create passkeys."), null);
        if (role != Roles.SuperAdmin) role = Roles.Cashier;

        for (var attempt = 0; attempt < 5; attempt++)
        {
            var code = AuthCrypto.NewPasskey();
            var norm = AuthCrypto.NormalizePasskey(code);
            var hash = AuthCrypto.Sha256Hex(norm);
            if (await db.InvitePasskeys.AnyAsync(p => p.CodeHash == hash)) continue;

            db.InvitePasskeys.Add(new InvitePasskey
            {
                CodeHash = hash, Hint = norm[^4..], Role = role, Note = string.IsNullOrWhiteSpace(note) ? null : Clip(note, 120),
                ExpiresUtc = validDays is > 0 ? DateTime.UtcNow.AddDays(validDays.Value) : null,
                CreatedByUserId = Current!.Id
            });
            await db.SaveChangesAsync();
            return (AuthResult.Success, code);
        }
        return (AuthResult.Fail("Couldn't create a unique passkey. Try again."), null);
    }

    public async Task<List<PasskeyRow>> ListPasskeysAsync()
    {
        await using var db = await _factory.CreateDbContextAsync();
        if (!await AdminOkAsync(db)) return new List<PasskeyRow>();

        var rows = await db.InvitePasskeys.AsNoTracking().OrderByDescending(p => p.Id).Take(100).ToListAsync();
        var ids = rows.Where(r => r.UsedByUserId != null).Select(r => r.UsedByUserId!.Value).Distinct().ToList();
        var names = await db.AppUsers.AsNoTracking().Where(u => ids.Contains(u.Id)).ToDictionaryAsync(u => u.Id, u => u.Username);
        var now = DateTime.UtcNow;

        return rows.Select(r => new PasskeyRow(r.Id, r.Hint, r.Role, r.Note,
            r.UsedUtc is not null ? "Used" : r.RevokedUtc is not null ? "Revoked" : r.ExpiresUtc is { } e && e < now ? "Expired" : "Active",
            r.CreatedAt, r.ExpiresUtc, r.UsedByUserId is { } uid && names.TryGetValue(uid, out var n) ? n : null)).ToList();
    }

    public async Task<AuthResult> RevokePasskeyAsync(int id)
    {
        await using var db = await _factory.CreateDbContextAsync();
        if (!await AdminOkAsync(db)) return AuthResult.Fail("Only a superadmin can do this.");
        var now = DateTime.UtcNow;
        await db.InvitePasskeys.Where(p => p.Id == id && p.UsedUtc == null && p.RevokedUtc == null)
            .ExecuteUpdateAsync(s => s.SetProperty(p => p.RevokedUtc, (DateTime?)now));
        return AuthResult.Success;
    }

    public async Task<List<UserRow>> ListUsersAsync()
    {
        await using var db = await _factory.CreateDbContextAsync();
        if (!await AdminOkAsync(db)) return new List<UserRow>();
        var now = DateTime.UtcNow;
        var users = await db.AppUsers.AsNoTracking().OrderBy(u => u.Role).ThenBy(u => u.Username).ToListAsync();
        return users.Select(u => new UserRow(u.Id, u.Username, u.DisplayName, u.Role, u.IsActive,
            u.LockedUntilUtc is { } l && l > now, u.CreatedAt, u.LastLoginUtc)).ToList();
    }

    public async Task<AuthResult> SetUserActiveAsync(int id, bool active)
    {
        await using var db = await _factory.CreateDbContextAsync();
        if (!await AdminOkAsync(db)) return AuthResult.Fail("Only a superadmin can do this.");
        var user = await db.AppUsers.FirstOrDefaultAsync(u => u.Id == id);
        if (user is null) return AuthResult.Fail("That account no longer exists.");

        if (!active)
        {
            if (user.Id == Current!.Id) return AuthResult.Fail("You can't turn off your own account.");
            if (user.Role == Roles.SuperAdmin && !await db.AppUsers.AnyAsync(u => u.Id != id && u.Role == Roles.SuperAdmin && u.IsActive))
                return AuthResult.Fail("At least one active superadmin is required.");
        }

        user.IsActive = active;
        if (active) { user.FailedAttempts = 0; user.LockedUntilUtc = null; }
        await db.SaveChangesAsync();
        if (!active) await db.AuthSessions.Where(s => s.UserId == id).ExecuteDeleteAsync();
        return AuthResult.Success;
    }

    public async Task<AuthResult> AdminResetPasswordAsync(int id, string? newPassword)
    {
        await using var db = await _factory.CreateDbContextAsync();
        if (!await AdminOkAsync(db)) return AuthResult.Fail("Only a superadmin can do this.");
        var user = await db.AppUsers.FirstOrDefaultAsync(u => u.Id == id);
        if (user is null) return AuthResult.Fail("That account no longer exists.");
        var err = ValidatePassword(newPassword, user.Username);
        if (err is not null) return AuthResult.Fail(err);

        var (hash, salt) = AuthCrypto.HashPassword(newPassword!);
        user.PasswordHash = hash;
        user.PasswordSalt = salt;
        user.Iterations = AuthCrypto.CurrentIterations;
        user.MustChangePassword = true;
        user.FailedAttempts = 0;
        user.LockedUntilUtc = null;
        await db.SaveChangesAsync();
        await db.AuthSessions.Where(s => s.UserId == id).ExecuteDeleteAsync();
        return AuthResult.Success;
    }

    public async Task<AuthResult> SignOutUserEverywhereAsync(int id)
    {
        await using var db = await _factory.CreateDbContextAsync();
        if (!await AdminOkAsync(db)) return AuthResult.Fail("Only a superadmin can do this.");
        var keep = id == Current!.Id && _token is not null ? AuthCrypto.Sha256Hex(_token) : "";
        await db.AuthSessions.Where(s => s.UserId == id && s.TokenHash != keep).ExecuteDeleteAsync();
        return AuthResult.Success;
    }

    public async Task<AuthResult> SignOutEveryoneElseAsync()
    {
        await using var db = await _factory.CreateDbContextAsync();
        if (!await AdminOkAsync(db)) return AuthResult.Fail("Only a superadmin can do this.");
        var keep = _token is null ? "" : AuthCrypto.Sha256Hex(_token);
        await db.AuthSessions.Where(s => s.TokenHash != keep).ExecuteDeleteAsync();
        return AuthResult.Success;
    }
}
'@

# =====================================================================
Write-Host "`n[4/8] Platform: secure storage and copy to clipboard"
# =====================================================================
[void](PatchFile "$shared\Services\IPlatformService.cs" @(@{
    P = 'Task PrintAsync\(\);'
    R = '/// <summary>Small secrets (the sign-in token): Android Keystore in the app, the browser''s local storage on the web.</summary>' + "`r`n    " +
        'Task<string?> GetSecureAsync(string key);' + "`r`n    " + 'Task SetSecureAsync(string key, string value);' + "`r`n    " +
        'Task RemoveSecureAsync(string key);' + "`r`n    " + 'Task CopyTextAsync(string text);' + "`r`n`r`n    " + '<<M>>'
    Done = 'GetSecureAsync' }) "IPlatformService: secure storage")

[void](PatchFile "$web\Services\WebPlatformService.cs" @(@{
    P = 'public async Task PrintAsync\(\) => await js\.InvokeVoidAsync\("psPrint"\);'
    R = @'
public async Task<string?> GetSecureAsync(string key)
    {
        try { return await js.InvokeAsync<string?>("localStorage.getItem", "ps." + key); }
        catch (Exception) { return null; }
    }

    public async Task SetSecureAsync(string key, string value)
    {
        try { await js.InvokeVoidAsync("localStorage.setItem", "ps." + key, value); }
        catch (Exception) { /* storage blocked: the person just signs in again next time */ }
    }

    public async Task RemoveSecureAsync(string key)
    {
        try { await js.InvokeVoidAsync("localStorage.removeItem", "ps." + key); }
        catch (Exception) { /* nothing to remove */ }
    }

    public async Task CopyTextAsync(string text)
    {
        try { await js.InvokeVoidAsync("navigator.clipboard.writeText", text); }
        catch (Exception) { /* clipboard blocked by the browser */ }
    }

    <<M>>
'@
    Done = 'GetSecureAsync' }) "WebPlatformService: secure storage")

[void](PatchFile "$maui\Services\MauiPlatformService.cs" @(@{
    P = 'public Task PrintAsync\(\) => Task\.CompletedTask;'
    R = @'
public async Task<string?> GetSecureAsync(string key)
    {
        try { return await SecureStorage.Default.GetAsync(key); }
        catch (Exception)
        {
            try { SecureStorage.Default.Remove(key); } catch (Exception) { /* keystore unavailable */ }
            return null;
        }
    }

    public async Task SetSecureAsync(string key, string value)
    {
        try { await SecureStorage.Default.SetAsync(key, value); }
        catch (Exception) { /* keystore unavailable: the person just signs in again next time */ }
    }

    public Task RemoveSecureAsync(string key)
    {
        try { SecureStorage.Default.Remove(key); }
        catch (Exception) { /* nothing to remove */ }
        return Task.CompletedTask;
    }

    public Task CopyTextAsync(string text) =>
        MainThread.InvokeOnMainThreadAsync(() => Clipboard.Default.SetTextAsync(text));

    <<M>>
'@
    Done = 'GetSecureAsync' }) "MauiPlatformService: secure storage")

# =====================================================================
Write-Host "`n[5/8] Screens: sign-in gate, sign-in / create account, team & access, my account"
# =====================================================================
Write-File "$shared\Components\Layout\AuthLayout.razor" @'
@inherits LayoutComponentBase
@implements IDisposable
@inject AuthService Auth
@inject SettingsService Prefs
@inject NavigationManager Nav

@if (!Auth.IsReady)
{
    <div class="ps-auth-boot" aria-busy="true"><i></i></div>
}
else if (!Auth.IsSignedIn)
{
    @Providers
    <AuthScreen NeedsSetup="_needsSetup" />
}
else if (!Auth.CanAccess(CurrentPath) || (Auth.Current!.MustChangePassword && CurrentPath != "/account"))
{
    @Providers
    <div class="ps-auth">
        <div class="ps-auth-card">
            <div class="ps-auth-brand">
                <span class="ps-logo-box">@Initial</span>
                <div class="ps-auth-name"><b>@Prefs.Current.BusinessName</b><small>@Auth.Current!.DisplayName</small></div>
            </div>
            <h2 style="margin:0;font-size:1.125rem">@(Auth.Current.MustChangePassword ? "Choose a new password first" : "This section isn't available to you")</h2>
            <p class="ps-help" style="margin:0">
                @(Auth.Current.MustChangePassword
                    ? "Your superadmin reset your password. Set a new one to continue."
                    : "Your superadmin has turned this part of the app off for your account.")
            </p>
            <MudButton Href="@(Auth.Current.MustChangePassword ? "/account" : Auth.FirstAllowedPath())" Variant="Variant.Filled" Color="Color.Primary" FullWidth="true">
                @(Auth.Current.MustChangePassword ? "Change password" : "Go back")
            </MudButton>
            <MudButton OnClick="SignOutAsync" Variant="Variant.Text" FullWidth="true">Sign out</MudButton>
        </div>
    </div>
}
else
{
    <style>@((MarkupString)Auth.NavCss())</style>
    @Body
}

@code {
    private MudTheme _theme = new();
    private bool _needsSetup, _started;

    private string CurrentPath => AppModules.Normalize("/" + Nav.ToBaseRelativePath(Nav.Uri));
    private string Initial => string.IsNullOrWhiteSpace(Prefs.Current.BusinessName) ? "P" : Prefs.Current.BusinessName.Trim()[..1].ToUpperInvariant();

    private RenderFragment Providers => @<text>
        <MudThemeProvider Theme="_theme" IsDarkMode="Prefs.Current.DarkMode" />
        <MudPopoverProvider />
        <MudSnackbarProvider />
        <ThemeStyle />
    </text>;

    protected override async Task OnInitializedAsync()
    {
        await Prefs.EnsureLoadedAsync();
        _theme = BuildTheme();
        Prefs.Changed += OnPrefsChanged;
        Auth.Changed += OnAuthChanged;
        Nav.LocationChanged += OnLocationChanged;
    }

    protected override async Task OnAfterRenderAsync(bool firstRender)
    {
        if (!_started)
        {
            _started = true;
            await Auth.InitializeAsync();          // needs the browser, so it runs after the first render
            _needsSetup = await Auth.NeedsSetupAsync();
            StateHasChanged();
            return;
        }

        if (!Auth.IsSignedIn) return;
        var path = CurrentPath;
        if (Auth.Current!.MustChangePassword && path != "/account") Nav.NavigateTo("/account", replace: true);
        else if (path == "/" && !Auth.CanAccess("/")) Nav.NavigateTo(Auth.FirstAllowedPath(), replace: true);
    }

    private MudTheme BuildTheme()
    {
        var p = Prefs.Current;
        return new MudTheme
        {
            PaletteLight = new PaletteLight { Primary = p.Primary, Secondary = p.Secondary },
            PaletteDark = new PaletteDark { Primary = p.Primary, Secondary = p.Secondary, Background = "#0B1115", Surface = "#121A20" }
        };
    }

    private void OnPrefsChanged() => _ = InvokeAsync(() => { _theme = BuildTheme(); StateHasChanged(); });

    private void OnAuthChanged()
    {
        if (Auth.IsSignedIn) _needsSetup = false;
        _ = InvokeAsync(StateHasChanged);
    }

    private void OnLocationChanged(object? sender, LocationChangedEventArgs e) =>
        _ = InvokeAsync(async () => { await Auth.RefreshAsync(); StateHasChanged(); });

    private Task SignOutAsync() => Auth.SignOutAsync();

    public void Dispose()
    {
        Prefs.Changed -= OnPrefsChanged;
        Auth.Changed -= OnAuthChanged;
        Nav.LocationChanged -= OnLocationChanged;
    }
}
'@

Write-File "$shared\Components\Shared\AuthScreen.razor" @'
@inject AuthService Auth
@inject SettingsService Prefs

<div class="ps-auth">
    <div class="ps-auth-card">
        <div class="ps-auth-brand">
            <span class="ps-logo-box">@Initial</span>
            <div class="ps-auth-name"><b>@Prefs.Current.BusinessName</b><small>@Subtitle</small></div>
        </div>

        @if (!NeedsSetup && Auth.Access.AllowSignUp)
        {
            <div class="ps-seg-group is-full">
                <button type="button" class="@(_mode == Mode.SignIn ? "ps-seg is-on" : "ps-seg")" @onclick="@(() => Switch(Mode.SignIn))">Sign in</button>
                <button type="button" class="@(_mode == Mode.SignUp ? "ps-seg is-on" : "ps-seg")" @onclick="@(() => Switch(Mode.SignUp))">Create account</button>
            </div>
        }

        <div class="ps-auth-form">
            @if (Active == Mode.Setup)
            {
                <p class="ps-help" style="margin:0">Welcome! Create the owner account. As superadmin you control the team, the passkeys and which modules cashiers can use.</p>
                @if (Auth.SetupKeyRequired)
                {
                    <MudTextField T="string" @bind-Value="_setupKey" Label="Setup key" Variant="Variant.Outlined" Margin="Margin.Dense" Immediate="true" />
                    <p class="ps-help" style="margin:0">@Auth.SetupHelp()</p>
                }
            }
            else if (Active == Mode.SignUp)
            {
                <p class="ps-help" style="margin:0">Enter the one-time passkey your superadmin gave you.</p>
                <MudTextField T="string" Value="_passkey" ValueChanged="OnPasskey" Label="Passkey" Placeholder="XXXX-XXXX-XXXX-XXXX"
                              Variant="Variant.Outlined" Margin="Margin.Dense" Immediate="true" MaxLength="19" Class="ps-passkey" />
            }

            @if (Active != Mode.SignIn)
            {
                <MudTextField T="string" @bind-Value="_display" Label="Your name" Variant="Variant.Outlined" Margin="Margin.Dense" MaxLength="60" />
            }

            <MudTextField T="string" @bind-Value="_username" Label="Username" Variant="Variant.Outlined" Margin="Margin.Dense"
                          MaxLength="30" UserAttributes="AcUser" OnKeyDown="OnKey" />

            <MudTextField T="string" @bind-Value="_password" Label="Password" Variant="Variant.Outlined" Margin="Margin.Dense" Immediate="true"
                          InputType="@(_show ? InputType.Text : InputType.Password)" Adornment="Adornment.End"
                          AdornmentIcon="@(_show ? Icons.Material.Rounded.VisibilityOff : Icons.Material.Rounded.Visibility)"
                          OnAdornmentClick="ToggleShow" AdornmentAriaLabel="Show or hide password" MaxLength="128"
                          UserAttributes="@(Active == Mode.SignIn ? AcCurrent : AcNew)" OnKeyDown="OnKey" />

            @if (Active != Mode.SignIn)
            {
                <div class="ps-strength" aria-hidden="true">
                    @for (var i = 1; i <= 4; i++)
                    {
                        <i class="@(Strength(_password) >= i ? "on s" + Strength(_password) : "")"></i>
                    }
                </div>
                <MudTextField T="string" @bind-Value="_confirm" Label="Confirm password" Variant="Variant.Outlined" Margin="Margin.Dense"
                              InputType="@(_show ? InputType.Text : InputType.Password)" MaxLength="128" UserAttributes="AcNew" OnKeyDown="OnKey" />
            }

            @if (Active != Mode.Setup)
            {
                <MudCheckBox T="bool" @bind-Value="_remember" Color="Color.Primary" Label="Keep me signed in on this device" />
            }

            @if (_error is not null)
            {
                <div class="ps-hint ps-hint-err" role="alert">@_error</div>
            }

            <MudButton Variant="Variant.Filled" Color="Color.Primary" FullWidth="true" Size="Size.Large" OnClick="SubmitAsync" Disabled="_busy">
                @(_busy ? "Please wait..." : ButtonText)
            </MudButton>

            <p class="ps-help" style="margin:0;text-align:center">@Footer</p>
        </div>
    </div>
</div>

@code {
    private enum Mode { SignIn, SignUp, Setup }

    private static readonly Dictionary<string, object> AcUser = new() { ["autocomplete"] = "username" };
    private static readonly Dictionary<string, object> AcCurrent = new() { ["autocomplete"] = "current-password" };
    private static readonly Dictionary<string, object> AcNew = new() { ["autocomplete"] = "new-password" };

    [Parameter] public bool NeedsSetup { get; set; }

    private Mode _mode = Mode.SignIn;
    private string _username = "", _display = "", _password = "", _confirm = "", _passkey = "", _setupKey = "";
    private string? _error;
    private bool _busy, _show, _remember = true;

    private Mode Active => NeedsSetup ? Mode.Setup : _mode;
    private string Initial => string.IsNullOrWhiteSpace(Prefs.Current.BusinessName) ? "P" : Prefs.Current.BusinessName.Trim()[..1].ToUpperInvariant();

    private string Subtitle => Active switch
    {
        Mode.Setup => "First-time setup",
        Mode.SignUp => "Create your account",
        _ => "Sign in to continue"
    };

    private string ButtonText => Active switch
    {
        Mode.Setup => "Create owner account",
        Mode.SignUp => "Create account",
        _ => "Sign in"
    };

    private string Footer => Active switch
    {
        Mode.Setup => "You can add cashiers later with one-time passkeys.",
        Mode.SignUp => "Each passkey works once. Ask your superadmin for a new one if it doesn't work.",
        _ => "Forgot your password? Ask your superadmin to reset it."
    };

    private void Switch(Mode m) { _mode = m; _error = null; }
    private void ToggleShow() => _show = !_show;

    private void OnPasskey(string? value)
    {
        var clean = new string((value ?? "").ToUpperInvariant().Where(char.IsLetterOrDigit).Take(16).ToArray());
        _passkey = string.Join("-", Enumerable.Range(0, (clean.Length + 3) / 4)
            .Select(i => clean.Substring(i * 4, Math.Min(4, clean.Length - i * 4))));
    }

    private static int Strength(string? p)
    {
        if (string.IsNullOrEmpty(p)) return 0;
        var s = 0;
        if (p.Length >= 8) s++;
        if (p.Length >= 12) s++;
        if (p.Any(char.IsDigit) && p.Any(char.IsLetter)) s++;
        if (p.Any(c => !char.IsLetterOrDigit(c)) || (p.Any(char.IsUpper) && p.Any(char.IsLower))) s++;
        return Math.Max(1, s);
    }

    private async Task OnKey(KeyboardEventArgs e)
    {
        if (e.Key == "Enter") await SubmitAsync();
    }

    private async Task SubmitAsync()
    {
        if (_busy) return;
        _error = null;
        _busy = true;
        try
        {
            AuthResult result;
            switch (Active)
            {
                case Mode.Setup:
                    if (_password != _confirm) { _error = "The two passwords don't match."; return; }
                    result = await Auth.SetupSuperAdminAsync(_setupKey, _username, _display, _password);
                    break;
                case Mode.SignUp:
                    if (_password != _confirm) { _error = "The two passwords don't match."; return; }
                    result = await Auth.SignUpAsync(_passkey, _username, _display, _password, _remember);
                    break;
                default:
                    result = await Auth.SignInAsync(_username, _password, _remember);
                    break;
            }

            if (!result.Ok) _error = result.Error;
            else { _password = ""; _confirm = ""; _passkey = ""; }
        }
        catch (Exception ex)
        {
            _error = "Something went wrong: " + ex.Message;
        }
        finally
        {
            _busy = false;
        }
    }
}
'@

Write-File "$shared\Components\Pages\AccountPage.razor" @'
@page "/account"
@implements IDisposable
@inject AuthService Auth
@inject ISnackbar Snackbar

<PageTitle>My account</PageTitle>
<PageHeader Title="My account" Subtitle="@(Auth.Current is null ? "" : "Signed in as " + Auth.Current.Username)" />

@if (Auth.Current is { } me)
{
    <div class="ps-stack">
        @if (me.MustChangePassword)
        {
            <div class="ps-hint ps-hint-err">Your superadmin reset your password. Enter the temporary password below and choose a new one to continue.</div>
        }

        <div class="ps-card">
            <div class="ps-card-head"><b>Profile</b><span class="ps-badge @(me.IsSuperAdmin ? "ps-badge-ok" : "ps-badge-low")">@(me.IsSuperAdmin ? "SUPERADMIN" : "CASHIER")</span></div>
            <div class="ps-addrow">
                <MudTextField T="string" @bind-Value="_name" Label="Your name" Variant="Variant.Outlined" Margin="Margin.Dense" MaxLength="60" />
                <MudButton Variant="Variant.Outlined" Color="Color.Primary" OnClick="SaveNameAsync" Disabled="_busy">Save</MudButton>
            </div>
            <span class="ps-cell-sub">Username: @me.Username (can't be changed)</span>
        </div>

        <div class="ps-card">
            <div class="ps-card-head"><b>Change password</b></div>
            <div class="ps-stack">
                <MudTextField T="string" @bind-Value="_current" Label="@(me.MustChangePassword ? "Temporary password" : "Current password")" InputType="InputType.Password"
                              Variant="Variant.Outlined" Margin="Margin.Dense" MaxLength="128" />
                <MudTextField T="string" @bind-Value="_next" Label="New password" InputType="InputType.Password" Variant="Variant.Outlined"
                              Margin="Margin.Dense" MaxLength="128" HelperText="At least 8 characters" />
                <MudTextField T="string" @bind-Value="_confirm" Label="Confirm new password" InputType="InputType.Password" Variant="Variant.Outlined"
                              Margin="Margin.Dense" MaxLength="128" />
                @if (_error is not null) { <div class="ps-hint ps-hint-err" role="alert">@_error</div> }
                <div class="ps-form-actions" style="margin-top:0">
                    <MudButton Variant="Variant.Filled" Color="Color.Primary" OnClick="ChangePasswordAsync" Disabled="_busy">Change password</MudButton>
                </div>
            </div>
            <p class="ps-help" style="margin:8px 0 0">Changing your password signs you out of your other devices.</p>
        </div>

        <div class="ps-card">
            <div class="ps-card-head"><b>Session</b></div>
            <div style="display:flex;gap:8px;flex-wrap:wrap">
                <MudButton Variant="Variant.Outlined" Color="Color.Error" StartIcon="@Icons.Material.Rounded.Logout" OnClick="SignOutAsync">Sign out</MudButton>
                @if (me.IsSuperAdmin)
                {
                    <MudButton Href="/admin" Variant="Variant.Text" Color="Color.Primary">Team &amp; access</MudButton>
                }
            </div>
        </div>
    </div>
}

@code {
    private string _name = "", _current = "", _next = "", _confirm = "";
    private string? _error;
    private bool _busy;

    protected override void OnInitialized()
    {
        _name = Auth.Current?.DisplayName ?? "";
        Auth.Changed += OnChanged;
    }

    private void OnChanged() => _ = InvokeAsync(StateHasChanged);

    private async Task SaveNameAsync()
    {
        _busy = true;
        var r = await Auth.UpdateDisplayNameAsync(_name);
        Snackbar.Add(r.Ok ? "Name saved" : r.Error ?? "Couldn't save", r.Ok ? Severity.Success : Severity.Warning);
        _busy = false;
    }

    private async Task ChangePasswordAsync()
    {
        _error = null;
        if (_next != _confirm) { _error = "The two new passwords don't match."; return; }
        _busy = true;
        try
        {
            var r = await Auth.ChangePasswordAsync(_current, _next);
            if (r.Ok)
            {
                _current = ""; _next = ""; _confirm = "";
                Snackbar.Add("Password changed", Severity.Success);
            }
            else _error = r.Error;
        }
        finally { _busy = false; }
    }

    private Task SignOutAsync() => Auth.SignOutAsync();

    public void Dispose() => Auth.Changed -= OnChanged;
}
'@

Write-File "$shared\Components\Pages\AdminPage.razor" @'
@page "/admin"
@using System.Globalization
@inject AuthService Auth
@inject IPlatformService Platform
@inject ISnackbar Snackbar

<PageTitle>Team &amp; access</PageTitle>
<PageHeader Title="Team &amp; access" Subtitle="Accounts, passkeys and the modules cashiers can use" />

@if (!Auth.IsSuperAdmin)
{
    <div class="ps-hint ps-hint-err">Only a superadmin can open this page.</div>
}
else
{
    <div class="ps-tabs" role="tablist">
        @foreach (var t in Tabs)
        {
            <button type="button" role="tab" class="@(_tab == t.Key ? "ps-tab is-on" : "ps-tab")" @onclick="@(() => _tab = t.Key)">
                <MudIcon Icon="@t.Icon" Size="Size.Small" />@t.Title
            </button>
        }
    </div>

    @switch (_tab)
    {
        case "users":
            <div class="ps-card">
                <div class="ps-card-head"><b>Accounts</b><span class="ps-cell-sub">@_users.Count total</span></div>
                @foreach (var u in _users)
                {
                    <div class="@(u.IsActive ? "ps-urow" : "ps-urow is-off")">
                        <span class="ps-uav">@Initials(u.DisplayName)</span>
                        <div class="ps-cell-main">
                            <b>@u.DisplayName @if (u.Id == Auth.Current?.Id) { <span class="ps-cell-sub">(you)</span> }</b>
                            <span class="ps-cell-sub">@u.Username &middot; @LastSeen(u)</span>
                        </div>
                        <span class="@(u.Role == Roles.SuperAdmin ? "ps-badge ps-badge-ok" : "ps-badge ps-badge-low")">@(u.Role == Roles.SuperAdmin ? "SUPERADMIN" : "CASHIER")</span>
                        @if (!u.IsActive) { <span class="ps-badge ps-badge-out">OFF</span> }
                        else if (u.IsLocked) { <span class="ps-badge ps-badge-low">LOCKED</span> }
                        <MudMenu Icon="@Icons.Material.Rounded.MoreVert" AnchorOrigin="Origin.BottomRight" TransformOrigin="Origin.TopRight" Dense="true">
                            <MudMenuItem OnClick="@(() => ToggleUserAsync(u))" Disabled="@(u.Id == Auth.Current?.Id)">@(u.IsActive ? "Turn off account" : "Turn on account")</MudMenuItem>
                            <MudMenuItem OnClick="@(() => BeginReset(u))">Reset password</MudMenuItem>
                            <MudMenuItem OnClick="@(() => SignOutUserAsync(u))">Sign out everywhere</MudMenuItem>
                        </MudMenu>
                    </div>
                }
            </div>

            @if (_resetUser is not null)
            {
                <div class="ps-card" style="margin-top:12px">
                    <div class="ps-card-head"><b>Reset password for @_resetUser.Username</b></div>
                    <p class="ps-help">Give the person this temporary password. They choose a new one when they sign in, and they are signed out of every device now.</p>
                    <div class="ps-addrow">
                        <MudTextField T="string" @bind-Value="_resetPw" Label="Temporary password" Variant="Variant.Outlined" Margin="Margin.Dense" Immediate="true" />
                        <MudButton Variant="Variant.Outlined" OnClick="GeneratePw">Generate</MudButton>
                    </div>
                    <div class="ps-form-actions">
                        <MudButton OnClick="@(() => _resetUser = null)">Cancel</MudButton>
                        <MudButton Variant="Variant.Filled" Color="Color.Primary" OnClick="SaveResetAsync" Disabled="_busy">Save password</MudButton>
                    </div>
                </div>
            }
            break;

        case "keys":
            <div class="ps-card">
                <div class="ps-card-head"><b>Create a one-time passkey</b><span class="ps-cell-sub">Give it to the person who is joining</span></div>
                <MudTextField T="string" @bind-Value="_pkNote" Label="Who is it for? (optional)" Variant="Variant.Outlined" Margin="Margin.Dense" MaxLength="120" />
                <div class="ps-cell-sub" style="margin:12px 0 6px">Role</div>
                <div class="ps-seg-group">
                    <button type="button" class="@(_pkRole == Roles.Cashier ? "ps-seg is-on" : "ps-seg")" @onclick="@(() => _pkRole = Roles.Cashier)">Cashier</button>
                    <button type="button" class="@(_pkRole == Roles.SuperAdmin ? "ps-seg is-on" : "ps-seg")" @onclick="@(() => _pkRole = Roles.SuperAdmin)">Superadmin</button>
                </div>
                <div class="ps-cell-sub" style="margin:12px 0 6px">Valid for</div>
                <div class="ps-seg-group">
                    @foreach (var d in new[] { 1, 7, 30, 0 })
                    {
                        <button type="button" class="@(_pkDays == d ? "ps-seg is-on" : "ps-seg")" @onclick="@(() => _pkDays = d)">@(d == 0 ? "No expiry" : d + (d == 1 ? " day" : " days"))</button>
                    }
                </div>
                @if (_pkRole == Roles.SuperAdmin)
                {
                    <div class="ps-hint" style="margin-top:12px">A superadmin passkey creates an account with full control. Only give it to someone you trust completely.</div>
                }
                <div class="ps-form-actions">
                    <MudButton Variant="Variant.Filled" Color="Color.Primary" StartIcon="@Icons.Material.Rounded.VpnKey" OnClick="CreateKeyAsync" Disabled="_busy">Generate passkey</MudButton>
                </div>
            </div>

            @if (_newCode is not null)
            {
                <div class="ps-pkbox" style="margin-top:12px">
                    <div class="ps-cell-sub">Shown only once. Copy it now.</div>
                    <div class="ps-pkcode">@_newCode</div>
                    <MudButton Variant="Variant.Outlined" Color="Color.Primary" StartIcon="@Icons.Material.Rounded.ContentCopy" OnClick="CopyCodeAsync">Copy</MudButton>
                    <MudButton Variant="Variant.Text" OnClick="@(() => _newCode = null)">Done</MudButton>
                </div>
            }

            <div class="ps-card" style="margin-top:12px">
                <div class="ps-card-head"><b>Passkeys</b><span class="ps-cell-sub">Latest 100</span></div>
                @if (_keys.Count == 0) { <div class="ps-empty-inline">No passkeys yet.</div> }
                @foreach (var k in _keys)
                {
                    <div class="ps-urow">
                        <div class="ps-cell-main">
                            <b class="ps-mono">&bull;&bull;&bull;&bull;-&bull;&bull;&bull;&bull;-&bull;&bull;&bull;&bull;-@k.Hint</b>
                            <span class="ps-cell-sub">@(string.IsNullOrWhiteSpace(k.Note) ? "No note" : k.Note) &middot; @(k.Role == Roles.SuperAdmin ? "superadmin" : "cashier") &middot; @Describe(k)</span>
                        </div>
                        <span class="@KeyBadge(k.Status)">@k.Status.ToUpperInvariant()</span>
                        @if (k.Status == "Active")
                        {
                            <MudIconButton Icon="@Icons.Material.Rounded.Block" Size="Size.Small" Color="Color.Error" OnClick="@(() => RevokeAsync(k))" aria-label="Revoke" />
                        }
                    </div>
                }
            </div>
            break;

        case "modules":
            <div class="ps-card">
                <div class="ps-card-head"><b>Modules for cashiers</b><span class="ps-cell-sub">Superadmins always see everything</span></div>
                @foreach (var m in AppModules.All)
                {
                    var module = m;
                    <div class="ps-modrow">
                        <div class="ps-cell-main"><b>@module.Title</b><span class="ps-cell-sub">@module.Help</span></div>
                        <MudSwitch T="bool" Value="@(Auth.IsModuleOn(module.Key))" ValueChanged="@((bool on) => SetModuleAsync(module.Key, on))" Color="Color.Primary" />
                    </div>
                }
                <p class="ps-help" style="margin:10px 0 0">Always superadmin-only: Settings, Import &amp; export, Theme, Layout and Team &amp; access. A change reaches a signed-in cashier on their next page change.</p>
            </div>

            <div class="ps-card" style="margin-top:12px">
                <div class="ps-card-head"><b>Sign-up and sessions</b></div>
                <div class="ps-modrow">
                    <div class="ps-cell-main"><b>Allow new accounts</b><span class="ps-cell-sub">When off, passkeys can't be used to create accounts</span></div>
                    <MudSwitch T="bool" Value="Auth.Access.AllowSignUp" ValueChanged="@((bool on) => SetSignUpAsync(on))" Color="Color.Primary" />
                </div>
                <div class="ps-cell-sub" style="margin:12px 0 6px">Stay signed in for</div>
                <div class="ps-seg-group">
                    @foreach (var d in new[] { 7, 30, 90 })
                    {
                        <button type="button" class="@(Auth.Access.SessionDays == d ? "ps-seg is-on" : "ps-seg")" @onclick="@(() => SetDaysAsync(d))">@d days</button>
                    }
                </div>
            </div>
            break;

        default:
            <div class="ps-card">
                <div class="ps-card-head"><b>Security</b></div>
                <p class="ps-help">Passwords are stored as salted hashes and never shown. After 5 wrong tries an account is locked for 5 minutes, then 15, then 30. Passkeys are stored as hashes too, so a lost one can't be looked up: create a new one.</p>
                <MudButton Variant="Variant.Outlined" Color="Color.Error" StartIcon="@Icons.Material.Rounded.Logout" OnClick="SignOutOthersAsync" Disabled="_busy">Sign everyone else out</MudButton>
            </div>
            break;
    }
}

@code {
    private sealed record Tab(string Key, string Title, string Icon);

    private static readonly Tab[] Tabs =
    [
        new Tab("users", "Accounts", Icons.Material.Rounded.Group),
        new Tab("keys", "Passkeys", Icons.Material.Rounded.VpnKey),
        new Tab("modules", "Modules", Icons.Material.Rounded.ToggleOn),
        new Tab("security", "Security", Icons.Material.Rounded.Shield),
    ];

    private string _tab = "users";
    private List<UserRow> _users = new();
    private List<PasskeyRow> _keys = new();
    private UserRow? _resetUser;
    private string _resetPw = "", _pkNote = "", _pkRole = Roles.Cashier;
    private int _pkDays = 7;
    private string? _newCode;
    private bool _busy;

    protected override async Task OnInitializedAsync()
    {
        if (Auth.IsSuperAdmin) await LoadAsync();
    }

    private async Task LoadAsync()
    {
        _users = await Auth.ListUsersAsync();
        _keys = await Auth.ListPasskeysAsync();
    }

    private void Report(AuthResult r, string ok)
    {
        if (r.Ok) Snackbar.Add(ok, Severity.Success);
        else Snackbar.Add(r.Error ?? "That didn't work.", Severity.Warning);
    }

    private static string Initials(string name)
    {
        var parts = name.Split(' ', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
        if (parts.Length == 0) return "?";
        return parts.Length == 1 ? parts[0][..1].ToUpperInvariant() : (parts[0][..1] + parts[^1][..1]).ToUpperInvariant();
    }

    private static string LastSeen(UserRow u) =>
        u.LastLoginUtc is null ? "never signed in" : "last sign-in " + u.LastLoginUtc.Value.ToLocalTime().ToString("MMM d, h:mm tt", CultureInfo.InvariantCulture);

    private static string Describe(PasskeyRow k) => k.Status switch
    {
        "Used" => "used by " + (k.UsedBy ?? "someone"),
        "Active" => k.ExpiresUtc is null ? "no expiry" : "expires " + k.ExpiresUtc.Value.ToLocalTime().ToString("MMM d", CultureInfo.InvariantCulture),
        _ => k.CreatedUtc.ToLocalTime().ToString("MMM d", CultureInfo.InvariantCulture)
    };

    private static string KeyBadge(string status) => status switch
    {
        "Active" => "ps-badge ps-badge-ok",
        "Used" => "ps-badge ps-badge-low",
        _ => "ps-badge ps-badge-out"
    };

    private async Task ToggleUserAsync(UserRow u)
    {
        Report(await Auth.SetUserActiveAsync(u.Id, !u.IsActive), u.IsActive ? "Account turned off" : "Account turned on");
        await LoadAsync();
    }

    private async Task SignOutUserAsync(UserRow u)
    {
        Report(await Auth.SignOutUserEverywhereAsync(u.Id), "Signed out everywhere");
    }

    private void BeginReset(UserRow u)
    {
        _resetUser = u;
        _resetPw = AuthCrypto.NewTempPassword();
    }

    private void GeneratePw() => _resetPw = AuthCrypto.NewTempPassword();

    private async Task SaveResetAsync()
    {
        if (_resetUser is null) return;
        _busy = true;
        try
        {
            var r = await Auth.AdminResetPasswordAsync(_resetUser.Id, _resetPw);
            Report(r, "Password reset. Share the temporary password with " + _resetUser.Username + ".");
            if (r.Ok) { _resetUser = null; await LoadAsync(); }
        }
        finally { _busy = false; }
    }

    private async Task CreateKeyAsync()
    {
        _busy = true;
        try
        {
            var (result, code) = await Auth.CreatePasskeyAsync(_pkNote, _pkRole, _pkDays == 0 ? null : _pkDays);
            if (result.Ok) { _newCode = code; _pkNote = ""; await LoadAsync(); }
            else Snackbar.Add(result.Error ?? "Couldn't create the passkey.", Severity.Warning);
        }
        finally { _busy = false; }
    }

    private async Task CopyCodeAsync()
    {
        if (_newCode is null) return;
        await Platform.CopyTextAsync(_newCode);
        Snackbar.Add("Passkey copied", Severity.Success);
    }

    private async Task RevokeAsync(PasskeyRow k)
    {
        Report(await Auth.RevokePasskeyAsync(k.Id), "Passkey revoked");
        await LoadAsync();
    }

    private AccessSettings CloneAccess() => new()
    {
        Cashier = new Dictionary<string, bool>(Auth.Access.Cashier),
        AllowSignUp = Auth.Access.AllowSignUp,
        SessionDays = Auth.Access.SessionDays
    };

    private async Task SetModuleAsync(string key, bool on)
    {
        var next = CloneAccess();
        next.Cashier[key] = on;
        var r = await Auth.SaveAccessAsync(next);
        if (!r.Ok) Snackbar.Add(r.Error ?? "Couldn't save.", Severity.Warning);
    }

    private async Task SetSignUpAsync(bool on)
    {
        var next = CloneAccess();
        next.AllowSignUp = on;
        var r = await Auth.SaveAccessAsync(next);
        if (!r.Ok) Snackbar.Add(r.Error ?? "Couldn't save.", Severity.Warning);
    }

    private async Task SetDaysAsync(int days)
    {
        var next = CloneAccess();
        next.SessionDays = days;
        var r = await Auth.SaveAccessAsync(next);
        if (!r.Ok) Snackbar.Add(r.Error ?? "Couldn't save.", Severity.Warning);
    }

    private async Task SignOutOthersAsync()
    {
        _busy = true;
        try { Report(await Auth.SignOutEveryoneElseAsync(), "Everyone else was signed out"); }
        finally { _busy = false; }
    }
}
'@

# =====================================================================
Write-Host "`n[6/8] Wire it into the app"
# =====================================================================
$ml = "$shared\Components\Layout\MainLayout.razor"
$t = [System.IO.File]::ReadAllText($ml)
if ($t -notmatch '(?m)^\s*@layout\s') {
    Backup $ml
    [System.IO.File]::WriteAllText($ml, "@layout AuthLayout`r`n" + $t, $utf8)
    Write-Host "  patched MainLayout: sign-in gate"
} else { Write-Host "  ok      MainLayout: sign-in gate (already done)" }

[void](PatchFile $ml @(@{ P = '(class="ps-avatar" href=")/settings(")'; R = '<<1>>/account<<2>>'; Done = 'href="/account"' }) "MainLayout: avatar opens My account" -Quiet)

$navAdd = "`r`n            " + 'new NavItem("Team & access", "/admin", Icons.Material.Rounded.AdminPanelSettings),' + "`r`n            " + 'new NavItem("Account", "/account", Icons.Material.Rounded.AccountCircle),'
$navOk = PatchFile $ml @(@{ P = 'new(?: NavItem)?\("Theme", "/theme", [^\)]*\),'; R = '<<M>>' + $navAdd; Done = '"/admin"' }) "MainLayout: menu items" -Quiet
if (-not $navOk) { $navOk = PatchFile $ml @(@{ P = 'new(?: NavItem)?\("Layout", "/layout", [^\)]*\),'; R = '<<M>>' + $navAdd; Done = '"/admin"' }) "MainLayout: menu items" -Quiet }
if (-not $navOk) { $notes.Add("MainLayout: couldn't add the Account and Team & access menu items. Add them by hand (or open /account and /admin by address).") }

foreach ($f in "$web\Program.cs", "$maui\MauiProgram.cs") {
    [void](PatchFile $f @(@{ P = $regRx; R = '<<M>>' + "`r`n" + '<<1>><<2>>.AddScoped<AuthService>();'; Done = 'AuthService' }) ("Register AuthService in " + (Split-Path $f -Leaf)))
}

# =====================================================================
Write-Host "`n[7/8] Costing: operations cost that follows the materials used"
# =====================================================================
Write-File "$shared\Services\CostMath.cs" @'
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
'@

[void](PatchFile "$shared\Components\Dialogs\MaterialDialog.razor" @(
    @{ P = '<div><span class="ps-pill-info">Price per piece &middot; @PerPieceText</span></div>'
       R = '<<M>>' + "`r`n                " + '<MudNumericField T="decimal" @bind-Value="_m.OpsCostPerPiece" Label="Operations cost per piece" Variant="Variant.Outlined" Margin="Margin.Dense" Immediate="true" Min="0" Adornment="Adornment.Start" AdornmentText="@Prefs.Current.Currency" HelperText="Handling, water, cold storage, wastage. Added to a costing''s operations cost for every piece used." />'
       Done = 'OpsCostPerPiece' },
    @{ P = 'd\.SupplierLink = FormHelp\.N\(s\.SupplierLink\);'
       R = '<<M>>' + "`r`n        " + 'd.OpsCostPerPiece = Math.Max(0, s.OpsCostPerPiece);'
       Done = 'd.OpsCostPerPiece' }) "Material form: operations cost per piece")

$opsBlock = @'
@if (MatOpCost > 0)
                {
                    <div class="ps-opsmat">
                        <div class="ps-cell-sub">Added by the materials you use</div>
                        @foreach (var l in _mats.Where(l => l.MaterialId > 0 && MatOpsUnit(l.MaterialId) > 0))
                        {
                            <div class="ps-sum"><span>@_matById[l.MaterialId].Name <span class="ps-cell-sub">@l.Qty.ToString("0.##", CultureInfo.InvariantCulture) &times; @PerPc(MatOpsUnit(l.MaterialId))</span></span><span>@Prefs.Money(l.Qty * MatOpsUnit(l.MaterialId))</span></div>
                        }
                    </div>
                }

                <<M>>
'@
[void](PatchFile "$shared\Components\Pages\CostingEditor.razor" @(
    @{ P = 'private decimal OpCost => _ops\.Sum\(o => o\.Amount\);'
       R = 'private decimal ManualOpCost => _ops.Sum(o => o.Amount);' + "`r`n    " +
           'private decimal MatOpsUnit(int materialId) => _matById.TryGetValue(materialId, out var m) ? m.OpsCostPerPiece : 0;' + "`r`n    " +
           'private decimal MatOpCost => _mats.Sum(l => l.Qty * MatOpsUnit(l.MaterialId));' + "`r`n    " +
           'private decimal OpCost => ManualOpCost + MatOpCost;'
       Done = 'MatOpCost' },
    @{ P = '<div class="ps-sum"><span>Operation cost</span><b>@Prefs\.Money\(OpCost\)</b></div>'
       R = $opsBlock
       Done = 'ps-opsmat' }) "Costing editor: operations cost from materials")

# =====================================================================
Write-Host "`n[8/8] Styles"
# =====================================================================
$cssPath = "$shared\wwwroot\ps.css"
$css = [System.IO.File]::ReadAllText($cssPath)
$marker = "/* ==== AUTH ==== */"
$at = $css.IndexOf($marker)
if ($at -ge 0) { $css = $css.Substring(0, $at) }
Backup $cssPath
$add = @'
/* ==== AUTH ==== */
.ps-auth-boot{position:fixed;inset:0;display:grid;place-items:center;background:var(--mud-palette-background,#f3f5f7)}
.ps-auth-boot i{width:36px;height:36px;border:3px solid rgba(128,128,128,.25);border-top-color:var(--ps-g1,#0F766E);border-radius:50%;animation:ps-spin .8s linear infinite}
@keyframes ps-spin{to{transform:rotate(360deg)}}
@keyframes ps-auth-in{from{opacity:0;transform:translateY(8px)}to{opacity:1;transform:none}}
.ps-motion-off .ps-auth-boot i,.ps-motion-off .ps-auth-card{animation:none}
.ps-auth{min-height:100dvh;display:grid;place-items:center;padding:calc(20px + env(safe-area-inset-top)) 20px calc(20px + env(safe-area-inset-bottom));
  background:radial-gradient(520px 320px at 85% -5%,color-mix(in srgb,var(--ps-g2,#F59E0B) 38%,transparent),transparent 70%),
  radial-gradient(560px 360px at 0% 105%,color-mix(in srgb,var(--ps-g1,#0F766E) 45%,transparent),transparent 70%),var(--mud-palette-background,#f3f5f7)}
.ps-auth-card{width:min(440px,100%);display:flex;flex-direction:column;gap:14px;padding:22px;border:1px solid var(--mud-palette-lines-default,#e5e7eb);border-radius:24px;background:var(--mud-palette-surface,#fff);color:var(--mud-palette-text-primary,#111);box-shadow:0 28px 60px -28px rgba(0,0,0,.45);animation:ps-auth-in .22s ease}
.ps-auth-brand{display:flex;align-items:center;gap:12px}
.ps-auth-name{display:flex;flex-direction:column;min-width:0;line-height:1.2}
.ps-auth-name small{color:var(--mud-palette-text-secondary,#6b7280)}
.ps-auth-form{display:flex;flex-direction:column;gap:12px}
.ps-strength{display:grid;grid-template-columns:repeat(4,1fr);gap:4px}
.ps-strength i{height:4px;border-radius:4px;background:color-mix(in srgb,var(--mud-palette-text-primary,#111) 12%,transparent)}
.ps-strength i.on.s1{background:#DC2626}
.ps-strength i.on.s2{background:#F59E0B}
.ps-strength i.on.s3,.ps-strength i.on.s4{background:#16A34A}
.ps-passkey input,.ps-mono{font-family:ui-monospace,Menlo,Consolas,monospace;letter-spacing:.1em}
.ps-passkey input{text-transform:uppercase}
.ps-urow{display:flex;align-items:center;gap:10px;padding:10px 0;border-bottom:1px solid var(--mud-palette-lines-default)}
.ps-urow:last-child{border-bottom:0}
.ps-urow.is-off{opacity:.55}
.ps-uav{display:grid;place-items:center;flex:none;width:38px;height:38px;border-radius:50%;background:linear-gradient(135deg,var(--ps-g1),var(--ps-g2));color:#fff;font-size:.8125rem;font-weight:700}
.ps-modrow{display:flex;align-items:center;justify-content:space-between;gap:12px;padding:10px 0;border-bottom:1px solid var(--mud-palette-lines-default)}
.ps-modrow:last-of-type{border-bottom:0}
.ps-pkbox{padding:16px;border:1.5px dashed var(--ps-g1);border-radius:16px;text-align:center;background:color-mix(in srgb,var(--ps-g1) 7%,transparent)}
.ps-pkcode{margin:8px 0 12px;font:700 1.5rem ui-monospace,Menlo,Consolas,monospace;letter-spacing:.12em;word-break:break-all}
.ps-opsmat{margin:6px 0;padding:8px 10px;border-radius:12px;background:color-mix(in srgb,var(--mud-palette-text-primary) 4%,transparent)}
'@
[System.IO.File]::WriteAllText($cssPath, ($css.TrimEnd() + "`r`n`r`n" + $add), $utf8)
Write-Host "  updated wwwroot\ps.css"
foreach ($p in "$web\Components\App.razor", "$maui\wwwroot\index.html") {
    if (Test-Path $p) {
        $tx = [System.IO.File]::ReadAllText($p)
        $nx = [regex]::Replace($tx, 'ps\.css\?v=\d+', 'ps.css?v=12')
        if ($nx -ne $tx) { Backup $p; [System.IO.File]::WriteAllText($p, $nx, $utf8) }
    }
}

Get-ChildItem $root -Recurse -Directory -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -in 'bin','obj','.vs' } |
    ForEach-Object { Remove-Item $_.FullName -Recurse -Force -ErrorAction SilentlyContinue }

Write-Host ""
if ($notes.Count -gt 0) { Write-Host "Notes:" -ForegroundColor Yellow; $notes | ForEach-Object { Write-Host "  - $_" -ForegroundColor Yellow } }
Write-Host "Done. Backups: $backupDir" -ForegroundColor Green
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
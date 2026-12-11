using System.Text.RegularExpressions;
using Microsoft.EntityFrameworkCore;
using PrintShop.Data;

namespace PrintShop.Services;

public sealed class ThemeSettings
{
    public string Gradient { get; set; } = "accent";   // accent | custom | a preset key
    public string C1 { get; set; } = "#BE185D";
    public string C2 { get; set; } = "#F59E0B";
    public string Motion { get; set; } = "full";       // full | reduced | off
    public string IconName { get; set; } = "";
    public string IconStyle { get; set; } = "printer"; // printer | initials
}

/// <summary>Gradient colours and motion level. One shared copy for the whole app.</summary>
public static class ThemeExtras
{
    public sealed record Preset(string Key, string Name, string C1, string C2);

    public static readonly Preset[] Presets =
    [
        new Preset("accent", "My accent colours", "", ""),
        new Preset("gold", "Rose and gold", "#BE185D", "#F59E0B"),
        new Preset("ocean", "Ocean", "#0369A1", "#0D9488"),
        new Preset("sunset", "Sunset", "#C2410C", "#DB2777"),
        new Preset("violet", "Violet and rose", "#6D28D9", "#DB2777"),
        new Preset("forest", "Forest", "#166534", "#65A30D"),
        new Preset("royal", "Royal", "#1E3A8A", "#7C3AED"),
        new Preset("berry", "Berry", "#9D174D", "#F97316"),
        new Preset("slate", "Slate and sky", "#1E293B", "#0EA5E9"),
    ];

    private const string Key = "theme-extras";
    private static readonly Regex Hex = new("^#[0-9A-Fa-f]{6}$");
    private static readonly string[] Motions = ["full", "reduced", "off"];
    private static bool _loaded;

    public static ThemeSettings Current { get; private set; } = new();
    public static event Action? Changed;

    public static bool IsHex(string? v) => v is not null && Hex.IsMatch(v);

    public static async Task EnsureLoadedAsync(IDbContextFactory<AppDbContext> factory)
    {
        if (_loaded) return;
        Current = Normalize(await JsonStore.LoadAsync<ThemeSettings>(factory, Key));
        _loaded = true;
    }

    public static async Task UpdateAsync(IDbContextFactory<AppDbContext> factory, Action<ThemeSettings> change)
    {
        await EnsureLoadedAsync(factory);
        var next = new ThemeSettings
        {
            Gradient = Current.Gradient, C1 = Current.C1, C2 = Current.C2,
            Motion = Current.Motion, IconName = Current.IconName, IconStyle = Current.IconStyle
        };
        change(next);
        next = Normalize(next);
        await JsonStore.SaveAsync(factory, Key, next);
        Current = next;
        Changed?.Invoke();
    }

    /// <summary>The two gradient colours currently in effect.</summary>
    public static (string C1, string C2) Colors(ThemeSettings t, AppPreferences p)
    {
        if (t.Gradient == "custom" && IsHex(t.C1) && IsHex(t.C2)) return (t.C1, t.C2);
        var preset = Presets.FirstOrDefault(x => x.Key == t.Gradient);
        if (preset is not null && preset.Key != "accent" && preset.C1.Length > 0) return (preset.C1, preset.C2);
        return (IsHex(p.Primary) ? p.Primary : "#BE185D", IsHex(p.Secondary) ? p.Secondary : "#F59E0B");
    }

    private static ThemeSettings Normalize(ThemeSettings t)
    {
        if (!Motions.Contains(t.Motion)) t.Motion = "full";
        if (!IsHex(t.C1)) t.C1 = "#BE185D";
        if (!IsHex(t.C2)) t.C2 = "#F59E0B";
        if (t.Gradient != "custom" && !Presets.Any(x => x.Key == t.Gradient)) t.Gradient = "accent";
        if (t.IconStyle != "initials") t.IconStyle = "printer";
        t.IconName ??= "";
        return t;
    }
}
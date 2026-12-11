using Microsoft.EntityFrameworkCore;
using PrintShop.Data;

namespace PrintShop.Services;

public sealed class NavSettings
{
    public string Desktop { get; set; } = "sidebar";   // sidebar | rail | top | drawer
    public string Tablet { get; set; } = "drawer";     // drawer | top | bottom | rail | sidebar
    public string Phone { get; set; } = "bottom";      // bottom | drawer | top
    public bool ShowFab { get; set; } = true;
    public string BarStyle { get; set; } = "bar";      // bar | compact | pill
    public string BarLabels { get; set; } = "text";    // text | icons
}

/// <summary>How navigation looks on each screen size. One shared copy for the whole app.</summary>
public static class LayoutPrefs
{
    private const string Key = "layout-prefs";
    private static readonly string[] DesktopModes = ["sidebar", "rail", "top", "drawer"];
    private static readonly string[] TabletModes = ["sidebar", "rail", "top", "drawer", "bottom"];
    private static readonly string[] PhoneModes = ["bottom", "drawer", "top"];
    private static readonly string[] BarStyles = ["bar", "compact", "pill"];
    private static readonly string[] BarLabelModes = ["text", "icons"];
    private static bool _loaded;

    public static NavSettings Current { get; private set; } = new();
    public static event Action? Changed;

    public static async Task EnsureLoadedAsync(IDbContextFactory<AppDbContext> factory)
    {
        if (_loaded) return;
        Current = Normalize(await JsonStore.LoadAsync<NavSettings>(factory, Key));
        _loaded = true;
    }

    public static async Task UpdateAsync(IDbContextFactory<AppDbContext> factory, Action<NavSettings> change)
    {
        await EnsureLoadedAsync(factory);
        var next = new NavSettings
        {
            Desktop = Current.Desktop,
            Tablet = Current.Tablet,
            Phone = Current.Phone,
            ShowFab = Current.ShowFab,
            BarStyle = Current.BarStyle,
            BarLabels = Current.BarLabels
        };
        change(next);
        next = Normalize(next);
        await JsonStore.SaveAsync(factory, Key, next);
        Current = next;
        Changed?.Invoke();
    }

    private static NavSettings Normalize(NavSettings n)
    {
        if (!DesktopModes.Contains(n.Desktop)) n.Desktop = "sidebar";
        if (!TabletModes.Contains(n.Tablet)) n.Tablet = "drawer";
        if (!PhoneModes.Contains(n.Phone)) n.Phone = "bottom";
        if (!BarStyles.Contains(n.BarStyle)) n.BarStyle = "bar";
        if (!BarLabelModes.Contains(n.BarLabels)) n.BarLabels = "text";
        return n;
    }
}
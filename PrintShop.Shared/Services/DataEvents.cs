namespace PrintShop.Services;

/// <summary>Raised after data is saved so cached numbers (alerts, today's total) refresh at once.</summary>
public static class DataEvents
{
    public static event Action? Saved;

    public static void Notify()
    {
        try { Saved?.Invoke(); }
        catch (Exception) { /* a screen refresh must never break a save */ }
    }
}
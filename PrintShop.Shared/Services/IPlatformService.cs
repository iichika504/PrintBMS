namespace PrintShop.Services;

public sealed record PickedFile(string Name, byte[] Data);

/// <summary>Things that work differently in the browser and in the Android app.</summary>
public interface IPlatformService
{
    bool IsNative { get; }
    string AppVersion { get; }
    string CacheDirectory { get; }

    /// <summary>Share (Android share sheet) or download (browser).</summary>
    Task SaveFileAsync(string fileName, byte[] data, string mimeType);

    /// <summary>Let the user choose where to save the file (folder picker). Returns false if cancelled.</summary>
    Task<bool> SaveToDeviceAsync(string fileName, byte[] data, string mimeType);

    /// <summary>Android's own file picker (shows every file). Returns null when cancelled; always null in the browser.</summary>
    Task<PickedFile?> PickFileAsync(string title);

    /// <summary>Adds a home-screen shortcut with your own name and a gradient icon (Android only).</summary>
    Task<(bool Ok, string Message)> CreateHomeShortcutAsync(string name, string color1, string color2, string style);

    Task PrintAsync();
    Task<bool> InstallApkAsync(string apkPath);
}
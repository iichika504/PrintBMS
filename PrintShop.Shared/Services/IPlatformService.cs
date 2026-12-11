namespace PrintShop.Services;

public sealed record PickedFile(string Name, byte[] Data);

/// <summary>Things that work differently in the browser and in the Android app.</summary>
public interface IPlatformService
{
    bool IsNative { get; }
    string AppVersion { get; }
    string CacheDirectory { get; }

    Task SaveFileAsync(string fileName, byte[] data, string mimeType);
    Task<bool> SaveToDeviceAsync(string fileName, byte[] data, string mimeType);
    Task<PickedFile?> PickFileAsync(string title);
    Task<(bool Ok, string Message)> CreateHomeShortcutAsync(string name, string color1, string color2, string style);

    /// <summary>Shows a system notification tinted with your accent colour (Android only).</summary>
    Task NotifyAsync(string title, string text, string colorHex);

    /// <summary>Small secrets (the sign-in token): Android Keystore in the app, the browser's local storage on the web.</summary>
    Task<string?> GetSecureAsync(string key);
    Task SetSecureAsync(string key, string value);
    Task RemoveSecureAsync(string key);
    Task CopyTextAsync(string text);

    Task PrintAsync();
    Task<bool> InstallApkAsync(string apkPath);
}
using PrintShop.Services;

namespace PrintShop.Maui;

public sealed class MauiPlatformService : IPlatformService
{
    public bool IsNative => true;
    public string AppVersion => AppInfo.Current.VersionString;
    public string CacheDirectory => FileSystem.CacheDirectory;

    public async Task SaveFileAsync(string fileName, byte[] data, string mimeType)
    {
        var path = Path.Combine(FileSystem.CacheDirectory, fileName);
        await File.WriteAllBytesAsync(path, data);

        await MainThread.InvokeOnMainThreadAsync(() => Share.Default.RequestAsync(new ShareFileRequest
        {
            Title = fileName,
            File = new ShareFile(path, mimeType)
        }));
    }

    public Task<bool> SaveToDeviceAsync(string fileName, byte[] data, string mimeType) =>
        AndroidFileSaver.SaveAsync(fileName, data, mimeType);

    public async Task<PickedFile?> PickFileAsync(string title)
    {
        var options = new PickOptions
        {
            PickerTitle = title,
            FileTypes = new FilePickerFileType(new Dictionary<DevicePlatform, IEnumerable<string>>
            {
                { DevicePlatform.Android, new[] { "*/*" } }
            })
        };

        var result = await MainThread.InvokeOnMainThreadAsync(() => FilePicker.Default.PickAsync(options));
        if (result is null) return null;

        await using var stream = await result.OpenReadAsync();
        using var ms = new MemoryStream();
        await stream.CopyToAsync(ms);
        return new PickedFile(result.FileName, ms.ToArray());
    }

    public Task<(bool Ok, string Message)> CreateHomeShortcutAsync(string name, string color1, string color2, string style) =>
        AppIdentity.PinAsync(name, color1, color2, style);

    public Task NotifyAsync(string title, string text, string colorHex) =>
        AndroidNotifier.ShowAsync(title, text, colorHex);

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

    public Task PrintAsync() => Task.CompletedTask;

    public Task<bool> InstallApkAsync(string apkPath) => Task.FromResult(ApkInstaller.Install(apkPath));
}
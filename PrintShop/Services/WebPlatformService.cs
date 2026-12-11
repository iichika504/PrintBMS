using Microsoft.JSInterop;

namespace PrintShop.Services;

public sealed class WebPlatformService(IJSRuntime js) : IPlatformService
{
    public bool IsNative => false;
    public string AppVersion => typeof(IPlatformService).Assembly.GetName().Version?.ToString(3) ?? "1.0.0";
    public string CacheDirectory => Path.GetTempPath();

    public async Task SaveFileAsync(string fileName, byte[] data, string mimeType)
    {
        using var stream = new MemoryStream(data);
        using var reference = new DotNetStreamReference(stream);
        await js.InvokeVoidAsync("psDownloadStream", fileName, reference);
    }

    public async Task<bool> SaveToDeviceAsync(string fileName, byte[] data, string mimeType)
    {
        using var stream = new MemoryStream(data);
        using var reference = new DotNetStreamReference(stream);
        return await js.InvokeAsync<bool>("psSaveAs", fileName, reference);
    }

    public Task<PickedFile?> PickFileAsync(string title) => Task.FromResult<PickedFile?>(null);

    public Task<(bool Ok, string Message)> CreateHomeShortcutAsync(string name, string color1, string color2, string style) =>
        Task.FromResult((false, "Home-screen shortcuts are only available in the Android app."));

    public Task NotifyAsync(string title, string text, string colorHex) => Task.CompletedTask;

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

    public async Task PrintAsync() => await js.InvokeVoidAsync("psPrint");

    public Task<bool> InstallApkAsync(string apkPath) => Task.FromResult(false);
}
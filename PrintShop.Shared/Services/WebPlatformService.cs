using Microsoft.JSInterop;
using MudBlazor.Charts;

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

    public async Task PrintAsync() => await js.InvokeVoidAsync("psPrint");

    public Task<bool> InstallApkAsync(string apkPath) => Task.FromResult(false);

    public Task<(bool Ok, string Message)> CreateHomeShortcutAsync(
    string name,
    string color1,
    string color2,
    string style) =>
    Task.FromResult<(bool Ok, string Message)>(
        (false, "Home-screen shortcuts are only available in the Android app."));

    public Task<PickedFile?> PickFileAsync(string title) => Task.FromResult<PickedFile?>(null);

    public Task NotifyAsync(string title, string text, string colorHex) => Task.CompletedTask;
}
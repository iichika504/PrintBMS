$ErrorActionPreference = "Stop"
$root   = $PSScriptRoot
$shared = Join-Path $root "PrintShop.Shared"
$web    = Join-Path $root "PrintShop"
$maui   = Join-Path $root "PrintShop.Maui"
foreach ($f in "$shared\Services\IPlatformService.cs", "$shared\Components\Pages\Import.razor", "$shared\Services\ExcelImportService.cs", "$web\Services\WebPlatformService.cs", "$maui\Services\MauiPlatformService.cs") {
    if (-not (Test-Path $f)) { throw "Missing $f - apply fix-phase2.ps1 first." }
}
if (Get-Process devenv -ErrorAction SilentlyContinue) { throw "Close Visual Studio first." }

$backupDir = Join-Path $root ("_backup\import-" + (Get-Date -Format "yyyyMMdd-HHmmss"))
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
function Patch($path, $pattern, $replacement, $label, $alreadyDone) {
    if (-not (Test-Path $path)) { $script:notes.Add("$label (file not found)"); return }
    $t = [System.IO.File]::ReadAllText($path)
    if ($alreadyDone -and $t.Contains($alreadyDone)) { Write-Host "  ok      $label (already done)"; return }
    $rx = New-Object System.Text.RegularExpressions.Regex($pattern, [System.Text.RegularExpressions.RegexOptions]::Singleline)
    if (-not $rx.IsMatch($t)) { $script:notes.Add("$label (text not found - not fatal)"); return }
    Backup $path
    [System.IO.File]::WriteAllText($path, $rx.Replace($t, $replacement, 1), $utf8)
    Write-Host "  patched $label"
}

Write-Host "`n[1/4] Platform: a file picker that never greys files out"
Write-File "$shared\Services\IPlatformService.cs" @'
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

    Task PrintAsync();
    Task<bool> InstallApkAsync(string apkPath);
}
'@

Write-File "$web\Services\WebPlatformService.cs" @'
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

    public async Task PrintAsync() => await js.InvokeVoidAsync("psPrint");

    public Task<bool> InstallApkAsync(string apkPath) => Task.FromResult(false);
}
'@

Write-File "$maui\Services\MauiPlatformService.cs" @'
using PrintShop.Services;

namespace PrintShop.Maui;

public sealed class MauiPlatformService : IPlatformService
{
    public bool IsNative => true;
    public string AppVersion => AppInfo.Current.VersionString;
    public string CacheDirectory => FileSystem.CacheDirectory;

    /// <summary>Opens the Android share sheet (Drive, WhatsApp, email...).</summary>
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

    /// <summary>Opens Android's "Save as" screen so the user picks the folder.</summary>
    public Task<bool> SaveToDeviceAsync(string fileName, byte[] data, string mimeType) =>
        AndroidFileSaver.SaveAsync(fileName, data, mimeType);

    /// <summary>Android's file picker with no type filter, so Excel files are never greyed out.</summary>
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

    public Task PrintAsync() => Task.CompletedTask;

    public Task<bool> InstallApkAsync(string apkPath) => Task.FromResult(ApkInstaller.Install(apkPath));
}
'@

Write-Host "`n[2/4] Import page"
Write-File "$shared\Components\Pages\Import.razor" @'
@page "/import"
@using System.Globalization
@inject ExcelImportService Importer
@inject IDbContextFactory<AppDbContext> Factory
@inject IPlatformService Platform
@inject SettingsService Prefs
@inject ISnackbar Snackbar

<PageTitle>Import</PageTitle>
<PageHeader Title="Import &amp; export Excel" Subtitle="Bring your spreadsheet in, or take your records out">
    <MudButton Variant="Variant.Outlined" Color="Color.Primary" StartIcon="@Icons.Material.Rounded.Download" OnClick="TemplateAsync">Blank template</MudButton>
</PageHeader>

<div class="ps-dash" style="margin-top:0">
    <div class="ps-s8 ps-stack">

        <div class="ps-card">
            <div class="ps-card-head"><b>1. Choose your spreadsheet</b><span class="ps-cell-sub">.xlsx</span></div>
            <p class="ps-help">Use your original printing-business workbook. It reads the sheets LIST OF MATERIALS, SALES and EXPENSES. Large files are fine: only the rows with data are read.</p>

            @if (Platform.IsNative)
            {
                <MudButton Variant="Variant.Filled" Color="Color.Primary" StartIcon="@Icons.Material.Rounded.CloudUpload"
                           OnClick="PickNativeAsync" Disabled="_busy">Choose Excel file</MudButton>
            }
            else
            {
                <label class="ps-filebtn">
                    <MudIcon Icon="@Icons.Material.Rounded.CloudUpload" Size="Size.Small" />
                    Choose Excel file
                    <InputFile OnChange="OnFile" class="ps-hidden" />
                </label>
            }

            @if (_fileName is not null) { <span class="ps-cell-sub" style="margin-left:10px">@_fileName</span> }
            @if (_busy) { <div style="margin-top:12px"><MudProgressLinear Indeterminate="true" Color="Color.Primary" /></div> }
            @if (_error is not null) { <div class="ps-hint ps-hint-err" style="margin-top:12px">@_error</div> }
        </div>

        @if (_preview is not null)
        {
            <div class="ps-card">
                <div class="ps-card-head"><b>2. Review</b><span class="ps-cell-sub">Duplicates are skipped automatically</span></div>

                <div class="ps-stats">
                    <StatCard Title="Materials" Value="@_new.Materials.ToString()" Hint="@($"of {_preview.Materials.Count} found")" Icon="@Icons.Material.Rounded.Inventory2" Tone="primary" />
                    <StatCard Title="Sales" Value="@_new.Sales.ToString()" Hint="@($"of {_preview.Sales.Count} found")" Icon="@Icons.Material.Rounded.Payments" Tone="success" />
                    <StatCard Title="Expenses" Value="@_new.Expenses.ToString()" Hint="@($"of {_preview.Expenses.Count} found")" Icon="@Icons.Material.Rounded.ReceiptLong" Tone="warning" />
                </div>

                @foreach (var n in _preview.Notes) { <div class="ps-hint" style="margin-top:8px">@n</div> }

                @if (_preview.Total == 0)
                {
                    <div class="ps-hint ps-hint-err" style="margin-top:8px">Nothing to import was found in this file, so the Import button stays off. Check the notes above: the sheets must be named LIST OF MATERIALS, SALES and EXPENSES.</div>
                }
                else if (_new.Materials + _new.Sales + _new.Expenses == 0)
                {
                    <div class="ps-hint" style="margin-top:8px">Everything in this file is already in the app.</div>
                }

                <div class="ps-checks">
                    <MudCheckBox T="bool" @bind-Value="_doM" Color="Color.Primary" Label="Materials" />
                    <MudCheckBox T="bool" @bind-Value="_doS" Color="Color.Primary" Label="Sales" />
                    <MudCheckBox T="bool" @bind-Value="_doE" Color="Color.Primary" Label="Expenses" />
                </div>

                @if (_preview.Sales.Count > 0)
                {
                    <div class="ps-cell-sub">Sample sales</div>
                    <div class="ps-scroll"><table class="ps-table"><thead><tr><th>Date</th><th>Customer</th><th>Order</th><th class="num">Total</th></tr></thead><tbody>
                        @foreach (var s in _preview.Sales.Take(4)) { <tr><td>@s.Date.ToString("dd MMM yyyy")</td><td>@s.CustomerName</td><td>@s.OrderName</td><td class="num">@Prefs.Money(s.Quantity * s.UnitPrice)</td></tr> }
                    </tbody></table></div>
                }
                @if (_preview.Expenses.Count > 0)
                {
                    <div class="ps-cell-sub" style="margin-top:8px">Sample expenses</div>
                    <div class="ps-scroll"><table class="ps-table"><thead><tr><th>Date</th><th>Item</th><th>Type</th><th class="num">Total</th></tr></thead><tbody>
                        @foreach (var x in _preview.Expenses.Take(4)) { <tr><td>@x.Date.ToString("dd MMM yyyy")</td><td>@x.Name</td><td>@x.ExpenseType</td><td class="num">@Prefs.Money(x.Quantity * x.UnitCost)</td></tr> }
                    </tbody></table></div>
                }
                @if (_preview.Materials.Count > 0)
                {
                    <div class="ps-cell-sub" style="margin-top:8px">Sample materials</div>
                    <div class="ps-scroll"><table class="ps-table"><thead><tr><th>Material</th><th>Size</th><th class="num">Pack</th><th class="num">Price</th></tr></thead><tbody>
                        @foreach (var m in _preview.Materials.Take(4)) { <tr><td>@m.Name</td><td>@m.Size</td><td class="num">@m.PackQty.ToString("0.##")</td><td class="num">@Prefs.Money(m.PackPrice)</td></tr> }
                    </tbody></table></div>
                }

                <div class="ps-form-actions">
                    <MudButton Variant="Variant.Filled" Color="Color.Primary" StartIcon="@Icons.Material.Rounded.Check" OnClick="CommitAsync"
                               Disabled="@(_busy || !(_doM || _doS || _doE) || _preview.Total == 0)">Import now</MudButton>
                </div>
            </div>
        }

        @if (_result is not null)
        {
            <div class="ps-card">
                <div class="ps-card-head"><b>Done</b></div>
                <p class="ps-help" style="margin:0 0 10px">Imported <b>@_result.Materials</b> material(s), <b>@_result.Sales</b> sale(s) and <b>@_result.Expenses</b> expense(s). @_result.Skipped duplicate(s) were skipped.</p>
                <div style="display:flex;gap:8px;flex-wrap:wrap">
                    <MudButton Href="/sales" Variant="Variant.Outlined" Color="Color.Primary">View sales</MudButton>
                    <MudButton Href="/expenses" Variant="Variant.Outlined" Color="Color.Primary">View expenses</MudButton>
                    <MudButton Href="/inventory" Variant="Variant.Outlined" Color="Color.Primary">View inventory</MudButton>
                </div>
            </div>
        }

        <div class="ps-card">
            <div class="ps-card-head"><b>Export to Excel</b><span class="ps-cell-sub">Same sheets and columns as your original workbook</span></div>
            <p class="ps-help">Creates SALES &amp; EXPENSE SUMMARY, LIST OF MATERIALS, SALES, EXPENSES and PRODUCT PRICING with all your current records. The file can be imported back here.</p>
            <div class="ps-btnrow">
                <MudButton Variant="Variant.Filled" Color="Color.Primary" StartIcon="@Icons.Material.Rounded.FolderOpen"
                           OnClick="@(() => ExportAsync(true))" Disabled="_busy">Save to folder</MudButton>
                <MudButton Variant="Variant.Outlined" Color="Color.Primary" StartIcon="@Icons.Material.Rounded.Share"
                           OnClick="@(() => ExportAsync(false))" Disabled="_busy">@(Platform.IsNative ? "Share" : "Download")</MudButton>
            </div>
        </div>
    </div>

    <div class="ps-s4 ps-stack">
        <div class="ps-card">
            <div class="ps-card-head"><b>How it works</b></div>
            <p class="ps-help">Columns are matched by their heading, so extra columns are fine. Seller, store and category names found in the file are added to your lists. A blank paid/unpaid cell counts as paid. Rows without a date are skipped, and the TOTAL line is ignored.</p>
            <p class="ps-help" style="margin:0">The file must be an Excel workbook (.xlsx). If yours is older (.xls) or a CSV, open it in Excel and use File &rarr; Save As &rarr; Excel Workbook.</p>
        </div>
    </div>
</div>

@code {
    private ImportPreview? _preview;
    private ImportResult? _result;
    private (int Materials, int Sales, int Expenses) _new;
    private string? _fileName, _error;
    private bool _busy, _doM = true, _doS = true, _doE = true;

    protected override async Task OnInitializedAsync() => await Prefs.EnsureLoadedAsync();

    private async Task PickNativeAsync()
    {
        try
        {
            var file = await Platform.PickFileAsync("Choose your Excel file");
            if (file is null) return;
            await ProcessAsync(file.Name, file.Data);
        }
        catch (Exception ex)
        {
            _error = "Couldn't open the file picker: " + ex.Message;
        }
    }

    private async Task OnFile(InputFileChangeEventArgs e)
    {
        try
        {
            await using var stream = e.File.OpenReadStream(maxAllowedSize: 60 * 1024 * 1024);
            using var ms = new MemoryStream();
            await stream.CopyToAsync(ms);
            await ProcessAsync(e.File.Name, ms.ToArray());
        }
        catch (Exception ex)
        {
            _error = "Couldn't read that file: " + ex.Message;
        }
    }

    private async Task ProcessAsync(string name, byte[] bytes)
    {
        _result = null;
        _preview = null;
        _error = null;
        _fileName = name;
        _busy = true;
        StateHasChanged();
        try
        {
            if (bytes.Length < 4 || bytes[0] != 0x50 || bytes[1] != 0x4B)
            {
                var lower = (name ?? "").ToLowerInvariant();
                _error = lower.EndsWith(".xls") || lower.EndsWith(".csv")
                    ? "That is an older Excel or CSV file. Open it in Excel and use File > Save As > Excel Workbook (.xlsx), then choose it again."
                    : "That doesn't look like an Excel workbook (.xlsx). Please choose your printing-business workbook.";
                return;
            }

            var parsed = await Importer.ParseAsync(bytes);
            _preview = parsed;
            _new = await ImportTools.CountNewAsync(Factory, parsed);
            _doM = parsed.Materials.Count > 0;
            _doS = parsed.Sales.Count > 0;
            _doE = parsed.Expenses.Count > 0;
        }
        catch (Exception ex)
        {
            _error = "Couldn't read that file: " + ex.Message;
        }
        finally
        {
            _busy = false;
        }
    }

    private async Task CommitAsync()
    {
        if (_preview is null) return;
        _busy = true;
        try
        {
            _result = await Importer.CommitAsync(_preview, _doM, _doS, _doE);
            _preview = null;
            Snackbar.Add("Import finished", Severity.Success);
        }
        catch (Exception ex) { Snackbar.Add("Import failed: " + ex.GetBaseException().Message, Severity.Error); }
        finally { _busy = false; }
    }

    private async Task ExportAsync(bool toFolder)
    {
        _busy = true;
        try
        {
            var bytes = await ExcelExport.BuildOriginalLayoutAsync(Factory, Prefs.Current.LowStockThreshold);
            var name = "PrintShop-export-" + DateTime.Now.ToString("yyyyMMdd-HHmm", CultureInfo.InvariantCulture) + ".xlsx";
            const string mime = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet";
            if (toFolder)
            {
                if (await Platform.SaveToDeviceAsync(name, bytes, mime)) Snackbar.Add("Excel file saved", Severity.Success);
            }
            else
            {
                await Platform.SaveFileAsync(name, bytes, mime);
            }
        }
        catch (Exception ex) { Snackbar.Add("Couldn't export: " + ex.Message, Severity.Error); }
        finally { _busy = false; }
    }

    private Task TemplateAsync() =>
        Platform.SaveFileAsync("PrintShop-import-template.xlsx", ImportTools.BuildTemplate(),
            "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet");
}
'@

Write-Host "`n[3/4] Restore backup: same greyed-out filter"
Patch "$shared\Components\Shared\SettingsData.razor" ' accept="\.db,\.sqlite,\.sqlite3"' '' "Restore picker: remove type filter" 'OnChange="OnRestore" class="ps-hidden"'

Write-Host "`n[4/4] Show which sheets were found when nothing matches"
Patch "$shared\Services\XlsxWorkbook.cs" 'public bool HasSheet\(string name\) => _sheets\.ContainsKey\(name\.Trim\(\)\);' ('public bool HasSheet(string name) => _sheets.ContainsKey(name.Trim());' + "`r`n`r`n    public IEnumerable<string> SheetNames => _sheets.Keys;") "Workbook: list sheet names" 'SheetNames'
Patch "$shared\Services\ExcelImportService.cs" 'return new ImportPreview\(materials, sales, expenses, notes\);' ('if (materials.Count + sales.Count + expenses.Count == 0 && wb is not null) notes.Add("Sheets in this file: " + string.Join(", ", wb.SheetNames));' + "`r`n`r`n        return new ImportPreview(materials, sales, expenses, notes);") "Importer: sheet-name diagnostics" 'Sheets in this file'

Get-ChildItem $root -Recurse -Directory -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -in 'bin','obj','.vs' } |
    ForEach-Object { Remove-Item $_.FullName -Recurse -Force -ErrorAction SilentlyContinue }

Write-Host ""
if ($notes.Count -gt 0) { Write-Host "Not applied (not fatal):" -ForegroundColor Yellow; $notes | ForEach-Object { Write-Host "  - $_" -ForegroundColor Yellow } }
Write-Host "Done. Backups: $backupDir" -ForegroundColor Green
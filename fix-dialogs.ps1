$ErrorActionPreference = "Stop"
$root   = $PSScriptRoot
$shared = Join-Path $root "PrintShop.Shared"
foreach ($f in "$shared\Components\Shared\SuggestField.razor", "$shared\Services\FormHelp.cs", "$shared\Components\Dialogs\ConfirmDialog.razor", "$shared\Components\Dialogs\ExpenseDialog.razor", "$shared\Components\Dialogs\MaterialDialog.razor", "$shared\Components\Pages\Sales.razor", "$shared\Data\Entities\Models.cs") {
    if (-not (Test-Path $f)) { throw "Missing $f - apply the earlier fix scripts first." }
}
if (Get-Process devenv -ErrorAction SilentlyContinue) { throw "Close Visual Studio first." }

$backupDir = Join-Path $root ("_backup\dialogs-" + (Get-Date -Format "yyyyMMdd-HHmmss"))
$notes = New-Object System.Collections.Generic.List[string]
$utf8 = New-Object System.Text.UTF8Encoding($false)
$single = [System.Text.RegularExpressions.RegexOptions]::Singleline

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
# applies every replacement or none, so a half-edited file can never break the build
function PatchAll($path, $items, $label) {
    if (-not (Test-Path $path)) { $script:notes.Add("$label (file not found)"); return $false }
    $t = [System.IO.File]::ReadAllText($path)
    $orig = $t
    foreach ($it in $items) {
        if ($it.Done -and $t.Contains($it.Done)) { continue }
        $rx = New-Object System.Text.RegularExpressions.Regex($it.P, $single)
        if (-not $rx.IsMatch($t)) { $script:notes.Add("$label (text not found - nothing was changed)"); return $false }
        $t = $rx.Replace($t, $it.R, 1)
    }
    if ($t -ne $orig) { Backup $path; [System.IO.File]::WriteAllText($path, $t, $utf8); Write-Host "  patched $label" }
    else { Write-Host "  ok      $label (already done)" }
    return $true
}

# =====================================================================
Write-Host "`n[1/5] Receipt number column (one small database change)"
# =====================================================================
$models = "$shared\Data\Entities\Models.cs"
$receiptOk = $false
$modelsText = [System.IO.File]::ReadAllText($models)
$haveMigration = [bool](Get-ChildItem "$shared\Migrations" -Filter "*ReceiptId*.cs" -ErrorAction SilentlyContinue)

if ($modelsText -match 'ReceiptId' -and $haveMigration) {
    Write-Host "  ok      receipt column and migration already exist"
    $receiptOk = $true
}
else {
    $ok = PatchAll $models @(@{
        P = '(public class Sale : EntityBase.*?)(\[MaxLength\(500\)\] public string\? Remark \{ get; set; \})'
        R = '$1$2' + "`r`n    " + '[MaxLength(40)] public string? ReceiptId { get; set; }   // groups the items of one receipt'
        Done = 'ReceiptId' }) "Models: Sale.ReceiptId"
    if ($ok) {
        Push-Location $root
        try {
            & dotnet ef --version *> $null
            if ($LASTEXITCODE -ne 0) {
                Write-Host "  installing the dotnet-ef tool..."
                & dotnet tool install --global dotnet-ef --version "9.*" 2>&1 | Out-Host
            }
            if (-not (Get-ChildItem "$shared\Migrations" -Filter "*ReceiptId*.cs" -ErrorAction SilentlyContinue)) {
                Write-Host "  creating the database migration (builds the projects, about a minute)..."
                & dotnet ef migrations add AddReceiptId --project PrintShop.Shared --startup-project PrintShop --output-dir Migrations 2>&1 | Out-Host
            }
            if (Get-ChildItem "$shared\Migrations" -Filter "*ReceiptId*.cs" -ErrorAction SilentlyContinue | Where-Object { $_.Name -notlike "*Designer*" }) { $receiptOk = $true }
        }
        catch { Write-Host ("  migration step failed: " + $_.Exception.Message) -ForegroundColor Yellow }
        finally { Pop-Location }

        if (-not $receiptOk) {
            $bk = Join-Path $backupDir "PrintShop.Shared\Data\Entities\Models.cs"
            if (Test-Path $bk) { Copy-Item $bk $models -Force }
            $notes.Add("Multi-item receipts NOT installed: the database migration could not be created (the model change was undone, so your app is unaffected). Fix any build errors, make sure 'dotnet tool install --global dotnet-ef' works, then re-run this script.")
        }
    }
}

# =====================================================================
Write-Host "`n[2/5] Shared building blocks"
# =====================================================================
Write-File "$shared\Components\Shared\QtyStepper.razor" @'
<div class="ps-qty">
    <button type="button" class="ps-qty-b" @onclick="Dec" disabled="@(Value <= Min)" aria-label="Less">
        <MudIcon Icon="@Icons.Material.Rounded.Remove" Size="Size.Small" />
    </button>
    <input class="ps-qty-i" type="number" inputmode="numeric" min="@Min" max="@Max" value="@Value" @onchange="OnInput" aria-label="Quantity" />
    <button type="button" class="ps-qty-b" @onclick="Inc" disabled="@(Value >= Max)" aria-label="More">
        <MudIcon Icon="@Icons.Material.Rounded.Add" Size="Size.Small" />
    </button>
</div>

@code {
    [Parameter] public int Value { get; set; } = 1;
    [Parameter] public EventCallback<int> ValueChanged { get; set; }
    [Parameter] public int Min { get; set; } = 1;
    [Parameter] public int Max { get; set; } = 9999;

    private Task Set(int v) => ValueChanged.InvokeAsync(Math.Clamp(v, Min, Max));
    private Task Dec() => Set(Value - 1);
    private Task Inc() => Set(Value + 1);
    private Task OnInput(ChangeEventArgs e) => Set(int.TryParse(e.Value?.ToString(), out var v) ? v : Value);
}
'@

Write-File "$shared\Components\Shared\Disclosure.razor" @'
<div class="@Css">
    <button type="button" class="ps-disc-h" @onclick="Toggle" aria-expanded="@(_open ? "true" : "false")">
        <span class="ps-disc-t">@Title</span>
        <span class="ps-disc-s">@Summary</span>
        <MudIcon Icon="@(_open ? Icons.Material.Rounded.ExpandLess : Icons.Material.Rounded.ExpandMore)" Size="Size.Small" />
    </button>
    @if (_open)
    {
        <div class="ps-disc-b">@ChildContent</div>
    }
</div>

@code {
    [Parameter] public string Title { get; set; } = "";
    [Parameter] public string? Summary { get; set; }
    [Parameter] public bool StartOpen { get; set; }
    [Parameter] public RenderFragment? ChildContent { get; set; }

    private bool _open;
    private string Css => _open ? "ps-disc is-open" : "ps-disc";

    protected override void OnInitialized() => _open = StartOpen;
    private void Toggle() => _open = !_open;
}
'@

# =====================================================================
Write-Host "`n[3/5] Dialogs"
# =====================================================================
if ($receiptOk) {
    Write-File "$shared\Components\Dialogs\SaleReceiptDialog.razor" @'
@inject IDbContextFactory<AppDbContext> Factory
@inject LookupService Lookups
@inject SettingsService Prefs
@inject IDialogService Dialogs
@inject ISnackbar Snackbar

<MudDialog>
    <DialogContent>
        <div class="ps-dlg">

            <div class="ps-dlg-sec">
                <div class="ps-dlg-row2 stack">
                    <SuggestField Label="Customer (blank = walk-in)" @bind-Value="_common.CustomerName" Options="_customers" />
                    <MudDatePicker Label="Date" @bind-Date="DateValue" Variant="Variant.Outlined" Margin="Margin.Dense" Editable="true" DateFormat="dd MMM yyyy" />
                </div>
                <div class="ps-seg-group is-full">
                    <button type="button" class="@(_common.Status == PaymentStatus.Paid ? "ps-seg is-on" : "ps-seg")" @onclick="@(() => SetStatus(PaymentStatus.Paid))">Paid</button>
                    <button type="button" class="@(_common.Status == PaymentStatus.NotPaid ? "ps-seg is-on" : "ps-seg")" @onclick="@(() => SetStatus(PaymentStatus.NotPaid))">Not paid</button>
                </div>
            </div>

            <div class="ps-dlg-sec">
                <div class="ps-dlg-h-row">
                    <span class="ps-dlg-h">Items (@_lines.Count)</span>
                    <button type="button" class="ps-add-btn" @onclick="AddBlank" disabled="@(_lines.Count >= MaxLines)">
                        <MudIcon Icon="@Icons.Material.Rounded.Add" Size="Size.Small" />Add item
                    </button>
                </div>

                @if (_quick.Count > 0)
                {
                    <div class="ps-quick">
                        @foreach (var p in _quick)
                        {
                            <button type="button" class="ps-chipbtn" @onclick="@(() => AddFromPrice(p))">@p.Name &middot; @Cur(p.Price)</button>
                        }
                    </div>
                }

                <div class="ps-lines">
                    @for (var i = 0; i < _lines.Count; i++)
                    {
                        var line = _lines[i];
                        var number = i + 1;
                        <div class="ps-li" @key="line">
                            <div class="ps-li-name">
                                <span class="ps-lnum">@number</span>
                                <SuggestField Label="Item" Value="@line.Name" ValueChanged="NameChanged(line)" Options="_labels" />
                            </div>
                            <div class="ps-li-qty"><QtyStepper @bind-Value="line.Qty" /></div>
                            <div class="ps-li-price">
                                <MudNumericField T="decimal" @bind-Value="line.Price" Label="Price" Variant="Variant.Outlined" Margin="Margin.Dense" Immediate="true"
                                                 Adornment="Adornment.Start" AdornmentText="@Prefs.Current.Currency" />
                            </div>
                            <div class="ps-li-sum">@Cur(line.Qty * line.Price)</div>
                            <div class="ps-li-del">
                                <MudIconButton Icon="@Icons.Material.Rounded.Close" Size="Size.Small" OnClick="@(() => Remove(line))" aria-label="Remove item" />
                            </div>
                        </div>
                    }
                </div>

                <button type="button" class="ps-add-line" @onclick="AddBlank" disabled="@(_lines.Count >= MaxLines)">
                    <MudIcon Icon="@Icons.Material.Rounded.Add" Size="Size.Small" />Add another item
                </button>

                @if (_error is not null) { <div class="ps-hint ps-hint-err">@_error</div> }
            </div>

            <Disclosure Title="Payment details" Summary="@Summary">
                <div class="ps-dlg-sec">
                    <div class="ps-dlg-row2">
                        <MudSelect T="string" @bind-Value="_common.PaymentMode" Label="Payment mode" Variant="Variant.Outlined" Margin="Margin.Dense" Dense="true">
                            <MudSelectItem T="string" Value="@("")">-</MudSelectItem>
                            @foreach (var v in _modes) { <MudSelectItem T="string" Value="@v">@v</MudSelectItem> }
                        </MudSelect>
                        <MudSelect T="string" @bind-Value="_common.Seller" Label="Seller" Variant="Variant.Outlined" Margin="Margin.Dense" Dense="true">
                            <MudSelectItem T="string" Value="@("")">-</MudSelectItem>
                            @foreach (var v in _sellers) { <MudSelectItem T="string" Value="@v">@v</MudSelectItem> }
                        </MudSelect>
                    </div>
                    <MudSelect T="string" @bind-Value="_common.ProductType" Label="Product type" Variant="Variant.Outlined" Margin="Margin.Dense" Dense="true">
                        <MudSelectItem T="string" Value="@("")">-</MudSelectItem>
                        @foreach (var v in _types) { <MudSelectItem T="string" Value="@v">@v</MudSelectItem> }
                    </MudSelect>
                    <MudTextField T="string" @bind-Value="_common.Remark" Label="Remark" Variant="Variant.Outlined" Margin="Margin.Dense" Lines="2" MaxLength="500" />
                    @if (Source is not null)
                    {
                        <MudButton Variant="Variant.Text" Color="Color.Error" StartIcon="@Icons.Material.Rounded.DeleteOutline" OnClick="DeleteAsync" Disabled="_saving">
                            @(_originalIds.Count > 1 ? "Delete receipt" : "Delete sale")
                        </MudButton>
                    }
                </div>
            </Disclosure>
        </div>
    </DialogContent>
    <DialogActions>
        <div class="ps-dlg-total"><span>Total</span><b>@Cur(Total)</b></div>
        <MudButton OnClick="Cancel" Disabled="_saving">Cancel</MudButton>
        @if (Source is null)
        {
            <MudButton OnClick="@(() => SaveAsync(true))" Disabled="_saving">Save &amp; new</MudButton>
        }
        <MudButton Color="Color.Primary" Variant="Variant.Filled" OnClick="@(() => SaveAsync(false))" Disabled="_saving">Save</MudButton>
    </DialogActions>
</MudDialog>

@code {
    [CascadingParameter] public IMudDialogInstance MudDialog { get; set; } = default!;
    [Parameter] public Sale? Source { get; set; }

    private const int MaxLines = 50;

    private sealed class Line
    {
        public int Id { get; set; }
        public string Name { get; set; } = "";
        public int Qty { get; set; } = 1;
        public decimal Price { get; set; }
    }

    private readonly List<Line> _lines = new();
    private readonly HashSet<int> _originalIds = new();
    private List<ServicePrice> _prices = new(), _quick = new();
    private List<string> _labels = new(), _customers = new(), _modes = new(), _sellers = new(), _types = new();
    private Sale _common = new();
    private string? _receiptId, _error;
    private bool _saving;

    private decimal Total => _lines.Where(l => !string.IsNullOrWhiteSpace(l.Name)).Sum(l => l.Qty * l.Price);

    private string Summary => string.Join(" \u00B7 ",
        new[] { _common.PaymentMode, _common.Seller, _common.ProductType }.Where(x => !string.IsNullOrWhiteSpace(x)));

    private DateTime? DateValue
    {
        get => _common.Date;
        set => _common.Date = (value ?? DateTime.Today).Date;
    }

    protected override async Task OnInitializedAsync()
    {
        await Prefs.EnsureLoadedAsync();
        var modes = await Lookups.ValuesAsync(LookupGroups.PaymentMode);
        var sellers = await Lookups.ValuesAsync(LookupGroups.Seller);
        var types = await Lookups.ValuesAsync(LookupGroups.ProductType);

        await using var db = await Factory.CreateDbContextAsync();
        _prices = await db.ServicePrices.AsNoTracking().Where(p => p.IsActive).OrderBy(p => p.SortOrder).ThenBy(p => p.Name).ToListAsync();

        var recent = await db.Sales.AsNoTracking().OrderByDescending(s => s.Date).ThenByDescending(s => s.Id).Take(400)
            .Select(s => new { s.CustomerName, s.OrderName }).ToListAsync();
        _customers = recent.Select(r => r.CustomerName).Where(c => c != "WALK-IN").Distinct(StringComparer.OrdinalIgnoreCase).Take(100).ToList();
        _labels = _prices.Select(p => p.Label()).Concat(recent.Select(r => r.OrderName)).Distinct(StringComparer.OrdinalIgnoreCase).ToList();

        // most-used services first
        var counts = recent.GroupBy(r => r.OrderName, StringComparer.OrdinalIgnoreCase)
            .ToDictionary(g => g.Key, g => g.Count(), StringComparer.OrdinalIgnoreCase);
        _quick = _prices
            .OrderByDescending(p => counts.TryGetValue(p.Label(), out var c) ? c : 0)
            .ThenBy(p => p.SortOrder)
            .Take(8).ToList();

        if (Source is not null)
        {
            List<Sale> group;
            if (!string.IsNullOrEmpty(Source.ReceiptId))
            {
                _receiptId = Source.ReceiptId;
                group = await db.Sales.AsNoTracking().Where(s => s.ReceiptId == Source.ReceiptId).OrderBy(s => s.Id).ToListAsync();
                if (group.Count == 0) group.Add(Source);
            }
            else
            {
                group = new List<Sale> { Source };
            }

            var first = group[0];
            _common = new Sale
            {
                CustomerName = first.CustomerName == "WALK-IN" ? "" : first.CustomerName,
                Date = first.Date, Status = first.Status, PaymentMode = first.PaymentMode,
                Seller = first.Seller, ProductType = first.ProductType, Remark = first.Remark
            };
            foreach (var s in group)
            {
                _lines.Add(new Line { Id = s.Id, Name = s.OrderName, Qty = s.Quantity, Price = s.UnitPrice });
                _originalIds.Add(s.Id);
            }
        }
        else
        {
            _common.PaymentMode = modes.FirstOrDefault();
            _common.Seller = sellers.FirstOrDefault();
            _common.ProductType = types.FirstOrDefault();
            _lines.Add(new Line());
        }

        _modes = FormHelp.With(modes, _common.PaymentMode);
        _sellers = FormHelp.With(sellers, _common.Seller);
        _types = FormHelp.With(types, _common.ProductType);
    }

    private void SetStatus(PaymentStatus s) => _common.Status = s;

    private void AddBlank()
    {
        if (_lines.Count < MaxLines) _lines.Add(new Line());
    }

    private void AddFromPrice(ServicePrice p)
    {
        var label = p.Label();
        var same = _lines.FirstOrDefault(l => string.Equals(l.Name, label, StringComparison.OrdinalIgnoreCase));
        if (same is not null) { same.Qty = Math.Min(9999, same.Qty + 1); return; }

        var blank = _lines.FirstOrDefault(l => string.IsNullOrWhiteSpace(l.Name) && l.Price == 0);
        if (blank is not null) { blank.Name = label; blank.Price = p.Price; blank.Qty = 1; return; }

        if (_lines.Count < MaxLines) _lines.Add(new Line { Name = label, Price = p.Price, Qty = 1 });
    }

    private EventCallback<string?> NameChanged(Line line) =>
        EventCallback.Factory.Create<string?>(this, v => OnName(line, v));

    private void OnName(Line line, string? value)
    {
        line.Name = value ?? "";
        var match = _prices.FirstOrDefault(p => string.Equals(p.Label(), line.Name, StringComparison.OrdinalIgnoreCase));
        if (match is not null && line.Price == 0) line.Price = match.Price;
    }

    private void Remove(Line line)
    {
        _lines.Remove(line);
        if (_lines.Count == 0) _lines.Add(new Line());
    }

    private bool Validate()
    {
        var filled = _lines.Select((line, idx) => (Line: line, Number: idx + 1))
            .Where(x => !string.IsNullOrWhiteSpace(x.Line.Name)).ToList();

        if (filled.Count == 0) { _error = "Add at least one item."; return false; }

        foreach (var item in filled)
        {
            if (item.Line.Qty < 1 || item.Line.Qty > 9999) { _error = "Item " + item.Number + ": quantity must be between 1 and 9,999."; return false; }
            if (item.Line.Price < 0 || item.Line.Price > 100_000_000m) { _error = "Item " + item.Number + ": please check the price."; return false; }
        }
        _error = null;
        return true;
    }

    private static async Task<string> NewReceiptIdAsync(AppDbContext db)
    {
        for (var attempt = 0; attempt < 5; attempt++)
        {
            var id = "R" + DateTime.Now.ToString("yyMMdd") + "-" + Guid.NewGuid().ToString("N")[..4].ToUpperInvariant();
            if (!await db.Sales.AnyAsync(s => s.ReceiptId == id)) return id;
        }
        return "R" + DateTime.Now.ToString("yyMMdd") + "-" + Guid.NewGuid().ToString("N")[..10].ToUpperInvariant();
    }

    private void Apply(Sale s, Line l, string? receipt)
    {
        s.CustomerName = string.IsNullOrWhiteSpace(_common.CustomerName) ? "WALK-IN" : _common.CustomerName.Trim();
        s.OrderName = l.Name.Trim();
        s.Quantity = Math.Clamp(l.Qty, 1, 9999);
        s.UnitPrice = Math.Round(l.Price, 2);
        s.Status = _common.Status;
        s.PaymentMode = FormHelp.N(_common.PaymentMode);
        s.Date = _common.Date.Date;
        s.Seller = FormHelp.N(_common.Seller);
        s.ProductType = FormHelp.N(_common.ProductType);
        s.Remark = FormHelp.N(_common.Remark);
        s.ReceiptId = receipt;
    }

    private async Task SaveAsync(bool again)
    {
        if (_saving || !Validate()) return;
        _saving = true;
        try
        {
            var valid = _lines.Where(l => !string.IsNullOrWhiteSpace(l.Name)).ToList();
            await using var db = await Factory.CreateDbContextAsync();
            var receipt = valid.Count > 1 ? (_receiptId ?? await NewReceiptIdAsync(db)) : null;

            if (Source is null)
            {
                foreach (var l in valid)
                {
                    var s = new Sale();
                    Apply(s, l, receipt);
                    db.Sales.Add(s);
                }
            }
            else
            {
                var existing = await db.Sales.Where(s => _originalIds.Contains(s.Id)).ToListAsync();
                foreach (var l in valid)
                {
                    var found = l.Id > 0 ? existing.FirstOrDefault(e => e.Id == l.Id) : null;
                    if (found is not null) Apply(found, l, receipt);
                    else { var s = new Sale(); Apply(s, l, receipt); db.Sales.Add(s); }
                }
                var keep = valid.Where(l => l.Id > 0).Select(l => l.Id).ToHashSet();
                foreach (var gone in existing.Where(e => !keep.Contains(e.Id))) db.Sales.Remove(gone);
            }

            await db.SaveChangesAsync();      // one transaction: every item saves, or none do
            Snackbar.Add(valid.Count > 1 ? "Receipt saved - " + valid.Count + " items" : "Sale saved", Severity.Success);
            MudDialog.Close(DialogResult.Ok(again ? "again" : "saved"));
        }
        catch (DbUpdateException ex)
        {
            Snackbar.Add("Could not save: " + ex.GetBaseException().Message, Severity.Error);
            _saving = false;
        }
    }

    private async Task DeleteAsync()
    {
        if (_saving || _originalIds.Count == 0) return;

        var parameters = new DialogParameters<ConfirmDialog>();
        parameters.Add(x => x.Message, _originalIds.Count > 1
            ? "Delete this receipt and all " + _originalIds.Count + " items? This cannot be undone."
            : "Delete this sale? This cannot be undone.");
        var dialog = await Dialogs.ShowAsync<ConfirmDialog>("Delete", parameters, new DialogOptions { MaxWidth = MaxWidth.ExtraSmall, FullWidth = true });
        var answer = await dialog.Result;
        if (answer is not { Canceled: false }) return;

        _saving = true;
        try
        {
            await using var db = await Factory.CreateDbContextAsync();
            var rows = await db.Sales.Where(s => _originalIds.Contains(s.Id)).ToListAsync();
            db.Sales.RemoveRange(rows);
            await db.SaveChangesAsync();
            Snackbar.Add("Deleted", Severity.Success);
            MudDialog.Close(DialogResult.Ok("deleted"));
        }
        catch (DbUpdateException ex)
        {
            Snackbar.Add("Could not delete: " + ex.GetBaseException().Message, Severity.Error);
            _saving = false;
        }
    }

    private void Cancel() => MudDialog.Cancel();
    private string Cur(decimal d) => FormHelp.Cur(Prefs.Current.Currency, d);
}
'@

    $sales = "$shared\Components\Pages\Sales.razor"
    $okPage = PatchAll $sales @(
        @{ P = 'DialogParameters<(?:Multi)?SaleDialog>'; R = 'DialogParameters<SaleReceiptDialog>'; Done = 'DialogParameters<SaleReceiptDialog>' },
        @{ P = 'ShowAsync<(?:Multi)?SaleDialog>'; R = 'ShowAsync<SaleReceiptDialog>'; Done = 'ShowAsync<SaleReceiptDialog>' },
        @{ P = 'MaxWidth = MaxWidth\.Small'; R = 'MaxWidth = MaxWidth.Medium'; Done = 'MaxWidth = MaxWidth.Medium' }
    ) "Sales page: open the new receipt form"
    if (-not $okPage) { $notes.Add("Sales page differs from the original, so it still opens the old form. Send me Sales.razor and I will connect it.") }
}

Write-File "$shared\Components\Dialogs\MaterialDialog.razor" @'
@inject IDbContextFactory<AppDbContext> Factory
@inject LookupService Lookups
@inject SettingsService Prefs
@inject ISnackbar Snackbar

<MudDialog>
    <DialogContent>
        <div class="ps-dlg">

            <div class="ps-dlg-sec">
                <span class="ps-dlg-h">Item</span>
                <MudTextField T="string" @bind-Value="_m.Name" Label="Material name" Variant="Variant.Outlined" Margin="Margin.Dense"
                              MaxLength="200" Immediate="true" Error="@(_nameError is not null)" ErrorText="@_nameError" />
                <div class="ps-dlg-row2 stack">
                    <SuggestField Label="Category" @bind-Value="_m.Category" Options="_categories" />
                    <SuggestField Label="Type" @bind-Value="_m.Type" Options="_types" />
                </div>
                <div class="ps-dlg-row2 stack">
                    <SuggestField Label="Size" @bind-Value="_m.Size" Options="_sizes" />
                    <SuggestField Label="Brand" @bind-Value="_m.Brand" Options="_brands" />
                </div>
            </div>

            <div class="ps-dlg-sec">
                <span class="ps-dlg-h">Pack and price</span>
                <div class="ps-dlg-row2">
                    <MudNumericField T="decimal" @bind-Value="_m.PackQty" Label="Pieces per pack" Variant="Variant.Outlined" Margin="Margin.Dense"
                                     Immediate="true" Error="@(_qtyError is not null)" ErrorText="@_qtyError" />
                    <MudNumericField T="decimal" @bind-Value="_m.PackPrice" Label="Pack price" Variant="Variant.Outlined" Margin="Margin.Dense"
                                     Immediate="true" Adornment="Adornment.Start" AdornmentText="@Prefs.Current.Currency"
                                     Error="@(_priceError is not null)" ErrorText="@_priceError" />
                </div>
                <div><span class="ps-pill-info">Price per piece &middot; @PerPieceText</span></div>
            </div>

            <div class="ps-dlg-sec">
                <span class="ps-dlg-h">Stock</span>
                <div class="ps-dlg-row2">
                    <MudNumericField T="decimal" @bind-Value="_m.InitialStock" Label="Total received" Variant="Variant.Outlined" Margin="Margin.Dense"
                                     Immediate="true" Error="@(_stockError is not null)" ErrorText="@_stockError" />
                    <MudNumericField T="decimal" @bind-Value="_m.UsedStock" Label="Used" Variant="Variant.Outlined" Margin="Margin.Dense" Immediate="true" />
                </div>
                <div class="ps-quick">
                    <span class="@LevelClass">Remaining @RemainingText &middot; @LevelText</span>
                    <button type="button" class="ps-chipbtn" @onclick="@(() => AddPacks(1))" disabled="@(_m.PackQty <= 0)">+1 pack</button>
                    <button type="button" class="ps-chipbtn" @onclick="@(() => AddPacks(5))" disabled="@(_m.PackQty <= 0)">+5 packs</button>
                </div>
            </div>

            <Disclosure Title="Source and notes" Summary="@SourceSummary">
                <div class="ps-dlg-sec">
                    <SuggestField Label="Where you purchased" @bind-Value="_m.WhereBought" Options="_sources" />
                    <MudTextField T="string" @bind-Value="_m.SupplierLink" Label="Supplier / link" Variant="Variant.Outlined" Margin="Margin.Dense" MaxLength="300" />
                </div>
            </Disclosure>
        </div>
    </DialogContent>
    <DialogActions>
        <MudButton OnClick="Cancel" Disabled="_saving">Cancel</MudButton>
        <MudButton Color="Color.Primary" Variant="Variant.Filled" OnClick="SaveAsync" Disabled="_saving">Save</MudButton>
    </DialogActions>
</MudDialog>

@code {
    [CascadingParameter] public IMudDialogInstance MudDialog { get; set; } = default!;
    [Parameter] public Material? Source { get; set; }

    private Material _m = new();
    private List<string> _categories = new(), _types = new(), _sizes = new(), _brands = new(), _sources = new();
    private string? _nameError, _qtyError, _priceError, _stockError;
    private bool _saving;

    private static readonly System.Globalization.CultureInfo Inv = System.Globalization.CultureInfo.InvariantCulture;

    private string PerPieceText => _m.PackQty > 0 ? Prefs.Current.Currency + _m.PricePerPiece.ToString("0.00##", Inv) : "-";
    private string RemainingText => _m.Remaining.ToString("0.##", Inv);
    private StockLevel Level => _m.GetLevel(Prefs.Current.LowStockThreshold);
    private string LevelText => Level == StockLevel.Out ? "NO STOCK" : Level == StockLevel.Low ? "LOW" : "OK";
    private string LevelClass => Level == StockLevel.Out ? "ps-badge ps-badge-out" : Level == StockLevel.Low ? "ps-badge ps-badge-low" : "ps-badge ps-badge-ok";
    private string SourceSummary => string.Join(" \u00B7 ", new[] { _m.WhereBought }.Where(x => !string.IsNullOrWhiteSpace(x)));

    protected override async Task OnInitializedAsync()
    {
        await Prefs.EnsureLoadedAsync();
        if (Source is not null) { _m = new Material { Id = Source.Id }; Copy(Source, _m); }

        await using var db = await Factory.CreateDbContextAsync();
        var used = await db.Materials.AsNoTracking().Select(x => new { x.Category, x.Type, x.Size, x.Brand, x.WhereBought }).ToListAsync();

        _categories = FormHelp.Merge(await Lookups.ValuesAsync(LookupGroups.MaterialCategory), used.Select(x => x.Category));
        _types = FormHelp.Merge(await Lookups.ValuesAsync(LookupGroups.MaterialType), used.Select(x => x.Type));
        _sizes = FormHelp.Merge(await Lookups.ValuesAsync(LookupGroups.PaperSize), used.Select(x => x.Size));
        _sources = FormHelp.Merge(await Lookups.ValuesAsync(LookupGroups.PurchasedFrom), used.Select(x => x.WhereBought));
        _brands = FormHelp.Merge(Enumerable.Empty<string>(), used.Select(x => x.Brand));
    }

    private void AddPacks(int packs)
    {
        if (_m.PackQty > 0) _m.InitialStock += packs * _m.PackQty;
    }

    private bool Validate()
    {
        _nameError = string.IsNullOrWhiteSpace(_m.Name) ? "Name is required" : null;
        _qtyError = _m.PackQty <= 0 ? "Must be greater than 0" : null;
        _priceError = _m.PackPrice < 0 ? "Cannot be negative" : null;
        _stockError = _m.InitialStock < 0 || _m.UsedStock < 0 ? "Stock cannot be negative" : null;
        return _nameError is null && _qtyError is null && _priceError is null && _stockError is null;
    }

    private async Task SaveAsync()
    {
        if (_saving || !Validate()) return;
        _saving = true;
        var isNew = _m.Id == 0;
        try
        {
            await using var db = await Factory.CreateDbContextAsync();
            Material entity;
            if (isNew) { entity = new Material(); db.Materials.Add(entity); }
            else
            {
                var found = await db.Materials.FindAsync(_m.Id);
                if (found is null) { Snackbar.Add("This material no longer exists.", Severity.Error); MudDialog.Cancel(); return; }
                entity = found;
            }
            Copy(_m, entity);
            await db.SaveChangesAsync();
            Snackbar.Add(isNew ? "Material added" : "Material updated", Severity.Success);
            MudDialog.Close(DialogResult.Ok(true));
        }
        catch (DbUpdateException ex)
        {
            Snackbar.Add("Could not save: " + ex.GetBaseException().Message, Severity.Error);
            _saving = false;
        }
    }

    private void Cancel() => MudDialog.Cancel();

    private static void Copy(Material s, Material d)
    {
        d.Name = (s.Name ?? "").Trim();
        d.Category = FormHelp.N(s.Category);
        d.Type = FormHelp.N(s.Type);
        d.Size = FormHelp.N(s.Size);
        d.Brand = FormHelp.N(s.Brand);
        d.PackQty = s.PackQty;
        d.PackPrice = s.PackPrice;
        d.InitialStock = s.InitialStock;
        d.UsedStock = s.UsedStock;
        d.WhereBought = FormHelp.N(s.WhereBought);
        d.SupplierLink = FormHelp.N(s.SupplierLink);
    }
}
'@

Write-File "$shared\Components\Dialogs\ExpenseDialog.razor" @'
@inject IDbContextFactory<AppDbContext> Factory
@inject LookupService Lookups
@inject SettingsService Prefs
@inject ISnackbar Snackbar

<MudDialog>
    <DialogContent>
        <div class="ps-dlg">

            <div class="ps-dlg-sec">
                <span class="ps-dlg-h">What</span>
                <SuggestField Label="What did you buy?" Value="_m.Name" ValueChanged="OnNameChanged" Options="_names" ErrorText="@_nameError" />
                <div class="ps-dlg-row2 stack">
                    <MudSelect T="string" @bind-Value="_m.ExpenseType" Label="Expense type" Variant="Variant.Outlined" Margin="Margin.Dense" Dense="true">
                        <MudSelectItem T="string" Value="@("")">-</MudSelectItem>
                        @foreach (var v in _expenseTypes) { <MudSelectItem T="string" Value="@v">@v</MudSelectItem> }
                    </MudSelect>
                    <MudDatePicker Label="Date" @bind-Date="DateValue" Variant="Variant.Outlined" Margin="Margin.Dense" Editable="true" DateFormat="dd MMM yyyy" />
                </div>
            </div>

            <div class="ps-dlg-sec">
                <span class="ps-dlg-h">Amount</span>
                <div class="ps-dlg-row2">
                    <MudNumericField T="int" @bind-Value="_m.Quantity" Label="Quantity" Variant="Variant.Outlined" Margin="Margin.Dense"
                                     Immediate="true" Min="1" Error="@(_qtyError is not null)" ErrorText="@_qtyError" />
                    <MudNumericField T="decimal" @bind-Value="_m.UnitCost" Label="Cost each" Variant="Variant.Outlined" Margin="Margin.Dense"
                                     Immediate="true" Adornment="Adornment.Start" AdornmentText="@Prefs.Current.Currency"
                                     Error="@(_costError is not null)" ErrorText="@_costError" />
                </div>

                @if (_m.Id == 0 && _match is not null)
                {
                    <div class="ps-hint">
                        <MudCheckBox T="bool" @bind-Value="_restock" Color="Color.Primary"
                                     Label="@($"Add {Num(_m.Quantity * _match.PackQty)} pcs to {_match.Name} stock")" />
                    </div>
                }
            </div>

            <Disclosure Title="Payment and supplier" Summary="@Summary">
                <div class="ps-dlg-sec">
                    <div class="ps-dlg-row2">
                        <MudSelect T="string" @bind-Value="_m.PaymentMode" Label="Payment mode" Variant="Variant.Outlined" Margin="Margin.Dense" Dense="true">
                            <MudSelectItem T="string" Value="@("")">-</MudSelectItem>
                            @foreach (var v in _modes) { <MudSelectItem T="string" Value="@v">@v</MudSelectItem> }
                        </MudSelect>
                        <MudSelect T="string" @bind-Value="_m.PurchasedBy" Label="Purchased by" Variant="Variant.Outlined" Margin="Margin.Dense" Dense="true">
                            <MudSelectItem T="string" Value="@("")">-</MudSelectItem>
                            @foreach (var v in _buyers) { <MudSelectItem T="string" Value="@v">@v</MudSelectItem> }
                        </MudSelect>
                    </div>
                    <SuggestField Label="Supplier" @bind-Value="_m.Supplier" Options="_suppliers" />
                    <MudTextField T="string" @bind-Value="_m.Remark" Label="Remark" Variant="Variant.Outlined" Margin="Margin.Dense" Lines="2" MaxLength="500" />
                </div>
            </Disclosure>
        </div>
    </DialogContent>
    <DialogActions>
        <div class="ps-dlg-total"><span>Total</span><b>@Cur(_m.Quantity * _m.UnitCost)</b></div>
        <MudButton OnClick="Cancel" Disabled="_saving">Cancel</MudButton>
        @if (_m.Id == 0)
        {
            <MudButton OnClick="@(() => SaveAsync(true))" Disabled="_saving">Save &amp; new</MudButton>
        }
        <MudButton Color="Color.Primary" Variant="Variant.Filled" OnClick="@(() => SaveAsync(false))" Disabled="_saving">Save</MudButton>
    </DialogActions>
</MudDialog>

@code {
    [CascadingParameter] public IMudDialogInstance MudDialog { get; set; } = default!;
    [Parameter] public Expense? Source { get; set; }

    private sealed record MatInfo(int Id, string Name, decimal PackQty);

    private Expense _m = new();
    private List<MatInfo> _materials = new();
    private MatInfo? _match;
    private bool _restock, _saving;
    private List<string> _names = new(), _suppliers = new(), _expenseTypes = new(), _modes = new(), _buyers = new();
    private string? _nameError, _qtyError, _costError;

    private string Summary => string.Join(" \u00B7 ", new[] { _m.PaymentMode, _m.PurchasedBy, _m.Supplier }.Where(x => !string.IsNullOrWhiteSpace(x)));

    private DateTime? DateValue
    {
        get => _m.Date;
        set => _m.Date = (value ?? DateTime.Today).Date;
    }

    protected override async Task OnInitializedAsync()
    {
        await Prefs.EnsureLoadedAsync();
        var types = await Lookups.ValuesAsync(LookupGroups.ExpenseType);
        var modes = await Lookups.ValuesAsync(LookupGroups.PaymentMode);
        var buyers = await Lookups.ValuesAsync(LookupGroups.Seller);

        if (Source is not null)
        {
            _m = new Expense { Id = Source.Id };
            Copy(Source, _m);
        }
        else
        {
            _m.ExpenseType = types.FirstOrDefault();
            _m.PaymentMode = modes.FirstOrDefault();
            _m.PurchasedBy = buyers.FirstOrDefault();
        }

        _expenseTypes = FormHelp.With(types, _m.ExpenseType);
        _modes = FormHelp.With(modes, _m.PaymentMode);
        _buyers = FormHelp.With(buyers, _m.PurchasedBy);

        await using var db = await Factory.CreateDbContextAsync();
        var mats = await db.Materials.AsNoTracking().Select(x => new { x.Id, x.Name, x.PackQty }).ToListAsync();
        _materials = mats.Select(x => new MatInfo(x.Id, x.Name, x.PackQty)).ToList();

        var past = await db.Expenses.AsNoTracking().OrderByDescending(x => x.Date).ThenByDescending(x => x.Id).Take(400)
            .Select(x => new { x.Name, x.Supplier }).ToListAsync();

        _names = _materials.Select(x => x.Name).Concat(past.Select(x => x.Name)).Distinct(StringComparer.OrdinalIgnoreCase).ToList();
        var stores = await Lookups.ValuesAsync(LookupGroups.PurchasedFrom);
        _suppliers = FormHelp.Merge(stores, past.Select(x => x.Supplier));
    }

    private void OnNameChanged(string? value)
    {
        _m.Name = value ?? "";
        var typed = _m.Name.Trim();
        _match = typed.Length == 0 ? null : _materials.FirstOrDefault(x => string.Equals(x.Name, typed, StringComparison.OrdinalIgnoreCase));
        _restock = _match is not null;
    }

    private bool Validate()
    {
        _nameError = string.IsNullOrWhiteSpace(_m.Name) ? "What did you buy?" : null;
        _qtyError = _m.Quantity < 1 ? "At least 1" : null;
        _costError = _m.UnitCost < 0 ? "Cannot be negative" : null;
        return _nameError is null && _qtyError is null && _costError is null;
    }

    private async Task SaveAsync(bool again)
    {
        if (_saving || !Validate()) return;
        _saving = true;
        var isNew = _m.Id == 0;
        try
        {
            await using var db = await Factory.CreateDbContextAsync();
            Expense entity;
            if (isNew) { entity = new Expense(); db.Expenses.Add(entity); }
            else
            {
                var found = await db.Expenses.FindAsync(_m.Id);
                if (found is null) { Snackbar.Add("This expense no longer exists.", Severity.Error); MudDialog.Cancel(); return; }
                entity = found;
            }
            Copy(_m, entity);

            var restocked = false;
            if (isNew && _restock && _match is not null)
            {
                var material = await db.Materials.FindAsync(_match.Id);
                if (material is not null) { material.InitialStock += entity.Quantity * material.PackQty; restocked = true; }
            }

            await db.SaveChangesAsync();       // expense and stock update save together
            Snackbar.Add(isNew ? (restocked ? "Expense saved - stock updated" : "Expense saved") : "Expense updated", Severity.Success);
            MudDialog.Close(DialogResult.Ok(again ? "again" : "saved"));
        }
        catch (DbUpdateException ex)
        {
            Snackbar.Add("Could not save: " + ex.GetBaseException().Message, Severity.Error);
            _saving = false;
        }
    }

    private void Cancel() => MudDialog.Cancel();
    private string Cur(decimal d) => FormHelp.Cur(Prefs.Current.Currency, d);
    private static string Num(decimal d) => d.ToString("0.##", System.Globalization.CultureInfo.InvariantCulture);

    private static void Copy(Expense s, Expense d)
    {
        d.Name = (s.Name ?? "").Trim();
        d.ExpenseType = FormHelp.N(s.ExpenseType);
        d.Quantity = s.Quantity;
        d.UnitCost = s.UnitCost;
        d.Date = s.Date.Date;
        d.PaymentMode = FormHelp.N(s.PaymentMode);
        d.PurchasedBy = FormHelp.N(s.PurchasedBy);
        d.Supplier = FormHelp.N(s.Supplier);
        d.Remark = FormHelp.N(s.Remark);
    }
}
'@

# =====================================================================
Write-Host "`n[4/5] Styles"
# =====================================================================
$cssPath = "$shared\wwwroot\ps.css"
$css = [System.IO.File]::ReadAllText($cssPath)
$marker = "/* ==== DIALOGS ==== */"
$at = $css.IndexOf($marker)
if ($at -ge 0) { $css = $css.Substring(0, $at) }
Backup $cssPath
$add = @'
/* ==== DIALOGS ==== */
.mud-dialog{display:flex;flex-direction:column;max-height:min(92dvh,780px)}
.mud-dialog .mud-dialog-content{flex:1 1 auto;overflow-y:auto;overscroll-behavior:contain}
.mud-dialog .mud-dialog-actions{flex:none;flex-wrap:wrap;gap:8px;align-items:center;padding:10px 16px calc(10px + env(safe-area-inset-bottom));border-top:1px solid var(--mud-palette-lines-default);background:var(--mud-palette-surface)}
.ps-dlg{display:flex;flex-direction:column;gap:18px;padding-top:4px}
.ps-dlg-sec{display:flex;flex-direction:column;gap:12px}
.ps-dlg-h{font-size:.6875rem;font-weight:700;letter-spacing:.08em;text-transform:uppercase;color:var(--mud-palette-text-secondary)}
.ps-dlg-h-row{display:flex;align-items:center;justify-content:space-between;gap:8px}
.ps-dlg-row2{display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:12px}
@media (max-width:460px){.ps-dlg-row2.stack{grid-template-columns:minmax(0,1fr)}}
.ps-dlg-total{display:flex;flex-direction:column;min-width:0;margin-right:auto;line-height:1.15}
.ps-dlg-total span{font-size:.6875rem;color:var(--mud-palette-text-secondary)}
.ps-dlg-total b{font-size:1.125rem;font-variant-numeric:tabular-nums}
.ps-pill-info{display:inline-flex;align-items:center;gap:6px;padding:4px 10px;border-radius:999px;background:color-mix(in srgb,var(--mud-palette-text-primary) 7%,transparent);font-size:.75rem;font-weight:600}
.ps-quick{display:flex;align-items:center;gap:6px;overflow-x:auto;padding-bottom:2px;scrollbar-width:none}
.ps-quick::-webkit-scrollbar{display:none}
.ps-quick>*{flex:none}

/* receipt items */
.ps-add-btn{display:inline-flex;align-items:center;gap:4px;height:34px;padding:0 14px 0 10px;border:0;border-radius:999px;background:linear-gradient(135deg,var(--ps-g1,var(--mud-palette-primary)),var(--ps-g2,var(--mud-palette-secondary)));color:#fff;font:inherit;font-size:.8125rem;font-weight:700;cursor:pointer;transition:transform .12s var(--ps-ease)}
.ps-add-btn:active{transform:scale(.96)}
.ps-add-btn:disabled,.ps-add-line:disabled{opacity:.45;cursor:default}
.ps-add-line{display:flex;align-items:center;justify-content:center;gap:6px;width:100%;height:44px;border:1.5px dashed color-mix(in srgb,var(--mud-palette-primary) 55%,transparent);border-radius:14px;background:transparent;color:var(--mud-palette-primary);font:inherit;font-size:.875rem;font-weight:700;cursor:pointer;transition:background-color .16s ease}
.ps-add-line:hover{background:color-mix(in srgb,var(--mud-palette-primary) 7%,transparent)}
.ps-lines{display:flex;flex-direction:column;gap:8px}
.ps-li{display:grid;grid-template-columns:minmax(0,1fr) auto minmax(104px,128px) 84px 32px;grid-template-areas:"name qty price sum del";gap:8px;align-items:center;padding:8px;border:1px solid var(--mud-palette-lines-default);border-radius:14px;background:color-mix(in srgb,var(--mud-palette-text-primary) 3%,transparent)}
.ps-li-name{grid-area:name;display:flex;align-items:center;gap:8px;min-width:0}
.ps-li-name>*:last-child{flex:1;min-width:0}
.ps-li-qty{grid-area:qty}
.ps-li-price{grid-area:price;min-width:0}
.ps-li-sum{grid-area:sum;text-align:right;font-weight:700;font-variant-numeric:tabular-nums}
.ps-li-del{grid-area:del;display:grid;place-items:center}
.ps-lnum{display:grid;place-items:center;flex:none;width:22px;height:22px;border-radius:50%;background:linear-gradient(135deg,var(--ps-g1,var(--mud-palette-primary)),var(--ps-g2,var(--mud-palette-secondary)));color:#fff;font-size:.6875rem;font-weight:700}
@media (max-width:600px){
  .ps-li{grid-template-columns:auto minmax(0,1fr) auto;grid-template-areas:"name name del" "qty price price" "sum sum sum"}
  .ps-li-sum{text-align:right;font-size:.875rem}
}
.ps-qty{display:inline-flex;align-items:center;height:40px;border:1px solid var(--mud-palette-lines-default);border-radius:12px;background:var(--mud-palette-surface);overflow:hidden}
.ps-qty-b{display:grid;place-items:center;width:36px;height:100%;border:0;background:transparent;color:inherit;cursor:pointer}
.ps-qty-b:disabled{opacity:.35;cursor:default}
.ps-qty-b:active:not(:disabled){background:color-mix(in srgb,var(--mud-palette-primary) 12%,transparent)}
.ps-qty-i{width:44px;height:100%;border:0;border-inline:1px solid var(--mud-palette-lines-default);background:transparent;color:inherit;font:inherit;font-weight:700;text-align:center;-moz-appearance:textfield;appearance:textfield}
.ps-qty-i::-webkit-outer-spin-button,.ps-qty-i::-webkit-inner-spin-button{-webkit-appearance:none;margin:0}

/* fold-away sections */
.ps-disc{border:1px solid var(--mud-palette-lines-default);border-radius:14px;overflow:hidden}
.ps-disc-h{display:flex;align-items:center;gap:10px;width:100%;padding:12px 14px;border:0;background:transparent;color:inherit;font:inherit;text-align:left;cursor:pointer}
.ps-disc-t{font-size:.875rem;font-weight:700}
.ps-disc-s{flex:1;min-width:0;overflow:hidden;color:var(--mud-palette-text-secondary);font-size:.8125rem;text-align:right;white-space:nowrap;text-overflow:ellipsis}
.ps-disc-b{padding:4px 14px 14px;animation:ps-fade .14s ease}
.ps-motion-off .ps-disc-b{animation:none}
'@
[System.IO.File]::WriteAllText($cssPath, ($css.TrimEnd() + "`r`n`r`n" + $add), $utf8)
Write-Host "  updated wwwroot\ps.css"
foreach ($p in "$root\PrintShop\Components\App.razor", "$root\PrintShop.Maui\wwwroot\index.html") {
    if (Test-Path $p) {
        $t = [System.IO.File]::ReadAllText($p)
        $n = [regex]::Replace($t, 'ps\.css\?v=\d+', 'ps.css?v=11')
        if ($n -ne $t) { Backup $p; [System.IO.File]::WriteAllText($p, $n, $utf8); Write-Host ("  refreshed cache in " + $p.Substring($root.Length + 1)) }
    }
}

# =====================================================================
Write-Host "`n[5/5] Cleaning build output"
# =====================================================================
Get-ChildItem $root -Recurse -Directory -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -in 'bin','obj','.vs' } |
    ForEach-Object { Remove-Item $_.FullName -Recurse -Force -ErrorAction SilentlyContinue }

Write-Host ""
if ($notes.Count -gt 0) { Write-Host "Notes:" -ForegroundColor Yellow; $notes | ForEach-Object { Write-Host "  - $_" -ForegroundColor Yellow } }
Write-Host "Done. Backups: $backupDir" -ForegroundColor Green
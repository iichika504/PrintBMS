using Microsoft.EntityFrameworkCore;
using MudBlazor;
using MudBlazor.Services;
using PrintShop.Components;
using PrintShop.Data;
using PrintShop.Services;

var builder = WebApplication.CreateBuilder(args);

builder.Services.AddRazorComponents().AddInteractiveServerComponents();

builder.Services.AddMudServices(config =>
{
    config.SnackbarConfiguration.PositionClass = Defaults.Classes.Position.TopCenter;
    config.SnackbarConfiguration.VisibleStateDuration = 3000;
});

var dataDir = Path.Combine(builder.Environment.ContentRootPath, "App_Data");
Directory.CreateDirectory(dataDir);
CrashLog.Init(dataDir);
var dbFile = Path.Combine(dataDir, "printshop.db");
var connectionString = $"Data Source={dbFile}";

builder.Services.AddSingleton(new DbInfo(connectionString, dbFile));
builder.Services.AddDbContextFactory<AppDbContext>(o => o.UseSqlite(connectionString));
builder.Services.AddScoped<IPlatformService, WebPlatformService>();
builder.Services.AddScoped<SettingsService>();
builder.Services.AddScoped<LookupService>();
builder.Services.AddScoped<AlertsService>();
builder.Services.AddScoped<AuthService>();
builder.Services.AddScoped<DataService>();
builder.Services.AddScoped<ExcelImportService>();
builder.Services.AddScoped<UpdateService>();

var app = builder.Build();

var factory = app.Services.GetRequiredService<IDbContextFactory<AppDbContext>>();
await DbInit.RunAsync(factory, app.Configuration.GetValue<bool>("Seed:Demo"));

if (!app.Environment.IsDevelopment())
{
    app.UseExceptionHandler("/Error");
    app.UseHsts();
}

app.UseHttpsRedirection();
app.UseAntiforgery();
app.MapStaticAssets();
app.MapGet("/Error", () => Results.Text("Something went wrong. Please go back and try again."));
app.MapRazorComponents<App>()
   .AddInteractiveServerRenderMode()
   .AddAdditionalAssemblies(typeof(Routes).Assembly);   // pages now live in PrintShop.Shared

app.Run();
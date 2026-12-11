using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Logging;
using MudBlazor.Services;
using PrintShop.Data;
using PrintShop.Services;

namespace PrintShop.Maui;

public static class MauiProgram
{
    public static MauiApp CreateMauiApp()
    {
        SQLitePCL.Batteries_V2.Init();   // make sure the native SQLite library is loaded on Android

        var builder = MauiApp.CreateBuilder();
        CrashLog.Init(FileSystem.AppDataDirectory);
        AppDomain.CurrentDomain.UnhandledException += (_, e) => CrashLog.Write("UnhandledException", (Exception)e.ExceptionObject);
        TaskScheduler.UnobservedTaskException += (_, e) => { CrashLog.Write("UnobservedTask", e.Exception); e.SetObserved(); };
        builder.UseMauiApp<App>();

        builder.Services.AddMauiBlazorWebView();
#if DEBUG
        builder.Services.AddBlazorWebViewDeveloperTools();
        builder.Logging.AddDebug();
#endif

        builder.Services.AddMudServices(config =>
        {
            config.SnackbarConfiguration.PositionClass = MudBlazor.Defaults.Classes.Position.TopCenter;
            config.SnackbarConfiguration.VisibleStateDuration = 3000;
        });

        // the database lives in the app's private storage (kept on app updates, removed on uninstall)
        var dbFile = Path.Combine(FileSystem.AppDataDirectory, "printshop.db");
        var connectionString = $"Data Source={dbFile}";

        builder.Services.AddSingleton(new DbInfo(connectionString, dbFile));
        builder.Services.AddDbContextFactory<AppDbContext>(o => o.UseSqlite(connectionString));
        builder.Services.AddSingleton<IPlatformService, MauiPlatformService>();
        builder.Services.AddScoped<SettingsService>();
        builder.Services.AddScoped<LookupService>();
        builder.Services.AddScoped<AlertsService>();
        builder.Services.AddScoped<AuthService>();
        builder.Services.AddScoped<DataService>();
        builder.Services.AddScoped<ExcelImportService>();
        builder.Services.AddScoped<UpdateService>();

        var app = builder.Build();

        // create / upgrade the database before the first screen appears
        var factory = app.Services.GetRequiredService<IDbContextFactory<AppDbContext>>();
        Task.Run(() => DbInit.RunAsync(factory, demo: false)).GetAwaiter().GetResult();

        return app;
    }
}
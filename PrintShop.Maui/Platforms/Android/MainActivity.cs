using Android.App;
using Android.Content;
using Android.Content.PM;
using Android.Content.Res;
using Android.OS;
using Android.Runtime;
using AndroidX.Core.View;

namespace PrintShop.Maui;

[Activity(Theme = "@style/Maui.SplashTheme", MainLauncher = true, LaunchMode = LaunchMode.SingleTop,
    ConfigurationChanges = ConfigChanges.ScreenSize | ConfigChanges.Orientation | ConfigChanges.UiMode |
                           ConfigChanges.ScreenLayout | ConfigChanges.SmallestScreenSize | ConfigChanges.Density)]
public class MainActivity : MauiAppCompatActivity
{
    protected override void OnCreate(Bundle? savedInstanceState)
    {
        base.OnCreate(savedInstanceState);
        UseSystemStatusBar();
    }

    public override void OnConfigurationChanged(Configuration newConfig)
    {
        base.OnConfigurationChanged(newConfig);
        UseSystemStatusBar();
    }

    protected override void OnActivityResult(int requestCode, [GeneratedEnum] Result resultCode, Intent? data)
    {
        base.OnActivityResult(requestCode, resultCode, data);
        AndroidFileSaver.OnResult(requestCode, resultCode, data);
    }

    /// <summary>No custom colour: the bar is transparent and its icons follow the phone's light/dark theme.</summary>
    private void UseSystemStatusBar()
    {
        var window = Window;
        if (window is null) return;

#pragma warning disable CA1422, CS0618
        window.SetStatusBarColor(Android.Graphics.Color.Transparent);
#pragma warning restore CA1422, CS0618

        var ui = Resources?.Configuration?.UiMode ?? 0;
        var night = (ui & UiMode.NightMask) == UiMode.NightYes;
        var controller = WindowCompat.GetInsetsController(window, window.DecorView);
        if (controller is not null) controller.AppearanceLightStatusBars = !night;
    }
}
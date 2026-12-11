using Android.Content;
using Android.Provider;

namespace PrintShop.Maui;

public static class ApkInstaller
{
    /// <returns>
    /// True when the installer was launched; false when the user must first allow
    /// installation from this source, or required Android services are unavailable.
    /// </returns>
    public static bool Install(string apkPath)
    {
        if (string.IsNullOrWhiteSpace(apkPath))
        {
            throw new ArgumentException("An APK path is required.", nameof(apkPath));
        }

        var file = new Java.IO.File(apkPath);
        if (!file.Exists())
        {
            throw new FileNotFoundException("The APK file was not found.", apkPath);
        }

        var context = Android.App.Application.Context;
        var packageName = context.PackageName;
        var packageManager = context.PackageManager;

        if (string.IsNullOrWhiteSpace(packageName) || packageManager is null)
        {
            return false;
        }

        if (OperatingSystem.IsAndroidVersionAtLeast(26) &&
            !packageManager.CanRequestPackageInstalls())
        {
            var settingsIntent = new Intent(
                Settings.ActionManageUnknownAppSources,
                Android.Net.Uri.Parse($"package:{packageName}"));

            settingsIntent.AddFlags(ActivityFlags.NewTask);
            context.StartActivity(settingsIntent);
            return false;
        }

        var uri = AndroidX.Core.Content.FileProvider.GetUriForFile(
            context,
            $"{packageName}.updates",
            file);

        var installIntent = new Intent(Intent.ActionView);
        installIntent.SetDataAndType(uri, "application/vnd.android.package-archive");
        installIntent.AddFlags(ActivityFlags.NewTask | ActivityFlags.GrantReadUriPermission);
        context.StartActivity(installIntent);

        return true;
    }
}
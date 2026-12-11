
using Android.App;
using Android.Content;
using Android.Content.PM;
using Microsoft.Maui.ApplicationModel;

namespace PrintShop.Maui;

/// <summary>
/// A system notification tinted with the app accent colour.
/// </summary>
public static class AndroidNotifier
{
    private const string ChannelId = "printshop-updates";

    public static Task ShowAsync(string title, string text, string colorHex)
    {
        return MainThread.InvokeOnMainThreadAsync(() =>
        {
            var context = Android.App.Application.Context;

            if (context.GetSystemService(Context.NotificationService) is not NotificationManager manager)
                return;

            if (OperatingSystem.IsAndroidVersionAtLeast(33) &&
                context.CheckSelfPermission("android.permission.POST_NOTIFICATIONS") != Permission.Granted)
            {
                Platform.CurrentActivity?.RequestPermissions(
                    new[] { "android.permission.POST_NOTIFICATIONS" },
                    4102);

                return;
            }

            if (!manager.AreNotificationsEnabled())
                return;

            if (OperatingSystem.IsAndroidVersionAtLeast(26))
            {
                var channel = new NotificationChannel(
                    ChannelId,
                    "App updates",
                    NotificationImportance.Default)
                {
                    Description = "Tells you when a new PrintShop version is ready"
                };

                manager.CreateNotificationChannel(channel);
            }

            var launch = context.PackageManager?
                .GetLaunchIntentForPackage(context.PackageName ?? "");

            var pending = launch is null
                ? null
                : PendingIntent.GetActivity(
                    context,
                    0,
                    launch,
                    PendingIntentFlags.Immutable | PendingIntentFlags.UpdateCurrent);

            var builder = OperatingSystem.IsAndroidVersionAtLeast(26)
                ? new Notification.Builder(context, ChannelId)
                : new Notification.Builder(context);

            builder.SetContentTitle(title);
            builder.SetContentText(text);
            builder.SetSmallIcon(Android.Resource.Drawable.IcDialogInfo);
            builder.SetAutoCancel(true);

            try
            {
                builder.SetColor(Android.Graphics.Color.ParseColor(colorHex));
            }
            catch (Exception)
            {
                // Use default notification colour.
            }

            if (pending is not null)
                builder.SetContentIntent(pending);

            manager.Notify(4101, builder.Build());
        });
    }
}

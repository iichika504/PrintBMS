using Android.Content;
using Android.Content.PM;
using Android.OS;
using Microsoft.Maui.ApplicationModel;

namespace PrintShop.Maui;

/// <summary>Adds a home-screen shortcut with a custom name and a gradient icon drawn on the fly.</summary>
public static class AppIdentity
{
    public static Task<(bool Ok, string Message)> PinAsync(string name, string color1, string color2, string style)
    {
        return MainThread.InvokeOnMainThreadAsync<(bool Ok, string Message)>(() =>
        {
            var label = string.IsNullOrWhiteSpace(name) ? "PrintShop" : name.Trim();
            if (label.Length > 24) label = label[..24];
            var context = Android.App.Application.Context;

            // TaskDescription is obsolete on Android 13 and later.
            if (!OperatingSystem.IsAndroidVersionAtLeast(33))
            {
                try
                {
                    Platform.CurrentActivity?.SetTaskDescription(
                        new Android.App.ActivityManager.TaskDescription(label));
                }
                catch (Exception)
                {
                    // The recent-apps title is optional.
                }
            }

            if (!OperatingSystem.IsAndroidVersionAtLeast(26))
                return (false, "This Android version can't add custom shortcuts. Use your launcher's own rename option instead.");

            var manager = context.GetSystemService(Context.ShortcutService) as ShortcutManager;
            if (manager is null) return (false, "Your launcher doesn't allow adding shortcuts.");

            var launch = context.PackageManager?.GetLaunchIntentForPackage(context.PackageName ?? "");
            if (launch is null) return (false, "Couldn't find the app's launch screen.");
            launch.SetAction(Intent.ActionMain);

            using var bitmap = Render(label, color1, color2, style);
            var id = "printshop-" + Guid.NewGuid().ToString("N")[..8];
            var info = new ShortcutInfo.Builder(context, id)
                .SetShortLabel(label)!
                .SetLongLabel(label)!
                .SetIcon(Android.Graphics.Drawables.Icon.CreateWithBitmap(bitmap))!
                .SetIntent(launch)!
                .Build()!;

            return manager.RequestPinShortcut(info, null)
                ? (true, "Confirm on the screen that appears to add it to your home screen.")
                : (false, "Your launcher refused the shortcut. Try long-pressing the app icon instead.");
        });
    }

    private static Android.Graphics.Color Parse(string hex, string fallback)
    {
        try { return Android.Graphics.Color.ParseColor(hex); }
        catch (Exception) { return Android.Graphics.Color.ParseColor(fallback); }
    }

    private static Android.Graphics.Bitmap Render(string label, string color1, string color2, string style)
    {
        const int size = 192;
        var bmp = Android.Graphics.Bitmap.CreateBitmap(size, size, Android.Graphics.Bitmap.Config.Argb8888!)!;
        var canvas = new Android.Graphics.Canvas(bmp);

        using var bg = new Android.Graphics.Paint(Android.Graphics.PaintFlags.AntiAlias);
        var a = Parse(color1, "#0F766E");
        var b = Parse(color2, "#F59E0B");
        bg.SetShader(new Android.Graphics.LinearGradient(0f, 0f, size, size, a, b, Android.Graphics.Shader.TileMode.Clamp!));
        canvas.DrawRoundRect(new Android.Graphics.RectF(0f, 0f, size, size), 44f, 44f, bg);

        using var fg = new Android.Graphics.Paint(Android.Graphics.PaintFlags.AntiAlias);
        fg.Color = Android.Graphics.Color.White;

        if (style == "initials")
        {
            var parts = label.Split(' ', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
            var text = parts.Length == 0 ? "P" : parts.Length == 1 ? parts[0][..1] : parts[0][..1] + parts[^1][..1];
            fg.TextAlign = Android.Graphics.Paint.Align.Center;
            fg.TextSize = 92f;
            fg.FakeBoldText = true;
            var y = size / 2f - (fg.Descent() + fg.Ascent()) / 2f;
            canvas.DrawText(text.ToUpperInvariant(), size / 2f, y, fg);
        }
        else
        {
            canvas.DrawRoundRect(new Android.Graphics.RectF(62f, 36f, 130f, 84f), 8f, 8f, fg);      // paper in
            canvas.DrawRoundRect(new Android.Graphics.RectF(34f, 72f, 158f, 138f), 16f, 16f, fg);    // printer body
            using var cut = new Android.Graphics.Paint(Android.Graphics.PaintFlags.AntiAlias);
            cut.SetShader(new Android.Graphics.LinearGradient(0f, 0f, size, size, a, b, Android.Graphics.Shader.TileMode.Clamp!));
            canvas.DrawRoundRect(new Android.Graphics.RectF(54f, 112f, 138f, 164f), 10f, 10f, cut); // slot
            canvas.DrawRoundRect(new Android.Graphics.RectF(60f, 118f, 132f, 160f), 8f, 8f, fg);    // paper out
            canvas.DrawCircle(140f, 90f, 5f, cut);                                                   // light
        }
        return bmp;
    }
}
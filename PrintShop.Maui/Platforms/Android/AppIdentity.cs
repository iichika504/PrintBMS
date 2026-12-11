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
            using var center = new Android.Graphics.Paint(Android.Graphics.PaintFlags.AntiAlias);
            center.SetShader(new Android.Graphics.LinearGradient(0f, 0f, size, size, a, b, Android.Graphics.Shader.TileMode.Clamp!));
            for (var i = 0; i < 6; i++)
            {
                var angle = i * Math.PI / 3.0;
                canvas.DrawCircle(96f + (float)Math.Cos(angle) * 36f, 96f + (float)Math.Sin(angle) * 36f, 26f, fg);
            }
            canvas.DrawCircle(96f, 96f, 22f, fg);
            canvas.DrawCircle(96f, 96f, 14f, center);
        }
        return bmp;
    }
}
// Windows 11's look: light or dark as chosen in Windows Settings, with the user's accent color, and
// changing along with them. The controls are drawn in Theme.xaml; the colors are Windows 11's own
// (WinUI's names and values). Contrast themes get the user's contrast colors instead.

using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Interop;
using System.Windows.Media;
using Microsoft.Win32;
using Windows.UI.ViewManagement;

namespace SonicBoom;

public static class Theme
{
    // name, light, dark
    private static readonly (string Name, uint Light, uint Dark)[] Colors =
    [
        ("WindowBrush", 0xFFF3F3F3, 0xFF202020),
        ("PopupBrush", 0xFFF9F9F9, 0xFF2C2C2C),
        ("TextFillColorPrimaryBrush", 0xE4000000, 0xFFFFFFFF),
        ("TextFillColorSecondaryBrush", 0x9E000000, 0xC5FFFFFF),
        ("TextFillColorTertiaryBrush", 0x72000000, 0x87FFFFFF),
        ("TextFillColorDisabledBrush", 0x5C000000, 0x5DFFFFFF),
        ("TextOnAccentFillColorPrimaryBrush", 0xFFFFFFFF, 0xFF000000),
        ("TextOnAccentFillColorDisabledBrush", 0xFFFFFFFF, 0x87FFFFFF),
        ("AccentFillColorDisabledBrush", 0x37000000, 0x28FFFFFF),
        ("ControlFillColorDefaultBrush", 0xB3FFFFFF, 0x0FFFFFFF),
        ("ControlFillColorSecondaryBrush", 0x80F9F9F9, 0x15FFFFFF),
        ("ControlFillColorTertiaryBrush", 0x4DF9F9F9, 0x08FFFFFF),
        ("ControlFillColorDisabledBrush", 0x4DF9F9F9, 0x0BFFFFFF),
        ("ControlFillColorInputActiveBrush", 0xFFFFFFFF, 0xB31E1E1E),
        ("ControlStrokeColorDefaultBrush", 0x19000000, 0x18FFFFFF),
        ("ControlStrongStrokeColorDefaultBrush", 0x9C000000, 0x9AFFFFFF),
        ("CardBackgroundFillColorDefaultBrush", 0xB3FFFFFF, 0x0DFFFFFF),
        ("CardStrokeColorDefaultBrush", 0x0F000000, 0x19000000),
        ("SubtleFillColorSecondaryBrush", 0x09000000, 0x0FFFFFFF),
        ("SubtleFillColorTertiaryBrush", 0x06000000, 0x0AFFFFFF),
        ("DividerStrokeColorDefaultBrush", 0x0F000000, 0x15FFFFFF),
        ("SystemFillColorSuccessBrush", 0xFF0F7B0F, 0xFF6CCB5F),
        ("SystemFillColorCautionBrush", 0xFF9D5D00, 0xFFFCE100),
        ("SystemFillColorCriticalBrush", 0xFFC42B1C, 0xFFFF99A4),
    ];

    private static UISettings? system;
    private static bool dark;

    public static void Start(Application app)
    {
        try { system = new UISettings(); } catch (COMException) { }
        SetColors(app.Resources);
        app.Resources.MergedDictionaries.Add(new ResourceDictionary { Source = new Uri("/SonicBoom;component/Theme.xaml", UriKind.Relative) });
        UserPreferenceChangedEventHandler changed = (_, e) =>
        {
            if (e.Category is not (UserPreferenceCategory.General or UserPreferenceCategory.Color or UserPreferenceCategory.Accessibility or UserPreferenceCategory.VisualStyle)) return;
            app.Dispatcher.BeginInvoke(() =>
            {
                SetColors(app.Resources);
                foreach (Window window in app.Windows) DressTitleBar(window);
            });
        };
        SystemEvents.UserPreferenceChanged += changed;
        app.Exit += (_, _) => SystemEvents.UserPreferenceChanged -= changed;
    }

    /// <summary>Gives a window the theme's colors, its title bar too.</summary>
    public static void Dress(Window window)
    {
        window.SetResourceReference(System.Windows.Controls.Control.BackgroundProperty, "WindowBrush");
        window.SetResourceReference(System.Windows.Controls.Control.ForegroundProperty, "TextFillColorPrimaryBrush");
        window.SourceInitialized += (_, _) => DressTitleBar(window);
    }

    private static void SetColors(ResourceDictionary to)
    {
        var contrast = SystemParameters.HighContrast;
        dark = !contrast && Registry.GetValue(@"HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize", "AppsUseLightTheme", 1) is 0;
        foreach (var (name, light, night) in Colors)
        {
            var value = dark ? night : light;
            Set(to, name, contrast ? Contrast(name) : Color.FromArgb((byte)(value >> 24), (byte)(value >> 16), (byte)(value >> 8), (byte)value));
        }
        var accent = contrast ? SystemColors.HighlightColor : Accent();
        Set(to, "AccentFillColorDefaultBrush", accent);
        Set(to, "AccentFillColorSecondaryBrush", contrast ? accent : Color.FromArgb(0xE6, accent.R, accent.G, accent.B));
        Set(to, "AccentFillColorTertiaryBrush", contrast ? accent : Color.FromArgb(0xCC, accent.R, accent.G, accent.B));
    }

    private static Color Accent()
    {
        try
        {
            if (system?.GetColorValue(dark ? UIColorType.AccentLight2 : UIColorType.AccentDark1) is { } color) return Color.FromRgb(color.R, color.G, color.B);
        }
        catch (COMException) { }
        return dark ? Color.FromRgb(0x4C, 0xC2, 0xFF) : Color.FromRgb(0x00, 0x67, 0xC0);
    }

    private static Color Contrast(string name) => name switch
    {
        _ when name.StartsWith("TextOnAccent", StringComparison.Ordinal) => SystemColors.HighlightTextColor,
        _ when name.Contains("Disabled") && !name.Contains("Fill") => SystemColors.GrayTextColor,
        "TextFillColorDisabledBrush" => SystemColors.GrayTextColor,
        "AccentFillColorDisabledBrush" => SystemColors.GrayTextColor,
        _ when name.StartsWith("Text", StringComparison.Ordinal) || name.StartsWith("System", StringComparison.Ordinal) || name.Contains("Stroke") => SystemColors.WindowTextColor,
        _ => SystemColors.WindowColor,
    };

    private static void Set(ResourceDictionary to, string name, Color color)
    {
        var brush = new SolidColorBrush(color);
        brush.Freeze();
        to[name] = brush;
    }

    private static void DressTitleBar(Window window)
    {
        var handle = new WindowInteropHelper(window).Handle;
        var value = dark ? 1 : 0;
        if (handle != IntPtr.Zero) DwmSetWindowAttribute(handle, 20 /* DWMWA_USE_IMMERSIVE_DARK_MODE */, ref value, sizeof(int));
    }

    [DllImport("dwmapi.dll")] private static extern int DwmSetWindowAttribute(nint window, int attribute, ref int value, int size);
}

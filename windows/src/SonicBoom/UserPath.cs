// Puts the folder with boom.exe on this user's PATH, and takes it off again. Edits only that one
// entry, and keeps the rest exactly as written (including %VARIABLES%), whatever its length.

using System.Runtime.InteropServices;
using Microsoft.Win32;

namespace SonicBoom;

public static class UserPath
{
    public static bool Add(string folder) => Change(entries =>
    {
        if (!entries.Any(e => IsSame(e, folder))) entries.Add(folder);
    });

    public static bool Remove(string folder) => Change(entries => entries.RemoveAll(e => IsSame(e, folder)));

    /// <summary>Whether terminals opened from now on find what's in `folder`.</summary>
    public static bool Contains(string folder)
    {
        try
        {
            using var key = Registry.CurrentUser.OpenSubKey("Environment");
            return key?.GetValue("Path") is string path && path.Split(';').Any(e => IsSame(e, folder));
        }
        catch (Exception error) when (error is UnauthorizedAccessException or System.IO.IOException or System.Security.SecurityException) { return false; }
    }

    private static bool IsSame(string entry, string folder) =>
        entry.Trim().Trim('"').TrimEnd('\\').Equals(folder.TrimEnd('\\'), StringComparison.OrdinalIgnoreCase);

    private static bool Change(Action<List<string>> edit)
    {
        try
        {
            using var key = Registry.CurrentUser.CreateSubKey("Environment");
            var current = key.GetValue("Path", null, RegistryValueOptions.DoNotExpandEnvironmentNames);
            if (current is not (null or string)) return false; // not something we understand: leave it
            var kind = current is null ? RegistryValueKind.ExpandString : key.GetValueKind("Path");
            var text = current as string ?? "";
            var entries = text.Split([';'], StringSplitOptions.RemoveEmptyEntries).ToList();
            var before = entries.Count;
            edit(entries);
            if (entries.Count == before) return true;
            key.SetValue("Path", string.Join(";", entries), kind);
            // Tells Explorer, so terminals opened from now on see it without signing out.
            SendMessageTimeout(0xFFFF, 0x001A /* WM_SETTINGCHANGE */, 0, "Environment", 2 /* SMTO_ABORTIFHUNG */, 1000, out _);
            return true;
        }
        catch (Exception error) when (error is UnauthorizedAccessException or System.IO.IOException or System.Security.SecurityException)
        {
            return false;
        }
    }

    [DllImport("user32.dll", EntryPoint = "SendMessageTimeoutW", CharSet = CharSet.Unicode)]
    private static extern nint SendMessageTimeout(nint window, uint message, nint wide, string text, uint flags, uint timeout, out nint result);
}

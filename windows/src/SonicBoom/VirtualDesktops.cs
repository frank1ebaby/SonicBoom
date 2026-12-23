// Compact and Pin keeps the window within reach on every desktop. On the Mac the system does that;
// Windows has no official way for an app to show on all desktops, so the pinned window moves to
// whichever desktop you switch to, with the documented IVirtualDesktopManager.

using System.Runtime.InteropServices;
using Microsoft.Win32;

namespace SonicBoom;

public static partial class VirtualDesktops
{
    private static readonly Lazy<IVirtualDesktopManager?> Manager = new(() =>
    {
        try { return (IVirtualDesktopManager?)Activator.CreateInstance(Type.GetTypeFromCLSID(new("aa509086-5ca9-4c25-8f95-589d3c07b48a"))!); }
        catch (Exception error) when (error is COMException or InvalidCastException) { return null; }
    });

    /// <summary>Moves `window` to the desktop in view if it's on another one. True if it moved.</summary>
    public static bool Follow(nint window)
    {
        if (Manager.Value is not { } manager) return false;
        if (manager.IsWindowOnCurrentVirtualDesktop(window, out var here) != 0 || here) return false;
        return Current(manager) is { } desktop && manager.MoveWindowToDesktop(window, desktop) == 0;
    }

    private static Guid? Current(IVirtualDesktopManager manager)
    {
        // The window in front is on the desktop in view.
        var front = GetForegroundWindow();
        if (front != 0 && manager.IsWindowOnCurrentVirtualDesktop(front, out var here) == 0 && here
            && manager.GetWindowDesktopId(front, out var id) == 0 && id != Guid.Empty) return id;
        // An empty desktop has no such window: Explorer notes the current desktop here.
        using var key = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Explorer\VirtualDesktops");
        return key?.GetValue("CurrentVirtualDesktop") is byte[] { Length: 16 } bytes ? new Guid(bytes) : null;
    }

    [ComImport, Guid("a5cd92ff-29be-454c-8d04-d82879fb3f1b"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IVirtualDesktopManager
    {
        [PreserveSig] int IsWindowOnCurrentVirtualDesktop(nint window, [MarshalAs(UnmanagedType.Bool)] out bool here);
        [PreserveSig] int GetWindowDesktopId(nint window, out Guid desktop);
        [PreserveSig] int MoveWindowToDesktop(nint window, in Guid desktop);
    }

    [LibraryImport("user32.dll")] private static partial nint GetForegroundWindow();
}

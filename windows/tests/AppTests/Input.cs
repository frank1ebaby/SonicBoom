using System.Runtime.InteropServices;

/// <summary>Real key presses and clicks, as computer-use tools send them.</summary>
static class Input
{
    /// <summary>
    /// Called before each key: must put Sonic Boom in front, or throw. Keys must never reach another
    /// window, where they could answer a question (a Windows prompt that installs on "any key").
    /// </summary>
    public static Action Guard = () => { };

    public static void Type(string text)
    {
        foreach (var c in text)
        {
            Guard();
            Send(Key(0, c, 4), Key(0, c, 4 | 2)); // KEYEVENTF_UNICODE, then its release
            Thread.Sleep(8);
        }
        Thread.Sleep(100);
    }

    public static void Press(int key, bool shift = false, bool control = false, bool alt = false, bool windows = false)
    {
        if (!windows) Guard(); // shortcuts with the Windows key go to Windows itself
        var held = new List<int>();
        if (shift) held.Add(0x10);
        if (control) held.Add(0x11);
        if (alt) held.Add(0x12);
        if (windows) held.Add(0x5B);
        foreach (var k in held) Send(Key(k, '\0', 0));
        Send(Key(key, '\0', 0));
        Send(Key(key, '\0', 2));
        held.Reverse();
        foreach (var k in held) Send(Key(k, '\0', 2));
        Thread.Sleep(150);
    }

    public static void Click(int x, int y)
    {
        SetCursorPos(x, y);
        Send(new InputEvent { Type = 0, Mouse = new() { Flags = 2 } }, new InputEvent { Type = 0, Mouse = new() { Flags = 4 } });
    }

    public static bool IsTopmost(int window) => (GetWindowLong(window, -20) & 8) != 0;

    private static InputEvent Key(int key, char c, uint flags) =>
        new() { Type = 1, Keyboard = new() { Key = (ushort)key, Scan = c, Flags = flags } };
    private static int refused;
    private static void Send(params InputEvent[] events)
    {
        if (SendInput((uint)events.Length, events, Marshal.SizeOf<InputEvent>()) != events.Length) refused = Marshal.GetLastPInvokeError() is var error and not 0 ? error : -1;
    }

    public static int FrontProcess()
    {
        GetWindowThreadProcessId(GetForegroundWindow(), out var process);
        return (int)process;
    }
    public static void MinimizeFront() => ShowWindowAsync(GetForegroundWindow(), 6);

    /// <summary>What has the keyboard, and whether Windows turned any input away: for failure messages.</summary>
    public static string State()
    {
        var front = GetForegroundWindow();
        var (title, kind) = (new char[200], new char[200]);
        var (t, k) = (GetWindowText(front, title, 200), GetClassName(front, kind, 200));
        GetWindowThreadProcessId(front, out var process);
        var name = "?";
        try { name = System.Diagnostics.Process.GetProcessById((int)process).ProcessName; } catch (ArgumentException) { }
        return $"front window '{new string(title, 0, t)}' ({new string(kind, 0, k)}, {name}), input refused: {(refused == 0 ? "no" : $"error {refused}")}";
    }

    [StructLayout(LayoutKind.Explicit, Size = 40)]
    private struct InputEvent
    {
        [FieldOffset(0)] public uint Type;
        [FieldOffset(8)] public MouseEvent Mouse;
        [FieldOffset(8)] public KeyEvent Keyboard;
    }
    [StructLayout(LayoutKind.Sequential)] private struct MouseEvent { public int X, Y; public uint Data, Flags, Time; public nint Extra; }
    [StructLayout(LayoutKind.Sequential)] private struct KeyEvent { public ushort Key, Scan; public uint Flags, Time; public nint Extra; }

    [DllImport("user32.dll")] private static extern nint GetForegroundWindow();
    [DllImport("user32.dll")] private static extern bool ShowWindowAsync(nint window, int how);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern int GetWindowText(nint window, char[] text, int size);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern int GetClassName(nint window, char[] text, int size);
    [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(nint window, out uint process);
    [DllImport("user32.dll", SetLastError = true)] private static extern uint SendInput(uint count, InputEvent[] events, int size);
    [DllImport("user32.dll")] private static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll", EntryPoint = "GetWindowLongW")] private static extern int GetWindowLong(nint window, int index);
}

/// <summary>Which virtual desktop a window is on.</summary>
sealed class Desktops
{
    private readonly IVirtualDesktopManager manager =
        (IVirtualDesktopManager)Activator.CreateInstance(Type.GetTypeFromCLSID(new("aa509086-5ca9-4c25-8f95-589d3c07b48a"))!)!;
    public static Desktops Create() => new();
    public bool IsHere(int window) => manager.IsWindowOnCurrentVirtualDesktop(window, out var here) == 0 && here;
    public Guid IdOf(int window) => manager.GetWindowDesktopId(window, out var id) == 0 ? id : Guid.Empty;
    public static int Count()
    {
        using var key = Microsoft.Win32.Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Explorer\VirtualDesktops");
        return key?.GetValue("VirtualDesktopIDs") is byte[] ids ? ids.Length / 16 : 0;
    }

    [ComImport, Guid("a5cd92ff-29be-454c-8d04-d82879fb3f1b"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IVirtualDesktopManager
    {
        [PreserveSig] int IsWindowOnCurrentVirtualDesktop(nint window, [MarshalAs(UnmanagedType.Bool)] out bool here);
        [PreserveSig] int GetWindowDesktopId(nint window, out Guid desktop);
        [PreserveSig] int MoveWindowToDesktop(nint window, in Guid desktop);
    }
}

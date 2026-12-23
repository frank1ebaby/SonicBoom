// Sonic Boom for Windows: a tiny window that speaks whatever is typed into it, for computer-use
// agents and people. `boom` (src/boom) sends text to the same window over a private socket.
//
//   SonicBoom.exe                     open the window, or bring the open one forward
//   SonicBoom.exe --background        open it without taking the keyboard (what `boom` does)
//   SonicBoom.exe --add-to-path DIR | --remove-from-path DIR    used by the installer only

using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Windows;

namespace SonicBoom;

public static partial class Program
{
    [STAThread]
    public static int Main(string[] args)
    {
        if (args is ["--add-to-path", var add]) return UserPath.Add(add) ? 0 : 1;
        if (args is ["--remove-from-path", var remove]) return UserPath.Remove(remove) ? 0 : 1;

        var background = args.Contains("--background");
        var home = SonicBoomHome.Current();
        // One window per home folder, so tests never collide with the real app.
        var id = Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(home.Root.ToLowerInvariant())))[..16];
        using var only = new Mutex(initiallyOwned: true, $@"Local\SonicBoom-{id}", out var first);
        if (!first)
        {
            if (!background) ShowRunningCopy();
            return 0;
        }

        var app = new Application { ThemeMode = ThemeMode.System };
        var log = new AppLog(home);
        app.DispatcherUnhandledException += (_, e) => log.Write($"unhandled: {e.Exception}");
        AppDomain.CurrentDomain.UnhandledException += (_, e) => log.Write($"fatal: {e.ExceptionObject}");
        log.Write($"start {BoomCli.Version} on Windows {Environment.OSVersion.Version} ({RuntimeInformation.OSArchitecture}, app {RuntimeInformation.ProcessArchitecture})");
        var model = new AppModel(home, log);
        var window = new MainWindow(model) { ShowActivated = !background };
        app.Exit += (_, _) => model.Shutdown();
        return app.Run(window);
    }

    private static void ShowRunningCopy()
    {
        using var me = Process.GetCurrentProcess();
        foreach (var other in Process.GetProcessesByName(me.ProcessName))
        {
            using (other)
            {
                if (other.Id == me.Id || other.SessionId != me.SessionId || other.MainWindowHandle == 0) continue;
                if (IsIconic(other.MainWindowHandle)) ShowWindow(other.MainWindowHandle, 9 /* SW_RESTORE */);
                SetForegroundWindow(other.MainWindowHandle);
                return;
            }
        }
    }

    [LibraryImport("user32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static partial bool IsIconic(nint window);
    [LibraryImport("user32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static partial bool ShowWindow(nint window, int command);
    [LibraryImport("user32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static partial bool SetForegroundWindow(nint window);
}

/// <summary>~/.sonic-boom/logs/app.log: starts, installed voices and errors. Never the spoken text.</summary>
public sealed class AppLog(SonicBoomHome home)
{
    private readonly Lock gate = new();
    public void Write(string line)
    {
        lock (gate)
        {
            try
            {
                var path = System.IO.Path.Combine(home.Root, "logs", "app.log");
                SonicBoomHome.EnsurePrivateFolder(home.Root);
                SonicBoomHome.EnsurePrivateFolder(System.IO.Path.GetDirectoryName(path)!);
                if (System.IO.File.Exists(path) && new System.IO.FileInfo(path).Length > 1_000_000) System.IO.File.Move(path, path + ".1", true);
                System.IO.File.AppendAllText(path, $"{DateTime.Now:yyyy-MM-dd HH:mm:ss} {line}{Environment.NewLine}");
            }
            catch (Exception error) when (error is System.IO.IOException or UnauthorizedAccessException) { }
        }
    }
}

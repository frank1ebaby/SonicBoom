// Sonic Boom for Windows: a tiny window that speaks whatever is typed into it, for computer-use
// agents and people. `boom` (src/boom) sends text to the same window over a private socket.
//
//   SonicBoom.exe                     open the window, or bring the open one forward
//   SonicBoom.exe --background        open it without taking the keyboard (what `boom` does)
//   SonicBoom.exe --add-to-path DIR | --keep-on-path DIR | --remove-from-path DIR
//                                     used by the installer only; "keep" is for updates, and does
//                                     nothing if boom was removed in Settings

using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Windows;

namespace SonicBoom;

public static class Program
{
    [STAThread]
    public static int Main(string[] args)
    {
        if (args is ["--add-to-path", var add])
        {
            var store = new SettingsStore(SonicBoomHome.Current().SettingsPath);
            store.Update(store.Settings with { BoomRemoved = false });
            return UserPath.Add(add) ? 0 : 1;
        }
        if (args is ["--keep-on-path", var keep])
            return new SettingsStore(SonicBoomHome.Current().SettingsPath).Settings.BoomRemoved || UserPath.Add(keep) ? 0 : 1;
        if (args is ["--remove-from-path", var remove]) return UserPath.Remove(remove) ? 0 : 1;

        var background = args.Contains("--background");
        var home = SonicBoomHome.Current();
        // One window per home folder, so tests never collide with the real app.
        var id = HomeId(home.Root);
        using var only = new Mutex(initiallyOwned: true, $@"Local\SonicBoom-{id}", out var first);
        if (!first)
        {
            if (!background) ShowRunningCopy();
            return 0;
        }

        var app = new Application();
        var log = new AppLog(home);
        Theme.Start(app);
        app.DispatcherUnhandledException += (_, e) => log.Write($"unhandled: {e.Exception}");
        AppDomain.CurrentDomain.UnhandledException += (_, e) => log.Write($"fatal: {e.ExceptionObject}");
        log.Write($"start {BoomCli.Version} on Windows {Environment.OSVersion.Version} ({RuntimeInformation.OSArchitecture}, app {RuntimeInformation.ProcessArchitecture})");
        var model = new AppModel(home, log);
        var window = new MainWindow(model) { ShowActivated = !background };
        app.Exit += (_, _) => model.Shutdown();
        return app.Run(window);
    }

    private static string HomeId(string folder)
    {
        using var hash = SHA256.Create();
        return BitConverter.ToString(hash.ComputeHash(Encoding.UTF8.GetBytes(folder.ToLowerInvariant())), 0, 8).Replace("-", "");
    }

    private static void ShowRunningCopy()
    {
        using var me = Process.GetCurrentProcess();
        foreach (var other in Process.GetProcessesByName(me.ProcessName))
        {
            using (other)
            {
                if (other.Id == me.Id || other.SessionId != me.SessionId || other.MainWindowHandle == IntPtr.Zero) continue;
                if (IsIconic(other.MainWindowHandle)) ShowWindow(other.MainWindowHandle, 9 /* SW_RESTORE */);
                SetForegroundWindow(other.MainWindowHandle);
                return;
            }
        }
    }

    [DllImport("user32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static extern bool IsIconic(nint window);
    [DllImport("user32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static extern bool ShowWindow(nint window, int command);
    [DllImport("user32.dll")] [return: MarshalAs(UnmanagedType.Bool)] private static extern bool SetForegroundWindow(nint window);
}

/// <summary>~/.sonic-boom/logs/app.log: starts, installed voices and errors. Never the spoken text.</summary>
public sealed class AppLog(SonicBoomHome home)
{
    private readonly object gate = new();
    public void Write(string line)
    {
        lock (gate)
        {
            try
            {
                var path = Path.Combine(home.Root, "logs", "app.log");
                SonicBoomHome.EnsurePrivateFolder(home.Root);
                SonicBoomHome.EnsurePrivateFolder(Path.GetDirectoryName(path)!);
                if (File.Exists(path) && new FileInfo(path).Length > 1_000_000) Files.MoveOver(path, path + ".1");
                File.AppendAllText(path, $"{DateTime.Now:yyyy-MM-dd HH:mm:ss} {line}{Environment.NewLine}");
            }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
        }
    }
}

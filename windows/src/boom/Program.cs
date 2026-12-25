// `boom` on Windows: hands its text to the Sonic Boom window. The rules are in BoomCli.cs.

using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;

namespace SonicBoom.Command;

internal static class Program
{
    private static int Main(string[] args)
    {
        // Text is UTF-8 whether it goes to a terminal or to another program. A terminal's own code page
        // is put back afterwards: it would otherwise stay changed for whatever runs next.
        var before = GetConsoleOutputCP();
        try
        {
            if (!Console.IsOutputRedirected || !Console.IsErrorRedirected) Console.OutputEncoding = new UTF8Encoding(false);
            // Typed lines arrive as Unicode, so any language can be typed in interactive use.
            if (!Console.IsInputRedirected) Console.InputEncoding = Encoding.Unicode;
        }
        catch (IOException) { } // no console at all
        using var output = Console.IsOutputRedirected ? Utf8(Console.OpenStandardOutput()) : Console.Out;
        using var errors = Console.IsErrorRedirected ? Utf8(Console.OpenStandardError()) : Console.Error;
        try
        {
            return BoomCli.RunAsync(args, SonicBoomHome.Current(), LaunchApp, Console.IsInputRedirected, ReadAll,
                                    Console.In, output, errors, AppDomain.CurrentDomain.BaseDirectory).GetAwaiter().GetResult();
        }
        finally
        {
            if (before != 0) SetConsoleOutputCP(before);
        }
    }

    private static TextWriter Utf8(Stream stream) => new StreamWriter(stream, new UTF8Encoding(false)) { AutoFlush = true };

    private static string ReadAll()
    {
        using var input = Console.OpenStandardInput();
        using var data = new MemoryStream();
        input.CopyTo(data);
        return BoomCli.DecodeInput(data.ToArray(), (int)GetConsoleCP());
    }

    // Opens the window without taking the keyboard. Through the shell, so the app doesn't inherit (and
    // hold open) the pipes of whatever is running boom, which would leave an agent's hook waiting.
    private static void LaunchApp()
    {
        var app = Path.GetFullPath(Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "..", "app", "SonicBoom.exe"));
        if (!File.Exists(app)) return;
        try
        {
            Process.Start(new ProcessStartInfo(app, "--background") { UseShellExecute = true, WorkingDirectory = Path.GetDirectoryName(app)! })?.Dispose();
        }
        catch (System.ComponentModel.Win32Exception) { }
    }

    [DllImport("kernel32.dll")] private static extern uint GetConsoleOutputCP();
    [DllImport("kernel32.dll")] private static extern bool SetConsoleOutputCP(uint codePage);
    [DllImport("kernel32.dll")] private static extern uint GetConsoleCP();
}

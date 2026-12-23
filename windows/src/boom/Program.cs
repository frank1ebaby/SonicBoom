// `boom` on Windows: hands its text to the Sonic Boom window. The rules are in BoomCli.cs.

using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;
using SonicBoom;

// Text is UTF-8 whether it goes to a terminal or to another program. A terminal's own code page is
// put back afterwards: it would otherwise stay changed for whatever runs next.
var before = OperatingSystem.IsWindows() ? Native.GetConsoleOutputCP() : 0;
try { Console.OutputEncoding = new UTF8Encoding(false); } catch (IOException) { }
try
{
    return await BoomCli.RunAsync(args, SonicBoomHome.Current(), LaunchApp, Console.IsInputRedirected, ReadAll,
                                  Console.In, Console.Out, Console.Error);
}
finally
{
    if (before != 0) Native.SetConsoleOutputCP(before);
}

static string ReadAll()
{
    using var input = Console.OpenStandardInput();
    using var data = new MemoryStream();
    input.CopyTo(data);
    return BoomCli.DecodeInput(data.ToArray(), OperatingSystem.IsWindows() ? (int)Native.GetConsoleCP() : 65001);
}

// Opens the window without taking the keyboard. Through the shell, so the app doesn't inherit (and
// hold open) the pipes of whatever is running boom, which would leave an agent's hook waiting.
static void LaunchApp()
{
    var app = Path.Combine(AppContext.BaseDirectory, "SonicBoom.exe");
    if (!File.Exists(app)) return;
    try
    {
        Process.Start(new ProcessStartInfo(app, "--background") { UseShellExecute = true, WorkingDirectory = AppContext.BaseDirectory })?.Dispose();
    }
    catch (System.ComponentModel.Win32Exception) { }
}

static partial class Native
{
    [DllImport("kernel32.dll")] public static extern uint GetConsoleOutputCP();
    [DllImport("kernel32.dll")] public static extern bool SetConsoleOutputCP(uint codePage);
    [DllImport("kernel32.dll")] public static extern uint GetConsoleCP();
}

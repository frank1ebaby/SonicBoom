// Tests of the installed app on a real Windows desktop: typing like an agent, the built-in voices,
// Compact and Pin across desktops, saved keys, and boom from each Windows shell.
//
//   AppTests.exe <install folder> <output folder>
//
// Uses its own Sonic Boom home folder and saved-key item. Audio is written to .wav files, since test
// machines have no speakers. Nothing is sent to a cloud service.

using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Windows.Automation;

var install = Path.GetFullPath(args[0]);
var output = Path.GetFullPath(args[1]);
Directory.CreateDirectory(output);
Console.OutputEncoding = Encoding.UTF8;
int failures = 0, checks = 0;
var onGitHub = Environment.GetEnvironmentVariable("GITHUB_ACTIONS") == "true";

void Check(bool ok, string name, string detail = "")
{
    checks++;
    Console.WriteLine($"{(ok ? "  ok  " : "  FAIL")} {name}{(ok || detail == "" ? "" : $" ({detail})")}");
    if (ok) return;
    failures++;
    if (onGitHub) Console.WriteLine($"::error title=UI test::{name} {detail.ReplaceLineEndings(" ")}");
}
void Note(string text)
{
    Console.WriteLine($"  note {text}");
    if (onGitHub) Console.WriteLine($"::notice title=UI test::{text.ReplaceLineEndings(" ")}");
}
bool Until(Func<bool> done, double seconds = 10)
{
    for (var end = Environment.TickCount64 + seconds * 1000; Environment.TickCount64 < end; Thread.Sleep(50))
    {
        try { if (done()) return true; } catch (ElementNotAvailableException) { }
    }
    return false;
}

var app = Path.Combine(install, "app", "SonicBoom.exe");
var bin = Path.Combine(install, "bin");
var home = Directory.CreateTempSubdirectory("sonic-boom-ui-").FullName;
var audio = Directory.CreateDirectory(Path.Combine(output, "audio")).FullName;
var env = new Dictionary<string, string?>
{
    ["SONIC_BOOM_HOME"] = home, ["SONIC_BOOM_TEST_AUDIO"] = audio, ["DEEPSEEK_API_KEY"] = null,
    ["Path"] = bin + ";" + Environment.GetEnvironmentVariable("Path"),
};
Process? running = null;
AutomationElement window = AutomationElement.RootElement;

Process Launch(string file, string[] arguments, bool capture, Dictionary<string, string?>? variables = null)
{
    var start = new ProcessStartInfo(file) { UseShellExecute = false, RedirectStandardOutput = capture, RedirectStandardError = capture, RedirectStandardInput = capture };
    if (capture) start.StandardOutputEncoding = start.StandardErrorEncoding = new UTF8Encoding(false);
    if (capture) start.StandardInputEncoding = new UTF8Encoding(false);
    foreach (var argument in arguments) start.ArgumentList.Add(argument);
    foreach (var (name, value) in variables ?? env) start.Environment[name] = value;
    return Process.Start(start)!;
}
(int Code, string Out, double Seconds) Run(string file, string[] arguments, string? stdin = null, Dictionary<string, string?>? variables = null)
{
    var clock = Stopwatch.StartNew();
    using var process = Launch(file, arguments, true, variables);
    var (o, e) = (process.StandardOutput.ReadToEndAsync(), process.StandardError.ReadToEndAsync());
    if (stdin is not null) process.StandardInput.Write(stdin);
    process.StandardInput.Close();
    // Waits for the pipes to close too: an agent's hook does.
    var done = Task.WaitAll([o, e], 40_000) && process.WaitForExit(1000);
    if (!done) { try { process.Kill(); } catch (InvalidOperationException) { } return (-1, "timed out", clock.Elapsed.TotalSeconds); }
    return (process.ExitCode, o.Result + e.Result, clock.Elapsed.TotalSeconds);
}
AutomationElement? Find(string id) => window.FindFirst(TreeScope.Descendants, new PropertyCondition(AutomationElement.AutomationIdProperty, id));
/// <summary>Looks again for up to 5 seconds: right after a change, Windows' list of controls can lag behind the screen.</summary>
AutomationElement Need(string id)
{
    AutomationElement? found = null;
    return Until(() => (found = Find(id)) is not null, 5) ? found! : throw new InvalidOperationException($"no control {id}");
}
void Click(string id) => ((InvokePattern)Need(id).GetCurrentPattern(InvokePattern.Pattern)).Invoke();
string BoxText() => ((ValuePattern)Need("TextToSpeak").GetCurrentPattern(ValuePattern.Pattern)).Current.Value;
string Status() => Need("Status").Current.Name;
string[] Recent() => Find("Recent")?.FindAll(TreeScope.Children, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.ListItem))
    .Cast<AutomationElement>().Select(i => i.Current.Name).ToArray() ?? [];
bool Heard(string text, string how = "spoken") => Until(() => Recent().FirstOrDefault()?.StartsWith($"{text}, {how}") == true, 20);
void Start(params string[] arguments)
{
    running = Launch(app, arguments, false);
    var id = running.Id;
    if (!Until(() =>
        {
            var found = AutomationElement.RootElement.FindFirst(TreeScope.Children, new AndCondition(
                new PropertyCondition(AutomationElement.ProcessIdProperty, id), new PropertyCondition(AutomationElement.NameProperty, "Sonic Boom")));
            if (found is null) return false;
            window = found;
            return Status() == "Status: Engine Ready.";
        }, 40)) throw new InvalidOperationException("the window didn't get ready");
}
void Quit()
{
    if (running is null) return;
    running.CloseMainWindow();
    if (!running.WaitForExit(5000)) running.Kill();
    running = null;
}
void Focus()
{
    // Test machines may keep other windows in front; a click on the box is what an agent does anyway.
    var box = Need("TextToSpeak").Current.BoundingRectangle;
    Input.Click((int)(box.X + box.Width / 2), (int)(box.Y + box.Height - 12));
    Thread.Sleep(150);
}
/// <summary>
/// Puts away what a fresh Windows opens over the desktop by itself (Start, Search, a WSL update prompt),
/// until Sonic Boom has stayed in front for 3 seconds. Only ever Esc and minimize: nothing is accepted.
/// </summary>
void ClearDesktop()
{
    var (calm, guard) = (0, Input.Guard);
    Input.Guard = () => { }; // Esc is for the other window
    for (var i = 0; i < 60 && calm < 6; i++, Thread.Sleep(500))
    {
        if (Input.FrontProcess() == running!.Id) { calm++; continue; }
        calm = 0;
        Note("putting away: " + Input.State());
        Input.Press(0x1B);
        if (Input.FrontProcess() != running.Id) Input.MinimizeFront();
        Thread.Sleep(300);
        ((WindowPattern)window.GetCurrentPattern(WindowPattern.Pattern)).SetWindowVisualState(WindowVisualState.Normal);
        window.SetFocus();
    }
    Input.Guard = guard;
    if (Input.FrontProcess() != running!.Id) throw new InvalidOperationException("can't get to the front: " + Input.State());
}
/// <summary>How different the lightest and darkest spots of an area on screen are, 0 to 255.</summary>
int Contrast(System.Windows.Rect area)
{
    using var picture = new Bitmap((int)area.Width, (int)area.Height);
    using (var graphics = Graphics.FromImage(picture)) graphics.CopyFromScreen((int)area.X, (int)area.Y, 0, 0, picture.Size);
    var light = from x in Enumerable.Range(0, picture.Width) from y in Enumerable.Range(0, picture.Height) select (int)(picture.GetPixel(x, y).GetBrightness() * 255);
    return light.Max() - light.Min();
}
void Shot(string name)
{
    Thread.Sleep(400);
    var area = System.Windows.Forms.Screen.PrimaryScreen!.Bounds;
    using var picture = new Bitmap(area.Width, area.Height);
    using (var graphics = Graphics.FromImage(picture)) graphics.CopyFromScreen(area.Location, Point.Empty, area.Size);
    picture.Save(Path.Combine(output, name + ".png"));
    if (!onGitHub) return;
    // A small copy in the log too, for reviewers who can read logs but not download artifacts.
    var scale = Math.Min(1, 1100.0 / area.Width);
    using var small = new Bitmap(picture, (int)(area.Width * scale), (int)(area.Height * scale));
    using var bytes = new MemoryStream();
    small.Save(bytes, System.Drawing.Imaging.ImageFormat.Jpeg);
    Console.WriteLine($"::group::screenshot {name}");
    foreach (var line in Convert.ToBase64String(bytes.ToArray()).Chunk(2000)) Console.WriteLine($"shot:{name}:{new string(line)}");
    Console.WriteLine("::endgroup::");
}
int Loudest()
{
    var file = new DirectoryInfo(audio).GetFiles("*.wav").OrderByDescending(f => f.LastWriteTimeUtc).FirstOrDefault();
    if (file is null) return -1;
    var data = File.ReadAllBytes(file.FullName);
    var loudest = 0;
    for (var i = 44; i + 1 < data.Length; i += 2) loudest = Math.Max(loudest, Math.Abs((int)BitConverter.ToInt16(data, i)));
    return loudest;
}

try
{
    Console.WriteLine($"• The window ({Environment.OSVersion.Version}, {RuntimeInformation.OSArchitecture})");
    var clock = Stopwatch.StartNew();
    Start();
    Note($"window ready after {clock.Elapsed.TotalSeconds:0.0} s on {RuntimeInformation.OSDescription} {RuntimeInformation.OSArchitecture}");
    Note("voices: " + File.ReadLines(Path.Combine(home, "logs", "app.log")).Last(l => l.Contains("voices:")).Split("voices:")[1]);
    if (onGitHub)
    {
        ClearDesktop();
        Input.Guard = () =>
        {
            if (Input.FrontProcess() == running!.Id) return;
            ClearDesktop();
            Focus();
        };
    }
    Shot("1-full");
    Note("in front: " + Input.State());
    Check(Need("TextToSpeak").Current.Name == "Text to speak", "the text box has its name");
    Check(Find("Speak")!.Current is { Name: "Speak", IsEnabled: false }, "Speak waits for text");

    Console.WriteLine("• Typing like an agent");
    Focus();
    Input.Type("Hello from the keyboard");
    Check(Until(() => BoxText() == "Hello from the keyboard"), "typed text arrives", $"box '{BoxText()}', {Input.State()}");
    Shot("2-typed");
    Input.Press(0x0D);
    Check(Heard("Hello from the keyboard"), "Enter speaks it with a Windows voice", string.Join(" | ", Recent()) + Status());
    Check(BoxText() == "" && Loudest() > 500, "the box is cleared, and there is real sound", $"box '{BoxText()}', loudest {Loudest()}");
    Input.Type("Line break as a character\n");
    Check(Heard("Line break as a character"), "a typed line-break character counts as Enter", string.Join(" | ", Recent()) + BoxText());
    Input.Type("one");
    Input.Press(0x0D, shift: true);
    Input.Type("two");
    Check(Until(() => BoxText().ReplaceLineEndings("\n") == "one\ntwo"), "Shift+Enter adds a line", BoxText());
    ((ValuePattern)Need("TextToSpeak").GetCurrentPattern(ValuePattern.Pattern)).SetValue("Set through accessibility 你好");
    Check(Until(() => Need("Speak").Current.IsEnabled), "text set through accessibility is noticed");
    Click("Speak");
    Check(Heard("Set through accessibility 你好"), "Speak button", string.Join(" | ", Recent()));

    Console.WriteLine("• boom from each shell");
    var boom = Path.Combine(bin, "boom.exe");
    var hello = Run(boom, ["Hello", "from boom"]);
    Check(hello.Code == 0 && Heard("Hello from boom"), "boom.exe", hello.Out);
    Note($"boom took {Run(boom, ["--status"]).Seconds:0.00} s");
    var cmd = Run("cmd.exe", ["/d", "/c", "boom from-cmd"]);
    Check(cmd.Code == 0 && Heard("from-cmd"), "Command Prompt", cmd.Out);
    var powershell = Run("powershell.exe", ["-NoProfile", "-Command", "boom 'From PowerShell, with 50% & \"quotes\"'"]);
    Check(powershell.Code == 0 && Until(() => Recent().FirstOrDefault()?.StartsWith("From PowerShell, with 50% &") == true), "Windows PowerShell", powershell.Out + string.Join(" | ", Recent()));
    var pwsh = Run("powershell.exe", ["-NoProfile", "-Command", "'piped text' | boom"]);
    Check(pwsh.Code == 0 && Heard("piped text"), "piped from PowerShell", pwsh.Out);
    var bash = new[] { @"C:\Program Files\Git\bin\bash.exe" }.FirstOrDefault(File.Exists);
    if (bash is null) Note("Git Bash isn't installed here");
    else
    {
        var git = Run(bash, ["-c", "command -v boom; boom '/done, 你好 from Git Bash'"]);
        Check(git.Code == 0 && Until(() => Recent().FirstOrDefault()?.StartsWith("/done, 你好 from Git Bash") == true), "Git Bash", git.Out + string.Join(" | ", Recent()));
        var piped = Run(bash, ["-c", "echo '你好，世界 one' | BOOM_TTS=say boom"]);
        Check(piped.Code == 0 && Until(() => Recent().FirstOrDefault()?.StartsWith("你好，世界 one") == true), "Chinese piped from Git Bash", piped.Out + string.Join(" | ", Recent()));
    }
    var status = Run(boom, ["--status"]);
    Check(status.Out.Contains("engine: say") && status.Out.Contains("deepseek key: not set"), "boom --status", status.Out);
    var noKey = Run(boom, ["--tts", "deepseek", "No key yet"]);
    Check(noKey.Code == 0 && Heard("No key yet", "spoken (Windows built-in voice)"), "without a key the built-in voice reads it", string.Join(" | ", Recent()));
    Run(boom, ["--mute"]);
    Check(Run(boom, ["quiet"]).Code == 3 && Until(() => Status() == "Status: Muted. Unmute to speak."), "muted: exit code 3", Status());
    Run(boom, ["--unmute"]);
    Run(boom, [string.Concat(Enumerable.Repeat("a long message to interrupt, ", 20))]);
    Check(Until(() => Need("Stop").Current.IsEnabled), "Stop speaking is available while speaking");
    Run(boom, ["--stop"]);
    Check(Until(() => Recent().FirstOrDefault()?.Contains("interrupted") == true && Status() == "Status: Engine Ready."), "boom --stop", string.Join(" | ", Recent()));
    Run(boom, ["--tts", "say", "全部是中文。"]);
    Until(() => Recent().FirstOrDefault()?.StartsWith("全部是中文。, speaking") == false, 20);
    Note("Chinese text: " + Recent().FirstOrDefault());
    Input.Guard(); // nothing may cover the window while its colors are measured
    Shot("3-recent");
    var newest = Find("Recent")!.FindFirst(TreeScope.Children, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.ListItem)).Current.BoundingRectangle;
    var contrast = Contrast(new(newest.X + 9, newest.Y + 6, 70, 20)); // the start of the message
    Check(contrast > 150, "messages in Recent are easy to read", $"contrast {contrast}");

    Console.WriteLine("• Menus and check boxes");
    AutomationElement? Option(string menu, string name)
    {
        ((ExpandCollapsePattern)Need(menu).GetCurrentPattern(ExpandCollapsePattern.Pattern)).Expand();
        AutomationElement? option = null;
        Until(() => (option = Need(menu).FindFirst(TreeScope.Descendants, new AndCondition(
            new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.ListItem), new PropertyCondition(AutomationElement.NameProperty, name)))) is not null, 5);
        return option;
    }
    var deepSeek = Option("Engine", "DeepSeek");
    Check(deepSeek is not null, "the engine menu opens");
    Shot("7-menu");
    ((SelectionItemPattern)deepSeek!.GetCurrentPattern(SelectionItemPattern.Pattern)).Select();
    ((ExpandCollapsePattern)Need("Engine").GetCurrentPattern(ExpandCollapsePattern.Pattern)).Collapse();
    Check(Until(() => Run(boom, ["--status"]).Out.Contains("engine: deepseek") && Find("CloudVoice") is not null), "choosing DeepSeek switches to it");
    Check(Option("CloudVoice", "Tide") is { } tide && Pick(tide) && Until(() => Run(boom, ["--status"]).Out.Contains("Tide (tide)")), "choosing a voice", Run(boom, ["--status"]).Out);
    bool Pick(AutomationElement option) { ((SelectionItemPattern)option.GetCurrentPattern(SelectionItemPattern.Pattern)).Select(); return true; }
    ((ExpandCollapsePattern)Need("CloudVoice").GetCurrentPattern(ExpandCollapsePattern.Pattern)).Collapse();
    ((TogglePattern)Need("Mute").GetCurrentPattern(TogglePattern.Pattern)).Toggle();
    Check(Until(() => Run(boom, ["--status"]).Out.Contains("muted:  yes")), "Mute check box");
    Shot("8-deepseek-muted");
    ((TogglePattern)Need("Mute").GetCurrentPattern(TogglePattern.Pattern)).Toggle();
    Pick(Option("Engine", "Windows built-in voice")!);
    ((ExpandCollapsePattern)Need("Engine").GetCurrentPattern(ExpandCollapsePattern.Pattern)).Collapse();
    Check(Until(() => Run(boom, ["--status"]).Out.Contains("engine: say")), "and back to the Windows voice");

    Console.WriteLine("• Saved keys");
    Click("Settings");
    AutomationElement? key = null;
    Until(() => (key = AutomationElement.RootElement.FindFirst(TreeScope.Descendants, new AndCondition(
        new PropertyCondition(AutomationElement.ProcessIdProperty, running!.Id), new PropertyCondition(AutomationElement.AutomationIdProperty, "DeepSeekKey")))) is not null);
    ((ValuePattern)key!.GetCurrentPattern(ValuePattern.Pattern)).SetValue("not-a-real-key-1234");
    key.SetFocus();
    Input.Press(0x0D);
    Check(Until(() => Run(boom, ["--status"]).Out.Contains("deepseek key: saved in Settings")), "a key is saved", Run(boom, ["--status"]).Out);
    Shot("4-settings");
    Check(!Directory.GetFiles(home, "*", SearchOption.AllDirectories).Where(f => !f.EndsWith("boom.sock"))
        .Any(f => { using var s = new FileStream(f, FileMode.Open, FileAccess.Read, FileShare.ReadWrite); return new StreamReader(s).ReadToEnd().Contains("not-a-real-key"); }), "the key is in no file");
    Input.Press(0x73, alt: true); // Alt+F4 closes Settings

    Console.WriteLine("• Compact and Pin");
    Click("CompactAndPin");
    Check(Until(() => Find("Expand") is not null && window.Current.BoundingRectangle.Height < 320), "shrinks to the text box", window.Current.BoundingRectangle.ToString());
    var handle = window.Current.NativeWindowHandle;
    Check(Input.IsTopmost(handle), "stays above other windows");
    using (var notepad = Launch("notepad.exe", [], false))
    {
        Thread.Sleep(2500);
        Shot("5-compact");
        Focus();
        Input.Type("Typed while pinned");
        Check(Until(() => BoxText() == "Typed while pinned"), "typing arrives while pinned", $"box '{BoxText()}', {Input.State()}");
        Input.Press(0x0D);
        Check(Until(() => BoxText() == "" && Need("Status").Current.Name.StartsWith("Status: Speaking")), "Enter speaks while pinned", $"box '{BoxText()}', {Status()}");
        Check(Run(boom, ["--status"]).Out.Contains("compact: yes"), "boom --status says it's pinned");
        foreach (var p in Process.GetProcessesByName("notepad")) using (p) { try { p.Kill(); } catch (Exception) { } }
    }
    var desktops = Desktops.Create();
    var before = desktops.IdOf(handle);
    Input.Press('D', control: true, windows: true); // a new desktop, and switch to it
    Thread.Sleep(1500);
    if (Until(() => desktops.IsHere(handle) && desktops.IdOf(handle) != before, 6)) Check(true, "follows to a new desktop");
    else if (Desktops.Count() < 2) Note("this machine didn't open a second desktop, so following is untested here");
    else Check(false, "follows to a new desktop", $"{before} → {desktops.IdOf(handle)}, here {desktops.IsHere(handle)}");
    Shot("6-second-desktop");
    Input.Press(0x73, control: true, windows: true); // close it again
    Thread.Sleep(1000);
    Quit();
    Start();
    Check(Until(() => Find("Expand") is not null) && window.Current.BoundingRectangle.Height < 320, "reopens compact", window.Current.BoundingRectangle.ToString());
    Click("Expand");
    Check(Until(() => Find("Recent") is not null || Find("Engine") is not null) && Until(() => window.Current.BoundingRectangle.Height > 450)
          && !Input.IsTopmost(window.Current.NativeWindowHandle), "Expand brings the full window back", window.Current.BoundingRectangle.ToString());
    using (var second = Launch(app, [], false)) Check(second.WaitForExit(10_000), "opening it twice keeps one window");

    Console.WriteLine("• boom opens the app by itself");
    Quit();
    var real = new Dictionary<string, string?> { ["SONIC_BOOM_HOME"] = null, ["DEEPSEEK_API_KEY"] = null };
    var cold = Run(boom, ["Opened by boom"], variables: real);
    Check(cold.Code == 0 && cold.Seconds < 20, "boom opens a closed app, and returns", $"{cold.Code} {cold.Out} {cold.Seconds:0.0} s");
    Note($"boom with the app closed took {cold.Seconds:0.0} s");
    Check(Process.GetProcessesByName("SonicBoom").Length == 1, "one app is running");
    var profile = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".sonic-boom");
    var speech = Path.Combine(profile, "logs", "speech.log");
    Until(() => File.Exists(speech), 10);
    Note("with the real sound output: " + (File.Exists(speech) ? File.ReadLines(speech).Last() : "nothing logged"));
    var access = Run("icacls.exe", [profile]).Out;
    Check(!access.Contains("Everyone") && !access.Contains("BUILTIN\\Users") && !access.Contains("(I)"), "the settings folder is private", access);
}
catch (Exception error)
{
    Check(false, "the tests ran to the end", error.ToString());
    try { Shot("error"); } catch (Exception) { }
}
finally
{
    foreach (var log in Directory.GetFiles(home, "*.log", SearchOption.AllDirectories))
    {
        try { File.Copy(log, Path.Combine(output, Path.GetFileName(log)), true); } catch (IOException) { }
    }
    var crashes = File.Exists(Path.Combine(output, "app.log")) ? File.ReadLines(Path.Combine(output, "app.log")).Where(l => l.Contains("unhandled") || l.Contains("fatal")).ToArray() : [];
    Check(crashes.Length == 0, "no unexpected errors in the app", string.Join(" ", crashes));
    foreach (var left in Process.GetProcessesByName("SonicBoom")) using (left) { left.CloseMainWindow(); if (!left.WaitForExit(3000)) left.Kill(); }
    Run("cmdkey.exe", [$"/delete:Sonic Boom ({home})"]);
}
Console.WriteLine(failures == 0 ? $"All {checks} checks passed." : $"{failures} of {checks} checks FAILED.");
return failures == 0 ? 0 : 1;

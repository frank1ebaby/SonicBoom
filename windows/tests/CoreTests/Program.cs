// Silent tests for the shared core, ported from tests/EngineTests.swift: text cleaning, the DeepSeek
// engine against a local mock server, the speech controller, settings, the boom ↔ app socket and the
// command's options. Nothing reaches a real service or the speakers.
//
// Run: dotnet run --project windows/tests/CoreTests

using System.Collections.Concurrent;
using System.Net;
using System.Net.WebSockets;
using System.Text;
using SonicBoom;

var failures = 0;
var checks = 0;
void Check(bool ok, string message)
{
    checks++;
    if (ok) return;
    failures++;
    Console.WriteLine($"  FAIL {message}");
}
void Section(string name) => Console.WriteLine($"• {name}");
void Same(string input, string expected, string name)
{
    var got = TextCleaner.Clean(input);
    Check(got == expected, $"{name} (got \"{got}\")");
}

Console.OutputEncoding = Encoding.UTF8;
var temp = Directory.CreateDirectory(Path.Combine(Path.GetTempPath(), "boom-" + Path.GetRandomFileName())).FullName;

Section("Text cleaner");
Same("## Title\n\n**Bold** and _it_ `code`", "Title Bold and it code", "markdown removed");
Same("See [the docs](https://x.io/a) now", "See the docs now", "link text kept");
Same("Go to https://example.com/x?y=1 please", "Go to link please", "bare URL");
Same("Before\n```swift\nlet x = 1\n```\nAfter", "Before After", "code block dropped");
Same("- one\n- two\n1. three", "one two three", "lists");
Same("- one\r\n- two\r\n# three\r\n---\r\nfour", "one two three four", "Windows line endings");
Same("Done 🚀✅", "Done", "emoji");
Same("| a | b |\n|---|---|\n| 1 | 2 |", "a b 1 2", "tables");
Same("你好，**世界**", "你好，世界", "Chinese kept");
Same("   \n ``` x ``` ", "", "nothing left");
Same("Done 🚀✅ great 👍🏽 team 👨‍👩‍👧 flag 🇨🇳", "Done great team flag", "skin tones, families, flags in one piece");
Same("Love it ❤️ and 1️⃣ first, ⭐ star, ⏰ alarm", "Love it and first, star, alarm", "text-style emoji, keycaps");
Same("Done 🚀, next", "Done, next", "no space left before a comma");
Same("还有😀表情。", "还有表情。", "no gap inside Chinese");
Same("Plain 1, # and © stay", "Plain 1, # and © stay", "digits, # and © are not emoji");
Same("🎉🎉🎉", "", "emoji only");
Same("Edit my_file_name.py and run snake_case_function()", "Edit my file name.py and run snake case function", "snake_case read as words");
Same("Path: ~/projects/app and ~~strike~~ ~tilde~", "Path: ~/projects/app and strike tilde", "~ kept in paths");
Same("__bold__ and _italic_ stay emphasis", "bold and italic stay emphasis", "underscore emphasis removed");
Same("C++ and C# and node.js and .NET", "C++ and C# and node.js and .NET", "language names kept");
Same("Use <br> or <details><summary>More</summary></details>", "Use or More", "HTML tags");
Same("A List<String> and Vec<u8>", "A List<String> and Vec<u8>", "generic types are not tags");
Same("<!-- hidden\nnote --> visible", "visible", "HTML comments");
Same("AT&amp;T &lt;tag&gt; &quot;hi&quot; &#39;x&#39; &#x4E2D; &bogus;", "AT&T <tag> \"hi\" 'x' 中 &bogus;", "entities");
Same("- [ ] todo item\n- [x] done item", "todo item done item", "task checkboxes");
Same("Footnote[^1] here\n[^1]: the note", "Footnote here the note", "footnote marks");
Same("Box ┌──┐ │ok│ └──┘ drawn", "Box ok drawn", "box drawing");
Same("Bullets • one · two ◦ three ▪ four", "Bullets one two three four", "bullet dots");
Same("Zero\u200Bwidth\uFEFF soft\u00ADhyphen", "Zerowidth softhyphen", "zero-width characters");
Same("Wow!!! Really??? Wait.......", "Wow! Really? Wait...", "repeated ! ? and dots");
Same("a ---- b ==== c #### d @@@@ e", "a b c d e", "symbol runs");
Same("Fancy “quotes” — and … kept, 30°C 50% $5.99", "Fancy “quotes” — and … kept, 30°C 50% $5.99", "ordinary punctuation kept");
Check(TextCleaner.CharacterCount("a👨‍👩‍👧é你") == 4, "characters counted as people see them");

Section("Characters");
int Count(string text) => Characters.Count(text);
Check(Count("👍🏽") == 1 && Count("🇨🇳🇫🇷") == 2 && Count("1️⃣❤️") == 2 && Count("e\u0301x") == 2 && Count("\r\n") == 1, "skin tones, flags, keycaps, accents");
Check(Count("한국어") == 3 && Count("\u1112\u1161\u11AB") == 1 && Count("你好，世界") == 5 && Count("") == 0, "Korean and Chinese");
Check(string.Concat(Characters.Split("a\uD83Db👨‍👩‍👧")) == "a\uD83Db👨‍👩‍👧", "nothing is lost, even half an emoji");
#if !NETFRAMEWORK
{
    // Against modern .NET's own rules: random mixes of everything that joins or doesn't.
    string[] parts = ["a", "é", "e\u0301", " ", "\r", "\n", "\t", "👨", "\u200D", "👩", "👧", "🏽", "\uFE0F", "❤", "©", "™", "1", "#", "\u20E3", "🇨", "🇳",
        "你", "。", "한", "하", "\u1112", "\u1161", "\u11AB", "🚀", "✅", "⭐", "☎", "•", "■", "\u200B", "\uFEFF", "ก", "ำ", "\U000E0067", "\U000E007F", "🏴", "אָ", "عَ", "—"];
    var random = new Random(7);
    var different = Enumerable.Range(0, 40_000).Select(_ => string.Concat(Enumerable.Range(0, random.Next(1, 9)).Select(_ => parts[random.Next(parts.Length)])))
        .Where(text => Characters.Count(text) != new System.Globalization.StringInfo(text).LengthInTextElements).ToList();
    var example = different.OrderBy(d => d.Length).FirstOrDefault() ?? "";
    Check(different.Count == 0, $"the same as modern .NET ({different.Count} differ, such as {string.Join(" ", example.EnumerateRunes().Select(r => r.Value.ToString("X4")))})");
}
#endif

Section("JSON");
{
    var tricky = "q\" b\\ n\n t\t \u0001 / 你好 👨‍👩‍👧 \u2028 <&>'";
    var written = Json.Write(new Dictionary<string, object?> { ["a"] = tricky, ["b"] = true, ["none"] = null, ["c"] = new Dictionary<string, string> { ["d"] = "e" } });
    Check(!written.Contains("\n") && !written.Contains("none") && Json.ParseObject(written) is { } back && (string?)back["a"] == tricky && back["b"] is true
          && back["c"] is Dictionary<string, object?> inner && (string?)inner["d"] == "e", $"written and read back ({written})");
    Check(Json.ParseObject(""" { "x" : [1, -2.5e1, null, {}, []], "s": "\u4f60\/\ud83d\ude80", "t":false } """) is { } read && (string?)read["s"] == "你/🚀"
          && read["x"] is List<object?> { Count: 5 } list && list[1] is -25.0 && read["t"] is false, "every kind of value, and escapes");
    foreach (var bad in new[] { "", "{", "{\"a\":1,}", "{\"a\" 1}", "{\"a\":tru}", "{} x", "\"open", "{\"a\":\"\\x\"}", "{\"a\":\"line\nbreak\"}", "{a:1}", "[1 2]", new string('[', 100), "nope" })
        Check(Json.ParseObject(bad) is null, $"refused: {bad}");
#if !NETFRAMEWORK
    Check(System.Text.Json.JsonDocument.Parse(written).RootElement.GetProperty("a").GetString() == tricky, "modern .NET reads what we write");
    Check((string?)Json.ParseObject(System.Text.Json.JsonSerializer.Serialize(new { a = tricky }))!["a"] == tricky, "we read what modern .NET writes");
#endif
}

Section("DeepSeek engine against a mock server");
using (var server = new MockServer())
{
    server.Reply = text => text.Contains("finish_text")
        ? [new byte[] { 1, 2, 3, 4 }, new byte[] { 5, 6 }, """{"event":"finish","code":"success"}"""] : [];
    var engine = new DeepSeekEngine(server.Url, "SECRET", "tide");
    var audio = new List<int>();
    await engine.SynthesizeAsync(new string('a', 170), chunk => audio.Add(chunk.Length), default);
    Check(audio.SequenceEqual([4, 2]), "PCM delivered");
    Check(server.Received.Count == 4 && server.Received.Last() == """{"event":"finish_text"}""", $"3 text chunks + finish_text ({server.Received.Count})");
    Check(server.Authorization == "Bearer SECRET", "bearer header");
    Check(server.Query.Contains("voice_id=tide") && server.Query.Contains("format=pcm") && !server.Query.Contains("SECRET"), "query has voice, not key");
    async Task<string> Fails()
    {
        try { await engine.SynthesizeAsync("x", _ => { }, default); return "no error"; } catch (SpeechException e) { return e.Message; }
    }
    server.Reply = text => text.Contains("finish_text") ? ["""{"event":"finish","code":"content_filter","message":"secret text"}"""] : [];
    Check(await Fails() == "server error content_filter", "finish code reported");
    server.Reply = text => text.Contains("finish_text") ? ["""{"event":"finish","code":"leaky secret"}"""] : [];
    Check(await Fails() == "server error unknown", "unknown codes aren't repeated");
    server.Reply = text => text.Contains("finish_text") ? ["""{"event":"finish","code":"success"}"""] : [];
    Check(await Fails() == "no audio returned", "no audio is an error");
    server.Refuse = true;
    var refused = await Fails();
    Check(refused == "connection failed (HTTP 401)", $"a refused key says so ({refused})");
    var family = string.Concat(Enumerable.Repeat("👨‍👩‍👧", 81));
    Check(DeepSeekEngine.TextMessages(family).Count == 2, "chunks never split an emoji");
}

Section("Speech controller");
var log = new SpeechLog(Path.Combine(temp, "logs", "speech.log"));
OneThread.Run(async () =>
{
    var says = new List<string>();
    (SpeechController, List<string>, SilentSink) Make(FakeEngine engine)
    {
        var sink = new SilentSink();
        var statuses = new List<string>();
        var controller = new SpeechController(log)
        {
            MakeSink = () => sink,
            MakeEngine = (_, _) => engine,
            RunSay = (text, voice, _) => { says.Add($"{voice}|{text}"); return Task.CompletedTask; },
        };
        controller.OnStatus = (_, status) => statuses.Add(status.Label);
        return (controller, statuses, sink);
    }
    const string fellBack = "spoken (Windows built-in voice)";

    var fake = new FakeEngine(FakeEngine.Audio(6));
    var (c, statuses, sink) = Make(fake);
    Check(c.Speak("**Hello** there", EngineKind.DeepSeek, "", out _) == SpeakResult.Accepted, "accepted");
    await c.Current;
    Check(fake.Texts.SequenceEqual(["Hello there"]), "cleaned text sent");
    Check(sink.Bytes == 6 && sink.Stopped, "audio reached the sink, sink closed");
    Check(statuses.SequenceEqual(["speaking…", "spoken"]), "statuses");
    Check(c.Speak(" ``` ``` ", EngineKind.DeepSeek, "", out _) == SpeakResult.Empty, "empty after cleaning");

    (c, statuses, sink) = Make(new(FakeEngine.Hang, FakeEngine.Audio(2)));
    c.Speak("first", EngineKind.DeepSeek, "", out _);
    var first = c.Current;
    await Task.Delay(50);
    c.Speak("second", EngineKind.DeepSeek, "", out _);
    await Task.WhenAll(first, c.Current);
    Check(statuses.Contains("interrupted") && statuses.Contains("spoken"), "first interrupted, second spoken");
    Check(says.Count == 0, "interruption is not a failure");

    fake = new FakeEngine(FakeEngine.Fail, FakeEngine.Audio(4));
    (c, statuses, _) = Make(fake);
    c.FallbackVoice = text => text.Contains('这') ? "Huihui" : "";
    c.Speak("fail fast", EngineKind.DeepSeek, "stella", out _);
    await c.Current;
    Check(fake.Texts.Count == 1 && says.Last() == "|fail fast" && statuses.Last() == fellBack, "error → built-in voice, no retry");
    (c, statuses, _) = Make(new(FakeEngine.Fail));
    c.FallbackVoice = text => text.Contains('这') ? "Huihui" : "";
    c.Speak("这是本机语音。", EngineKind.DeepSeek, "", out _);
    await c.Current;
    Check(says.Last() == "Huihui|这是本机语音。", "fallback speaks with the voice chosen for the text");
    LineStatus last = default;
    (c, _, _) = Make(new(FakeEngine.Fail));
    c.OnStatus = (_, status) => last = status;
    c.RunSay = (_, _, _) => throw new SpeechException(SayVoices.NoChineseVoice);
    c.Speak("没有语音", EngineKind.DeepSeek, "", out _);
    await c.Current;
    Check(last.State == LineState.Failed && last.Reason!.Contains("no Chinese voice"), "nothing can read it: failed, with the reason");

    (c, statuses, _) = Make(new(FakeEngine.Hang));
    c.AudioTimeout = TimeSpan.FromSeconds(0.3);
    var began = Clock.Now;
    c.Speak("silent cloud", EngineKind.DeepSeek, "", out _);
    await c.Current;
    Check(says.Last() == "|silent cloud" && statuses.Last() == fellBack && Clock.Now - began < 1500, "first-audio timeout → built-in voice");

    (c, statuses, sink) = Make(new(FakeEngine.AudioThenHang));
    c.AudioTimeout = TimeSpan.FromSeconds(0.3);
    c.Speak("stalls halfway", EngineKind.DeepSeek, "", out _);
    await c.Current;
    Check(sink.Stopped && says.Last() == "|stalls halfway", "mid-message stall → whole message again");

    (c, statuses, sink) = Make(new(FakeEngine.Drip(50, 5)));
    c.MaxAudioBytes = 8;
    c.Speak("endless audio", EngineKind.DeepSeek, "", out _);
    await c.Current;
    Check(sink.Bytes <= 8 && says.Last() == "|endless audio" && statuses.Last() == fellBack, "too much audio → cut off");
    (c, statuses, sink) = Make(new(FakeEngine.Audio(8)));
    c.MaxAudioBytes = 8;
    c.Speak("just fits", EngineKind.DeepSeek, "", out _);
    await c.Current;
    Check(sink.Bytes == 8 && statuses.Last() == "spoken", "audio exactly at the cap is spoken");

    (c, statuses, _) = Make(new(FakeEngine.Drip(6, 150)));
    c.AudioTimeout = TimeSpan.FromSeconds(0.5);
    var before = says.Count;
    c.Speak("slow but steady", EngineKind.DeepSeek, "", out _);
    await c.Current;
    Check(says.Count == before && statuses.Last() == "spoken", "steady audio is never cut off");

    (c, statuses, _) = Make(new(FakeEngine.Audio(2)));
    c.MakeEngine = (kind, voice) => Engine.Make(kind, voice, _ => null);
    c.Speak("no keys", EngineKind.DeepSeek, "", out _);
    await c.Current;
    Check(says.Last() == "|no keys" && statuses.Last() == fellBack, "missing key → built-in voice");

    (c, statuses, _) = Make(new(FakeEngine.Hang));
    c.AudioTimeout = TimeSpan.FromSeconds(0.3);
    before = says.Count;
    c.Speak("quiet", EngineKind.DeepSeek, "", out _);
    var quiet = c.Current;
    await Task.Delay(100);
    c.Stop();
    await quiet;
    Check(says.Count == before && statuses.Last() == "interrupted", "Stop isn't a failure");

    (c, statuses, _) = Make(new());
    c.Speak("own voice", EngineKind.Say, "Microsoft Zira", out _);
    await c.Current;
    Check(says.Last() == "Microsoft Zira|own voice", "built-in engine with a voice");

    fake = new FakeEngine(FakeEngine.Audio(2));
    (c, _, _) = Make(fake);
    c.Speak(string.Concat(Enumerable.Repeat("word ", 300)), EngineKind.DeepSeek, "", out _);
    await c.Current;
    Check(fake.Texts.SequenceEqual([SpeechController.TooLongNotice]), "long text replaced by the notice");

    (c, statuses, _) = Make(new(FakeEngine.Hang));
    c.Speak("playing", EngineKind.DeepSeek, "", out _);
    var playing = c.Current;
    await Task.Delay(50);
    c.SetMuted(true);
    await playing;
    Check(statuses.Last() == "interrupted", "mute stops the current line");
    Check(c.Speak("hello", EngineKind.DeepSeek, "", out _) == SpeakResult.Muted, "muted refuses");
});
var logged = File.ReadAllText(log.Path);
Check(logged.Contains("engine=deepseek") && logged.Contains("first_audio=") && logged.Contains("result=spoken_(Windows_voice)"), "log has fields");
Check(!logged.Contains("Hello") && !logged.Contains("own voice") && !logged.Contains("playing"), "log has no spoken text");

Section("Built-in voice choice");
SayVoice zira = new("Microsoft Zira", "en-US"), huihui = new("Microsoft Huihui", "zh-CN"), hanhan = new("Microsoft Hanhan", "zh-TW");
Check(SayVoices.Fallback("hello", "Microsoft Zira", [zira, huihui]) == "Microsoft Zira", "English keeps the chosen voice");
Check(SayVoices.Fallback("你好", "Microsoft Zira", [zira, hanhan, huihui]) == "Microsoft Huihui", "Chinese picks a zh-CN voice");
Check(SayVoices.Fallback("你好", "Microsoft Hanhan", [zira, hanhan, huihui]) == "Microsoft Hanhan", "a chosen Chinese voice is kept");
Check(SayVoices.CannotRead("你好。", [zira]) && !SayVoices.CannotRead("你好 Sam", [zira]) && !SayVoices.CannotRead("你好", [huihui]), "says so when nothing can read it");

Section("Settings");
{
    var path = Path.Combine(temp, "home", "settings.json");
    var store = new SettingsStore(path);
    Check(store.Settings.Engine == "say", "a new copy starts on the built-in voice");
    store.Update(store.Settings with { Engine = "deepseek", Compact = true, CompactFrame = "1 2 3 4" });
    store.SetVoice(EngineKind.DeepSeek, "tide");
    var again = new SettingsStore(path);
    Check(again.Settings is { Engine: "deepseek", Compact: true, CompactFrame: "1 2 3 4" } && again.Voice(EngineKind.DeepSeek) == "tide", "kept");
    again.SetVoice(EngineKind.DeepSeek, "stella");
    Check(!File.ReadAllText(path).Contains("stella"), "a default voice isn't stored");
    // Exactly what the first test build wrote:
    File.WriteAllText(path, "{\r\n  \"engine\": \"deepseek\",\r\n  \"voices\": {\r\n    \"deepseek\": \"tide\"\r\n  },\r\n  \"muted\": true,\r\n  \"compact\": false,\r\n  \"windowFrame\": \"10 20 600 580\"\r\n}");
    var earlier = new SettingsStore(path);
    Check(!earlier.RecoveredFromBadFile && earlier.Settings is { Engine: "deepseek", Muted: true, WindowFrame: "10 20 600 580" } && earlier.Voice(EngineKind.DeepSeek) == "tide", "settings from the first test build still work");
    File.WriteAllText(path, "{ nope");
    var bad = new SettingsStore(path);
    Check(bad.RecoveredFromBadFile && bad.Settings.Engine == "say" && File.Exists(path + ".bad"), "a broken file is set aside");
}

Section("boom ↔ app socket");
{
    var home = new SonicBoomHome(Path.Combine(temp, "sock"));
    var seen = new ConcurrentQueue<BoomRequest>();
    var hold = new TaskCompletionSource<bool>();
    using var server = new BoomServer(home.SocketPath, async request =>
    {
        seen.Enqueue(request);
        if (request.Text == "hold") await hold.Task;
        return request.Cmd == "status"
            ? new(true) { Engine = "deepseek", Voice = "stella", Muted = false, Keys = new() { ["deepseek"] = "none" } }
            : new(true) { Result = request.Text == "muted" ? "muted" : "accepted" };
    }, maxConnections: 2);
    server.Start();
    async Task<(int Code, string Out, string Err)> Boom(string[] args, string? stdin = null)
    {
        var (o, e) = (new StringWriter(), new StringWriter());
        var code = await BoomCli.RunAsync(args, home, () => { }, stdin is not null, () => stdin ?? "", TextReader.Null, o, e);
        return (code, o.ToString(), e.ToString());
    }
    Check((await Boom(["你好", "world"])).Code == 0 && seen.Last() == new BoomRequest("speak", "你好 world"), "words are joined and sent");
    Check((await Boom(["--tts", "deepseek", "--tone", "Tide"], "piped\ntext\n")).Code == 0
          && seen.Last() == new BoomRequest("speak", "piped\ntext\n", "deepseek", "Tide"), "stdin is one message");
    Check(await Boom(["muted"]) is (3, "", "boom: Sonic Boom is muted (boom --unmute)" + "\n" or "boom: Sonic Boom is muted (boom --unmute)" + "\r\n"), "muted exits 3");
    var status = await Boom(["--status"]);
    Check(status.Out.Contains("voice:  Stella (stella)") && status.Out.Contains("deepseek key: not set"), "status");
    var count = seen.Count;
    Check((await Boom([], "  \n")).Code == 0 && seen.Count == count, "blank text sends nothing");
    Check((await Boom(["--dry-run", "**Hi**"])).Out.Contains("text:   Hi") && seen.Count == count, "--dry-run speaks nothing");
    var held = new[] { Boom(["hold"]), Boom(["hold"]) };
    while (seen.Count < count + 2) await Task.Delay(10);
    var busy = await Boom(["one more"]);
    Check(busy.Code == 1 && busy.Err.Contains("busy"), "too many at once: told to try again");
    hold.SetResult(true);
    Check((await Task.WhenAll(held)).All(r => r.Code == 0), "held requests still answered");
    using (var raw = BoomSocket.Connect(home.SocketPath)!)
    {
        raw.Send(Encoding.UTF8.GetBytes("nonsense\n"));
        Check(Encoding.UTF8.GetString(BoomSocket.ReadLine(raw, TimeSpan.FromSeconds(10))!).Contains("bad request"), "bad request refused");
    }
    using (var silent = BoomSocket.Connect(home.SocketPath)!)
    {
        var clock = System.Diagnostics.Stopwatch.StartNew();
        try { BoomSocket.ReadLine(silent, TimeSpan.FromSeconds(0.3)); Check(false, "waiting ends"); }
        catch (System.Net.Sockets.SocketException) { Check(clock.Elapsed.TotalSeconds is > 0.2 and < 3, $"waiting for an answer ends on time ({clock.Elapsed.TotalSeconds:0.0} s)"); }
    }
    var second = new BoomServer(home.SocketPath, _ => throw new InvalidOperationException());
    try { second.Start(); Check(false, "a second app can't take over"); } catch (InvalidOperationException) { Check(true, ""); }
    server.Dispose();
    Check((await Boom(["hello"])) is (1, _, var gone) && gone.Contains("couldn't reach"), "not running: a clear error");
    File.WriteAllText(home.SocketPath, ""); // left behind by a crash
    using var fresh = new BoomServer(home.SocketPath, _ => Task.FromResult(new BoomReply(true)));
    fresh.Start();
    Check((await Boom(["hello"])).Code == 0, "a leftover socket file is replaced");
}

Section("Command options");
{
    BoomCli.Options? P(string[] args, Dictionary<string, string>? env = null)
    {
        try { return BoomCli.Parse(args, name => env?.GetValueOrDefault(name)); } catch (BoomCli.ParseException) { return null; }
    }
    Check(P(["hello", "world"])!.Words.SequenceEqual(["hello", "world"]), "words");
    Check(P(["--tts", "say", "--tone", "Zira", "hi"]) is { Engine: "say", Voice: "Zira" }, "engine + voice");
    Check(P([], new() { ["BOOM_TTS"] = "deepseek", ["BOOM_TONE"] = "tide" }) is { Engine: "deepseek", Voice: "tide" }, "env defaults");
    Check(P(["--tts", "say"], new() { ["BOOM_TTS"] = "deepseek" }) is { Engine: "say" }, "flag beats env");
    Check(P(["--", "--mute"])!.Words.SequenceEqual(["--mute"]), "-- ends options");
    foreach (var bad in new string[][] { ["--tts", "bogus"], ["--tts"], ["--mute", "text"], ["--mute", "--stop"], ["--wat"] })
        Check(P(bad) is null, $"refused: {string.Join(" ", bad)}");
#if !NETFRAMEWORK
    Encoding.RegisterProvider(CodePagesEncodingProvider.Instance);
#endif
    Check(BoomCli.DecodeInput(Encoding.UTF8.GetBytes("你好"), 437) == "你好", "piped UTF-8");
    Check(BoomCli.DecodeInput([0xEF, 0xBB, 0xBF, (byte)'h', (byte)'i'], 437) == "hi", "byte-order mark dropped");
    Check(BoomCli.DecodeInput(Encoding.GetEncoding(936).GetBytes("你好"), 936) == "你好", "Command Prompt's own code page");
}

Directory.Delete(temp, recursive: true);
Console.WriteLine(failures == 0 ? $"All {checks} checks passed." : $"{failures} of {checks} checks FAILED.");
return failures == 0 ? 0 : 1;

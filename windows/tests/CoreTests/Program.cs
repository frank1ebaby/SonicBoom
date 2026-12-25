// Silent tests for the shared core, ported from tests/EngineTests.swift: text cleaning, the cloud
// engines against a local mock server, the speech controller, keys, settings, voices, updates, the
// boom ↔ app socket and the command's options. Nothing reaches a real service or the speakers.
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

Section("Doubao frames");
Check(Volc.Request(Volc.StartConnection).SequenceEqual(new byte[] { 0x11, 0x14, 0x10, 0, 0, 0, 0, 1, 0, 0, 0, 2, 0x7B, 0x7D }), "StartConnection bytes");
Check(Volc.Request(Volc.StartSession, "ab").SequenceEqual(new byte[] { 0x11, 0x14, 0x10, 0, 0, 0, 0, 100, 0, 0, 0, 2, 0x61, 0x62, 0, 0, 0, 2, 0x7B, 0x7D }), "StartSession bytes");
{
    var audio = Volc.Encode(new(Volc.AudioOnlyServer, Volc.Response, "s1") { Payload = [1, 2, 3] });
    Check(Volc.Decode(audio) is { Type: Volc.AudioOnlyServer, Event: 352, Session: "s1" } frame && frame.Payload.SequenceEqual(new byte[] { 1, 2, 3 }), "audio frame round trip");
    Check(Volc.Decode(Volc.Encode(new(Volc.FullServerResponse, Volc.ConnectionStarted) { Connection = "conn-1" })) is { Connection: "conn-1", Session: null }, "connection id read, no session id");
    Check(Volc.Decode([0x11, 0xF0, 0x10, 0, 0, 0, 0x0B, 0xB8, 0, 0, 0, 2, 0x7B, 0x7D]) is { Type: Volc.Error, ErrorCode: 3000 }, "error frame code");
    foreach (var (bad, name) in new (byte[], string)[] { (audio.Take(audio.Length - 2).ToArray(), "truncated"), ([.. audio, 0], "trailing bytes"), ([0x11], "tiny"),
                 ([0x11, 0x14, 0x10, 0, 0, 0, 0, 1, 0xFF, 0xFF, 0xFF, 0xFF], "huge length"), ([0x11, 0x14, 0x11, 0, 0, 0, 0, 1, 0, 0, 0, 0], "compressed") })
        try { Volc.Decode(bad); Check(false, $"{name} frame rejected"); } catch (SpeechException) { Check(true, ""); }
}

async Task<string> Failure(IPcmEngine engine)
{
    try { await engine.SynthesizeAsync("x", _ => { }, default); return "no error"; } catch (SpeechException e) { return e.Message; }
}
async Task<bool> CancelsPromptly(IPcmEngine engine)
{
    using var stop = new CancellationTokenSource(200);
    var clock = System.Diagnostics.Stopwatch.StartNew();
    try { await engine.SynthesizeAsync("x", _ => { }, stop.Token); return false; } catch (OperationCanceledException) { return clock.Elapsed.TotalSeconds < 3; }
}

Section("Doubao (legacy) engine against a mock server");
using (var server = new MockServer())
{
    var requests = new ConcurrentQueue<Volc.Frame>();
    byte[] From(int name, string? session, byte[]? audio = null) => Volc.Encode(new(audio is null ? Volc.FullServerResponse : Volc.AudioOnlyServer, name, session)
        { Connection = "conn-1", Payload = audio ?? [(byte)'{', (byte)'}'] });
    var chunks = new[] { new byte[] { 7, 7, 7 }, new byte[] { 8, 8, 8, 8, 8 } };
    object[] Answer(byte[] data)
    {
        var frame = Volc.Decode(data);
        requests.Enqueue(frame);
        return frame.Event switch
        {
            Volc.StartConnection => [From(Volc.ConnectionStarted, null)],
            Volc.StartSession => [From(Volc.SessionStarted, frame.Session)],
            Volc.FinishSession => [From(Volc.SentenceStart, frame.Session), .. chunks.Select(c => From(Volc.Response, frame.Session, c)), From(Volc.SessionFinished, frame.Session)],
            _ => [],
        };
    }
    server.ReplyBytes = Answer;
    var engine = new DoubaoEngine(server.Url, "API", "seed-tts-2.0", "voice_x");
    var audio = new List<string>();
    await engine.SynthesizeAsync("你好 world", chunk => audio.Add(string.Join(",", chunk)), default);
    Check(audio.SequenceEqual(["7,7,7", "8,8,8,8,8"]), "audio chunks delivered in order");
    for (var i = 0; i < 100 && requests.Count < 5; i++) await Task.Delay(20);
    Check(requests.Select(r => r.Event!.Value).SequenceEqual([1, 100, 200, 102, 2]), $"event sequence ({string.Join(" ", requests.Select(r => r.Event))})");
    var bodies = requests.Select(r => Encoding.UTF8.GetString(r.Payload)).ToList();
    Check(bodies[1] == """{"event":100,"req_params":{"speaker":"voice_x","audio_params":{"format":"pcm","sample_rate":24000}}}""", $"asks for PCM and the voice ({bodies[1]})");
    Check(bodies[2].Contains("你好 world"), "text sent in TaskRequest");
    Check(server.Headers["x-api-key"] == "API" && server.Headers["x-api-resource-id"] == "seed-tts-2.0" && !server.Headers.Keys.Any(k => k.StartsWith("x-api-app") || k.StartsWith("x-api-access")), "only the API key and resource ID are sent");
    server.ReplyBytes = _ => [new byte[] { 0x11, 0xF0, 0x10, 0, 0, 0, 0x0B, 0xB8, 0, 0, 0, 2, 0x7B, 0x7D }];
    Check(await Failure(engine) == "server error code 3000", "error code reported");
    server.ReplyBytes = _ => [new byte[] { 0x11, 0xF0, 0x10, 0, 0x03, 0x47, 0x3B, 0xC0, 0, 0, 0, 2, 0x7B, 0x7D }];
    Check((await Failure(engine)).StartsWith("code 55000000. The voice ID may not be one Doubao (legacy) can use"), "55000000 explained");
    chunks = [];
    server.ReplyBytes = Answer;
    Check(await Failure(engine) == "no audio returned", "no audio reported");
    server.ReplyBytes = _ => [];
    Check(await CancelsPromptly(engine), "cancel is prompt");
    server.Refuse = true;
    Check(await Failure(engine) == "server error HTTP 401: check the Doubao API key" && DoubaoEngine.HandshakeError(403).Message.Contains("resource ID"), "refused handshakes explained");
    var dead = await Failure(new DoubaoEngine(new("ws://127.0.0.1:1/x"), "k", "r", "v"));
    Check(dead.StartsWith("connection failed") && !dead.Contains("127.0.0.1"), $"nothing listening: no address in the message ({dead})");
    Check(await Failure(new DoubaoEngine(server.Url, "bad\nkey", "r", "v")) == "invalid API key", "a key with a line break is refused, not sent");
}

Section("Doubao (3.0) engine against a mock server");
using (var server = new MockServer())
{
    string Audio(params byte[] bytes) => $$"""{"event":"audio","audio":"{{Convert.ToBase64String(bytes)}}"}""";
    const string closed = """{"event":"final","is_final":true,"reason":"TTS_STREAM_FINAL_REASON_CLOSED"}""", ready = """{"event":"ready","session_id":"s1"}""";
    void Script(string? onInit, params string[] onClose) => server.Reply = text =>
        text.Contains("\"event\":\"init\"") ? onInit is null ? [] : [onInit] : text.Contains("\"event\":\"close\"") ? onClose : [];
    Script(ready, Audio(1, 2, 3, 4), """{"event":"alignment","text":"x","words":[]}""", Audio(5, 6), closed);
    var url = new Uri(server.Url, "/api/v3/text-to-speech");
    var engine = new Doubao3Engine(url, "SECRET", "my voice/v3");
    var audio = new List<int>();
    await engine.SynthesizeAsync("Hello [laughs] there", chunk => audio.Add(chunk.Length), default);
    Check(audio.SequenceEqual([4, 2]), "base64 PCM decoded in order, alignment ignored");
    Check(server.Received.SequenceEqual([
        """{"event":"init","model_id":"doubao-seed-tts-3.0","enable_inline_tag":false,"output_format":{"format":"pcm","sample_rate":24000}}""",
        """{"event":"text","content":"Hello [laughs] there"}""", """{"event":"close"}"""]), $"init, text, close ({string.Join(" ", server.Received)})");
    Check(server.Headers["x-api-key"] == "SECRET" && !engine.RequestUri.AbsoluteUri.Contains("SECRET"), "key in the header, not the address");
    Check(server.RawPath == "/api/v3/text-to-speech/my%20voice%2Fv3/streaming-input", $"voice encoded as one path segment ({server.RawPath})");
    foreach (var (code, expected) in new[] { ("voice_not_found", "voice_not_found. " + Doubao3Engine.VoiceHint), ("forbidden", "forbidden. " + Doubao3Engine.VoiceHint),
                 ("insufficient_credits", "server error insufficient_credits"), ("made_up", "server error unknown") })
    {
        Script($$$"""{"event":"error","error":{"type":"x","code":"{{{code}}}","message":"echo SECRET"}}""");
        Check(await Failure(engine) == expected, $"{code} → {expected}");
    }
    Script(ready, closed);
    Check(await Failure(engine) == "no audio returned", "no audio");
    Script(ready, """{"event":"audio","audio":"%%%"}""");
    Check(await Failure(engine) == "protocol error: bad audio chunk", "bad audio chunk");
    Script(null);
    Check(await CancelsPromptly(engine), "cancel is prompt");
    Check(Doubao3Engine.HandshakeError(403).Message.Contains("enable it in the Volcengine console") && Doubao3Engine.HandshakeError(404).Message.Contains("Doubao (legacy)")
          && Doubao3Engine.HandshakeError(500).Message == "server error HTTP 500", "handshake statuses explained");
    Check(await Failure(new Doubao3Engine(url, "k", "")) == "invalid voice ID", "blank voice refused");
}

Section("ElevenLabs engine against a mock server");
using (var server = new MockServer())
{
    string Audio(params byte[] bytes) => $$"""{"audio":"{{Convert.ToBase64String(bytes)}}","normalizedAlignment":{"chars":["x"]} }""";
    void Script(string? onOpen, params string[] onEnd) => server.Reply = text => text == """{"text":" "}""" ? onOpen is null ? [] : [onOpen] : text == """{"text":""}""" ? onEnd : [];
    Script(null, Audio(1, 2, 3, 4), Audio(5, 6), """{"audio":null,"isFinal":true}""");
    var url = new Uri(server.Url, "/v1/text-to-speech");
    var engine = new ElevenLabsEngine(url, "SECRET", "my voice/x", ElevenLabsModel.Multilingual);
    var audio = new List<int>();
    await engine.SynthesizeAsync("Hello there", chunk => audio.Add(chunk.Length), default);
    Check(audio.SequenceEqual([4, 2]), "base64 PCM decoded in order, final ends it");
    Check(server.Received.SequenceEqual(["""{"text":" "}""", """{"text":"Hello there ","flush":true}""", """{"text":""}"""]), $"open, the text flushed, end ({string.Join(" ", server.Received)})");
    Check(server.Headers["xi-api-key"] == "SECRET" && server.RawPath == "/v1/text-to-speech/my%20voice%2Fx/stream-input"
          && server.Query == "?model_id=eleven_multilingual_v2&output_format=pcm_24000", $"key, voice, model and format ({server.RawPath}{server.Query})");
    foreach (var (body, expected) in new[]
             {
                 ("""{"message":"Invalid API key SECRET","error":"invalid_api_key","code":1008}""", "server error check the ElevenLabs API key"),
                 ("""{"message":"This request exceeds your quota","error":"quota_exceeded"}""", "server error ElevenLabs quota used up for this month"),
                 ("""{"message":"A voice with voice_id x was not found","error":"voice_not_found"}""", "voice not available. " + ElevenLabsEngine.VoiceHint),
                 ("""{"message":"something SECRET went wrong"}""", "server error ElevenLabs refused the request"),
             })
    {
        Script(body);
        Check(await Failure(engine) == expected, expected);
    }
    Check(ElevenLabsEngine.Classify("Model eleven_v3 is not supported")!.Message.Contains("model") && ElevenLabsEngine.Classify("Unusual activity") is null, "classify");
    Check(ElevenLabsEngine.HandshakeError(404).Message.StartsWith("HTTP 404. Check the voice ID"), "handshake statuses");
    Script(null, """{"isFinal":true}""");
    Check(await Failure(engine) == "no audio returned", "no audio");
    Script(null);
    Check(await CancelsPromptly(engine), "cancel is prompt");

    ElevenLabsVoices.Problem? Asked(int code, string body) => ElevenLabsVoices.Read(code, body).Problem;
    Check(ElevenLabsVoices.Read(200, """{"voice_id":"x","name":"  Bella  "}""").Name == "Bella" && ElevenLabsVoices.Read(200, """{"name":""}""") is { Name: null, Problem: null }, "voice lookup: the name, trimmed");
    Check(Asked(401, """{"detail":{"status":"missing_permissions"}}""") == ElevenLabsVoices.Problem.NoVoicesPermission && Asked(401, """{"detail":{"status":"invalid_api_key"}}""") == ElevenLabsVoices.Problem.BadKey
          && Asked(404, "") == ElevenLabsVoices.Problem.NotFound && Asked(500, "") == ElevenLabsVoices.Problem.Failed, "voice lookup: refusals told apart");
    var (web, port) = MockServer.Listen();
    using var stop = web;
    var site = new Uri($"http://localhost:{port}/v1/voices");
    var asked = "";
    _ = Task.Run(async () =>
    {
        var context = await web.GetContextAsync();
        asked = context.Request.RawUrl + " " + context.Request.Headers["xi-api-key"];
        var body = Encoding.UTF8.GetBytes("""{"name":"Sarah"}""");
        context.Response.OutputStream.Write(body, 0, body.Length);
        context.Response.Close();
    });
    Check((await ElevenLabsVoices.LookUpAsync("ab/c d", "KEY", site)).Name == "Sarah" && asked == "/v1/voices/ab%2Fc%20d KEY", $"voice lookup over HTTP ({asked})");
}

Section("Engines");
{
    var keys = new Dictionary<string, string> { ["DOUBAO_API_KEY"] = "a", ["DEEPSEEK_API_KEY"] = "d", ["ELEVENLABS_API_KEY"] = "e" };
    Check(Engine.Clouds.Select(k => Engine.Make(k, k.DefaultVoice(), n => keys.GetValueOrDefault(n)).GetType().Name)
        .SequenceEqual(["Doubao3Engine", "DoubaoEngine", "DeepSeekEngine", "ElevenLabsEngine"]), "each engine is built from its key");
    Check(Engine.All.All(k => Engine.Parse(k.Id()) == k) && Engine.Parse("nope") is null, "ids");
    foreach (var kind in Engine.Clouds)
        try { Engine.Make(kind, "v", _ => " "); Check(false, "a missing key throws"); } catch (SpeechException e) { Check(e.Message == "missing " + Credentials.Names(kind)[0], e.Message); }
}

Section("Keys");
{
    var saved = new Dictionary<string, string> { ["DOUBAO_API_KEY"] = "api-1", ["DOUBAO_RESOURCE_ID"] = "res-1" };
    var shell = new Dictionary<string, string> { ["DOUBAO_API_KEY"] = "shell-api", ["DOUBAO_RESOURCE_ID"] = "shell-res", ["DEEPSEEK_API_KEY"] = "shell-ds" };
    var merged = Credentials.Merge(saved, shell);
    Check(merged["DOUBAO_API_KEY"] == "api-1" && merged["DOUBAO_RESOURCE_ID"] == "res-1" && merged["DEEPSEEK_API_KEY"] == "shell-ds", "a saved Doubao set wins; others are kept");
    Check(!Credentials.Merge(new Dictionary<string, string> { ["DOUBAO_API_KEY"] = "api-1" }, shell).ContainsKey("DOUBAO_RESOURCE_ID"), "never a mix of saved and environment");
    Check(Credentials.Merge(new Dictionary<string, string> { ["DOUBAO_RESOURCE_ID"] = "only" }, shell)["DOUBAO_API_KEY"] == "shell-api", "an incomplete saved set is ignored");
    Check(Credentials.Source(EngineKind.Cloud, saved, shell) == KeySource.Saved && Credentials.Source(EngineKind.DeepSeek, saved, shell) == KeySource.Shell
          && Credentials.Source(EngineKind.ElevenLabs, saved, shell) == KeySource.None, "sources");
    Check(Credentials.Masked("sk-abcdef1234") == "••••1234" && Credentials.Masked("short") == "••••", "masked key shows the last 4");
}

Section("Voice names and saved voices");
{
    var named = new Dictionary<string, string> { ["hpp4"] = "Bella", ["abc"] = "Sarah" };
    Check(VoiceNames.Resolve("Bella", named) == "hpp4" && VoiceNames.Resolve(" sarah ", named) == "abc" && VoiceNames.Resolve("abc", named) == "abc" && VoiceNames.Resolve("zzz", named) == "zzz", "a name resolves to its ID");
    Check(VoiceNames.Resolve("Twin", new Dictionary<string, string> { ["a"] = "Twin", ["b"] = "twin" }) == "Twin", "an ambiguous name isn't guessed");
    Check(VoiceNames.Cleaned("  Line\nbreak  ") == "Line break" && VoiceNames.Cleaned("   ") is null && VoiceNames.Cleaned(new string('x', 60))!.Length == 40, "names cleaned");
    var kept = VoiceNames.Cleaned(new() { ["elevenlabs"] = new() { ["a"] = "A", ["gone"] = "G", ["b"] = " " }, ["nope"] = new() { ["x"] = "X" } }, new() { ["elevenlabs"] = ["a", "b"] });
    Check(Json.Write(kept) == """{"elevenlabs":{"a":"A"}}""", "names kept only for saved voices of known engines");
    Check(SavedVoices.Refusal("my_voice", EngineKind.DeepSeek, ["a"]) is null && SavedVoices.Refusal("", EngineKind.DeepSeek, []) == "Enter a voice ID."
          && SavedVoices.Refusal("two words", EngineKind.DeepSeek, []) == "Voice IDs have no spaces." && SavedVoices.Refusal("tide", EngineKind.DeepSeek, [])!.Contains("built in")
          && SavedVoices.Refusal("a", EngineKind.DeepSeek, ["a"])!.Contains("already saved") && SavedVoices.Refusal("Zira", EngineKind.Say, []) is not null
          && SavedVoices.Refusal("new", EngineKind.Cloud, Enumerable.Range(0, 50).Select(i => $"v{i}").ToList())!.Contains("50"), "why a voice can't be added");
    Check(SavedVoices.Refusal("zh_female_vv_uranus_bigtts", EngineKind.Doubao, []) is null, "3.0 and 2.0 voice lists are separate");
    Check(Json.Write(SavedVoices.Cleaned(new() { ["deepseek"] = ["tide", "a", "a", "stella"], ["say"] = ["Alex"], ["cloud"] = [] })) == """{"deepseek":["a"]}""", "cleaning drops built-ins, repeats and other engines");
    var sorted = SayVoices.Sorted([new("Alice", "it-IT"), new("Zira", "en-US"), new("Hazel", "en-GB"), new("Yaoyao", "zh-CN"), new("David", "en-US"), new("Huihui", "zh-CN")], ["zh-CN", "en-US"]);
    Check(string.Join(" ", sorted.Select(v => v.Name)) == "Huihui Yaoyao David Zira Hazel Alice", $"the user's languages first ({string.Join(" ", sorted.Select(v => v.Name))})");
    Check(SayVoices.Resolve(" zira ", [new("Microsoft Zira", "en-US")]) == "Microsoft Zira" && SayVoices.Resolve("Who", []) == "Who", "a short name is enough");
}

Section("Updates");
{
    Check(Updates.IsNewer("0.10.0", "0.9.9") && !Updates.IsNewer("1.0", "1.0.0") && !Updates.IsNewer("0.5.0", "0.5.1") && !Updates.IsNewer(null, "0.5.1")
          && !Updates.IsNewer("0.6.0-beta", "0.5.1") && !Updates.IsNewer("0.6.0", "unknown"), "versions are compared as numbers");
    Check(Updates.IsNewer("0.1.0", "0.1.0-test3") && !Updates.IsNewer("0.0.9", "0.1.0-test3"), "a release follows its test builds");
    string Entry(string tag, string body = "", string more = "") => $$"""{"tag_name":"{{tag}}","body":"{{body}}"{{more}} }""";
    var list = Updates.Read($"[{Entry("v9.9.9", "mac")},{Entry("windows-v0.1.0", "old")},{Entry("windows-v0.10.0", "### New\\r\\n- x")},{Entry("windows-v0.9.0")},{Entry("windows-v3.0.0", "", ",\"draft\":true")},{Entry("windows-v2.0.0", "", ",\"prerelease\":true")},{Entry("windows-v1.0-beta")},{Entry("windows-vnext")}]")!;
    Check(string.Join(" ", list.Select(r => r.Version)) == "0.10.0 0.9.0 0.1.0", $"only published windows-v releases, newest first; Mac ones never ({string.Join(" ", list.Select(r => r.Version))})");
    Check(list[0].Notes == "### New\n- x" && Updates.Read("{}") is null && Updates.Read("nope") is null && Updates.Read("[]")!.Count == 0, "notes, and unreadable answers");
    var now = DateTimeOffset.UtcNow;
    Check(Updates.IsDue(null, now) && Updates.IsDue(now.AddHours(-25), now) && !Updates.IsDue(now.AddHours(-1), now) && Updates.IsDue(now.AddHours(1), now), "once a day (and a clock that went back)");
    Check(Updates.IsOffByEnvironment("1") && Updates.IsOffByEnvironment("YES") && !Updates.IsOffByEnvironment("0") && !Updates.IsOffByEnvironment(null), "off switch");
    var cache = new Updates.Cache { LatestVersion = "0.5.2" };
    Check(Updates.PendingNotice(cache, "0.5.1") == "0.5.2" && Updates.PendingNotice(cache with { CliNotified = "0.5.2" }, "0.5.1") is null
          && Updates.PendingNotice(cache with { CliNotified = "0.5.2", LatestVersion = "0.5.3" }, "0.5.1") == "0.5.3", "boom tells once per version");
    Check(Updates.BarVersion(cache, "0.5.1") == "0.5.2" && Updates.BarVersion(cache with { Dismissed = "0.5.2" }, "0.5.1") is null && Updates.BarVersion(cache, "0.5.2") is null, "the bar, until skipped");
    var path = Path.Combine(temp, "update", "update.json");
    var full = cache with { LastChecked = DateTimeOffset.FromUnixTimeSeconds(1_800_000_000), Dismissed = "x", Installing = "0.5.2" };
    Updates.Save(full, path);
    Check(Updates.Load(path) == full, "what was found is kept");
    File.WriteAllText(path, "{broken");
    Check(Updates.Load(path) == new Updates.Cache() && Updates.Load(path + "no") == new Updates.Cache(), "a broken or missing file is empty");
    var blocks = ReleaseNotes.Blocks("### What's New\n\n- [x] One **bold** thing\n  that wraps\n* Two\n\nA paragraph\non two lines.\n## Fixes\n- [ ] Three");
    Check(string.Join("|", blocks.Select(b => $"{b.Kind}:{b.Text}")) == "Heading:What's New|Bullet:One **bold** thing that wraps|Bullet:Two|Paragraph:A paragraph on two lines.|Heading:Fixes|Bullet:Three", "notes: headings, bullets, paragraphs");
    var runs = ReleaseNotes.Runs("See [GitHub](https://github.com/x) or [this](https://evil.example/x), **bold** `code` 2 * 3 [open");
    Check(string.Concat(runs.Select(r => r.Text)) == "See GitHub or this, bold code 2 * 3 [open" && runs.Where(r => r.Link is not null).Select(r => r.Link).SequenceEqual(["https://github.com/x"])
          && runs.Any(r => r is { Bold: true, Text: "bold" }) && runs.Any(r => r is { Code: true, Text: "code" }), "only github.com links kept");
}

Section("Installing an update");
{
    // The .NET Framework's RSA.Create() ignores KeySize.
#if NETFRAMEWORK
    System.Security.Cryptography.RSA NewKey() => new System.Security.Cryptography.RSACng(3072);
#else
    System.Security.Cryptography.RSA NewKey() => System.Security.Cryptography.RSA.Create(3072);
#endif
    using var rsa = NewKey();
    string Hex(byte[] bytes) => BitConverter.ToString(bytes).Replace("-", "");
    var key = Hex(rsa.ExportParameters(false).Modulus!);
    string Sign(string version, string hash, System.Security.Cryptography.RSA? with = null)
    {
        var lines = $"Sonic Boom for Windows\nversion: {version}\nsha256: {hash}\n";
        return lines + "signature: " + Convert.ToBase64String((with ?? rsa).SignData(Encoding.UTF8.GetBytes(lines), System.Security.Cryptography.HashAlgorithmName.SHA256, System.Security.Cryptography.RSASignaturePadding.Pkcs1)) + "\n";
    }
    string? Refused(string text, string version, string? with)
    {
        try { ReleaseUpdate.CheckSignature(text, version, with); return null; } catch (UpdateException e) { return e.Message; }
    }
    var setup = Encoding.UTF8.GetBytes("pretend installer");
    var hash = ReleaseUpdate.Sha256(setup);
    Check(ReleaseUpdate.Sha256(Encoding.UTF8.GetBytes("abc")) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", "SHA-256");
    var good = Sign("0.2.0", hash);
    Check(ReleaseUpdate.CheckSignature(good, "0.2.0", key) == hash, "a good signature");
    Check(Refused(good, "0.3.0", key)!.Contains("is for 0.2.0"), "an older release's signature can't stand in");
    using (var other = NewKey()) { Check(Refused(Sign("0.2.0", hash, other), "0.2.0", key)!.Contains("isn't signed"), "someone else's key"); }
    foreach (var changed in new[] { good.Replace(hash, new string('0', 64)), good.Replace("0.2.0", "0.2.1"), good + "more\n", good.TrimEnd(), "", good.Replace("signature: ", "signature: %"), good.Replace("\n", "\r\n") })
        Check(Refused(changed, changed.Contains("0.2.1") ? "0.2.1" : "0.2.0", key) is not null, "a changed file is refused");
    Check(Refused(good, "0.2.0", null)!.Contains("no release key"), "a build without a key refuses every update");

    // The whole way, from files standing in for GitHub.
    var site = Directory.CreateDirectory(Path.Combine(temp, "site")).FullName;
    string At(string name) => new Uri(Path.Combine(site, name)).AbsoluteUri;
    void Publish(string version, byte[] installer, string signature, string? url = null)
    {
        File.WriteAllBytes(Path.Combine(site, ReleaseUpdate.SetupName(version)), installer);
        File.WriteAllText(Path.Combine(site, ReleaseUpdate.SignatureName(version)), signature);
        File.WriteAllText(Path.Combine(site, "releases.json"), Json.Write(new object[] { new Dictionary<string, object?> { ["tag_name"] = "windows-v" + version, ["assets"] = new object[]
        {
            new Dictionary<string, object?> { ["name"] = ReleaseUpdate.SetupName(version), ["size"] = installer.Length, ["browser_download_url"] = url ?? At(ReleaseUpdate.SetupName(version)) },
            new Dictionary<string, object?> { ["name"] = ReleaseUpdate.SignatureName(version), ["size"] = 900, ["browser_download_url"] = At(ReleaseUpdate.SignatureName(version)) },
        } } }));
    }
    var env = new Dictionary<string, string> { [Updates.TestVariable] = "1", ["SONIC_BOOM_RELEASES_URL"] = At("releases.json") };
    var folder = Path.Combine(temp, "home2", "update");
    async Task<string> Prepare(string current)
    {
        try { return await ReleaseUpdate.PrepareAsync(current, key, folder, n => env.GetValueOrDefault(n), _ => { }) is var (version, path) ? $"{version} {File.ReadAllText(path)}" : "nothing newer"; }
        catch (UpdateException e) { return e.Message; }
    }
    Publish("0.2.0", setup, good);
    Check(await Prepare("0.1.0") == "0.2.0 pretend installer", $"downloaded and checked ({await Prepare("0.1.0")})");
    Check(await Prepare("0.2.0") == "nothing newer", "nothing newer");
    Publish("0.2.0", Encoding.UTF8.GetBytes("something else"), good);
    Check(await Prepare("0.1.0") == "the download doesn't match its signature", "a swapped installer is refused");
    foreach (var bad in new[] { "https://github.com/someone/SonicBoom/releases/download/windows-v0.2.0/x.exe", "http://github.com/frank1ebaby/SonicBoom/releases/download/x.exe", "https://evil.com/https://github.com/frank1ebaby/SonicBoom/releases/download/x.exe" })
    {
        Publish("0.2.0", setup, good, bad);
        Check((await Prepare("0.1.0")).Contains("isn't from Sonic Boom's GitHub releases"), $"refused: {bad}");
    }
    env.Remove(Updates.TestVariable);
    Check(!Updates.IsTesting(n => env.GetValueOrDefault(n)), "stand-in addresses need the test switch");
    ReleaseUpdate.CleanUp(folder);
    Check(!Directory.Exists(folder), "cleaned up afterwards");
    Check(!ReleaseUpdate.IsInstalledCopy(temp), "a copy elsewhere isn't the installed one");
    var (o, e) = (new StringWriter(), new StringWriter());
    Check(await BoomCli.RunAsync(["--update"], new(Path.Combine(temp, "home3")), () => { }, false, () => "", TextReader.Null, o, e, temp) == 1 && e.ToString().Contains("Nothing was changed."), "boom --update from elsewhere refuses");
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
    // A file from the Mac, with everything in it.
    File.WriteAllText(path, """{"engine":"elevenlabs","voices":{"elevenlabs":"abc","local":"x"},"savedVoices":{"elevenlabs":["abc","hpp4J3VqNfWAUOO0d1Us"]},"voiceNames":{"elevenlabs":{"abc":"Sarah"}},"elevenLabsModel":"eleven_multilingual_v2","checkForUpdates":false,"boomPromptAnswered":true}""");
    var mac = new SettingsStore(path);
    Check(mac.Settings is { Engine: "elevenlabs", ElevenLabsModel: "eleven_multilingual_v2", CheckForUpdates: false } s && s.SavedVoices["elevenlabs"].SequenceEqual(["abc"]) && s.VoiceNames["elevenlabs"]["abc"] == "Sarah" && !s.Voices.ContainsKey("local"), "names, saved voices and model read");
    mac.Update(mac.Settings with { Muted = true });
    Check(Json.Write(Json.Parse(new SettingsStore(path).Settings.ToJson())) == Json.Write(Json.Parse(mac.Settings.ToJson())), "and written back the same");
    File.WriteAllText(path, """{"engine":"warp","elevenLabsModel":"x"}""");
    Check(new SettingsStore(path) is { RecoveredFromBadFile: false, Settings: { Engine: "say", ElevenLabsModel: "eleven_flash_v2_5", CheckForUpdates: true } }, "an unknown engine or model becomes the default");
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
            ? new(true)
            {
                Engine = "deepseek", Voice = "stella", Muted = false, Keys = new() { ["deepseek"] = "none", ["cloud"] = "saved" }, Update = "9.9.9",
                VoiceNames = new() { ["deepseek"] = new() { ["stella"] = "Stella" }, ["elevenlabs"] = new() { ["abc"] = "Sarah" } },
                SavedVoices = new() { ["elevenlabs"] = ["abc", "def"] }, ElevenLabsModel = "eleven_flash_v2_5",
            }
            : new(true) { Result = request.Text is "muted" or "no-voice" ? request.Text : "accepted", Update = request.Text == "news" ? "9.9.9" : null };
    }, maxConnections: 2);
    server.Start();
    async Task<(int Code, string Out, string Err)> Boom(string[] args, string? stdin = null)
    {
        // The request before may still be letting go of its place: then ask again, as boom's message says.
        while (true)
        {
            var reply = await Once(args, stdin);
            if (!reply.Err.Contains("busy")) return reply;
            await Task.Delay(20);
        }
    }
    async Task<(int Code, string Out, string Err)> Once(string[] args, string? stdin = null)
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
    Check(status.Out.Contains("voice:  Stella (stella)") && status.Out.Contains("deepseek key: not set") && status.Out.Contains("cloud key: saved in Settings")
          && status.Out.Contains("elevenlabs voices: Sarah (abc), def") && status.Out.Contains("doubao voices: (none saved)")
          && status.Out.Contains("elevenlabs model: Flash v2.5 (eleven_flash_v2_5)") && status.Out.Contains("update: 9.9.9 available (boom --update)"), $"status ({status.Out})");
    Check(await Boom(["news"]) is (0, "", var news) && news.Contains("Sonic Boom 9.9.9 is available") && news.Contains("Run: boom --update"), "a new release is announced on stderr");
    Check(await Boom(["no-voice"]) is (1, _, var none) && none.Contains("pick one in the window or pass --tone"), "no voice chosen");
    var count = seen.Count;
    Check((await Boom([], "  \n")).Code == 0 && seen.Count == count, "blank text sends nothing");
    Check((await Boom(["--dry-run", "**Hi**"])).Out.Contains("text:   Hi") && seen.Count == count, "--dry-run speaks nothing");
    var held = new[] { Boom(["hold"]), Boom(["hold"]) };
    while (seen.Count < count + 2) await Task.Delay(10);
    var busy = await Once(["one more"]);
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
    Check(P(["--update"]) is { Update: true } && Engine.All.All(k => P(["--tts", k.Id()]) is not null) && Engine.All.All(k => BoomCli.Usage.Contains(k.Id())), "--update, and every engine");
    Check(P(["--", "--mute"])!.Words.SequenceEqual(["--mute"]), "-- ends options");
    foreach (var bad in new string[][] { ["--tts", "bogus"], ["--tts"], ["--mute", "text"], ["--mute", "--stop"], ["--wat"], ["--update", "now"], ["--update", "--mute"], ["--update", "--dry-run"] })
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

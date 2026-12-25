// `boom`: the command-line side of Sonic Boom (app/BoomCLI.swift). Same options, same exit codes. On
// Windows it is its own small program, boom.exe, because one program can't be both a window and a
// command there; it hands text to the running app, opening it in the background if needed.

using System.Reflection;
using System.Text;

namespace SonicBoom;

public static class BoomCli
{
    public const int Ok = 0, Error = 1, UsageError = 2, MutedExit = 3;

    public const string Usage = """
    Usage: boom [options] [text...]

    Speak text out loud through the Sonic Boom app.

      boom "text"          speak the arguments
      echo text | boom     speak stdin as one message
      boom                 interactive: each line you type is spoken (Ctrl-Z, Enter to quit)

    Options:
      --tts <engine>   doubao (Doubao, 3.0 voices) · cloud (Doubao (legacy),
                       older 2.0 and 1.0 voices) · deepseek (DeepSeek) · elevenlabs
                       (ElevenLabs) · say (Windows built-in voice)
                       Default: BOOM_TTS, else the engine chosen in the app window.
      --tone <voice>   a voice ID, or the name of a voice in Settings ▸ Voices
                       (e.g. Bella): a 3.0 voice for doubao, a 2.0 or 1.0 voice for
                       cloud, stella/tide for deepseek, an ElevenLabs voice ID for
                       elevenlabs, a Windows voice name for say. --voice is the same option.
                       Default: BOOM_TONE, else the voice set in the app window.
      --mute           mute Sonic Boom (stops the current line)
      --unmute         unmute Sonic Boom
      --stop           stop the current line
      --status         show engine, voice, mute, compact mode, where each key comes from
                       and the voices saved in Settings ▸ Voices
      --dry-run        print the engine, voice and cleaned text; speak nothing
      --version        show the Sonic Boom version
      --update         install the latest Sonic Boom release (keeps settings and keys)
      -h, --help       show this help

    A new message interrupts the one still playing. If a cloud voice fails or goes
    quiet for 5 seconds, the message is spoken with the Windows built-in voice instead.
    Exit codes: 0 ok · 1 error · 2 usage · 3 muted
    """;

    public sealed record Options
    {
        public string? Engine { get; set; }
        public string? Voice { get; set; }
        public string Command { get; set; } = "speak";
        public bool DryRun { get; set; }
        public bool Help { get; set; }
        public bool Version { get; set; }
        public bool Update { get; set; }
        public List<string> Words { get; } = [];
    }

    public sealed class ParseException(string message) : Exception(message);

    public static Options Parse(string[] args, Func<string, string?> env)
    {
        string? Variable(string name) => env(name) is { Length: > 0 } value ? value : null;
        var options = new Options { Engine = Variable("BOOM_TTS"), Voice = Variable("BOOM_TONE") };
        var onlyWords = false;
        for (var i = 0; i < args.Length; i++)
        {
            var arg = args[i];
            string Value() => ++i < args.Length ? args[i] : throw new ParseException($"{arg} needs a value");
            if (onlyWords) { options.Words.Add(arg); continue; }
            switch (arg)
            {
                case "--tts": options.Engine = Value(); break;
                case "--tone" or "--voice": options.Voice = Value(); break;
                case "--mute" or "--unmute" or "--stop" or "--status":
                    if (options.Command != "speak" && options.Command != arg[2..])
                        throw new ParseException("use only one of --mute, --unmute, --stop, --status");
                    options.Command = arg[2..];
                    break;
                case "--dry-run": options.DryRun = true; break;
                case "-h" or "--help": options.Help = true; break;
                case "--version": options.Version = true; break;
                case "--update": options.Update = true; break;
                case "--": onlyWords = true; break;
                default:
                    if (arg.StartsWith('-') && arg.Length > 1) throw new ParseException($"unknown option {arg}");
                    options.Words.Add(arg);
                    break;
            }
        }
        if (options.Engine is { } engine && SonicBoom.Engine.Parse(engine) is null)
            throw new ParseException($"unknown engine '{engine}' (doubao, cloud, deepseek, elevenlabs, say)");
        if (options.Update && (options.Command != "speak" || options.Words.Count > 0 || options.DryRun))
            throw new ParseException("--update takes no text and no other command");
        if (options.Command != "speak" && options.Words.Count > 0)
            throw new ParseException($"--{options.Command} takes no text");
        return options;
    }

    /// <summary>`launch` opens the app; `input` is stdin; `programFolder` is where boom itself is.</summary>
    public static async Task<int> RunAsync(string[] args, SonicBoomHome home, Action launch, bool inputRedirected,
                                           Func<string> readAll, TextReader input, TextWriter output, TextWriter errors, string programFolder = "")
    {
        int Fail(string message, int code)
        {
            errors.WriteLine($"boom: {message}");
            return code;
        }

        Options options;
        try { options = Parse(args, Environment.GetEnvironmentVariable); }
        catch (ParseException error) { return Fail(error.Message, UsageError); }
        if (options.Help) { output.WriteLine(Usage); return Ok; }
        if (options.Version) { output.WriteLine($"Sonic Boom {Version}"); return Ok; }

        if (options.Update) return await ReleaseUpdate.RunFromCommandAsync(home, programFolder, output, errors);

        async Task<int> Send(BoomRequest request)
        {
            // A custom home folder means a test setup: never launch the real app there.
            var (reply, error) = await BoomClient.SendAsync(request, home.SocketPath, home.IsCustom ? null : launch);
            if (reply is null) return Fail(error!, Error);
            if (!reply.Ok) return Fail(reply.Error ?? "request failed", Error);
            // A newer release, announced once per version (the app keeps track); stdout stays clean.
            if (request.Cmd != "status" && reply.Update is { } latest) errors.WriteLine($"boom: {Updates.Notice(latest, Version)}");
            if (reply.Result == "muted") return Fail("Sonic Boom is muted (boom --unmute)", MutedExit);
            if (reply.Result == "no-voice") return Fail("No voice ID set in Sonic Boom; pick one in the window or pass --tone", Error);
            if (request.Cmd == "status") PrintStatus(reply, output);
            return Ok;
        }

        async Task<int> Speak(string text)
        {
            if (options.DryRun)
            {
                var cleaned = TextCleaner.Clean(text);
                output.WriteLine($"engine: {options.Engine ?? "(app setting)"}");
                output.WriteLine($"voice:  {options.Voice ?? "(app setting)"}");
                output.WriteLine($"text:   {(TextCleaner.CharacterCount(cleaned) > SpeechController.MaxCharacters ? SpeechController.TooLongNotice : cleaned)}");
                return Ok;
            }
            return string.IsNullOrWhiteSpace(text) ? Ok : await Send(new("speak", text, options.Engine, options.Voice));
        }

        if (options.Command != "speak") return await Send(new(options.Command));
        if (options.Words.Count > 0) return await Speak(string.Join(" ", options.Words));
        if (inputRedirected) return await Speak(readAll());
        // Interactive: every line is its own message.
        var last = Ok;
        while (true)
        {
            errors.Write("boom> ");
            if (input.ReadLine() is not { } line) break;
            if (!string.IsNullOrWhiteSpace(line)) last = await Speak(line);
        }
        errors.WriteLine();
        return last;
    }

    public static string Version =>
        typeof(BoomCli).Assembly.GetCustomAttribute<AssemblyInformationalVersionAttribute>()?.InformationalVersion ?? "unknown";

    private static void PrintStatus(BoomReply reply, TextWriter output)
    {
        string Shown(string id, string? engine) =>
            engine is not null && reply.VoiceNames?.GetValueOrDefault(engine)?.GetValueOrDefault(id) is { } name ? $"{name} ({id})" : id;
        output.WriteLine($"version: {Version}");
        if (reply.Update is { } latest) output.WriteLine($"update: {latest} available (boom --update)");
        output.WriteLine($"engine: {reply.Engine ?? "?"}");
        output.WriteLine($"voice:  {(reply.Voice is { Length: > 0 } voice ? Shown(voice, reply.Engine) : "(default)")}");
        output.WriteLine($"muted:  {(reply.Muted == true ? "yes" : "no")}");
        output.WriteLine($"compact: {(reply.Compact == true ? "yes (pinned on top)" : "no")}");
        foreach (var engine in Engine.Clouds.Select(k => k.Id())) output.WriteLine($"{engine} key: {Credentials.Label(reply.Keys?.GetValueOrDefault(engine))}");
        foreach (var engine in Engine.Clouds.Select(k => k.Id()))
        {
            var saved = reply.SavedVoices?.GetValueOrDefault(engine) ?? [];
            output.WriteLine($"{engine} voices: {(saved.Count == 0 ? "(none saved)" : string.Join(", ", saved.Select(v => Shown(v, engine))))}");
        }
        if (ElevenLabsModel.Parse(reply.ElevenLabsModel) is { } model) output.WriteLine($"elevenlabs model: {model.Label} ({model.Id})");
    }

    /// <summary>
    /// Piped text: UTF-8 (with or without a byte-order mark), UTF-16 if it says so, or else the
    /// console's own code page, which is what `echo` in Command Prompt writes.
    /// </summary>
    public static string DecodeInput(byte[] data, int consoleCodePage)
    {
        if (data is [0xFF, 0xFE, ..]) return Encoding.Unicode.GetString(data, 2, data.Length - 2);
        if (data is [0xEF, 0xBB, 0xBF, ..]) data = data.Skip(3).ToArray();
        try { return new UTF8Encoding(false, throwOnInvalidBytes: true).GetString(data); }
        catch (DecoderFallbackException)
        {
#if !NETFRAMEWORK
            Encoding.RegisterProvider(CodePagesEncodingProvider.Instance);
#endif
            try { return Encoding.GetEncoding(consoleCodePage).GetString(data); }
            catch (Exception error) when (error is ArgumentException or NotSupportedException) { return Encoding.UTF8.GetString(data); }
        }
    }
}

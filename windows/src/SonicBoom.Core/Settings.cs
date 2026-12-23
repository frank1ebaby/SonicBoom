// Settings kept in ~/.sonic-boom/settings.json, with the same names as on the Mac (app/Settings.swift).

namespace SonicBoom;

public sealed record Settings
{
    /// <summary>New settings start on the built-in voice, which works with no key.</summary>
    public string Engine { get; init; } = "say";
    /// <summary>Voice id per engine; missing means the engine's default.</summary>
    public Dictionary<string, string> Voices { get; init; } = [];
    public bool Muted { get; init; }
    public bool Compact { get; init; }
    /// <summary>"x y width height", one for each layout.</summary>
    public string? WindowFrame { get; init; }
    public string? CompactFrame { get; init; }

    public string ToJson() => Json.Write(new Dictionary<string, object?>
    {
        ["engine"] = Engine, ["voices"] = Voices, ["muted"] = Muted, ["compact"] = Compact,
        ["windowFrame"] = WindowFrame, ["compactFrame"] = CompactFrame,
    }, indented: true);

    /// <summary>Throws FormatException if it isn't settings. Anything missing keeps its default.</summary>
    public static Settings FromJson(string text)
    {
        var all = Json.Parse(text) as Dictionary<string, object?> ?? throw new FormatException("not an object");
        T Read<T>(string name, T otherwise) => !all.TryGetValue(name, out var value) || value is null ? otherwise
            : value is T typed ? typed : throw new FormatException($"wrong kind of {name}");
        return new()
        {
            Engine = Read("engine", "say"), Muted = Read("muted", false), Compact = Read("compact", false),
            Voices = Read("voices", new Dictionary<string, object?>()).ToDictionary(v => v.Key, v => v.Value as string ?? throw new FormatException("wrong kind of voice")),
            WindowFrame = Read<string?>("windowFrame", null), CompactFrame = Read<string?>("compactFrame", null),
        };
    }
}

public sealed class SettingsStore
{
    private readonly string path;
    public Settings Settings { get; private set; } = new();
    /// <summary>Set when an unreadable file was set aside as settings.json.bad.</summary>
    public bool RecoveredFromBadFile { get; }

    public SettingsStore(string path)
    {
        this.path = path;
        if (!File.Exists(path)) return;
        try
        {
            Settings = Settings.FromJson(File.ReadAllText(path));
            if (Engine.Parse(Settings.Engine) is null) Settings = Settings with { Engine = "say" };
        }
        catch (FormatException)
        {
            Settings = new();
            RecoveredFromBadFile = true;
            try { Files.MoveOver(path, path + ".bad"); } catch (IOException) { }
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
    }

    public string Voice(EngineKind engine) =>
        Settings.Voices.TryGetValue(engine.Id(), out var voice) && voice.Length > 0 ? voice : engine.DefaultVoice();

    public void SetVoice(EngineKind engine, string voice)
    {
        var voices = new Dictionary<string, string>(Settings.Voices);
        // Only real choices are kept: a default or blank voice is filled in by the window.
        if (voice.Trim().Length == 0 || voice.Trim() == engine.DefaultVoice()) voices.Remove(engine.Id());
        else voices[engine.Id()] = voice.Trim();
        Update(Settings with { Voices = voices });
    }

    /// <summary>Saves by writing a temporary file beside the real one, then renaming it.</summary>
    public void Update(Settings next)
    {
        if (next == Settings) return;
        Settings = next;
        try
        {
            SonicBoomHome.EnsurePrivateFolder(Path.GetDirectoryName(path)!);
            var temp = path + ".tmp";
            File.WriteAllText(temp, next.ToJson());
            Files.MoveOver(temp, path);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
    }
}

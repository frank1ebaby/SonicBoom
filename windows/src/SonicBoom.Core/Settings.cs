// Settings kept in ~/.sonic-boom/settings.json, with the same names as on the Mac (app/Settings.swift).

namespace SonicBoom;

public sealed record Settings
{
    /// <summary>New settings start on the built-in voice, which works with no key.</summary>
    public string Engine { get; init; } = "say";
    /// <summary>Voice id per engine; missing means the engine's default.</summary>
    public Dictionary<string, string> Voices { get; init; } = [];
    /// <summary>Voice IDs saved in Settings ▸ Voices, per cloud engine, in the order they were added.</summary>
    public Dictionary<string, List<string>> SavedVoices { get; init; } = [];
    /// <summary>Names of saved voices, per engine, by ID. Not secret; IDs are what's sent.</summary>
    public Dictionary<string, Dictionary<string, string>> VoiceNames { get; init; } = [];
    public string ElevenLabsModel { get; init; } = SonicBoom.ElevenLabsModel.Standard.Id;
    public bool Muted { get; init; }
    public bool Compact { get; init; }
    /// <summary>"x y width height", one for each layout.</summary>
    public string? WindowFrame { get; init; }
    public string? CompactFrame { get; init; }
    public bool CheckForUpdates { get; init; } = true;
    /// <summary>Windows only: boom was taken off PATH in Settings, so an update must not put it back.</summary>
    public bool BoomRemoved { get; init; }

    public string ToJson() => Json.Write(new Dictionary<string, object?>
    {
        ["engine"] = Engine, ["voices"] = Voices, ["savedVoices"] = SavedVoices, ["voiceNames"] = VoiceNames, ["elevenLabsModel"] = ElevenLabsModel,
        ["muted"] = Muted, ["compact"] = Compact, ["windowFrame"] = WindowFrame, ["compactFrame"] = CompactFrame,
        ["checkForUpdates"] = CheckForUpdates, ["boomRemoved"] = BoomRemoved ? true : null,
    }, indented: true);

    /// <summary>Throws FormatException if it isn't settings. Anything missing keeps its default.</summary>
    public static Settings FromJson(string text)
    {
        var all = Json.Parse(text) as Dictionary<string, object?> ?? throw new FormatException("not an object");
        T Read<T>(string name, T otherwise) => !all.TryGetValue(name, out var value) || value is null ? otherwise
            : value is T typed ? typed : throw new FormatException($"wrong kind of {name}");
        Dictionary<string, object?> Map(string name) => Read(name, new Dictionary<string, object?>());
        string Word(object? value) => value as string ?? throw new FormatException("wrong kind of voice");
        return new()
        {
            Engine = Read("engine", "say"), Muted = Read("muted", false), Compact = Read("compact", false),
            Voices = Map("voices").ToDictionary(v => v.Key, v => Word(v.Value)),
            SavedVoices = Map("savedVoices").ToDictionary(v => v.Key, v => (v.Value as List<object?> ?? throw new FormatException("wrong kind of list")).Select(Word).ToList()),
            VoiceNames = Map("voiceNames").ToDictionary(v => v.Key, v => (v.Value as Dictionary<string, object?> ?? throw new FormatException("wrong kind of names")).ToDictionary(n => n.Key, n => Word(n.Value))),
            ElevenLabsModel = Read("elevenLabsModel", SonicBoom.ElevenLabsModel.Standard.Id),
            WindowFrame = Read<string?>("windowFrame", null), CompactFrame = Read<string?>("compactFrame", null),
            CheckForUpdates = Read("checkForUpdates", true), BoomRemoved = Read("boomRemoved", false),
        };
    }

    /// <summary>Without engines, models, voices and names that this version doesn't know.</summary>
    public Settings Cleaned()
    {
        var saved = SonicBoom.SavedVoices.Cleaned(SavedVoices);
        return this with
        {
            Engine = SonicBoom.Engine.Parse(Engine) is null ? "say" : Engine,
            Voices = Voices.Where(v => SonicBoom.Engine.Parse(v.Key) is { } kind && SonicBoom.SavedVoices.Stored(v.Value, kind) is not null).ToDictionary(v => v.Key, v => v.Value.Trim()),
            SavedVoices = saved,
            VoiceNames = SonicBoom.VoiceNames.Cleaned(VoiceNames, saved),
            ElevenLabsModel = (SonicBoom.ElevenLabsModel.Parse(ElevenLabsModel) ?? SonicBoom.ElevenLabsModel.Standard).Id,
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
        try { Settings = Settings.FromJson(File.ReadAllText(path)).Cleaned(); }
        catch (FormatException)
        {
            RecoveredFromBadFile = true;
            try { Files.MoveOver(path, path + ".bad"); } catch (IOException) { }
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
    }

    public string Voice(EngineKind engine) =>
        Settings.Voices.TryGetValue(engine.Id(), out var voice) && voice.Length > 0 ? voice : engine.DefaultVoice();

    public void SetVoice(EngineKind engine, string voice)
    {
        // Only real choices are kept: a default or blank voice is filled in by the window.
        var stored = SavedVoices.Stored(voice, engine);
        if (Settings.Voices.GetValueOrDefault(engine.Id()) == stored) return;
        Update(Settings with { Voices = With(Settings.Voices, engine.Id(), stored) });
    }

    /// <summary>A copy of `all` with one value set, or removed when it's null.</summary>
    public static Dictionary<string, T> With<T>(Dictionary<string, T> all, string name, T? value) where T : class
    {
        var copy = new Dictionary<string, T>(all);
        if (value is null) copy.Remove(name); else copy[name] = value;
        return copy;
    }

    public void Update(Settings next)
    {
        if (next == Settings) return;
        Settings = next;
        Files.WriteOver(path, next.ToJson());
    }
}

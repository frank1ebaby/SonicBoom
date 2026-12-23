// Settings kept in ~/.sonic-boom/settings.json, with the same names as on the Mac (app/Settings.swift).

using System.Text.Json;
using System.Text.Json.Serialization;

namespace SonicBoom;

public sealed record Settings
{
    /// <summary>New settings start on the built-in voice, which works with no key.</summary>
    [JsonPropertyName("engine")] public string Engine { get; init; } = "say";
    /// <summary>Voice id per engine; missing means the engine's default.</summary>
    [JsonPropertyName("voices")] public Dictionary<string, string> Voices { get; init; } = [];
    [JsonPropertyName("muted")] public bool Muted { get; init; }
    [JsonPropertyName("compact")] public bool Compact { get; init; }
    /// <summary>"x y width height", one for each layout.</summary>
    [JsonPropertyName("windowFrame")] public string? WindowFrame { get; init; }
    [JsonPropertyName("compactFrame")] public string? CompactFrame { get; init; }
}

public sealed class SettingsStore
{
    private static readonly JsonSerializerOptions Options = new()
        { WriteIndented = true, DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull };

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
            Settings = JsonSerializer.Deserialize<Settings>(File.ReadAllText(path)) ?? throw new JsonException();
            if (Settings.Voices is null || Settings.Engine is null) throw new JsonException();
            if (Engine.Parse(Settings.Engine) is null) Settings = Settings with { Engine = "say" };
        }
        catch (JsonException)
        {
            Settings = new();
            RecoveredFromBadFile = true;
            try { File.Move(path, path + ".bad", overwrite: true); } catch (IOException) { }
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
            File.WriteAllText(temp, JsonSerializer.Serialize(next, Options));
            File.Move(temp, path, overwrite: true);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
    }
}

// Where API keys come from (app/Credentials.swift): saved in Settings (Windows Credential Manager), or
// environment variables. A complete saved set wins over the environment, per engine. Keys stay in
// memory; they're never written to files or logs.

namespace SonicBoom;

public enum KeySource { None, Shell, Saved }

public static class Credentials
{
    public const string DoubaoApiKey = "DOUBAO_API_KEY", DoubaoResourceId = "DOUBAO_RESOURCE_ID",
        DeepSeekApiKey = "DEEPSEEK_API_KEY", ElevenLabsApiKey = "ELEVENLABS_API_KEY";
    public const string DefaultResourceId = "seed-tts-2.0";
    /// <summary>Everything the app reads from the environment; nothing else is kept.</summary>
    public static readonly string[] Variables = [DoubaoApiKey, DoubaoResourceId, DeepSeekApiKey, ElevenLabsApiKey, Updates.OffVariable];

    /// <summary>Every variable that belongs to an engine, including optional ones; the key is first.</summary>
    public static string[] Names(EngineKind kind) => kind switch
    {
        EngineKind.Doubao => [DoubaoApiKey],
        EngineKind.Cloud => [DoubaoApiKey, DoubaoResourceId],
        EngineKind.DeepSeek => [DeepSeekApiKey],
        EngineKind.ElevenLabs => [ElevenLabsApiKey],
        _ => [],
    };

    public static string? Value(string name, IReadOnlyDictionary<string, string> values) =>
        values.GetValueOrDefault(name)?.Trim() is { Length: > 0 } text ? text : null;

    public static bool IsComplete(EngineKind kind, IReadOnlyDictionary<string, string> values) =>
        kind == EngineKind.Say || Value(Names(kind)[0], values) is not null;

    public static KeySource Source(EngineKind kind, IReadOnlyDictionary<string, string> saved, IReadOnlyDictionary<string, string> shell) =>
        IsComplete(kind, saved) ? KeySource.Saved : IsComplete(kind, shell) ? KeySource.Shell : KeySource.None;

    /// <summary>The environment with each engine's variables replaced by its saved set when that is complete (never a mix).</summary>
    public static Dictionary<string, string> Merge(IReadOnlyDictionary<string, string> saved, IReadOnlyDictionary<string, string> shell)
    {
        var all = shell.ToDictionary(v => v.Key, v => v.Value);
        foreach (var name in Engine.Clouds.Where(k => IsComplete(k, saved)).SelectMany(Names))
        {
            if (Value(name, saved) is { } value) all[name] = value; else all.Remove(name);
        }
        return all;
    }

    /// <summary>"••••1a2b": enough to recognise a key without showing it.</summary>
    public static string Masked(string key) => "••••" + (key.Length > 8 ? key[^4..] : "");

    /// <summary>The words `boom` and the app exchange: the same as on the Mac.</summary>
    public static string Id(this KeySource source) => source switch { KeySource.Saved => "saved", KeySource.Shell => "shell", _ => "none" };
    public static string Label(string? id) => id switch
    {
        "saved" => "saved in Settings", "shell" => "from an environment variable", _ => "not set",
    };
}

// Shared engine types: which engines exist and the errors they report (app/Speech/Engines.swift).
// The test build has two engines; Doubao, Doubao (legacy) and ElevenLabs come with the full port.

namespace SonicBoom;

public enum EngineKind { DeepSeek, Say }

public static class Engine
{
    public static readonly EngineKind[] All = [EngineKind.DeepSeek, EngineKind.Say];
    public const string DeepSeekKey = "DEEPSEEK_API_KEY";
    public static readonly Uri DeepSeekUrl = new("wss://api.deepseek.com/v1/tools/tts");

    /// <summary>The id used by settings.json, `boom --tts` and BOOM_TTS: the same words as on the Mac.</summary>
    public static string Id(this EngineKind kind) => kind == EngineKind.DeepSeek ? "deepseek" : "say";

    public static EngineKind? Parse(string? id) => id switch
    {
        "deepseek" => EngineKind.DeepSeek,
        "say" => EngineKind.Say,
        _ => null,
    };

    public static string Label(this EngineKind kind) =>
        kind == EngineKind.DeepSeek ? "DeepSeek" : "Windows built-in voice";

    public static string Note(this EngineKind kind) =>
        kind == EngineKind.DeepSeek ? "Sends text to DeepSeek (billed)" : "Uses the voices built into Windows";

    public static string DefaultVoice(this EngineKind kind) => kind == EngineKind.DeepSeek ? "stella" : "";

    /// <summary>Built-in voices, by ID, with the names shown instead of them.</summary>
    public static IReadOnlyDictionary<string, string> BuiltInVoices(this EngineKind kind) =>
        kind == EngineKind.DeepSeek
            ? new Dictionary<string, string> { ["stella"] = "Stella", ["tide"] = "Tide" }
            : new Dictionary<string, string>();

    /// <summary>The name shown for a voice, or the ID when it has none.</summary>
    public static string DisplayVoice(this EngineKind kind, string id) => kind.BuiltInVoices().GetValueOrDefault(id, id);

    /// <summary>The ID a typed voice stands for: an ID as is, or the ID of the voice with that name.</summary>
    public static string ResolveVoice(this EngineKind kind, string typed)
    {
        var text = typed.Trim();
        var named = kind.BuiltInVoices();
        if (named.ContainsKey(text)) return text;
        return named.FirstOrDefault(v => v.Value.Equals(text, StringComparison.OrdinalIgnoreCase)).Key ?? text;
    }

    /// <summary>Builds the cloud engine for `kind`; `value` looks up a credential.</summary>
    public static IPcmEngine Make(EngineKind kind, string voice, Func<string, string?> value)
    {
        if (kind == EngineKind.Say) throw SpeechException.InvalidConfig("the built-in voice is not a streaming engine");
        var key = value(DeepSeekKey)?.Trim();
        if (string.IsNullOrEmpty(key)) throw SpeechException.MissingCredentials(DeepSeekKey);
        if (!kind.BuiltInVoices().ContainsKey(voice)) throw SpeechException.InvalidConfig("DeepSeek voice (stella or tide)");
        return new DeepSeekEngine(DeepSeekUrl, key, voice);
    }
}

/// <summary>
/// A streaming text-to-speech engine: calls onAudio with 24 kHz 16-bit mono PCM chunks as they arrive
/// and returns once the service says it's done. Cancelling stops it promptly.
/// </summary>
public interface IPcmEngine
{
    Task SynthesizeAsync(string text, Action<byte[]> onAudio, CancellationToken cancel);
}

/// <summary>Where synthesized audio goes. The app uses the speakers; tests use a silent sink.</summary>
public interface IAudioSink
{
    /// <summary>Queues a chunk. Chunks may split a 16-bit sample; the sink carries the odd byte.</summary>
    void Enqueue(byte[] pcm);
    /// <summary>Waits until everything queued has been heard. Returns early after Stop.</summary>
    Task FinishAsync();
    /// <summary>Stops at once and discards anything queued.</summary>
    void Stop();
}

/// <summary>A speech failure with a short, secret-free message for the log and the window.</summary>
public sealed class SpeechException(string message) : Exception(message)
{
    public static SpeechException MissingCredentials(string what) => new($"missing {what}");
    public static SpeechException InvalidConfig(string what) => new($"invalid {what}");
    public static SpeechException Server(string code) => new($"server error {code}");
    public static SpeechException Protocol(string what) => new($"protocol error: {what}");
    public static SpeechException Transport(string what) => new($"connection failed ({what})");
    public static SpeechException NoAudio() => new("no audio returned");
    public static SpeechException Stalled(string what) => new(what);
    public static SpeechException TooMuchAudio(long bytes) => new($"too much audio (over {bytes / 1_000_000} MB)");
    public static SpeechException Playback(string what) => new($"playback failed ({what})");
}

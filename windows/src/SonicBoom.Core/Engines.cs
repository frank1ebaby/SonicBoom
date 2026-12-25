// Shared engine types: which engines exist and the errors they report (app/Speech/Engines.swift).

namespace SonicBoom;

/// <summary>
/// Doubao is Doubao Seed-TTS 3.0; Cloud is the older Doubao 2.0 engine, whose id stays "cloud" so
/// settings, `boom --tts cloud` and BOOM_TTS=cloud mean the same as on the Mac.
/// </summary>
public enum EngineKind { Doubao, Cloud, DeepSeek, ElevenLabs, Say }

public static class Engine
{
    public static readonly EngineKind[] All = [EngineKind.Doubao, EngineKind.Cloud, EngineKind.DeepSeek, EngineKind.ElevenLabs, EngineKind.Say];
    /// <summary>The engines that need a key. Both Doubao engines read the same one.</summary>
    public static readonly EngineKind[] Clouds = [EngineKind.Doubao, EngineKind.Cloud, EngineKind.DeepSeek, EngineKind.ElevenLabs];

    public static readonly Uri DoubaoUrl = new("wss://voice.cn-beijing.volces.com/api/v3/text-to-speech");
    public static readonly Uri CloudUrl = new("wss://openspeech.bytedance.com/api/v3/tts/bidirection");
    public static readonly Uri DeepSeekUrl = new("wss://api.deepseek.com/v1/tools/tts");
    public static readonly Uri ElevenLabsUrl = new("wss://api.elevenlabs.io/v1/text-to-speech");
    /// <summary>Not an environment variable: the app puts the model chosen in Settings here.</summary>
    public const string ElevenLabsModelKey = "SONIC_BOOM_ELEVENLABS_MODEL";

    /// <summary>The id used by settings.json, `boom --tts` and BOOM_TTS: the same words as on the Mac.</summary>
    public static string Id(this EngineKind kind) => kind switch
    {
        EngineKind.Doubao => "doubao", EngineKind.Cloud => "cloud", EngineKind.DeepSeek => "deepseek",
        EngineKind.ElevenLabs => "elevenlabs", _ => "say",
    };

    public static EngineKind? Parse(string? id)
    {
        foreach (var kind in All) if (kind.Id() == id) return kind;
        return null;
    }

    public static string Label(this EngineKind kind) => kind switch
    {
        EngineKind.Doubao => "Doubao", EngineKind.Cloud => "Doubao (legacy)", EngineKind.DeepSeek => "DeepSeek",
        EngineKind.ElevenLabs => "ElevenLabs", _ => "Windows built-in voice",
    };

    public static string Note(this EngineKind kind) => kind switch
    {
        EngineKind.Doubao or EngineKind.Cloud => "Sends text to Volcengine (billed)",
        EngineKind.DeepSeek => "Sends text to DeepSeek (billed)",
        EngineKind.ElevenLabs => "Sends text to ElevenLabs (billed)",
        _ => "Uses the voices built into Windows",
    };

    /// <summary>The company behind a cloud engine, for messages about its key.</summary>
    public static string Provider(this EngineKind kind) => kind switch
    {
        EngineKind.Doubao or EngineKind.Cloud => "Doubao", EngineKind.Say => "Windows", _ => kind.Label(),
    };

    /// <summary>Always offered, and can't be removed; the first is used when nothing was chosen.</summary>
    public static IReadOnlyList<(string Id, string Name)> BuiltInVoices(this EngineKind kind) => kind switch
    {
        EngineKind.Doubao => [("multi_female_tuanzi_v3_uranus_bigtts", "团子 Tuanzi")],
        EngineKind.Cloud => [("zh_female_vv_uranus_bigtts", "Vivi")],
        EngineKind.DeepSeek => [("stella", "Stella"), ("tide", "Tide")],
        EngineKind.ElevenLabs => [("hpp4J3VqNfWAUOO0d1Us", "Bella")],
        _ => [],
    };

    public static string DefaultVoice(this EngineKind kind) => kind == EngineKind.Say ? "" : kind.BuiltInVoices()[0].Id;

    /// <summary>Builds the cloud engine for `kind`; `value` looks up a credential.</summary>
    public static IPcmEngine Make(EngineKind kind, string voice, Func<string, string?> value)
    {
        string? Value(string name) => value(name)?.Trim() is { Length: > 0 } text ? text : null;
        string Key(string name) => Value(name) ?? throw SpeechException.MissingCredentials(name);
        switch (kind)
        {
            case EngineKind.Doubao:
                return new Doubao3Engine(DoubaoUrl, Key(Credentials.DoubaoApiKey), voice);
            case EngineKind.Cloud:
                return new DoubaoEngine(CloudUrl, Key(Credentials.DoubaoApiKey), Value(Credentials.DoubaoResourceId) ?? Credentials.DefaultResourceId, voice);
            case EngineKind.DeepSeek:
                var key = Key(Credentials.DeepSeekApiKey);
                if (voice is not ("stella" or "tide")) throw SpeechException.InvalidConfig("DeepSeek voice (stella or tide)");
                return new DeepSeekEngine(DeepSeekUrl, key, voice);
            case EngineKind.ElevenLabs:
                return new ElevenLabsEngine(ElevenLabsUrl, Key(Credentials.ElevenLabsApiKey), voice, ElevenLabsModel.Parse(Value(ElevenLabsModelKey)) ?? ElevenLabsModel.Standard);
            default:
                throw SpeechException.InvalidConfig("the built-in voice is not a streaming engine");
        }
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
    /// <summary>The service refused the voice, with what to do about it.</summary>
    public static SpeechException VoiceRefused(string code, string hint) => new($"{code}. {hint}");
}

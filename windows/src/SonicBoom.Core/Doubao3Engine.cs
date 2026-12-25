// Doubao Seed-TTS 3.0 streaming client (app/Speech/Doubao3Engine.swift). JSON text messages both ways;
// asks for raw 24 kHz PCM, which arrives base64-encoded in "audio" events. Only 3.0 voices work here.
//
//   wss://…/api/v3/text-to-speech/{voice_id}/streaming-input   (X-Api-Key)
//   client → init           ← ready
//   client → text, close    ← audio … ← final (TTS_STREAM_FINAL_REASON_CLOSED)

namespace SonicBoom;

public sealed class Doubao3Engine(Uri endpoint, string apiKey, string voice) : IPcmEngine
{
    public const string Model = "doubao-seed-tts-3.0";
    /// <summary>Shown when 3.0 refuses the voice: most likely a 2.0 or 1.0 voice ID.</summary>
    public const string VoiceHint = "Doubao only supports 3.0 voices. To use the older 2.0 and 1.0 voices, switch the engine to Doubao (legacy).";
    /// <summary>The 2.0 engine's counterpart, shown in its Voice "?".</summary>
    public const string LegacyHint = "Doubao (legacy) is for the older 2.0 and 1.0 voices. For 3.0 voices, switch the engine to Doubao.";

    /// <summary>
    /// "This voice can't be used here". A 2.0 or unknown voice gets "forbidden": once the socket is
    /// open the key is fine, so that error is about the voice.
    /// </summary>
    private static readonly HashSet<string> VoiceCodes = ["invalid_voice_id", "voice_not_found", "voice_access_denied", "forbidden"];
    /// <summary>Only documented codes are reported: the message text could echo request details.</summary>
    private static readonly HashSet<string> KnownCodes =
    [
        "invalid_parameters", "missing_required_field", "invalid_voice_settings", "unsupported_model", "text_too_long", "empty_text",
        "invalid_text", "invalid_output_format", "bad_request", "malformed_json", "invalid_content_type", "request_too_large",
        "invalid_api_key", "missing_api_key", "invalid_authorization_header", "unauthorized", "insufficient_credits",
        "insufficient_permissions", "model_access_denied", "model_not_found", "pronunciation_dictionary_not_found",
        "rate_limit_exceeded", "concurrent_limit_exceeded", "internal_error",
    ];

    public Uri RequestUri => SpeechSocket.Address(endpoint, voice, "streaming-input");

    /// <summary>Inline tags are off, so "[…]" in the text is read, not acted on.</summary>
    public static string InitMessage => Json.Write(new Dictionary<string, object?>
    {
        ["event"] = "init", ["model_id"] = Model, ["enable_inline_tag"] = false,
        ["output_format"] = new Dictionary<string, object?> { ["format"] = "pcm", ["sample_rate"] = 24_000 },
    });

    public static SpeechException ServerError(string? code) =>
        code is null ? SpeechException.Server("unknown")
        : VoiceCodes.Contains(code) ? SpeechException.VoiceRefused(code, VoiceHint)
        : SpeechException.Server(KnownCodes.Contains(code) ? code : "unknown");

    public static SpeechException HandshakeError(int status) => status switch
    {
        401 => SpeechException.Server("HTTP 401: check the Doubao API key"),
        402 => SpeechException.Server("HTTP 402: insufficient credits"),
        403 => SpeechException.Server("HTTP 403: this key can't use Seed-TTS 3.0 yet; enable it in the Volcengine console"),
        404 => SpeechException.VoiceRefused("HTTP 404", VoiceHint),
        429 => SpeechException.Server("HTTP 429: rate limited"),
        _ => SpeechException.Server($"HTTP {status}"),
    };

    public async Task SynthesizeAsync(string text, Action<byte[]> onAudio, CancellationToken cancel)
    {
        if (voice.Length == 0) throw SpeechException.InvalidConfig("voice ID");
        using var socket = new SpeechSocket();
        await socket.ConnectAsync(RequestUri, HandshakeError, cancel, ("X-Api-Key", apiKey), ("X-Request-Id", Guid.NewGuid().ToString()));

        async Task<Dictionary<string, object?>> Next()
        {
            var message = await socket.ReceiveJsonAsync(cancel);
            return message.GetValueOrDefault("event") as string != "error" ? message
                : throw ServerError((message.GetValueOrDefault("error") as Dictionary<string, object?>)?.GetValueOrDefault("code") as string);
        }

        await socket.SendAsync(InitMessage, cancel);
        while ((await Next()).GetValueOrDefault("event") as string != "ready") { }
        await socket.SendAsync(Json.Write(new Dictionary<string, object?> { ["event"] = "text", ["content"] = text }), cancel);
        await socket.SendAsync("""{"event":"close"}""", cancel);

        var heard = false;
        while (true)
        {
            var message = await Next();
            switch (message.GetValueOrDefault("event") as string)
            {
                case "audio":
                    var pcm = SpeechSocket.Audio(message.GetValueOrDefault("audio"));
                    if (pcm.Length == 0) break;
                    heard = true;
                    onAudio(pcm);
                    break;
                case "final" when message.GetValueOrDefault("reason") as string == "TTS_STREAM_FINAL_REASON_CLOSED":
                    if (!heard) throw SpeechException.NoAudio();
                    return;
            }
        }
    }
}

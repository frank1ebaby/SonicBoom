// ElevenLabs text-to-speech over its "stream-input" WebSocket (app/Speech/ElevenLabsEngine.swift).
// Client sends {"text":" "} to open, the text with `flush`, then {"text":""} to finish; the server sends
// {"audio": base64} chunks of 24 kHz 16-bit mono PCM and then {"isFinal": true}.
//
// ElevenLabs doesn't document its error messages, so only recognised kinds are reported, never the
// server's own text (it can echo the request).

using System.Net;
using System.Net.Http;
using System.Text;

namespace SonicBoom;

/// <summary>The models offered for ElevenLabs. The same voice IDs work with both.</summary>
public sealed record ElevenLabsModel(string Id, string Label, string Note)
{
    public static readonly ElevenLabsModel Flash = new("eleven_flash_v2_5", "Flash v2.5", "Fastest, half the price; 32 languages");
    public static readonly ElevenLabsModel Multilingual = new("eleven_multilingual_v2", "Multilingual v2", "Richer delivery; 29 languages");
    public static readonly ElevenLabsModel Standard = Flash;
    public static readonly ElevenLabsModel[] All = [Flash, Multilingual];
    public static ElevenLabsModel? Parse(string? id) => All.FirstOrDefault(m => m.Id == id);
}

public sealed class ElevenLabsEngine(Uri endpoint, string apiKey, string voice, ElevenLabsModel model) : IPcmEngine
{
    public const string VoiceHint = "Check the voice ID in Settings ▸ Voices. Free ElevenLabs accounts can't use Voice Library voices through the API; use one of your own voices (My Voices).";

    public Uri RequestUri => SpeechSocket.Address(endpoint, voice, $"stream-input?model_id={model.Id}&output_format=pcm_24000");

    /// <summary>What an error is about, judged from its text. Only these kinds are shown.</summary>
    public static SpeechException? Classify(string text)
    {
        bool Has(params string[] words) => words.Any(w => text.IndexOf(w, StringComparison.OrdinalIgnoreCase) >= 0);
        return Has("api key", "api_key", "unauthorized", "authenticat") ? SpeechException.Server("check the ElevenLabs API key")
            : Has("quota", "credits", "character limit") ? SpeechException.Server("ElevenLabs quota used up for this month")
            : Has("voice") ? SpeechException.VoiceRefused("voice not available", VoiceHint)
            : Has("model") ? SpeechException.Server("this ElevenLabs model isn't available to your account")
            : Has("format") ? SpeechException.Server("this audio format isn't available on your ElevenLabs plan")
            : Has("rate", "concurren", "too many") ? SpeechException.Server("ElevenLabs rate limit; try again shortly")
            : null;
    }

    public static SpeechException HandshakeError(int status) => status switch
    {
        401 => SpeechException.Server("HTTP 401: check the ElevenLabs API key"),
        402 => SpeechException.Server("HTTP 402: ElevenLabs quota used up for this month"),
        403 => SpeechException.Server("HTTP 403: this ElevenLabs key isn't allowed to use text to speech"),
        404 => SpeechException.VoiceRefused("HTTP 404", VoiceHint),
        429 => SpeechException.Server("HTTP 429: ElevenLabs rate limit; try again shortly"),
        _ => SpeechException.Server($"HTTP {status}"),
    };

    public async Task SynthesizeAsync(string text, Action<byte[]> onAudio, CancellationToken cancel)
    {
        if (voice.Length == 0) throw SpeechException.InvalidConfig("voice ID");
        using var socket = new SpeechSocket();
        await socket.ConnectAsync(RequestUri, HandshakeError, cancel, ("xi-api-key", apiKey));
        await socket.SendAsync("""{"text":" "}""", cancel);
        // Flushed, so generation starts without waiting for more; the docs ask for a space at the end.
        await socket.SendAsync(Json.Write(new Dictionary<string, object?> { ["text"] = text.EndsWith(" ", StringComparison.Ordinal) ? text : text + " ", ["flush"] = true }), cancel);
        await socket.SendAsync("""{"text":""}""", cancel);

        var heard = false;
        while (true)
        {
            var message = await socket.ReceiveJsonAsync(cancel, (code, reason) => Classify(reason) ?? SpeechException.Server($"closed (code {code})"));
            if (message.GetValueOrDefault("audio") is { } encoded)
            {
                var pcm = SpeechSocket.Audio(encoded);
                heard |= pcm.Length > 0;
                if (pcm.Length > 0) onAudio(pcm);
            }
            else if (!message.ContainsKey("isFinal") && (message.ContainsKey("error") || message.ContainsKey("message")))
                throw Classify($"{message.GetValueOrDefault("error")} {message.GetValueOrDefault("message")}") ?? SpeechException.Server("ElevenLabs refused the request");
            if (message.GetValueOrDefault("isFinal") is not true) continue;
            if (!heard) throw SpeechException.NoAudio();
            return;
        }
    }
}

/// <summary>Looks up a voice's name with the same key: GET /v1/voices/{voice_id}.</summary>
public static class ElevenLabsVoices
{
    public static readonly Uri Base = new("https://api.elevenlabs.io/v1/voices");

    public enum Problem { BadKey, NoVoicesPermission, NotFound, Failed }

    /// <summary>A voice's name (null if the answer had none), or why there isn't one.</summary>
    public readonly record struct Result(string? Name, Problem? Problem = null, string? Detail = null)
    {
        public string Message => Problem switch
        {
            // A refused lookup is usually a key without Voices: Read; speaking may still work.
            ElevenLabsVoices.Problem.BadKey => "ElevenLabs refused the lookup: check the key, and that it has Voices: Read access.",
            ElevenLabsVoices.Problem.NoVoicesPermission => "This ElevenLabs key can't read voices: give it Voices: Read access, or type a name yourself.",
            ElevenLabsVoices.Problem.NotFound => "ElevenLabs has no voice with that ID for your account.",
            _ => $"Couldn't reach ElevenLabs ({Detail}).",
        };
    }

    public static Result Read(int status, string body) => status switch
    {
        200 => new((Json.ParseObject(body)?.GetValueOrDefault("name") as string) is { } name ? VoiceNames.Cleaned(name) : null),
        // ElevenLabs names a missing permission in the answer ("missing_permissions").
        401 or 403 => new(null, body.IndexOf("permission", StringComparison.OrdinalIgnoreCase) >= 0 ? Problem.NoVoicesPermission : Problem.BadKey),
        400 or 404 or 422 => new(null, Problem.NotFound),
        _ => new(null, Problem.Failed, $"HTTP {status}"),
    };

    public static async Task<Result> LookUpAsync(string id, string apiKey, Uri? from = null)
    {
        try
        {
            using var request = new HttpRequestMessage(HttpMethod.Get, $"{(from ?? Base).AbsoluteUri}/{Uri.EscapeDataString(id)}");
            if (!request.Headers.TryAddWithoutValidation("xi-api-key", apiKey)) return new(null, Problem.BadKey);
            var (status, data) = await Web.SendAsync(request, 1_000_000, TimeSpan.FromSeconds(10));
            return Read(status, Encoding.UTF8.GetString(data));
        }
        catch (WebFailure error) { return new(null, Problem.Failed, error.Message); }
    }
}

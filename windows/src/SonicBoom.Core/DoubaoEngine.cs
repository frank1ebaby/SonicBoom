// Doubao v3 bidirectional streaming client, for the older 2.0 and 1.0 voices
// (app/Speech/DoubaoEngine.swift). Asks for raw 24 kHz PCM so audio can play the moment it arrives.
//
//   client → StartConnection         ← ConnectionStarted
//   client → StartSession{params}    ← SessionStarted
//   client → TaskRequest{text}
//   client → FinishSession           ← audio frames … ← SessionFinished
//   client → FinishConnection

namespace SonicBoom;

public sealed class DoubaoEngine(Uri endpoint, string apiKey, string resourceId, string voice) : IPcmEngine
{
    /// <summary>
    /// Volcengine answers an unknown voice, or a 3.0 one, with the generic code 55000000, so this is a
    /// likely cause rather than a certainty.
    /// </summary>
    public const string VoiceHint = "The voice ID may not be one Doubao (legacy) can use: it takes the older 2.0 and 1.0 voices; for 3.0 voices, switch the engine to Doubao.";

    public static SpeechException HandshakeError(int status) => status switch
    {
        401 => SpeechException.Server("HTTP 401: check the Doubao API key"),
        403 => SpeechException.Server("HTTP 403: this key can't use this resource ID or service; check both in the Volcengine console"),
        429 => SpeechException.Server("HTTP 429: rate limited"),
        _ => SpeechException.Server($"HTTP {status}"),
    };

    /// <summary>Kept minimal: extra fields can mis-route the request.</summary>
    private string Body(int name, string? text = null) => Json.Write(new Dictionary<string, object?>
    {
        ["event"] = name,
        ["req_params"] = new Dictionary<string, object?>
        {
            ["speaker"] = voice, ["text"] = text,
            ["audio_params"] = new Dictionary<string, object?> { ["format"] = "pcm", ["sample_rate"] = 24_000 },
        },
    });

    public async Task SynthesizeAsync(string text, Action<byte[]> onAudio, CancellationToken cancel)
    {
        using var socket = new SpeechSocket();
        await socket.ConnectAsync(endpoint, HandshakeError, cancel, ("X-Api-Key", apiKey), ("X-Api-Resource-Id", resourceId),
            ("X-Api-Request-Id", Guid.NewGuid().ToString()), ("X-Api-Connect-Id", Guid.NewGuid().ToString()));

        async Task<Volc.Frame> Next()
        {
            var (isText, data) = await socket.ReceiveAsync(cancel);
            if (isText) throw SpeechException.Protocol("unexpected text message");
            var frame = Volc.Decode(data);
            if (frame.Type != Volc.Error) return frame;
            throw frame.ErrorCode == 55_000_000 ? SpeechException.VoiceRefused("code 55000000", VoiceHint) : SpeechException.Server($"code {frame.ErrorCode}");
        }
        async Task WaitFor(int name)
        {
            while (await Next() is var frame && frame.Event != name)
                if (frame.Event is Volc.ConnectionFailed or Volc.SessionFailed) throw SpeechException.Server($"event {frame.Event}");
        }

        var session = Guid.NewGuid().ToString();
        await socket.SendAsync(Volc.Request(Volc.StartConnection), cancel);
        await WaitFor(Volc.ConnectionStarted);
        await socket.SendAsync(Volc.Request(Volc.StartSession, session, Body(Volc.StartSession)), cancel);
        await WaitFor(Volc.SessionStarted);
        await socket.SendAsync(Volc.Request(Volc.TaskRequest, session, Body(Volc.TaskRequest, text)), cancel);
        await socket.SendAsync(Volc.Request(Volc.FinishSession, session), cancel);

        var heard = false;
        while (await Next() is var frame && frame.Event != Volc.SessionFinished)
        {
            if (frame.Type == Volc.AudioOnlyServer && frame.Payload.Length > 0)
            {
                heard = true;
                onAudio(frame.Payload);
            }
            else if (frame.Event is Volc.SessionFailed or Volc.SessionCanceled) throw SpeechException.Server($"session {frame.Event}");
        }
        try { await socket.SendAsync(Volc.Request(Volc.FinishConnection), cancel); } catch (SpeechException) { }
        if (!heard) throw SpeechException.NoAudio();
    }
}

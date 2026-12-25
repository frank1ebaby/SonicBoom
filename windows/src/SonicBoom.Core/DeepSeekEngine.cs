// DeepSeek WebSocket TTS client (app/Speech/DeepSeekEngine.swift): JSON text messages in, binary
// 24 kHz 16-bit mono PCM out.
//
//   client → {"event":"text","text":…} (in chunks) → {"event":"finish_text"}
//   server → binary PCM … → {"event":"finish","code":"success"}

using System.Text;

namespace SonicBoom;

public sealed class DeepSeekEngine(Uri endpoint, string apiKey, string voice) : IPcmEngine
{
    private const int ChunkCharacters = 80;
    /// <summary>Only known codes are reported: server messages may echo request details.</summary>
    private static readonly string[] KnownCodes = ["invalid_input", "content_filter", "input_timeout", "service_error"];

    public Uri RequestUri => new($"{endpoint}?voice_id={Uri.EscapeDataString(voice)}&format=pcm&filter_markdown=false");

    /// <summary>The text split into JSON messages of at most 80 characters.</summary>
    public static List<string> TextMessages(string text)
    {
        var messages = new List<string>();
        var (chunk, count) = (new StringBuilder(), 0);
        void Send()
        {
            if (count > 0) messages.Add(Json.Write(new Dictionary<string, object?> { ["event"] = "text", ["text"] = chunk.ToString() }));
            chunk.Clear();
            count = 0;
        }
        foreach (var character in Characters.Split(text))
        {
            chunk.Append(character);
            if (++count == ChunkCharacters) Send();
        }
        Send();
        return messages;
    }

    public async Task SynthesizeAsync(string text, Action<byte[]> onAudio, CancellationToken cancel)
    {
        using var socket = new SpeechSocket();
        await socket.ConnectAsync(RequestUri, status => SpeechException.Transport($"HTTP {status}"), cancel, ("Authorization", "Bearer " + apiKey));
        foreach (var message in TextMessages(text)) await socket.SendAsync(message, cancel);
        await socket.SendAsync("""{"event":"finish_text"}""", cancel);

        var heard = false;
        while (true)
        {
            var (isText, data) = await socket.ReceiveAsync(cancel);
            if (isText)
            {
                CheckFinish(data);
                if (!heard) throw SpeechException.NoAudio();
                return;
            }
            if (data.Length == 0) continue;
            heard = true;
            onAudio(data);
        }
    }

    /// <summary>Returns for a successful "finish" message; throws for anything else.</summary>
    private static void CheckFinish(byte[] json)
    {
        var message = Json.ParseObject(Encoding.UTF8.GetString(json));
        var name = message?.GetValueOrDefault("event") as string;
        var code = message?.GetValueOrDefault("code") as string;
        if (name != "finish") throw SpeechException.Protocol("unexpected control message");
        if (code != "success") throw SpeechException.Server(KnownCodes.Contains(code) ? code! : "unknown");
    }
}

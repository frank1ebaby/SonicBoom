// DeepSeek WebSocket TTS client (app/Speech/DeepSeekEngine.swift): JSON text messages in, binary
// 24 kHz 16-bit mono PCM out.
//
//   client → {"event":"text","text":…} (in chunks) → {"event":"finish_text"}
//   server → binary PCM … → {"event":"finish","code":"success"}

using System.Globalization;
using System.Net.WebSockets;
using System.Text;
using System.Text.Json;

namespace SonicBoom;

public sealed class DeepSeekEngine(Uri endpoint, string apiKey, string voice) : IPcmEngine
{
    private const int ChunkCharacters = 80;
    private const int MaxMessageBytes = 4 * 1024 * 1024;
    /// <summary>Only known codes are reported: server messages may echo request details.</summary>
    private static readonly string[] KnownCodes = ["invalid_input", "content_filter", "input_timeout", "service_error"];

    public Uri RequestUri => new($"{endpoint}?voice_id={Uri.EscapeDataString(voice)}&format=pcm&filter_markdown=false");

    /// <summary>The text split into JSON messages of at most 80 characters.</summary>
    public static List<string> TextMessages(string text)
    {
        var messages = new List<string>();
        var starts = StringInfo.ParseCombiningCharacters(text);
        for (var i = 0; i < starts.Length; i += ChunkCharacters)
        {
            var end = i + ChunkCharacters < starts.Length ? starts[i + ChunkCharacters] : text.Length;
            messages.Add(JsonSerializer.Serialize(new Dictionary<string, string>
                { ["event"] = "text", ["text"] = text[starts[i]..end] }));
        }
        return messages;
    }

    public async Task SynthesizeAsync(string text, Action<byte[]> onAudio, CancellationToken cancel)
    {
        using var socket = new ClientWebSocket();
        socket.Options.SetRequestHeader("Authorization", "Bearer " + apiKey);
        socket.Options.CollectHttpResponseDetails = true;
        try
        {
            await socket.ConnectAsync(RequestUri, cancel);
            foreach (var message in TextMessages(text)) await SendAsync(socket, message, cancel);
            await SendAsync(socket, """{"event":"finish_text"}""", cancel);

            long audioBytes = 0;
            while (true)
            {
                var (type, data) = await ReceiveAsync(socket, cancel);
                if (type == WebSocketMessageType.Binary)
                {
                    if (data.Length == 0) continue;
                    audioBytes += data.Length;
                    onAudio(data);
                    continue;
                }
                if (type == WebSocketMessageType.Close) throw SpeechException.Transport("closed early");
                CheckFinish(data);
                if (audioBytes == 0) throw SpeechException.NoAudio();
                return;
            }
        }
        catch (WebSocketException error)
        {
            // A label without the URL or headers.
            cancel.ThrowIfCancellationRequested();
            var status = (int)socket.HttpStatusCode;
            throw SpeechException.Transport(status is not 0 and not 101 ? $"HTTP {status}" : error.WebSocketErrorCode.ToString());
        }
    }

    /// <summary>Returns for a successful "finish" message; throws for anything else.</summary>
    private static void CheckFinish(byte[] json)
    {
        string? name = null, code = null;
        try
        {
            using var document = JsonDocument.Parse(json);
            if (document.RootElement.ValueKind == JsonValueKind.Object)
            {
                name = Text(document.RootElement, "event");
                code = Text(document.RootElement, "code");
            }
        }
        catch (JsonException) { }
        if (name != "finish") throw SpeechException.Protocol("unexpected control message");
        if (code != "success") throw SpeechException.Server(KnownCodes.Contains(code) ? code! : "unknown");
    }

    private static string? Text(JsonElement element, string name) =>
        element.TryGetProperty(name, out var value) && value.ValueKind == JsonValueKind.String ? value.GetString() : null;

    private static Task SendAsync(ClientWebSocket socket, string text, CancellationToken cancel) =>
        socket.SendAsync(Encoding.UTF8.GetBytes(text), WebSocketMessageType.Text, true, cancel);

    private static async Task<(WebSocketMessageType, byte[])> ReceiveAsync(ClientWebSocket socket, CancellationToken cancel)
    {
        var buffer = new byte[32 * 1024];
        using var message = new MemoryStream();
        while (true)
        {
            var part = await socket.ReceiveAsync(buffer, cancel);
            if (part.MessageType == WebSocketMessageType.Close) return (part.MessageType, []);
            message.Write(buffer, 0, part.Count);
            if (message.Length > MaxMessageBytes) throw SpeechException.Protocol("message too large");
            if (part.EndOfMessage) return (part.MessageType, message.ToArray());
        }
    }
}

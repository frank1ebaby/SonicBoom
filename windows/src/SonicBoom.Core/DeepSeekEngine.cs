// DeepSeek WebSocket TTS client (app/Speech/DeepSeekEngine.swift): JSON text messages in, binary
// 24 kHz 16-bit mono PCM out.
//
//   client → {"event":"text","text":…} (in chunks) → {"event":"finish_text"}
//   server → binary PCM … → {"event":"finish","code":"success"}

using System.Net;
using System.Net.WebSockets;
using System.Text;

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
        using var socket = new ClientWebSocket();
        socket.Options.SetRequestHeader("Authorization", "Bearer " + apiKey);
#if !NETFRAMEWORK
        socket.Options.CollectHttpResponseDetails = true;
#endif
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
#if NETFRAMEWORK
            var status = (int)(((error.InnerException as WebException)?.Response as HttpWebResponse)?.StatusCode ?? 0);
#else
            var status = (int)socket.HttpStatusCode;
#endif
            throw SpeechException.Transport(status is not 0 and not 101 ? $"HTTP {status}" : error.WebSocketErrorCode.ToString());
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

    private static Task SendAsync(ClientWebSocket socket, string text, CancellationToken cancel) =>
        socket.SendAsync(new ArraySegment<byte>(Encoding.UTF8.GetBytes(text)), WebSocketMessageType.Text, true, cancel);

    private static async Task<(WebSocketMessageType, byte[])> ReceiveAsync(ClientWebSocket socket, CancellationToken cancel)
    {
        var buffer = new byte[32 * 1024];
        using var message = new MemoryStream();
        while (true)
        {
            var part = await socket.ReceiveAsync(new ArraySegment<byte>(buffer), cancel);
            if (part.MessageType == WebSocketMessageType.Close) return (part.MessageType, []);
            message.Write(buffer, 0, part.Count);
            if (message.Length > MaxMessageBytes) throw SpeechException.Protocol("message too large");
            if (part.EndOfMessage) return (part.MessageType, message.ToArray());
        }
    }
}

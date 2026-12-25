// The WebSocket under every cloud engine: connects, sends whole messages and receives whole messages.
// Failures become short labels that never include the address, the headers or the server's own text.

using System.Net;
using System.Net.WebSockets;
using System.Text;

namespace SonicBoom;

public sealed class SpeechSocket : IDisposable
{
    private const int MaxMessageBytes = 16 * 1024 * 1024;
    private readonly ClientWebSocket socket = new();

    /// <summary>`refused` explains the HTTP status of a server that wouldn't open the socket.</summary>
    public async Task ConnectAsync(Uri url, Func<int, SpeechException> refused, CancellationToken cancel, params (string Name, string Value)[] headers)
    {
        foreach (var (name, value) in headers)
        {
            // A key with a stray character in it (a line break, say) can't be sent at all.
            try { socket.Options.SetRequestHeader(name, value); }
            catch (ArgumentException) { throw SpeechException.InvalidConfig("API key"); }
        }
#if !NETFRAMEWORK
        socket.Options.CollectHttpResponseDetails = true;
#endif
        try { await socket.ConnectAsync(url, cancel); }
        catch (WebSocketException error)
        {
            cancel.ThrowIfCancellationRequested();
#if NETFRAMEWORK
            var status = (int)(((error.InnerException as WebException)?.Response as HttpWebResponse)?.StatusCode ?? 0);
#else
            var status = (int)socket.HttpStatusCode;
#endif
            throw status is not 0 and not 101 ? refused(status) : SpeechException.Transport(error.WebSocketErrorCode.ToString());
        }
    }

    public Task SendAsync(string text, CancellationToken cancel) => SendAsync(Encoding.UTF8.GetBytes(text), WebSocketMessageType.Text, cancel);
    public Task SendAsync(byte[] data, CancellationToken cancel) => SendAsync(data, WebSocketMessageType.Binary, cancel);
    private async Task SendAsync(byte[] data, WebSocketMessageType type, CancellationToken cancel)
    {
        try { await socket.SendAsync(new ArraySegment<byte>(data), type, true, cancel); }
        catch (WebSocketException error)
        {
            cancel.ThrowIfCancellationRequested();
            throw SpeechException.Transport(error.WebSocketErrorCode.ToString());
        }
    }

    /// <summary>The next message. `closed` explains a server that hung up, from its code and reason.</summary>
    public async Task<(bool IsText, byte[] Data)> ReceiveAsync(CancellationToken cancel, Func<int, string, SpeechException>? closed = null)
    {
        var buffer = new byte[32 * 1024];
        using var message = new MemoryStream();
        try
        {
            while (true)
            {
                var part = await socket.ReceiveAsync(new ArraySegment<byte>(buffer), cancel);
                if (part.MessageType == WebSocketMessageType.Close)
                    throw closed?.Invoke((int)(part.CloseStatus ?? 0), part.CloseStatusDescription ?? "") ?? SpeechException.Transport("closed early");
                message.Write(buffer, 0, part.Count);
                if (message.Length > MaxMessageBytes) throw SpeechException.Protocol("message too large");
                if (part.EndOfMessage) return (part.MessageType == WebSocketMessageType.Text, message.ToArray());
            }
        }
        catch (WebSocketException error)
        {
            cancel.ThrowIfCancellationRequested();
            throw SpeechException.Transport(error.WebSocketErrorCode.ToString());
        }
    }

    /// <summary>The next message, which must be a JSON object.</summary>
    public async Task<Dictionary<string, object?>> ReceiveJsonAsync(CancellationToken cancel, Func<int, string, SpeechException>? closed = null)
    {
        var (isText, data) = await ReceiveAsync(cancel, closed);
        if (!isText) throw SpeechException.Protocol("unexpected binary message");
        return Json.ParseObject(Encoding.UTF8.GetString(data)) ?? throw SpeechException.Protocol("unreadable message");
    }

    /// <summary>`voice` as one encoded piece of the address: base/voice/last.</summary>
    public static Uri Address(Uri endpoint, string voice, string last) =>
        new($"{endpoint.AbsoluteUri.TrimEnd('/')}/{Uri.EscapeDataString(voice)}/{last}");

    /// <summary>The PCM in a base64 "audio" value.</summary>
    public static byte[] Audio(object? encoded)
    {
        try { return Convert.FromBase64String(encoded as string ?? throw new FormatException()); }
        catch (FormatException) { throw SpeechException.Protocol("bad audio chunk"); }
    }

    public void Dispose() => socket.Dispose();
}

// How `boom` talks to the running app (app/IPC.swift): one JSON request line over a private Unix
// socket at ~/.sonic-boom/boom.sock, one JSON reply line back. Windows supports these sockets, and
// the folder's permissions keep other accounts out. The messages are the same as on the Mac.

using System.Net.Sockets;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace SonicBoom;

public sealed record BoomRequest(
    [property: JsonPropertyName("cmd")] string Cmd,
    [property: JsonPropertyName("text")] string? Text = null,
    [property: JsonPropertyName("engine")] string? Engine = null,
    [property: JsonPropertyName("voice")] string? Voice = null);

public sealed record BoomReply([property: JsonPropertyName("ok")] bool Ok)
{
    [JsonPropertyName("result")] public string? Result { get; init; }
    [JsonPropertyName("muted")] public bool? Muted { get; init; }
    [JsonPropertyName("engine")] public string? Engine { get; init; }
    [JsonPropertyName("voice")] public string? Voice { get; init; }
    [JsonPropertyName("error")] public string? Error { get; init; }
    /// <summary>Where each cloud engine's key comes from ("saved", "shell", "none"); never the key.</summary>
    [JsonPropertyName("keys")] public Dictionary<string, string>? Keys { get; init; }
    [JsonPropertyName("compact")] public bool? Compact { get; init; }
}

public static class BoomSocket
{
    public const int MaxRequestBytes = 1 << 20;
    private static readonly JsonSerializerOptions Options = new() { DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull };

    public static Socket? Connect(string path)
    {
        var socket = new Socket(AddressFamily.Unix, SocketType.Stream, ProtocolType.Unspecified);
        try
        {
            socket.Connect(new UnixDomainSocketEndPoint(path));
            return socket;
        }
        catch (Exception error) when (error is SocketException or ArgumentException)
        {
            socket.Dispose();
            return null;
        }
    }

    /// <summary>Reads up to the first newline or the end; null if it's too long.</summary>
    public static async Task<byte[]?> ReadLineAsync(Socket socket, CancellationToken cancel)
    {
        var buffer = new byte[64 * 1024];
        using var line = new MemoryStream();
        while (true)
        {
            var count = await socket.ReceiveAsync(buffer, cancel);
            if (count == 0) return line.ToArray();
            var newline = Array.IndexOf(buffer, (byte)'\n', 0, count);
            line.Write(buffer, 0, newline >= 0 ? newline : count);
            if (line.Length > MaxRequestBytes) return null;
            if (newline >= 0) return line.ToArray();
        }
    }

    public static async Task WriteLineAsync<T>(Socket socket, T value, CancellationToken cancel)
    {
        ReadOnlyMemory<byte> data = Encoding.UTF8.GetBytes(JsonSerializer.Serialize(value, Options) + "\n");
        while (data.Length > 0) data = data[await socket.SendAsync(data, cancel)..];
    }

    public static T? Decode<T>(byte[]? line) where T : class
    {
        if (line is null || line.Length == 0) return null;
        try { return JsonSerializer.Deserialize<T>(line); } catch (JsonException) { return null; }
    }
}

/// <summary>Accepts `boom` requests and hands each to the app.</summary>
public sealed class BoomServer(string path, Func<BoomRequest, Task<BoomReply>> handler, int maxConnections = 10) : IDisposable
{
    public const string BusyMessage = "Sonic Boom is busy (too many boom commands at once); try again in a moment";
    private Socket? listener;
    private int used;

    public void Start()
    {
        SonicBoomHome.EnsurePrivateFolder(Path.GetDirectoryName(path)!);
        if (BoomSocket.Connect(path) is { } live)
        {
            live.Dispose();
            throw new InvalidOperationException("another Sonic Boom is already listening");
        }
        File.Delete(path); // a stale socket from a previous run
        var socket = new Socket(AddressFamily.Unix, SocketType.Stream, ProtocolType.Unspecified);
        try
        {
            socket.Bind(new UnixDomainSocketEndPoint(path));
            socket.Listen(16);
        }
        catch
        {
            socket.Dispose();
            throw;
        }
        listener = socket;
        _ = Task.Run(() => AcceptAsync(socket));
    }

    public void Dispose()
    {
        if (Interlocked.Exchange(ref listener, null) is not { } socket) return;
        socket.Dispose();
        try { File.Delete(path); } catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
    }

    private async Task AcceptAsync(Socket socket)
    {
        while (true)
        {
            Socket client;
            try { client = await socket.AcceptAsync(); }
            catch (Exception) when (listener is null) { return; }
            catch (ObjectDisposedException) { return; }
            catch (SocketException) { await Task.Delay(100); continue; } // out of resources: never stop listening
            if (Interlocked.Increment(ref used) > maxConnections)
            {
                // Refused one at a time, about a second at most each, so a flood can't pile up.
                await ServeAsync(client, busy: true);
                Interlocked.Decrement(ref used);
                continue;
            }
            _ = Task.Run(async () =>
            {
                try { await ServeAsync(client, busy: false); } finally { Interlocked.Decrement(ref used); }
            });
        }
    }

    private async Task ServeAsync(Socket client, bool busy)
    {
        using (client)
        {
            try
            {
                var limit = TimeSpan.FromSeconds(busy ? 1 : 5);
                byte[]? line;
                using (var timeout = new CancellationTokenSource(limit)) line = await BoomSocket.ReadLineAsync(client, timeout.Token);
                if (line is { Length: 0 }) return; // a probe, or it hung up
                BoomReply reply;
                if (busy) reply = new(false) { Error = BusyMessage };
                else if (BoomSocket.Decode<BoomRequest>(line) is { Cmd: not null } request)
                {
                    try { reply = await handler(request); }
                    catch (Exception) { reply = new(false) { Error = "request failed" }; }
                }
                else reply = new(false) { Error = "bad request" };
                using var writing = new CancellationTokenSource(limit);
                await BoomSocket.WriteLineAsync(client, reply, writing.Token);
            }
            catch (Exception error) when (error is SocketException or OperationCanceledException) { }
        }
    }
}

public static class BoomClient
{
    /// <summary>
    /// Sends one request. If the app isn't running and `launch` is given, calls it once and waits up to
    /// 10 seconds for the app to listen. The reply is null, with a message, when that fails.
    /// </summary>
    public static async Task<(BoomReply? Reply, string? Error)> SendAsync(BoomRequest request, string path, Action? launch)
    {
        var socket = BoomSocket.Connect(path);
        if (socket is null && launch is not null)
        {
            launch();
            for (var tries = 0; socket is null && tries < 100; tries++)
            {
                await Task.Delay(100);
                socket = BoomSocket.Connect(path);
            }
        }
        if (socket is null) return (null, "couldn't reach Sonic Boom (is the app installed?)");
        using (socket)
        {
            try
            {
                using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(20));
                await BoomSocket.WriteLineAsync(socket, request, timeout.Token);
                if (BoomSocket.Decode<BoomReply>(await BoomSocket.ReadLineAsync(socket, timeout.Token)) is { } reply) return (reply, null);
            }
            catch (Exception error) when (error is SocketException or OperationCanceledException) { }
            return (null, "Sonic Boom didn't answer");
        }
    }
}

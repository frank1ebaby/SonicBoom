// How `boom` talks to the running app (app/IPC.swift): one JSON request line over a private Unix
// socket at ~/.sonic-boom/boom.sock, one JSON reply line back. Windows supports these sockets, and
// the folder's permissions keep other accounts out. The messages are the same as on the Mac.

using System.Net;
using System.Net.Sockets;
using System.Text;

namespace SonicBoom;

public sealed record BoomRequest(string Cmd, string? Text = null, string? Engine = null, string? Voice = null)
{
    public string ToJson() => Json.Write(new Dictionary<string, object?>
        { ["cmd"] = Cmd, ["text"] = Text, ["engine"] = Engine, ["voice"] = Voice });

    /// <summary>Null if it isn't a request.</summary>
    public static BoomRequest? FromJson(string text) =>
        Json.ParseObject(text) is { } all && all.GetValueOrDefault("cmd") is string cmd
            ? new(cmd, all.GetValueOrDefault("text") as string, all.GetValueOrDefault("engine") as string, all.GetValueOrDefault("voice") as string)
            : null;
}

public sealed record BoomReply(bool Ok)
{
    public string? Result { get; init; }
    public bool? Muted { get; init; }
    public string? Engine { get; init; }
    public string? Voice { get; init; }
    public string? Error { get; init; }
    /// <summary>Where each cloud engine's key comes from ("saved", "shell", "none"); never the key.</summary>
    public Dictionary<string, string>? Keys { get; init; }
    public bool? Compact { get; init; }
    /// <summary>Voice IDs saved in Settings ▸ Voices, per cloud engine.</summary>
    public Dictionary<string, List<string>>? SavedVoices { get; init; }
    /// <summary>Voice names per cloud engine, by ID: built-in and saved.</summary>
    public Dictionary<string, Dictionary<string, string>>? VoiceNames { get; init; }
    public string? ElevenLabsModel { get; init; }
    /// <summary>A newer release: always on a status reply, otherwise only once per version.</summary>
    public string? Update { get; init; }

    public string ToJson() => Json.Write(new Dictionary<string, object?>
    {
        ["ok"] = Ok, ["result"] = Result, ["muted"] = Muted, ["engine"] = Engine, ["voice"] = Voice,
        ["error"] = Error, ["keys"] = Keys, ["compact"] = Compact,
        ["savedVoices"] = SavedVoices, ["voiceNames"] = VoiceNames, ["elevenLabsModel"] = ElevenLabsModel, ["update"] = Update,
    });

    /// <summary>Null if it isn't a reply.</summary>
    public static BoomReply? FromJson(string text) =>
        Json.ParseObject(text) is { } all && all.GetValueOrDefault("ok") is bool ok
            ? new(ok)
            {
                Result = all.GetValueOrDefault("result") as string, Muted = all.GetValueOrDefault("muted") as bool?,
                Engine = all.GetValueOrDefault("engine") as string, Voice = all.GetValueOrDefault("voice") as string,
                Error = all.GetValueOrDefault("error") as string, Compact = all.GetValueOrDefault("compact") as bool?,
                Keys = Words(all.GetValueOrDefault("keys")),
                SavedVoices = (all.GetValueOrDefault("savedVoices") as Dictionary<string, object?>)?.ToDictionary(v => v.Key, v => (v.Value as List<object?> ?? []).OfType<string>().ToList()),
                VoiceNames = (all.GetValueOrDefault("voiceNames") as Dictionary<string, object?>)?.ToDictionary(v => v.Key, v => Words(v.Value) ?? []),
                ElevenLabsModel = all.GetValueOrDefault("elevenLabsModel") as string, Update = all.GetValueOrDefault("update") as string,
            }
            : null;

    private static Dictionary<string, string>? Words(object? value) =>
        (value as Dictionary<string, object?>)?.Where(w => w.Value is string).ToDictionary(w => w.Key, w => (string)w.Value!);
}

public static class BoomSocket
{
    public const int MaxRequestBytes = 1 << 20;

    public static Socket New() => new(AddressFamily.Unix, SocketType.Stream, ProtocolType.Unspecified);

    public static EndPoint Address(string path) =>
#if NETFRAMEWORK
        new UnixAddress(path);
#else
        new UnixDomainSocketEndPoint(path);
#endif

    public static Socket? Connect(string path)
    {
        var socket = New();
        try
        {
            socket.Connect(Address(path));
            return socket;
        }
        catch (Exception error) when (error is SocketException or ArgumentException)
        {
            socket.Dispose();
            return null;
        }
    }

    /// <summary>
    /// Reads up to the first newline or the end; null if it's too long. Waits on the calling thread, at
    /// most `limit` in all: then the socket is closed, which ends it with a SocketException.
    /// </summary>
    public static byte[]? ReadLine(Socket socket, TimeSpan limit) => Within(socket, limit, () =>
    {
        var buffer = new byte[64 * 1024];
        using var line = new MemoryStream();
        while (true)
        {
            var count = socket.Receive(buffer);
            if (count == 0) return line.ToArray();
            var newline = Array.IndexOf(buffer, (byte)'\n', 0, count);
            line.Write(buffer, 0, newline >= 0 ? newline : count);
            if (line.Length > MaxRequestBytes) return null;
            if (newline >= 0) return line.ToArray();
        }
    });

    public static void WriteLine(Socket socket, string json, TimeSpan limit) => Within(socket, limit, () =>
    {
        var data = Encoding.UTF8.GetBytes(json + "\n");
        for (var sent = 0; sent < data.Length;) sent += socket.Send(data, sent, data.Length - sent, SocketFlags.None);
        return true;
    });

    private static T Within<T>(Socket socket, TimeSpan limit, Func<T> work)
    {
        using var timeout = new CancellationTokenSource(limit);
        using var closing = timeout.Token.Register(socket.Dispose);
        try { return work(); }
        catch (ObjectDisposedException) { throw new SocketException((int)SocketError.TimedOut); }
    }

#if NETFRAMEWORK
    /// <summary>The address of a Unix socket: Windows has them, the .NET Framework only lacks this class.</summary>
    private sealed class UnixAddress(string path) : EndPoint
    {
        private const int Size = 2 + 108; // sockaddr_un
        public override AddressFamily AddressFamily => AddressFamily.Unix;
        public override EndPoint Create(SocketAddress address) => new UnixAddress("");
        public override SocketAddress Serialize()
        {
            var bytes = Encoding.UTF8.GetBytes(path);
            if (bytes.Length >= Size - 2) throw new ArgumentException("the path is too long for a socket");
            var address = new SocketAddress(AddressFamily.Unix, Size);
            for (var i = 0; i < bytes.Length; i++) address[2 + i] = bytes[i];
            return address;
        }
    }
#endif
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
        var socket = BoomSocket.New();
        try
        {
            socket.Bind(BoomSocket.Address(path));
            socket.Listen(16);
        }
        catch
        {
            socket.Dispose();
            throw;
        }
        listener = socket;
        new Thread(() => Accept(socket)) { IsBackground = true, Name = "boom requests" }.Start();
    }

    public void Dispose()
    {
        if (Interlocked.Exchange(ref listener, null) is not { } socket) return;
        socket.Dispose();
        try { File.Delete(path); } catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
    }

    private void Accept(Socket socket)
    {
        while (true)
        {
            Socket client;
            try { client = socket.Accept(); }
            catch (Exception) when (listener is null) { return; }
            catch (ObjectDisposedException) { return; }
            catch (SocketException) { Thread.Sleep(100); continue; } // out of resources: never stop listening
            if (Interlocked.Increment(ref used) > maxConnections)
            {
                // Refused one at a time, about a second at most each, so a flood can't pile up.
                ServeAsync(client, busy: true).Wait();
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
                var line = BoomSocket.ReadLine(client, limit);
                if (line is { Length: 0 }) return; // a probe, or it hung up
                BoomReply reply;
                if (busy) reply = new(false) { Error = BusyMessage };
                else if (line is not null && BoomRequest.FromJson(Encoding.UTF8.GetString(line)) is { } request)
                {
                    try { reply = await handler(request); }
                    catch (Exception) { reply = new(false) { Error = "request failed" }; }
                }
                else reply = new(false) { Error = "bad request" };
                BoomSocket.WriteLine(client, reply.ToJson(), limit);
            }
            catch (SocketException) { }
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
        return await Task.Run<(BoomReply?, string?)>(() =>
        {
            using var open = socket;
            try
            {
                var limit = TimeSpan.FromSeconds(20);
                BoomSocket.WriteLine(socket, request.ToJson(), limit);
                if (BoomSocket.ReadLine(socket, limit) is { } line && BoomReply.FromJson(Encoding.UTF8.GetString(line)) is { } reply) return (reply, null);
            }
            catch (SocketException) { }
            return (null, "Sonic Boom didn't answer");
        });
    }
}

using System.Collections.Concurrent;
using System.Net;
using System.Net.Sockets;
using System.Net.WebSockets;
using System.Text;
using SonicBoom;

sealed class SilentSink : IAudioSink
{
    public int Bytes;
    public bool Stopped;
    public void Enqueue(byte[] pcm) => Interlocked.Add(ref Bytes, pcm.Length);
    public Task FinishAsync() => Task.CompletedTask;
    public void Stop() => Stopped = true;
}

/// <summary>Plays one scripted step per message.</summary>
sealed class FakeEngine(params Func<Action<byte[]>, CancellationToken, Task>[] steps) : IPcmEngine
{
    public readonly List<string> Texts = [];

    public Task SynthesizeAsync(string text, Action<byte[]> onAudio, CancellationToken cancel)
    {
        Texts.Add(text);
        return steps[Math.Min(Texts.Count, steps.Length) - 1](onAudio, cancel);
    }

    public static Func<Action<byte[]>, CancellationToken, Task> Audio(int bytes) =>
        (send, _) => { send(new byte[bytes]); return Task.CompletedTask; };
    public static Task Hang(Action<byte[]> send, CancellationToken cancel) => Task.Delay(Timeout.Infinite, cancel);
    public static Task AudioThenHang(Action<byte[]> send, CancellationToken cancel) { send(new byte[2]); return Hang(send, cancel); }
    public static Task Fail(Action<byte[]> send, CancellationToken cancel) => throw SpeechException.Transport("x");
    public static Func<Action<byte[]>, CancellationToken, Task> Drip(int chunks, int every) => async (send, cancel) =>
    {
        for (var i = 0; i < chunks; i++) { send(new byte[2]); await Task.Delay(every, cancel); }
    };
}

/// <summary>A local WebSocket server that answers each text message with what `Reply` returns.</summary>
sealed class MockServer : IDisposable
{
    private readonly HttpListener listener;
    private readonly Task loop;
    public Func<string, object[]> Reply = _ => [];
    /// <summary>Answers binary messages.</summary>
    public Func<byte[], object[]> ReplyBytes = _ => [];
    public bool Refuse;
    public readonly ConcurrentQueue<string> Received = new();
    public string Authorization = "", Query = "", RawPath = "";
    public Dictionary<string, string> Headers = [];
    public Uri Url { get; }

    public MockServer()
    {
        (listener, var port) = Listen();
        Url = new($"ws://localhost:{port}/v1/tools/tts");
        loop = Task.Run(AcceptAsync);
    }

    /// <summary>A web server on a free port. Another program can take the port first: then it tries the next.</summary>
    public static (HttpListener Listener, int Port) Listen()
    {
        for (var tries = 0; ; tries++)
        {
            var probe = new TcpListener(IPAddress.Loopback, 0);
            probe.Start();
            var port = ((IPEndPoint)probe.LocalEndpoint).Port;
            probe.Stop();
            var listener = new HttpListener();
            listener.Prefixes.Add($"http://localhost:{port}/");
            try { listener.Start(); return (listener, port); }
            catch (HttpListenerException) when (tries < 20) { }
        }
    }

    private async Task AcceptAsync()
    {
        while (true)
        {
            HttpListenerContext context;
            try { context = await listener.GetContextAsync(); } catch (Exception) { return; }
            if (Refuse) { context.Response.StatusCode = 401; context.Response.Close(); continue; }
            Authorization = context.Request.Headers["Authorization"] ?? "";
            Query = context.Request.Url!.Query;
            RawPath = context.Request.RawUrl!.Split('?')[0];
            Headers = context.Request.Headers.AllKeys.ToDictionary(k => k!.ToLowerInvariant(), k => context.Request.Headers[k]!);
            var socket = (await context.AcceptWebSocketAsync(null)).WebSocket;
            try
            {
                var buffer = new byte[64 * 1024];
                while (true)
                {
                    var part = await socket.ReceiveAsync(new ArraySegment<byte>(buffer), default);
                    if (part.MessageType == WebSocketMessageType.Close) break;
                    var data = buffer.Take(part.Count).ToArray();
                    var isText = part.MessageType == WebSocketMessageType.Text;
                    if (isText) Received.Enqueue(Encoding.UTF8.GetString(data));
                    foreach (var answer in isText ? Reply(Encoding.UTF8.GetString(data)) : ReplyBytes(data))
                    {
                        if (answer is byte[] pcm) await socket.SendAsync(new ArraySegment<byte>(pcm), WebSocketMessageType.Binary, true, default);
                        else await socket.SendAsync(new ArraySegment<byte>(Encoding.UTF8.GetBytes((string)answer)), WebSocketMessageType.Text, true, default);
                    }
                }
            }
            catch (WebSocketException) { }
        }
    }

    public void Dispose()
    {
        listener.Close();
        loop.Wait();
    }
}

/// <summary>Runs async work on one thread, as the window's dispatcher does.</summary>
static class OneThread
{
    private sealed class Context : SynchronizationContext
    {
        public readonly BlockingCollection<(SendOrPostCallback, object?)> Work = [];
        public override void Post(SendOrPostCallback callback, object? state) => Work.Add((callback, state));
    }

    public static void Run(Func<Task> body)
    {
        var (context, previous) = (new Context(), SynchronizationContext.Current);
        SynchronizationContext.SetSynchronizationContext(context);
        try
        {
            var task = body();
            task.ContinueWith(_ => context.Work.CompleteAdding(), TaskScheduler.Default);
            foreach (var (callback, state) in context.Work.GetConsumingEnumerable()) callback(state);
            task.GetAwaiter().GetResult();
        }
        finally { SynchronizationContext.SetSynchronizationContext(previous); }
    }
}

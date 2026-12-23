// The one player for everything the window and `boom` send (app/Speech/SpeechController.swift). A new
// message cuts off the one still playing; mute stops speech and refuses new messages; if a cloud
// engine fails or goes quiet for 5 s, at any point, the whole message is spoken with the Windows
// built-in voice instead.
//
// Call it from one thread (the window's). Its async work comes back to that thread.

namespace SonicBoom;

public enum LineState { Speaking, Spoken, Interrupted, FellBack, Failed }

public readonly record struct LineStatus(LineState State, string? Reason = null)
{
    public string Label => State switch
    {
        LineState.Speaking => "speaking…",
        LineState.Spoken => "spoken",
        LineState.Interrupted => "interrupted",
        LineState.FellBack => "spoken (Windows built-in voice)",
        _ => "failed",
    };

    /// <summary>Fixed word for the speech log, kept stable when the on-screen label changes.</summary>
    public string LogWord => State == LineState.FellBack ? "spoken_(Windows_voice)" : State.ToString().ToLowerInvariant();
}

public enum SpeakResult { Accepted, Muted, Empty }

public sealed class SpeechController(SpeechLog log)
{
    public const int MaxCharacters = 800;
    public const string TooLongNotice = "This message is too long to read aloud.";
    /// <summary>10 minutes of 24 kHz 16-bit mono PCM: a misbehaving engine can't fill memory.</summary>
    public const long DefaultMaxAudioBytes = 10 * 60 * 24_000 * 2;

    public Action<Guid, LineStatus>? OnStatus;

    // Where audio goes, how engines are built, how the built-in voice runs. Set by the app and tests.
    public required Func<IAudioSink> MakeSink;
    public required Func<EngineKind, string, IPcmEngine> MakeEngine;
    public required Func<string, string, CancellationToken, Task> RunSay;
    /// <summary>The built-in voice a failed cloud message falls back to, for its text ("" = default).</summary>
    public Func<string, string> FallbackVoice = _ => "";

    /// <summary>How long without new audio before a cloud engine is abandoned.</summary>
    public TimeSpan AudioTimeout = TimeSpan.FromSeconds(5);
    public long MaxAudioBytes = DefaultMaxAudioBytes;

    public bool Muted { get; private set; }
    /// <summary>The message being spoken (tests wait for it).</summary>
    public Task Current { get; private set; } = Task.CompletedTask;
    private CancellationTokenSource? cancel;
    private LazySink? currentSink;

    public void SetMuted(bool value)
    {
        Muted = value;
        if (value) Stop();
    }

    /// <summary>Stops whatever is playing, right now.</summary>
    public void Stop()
    {
        currentSink?.Stop();
        currentSink = null;
        cancel?.Cancel();
        cancel = null;
    }

    /// <summary>Starts speaking and returns at once; progress is reported through OnStatus.</summary>
    public SpeakResult Speak(string text, EngineKind engine, string voice, out Guid id)
    {
        id = Guid.NewGuid();
        if (Muted) return SpeakResult.Muted;
        var cleaned = TextCleaner.Clean(text);
        if (cleaned.Length == 0) return SpeakResult.Empty;
        var tooLong = TextCleaner.CharacterCount(cleaned) > MaxCharacters;
        if (tooLong) cleaned = TooLongNotice;

        Stop();
        var source = cancel = new CancellationTokenSource();
        var sink = currentSink = new LazySink(MakeSink);
        OnStatus?.Invoke(id, new(LineState.Speaking));
        Current = RunAsync(id, cleaned, engine, voice.Length == 0 ? engine.DefaultVoice() : voice, sink, tooLong, source.Token);
        return SpeakResult.Accepted;
    }

    private async Task RunAsync(Guid id, string text, EngineKind kind, string voice, LazySink sink, bool tooLong,
                                CancellationToken stop)
    {
        await Task.Yield(); // Speak returns (and the line is listed) before anything can finish
        var started = Environment.TickCount64;
        long? fallbackAt = null;
        string? fellBackWith = null;
        LineStatus status;
        try
        {
            if (kind == EngineKind.Say)
            {
                await RunSay(text, voice, stop);
            }
            else
            {
                await SynthesizeWatchedAsync(MakeEngine(kind, voice), text, sink, stop);
                if (sink.Failure is { } failure) throw failure;
                await sink.FinishAsync();
            }
            status = new(stop.IsCancellationRequested ? LineState.Interrupted : LineState.Spoken);
        }
        catch (Exception) when (stop.IsCancellationRequested)
        {
            status = new(LineState.Interrupted); // a new message, Stop or Mute: never a fallback
        }
        catch (Exception error) when (kind == EngineKind.Say)
        {
            status = new(LineState.Failed, Reason(error, "the built-in voice failed"));
        }
        catch (Exception error)
        {
            // Cloud engines: any failure, before or during the audio, switches voice at once.
            fallbackAt = Environment.TickCount64;
            sink.Stop();
            status = new(LineState.FellBack, Reason(error, "unexpected error"));
            try
            {
                fellBackWith = FallbackVoice(text);
                await RunSay(text, fellBackWith, stop);
                if (stop.IsCancellationRequested) status = new(LineState.Interrupted);
            }
            catch (Exception second)
            {
                status = stop.IsCancellationRequested ? new(LineState.Interrupted)
                    : new(LineState.Failed, second is SpeechException ? $"{status.Reason}; {second.Message}" : status.Reason);
            }
        }
        sink.Stop();
        if (ReferenceEquals(currentSink, sink)) currentSink = null;

        string Seconds(long? at) => at is { } t ? FormattableString.Invariant($"{(t - started) / 1000.0:0.00}s") : "-";
        log.Write([
            ("engine", kind.Id()), ("voice", voice.Length == 0 ? "default" : voice),
            ("chars", TextCleaner.CharacterCount(text).ToString()), ("result", status.LogWord),
            ("first_audio", Seconds(sink.FirstAudio)), ("fallback_at", Seconds(fallbackAt)),
            ("fallback_voice", fellBackWith is { Length: 0 } ? "default" : fellBackWith ?? "-"),
            ("total", Seconds(Environment.TickCount64)), ("too_long", tooLong ? "yes" : "no"), ("reason", status.Reason ?? "-"),
        ]);
        OnStatus?.Invoke(id, status);
    }

    /// <summary>Only our own errors are shown: others may carry details that don't belong on screen.</summary>
    private static string Reason(Exception error, string otherwise) => error is SpeechException ? error.Message : otherwise;

    /// <summary>Runs the engine off this thread, cancelling it if no new audio arrives in time.</summary>
    private async Task SynthesizeWatchedAsync(IPcmEngine engine, string text, LazySink sink, CancellationToken stop)
    {
        using var abandon = CancellationTokenSource.CreateLinkedTokenSource(stop);
        var limit = (long)AudioTimeout.TotalMilliseconds;
        var budget = MaxAudioBytes;
        var maxBytes = MaxAudioBytes;
        var overflowed = false;
        var started = Environment.TickCount64;
        var work = Task.Run(() => engine.SynthesizeAsync(text, chunk =>
        {
            if (Volatile.Read(ref overflowed)) return;
            if (chunk.Length > budget)
            {
                Volatile.Write(ref overflowed, true);
                abandon.Cancel();
                return;
            }
            budget -= chunk.Length;
            sink.Enqueue(chunk);
        }, abandon.Token), CancellationToken.None);

        var stalled = false;
        while (!work.IsCompleted)
        {
            await Task.WhenAny(work, Task.Delay(100, CancellationToken.None));
            if (work.IsCompleted || abandon.IsCancellationRequested) break;
            if (Environment.TickCount64 - (sink.LastAudio ?? started) <= limit) continue;
            stalled = true;
            abandon.Cancel();
        }
        try { await work; }
        catch (Exception) when (!stop.IsCancellationRequested && (Volatile.Read(ref overflowed) || stalled)) { }
        stop.ThrowIfCancellationRequested();
        if (Volatile.Read(ref overflowed)) throw SpeechException.TooMuchAudio(maxBytes);
        if (stalled)
        {
            var when = sink.FirstAudio is null ? "for" : "after";
            throw SpeechException.Stalled(FormattableString.Invariant($"no audio {when} {limit / 1000.0:0.##} s"));
        }
    }
}

/// <summary>
/// Opens the audio device only when the first chunk arrives, so failures before any audio never touch
/// it. Chunks arrive on other threads.
/// </summary>
public sealed class LazySink(Func<IAudioSink> make)
{
    private readonly Lock gate = new();
    private IAudioSink? sink;
    private bool stopped;
    private long? firstAudio, lastAudio;
    private Exception? failure;

    public long? FirstAudio { get { lock (gate) return firstAudio; } }
    public long? LastAudio { get { lock (gate) return lastAudio; } }
    public Exception? Failure { get { lock (gate) return failure; } }

    public void Enqueue(byte[] chunk)
    {
        lock (gate)
        {
            if (stopped || failure is not null) return;
            try
            {
                sink ??= make();
                sink.Enqueue(chunk);
                lastAudio = Environment.TickCount64;
                firstAudio ??= lastAudio;
            }
            catch (Exception error)
            {
                failure = error as SpeechException ?? SpeechException.Playback("audio");
            }
        }
    }

    public Task FinishAsync()
    {
        lock (gate) return sink?.FinishAsync() ?? Task.CompletedTask;
    }

    public void Stop()
    {
        IAudioSink? playing;
        lock (gate)
        {
            stopped = true;
            playing = sink;
        }
        playing?.Stop();
    }
}

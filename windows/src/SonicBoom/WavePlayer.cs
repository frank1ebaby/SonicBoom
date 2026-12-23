// Plays 16-bit PCM chunks as they arrive (app/Speech/PCMPlayer.swift), through Windows' waveOut: no
// extra packages, any sample rate, and it follows the default output device.

using System.Runtime.InteropServices;

namespace SonicBoom;

public sealed unsafe class WavePlayer : IAudioSink
{
    private readonly object gate = new();
    private readonly Queue<nint> playing = new();
    private readonly AutoResetEvent played = new(false);
    private readonly TaskCompletionSource<bool> heard = new(TaskCreationOptions.RunContinuationsAsynchronously);
    private readonly int bytesPerSecond;
    private readonly nint device;
    private byte? carry;
    private bool finishing, closed;

    public WavePlayer(int sampleRate = 24_000, int channels = 1)
    {
        var align = channels * 2;
        bytesPerSecond = sampleRate * align;
        var format = new WaveFormat
        {
            Tag = 1 /* PCM */, Channels = (ushort)channels, SamplesPerSecond = (uint)sampleRate,
            BytesPerSecond = (uint)bytesPerSecond, BlockAlign = (ushort)align, BitsPerSample = 16,
        };
        var error = waveOutOpen(out device, uint.MaxValue /* the default device */, &format,
                                played.SafeWaitHandle.DangerousGetHandle(), 0, 0x50000 /* CALLBACK_EVENT */);
        if (error != 0)
        {
            played.Dispose();
            throw SpeechException.Playback(error is 2 or 6 ? "no sound output device" : $"audio device, error {error}");
        }
        new Thread(Reap) { IsBackground = true, Name = "Sonic Boom audio" }.Start();
    }

    public void Enqueue(byte[] pcm)
    {
        lock (gate)
        {
            if (closed || finishing) return;
            // A chunk may split a sample: the odd byte waits for the next one.
            var extra = carry is null ? 0 : 1;
            var usable = (pcm.Length + extra) & ~1;
            byte? next = (pcm.Length + extra) % 2 == 1 ? pcm[pcm.Length - 1] : null;
            if (usable > 0)
            {
                var samples = new byte[usable];
                if (carry is { } first) samples[0] = first;
                Array.Copy(pcm, 0, samples, extra, usable - extra);
                Write(samples);
                carry = next;
            }
            else if (next is not null) carry = next;
        }
    }

    public Task FinishAsync()
    {
        lock (gate)
        {
            if (closed || playing.Count == 0) heard.TrySetResult(true);
            else
            {
                Write(new byte[bytesPerSecond / 10 & ~3]); // a little silence, so the last word isn't clipped
                finishing = true;
            }
        }
        return heard.Task;
    }

    public void Stop()
    {
        lock (gate)
        {
            if (closed) return;
            closed = true;
            waveOutReset(device); // everything queued is handed back at once
        }
        played.Set();
        heard.TrySetResult(true);
    }

    /// <summary>Queues one buffer; a header and its samples share one block of memory.</summary>
    private void Write(byte[] samples)
    {
        var header = (WaveHeader*)Marshal.AllocHGlobal(sizeof(WaveHeader) + samples.Length);
        *header = default;
        header->Data = (byte*)(header + 1);
        header->Length = (uint)samples.Length;
        Marshal.Copy(samples, 0, (nint)header->Data, samples.Length);
        var error = waveOutPrepareHeader(device, header, (uint)sizeof(WaveHeader));
        if (error == 0) error = waveOutWrite(device, header, (uint)sizeof(WaveHeader));
        if (error != 0)
        {
            waveOutUnprepareHeader(device, header, (uint)sizeof(WaveHeader));
            Marshal.FreeHGlobal((nint)header);
            throw SpeechException.Playback($"audio device, error {error}"); // e.g. unplugged mid-message
        }
        playing.Enqueue((nint)header);
    }

    /// <summary>Frees buffers as they finish, and closes the device once stopped.</summary>
    private void Reap()
    {
        while (true)
        {
            played.WaitOne(200);
            lock (gate)
            {
                while (playing.Count > 0 && (((WaveHeader*)playing.Peek())->Flags & 1 /* WHDR_DONE */) != 0)
                {
                    var next = playing.Dequeue();
                    waveOutUnprepareHeader(device, (WaveHeader*)next, (uint)sizeof(WaveHeader));
                    Marshal.FreeHGlobal(next);
                }
                if (finishing && playing.Count == 0) heard.TrySetResult(true);
                if (!closed || playing.Count > 0) continue;
                waveOutClose(device);
                played.Dispose();
                return;
            }
        }
    }

    [StructLayout(LayoutKind.Sequential, Pack = 2)]
    private struct WaveFormat
    {
        public ushort Tag, Channels;
        public uint SamplesPerSecond, BytesPerSecond;
        public ushort BlockAlign, BitsPerSample, ExtraSize;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct WaveHeader
    {
        public byte* Data;
        public uint Length, Recorded;
        public nint User;
        public uint Flags, Loops;
        public nint Next, Reserved;
    }

    [DllImport("winmm.dll")] private static extern int waveOutOpen(out nint device, uint id, WaveFormat* format, nint callback, nint instance, uint flags);
    [DllImport("winmm.dll")] private static extern int waveOutPrepareHeader(nint device, WaveHeader* header, uint size);
    [DllImport("winmm.dll")] private static extern int waveOutUnprepareHeader(nint device, WaveHeader* header, uint size);
    [DllImport("winmm.dll")] private static extern int waveOutWrite(nint device, WaveHeader* header, uint size);
    [DllImport("winmm.dll")] private static extern int waveOutReset(nint device);
    [DllImport("winmm.dll")] private static extern int waveOutClose(nint device);
}

/// <summary>
/// For automated tests on machines with no speakers: writes each message to a .wav file, and takes as
/// long as it would to hear. Only used with SONIC_BOOM_TEST_AUDIO and a test's own home folder.
/// </summary>
public sealed class FileSink(string folder, int sampleRate) : IAudioSink
{
    private readonly MemoryStream pcm = new();
    private readonly CancellationTokenSource stop = new();

    public void Enqueue(byte[] chunk) { lock (pcm) pcm.Write(chunk, 0, chunk.Length); }

    public async Task FinishAsync()
    {
        byte[] data;
        lock (pcm) data = pcm.ToArray();
        var path = Path.Combine(folder, $"{DateTime.Now:HHmmss-fff}.wav");
        using (var file = new BinaryWriter(File.Create(path)))
        {
            file.Write("RIFF".ToCharArray()); file.Write(36 + data.Length); file.Write("WAVEfmt ".ToCharArray()); file.Write(16);
            file.Write((short)1); file.Write((short)1); file.Write(sampleRate); file.Write(sampleRate * 2);
            file.Write((short)2); file.Write((short)16); file.Write("data".ToCharArray()); file.Write(data.Length); file.Write(data);
        }
        try { await Task.Delay(TimeSpan.FromSeconds(data.Length / (sampleRate * 2.0)), stop.Token); } catch (OperationCanceledException) { }
    }

    public void Stop() => stop.Cancel();
}

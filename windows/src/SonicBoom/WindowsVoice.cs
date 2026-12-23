// The voices built into Windows (Windows.Media.SpeechSynthesis): the free, offline engine, and what
// reads a message when a cloud voice fails. The counterpart of SayRunner on the Mac.

using System.IO;
using Windows.Media.SpeechSynthesis;

namespace SonicBoom;

public sealed class WindowsVoice(Func<int, int, IAudioSink> makeSink)
{
    private readonly Lazy<List<SayVoice>> installed = new(() =>
        SpeechSynthesizer.AllVoices.Select(v => new SayVoice(v.DisplayName, v.Language)).GroupBy(v => v.Name).Select(v => v.First()).ToList());

    /// <summary>Slow the first time; call it off the window's thread.</summary>
    public IReadOnlyList<SayVoice> Installed => installed.Value;

    /// <summary>Speaks `text` with the named voice ("" or one that's gone: Windows' default).</summary>
    public Task SpeakAsync(string text, string voice, CancellationToken cancel) => Task.Run(async () =>
    {
        if (Installed.Count == 0) throw new SpeechException("Windows has no voices installed");
        if (SayVoices.CannotRead(text, Installed)) throw new SpeechException(SayVoices.NoChineseVoice);
        using var synthesizer = new SpeechSynthesizer();
        synthesizer.Options.AppendedSilence = SpeechAppendedSilence.Min;
        if (voice.Length > 0 && SpeechSynthesizer.AllVoices.FirstOrDefault(v => v.DisplayName == voice) is { } chosen)
            synthesizer.Voice = chosen;

        using var stream = await synthesizer.SynthesizeTextToStreamAsync(text).AsTask(cancel);
        using var bytes = new MemoryStream();
        await stream.AsStreamForRead().CopyToAsync(bytes, 81920, cancel);
        var (rate, channels, pcm) = ReadWav(bytes.ToArray());

        var sink = makeSink(rate, channels);
        try
        {
            using var stopping = cancel.Register(sink.Stop);
            sink.Enqueue(pcm);
            await sink.FinishAsync();
        }
        finally { sink.Stop(); }
        cancel.ThrowIfCancellationRequested();
    }, cancel);

    /// <summary>The sample rate, channels and samples of a 16-bit PCM .wav file.</summary>
    public static (int Rate, int Channels, byte[] Pcm) ReadWav(byte[] wav)
    {
        int rate = 0, channels = 0;
        for (var at = 12; at + 8 <= wav.Length;)
        {
            var name = System.Text.Encoding.ASCII.GetString(wav, at, 4);
            var size = BitConverter.ToUInt32(wav, at + 4);
            at += 8;
            if (name == "fmt " && at + 16 <= wav.Length)
            {
                channels = BitConverter.ToUInt16(wav, at + 2);
                rate = BitConverter.ToInt32(wav, at + 4);
                if (BitConverter.ToUInt16(wav, at + 14) != 16) break;
            }
            if (name == "data" && rate > 0) return (rate, channels, wav.Skip(at).Take((int)Math.Min(wav.Length - at, (long)size)).ToArray());
            at = (int)Math.Min(int.MaxValue / 2, at + (long)size + (size & 1));
        }
        throw SpeechException.Playback("the built-in voice's audio format");
    }
}

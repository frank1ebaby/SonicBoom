// Timings-only speech log (~/.sonic-boom/logs/speech.log): engine, voice, length, delays and
// outcome. Never the spoken text. Past 1 MB it moves to speech.log.1 (one old file kept).

using System.Globalization;

namespace SonicBoom;

public sealed class SpeechLog(string path, long maxBytes = 1_000_000)
{
    private readonly Lock gate = new();
    public string Path => path;

    public void Write((string Name, string Value)[] fields)
    {
        var stamp = DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss", CultureInfo.InvariantCulture);
        var line = stamp + " " + string.Join(" ", fields.Select(f => $"{f.Name}={f.Value.Replace(' ', '_')}")) + "\n";
        lock (gate)
        {
            try
            {
                SonicBoomHome.EnsurePrivateFolder(System.IO.Path.GetDirectoryName(path)!);
                if (File.Exists(path) && new FileInfo(path).Length >= maxBytes) File.Move(path, path + ".1", overwrite: true);
                File.AppendAllText(path, line);
            }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException) { } // never stops speech
        }
    }
}

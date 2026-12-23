// Which Windows built-in voice speaks when a cloud voice fails (SayRunner.fallbackVoice on the Mac).

namespace SonicBoom;

/// <summary>An installed Windows voice: its name ("Microsoft Zira") and language ("en-US").</summary>
public sealed record SayVoice(string Name, string Language);

public static class SayVoices
{
    public static bool HasChinese(string text) =>
        text.Any(c => c is (>= '\u4E00' and <= '\u9FFF') or (>= '\u3400' and <= '\u4DBF'));

    private static bool IsChinese(SayVoice voice) => voice.Language.StartsWith("zh", StringComparison.OrdinalIgnoreCase);

    /// <summary>
    /// The voice chosen for the built-in engine ("" = Windows' default), unless the text has Chinese
    /// and that voice isn't Chinese; then an installed Chinese voice (zh-CN first).
    /// </summary>
    public static string Fallback(string text, string chosen, IReadOnlyList<SayVoice> installed)
    {
        if (!HasChinese(text)) return chosen;
        if (installed.FirstOrDefault(v => v.Name == chosen) is { } listed && IsChinese(listed)) return chosen;
        var chinese = installed.Where(IsChinese).ToList();
        return (chinese.FirstOrDefault(v => v.Language.Equals("zh-CN", StringComparison.OrdinalIgnoreCase))
                ?? chinese.FirstOrDefault())?.Name ?? chosen;
    }

    /// <summary>
    /// True if nothing installed can read this text: it is Chinese through and through, and Windows
    /// has no Chinese voice (they come with the language pack). Better a clear error than silence.
    /// </summary>
    public static bool CannotRead(string text, IReadOnlyList<SayVoice> installed) =>
        HasChinese(text) && !installed.Any(IsChinese) && !text.Any(c => c is (>= 'a' and <= 'z') or (>= 'A' and <= 'Z') or (>= '0' and <= '9'));

    public const string NoChineseVoice =
        "Windows has no Chinese voice installed: add one in Windows Settings > Time & language > Speech";
}

// Characters as people count them: an emoji, a flag or an accented letter is one, however many codes
// it takes. Swift does this by itself; the .NET Framework doesn't know about emoji sequences, so the
// rules of Unicode's UAX #29 are here (without its extra rules for Indic scripts).

using System.Globalization;

namespace SonicBoom;

public static class Characters
{
    public static int Count(string text) => Split(text).Count();

    public static IEnumerable<string> Split(string text)
    {
        var start = 0;
        var before = Kind.Control;
        int flags = 0;
        var emoji = 0; // 1: an emoji, then only marks; 2: and then one joiner, so another emoji may follow
        for (var i = 0; i < text.Length;)
        {
            var code = CodeAt(text, i, out var length);
            var kind = KindOf(text, i, code);
            var joins = i > start && Joins(before, kind, flags, emoji);
            if (!joins && i > start)
            {
                yield return text.Substring(start, i - start);
                start = i;
            }
            if (!joins) (flags, emoji) = (0, 0);
            if (kind == Kind.Flag) flags++;
            emoji = kind switch
            {
                Kind.Emoji => 1,
                Kind.Mark when emoji == 1 => 1,
                Kind.Joiner when emoji == 1 => 2,
                _ => 0,
            };
            before = kind;
            i += length;
        }
        if (start < text.Length) yield return text.Substring(start);
    }

    /// <summary>The Unicode codes in `text`. Half of a broken pair comes out as it is.</summary>
    public static IEnumerable<int> Codes(string text)
    {
        for (var i = 0; i < text.Length;)
        {
            yield return CodeAt(text, i, out var length);
            i += length;
        }
    }

    public static bool IsValid(long code) => code is >= 0 and < 0xD800 or > 0xDFFF and <= 0x10FFFF;

    /// <summary>Emoji and pictures, and signs that turn into one when styled (©, ▶).</summary>
    public static bool IsPicture(int v) =>
        v is >= 0x1F000 and <= 0x1FAFF and not (>= 0x1F1E6 and <= 0x1F1FF) and not (>= 0x1F3FB and <= 0x1F3FF)
            or (>= 0x2600 and <= 0x27BF) || CanBeEmoji(v);

    /// <summary>Unicode's Emoji_Presentation characters outside the ranges that are emoji throughout.</summary>
    public static bool IsColorfulByDefault(int v) =>
        v is 0x231A or 0x231B or (>= 0x23E9 and <= 0x23EC) or 0x23F0 or 0x23F3 or 0x25FD or 0x25FE
            or 0x2B1B or 0x2B1C or 0x2B50 or 0x2B55;

    /// <summary>Other Unicode Emoji characters, which are emoji only when styled as one (©️, ▶️). Digits, # and * too, in 1️⃣.</summary>
    public static bool CanBeEmoji(int v) =>
        v is 0xA9 or 0xAE or 0x203C or 0x2049 or 0x2122 or 0x2139
            or (>= 0x2194 and <= 0x2199) or 0x21A9 or 0x21AA or 0x2328 or 0x23CF or (>= 0x23E9 and <= 0x23F3)
            or (>= 0x23F8 and <= 0x23FA) or 0x24C2 or 0x25AA or 0x25AB or 0x25B6 or 0x25C0
            or (>= 0x25FB and <= 0x25FE) or 0x2934 or 0x2935 or (>= 0x2B05 and <= 0x2B07)
            or 0x3030 or 0x303D or 0x3297 or 0x3299 || IsColorfulByDefault(v);

    private enum Kind { Other, Control, Return, LineFeed, Mark, SpacingMark, Joiner, Flag, Emoji, Lead, Vowel, Tail, LeadVowel, LeadVowelTail }

    private static bool Joins(Kind before, Kind now, int flags, int emoji) => (before, now) switch
    {
        (Kind.Return, Kind.LineFeed) => true,
        (Kind.Control or Kind.Return or Kind.LineFeed, _) or (_, Kind.Control or Kind.Return or Kind.LineFeed) => false,
        (_, Kind.Mark or Kind.SpacingMark or Kind.Joiner) => true,
        (Kind.Joiner, Kind.Emoji) => emoji == 2,
        (Kind.Flag, Kind.Flag) => flags % 2 == 1,
        // Korean syllables written as separate letters
        (Kind.Lead, Kind.Lead or Kind.Vowel or Kind.LeadVowel or Kind.LeadVowelTail) => true,
        (Kind.LeadVowel or Kind.Vowel, Kind.Vowel or Kind.Tail) => true,
        (Kind.LeadVowelTail or Kind.Tail, Kind.Tail) => true,
        _ => false,
    };

    private static Kind KindOf(string text, int at, int v)
    {
        if (v is >= 0x20 and < 0x7F) return Kind.Other; // most text
        if (v == '\r') return Kind.Return;
        if (v == '\n') return Kind.LineFeed;
        if (v == 0x200D) return Kind.Joiner;
        if (v is 0x200C or 0xFF9E or 0xFF9F or (>= 0x1F3FB and <= 0x1F3FF) or (>= 0xE0020 and <= 0xE007F)) return Kind.Mark;
        if (v is 0x0E33 or 0x0EB3) return Kind.SpacingMark; // Thai and Lao am
        if (v is >= 0x1F1E6 and <= 0x1F1FF) return Kind.Flag;
        if (IsPicture(v)) return Kind.Emoji;
        if (v is >= 0x1100 and <= 0x115F or >= 0xA960 and <= 0xA97C) return Kind.Lead;
        if (v is >= 0x1160 and <= 0x11A7 or >= 0xD7B0 and <= 0xD7C6) return Kind.Vowel;
        if (v is >= 0x11A8 and <= 0x11FF or >= 0xD7CB and <= 0xD7FB) return Kind.Tail;
        if (v is >= 0xAC00 and <= 0xD7A3) return (v - 0xAC00) % 28 == 0 ? Kind.LeadVowel : Kind.LeadVowelTail;
        return CharUnicodeInfo.GetUnicodeCategory(text, at) switch
        {
            UnicodeCategory.NonSpacingMark or UnicodeCategory.EnclosingMark => Kind.Mark,
            UnicodeCategory.SpacingCombiningMark => Kind.SpacingMark,
            UnicodeCategory.Control or UnicodeCategory.Format or UnicodeCategory.LineSeparator
                or UnicodeCategory.ParagraphSeparator or UnicodeCategory.Surrogate => Kind.Control,
            _ => Kind.Other,
        };
    }

    private static int CodeAt(string text, int at, out int length)
    {
        length = char.IsHighSurrogate(text[at]) && at + 1 < text.Length && char.IsLowSurrogate(text[at + 1]) ? 2 : 1;
        return length == 2 ? char.ConvertToUtf32(text[at], text[at + 1]) : text[at];
    }
}

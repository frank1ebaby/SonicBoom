// Turns agent text into something pleasant to hear. A port of app/Speech/TextCleaner.swift: same
// rules, same order, and the same test cases (tests/CoreTests). Change both together.

using System.Globalization;
using System.Text;
using System.Text.RegularExpressions;

namespace SonicBoom;

public static class TextCleaner
{
    public static string Clean(string text)
    {
        // Windows line endings first, so the line-by-line rules see the same text as on the Mac.
        var result = text.Replace("\r\n", "\n").Replace('\r', '\n');
        result = Apply(BlockRules, result);
        result = DecodeEntities(result);
        result = Apply(MarkdownRules, result);
        result = DropEmojiAndSymbols(result);
        return Apply(TidyRules, result).Trim();
    }

    /// <summary>Length as people count it (an emoji or an accented letter is one), as on the Mac.</summary>
    public static int CharacterCount(string text) => new StringInfo(text).LengthInTextElements;

    // Rules

    private static string Apply((Regex Pattern, string Replacement)[] rules, string text)
    {
        foreach (var (pattern, replacement) in rules) text = pattern.Replace(text, replacement);
        return text;
    }

    private static (Regex, string) Rule(string pattern, string replacement, RegexOptions options = RegexOptions.None) =>
        (new Regex(pattern, options | RegexOptions.CultureInvariant), replacement);

    /// <summary>HTML tags that agents and markdown use. Only these are removed, so List&lt;String&gt; stays.</summary>
    private const string HtmlTags = "a|abbr|b|big|blockquote|br|center|code|del|details|div|em|font|h[1-6]|hr|i|img|ins|kbd|li|mark|ol|p|pre|s|section|small|span|strike|strong|sub|summary|sup|table|tbody|td|th|thead|tr|u|ul";

    /// <summary>.NET has no \p{Han}: the blocks Chinese text uses.</summary>
    private const string Han = @"[\u2E80-\u2FDF\u3005\u3007\u3021-\u3029\u3400-\u4DBF\u4E00-\u9FFF\uF900-\uFAFF]";

    private static readonly (Regex, string)[] BlockRules =
    [
        Rule("```.*?```", " ", RegexOptions.Singleline),
        Rule("~~~.*?~~~", " ", RegexOptions.Singleline),
        Rule("<!--.*?-->", " ", RegexOptions.Singleline),             // HTML comments
        Rule(@"!\[([^\]]*)\]\([^)]*\)", "$1"),                        // images → alt text
        Rule(@"\[([^\]]+)\]\([^)]*\)", "$1"),                         // links → link text
        Rule(@"https?://\S+", "link"),
        Rule(@"\[\^[^\]\s]+\]:?", ""),                                // footnote marks
        Rule($@"</?(?:{HtmlTags})\b[^<>]*/?>", " ", RegexOptions.IgnoreCase),
    ];

    private static readonly (Regex, string)[] MarkdownRules =
    [
        Rule("`", ""),
        Rule(@"\*+", ""),                                             // bold, italic
        Rule("~~", ""),                                               // strikethrough
        Rule("~(?!/)", ""),                                           // ~ kept in ~/path
        Rule(@"(?<=[\p{L}\p{N}])_+(?=[\p{L}\p{N}])", " "),            // snake_case → snake case
        Rule("_+", ""),                                               // _italic_, __bold__
        Rule(@"^\s{0,3}#{1,6}\s*", "", RegexOptions.Multiline),       // headings
        Rule(@"^\s{0,3}>\s?", "", RegexOptions.Multiline),            // quotes
        Rule(@"^\s{0,3}[-*+]\s+", "", RegexOptions.Multiline),        // bullets
        Rule(@"^\s{0,3}\d+\.\s+", "", RegexOptions.Multiline),        // numbered lists
        Rule(@"^\s{0,3}\[[ xX]\]\s+", "", RegexOptions.Multiline),    // task checkboxes
        Rule(@"^\s*\|?[-:| ]+\|?\s*$", " ", RegexOptions.Multiline),  // table rules, ---
        Rule(@"\|", " "),
    ];

    private static readonly (Regex, string)[] TidyRules =
    [
        Rule(@"([!?！？])\1+", "$1"),                                  // !!! → !
        Rule(@"\.{4,}", "..."),
        Rule(@"([-=#@^<>|\\/~_])\1+", " "),                           // ---- ==== #### @@@@
        Rule(@"\(\s*\)", " "),                                        // () left by f() or an emoji
        Rule(@"\s+", " "),
        Rule(@"\s+([,.;:!?])(?=\s|$)", "$1"),                         // "Done 🚀, ok" → "Done, ok"
        Rule(@"\s+([，。、；：！？])", "$1"),
        Rule($@"(?<={Han})\s+(?={Han})", ""),                         // no gaps inside Chinese
    ];

    // Entities

    private static readonly Dictionary<string, string> NamedEntities = new()
    {
        ["amp"] = "&", ["lt"] = "<", ["gt"] = ">", ["quot"] = "\"", ["apos"] = "'", ["nbsp"] = " ",
    };

    private static readonly Regex Entity = new("&(#[0-9]{1,7}|#[xX][0-9a-fA-F]{1,6}|[a-zA-Z]+);", RegexOptions.CultureInvariant);

    private static string DecodeEntities(string text) => Entity.Replace(text, match =>
    {
        var name = match.Groups[1].Value;
        if (name[0] != '#') return NamedEntities.GetValueOrDefault(name.ToLowerInvariant()) ?? match.Value;
        var hex = name[1] is 'x' or 'X';
        var parsed = uint.TryParse(name.AsSpan(hex ? 2 : 1), hex ? NumberStyles.AllowHexSpecifier : NumberStyles.None,
                                   CultureInfo.InvariantCulture, out var value);
        return parsed && Rune.TryCreate(value, out var rune) ? rune.ToString() : match.Value;
    });

    // Emoji and symbols

    /// <summary>Characters that join or style emoji; spoken text never needs them on their own.</summary>
    private static bool IsEmojiPart(int v) =>
        v is 0x200D or 0xFE0E or 0xFE0F or 0x20E3 or (>= 0x1F3FB and <= 0x1F3FF) or (>= 0xE0020 and <= 0xE007F);

    /// <summary>Unicode's Emoji_Presentation characters outside the ranges <see cref="IsEmoji"/> covers whole.</summary>
    private static bool IsColorfulByDefault(int v) =>
        v is 0x231A or 0x231B or (>= 0x23E9 and <= 0x23EC) or 0x23F0 or 0x23F3 or 0x25FD or 0x25FE
            or 0x2B1B or 0x2B1C or 0x2B50 or 0x2B55;

    /// <summary>Other Unicode Emoji characters, which are emoji only when styled as one (1️⃣, ©️, ▶️).</summary>
    private static bool CanBeEmoji(int v) =>
        v is '#' or '*' or (>= '0' and <= '9') or 0xA9 or 0xAE or 0x203C or 0x2049 or 0x2122 or 0x2139
            or (>= 0x2194 and <= 0x2199) or 0x21A9 or 0x21AA or 0x2328 or 0x23CF or (>= 0x23E9 and <= 0x23F3)
            or (>= 0x23F8 and <= 0x23FA) or 0x24C2 or 0x25AA or 0x25AB or 0x25B6 or 0x25C0
            or (>= 0x25FB and <= 0x25FE) or 0x2934 or 0x2935 or (>= 0x2B05 and <= 0x2B07)
            or 0x3030 or 0x303D or 0x3297 or 0x3299 || IsColorfulByDefault(v);

    /// <summary>One whole emoji, judged per user-visible character, so a family or a flag goes in one piece.</summary>
    private static bool IsEmoji(string element)
    {
        Rune? first = null;
        var single = true;
        foreach (var rune in element.EnumerateRunes())
        {
            if (first is null) first = rune; else single = false;
            if (IsColorfulByDefault(rune.Value)) return true;
            // Symbols and pictographs, dingbats.
            if (rune.Value is (>= 0x1F000 and <= 0x1FAFF) or (>= 0x2600 and <= 0x27BF)) return true;
            if (!single && IsEmojiPart(rune.Value) && CanBeEmoji(first.Value.Value)) return true;
        }
        return false;
    }

    /// <summary>Drawing and list symbols with nothing to say: read as a gap.</summary>
    private static bool IsSilentSymbol(int v) =>
        v is (>= 0x2500 and <= 0x25FF) or 0x2022 or 0x2023 or 0x2043 or 0x2219 or 0x00B7 or (>= 0xFE30 and <= 0xFE4F);

    /// <summary>Invisible characters that only get in the way.</summary>
    private static bool IsInvisible(int v) => v is 0x200B or 0x2060 or 0xFEFF or 0x00AD || IsEmojiPart(v);

    private static string DropEmojiAndSymbols(string text)
    {
        var result = new StringBuilder(text.Length);
        var elements = StringInfo.GetTextElementEnumerator(text);
        while (elements.MoveNext())
        {
            var element = elements.GetTextElement();
            if (IsEmoji(element)) { result.Append(' '); continue; }
            foreach (var rune in element.EnumerateRunes())
            {
                if (IsSilentSymbol(rune.Value)) result.Append(' ');
                else if (!IsInvisible(rune.Value)) result.Append(rune.ToString());
            }
        }
        return result.ToString();
    }
}

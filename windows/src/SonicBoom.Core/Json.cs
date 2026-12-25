// The little JSON that Sonic Boom needs: its settings, the boom ↔ app messages, saved keys, the
// speech services' messages and GitHub's list of releases. The .NET Framework has no small JSON reader of its own.

using System.Collections;
using System.Globalization;
using System.Text;

namespace SonicBoom;

/// <summary>Objects are Dictionary&lt;string, object?&gt;, arrays List&lt;object?&gt;, numbers double.</summary>
public static class Json
{
    private const int MaxDepth = 32;

    /// <summary>Throws FormatException for anything that isn't exactly one JSON value.</summary>
    public static object? Parse(string text)
    {
        var at = 0;
        var value = Value(text, ref at, 0);
        Space(text, ref at);
        return at == text.Length ? value : throw Bad(at);
    }

    /// <summary>The object in `text`, or null if it is anything else.</summary>
    public static Dictionary<string, object?>? ParseObject(string text)
    {
        try { return Parse(text) as Dictionary<string, object?>; } catch (FormatException) { return null; }
    }

    /// <summary>One line, or indented. Null values in objects are left out.</summary>
    public static string Write(object? value, bool indented = false)
    {
        var result = new StringBuilder();
        Write(result, value, indented ? 0 : -1);
        return result.ToString();
    }

    private static void Write(StringBuilder to, object? value, int indent)
    {
        switch (value)
        {
            case null: to.Append("null"); break;
            case bool yes: to.Append(yes ? "true" : "false"); break;
            case string text: Quote(to, text); break;
            case int or long or double: to.Append(Convert.ToString(value, CultureInfo.InvariantCulture)); break;
            case IEnumerable<KeyValuePair<string, object?>> pairs:
                to.Append('{');
                var first = true;
                foreach (var pair in pairs)
                {
                    if (pair.Value is null) continue;
                    if (!first) to.Append(',');
                    first = false;
                    if (indent >= 0) to.Append('\n').Append(' ', (indent + 1) * 2);
                    Quote(to, pair.Key);
                    to.Append(indent >= 0 ? ": " : ":");
                    Write(to, pair.Value, indent >= 0 ? indent + 1 : -1);
                }
                if (indent >= 0 && !first) to.Append('\n').Append(' ', indent * 2);
                to.Append('}');
                break;
            case IDictionary map:
                Write(to, map.Keys.Cast<string>().Select(k => new KeyValuePair<string, object?>(k, map[k])), indent); break;
            case IEnumerable list:
                to.Append('[');
                var any = false;
                foreach (var item in list)
                {
                    if (any) to.Append(indent >= 0 ? ", " : ",");
                    any = true;
                    Write(to, item, -1);
                }
                to.Append(']');
                break;
            default: throw new ArgumentException($"no JSON for {value.GetType()}");
        }
    }

    private static void Quote(StringBuilder to, string text)
    {
        to.Append('"');
        for (var i = 0; i < text.Length; i++)
        {
            var c = text[i];
            if (c is '"' or '\\') to.Append('\\').Append(c);
            else if (char.IsHighSurrogate(c) && i + 1 < text.Length && char.IsLowSurrogate(text[i + 1])) to.Append(c).Append(text[++i]);
            else if (c < ' ' || c is '\u2028' or '\u2029' || char.IsSurrogate(c)) to.Append("\\u").Append(((int)c).ToString("x4", CultureInfo.InvariantCulture));
            else to.Append(c);
        }
        to.Append('"');
    }

    private static object? Value(string text, ref int at, int depth)
    {
        if (depth > MaxDepth) throw Bad(at);
        Space(text, ref at);
        switch (Peek(text, at))
        {
            case '{':
                var map = new Dictionary<string, object?>();
                at++;
                Space(text, ref at);
                if (Peek(text, at) == '}') { at++; return map; }
                while (true)
                {
                    Space(text, ref at);
                    if (Peek(text, at) != '"') throw Bad(at);
                    var key = Quoted(text, ref at);
                    Space(text, ref at);
                    Take(text, ref at, ":");
                    map[key] = Value(text, ref at, depth + 1);
                    if (!More(text, ref at, '}')) return map;
                }
            case '[':
                var list = new List<object?>();
                at++;
                Space(text, ref at);
                if (Peek(text, at) == ']') { at++; return list; }
                while (true)
                {
                    list.Add(Value(text, ref at, depth + 1));
                    if (!More(text, ref at, ']')) return list;
                }
            case '"': return Quoted(text, ref at);
            case 't': Take(text, ref at, "true"); return true;
            case 'f': Take(text, ref at, "false"); return false;
            case 'n': Take(text, ref at, "null"); return null;
            default:
                var start = at;
                while (at < text.Length && text[at] is >= '0' and <= '9' or '-' or '+' or '.' or 'e' or 'E') at++;
                return double.TryParse(text.Substring(start, at - start), NumberStyles.Float, CultureInfo.InvariantCulture, out var number)
                    ? number : throw Bad(start);
        }
    }

    /// <summary>After an item: true for a comma, false for the closing bracket.</summary>
    private static bool More(string text, ref int at, char close)
    {
        Space(text, ref at);
        var c = Peek(text, at++);
        return c == ',' || (c == close ? false : throw Bad(at - 1));
    }

    private static string Quoted(string text, ref int at)
    {
        var result = new StringBuilder();
        for (at++; at < text.Length; at++)
        {
            var c = text[at];
            if (c == '"') { at++; return result.ToString(); }
            if (c < ' ') break;
            if (c != '\\') { result.Append(c); continue; }
            switch (Peek(text, ++at))
            {
                case 'n': result.Append('\n'); break;
                case 't': result.Append('\t'); break;
                case 'r': result.Append('\r'); break;
                case 'b': result.Append('\b'); break;
                case 'f': result.Append('\f'); break;
                case '"': case '\\': case '/': result.Append(text[at]); break;
                case 'u' when at + 4 < text.Length && ushort.TryParse(text.Substring(at + 1, 4), NumberStyles.AllowHexSpecifier, CultureInfo.InvariantCulture, out var code):
                    result.Append((char)code);
                    at += 4;
                    break;
                default: throw Bad(at);
            }
        }
        throw Bad(at);
    }

    private static char Peek(string text, int at) => at < text.Length ? text[at] : '\0';
    private static void Space(string text, ref int at) { while (at < text.Length && text[at] is ' ' or '\n' or '\r' or '\t') at++; }
    private static void Take(string text, ref int at, string word)
    {
        if (string.CompareOrdinal(text, at, word, 0, word.Length) != 0) throw Bad(at);
        at += word.Length;
    }
    private static FormatException Bad(int at) => new($"not JSON, at {at}");
}

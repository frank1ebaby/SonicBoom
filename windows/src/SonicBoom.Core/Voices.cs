// Saved voices and their names (SavedVoices and VoiceNames in app/Settings.swift).

namespace SonicBoom;

/// <summary>Names shown for voices instead of their IDs: typed in Settings, or looked up from ElevenLabs.</summary>
public static class VoiceNames
{
    public const int MaxLength = 40;

    /// <summary>A name as stored: trimmed, on one line, capped; null when blank.</summary>
    public static string? Cleaned(string? name)
    {
        var flat = string.Join(" ", (name ?? "").Split(['\r', '\n', '\u2028', '\u2029', '\u0085'], StringSplitOptions.RemoveEmptyEntries)).Trim();
        return flat.Length == 0 ? null : string.Concat(Characters.Split(flat).Take(MaxLength));
    }

    /// <summary>Names of saved voices only; blank ones dropped.</summary>
    public static Dictionary<string, Dictionary<string, string>> Cleaned(Dictionary<string, Dictionary<string, string>> names, Dictionary<string, List<string>> saved)
    {
        var result = new Dictionary<string, Dictionary<string, string>>();
        foreach (var (engine, all) in names)
        {
            if (Engine.Parse(engine) is null || !saved.TryGetValue(engine, out var ids)) continue;
            var kept = all.Where(n => ids.Contains(n.Key) && Cleaned(n.Value) is not null).ToDictionary(n => n.Key, n => Cleaned(n.Value)!);
            if (kept.Count > 0) result[engine] = kept;
        }
        return result;
    }

    /// <summary>The ID a typed voice stands for: an ID as is, or the ID of the one voice with that name.</summary>
    public static string Resolve(string typed, IReadOnlyDictionary<string, string> named)
    {
        var text = typed.Trim();
        if (named.ContainsKey(text)) return text;
        var matches = named.Where(v => v.Value.Equals(text, StringComparison.CurrentCultureIgnoreCase)).Select(v => v.Key).Take(2).ToList();
        return matches.Count == 1 ? matches[0] : text;
    }
}

public static class SavedVoices
{
    /// <summary>Keeps settings.json small.</summary>
    public const int Limit = 50;

    /// <summary>What settings.json keeps as an engine's voice: nothing for a blank or default one.</summary>
    public static string? Stored(string voice, EngineKind kind) =>
        voice.Trim() is var id && (id.Length == 0 || id == kind.DefaultVoice()) ? null : id;

    /// <summary>Cloud engines only, without built-in voices or repeats; empty lists dropped.</summary>
    public static Dictionary<string, List<string>> Cleaned(Dictionary<string, List<string>> all)
    {
        var result = new Dictionary<string, List<string>>();
        foreach (var kind in Engine.Clouds)
        {
            var list = (all.GetValueOrDefault(kind.Id()) ?? []).Except(kind.BuiltInVoices().Select(v => v.Id)).ToList();
            if (list.Count > 0) result[kind.Id()] = list;
        }
        return result;
    }

    /// <summary>Why `id` can't be added to an engine's list, or null if it can.</summary>
    public static string? Refusal(string id, EngineKind kind, IReadOnlyList<string> list) =>
        kind == EngineKind.Say ? "The Windows built-in voice has its own menu of installed voices."
        : id.Length == 0 ? "Enter a voice ID."
        : id.Any(char.IsWhiteSpace) ? "Voice IDs have no spaces."
        : kind.BuiltInVoices().Any(v => v.Id == id) ? "That voice is built in; it's always in the list."
        : list.Contains(id) ? "That voice is already saved."
        : list.Count >= Limit ? $"You can save up to {Limit} voices per provider."
        : null;
}

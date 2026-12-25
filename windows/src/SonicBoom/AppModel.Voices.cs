// Saved voices and their names (Settings ▸ Voices), and what the window's Voice field makes of them.

namespace SonicBoom;

public sealed partial class AppModel
{
    public List<string> SavedVoicesOf(EngineKind kind) => store.Settings.SavedVoices.GetValueOrDefault(kind.Id()) ?? [];

    /// <summary>What the Voice list offers: the built-in voices, then the saved ones.</summary>
    private IEnumerable<string> VoiceChoices(EngineKind kind) => kind.BuiltInVoices().Select(v => v.Id).Concat(SavedVoicesOf(kind));

    /// <summary>Every named voice by ID: built-in names, then saved ones.</summary>
    private Dictionary<string, string> NamedVoices(EngineKind kind)
    {
        var all = kind.BuiltInVoices().ToDictionary(v => v.Id, v => v.Name);
        foreach (var (id, name) in store.Settings.VoiceNames.GetValueOrDefault(kind.Id()) ?? []) if (!all.ContainsKey(id)) all[id] = name;
        return all;
    }

    public string? VoiceName(string id, EngineKind kind) => NamedVoices(kind).GetValueOrDefault(id);
    /// <summary>The name, or the ID when it has none.</summary>
    public string DisplayVoice(string id, EngineKind kind) => VoiceName(id, kind) ?? id;
    /// <summary>"Bella (hpp4…)", for places that show both.</summary>
    public string VoiceWithId(string id, EngineKind kind) => VoiceName(id, kind) is { } name ? $"{name} ({id})" : id;

    /// <summary>The ID a typed voice stands for: an ID, or a voice's name.</summary>
    private string ResolveVoice(EngineKind kind, string typed) =>
        kind == EngineKind.Say ? SayVoices.Resolve(typed, installed) : VoiceNames.Resolve(typed, NamedVoices(kind));

    private bool IsNameTaken(string name, EngineKind kind, string? besides = null) =>
        NamedVoices(kind).Any(v => v.Key != besides && v.Value.Equals(name, StringComparison.CurrentCultureIgnoreCase));

    /// <summary>Names a saved voice; blank removes the name. Returns why it can't, or null.</summary>
    public string? RenameVoice(string id, string typed, EngineKind kind)
    {
        if (!SavedVoicesOf(kind).Contains(id)) return null;
        var name = VoiceNames.Cleaned(typed);
        if (name is not null && IsNameTaken(name, kind, besides: id)) return $"Another {kind.Provider()} voice is already called {name}.";
        SetVoiceName(id, name, kind);
        return null;
    }

    private void SetVoiceName(string id, string? name, EngineKind kind)
    {
        var names = SettingsStore.With(store.Settings.VoiceNames.GetValueOrDefault(kind.Id()) ?? [], id, name);
        store.Update(store.Settings with { VoiceNames = SettingsStore.With(store.Settings.VoiceNames, kind.Id(), names.Count == 0 ? null : names) });
        VoicesChanged();
    }

    private void SetSavedVoices(List<string> list, EngineKind kind) =>
        store.Update(store.Settings with { SavedVoices = SettingsStore.With(store.Settings.SavedVoices, kind.Id(), list.Count == 0 ? null : list) });

    private void VoicesChanged()
    {
        typedVoice = null;
        VoiceListChanged();
        Changed(nameof(VoiceHelp));
        foreach (var line in Lines) line.Refresh();
        SettingsChanged?.Invoke();
    }

    public void RemoveSavedVoice(string id, EngineKind kind)
    {
        SetSavedVoices(SavedVoicesOf(kind).Where(v => v != id).ToList(), kind);
        SetVoiceName(id, null, kind);
    }

    /// <summary>
    /// Adds a voice with an optional name. ElevenLabs is asked for the name, which also checks the ID;
    /// with no key yet the voice is saved unnamed. Returns whether it was added, and a refusal or note.
    /// </summary>
    public async Task<(bool Added, string? Message)> AddVoiceAsync(string typed, string typedName, EngineKind kind)
    {
        var id = typed.Trim();
        if (SavedVoices.Refusal(id, kind, SavedVoicesOf(kind)) is { } refusal) return (false, refusal);
        var name = VoiceNames.Cleaned(typedName);
        if (name is not null && IsNameTaken(name, kind)) return (false, $"Another {kind.Provider()} voice is already called {name}.");
        string? note = null;
        if (kind == EngineKind.ElevenLabs)
        {
            if (Credentials.Value(Credentials.ElevenLabsApiKey, keys) is { } key)
            {
                var found = await ElevenLabsVoices.LookUpAsync(id, key);
                if (found.Problem == ElevenLabsVoices.Problem.NotFound) return (false, found.Message);
                // Saved but unchecked: say so, so the user decides whether to keep it.
                if (found.Problem is not null) note = $"Saved without checking it with ElevenLabs. {found.Message} If it doesn't speak, remove it.";
                name = found.Name;
            }
            else note = "Saved without checking it with ElevenLabs. Add your ElevenLabs key, and it's checked and named.";
        }
        // The list may have changed while asking.
        if (SavedVoices.Refusal(id, kind, SavedVoicesOf(kind)) is { } late) return (false, late);
        SetSavedVoices([.. SavedVoicesOf(kind), id], kind);
        SetVoiceName(id, name is null ? null : FreeName(name, id, kind), kind);
        return (true, note);
    }

    /// <summary>A name for a looked-up voice that no other voice has ("Sarah 2").</summary>
    private string FreeName(string name, string id, EngineKind kind)
    {
        var free = name;
        for (var n = 2; IsNameTaken(free, kind, besides: id); n++) free = $"{name} {n}";
        return free;
    }

    /// <summary>Names saved ElevenLabs voices that have none yet (added before there was a key).</summary>
    public async Task NameElevenLabsVoicesAsync()
    {
        const EngineKind kind = EngineKind.ElevenLabs;
        if (Credentials.Value(Credentials.ElevenLabsApiKey, keys) is not { } key) return;
        foreach (var id in SavedVoicesOf(kind).Where(id => VoiceName(id, kind) is null))
        {
            var found = await ElevenLabsVoices.LookUpAsync(id, key);
            if (found.Name is { } name && VoiceName(id, kind) is null && SavedVoicesOf(kind).Contains(id)) SetVoiceName(id, FreeName(name, id, kind), kind);
        }
    }

    /// <summary>The Voice field's "?".</summary>
    public string VoiceHelp
    {
        get
        {
            var text = $"The voice {engine.Label()} speaks with. Default: {VoiceWithId(engine.DefaultVoice(), engine)}. Pick one from the list, or paste a voice ID; add and name voices in Settings ▸ Voices.";
            if (VoiceName(voice, engine) is not null) text += $"\n\nVoice ID in use: {voice}";
            return engine switch
            {
                EngineKind.Doubao => text + "\n\n" + Doubao3Engine.VoiceHint,
                EngineKind.Cloud => text + "\n\n" + Doubao3Engine.LegacyHint,
                EngineKind.ElevenLabs => text + "\n\nUse a voice from your own ElevenLabs account (My Voices). Free accounts can't use Voice Library voices through the API. The model is chosen in Settings ▸ TTS API Providers.",
                _ => text,
            };
        }
    }

    public const string CompactHelp = "Compact and Pin shrinks Sonic Boom to just the text box and pins it above other windows on every desktop, so you or an agent can reach it while working in other apps. Some full-screen apps, such as games, cover it. Press Expand to bring back the full window.";
}

// What the Settings window's repeating parts bind to: one section per provider for keys, and one per
// cloud engine for voices.

using System.Collections.ObjectModel;
using System.ComponentModel;

namespace SonicBoom;

public abstract class Section(AppModel model) : INotifyPropertyChanged
{
    protected AppModel Model => model;
    public event PropertyChangedEventHandler? PropertyChanged;
    /// <summary>Everything shown is read again.</summary>
    public virtual void Refresh() => Changed("");
    protected void Changed(string name) => PropertyChanged?.Invoke(this, new(name));
}

/// <summary>A provider's key: Save, Test and Remove.</summary>
public sealed class ProviderSection(AppModel model, EngineKind kind, string title, string? footer, params (string Label, EngineKind Kind)[] tests) : Section(model)
{
    /// <summary>A Test button.</summary>
    public sealed record Test(string Label, EngineKind Kind, bool CanTest)
    {
        public string Name => $"Test {Kind.Label()}";
        public string Hint => $"Speaks a short line with {Kind.Label()}.";
    }

    public EngineKind Kind => kind;
    public string Title => title;
    public string Id => kind.Provider();
    private string KeyVariable => Credentials.Names(kind)[0];
    private KeySource Source => Model.Source(kind);
    public string SourceText => "Key: " + Credentials.Label(Source.Id());
    public string SourceName => $"{title} {char.ToLowerInvariant(SourceText[0])}{SourceText[1..]}";
    public bool HasNoKey => Source == KeySource.None;
    public bool CanRemove => Source == KeySource.Saved;

    public string KeyName => $"{Id} API key";
    public string KeyId => $"{Id}Key";
    public string SaveName => $"Save {Id} keys";
    public string RemoveText => $"Remove Saved {Id} Key";
    public string RemoveHint => $"Removes the {Id} key saved in Settings. Environment variables are untouched.";
    /// <summary>In the empty key box: "Saved ••••1a2b".</summary>
    public string SavedHint => Model.SavedValue(KeyVariable) is { } key ? "Saved " + Credentials.Masked(key) : "";

    /// <summary>Doubao's Resource ID, for the legacy engine only.</summary>
    public bool HasResource => kind == EngineKind.Cloud;
    public string Resource { get; set; } = model.SavedValue(Credentials.DoubaoResourceId) ?? "";
    public string ResourceHint => Model.ShellValue(Credentials.DoubaoResourceId) ?? Credentials.DefaultResourceId;

    public bool HasModel => kind == EngineKind.ElevenLabs;
    public bool UsesFlash { get => Model.ElevenLabsModel == ElevenLabsModel.Flash; set { if (value) Model.ElevenLabsModel = ElevenLabsModel.Flash; } }
    public bool UsesMultilingual { get => Model.ElevenLabsModel == ElevenLabsModel.Multilingual; set { if (value) Model.ElevenLabsModel = ElevenLabsModel.Multilingual; } }

    private List<Test> shown = [];
    /// <summary>The same list while nothing changed, so a pressed Test button keeps the keyboard.</summary>
    public IEnumerable<Test> Tests
    {
        get
        {
            var now = tests.Select(t => new Test(t.Label, t.Kind, Model.Source(t.Kind) != KeySource.None)).ToList();
            return now.SequenceEqual(shown) ? shown : shown = now;
        }
    }
    public IEnumerable<AppModel.KeyMessage> Messages => new[] { kind }.Concat(tests.Select(t => t.Kind)).Distinct().Where(Model.KeyMessages.ContainsKey).Select(k => Model.KeyMessages[k]).ToList();

    public bool HasFooter => Footer is not null;
    public string? Footer => HasModel
        ? $"Use an API key from your ElevenLabs account (Developers ▸ API Keys). {Model.ElevenLabsModel.Label}: {Model.ElevenLabsModel.Note.ToLowerInvariant()}. Free accounts can only use their own voices through the API, not Voice Library voices."
        : footer;

    /// <summary>True if the typed key was saved, so its box can be cleared.</summary>
    public async Task<bool> SaveAsync(string key)
    {
        var values = new Dictionary<string, string> { [KeyVariable] = key };
        if (HasResource) values[Credentials.DoubaoResourceId] = Resource;
        if (!Credentials.IsComplete(kind, values)) { Model.ShowKeyMessage(kind, $"Enter the {Id} API key.", isError: true); return false; }
        var saved = await Model.SaveKeysAsync(kind, values);
        if (saved && kind == EngineKind.ElevenLabs) _ = Model.NameElevenLabsVoicesAsync();
        return saved;
    }

    public async Task RemoveAsync()
    {
        if (await Model.SaveKeysAsync(kind, [])) { Resource = ""; Refresh(); }
    }
}

/// <summary>A cloud engine's voices.</summary>
public sealed class VoiceSection : Section
{
    public sealed record BuiltIn(string Name, string Id, string Label);

    private string newId = "", newName = "";
    private string? message;
    private bool adding;

    public VoiceSection(AppModel model, EngineKind kind) : base(model)
    {
        Kind = kind;
        BuiltIns = kind.BuiltInVoices().Select(v => new BuiltIn(v.Name, v.Id, $"{v.Name} ({v.Id}), built-in {kind.Label()} voice")).ToList();
        Refresh();
    }

    public EngineKind Kind { get; }
    public string Title => Kind.Label();
    public string? Hint => Kind == EngineKind.Doubao ? Doubao3Engine.VoiceHint : null;
    public string Footer =>
        (Kind == EngineKind.ElevenLabs
            ? "Paste a voice ID from your ElevenLabs account (My Voices); its name comes from ElevenLabs. Free accounts can't use Voice Library voices through the API. "
            : "Give a voice a name to see it instead of its ID. ")
        + "Every voice here is offered in the window's Voice list, by name. Built-in voices can't be removed.";
    public List<BuiltIn> BuiltIns { get; }
    public ObservableCollection<SavedVoice> Saved { get; } = [];
    public string SavedName => $"Saved {Title} voices, {Saved.Count}";

    public bool TakesName => Kind != EngineKind.ElevenLabs;
    public string NewId { get => newId; set { newId = value; Message = null; } }
    public string NewName { get => newName; set { newName = value; Message = null; } }
    public string NewIdName => $"New {Title} voice ID";
    public string NewNameName => $"Name for the new {Title} voice";
    public string NewIdControl => $"New{Kind}Voice";
    public string NewNameControl => $"New{Kind}Name";
    public string AddControl => $"Add{Kind}Voice";
    public string AddName => $"Add {Title} voice";
    public string AddText => adding ? "Adding…" : "Add";
    public bool CanAdd => !adding;
    public string? Message { get => message; set { message = value; Changed(nameof(Message)); } }

    public override void Refresh()
    {
        var ids = Model.SavedVoicesOf(Kind);
        for (var i = Saved.Count - 1; i >= 0; i--) if (!ids.Contains(Saved[i].Id)) Saved.RemoveAt(i);
        foreach (var id in ids) if (Saved.All(s => s.Id != id)) Saved.Add(new(Model, this, id));
        foreach (var voice in Saved) voice.Refresh();
        Changed(nameof(SavedName));
    }

    public async Task AddAsync()
    {
        if (adding) return;
        SetAdding(true);
        var (added, note) = await Model.AddVoiceAsync(newId, TakesName ? newName : "", Kind);
        SetAdding(false);
        if (added)
        {
            newId = newName = "";
            Changed(nameof(NewId));
            Changed(nameof(NewName));
        }
        Message = note;
    }

    private void SetAdding(bool value)
    {
        adding = value;
        Changed(nameof(AddText));
        Changed(nameof(CanAdd));
    }
}

/// <summary>A saved voice: its name, which can be edited, and its ID.</summary>
public sealed class SavedVoice(AppModel model, VoiceSection section, string id) : INotifyPropertyChanged
{
    public event PropertyChangedEventHandler? PropertyChanged;
    private string typed = model.VoiceName(id, section.Kind) ?? "";
    private bool refused;

    public string Id => id;
    public string NameName => $"Name for {id}";
    public string RemoveName => $"Remove {model.DisplayVoice(id, section.Kind)} from {section.Title} voices";
    /// <summary>Keeps what's typed, also a name that was refused because another voice has it.</summary>
    public string Name
    {
        get => typed;
        set
        {
            typed = value;
            var refusal = model.RenameVoice(id, value, section.Kind);
            refused = refusal is not null;
            section.Message = refusal;
        }
    }

    public void Refresh()
    {
        var name = model.VoiceName(id, section.Kind);
        if (!refused && name != VoiceNames.Cleaned(typed)) typed = name ?? "";
        PropertyChanged?.Invoke(this, new(""));
    }

    public void Remove()
    {
        section.Message = null; // "already saved" no longer holds once it's gone
        model.RemoveSavedVoice(id, section.Kind);
    }
}

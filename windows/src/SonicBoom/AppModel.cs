// What the window shows and what `boom` asks for (BoomModel in app/SonicBoom.swift). Everything here
// runs on the window's thread. Keys are in AppModel.Keys.cs, voices in AppModel.Voices.cs and updates
// in AppModel.Updates.cs.

using System.Collections.ObjectModel;
using System.ComponentModel;
using System.Runtime.CompilerServices;
using System.Windows.Threading;

namespace SonicBoom;

public sealed partial class AppModel : INotifyPropertyChanged
{
    public const int HistoryLimit = 10;
    public const string SystemDefault = "System default";

    private readonly Dispatcher dispatcher = Dispatcher.CurrentDispatcher;
    private readonly SettingsStore store;
    private readonly CredentialStore credentials;
    private readonly WindowsVoice windowsVoice;
    private readonly SpeechController controller;
    private readonly BoomServer server;
    private readonly AppLog log;
    private readonly TaskCompletionSource<bool> ready = new();
    private IReadOnlyList<SayVoice> installed = [];

    public event PropertyChangedEventHandler? PropertyChanged;
    public SettingsStore Store => store;
    public ObservableCollection<SpokenLine> Lines { get; } = [];

    public AppModel(SonicBoomHome home, AppLog log)
    {
        this.log = log;
        store = new SettingsStore(home.SettingsPath);
        credentials = new CredentialStore(home);
        var testAudio = home.IsCustom ? Environment.GetEnvironmentVariable("SONIC_BOOM_TEST_AUDIO") : null;
        IAudioSink Sink(int rate, int channels) =>
            testAudio is null or "" ? new WavePlayer(rate, channels) : new FileSink(testAudio, rate);
        windowsVoice = new WindowsVoice(Sink);
        controller = new SpeechController(new SpeechLog(home.SpeechLogPath))
        {
            MakeSink = () => Sink(24_000, 1),
            MakeEngine = (kind, voice) => SonicBoom.Engine.Make(kind, voice, name => keys.GetValueOrDefault(name)),
            RunSay = windowsVoice.SpeakAsync,
            FallbackVoice = text => SayVoices.Fallback(text, store.Voice(EngineKind.Say), installed),
            OnStatus = LineChanged,
        };
        engine = SonicBoom.Engine.Parse(store.Settings.Engine) ?? EngineKind.Say;
        voice = store.Voice(engine);
        controller.SetMuted(store.Settings.Muted);
        server = new BoomServer(home.SocketPath, request => dispatcher.InvokeAsync(() => HandleAsync(request)).Task.Unwrap());
        try { server.Start(); }
        catch (Exception error)
        {
            log.Write($"boom socket: {error}");
            SetStatus("The boom command can't reach this window: " + error.Message, Tone.Error);
        }
        if (store.RecoveredFromBadFile)
            SetStatus("settings.json couldn't be read; it was kept as settings.json.bad and defaults are in use.", Tone.Error);
        cache = Updates.Load(updateCachePath = home.UpdateCachePath);
        updateFolder = home.UpdateFolder;
        InBackground(LoadAsync);
        InBackground(RunUpdateChecksAsync);
    }

    /// <summary>
    /// Runs on the window's thread once it is up, and stays there after each await (before that, an
    /// await would carry on elsewhere). An error is logged rather than lost.
    /// </summary>
    private void InBackground(Func<Task> work) => dispatcher.InvokeAsync(async () =>
    {
        try { await work(); }
        catch (Exception error) { log.Write($"unhandled: {error}"); }
    });

    /// <summary>Reads saved keys and installed voices once at launch, off the window's thread.</summary>
    private async Task LoadAsync()
    {
        shellKeys = Credentials.Variables.Select(n => (Name: n, Value: FromEnvironment(n))).Where(v => v.Value is not null).ToDictionary(v => v.Name, v => v.Value!);
        try { savedKeys = await Task.Run(credentials.Load); }
        catch (Win32Exception error)
        {
            log.Write($"credential manager: {error.Message}");
            SetStatus($"Couldn't read the keys saved in Settings ({error.Message}).", Tone.Error);
        }
        try
        {
            installed = await Task.Run(() => SayVoices.Sorted(windowsVoice.Installed, PreferredLanguages()));
            log.Write("voices: " + string.Join(", ", installed.Select(v => $"{v.Name} ({v.Language})")));
        }
        catch (Exception error) { log.Write($"voices: {error}"); }
        voicesLoaded = true;
        Changed(nameof(SayChoices));
        Changed(nameof(SayVoice));
        KeysChanged();
        if (StatusTone != Tone.Error) SetIdleStatus();
        ready.TrySetResult(true);
    }

    public void Shutdown()
    {
        controller.Stop();
        server.Dispose();
    }

    // What the window binds to

    public string[] EngineLabels { get; } = SonicBoom.Engine.All.Select(e => e.Label()).ToArray();
    public string[] CloudVoiceNames => VoiceChoices(engine).Select(id => DisplayVoice(id, engine)).ToArray();

    private EngineKind engine;
    public EngineKind Engine => engine;
    public bool IsSay => engine == EngineKind.Say;
    public bool IsCloud => !IsSay;
    public string EngineLabel
    {
        get => engine.Label();
        set
        {
            if (!SonicBoom.Engine.All.Any(e => e.Label() == value)) return;
            var next = SonicBoom.Engine.All.First(e => e.Label() == value);
            if (next == engine) return;
            engine = next;
            store.Update(store.Settings with { Engine = next.Id() });
            voice = store.Voice(next);
            typedVoice = null;
            VoiceListChanged();
            foreach (var name in new[] { nameof(EngineLabel), nameof(IsSay), nameof(IsCloud), nameof(SayChoices), nameof(SayVoice), nameof(VoiceHelp), nameof(NoteText), nameof(NoteWarns) })
                Changed(name);
        }
    }

    private string voice;
    private void SetVoice(string value)
    {
        voice = value;
        store.SetVoice(engine, value);
        Changed(nameof(VoiceHelp));
        Changed(nameof(NoteText));
        Changed(nameof(NoteWarns));
    }

    private string? typedVoice;
    /// <summary>The Voice field for a cloud engine: shows a name; an ID or a name can be typed, and the ID is kept.</summary>
    public string CloudVoice
    {
        // What's being typed stays as typed ("My " on the way to "My voice").
        get => typedVoice ?? DisplayVoice(voice, engine);
        set
        {
            if (!IsCloud || swappingVoices) return;
            typedVoice = value ?? "";
            SetVoice(ResolveVoice(engine, typedVoice));
        }
    }

    private bool swappingVoices;
    /// <summary>A new list blanks the Voice field for a moment, which must not count as choosing no voice.</summary>
    private void VoiceListChanged()
    {
        swappingVoices = true;
        Changed(nameof(CloudVoiceNames));
        swappingVoices = false;
        Changed(nameof(CloudVoice));
    }

    /// <summary>One line of the Windows voice menu, under its language.</summary>
    public sealed record SayChoice(string Id, string Name, string Group) { public override string ToString() => Name; }
    private static readonly SayChoice SystemDefaultChoice = new("", SystemDefault, "");
    private bool voicesLoaded;
    public List<SayChoice> SayChoices
    {
        get
        {
            var all = new List<SayChoice> { SystemDefaultChoice };
            // While the list loads, a saved name shows as is.
            if (IsSay && voice.Length > 0 && installed.All(v => v.Name != voice)) all.Add(new(voice, voicesLoaded ? $"{voice} (not installed)" : voice, ""));
            all.AddRange(installed.Select(v => new SayChoice(v.Name, v.Name, v.LanguageName)));
            return all;
        }
    }
    public SayChoice? SayVoice
    {
        get => IsSay ? SayChoices.First(c => c.Id == voice) : SystemDefaultChoice;
        set { if (IsSay && value is not null && value.Id != voice) SetVoice(value.Id); }
    }

    private static List<string> PreferredLanguages()
    {
        try
        {
            // "zh-Hans-CN" → "zh-CN", as the voices say it.
            return Windows.System.UserProfile.GlobalizationPreferences.Languages.Select(l => l.Split('-') is { Length: 3 } p ? $"{p[0]}-{p[2]}" : l).ToList();
        }
        catch (Exception) { return [System.Globalization.CultureInfo.CurrentUICulture.Name]; }
    }

    public bool Muted
    {
        get => controller.Muted;
        set
        {
            if (controller.Muted == value) return;
            controller.SetMuted(value);
            store.Update(store.Settings with { Muted = value });
            SetIdleStatus();
            foreach (var name in new[] { nameof(Muted), nameof(NoteText), nameof(NoteWarns) }) Changed(name);
        }
    }

    public bool Compact
    {
        get => store.Settings.Compact;
        set
        {
            if (store.Settings.Compact == value) return;
            store.Update(store.Settings with { Compact = value });
            Changed();
        }
    }

    private string draft = "";
    public string Draft
    {
        get => draft;
        set
        {
            draft = value;
            foreach (var name in new[] { nameof(Draft), nameof(CanSpeak), nameof(CountText), nameof(CountLabel), nameof(IsTooLong), nameof(NoteText), nameof(NoteWarns) })
                Changed(name);
        }
    }

    public bool CanSpeak => !string.IsNullOrWhiteSpace(draft);
    public bool IsSpeaking => Lines.Any(l => l.Status.State == LineState.Speaking);
    public bool HasLines => Lines.Count > 0;
    public bool IsTooLong => TextCleaner.CharacterCount(draft) > SpeechController.MaxCharacters;
    public string CountText => $"{TextCleaner.CharacterCount(draft)} / {SpeechController.MaxCharacters}";
    public string CountLabel => $"{TextCleaner.CharacterCount(draft)} of {SpeechController.MaxCharacters} characters"
                                + (IsTooLong ? ", too long: a short notice will be read" : "");

    private (string Text, bool Warns) Note =>
        Muted ? ("Muted: nothing will be spoken until Mute is turned off.", true)
        : IsCloud && Source(engine) == KeySource.None ? ($"No {engine.Label()} key yet: add one in Settings (Ctrl+,). Until then the Windows built-in voice speaks.", true)
        : IsCloud && voice.Length == 0 ? ("Enter a voice ID: pick one from the list or type it.", true)
        : IsTooLong ? ($"Too long: over {SpeechController.MaxCharacters} characters, so a short notice will be read instead.", true)
        : (engine.Note() + (IsSay ? "" : " · falls back to the Windows built-in voice if it fails"), false);
    public string NoteText => Note.Text;
    public bool NoteWarns => Note.Warns;

    public enum Tone { Ready, Speaking, Muted, Warning, Error }
    public string Status { get; private set; } = "Loading…";
    public string StatusLabel => "Status: " + Status;
    public Tone StatusTone { get; private set; }

    private void SetStatus(string text, Tone tone = Tone.Ready)
    {
        (Status, StatusTone) = (text, tone);
        foreach (var name in new[] { nameof(Status), nameof(StatusLabel), nameof(StatusTone) }) Changed(name);
    }
    private void SetIdleStatus()
    {
        if (Muted) SetStatus("Muted.", Tone.Muted); else SetStatus("Engine Ready.");
    }

    // Speaking

    /// <summary>Speaks the text box; it is cleared unless there was no voice to speak with.</summary>
    public void SpeakDraft()
    {
        if (CanSpeak && Start(draft, engine, voice, false).Result != "no-voice") Draft = "";
    }

    public void StopSpeaking() => controller.Stop();

    public void ClearHistory()
    {
        Lines.Clear();
        LinesChanged();
    }

    private (string Result, Guid Id) Start(string raw, EngineKind kind, string withVoice, bool fromBoom)
    {
        var text = raw.Trim();
        if (text.Length == 0) return ("empty", default);
        withVoice = withVoice.Trim();
        if (kind != EngineKind.Say && withVoice.Length == 0 && !controller.Muted)
        {
            SetStatus("Enter a voice ID.", Tone.Error);
            return ("no-voice", default);
        }
        switch (controller.Speak(text, kind, withVoice, out var id))
        {
            case SpeakResult.Muted:
                SetStatus("Muted. Unmute to speak.", Tone.Error);
                return ("muted", id);
            case SpeakResult.Empty:
                return ("empty", id);
        }
        var tooLong = TextCleaner.CharacterCount(TextCleaner.Clean(text)) > SpeechController.MaxCharacters;
        Lines.Insert(0, new SpokenLine(id, text, kind, () => withVoice.Length == 0 ? "system voice" : DisplayVoice(withVoice, kind), fromBoom, tooLong));
        while (Lines.Count > HistoryLimit) Lines.RemoveAt(Lines.Count - 1);
        LinesChanged();
        SetStatus(kind != EngineKind.Say && Source(kind) == KeySource.None
            ? $"Speaking via the Windows built-in voice: no {kind.Label()} key yet." : $"Speaking via {kind.Label()}.", Tone.Speaking);
        return ("accepted", id);
    }

    private void LineChanged(Guid id, LineStatus status)
    {
        if (Lines.FirstOrDefault(l => l.Id == id) is not { } line) return;
        line.Status = status;
        LinesChanged();
        if (status.State == LineState.Speaking) return;
        TestEnded(id, status);
        var newest = Lines[0].Id == id;
        if (status.State == LineState.Failed) SetStatus($"{line.Kind.Label()} failed.", Tone.Error);
        else if (newest && status.State == LineState.FellBack)
            SetStatus($"Spoken with the Windows built-in voice: {line.Kind.Label()} didn't work.", Tone.Warning);
        else if (newest && status.State == LineState.Spoken || status.State == LineState.Interrupted && !IsSpeaking) SetIdleStatus();
    }

    private void LinesChanged()
    {
        Changed(nameof(IsSpeaking));
        Changed(nameof(HasLines));
    }

    /// <summary>Requests from `boom`.</summary>
    private async Task<BoomReply> HandleAsync(BoomRequest request)
    {
        await ready.Task;
        return Answer(request) with { Update = UpdateForReply(isStatus: request.Cmd == "status") };
    }

    private BoomReply Answer(BoomRequest request)
    {
        switch (request.Cmd)
        {
            case "speak":
                var kind = SonicBoom.Engine.Parse(request.Engine) ?? engine;
                var with = request.Voice is { } typed ? ResolveVoice(kind, typed) : kind == engine ? voice : store.Voice(kind);
                return new(true) { Result = Start(request.Text ?? "", kind, with, true).Result };
            case "mute" or "unmute":
                Muted = request.Cmd == "mute";
                return new(true) { Muted = Muted };
            case "stop":
                controller.Stop();
                return new(true);
            case "status":
                return new(true)
                {
                    Engine = engine.Id(), Voice = voice, Muted = Muted, Compact = Compact,
                    Keys = SonicBoom.Engine.Clouds.ToDictionary(k => k.Id(), k => Source(k).Id()),
                    SavedVoices = store.Settings.SavedVoices, VoiceNames = SonicBoom.Engine.Clouds.ToDictionary(k => k.Id(), NamedVoices),
                    ElevenLabsModel = store.Settings.ElevenLabsModel,
                };
            default:
                return new(false) { Error = "bad request" };
        }
    }

    private void Changed([CallerMemberName] string? name = null) => PropertyChanged?.Invoke(this, new(name));
}

/// <summary>One message in Recent. Memory only: gone when the app quits.</summary>
public sealed class SpokenLine(Guid id, string text, EngineKind kind, Func<string> voice, bool fromBoom, bool tooLong) : INotifyPropertyChanged
{
    public event PropertyChangedEventHandler? PropertyChanged;
    public Guid Id => id;
    public string Text => text;
    public EngineKind Kind => kind;
    public bool FromBoom => fromBoom;
    public string Time { get; } = DateTime.Now.ToString("t");
    private LineStatus status;
    public LineStatus Status
    {
        get => status;
        set { status = value; Refresh(); }
    }
    /// <summary>A voice may have been renamed.</summary>
    public void Refresh() => PropertyChanged?.Invoke(this, new(""));
    public string Detail => $"{status.Label} · {kind.Label()} · {voice()}";
    public string? Reason => status.Reason;
    public string? TooLong => tooLong ? $"Over {SpeechController.MaxCharacters} characters: only “{SpeechController.TooLongNotice}” was read." : null;
    public AppModel.Tone Tone => status.State switch
    {
        LineState.Speaking => AppModel.Tone.Speaking,
        LineState.FellBack => AppModel.Tone.Warning,
        LineState.Failed => AppModel.Tone.Error,
        LineState.Interrupted => AppModel.Tone.Muted,
        _ => AppModel.Tone.Ready,
    };
    /// <summary>The whole row as one sentence, for screen readers and agents.</summary>
    public override string ToString() => $"{text}, {Detail}{(Reason is null ? "" : ", " + Reason)}{(TooLong is null ? "" : ", " + TooLong)}{(fromBoom ? ", boom" : "")}, {Time}";
}

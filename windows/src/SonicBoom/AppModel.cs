// What the window shows and what `boom` asks for (BoomModel in app/SonicBoom.swift). Everything here
// runs on the window's thread.

using System.Collections.ObjectModel;
using System.ComponentModel;
using System.Runtime.CompilerServices;
using System.Windows.Threading;

namespace SonicBoom;

public sealed class AppModel : INotifyPropertyChanged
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
    private readonly HashSet<Guid> keyTests = [];
    private Dictionary<string, string> savedKeys = [];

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
            MakeEngine = (kind, voice) => SonicBoom.Engine.Make(kind, voice, Key),
            RunSay = windowsVoice.SpeakAsync,
            FallbackVoice = text => SayVoices.Fallback(text, store.Voice(EngineKind.Say), windowsVoice.Installed),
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
        _ = LoadAsync();
    }

    /// <summary>Reads saved keys and installed voices once at launch, off the window's thread.</summary>
    private async Task LoadAsync()
    {
        try { savedKeys = await Task.Run(credentials.Load); }
        catch (Win32Exception error)
        {
            log.Write($"credential manager: {error.Message}");
            SetStatus($"Couldn't read the keys saved in Settings ({error.Message}).", Tone.Error);
        }
        try
        {
            var voices = await Task.Run(() => windowsVoice.Installed);
            log.Write("voices: " + string.Join(", ", voices.Select(v => $"{v.Name} ({v.Language})")));
            SayVoiceNames = [SystemDefault, .. voices.Select(v => v.Name)];
        }
        catch (Exception error) { log.Write($"voices: {error}"); }
        Changed(nameof(SayVoiceNames));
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
    public string[] SayVoiceNames { get; private set; } = [SystemDefault];
    public string[] CloudVoiceNames => engine.BuiltInVoices().Values.ToArray();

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
            foreach (var name in new[] { nameof(EngineLabel), nameof(IsSay), nameof(IsCloud), nameof(CloudVoiceNames), nameof(CloudVoice), nameof(SayVoice), nameof(NoteText), nameof(NoteWarns) })
                Changed(name);
        }
    }

    private string voice;
    private void SetVoice(string value)
    {
        voice = value;
        store.SetVoice(engine, value);
        Changed(nameof(NoteText));
        Changed(nameof(NoteWarns));
    }

    /// <summary>The Voice field for a cloud engine: shows a name; an ID or a name can be typed.</summary>
    public string CloudVoice
    {
        get => engine.DisplayVoice(voice);
        set { if (IsCloud) SetVoice(engine.ResolveVoice(value ?? "")); }
    }

    public string? SayVoice
    {
        get => IsSay && voice.Length > 0 && SayVoiceNames.Contains(voice) ? voice : SystemDefault;
        set { if (IsSay && value is not null) SetVoice(value == SystemDefault ? "" : value); }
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
        : IsCloud && KeySource == "none" ? ($"No {engine.Label()} key yet: add one in Settings (Ctrl+,). Until then the Windows built-in voice speaks.", true)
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

    // Keys

    /// <summary>A key saved in Settings, or else an environment variable (the Mac reads ~/.zshrc).</summary>
    private string? Key(string name) => Saved(name) ?? FromEnvironment(name);
    private string? Saved(string name) => savedKeys.GetValueOrDefault(name) is { Length: > 0 } key ? key : null;
    private static string? FromEnvironment(string name) =>
        new[] { Environment.GetEnvironmentVariable(name), Environment.GetEnvironmentVariable(name, EnvironmentVariableTarget.User) }
            .Select(v => v?.Trim()).FirstOrDefault(v => !string.IsNullOrEmpty(v));

    public string KeySource => Saved(SonicBoom.Engine.DeepSeekKey) is not null ? "saved"
        : FromEnvironment(SonicBoom.Engine.DeepSeekKey) is not null ? "shell" : "none";
    public bool HasSavedKey => KeySource == "saved";
    public string KeyText => "Key: " + KeySource switch
    {
        "saved" => $"saved in Settings (••••{Saved(SonicBoom.Engine.DeepSeekKey)![^4..]})",
        "shell" => "from an environment variable",
        _ => "not set",
    };
    public string KeyMessage { get; private set; } = "";

    /// <summary>Saves the DeepSeek key in Credential Manager; null removes it.</summary>
    public async Task SaveKeyAsync(string? key)
    {
        if (key is { Length: < 8 }) { ShowKeyMessage("That doesn't look like a whole key."); return; }
        try
        {
            savedKeys = await Task.Run(() =>
            {
                var all = credentials.Load(); // read again, so other keys are kept
                if (key is null) all.Remove(SonicBoom.Engine.DeepSeekKey); else all[SonicBoom.Engine.DeepSeekKey] = key;
                credentials.Save(all);
                return all;
            });
            ShowKeyMessage(key is null ? "Removed the saved DeepSeek key." : "Saved to Windows Credential Manager.");
        }
        catch (Win32Exception error) { ShowKeyMessage($"Couldn't save: {error.Message}"); }
        KeysChanged();
    }

    public void TestKey()
    {
        if (KeySource == "none") { ShowKeyMessage("No key yet: save one first."); return; }
        var (result, id) = Start("This is DeepSeek, ready to speak.", EngineKind.DeepSeek, store.Voice(EngineKind.DeepSeek), false);
        if (result == "accepted") keyTests.Add(id);
        ShowKeyMessage(result == "muted" ? "Muted: turn off Mute to test." : "");
    }

    private void ShowKeyMessage(string text) { KeyMessage = text; Changed(nameof(KeyMessage)); }
    private void KeysChanged()
    {
        foreach (var name in new[] { nameof(KeySource), nameof(HasSavedKey), nameof(KeyText), nameof(NoteText), nameof(NoteWarns) }) Changed(name);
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
        Lines.Insert(0, new SpokenLine(id, text, kind, withVoice.Length == 0 ? "system voice" : withVoice, fromBoom, tooLong));
        while (Lines.Count > HistoryLimit) Lines.RemoveAt(Lines.Count - 1);
        LinesChanged();
        SetStatus(kind != EngineKind.Say && KeySource == "none"
            ? $"Speaking via the Windows built-in voice: no {kind.Label()} key yet." : $"Speaking via {kind.Label()}.", Tone.Speaking);
        return ("accepted", id);
    }

    private void LineChanged(Guid id, LineStatus status)
    {
        if (Lines.FirstOrDefault(l => l.Id == id) is not { } line) return;
        line.Status = status;
        LinesChanged();
        if (status.State == LineState.Speaking) return;
        if (keyTests.Remove(id))
        {
            ShowKeyMessage(status.State switch
            {
                LineState.Spoken => "Test spoken with DeepSeek.",
                LineState.FellBack => $"Failed: {status.Reason}. The Windows built-in voice read it instead.",
                LineState.Failed => $"Failed: {status.Reason}.",
                _ => "The test was interrupted.",
            });
        }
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
                    Keys = new() { [EngineKind.DeepSeek.Id()] = KeySource },
                };
            default:
                return new(false) { Error = "bad request" };
        }
    }

    /// <summary>"Zira" is enough for "Microsoft Zira".</summary>
    private string ResolveVoice(EngineKind kind, string typed) => kind != EngineKind.Say ? kind.ResolveVoice(typed)
        : SayVoiceNames.FirstOrDefault(n => n.Equals(typed.Trim(), StringComparison.OrdinalIgnoreCase)
                                            || n.Equals("Microsoft " + typed.Trim(), StringComparison.OrdinalIgnoreCase)) ?? typed.Trim();

    private void Changed([CallerMemberName] string? name = null) => PropertyChanged?.Invoke(this, new(name));
}

/// <summary>One message in Recent. Memory only: gone when the app quits.</summary>
public sealed class SpokenLine(Guid id, string text, EngineKind kind, string voice, bool fromBoom, bool tooLong) : INotifyPropertyChanged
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
        set { status = value; PropertyChanged?.Invoke(this, new("")); }
    }
    public string Detail => $"{status.Label} · {kind.Label()} · {kind.DisplayVoice(voice)}";
    public string? Extra => status.Reason ?? (tooLong ? $"Over {SpeechController.MaxCharacters} characters: only a short notice was read." : null);
    public AppModel.Tone Tone => status.State switch
    {
        LineState.Speaking => AppModel.Tone.Speaking,
        LineState.FellBack => AppModel.Tone.Warning,
        LineState.Failed => AppModel.Tone.Error,
        LineState.Interrupted => AppModel.Tone.Muted,
        _ => AppModel.Tone.Ready,
    };
    /// <summary>The whole row as one sentence, for screen readers and agents.</summary>
    public override string ToString() => $"{text}, {Detail}{(Extra is null ? "" : ", " + Extra)}{(fromBoom ? ", boom" : "")}, {Time}";
}

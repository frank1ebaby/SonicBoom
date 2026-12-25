// API keys: read once at launch from Windows Credential Manager and the environment, saved, removed
// and tested in Settings ▸ TTS API Providers. In memory only; the window shows them masked.

using System.ComponentModel;

namespace SonicBoom;

public sealed partial class AppModel
{
    public readonly record struct KeyMessage(string Text, bool IsError);

    private Dictionary<string, string> savedKeys = [], shellKeys = [], keys = [];
    /// <summary>Test lines started from Settings, with the name each reports its result under.</summary>
    private readonly Dictionary<Guid, (EngineKind Kind, string Name)> keyTests = [];
    /// <summary>The latest Save, Remove or Test result per engine.</summary>
    public Dictionary<EngineKind, KeyMessage> KeyMessages { get; } = [];
    /// <summary>Keys, voices or their messages changed: Settings looks again.</summary>
    public event Action? SettingsChanged;

    /// <summary>The app's own environment, or the user's as it is now (`setx` doesn't change running programs).</summary>
    private static string? FromEnvironment(string name) =>
        new[] { Environment.GetEnvironmentVariable(name), Environment.GetEnvironmentVariable(name, EnvironmentVariableTarget.User) }
            .Select(v => v?.Trim()).FirstOrDefault(v => !string.IsNullOrEmpty(v));

    public KeySource Source(EngineKind kind) => kind == EngineKind.Say ? KeySource.Saved : Credentials.Source(kind, savedKeys, shellKeys);
    public string? SavedValue(string name) => Credentials.Value(name, savedKeys);
    public string? ShellValue(string name) => Credentials.Value(name, shellKeys);

    private void KeysChanged()
    {
        keys = Credentials.Merge(savedKeys, shellKeys);
        keys[SonicBoom.Engine.ElevenLabsModelKey] = store.Settings.ElevenLabsModel;
        Changed(nameof(NoteText));
        Changed(nameof(NoteWarns));
        SettingsChanged?.Invoke();
    }

    public void ShowKeyMessage(EngineKind kind, string text, bool isError = false)
    {
        KeyMessages[kind] = new(text, isError);
        SettingsChanged?.Invoke();
    }

    /// <summary>Replaces an engine's saved keys; none at all removes them. True if that worked.</summary>
    public async Task<bool> SaveKeysAsync(EngineKind kind, Dictionary<string, string> values)
    {
        try
        {
            savedKeys = await Task.Run(() =>
            {
                var all = credentials.Load(); // read again, so other engines' keys are kept even if the first read failed
                foreach (var name in Credentials.Names(kind))
                {
                    if (Credentials.Value(name, values) is { } value) all[name] = value; else all.Remove(name);
                }
                credentials.Save(all);
                return all;
            });
        }
        catch (Win32Exception error)
        {
            ShowKeyMessage(kind, $"Couldn't save: {error.Message.TrimEnd('.')}.", isError: true);
            return false;
        }
        KeyMessages[kind] = new(values.Count == 0 ? $"Removed the saved {kind.Provider()} key." : "Saved to Windows Credential Manager.", false);
        KeysChanged();
        return true;
    }

    /// <summary>Speaks a short line, to be judged by ear; the result shows in Settings too.</summary>
    public void TestKey(EngineKind kind)
    {
        if (Source(kind) == KeySource.None) { ShowKeyMessage(kind, "No key yet: save one first.", isError: true); return; }
        var (result, id) = Start($"This is {kind.Label()}, ready to speak.", kind, store.Voice(kind), false);
        if (result != "accepted") { ShowKeyMessage(kind, result == "muted" ? "Muted: turn off Mute to test." : "Couldn't start the test.", isError: true); return; }
        keyTests[id] = (kind, kind == EngineKind.ElevenLabs ? $"{kind.Label()} {ElevenLabsModel.Label}" : kind.Label());
        KeyMessages.Remove(kind);
        SettingsChanged?.Invoke();
    }

    private void TestEnded(Guid id, LineStatus status)
    {
        if (!keyTests.TryGetValue(id, out var test)) return;
        keyTests.Remove(id);
        // Some reasons are sentences with their own full stop.
        var reason = status.Reason?.TrimEnd('.');
        ShowKeyMessage(test.Kind, status.State switch
        {
            LineState.Spoken => $"Test spoken with {test.Name}.",
            LineState.FellBack => $"Failed: {reason}. The Windows built-in voice read it instead.",
            LineState.Failed => $"Failed: {reason}.",
            _ => "The test was interrupted.",
        }, isError: status.State is LineState.FellBack or LineState.Failed);
    }

    public ElevenLabsModel ElevenLabsModel
    {
        get => ElevenLabsModel.Parse(store.Settings.ElevenLabsModel) ?? ElevenLabsModel.Standard;
        set
        {
            if (value == ElevenLabsModel) return;
            store.Update(store.Settings with { ElevenLabsModel = value.Id });
            KeyMessages.Remove(EngineKind.ElevenLabs); // a test result belongs to the model it ran with
            KeysChanged();
        }
    }
}

// The app's side of updates (app/UpdateChecks.swift): the daily check, what `boom` and the window are
// told, "Check for Updates…" and "Update Now". The rules are in SonicBoom.Core/Updates.cs.

using System.Windows;

namespace SonicBoom;

public sealed partial class AppModel
{
    private Updates.Cache cache;
    private readonly string updateCachePath, updateFolder;

    public static string CurrentVersion => BoomCli.Version;
    /// <summary>The newest releases, for Settings ▸ Updates.</summary>
    public List<Release> ReleaseNotes { get; private set; } = [];
    public string? ReleaseNotesProblem { get; private set; }
    public string? UpdateCheckMessage { get; private set; }
    public string? UpdateProgress { get; private set; }
    public bool IsCheckingForUpdates { get; private set; }
    public bool IsUpdating { get; private set; }
    /// <summary>Shows a message with buttons and answers with the one pressed. Set by the window.</summary>
    public Func<string, string, string[], Task<string>> Ask { get; set; } = (_, _, _) => Task.FromResult("");
    /// <summary>Opens Settings ▸ Updates. Set by the window.</summary>
    public Action ShowUpdates { get; set; } = () => { };

    public bool UpdatesOffByEnvironment => Updates.IsOffByEnvironment(ShellValue(Updates.OffVariable));
    public bool CanChooseUpdates => !UpdatesOffByEnvironment;
    public bool CanCheckForUpdates => !IsCheckingForUpdates;
    public bool CanUpdate => !IsUpdating;
    /// <summary>What's in effect: off while the environment says so, with the saved choice kept.</summary>
    public bool UpdatesEnabled
    {
        get => store.Settings.CheckForUpdates && !UpdatesOffByEnvironment;
        set { store.Update(store.Settings with { CheckForUpdates = value }); UpdatesChanged(); }
    }
    public string? AvailableVersion => Updates.Available(cache, CurrentVersion);
    public bool HasUpdate => AvailableVersion is not null;
    /// <summary>The bar in the full window, until it is skipped.</summary>
    public bool ShowsUpdateBar => UpdatesEnabled && Updates.BarVersion(cache, CurrentVersion) is not null;
    public string UpdateBarText => IsUpdating ? UpdateProgress ?? "Updating…" : $"Sonic Boom {AvailableVersion} is available.";
    public string UpdateText => UpdateProgress ?? (HasUpdate ? $"Sonic Boom {AvailableVersion} is available." : "");
    public string LastChecked => cache.LastChecked is { } at ? at.LocalDateTime.ToString("g") : "Never";
    public string UpdatesFooter => UpdatesOffByEnvironment
        ? $"Turned off by {Updates.OffVariable} in your environment. Check Now still works."
        : "Sonic Boom asks GitHub for the latest release, nothing else is sent. When there's a newer one, the window and boom tell you; update with Update Now (or boom --update in a terminal).";

    private void UpdatesChanged()
    {
        foreach (var name in new[]
                 {
                     nameof(ReleaseNotes), nameof(UpdateCheckMessage), nameof(CanCheckForUpdates), nameof(CanUpdate), nameof(UpdatesEnabled), nameof(CanChooseUpdates),
                     nameof(HasUpdate), nameof(ShowsUpdateBar), nameof(UpdateBarText), nameof(UpdateText), nameof(LastChecked), nameof(UpdatesFooter),
                 }) Changed(name);
    }

    private void Remember(Updates.Cache next)
    {
        cache = next;
        Updates.Save(next, updateCachePath);
        UpdatesChanged();
    }

    /// <summary>Checks about 10 seconds after launch, then looks every 6 hours whether a day has passed.</summary>
    private async Task RunUpdateChecksAsync()
    {
        await ready.Task; // the environment's off switch is known by then
        UpdatesChanged();
        await FinishUpdateAsync();
        await Task.Delay(TimeSpan.FromSeconds(10));
        while (true)
        {
            if (UpdatesEnabled && Updates.IsDue(cache.LastChecked, DateTimeOffset.UtcNow)) await CheckForUpdatesAsync();
            await Task.Delay(TimeSpan.FromHours(6));
        }
    }

    /// <summary>After the installer reopened the app: says whether the update went in.</summary>
    private async Task FinishUpdateAsync()
    {
        if (cache.Installing is not { } version) return;
        await Task.Run(() => ReleaseUpdate.CleanUp(updateFolder));
        var failed = Updates.IsNewer(version, CurrentVersion);
        UpdateProgress = failed ? "Couldn't update: the installer couldn't replace Sonic Boom. Nothing was changed." : $"Updated to {version}.";
        Remember(cache with { Installing = null });
        if (failed) await Ask("Couldn't update Sonic Boom.", "The installer couldn't replace Sonic Boom. Nothing was changed.", ["OK"]);
    }

    /// <summary>Asks GitHub now and records the answer. Returns a problem, or null.</summary>
    public async Task<string?> CheckForUpdatesAsync()
    {
        if (IsCheckingForUpdates) return "a check is already running";
        IsCheckingForUpdates = true;
        UpdateCheckMessage = "Checking…";
        UpdatesChanged();
        string? problem = null;
        try
        {
            var releases = await Updates.FetchAsync(Environment.GetEnvironmentVariable);
            ReleaseNotes = releases.Take(Updates.NotesShown).ToList();
            ReleaseNotesProblem = releases.Count == 0 ? "No releases yet." : null;
            cache = cache with { LatestVersion = releases.FirstOrDefault()?.Version };
            UpdateCheckMessage = HasUpdate ? $"Sonic Boom {AvailableVersion} is available. Click Update Now." : $"Sonic Boom {CurrentVersion} is up to date.";
        }
        catch (WebFailure error)
        {
            problem = error.Message;
            ReleaseNotesProblem = "Couldn't load the release notes. Check your connection, then Refresh.";
            UpdateCheckMessage = $"Couldn't check: {problem}.";
        }
        finally { IsCheckingForUpdates = false; }
        Remember(cache with { LastChecked = DateTimeOffset.UtcNow });
        return problem;
    }

    /// <summary>Settings' "Check Now": also brings back a bar that was skipped.</summary>
    public async Task CheckNowAsync()
    {
        await CheckForUpdatesAsync();
        if (HasUpdate && cache.Dismissed == AvailableVersion) Remember(cache with { Dismissed = null });
    }

    /// <summary>"Check for Updates…" in the title bar's menu: answers in a message.</summary>
    public async Task CheckFromMenuAsync()
    {
        var problem = await CheckForUpdatesAsync();
        if (problem is not null) { await Ask("Couldn't check for updates.", Sentence(problem), ["OK"]); return; }
        if (AvailableVersion is not { } version) { await Ask($"Sonic Boom {CurrentVersion} is up to date.", "", ["OK"]); return; }
        if (cache.Dismissed == version) Remember(cache with { Dismissed = null });
        var answer = await Ask($"Sonic Boom {version} is available.", $"You have {CurrentVersion}. Sonic Boom will download the new version, check its signature, and restart.",
            ["Update Now", "Not Now", "What's New"]);
        if (answer == "Update Now") await UpdateNowAsync();
        else if (answer == "What's New") ShowUpdates();
    }

    /// <summary>Downloads and checks the new version, hands over to its installer and closes. On failure nothing is changed.</summary>
    public async Task UpdateNowAsync()
    {
        if (IsUpdating) return;
        void Say(string text) => dispatcher.InvokeAsync(() => { UpdateProgress = text; UpdatesChanged(); });
        IsUpdating = true;
        UpdateProgress = "Checking for the latest release…";
        UpdatesChanged();
        try
        {
            if (!ReleaseUpdate.IsInstalledCopy(AppDomain.CurrentDomain.BaseDirectory))
                throw new UpdateException("this copy wasn't put here by Sonic Boom's installer. Download the new version from GitHub");
            var update = await Task.Run(() => ReleaseUpdate.PrepareAsync(CurrentVersion, ReleaseUpdate.BuiltInKey(), updateFolder, Environment.GetEnvironmentVariable, Say));
            if (update is not var (version, setup)) UpdateProgress = $"Sonic Boom {CurrentVersion} is up to date.";
            else
            {
                log.Write($"updating to {version}");
                Remember(cache with { Installing = version });
                UpdateProgress = $"Installing {version}. Restarting…";
                UpdatesChanged();
                try { ReleaseUpdate.Run(setup, ReleaseUpdate.Reopen).Dispose(); }
                catch (UpdateException) { Remember(cache with { Installing = null }); throw; }
                Application.Current.Shutdown();
                return;
            }
        }
        catch (UpdateException error)
        {
            log.Write($"update: {error.Message}");
            UpdateProgress = $"Couldn't update: {error.Message}. Nothing was changed.";
            IsUpdating = false;
            UpdatesChanged();
            await Ask("Couldn't update Sonic Boom.", Sentence(error.Message) + " Nothing was changed.", ["OK"]);
        }
        IsUpdating = false;
        UpdatesChanged();
    }

    private static string Sentence(string reason) => char.ToUpperInvariant(reason[0]) + reason[1..] + ".";

    /// <summary>The bar's "Skip This Version": hidden until there is a newer one than this.</summary>
    public void SkipUpdate() => Remember(cache with { Dismissed = AvailableVersion });

    /// <summary>What `boom` is told: always for --status, otherwise once per version.</summary>
    private string? UpdateForReply(bool isStatus)
    {
        if (!UpdatesEnabled || AvailableVersion is not { } version) return null;
        if (isStatus) return version;
        if (Updates.PendingNotice(cache, CurrentVersion) is null) return null;
        Remember(cache with { CliNotified = version });
        return version;
    }

    // The boom command (Settings ▸ General): on PATH or not

    private static string BoomFolder => Path.GetFullPath(Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "..", "bin"));
    public bool BoomInstalled => UserPath.Contains(BoomFolder);
    public bool BoomMissing => !BoomInstalled;
    public string BoomStatus => BoomInstalled ? $"Installed at {Path.Combine(BoomFolder, "boom.exe")}" : "Not installed";
    public string? BoomMessage { get; private set; }

    public void InstallBoom(bool wanted)
    {
        if (wanted && !File.Exists(Path.Combine(BoomFolder, "boom.exe"))) BoomMessage = $"Couldn't install it: boom.exe isn't in {BoomFolder}.";
        else if (!(wanted ? UserPath.Add(BoomFolder) : UserPath.Remove(BoomFolder))) BoomMessage = "Couldn't change your PATH.";
        else
        {
            // Remembered, so an update doesn't put back what was removed.
            store.Update(store.Settings with { BoomRemoved = !wanted });
            BoomMessage = wanted ? "Installed. Open a new terminal window to use it." : "Removed. Terminal windows that are already open can still use it.";
        }
        foreach (var name in new[] { nameof(BoomInstalled), nameof(BoomMissing), nameof(BoomStatus), nameof(BoomMessage) }) Changed(name);
    }
}

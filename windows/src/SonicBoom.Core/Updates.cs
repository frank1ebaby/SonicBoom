// Updates (app/Updates.swift, app/ReleaseNotes.swift): find the newest Windows release on GitHub,
// remember what the person was told, and decide when to check again. Shared by the app and `boom`.
//
//   ~/.sonic-boom/update.json   lastChecked, latestVersion, cliNotified, dismissed, installing
//
// The Mac asks for the repository's "latest" release. Windows releases are tagged windows-v<version>
// and are never "latest", so this looks through the list of releases for the newest one of those.

using System.Globalization;
using System.Net.Http;
using System.Text;

namespace SonicBoom;

public sealed record ReleaseAsset(string Name, string Url, long Size);
public sealed record Release(string Version, string Notes, List<ReleaseAsset> Assets);

public static class Updates
{
    public const string Repository = "https://github.com/frank1ebaby/SonicBoom";
    public const string ReleasesPage = Repository + "/releases?q=windows-v&expanded=true";
    public const string ReleasesUrl = "https://api.github.com/repos/frank1ebaby/SonicBoom/releases?per_page=100";
    public const string TagPrefix = "windows-v";
    public static readonly TimeSpan CheckInterval = TimeSpan.FromHours(24);
    /// <summary>Set to 1 (or true/yes) to turn the daily check off.</summary>
    public const string OffVariable = "SONIC_BOOM_NO_UPDATE_CHECK";
    /// <summary>
    /// SONIC_BOOM_RELEASES_URL (a file:// address) is honoured only with this set to 1, for tests. An
    /// update still has to carry the release key's signature then.
    /// </summary>
    public const string TestVariable = "SONIC_BOOM_UPDATE_TEST";
    public const int NotesShown = 3, MaxNoteCharacters = 20_000;

    // Versions

    /// <summary>A plain release version, "0.5.2": numbers only, 1 to 4 parts. Null for anything else.</summary>
    public static int[]? Numbers(string? text)
    {
        var parts = (text ?? "").Split('.');
        if (parts.Length > 4) return null;
        var numbers = new int[4];
        for (var i = 0; i < parts.Length; i++)
        {
            if (parts[i].Length is 0 or > 9 || parts[i].Any(c => c is < '0' or > '9')) return null;
            numbers[i] = int.Parse(parts[i], CultureInfo.InvariantCulture);
        }
        return numbers;
    }

    private static int Compare(int[] a, int[] b)
    {
        for (var i = 0; i < 4; i++) if (a[i] != b[i]) return a[i].CompareTo(b[i]);
        return 0;
    }

    /// <summary>True if `latest` is a release newer than `current`. A test build ("0.1.0-test3") comes before its release.</summary>
    public static bool IsNewer(string? latest, string current)
    {
        var pieces = current.Split(['-'], 2);
        if (Numbers(latest) is not { } l || Numbers(pieces[0]) is not { } c) return false;
        return Compare(l, c) is var order && (order > 0 || order == 0 && pieces.Length > 1);
    }

    // GitHub's list of releases

    /// <summary>Published Windows releases, newest first; null if it isn't a list of releases.</summary>
    public static List<Release>? Read(string json)
    {
        object? parsed;
        try { parsed = Json.Parse(json); } catch (FormatException) { return null; }
        if (parsed is not List<object?> list) return null;
        var releases = new List<(int[] Order, Release Release)>();
        foreach (var item in list.OfType<Dictionary<string, object?>>())
        {
            if (item.GetValueOrDefault("draft") is true || item.GetValueOrDefault("prerelease") is true) continue;
            if (item.GetValueOrDefault("tag_name") is not string tag || !tag.StartsWith(TagPrefix, StringComparison.Ordinal)) continue;
            var version = tag[TagPrefix.Length..];
            if (Numbers(version) is not { } order) continue;
            var notes = (item.GetValueOrDefault("body") as string ?? "").Replace("\r\n", "\n");
            var assets = (item.GetValueOrDefault("assets") as List<object?> ?? []).OfType<Dictionary<string, object?>>()
                .Where(a => a.GetValueOrDefault("name") is string && a.GetValueOrDefault("browser_download_url") is string)
                .Select(a => new ReleaseAsset((string)a["name"]!, (string)a["browser_download_url"]!, a.GetValueOrDefault("size") is double size ? (long)size : 0)).ToList();
            releases.Add((order, new(version, notes.Length > MaxNoteCharacters ? notes[..MaxNoteCharacters] : notes, assets)));
        }
        releases.Sort((a, b) => Compare(b.Order, a.Order));
        return releases.Select(r => r.Release).ToList();
    }

    public static bool IsTesting(Func<string, string?> env) => env(TestVariable) == "1";

    /// <summary>A GET; in test mode also a file:// address. Throws WebFailure.</summary>
    internal static async Task<byte[]> GetAsync(string url, long limit, TimeSpan wait, Func<string, string?> env)
    {
        if (IsTesting(env) && Uri.TryCreate(url, UriKind.Absolute, out var file) && file.IsFile)
        {
            try { return File.ReadAllBytes(file.LocalPath); } catch (IOException) { throw new WebFailure("no such file"); }
        }
        using var request = new HttpRequestMessage(HttpMethod.Get, url);
        request.Headers.TryAddWithoutValidation("User-Agent", "SonicBoom/" + BoomCli.Version);
        if (url.StartsWith("https://api.github.com/", StringComparison.Ordinal)) request.Headers.TryAddWithoutValidation("Accept", "application/vnd.github+json");
        var (status, data) = await Web.SendAsync(request, limit, wait).ConfigureAwait(false);
        return status == 200 ? data : throw new WebFailure($"GitHub answered with HTTP {status}");
    }

    /// <summary>Asks GitHub for the Windows releases. Throws WebFailure with a reason to show.</summary>
    public static async Task<List<Release>> FetchAsync(Func<string, string?> env)
    {
        var url = IsTesting(env) && env("SONIC_BOOM_RELEASES_URL") is { Length: > 0 } custom ? custom : ReleasesUrl;
        var data = await GetAsync(url, 10_000_000, TimeSpan.FromSeconds(15), env).ConfigureAwait(false);
        return Read(Encoding.UTF8.GetString(data)) ?? throw new WebFailure("couldn't read GitHub's answer");
    }

    // What was found and told

    public sealed record Cache
    {
        public DateTimeOffset? LastChecked { get; init; }
        /// <summary>The newest release found, whether or not it's newer than this copy.</summary>
        public string? LatestVersion { get; init; }
        /// <summary>The version `boom` has already announced.</summary>
        public string? CliNotified { get; init; }
        /// <summary>The version the window's bar was skipped for.</summary>
        public string? Dismissed { get; init; }
        /// <summary>The version being installed when the app closed for its own update.</summary>
        public string? Installing { get; init; }
    }

    /// <summary>A missing or broken file reads as an empty cache.</summary>
    public static Cache Load(string path)
    {
        try
        {
            if (!File.Exists(path) || Json.ParseObject(File.ReadAllText(path)) is not { } all) return new();
            string? Text(string name) => all.GetValueOrDefault(name) as string;
            return new()
            {
                LastChecked = DateTimeOffset.TryParse(Text("lastChecked"), CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, out var at) ? at : null,
                LatestVersion = Text("latestVersion"), CliNotified = Text("cliNotified"), Dismissed = Text("dismissed"), Installing = Text("installing"),
            };
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { return new(); }
    }

    public static void Save(Cache cache, string path) => Files.WriteOver(path, Json.Write(new Dictionary<string, object?>
    {
        ["lastChecked"] = cache.LastChecked?.UtcDateTime.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", CultureInfo.InvariantCulture),
        ["latestVersion"] = cache.LatestVersion, ["cliNotified"] = cache.CliNotified, ["dismissed"] = cache.Dismissed, ["installing"] = cache.Installing,
    }, indented: true));

    // Rules

    public static bool IsOffByEnvironment(string? value) => value?.Trim().ToLowerInvariant() is "1" or "true" or "yes";

    /// <summary>Time for the daily check? A clock that went backwards counts as due.</summary>
    public static bool IsDue(DateTimeOffset? lastChecked, DateTimeOffset now) =>
        lastChecked is not { } last || now - last >= CheckInterval || now < last;

    public static string? Available(Cache cache, string current) => IsNewer(cache.LatestVersion, current) ? cache.LatestVersion : null;
    /// <summary>The version `boom` should announce now (once per version).</summary>
    public static string? PendingNotice(Cache cache, string current) => Available(cache, current) is { } v && cache.CliNotified != v ? v : null;
    /// <summary>The version the window's bar should show (until it is skipped).</summary>
    public static string? BarVersion(Cache cache, string current) => Available(cache, current) is { } v && cache.Dismissed != v ? v : null;

    public static string Notice(string latest, string current) => $"Sonic Boom {latest} is available (you have {current}). Run: boom --update";
}

/// <summary>The small piece of Markdown that release notes use.</summary>
public static class ReleaseNotes
{
    public enum Kind { Heading, Bullet, Paragraph }
    public readonly record struct Block(Kind Kind, string Text);
    /// <summary>A run of text; a link only if it goes to github.com over https.</summary>
    public readonly record struct Run(string Text, bool Bold = false, bool Code = false, string? Link = null);

    public static List<Block> Blocks(string markdown)
    {
        var blocks = new List<Block>();
        Block? current = null;
        void Flush() { if (current is { } block) blocks.Add(block); current = null; }
        foreach (var raw in markdown.Split('\n'))
        {
            var line = raw.Trim();
            if (line.Length == 0) Flush();
            else if (line[0] == '#')
            {
                Flush();
                if (line.TrimStart('#').Trim() is { Length: > 0 } title) blocks.Add(new(Kind.Heading, title));
            }
            else if (line.StartsWith("- ", StringComparison.Ordinal) || line.StartsWith("* ", StringComparison.Ordinal))
            {
                Flush();
                var item = line[2..];
                foreach (var box in new[] { "[x] ", "[X] ", "[ ] " }) if (item.StartsWith(box, StringComparison.Ordinal)) { item = item[box.Length..]; break; }
                current = new(Kind.Bullet, item);
            }
            // A wrapped line continues what came before.
            else current = current is { } before ? before with { Text = before.Text + " " + line } : new(Kind.Paragraph, line);
        }
        Flush();
        return blocks;
    }

    public static List<Run> Runs(string text)
    {
        var runs = new List<Run>();
        var plain = new StringBuilder();
        void Add(Run run) { Flush(); runs.Add(run); }
        void Flush() { if (plain.Length > 0) runs.Add(new(plain.ToString())); plain.Clear(); }
        for (var i = 0; i < text.Length; i++)
        {
            int End(string mark, int from) => text.IndexOf(mark, from, StringComparison.Ordinal);
            if (text[i] == '`' && End("`", i + 1) is var code and > 0) { Add(new(text[(i + 1)..code], Code: true)); i = code; }
            else if (string.CompareOrdinal(text, i, "**", 0, 2) == 0 && End("**", i + 2) is var bold and > 0) { Add(new(text[(i + 2)..bold], Bold: true)); i = bold + 1; }
            else if (text[i] == '[' && End("](", i) is var middle and > 0 && End(")", middle) is var close and > 0)
            {
                var link = text[(middle + 2)..close];
                Add(new(text[(i + 1)..middle], Link: link.StartsWith("https://github.com/", StringComparison.Ordinal) ? link : null));
                i = close;
            }
            else plain.Append(text[i]);
        }
        Flush();
        return runs;
    }
}

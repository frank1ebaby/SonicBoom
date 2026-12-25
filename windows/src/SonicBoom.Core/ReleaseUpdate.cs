// Installing an update (app/ReleaseUpdate.swift): download the release's installer, check it, run it.
// Used by the app's "Update Now" and by `boom --update`.
//
//   1. find the newest Windows release; stop if it isn't newer
//   2. download its Sonic-Boom-Setup-<version>.sig: a few signed lines naming the version and the
//      installer's SHA-256, made on the maintainer's Mac (windows/scripts/release.sh)
//   3. check the signature with the release key built into this copy, and that it's for this version
//   4. download the installer and check it against that SHA-256
//   5. run it silently: it closes the app, swaps the files, and puts the old ones back if it can't
//
// The private key is never on GitHub, so nothing published there can replace the app without it.

using System.Diagnostics;
using System.Globalization;
using System.Security.Cryptography;
using System.Text;

namespace SonicBoom;

/// <summary>Why an update stopped. Nothing was changed.</summary>
public sealed class UpdateException(string message) : Exception(message);

public static class ReleaseUpdate
{
    public const long MaxDownloadBytes = 50 * 1024 * 1024;
    public const string DownloadPrefix = Updates.Repository + "/releases/download/";
    public static string SetupName(string version) => $"Sonic-Boom-Setup-{version}.exe";
    public static string SignatureName(string version) => $"Sonic-Boom-Setup-{version}.sig";

    /// <summary>The one folder the installer uses, so a copy elsewhere isn't the one it would replace.</summary>
    public static string InstalledFolder => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Programs", "Sonic Boom");

    /// <summary>`programFolder` is the app's or boom's own folder, inside the installed one.</summary>
    public static bool IsInstalledCopy(string programFolder) =>
        string.Equals(Path.GetDirectoryName(Path.GetFullPath(programFolder).TrimEnd('\\', '/')), InstalledFolder, StringComparison.OrdinalIgnoreCase);

    /// <summary>The release key's public half (an RSA modulus in hex), from windows/release-key.txt. Null if this build has none.</summary>
    public static string? BuiltInKey()
    {
        using var stream = typeof(ReleaseUpdate).Assembly.GetManifestResourceStream("release-key");
        if (stream is null) return null;
        using var reader = new StreamReader(stream);
        return reader.ReadToEnd().Split('\n').Select(l => l.Trim()).FirstOrDefault(l => l.Length > 0 && l[0] != '#');
    }

    /// <summary>
    /// The SHA-256 that a .sig file vouches for. Throws unless the file is exactly the signed lines for
    /// `version` with a good signature.
    /// </summary>
    public static string CheckSignature(string text, string version, string? key)
    {
        var wrong = new UpdateException("the download isn't signed with Sonic Boom's release key");
        if (Bytes(key) is not { Length: >= 384 } modulus) throw new UpdateException("this build has no release key, so it can't check updates. Download the new version from GitHub");
        var lines = text.Split('\n');
        if (lines.Length != 5 || lines[4].Length != 0 || lines[0] != "Sonic Boom for Windows" || !lines[1].StartsWith("version: ", StringComparison.Ordinal)
            || !lines[2].StartsWith("sha256: ", StringComparison.Ordinal) || !lines[3].StartsWith("signature: ", StringComparison.Ordinal)) throw wrong;
        try
        {
#if NETFRAMEWORK
            using RSA rsa = new RSACng();
#else
            using var rsa = RSA.Create();
#endif
            rsa.ImportParameters(new() { Modulus = modulus, Exponent = [1, 0, 1] });
            var signed = Encoding.UTF8.GetBytes(string.Join("\n", lines.Take(3)) + "\n");
            if (!rsa.VerifyData(signed, Convert.FromBase64String(lines[3]["signature: ".Length..]), HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1)) throw wrong;
        }
        catch (Exception error) when (error is FormatException or CryptographicException) { throw wrong; }
        // An older release's genuine signature can't stand in for this one.
        if (lines[1] != "version: " + version) throw new UpdateException($"the release's signature is for {lines[1]["version: ".Length..]}, not {version}");
        var hash = lines[2]["sha256: ".Length..];
        return Bytes(hash) is { Length: 32 } ? hash : throw wrong;
    }

    private static byte[]? Bytes(string? hex)
    {
        if (hex is null || hex.Length % 2 != 0) return null;
        var bytes = new byte[hex.Length / 2];
        for (var i = 0; i < bytes.Length; i++)
            if (!byte.TryParse(hex.Substring(i * 2, 2), NumberStyles.AllowHexSpecifier, CultureInfo.InvariantCulture, out bytes[i])) return null;
        return bytes;
    }

    public static string Sha256(byte[] data)
    {
        using var hash = SHA256.Create();
        return BitConverter.ToString(hash.ComputeHash(data)).Replace("-", "").ToLowerInvariant();
    }

    /// <summary>
    /// Downloads and checks the newest release's installer into `folder`. Null if there's nothing newer.
    /// Throws UpdateException.
    /// </summary>
    public static async Task<(string Version, string Setup)?> PrepareAsync(string current, string? key, string folder, Func<string, string?> env, Action<string> say)
    {
        List<Release> releases;
        try { releases = await Updates.FetchAsync(env).ConfigureAwait(false); }
        catch (WebFailure error) { throw new UpdateException($"couldn't check for updates: {error.Message}"); }
        if (releases.FirstOrDefault() is not { } release || !Updates.IsNewer(release.Version, current)) return null;

        async Task<byte[]> Download(string name, long limit, TimeSpan wait)
        {
            var asset = release.Assets.FirstOrDefault(a => a.Name == name) ?? throw new UpdateException($"the release has no {name}");
            if (!asset.Url.StartsWith(DownloadPrefix, StringComparison.Ordinal) && !(Updates.IsTesting(env) && asset.Url.StartsWith("file:", StringComparison.Ordinal)))
                throw new UpdateException("the release's download isn't from Sonic Boom's GitHub releases");
            if (asset.Size > limit) throw new UpdateException("the download is larger than expected");
            try { return await Updates.GetAsync(asset.Url, limit, wait, env).ConfigureAwait(false); }
            catch (WebFailure error) { throw new UpdateException($"couldn't download the update ({error.Message})"); }
        }
        say($"Downloading Sonic Boom {release.Version}…");
        var signature = await Download(SignatureName(release.Version), 10_000, TimeSpan.FromSeconds(30)).ConfigureAwait(false);
        var expected = CheckSignature(Encoding.UTF8.GetString(signature), release.Version, key);
        var setup = await Download(SetupName(release.Version), MaxDownloadBytes, TimeSpan.FromMinutes(5)).ConfigureAwait(false);
        if (Sha256(setup) != expected) throw new UpdateException("the download doesn't match its signature");

        try
        {
            CleanUp(folder);
            SonicBoomHome.EnsurePrivateFolder(Path.GetDirectoryName(folder)!);
            SonicBoomHome.EnsurePrivateFolder(folder);
            var path = Path.Combine(folder, SetupName(release.Version));
            File.WriteAllBytes(path, setup);
            return (release.Version, path);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { throw new UpdateException("couldn't save the download"); }
    }

    /// <summary>
    /// Starts the checked installer, which closes the app and, with one of these options, opens it
    /// again whether or not it could be replaced.
    /// </summary>
    public const string Reopen = " /REOPEN", ReopenInBackground = " /REOPEN /BACKGROUND";
    public static Process Run(string setup, string options)
    {
        try
        {
            return Process.Start(new ProcessStartInfo(setup, "/S" + options) { UseShellExecute = false, WorkingDirectory = Path.GetTempPath() })
                   ?? throw new UpdateException("Windows didn't start the installer");
        }
        catch (System.ComponentModel.Win32Exception error) { throw new UpdateException($"Windows didn't start the installer ({error.Message})"); }
    }

    /// <summary>
    /// Removes the folder a finished update's installer was in. Virus scanners can hold on to a program
    /// that has just ended, so it tries for 3 seconds; whatever is left goes with the next update.
    /// </summary>
    public static void CleanUp(string folder)
    {
        for (var tries = 0; tries < 15; tries++)
        {
            try { if (Directory.Exists(folder)) Directory.Delete(folder, recursive: true); return; }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException) { Thread.Sleep(200); }
        }
    }

    /// <summary>`boom --update`.</summary>
    public static async Task<int> RunFromCommandAsync(SonicBoomHome home, string programFolder, TextWriter output, TextWriter errors)
    {
        try
        {
            if (!IsInstalledCopy(programFolder)) throw new UpdateException($"boom --update updates the installed Sonic Boom; this one is in {programFolder}");
            output.WriteLine("Checking for the latest Sonic Boom release…");
            var update = await PrepareAsync(BoomCli.Version, BuiltInKey(), home.UpdateFolder, Environment.GetEnvironmentVariable, output.WriteLine).ConfigureAwait(false);
            if (update is not var (version, setup))
            {
                output.WriteLine($"Sonic Boom {BoomCli.Version} is up to date.");
                return BoomCli.Ok;
            }
            output.WriteLine($"Installing Sonic Boom {version}…");
            bool running;
            using (var app = BoomSocket.Connect(home.SocketPath)) running = app is not null;
            using var installer = Run(setup, running ? ReopenInBackground : "");
            installer.WaitForExit();
            var code = installer.ExitCode;
            CleanUp(home.UpdateFolder);
            if (code != 0) throw new UpdateException("the installer couldn't replace Sonic Boom; close it and try again");
            output.WriteLine($"Updated to {version}.");
            return BoomCli.Ok;
        }
        catch (UpdateException error)
        {
            errors.WriteLine($"boom: {error.Message}. Nothing was changed.");
            return BoomCli.Error;
        }
    }
}

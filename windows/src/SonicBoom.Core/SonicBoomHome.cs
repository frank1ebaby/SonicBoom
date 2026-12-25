// %USERPROFILE%\.sonic-boom: the one folder that holds everything Sonic Boom writes, readable only by
// you (app/Home.swift). API keys are never here: they're in Windows Credential Manager.
//
//   settings.json      engine, voices, mute, window position
//   logs\speech.log    timings only
//   update.json        what the update check found
//   update\            an update's installer, only while updating
//   boom.sock          boom ↔ app socket
//
// SONIC_BOOM_HOME overrides the location (tests).

using System.Runtime.InteropServices;
using System.Security.AccessControl;
using System.Security.Principal;

namespace SonicBoom;

public sealed class SonicBoomHome
{
    public string Root { get; }
    /// <summary>True for a test setup: never start the real app or touch the real saved keys from there.</summary>
    public bool IsCustom { get; }

    public SonicBoomHome(string? custom)
    {
        IsCustom = !string.IsNullOrEmpty(custom);
        Root = IsCustom ? Path.GetFullPath(custom!)
            : Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".sonic-boom");
    }

    public static SonicBoomHome Current() => new(Environment.GetEnvironmentVariable("SONIC_BOOM_HOME"));

    public string SettingsPath => Path.Combine(Root, "settings.json");
    public string SpeechLogPath => Path.Combine(Root, "logs", "speech.log");
    public string UpdateCachePath => Path.Combine(Root, "update.json");
    public string UpdateFolder => Path.Combine(Root, "update");
    public string SocketPath => Path.Combine(Root, "boom.sock");

    /// <summary>Creates the folder if needed and makes it private to the user.</summary>
    public static void EnsurePrivateFolder(string path)
    {
        if (RuntimeInformation.IsOSPlatform(OSPlatform.Windows))
        {
            if (Directory.Exists(path)) return;
            CreatePrivateOnWindows(path);
        }
#if !NETFRAMEWORK
        else
        {
            Directory.CreateDirectory(path);
            File.SetUnixFileMode(path, UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.UserExecute);
        }
#endif
    }

    /// <summary>
    /// Access for this user, and for Windows itself and administrators as in any profile folder;
    /// nothing inherited, so a looser parent folder can't let other accounts in.
    /// </summary>
#if !NETFRAMEWORK
    [System.Runtime.Versioning.SupportedOSPlatform("windows")]
#endif
    private static void CreatePrivateOnWindows(string path)
    {
        var security = new DirectorySecurity();
        security.SetAccessRuleProtection(isProtected: true, preserveInheritance: false);
        using var me = WindowsIdentity.GetCurrent();
        foreach (var who in new[]
                 {
                     me.User!, new SecurityIdentifier(WellKnownSidType.LocalSystemSid, null),
                     new SecurityIdentifier(WellKnownSidType.BuiltinAdministratorsSid, null),
                 })
        {
            security.AddAccessRule(new FileSystemAccessRule(who, FileSystemRights.FullControl,
                InheritanceFlags.ContainerInherit | InheritanceFlags.ObjectInherit, PropagationFlags.None, AccessControlType.Allow));
        }
        new DirectoryInfo(path).Create(security);
    }
}

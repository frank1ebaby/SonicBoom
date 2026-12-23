// Saved API keys, in Windows Credential Manager (app/Credentials.swift uses the Keychain): one item
// called "Sonic Boom", encrypted by Windows for this account. Never in a file or a log.

using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Text;

namespace SonicBoom;

public sealed unsafe class CredentialStore(SonicBoomHome home)
{
    private const uint Generic = 1, LocalMachine = 2;
    private const int NotFound = 1168;
    /// <summary>A test's home folder gets an item of its own.</summary>
    private readonly string target = home.IsCustom ? $"Sonic Boom ({home.Root})" : "Sonic Boom";

    public Dictionary<string, string> Load()
    {
        if (!CredRead(target, Generic, 0, out var item))
        {
            var error = Marshal.GetLastWin32Error();
            return error == NotFound ? [] : throw new Win32Exception(error);
        }
        try
        {
            var all = Json.ParseObject(Encoding.UTF8.GetString(item->Blob, (int)item->BlobSize)) ?? [];
            return all.Where(k => k.Value is string).ToDictionary(k => k.Key, k => (string)k.Value!);
        }
        finally { CredFree(item); }
    }

    /// <summary>Replaces everything saved; an empty set deletes the item.</summary>
    public void Save(Dictionary<string, string> values)
    {
        if (values.Count == 0)
        {
            if (!CredDelete(target, Generic, 0) && Marshal.GetLastWin32Error() is var error and not NotFound) throw new Win32Exception(error);
            return;
        }
        var data = Encoding.UTF8.GetBytes(Json.Write(values.Select(v => new KeyValuePair<string, object?>(v.Key, v.Value))));
        fixed (char* name = target, user = "api-keys", comment = "Sonic Boom API keys")
        fixed (byte* blob = data)
        {
            var item = new Credential
            {
                Type = Generic, TargetName = name, UserName = user, Comment = comment, Persist = LocalMachine,
                Blob = blob, BlobSize = (uint)data.Length,
            };
            if (!CredWrite(&item, 0)) throw new Win32Exception(Marshal.GetLastWin32Error());
        }
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct Credential
    {
        public uint Flags, Type;
        public char* TargetName, Comment;
        public long LastWritten;
        public uint BlobSize;
        public byte* Blob;
        public uint Persist, AttributeCount;
        public void* Attributes;
        public char* TargetAlias, UserName;
    }

    [DllImport("advapi32.dll", EntryPoint = "CredReadW", SetLastError = true, CharSet = CharSet.Unicode)]
    [return: MarshalAs(UnmanagedType.Bool)] private static extern bool CredRead(string target, uint type, uint flags, out Credential* item);
    [DllImport("advapi32.dll", EntryPoint = "CredWriteW", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)] private static extern bool CredWrite(Credential* item, uint flags);
    [DllImport("advapi32.dll", EntryPoint = "CredDeleteW", SetLastError = true, CharSet = CharSet.Unicode)]
    [return: MarshalAs(UnmanagedType.Bool)] private static extern bool CredDelete(string target, uint type, uint flags);
    [DllImport("advapi32.dll")] private static extern void CredFree(void* item);
}

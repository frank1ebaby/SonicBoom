// Saved API keys, in Windows Credential Manager (app/Credentials.swift uses the Keychain): one item
// called "Sonic Boom", encrypted by Windows for this account. Never in a file or a log.

using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;

namespace SonicBoom;

public sealed unsafe partial class CredentialStore(SonicBoomHome home)
{
    private const uint Generic = 1, LocalMachine = 2;
    private const int NotFound = 1168;
    /// <summary>A test's home folder gets an item of its own.</summary>
    private readonly string target = home.IsCustom ? $"Sonic Boom ({home.Root})" : "Sonic Boom";

    public Dictionary<string, string> Load()
    {
        if (!CredRead(target, Generic, 0, out var item))
        {
            var error = Marshal.GetLastPInvokeError();
            return error == NotFound ? [] : throw new Win32Exception(error);
        }
        try
        {
            var json = Encoding.UTF8.GetString(item->Blob, (int)item->BlobSize);
            return JsonSerializer.Deserialize<Dictionary<string, string>>(json) ?? [];
        }
        catch (JsonException) { return []; }
        finally { CredFree(item); }
    }

    /// <summary>Replaces everything saved; an empty set deletes the item.</summary>
    public void Save(Dictionary<string, string> values)
    {
        if (values.Count == 0)
        {
            if (!CredDelete(target, Generic, 0) && Marshal.GetLastPInvokeError() is var error and not NotFound) throw new Win32Exception(error);
            return;
        }
        fixed (char* name = target, user = "api-keys", comment = "Sonic Boom API keys")
        fixed (byte* blob = JsonSerializer.SerializeToUtf8Bytes(values))
        {
            var item = new Credential
            {
                Type = Generic, TargetName = name, UserName = user, Comment = comment, Persist = LocalMachine,
                Blob = blob, BlobSize = (uint)JsonSerializer.SerializeToUtf8Bytes(values).Length,
            };
            if (!CredWrite(&item, 0)) throw new Win32Exception(Marshal.GetLastPInvokeError());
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

    [LibraryImport("advapi32.dll", EntryPoint = "CredReadW", SetLastError = true, StringMarshalling = StringMarshalling.Utf16)]
    [return: MarshalAs(UnmanagedType.Bool)] private static partial bool CredRead(string target, uint type, uint flags, out Credential* item);
    [LibraryImport("advapi32.dll", EntryPoint = "CredWriteW", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)] private static partial bool CredWrite(Credential* item, uint flags);
    [LibraryImport("advapi32.dll", EntryPoint = "CredDeleteW", SetLastError = true, StringMarshalling = StringMarshalling.Utf16)]
    [return: MarshalAs(UnmanagedType.Bool)] private static partial bool CredDelete(string target, uint type, uint flags);
    [LibraryImport("advapi32.dll")] private static partial void CredFree(void* item);
}

// The app and boom use the .NET Framework that is part of Windows 11, so nothing has to be bundled or
// installed. It is older than the C# used here: this file fills the gaps. The same sources also build
// for modern .NET, which is what runs the tests on Linux and macOS.

using System.Diagnostics;

namespace SonicBoom
{
    /// <summary>Milliseconds that only ever go forward.</summary>
    internal static class Clock
    {
        public static long Now => Stopwatch.GetTimestamp() / (Stopwatch.Frequency / 1000);
    }

    internal static class Files
    {
        /// <summary>
        /// Saves by writing a temporary file beside the real one, then renaming it. A disk that's full or
        /// not writable never stops the app.
        /// </summary>
        public static void WriteOver(string path, string text)
        {
            try
            {
                SonicBoomHome.EnsurePrivateFolder(Path.GetDirectoryName(path)!);
                File.WriteAllText(path + ".tmp", text);
                MoveOver(path + ".tmp", path);
            }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
        }

        /// <summary>Moves a file, taking the place of one already there.</summary>
        public static void MoveOver(string from, string to)
        {
#if NETFRAMEWORK
            if (!MoveFileEx(from, to, 1 /* MOVEFILE_REPLACE_EXISTING */))
                throw new IOException("couldn't replace a file", System.Runtime.InteropServices.Marshal.GetHRForLastWin32Error());
#else
            File.Move(from, to, overwrite: true);
#endif
        }

#if NETFRAMEWORK
        [System.Runtime.InteropServices.DllImport("kernel32.dll", EntryPoint = "MoveFileExW", CharSet = System.Runtime.InteropServices.CharSet.Unicode, SetLastError = true)]
        private static extern bool MoveFileEx(string from, string to, uint flags);
#endif
    }
}

#if NETFRAMEWORK
namespace SonicBoom
{
    internal static class OlderDotNet
    {
        public static TValue? GetValueOrDefault<TKey, TValue>(this IReadOnlyDictionary<TKey, TValue> all, TKey key) =>
            all.TryGetValue(key, out var value) ? value : default;
        public static TValue GetValueOrDefault<TKey, TValue>(this IReadOnlyDictionary<TKey, TValue> all, TKey key, TValue otherwise) =>
            all.TryGetValue(key, out var value) ? value : otherwise;
        public static void Deconstruct<TKey, TValue>(this KeyValuePair<TKey, TValue> pair, out TKey key, out TValue value) =>
            (key, value) = (pair.Key, pair.Value);
        public static bool StartsWith(this string text, char first) => text.Length > 0 && text[0] == first;
    }
}

// Names the compiler looks for when newer C# is used.
namespace System.Runtime.CompilerServices
{
    internal static class IsExternalInit;
    [AttributeUsage(AttributeTargets.All)] internal sealed class RequiredMemberAttribute : Attribute;
    [AttributeUsage(AttributeTargets.All, AllowMultiple = true)]
    internal sealed class CompilerFeatureRequiredAttribute(string featureName) : Attribute { public string FeatureName => featureName; }
}

namespace System
{
    internal readonly struct Index(int value, bool fromEnd = false)
    {
        public static Index Start => new(0);
        public static Index End => new(0, true);
        public int GetOffset(int length) => fromEnd ? length - value : value;
        public static implicit operator Index(int value) => new(value);
    }

    internal readonly struct Range(Index start, Index end)
    {
        public Index Start => start;
        public Index End => end;
        public static Range StartAt(Index start) => new(start, Index.End);
        public static Range EndAt(Index end) => new(Index.Start, end);
        public static Range All => new(Index.Start, Index.End);
    }
}
#endif

using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;

namespace QuadExplorer;

// Generic credentials are private to the Windows logon, not to the process. Never enumerate
// the vault. An unpinned server has no target, even if a previous profile used the same alias.
internal sealed class SftpCredentials(string sessionPath)
{
    private const uint Generic = 1, LocalMachine = 2;
    private const int NotFound = 1168, MaxBytes = 2560;
    private static readonly byte[] Zeros = new byte[MaxBytes];
    private readonly string session = Path.GetFullPath(sessionPath).ToUpperInvariant();

    private string Target(SftpProfile profile)
    {
        // CredRead matches targets without regard to case. Hash first: SSH usernames, key
        // paths and base64 fingerprints must not be case-folded by Windows.
        string identity = string.Join('\0', session, profile.Alias.ToUpperInvariant(), profile.Host.ToUpperInvariant(),
            profile.Port.ToString(System.Globalization.CultureInfo.InvariantCulture), profile.User, profile.KeyFile, profile.Fingerprint);
        return "FolderSplitter:SFTP:" + profile.Alias + ":" + Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(identity)));
    }

    internal bool SameLogin(SftpProfile previous, SftpProfile next) =>
        Target(previous).Equals(Target(next), StringComparison.OrdinalIgnoreCase);

    internal bool TryRead(SftpProfile profile, out string? secret) => Read(profile, true, out _, out secret);

    internal bool TryHasSaved(SftpProfile profile, out bool saved) => Read(profile, false, out saved, out _);

    private bool Read(SftpProfile profile, bool copy, out bool saved, out string? secret)
    {
        saved = false;
        secret = null;
        if (profile.Fingerprint.Length == 0) return true;
        if (!CredReadW(Target(profile), Generic, 0, out nint buffer))
            return Marshal.GetLastPInvokeError() == NotFound;
        try
        {
            var entry = Marshal.PtrToStructure<Credential>(buffer);
            saved = true;
            try
            {
                if (!copy) return true;
                if (entry.Size > MaxBytes || entry.Size % sizeof(char) != 0) return false;
                // A deliberately empty passphrase for an unencrypted key is not a missing entry.
                secret = entry.Size == 0 ? "" : Marshal.PtrToStringUni(entry.Blob, (int)entry.Size / sizeof(char));
                return true;
            }
            finally
            {
                if (entry.Size is > 0 and <= MaxBytes) Marshal.Copy(Zeros, 0, entry.Blob, (int)entry.Size);
            }
        }
        finally { CredFree(buffer); }
    }

    internal bool TrySave(SftpProfile profile, string secret)
    {
        if (profile.Fingerprint.Length == 0 || !SftpProfileStore.IsValidFingerprint(profile.Fingerprint)
            || secret.Length > MaxBytes / sizeof(char)) return false;
        var entry = new Credential
        {
            Type = Generic, TargetName = Target(profile), UserName = profile.User, Persist = LocalMachine,
            Size = (uint)secret.Length * sizeof(char)
        };
        // CredWrite copies synchronously. Pin only for the call, without another plaintext buffer.
        var pinned = GCHandle.Alloc(secret, GCHandleType.Pinned);
        try
        {
            entry.Blob = pinned.AddrOfPinnedObject();
            return CredWriteW(in entry, 0);
        }
        finally { pinned.Free(); }
    }

    internal bool TryDelete(SftpProfile profile) => profile.Fingerprint.Length == 0 ||
        CredDeleteW(Target(profile), Generic, 0) || Marshal.GetLastPInvokeError() == NotFound;

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct Credential
    {
        public uint Flags, Type;
        public string TargetName;
        public nint Comment;
        public System.Runtime.InteropServices.ComTypes.FILETIME LastWritten;
        public uint Size;
        public nint Blob;
        public uint Persist, AttributeCount;
        public nint Attributes, TargetAlias;
        public string UserName;
    }

    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, ExactSpelling = true, SetLastError = true)]
    private static extern bool CredReadW(string target, uint type, uint flags, out nint credential);
    [DllImport("advapi32.dll", ExactSpelling = true, SetLastError = true)]
    private static extern bool CredWriteW(in Credential credential, uint flags);
    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, ExactSpelling = true, SetLastError = true)]
    private static extern bool CredDeleteW(string target, uint type, uint flags);
    [DllImport("advapi32.dll", ExactSpelling = true)]
    private static extern void CredFree(nint buffer);
}

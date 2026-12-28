using System.Net;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace QuadExplorer;

// Atomic JSON sidecar keyed to the active session path. Only profile metadata and host-key pins
// are stored here. Windows Credential Manager entries are never serialized with a profile.
internal static class SftpProfileStore
{
    private const int CurrentVersion = 1;
    private const long MaxDocumentBytes = 4L * 1024 * 1024;

    private static readonly JsonSerializerOptions JsonOptions = new()
    {
        WriteIndented = true,
        AllowTrailingCommas = false,
        ReadCommentHandling = JsonCommentHandling.Disallow,
        UnmappedMemberHandling = JsonUnmappedMemberHandling.Disallow
    };

    private sealed class ProfileDocument
    {
        public int Version { get; init; }
        public List<ProfileRecord>? Profiles { get; init; }
    }

    private sealed class ProfileRecord
    {
        public string? Alias { get; init; }
        public string? Host { get; init; }
        public int Port { get; init; }
        public string? User { get; init; }
        public string? StartPath { get; init; } = ".";
        public string? KeyFile { get; init; } = "";
        public string? Fingerprint { get; init; } = "";
        public bool IndexEnabled { get; init; }
        [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
        public string? SearchPaths { get; init; }
    }

    internal static string SidecarPath(string sessionPath)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(sessionPath);
        string fullPath = Path.GetFullPath(sessionPath);
        string directory = Path.GetDirectoryName(fullPath)
            ?? throw new ArgumentException("Session path must include a directory.", nameof(sessionPath));
        string fileName = Path.GetFileName(fullPath);
        if (string.IsNullOrEmpty(fileName))
            throw new ArgumentException("Session path must include a file name.", nameof(sessionPath));

        string sidecarName = string.Equals(Path.GetExtension(fileName), ".json", StringComparison.OrdinalIgnoreCase)
            ? Path.GetFileNameWithoutExtension(fileName) + ".sftp.json"
            : fileName + ".sftp.json";
        return Path.Combine(directory, sidecarName);
    }

    internal static IReadOnlyList<SftpProfile> Load(string sessionPath)
    {
        string path = SidecarPath(sessionPath);
        if (!File.Exists(path))
            return Array.Empty<SftpProfile>();

        byte[] data;
        try
        {
            using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read);
            if (stream.Length > MaxDocumentBytes)
                throw new InvalidDataException("SFTP profile file exceeds the maximum allowed size.");
            data = new byte[stream.Length];
            stream.ReadExactly(data);
        }
        catch (FileNotFoundException)
        {
            return Array.Empty<SftpProfile>();
        }
        catch (DirectoryNotFoundException)
        {
            return Array.Empty<SftpProfile>();
        }

        ProfileDocument? document;
        try
        {
            document = JsonSerializer.Deserialize<ProfileDocument>(data, JsonOptions);
        }
        catch (JsonException error)
        {
            throw new InvalidDataException($"SFTP profile file is corrupt: {error.Message}", error);
        }

        if (document is null || document.Version != CurrentVersion || document.Profiles is null)
            throw new InvalidDataException("SFTP profile file has an unsupported format or version.");

        var loaded = new List<SftpProfile>(document.Profiles.Count);
        var aliases = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (ProfileRecord? record in document.Profiles)
        {
            if (record is null)
                throw new InvalidDataException("SFTP profile list contains a null entry.");
            if (record.Alias is null || record.Host is null || record.User is null
                || record.StartPath is null || record.KeyFile is null || record.Fingerprint is null)
                throw new InvalidDataException("SFTP profile entry is missing required fields.");

            var profile = new SftpProfile(
                record.Alias,
                record.Host,
                record.Port,
                record.User,
                record.StartPath,
                record.KeyFile,
                record.Fingerprint,
                record.IndexEnabled,
                record.SearchPaths ?? "");

            if (ValidateProfileError(profile) is { } reason)
                throw new InvalidDataException($"Invalid SFTP profile '{record.Alias}': {reason}");
            if (!aliases.Add(profile.Alias))
                throw new InvalidDataException($"Duplicate SFTP profile alias '{profile.Alias}'.");

            loaded.Add(profile);
        }

        return loaded;
    }

    internal static void Save(string sessionPath, IReadOnlyList<SftpProfile> profiles, Action? beforeReplace = null)
    {
        string path = SidecarPath(sessionPath);
        ArgumentNullException.ThrowIfNull(profiles);

        var records = new List<ProfileRecord>(profiles.Count);
        var aliases = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (SftpProfile? profile in profiles)
        {
            if (profile is null)
                throw new ArgumentException("SFTP profile list cannot contain null entries.", nameof(profiles));
            if (ValidateProfileError(profile) is { } reason)
                throw new ArgumentException($"Invalid SFTP profile '{profile.Alias}': {reason}", nameof(profiles));
            if (!aliases.Add(profile.Alias))
                throw new ArgumentException($"Duplicate SFTP profile alias '{profile.Alias}'.", nameof(profiles));

            records.Add(new ProfileRecord
            {
                Alias = profile.Alias,
                Host = profile.Host,
                Port = profile.Port,
                User = profile.User,
                StartPath = profile.StartPath,
                KeyFile = profile.KeyFile,
                Fingerprint = profile.Fingerprint,
                IndexEnabled = profile.IndexEnabled,
                SearchPaths = profile.SearchPaths.Length == 0 ? null : profile.SearchPaths
            });
        }

        var document = new ProfileDocument { Version = CurrentVersion, Profiles = records };
        string directory = Path.GetDirectoryName(path)!;
        Directory.CreateDirectory(directory);
        string temporaryPath = Path.Combine(directory, $".{Path.GetFileName(path)}.{Guid.NewGuid():N}.tmp");

        try
        {
            using (var stream = new FileStream(temporaryPath, FileMode.CreateNew, FileAccess.Write, FileShare.None))
            {
                JsonSerializer.Serialize(stream, document, JsonOptions);
                if (stream.Position > MaxDocumentBytes)
                    throw new InvalidDataException("SFTP profile file exceeds the maximum allowed size.");
                stream.Flush(flushToDisk: true);
            }

            // Only invalidate the old login once its replacement is complete on disk.
            // If the final move fails, the old profile will ask for sign-in again.
            beforeReplace?.Invoke();
            File.Move(temporaryPath, path, overwrite: true);
        }
        finally
        {
            if (File.Exists(temporaryPath))
                File.Delete(temporaryPath);
        }
    }

    internal static void ValidateProfile(SftpProfile profile)
    {
        ArgumentNullException.ThrowIfNull(profile);
        if (ValidateProfileError(profile) is { } reason)
            throw new ArgumentException(reason, nameof(profile));
    }

    internal static string? ValidateProfileError(SftpProfile profile)
    {
        if (profile.Alias is null || !SftpPath.ValidAlias(profile.Alias))
            return "Invalid alias.";
        if (!IsValidHost(profile.Host))
            return "Invalid host.";
        if (profile.Port is < 1 or > 65535)
            return "Port must be between 1 and 65535.";
        if (!IsValidUser(profile.User))
            return "Invalid username.";
        if (!IsValidStartPath(profile.StartPath))
            return "Start path must be '.' or an absolute POSIX path.";
        if (!TryNormalizeSearchPaths(profile.SearchPaths, out _))
            return "Search folders must be absolute POSIX paths without '..' or trash folders.";
        if (!IsValidKeyFile(profile.KeyFile))
            return "Invalid private key path.";
        if (!IsValidFingerprint(profile.Fingerprint))
            return "Invalid SHA-256 host key fingerprint.";
        return null;
    }

    internal static bool IsValidHost(string? host)
    {
        if (string.IsNullOrEmpty(host) || host.Length > 255 || host.Trim() != host)
            return false;
        if (host.StartsWith('-'))
            return false;
        foreach (char c in host)
        {
            if (char.IsControl(c) || char.IsWhiteSpace(c) || c is '/' or '\\' or '@' or '?' or '#' or '[' or ']')
                return false;
        }
        if (host.Contains(':'))
            return IPAddress.TryParse(host, out _);
        return !host.Contains('%');
    }

    internal static bool IsValidUser(string? user)
    {
        if (string.IsNullOrEmpty(user) || user.Length > 128 || user.Trim() != user)
            return false;
        foreach (char c in user)
        {
            if (char.IsControl(c))
                return false;
        }
        return true;
    }

    internal static bool IsValidStartPath(string? startPath)
    {
        if (string.IsNullOrEmpty(startPath) || startPath.Length > 4096)
            return false;
        if (startPath == ".")
            return true;
        if (!startPath.StartsWith('/'))
            return false;
        foreach (char c in startPath)
        {
            if (char.IsControl(c))
                return false;
        }
        return true;
    }

    internal static bool TryNormalizeSearchPaths(string? input, out string normalized)
    {
        normalized = "";
        if (string.IsNullOrEmpty(input)) return true;
        if (input.Length > 32767) return false;
        var paths = new List<string>();
        foreach (string line in input.Replace("\r\n", "\n").Split('\n', StringSplitOptions.RemoveEmptyEntries))
        {
            if (string.IsNullOrWhiteSpace(line)) continue;
            // Spaces are legal POSIX filename characters. Never broaden a path by trimming them.
            if (!line.StartsWith('/') || !IsValidStartPath(line) || line.Split('/').Contains("..")) return false;
            string path = SftpPath.Normalize(line);
            if (SftpPath.InTrash(path)) return false;
            if (!paths.Contains(path, StringComparer.Ordinal)) paths.Add(path);
        }
        normalized = string.Join('\n', paths);
        return true;
    }

    internal static bool IsValidKeyFile(string? keyFile)
    {
        if (keyFile is null)
            return false;
        if (keyFile.Length == 0)
            return true;
        if (keyFile.Length > 1024 || keyFile.Trim() != keyFile)
            return false;
        if (keyFile.IndexOfAny(Path.GetInvalidPathChars()) >= 0)
            return false;
        foreach (char c in keyFile)
        {
            if (char.IsControl(c))
                return false;
        }
        if (!Path.IsPathFullyQualified(keyFile) || keyFile.StartsWith('\\') || keyFile.StartsWith('/'))
            return false;
        string? root = Path.GetPathRoot(keyFile);
        if (root is not null && keyFile.AsSpan(root.Length).ContainsAny("*?:"))
            return false;
        return true;
    }

    internal static bool IsValidFingerprint(string? fingerprint)
    {
        if (fingerprint is null)
            return false;
        if (fingerprint.Length == 0)
            return true;
        const string prefix = "SHA256:";
        if (!fingerprint.StartsWith(prefix, StringComparison.Ordinal))
            return false;
        string payload = fingerprint[prefix.Length..];
        // 32-byte SHA-256 digest in standard unpadded OpenSSH base64 is exactly 43 characters.
        if (payload.Length != 43)
            return false;
        foreach (char c in payload)
        {
            if (!(c is (>= 'A' and <= 'Z') or (>= 'a' and <= 'z') or (>= '0' and <= '9') or '+' or '/'))
                return false;
        }
        Span<byte> decoded = stackalloc byte[32];
        return Convert.TryFromBase64String(payload + "=", decoded, out int written) && written == 32;
    }
}

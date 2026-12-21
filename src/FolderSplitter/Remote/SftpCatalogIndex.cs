using System.Buffers;
using System.Globalization;
using System.Security.Cryptography;
using System.Text;
using QuadExplorer.Search;

namespace QuadExplorer;

internal sealed record SftpCatalogIdentity(
    string SessionKey,
    string Alias,
    string Host,
    int Port,
    string User,
    string Fingerprint,
    string Scope,
    string AliasKey,
    string CachePath)
{
    internal static string SidecarDirectory(string sessionPath)
    {
        string fullSession = Path.GetFullPath(sessionPath);
        string directory = Path.GetDirectoryName(fullSession)
            ?? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "QuadExplorer");
        string stem = Path.GetFileNameWithoutExtension(fullSession);
        if (string.IsNullOrEmpty(stem)) stem = "session";
        return Path.Combine(directory, stem + ".sftp-catalog");
    }

    internal static string ComputeAliasKey(string alias) =>
        Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes("alias\0" + alias.ToUpperInvariant())))[..16];

    internal static SftpCatalogIdentity Create(string sessionPath, SftpSite site)
    {
        string sessionKey = Path.GetFullPath(sessionPath).ToUpperInvariant();
        string alias = site.Profile.Alias;
        string host = site.Profile.Host.Trim().ToLowerInvariant();
        int port = site.Profile.Port;
        string user = site.Profile.User;
        string fingerprint = site.Profile.Fingerprint;
        string scope = string.Join('\n', site.SearchRoots);
        string aliasKey = ComputeAliasKey(alias);

        using var buffer = new MemoryStream(256);
        using (var writer = new BinaryWriter(buffer, Encoding.UTF8, leaveOpen: true))
        {
            writer.Write(sessionKey);
            writer.Write(alias);
            writer.Write(host);
            writer.Write(port);
            writer.Write(user);
            writer.Write(fingerprint);
            writer.Write(scope);
        }
        string endpointKey = Convert.ToHexString(SHA256.HashData(buffer.GetBuffer().AsSpan(0, (int)buffer.Length)))[..32];
        string cachePath = Path.Combine(SidecarDirectory(sessionPath), $"{aliasKey}-{endpointKey}.v2.catalog");
        return new(sessionKey, alias, host, port, user, fingerprint, scope, aliasKey, cachePath);
    }

    internal string[] Fields => [SessionKey, Alias, Host, Port.ToString(CultureInfo.InvariantCulture), User, Fingerprint, Scope];
}

internal sealed partial class SftpCatalogSnapshot
{
    internal static readonly SftpCatalogSnapshot Empty = new([], 0, null, DateTime.MinValue);

    private readonly IndexDirectory[][] pages;
    internal IEnumerable<IndexDirectory> Directories => pages.Length == 1 ? pages[0] : pages.SelectMany(static page => page);
    internal int DirectoryCount { get; }
    internal int Count { get; }
    internal SftpCatalogGaps? Gaps { get; }
    internal DateTime BuiltUtc { get; }

    internal SftpCatalogSnapshot(IndexDirectory[] directories, int count, SftpCatalogGaps? gaps, DateTime builtUtc)
    {
        pages = [directories];
        DirectoryCount = directories.Length;
        Count = count;
        Gaps = gaps;
        BuiltUtc = builtUtc;
    }

    internal bool HasSameContentsAs(SftpCatalogSnapshot other)
    {
        if (Count != other.Count || Gaps != other.Gaps)
            return false;
        if (DirectoryCount != other.DirectoryCount || pages.Length != 1 || other.pages.Length != 1)
            return false;
        for (int i = 0; i < DirectoryCount; i++)
        {
            var left = pages[0][i];
            var right = other.pages[0][i];
            if (left.Count != right.Count
                || !string.Equals(left.Path, right.Path, StringComparison.Ordinal)
                || !string.Equals(left.Packed, right.Packed, StringComparison.Ordinal))
                return false;
        }
        return true;
    }

    internal void SearchInto(string alias, PosixQuery query, SftpTopMatches top, bool showDotfiles, CancellationToken token)
    {
        if (Count == 0 || DirectoryCount == 0) return;
        int units = pages.Length == 1 ? DirectoryCount : pages.Length;
        int workers = Math.Min(4, Environment.ProcessorCount);
        if (Count < 250_000 || units < workers || workers == 1)
        {
            SearchRange(alias, query, top, showDotfiles, 0, units, token);
            return;
        }

        // The global top K is contained in the union of each partition's top K.
        var partitions = new SftpTopMatches[workers];
        Parallel.For(0, workers, new ParallelOptions { CancellationToken = token }, i =>
        {
            var local = partitions[i] = new SftpTopMatches(top.Limit);
            SearchRange(alias, query, local, showDotfiles,
                i * units / workers, (i + 1) * units / workers, token);
        });
        foreach (var partition in partitions) top.Merge(partition);
    }

    private void SearchRange(string alias, PosixQuery query, SftpTopMatches top, bool showDotfiles,
        int startDir, int endDir, CancellationToken token)
    {
        string? required = query.RequiredNameSubstring;
        var comparison = required is not null && required.All(IsUncased)
            ? StringComparison.Ordinal : StringComparison.OrdinalIgnoreCase;

        int pathTermCount = query.PathTerms.Length;
        Span<byte> pathFlags = pathTermCount <= 32 ? stackalloc byte[pathTermCount] : new byte[pathTermCount];
        const byte FlagInDir = 1;
        const byte FlagInDirExact = 2;
        const byte FlagCanStraddle = 4;
        const byte FlagStraddleExact = 8;

        var buffer = ArrayPool<char>.Shared.Rent(512);
        try
        {
            bool flat = pages.Length == 1;
            for (int pIndex = flat ? 0 : startDir; pIndex < (flat ? 1 : endDir); pIndex++)
            foreach (var directory in flat ? pages[0].AsSpan(startDir, endDir - startDir) : pages[pIndex].AsSpan())
            {
                token.ThrowIfCancellationRequested();
                if (directory.Count == 0 || (!showDotfiles && directory.Path.Contains("/.", StringComparison.Ordinal)))
                    continue;
                if (required is not null && !directory.Packed.Contains(required, comparison))
                    continue;

                ReadOnlySpan<char> dirTrim = directory.Path.Length == 1 && directory.Path[0] == '/'
                    ? ReadOnlySpan<char>.Empty
                    : directory.Path.AsSpan();

                if (pathTermCount > 0)
                {
                    bool directoryPossible = true;
                    bool anyCanStraddle = false;
                    for (int p = 0; p < pathTermCount; p++)
                    {
                        var pt = query.PathTerms[p];
                        byte flags = 0;
                        if (pt.Term.Length == 1 && pt.Term[0] == '/')
                        {
                            if (query.NameTerms.Length > 0)
                                flags |= FlagInDir | FlagInDirExact;
                            if (dirTrim.Length == 0)
                                flags |= FlagCanStraddle | FlagStraddleExact;
                        }
                        else
                        {
                            if (ContainsPathTerm(dirTrim, pt.Term, out bool exactInDir))
                            {
                                flags |= FlagInDir;
                                if (exactInDir) flags |= FlagInDirExact;
                            }
                            if (dirTrim.EndsWith(pt.ParentPart, StringComparison.OrdinalIgnoreCase))
                            {
                                flags |= FlagCanStraddle;
                                int start = dirTrim.Length - pt.ParentPart.Length;
                                if (pt.Term[0] == '/' || start == 0 || dirTrim[start - 1] == '/')
                                    flags |= FlagStraddleExact;
                            }
                        }

                        if ((flags & (FlagInDir | FlagCanStraddle)) == 0)
                        {
                            directoryPossible = false;
                            break;
                        }
                        if ((flags & FlagCanStraddle) != 0)
                            anyCanStraddle = true;
                        pathFlags[p] = flags;
                    }
                    if (!directoryPossible || (query.NameTerms.Length == 0 && !anyCanStraddle))
                        continue;
                }

                ReadOnlySpan<char> packed = directory.Packed.AsSpan();
                int checkedEntries = 0;
                for (int position = 0; position < packed.Length;)
                {
                    if ((checkedEntries++ & 255) == 0)
                        token.ThrowIfCancellationRequested();

                    bool isDirectory = packed[position] == IndexDirectory.FolderMark;
                    ReadOnlySpan<char> rest = packed[(position + 1)..];
                    int end = rest.IndexOf(IndexDirectory.Separator);
                    ReadOnlySpan<char> name = rest[..end];
                    position += end + 2;

                    if ((!showDotfiles && name.StartsWith(".")) || !query.MatchesAllNameTerms(name))
                        continue;

                    int ancestorPenalty = 0;
                    int anchoredLeafTier = 2;
                    if (pathTermCount > 0)
                    {
                        bool matchedAll = true;
                        bool anyAnchored = false;
                        for (int p = 0; p < pathTermCount; p++)
                        {
                            var pt = query.PathTerms[p];
                            byte flags = pathFlags[p];
                            bool inDir = (flags & FlagInDir) != 0;
                            bool straddles = (flags & FlagCanStraddle) != 0
                                && (pt.LeafPart.Length == 0 || name.StartsWith(pt.LeafPart, StringComparison.OrdinalIgnoreCase));
                            if (!inDir && !straddles)
                            {
                                matchedAll = false;
                                break;
                            }
                            if (straddles)
                            {
                                anyAnchored = true;
                                if (pt.LeafPart.Length > 0)
                                {
                                    int tier = name.Length == pt.LeafPart.Length ? 0 : 1;
                                    if (tier < anchoredLeafTier) anchoredLeafTier = tier;
                                }
                            }
                            bool exact = (flags & FlagInDirExact) != 0
                                || (straddles && (flags & FlagStraddleExact) != 0);
                            if (!exact)
                                ancestorPenalty++;
                        }
                        if (!matchedAll || (query.NameTerms.Length == 0 && !anyAnchored))
                            continue;
                    }

                    int nameTier = query.NameTerms.Length > 0
                        ? query.ComputeNameTier(name)
                        : anchoredLeafTier;
                    top.Consider(alias, dirTrim, name, isDirectory, ancestorPenalty, nameTier, ref buffer);
                }
            }
        }
        finally
        {
            ArrayPool<char>.Shared.Return(buffer);
        }
    }

    private static bool ContainsPathTerm(ReadOnlySpan<char> dirTrim, string term, out bool exactBoundary)
    {
        exactBoundary = false;
        int first = dirTrim.IndexOf(term, StringComparison.OrdinalIgnoreCase);
        if (first < 0)
            return false;
        if (term[0] == '/')
        {
            exactBoundary = true;
            return true;
        }
        int offset = first;
        while (true)
        {
            if (offset == 0 || dirTrim[offset - 1] == '/')
            {
                exactBoundary = true;
                return true;
            }
            int nextStart = offset + 1;
            if (nextStart >= dirTrim.Length)
                return true;
            int rel = dirTrim[nextStart..].IndexOf(term, StringComparison.OrdinalIgnoreCase);
            if (rel < 0)
                return true;
            offset = nextStart + rel;
        }
    }

    private static bool IsUncased(char c) => c is >= '0' and <= '9'
        or >= '\uAC00' and <= '\uD7A3'
        or >= '\u4E00' and <= '\u9FFF'
        or >= '\u3040' and <= '\u30FF';
}

internal readonly record struct PosixPathTerm(string Term, string ParentPart, string LeafPart);

internal sealed class PosixQuery
{
    internal string[] NameTerms { get; }
    internal PosixPathTerm[] PathTerms { get; }
    internal string? RequiredNameSubstring { get; }
    internal bool IsEmpty => NameTerms.Length == 0 && PathTerms.Length == 0;

    private PosixQuery(string[] nameTerms, PosixPathTerm[] pathTerms)
    {
        NameTerms = nameTerms;
        PathTerms = pathTerms;
        if (nameTerms.Length > 0)
            RequiredNameSubstring = nameTerms.MaxBy(static t => t.Length);
        else if (pathTerms.Length == 1 && pathTerms[0].LeafPart.Length > 0)
            RequiredNameSubstring = pathTerms[0].LeafPart;
    }

    internal static PosixQuery Parse(string input)
    {
        if (string.IsNullOrWhiteSpace(input))
            return new([], []);

        // Reuse SearchQuery.Parse directly whenever input has no literal backslashes so quote/whitespace
        // tokenization stays identical to the local address bar. If input contains '\', parse without
        // rewriting backslashes so POSIX filenames containing '\' remain searchable verbatim.
        if (!input.Contains('\\'))
        {
            var local = SearchQuery.Parse(input);
            if (local.Terms.Length == 0)
                return new([], []);
            var pathTerms = new PosixPathTerm[local.PathTerms.Length];
            for (int i = 0; i < local.PathTerms.Length; i++)
                pathTerms[i] = SplitPathTerm(local.PathTerms[i].Replace('\\', '/'));
            return new(local.NameTerms, pathTerms);
        }

        var nameList = new List<string>();
        var pathList = new List<PosixPathTerm>();
        var token = new StringBuilder();
        bool quoted = false;
        foreach (char character in input.Trim())
        {
            if (character == '"')
            {
                quoted = !quoted;
                continue;
            }
            if (char.IsWhiteSpace(character) && !quoted)
            {
                AddToken(token, nameList, pathList);
                continue;
            }
            if (character != '/' || token.Length == 0 || token[^1] != '/')
                token.Append(character);
        }
        AddToken(token, nameList, pathList);
        return new(nameList.ToArray(), pathList.ToArray());

        static void AddToken(StringBuilder sb, List<string> names, List<PosixPathTerm> paths)
        {
            if (sb.Length == 0) return;
            string term = sb.ToString();
            sb.Clear();
            if (term.Contains('/')) paths.Add(SplitPathTerm(term));
            else names.Add(term);
        }

        static PosixPathTerm SplitPathTerm(string term)
        {
            int split = term.LastIndexOf('/');
            return new(term, term[..split], term[(split + 1)..]);
        }
    }

    internal bool MatchesAllNameTerms(ReadOnlySpan<char> name)
    {
        for (int i = 0; i < NameTerms.Length; i++)
            if (!name.Contains(NameTerms[i], StringComparison.OrdinalIgnoreCase))
                return false;
        return true;
    }

    internal int ComputeNameTier(ReadOnlySpan<char> name)
    {
        if (NameTerms.Length == 1 && name.Equals(NameTerms[0], StringComparison.OrdinalIgnoreCase))
            return 0;
        if (name.StartsWith(NameTerms[0], StringComparison.OrdinalIgnoreCase))
            return 1;
        for (int i = 1; i < NameTerms.Length; i++)
            if (name.StartsWith(NameTerms[i], StringComparison.OrdinalIgnoreCase))
                return 2;
        return 3;
    }
}

internal sealed class SftpTopMatches
{
    private readonly int _limit;
    private readonly PriorityQueue<RankedHit, RankedHit> _heap;

    internal SftpTopMatches(int limit)
    {
        _limit = Math.Max(0, limit);
        _heap = new(Math.Min(_limit, 512), WorstFirst.Instance);
    }

    internal void Consider(string alias, ReadOnlySpan<char> dirTrim, ReadOnlySpan<char> name,
        bool isDirectory, int ancestorPenalty, int nameTier, ref char[] buffer)
    {
        if (_limit == 0)
            return;

        bool full = _heap.Count == _limit;
        if (full)
        {
            RankedHit worst = _heap.Peek();
            int scalar = CompareScalar(ancestorPenalty, nameTier, isDirectory, name.Length, worst);
            if (scalar > 0)
                return;
            if (scalar == 0)
            {
                int totalLength = 7 + alias.Length + dirTrim.Length + 1 + name.Length;
                EnsureCapacity(ref buffer, totalLength);
                "sftp://".AsSpan().CopyTo(buffer);
                int pos = 7;
                alias.AsSpan().CopyTo(buffer.AsSpan(pos));
                pos += alias.Length;
                dirTrim.CopyTo(buffer.AsSpan(pos));
                pos += dirTrim.Length;
                buffer[pos++] = '/';
                name.CopyTo(buffer.AsSpan(pos));
                ReadOnlySpan<char> fullPath = buffer.AsSpan(0, totalLength);
                if (ComparePath(fullPath, worst.Hit.FullPath) >= 0)
                    return;
            }
        }

        string absolutePath = string.Concat(dirTrim, "/".AsSpan(), name);
        var hit = new SearchHit(new SftpPath(alias, absolutePath).ToString(), isDirectory);
        var ranked = new RankedHit(hit, ancestorPenalty, nameTier, name.Length);
        if (full) _heap.DequeueEnqueue(ranked, ranked);
        else _heap.Enqueue(ranked, ranked);
    }

    internal int Limit => _limit;

    internal void Merge(SftpTopMatches other)
    {
        foreach (var (hit, _) in other._heap.UnorderedItems)
        {
            if (_heap.Count < _limit) _heap.Enqueue(hit, hit);
            else _heap.EnqueueDequeue(hit, hit);
        }
    }

    internal IReadOnlyList<SearchHit> Results()
    {
        if (_heap.Count == 0)
            return [];
        var result = new SearchHit[_heap.Count];
        for (int i = result.Length - 1; i >= 0; i--)
            result[i] = _heap.Dequeue().Hit;
        return result;
    }

    private static int CompareScalar(int ancestorPenalty, int nameTier, bool isDirectory, int nameLength, RankedHit other)
    {
        int result = ancestorPenalty.CompareTo(other.AncestorPenalty);
        if (result == 0) result = nameTier.CompareTo(other.NameTier);
        if (result == 0) result = other.Hit.IsDirectory.CompareTo(isDirectory);
        if (result == 0) result = nameLength.CompareTo(other.NameLength);
        return result;
    }

    private static int ComparePath(ReadOnlySpan<char> left, ReadOnlySpan<char> right)
    {
        int result = left.CompareTo(right, StringComparison.OrdinalIgnoreCase);
        return result != 0 ? result : left.CompareTo(right, StringComparison.Ordinal);
    }

    private static void EnsureCapacity(ref char[] buffer, int length)
    {
        if (buffer.Length >= length) return;
        ArrayPool<char>.Shared.Return(buffer);
        buffer = ArrayPool<char>.Shared.Rent(length);
    }

    private readonly record struct RankedHit(SearchHit Hit, int AncestorPenalty, int NameTier, int NameLength);

    private sealed class WorstFirst : IComparer<RankedHit>
    {
        internal static readonly WorstFirst Instance = new();
        public int Compare(RankedHit left, RankedHit right)
        {
            int result = CompareScalar(right.AncestorPenalty, right.NameTier, right.Hit.IsDirectory, right.NameLength, left);
            return result != 0 ? result : ComparePath(right.Hit.FullPath, left.Hit.FullPath);
        }
    }
}

internal static class SftpCatalogStore
{
    private const int Magic = 0x53435146; // "FQCS"
    private const int Version = 2;
    private const int DigestLength = 32;
    // Metadata plus record framing and the endpoint identity.
    private const long MaxFileBytes = SftpCatalogScan.MaxBytes + 16L * SftpCatalogScan.MaxDirectories + 1024 * 1024;

    internal static SftpCatalogSnapshot? Load(SftpCatalogIdentity identity, int maxDirectories, int maxEntries,
        CancellationToken token)
    {
        try
        {
            if (!File.Exists(identity.CachePath))
                return null;
            using var stream = new FileStream(identity.CachePath, FileMode.Open, FileAccess.Read,
                FileShare.Read | FileShare.Delete, 65536, FileOptions.SequentialScan);
            if (stream.Length < 20 + DigestLength || stream.Length > MaxFileBytes)
                return null;
            long payloadLength = stream.Length - DigestLength;
            byte[] computed = Digest(stream, payloadLength, token);
            Span<byte> expected = stackalloc byte[DigestLength];
            stream.ReadExactly(expected);
            if (!CryptographicOperations.FixedTimeEquals(computed, expected))
                return null;

            stream.Position = 0;
            using var reader = new BinaryReader(stream, Encoding.UTF8, leaveOpen: true);
            if (reader.ReadInt32() != Magic || reader.ReadInt32() != Version)
                return null;
            long ticks = reader.ReadInt64();
            if (ticks < DateTime.MinValue.Ticks || ticks > DateTime.MaxValue.Ticks)
                return null;
            var builtUtc = new DateTime(ticks, DateTimeKind.Utc);

            string[] expectedFields = identity.Fields;
            if (reader.ReadInt32() != expectedFields.Length)
                return null;
            byte[] utf8 = new byte[4096];
            for (int i = 0; i < expectedFields.Length; i++)
                if (!string.Equals(ReadUtf8(reader, stream, payloadLength, ref utf8), expectedFields[i], StringComparison.Ordinal))
                    return null;

            int skipped = reader.ReadInt32();
            bool limited = reader.ReadBoolean();
            if (skipped < 0) return null;
            var gaps = SftpCatalogGaps.Create(skipped, limited);

            int directoryCount = reader.ReadInt32();
            if (directoryCount < 0 || directoryCount > maxDirectories + 1 || directoryCount > payloadLength - stream.Position)
                return null;

            var directories = new IndexDirectory[directoryCount];
            int totalEntries = 0;
            for (int i = 0; i < directoryCount; i++)
            {
                token.ThrowIfCancellationRequested();
                string dirPath = ReadUtf8(reader, stream, payloadLength, ref utf8);
                if (!dirPath.StartsWith('/') || (dirPath.Length > 1 && dirPath[^1] == '/') || dirPath.Any(char.IsControl))
                    return null;
                int entryCount = reader.ReadInt32();
                if (entryCount < 0 || entryCount > maxEntries - totalEntries)
                    return null;
                string packed = ReadUtf8(reader, stream, payloadLength, ref utf8);
                if (!IsValidPacked(packed, entryCount))
                    return null;
                totalEntries += entryCount;
                directories[i] = new IndexDirectory(dirPath, packed, entryCount);
            }

            return stream.Position == payloadLength
                ? new SftpCatalogSnapshot(directories, totalEntries, gaps, builtUtc)
                : null;
        }
        catch (OperationCanceledException) when (token.IsCancellationRequested) { throw; }
        catch (Exception ex) when (ex is InvalidDataException or EndOfStreamException or IOException
            or UnauthorizedAccessException or ArgumentException or FormatException or OverflowException)
        {
            return null;
        }
    }

    internal static bool Save(SftpCatalogIdentity identity, SftpCatalogSnapshot snapshot, object storeGate,
        Func<bool> canCommit, CancellationToken token)
    {
        string directory = Path.GetDirectoryName(identity.CachePath)!;
        string temporary = identity.CachePath + "." + Guid.NewGuid().ToString("N") + ".tmp";
        try
        {
            Directory.CreateDirectory(directory);
            using (var stream = new FileStream(temporary, FileMode.CreateNew, FileAccess.ReadWrite,
                FileShare.None, 65536, FileOptions.SequentialScan))
            {
                using (var writer = new BinaryWriter(stream, Encoding.UTF8, leaveOpen: true))
                {
                    writer.Write(Magic);
                    writer.Write(Version);
                    writer.Write(snapshot.BuiltUtc.Ticks);
                    string[] fields = identity.Fields;
                    writer.Write(fields.Length);
                    foreach (string field in fields)
                        writer.Write(field);
                    writer.Write(snapshot.Gaps?.Skipped ?? 0);
                    writer.Write(snapshot.Gaps?.Limited ?? false);
                    writer.Write(snapshot.DirectoryCount);
                    foreach (var dir in snapshot.Directories)
                    {
                        token.ThrowIfCancellationRequested();
                        writer.Write(dir.Path);
                        writer.Write(dir.Count);
                        writer.Write(dir.Packed);
                    }
                }
                long length = stream.Position;
                stream.Position = 0;
                byte[] digest = Digest(stream, length, token);
                stream.Write(digest);
                stream.Flush(flushToDisk: true);
            }

            token.ThrowIfCancellationRequested();
            lock (storeGate)
            {
                if (!canCommit())
                    return false;
                File.Move(temporary, identity.CachePath, overwrite: true);
                DeleteOtherAliasCachesLocked(directory, identity.AliasKey, keepPath: identity.CachePath);
                return true;
            }
        }
        catch (OperationCanceledException) when (token.IsCancellationRequested) { return false; }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { return false; }
        finally
        {
            TryDeleteFile(temporary);
        }
    }

    internal static void DeleteForAlias(string sessionPath, string alias, object storeGate, Func<bool> canDelete)
    {
        string directory = SftpCatalogIdentity.SidecarDirectory(sessionPath);
        string aliasKey = SftpCatalogIdentity.ComputeAliasKey(alias);
        lock (storeGate)
        {
            if (!canDelete() || !Directory.Exists(directory))
                return;
            DeleteOtherAliasCachesLocked(directory, aliasKey, keepPath: null);
        }
    }

    internal static void DeleteExact(string cachePath, object storeGate, Func<bool> canDelete)
    {
        lock (storeGate)
        {
            if (!canDelete())
                return;
            TryDeleteFile(cachePath);
        }
    }

    private static void DeleteOtherAliasCachesLocked(string directory, string aliasKey, string? keepPath)
    {
        try
        {
            foreach (string file in Directory.EnumerateFiles(directory, aliasKey + "-*.catalog"))
            {
                if (!file.EndsWith(".v1.catalog", StringComparison.OrdinalIgnoreCase) &&
                    !file.EndsWith(".v2.catalog", StringComparison.OrdinalIgnoreCase)) continue;
                if (keepPath is not null && file.Equals(keepPath, StringComparison.OrdinalIgnoreCase))
                    continue;
                TryDeleteFile(file);
            }
        }
        catch (IOException) { }
        catch (UnauthorizedAccessException) { }
    }

    private static void TryDeleteFile(string path)
    {
        try
        {
            if (File.Exists(path))
                File.Delete(path);
        }
        catch (IOException) { }
        catch (UnauthorizedAccessException) { }
    }

    internal static bool IsValidPacked(string packed, int expectedCount)
    {
        ReadOnlySpan<char> span = packed.AsSpan();
        if (span.Contains('/') || span.IndexOfAnyInRange('\x01', '\x1f') >= 0 || span.IndexOfAnyInRange('\x7f', '\x9f') >= 0)
            return false;
        int count = 0;
        for (int pos = 0; pos < span.Length;)
        {
            char mark = span[pos];
            if (mark is not (IndexDirectory.FolderMark or IndexDirectory.FileMark))
                return false;
            ReadOnlySpan<char> rest = span[(pos + 1)..];
            int end = rest.IndexOf(IndexDirectory.Separator);
            if (end <= 0 || rest[..end] is "." or ".." || mark == IndexDirectory.FolderMark && rest[..end] is SftpFileOps.TrashName)
                return false;
            pos += end + 2;
            count++;
        }
        return count == expectedCount;
    }

    private static string ReadUtf8(BinaryReader reader, Stream stream, long payloadLength, ref byte[] utf8)
    {
        int length = reader.Read7BitEncodedInt();
        if (length < 0 || length > payloadLength - stream.Position)
            throw new InvalidDataException("Invalid catalog string length.");
        if (length > utf8.Length) utf8 = new byte[Math.Max(utf8.Length * 2, length)];
        stream.ReadExactly(utf8.AsSpan(0, length));
        return Encoding.UTF8.GetString(utf8, 0, length);
    }

    private static byte[] Digest(Stream stream, long length, CancellationToken token)
    {
        using var hash = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
        byte[] buffer = new byte[65536];
        while (length > 0)
        {
            token.ThrowIfCancellationRequested();
            int read = stream.Read(buffer, 0, (int)Math.Min(buffer.Length, length));
            if (read == 0)
                throw new EndOfStreamException();
            hash.AppendData(buffer, 0, read);
            length -= read;
        }
        return hash.GetHashAndReset();
    }
}

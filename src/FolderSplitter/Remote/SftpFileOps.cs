using System.Globalization;
using Renci.SshNet;
using Renci.SshNet.Common;

namespace QuadExplorer;

internal enum SftpFileIssue { InvalidName, Conflict, Changed, Unsafe, Recursive, TooLarge }

internal sealed class SftpFileException(SftpFileIssue issue, string path) : IOException(path)
{
    internal SftpFileIssue Issue { get; } = issue;
    internal string ItemPath { get; } = path;
}

internal static class SftpFileOps
{
    internal const string TrashName = ".foldersplitter-trash";
    private const int MaxDeleteDepth = 64;
    private const int MaxDeleteEntries = 50_000;
    private const string BatchStamp = "yyyyMMdd'T'HHmmssfff'Z'";
    private readonly record struct DeleteNode(string Path, SftpEntry Entry);

    internal static string NewBatch() => DateTime.UtcNow.ToString(BatchStamp, CultureInfo.InvariantCulture) + "-" + Guid.NewGuid().ToString("N");
    internal static bool ValidBatch(string name) => TryBatchTime(name, out _);
    private static bool TryBatchTime(string name, out DateTime value)
    {
        value = default;
        return name.Length == 52 && name[19] == '-' && name.AsSpan(20).IndexOfAnyExcept("0123456789abcdef") < 0 &&
            DateTime.TryParseExact(name.AsSpan(0, 19), BatchStamp, CultureInfo.InvariantCulture,
                DateTimeStyles.AssumeUniversal | DateTimeStyles.AdjustToUniversal, out value);
    }

    internal static string BatchLabel(string name) => TryBatchTime(name, out var time)
        ? $"{time.ToLocalTime():yyyy-MM-dd HH:mm:ss} · {name[^6..]}" : name;

    internal static string DisplayName(string directory, SftpEntry entry) =>
        entry.IsDirectory && directory.EndsWith("/" + TrashName, StringComparison.Ordinal) ? BatchLabel(entry.Name) : entry.Name;

    internal static async Task CreateAsync(SftpSite site, string directory, string name, CancellationToken token)
    {
        using var linked = CancellationTokenSource.CreateLinkedTokenSource(token, site.Lifetime);
        await site.UseAsync(client =>
        {
            ValidateDirectory(directory);
            ValidateName(name);
            InspectDirectory(client, site.Root, directory);
            string path = SftpPath.Join(directory, name);
            EnsureAbsent(client, directory, name, linked.Token);
            linked.Token.ThrowIfCancellationRequested();
            client.CreateDirectory(path);
            return 0;
        }, linked.Token).ConfigureAwait(false);
    }

    internal static Task RenameAsync(SftpSite site, string directory, SftpEntry entry, string name, CancellationToken token) =>
        RelocateAsync(site, directory, [entry], directory, name, null, token);

    internal static Task MoveAsync(SftpSite site, string directory, IReadOnlyList<SftpEntry> entries, string destination, CancellationToken token) =>
        RelocateAsync(site, directory, entries, destination, null, null, token);

    internal static Task TrashAsync(SftpSite site, string directory, IReadOnlyList<SftpEntry> entries, string batch, CancellationToken token) =>
        RelocateAsync(site, directory, entries, directory, null, batch, token);

    internal static Task RestoreAsync(SftpSite site, string directory, string batch, CancellationToken token) =>
        RelocateAsync(site, directory, null, directory, null, batch, token);

    // A restore reads its exact names from the server, not a client-side log. All
    // four operations use the same no-replace SFTP rename; no copy/delete fallback.
    private static async Task RelocateAsync(SftpSite site, string directory, IReadOnlyList<SftpEntry>? selection,
        string destination, string? rename, string? batch, CancellationToken token)
    {
        using var linked = CancellationTokenSource.CreateLinkedTokenSource(token, site.Lifetime);
        CancellationToken ct = linked.Token;
        ValidateDirectory(directory);
        ValidateDirectory(destination);
        if (rename != null) ValidateName(rename);
        bool restore = selection == null;
        bool trash = batch != null && !restore;
        string vault = SftpPath.Join(directory, TrashName);
        string source = directory;
        if (batch != null)
        {
            if (!ValidBatch(batch)) throw new SftpFileException(SftpFileIssue.InvalidName, batch);
            if (restore) source = SftpPath.Join(vault, batch);
            else destination = SftpPath.Join(vault, batch);
        }
        var (items, root, target, createVault) = await site.UseAsync(c =>
        {
            var parent = InspectDirectory(c, site.Root, directory);
            string canonicalRoot = CanonicalRoot(c, site);
            var from = Listing(c, directory, ct);
            bool vaultExists = from.TryGetValue(TrashName, out var existing);
            if (batch != null && vaultExists)
            {
                if (existing!.IsLink || !existing.IsDirectory) throw new SftpFileException(SftpFileIssue.Unsafe, vault);
                InspectDirectory(c, site.Root, vault);
                if (trash) EnsureAbsent(c, vault, batch, ct);
            }
            var to = from;
            string canonicalTarget = parent.CanonicalPath;
            if (restore)
            {
                if (!vaultExists) throw new SftpFileException(SftpFileIssue.Changed, vault);
                InspectDirectory(c, site.Root, source);
                from = Listing(c, source, ct, strict: true);
            }
            else if (!trash && destination != directory)
            {
                canonicalTarget = InspectDirectory(c, site.Root, destination).CanonicalPath;
                to = Listing(c, destination, ct);
            }
            var entries = selection ?? from.Values.ToArray();
            ValidateSelection(source, entries, from, site.Root);
            foreach (var entry in entries)
            {
                string name = rename ?? entry.Name;
                if (!trash && to.ContainsKey(name)) throw new SftpFileException(SftpFileIssue.Conflict, SftpPath.Join(destination, name));
            }
            return (entries, canonicalRoot, canonicalTarget, !vaultExists);
        }, ct).ConfigureAwait(false);

        // Check the whole batch before changing anything. Yield between entries so
        // navigation need not wait behind a very large selection on a slow server.
        foreach (var item in items)
        {
            string path = SftpPath.Join(source, item.Name);
            var meta = await site.UseAsync(c => InspectEntry(c, site.Root, path, item, root), ct).ConfigureAwait(false);
            if (!trash && item.IsDirectory && SftpTransfer.IsSameOrDescendantPosix(meta.CanonicalPath, target))
                throw new SftpFileException(SftpFileIssue.Recursive, path);
        }
        if (trash)
        {
            await site.UseAsync(c =>
            {
                InspectDirectory(c, site.Root, directory);
                if (createVault) CreatePrivateDirectory(c, site, vault);
                else InspectDirectory(c, site.Root, vault);
                ct.ThrowIfCancellationRequested();
                CreatePrivateDirectory(c, site, destination);
                return 0;
            }, ct).ConfigureAwait(false);
        }
        int moved = 0;
        try
        {
            foreach (var item in items)
            {
                string oldPath = SftpPath.Join(source, item.Name);
                string newPath = SftpPath.Join(destination, rename ?? item.Name);
                await site.UseAsync(c =>
                {
                    InspectDirectory(c, site.Root, destination);
                    InspectEntry(c, site.Root, oldPath, item, root);
                    if (c.Exists(newPath)) throw new SftpFileException(SftpFileIssue.Conflict, newPath);
                    ct.ThrowIfCancellationRequested();
                    c.RenameFile(oldPath, newPath, isPosix: false);
                    return 0;
                }, ct).ConfigureAwait(false);
                moved++;
            }
        }
        finally
        {
            if (trash && moved == 0 && site.IsConnected) await RemoveEmptyBatchAsync(site, destination).ConfigureAwait(false);
        }
        if (restore) await RemoveEmptyBatchAsync(site, source).ConfigureAwait(false);
    }

    internal static async Task DeleteAsync(SftpSite site, string directory, IReadOnlyList<SftpEntry> entries, CancellationToken token)
    {
        using var linked = CancellationTokenSource.CreateLinkedTokenSource(token, site.Lifetime);
        CancellationToken ct = linked.Token;
        ct.ThrowIfCancellationRequested();
        bool inVault = SftpPath.Leaf(directory) == TrashName;
        ValidateDirectory(inVault ? SftpPath.Parent(directory) : directory);
        var root = await site.UseAsync(c =>
        {
            InspectDirectory(c, site.Root, directory);
            ValidateSelection(directory, entries, Listing(c, directory, ct), site.Root);
            if (inVault && entries.Any(e => !e.IsDirectory || !ValidBatch(e.Name)))
                throw new SftpFileException(SftpFileIssue.Unsafe, directory);
            return CanonicalRoot(c, site);
        }, ct).ConfigureAwait(false);

        // Append descendants after their parents, then execute in reverse. Do
        // not unlink anything before every directory has passed preflight.
        var plan = new List<DeleteNode>();
        var visited = new HashSet<string>(StringComparer.Ordinal);
        async Task Plan(string parent, SftpEntry item, int depth)
        {
            ct.ThrowIfCancellationRequested();
            string path = SftpPath.Join(parent, item.Name);
            if (depth >= MaxDeleteDepth || plan.Count >= MaxDeleteEntries) throw new SftpFileException(SftpFileIssue.TooLarge, path);
            plan.Add(new(path, item));
            if (!item.IsDirectory) return;
            var children = await site.UseAsync(c =>
            {
                var meta = InspectEntry(c, site.Root, path, item, root);
                if (!visited.Add(meta.CanonicalPath)) throw new SftpFileException(SftpFileIssue.Unsafe, path);
                return Listing(c, path, ct, strict: true, limit: MaxDeleteEntries - plan.Count);
            }, ct).ConfigureAwait(false);
            foreach (var child in children.Values) await Plan(path, child, depth + 1).ConfigureAwait(false);
        }
        foreach (var item in entries) await Plan(directory, item, 0).ConfigureAwait(false);
        for (int i = plan.Count - 1; i >= 0; --i)
        {
            var node = plan[i];
            await site.UseAsync(c =>
            {
                InspectEntry(c, site.Root, node.Path, node.Entry, root);
                ct.ThrowIfCancellationRequested();
                if (node.Entry.IsDirectory) c.DeleteDirectory(node.Path);
                else c.DeleteFile(node.Path);
                return 0;
            }, ct).ConfigureAwait(false);
        }
    }

    private static void ValidateDirectory(string path)
    {
        if (!path.StartsWith('/') || path.Contains('\\') || path.Any(char.IsControl) || SftpPath.Normalize(path) != path || SftpPath.InTrash(path))
            throw new SftpFileException(SftpFileIssue.Unsafe, path);
    }

    private static void ValidateName(string name)
    {
        if (!SftpPath.ValidName(name) || name.Contains('\\') || name == TrashName)
            throw new SftpFileException(SftpFileIssue.InvalidName, name);
    }

    private static void ValidateSelection(string directory, IReadOnlyList<SftpEntry> entries,
        Dictionary<string, SftpEntry> live, string root)
    {
        if (entries.Count == 0) throw new SftpFileException(SftpFileIssue.Changed, directory);
        var seen = new HashSet<string>(StringComparer.Ordinal);
        foreach (var entry in entries)
        {
            ValidateName(entry.Name);
            string path = SftpPath.Join(directory, entry.Name);
            if (entry.IsLink || !seen.Add(entry.Name) || SftpTransfer.IsSameOrDescendantPosix(path, root))
                throw new SftpFileException(SftpFileIssue.Unsafe, path);
            if (!live.TryGetValue(entry.Name, out var current) || current.IsDirectory != entry.IsDirectory ||
                current.ModifiedUtc != entry.ModifiedUtc || (!entry.IsDirectory && current.Size != entry.Size))
                throw new SftpFileException(SftpFileIssue.Changed, path);
            if (current.IsLink) throw new SftpFileException(SftpFileIssue.Unsafe, path);
        }
    }

    private static Dictionary<string, SftpEntry> Listing(SftpClient client, string directory, CancellationToken ct,
        bool strict = false, int limit = int.MaxValue)
    {
        var items = new Dictionary<string, SftpEntry>(StringComparer.Ordinal);
        foreach (var child in client.ListDirectory(directory))
        {
            ct.ThrowIfCancellationRequested();
            if (child.Name is "." or "..") continue;
            if (items.Count >= limit) throw new SftpFileException(SftpFileIssue.TooLarge, directory);
            bool unsafeEntry = child.IsSymbolicLink || (!child.IsDirectory && !child.IsRegularFile);
            if (strict && (unsafeEntry || !SftpPath.ValidName(child.Name) || child.Name.Contains('\\')))
                throw new SftpFileException(SftpFileIssue.Unsafe, directory);
            if (!items.TryAdd(child.Name, new(child.Name, child.IsDirectory, child.Length, child.LastWriteTimeUtc, unsafeEntry)))
                throw new SftpFileException(SftpFileIssue.Unsafe, directory);
        }
        return items;
    }

    private static void EnsureAbsent(SftpClient client, string parent, string name, CancellationToken ct)
    {
        foreach (var child in client.ListDirectory(parent))
        {
            ct.ThrowIfCancellationRequested();
            if (child.Name == name) throw new SftpFileException(SftpFileIssue.Conflict, SftpPath.Join(parent, name));
        }
    }

    private static string CanonicalRoot(SftpClient client, SftpSite site) => site.Root == "/" ? "/" : client.Get(site.Root).FullName;

    private static SftpTransfer.RemoteMeta InspectPath(SftpClient client, string siteRoot, string path)
    {
        try
        {
            return SftpTransfer.InspectRemotePathCore(client, siteRoot, path, null);
        }
        catch (SftpPathNotFoundException)
        {
            throw new SftpFileException(SftpFileIssue.Changed, path);
        }
        catch (IOException)
        {
            throw new SftpFileException(SftpFileIssue.Unsafe, path);
        }
    }

    private static SftpTransfer.RemoteMeta InspectDirectory(SftpClient client, string siteRoot, string path)
    {
        SftpTransfer.RemoteMeta meta = InspectPath(client, siteRoot, path);
        if (!meta.IsDirectory)
            throw new SftpFileException(SftpFileIssue.Changed, path);
        return meta;
    }

    private static SftpTransfer.RemoteMeta InspectEntry(
        SftpClient client,
        string siteRoot,
        string path,
        SftpEntry expected,
        string canonicalRoot)
    {
        SftpTransfer.RemoteMeta meta = InspectPath(client, siteRoot, path);
        if (SftpTransfer.IsSameOrDescendantPosix(meta.CanonicalPath, canonicalRoot))
            throw new SftpFileException(SftpFileIssue.Unsafe, path);
        if (meta.IsDirectory != expected.IsDirectory)
            throw new SftpFileException(SftpFileIssue.Changed, path);
        if (!expected.IsDirectory && (meta.Size != expected.Size || meta.ModifiedUtc != expected.ModifiedUtc))
            throw new SftpFileException(SftpFileIssue.Changed, path);
        return meta;
    }

    private static void CreatePrivateDirectory(SftpClient client, SftpSite site, string path)
    {
        client.CreateDirectory(path);
        InspectDirectory(client, site.Root, path);
        // Request owner-only access before moving any file into this directory.
        var attrs = client.GetAttributes(path);
        attrs.OwnerCanRead = attrs.OwnerCanWrite = attrs.OwnerCanExecute = true;
        attrs.GroupCanRead = attrs.GroupCanWrite = attrs.GroupCanExecute = false;
        attrs.OthersCanRead = attrs.OthersCanWrite = attrs.OthersCanExecute = false;
        client.SetAttributes(path, attrs);
    }

    private static async Task RemoveEmptyBatchAsync(SftpSite site, string path)
    {
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(5));
        try
        {
            await site.UseAsync(c =>
            {
                InspectDirectory(c, site.Root, path);
                c.DeleteDirectory(path); // SFTP rmdir only succeeds if the batch is empty.
                return 0;
            }, timeout.Token).ConfigureAwait(false);
        }
        catch (Exception ex) when (ex is SshException or IOException or OperationCanceledException or ObjectDisposedException)
        {
            // Cleanup must not mask a failed rename or turn restored files into a retry.
        }
    }
}

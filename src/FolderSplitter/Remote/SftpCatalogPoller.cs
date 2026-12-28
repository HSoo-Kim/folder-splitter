using System.Text;
using QuadExplorer.Search;
using Renci.SshNet.Common;

namespace QuadExplorer;

// SFTP-only servers have no change feed and often only one-second timestamps.
// Probe attributes in rotation, reserving a smaller budget for same-mtime repairs.
internal sealed class SftpCatalogPoller
{
    private const int MaxStatsPerTick = 64, MaxListsPerTick = 16, MaxRepairListsPerTick = 6;
    private const int HugeDirThreshold = 10_000, HugeDirRepairIntervalMs = 60_000;
    private const int RetryIntervalMs = 30_000;
    private readonly SftpSite site;
    private readonly HashSet<string> roots;
    private readonly Dictionary<string, DirState> dirs = new(StringComparer.Ordinal);
    private readonly Queue<DirState> rotation = new(), repair = new(), discovery = new();
    private long nextRotation;
    internal int RevokedListings { get; private set; }

    private sealed class DirState(string path, int depth)
    {
        internal readonly string Path = path;
        internal readonly int Depth = depth;
        internal IndexDirectory[]? Blocks;
        internal DateTime? LastWriteUtc;
        internal long RetryAt, RepairAt;
        internal bool ListingRevoked;
    }

    internal SftpCatalogPoller(SftpSite site, string[] roots, SftpCatalogSnapshot baseline)
    {
        this.site = site;
        this.roots = new(roots.Where(root => !SftpPath.InTrash(root)), StringComparer.Ordinal);
        foreach (string root in this.roots) Track(root, 0);
        foreach (var block in baseline.Directories)
        {
            int depth = int.MaxValue;
            foreach (string root in this.roots)
                if (SftpTransfer.IsSameOrDescendantPosix(root, block.Path))
                    depth = Math.Min(depth, block.Path.AsSpan(root == "/" ? 0 : root.Length).Count('/'));
            if (depth > SftpCatalogScan.MaxDepth) continue; // synthetic parent row
            var state = Track(block.Path, depth);
            state.Blocks = state.Blocks == null ? [block] : [..state.Blocks, block];
            if (block.Count >= HugeDirThreshold) state.RepairAt = Environment.TickCount64 + HugeDirRepairIntervalMs;
        }
    }

    private DirState Track(string path, int depth)
    {
        if (dirs.TryGetValue(path, out var known)) return known;
        var state = dirs[path] = new(path, depth);
        rotation.Enqueue(state);
        repair.Enqueue(state);
        return state;
    }

    internal async Task<Dictionary<string, IndexDirectory[]?>> PollAsync(IReadOnlyCollection<string> urgent, CancellationToken token)
    {
        long now = Environment.TickCount64;
        var changes = new Dictionary<string, IndexDirectory[]?>(StringComparer.Ordinal);
        var visited = new HashSet<DirState>();
        int listed = 0;
        long received = 0;
        int entries = 0, records = 0;

        foreach (string path in urgent)
        {
            string parent = path;
            while (parent != "/" && !dirs.ContainsKey(parent)) parent = SftpPath.Parent(parent);
            if (dirs.TryGetValue(parent, out var state)) await Visit(state, true, true).ConfigureAwait(false);
        }
        // A rapid sequence of tab opens must not accelerate the background cycle.
        if (now >= nextRotation)
        {
            nextRotation = now + 2000;
            await Rotate(repair, Math.Min(MaxRepairListsPerTick, dirs.Count), true).ConfigureAwait(false);
            await Rotate(rotation, Math.Min(MaxStatsPerTick, dirs.Count), false).ConfigureAwait(false);
        }
        while (listed < MaxListsPerTick && discovery.TryDequeue(out var state))
            if (dirs.GetValueOrDefault(state.Path) == state) await Visit(state, true, false).ConfigureAwait(false);
        return changes;

        async Task Rotate(Queue<DirState> queue, int budget, bool force)
        {
            int remaining = queue.Count;
            while (remaining-- > 0 && budget > 0 && listed < MaxListsPerTick)
            {
                token.ThrowIfCancellationRequested();
                var current = queue.Dequeue();
                if (dirs.GetValueOrDefault(current.Path) != current) continue;
                queue.Enqueue(current);
                if (force && current.RepairAt > now || visited.Contains(current)) continue;
                await Visit(current, force, false).ConfigureAwait(false);
                budget--;
            }
        }

        async Task Visit(DirState dir, bool force, bool priority)
        {
            if (!visited.Add(dir) || !priority && dir.RetryAt > now) return;
            string path = dir.Path;
            try
            {
                var attrs = await site.UseAsync(c => c.GetAttributes(path), token).ConfigureAwait(false);
                if (!attrs.IsDirectory || attrs.IsSymbolicLink) { Remove(path); return; }
                if (!force && dir.Blocks != null && (dir.LastWriteUtc == null || dir.LastWriteUtc == attrs.LastWriteTimeUtc))
                {
                    dir.LastWriteUtc = attrs.LastWriteTimeUtc;
                    return;
                }
                listed++;
                var blocks = new List<IndexDirectory>();
                var children = new HashSet<string>(StringComparer.Ordinal);
                int count = 0;
                var packed = new StringBuilder();
                void Flush()
                {
                    string text = packed.ToString();
                    received += Encoding.UTF8.GetByteCount(text) + Encoding.UTF8.GetByteCount(path);
                    if (received > SftpCatalogScan.MaxBytes || ++records > SftpCatalogScan.MaxDirectories)
                        throw new InvalidDataException("Server directory metadata limit reached.");
                    blocks.Add(new(path, text, count));
                    packed.Clear();
                    count = 0;
                }
                await site.ReadNamesAsync(path, (name, directory) =>
                {
                    if (!SftpPath.ValidName(name) || directory && name == SftpFileOps.TrashName) return true;
                    if (++entries > SftpCatalogScan.MaxEntries) throw new InvalidDataException("Server entry limit reached.");
                    if (directory && dir.Depth < SftpCatalogScan.MaxDepth && !(path == "/" && SftpCatalogScan.IsVirtualRoot(name)))
                        children.Add(SftpPath.Join(path, name));
                    IndexDirectory.Append(packed, name, directory);
                    count++;
                    if (packed.Length >= SftpCatalogScan.BlockSize) Flush();
                    return true;
                }, token).ConfigureAwait(false);
                Flush();
                ClearRevocation(dir);
                dir.LastWriteUtc = attrs.LastWriteTimeUtc;
                dir.RepairAt = blocks.Sum(b => b.Count) >= HugeDirThreshold ? now + HugeDirRepairIntervalMs : 0;
                if (dir.Blocks != null && dir.Blocks.Select(b => b.Packed).SequenceEqual(blocks.Select(b => b.Packed))) return;
                if (dir.Blocks != null)
                    foreach (string child in ChildPaths(dir.Blocks))
                        if (!children.Contains(child) && !roots.Contains(child)) Remove(child);
                foreach (string child in children)
                    if (!dirs.ContainsKey(child) && dirs.Count < SftpCatalogScan.MaxDirectories)
                        discovery.Enqueue(Track(child, dir.Depth + 1));
                changes[path] = dir.Blocks = blocks.ToArray();
            }
            catch (SftpPathNotFoundException) when (site.IsConnected) { Remove(path); }
            catch (SftpPermissionDeniedException) when (site.IsConnected)
            {
                dir.RetryAt = now + RetryIntervalMs;
                // Withdraw a formerly readable listing without losing its place in the retry rotation.
                if (dir.Blocks != null)
                {
                    dir.ListingRevoked = true;
                    RevokedListings++;
                    ClearListing(dir);
                }
            }
            catch (Exception ex) when (site.IsConnected && (ex is UnauthorizedAccessException ||
                ex is SshException and not SshConnectionException and not SshOperationTimeoutException))
            {
                dir.RetryAt = now + RetryIntervalMs;
            }
        }

        void Remove(string path)
        {
            if (!dirs.TryGetValue(path, out var state)) return;
            if (!roots.Contains(path)) dirs.Remove(path);
            ClearRevocation(state);
            ClearListing(state);
        }

        void ClearListing(DirState state)
        {
            if (state.Blocks == null) return;
            foreach (string child in ChildPaths(state.Blocks))
                if (!roots.Contains(child)) Remove(child);
            state.Blocks = null;
            changes[state.Path] = null;
        }

        void ClearRevocation(DirState state)
        {
            if (!state.ListingRevoked) return;
            state.ListingRevoked = false;
            state.RetryAt = 0;
            RevokedListings--;
        }
    }

    private static IEnumerable<string> ChildPaths(IndexDirectory[] blocks)
    {
        foreach (var block in blocks)
        {
            string packed = block.Packed;
            for (int pos = 0; pos < packed.Length;)
            {
                int end = packed.IndexOf(IndexDirectory.Separator, pos + 1);
                if (packed[pos] == IndexDirectory.FolderMark)
                    yield return SftpPath.Join(block.Path, packed[(pos + 1)..end]);
                pos = end + 1;
            }
        }
    }
}

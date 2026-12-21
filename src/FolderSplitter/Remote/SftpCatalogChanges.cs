using System.Text;
using QuadExplorer.Search;

namespace QuadExplorer;

internal sealed partial class SftpCatalogSnapshot
{
    // Group by directory, not by file. A batch copies only the affected buckets;
    // queries already running can finish against their original immutable snapshot.
    private readonly long metadataBytes;

    private SftpCatalogSnapshot(IndexDirectory[][] pages, int records, int items, long bytes, SftpCatalogGaps? gaps)
    {
        this.pages = pages;
        DirectoryCount = records;
        Count = items;
        metadataBytes = bytes;
        Gaps = gaps;
        BuiltUtc = DateTime.UtcNow;
    }

    private static int Bytes(IndexDirectory dir) => Encoding.UTF8.GetByteCount(dir.Path) + Encoding.UTF8.GetByteCount(dir.Packed);

    // Preserve scan order for cache locality in the parallel name search. Only the
    // single writer uses the path map; readers hold the immutable pages alone.
    internal SftpCatalogSnapshot ForChanges(Dictionary<string, int> locations, CancellationToken token)
    {
        int size = 16;
        while (size < 8192 && size * 128 < DirectoryCount) size *= 2;
        var groups = new List<IndexDirectory>?[size];
        long bytes = 0;
        int index = 0;
        foreach (var dir in Directories)
        {
            token.ThrowIfCancellationRequested();
            int page = (int)((long)index++ * size / DirectoryCount);
            if (!locations.TryAdd(dir.Path, page)) page = locations[dir.Path];
            (groups[page] ??= []).Add(dir);
            bytes += Bytes(dir);
        }
        var result = new IndexDirectory[size][];
        for (int i = 0; i < size; i++) result[i] = groups[i]?.ToArray() ?? [];
        return new(result, DirectoryCount, Count, bytes, Gaps);
    }

    internal SftpCatalogSnapshot Apply(Dictionary<string, int> locations, Dictionary<string, IndexDirectory[]?> changes,
        string[] roots, SftpCatalogGaps? gaps, CancellationToken token)
    {
        if (changes.Count == 0)
            return Gaps == gaps ? this : new(pages, DirectoryCount, Count, metadataBytes, gaps);

        IEnumerable<IndexDirectory> Blocks(string path) => locations.TryGetValue(path, out int page)
            ? pages[page].Where(dir => dir.Path == path) : [];
        // Null means the directory disappeared or became unreadable. Follow only
        // the old catalog's directory edges, never scan unrelated path prefixes.
        var removed = new Queue<string>();
        foreach (var (path, replacement) in changes)
            if (replacement == null) removed.Enqueue(path);
        while (removed.TryDequeue(out var parent))
        {
            token.ThrowIfCancellationRequested();
            foreach (var block in Blocks(parent))
            {
                ReadOnlySpan<char> packed = block.Packed;
                while (!packed.IsEmpty)
                {
                    int end = packed.IndexOf(IndexDirectory.Separator);
                    if (packed[0] == IndexDirectory.FolderMark)
                    {
                        string child = string.Concat(parent == "/" ? "" : parent, "/", packed[1..end]);
                        if (!roots.Contains(child) && (!changes.TryGetValue(child, out var current) || current != null))
                        {
                            changes[child] = null;
                            removed.Enqueue(child);
                        }
                    }
                    packed = packed[(end + 1)..];
                }
            }
        }

        // Synthetic parent rows contain only the names of accessible top-level
        // search roots. Preserve siblings when one configured root vanishes.
        foreach (var group in roots.Where(root => root != "/" && !roots.Any(other => other != root &&
                     SftpTransfer.IsSameOrDescendantPosix(other, root))).GroupBy(SftpPath.Parent))
        {
            if (!group.Any(changes.ContainsKey)) continue;
            changes[group.Key] = group.Where(root => changes.TryGetValue(root, out var data) ? data != null : Blocks(root).Any())
                .Select(root => new IndexDirectory(group.Key, [new IndexEntry(SftpPath.Leaf(root), true)])).ToArray();
        }

        var next = (IndexDirectory[][])pages.Clone();
        int records = DirectoryCount, items = Count;
        long bytes = metadataBytes;
        int Page(string path) => locations.TryGetValue(path, out int page)
            ? page : StringComparer.Ordinal.GetHashCode(path) & (pages.Length - 1);
        foreach (var group in changes.GroupBy(change => Page(change.Key)))
        {
            token.ThrowIfCancellationRequested();
            var old = pages[group.Key];
            var updated = new List<IndexDirectory>(old.Length);
            foreach (var dir in old)
            {
                if (!changes.ContainsKey(dir.Path)) updated.Add(dir);
                else { records--; items -= dir.Count; bytes -= Bytes(dir); }
            }
            foreach (var (path, blocks) in group)
            {
                if (blocks == null || blocks.Length == 0)
                {
                    locations.Remove(path);
                    continue;
                }
                locations[path] = group.Key;
                foreach (var dir in blocks)
                {
                    updated.Add(dir);
                    records++;
                    items += dir.Count;
                    bytes += Bytes(dir);
                }
            }
            next[group.Key] = updated.ToArray();
        }
        if (items > SftpCatalogScan.MaxEntries || records > SftpCatalogScan.MaxDirectories || bytes > SftpCatalogScan.MaxBytes)
            throw new InvalidDataException("Server search index capacity reached.");
        return new(next, records, items, bytes, gaps);
    }
}

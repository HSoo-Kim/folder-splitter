using System.IO.Enumeration;

namespace QuadExplorer.Search;

internal sealed class IndexBuilder
{
    private static readonly EnumerationOptions Options = new()
    {
        AttributesToSkip = 0,
        IgnoreInaccessible = false,
        RecurseSubdirectories = false,
        ReturnSpecialDirectories = false
    };

    private readonly string[] _roots;
    private readonly string _storePath;
    private readonly string? _storeDirectory;
    private Dictionary<string, IndexDirectory> _directories = new(StringComparer.OrdinalIgnoreCase);
    private readonly HashSet<string> _denied = new(StringComparer.OrdinalIgnoreCase);
    private readonly HashSet<string> _transient = new(StringComparer.OrdinalIgnoreCase);
    private IndexDirectory[]? _publishedDirectories;
    private readonly IndexScope _scope;
    private readonly System.Text.StringBuilder _packed = new();

    internal IndexBuilder(string[] roots, string storePath, IndexScope? scope = null, FileIndex? snapshot = null)
    {
        _roots = roots;
        _storePath = storePath;
        _storeDirectory = Path.GetDirectoryName(storePath);
        _scope = (scope ?? IndexScope.ForSystem(roots)).Without(roots);
        if (snapshot is not null)
        {
            _directories.EnsureCapacity(snapshot.Directories.Length);
            foreach (var directory in snapshot.Directories)
                _directories[directory.Path] = directory;
            if (_directories.Count == snapshot.Directories.Length) _publishedDirectories = snapshot.Directories;
        }
    }

    internal FileIndex Build(CancellationToken cancellationToken)
    {
        // Keep the published snapshot readable during the scan. Unchanged folders
        // can share their immutable packed names with the new snapshot.
        var previous = _directories;
        _directories = new(previous.Count, previous.Comparer);
        _publishedDirectories = null;
        _denied.Clear();
        _transient.Clear();
        foreach (var root in _roots)
            ReadTree(root, cancellationToken, previous);
        RestoreTransient(previous.Values);
        return Snapshot();
    }

    internal FileIndex Reconcile(IEnumerable<string> changedPaths, CancellationToken cancellationToken)
    {
        var paths = changedPaths.Where(path => !IsExcluded(path))
            .Distinct(StringComparer.OrdinalIgnoreCase).OrderBy(path => path.Length).ToArray();
        var refreshedTrees = new List<string>();
        var parents = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var path in paths)
        {
            cancellationToken.ThrowIfCancellationRequested();
            if (!IsInScope(path) || HasReparseAncestor(path)
                || refreshedTrees.Any(tree => IsWithin(path, tree)))
                continue;
            if (_directories.ContainsKey(path) || IsTraversableDirectory(path))
            {
                // A batch can hold a renamed folder under its old spelling too; read it as it is on disk.
                var current = OnDiskName(path);
                var previous = _directories.Values.Where(directory => IsWithin(directory.Path, current)).ToArray();
                RemoveTree(current);
                ReadTree(current, cancellationToken);
                RestoreTransient(previous);
                refreshedTrees.Add(current);
            }
            var parent = Path.GetDirectoryName(path);
            if (parent is not null && IsInScope(parent))
                parents.Add(parent);
        }
        foreach (var parent in parents)
        {
            cancellationToken.ThrowIfCancellationRequested();
            if (IsTraversableDirectory(parent))
                ReadDirectory(parent, cancellationToken);
            else if (!_denied.Contains(parent))
                RemoveTree(parent);
        }
        return Snapshot();
    }

    internal bool IsExcluded(string path) => _scope.IsInsideSkipped(path) || IsStoreFile(path, _storePath);

    private static bool IsStoreFile(ReadOnlySpan<char> path, ReadOnlySpan<char> store) =>
        path.StartsWith(store, StringComparison.OrdinalIgnoreCase)
        && (path.Length == store.Length || path[store.Length] == '.' && path.EndsWith(".tmp", StringComparison.OrdinalIgnoreCase));

    private bool IsInScope(string path) => _roots.Any(root => IsWithin(path, root));

    private bool HasReparseAncestor(string path)
    {
        for (var parent = Path.GetDirectoryName(path); parent is not null && IsInScope(parent);
            parent = Path.GetDirectoryName(parent))
        {
            try
            {
                if ((File.GetAttributes(parent) & FileAttributes.ReparsePoint) != 0)
                    return true;
            }
            catch (IOException) { return false; }
            catch (UnauthorizedAccessException) { return true; }
        }
        return false;
    }

    internal static bool IsWithin(string path, string root) =>
        path.Equals(root, StringComparison.OrdinalIgnoreCase)
        || path.StartsWith(root, StringComparison.OrdinalIgnoreCase)
        && (root.EndsWith('\\') || path.Length > root.Length && path[root.Length] == '\\');

    private static string OnDiskName(string path)
    {
        var parent = Path.GetDirectoryName(path);
        var name = Path.GetFileName(path);
        if (parent is null || name.Length == 0)
            return path;
        try
        {
            foreach (var entry in Directory.EnumerateFileSystemEntries(parent, name))
                return Path.Combine(parent, Path.GetFileName(entry));
        }
        catch (IOException) { }
        catch (UnauthorizedAccessException) { }
        return path;
    }

    private bool IsTraversableDirectory(string path)
    {
        try
        {
            var attributes = File.GetAttributes(path);
            _denied.Remove(path);
            _transient.Remove(path);
            return (attributes & (FileAttributes.Directory | FileAttributes.ReparsePoint)) == FileAttributes.Directory;
        }
        catch (FileNotFoundException) { _denied.Remove(path); _transient.Remove(path); return false; }
        catch (DirectoryNotFoundException) { _denied.Remove(path); _transient.Remove(path); return false; }
        catch (IOException) { _denied.Add(path); _transient.Add(path); return false; }
        catch (UnauthorizedAccessException) { RemoveTree(path); _denied.Add(path); return false; }
    }

    // Reuse the published array across watcher batches that leave no changes.
    // Never mutate that array: a concurrent search may still be reading it.
    private void StoreDirectory(IndexDirectory directory)
    {
        _publishedDirectories = null;
        _directories[directory.Path] = directory;
    }

    private void RemoveDirectory(string path)
    {
        if (_directories.Remove(path)) _publishedDirectories = null;
    }

    private void RemoveTree(string path)
    {
        foreach (var key in _directories.Keys.Where(key => IsWithin(key, path)).ToArray())
            RemoveDirectory(key);
        _denied.RemoveWhere(key => IsWithin(key, path));
        _transient.RemoveWhere(key => IsWithin(key, path));
    }

    private void RestoreTransient(IEnumerable<IndexDirectory> previous)
    {
        if (_transient.Count == 0)
            return;
        foreach (var directory in previous)
        {
            for (string? path = directory.Path; path is not null && IsInScope(path); path = Path.GetDirectoryName(path))
            {
                if (_transient.Contains(path))
                {
                    StoreDirectory(directory);
                    break;
                }
            }
        }
    }

    private void ReadTree(string root, CancellationToken cancellationToken,
        Dictionary<string, IndexDirectory>? previous = null)
    {
        var pending = new Stack<string>();
        pending.Push(root);
        while (pending.TryPop(out var directory))
        {
            cancellationToken.ThrowIfCancellationRequested();
            if (_scope.SkipsContentsOf(directory) && !_roots.Contains(directory, StringComparer.OrdinalIgnoreCase))
            {
                RemoveDirectory(directory);
                continue;
            }
            try
            {
                var attributes = File.GetAttributes(directory);
                if ((attributes & FileAttributes.Directory) == 0)
                    continue;
                if ((attributes & FileAttributes.ReparsePoint) != 0)
                {
                    if (_roots.Contains(directory, StringComparer.OrdinalIgnoreCase))
                        StoreDirectory(new IndexDirectory(directory, "", 0));
                    continue;
                }
                foreach (var child in ReadDirectory(directory, cancellationToken, hasIndexedDescendants: false, previous))
                    pending.Push(child);
            }
            catch (UnauthorizedAccessException)
            {
                // ReadTree starts with an empty subtree; there is nothing to remove here.
                _denied.Add(directory);
            }
            catch (FileNotFoundException) { }
            catch (DirectoryNotFoundException) { }
            catch (IOException)
            {
                _denied.Add(directory);
                _transient.Add(directory);
            }
        }
    }

    private List<string> ReadDirectory(string path, CancellationToken cancellationToken, bool hasIndexedDescendants = true,
        Dictionary<string, IndexDirectory>? previous = null)
    {
        // The folder itself remains searchable, but none of its children should enter the index.
        if (hasIndexedDescendants && (_scope.SkipsContentsOf(path) || _scope.IsInsideSkipped(path))) return [];
        _packed.Clear();
        var count = 0;
        var children = new List<string>();
        bool containsStore = path.Equals(_storeDirectory, StringComparison.OrdinalIgnoreCase);
        _denied.Remove(path);
        _transient.Remove(path);
        try
        {
            foreach (var child in new FileSystemEnumerable<string?>(path, AddEntry, Options))
                if (child is not null) children.Add(child);
        }
        catch (UnauthorizedAccessException)
        {
            if (hasIndexedDescendants) RemoveTree(path);
            _denied.Add(path);
            return [];
        }
        catch (DirectoryNotFoundException)
        {
            if (hasIndexedDescendants) RemoveTree(path);
            return [];
        }
        catch (IOException)
        {
            _denied.Add(path);
            _transient.Add(path);
            return [];
        }
        // Always enumerate first, including after an offline change. Compare spelling
        // and entry order exactly so a case-only rename also replaces the record.
        if ((previous ?? _directories).TryGetValue(path, out var old) && old.Path == path
            && old.Count == count && _packed.Equals(old.Packed.AsSpan()))
        {
            if (previous is not null) StoreDirectory(old);
        }
        else
            StoreDirectory(new IndexDirectory(path, _packed.ToString(), count));
        return children;

        // Pack file names directly from the enumeration buffer. Only folders to
        // be traversed need full paths, and only reparse points need LinkTarget.
        string? AddEntry(ref FileSystemEntry entry)
        {
            cancellationToken.ThrowIfCancellationRequested();
            if (containsStore && IsStoreFile(entry.FileName, Path.GetFileName(_storePath.AsSpan()))) return null;
            IndexDirectory.Append(_packed, entry.FileName, entry.IsDirectory);
            count++;
            if (!entry.IsDirectory || hasIndexedDescendants) return null;
            if ((entry.Attributes & FileAttributes.ReparsePoint) != 0 && entry.ToFileSystemInfo().LinkTarget is not null)
                return null;
            string child = entry.ToFullPath();
            return _scope.SkipsContentsOf(child) ? null : child;
        }
    }

    private FileIndex Snapshot() => new(_roots.Where(root => _directories.ContainsKey(root) || _denied.Contains(root)).ToArray(),
        _publishedDirectories ??= _directories.Values.ToArray(),
        _denied.Order(StringComparer.OrdinalIgnoreCase).ToArray(), DateTime.UtcNow);
}

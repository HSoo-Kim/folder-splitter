using System.Net.Sockets;
using System.Text;
using QuadExplorer.Search;
using Renci.SshNet.Common;

namespace QuadExplorer;

internal sealed class SftpCatalog : IDisposable
{
    internal const int MaxEntries = 50_000;
    internal const int MaxDirectories = 4_000;
    internal const int MaxDepth = 32;

    private static readonly HashSet<string> ExcludedDirectoryNames = new(StringComparer.OrdinalIgnoreCase)
    {
        ".git", ".hg", ".svn", ".cache", "node_modules",
        "__pycache__", ".pytest_cache", ".mypy_cache", ".ruff_cache", ".tox", ".nox",
        ".npm", ".pnpm-store", ".yarn", ".venv", ".gradle", ".nuget", ".Trash"
    };

    private static readonly HashSet<string> ExcludedRootMounts = new(StringComparer.Ordinal)
    {
        "proc", "sys", "dev", "run"
    };

    private readonly string _sessionPath;
    private readonly object _gate = new();
    private readonly object _storeGate = new();
    private readonly Dictionary<string, CatalogEntry> _entries = new(StringComparer.OrdinalIgnoreCase);
    private readonly Dictionary<string, long> _generations = new(StringComparer.OrdinalIgnoreCase);
    private long _nextGeneration;
    private bool _disposed;

    internal event Action<string>? Changed;

    internal SftpCatalog(string sessionPath)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(sessionPath);
        _sessionPath = Path.GetFullPath(sessionPath);
    }

    internal void Start(SftpSite site)
    {
        ArgumentNullException.ThrowIfNull(site);
        string alias = site.Profile.Alias;
        if (string.IsNullOrWhiteSpace(alias))
            return;
        if (!site.Profile.IndexEnabled)
        {
            Stop(alias);
            return;
        }

        var identity = SftpCatalogIdentity.Create(_sessionPath, site);
        SynchronizationContext? uiContext = SynchronizationContext.Current;
        CatalogEntry entry;
        CancellationTokenSource? previousCts = null;
        bool disposePreviousCts = false;
        long generation;

        lock (_gate)
        {
            if (_disposed)
                return;
            if (_entries.TryGetValue(alias, out var existing))
            {
                existing.Stopped = true;
                previousCts = existing.Cts;
                disposePreviousCts = !existing.WorkerRunning;
            }
            generation = NextGenerationLocked(alias);
            entry = new CatalogEntry(alias, generation, site, identity, uiContext)
            {
                Building = true,
                WorkerRunning = true
            };
            _entries[alias] = entry;
        }

        CancelAndMaybeDispose(previousCts, disposePreviousCts);
        NotifyChanged(alias, uiContext, generation);
        StartWorker(entry, loadCacheFirst: true);
    }

    internal void Refresh(SftpSite site)
    {
        ArgumentNullException.ThrowIfNull(site);
        string alias = site.Profile.Alias;
        if (string.IsNullOrWhiteSpace(alias))
            return;
        if (!site.Profile.IndexEnabled)
        {
            Stop(alias);
            return;
        }

        var identity = SftpCatalogIdentity.Create(_sessionPath, site);
        SynchronizationContext? currentContext = SynchronizationContext.Current;
        CatalogEntry? entryToLaunch = null;
        SynchronizationContext? notifyContext = null;
        long notifyGeneration = 0;
        bool startFresh = false;

        lock (_gate)
        {
            if (_disposed)
                return;
            if (_entries.TryGetValue(alias, out var existing) && existing.Identity.Equals(identity))
            {
                existing.Site = site;
                if (existing.UiContext is null && currentContext is not null)
                    existing.UiContext = currentContext;
                if (existing.WorkerRunning)
                {
                    existing.RefreshRequested = true;
                    return;
                }
                existing.Building = true;
                existing.WorkerRunning = true;
                existing.RefreshRequested = false;
                entryToLaunch = existing;
                notifyContext = existing.UiContext;
                notifyGeneration = existing.Generation;
            }
            else
            {
                startFresh = true;
            }
        }

        if (startFresh)
        {
            Start(site);
            return;
        }

        if (entryToLaunch is not null)
        {
            NotifyChanged(alias, notifyContext, notifyGeneration);
            StartWorker(entryToLaunch, loadCacheFirst: false);
        }
    }

    internal void Stop(string alias, bool forget = false)
    {
        if (string.IsNullOrWhiteSpace(alias))
            return;

        CancellationTokenSource? cts = null;
        bool disposeCts = false;
        SynchronizationContext? uiContext = null;
        string? notifyAlias = null;
        long stopGeneration;

        lock (_gate)
        {
            if (_disposed)
                return;
            stopGeneration = NextGenerationLocked(alias);
            if (_entries.Remove(alias, out var existing))
            {
                existing.Stopped = true;
                existing.Building = false;
                existing.RefreshRequested = false;
                cts = existing.Cts;
                disposeCts = !existing.WorkerRunning;
                uiContext = existing.UiContext;
                notifyAlias = existing.Alias;
            }
        }

        CancelAndMaybeDispose(cts, disposeCts);

        if (forget)
            SftpCatalogStore.DeleteForAlias(_sessionPath, alias, _storeGate, () => IsCurrentGeneration(alias, stopGeneration));

        if (notifyAlias is not null)
            NotifyChanged(notifyAlias, uiContext, stopGeneration);
    }

    internal bool IsBuilding(string alias)
    {
        if (string.IsNullOrWhiteSpace(alias))
            return false;
        lock (_gate)
            return !_disposed && _entries.TryGetValue(alias, out var entry) && entry.Building;
    }

    internal int Count(string alias)
    {
        if (string.IsNullOrWhiteSpace(alias))
            return 0;
        lock (_gate)
            return !_disposed && _entries.TryGetValue(alias, out var entry) ? entry.Snapshot.Count : 0;
    }

    internal string? Error(string alias)
    {
        if (string.IsNullOrWhiteSpace(alias))
            return null;
        lock (_gate)
            return !_disposed && _entries.TryGetValue(alias, out var entry) ? entry.Error : null;
    }

    internal IReadOnlyList<SearchHit> Query(string input, string? alias, int limit, bool showDotfiles, CancellationToken token)
    {
        token.ThrowIfCancellationRequested();
        if (limit <= 0 || string.IsNullOrWhiteSpace(input))
            return [];

        var query = PosixQuery.Parse(input);
        if (query.IsEmpty)
            return [];

        (string Alias, SftpCatalogSnapshot Snapshot)[] targets;
        lock (_gate)
        {
            if (_disposed || _entries.Count == 0)
                return [];
            if (alias is not null)
            {
                if (!_entries.TryGetValue(alias, out var single)
                    || single.Snapshot.Count == 0
                    || !single.Site.IsConnected)
                    return [];
                targets = [(single.Alias, single.Snapshot)];
            }
            else
            {
                var list = new List<(string, SftpCatalogSnapshot)>(_entries.Count);
                foreach (var entry in _entries.Values)
                {
                    if (entry.Snapshot.Count > 0 && entry.Site.IsConnected)
                        list.Add((entry.Alias, entry.Snapshot));
                }
                if (list.Count == 0)
                    return [];
                targets = list.ToArray();
            }
        }

        var top = new SftpTopMatches(limit);
        for (int i = 0; i < targets.Length; i++)
        {
            token.ThrowIfCancellationRequested();
            targets[i].Snapshot.SearchInto(targets[i].Alias, query, top, showDotfiles, token);
        }
        return top.Results();
    }

    public void Dispose()
    {
        List<(CancellationTokenSource Cts, bool DisposeNow)> toCancel;
        lock (_gate)
        {
            if (_disposed)
                return;
            Volatile.Write(ref _disposed, true);
            toCancel = new List<(CancellationTokenSource, bool)>(_entries.Count);
            foreach (var entry in _entries.Values)
            {
                entry.Stopped = true;
                entry.Building = false;
                entry.RefreshRequested = false;
                toCancel.Add((entry.Cts, !entry.WorkerRunning));
            }
            _entries.Clear();
            _generations.Clear();
        }

        foreach (var (cts, disposeNow) in toCancel)
            CancelAndMaybeDispose(cts, disposeNow);
    }

    private void StartWorker(CatalogEntry entry, bool loadCacheFirst)
    {
        CancellationToken entryToken = entry.Cts.Token;
        _ = Task.Run(() => RunEntryAsync(entry, entryToken, loadCacheFirst), CancellationToken.None);
    }

    private async Task RunEntryAsync(CatalogEntry entry, CancellationToken entryToken, bool loadCacheFirst)
    {
        bool workerCleared = false;
        try
        {
            if (loadCacheFirst)
            {
                entryToken.ThrowIfCancellationRequested();
                var cached = SftpCatalogStore.Load(entry.Identity, MaxDirectories, MaxEntries, entryToken);
                if (cached is not null)
                {
                    entry.LastSaved = cached;
                    bool published = false;
                    SynchronizationContext? uiContext = null;
                    lock (_gate)
                    {
                        if (IsEntryActiveLocked(entry))
                        {
                            entry.Snapshot = cached;
                            entry.Error = cached.Error;
                            uiContext = entry.UiContext;
                            published = true;
                        }
                    }
                    if (published)
                        NotifyChanged(entry.Alias, uiContext, entry.Generation);
                }
            }

            while (true)
            {
                SftpSite site;
                lock (_gate)
                {
                    if (!IsEntryActiveLocked(entry))
                        return;
                    entry.RefreshRequested = false;
                    site = entry.Site;
                }

                entryToken.ThrowIfCancellationRequested();

                SftpCatalogSnapshot? snapshot = null;
                string? failureMessage = null;
                bool deleteCacheOnFailure = false;
                try
                {
                    using var linked = CancellationTokenSource.CreateLinkedTokenSource(entryToken, site.Lifetime);
                    snapshot = await WalkAsync(site, entry.Identity.Root, linked.Token).ConfigureAwait(false);
                }
                catch (OperationCanceledException) when (entryToken.IsCancellationRequested)
                {
                    return;
                }
                catch (OperationCanceledException) when (site.Lifetime.IsCancellationRequested)
                {
                    failureMessage = "Disconnected.";
                }
                catch (Exception ex) when (ex is not OutOfMemoryException)
                {
                    failureMessage = string.IsNullOrWhiteSpace(ex.Message) ? "Catalog scan failed." : ex.Message;
                    deleteCacheOnFailure = !IsFatalConnectionError(ex, site);
                }

                if (entryToken.IsCancellationRequested)
                    return;

                // Publish live result before disk persistence so queries see fresh data immediately.
                lock (_gate)
                {
                    if (!IsEntryActiveLocked(entry))
                        return;
                    if (snapshot is not null)
                    {
                        entry.Snapshot = snapshot;
                        entry.Error = snapshot.Error;
                    }
                    else
                    {
                        // Never keep stale or inaccessible results after a failed scan.
                        entry.Snapshot = SftpCatalogSnapshot.Empty;
                        entry.Error = failureMessage ?? "Catalog scan failed.";
                    }
                }

                if (snapshot is not null)
                {
                    if (entry.LastSaved is null || !snapshot.HasSameContentsAs(entry.LastSaved) || !File.Exists(entry.Identity.CachePath))
                    {
                        if (SftpCatalogStore.Save(
                            entry.Identity,
                            snapshot,
                            _storeGate,
                            () => IsEntryActive(entry) && !entryToken.IsCancellationRequested,
                            entryToken))
                        {
                            entry.LastSaved = snapshot;
                        }
                    }
                }
                else if (deleteCacheOnFailure)
                {
                    entry.LastSaved = null;
                    SftpCatalogStore.DeleteExact(
                        entry.Identity.CachePath,
                        _storeGate,
                        () => IsEntryActive(entry) && !entryToken.IsCancellationRequested);
                }

                bool keepRunning;
                SynchronizationContext? uiContext;
                lock (_gate)
                {
                    if (!IsEntryActiveLocked(entry))
                        return;
                    keepRunning = entry.RefreshRequested;
                    if (!keepRunning)
                    {
                        entry.Building = false;
                        entry.WorkerRunning = false;
                        workerCleared = true;
                    }
                    uiContext = entry.UiContext;
                }

                NotifyChanged(entry.Alias, uiContext, entry.Generation);

                if (!keepRunning)
                    return;
            }
        }
        catch (OperationCanceledException) when (entryToken.IsCancellationRequested)
        {
        }
        catch (Exception ex) when (ex is not OutOfMemoryException)
        {
            SynchronizationContext? uiContext = null;
            bool notify = false;
            lock (_gate)
            {
                if (IsEntryActiveLocked(entry))
                {
                    entry.Snapshot = SftpCatalogSnapshot.Empty;
                    entry.Error = string.IsNullOrWhiteSpace(ex.Message) ? "Catalog scan failed." : ex.Message;
                    entry.Building = false;
                    entry.RefreshRequested = false;
                    uiContext = entry.UiContext;
                    notify = true;
                }
            }
            if (notify)
                NotifyChanged(entry.Alias, uiContext, entry.Generation);
        }
        finally
        {
            if (!workerCleared)
            {
                bool disposeCts;
                lock (_gate)
                {
                    entry.WorkerRunning = false;
                    if (!entry.Stopped)
                        entry.Building = false;
                    disposeCts = entry.Stopped || _disposed;
                }
                if (disposeCts)
                    entry.Cts.Dispose();
            }
        }
    }

    private static async Task<SftpCatalogSnapshot> WalkAsync(SftpSite site, string root, CancellationToken token)
    {
        var visited = new HashSet<string>(StringComparer.Ordinal) { root };
        var queue = new Queue<(string Path, int Depth)>();
        queue.Enqueue((root, 0));

        var directories = new List<IndexDirectory>();
        var packed = new StringBuilder();
        int totalEntries = 0;
        int visitedDirs = 0;
        int deniedDirs = 0;
        bool truncated = false;

        while (queue.Count > 0)
        {
            token.ThrowIfCancellationRequested();
            if (visitedDirs >= MaxDirectories || totalEntries >= MaxEntries)
            {
                truncated = true;
                break;
            }

            var (dirPath, depth) = queue.Dequeue();
            visitedDirs++;

            IReadOnlyList<SftpEntry> entries;
            try
            {
                entries = await site.ListAsync(dirPath, token).ConfigureAwait(false);
            }
            catch (OperationCanceledException)
            {
                throw;
            }
            catch (Exception ex) when (dirPath != root && !IsFatalConnectionError(ex, site))
            {
                if (ex is SftpPathNotFoundException)
                    continue;
                if (ex is SshException or UnauthorizedAccessException)
                {
                    deniedDirs++;
                    continue;
                }
                throw;
            }

            token.ThrowIfCancellationRequested();
            packed.Clear();
            int dirCount = 0;
            for (int i = 0; i < entries.Count; i++)
            {
                var item = entries[i];
                if (!SftpPath.ValidName(item.Name) || item is { IsDirectory: true, Name: SftpFileOps.TrashName })
                    continue;
                if (totalEntries >= MaxEntries)
                {
                    truncated = true;
                    break;
                }

                IndexDirectory.Append(packed, item.Name, item.IsDirectory);
                dirCount++;
                totalEntries++;

                if (item.IsDirectory && !item.IsLink && !IsExcludedDirectory(dirPath, item.Name))
                {
                    if (depth + 1 > MaxDepth)
                    {
                        truncated = true;
                        continue;
                    }
                    string childPath = SftpPath.Join(dirPath, item.Name);
                    if (visited.Add(childPath))
                        queue.Enqueue((childPath, depth + 1));
                }
            }

            directories.Add(new IndexDirectory(dirPath, packed.ToString(), dirCount));
        }

        string? error = FormatPartialError(totalEntries, deniedDirs, truncated);
        return new SftpCatalogSnapshot(directories.ToArray(), totalEntries, error, DateTime.UtcNow);
    }

    private static bool IsExcludedDirectory(string parentPath, string name) =>
        ExcludedDirectoryNames.Contains(name)
        || (parentPath.Length == 1 && parentPath[0] == '/' && ExcludedRootMounts.Contains(name));

    private static bool IsFatalConnectionError(Exception ex, SftpSite site) =>
        !site.IsConnected
        || ex is SshConnectionException or SshOperationTimeoutException
            or SocketException or IOException or ObjectDisposedException;

    private static string? FormatPartialError(int entryCount, int deniedDirs, bool truncated)
    {
        if (truncated && deniedDirs > 0)
            return $"Partial catalog: limit reached ({entryCount:N0} items); {deniedDirs} folder(s) could not be read.";
        if (truncated)
            return $"Partial catalog: limit reached ({entryCount:N0} items).";
        if (deniedDirs > 0)
            return $"Partial catalog: {deniedDirs} folder(s) could not be read.";
        return null;
    }

    private long NextGenerationLocked(string alias)
    {
        long generation = ++_nextGeneration;
        _generations[alias] = generation;
        return generation;
    }

    private bool IsEntryActive(CatalogEntry entry)
    {
        lock (_gate)
            return IsEntryActiveLocked(entry);
    }

    private bool IsEntryActiveLocked(CatalogEntry entry) =>
        !_disposed && !entry.Stopped && _entries.TryGetValue(entry.Alias, out var current) && ReferenceEquals(current, entry);

    private bool IsCurrentGeneration(string alias, long generation)
    {
        lock (_gate)
            return !_disposed && _generations.TryGetValue(alias, out long current) && current == generation;
    }

    private void NotifyChanged(string alias, SynchronizationContext? uiContext, long generation)
    {
        if (Volatile.Read(ref _disposed))
            return;
        if (uiContext is not null)
        {
            try
            {
                uiContext.Post(static state =>
                {
                    var (catalog, targetAlias, targetGeneration) = ((SftpCatalog, string, long))state!;
                    catalog.DeliverChanged(targetAlias, targetGeneration);
                }, (this, alias, generation));
            }
            catch (InvalidOperationException) { }
            return;
        }
        DeliverChanged(alias, generation);
    }

    private void DeliverChanged(string alias, long generation)
    {
        Action<string>? handler;
        lock (_gate)
        {
            if (_disposed || !_generations.TryGetValue(alias, out long current) || current != generation)
                return;
            handler = Changed;
        }
        handler?.Invoke(alias);
    }

    private static void CancelAndMaybeDispose(CancellationTokenSource? cts, bool disposeNow)
    {
        if (cts is null)
            return;
        try { cts.Cancel(); }
        catch (ObjectDisposedException) { }
        if (disposeNow)
            cts.Dispose();
    }

    private sealed class CatalogEntry(
        string alias,
        long generation,
        SftpSite site,
        SftpCatalogIdentity identity,
        SynchronizationContext? uiContext)
    {
        internal string Alias { get; } = alias;
        internal long Generation { get; } = generation;
        internal SftpSite Site { get; set; } = site;
        internal SftpCatalogIdentity Identity { get; } = identity;
        internal SynchronizationContext? UiContext { get; set; } = uiContext;
        internal CancellationTokenSource Cts { get; } = new();
        internal SftpCatalogSnapshot Snapshot { get; set; } = SftpCatalogSnapshot.Empty;
        internal SftpCatalogSnapshot? LastSaved { get; set; }
        internal string? Error { get; set; }
        internal bool Building { get; set; }
        internal bool WorkerRunning { get; set; }
        internal bool RefreshRequested { get; set; }
        internal bool Stopped { get; set; }
    }
}

using System.Net.Sockets;
using QuadExplorer.Search;
using Renci.SshNet.Common;

namespace QuadExplorer;

internal sealed class SftpCatalog : IDisposable
{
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
        long generation;

        lock (_gate)
        {
            if (_disposed)
                return;
            if (_entries.TryGetValue(alias, out var existing))
            {
                existing.Stopped = true;
                previousCts = existing.Cts;
            }
            generation = NextGenerationLocked(alias);
            entry = new CatalogEntry(alias, generation, site, identity, uiContext);
            if (existing?.Identity == identity && existing.Site == site)
                entry.Snapshot = existing.Snapshot;
            _entries[alias] = entry;
        }

        Cancel(previousCts);
        NotifyChanged(alias, uiContext, generation);
        _ = Task.Run(() => RunEntryAsync(entry));
    }

    // A manual refresh is an authoritative rescan. Normal changes and navigation
    // wake only the relevant directory and never restart the scan.
    internal void Refresh(SftpSite site) => Start(site);

    internal void CheckFolder(SftpSite site, string path, bool changed = false)
    {
        if (!site.Searches(path) || SftpPath.InTrash(path)) return;
        lock (_gate)
        {
            if (!_entries.TryGetValue(site.Profile.Alias, out var entry) || entry.Stopped || entry.Site != site) return;
            if (!changed && entry.LastFolder == path) return;
            entry.LastFolder = path;
            entry.Urgent.Add(path);
            if (changed) entry.PendingChange = true;
            if (entry.Wake.CurrentCount == 0) entry.Wake.Release();
        }
    }

    internal void Stop(string alias, bool forget = false)
    {
        if (string.IsNullOrWhiteSpace(alias))
            return;

        CancellationTokenSource? cts = null;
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
                cts = existing.Cts;
                uiContext = existing.UiContext;
                notifyAlias = existing.Alias;
            }
        }

        Cancel(cts);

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
            return !_disposed && _entries.TryGetValue(alias, out var entry) && (entry.Building || entry.PendingChange);
    }

    internal int Count(string alias)
    {
        if (string.IsNullOrWhiteSpace(alias))
            return 0;
        lock (_gate)
            return !_disposed && _entries.TryGetValue(alias, out var entry) ? entry.Snapshot.Count : 0;
    }

    internal (bool Building, int Scanned, int Count, SftpCatalogGaps? Gaps, string? Failure, int Watches, int Tracked) Status(string alias)
    {
        lock (_gate)
            return _entries.TryGetValue(alias, out var entry)
                ? (entry.Building, entry.Scanned, entry.Snapshot.Count, entry.Snapshot.Gaps, entry.Failure, entry.Watches, entry.Tracked)
                : default;
    }

    internal string? Error(string alias)
    {
        if (string.IsNullOrWhiteSpace(alias))
            return null;
        lock (_gate)
            return !_disposed && _entries.TryGetValue(alias, out var entry)
                ? entry.Failure ?? entry.Snapshot.Gaps?.ToString() : null;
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
        List<CancellationTokenSource> toCancel;
        lock (_gate)
        {
            if (_disposed)
                return;
            Volatile.Write(ref _disposed, true);
            toCancel = new(_entries.Count);
            foreach (var entry in _entries.Values)
            {
                entry.Stopped = true;
                entry.Building = false;
                toCancel.Add(entry.Cts);
            }
            _entries.Clear();
            _generations.Clear();
        }

        foreach (var cts in toCancel) Cancel(cts);
    }

    private async Task RunEntryAsync(CatalogEntry entry)
    {
        using var lifetime = CancellationTokenSource.CreateLinkedTokenSource(entry.Cts.Token, entry.Site.Lifetime);
        CancellationToken token = lifetime.Token;
        string[] roots = entry.Identity.Scope.Split('\n');
        try
        {
            token.ThrowIfCancellationRequested();
            if (entry.Snapshot.Count == 0)
            {
                var cached = SftpCatalogStore.Load(entry.Identity, SftpCatalogScan.MaxDirectories, SftpCatalogScan.MaxEntries, token);
                if (cached != null) Publish(entry, cached, building: true);
            }

            // An exec channel can disappear independently of the SFTP connection.
            // Reconcile once after a lost stream, then use SFTP if exec stays unavailable.
            int failures = 0;
            while (entry.Site.IsConnected)
            {
                token.ThrowIfCancellationRequested();
                try
                {
                    bool cold = entry.Snapshot.Count == 0;
                    using var scan = new SftpCatalogScan(roots, (records, count) =>
                    {
                        lock (_gate)
                        {
                            if (!IsEntryActiveLocked(entry)) return;
                            entry.Scanned = count;
                            if (cold) entry.Snapshot = new(records.ToArray(), count, null, DateTime.UtcNow);
                        }
                        NotifyChanged(entry.Alias, entry.UiContext, entry.Generation);
                    });
                    var locations = await BuildAsync(entry, scan, cold, failures < 2, token).ConfigureAwait(false);
                    await WatchAsync(entry, roots, scan, locations, token).ConfigureAwait(false);
                    return;
                }
                catch (Exception ex) when (ex is SshException or IOException or SocketException or InvalidOperationException
                    or TimeoutException or OperationCanceledException or InvalidDataException)
                {
                    if (token.IsCancellationRequested || !entry.Site.IsConnected) return;
                    lock (_gate)
                    {
                        if (!IsEntryActiveLocked(entry)) return;
                        entry.Failure = ex.Message;
                        entry.PendingChange = false;
                        entry.Building = false;
                    }
                    NotifyChanged(entry.Alias, entry.UiContext, entry.Generation);
                    await Task.Delay(TimeSpan.FromSeconds(++failures == 1 ? 3 : 30), token).ConfigureAwait(false);
                    lock (_gate)
                    {
                        if (!IsEntryActiveLocked(entry)) return;
                        entry.Building = true;
                        entry.Scanned = 0;
                    }
                }
            }
        }
        catch (OperationCanceledException) when (token.IsCancellationRequested) { }
        finally
        {
            lock (_gate)
            {
                entry.Stopped = true;
                entry.Building = entry.PendingChange = false;
            }
            entry.Wake.Dispose();
            entry.Cts.Dispose();
        }
    }

    private async Task<Dictionary<string, int>> BuildAsync(CatalogEntry entry, SftpCatalogScan scan, bool cold,
        bool allowExec, CancellationToken token)
    {
        var original = await scan.RunAsync(entry.Site, token, allowExec).ConfigureAwait(false);
        token.ThrowIfCancellationRequested();
        bool save = cold || !original.HasSameContentsAs(entry.Snapshot) || !File.Exists(entry.Identity.CachePath);
        var locations = new Dictionary<string, int>(original.DirectoryCount, StringComparer.Ordinal);
        Publish(entry, original.ForChanges(locations, token), building: false, scan);
        if (save) Persist(entry, original, token);
        return locations;
    }

    private async Task WatchAsync(CatalogEntry entry, string[] roots, SftpCatalogScan scan,
        Dictionary<string, int> locations, CancellationToken token)
    {
        var poller = scan.Streaming ? null : new SftpCatalogPoller(entry.Site, roots, entry.Snapshot);
        long checkpoint = Environment.TickCount64;
        bool dirty = false;
        while (entry.Site.IsConnected)
        {
            int interval = scan.Streaming ? (scan.Repairing > 0 ? 100 : 600) : 2000;
            await entry.Wake.WaitAsync(interval, token).ConfigureAwait(false);
            string[] urgent;
            lock (_gate)
            {
                if (!IsEntryActiveLocked(entry)) return;
                urgent = entry.Urgent.ToArray();
                entry.Urgent.Clear();
            }

            var changes = poller == null ? scan.Poll(urgent, token) : await poller.PollAsync(urgent, token).ConfigureAwait(false);
            token.ThrowIfCancellationRequested();
            var previous = entry.Snapshot;
            var gaps = scan.Gaps;
            if (poller is { RevokedListings: > 0 })
                gaps = SftpCatalogGaps.Create((gaps?.Skipped ?? 0) + poller.RevokedListings, gaps?.Limited == true);
            var next = previous.Apply(locations, changes, roots, gaps, token);
            if (next != previous)
            {
                Publish(entry, next, building: false, scan);
                dirty = true;
            }
            lock (_gate)
            {
                if (!IsEntryActiveLocked(entry)) return;
                if (entry.Urgent.Count == 0) entry.PendingChange = false;
            }
            // Do not rewrite a multi-hundred-MB cache for each experiment output.
            // Reconnection always reconciles from the server, even after an abrupt exit.
            if (dirty && Environment.TickCount64 - checkpoint >= 300_000)
            {
                Persist(entry, next, token);
                dirty = false;
                checkpoint = Environment.TickCount64;
            }
        }
    }

    private void Publish(CatalogEntry entry, SftpCatalogSnapshot snapshot, bool building, SftpCatalogScan? scan = null)
    {
        lock (_gate)
        {
            if (!IsEntryActiveLocked(entry)) return;
            entry.Snapshot = snapshot;
            entry.Failure = null;
            entry.Building = building;
            entry.Watches = scan?.Watches ?? 0;
            entry.Tracked = scan?.Tracked ?? 0;
            if (!building) entry.Scanned = snapshot.Count;
        }
        NotifyChanged(entry.Alias, entry.UiContext, entry.Generation);
    }

    private void Persist(CatalogEntry entry, SftpCatalogSnapshot snapshot, CancellationToken token) =>
        SftpCatalogStore.Save(entry.Identity, snapshot, _storeGate, () => IsEntryActive(entry) && !token.IsCancellationRequested, token);

    private bool IsEntryActive(CatalogEntry entry)
    {
        lock (_gate)
            return IsEntryActiveLocked(entry);
    }

    private bool IsEntryActiveLocked(CatalogEntry entry) =>
        !_disposed && !entry.Stopped && _entries.TryGetValue(entry.Alias, out var current) && ReferenceEquals(current, entry);

    private long NextGenerationLocked(string alias)
    {
        long generation = ++_nextGeneration;
        _generations[alias] = generation;
        return generation;
    }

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

    private static void Cancel(CancellationTokenSource? cts)
    {
        try { cts?.Cancel(); }
        catch (ObjectDisposedException) { }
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
        internal SftpSite Site { get; } = site;
        internal SftpCatalogIdentity Identity { get; } = identity;
        internal SynchronizationContext? UiContext { get; set; } = uiContext;
        internal CancellationTokenSource Cts { get; } = new();
        internal SftpCatalogSnapshot Snapshot { get; set; } = SftpCatalogSnapshot.Empty;
        internal SemaphoreSlim Wake { get; } = new(0, 1);
        internal HashSet<string> Urgent { get; } = new(StringComparer.Ordinal);
        internal string? LastFolder { get; set; }
        internal int Watches { get; set; }
        internal int Tracked { get; set; }
        internal int Scanned { get; set; }
        internal string? Failure { get; set; }
        internal bool Building { get; set; } = true;
        internal bool PendingChange { get; set; }
        internal bool Stopped { get; set; }
    }
}

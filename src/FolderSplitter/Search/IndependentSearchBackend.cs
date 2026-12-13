using System.Diagnostics;

namespace QuadExplorer.Search;

public sealed record IndexStats(int Entries, int DeniedDirectories, DateTime BuiltUtc,
    bool SnapshotLoaded, int Overflows);

public sealed class IndependentSearchBackend : IPathSearchBackend
{
    private static readonly TimeSpan QuietPeriod = TimeSpan.FromSeconds(2);
    private static readonly TimeSpan MaxBatchDelay = TimeSpan.FromSeconds(10);
    private readonly object _gate = new();
    private readonly string[] _roots;
    private readonly string _storePath;
    private readonly TimeSpan _deniedRetryInterval;
    private readonly CancellationTokenSource _lifetime = new();
    private readonly TaskCompletionSource _initial = new(TaskCreationOptions.RunContinuationsAsynchronously);
    private readonly HashSet<Task> _queries = [];
    private FileIndex _index = FileIndex.Empty;
    private Task? _worker;
    private CancellationTokenSource? _buildCancellation;
    private IndexWatcher? _watcher;
    private volatile bool _ready;
    private volatile bool _disposed;
    private volatile bool _snapshotLoaded;
    private int _overflows;
    private string? _lastError;

    public IndependentSearchBackend(IEnumerable<string> roots, string storePath)
        : this(roots, storePath, TimeSpan.FromMinutes(1)) { }

    internal IndependentSearchBackend(IEnumerable<string> roots, string storePath, TimeSpan deniedRetryInterval)
    {
        var normalized = roots.Select(root => Path.TrimEndingDirectorySeparator(Path.GetFullPath(root)))
            .Distinct(StringComparer.OrdinalIgnoreCase).OrderBy(root => root.Length).ToArray();
        _roots = normalized.Where((root, index) =>
            !normalized.Take(index).Any(parent => IndexBuilder.IsWithin(root, parent))).ToArray();
        _storePath = Path.GetFullPath(storePath);
        _deniedRetryInterval = deniedRetryInterval;
    }

    public static string DefaultStorePath { get; } = Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
        "FolderSplitter", "Search", "paths.v1.index");

    public bool IsAvailable => !_disposed && _roots.Length > 0;
    public bool IsReady => !_disposed && _ready;
    public string? LastError => Volatile.Read(ref _lastError);
    public IReadOnlyList<string> DeniedPaths => Array.AsReadOnly(Volatile.Read(ref _index).DeniedPaths);
    public IndexStats Stats
    {
        get
        {
            var index = Volatile.Read(ref _index);
            return new IndexStats(index.Count, index.DeniedPaths.Length, index.BuiltUtc,
                _snapshotLoaded, Volatile.Read(ref _overflows));
        }
    }

    public event EventHandler? IndexChanged;
    public event EventHandler? RescanCompleted;

    public Task BuildOrLoadAsync(CancellationToken cancellationToken = default)
    {
        lock (_gate)
        {
            ObjectDisposedException.ThrowIf(_disposed, this);
            if (_worker is null)
            {
                _buildCancellation = CancellationTokenSource.CreateLinkedTokenSource(_lifetime.Token, cancellationToken);
                _worker = Task.Run(() => RunAsync(_buildCancellation.Token));
            }
            return _initial.Task;
        }
    }

    public Task<IReadOnlyList<SearchHit>> QueryAsync(string text, IReadOnlyList<string> priorityRoots,
        int limit, CancellationToken cancellationToken)
    {
        lock (_gate)
        {
            ObjectDisposedException.ThrowIf(_disposed, this);
            var query = SearchQuery.Parse(text);
            var index = Volatile.Read(ref _index);
            var linked = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken, _lifetime.Token);
            var task = Task.Run(() =>
            {
                using (linked)
                    return index.Search(query, priorityRoots, limit, true, linked.Token);
            });
            _queries.Add(task);
            _ = task.ContinueWith(completed =>
            {
                lock (_gate)
                    _queries.Remove(completed);
            }, CancellationToken.None, TaskContinuationOptions.ExecuteSynchronously, TaskScheduler.Default);
            return task;
        }
    }

    public IReadOnlyList<SearchHit> QueryAll(SearchQuery query, CancellationToken cancellationToken = default)
    {
        ObjectDisposedException.ThrowIf(_disposed, this);
        return Volatile.Read(ref _index).Search(query, [], int.MaxValue, false, cancellationToken);
    }

    private async Task RunAsync(CancellationToken token)
    {
        try
        {
            token.ThrowIfCancellationRequested();
            var saved = IndexStore.Load(_storePath, _roots, token);
            var builder = new IndexBuilder(_roots, _storePath, snapshot: saved);
            var watcher = new IndexWatcher(_roots, builder.IsExcluded);
            _watcher = watcher;
            if (saved is not null)
            {
                _snapshotLoaded = true;
                Volatile.Write(ref _index, saved);
                _ready = true;
                _initial.TrySetResult();
                // Deliver cached readiness before starting the expensive reconciliation.
                // This callback is not part of the worker that Dispose joins.
                ThreadPool.QueueUserWorkItem(async _ =>
                {
                    Task startup;
                    lock (_gate)
                        startup = _worker!;
                    await startup.ConfigureAwait(false);
                    if (_disposed)
                        return;
                    try
                    {
                        IndexChanged?.Invoke(this, EventArgs.Empty);
                    }
                    finally
                    {
                        lock (_gate)
                            if (!_disposed)
                                _worker = Task.Run(() => ReconcileAsync(builder, watcher, token));
                    }
                });
                return;
            }
            await ReconcileAsync(builder, watcher, token).ConfigureAwait(false);
        }
        catch (OperationCanceledException) when (token.IsCancellationRequested)
        {
            _initial.TrySetCanceled(token);
            _watcher?.Dispose();
            _watcher = null;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or ArgumentException)
        {
            Volatile.Write(ref _lastError, error.Message);
            _initial.TrySetException(error);
            _watcher?.Dispose();
            _watcher = null;
        }
    }

    private async Task ReconcileAsync(IndexBuilder builder, IndexWatcher watcher, CancellationToken token)
    {
        try
        {
            token.ThrowIfCancellationRequested();
            var index = builder.Build(token);
            var pending = watcher.Drain(out var invalidations);
            if (invalidations > 0)
            {
                Interlocked.Add(ref _overflows, invalidations);
                watcher.Restart();
                index = builder.Build(token);
            }
            else if (pending.Length > 0)
            {
                index = builder.Reconcile(pending, token);
            }
            _ready = true;
            bool dirty = !_snapshotLoaded;
            long lastAttempt = Stopwatch.GetTimestamp();
            PublishAndSave(index, startup: true);
            Notify(RescanCompleted);
            _initial.TrySetResult();
            ReleaseBuildGarbage();
            Task<bool>? next = null;
            var retry = Task.Delay(_deniedRetryInterval, token);
            while (true)
            {
                next ??= watcher.WaitAsync(token).AsTask();
                if (await Task.WhenAny(retry, next).ConfigureAwait(false) == retry)
                {
                    token.ThrowIfCancellationRequested();
                    var resumedRoots = watcher.StartMissing();
                    if (index.DeniedPaths.Length > 0 || resumedRoots.Length > 0)
                    {
                        // A newly armed watcher may have missed changes before it started.
                        index = builder.Reconcile(index.DeniedPaths.Concat(resumedRoots), token);
                        PublishAndSave(index);
                    }
                    retry = Task.Delay(_deniedRetryInterval, token);
                    continue;
                }
                if (!await next.ConfigureAwait(false))
                    break;
                token.ThrowIfCancellationRequested();
                next = null;
                // Busy folders change many times a second. Collect changes until they pause for
                // QuietPeriod (at most MaxBatchDelay) so one rebuild covers the whole burst.
                var batch = new HashSet<string>(watcher.Drain(out invalidations), StringComparer.OrdinalIgnoreCase);
                var started = Stopwatch.GetTimestamp();
                while (invalidations == 0)
                {
                    var left = MaxBatchDelay - Stopwatch.GetElapsedTime(started);
                    if (left <= TimeSpan.Zero)
                        break;
                    next = watcher.WaitAsync(token).AsTask();
                    var quiet = Task.Delay(left < QuietPeriod ? left : QuietPeriod, token);
                    if (await Task.WhenAny(next, quiet).ConfigureAwait(false) != next)
                        break;
                    if (!await next.ConfigureAwait(false))
                        break;
                    next = null;
                    batch.UnionWith(watcher.Drain(out var more));
                    invalidations += more;
                }
                token.ThrowIfCancellationRequested();
                pending = batch.ToArray();
                if (invalidations > 0)
                {
                    Interlocked.Add(ref _overflows, invalidations);
                    watcher.Restart();
                    index = builder.Build(token);
                }
                else
                {
                    index = builder.Reconcile(pending, token);
                }
                PublishAndSave(index);
                if (invalidations > 0)
                {
                    Notify(RescanCompleted);
                    ReleaseBuildGarbage();
                }
            }

            void PublishAndSave(FileIndex current, bool startup = false)
            {
                // Retries for inaccessible folders often change nothing. Keep a
                // pending change across quiet batches and failed writes.
                dirty = dirty || !current.SharesContentsWith(Volatile.Read(ref _index));
                Publish(current);
                if (!startup && Stopwatch.GetElapsedTime(lastAttempt) < TimeSpan.FromSeconds(30)) return;
                if (!dirty && File.Exists(_storePath)) return;
                dirty = !TrySave(current, token);
                lastAttempt = Stopwatch.GetTimestamp();
            }
        }
        catch (OperationCanceledException) when (token.IsCancellationRequested)
        {
            _initial.TrySetCanceled(token);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or ArgumentException)
        {
            Volatile.Write(ref _lastError, error.Message);
            _initial.TrySetException(error);
        }
        finally
        {
            watcher.Dispose();
            _watcher = null;
            _ready = false;
            Notify(IndexChanged);
        }
    }

    private bool TrySave(FileIndex index, CancellationToken token)
    {
        try
        {
            IndexStore.Save(_storePath, _roots, index, token);
            Volatile.Write(ref _lastError, null);
            return true;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            // A cache write failure must not stop an otherwise usable live index.
            Volatile.Write(ref _lastError, error.Message);
            return false;
        }
    }

    // A full scan leaves hundreds of MB of short-lived enumeration objects behind; without a compacting
    // collection they linger in gen2 and the process keeps that memory long after the scan.
    private static void ReleaseBuildGarbage()
    {
        System.Runtime.GCSettings.LargeObjectHeapCompactionMode = System.Runtime.GCLargeObjectHeapCompactionMode.CompactOnce;
        GC.Collect(2, GCCollectionMode.Aggressive, blocking: true, compacting: true);
    }

    private void Publish(FileIndex index)
    {
        Volatile.Write(ref _index, index);
        Notify(IndexChanged);
    }

    private void Notify(EventHandler? handler)
    {
        if (handler is null || _disposed)
            return;
        // Subscriber callbacks never run on the worker being joined by Dispose.
        ThreadPool.QueueUserWorkItem(_ =>
        {
            if (!_disposed)
                handler(this, EventArgs.Empty);
        });
    }

    public void Dispose()
    {
        Task? worker;
        Task[] queries;
        lock (_gate)
        {
            if (_disposed)
                return;
            _disposed = true;
            _lifetime.Cancel();
            worker = _worker;
            queries = _queries.ToArray();
        }
        worker?.GetAwaiter().GetResult();
        try
        {
            Task.WhenAll(queries).GetAwaiter().GetResult();
        }
        catch (OperationCanceledException) { }
        _watcher?.Dispose();
        _watcher = null;
        _buildCancellation?.Dispose();
        _lifetime.Dispose();
    }
}

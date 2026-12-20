using System.ComponentModel;

namespace QuadExplorer;

// Watch only the working file, not Office locks or editor backups. A save can
// replace the file via rename; don't hold the original handle open.
internal sealed class SftpEditWatch : IDisposable
{
    private const int DebounceDelayMs = 450;
    private const int FallbackPollIntervalMs = 3000;
    private readonly string _fullPath, _fileName;
    private readonly Action _changed;
    private readonly SynchronizationContext _syncContext = SynchronizationContext.Current!;
    private readonly object _gate = new();
    private readonly System.Threading.Timer _timer;
    private readonly FileSystemWatcher _watcher;
    private FileMetadata _lastSnapshot;
    private long _revision, _notifiedRevision, _due;
    private bool _disposed, _postPending;

    internal SftpEditWatch(string path, Action changed)
    {
        _fullPath = path;
        _fileName = Path.GetFileName(path);
        _changed = changed;
        TryReadMetadata(path, out _lastSnapshot);
        _watcher = new FileSystemWatcher(Path.GetDirectoryName(path)!)
        {
            NotifyFilter = NotifyFilters.FileName | NotifyFilters.LastWrite | NotifyFilters.Size | NotifyFilters.CreationTime
        };
        _timer = new System.Threading.Timer(Tick, null, FallbackPollIntervalMs, Timeout.Infinite);
        _watcher.Changed += OnWatcherEvent;
        _watcher.Created += OnWatcherEvent;
        _watcher.Deleted += OnWatcherEvent;
        _watcher.Renamed += OnWatcherRenamed;
        _watcher.Error += (_, _) => SignalChange(); // re-check on overflow; metadata fallback stays active
        try { _watcher.EnableRaisingEvents = true; }
        catch { Dispose(); throw; }
    }

    internal long Revision => Interlocked.Read(ref _revision);

    public void Dispose()
    {
        lock (_gate)
        {
            if (_disposed) return;
            _disposed = true;
        }
        _watcher.Dispose();
        _timer.Dispose();
    }

    private bool IsTarget(string? name, string? fullPath)
    {
        if (!string.IsNullOrEmpty(name))
            return string.Equals(name, _fileName, StringComparison.OrdinalIgnoreCase);

        return !string.IsNullOrEmpty(fullPath)
            && string.Equals(fullPath, _fullPath, StringComparison.OrdinalIgnoreCase);
    }

    private void OnWatcherEvent(object sender, FileSystemEventArgs e)
    {
        if (!IsTarget(e.Name, e.FullPath))
            return;

        SignalChange();
    }

    private void OnWatcherRenamed(object sender, RenamedEventArgs e)
    {
        if (!IsTarget(e.Name, e.FullPath) && !IsTarget(e.OldName, e.OldFullPath))
            return;

        SignalChange();
    }

    private void SignalChange()
    {
        lock (_gate)
        {
            if (_disposed) return;
            Interlocked.Increment(ref _revision);
            _due = Environment.TickCount64 + DebounceDelayMs;
            _timer.Change(DebounceDelayMs, Timeout.Infinite);
        }
    }

    private void Tick(object? state)
    {
        long before = Revision;
        bool known = TryReadMetadata(_fullPath, out var current);
        lock (_gate)
        {
            if (_disposed || Revision != before) return;
            long remaining = _due - Environment.TickCount64;
            if (remaining > 0) { _timer.Change(remaining, Timeout.Infinite); return; }
            _timer.Change(FallbackPollIntervalMs, Timeout.Infinite);
            if (_notifiedRevision == before)
            {
                if (!known || current == _lastSnapshot) return;
                Interlocked.Increment(ref _revision);
            }
            if (known) _lastSnapshot = current;
            _notifiedRevision = Revision;
            if (_postPending) return;
            _postPending = true;
        }
        try { _syncContext.Post(static value => ((SftpEditWatch)value!).DeliverNotification(), this); }
        catch (Exception ex) when (ex is InvalidOperationException or InvalidAsynchronousStateException)
        { lock (_gate) _postPending = false; }
    }

    private void DeliverNotification()
    {
        lock (_gate)
        {
            _postPending = false;
            if (_disposed)
                return;
        }

        _changed();
    }

    private static bool TryReadMetadata(string fullPath, out FileMetadata metadata)
    {
        try
        {
            var info = new FileInfo(fullPath);
            if (!info.Exists)
            {
                metadata = default;
                return true;
            }

            metadata = new FileMetadata(
                Exists: true,
                Length: info.Length,
                LastWriteUtcTicks: info.LastWriteTimeUtc.Ticks,
                CreationUtcTicks: info.CreationTimeUtc.Ticks);
            return true;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            metadata = default;
            return false;
        }
    }

    private readonly record struct FileMetadata(
        bool Exists,
        long Length,
        long LastWriteUtcTicks,
        long CreationUtcTicks);
}

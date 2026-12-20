using System.ComponentModel;
using System.Diagnostics;
using System.Runtime.InteropServices;
using Renci.SshNet;
using Renci.SshNet.Common;
using Renci.SshNet.Sftp;

namespace QuadExplorer;

internal sealed record SftpProgress(
    string CurrentName,
    int CompletedItems,
    int TotalItems,
    long BytesTransferred,
    long? TotalBytes,
    bool IsScanning = false)
{
    internal int? Percentage
    {
        get
        {
            if (IsScanning) return null;
            if (TotalBytes is > 0) return (int)Math.Clamp((decimal)BytesTransferred * 100 / TotalBytes.Value, 0, 100);
            if (TotalItems > 0) return (int)Math.Clamp((decimal)CompletedItems * 100 / TotalItems, 0, 100);
            return null;
        }
    }
}

// Stage and verify in the destination directory. No replacement without an explicit per-file
// decision, an unchanged target and an exclusive backup; never delete a target to make room.
internal static class SftpTransfer
{
    private const int ChunkSize = 65536;
    private const int MaxDepth = 256;
    private const int MaxTempAttempts = 4;
    private const int ErrorAccessDenied = 5;
    private const int ErrorAlreadyExists = 183;
    private static readonly long ProgressIntervalTicks = Math.Max(1L, Stopwatch.Frequency * 75 / 1000);
    private static readonly char[] InvalidWindowsNameChars = Path.GetInvalidFileNameChars();
    // Serializing transfer sessions prevents AB-BA deadlocks across opposing A->B / B->A transfers.
    private static readonly SemaphoreSlim TransferGate = new(1, 1);

    internal enum FileConflicts { Ask, KeepBoth, Skip }

    internal sealed class TransferTracker
    {
        internal IReadOnlyDictionary<string, string>? AlternateNames { get; init; }
        internal IReadOnlyDictionary<string, NameConflict>? Replacements { get; init; }
        internal FileConflicts Remaining { get; init; }
        internal HashSet<int>? Skipped { get; set; }
        internal NameConflict? Approval(string path) => Replacements?.GetValueOrDefault(path);
        internal string? BackupPath { get; set; }
        internal NameConflict? UnsupportedReplacement { get; set; }
        internal long? PlannedBytes { get; set; }
        internal int CompletedTopLevel { get; set; }
        internal int CompletedItems { get; set; }
        internal int TotalItems { get; set; }
        internal bool CurrentTopLevelCreatedDirectory { get; set; }
        internal bool NonRetryableFailure { get; set; }
    }

    internal readonly record struct VersionStamp(long Size, DateTime ModifiedUtc);

    internal sealed class NameConflict(int index, string name, string alternative, string source, string target,
        VersionStamp? incoming, VersionStamp? existing, string? backup) : IOException("An item with that name already exists.")
    {
        internal int Index { get; } = index;
        internal string Name { get; } = name;
        internal string Alternative { get; } = alternative;
        internal string SourcePath { get; } = source;
        internal string Target { get; } = target;
        internal VersionStamp? Incoming { get; } = incoming;
        internal VersionStamp? Existing { get; } = existing;
        internal string? Backup { get; } = backup;
    }

    private sealed record PlannedItem(
        string SourcePath,
        string DestinationPath,
        string DisplayName,
        bool IsDirectory,
        long Size,
        int TopLevelIndex,
        bool IsLastInTopLevel,
        DateTime ModifiedUtc = default);

    internal sealed record RemoteMeta(string CanonicalPath, bool IsDirectory, bool IsRegularFile, long Size, DateTime ModifiedUtc);
    private sealed record RemoteChild(string Name, bool IsDirectory, long Size);

    internal static Task CopyAsync(
        SftpSite? source,
        IReadOnlyList<string> paths,
        SftpSite? destination,
        string directory,
        IProgress<SftpProgress>? progress,
        CancellationToken token) =>
        CopyCoreAsync(source, paths, destination, directory, progress, tracker: null, token);

    internal static async Task CopyCoreAsync(
        SftpSite? source,
        IReadOnlyList<string> paths,
        SftpSite? destination,
        string directory,
        IProgress<SftpProgress>? progress,
        TransferTracker? tracker,
        CancellationToken token)
    {
        ArgumentNullException.ThrowIfNull(paths);
        ArgumentException.ThrowIfNullOrWhiteSpace(directory);
        if (paths.Count == 0) throw new ArgumentException("At least one source path is required.", nameof(paths));
        if (source is null && destination is null)
            throw new ArgumentException("At least one transfer endpoint must be an SFTP server.");

        using var linked = CreateLinkedLifetime(source, destination, token);
        CancellationToken ct = linked.Token;
        ct.ThrowIfCancellationRequested();

        await TransferGate.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            long lastReportTicks = 0;
            ReportProgress(progress, ref lastReportTicks,
                new SftpProgress("", 0, 0, 0, null, IsScanning: true), force: true);

            string validatedDestination;
            string? destCanonical;
            if (destination is null)
            {
                validatedDestination = await ValidateLocalDestinationAsync(directory, tracker, ct).ConfigureAwait(false);
                destCanonical = null;
            }
            else
            {
                (validatedDestination, destCanonical) =
                    await ValidateRemoteDestinationAsync(destination, directory, tracker, ct).ConfigureAwait(false);
            }

            var plan = await BuildPlanAsync(
                source, paths, destination, validatedDestination, destCanonical,
                progress, tracker, () => lastReportTicks, ticks => lastReportTicks = ticks, ct).ConfigureAwait(false);

            long totalBytes = tracker?.PlannedBytes ?? SumBytes(plan);

            if (tracker is not null) tracker.TotalItems = plan.Count;

            int completedItems = 0;
            long bytesTransferred = 0;
            ReportProgress(progress, ref lastReportTicks,
                new SftpProgress(plan.Count > 0 ? plan[0].DisplayName : "", 0, plan.Count, 0, totalBytes), force: true);

            byte[] buffer = new byte[ChunkSize];
            foreach (PlannedItem item in plan)
            {
                ct.ThrowIfCancellationRequested();
                if (tracker != null) tracker.BackupPath = null;
                ReportProgress(progress, ref lastReportTicks,
                    new SftpProgress(item.DisplayName, completedItems, plan.Count, bytesTransferred, totalBytes), force: false);

                if (item.IsDirectory)
                {
                    if (destination is null)
                        await CreateLocalDirectoryExclusiveAsync(item.DestinationPath, tracker, ct).ConfigureAwait(false);
                    else
                        await CreateRemoteDirectoryExclusiveAsync(destination, item.DestinationPath, tracker, ct).ConfigureAwait(false);

                    completedItems++;
                    RecordItemCompleted(tracker, item);
                }
                else
                {
                    Action<long> onChunk = delta =>
                    {
                        bytesTransferred += delta;
                        ReportProgress(progress, ref lastReportTicks,
                            new SftpProgress(item.DisplayName, completedItems, plan.Count, bytesTransferred, totalBytes), force: false);
                    };

                    if (source is null && destination is not null)
                    {
                        await CopyLocalToRemoteAsync(
                            item.SourcePath, destination, item.DestinationPath, item.Size, buffer,
                            delta => totalBytes = Math.Max(0, totalBytes + delta), onChunk, tracker, ct).ConfigureAwait(false);
                    }
                    else if (source is not null && destination is null)
                    {
                        await CopyRemoteToLocalAsync(
                            source, item.SourcePath, item.DestinationPath, item.Size, buffer,
                            delta => totalBytes = Math.Max(0, totalBytes + delta), onChunk, tracker, ct).ConfigureAwait(false);
                    }
                    else if (source is not null && destination is not null)
                    {
                        await CopyRemoteToRemoteAsync(
                            source, item.SourcePath, destination, item.DestinationPath, item.Size, buffer,
                            delta => totalBytes = Math.Max(0, totalBytes + delta), onChunk, tracker, ct).ConfigureAwait(false);
                    }

                    completedItems++;
                    RecordItemCompleted(tracker, item);
                }

                ReportProgress(progress, ref lastReportTicks,
                    new SftpProgress(item.DisplayName, completedItems, plan.Count, bytesTransferred, totalBytes),
                    force: completedItems == plan.Count);
            }
        }
        finally
        {
            TransferGate.Release();
        }
    }

    private static long SumBytes(List<PlannedItem> items)
    {
        long bytes = 0;
        foreach (var item in items) if (!item.IsDirectory) bytes = checked(bytes + item.Size);
        return bytes;
    }

    internal static bool CanRetry(
        Exception error,
        SftpSite? source,
        SftpSite? destination,
        TransferTracker tracker,
        int remainingTopLevelCount)
    {
        if (remainingTopLevelCount <= 0 || tracker.NonRetryableFailure || tracker.CurrentTopLevelCreatedDirectory)
            return false;
        if (source is not null && !source.IsConnected) return false;
        if (destination is not null && !destination.IsConnected) return false;
        if (error is SftpPermissionDeniedException or SftpPathNotFoundException
            or FileNotFoundException or DirectoryNotFoundException or PathTooLongException
            or UnauthorizedAccessException or ArgumentException or NotSupportedException or ObjectDisposedException)
            return false;
        return error is IOException or SshException;
    }

    private static void RecordItemCompleted(TransferTracker? tracker, PlannedItem item)
    {
        if (tracker is null) return;
        tracker.CompletedItems++;
        if (item.IsDirectory && !item.IsLastInTopLevel)
            tracker.CurrentTopLevelCreatedDirectory = true;
        if (item.IsLastInTopLevel)
        {
            tracker.CompletedTopLevel = item.TopLevelIndex + 1;
            tracker.CurrentTopLevelCreatedDirectory = false;
        }
    }

    private static CancellationTokenSource CreateLinkedLifetime(SftpSite? source, SftpSite? destination, CancellationToken token)
    {
        if (source is not null && destination is not null)
            return CancellationTokenSource.CreateLinkedTokenSource(token, source.Lifetime, destination.Lifetime);
        if (source is not null)
            return CancellationTokenSource.CreateLinkedTokenSource(token, source.Lifetime);
        if (destination is not null)
            return CancellationTokenSource.CreateLinkedTokenSource(token, destination.Lifetime);
        return CancellationTokenSource.CreateLinkedTokenSource(token);
    }

    private static void ReportProgress(IProgress<SftpProgress>? progress, ref long lastReportTicks, SftpProgress value, bool force)
    {
        if (progress is null) return;
        long now = Stopwatch.GetTimestamp();
        if (!force && lastReportTicks != 0 && now - lastReportTicks < ProgressIntervalTicks) return;
        lastReportTicks = now;
        progress.Report(value);
    }

    private static IOException NonRetryable(TransferTracker? tracker, string message, Exception? inner = null)
    {
        if (tracker is not null) tracker.NonRetryableFailure = true;
        return inner is null ? new IOException(message) : new IOException(message, inner);
    }

    private static bool SameServer(SftpSite a, SftpSite b) =>
        ReferenceEquals(a, b) ||
        (string.Equals(a.Profile.Host, b.Profile.Host, StringComparison.OrdinalIgnoreCase) &&
         a.Profile.Port == b.Profile.Port);

    internal static bool IsSameOrDescendantPosix(string ancestorDir, string candidatePath)
    {
        if (ancestorDir == "/") return true;
        return string.Equals(candidatePath, ancestorDir, StringComparison.Ordinal) ||
               candidatePath.StartsWith(ancestorDir + "/", StringComparison.Ordinal);
    }

    private static async Task<string> ValidateLocalDestinationAsync(string directory, TransferTracker? tracker, CancellationToken ct) =>
        await Task.Run(() =>
        {
            ct.ThrowIfCancellationRequested();
            string full = ValidateLocalAbsolutePath(directory, allowRoot: true, tracker);
            if (!Directory.Exists(full))
            {
                if (tracker is not null) tracker.NonRetryableFailure = true;
                throw new DirectoryNotFoundException("Destination folder does not exist.");
            }
            if ((File.GetAttributes(full) & FileAttributes.ReparsePoint) != 0)
                throw NonRetryable(tracker, "Symbolic links and reparse points are not supported.");
            return full;
        }, ct).ConfigureAwait(false);

    private static async Task<(string Validated, string Canonical)> ValidateRemoteDestinationAsync(
        SftpSite destination,
        string directory,
        TransferTracker? tracker,
        CancellationToken ct)
    {
        string validated = ValidateRemoteAbsolutePath(directory, allowRoot: true, tracker);
        if (SftpPath.InTrash(validated)) throw NonRetryable(tracker, "Cannot copy into the server trash.");
        RemoteMeta meta = await InspectRemotePathAsync(destination, validated, tracker, ct).ConfigureAwait(false);
        if (!meta.IsDirectory)
            throw NonRetryable(tracker, "Destination path is not a folder.");
        return (validated, meta.CanonicalPath);
    }

    private static async Task<List<PlannedItem>> BuildPlanAsync(
        SftpSite? source,
        IReadOnlyList<string> paths,
        SftpSite? destination,
        string destDirectory,
        string? destCanonical,
        IProgress<SftpProgress>? progress,
        TransferTracker? tracker,
        Func<long> getLastReportTicks,
        Action<long> setLastReportTicks,
        CancellationToken ct)
    {
        bool destIsLocal = destination is null;
        var seenTopLevel = new HashSet<string>(destIsLocal ? StringComparer.OrdinalIgnoreCase : StringComparer.Ordinal);
        var plan = new List<PlannedItem>();

        for (int i = 0; i < paths.Count; i++)
        {
            ct.ThrowIfCancellationRequested();
            string rawSource = paths[i];
            if (string.IsNullOrWhiteSpace(rawSource))
                throw NonRetryable(tracker, "Source path cannot be empty.");

            int startIndex = plan.Count;
            if (source is null)
            {
                await PlanLocalSourceAsync(
                    rawSource, destDirectory, i, seenTopLevel, plan,
                    progress, tracker, getLastReportTicks, setLastReportTicks, ct).ConfigureAwait(false);
            }
            else
            {
                await PlanRemoteSourceAsync(
                    source, rawSource, destination, destDirectory, destCanonical, i, seenTopLevel, plan,
                    progress, tracker, getLastReportTicks, setLastReportTicks, ct).ConfigureAwait(false);
            }

            if (plan.Count > startIndex)
            {
                int last = plan.Count - 1;
                plan[last] = plan[last] with { IsLastInTopLevel = true };
            }
        }

        if (tracker != null) tracker.PlannedBytes = SumBytes(plan);
        // Propose a sibling, never a replacement. Confirmation rebuilds and rechecks the plan;
        // exclusive directory creation and no-replace finalization still guard against races.
        void CheckTargets(Func<string, bool> exists, SftpClient? client)
        {
            int previous = -1;
            for (int i = 0; i < plan.Count; i++)
            {
                var item = plan[i];
                if (item.TopLevelIndex == previous) continue;
                previous = item.TopLevelIndex;
                ct.ThrowIfCancellationRequested();
                VersionStamp? incoming = item.IsDirectory ? null : new VersionStamp(item.Size, item.ModifiedUtc);
                if (tracker?.Approval(item.DestinationPath) is { } approval)
                {
                    if (approval.SourcePath != item.SourcePath || approval.Incoming != incoming ||
                        !exists(approval.Target) || approval.Existing == null || Stamp(client, destination, approval.Target) != approval.Existing)
                        throw NonRetryable(tracker, "The file changed. Check both files again.");
                    continue;
                }
                if (!exists(item.DestinationPath)) continue;
                if (tracker == null) throw new IOException("An item with that name already exists.");
                if (tracker.Remaining == FileConflicts.Skip && !item.IsDirectory)
                {
                    (tracker.Skipped ??= []).Add(item.TopLevelIndex);
                    continue;
                }
                string name = item.DisplayName;
                int dot = item.IsDirectory ? -1 : name.LastIndexOf('.');
                if (dot <= 0) dot = name.Length;
                bool assigned = false;
                for (int n = 2; n <= 100; n++)
                {
                    ct.ThrowIfCancellationRequested();
                    string alternate = $"{name[..dot]} ({n}){name[dot..]}";
                    if (seenTopLevel.Contains(alternate)) continue;
                    string path = destIsLocal ? Path.Combine(destDirectory, alternate) : SftpPath.Join(destDirectory, alternate);
                    if (exists(path)) continue;
                    if (tracker.Remaining == FileConflicts.KeepBoth && !item.IsDirectory)
                    {
                        seenTopLevel.Add(alternate);
                        plan[i] = item with { DestinationPath = path, DisplayName = alternate };
                        assigned = true;
                        break;
                    }
                    var existing = Stamp(client, destination, item.DestinationPath);
                    string? backup = null;
                    bool sameFile = source != null && destination != null && SameServer(source, destination)
                        && item.SourcePath == item.DestinationPath;
                    if (incoming != null && existing != null && !sameFile)
                    {
                        for (int version = 1; version <= 100; version++)
                        {
                            ct.ThrowIfCancellationRequested();
                            string suffix = version == 1 ? ".bak" : $".bak.{version}";
                            if (seenTopLevel.Contains(name + suffix) || exists(item.DestinationPath + suffix)) continue;
                            backup = name + suffix;
                            break;
                        }
                    }
                    throw new NameConflict(previous, name, alternate, item.SourcePath, item.DestinationPath, incoming, existing, backup);
                }
                if (!assigned) throw NonRetryable(tracker, "An item with that name already exists.");
            }
        }
        if (destination is null) await Task.Run(() => CheckTargets(Path.Exists, null), ct).ConfigureAwait(false);
        else await destination.UseAsync(client => { CheckTargets(client.Exists, client); return 0; }, ct).ConfigureAwait(false);
        if (tracker?.Skipped is { } skipped)
        {
            plan.RemoveAll(item => skipped.Contains(item.TopLevelIndex));
            tracker.PlannedBytes = SumBytes(plan);
        }
        return plan;
    }

    private static VersionStamp? Stamp(SftpClient? client, SftpSite? site, string path)
    {
        if (client != null)
        {
            var item = InspectRemotePathCore(client, site!.Root, path, null);
            return item.IsRegularFile ? new VersionStamp(item.Size, item.ModifiedUtc) : null;
        }
        var file = new FileInfo(path);
        return file.Exists && (file.Attributes & (FileAttributes.ReparsePoint | FileAttributes.ReadOnly)) == 0
            ? new VersionStamp(file.Length, file.LastWriteTimeUtc) : null;
    }

    private static async Task PlanLocalSourceAsync(
        string rawSource,
        string destDirectory,
        int topLevelIndex,
        HashSet<string> seenTopLevel,
        List<PlannedItem> plan,
        IProgress<SftpProgress>? progress,
        TransferTracker? tracker,
        Func<long> getLastReportTicks,
        Action<long> setLastReportTicks,
        CancellationToken ct)
    {
        await Task.Run(() =>
        {
            ct.ThrowIfCancellationRequested();
            string srcPath = ValidateLocalAbsolutePath(rawSource, allowRoot: false, tracker);
            if (!Path.Exists(srcPath))
            {
                if (tracker is not null) tracker.NonRetryableFailure = true;
                throw new FileNotFoundException("The source item was not found.", srcPath);
            }

            FileAttributes attrs = File.GetAttributes(srcPath);
            if ((attrs & FileAttributes.ReparsePoint) != 0)
                throw NonRetryable(tracker, "Symbolic links and reparse points are not supported.");

            string leaf = tracker?.AlternateNames?.GetValueOrDefault(rawSource) ?? Path.GetFileName(srcPath);
            ValidateRemoteChildName(leaf, tracker);
            if (!seenTopLevel.Add(leaf))
                throw NonRetryable(tracker, "Two items have the same name.");

            string destPath = SftpPath.Join(destDirectory, leaf);
            if ((attrs & FileAttributes.Directory) != 0)
            {
                plan.Add(new PlannedItem(srcPath, destPath, leaf, IsDirectory: true, Size: 0, topLevelIndex, IsLastInTopLevel: false));
                WalkLocalDirectory(srcPath, destPath, leaf, topLevelIndex, 0, plan, progress, tracker, getLastReportTicks, setLastReportTicks, ct);
            }
            else
            {
                var file = new FileInfo(srcPath);
                plan.Add(new PlannedItem(srcPath, destPath, leaf, IsDirectory: false, Size: file.Length, topLevelIndex, IsLastInTopLevel: false, file.LastWriteTimeUtc));
            }
        }, ct).ConfigureAwait(false);
    }

    private static void WalkLocalDirectory(
        string sourceDir,
        string destDir,
        string displayPrefix,
        int topLevelIndex,
        int depth,
        List<PlannedItem> plan,
        IProgress<SftpProgress>? progress,
        TransferTracker? tracker,
        Func<long> getLastReportTicks,
        Action<long> setLastReportTicks,
        CancellationToken ct)
    {
        if (depth >= MaxDepth)
            throw NonRetryable(tracker, "Folder nesting is too deep.");

        var options = new EnumerationOptions
        {
            AttributesToSkip = 0,
            IgnoreInaccessible = false,
            RecurseSubdirectories = false
        };

        var seenChildren = new HashSet<string>(StringComparer.Ordinal);
        foreach (FileSystemInfo entry in new DirectoryInfo(sourceDir).EnumerateFileSystemInfos("*", options))
        {
            ct.ThrowIfCancellationRequested();
            if ((entry.Attributes & FileAttributes.ReparsePoint) != 0 || entry.LinkTarget is not null)
                throw NonRetryable(tracker, "Symbolic links and reparse points are not supported.");

            ValidateRemoteChildName(entry.Name, tracker);
            if (entry.Name.Contains(':'))
                throw NonRetryable(tracker, "Alternate data streams are not allowed.");
            if (!seenChildren.Add(entry.Name))
                throw NonRetryable(tracker, "Two items have the same name.");

            string childDest = SftpPath.Join(destDir, entry.Name);
            string display = displayPrefix + "/" + entry.Name;
            long ticks = getLastReportTicks();
            ReportProgress(progress, ref ticks, new SftpProgress(display, 0, 0, 0, null, IsScanning: true), force: false);
            setLastReportTicks(ticks);

            if (entry is DirectoryInfo)
            {
                plan.Add(new PlannedItem(entry.FullName, childDest, display, IsDirectory: true, Size: 0, topLevelIndex, IsLastInTopLevel: false));
                WalkLocalDirectory(entry.FullName, childDest, display, topLevelIndex, depth + 1, plan, progress, tracker, getLastReportTicks, setLastReportTicks, ct);
            }
            else if (entry is FileInfo file)
            {
                plan.Add(new PlannedItem(entry.FullName, childDest, display, IsDirectory: false, Size: file.Length, topLevelIndex, IsLastInTopLevel: false));
            }
            else
            {
                throw NonRetryable(tracker, "Only regular files and folders can be copied.");
            }
        }
    }

    private static async Task PlanRemoteSourceAsync(
        SftpSite source,
        string rawSource,
        SftpSite? destination,
        string destDirectory,
        string? destCanonical,
        int topLevelIndex,
        HashSet<string> seenTopLevel,
        List<PlannedItem> plan,
        IProgress<SftpProgress>? progress,
        TransferTracker? tracker,
        Func<long> getLastReportTicks,
        Action<long> setLastReportTicks,
        CancellationToken ct)
    {
        bool destIsLocal = destination is null;
        string srcPath = ValidateRemoteAbsolutePath(rawSource, allowRoot: false, tracker);
        RemoteMeta meta = await InspectRemotePathAsync(source, srcPath, tracker, ct).ConfigureAwait(false);

        if (destination is not null && SameServer(source, destination) && meta.IsDirectory)
        {
            if (IsSameOrDescendantPosix(srcPath, destDirectory) ||
                (destCanonical is not null && IsSameOrDescendantPosix(meta.CanonicalPath, destCanonical)))
                throw NonRetryable(tracker, "Cannot copy a folder into itself.");
        }

        string leaf = tracker?.AlternateNames?.GetValueOrDefault(rawSource) ?? SftpPath.Leaf(srcPath);
        if (destIsLocal) ValidateWindowsName(leaf, tracker);
        else ValidateRemoteChildName(leaf, tracker);

        if (!seenTopLevel.Add(leaf))
            throw NonRetryable(tracker, destIsLocal
                ? "Two items have names that differ only in letter case."
                : "Two items have the same name.");

        string destPath = destIsLocal ? Path.Combine(destDirectory, leaf) : SftpPath.Join(destDirectory, leaf);
        if (meta.IsDirectory)
        {
            plan.Add(new PlannedItem(srcPath, destPath, leaf, IsDirectory: true, Size: 0, topLevelIndex, IsLastInTopLevel: false));
            await WalkRemoteDirectoryAsync(
                source, srcPath, destIsLocal, destPath, leaf, topLevelIndex, 0, plan,
                progress, tracker, getLastReportTicks, setLastReportTicks, ct).ConfigureAwait(false);
        }
        else
        {
            plan.Add(new PlannedItem(srcPath, destPath, leaf, IsDirectory: false, Size: meta.Size, topLevelIndex, IsLastInTopLevel: false, meta.ModifiedUtc));
        }
    }

    private static async Task WalkRemoteDirectoryAsync(
        SftpSite source,
        string sourceDir,
        bool destIsLocal,
        string destDir,
        string displayPrefix,
        int topLevelIndex,
        int depth,
        List<PlannedItem> plan,
        IProgress<SftpProgress>? progress,
        TransferTracker? tracker,
        Func<long> getLastReportTicks,
        Action<long> setLastReportTicks,
        CancellationToken ct)
    {
        if (depth >= MaxDepth)
            throw NonRetryable(tracker, "Folder nesting is too deep.");

        List<RemoteChild> children = await source.UseAsync(c =>
        {
            var list = new List<RemoteChild>();
            foreach (ISftpFile entry in c.ListDirectory(sourceDir))
            {
                ct.ThrowIfCancellationRequested();
                if (entry.Name is "." or ".." || (entry.Name == SftpFileOps.TrashName && entry.IsDirectory)) continue;
                if (!SftpPath.ValidName(entry.Name))
                    throw NonRetryable(tracker, "Unsafe file name from server.");
                if (entry.IsSymbolicLink)
                    throw NonRetryable(tracker, "Symbolic links are not supported.");
                if (!entry.IsDirectory && !entry.IsRegularFile)
                    throw NonRetryable(tracker, "Only regular files and folders can be copied.");
                list.Add(new RemoteChild(entry.Name, entry.IsDirectory, entry.Length));
            }
            return list;
        }, ct).ConfigureAwait(false);

        var seenChildren = new HashSet<string>(destIsLocal ? StringComparer.OrdinalIgnoreCase : StringComparer.Ordinal);
        foreach (RemoteChild child in children)
        {
            ct.ThrowIfCancellationRequested();
            if (destIsLocal) ValidateWindowsName(child.Name, tracker);
            else ValidateRemoteChildName(child.Name, tracker);

            if (!seenChildren.Add(child.Name))
                throw NonRetryable(tracker, destIsLocal
                    ? "Two items have names that differ only in letter case."
                    : "Two items have the same name.");

            string childSource = SftpPath.Join(sourceDir, child.Name);
            string childDest = destIsLocal ? Path.Combine(destDir, child.Name) : SftpPath.Join(destDir, child.Name);
            string display = displayPrefix + "/" + child.Name;

            long ticks = getLastReportTicks();
            ReportProgress(progress, ref ticks, new SftpProgress(display, 0, 0, 0, null, IsScanning: true), force: false);
            setLastReportTicks(ticks);

            if (child.IsDirectory)
            {
                plan.Add(new PlannedItem(childSource, childDest, display, IsDirectory: true, Size: 0, topLevelIndex, IsLastInTopLevel: false));
                await WalkRemoteDirectoryAsync(
                    source, childSource, destIsLocal, childDest, display, topLevelIndex, depth + 1, plan,
                    progress, tracker, getLastReportTicks, setLastReportTicks, ct).ConfigureAwait(false);
            }
            else
            {
                plan.Add(new PlannedItem(childSource, childDest, display, IsDirectory: false, Size: child.Size, topLevelIndex, IsLastInTopLevel: false));
            }
        }
    }

    private static Task<RemoteMeta> InspectRemotePathAsync(
        SftpSite site,
        string path,
        TransferTracker? tracker,
        CancellationToken ct) =>
        site.UseAsync(c => InspectRemotePathCore(c, site.Root, path, tracker), ct);

    internal static RemoteMeta InspectRemotePathCore(SftpClient c, string siteRoot, string path, TransferTracker? tracker)
    {
        ISftpFile item = c.Get(path);
        if (item.IsSymbolicLink)
            throw NonRetryable(tracker, "Symbolic links are not supported.");
        if (!item.IsDirectory && !item.IsRegularFile)
            throw NonRetryable(tracker, "Only regular files and folders can be copied.");

        if (path != "/")
        {
            // SftpClient.Get calls realpath before lstat, so comparing canonical paths catches symlinks
            // on both the target entry and any ancestor component below the site root.
            ISftpFile parent = c.Get(SftpPath.Parent(path));
            string expectedFromParent = SftpPath.Join(parent.FullName, SftpPath.Leaf(path));
            if (!string.Equals(item.FullName, expectedFromParent, StringComparison.Ordinal))
                throw NonRetryable(tracker, "Symbolic links are not supported.");

            string expectedFull = ExpectedCanonicalPath(c, siteRoot, path);
            if (!string.Equals(item.FullName, expectedFull, StringComparison.Ordinal))
                throw NonRetryable(tracker, "Symbolic links are not supported.");
        }

        return new RemoteMeta(item.FullName, item.IsDirectory, item.IsRegularFile, item.Length, item.LastWriteTimeUtc);
    }

    private static string ExpectedCanonicalPath(SftpClient c, string siteRoot, string path)
    {
        if (!string.IsNullOrEmpty(siteRoot) && siteRoot.StartsWith('/') && siteRoot != "/")
        {
            string rootPrefix = siteRoot.TrimEnd('/');
            if (string.Equals(path, rootPrefix, StringComparison.Ordinal) ||
                path.StartsWith(rootPrefix + "/", StringComparison.Ordinal))
            {
                string canonicalRoot = c.Get(rootPrefix).FullName.TrimEnd('/');
                string suffix = path[rootPrefix.Length..];
                return canonicalRoot.Length == 0 ? (suffix.Length == 0 ? "/" : suffix) : canonicalRoot + suffix;
            }
        }
        return path;
    }

    private static string ValidateLocalAbsolutePath(string rawPath, bool allowRoot, TransferTracker? tracker)
    {
        if (string.IsNullOrWhiteSpace(rawPath) || rawPath.Any(char.IsControl))
            throw NonRetryable(tracker, "Invalid local path.");
        if (rawPath.StartsWith(@"\\?\", StringComparison.Ordinal) ||
            rawPath.StartsWith(@"\\.\", StringComparison.Ordinal) ||
            rawPath.StartsWith(@"\??\", StringComparison.Ordinal))
            throw NonRetryable(tracker, "Unsupported local path format.");
        if (!Path.IsPathFullyQualified(rawPath) || rawPath.IndexOfAny(Path.GetInvalidPathChars()) >= 0)
            throw NonRetryable(tracker, "Expected a full local path.");
        if (Path.GetPathRoot(rawPath) is not { Length: > 0 } root)
            throw NonRetryable(tracker, "Expected a full local path.");

        string tail = rawPath[root.Length..];
        if (tail.Contains(':'))
            throw NonRetryable(tracker, "Alternate data streams are not allowed.");

        // UNC roots (\\server\share) do not include the separator before the first path segment.
        if (!root.EndsWith('\\') && !root.EndsWith('/') && tail.Length > 0 && tail[0] is '\\' or '/')
            tail = tail[1..];
        if (tail.Length > 0 && tail[^1] is '\\' or '/')
            tail = tail[..^1];

        if (tail.Length == 0)
        {
            if (!allowRoot) throw NonRetryable(tracker, "A drive root cannot be copied.");
        }
        else
        {
            foreach (string segment in tail.Split(['\\', '/']))
            {
                if (segment.Length == 0 || segment is "." or "..")
                    throw NonRetryable(tracker, "Path traversal is not allowed.");
                ValidateWindowsName(segment, tracker);
            }
        }

        string fullPath;
        try { fullPath = Path.TrimEndingDirectorySeparator(Path.GetFullPath(rawPath)); }
        catch (Exception ex) when (ex is ArgumentException or NotSupportedException or PathTooLongException)
        {
            throw NonRetryable(tracker, "Invalid local path.", ex);
        }

        string? ancestor = Path.GetDirectoryName(fullPath);
        while (!string.IsNullOrEmpty(ancestor) &&
               !string.Equals(ancestor, root, StringComparison.OrdinalIgnoreCase))
        {
            if (Directory.Exists(ancestor) && new DirectoryInfo(ancestor).LinkTarget is not null)
                throw NonRetryable(tracker, "Symbolic links and reparse points are not supported.");
            ancestor = Path.GetDirectoryName(ancestor);
        }

        return fullPath;
    }

    private static string ValidateRemoteAbsolutePath(string rawPath, bool allowRoot, TransferTracker? tracker)
    {
        if (string.IsNullOrEmpty(rawPath) || !rawPath.StartsWith('/') || rawPath.Any(char.IsControl))
            throw NonRetryable(tracker, "Expected an absolute server path.");
        if (rawPath == "/")
        {
            if (!allowRoot) throw NonRetryable(tracker, "The root folder cannot be copied.");
            return "/";
        }

        string trimmed = rawPath.EndsWith('/') ? rawPath[..^1] : rawPath;
        if (trimmed.Length == 0)
        {
            if (!allowRoot) throw NonRetryable(tracker, "The root folder cannot be copied.");
            return "/";
        }

        string[] segments = trimmed[1..].Split('/');
        foreach (string segment in segments)
        {
            if (segment.Length == 0 || segment is "." or ".." || !SftpPath.ValidName(segment))
                throw NonRetryable(tracker, "Path traversal or invalid server path is not allowed.");
        }

        return "/" + string.Join('/', segments);
    }

    private static void ValidateRemoteChildName(string name, TransferTracker? tracker)
    {
        if (!SftpPath.ValidName(name) || name == SftpFileOps.TrashName)
            throw NonRetryable(tracker, "Invalid server file name.");
    }

    internal static void ValidateWindowsName(string name, TransferTracker? tracker)
    {
        if (string.IsNullOrWhiteSpace(name) || name is "." or "..")
            throw NonRetryable(tracker, "Invalid Windows file name.");
        if (name.Contains(':'))
            throw NonRetryable(tracker, "Alternate data streams are not allowed.");
        if (name.EndsWith(' ') || name.EndsWith('.'))
            throw NonRetryable(tracker, "File names ending with a space or dot are not valid on Windows.");
        if (name.IndexOfAny(InvalidWindowsNameChars) >= 0 || name.Any(char.IsControl))
            throw NonRetryable(tracker, "File name contains characters not allowed on Windows.");

        int dot = name.IndexOf('.');
        ReadOnlySpan<char> stem = (dot < 0 ? name.AsSpan() : name.AsSpan(0, dot)).TrimEnd(' ');
        if (IsReservedWindowsDeviceName(stem))
            throw NonRetryable(tracker, "File name uses a reserved Windows device name.");
    }

    private static bool IsReservedWindowsDeviceName(ReadOnlySpan<char> stem)
    {
        if (stem.Equals("CON", StringComparison.OrdinalIgnoreCase) ||
            stem.Equals("PRN", StringComparison.OrdinalIgnoreCase) ||
            stem.Equals("AUX", StringComparison.OrdinalIgnoreCase) ||
            stem.Equals("NUL", StringComparison.OrdinalIgnoreCase))
            return true;

        if (stem.Length == 4 &&
            (stem[..3].Equals("COM", StringComparison.OrdinalIgnoreCase) ||
             stem[..3].Equals("LPT", StringComparison.OrdinalIgnoreCase)) &&
            stem[3] is (>= '0' and <= '9') or '\u00B9' or '\u00B2' or '\u00B3')
            return true;

        return false;
    }

    internal static string MakeTempName() => $".foldersplitter-tmp-{Guid.NewGuid():N}.part";

    private static Task CreateLocalDirectoryExclusiveAsync(string path, TransferTracker? tracker, CancellationToken ct) =>
        Task.Run(() =>
        {
            ct.ThrowIfCancellationRequested();
            if (Path.Exists(path))
                throw NonRetryable(tracker, "An item with that name already exists.");
            if (!CreateDirectoryW(path, 0))
            {
                int error = Marshal.GetLastWin32Error();
                if (error == ErrorAlreadyExists)
                    throw NonRetryable(tracker, "An item with that name already exists.");
                if (error == ErrorAccessDenied)
                    throw new UnauthorizedAccessException(new Win32Exception(error).Message);
                throw new IOException(new Win32Exception(error).Message, Marshal.GetHRForLastWin32Error());
            }
        }, ct);

    private static Task CreateRemoteDirectoryExclusiveAsync(
        SftpSite destination,
        string path,
        TransferTracker? tracker,
        CancellationToken ct) =>
        destination.UseAsync(c =>
        {
            ct.ThrowIfCancellationRequested();
            if (c.Exists(path))
                throw NonRetryable(tracker, "An item with that name already exists.");
            try { c.CreateDirectory(path); }
            catch (SshException ex) when (c.Exists(path))
            {
                throw NonRetryable(tracker, "An item with that name already exists.", ex);
            }
            return 0;
        }, ct);

    private static async Task CopyLocalToRemoteAsync(
        string sourcePath,
        SftpSite destination,
        string finalPath,
        long plannedSize,
        byte[] buffer,
        Action<long> adjustTotalBytes,
        Action<long> onChunk,
        TransferTracker? tracker,
        CancellationToken ct)
    {
        FileStream? localStream = null;
        SftpFileStream? remoteStream = null;
        string? ownedTempPath = null;
        try
        {
            localStream = await Task.Run(() =>
            {
                ct.ThrowIfCancellationRequested();
                if ((File.GetAttributes(sourcePath) & FileAttributes.ReparsePoint) != 0)
                    throw NonRetryable(tracker, "Symbolic links and reparse points are not supported.");
                var stream = new FileStream(
                    sourcePath, FileMode.Open, FileAccess.Read, FileShare.Read,
                    ChunkSize, FileOptions.Asynchronous | FileOptions.SequentialScan);
                if ((File.GetAttributes(stream.SafeFileHandle) & FileAttributes.Directory) != 0)
                {
                    stream.Dispose();
                    throw NonRetryable(tracker, "Expected a regular file.");
                }
                return stream;
            }, ct).ConfigureAwait(false);

            long expectedLength = localStream.Length;
            if (expectedLength != plannedSize) adjustTotalBytes(expectedLength - plannedSize);

            (remoteStream, ownedTempPath) = await OpenRemoteTempExclusiveAsync(
                destination, SftpPath.Parent(finalPath), finalPath, tracker, ct).ConfigureAwait(false);

            long copied = 0;
            while (true)
            {
                ct.ThrowIfCancellationRequested();
                int read = await localStream.ReadAsync(buffer.AsMemory(), ct).ConfigureAwait(false);
                if (read == 0) break;

                ct.ThrowIfCancellationRequested();
                SftpFileStream target = remoteStream;
                await destination.UseAsync(_ => { target.Write(buffer, 0, read); return 0; }, ct).ConfigureAwait(false);
                copied += read;
                onChunk(read);
            }

            SftpFileStream closing = remoteStream;
            await destination.UseAsync(_ =>
            {
                try { closing.Flush(); }
                finally { closing.Dispose(); remoteStream = null; }
                return 0;
            }, ct).ConfigureAwait(false);

            if (copied != expectedLength)
                throw new IOException("The copied file size did not match the source file.");

            string tempToVerify = ownedTempPath;
            long remoteSize = await destination.UseAsync(c => c.GetAttributes(tempToVerify).Size, ct).ConfigureAwait(false);
            if (remoteSize != copied)
                throw new IOException("The copied file size did not match the source file.");

            await FinalizeRemoteTempAsync(destination, ownedTempPath, finalPath, buffer, tracker, ct).ConfigureAwait(false);
            ownedTempPath = null;
        }
        finally
        {
            if (localStream is not null)
            {
                try { await localStream.DisposeAsync().ConfigureAwait(false); }
                catch (IOException) { }
            }
            await CleanupRemoteStreamAsync(destination, remoteStream).ConfigureAwait(false);
            await CleanupRemoteTempFileAsync(destination, ownedTempPath).ConfigureAwait(false);
        }
    }

    private static async Task CopyRemoteToLocalAsync(
        SftpSite source,
        string sourcePath,
        string finalPath,
        long plannedSize,
        byte[] buffer,
        Action<long> adjustTotalBytes,
        Action<long> onChunk,
        TransferTracker? tracker,
        CancellationToken ct)
    {
        SftpFileStream? remoteStream = null;
        FileStream? localStream = null;
        string? ownedTempPath = null;
        try
        {
            (remoteStream, long expectedLength) = await OpenRemoteSourceAsync(source, sourcePath, tracker, ct).ConfigureAwait(false);
            if (expectedLength != plannedSize) adjustTotalBytes(expectedLength - plannedSize);

            string destDir = Path.GetDirectoryName(finalPath)!;
            (localStream, ownedTempPath) = await OpenLocalTempExclusiveAsync(destDir, finalPath, tracker, ct).ConfigureAwait(false);

            long copied = 0;
            while (true)
            {
                ct.ThrowIfCancellationRequested();
                SftpFileStream reader = remoteStream;
                int read = await source.UseAsync(_ => reader.Read(buffer, 0, buffer.Length), ct).ConfigureAwait(false);
                if (read == 0) break;

                ct.ThrowIfCancellationRequested();
                await localStream.WriteAsync(buffer.AsMemory(0, read), ct).ConfigureAwait(false);
                copied += read;
                onChunk(read);
            }

            await localStream.FlushAsync(ct).ConfigureAwait(false);
            await localStream.DisposeAsync().ConfigureAwait(false);
            localStream = null;

            SftpFileStream closingSource = remoteStream;
            await source.UseAsync(_ => { closingSource.Dispose(); remoteStream = null; return 0; }, ct).ConfigureAwait(false);

            if (copied != expectedLength)
                throw new IOException("The copied file size did not match the source file.");

            string tempToFinalize = ownedTempPath;
            await Task.Run(() =>
            {
                ct.ThrowIfCancellationRequested();
                long localSize = new FileInfo(tempToFinalize).Length;
                if (localSize != copied)
                    throw new IOException("The copied file size did not match the source file.");
                if (tracker?.Approval(finalPath) is { } update)
                {
                    string backup = Path.Combine(destDir, update.Backup!);
                    if (Stamp(null, null, finalPath) != update.Existing) throw NonRetryable(tracker, "The file changed. Check both files again.");
                    File.Copy(finalPath, backup, overwrite: false);
                    tracker.BackupPath = backup;
                    ct.ThrowIfCancellationRequested();
                    if (Stamp(null, null, finalPath) != update.Existing || new FileInfo(backup).Length != update.Existing!.Value.Size)
                        throw NonRetryable(tracker, "The file changed. Check both files again.");
                    File.Replace(tempToFinalize, finalPath, null);
                    return;
                }
                try { File.Move(tempToFinalize, finalPath, overwrite: false); }
                catch (IOException ex) when (Path.Exists(finalPath))
                {
                    throw NonRetryable(tracker, "An item with that name already exists.", ex);
                }
            }, ct).ConfigureAwait(false);

            ownedTempPath = null;
        }
        finally
        {
            if (localStream is not null)
            {
                try { await localStream.DisposeAsync().ConfigureAwait(false); }
                catch (IOException) { }
            }
            await CleanupRemoteStreamAsync(source, remoteStream).ConfigureAwait(false);
            await CleanupLocalTempFileAsync(ownedTempPath).ConfigureAwait(false);
        }
    }

    private static async Task CopyRemoteToRemoteAsync(
        SftpSite source,
        string sourcePath,
        SftpSite destination,
        string finalPath,
        long plannedSize,
        byte[] buffer,
        Action<long> adjustTotalBytes,
        Action<long> onChunk,
        TransferTracker? tracker,
        CancellationToken ct)
    {
        SftpFileStream? sourceStream = null;
        SftpFileStream? destStream = null;
        string? ownedTempPath = null;
        try
        {
            (sourceStream, long expectedLength) = await OpenRemoteSourceAsync(source, sourcePath, tracker, ct).ConfigureAwait(false);
            if (expectedLength != plannedSize) adjustTotalBytes(expectedLength - plannedSize);

            (destStream, ownedTempPath) = await OpenRemoteTempExclusiveAsync(
                destination, SftpPath.Parent(finalPath), finalPath, tracker, ct).ConfigureAwait(false);

            long copied = 0;
            while (true)
            {
                ct.ThrowIfCancellationRequested();
                SftpFileStream reader = sourceStream;
                int read = await source.UseAsync(_ => reader.Read(buffer, 0, buffer.Length), ct).ConfigureAwait(false);
                if (read == 0) break;

                ct.ThrowIfCancellationRequested();
                SftpFileStream writer = destStream;
                await destination.UseAsync(_ => { writer.Write(buffer, 0, read); return 0; }, ct).ConfigureAwait(false);
                copied += read;
                onChunk(read);
            }

            SftpFileStream closingDest = destStream;
            await destination.UseAsync(_ =>
            {
                try { closingDest.Flush(); }
                finally { closingDest.Dispose(); destStream = null; }
                return 0;
            }, ct).ConfigureAwait(false);

            SftpFileStream closingSource = sourceStream;
            await source.UseAsync(_ => { closingSource.Dispose(); sourceStream = null; return 0; }, ct).ConfigureAwait(false);

            if (copied != expectedLength)
                throw new IOException("The copied file size did not match the source file.");

            string tempToVerify = ownedTempPath;
            long remoteSize = await destination.UseAsync(c => c.GetAttributes(tempToVerify).Size, ct).ConfigureAwait(false);
            if (remoteSize != copied)
                throw new IOException("The copied file size did not match the source file.");

            await FinalizeRemoteTempAsync(destination, ownedTempPath, finalPath, buffer, tracker, ct).ConfigureAwait(false);
            ownedTempPath = null;
        }
        finally
        {
            await CleanupRemoteStreamAsync(destination, destStream).ConfigureAwait(false);
            await CleanupRemoteStreamAsync(source, sourceStream).ConfigureAwait(false);
            await CleanupRemoteTempFileAsync(destination, ownedTempPath).ConfigureAwait(false);
        }
    }

    private static Task<(SftpFileStream Stream, long Length)> OpenRemoteSourceAsync(
        SftpSite source,
        string sourcePath,
        TransferTracker? tracker,
        CancellationToken ct) =>
        source.UseAsync(c =>
        {
            ct.ThrowIfCancellationRequested();
            RemoteMeta meta = InspectRemotePathCore(c, source.Root, sourcePath, tracker);
            if (!meta.IsRegularFile)
                throw NonRetryable(tracker, "Expected a regular file.");
            return (c.Open(sourcePath, FileMode.Open, FileAccess.Read), meta.Size);
        }, ct);

    private static Task<(FileStream Stream, string TempPath)> OpenLocalTempExclusiveAsync(
        string destDir,
        string finalPath,
        TransferTracker? tracker,
        CancellationToken ct) =>
        Task.Run(() =>
        {
            ct.ThrowIfCancellationRequested();
            if (tracker?.Approval(finalPath) == null && Path.Exists(finalPath))
                throw NonRetryable(tracker, "An item with that name already exists.");

            for (int attempt = 0; attempt < MaxTempAttempts; attempt++)
            {
                ct.ThrowIfCancellationRequested();
                string tempPath = Path.Combine(destDir, MakeTempName());
                try
                {
                    var stream = new FileStream(
                        tempPath, FileMode.CreateNew, FileAccess.Write, FileShare.None,
                        ChunkSize, FileOptions.Asynchronous | FileOptions.SequentialScan);
                    return (stream, tempPath);
                }
                catch (IOException) when (attempt + 1 < MaxTempAttempts && Path.Exists(tempPath)) { }
            }
            throw new IOException("Could not create a temporary file at the destination.");
        }, ct);

    private static Task<(SftpFileStream Stream, string TempPath)> OpenRemoteTempExclusiveAsync(
        SftpSite destination,
        string destDir,
        string finalPath,
        TransferTracker? tracker,
        CancellationToken ct) =>
        destination.UseAsync(c =>
        {
            ct.ThrowIfCancellationRequested();
            if (tracker?.Approval(finalPath) == null && c.Exists(finalPath))
                throw NonRetryable(tracker, "An item with that name already exists.");

            for (int attempt = 0; attempt < MaxTempAttempts; attempt++)
            {
                ct.ThrowIfCancellationRequested();
                string tempPath = SftpPath.Join(destDir, MakeTempName());
                try
                {
                    var staged = c.Open(tempPath, FileMode.CreateNew, FileAccess.Write);
                    if (tracker?.Approval(finalPath) != null)
                    {
                        try { MatchFilePermissions(c, finalPath, tempPath); }
                        catch (SshException) { staged.Dispose(); c.DeleteFile(tempPath); throw; }
                    }
                    return (staged, tempPath);
                }
                catch (SshException) when (attempt + 1 < MaxTempAttempts && c.Exists(tempPath)) { }
            }
            throw new IOException("Could not create a temporary file on the server.");
        }, ct);

    internal static void MatchFilePermissions(SftpClient client, string original, string copy)
    {
        var a = client.GetAttributes(original);
        var b = client.GetAttributes(copy);
        b.OwnerCanRead = a.OwnerCanRead;
        b.OwnerCanWrite = a.OwnerCanWrite;
        b.OwnerCanExecute = a.OwnerCanExecute;
        b.GroupCanRead = a.GroupCanRead;
        b.GroupCanWrite = a.GroupCanWrite;
        b.GroupCanExecute = a.GroupCanExecute;
        b.OthersCanRead = a.OthersCanRead;
        b.OthersCanWrite = a.OthersCanWrite;
        b.OthersCanExecute = a.OthersCanExecute;
        client.SetAttributes(copy, b);
    }

    private static Task FinalizeRemoteTempAsync(
        SftpSite destination,
        string tempPath,
        string finalPath,
        byte[] buffer,
        TransferTracker? tracker,
        CancellationToken ct) =>
        destination.UseAsync(c =>
        {
            ct.ThrowIfCancellationRequested();
            if (tracker?.Approval(finalPath) is { } update)
            {
                if (Stamp(c, destination, finalPath) != update.Existing) throw NonRetryable(tracker, "The file changed. Check both files again.");
                string parent = SftpPath.Parent(finalPath);
                string backup = SftpPath.Join(parent, update.Backup!);
                string stagedBackup = SftpPath.Join(parent, MakeTempName());
                bool owned = false;
                try
                {
                    using (var input = c.OpenRead(finalPath))
                    using (var output = c.Open(stagedBackup, FileMode.CreateNew, FileAccess.Write))
                    {
                        owned = true;
                        MatchFilePermissions(c, finalPath, stagedBackup);
                        int read;
                        while ((read = input.Read(buffer, 0, buffer.Length)) != 0)
                        {
                            ct.ThrowIfCancellationRequested();
                            output.Write(buffer, 0, read);
                        }
                    }
                    ct.ThrowIfCancellationRequested();
                    if (c.GetAttributes(stagedBackup).Size != update.Existing!.Value.Size || Stamp(c, destination, finalPath) != update.Existing)
                        throw NonRetryable(tracker, "The file changed. Check both files again.");
                    c.RenameFile(stagedBackup, backup, isPosix: false);
                    owned = false;
                    tracker.BackupPath = backup;
                    ct.ThrowIfCancellationRequested();
                    if (Stamp(c, destination, finalPath) != update.Existing) throw NonRetryable(tracker, "The file changed. Check both files again.");
                    // No remove/rename fallback: a server without atomic replacement keeps the old file.
                    try { c.RenameFile(tempPath, finalPath, isPosix: true); }
                    catch (SftpException e) when (e.StatusCode == StatusCode.OperationUnsupported)
                    {
                        tracker.UnsupportedReplacement = update;
                        throw;
                    }
                }
                finally { if (owned && c.IsConnected) c.DeleteFile(stagedBackup); }
                return 0;
            }
            if (c.Exists(finalPath))
                throw NonRetryable(tracker, "An item with that name already exists.");
            try { c.RenameFile(tempPath, finalPath, isPosix: false); }
            catch (SshException ex) when (c.Exists(finalPath))
            {
                throw NonRetryable(tracker, "An item with that name already exists.", ex);
            }
            return 0;
        }, ct);

    internal static async Task CleanupRemoteStreamAsync(SftpSite site, SftpFileStream? stream)
    {
        if (stream is null || !site.IsConnected) return;
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(5));
        try { await site.UseAsync(_ => { stream.Dispose(); return 0; }, timeout.Token).ConfigureAwait(false); }
        catch (Exception ex) when (ex is SshException or IOException or OperationCanceledException or ObjectDisposedException) { }
    }

    internal static async Task CleanupRemoteTempFileAsync(SftpSite site, string? tempPath)
    {
        if (tempPath is null || !site.IsConnected) return;
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(5));
        try { await site.UseAsync(c => { c.DeleteFile(tempPath); return 0; }, timeout.Token).ConfigureAwait(false); }
        catch (Exception ex) when (ex is SshException or IOException or OperationCanceledException or ObjectDisposedException) { }
    }

    private static async Task CleanupLocalTempFileAsync(string? tempPath)
    {
        if (tempPath is null) return;
        await Task.Run(() =>
        {
            try { File.Delete(tempPath); }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
        }).ConfigureAwait(false);
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool CreateDirectoryW(string lpPathName, nint lpSecurityAttributes);
}

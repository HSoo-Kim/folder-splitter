using System.Net.Sockets;
using System.Text;
using System.Text.Json;
using QuadExplorer.Search;
using Renci.SshNet;
using Renci.SshNet.Common;

namespace QuadExplorer;

internal sealed record SftpCatalogGaps(int Skipped, bool Limited)
{
    internal static SftpCatalogGaps? Create(int skipped, bool limited) =>
        skipped == 0 && !limited ? null : new(skipped, limited);
}

internal sealed class SftpCatalogScan(string[] roots, Action<List<IndexDirectory>, int> progress) : IDisposable
{
    // Bound untrusted metadata, not the size of files. A directory with millions of
    // entries is split at record boundaries so no single allocation grows with it.
    internal const int MaxEntries = 25_000_000;
    internal const int MaxDirectories = 2_000_000;
    internal const int MaxBytes = 1024 * 1024 * 1024;
    internal const int BlockSize = 1024 * 1024;
    internal const int MaxDepth = 128;
    private static readonly string[] VirtualRoots = ["proc", "sys", "dev", "run"];
    internal static bool IsVirtualRoot(string name) => VirtualRoots.Contains(name);
    private static readonly UTF8Encoding Utf8 = new(false, true);
    private List<IndexDirectory> directories = [];
    private SshCommand? command;
    private Stream? input;
    private BinaryReader? reader;
    private Task? execution;
    private readonly CancellationTokenSource deadline = new();
    private CancellationTokenRegistration cancellation;
    private readonly byte[] buffer = new byte[BlockSize + 16384];
    internal bool Streaming => reader != null;
    internal int Watches { get; private set; }
    internal int Tracked { get; private set; }
    internal int Repairing { get; private set; }
    internal SftpCatalogGaps? Gaps => SftpCatalogGaps.Create(skipped, limited);
    private int total, skipped;
    private long bytes;
    private bool limited;
    private long nextUpdate = Environment.TickCount64 + 500;

    internal async Task<SftpCatalogSnapshot> RunAsync(SftpSite site, CancellationToken token, bool allowExec)
    {
        if (allowExec && !roots.Any(SftpPath.InTrash) && site.CatalogClient is { IsConnected: true } client
            && !TryStream(client, token))
            site.DisableCatalogStream();
        if (!Streaming)
        {
            token.ThrowIfCancellationRequested();
            await WalkSftpAsync(site, token).ConfigureAwait(false);
        }
        // The root itself is also a valid folder-name hit. Never enumerate its siblings.
        foreach (string root in roots)
        {
            if (root == "/" || roots.Any(parent => parent != root && SftpTransfer.IsSameOrDescendantPosix(parent, root))) continue;
            if (!directories.Any(dir => dir.Path == root)) continue;
            var parentPath = SftpPath.Parent(root);
            Add(parentPath, string.Concat(IndexDirectory.FolderMark, SftpPath.Leaf(root), IndexDirectory.Separator), 1);
        }
        var snapshot = new SftpCatalogSnapshot(directories.ToArray(), total, Gaps, DateTime.UtcNow);
        directories = [];
        return snapshot;
    }

    private bool Add(string path, string packed, int count)
    {
        bytes += Utf8.GetByteCount(path) + Utf8.GetByteCount(packed);
        if (directories.Count >= MaxDirectories || count > MaxEntries - total || bytes > MaxBytes)
        {
            limited = true;
            return false;
        }
        directories.Add(new(path, packed, count));
        total += count;
        long now = Environment.TickCount64;
        if (now >= nextUpdate)
        {
            progress(directories, total);
            nextUpdate = now + 1000;
        }
        return true;
    }

    // Only the embedded, fixed program is passed to the shell. Folder names always
    // travel as data on stdin; closing the channel releases the inotify descriptor.
    private static readonly string Command = LoadCommand();

    private static string LoadCommand()
    {
        using var file = typeof(SftpCatalogScan).Assembly.GetManifestResourceStream("QuadExplorer.Remote.catalog.py")!;
        using var script = new StreamReader(file);
        return "/usr/bin/python3 -ISB -c '" + script.ReadToEnd().ReplaceLineEndings("\n").Replace("'", "'\\''") + "'";
    }

    private void Request(object request)
    {
        byte[] json = JsonSerializer.SerializeToUtf8Bytes(request);
        input!.Write(json);
        input.WriteByte((byte)'\n');
        input.Flush();
    }

    private bool TryStream(SshClient client, CancellationToken token)
    {
        try
        {
            cancellation = token.Register(() => _ = deadline.CancelAsync());
            command = client.CreateCommand(Command);
            deadline.CancelAfter(TimeSpan.FromSeconds(5));
            execution = command.ExecuteAsync(deadline.Token);
            input = command.CreateInputStream();
            command.OutputStream.ReadExactlyAsync(buffer.AsMemory(0, 4), deadline.Token).AsTask().GetAwaiter().GetResult();
            if (!buffer.AsSpan(0, 4).SequenceEqual("FSC3"u8)) throw new InvalidDataException("No catalog service.");
            deadline.CancelAfter(TimeSpan.FromMinutes(30));
            Request(new object[] { roots, VirtualRoots, SftpFileOps.TrashName, MaxDepth, MaxDirectories, MaxEntries, MaxBytes, BlockSize });
            reader = new BinaryReader(new BufferedStream(command.OutputStream, 65536), Utf8, leaveOpen: true);
        }
        catch (Exception ex) when (ex is SshException or IOException or SocketException or TimeoutException or InvalidDataException
                                   or InvalidOperationException or OperationCanceledException)
        {
            CloseCommand();
            token.ThrowIfCancellationRequested();
            return false;
        }
        ReadFrames(null, token);
        deadline.CancelAfter(Timeout.InfiniteTimeSpan);
        return true;
    }

    internal Dictionary<string, IndexDirectory[]?> Poll(IReadOnlyCollection<string> urgent, CancellationToken token)
    {
        deadline.CancelAfter(TimeSpan.FromMinutes(2));
        Request(urgent);
        var changes = new Dictionary<string, IndexDirectory[]?>(StringComparer.Ordinal);
        ReadFrames(changes, token);
        deadline.CancelAfter(Timeout.InfiniteTimeSpan);
        return changes;
    }

    private void ReadFrames(Dictionary<string, IndexDirectory[]?>? changes, CancellationToken token)
    {
        var stream = reader!;
        int records = 0, items = 0;
        long received = 0;
        while (true)
        {
            token.ThrowIfCancellationRequested();
            int pathLength = stream.ReadInt32(), length = stream.ReadInt32(), count = stream.ReadInt32();
            if (pathLength == 0 && length >= 0 && count is 0 or 1)
            {
                skipped = length;
                limited = count != 0;
                Watches = stream.ReadInt32();
                Tracked = stream.ReadInt32();
                Repairing = stream.ReadInt32();
                return;
            }
            if (pathLength is < 1 or > 16384 || length is < -1 or > BlockSize + 16384 || count < 0 || count > length / 3
                || ++records > MaxDirectories || (received += pathLength + length) > MaxBytes || (items += count) > MaxEntries)
                throw new InvalidDataException("Invalid server directory record.");
            stream.BaseStream.ReadExactly(buffer.AsSpan(0, pathLength));
            string path = Utf8.GetString(buffer, 0, pathLength);
            if (!ValidPath(path))
                throw new InvalidDataException("Server returned a directory outside the search scope.");
            if (length == -1)
            {
                if (changes == null) throw new InvalidDataException("Unexpected removal during scan.");
                changes[path] = null;
                continue;
            }
            stream.BaseStream.ReadExactly(buffer.AsSpan(0, length));
            string packed = Utf8.GetString(buffer, 0, length);
            if (!SftpCatalogStore.IsValidPacked(packed, count)) throw new InvalidDataException("Invalid server file name.");
            if (changes == null) Add(path, packed, count);
            else
            {
                var block = new IndexDirectory(path, packed, count);
                changes[path] = changes.TryGetValue(path, out var parts) && parts != null ? [..parts, block] : [block];
            }
        }
    }

    private bool ValidPath(string path)
    {
        if (!path.StartsWith('/') || SftpPath.InTrash(path)) return false;
        if (path != "/")
        {
            var tail = path.AsSpan(1);
            foreach (Range range in tail.Split('/'))
            {
                var part = tail[range];
                if (part is "" or "." or "..") return false;
                foreach (char c in part)
                    if (char.IsControl(c)) return false;
            }
        }
        foreach (string root in roots)
            if (root == "/" || path == root || path.Length > root.Length && path[root.Length] == '/' &&
                path.StartsWith(root, StringComparison.Ordinal)) return true;
        return false;
    }

    private void CloseCommand()
    {
        if (command == null) return;
        try
        {
            input?.Dispose();
            if (execution is { IsCompleted: false } task)
                task.WaitAsync(TimeSpan.FromSeconds(1)).GetAwaiter().GetResult();
        }
        catch (Exception ex) when (ex is SshException or IOException or SocketException or TimeoutException
                                   or InvalidOperationException or OperationCanceledException) { }
        finally
        {
            command.Dispose();
            command = null;
            reader = null;
            input = null;
        }
    }

    public void Dispose()
    {
        cancellation.Dispose();
        CloseCommand();
        deadline.Dispose();
    }

    private async Task WalkSftpAsync(SftpSite site, CancellationToken token)
    {
        var pending = new Queue<(string Path, int Depth)>();
        foreach (string root in roots) pending.Enqueue((root, 0));
        var packed = new StringBuilder();
        while (pending.TryDequeue(out var current))
        {
            token.ThrowIfCancellationRequested();
            var (path, depth) = current;
            int count = 0;
            packed.Clear();
            try
            {
                if (SftpPath.InTrash(path)) { skipped++; continue; }
                bool complete = await site.ReadNamesAsync(path, (name, directory) =>
                {
                    if (name is "." or "..") return true;
                    if (!SftpPath.ValidName(name)) { skipped++; return true; }
                    if (directory)
                    {
                        if (name == SftpFileOps.TrashName) return true;
                        string child = SftpPath.Join(path, name);
                        if (!roots.Contains(child) && !(path == "/" && IsVirtualRoot(name)))
                        {
                            if (depth >= MaxDepth || pending.Count >= MaxDirectories - directories.Count) limited = true;
                            else pending.Enqueue((child, depth + 1));
                        }
                    }
                    IndexDirectory.Append(packed, name, directory);
                    count++;
                    if (packed.Length < BlockSize) return true;
                    if (!Add(path, packed.ToString(), count)) return false;
                    packed.Clear();
                    count = 0;
                    return true;
                }, token).ConfigureAwait(false);
                if (!complete || !Add(path, packed.ToString(), count)) break;
            }
            catch (Exception ex) when (site.IsConnected && (ex is UnauthorizedAccessException ||
                ex is SshException and not SshConnectionException and not SshOperationTimeoutException))
            {
                skipped++;
            }
        }
    }
}

using Renci.SshNet;

namespace QuadExplorer;

// Only profile metadata and the host key pin belong in session files, never credentials.
internal sealed record SftpProfile(string Alias, string Host, int Port, string User, string StartPath = ".",
    string KeyFile = "", string Fingerprint = "", bool IndexEnabled = false, string SearchPaths = "")
{
    internal string[] ResolveSearchRoots(string start)
    {
        if (!SftpProfileStore.TryNormalizeSearchPaths(SearchPaths, out string paths))
            throw new InvalidDataException("Invalid search folders.");
        return paths.Length == 0 ? [start] : paths.Split('\n');
    }
}

internal sealed record SftpEntry(string Name, bool IsDirectory, long Size, DateTime ModifiedUtc, bool IsLink);

// Keep exact POSIX names (including spaces, # and %) across saved tabs and search. This is an application
// address, not a URI for System.Uri, Windows Shell, or a process launcher.
internal readonly record struct SftpPath(string Alias, string Path)
{
    public override string ToString() => $"sftp://{Alias}{Path}";
    internal static bool HasScheme(string value) => value.StartsWith("sftp://", StringComparison.OrdinalIgnoreCase);
    internal static bool ValidAlias(string alias) => alias.Length is >= 2 and <= 48 && alias.All(c => char.IsLetterOrDigit(c) || c is '.' or '-' or '_') && alias is not "..";
    internal static bool TryParse(string value, out SftpPath location)
    {
        location = default;
        if (!HasScheme(value)) return false;
        int slash = value.IndexOf('/', 7);
        string alias = slash < 0 ? value[7..] : value[7..slash];
        if (!ValidAlias(alias) || value.Any(char.IsControl)) return false;
        location = new(alias, slash < 0 ? "/" : Normalize(value[slash..]));
        return true;
    }
    internal static string Normalize(string path)
    {
        if (!path.StartsWith('/')) throw new ArgumentException("Expected an absolute server path.", nameof(path));
        var segments = new List<string>();
        foreach (string part in path.Split('/', StringSplitOptions.RemoveEmptyEntries))
            if (part == "..") { if (segments.Count > 0) segments.RemoveAt(segments.Count - 1); }
            else if (part != ".") segments.Add(part);
        return "/" + string.Join('/', segments);
    }
    internal static bool ValidName(string name) => name.Length != 0 && name is not "." and not ".." && !name.Contains('/') && !name.Any(char.IsControl);
    internal static bool InTrash(string path) => path.EndsWith("/" + SftpFileOps.TrashName, StringComparison.Ordinal) ||
        path.Contains("/" + SftpFileOps.TrashName + "/", StringComparison.Ordinal);
    internal static string Join(string parent, string name) => ValidName(name) ? parent.TrimEnd('/') + "/" + name : throw new IOException("Invalid server file name.");
    internal static string Parent(string path) => path.LastIndexOf('/') is > 0 and var i ? path[..i] : "/";
    internal static string Leaf(string path) => path[(path.LastIndexOf('/') + 1)..];
}

// The optional second, host-pinned connection can run independent SSH channels
// without occupying the SFTP gate during a metadata scan.
internal sealed class SftpSite(SftpProfile profile, SftpClient client, string root, SshClient? commands) : IDisposable
{
    private bool hashUnavailable;
    private readonly SemaphoreSlim gate = new(1, 1);
    private readonly CancellationTokenSource lifetime = new();
    internal SftpProfile Profile { get; private set; } = profile;
    internal string Root { get; } = root;
    internal string[] SearchRoots { get; private set; } = profile.ResolveSearchRoots(root);
    // Replacing a scan can move it to another worker. Remember an unsupported
    // catalog protocol for this connection only, independently of server hashing.
    private volatile bool catalogUnavailable;
    internal SshClient? CatalogClient => catalogUnavailable ? null : commands;
    internal void DisableCatalogStream() => catalogUnavailable = true;

    internal void SetSearchScope(SftpProfile updated)
    {
        SearchRoots = updated.ResolveSearchRoots(Root);
        Profile = updated;
    }

    internal bool Searches(string path) => Profile.IndexEnabled &&
        SearchRoots.Any(folder => SftpTransfer.IsSameOrDescendantPosix(folder, path));
    internal bool IsConnected => !lifetime.IsCancellationRequested && client.IsConnected;
    internal CancellationToken Lifetime => lifetime.Token;
    internal bool TransportLost { get; private set; }
    internal CancellationTokenSource? PendingChange { get; set; }
    private readonly List<(string Directory, string Batch)> deletions = [];
    internal string? LastDeletion(string directory) => deletions.FindLast(item => item.Directory == directory).Batch;
    internal void RememberDeletion(string directory, string batch)
    {
        if (deletions.Count == 100) deletions.RemoveAt(0);
        deletions.Add((directory, batch));
    }
    internal void ForgetDeletion(string directory, string batch) => deletions.Remove((directory, batch));

    // SSH.NET reports transport errors on its reader thread. Only the UI thread owns the workspace.
    internal void WatchConnection(Action disconnected)
    {
        var context = SynchronizationContext.Current;
        if (context == null) return;
        // ErrorOccurred is a session-level failure, not a failed SFTP request. The reader
        // raises it before SSH.NET has finished updating its IsConnected flag.
        client.ErrorOccurred += (_, _) =>
        {
            if (!lifetime.IsCancellationRequested)
                context.Post(_ =>
                {
                    if (lifetime.IsCancellationRequested) return;
                    TransportLost = true;
                    disconnected();
                }, null);
        };
    }
    internal async Task<T> UseAsync<T>(Func<SftpClient, T> work, CancellationToken cancellationToken)
    {
        using var linked = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken, Lifetime);
        await gate.WaitAsync(linked.Token).ConfigureAwait(false);
        try { return await Task.Run(() => work(client), linked.Token).ConfigureAwait(false); }
        finally { gate.Release(); }
    }
    // Called only inside UseAsync. Once exec is unavailable, use SFTP until reconnect.
    internal string? TryServerHash(string path, CancellationToken token)
    {
        if (hashUnavailable || commands == null) return null;
        string? digest = SftpServerHash.TryCompute(commands, path, token);
        hashUnavailable = digest == null;
        return digest;
    }

    // The server's directory handle survives other requests. Yield between
    // batches so a long background listing cannot monopolize foreground navigation.
    internal async Task<bool> ReadNamesAsync(string path, Func<string, bool, bool> visit, CancellationToken token)
    {
        await gate.WaitAsync(token).ConfigureAwait(false);
        try
        {
            int batch = 0;
            await foreach (var item in client.ListDirectoryAsync(path, token).ConfigureAwait(false))
            {
                if (!visit(item.Name, item.IsDirectory && !item.IsSymbolicLink)) return false;
                if (++batch < 256) continue;
                batch = 0;
                gate.Release();
                // Reacquire before disposing the enumerator or releasing in finally.
                await gate.WaitAsync(CancellationToken.None).ConfigureAwait(false);
                token.ThrowIfCancellationRequested();
            }
            return true;
        }
        finally { gate.Release(); }
    }

    internal Task<IReadOnlyList<SftpEntry>> ListAsync(string path, CancellationToken cancellationToken) =>
        UseAsync<IReadOnlyList<SftpEntry>>(c =>
        {
            var items = new List<SftpEntry>();
            foreach (var file in c.ListDirectory(path))
            {
                cancellationToken.ThrowIfCancellationRequested();
                if (SftpPath.ValidName(file.Name)) items.Add(new(file.Name, file.IsDirectory, file.Length, file.LastWriteTimeUtc, file.IsSymbolicLink));
            }
            return items;
        }, cancellationToken);
    public void Dispose()
    {
        if (lifetime.IsCancellationRequested) return;
        lifetime.Cancel();
        _ = Task.Run(() =>
        {
            try { client.Dispose(); }
            finally { commands?.Dispose(); }
        });
    }
}

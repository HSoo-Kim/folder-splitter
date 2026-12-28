using QuadExplorer.Search;
using Renci.SshNet.Common;
using System.Net.Sockets;
using System.Text.Json;

namespace QuadExplorer;

// Shared by all windows of a session. Restoring a tab or running a query never initiates a connection.
internal sealed class SftpWorkspace : IPathSearchBackend
{
    private readonly string sessionPath;
    private readonly IPathSearchBackend? local;
    private readonly Dictionary<string, SftpSite> sites = new(StringComparer.OrdinalIgnoreCase);
    private readonly HashSet<string> connecting = new(StringComparer.OrdinalIgnoreCase);
    private readonly HashSet<string> interrupted = new(StringComparer.OrdinalIgnoreCase);
    private readonly CancellationTokenSource shutdown = new();
    private volatile string[] indexed = [];
    internal SftpCatalog Catalog { get; }
    internal SftpCredentials Credentials { get; }
    internal Dictionary<SftpPath, SftpSyncWindow> Editors { get; } = [];
    internal Action<string, SftpAppKind> OpenLocalEditor { get; set; } = SftpEditApp.Open;
    private volatile bool showDotfiles;
    internal bool ShowDotfiles
    {
        get => showDotfiles;
        set
        {
            if (showDotfiles == value) return;
            showDotfiles = value;
            OnIndexChanged(this, EventArgs.Empty);
        }
    }
    private ServerSelection? selection;
    internal ServerSelection? ClipboardSelection
    {
        get => selection is { Current: true } ? selection : null;
        set => selection = value;
    }
    internal IReadOnlyList<SftpProfile> Profiles { get; private set; } = [];
    internal string? ProfileError { get; }
    internal event Action<string>? SiteChanged;
    public event EventHandler? IndexChanged;
    public bool IsAvailable => local is { IsAvailable: true } || indexed.Length != 0;
    public bool IsReady => local is { IsAvailable: true, IsReady: true } || indexed.Length != 0;

    internal SftpWorkspace(string sessionPath, IPathSearchBackend? local)
    {
        this.sessionPath = sessionPath;
        this.local = local;
        Catalog = new(sessionPath);
        Credentials = new(sessionPath);
        Catalog.Changed += _ => OnIndexChanged(this, EventArgs.Empty);
        if (local != null) local.IndexChanged += OnIndexChanged;
        try { Profiles = SftpProfileStore.Load(sessionPath); }
        catch (Exception ex) when (StorageError(ex)) { ProfileError = ex.Message; }
    }

    private void OnIndexChanged(object? sender, EventArgs e) => IndexChanged?.Invoke(this, e);
    private static bool StorageError(Exception ex) => ex is IOException or InvalidDataException or UnauthorizedAccessException or JsonException;
    internal SftpProfile? Find(string alias) => Profiles.FirstOrDefault(p => p.Alias.Equals(alias, StringComparison.OrdinalIgnoreCase));
    internal SftpSite? Connected(string alias) => sites.TryGetValue(alias, out var site) && site.IsConnected ? site : null;
    internal bool Connecting(string alias) => connecting.Contains(alias);
    internal bool Interrupted(string alias) => interrupted.Contains(alias);

    internal bool Save(IWin32Window owner, UiText text, SftpProfile profile, bool remove = false)
    {
        if (ProfileError != null) return false;
        var next = Profiles.Where(p => !p.Alias.Equals(profile.Alias, StringComparison.OrdinalIgnoreCase)).ToList();
        if (!remove) next.Add(profile);
        next.Sort((a, b) => StringComparer.OrdinalIgnoreCase.Compare(a.Alias, b.Alias));
        var previous = Find(profile.Alias);
        bool clear = previous is { Fingerprint.Length: > 0 } && (remove || !Credentials.SameLogin(previous, profile));
        try
        {
            SftpProfileStore.Save(sessionPath, next, clear ? () =>
            {
                if (!Credentials.TryDelete(previous!))
                    throw new IOException(text.T("Could not remove the saved sign-in from Windows Credential Manager."));
            } : null);
        }
        catch (Exception ex) when (StorageError(ex))
        {
            MessageBox.Show(owner, ex.Message, text.T("SFTP servers"), MessageBoxButtons.OK, MessageBoxIcon.Error);
            return false;
        }
        Profiles = next;
        return true;
    }

    internal async Task<SftpSite?> ConnectAsync(Control owner, UiText text, SftpProfile profile, SftpProfile? replacing = null)
    {
        string alias = profile.Alias;
        if (replacing == null && Connected(alias) is { } existing) return existing;
        if (!connecting.Add(alias)) return null;
        SftpSite? opened = null;
        bool editRequested = false;
        try
        {
            if (replacing == null && sites.ContainsKey(alias)) Disconnect(alias);
            SiteChanged?.Invoke(alias);
            if (Find(alias) != (replacing ?? profile)) return null;
            string? pending = null;
            opened = await SftpConnector.ConnectAsync(owner, text, profile, shutdown.Token, () => editRequested = true,
                replacing == null ? Credentials : null, secret => pending = secret);
            // Rotation uses a separately supplied pin. Do not replace the old profile, connection
            // or index until both host verification and authentication have succeeded.
            if (opened is null || owner.IsDisposed || shutdown.IsCancellationRequested || Find(alias) != (replacing ?? profile)) return null;
            if ((replacing != null || opened.Profile != profile) && !Save(owner, text, opened.Profile)) return null;
            bool saveFailed = pending != null && !Credentials.TrySave(opened.Profile, pending);
            pending = null;
            if (replacing != null) Disconnect(alias, forget: true);
            Register(opened);
            opened = null;
            if (saveFailed)
                MessageBox.Show(owner, text.T("Connected, but Windows Credential Manager could not save your sign-in."),
                    text.T("SFTP servers"), MessageBoxButtons.OK, MessageBoxIcon.Warning);
            return Connected(alias);
        }
        catch (OperationCanceledException) { return null; }
        catch (Exception ex) when (ex is SshException or SocketException or TimeoutException or ArgumentException or InvalidOperationException
            or System.Security.Cryptography.CryptographicException or NotSupportedException || StorageError(ex))
        {
            if (!owner.IsDisposed && !shutdown.IsCancellationRequested)
                MessageBox.Show(owner, text.T("Could not connect to {0}.\n{1}", alias, ex.Message), text.T("SFTP servers"), MessageBoxButtons.OK, MessageBoxIcon.Error);
            return null;
        }
        finally
        {
            opened?.Dispose();
            bool connectingWasActive = connecting.Remove(alias);
            if (!shutdown.IsCancellationRequested && connectingWasActive) SiteChanged?.Invoke(alias);
            // Only the saved profile enters the editor, never the unverified server key.
            if (editRequested && !shutdown.IsCancellationRequested && !owner.IsDisposed &&
                owner.FindForm() is MainForm form && Find(alias) is { } saved) form.EditServerSettings(saved);
        }
    }

    internal void Register(SftpSite site)
    {
        sites.Add(site.Profile.Alias, site);
        interrupted.Remove(site.Profile.Alias);
        site.WatchConnection(() => Disconnect(site.Profile.Alias));
        if (site.Profile.IndexEnabled) Catalog.Start(site);
        UpdateSources();
        connecting.Remove(site.Profile.Alias);
        SiteChanged?.Invoke(site.Profile.Alias);
    }

    internal void ChangeSearch(SftpSite site, SftpProfile updated)
    {
        // The authenticated connection and any open editors outlive scope changes.
        site.SetSearchScope(updated);
        if (updated.IndexEnabled) Catalog.Start(site);
        else Catalog.Stop(updated.Alias, forget: true);
        UpdateSources();
        SiteChanged?.Invoke(updated.Alias);
    }

    internal void IncludeFolder(IWin32Window owner, UiText text, SftpSite site, string path)
    {
        if (Connected(site.Profile.Alias) != site || site.Searches(path) || SftpPath.InTrash(path)) return;
        var existing = site.Profile.IndexEnabled ? site.SearchRoots.Where(p => !SftpTransfer.IsSameOrDescendantPosix(path, p)) : [];
        if (!SftpProfileStore.TryNormalizeSearchPaths(string.Join('\n', existing.Prepend(path)), out string paths))
        {
            MessageBox.Show(owner, text.T("Check search folders in server settings (Ctrl+K)."),
                text.T("SFTP servers"), MessageBoxButtons.OK, MessageBoxIcon.Warning);
            return;
        }
        var updated = site.Profile with { IndexEnabled = true, SearchPaths = paths };
        if (Save(owner, text, updated)) ChangeSearch(site, updated);
    }

    internal void Disconnect(string alias, bool forget = false)
    {
        Catalog.Stop(alias, forget);
        if (sites.Remove(alias, out var site) && site.TransportLost && !forget) interrupted.Add(alias);
        else interrupted.Remove(alias);
        if (selection?.Site == site) selection = null;
        site?.Dispose();
        UpdateSources();
        SiteChanged?.Invoke(alias);
    }

    private void UpdateSources()
    {
        indexed = sites.Values.Where(site => site.Profile.IndexEnabled).Select(site => site.Profile.Alias).ToArray();
        OnIndexChanged(this, EventArgs.Empty);
    }

    internal static bool Scoped(string value, out string alias, out string term)
    {
        int split = value.IndexOf(':');
        if (split >= 2 && SftpPath.ValidAlias(value[..split]) && !SftpPath.HasScheme(value) && !value.StartsWith("shell:", StringComparison.OrdinalIgnoreCase))
        {
            alias = value[..split];
            term = value[(split + 1)..].Trim();
            return true;
        }
        alias = term = "";
        return false;
    }

    public async Task<IReadOnlyList<SearchHit>> QueryAsync(string text, IReadOnlyList<string> priorityRoots, int limit, CancellationToken cancellationToken)
    {
        if (Scoped(text, out var alias, out var term))
            return term.Length > 0 && indexed.Contains(alias, StringComparer.OrdinalIgnoreCase) ? Catalog.Query(term, alias, limit, showDotfiles, cancellationToken) : [];
        var disk = local is { IsAvailable: true, IsReady: true } ? local.QueryAsync(text, priorityRoots, limit, cancellationToken) : null;
        var remote = indexed.Length == 0 ? [] : Catalog.Query(text, null, limit, showDotfiles, cancellationToken);
        if (disk is null) return remote;
        var localHits = await disk.ConfigureAwait(false);
        if (remote.Count == 0) return localHits;
        // Preserve each backend's ranking. Neither source should crowd the other off the first page.
        var combined = new List<SearchHit>(Math.Min(limit, remote.Count + localHits.Count));
        for (int i = 0; combined.Count < limit && (i < localHits.Count || i < remote.Count); i++)
        {
            if (i < localHits.Count) combined.Add(localHits[i]);
            if (combined.Count < limit && i < remote.Count) combined.Add(remote[i]);
        }
        return combined;
    }

    public void Dispose()
    {
        shutdown.Cancel();
        if (local != null) local.IndexChanged -= OnIndexChanged;
        local?.Dispose();
        Catalog.Dispose();
        foreach (var site in sites.Values) site.Dispose();
        sites.Clear();
        shutdown.Dispose();
    }
}

namespace QuadExplorer;

public sealed partial class MainForm
{
    private readonly Panel serverPanel = new() { Dock = DockStyle.Top, AccessibleName = "Servers" };
    private readonly ContextMenuStrip serverMenu = new();
    private readonly Theme.ServerIcons serverMarks = new();
    private SftpWorkspace Servers => application.Search;

    private void InitializeServers()
    {
        sidebar.Controls.Add(serverPanel);
        Servers.SiteChanged += ServerListChanged;
        languageBindings.Add(RefreshServers);
        serverPanel.DpiChangedAfterParent += (_, _) => RefreshServers();
        RefreshServers();
    }

    private void ServerListChanged(string alias) => RefreshServers();

    private void RefreshServers()
    {
        if (IsDisposed || Disposing) return;
        serverPanel.SuspendLayout();
        foreach (Control button in serverPanel.Controls.Cast<Control>().ToArray())
        {
            tips.SetToolTip(button, null);
            button.Dispose();
        }
        int row = Math.Max(Font.Height + 10, (int)Math.Round(30 * DeviceDpi / 96d));
        Button Add(string title, Action click)
        {
            var entry = Theme.Button(title, title, click, quiet: true);
            entry.Dock = DockStyle.Top;
            entry.Height = row;
            entry.AutoEllipsis = true;
            entry.BackColor = Theme.Sidebar;
            entry.TextAlign = ContentAlignment.MiddleLeft;
            entry.Padding = new Padding(7, 0, 0, 0);
            serverPanel.Controls.Add(entry);
            return entry;
        }
        // Keep space for favorites and the local tree. The header menu always lists every profile.
        foreach (var profile in Servers.Profiles.Take(2).Reverse())
        {
            string state = ConnectionLabel(profile.Alias);
            var entry = Add(profile.Alias + "   " + state, () => _ = OpenServerAsync(Active, profile));
            entry.ForeColor = Servers.Interrupted(profile.Alias) ? Theme.ErrorText : Servers.Connected(profile.Alias) != null ? Theme.Text : Theme.Muted;
            entry.AccessibleName = $"{text.T("Server")} {profile.Alias} {state}";
            entry.Image = serverMarks[profile.Alias];
            entry.ImageAlign = ContentAlignment.MiddleLeft;
            entry.TextImageRelation = TextImageRelation.ImageBeforeText;
            entry.Enabled = !Servers.Connecting(profile.Alias);
            tips.SetToolTip(entry, $"{profile.Alias}  ·  {profile.User}@{profile.Host}:{profile.Port}\n{state}");
            entry.MouseUp += (_, e) => { if (e.Button == MouseButtons.Right) ShowServers(Active, profile); };
        }
        bool empty = Servers.Profiles.Count == 0;
        int rows = serverPanel.Controls.Count + 1;
        var header = Add(text.T(empty ? "+  Connect to server..." : "Servers   ···"), () => ShowServers(Active));
        header.AccessibleName = text.T("SFTP servers");
        header.ForeColor = empty ? Theme.Accent : Theme.Muted;
        tips.SetToolTip(header, text.T("SFTP servers") + " (Ctrl+K)");
        if (!empty && Servers.ProfileError == null)
        {
            var actions = new Panel { Dock = DockStyle.Top, Height = row };
            var add = Add("+  " + text.T("Add server..."), () => EditServer(Active, null));
            add.Dock = DockStyle.Right;
            add.Width = Math.Min(TextRenderer.MeasureText(add.Text, add.Font).Width + 20, row * 4);
            add.ForeColor = Theme.Accent;
            header.Dock = DockStyle.Fill;
            actions.Controls.Add(header);
            actions.Controls.Add(add);
            serverPanel.Controls.Add(actions);
        }
        serverPanel.Height = rows * row;
        serverPanel.ResumeLayout();
        if (ready) UpdateSidebarContent();
    }

    private string ConnectionLabel(string alias) => text.T(Servers.Connecting(alias) ? "Connecting..." : Servers.Connected(alias) != null ? "Connected" :
        Servers.Interrupted(alias) ? "Connection expired" : "Not connected");

    private void ShowServers(ExplorerPane pane, SftpProfile? single = null)
    {
        ActivatePane(pane.PaneNumber - 1);
        if (Servers.ProfileError is { } problem)
        {
            MessageBox.Show(this, problem, text.T("SFTP servers"), MessageBoxButtons.OK, MessageBoxIcon.Error);
            return;
        }
        if (Servers.Profiles.Count == 0) { EditServer(pane, null); return; }
        foreach (var old in serverMenu.Items.Cast<ToolStripItem>().ToArray()) old.Dispose();
        foreach (var profile in Servers.Profiles)
        {
            if (single != null && profile.Alias != single.Alias) continue;
            var site = Servers.Connected(profile.Alias);
            var item = new ToolStripMenuItem($"{profile.Alias}   ·   {ConnectionLabel(profile.Alias)}", serverMarks[profile.Alias])
            { Enabled = !Servers.Connecting(profile.Alias), ToolTipText = $"{profile.User}@{profile.Host}:{profile.Port}" };
            serverMenu.Items.Add(item);
            var actions = item.DropDownItems;
            actions.Add(text.T(site == null ? "Connect in new tab" : "Open in new tab"), null, async (_, _) => await OpenServerAsync(pane, profile));
            if (site != null)
            {
                if (profile.IndexEnabled)
                {
                    actions.Add(text.T("Search on {0}", profile.Alias), null, (_, _) => pane.SearchServer(profile.Alias));
                    actions.Add(text.T("Refresh search index"), null, (_, _) => Servers.Catalog.Refresh(site));
                }
                if (pane.ActiveRemote is { CanTransfer: true, InTrash: false } browser && browser.Connection == site)
                    pane.AddSearchFolderAction(actions, browser);
                actions.Add(text.T("Disconnect server"), null, (_, _) => Servers.Disconnect(profile.Alias));
            }
            actions.Add(new ToolStripSeparator());
            actions.Add(text.T("Edit server..."), null, (_, _) => EditServer(pane, profile));
            actions.Add(text.T("Remove server..."), null, (_, _) =>
            {
                if (MessageBox.Show(this, text.T("Remove {0}, its saved sign-in and its local search index? Server files will not change.", profile.Alias),
                    text.T("Remove server..."), MessageBoxButtons.YesNo, MessageBoxIcon.Question, MessageBoxDefaultButton.Button2) != DialogResult.Yes) return;
                if (Servers.Save(this, text, profile, remove: true)) Servers.Disconnect(profile.Alias, forget: true);
            });
        }
        serverMenu.Items.Add(new ToolStripSeparator());
        serverMenu.Items.Add(text.T("Add server..."), null, (_, _) => EditServer(pane, null));
        Theme.Apply(serverMenu);
        if (serverPanel.Visible) serverMenu.Show(serverPanel, new Point(serverPanel.Width, 0));
        else serverMenu.Show(pane, new Point(8, 36));
    }

    internal void EditServerSettings(SftpProfile profile) => EditServer(Active, profile);

    private void EditServer(ExplorerPane pane, SftpProfile? current)
    {
        if (SftpProfileDialog.Edit(this, text, current, Servers) is not { } edited || current == edited) return;
        if (current != null && edited.Fingerprint.Length > 0 && edited.Fingerprint != current.Fingerprint)
        {
            _ = Servers.ConnectAsync(this, text, edited, current);
            return;
        }
        if (!Servers.Save(this, text, edited)) return;
        if (current != null && Servers.Connected(current.Alias) is { } site &&
            current with { IndexEnabled = edited.IndexEnabled, SearchPaths = edited.SearchPaths } == edited)
        {
            Servers.ChangeSearch(site, edited);
            return;
        }
        if (current != null) Servers.Disconnect(current.Alias, forget: true);
        RefreshServers();
        if (current == null) _ = OpenServerAsync(pane, edited);
    }

    private async Task OpenServerAsync(ExplorerPane pane, SftpProfile profile)
    {
        if (pane.TabCount >= 32) { pane.SetLocalizedStatus("Maximum 32 tabs per pane. Close a tab first."); return; }
        var site = await Servers.ConnectAsync(this, text, profile);
        if (site == null || pane.IsDisposed) return;
        pane.AddTab(new SftpPath(profile.Alias, site.Root).ToString());
    }

    private void BindServers(ExplorerPane pane)
    {
        pane.StateChanged += (_, _) => UpdateServerTargets();
        pane.ServersRequested += sender => ShowServers(sender);
        pane.UploadRequested += Upload;
        pane.DownloadRequested += Download;
        pane.ServerDragRequested += DragFromServer;
        pane.ServerActionRequested += ServerActionRequested;
        pane.ServerEditRequested += OpenServerFile;
        pane.LocalDropRequested += (browser, paths) =>
        {
            if (browser.Connection is not { IsConnected: true } site) return;
            string path = browser.LocationPath.Path;
            BeginInvoke(() => { if (!IsDisposed && site.IsConnected) CopyToServer(null, paths, site, path, pane.PaneNumber); });
        };
    }

    // A click on an inactive pane makes the current active pane its previous pane.
    // Show that same destination before the click, even with three or four panes.
    private void UpdateServerTargets()
    {
        if (!ready || rebuilding || IsDisposed || Disposing) return;
        bool comparing = false;
        foreach (int id in visiblePanes)
            if (panes[id].ActiveRemote != null) { comparing = true; break; }
        foreach (int id in visiblePanes)
        {
            if (panes[id].ActiveRemote is not { } browser)
            {
                panes[id].ActiveView?.SetServerComparison(comparing);
                continue;
            }
            var target = id == activePane ? OtherPane() : Active;
            if (target == null || target.ActiveRemote is { CanTransfer: false } or { InTrash: true }
                || target.ActiveRemote?.LocationPath == browser.LocationPath)
                panes[id].SetCopyTarget(0, null, "");
            else
                panes[id].SetCopyTarget(target.PaneNumber, target.ActiveRemote?.LocationPath.Alias, target.CurrentPath);
        }
    }

    private void Upload(ExplorerPane pane, bool folder)
    {
        if (pane.ActiveRemote is not { CanTransfer: true, InTrash: false, Connection: { } site } browser) return;
        string directory = browser.LocationPath.Path;
        if (folder)
        {
            using var picker = new FolderBrowserDialog { Description = text.T("Upload a folder..."), UseDescriptionForTitle = true };
            if (picker.ShowDialog(this) == DialogResult.OK) CopyToServer(null, [picker.SelectedPath], site, directory, pane.PaneNumber);
        }
        else
        {
            using var picker = new OpenFileDialog { Title = text.T("Upload files..."), Multiselect = true, RestoreDirectory = true, DereferenceLinks = false };
            if (picker.ShowDialog(this) == DialogResult.OK) CopyToServer(null, picker.FileNames, site, directory, pane.PaneNumber);
        }
    }

    private void Download(ExplorerPane pane)
    {
        if (pane.ActiveRemote is not { Connection: { IsConnected: true } site } browser) return;
        var items = browser.SelectedPaths;
        if (items.Count == 0) { pane.SetLocalizedStatus("Select files or folders first."); return; }
        using var picker = new FolderBrowserDialog { Description = text.T("Download to a local folder..."), UseDescriptionForTitle = true };
        if (OtherPane()?.ActiveView is { } local && Directory.Exists(local.LocationPath)) picker.InitialDirectory = local.LocationPath;
        if (picker.ShowDialog(this) == DialogResult.OK) CopyToServer(site, items, null, picker.SelectedPath, size: browser.SelectedBytes());
    }

    private void CopyBetweenLocations(ExplorerPane source, ExplorerPane? target, bool move)
    {
        if (move)
        {
            if (source.ActiveRemote is { CanTransfer: true, InTrash: false, Connection: { } site } remote &&
                target?.ActiveRemote is { CanTransfer: true, InTrash: false } receiver && receiver.Connection == site)
                MoveSelection(target, new(site, remote.LocationPath.Path, remote.SelectedEntries(), true));
            else source.SetLocalizedStatus("Cut and paste only within one server. Use Copy for other destinations.");
            return;
        }
        if (target == null && source.ActiveRemote != null) { Download(source); return; }
        if (target == null || !Destination(target, out var destination, out var directory))
        { source.SetLocalizedStatus("Open a folder in another pane first."); return; }
        IReadOnlyList<string> paths;
        SftpSite? from = null;
        if (source.ActiveRemote is { } browser)
        {
            from = browser.Connection;
            if (from?.IsConnected != true) { source.SetLocalizedStatus("Connect to {0} first.", browser.LocationPath.Alias); return; }
            paths = browser.SelectedPaths;
        }
        else if (source.ActiveView is { } local)
        {
            var (selected, count) = local.SelectedPaths();
            if (count != selected.Count) { source.SetLocalizedStatus("Items without a file path cannot be copied or moved."); return; }
            paths = selected;
        }
        else return;
        if (paths.Count == 0) { source.SetLocalizedStatus("Select files or folders first."); return; }
        CopyToServer(from, paths, destination, directory, target.PaneNumber, source.ActiveRemote?.SelectedBytes());
    }

    private static bool Destination(ExplorerPane pane, out SftpSite? site, out string directory)
    {
        site = pane.ActiveRemote?.Connection;
        directory = pane.ActiveRemote?.LocationPath.Path ?? pane.CurrentPath;
        return pane.ActiveRemote is { } browser ? browser.CanTransfer && !browser.InTrash : !ShellViewHost.IsRecent(directory) && Directory.Exists(directory);
    }

    private void DragFromServer(SftpBrowser source, IReadOnlyList<string> paths)
    {
        if (source.Connection is not { IsConnected: true } site || paths.Count == 0) return;
        var overlays = new List<Control>();
        Action? copy = null;
        try
        {
            foreach (var window in application.Windows)
            foreach (int id in window.visiblePanes)
            {
                var target = window.panes[id];
                if (!target.Visible || target.ActiveRemote == source || !Destination(target, out var to, out var path)
                    || (to == site && path == source.LocationPath.Path)) continue;
                string label = to == null ? text.T("Download to local") : text.T("Copy to {0}", to.Profile.Alias);
                overlays.Add(target.AddDownloadTarget(label + "\n" + path, () => copy = () => CopyToServer(site, paths, to, path, target.PaneNumber)));
            }
            if (overlays.Count == 0) return;
            var data = new DataObject();
            data.SetData("FolderSplitter.ServerSelection", false, new MemoryStream([1]));
            source.DoDragDrop(data, DragDropEffects.Copy);
        }
        finally { foreach (var overlay in overlays) overlay.Dispose(); }
        copy?.Invoke();
    }

    private void CopyToServer(SftpSite? from, IReadOnlyList<string> paths, SftpSite? to, string directory, int? targetPane = null, long? size = null)
    {
        if (from == null && to == null) return;
        bool done = FileOperations.RunTransfer(() => SftpTransferDialog.Run(this, text, from, paths, to, directory, targetPane, size));
        // A cancelled batch can still contain completed files.
        foreach (var window in application.Windows)
        foreach (var pane in window.panes)
        {
            if (to != null)
                foreach (var tab in pane.Tabs)
                    if (tab.Remote is { } browser && browser.Connection == to && browser.LocationPath.Path == directory) browser.Reload();
            if (to == null && pane.ActiveView is { } host && host.LocationPath.Equals(directory, StringComparison.OrdinalIgnoreCase)) host.RefreshFolder();
        }
        if (to?.IsConnected == true) Servers.Catalog.CheckFolder(to, directory, changed: true);
        if (done) Active.ReportTransfer(to == null ? "Downloaded from {0}" : from == null ? "Uploaded to {0}" : "Copied to {0}",
            (to ?? from)!.Profile.Alias);
        FileOperationFinished?.Invoke(done, null);
    }
}

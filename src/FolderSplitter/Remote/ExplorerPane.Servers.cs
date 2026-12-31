namespace QuadExplorer;

public sealed partial class ExplorerPane
{
    private readonly Label sourceLabel = new()
    {
        AutoSize = true, Anchor = AnchorStyles.Left, TextAlign = ContentAlignment.MiddleCenter,
        Padding = new Padding(4, 2, 4, 2), Margin = new Padding(2, 0, 1, 0), UseMnemonic = false
    };
    private readonly ToolStripSplitButton upload = new() { AccessibleName = "Upload", Available = false, AutoToolTip = false };
    private readonly ToolStripSplitButton download = new() { Name = "ServerCopy", Available = false, AutoToolTip = false };
    private readonly ToolStripButton findHere = new("\uE721") { Available = false, Font = new Font(Theme.IconFont, 10), Alignment = ToolStripItemAlignment.Right };
    private (int Pane, string? Alias, string Path) copyTarget = (0, null, "");
    private readonly Theme.ServerIcons serverIcons = new();
    private SftpWorkspace? Servers => search as SftpWorkspace;
    internal SftpBrowser? ActiveRemote => ActiveTab?.Remote;
    internal event Action<ExplorerPane>? ServersRequested;
    internal event Action<ExplorerPane, bool>? UploadRequested;
    internal event Action<ExplorerPane>? DownloadRequested;
    internal event Action<ExplorerPane, SftpEntry>? ServerEditRequested;
    internal event Action<SftpBrowser, IReadOnlyList<string>>? ServerDragRequested;
    internal event Action<SftpBrowser, string[]>? LocalDropRequested;

    private static bool SameServer(SftpBrowser browser, string alias) => browser.LocationPath.Alias.Equals(alias, StringComparison.OrdinalIgnoreCase);
    private string ServerTitle(SftpBrowser browser)
    {
        var location = browser.LocationPath;
        string name = SftpPath.Leaf(location.Path);
        return location.Alias + " / " + (browser.InTrash ? text.T("Server trash") + (browser.AtTrashRoot ? "" : " / " + SftpFileOps.BatchLabel(name)) : name);
    }

    private void FitNavigation(int width)
    {
        choose.Visible = ActiveRemote == null && width >= 340;
        refresh.Visible = width >= 285;
        forward.Visible = width >= 310;
    }

    private void RefreshSource()
    {
        bool remote = ActiveRemote != null;
        sourceLabel.Visible = remote || (ActiveView != null && Servers?.Profiles.Count > 0);
        sourceLabel.Text = ActiveRemote is { } server
            ? text.T("Server · {0}", server.LocationPath.Alias.Length <= 10 ? server.LocationPath.Alias : server.LocationPath.Alias[..8] + "…")
            : text.T("Local");
        sourceLabel.ForeColor = remote ? Theme.Accent : Theme.Muted;
        sourceLabel.BackColor = remote ? Theme.Selected : Theme.Canvas;
        sourceLabel.AccessibleName = sourceLabel.Text;
        tips.SetToolTip(sourceLabel, ActiveRemote?.DisplayPath ?? text.T("Local"));
        refresh.Enabled = ActiveView != null || remote;
        if (choose.Parent is { } navigation) FitNavigation(navigation.ClientSize.Width * 96 / navigation.DeviceDpi);
    }

    private List<(string, string)> ServerSegments(SftpPath location)
    {
        string current = new SftpPath(location.Alias, "/").ToString();
        List<(string, string)> result = [("/", current)];
        string full = location.ToString();
        bool inVault = false;
        foreach (var name in location.Path.Split('/', StringSplitOptions.RemoveEmptyEntries))
        {
            current = SftpPath.Join(current, name);
            string label = inVault ? SftpFileOps.BatchLabel(name) : name;
            inVault = name == SftpFileOps.TrashName;
            if (inVault) label = text.T("Server trash");
            result.Add((label.Replace("&", "&&") + (full == current ? "" : " ›"), current));
        }
        return result;
    }

    private void AttachServer(FolderTab tab, SftpPath location)
    {
        var browser = new SftpBrowser(text, location) { Dock = DockStyle.Fill, Visible = false };
        tab.Remote = browser;
        browser.SetDotfiles(Servers?.ShowDotfiles == true);
        browser.EditRequested += entry =>
        {
            if (browser == ActiveRemote) ServerEditRequested?.Invoke(this, entry);
        };
        browser.SetDetailsAppearance(showVerticalSeparators, comfortableRows);
        tab.Button.Image = serverIcons[location.Alias];
        tab.Button.Title = ServerTitle(browser);
        browser.Activated += () => { if (browser == ActiveRemote) Activated?.Invoke(this, EventArgs.Empty); };
        browser.SelectionChanged += () =>
        {
            if (browser != ActiveRemote) return;
            UpdateDownload();
            RenderItemCount();
            SyncFolderFilter();
            if (browser.CanTransfer) picker?.SetInventory(browser.GetExtensionInventory());
        };
        browser.ListingChanged += () =>
        {
            if (browser.IsDisposed || IsDisposed || Disposing || !tabs.Contains(tab)) return;
            tab.Button.Title = ServerTitle(browser);
            LayoutTabs();
            if (browser == ActiveRemote)
            {
                if (browser.CanTransfer && browser.Connection is { } site)
                    Servers?.Catalog.CheckFolder(site, browser.LocationPath.Path);
                if (!address.Focused || address.Text == breadcrumbPath) address.Text = CurrentPath;
                ShowBreadcrumb();
                RefreshSource();
                UpdateStatus();
                UpdateCommands(locationChanged: true);
            }
            StateChanged?.Invoke(this, EventArgs.Empty);
        };
        browser.ConnectRequested += async () =>
        {
            if (Servers?.Find(location.Alias) is not { } profile) { ServersRequested?.Invoke(this); return; }
            if (await Servers.ConnectAsync(this, text, profile) is { } site && !browser.IsDisposed && browser.Connection != site)
                EnsureListing(browser);
        };
        browser.NewTabRequested += path => OpenPathsInNewTabs([new SftpPath(location.Alias, path).ToString()], true);
        browser.TransferRequested += () => TransferRequested?.Invoke(this, false);
        browser.DragRequested += paths => ServerDragRequested?.Invoke(browser, paths);
        var surface = browser.DropSurface;
        surface.ContextMenuStrip = serverFileMenu;
        browser.FileActionRequested += action =>
        {
            if (browser == ActiveRemote) ServerActionRequested?.Invoke(this, action);
        };
        surface.AllowDrop = true;
        surface.DragEnter += (_, _) => Activated?.Invoke(this, EventArgs.Empty);
        surface.DragEnter += AcceptUpload;
        surface.DragOver += AcceptUpload;
        void AcceptUpload(object? sender, DragEventArgs e) => e.Effect = browser.Connection?.IsConnected == true && !browser.InTrash
            && (e.AllowedEffect & DragDropEffects.Copy) != 0 && e.Data?.GetDataPresent(DataFormats.FileDrop) == true
            ? DragDropEffects.Copy : DragDropEffects.None;
        surface.DragDrop += (_, e) =>
        {
            AcceptUpload(surface, e);
            if (e.Effect == DragDropEffects.Copy && e.Data?.GetData(DataFormats.FileDrop) is string[] { Length: > 0 } paths)
                LocalDropRequested?.Invoke(browser, paths);
        };
        contents.Controls.Add(browser);
    }

    private string? lastTransferServer;
    internal void ReportTransfer(string action, string alias)
    {
        SetLocalizedStatus(action, alias);
        lastTransferServer = alias;
    }

    private void SiteChanged(string alias)
    {
        if (IsDisposed || Disposing) return;
        RefreshSource();
        if (string.Equals(lastTransferServer, alias, StringComparison.OrdinalIgnoreCase) && Servers?.Connected(alias) == null)
            UpdateStatusText();
        foreach (var tab in tabs)
        {
            if (tab.Remote is not { } browser || !SameServer(browser, alias)) continue;
            if (Servers?.Connected(alias) == null)
            {
                if (browser.Connection != null) browser.Disconnect();
            }
            else if (browser == ActiveRemote) EnsureListing(browser);
        }
        if (ActiveRemote is { } active && SameServer(active, alias))
        {
            UpdateCommands(locationChanged: true);
            UpdateStatus();
        }
    }

    private void EnsureListing(SftpBrowser browser)
    {
        if (browser.Connection == null && Servers?.Connected(browser.LocationPath.Alias) is { } site)
            _ = browser.LoadAsync(site, browser.LocationPath.Path, remember: false);
    }

    private bool HandleServerAddress(string value)
    {
        if (SftpPath.TryParse(value, out var location))
        {
            if (ActiveRemote is { } same && SameServer(same, location.Alias) && same.Connection?.IsConnected == true)
                LoadServerHit(same, location, true);
            else if (ActiveTab is { View: null } blank)
            {
                AttachServer(blank, location);
                SelectTab(selectedIndex);
            }
            else ShowFolder(location.ToString());
            return true;
        }
        if (SftpPath.HasScheme(value)) { SetLocalizedStatus("No longer available: {0}", value); return true; }
        if (SftpWorkspace.Scoped(value, out var alias, out string term))
        {
            SetStatus(SearchNotice(alias, term) ?? text.T("No matches on {0}.", alias));
            return true;
        }
        if (ActiveRemote is not { } remote || Path.IsPathFullyQualified(value) || value.StartsWith("shell:", StringComparison.OrdinalIgnoreCase) || value.StartsWith("::")) return false;
        if (remote.Connection?.IsConnected == true && !value.Any(char.IsControl))
        {
            string path = value.StartsWith('/') ? value : remote.LocationPath.Path.TrimEnd('/') + "/" + value;
            _ = remote.LoadAsync(remote.Connection, SftpPath.Normalize(path));
            address.Text = CurrentPath;
            remote.FocusFiles();
        }
        else SetLocalizedStatus("Connect to {0} first.", remote.LocationPath.Alias);
        return true;
    }

    private void LoadServerHit(SftpBrowser browser, SftpPath location, bool directory)
    {
        if (Servers?.Connected(location.Alias) is not { } site) return;
        _ = browser.LoadAsync(site, directory ? location.Path : SftpPath.Parent(location.Path), directory ? null : SftpPath.Leaf(location.Path));
        if (browser == ActiveRemote) { address.Text = CurrentPath; browser.FocusFiles(); }
    }

    private void OpenServerHit(SftpPath location, bool directory, bool foreground)
    {
        var folder = directory ? location : location with { Path = SftpPath.Parent(location.Path) };
        if (InsertTab(folder.ToString(), select: false) is not { Remote: { } browser } tab) return;
        LoadServerHit(browser, location, directory);
        if (foreground) SelectTab(tabs.IndexOf(tab));
    }

    internal void SearchServer(string alias)
    {
        FocusAddress();
        address.Text = alias + ":";
        address.SelectionStart = address.Text.Length;
    }

    private string? SearchNotice(string alias, string term)
    {
        if (Servers?.Connected(alias) is not { } site) return text.T("Connect to {0} first.", alias);
        if (!site.Profile.IndexEnabled) return text.T("Enable file search for {0} in server settings.", alias);
        if (term.Length == 0) return text.T("Type a file or folder name after the colon.");
        return Servers.Catalog.Count(alias) > 0 ? null : IndexNotice(alias);
    }

    private string? IndexNotice(string alias)
    {
        if (Servers == null) return null;
        var status = Servers.Catalog.Status(alias);
        if (status.Building)
            return status.Scanned == 0 ? text.T("Building search index...") : text.T("Indexing · {0:N0} items", status.Scanned);
        if (status.Failure != null) return text.T("Search failed: {0}", status.Failure);
        if (status.Gaps is not { } gaps) return null;
        string note = text.T("Partial index · {0:N0} items", status.Count);
        if (gaps.Skipped != 0) note += " · " + text.T("{0:N0} unreadable", gaps.Skipped);
        if (gaps.Limited) note += " · " + text.T("Limit reached. Narrow search folders (Ctrl+K).");
        return note;
    }

    private string IndexStatus(SftpBrowser browser)
    {
        if (browser.Connection is not { Profile.IndexEnabled: true } site || Servers == null) return "";
        var alias = browser.LocationPath.Alias;
        string scope = string.Join(", ", site.SearchRoots);
        string? notice = IndexNotice(alias);
        if (!site.Searches(browser.LocationPath.Path) || browser.InTrash)
            return "  |  " + text.T("Outside search scope: {0}", scope) + (notice == null ? "" : " · " + notice);
        return "  |  " + (notice != null ? notice + " · " + scope :
            text.T("Search: {0} · {1:N0} indexed", scope, Servers.Catalog.Count(alias)));
    }

    internal void Travel(uint direction)
    {
        if (ActiveRemote is not { } browser) ActiveView?.Travel(direction);
        else if (direction == 0x4000) browser.GoBack();
        else if (direction == 0x8000) browser.GoForward();
        else browser.GoUp();
    }

    internal void RefreshFolder()
    {
        if (ActiveRemote is { } remote) remote.Reload();
        else ActiveView?.RefreshFolder();
    }

    private void ConfigureTransfers()
    {
        upload.Overflow = download.Overflow = findHere.Overflow = ToolStripItemOverflow.Never;
        download.ButtonClick += (_, _) =>
        {
            if (ActiveRemote is not { CanTransfer: true } browser || !browser.HasTransferableSelection()) return;
            Activated?.Invoke(this, EventArgs.Empty);
            if (copyTarget.Pane == 0) DownloadRequested?.Invoke(this);
            else TransferRequested?.Invoke(this, false);
        };
        download.DropDownItems.Add("", null, (_, _) => DownloadRequested?.Invoke(this));
        findHere.Click += (_, _) => FocusFolderFilter();
        upload.ButtonClick += (_, _) => UploadRequested?.Invoke(this, false);
        var files = upload.DropDownItems.Add("", null, (_, _) => UploadRequested?.Invoke(this, false));
        var folder = upload.DropDownItems.Add("", null, (_, _) => UploadRequested?.Invoke(this, true));
        languageBindings.Add(() =>
        {
            findHere.AccessibleName = findHere.ToolTipText = text.T("Filter this folder (Ctrl+F)");
            download.DropDownItems[0].Text = text.T("Download to a local folder...");
            FitFilter();
            files.Text = text.T("Upload files...");
            folder.Text = text.T("Upload a folder...");
        });
        commands.Items.Add(upload);
        commands.Items.Add(download);
        ConfigureServerFiles();
        commands.Items.Add(findHere);
    }

    internal void SetCopyTarget(int pane, string? alias, string path)
    {
        if (copyTarget == (pane, alias, path)) return;
        copyTarget = (pane, alias, path);
        FitFilter();
        UpdateDownload();
    }

    private void UpdateDownload()
    {
        if (ActiveRemote is not { } browser) return;
        serverRestore.Enabled = browser is { CanTransfer: true, InTrash: true } && (!browser.AtTrashRoot || browser.TrashBatch != null);
        download.Enabled = browser.CanTransfer && browser.HasTransferableSelection();
        download.ToolTipText = browser.HasSelection && !download.Enabled
            ? text.T("Remote links are not copied. Select regular files or folders.")
            : copyTarget.Pane == 0 ? text.T("Download to a local folder...") : download.AccessibleName + " (Ctrl+Alt+C)\n" + copyTarget.Path;
    }

    private void FitTransfers(SftpBrowser browser)
    {
        var location = browser.LocationPath;
        var (pane, alias, path) = copyTarget;
        string folder = pane > 0 && alias == null ? Path.GetFileName(Path.TrimEndingDirectorySeparator(path)) : "";
        string incoming = text.T("Upload to {0}", location.Alias);
        if (browser.InTrash)
        {
            incoming = text.T(browser.AtTrashRoot ? "Restore batch" : "Back to trash");
            serverRestore.Text = incoming;
            serverRestore.AccessibleName = serverRestore.ToolTipText = text.T(browser.AtTrashRoot ? "Restore to original folder" : "Back to trash");
        }
        string outgoing = pane == 0 ? text.T("Download to local")
            : alias != null ? text.T("Copy to {0} · pane {1}", alias, pane)
            : folder.Length > 0 ? text.T("Download to local · {0}", folder) : text.T("Download to local pane {0}", pane);
        download.AccessibleName = outgoing;
        download.AccessibleDescription = path;
        upload.AccessibleDescription = browser.DisplayPath;
        upload.ToolTipText = text.T("Upload files...") + "\n" + upload.AccessibleDescription;
        int dpi = commands.DeviceDpi;
        bool compact = commands.ClientSize.Width * 96 / dpi < 360;
        upload.DropDownButtonWidth = download.DropDownButtonWidth = (compact ? 15 : 20) * dpi / 96;
        download.Margin = new Padding(5 * dpi / 96, upload.Margin.Top, 0, upload.Margin.Bottom);
        int room = commands.ClientSize.Width - (compact ? 81 : 103) * dpi / 96
            - serverFiles.GetPreferredSize(Size.Empty).Width - serverFiles.Margin.Horizontal
            - extensionButton.GetPreferredSize(Size.Empty).Width - extensionButton.Margin.Horizontal;
        int Width(string label) => TextRenderer.MeasureText(label, commands.Font, Size.Empty, TextFormatFlags.NoPadding | TextFormatFlags.SingleLine | TextFormatFlags.NoPrefix).Width;
        string arrow = alias == null ? "↓ " : "→ ";
        string up = compact ? "↑" : "↑ ";
        if (compact) arrow = arrow.TrimEnd();
        room -= Width(up + arrow);
        if (compact && pane > 0 && alias == null && folder.Length > 0)
            outgoing = text.T("Download to pane {0}", folder);
        if (Width(incoming) + Width(outgoing) > room)
            outgoing = pane == 0 ? text.T("Download") : text.T(alias == null ? "Download to pane {0}" : "To pane {0}", pane);
        // The arrow already indicates download. Keep both endpoints visible
        // before sacrificing the server name to make room for the filter tools.
        if (compact && pane > 0 && alias == null && Width(incoming) + Width(outgoing) > room)
            outgoing = $"{text.T("Local")} {pane}";
        download.Text = arrow + outgoing.Replace("&", "&&");
        if (browser.InTrash) return;
        if (Width(incoming) + Width(outgoing) > room) incoming = text.T("Upload");
        else if (location.Path != "/")
        {
            string withFolder = text.T("Upload to {0}", location.Alias + (compact ? "·" : " · ") + SftpPath.Leaf(location.Path));
            if (Width(withFolder) + Width(outgoing) <= room) incoming = withFolder;
        }
        upload.Text = up + incoming.Replace("&", "&&");
    }

    private void UpdateServerCommands()
    {
        bool remote = ActiveRemote != null;
        if (!remote && !download.Available) return;
        bool trash = ActiveRemote?.InTrash == true;
        if (remote != download.Available || trash != serverRestore.Available)
        {
            commands.SuspendLayout();
            foreach (ToolStripItem item in commands.Items)
            {
                if (item == filter || item == extract || item == findHere || item == extensionButton) continue;
                if (item == upload) item.Available = remote && !trash;
                else if (item == serverRestore) item.Available = trash;
                else item.Available = item == download || item == serverFiles ? remote : !remote;
            }
            commands.ResumeLayout();
        }
        FitFilter();
    }

    private void ShowServerOptions()
    {
        bool connected = ActiveRemote?.CanTransfer == true;
        tabMenu.Items.Add(text.T("Refresh    F5"), null, (_, _) => RefreshFolder()).Enabled = connected;
        tabMenu.Items.Add(text.T("Filter this folder"), null, (_, _) => FocusFolderFilter()).Enabled = connected;
        tabMenu.Items.Add(text.T("Filter by extension"), null, (_, _) => ShowExtensionFilter()).Enabled = connected;
        if (connected) AddSearchFolderAction(tabMenu.Items, ActiveRemote!);
        if (ActiveRemote is { InTrash: false }) tabMenu.Items.Add(ServerDotfilesItem());
        tabMenu.Items.Add(text.T("Copy folder path"), null, (_, _) => CopyPath());
        tabMenu.Items.Add(text.T("Copy path    Ctrl+Shift+C"), null, (_, _) => CopySelectionPaths());
        tabMenu.Items.Add(text.T("Open this folder in the other pane    Ctrl+Alt+O"), null, (_, _) => OpenInOtherPaneRequested?.Invoke(this));
        tabMenu.Items.Add(new ToolStripSeparator());
        bool canUpload = connected && !ActiveRemote!.InTrash;
        tabMenu.Items.Add(text.T("Upload files..."), null, (_, _) => UploadRequested?.Invoke(this, false)).Enabled = canUpload;
        tabMenu.Items.Add(text.T("Upload a folder..."), null, (_, _) => UploadRequested?.Invoke(this, true)).Enabled = canUpload;
        tabMenu.Items.Add(text.T("Download to a local folder..."), null, (_, _) => DownloadRequested?.Invoke(this)).Enabled = connected && ActiveRemote!.HasTransferableSelection();
        tabMenu.Items.Add(text.T("Copy selection to other pane    Ctrl+Alt+C"), null, (_, _) => TransferRequested?.Invoke(this, false)).Enabled = connected;
        if (connected) tabMenu.Items.Add(text.T("Disconnect server"), null, (_, _) => Servers?.Disconnect(ActiveRemote!.LocationPath.Alias));
        Theme.Apply(tabMenu);
        tabMenu.Show(Cursor.Position);
    }

    // A native Explorer view owns its OLE drop target. Cover it only while dragging a server selection;
    // never expose a pretend Windows file, an SSH object, or credentials through OLE.
    internal Control AddDownloadTarget(string label, Action dropped)
    {
        var target = new Label
        {
            AutoEllipsis = true, UseMnemonic = false, TextAlign = ContentAlignment.MiddleCenter,
            Text = label, Padding = new Padding(10), Dock = DockStyle.Fill, AllowDrop = true,
            BackColor = Theme.Selected, ForeColor = Theme.Text, AccessibleName = label
        };
        target.DragEnter += (_, e) => e.Effect = e.AllowedEffect & DragDropEffects.Copy;
        target.DragDrop += (_, e) => { e.Effect = DragDropEffects.Copy; dropped(); };
        contents.Controls.Add(target);
        target.BringToFront();
        return target;
    }
}

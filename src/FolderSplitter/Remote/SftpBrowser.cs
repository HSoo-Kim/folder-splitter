using System.ComponentModel;
using System.Drawing.Drawing2D;
using System.Globalization;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using Renci.SshNet.Common;

namespace QuadExplorer;

// Native WinForms file list for an SFTP server tab. Parent owns the address bar, filter bar,
// credentials, connection lifecycle, menus outside this control, and the external drag-drop broker.
internal sealed class SftpBrowser : UserControl
{
    private enum ViewState { Disconnected, Expired, Busy, Connected, Error }

    private const int IconFolder = 0;
    private const int IconFile = 1;
    private const int IconLinkFolder = 2;
    private const int IconLinkFile = 3;
    private const int MaxHistory = 100;
    private static readonly FolderFilter EmptyFilter = FolderFilter.Parse("");
    private readonly Dictionary<string, int> fileTypes = new(StringComparer.OrdinalIgnoreCase);
    private readonly List<string> queuedTypes = [];
    private bool loadingTypes;
    private readonly UiText text;
    private readonly IdentityStripPanel identityStrip;
    private readonly Label serverLabel;
    private readonly StatePillLabel statePill;
    private readonly Panel contentHost;
    private readonly RemoteListView listView;
    private readonly ColumnHeader colName;
    private readonly ColumnHeader colSize;
    private readonly ColumnHeader colModified;
    private readonly Panel statePanel;
    private readonly TableLayoutPanel stateCard;
    private readonly Label stateTitle;
    private readonly Label statePath;
    private readonly Label stateDetail;
    private readonly FlowLayoutPanel stateActions;
    private readonly Button primaryActionButton;
    private readonly Button secondaryActionButton;
    private readonly ToolTip tips = new() { ShowAlways = true, AutoPopDelay = 10000 };

    private readonly List<SftpEntry> entries = [];
    private List<SftpEntry> visibleEntries = [];
    // Reuse the visible rows across native paint, hit-test and tooltip requests. The cache is
    // bounded independently of the number of files on the server.
    private readonly ListViewItem?[] rowCache = new ListViewItem[96];
    private readonly List<string> history = [];
    private int historyIndex = -1;
    private FolderFilter filter = EmptyFilter;
    private ExtensionInventory? extensionInventory;
    private bool showDotfiles;
    private bool hasDotfiles;
    // The vault must expose the entire batch, including a deleted .env.
    private bool HideDotfiles => hasDotfiles && !showDotfiles && !InTrash;
    private int sortColumn;
    private bool sortDescending;
    private bool userResizedColumns;
    private bool separators, comfortable = true;
    private bool sizingColumns;
    private bool fitQueued;
    private bool updatingList;

    private ViewState state = ViewState.Disconnected;
    private Func<string>? errorMessageBuilder;
    private int loadGeneration;
    private CancellationTokenSource? loadCancellation;

    private ImageList? smallIcons;
    private Font? titleFont;
    private Font? stateHeadingFont;
    private Font? stateBadgeFont;
    private Font? ownedListFont;

    internal SftpPath LocationPath { get; private set; }
    internal string DisplayPath => LocationPath.Alias + " · " + LocationPath.Path;
    internal SftpSite? Connection { get; private set; }
    internal Control DropSurface => listView;
    internal bool ShowFileCommands => state is ViewState.Busy or ViewState.Connected;
    internal int ItemCount => state == ViewState.Connected ? listView.Items.Count : 0;

    internal IReadOnlyList<string> SelectedPaths
    {
        get
        {
            if (!CanTransfer || !HasTransferableSelection())
                return [];
            var paths = new List<string>(listView.SelectedIndices.Count);
            foreach (int index in listView.SelectedIndices)
                paths.Add(SftpPath.Join(LocationPath.Path, visibleEntries[index].Name));
            return paths;
        }
    }

    internal event Action? ListingChanged;
    internal event Action? Activated;
    internal event Action? ConnectRequested;
    internal event Action? TransferRequested;
    internal event Action<SftpEntry>? EditRequested;
    internal event Action? SelectionChanged;
    internal bool HasSelection => listView.SelectedIndices.Count > 0;
    internal int SelectionCount => listView.SelectedIndices.Count;
    internal SftpEntry? SelectedEntry => SelectionCount == 1 ? visibleEntries[listView.SelectedIndices[0]] : null;
    internal SftpEntry[] SelectedEntries()
    {
        var selected = new SftpEntry[SelectionCount];
        int i = 0;
        foreach (int index in listView.SelectedIndices) selected[i++] = visibleEntries[index];
        return selected;
    }
    internal bool HasTrash { get; private set; }
    internal bool InTrash => SftpPath.InTrash(LocationPath.Path);
    internal bool AtTrashRoot => LocationPath.Path.EndsWith("/" + SftpFileOps.TrashName, StringComparison.Ordinal);
    internal string? TrashBatch => AtTrashRoot &&
        SelectedEntry is { IsDirectory: true, IsLink: false } item && SftpFileOps.ValidBatch(item.Name) ? item.Name : null;
    internal bool CanPurgeSelection => !InTrash || AtTrashRoot &&
        listView.SelectedIndices.Cast<int>().All(i => visibleEntries[i].IsDirectory && SftpFileOps.ValidBatch(visibleEntries[i].Name));
    internal event Action<ServerAction>? FileActionRequested;
    internal void OpenSelection(bool newTab)
    {
        if (SelectedEntry is { } item) ActivateEntry(item, newTab);
    }
    internal event Action<IReadOnlyList<string>>? DragRequested;
    internal event Action<string>? NewTabRequested;

    internal SftpBrowser(UiText text, SftpPath initial)
    {
        ArgumentNullException.ThrowIfNull(text);
        this.text = text;
        string initialPath = string.IsNullOrEmpty(initial.Path) ? "/" : SftpPath.Normalize(initial.Path);
        LocationPath = new SftpPath(initial.Alias, initialPath);

        Dock = DockStyle.Fill;
        TabStop = true;
        DoubleBuffered = true;

        // Offline and loading states replace the connected pane's command bar.
        identityStrip = new IdentityStripPanel
        {
            Dock = DockStyle.Top,
            TabStop = false
        };
        serverLabel = new Label
        {
            AutoSize = false,
            AutoEllipsis = true,
            UseMnemonic = false,
            TextAlign = ContentAlignment.MiddleLeft
        };
        statePill = new StatePillLabel
        {
            TabStop = false
        };

        identityStrip.Controls.Add(serverLabel);
        identityStrip.Controls.Add(statePill);
        identityStrip.SizeChanged += (_, _) => LayoutIdentityStrip();

        // Main content area: native Details ListView + state panel (disconnected / busy / error).
        contentHost = new Panel { Dock = DockStyle.Fill };

        listView = new RemoteListView(this)
        {
            Dock = DockStyle.Fill,
            View = View.Details,
            FullRowSelect = true,
            MultiSelect = true,
            HideSelection = false,
            LabelEdit = false,
            AllowDrop = true,
            BorderStyle = BorderStyle.None,
            HeaderStyle = ColumnHeaderStyle.Clickable,
            VirtualMode = true,
            ShowItemToolTips = true,
            Visible = false
        };
        colName = new ColumnHeader { TextAlign = HorizontalAlignment.Left };
        colSize = new ColumnHeader { TextAlign = HorizontalAlignment.Right };
        colModified = new ColumnHeader { TextAlign = HorizontalAlignment.Left };
        listView.Columns.AddRange([colName, colSize, colModified]);

        listView.HandleCreated += (_, _) =>
        {
            Theme.ApplyNative(listView.Handle);
            ApplyListLines();
            ApplyHeaderSortArrow();
        };
        listView.VisibleChanged += (_, _) =>
        {
            if (listView.Visible && listView.IsHandleCreated) ApplyListLines();
            FitColumns();
        };
        listView.ClientSizeChanged += (_, _) =>
        {
            // The native list finishes calculating its scrollbar range after WM_SIZE returns.
            if (fitQueued || userResizedColumns || !listView.Visible || !listView.IsHandleCreated) return;
            fitQueued = true;
            listView.BeginInvoke(() => { fitQueued = false; FitColumns(); });
        };
        listView.ColumnWidthChanging += (_, _) =>
        {
            if (!sizingColumns) userResizedColumns = true;
        };
        listView.ColumnWidthChanged += (_, _) =>
        {
            Array.Clear(rowCache);
            if (listView.Items.Count == 0 && listView.EmptyOverlayText.Length > 0)
                listView.Invalidate();
        };
        listView.RetrieveVirtualItem += (_, e) => e.Item = GetRow(e.ItemIndex);
        listView.SearchForVirtualItem += (_, e) =>
        {
            if (!e.IsTextSearch || string.IsNullOrEmpty(e.Text)) return;
            for (int i = 0; i < visibleEntries.Count; i++)
            {
                int index = (Math.Max(0, e.StartIndex) + i) % visibleEntries.Count;
                if (!visibleEntries[index].Name.StartsWith(e.Text, StringComparison.OrdinalIgnoreCase)) continue;
                e.Index = index;
                break;
            }
        };
        listView.ColumnClick += OnListColumnClick;
        listView.SelectedIndexChanged += OnListSelectionChanged;
        listView.MouseUp += OnListMouseUp;
        listView.KeyDown += OnListKeyDown;
        listView.ItemDrag += OnListItemDrag;

        statePanel = new Panel
        {
            Dock = DockStyle.Fill,
            AutoScroll = true,
            Visible = true
        };
        stateCard = new TableLayoutPanel
        {
            AutoSize = true,
            AutoSizeMode = AutoSizeMode.GrowAndShrink,
            ColumnCount = 1,
            RowCount = 4,
            Margin = Padding.Empty,
            Padding = Padding.Empty
        };
        stateCard.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));

        stateTitle = new Label
        {
            AutoSize = true,
            UseMnemonic = false,
            TextAlign = ContentAlignment.MiddleCenter,
            Anchor = AnchorStyles.None
        };
        statePath = new Label
        {
            AutoSize = true,
            UseMnemonic = false,
            TextAlign = ContentAlignment.MiddleCenter,
            Anchor = AnchorStyles.None
        };
        stateDetail = new Label
        {
            AutoSize = true,
            UseMnemonic = false,
            TextAlign = ContentAlignment.MiddleCenter,
            Anchor = AnchorStyles.None
        };
        stateActions = new FlowLayoutPanel
        {
            AutoSize = true,
            AutoSizeMode = AutoSizeMode.GrowAndShrink,
            FlowDirection = FlowDirection.LeftToRight,
            WrapContents = true,
            Anchor = AnchorStyles.None,
            Margin = Padding.Empty,
            Padding = Padding.Empty
        };

        primaryActionButton = Theme.Button("", "", OnPrimaryActionClicked, quiet: false);
        primaryActionButton.Dock = DockStyle.None;
        primaryActionButton.AutoSize = true;
        primaryActionButton.AutoSizeMode = AutoSizeMode.GrowAndShrink;
        primaryActionButton.UseMnemonic = false;

        secondaryActionButton = Theme.Button("", "", () => GoUp(), quiet: false);
        secondaryActionButton.Dock = DockStyle.None;
        secondaryActionButton.AutoSize = true;
        secondaryActionButton.AutoSizeMode = AutoSizeMode.GrowAndShrink;
        secondaryActionButton.UseMnemonic = false;

        stateActions.Controls.Add(primaryActionButton);
        stateActions.Controls.Add(secondaryActionButton);

        stateCard.Controls.Add(stateTitle, 0, 0);
        stateCard.Controls.Add(statePath, 0, 1);
        stateCard.Controls.Add(stateDetail, 0, 2);
        stateCard.Controls.Add(stateActions, 0, 3);
        statePanel.Controls.Add(stateCard);
        statePanel.SizeChanged += (_, _) => LayoutStatePanel();

        contentHost.Controls.Add(listView);
        contentHost.Controls.Add(statePanel);

        // Add Fill host before Top strip so WinForms reserves the top strip and fills below it.
        Controls.Add(contentHost);
        Controls.Add(identityStrip);

        BindActivation(this);
        RefreshAppearance();
    }

    internal async Task LoadAsync(SftpSite site, string path, string? selectName = null, bool remember = true)
    {
        ArgumentNullException.ThrowIfNull(site);
        if (IsDisposed || Disposing) return;

        string normalized = SftpPath.Normalize(path);
        var nextLocation = new SftpPath(site.Profile.Alias, normalized);
        bool pathChanged = !string.Equals(LocationPath.Path, nextLocation.Path, StringComparison.Ordinal)
            || !string.Equals(LocationPath.Alias, nextLocation.Alias, StringComparison.Ordinal);

        int generation = ++loadGeneration;
        CancelPendingLoad();
        var cts = new CancellationTokenSource();
        loadCancellation = cts;

        bool retainSelection = !pathChanged && selectName == null;
        var selected = retainSelection ? SelectedNames() : null;
        string? focus = retainSelection ? CurrentFocusedItemName() : selectName;

        Connection = site;
        LocationPath = nextLocation;
        RecordHistory(normalized, remember);
        if (pathChanged) filter = EmptyFilter;
        var originalFilter = filter;

        // Never leave previous directory entries visible or draggable under the new path.
        entries.Clear();
        ClearListItems();
        errorMessageBuilder = null;

        try
        {
            if (!site.IsConnected || site.Lifetime.IsCancellationRequested)
            {
                EnterExpiredState();
                ListingChanged?.Invoke();
                return;
            }

            bool keepFocus = listView.Focused;
            state = ViewState.Busy;
            UpdateViewStateUi();
            ListingChanged?.Invoke();
            var focusAfterHide = keepFocus ? FindForm()?.ActiveControl : null;

            IReadOnlyList<SftpEntry> listed = await site.ListAsync(normalized, cts.Token);
            if (generation != loadGeneration || cts.IsCancellationRequested || IsDisposed || Disposing) return;

            HasTrash = false;
            hasDotfiles = false;
            entries.EnsureCapacity(listed.Count);
            foreach (var item in listed)
            {
                if (item is { IsDirectory: true, IsLink: false, Name: SftpFileOps.TrashName }) HasTrash = true;
                else
                {
                    hasDotfiles |= item.Name.StartsWith('.');
                    entries.Add(item);
                }
            }
            // Same-folder refreshes keep the query. An explicit reveal can clear it only
            // for a real target and only if no newer query was entered during the request.
            if (selectName != null && filter.Text.Length > 0 && ReferenceEquals(filter, originalFilter) &&
                entries.Find(item => item.Name == selectName) is { } target &&
                (!HideDotfiles || !target.Name.StartsWith('.')) && !filter.Matches(target.Name, target.IsDirectory))
                filter = EmptyFilter;

            errorMessageBuilder = null;
            state = ViewState.Connected;
            // Size the visible HWND before setting its virtual row count. Otherwise the first
            // range is computed for the temporary hidden tab, leaving a horizontal scrollbar.
            UpdateViewStateUi();
            PopulateListView(selectName, selected, focus, sort: true);
            UpdateListState();
            ListingChanged?.Invoke();
            if (keepFocus && Visible && FindForm() is { ContainsFocus: true } form && form.ActiveControl == focusAfterHide)
                FocusFiles();
        }
        catch (OperationCanceledException)
        {
            if (generation != loadGeneration || cts.IsCancellationRequested || IsDisposed || Disposing) return;
            // Cancellation came from site.Lifetime, meaning the server connection was closed/expired.
            EnterExpiredState();
            ListingChanged?.Invoke();
        }
        catch (Exception ex) when (ex is ObjectDisposedException or SshConnectionException or SocketException)
        {
            if (generation != loadGeneration || cts.IsCancellationRequested || IsDisposed || Disposing) return;
            EnterExpiredState();
            ListingChanged?.Invoke();
        }
        catch (Exception ex) when (ex is SshException or IOException or TimeoutException or InvalidOperationException)
        {
            if (generation != loadGeneration || cts.IsCancellationRequested || IsDisposed || Disposing) return;
            if (!site.IsConnected || site.Lifetime.IsCancellationRequested)
                EnterExpiredState();
            else
                EnterErrorState(ex);
            ListingChanged?.Invoke();
        }
        finally
        {
            if (ReferenceEquals(loadCancellation, cts)) loadCancellation = null;
            cts.Dispose();
        }
    }

    internal void Disconnect()
    {
        if (IsDisposed || Disposing) return;
        bool lost = Connection?.TransportLost == true;
        loadGeneration++;
        CancelPendingLoad();
        Connection = null;
        entries.Clear();
        ClearListItems();
        errorMessageBuilder = null;
        state = lost ? ViewState.Expired : ViewState.Disconnected;
        UpdateViewStateUi();
    }

    internal void GoBack()
    {
        if (IsDisposed || Disposing || Connection is not { IsConnected: true } site || historyIndex <= 0) return;
        historyIndex--;
        _ = LoadAsync(site, history[historyIndex], selectName: null, remember: false);
    }

    internal void GoForward()
    {
        if (IsDisposed || Disposing || Connection is not { IsConnected: true } site
            || historyIndex < 0 || historyIndex >= history.Count - 1) return;
        historyIndex++;
        _ = LoadAsync(site, history[historyIndex], selectName: null, remember: false);
    }

    internal void GoUp()
    {
        if (IsDisposed || Disposing || Connection is not { IsConnected: true } site) return;
        string parent = SftpPath.Parent(LocationPath.Path);
        if (string.Equals(parent, LocationPath.Path, StringComparison.Ordinal)) return;
        string leaf = SftpPath.Leaf(LocationPath.Path);
        _ = LoadAsync(site, parent, selectName: leaf.Length > 0 ? leaf : null, remember: true);
    }

    internal void Reload()
    {
        if (IsDisposed || Disposing) return;
        if (Connection is { IsConnected: true } site && !site.Lifetime.IsCancellationRequested)
            _ = LoadAsync(site, LocationPath.Path, remember: false);
        else
            ConnectRequested?.Invoke();
    }

    internal string FilterText => filter.Text;
    internal bool CanTransfer => state == ViewState.Connected && Connection?.IsConnected == true;

    internal ExtensionInventory GetExtensionInventory()
    {
        if (state != ViewState.Connected) return new();
        if (extensionInventory is { } cached) return cached;
        var inventory = new ExtensionInventory();
        bool hide = HideDotfiles;
        foreach (var entry in entries)
            if (!entry.IsDirectory && (!hide || !entry.Name.StartsWith('.')))
                inventory.Add(entry.Name);
        return extensionInventory = inventory;
    }

    internal void SetDotfiles(bool visible)
    {
        if (visible == showDotfiles) return;
        bool wasHidden = HideDotfiles;
        showDotfiles = visible;
        if (wasHidden != HideDotfiles && state == ViewState.Connected)
        {
            extensionInventory = null;
            RefreshFilter();
        }
    }

    internal void SetFilter(string value)
    {
        if (IsDisposed || Disposing) return;
        string normalized = (value ?? "").Trim();
        if (string.Equals(normalized, filter.Text, StringComparison.Ordinal)) return;
        filter = normalized.Length == 0 ? EmptyFilter : FolderFilter.Parse(normalized);
        if (state == ViewState.Connected) RefreshFilter();
    }

    private void RefreshFilter()
    {
        PopulateListView(null, SelectedNames(), CurrentFocusedItemName());
        UpdateListState();
    }

    internal void FocusFiles()
    {
        if (IsDisposed || Disposing) return;
        if (listView.Visible)
        {
            listView.Focus();
            if (listView.Items.Count > 0 && listView.FocusedItem is null)
                listView.Items[0].Focused = true;
        }
        else if (primaryActionButton.Visible && primaryActionButton.Enabled)
        {
            primaryActionButton.Focus();
        }
        else
        {
            Focus();
        }
    }

    internal void RefreshAppearance()
    {
        if (IsDisposed || Disposing) return;

        AccessibleName = text.T("Remote server browser: {0}", LocationPath.Alias);
        identityStrip.AccessibleName = text.T("Server status");
        listView.AccessibleName = text.T("Remote files");

        colName.Text = text.T("Name");
        colSize.Text = text.T("Size");
        colModified.Text = text.T("Date modified");

        RebuildFonts();
        RebuildIcons();

        BackColor = Theme.ListBack;
        ForeColor = Theme.Text;
        contentHost.BackColor = Theme.ListBack;
        statePanel.BackColor = Theme.ListBack;
        stateCard.BackColor = Theme.ListBack;
        stateActions.BackColor = Theme.ListBack;

        listView.BackColor = Theme.ListBack;
        listView.ForeColor = Theme.Text;
        if (listView.IsHandleCreated)
        {
            Theme.ApplyNative(listView.Handle);
            ApplyListLines();
            ApplyHeaderSortArrow();
        }

        Theme.Apply(primaryActionButton);
        Theme.Apply(secondaryActionButton);
        primaryActionButton.BackColor = secondaryActionButton.BackColor = Theme.Surface;
        primaryActionButton.ForeColor = secondaryActionButton.ForeColor = Theme.Text;

        Array.Clear(rowCache);

        UpdateViewStateUi();
        FitColumns();
        listView.Invalidate();
    }

    protected override bool ProcessCmdKey(ref Message msg, Keys keyData)
    {
        if (keyData == (Keys.Control | Keys.Alt | Keys.C))
        {
            if (state == ViewState.Connected && Connection is { IsConnected: true } && HasTransferableSelection())
            {
                Activated?.Invoke();
                TransferRequested?.Invoke();
                return true;
            }
            return false;
        }
        if (keyData == Keys.F5)
        {
            Activated?.Invoke();
            Reload();
            return true;
        }
        return base.ProcessCmdKey(ref msg, keyData);
    }

    protected override void OnFontChanged(EventArgs e)
    {
        base.OnFontChanged(e);
        if (IsDisposed || Disposing) return;
        RebuildFonts();
        LayoutIdentityStrip();
        LayoutStatePanel();
        FitColumns();
    }

    protected override void OnDpiChangedAfterParent(EventArgs e)
    {
        base.OnDpiChangedAfterParent(e);
        if (IsDisposed || Disposing) return;
        RebuildFonts();
        RebuildIcons();
        LayoutIdentityStrip();
        LayoutStatePanel();
        FitColumns();
        listView.Invalidate();
    }

    protected override void Dispose(bool disposing)
    {
        if (disposing)
        {
            loadGeneration++;
            CancelPendingLoad();
            Connection = null;
            tips.Dispose();
            listView.SmallImageList = null;
            smallIcons?.Dispose();
            smallIcons = null;
            titleFont?.Dispose();
            titleFont = null;
            stateHeadingFont?.Dispose();
            stateHeadingFont = null;
            stateBadgeFont?.Dispose();
            stateBadgeFont = null;
            ownedListFont?.Dispose();
            ownedListFont = null;
        }
        base.Dispose(disposing);
    }

    private void RecordHistory(string normalizedPath, bool remember)
    {
        if (remember)
        {
            if (historyIndex < 0)
            {
                history.Add(normalizedPath);
                historyIndex = 0;
            }
            else if (!string.Equals(history[historyIndex], normalizedPath, StringComparison.Ordinal))
            {
                if (historyIndex + 1 < history.Count)
                    history.RemoveRange(historyIndex + 1, history.Count - historyIndex - 1);
                history.Add(normalizedPath);
                if (history.Count > MaxHistory) history.RemoveAt(0);
                historyIndex = history.Count - 1;
            }
        }
        else if (historyIndex < 0)
        {
            history.Add(normalizedPath);
            historyIndex = 0;
        }
    }

    private void CancelPendingLoad()
    {
        if (loadCancellation is not { } cts) return;
        loadCancellation = null;
        try { cts.Cancel(); }
        catch (ObjectDisposedException) { }
    }

    private void EnterExpiredState()
    {
        Connection = null;
        entries.Clear();
        ClearListItems();
        errorMessageBuilder = null;
        state = ViewState.Expired;
        UpdateViewStateUi();
    }

    private void EnterErrorState(Exception ex)
    {
        entries.Clear();
        ClearListItems();
        errorMessageBuilder = BuildErrorMessage(ex);
        state = ViewState.Error;
        UpdateViewStateUi();
    }

    private Func<string> BuildErrorMessage(Exception ex) => ex switch
    {
        SftpPermissionDeniedException => () => text.T("Access denied on the server."),
        SftpPathNotFoundException => () => text.T("This server folder does not exist."),
        SshOperationTimeoutException or TimeoutException => () => text.T("The server did not respond in time."),
        _ => () =>
        {
            string message = ex.Message.Trim();
            return message.Length > 0
                ? text.T("Could not read this folder: {0}", message)
                : text.T("Could not open server folder");
        }
    };

    private void ClearListItems()
    {
        extensionInventory = null;
        updatingList = true;
        try
        {
            listView.VirtualListSize = 0;
            visibleEntries = entries;
            Array.Clear(rowCache);
        }
        finally { updatingList = false; }
    }

    private ListViewItem GetRow(int index)
    {
        ref var cached = ref rowCache[index % rowCache.Length];
        SftpEntry entry = visibleEntries[index];
        if (cached != null && ReferenceEquals(cached.Tag, entry)) return cached;
        string size = FormatEntrySize(entry);
        string modified = FormatEntryModified(entry, CultureInfo.CurrentCulture);
        string detail = entry.IsLink ? text.T("Remote link (not copied)") : entry.IsDirectory ? text.T("Folder")
            : text.T("{0:N0} bytes", Math.Max(0, entry.Size));
        cached = new ListViewItem(SftpFileOps.DisplayName(LocationPath.Path, entry), IconIndexFor(entry))
        {
            Tag = entry,
            ForeColor = entry.IsLink ? Theme.Muted : Theme.Text,
            ToolTipText = entry.Name + Environment.NewLine + detail + (modified.Length == 0 ? "" : " · " + modified)
        };
        cached.SubItems.Add(size);
        cached.SubItems.Add(modified);
        return cached;
    }

    private HashSet<string>? SelectedNames()
    {
        if (listView.SelectedIndices.Count == 0) return null;
        var selected = new HashSet<string>(listView.SelectedIndices.Count, StringComparer.Ordinal);
        foreach (int index in listView.SelectedIndices) selected.Add(visibleEntries[index].Name);
        return selected;
    }

    private void PopulateListView(string? selectName, HashSet<string>? selected, string? focus, bool sort = false)
    {
        // Virtual selection lives in the HWND, not in ListViewItem. A search can select a
        // result before this tab becomes visible for the first time.
        _ = listView.Handle;
        int reveal = -1;
        updatingList = true;
        listView.BeginUpdate();
        try
        {
            // Clear native selection before replacing the index mapping; a row number can now
            // belong to a different file. Restore selection by exact, case-sensitive POSIX name.
            listView.SelectedIndices.Clear();
            if (listView.FocusedItem is { } focused) focused.Focused = false;
            listView.VirtualListSize = 0;
            if (sort) entries.Sort(CompareEntries);
            bool hide = HideDotfiles;
            visibleEntries = filter.Text.Length > 0
                ? entries.FindAll(entry => (!hide || !entry.Name.StartsWith('.')) && filter.Matches(entry.Name, entry.IsDirectory))
                : hide ? entries.FindAll(static entry => !entry.Name.StartsWith('.')) : entries;
            Array.Clear(rowCache);
            listView.VirtualListSize = visibleEntries.Count;
            if (selectName != null || selected != null || focus != null)
            {
                for (int i = 0; i < visibleEntries.Count; i++)
                {
                    string name = visibleEntries[i].Name;
                    if (name == selectName || selected?.Contains(name) == true)
                    {
                        listView.SelectedIndices.Add(i);
                        if (reveal < 0) reveal = i;
                    }
                    if (name == focus) listView.Items[i].Focused = true;
                }
            }
        }
        finally
        {
            listView.EndUpdate();
            updatingList = false;
        }
        if (reveal >= 0) listView.EnsureVisible(reveal);
        if (sort) ApplyHeaderSortArrow();
    }

    private void UpdateViewStateUi()
    {
        UpdateIdentityStripAppearance();

        bool showList = state == ViewState.Connected;
        identityStrip.Visible = state is ViewState.Busy or ViewState.Error;
        listView.Visible = showList;
        statePanel.Visible = !showList;
        UpdateListState();
    }

    private void UpdateListState()
    {
        if (state == ViewState.Connected)
        {
            if (entries.Count == 0)
            {
                string empty = text.T("This folder is empty.");
                listView.EmptyOverlayText = empty;
                listView.AccessibleDescription = empty;
            }
            else if (listView.Items.Count == 0 && filter.Text.Length == 0)
            {
                string hidden = text.T("Only hidden items. Press Ctrl+Shift+. to show them.");
                listView.EmptyOverlayText = hidden;
                listView.AccessibleDescription = hidden;
            }
            else if (listView.Items.Count == 0)
            {
                string noMatch = text.T("No items match \"{0}\".", filter.Text);
                listView.EmptyOverlayText = noMatch;
                listView.AccessibleDescription = noMatch;
            }
            else
            {
                listView.EmptyOverlayText = "";
                listView.AccessibleDescription = null;
            }
            listView.Invalidate();
        }
        else
        {
            listView.EmptyOverlayText = "";
            listView.AccessibleDescription = null;
            ConfigureStatePanel();
        }

        SelectionChanged?.Invoke();
    }

    private void ConfigureStatePanel()
    {
        stateTitle.ForeColor = state is ViewState.Error or ViewState.Expired ? Theme.ErrorText : Theme.Text;
        statePath.ForeColor = Theme.Muted;
        stateDetail.ForeColor = Theme.Muted;

        switch (state)
        {
            case ViewState.Disconnected:
                stateTitle.Text = text.T("Not connected to {0}", LocationPath.Alias);
                statePath.Text = LocationPath.Path;
                statePath.Visible = true;
                stateDetail.Text = text.T("Connect to browse this server folder.");
                stateDetail.Visible = true;
                primaryActionButton.Text = text.T("Connect");
                primaryActionButton.AccessibleName = text.T("Connect");
                primaryActionButton.Visible = true;
                primaryActionButton.Enabled = true;
                secondaryActionButton.Visible = false;
                stateActions.Visible = true;
                break;

            case ViewState.Expired:
                stateTitle.Text = text.T("Connection to {0} expired", LocationPath.Alias);
                statePath.Text = LocationPath.Path;
                statePath.Visible = true;
                stateDetail.Text = text.T("Check your network and reconnect to return to this folder.");
                stateDetail.Visible = true;
                primaryActionButton.Text = text.T("Reconnect");
                primaryActionButton.AccessibleName = text.T("Reconnect");
                primaryActionButton.Visible = true;
                primaryActionButton.Enabled = true;
                secondaryActionButton.Visible = false;
                stateActions.Visible = true;
                break;

            case ViewState.Busy:
                stateTitle.Text = text.T("Loading {0}...", LocationPath.Path);
                statePath.Text = "";
                statePath.Visible = false;
                stateDetail.Text = "";
                stateDetail.Visible = false;
                primaryActionButton.Visible = false;
                secondaryActionButton.Visible = false;
                stateActions.Visible = false;
                break;

            case ViewState.Error:
                stateTitle.Text = text.T("Could not open server folder");
                statePath.Text = DisplayPath;
                statePath.Visible = true;
                stateDetail.Text = errorMessageBuilder?.Invoke() ?? text.T("Could not open server folder");
                stateDetail.Visible = true;
                primaryActionButton.Text = text.T("Retry");
                primaryActionButton.AccessibleName = text.T("Retry");
                primaryActionButton.Visible = true;
                primaryActionButton.Enabled = true;
                bool canGoUp = !string.Equals(SftpPath.Parent(LocationPath.Path), LocationPath.Path, StringComparison.Ordinal);
                secondaryActionButton.Text = text.T("Go up");
                secondaryActionButton.AccessibleName = text.T("Go up");
                secondaryActionButton.Visible = canGoUp;
                secondaryActionButton.Enabled = canGoUp;
                stateActions.Visible = true;
                break;
        }

        LayoutStatePanel();
    }

    private void UpdateIdentityStripAppearance()
    {
        Color stripBack = ComputeReadableTint(Theme.Surface, Theme.Accent, Theme.IsDark ? 0.16 : 0.08);
        Color accentStripe = state switch
        {
            ViewState.Connected or ViewState.Busy => Theme.Accent,
            ViewState.Error or ViewState.Expired => Theme.ErrorText,
            _ => Theme.Border
        };
        Color glyphColor = state switch
        {
            ViewState.Connected or ViewState.Busy => EnsureContrast(Theme.Accent, stripBack, 3.0, Theme.Text),
            ViewState.Error or ViewState.Expired => EnsureContrast(Theme.ErrorText, stripBack, 3.0, Theme.Text),
            _ => EnsureContrast(Theme.Muted, stripBack, 3.0, Theme.Text)
        };
        Color divider = Mix(Theme.Border, Theme.Accent, Theme.IsDark ? 0.35 : 0.22);

        identityStrip.BackColor = stripBack;
        identityStrip.AccentStripeColor = accentStripe;
        identityStrip.GlyphColor = glyphColor;
        identityStrip.DividerColor = divider;

        string serverTitle = text.T("Server · {0}", LocationPath.Alias);
        serverLabel.Text = serverTitle;
        serverLabel.AccessibleName = serverTitle;
        serverLabel.BackColor = stripBack;
        serverLabel.ForeColor = Theme.Text;
        tips.SetToolTip(serverLabel, DisplayPath);

        string stateText = state switch
        {
            ViewState.Connected => text.T("Connected"),
            ViewState.Busy => text.T("Loading..."),
            ViewState.Expired => text.T("Connection expired"),
            ViewState.Error => text.T("Error"),
            _ => text.T("Disconnected")
        };

        Color pillBack = state switch
        {
            ViewState.Error or ViewState.Expired => Mix(stripBack, Theme.ErrorText, Theme.IsDark ? 0.24 : 0.12),
            ViewState.Connected or ViewState.Busy => Mix(stripBack, Theme.Accent, Theme.IsDark ? 0.24 : 0.12),
            _ => Mix(stripBack, Theme.Border, Theme.IsDark ? 0.35 : 0.30)
        };
        Color pillBorder = state switch
        {
            ViewState.Error or ViewState.Expired => Mix(stripBack, Theme.ErrorText, 0.55),
            ViewState.Connected or ViewState.Busy => Mix(stripBack, Theme.Accent, 0.45),
            _ => Theme.Border
        };
        Color pillText = state switch
        {
            ViewState.Error or ViewState.Expired => EnsureContrast(Theme.ErrorText, pillBack, 4.5, Theme.Text),
            ViewState.Disconnected => EnsureContrast(Theme.Muted, pillBack, 4.5, Theme.Text),
            _ => EnsureContrast(Theme.Text, pillBack, 4.5, Theme.Text)
        };

        statePill.Text = stateText;
        statePill.AccessibleName = text.T("Connection state: {0}", stateText);
        statePill.BackColor = stripBack;
        statePill.PillFillColor = pillBack;
        statePill.PillBorderColor = pillBorder;
        statePill.ForeColor = pillText;


        AccessibleName = text.T("Remote server browser: {0}", LocationPath.Alias);

        LayoutIdentityStrip();
        identityStrip.Invalidate();
    }


    internal long? SelectedBytes()
    {
        if (!CanTransfer || listView.SelectedIndices.Count == 0) return null;
        long size = 0;
        foreach (int index in listView.SelectedIndices)
        {
            var entry = visibleEntries[index];
            if (entry.IsLink || entry.IsDirectory || entry.Size < 0 || long.MaxValue - size < entry.Size) return null;
            size += entry.Size;
        }
        return size;
    }

    internal bool HasTransferableSelection()
    {
        if (listView.SelectedIndices.Count == 0) return false;
        foreach (int index in listView.SelectedIndices)
            if (visibleEntries[index].IsLink) return false;
        return true;
    }

    private void LayoutIdentityStrip()
    {
        if (IsDisposed || Disposing) return;

        bool narrow = identityStrip.ClientSize.Width < Scale(360);
        int padX = Scale(narrow ? 4 : 8);
        int padY = Scale(5);
        int gap = Scale(narrow ? 3 : 6);
        int accentW = Scale(3);
        int glyphSize = Scale(16);
        int dividerH = Math.Max(1, Scale(1));
        int width = Math.Max(Scale(120), identityStrip.ClientSize.Width);

        Font headingFont = titleFont ?? Font;
        Size pillSize = statePill.MeasurePreferred(stateBadgeFont ?? Font, DeviceDpi);
        serverLabel.Text = narrow ? LocationPath.Alias : serverLabel.AccessibleName;
        int fixedLeft = accentW + padX + glyphSize + gap;
        int lineH = Math.Max(headingFont.Height, Scale(16));
        int contentH = Math.Max(lineH, pillSize.Height) + padY * 2;
        if (identityStrip.Height != contentH + dividerH) identityStrip.Height = contentH + dividerH;
        int btnX = width - padX;
        int maxPillW = Math.Max(Scale(44), btnX - fixedLeft - gap * 2 - Scale(38));
        int pillW = Math.Min(pillSize.Width, maxPillW);
        int titleMeasureW = TextRenderer.MeasureText(serverLabel.Text, headingFont, Size.Empty,
            TextFormatFlags.SingleLine | TextFormatFlags.NoPrefix).Width + Scale(4);
        int maxTitleW = Math.Max(Scale(36), btnX - fixedLeft - gap - pillW - gap);
        int titleW = Math.Min(titleMeasureW, maxTitleW);

        int titleY = (contentH - lineH) / 2;
        serverLabel.Bounds = new Rectangle(fixedLeft, titleY, titleW, lineH);

        int pillX = serverLabel.Right + gap;
        int pillY = (contentH - pillSize.Height) / 2;
        statePill.Bounds = new Rectangle(pillX, pillY, Math.Max(0, Math.Min(pillW, btnX - gap - pillX)), pillSize.Height);

        identityStrip.GlyphBounds = new Rectangle(accentW + padX, (contentH - glyphSize) / 2, glyphSize, glyphSize);
        identityStrip.AccentStripeWidth = accentW;
    }

    private void LayoutStatePanel()
    {
        if (IsDisposed || Disposing || !statePanel.Visible) return;

        int pad = Scale(20);
        int maxTextWidth = Math.Max(Scale(140), Math.Min(Scale(440), statePanel.ClientSize.Width - pad * 2));
        stateTitle.MaximumSize = new Size(maxTextWidth, 0);
        statePath.MaximumSize = new Size(maxTextWidth, 0);
        stateDetail.MaximumSize = new Size(maxTextWidth, 0);
        stateActions.MaximumSize = new Size(maxTextWidth, 0);

        stateTitle.Margin = new Padding(0, 0, 0, Scale(6));
        statePath.Margin = new Padding(0, 0, 0, Scale(6));
        stateDetail.Margin = new Padding(0, 0, 0, Scale(12));

        int buttonPadX = Scale(12), buttonPadY = Scale(5);
        primaryActionButton.Padding = new Padding(buttonPadX, buttonPadY, buttonPadX, buttonPadY);
        primaryActionButton.Margin = new Padding(Scale(4));
        secondaryActionButton.Padding = new Padding(buttonPadX, buttonPadY, buttonPadX, buttonPadY);
        secondaryActionButton.Margin = new Padding(Scale(4));

        stateCard.PerformLayout();
        Size preferred = stateCard.GetPreferredSize(new Size(maxTextWidth, 0));
        int x = Math.Max(pad, (statePanel.ClientSize.Width - preferred.Width) / 2);
        int y = Math.Max(pad, (statePanel.ClientSize.Height - preferred.Height) / 2 - Scale(8));
        stateCard.Location = new Point(x, y);
    }

    private void FitColumns()
    {
        if (IsDisposed || Disposing || sizingColumns || userResizedColumns || !listView.Visible || !listView.IsHandleCreated || listView.ClientSize.Width <= 0) return;
        sizingColumns = true;
        try
        {
            int available = Math.Max(Scale(140), listView.ClientSize.Width - Scale(4));
            var (nameW, sizeW, modW) = ShellViewHost.ComparisonWidths(available, DeviceDpi);

            if (colName.Width != nameW) colName.Width = nameW;
            if (colSize.Width != sizeW) colSize.Width = sizeW;
            if (colModified.Width != modW) colModified.Width = modW;
        }
        finally
        {
            sizingColumns = false;
        }
    }

    private void OnPrimaryActionClicked()
    {
        Activated?.Invoke();
        if (state is ViewState.Disconnected or ViewState.Expired)
            ConnectRequested?.Invoke();
        else if (state == ViewState.Error)
            Reload();
    }

    private void OnListSelectionChanged(object? sender, EventArgs e)
    {
        if (updatingList || IsDisposed || Disposing) return;
        SelectionChanged?.Invoke();
    }

    private void OnListColumnClick(object? sender, ColumnClickEventArgs e)
    {
        Activated?.Invoke();
        if (e.Column == sortColumn)
        {
            sortDescending = !sortDescending;
        }
        else
        {
            sortColumn = e.Column;
            sortDescending = e.Column != 0;
        }
        if (state == ViewState.Connected)
        {
            PopulateListView(null, SelectedNames(), CurrentFocusedItemName(), sort: true);
        }
        else
            ApplyHeaderSortArrow();
    }

    private void OpenAt(Point location, bool newTab)
    {
        var hit = listView.HitTest(location);
        if (hit.Item?.Tag is not SftpEntry entry) return;
        Activated?.Invoke();
        if (!hit.Item.Selected)
        {
            listView.SelectedIndices.Clear();
            hit.Item.Selected = true;
            hit.Item.Focused = true;
        }
        ActivateEntry(entry, newTab);
    }

    private void OnListMouseUp(object? sender, MouseEventArgs e)
    {
        if (e.Button != MouseButtons.Middle) return;
        Activated?.Invoke();
        var hit = listView.HitTest(e.Location);
        if (hit.Item?.Tag is SftpEntry { IsDirectory: true, IsLink: false } directory)
            NewTabRequested?.Invoke(SftpPath.Join(LocationPath.Path, directory.Name));
    }

    private void OnListKeyDown(object? sender, KeyEventArgs e)
    {
        ServerAction? command = e.KeyData switch
        {
            Keys.Control | Keys.Shift | Keys.N => ServerAction.NewFolder,
            Keys.Control | Keys.Shift | Keys.OemPeriod => ServerAction.ToggleDotfiles,
            Keys.F2 => ServerAction.Rename,
            Keys.F4 when !InTrash && SelectedEntry is { IsDirectory: false, IsLink: false } => ServerAction.EditText,
            Keys.Delete => ServerAction.Trash,
            Keys.Shift | Keys.Delete => ServerAction.Delete,
            Keys.Control | Keys.Z => ServerAction.Undo,
            Keys.Control | Keys.X => ServerAction.Cut,
            Keys.Control | Keys.C => ServerAction.Copy,
            Keys.Control | Keys.V => ServerAction.Paste,
            Keys.Escape when Connection?.PendingChange != null => ServerAction.Cancel,
            _ => null
        };
        if (command.HasValue)
        {
            e.SuppressKeyPress = true;
            Activated?.Invoke();
            if (CanTransfer) FileActionRequested?.Invoke(command.Value);
            return;
        }
        if (e.KeyCode == Keys.Enter)
        {
            if (e.Control && !e.Alt && !e.Shift)
            {
                foreach (int index in listView.SelectedIndices)
                {
                    if (visibleEntries[index] is { IsDirectory: true, IsLink: false } directory)
                        NewTabRequested?.Invoke(SftpPath.Join(LocationPath.Path, directory.Name));
                }
                e.Handled = true;
                e.SuppressKeyPress = true;
                return;
            }
            if (!e.Control && !e.Alt && !e.Shift)
            {
                if (listView.SelectedIndices.Count == 1)
                    ActivateEntry(visibleEntries[listView.SelectedIndices[0]], openInNewTab: false);
                else if (HasTransferableSelection() && Connection is { IsConnected: true })
                    TransferRequested?.Invoke();
                e.Handled = true;
                e.SuppressKeyPress = true;
                return;
            }
        }
        else if (e.KeyCode == Keys.Back && e.Modifiers == Keys.None)
        {
            GoUp();
            e.Handled = true;
            e.SuppressKeyPress = true;
        }
        else if (e.KeyCode == Keys.F5 && e.Modifiers == Keys.None)
        {
            Reload();
            e.Handled = true;
            e.SuppressKeyPress = true;
        }
        else if (e.KeyData == (Keys.Control | Keys.A))
        {
            SelectAllItems();
            e.Handled = true;
            e.SuppressKeyPress = true;
        }
    }

    private void OnListItemDrag(object? sender, ItemDragEventArgs e)
    {
        Activated?.Invoke();
        if (state != ViewState.Connected || Connection is not { IsConnected: true }) return;
        IReadOnlyList<string> paths = SelectedPaths;
        if (paths.Count > 0) DragRequested?.Invoke(paths);
    }

    private void ActivateEntry(SftpEntry entry, bool openInNewTab)
    {
        // Remote symbolic links are never followed for transfers or recursive traversal.
        if (entry.IsLink) return;
        if (Connection is not { IsConnected: true } site) return;

        if (entry.IsDirectory)
        {
            string full = SftpPath.Join(LocationPath.Path, entry.Name);
            if (openInNewTab) NewTabRequested?.Invoke(full);
            else _ = LoadAsync(site, full, selectName: null, remember: true);
        }
        else if (InTrash) TransferRequested?.Invoke();
        else EditRequested?.Invoke(entry);
    }

    private void SelectAllItems()
    {
        if (listView.Items.Count == 0) return;
        updatingList = true;
        try
        {
            listView.BeginUpdate();
            for (int i = 0; i < visibleEntries.Count; i++) listView.SelectedIndices.Add(i);
        }
        finally
        {
            listView.EndUpdate();
            updatingList = false;
        }
        SelectionChanged?.Invoke();
    }

    private string? CurrentFocusedItemName() =>
        listView.FocusedItem?.Tag is SftpEntry focused ? focused.Name
        : listView.SelectedIndices.Count > 0 ? visibleEntries[listView.SelectedIndices[0]].Name : null;

    private int CompareEntries(SftpEntry left, SftpEntry right)
    {
        if (left.IsDirectory != right.IsDirectory) return left.IsDirectory ? -1 : 1;

        int result = sortColumn switch
        {
            1 => CompareEntrySizes(left, right),
            2 => left.ModifiedUtc.CompareTo(right.ModifiedUtc),
            _ => CompareEntryNames(left.Name, right.Name)
        };
        if (result == 0) result = CompareEntryNames(left.Name, right.Name);
        return sortDescending ? -result : result;
    }

    private static int CompareEntrySizes(SftpEntry left, SftpEntry right)
    {
        if (left.IsDirectory && right.IsDirectory) return 0;
        long leftSize = left.IsLink ? -1 : Math.Max(0, left.Size);
        long rightSize = right.IsLink ? -1 : Math.Max(0, right.Size);
        return leftSize.CompareTo(rightSize);
    }

    private static int CompareEntryNames(string left, string right)
    {
        int logical = StrCmpLogicalW(left, right);
        return logical != 0 ? logical : string.CompareOrdinal(left, right);
    }

    private string FormatEntrySize(SftpEntry entry)
    {
        if (entry.IsLink) return text.T("Link");
        if (entry.IsDirectory) return "";
        // The native Shell Size column rounds up to KB. Keep exact bytes in the tooltip.
        var label = new System.Text.StringBuilder(48);
        return StrFormatKBSizeW(Math.Max(0, entry.Size), label, (uint)label.Capacity) == 0
            ? ExplorerPane.FormatSize(Math.Max(0, entry.Size)) : label.ToString();
    }

    [DllImport("shlwapi.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
    private static extern nint StrFormatKBSizeW(long size, System.Text.StringBuilder buffer, uint capacity);

    private static string FormatEntryModified(SftpEntry entry, CultureInfo culture)
    {
        if (entry.ModifiedUtc == default || entry.ModifiedUtc == DateTime.UnixEpoch) return "";
        return DateTime.SpecifyKind(entry.ModifiedUtc, DateTimeKind.Utc).ToLocalTime().ToString("g", culture);
    }

    private int IconIndexFor(SftpEntry entry)
    {
        if (entry.IsLink) return entry.IsDirectory ? IconLinkFolder : IconLinkFile;
        if (entry.IsDirectory) return IconFolder;
        int dot = entry.Name.LastIndexOf('.');
        if (dot <= 0) return IconFile;
        var extension = entry.Name.AsSpan(dot);
        if (extension.Length is < 2 or > 24) return IconFile;
        if (fileTypes.GetAlternateLookup<ReadOnlySpan<char>>().TryGetValue(extension, out int image)) return image;
        if (fileTypes.Count >= 96 || !IsHandleCreated) return IconFile;
        foreach (char c in extension[1..])
            if (!char.IsAsciiLetterOrDigit(c) && c is not ('_' or '-' or '+')) return IconFile;
        string key = extension.ToString();
        fileTypes.Add(key, IconFile);
        queuedTypes.Add(key);
        // Batch all new extensions from one paint. Don't block a virtual-list callback on the Shell.
        if (!loadingTypes)
        {
            loadingTypes = true;
            BeginInvoke(LoadTypes);
        }
        return IconFile;
    }

    private async void LoadTypes()
    {
        while (!IsDisposed && queuedTypes.Count > 0 && smallIcons is { } images)
        {
            var batch = queuedTypes.ToArray();
            queuedTypes.Clear();
            var types = await AddressShellIcons.LoadFileTypes(batch);
            try
            {
                if (smallIcons != images) continue; // DPI changed or tab closed.
                for (int i = 0; i < types.Length; i++)
                {
                    if (types[i] is not { } icon) continue;
                    int index = images.Images.Count;
                    AddIcon(images, icon);
                    fileTypes[batch[i]] = index;
                }
                Array.Clear(rowCache);
                listView.Invalidate();
            }
            finally { foreach (var icon in types) icon?.Dispose(); }
        }
        loadingTypes = false;
    }

    private void RebuildFonts()
    {
        float basePoints = Font.SizeInPoints;

        var nextTitle = new Font(Theme.TitleFace, basePoints);
        var nextHeading = new Font(Theme.TitleFace, basePoints + 1f);
        var nextBadge = new Font(Theme.UiFace, Math.Max(7.5f, basePoints - 1f));

        serverLabel.Font = nextTitle;
        stateTitle.Font = nextHeading;
        statePill.Font = nextBadge;

        titleFont?.Dispose();
        titleFont = nextTitle;
        stateHeadingFont?.Dispose();
        stateHeadingFont = nextHeading;
        stateBadgeFont?.Dispose();
        stateBadgeFont = nextBadge;

        var (face, points) = Theme.ListFont ?? Theme.SystemListFont();
        if (ownedListFont?.Name == face && Math.Abs(ownedListFont.SizeInPoints - points) < .01f) return;
        var nextListFont = new Font(face, points);
        listView.Font = nextListFont;
        ownedListFont?.Dispose();
        ownedListFont = nextListFont;
    }

    internal void SetDetailsAppearance(bool showLines, bool spacious)
    {
        separators = showLines;
        if (listView.IsHandleCreated) ApplyListLines();
        if (comfortable == spacious) return;
        comfortable = spacious;
        RebuildIcons();
    }

    private bool applyingLines;
    private void ApplyListLines()
    {
        if (applyingLines) return;
        applyingLines = true;
        try
        {
            nint list = listView.Handle;
            ShellViewHost.ApplyDetailsLines(list, SendMessage(list, 0x101F, 0, 0), separators);
        }
        finally { applyingLines = false; }
    }

    private static void AddIcon(ImageList images, Bitmap icon)
    {
        var size = images.ImageSize;
        using var cell = new Bitmap(size.Width, size.Height);
        using (var g = Graphics.FromImage(cell))
            g.DrawImage(icon, new Rectangle(0, (size.Height - size.Width) / 2, size.Width, size.Width));
        images.Images.Add(cell);
    }

    private void RebuildIcons()
    {
        int size = Math.Clamp(Scale(16), 16, 48);
        int height = comfortable ? Scale(28) : size;
        var next = new ImageList { ColorDepth = ColorDepth.Depth32Bit, ImageSize = new Size(size, height) };
        _ = next.Handle; // Add copies into the native list immediately; release the source bitmaps here.
        void Add(Bitmap glyph) { using (glyph) AddIcon(next, glyph); }
        Add(DrawFolderBitmap(size, link: false));
        Add(DrawFileBitmap(size, link: false));
        Add(DrawFolderBitmap(size, link: true));
        Add(DrawFileBitmap(size, link: true));
        fileTypes.Clear();
        queuedTypes.Clear();
        Array.Clear(rowCache);

        var previous = smallIcons;
        listView.SmallImageList = next;
        smallIcons = next;
        previous?.Dispose();
    }

    private static Bitmap DrawFolderBitmap(int size, bool link)
    {
        var bitmap = new Bitmap(size, size);
        using var g = Graphics.FromImage(bitmap);
        g.SmoothingMode = SmoothingMode.AntiAlias;
        float s = size / 16f;
        using var back = new SolidBrush(Color.FromArgb(205, 145, 36));
        using var front = new SolidBrush(Color.FromArgb(245, 192, 66));
        g.FillRectangle(back, 1.5f * s, 3f * s, 6f * s, 3.5f * s);
        g.FillRectangle(back, 1.5f * s, 5f * s, 13f * s, 8.5f * s);
        g.FillRectangle(front, 1.5f * s, 6f * s, 13f * s, 7.5f * s);
        if (link) DrawLinkOverlay(g, size);
        return bitmap;
    }

    private static Bitmap DrawFileBitmap(int size, bool link)
    {
        var bitmap = new Bitmap(size, size);
        using var g = Graphics.FromImage(bitmap);
        g.SmoothingMode = SmoothingMode.AntiAlias;
        float s = size / 16f;
        float stroke = Math.Max(1f, s);

        {
            using var page = new GraphicsPath();
            page.AddPolygon(
            [
                new PointF(3f * s, 1.5f * s),
                new PointF(9.5f * s, 1.5f * s),
                new PointF(13f * s, 5f * s),
                new PointF(13f * s, 14.5f * s),
                new PointF(3f * s, 14.5f * s)
            ]);
            using var fill = new SolidBrush(Theme.Surface);
            using var border = new Pen(Theme.Muted, stroke);
            g.FillPath(fill, page);
            g.DrawPath(border, page);
            g.DrawLine(border, 9.5f * s, 1.5f * s, 9.5f * s, 5f * s);
            g.DrawLine(border, 9.5f * s, 5f * s, 13f * s, 5f * s);

            Color lineColor = Mix(Theme.Muted, Theme.Surface, 0.35);
            using var linePen = new Pen(lineColor, stroke);
            g.DrawLine(linePen, 5f * s, 7.8f * s, 11f * s, 7.8f * s);
            g.DrawLine(linePen, 5f * s, 10.4f * s, 10f * s, 10.4f * s);
        }

        if (link) DrawLinkOverlay(g, size);
        return bitmap;
    }

    private static void DrawLinkOverlay(Graphics g, int size)
    {
        float s = size / 16f;
        float box = 6.5f * s;
        float x = 1f * s;
        float y = size - box - 1f * s;
        using var bg = new SolidBrush(Theme.Surface);
        using var border = new Pen(Theme.Muted, Math.Max(1f, 0.9f * s));
        using var arrow = new Pen(Theme.Accent, Math.Max(1.1f, 1.1f * s));
        g.FillRectangle(bg, x, y, box, box);
        g.DrawRectangle(border, x, y, box, box);
        g.DrawLine(arrow, x + 1.5f * s, y + box - 1.5f * s, x + box - 1.5f * s, y + 1.5f * s);
        g.DrawLine(arrow, x + box - 4f * s, y + 1.5f * s, x + box - 1.5f * s, y + 1.5f * s);
        g.DrawLine(arrow, x + box - 1.5f * s, y + 1.5f * s, x + box - 1.5f * s, y + 4f * s);
    }

    private void ApplyHeaderSortArrow()
    {
        if (!listView.IsHandleCreated) return;
        nint header = SendMessage(listView.Handle, LvmGetHeader, 0, 0);
        if (header == 0) return;

        for (int i = 0; i < listView.Columns.Count; i++)
        {
            var item = new HdItem { Mask = HdiFormat };
            if (SendMessage(header, HdmGetItem, i, ref item) == 0) continue;
            item.Format &= ~(HdfSortUp | HdfSortDown);
            if (i == sortColumn) item.Format |= sortDescending ? HdfSortDown : HdfSortUp;
            SendMessage(header, HdmSetItem, i, ref item);
        }
    }

    private void BindActivation(Control control)
    {
        control.Enter += (_, _) => Activated?.Invoke();
        control.MouseDown += (_, _) => Activated?.Invoke();
        foreach (Control child in control.Controls) BindActivation(child);
    }

    private int Scale(int value) => Math.Max(1, (int)Math.Round(value * DeviceDpi / 96d));

    private static Color Mix(Color background, Color foreground, double amount) => Color.FromArgb(
        (int)Math.Round(background.R + (foreground.R - background.R) * amount),
        (int)Math.Round(background.G + (foreground.G - background.G) * amount),
        (int)Math.Round(background.B + (foreground.B - background.B) * amount));

    private static Color ComputeReadableTint(Color surface, Color accent, double amount)
    {
        for (double ratio = amount; ratio >= 0; ratio -= 0.02)
        {
            Color candidate = Mix(surface, accent, ratio);
            if (PaletteGenerator.Contrast(Theme.Text, candidate) >= 4.5) return candidate;
        }
        return surface;
    }

    private static Color EnsureContrast(Color preferred, Color background, double minimumRatio, Color fallback) =>
        PaletteGenerator.Contrast(preferred, background) >= minimumRatio ? preferred : fallback;

    private const int LvmGetHeader = 0x101F;
    private const int HdmGetItem = 0x120B;
    private const int HdmSetItem = 0x120C;
    private const uint HdiFormat = 0x0004;
    private const int HdfSortDown = 0x0200;
    private const int HdfSortUp = 0x0400;

    [StructLayout(LayoutKind.Sequential)]
    private struct HdItem
    {
        public uint Mask;
        public int Cxy;
        public nint Text;
        public nint Bitmap;
        public int TextMax;
        public int Format;
        public nint LParam;
        public int Image;
        public int Order;
        public uint Type;
        public nint Filter;
        public uint State;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct NativeRect
    {
        public int Left, Top, Right, Bottom;
    }

    [DllImport("shlwapi.dll", CharSet = CharSet.Unicode)]
    private static extern int StrCmpLogicalW(string left, string right);

    [DllImport("user32.dll", EntryPoint = "SendMessageW")]
    private static extern nint SendMessage(nint window, int message, nint wParam, nint lParam);

    [DllImport("user32.dll", EntryPoint = "SendMessageW")]
    private static extern nint SendMessage(nint window, int message, nint wParam, ref HdItem lParam);

    [DllImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool GetWindowRect(nint window, out NativeRect rect);

    // Compact tinted top strip painting the left accent bar, vector server glyph, and bottom divider.
    private sealed class IdentityStripPanel : Panel
    {
        [DesignerSerializationVisibility(DesignerSerializationVisibility.Hidden)]
        internal Color AccentStripeColor { get; set; } = Theme.Border;

        [DesignerSerializationVisibility(DesignerSerializationVisibility.Hidden)]
        internal Color GlyphColor { get; set; } = Theme.Muted;

        [DesignerSerializationVisibility(DesignerSerializationVisibility.Hidden)]
        internal Color DividerColor { get; set; } = Theme.Border;

        [DesignerSerializationVisibility(DesignerSerializationVisibility.Hidden)]
        internal Rectangle GlyphBounds { get; set; }

        [DesignerSerializationVisibility(DesignerSerializationVisibility.Hidden)]
        internal int AccentStripeWidth { get; set; } = 3;

        public IdentityStripPanel()
        {
            SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint
                | ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw, true);
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            base.OnPaint(e);
            if (ClientSize.Width <= 0 || ClientSize.Height <= 0) return;

            int dividerH = Math.Max(1, (int)Math.Round(DeviceDpi / 96d));
            using (var stripe = new SolidBrush(AccentStripeColor))
                e.Graphics.FillRectangle(stripe, 0, 0, AccentStripeWidth, ClientSize.Height - dividerH);

            using (var divider = new SolidBrush(DividerColor))
                e.Graphics.FillRectangle(divider, 0, ClientSize.Height - dividerH, ClientSize.Width, dividerH);

            if (GlyphBounds.Width > 0 && GlyphBounds.Height > 0)
                PaintServerGlyph(e.Graphics, GlyphBounds, GlyphColor);
        }

        private static void PaintServerGlyph(Graphics g, Rectangle bounds, Color color)
        {
            var smoothing = g.SmoothingMode;
            g.SmoothingMode = SmoothingMode.AntiAlias;
            float s = bounds.Width / 16f;
            float stroke = Math.Max(1.1f, 1.2f * s);
            float x = bounds.X + 1.5f * s;
            float w = bounds.Width - 3f * s;
            float unitH = 5.2f * s;
            float topY = bounds.Y + 2f * s;
            float botY = bounds.Y + 8.8f * s;
            float dot = Math.Max(1.5f, 1.6f * s);

            using var pen = new Pen(color, stroke);
            using var dotBrush = new SolidBrush(color);
            DrawRoundedRect(g, pen, x, topY, w, unitH, 1.4f * s);
            DrawRoundedRect(g, pen, x, botY, w, unitH, 1.4f * s);
            g.FillEllipse(dotBrush, x + 2.2f * s, topY + (unitH - dot) / 2f, dot, dot);
            g.FillEllipse(dotBrush, x + 2.2f * s, botY + (unitH - dot) / 2f, dot, dot);
            g.DrawLine(pen, x + 6f * s, topY + unitH / 2f, x + w - 2.2f * s, topY + unitH / 2f);
            g.DrawLine(pen, x + 6f * s, botY + unitH / 2f, x + w - 2.2f * s, botY + unitH / 2f);
            g.SmoothingMode = smoothing;
        }

        private static void DrawRoundedRect(Graphics g, Pen pen, float x, float y, float w, float h, float r)
        {
            float d = Math.Min(r * 2f, Math.Min(w, h));
            using var path = new GraphicsPath();
            path.AddArc(x, y, d, d, 180, 90);
            path.AddArc(x + w - d, y, d, d, 270, 90);
            path.AddArc(x + w - d, y + h - d, d, d, 0, 90);
            path.AddArc(x, y + h - d, d, d, 90, 90);
            path.CloseFigure();
            g.DrawPath(pen, path);
        }
    }

    // Text-first state pill so connection state never relies on color alone.
    private sealed class StatePillLabel : Control
    {
        [DesignerSerializationVisibility(DesignerSerializationVisibility.Hidden)]
        internal Color PillFillColor { get; set; } = Theme.Surface;

        [DesignerSerializationVisibility(DesignerSerializationVisibility.Hidden)]
        internal Color PillBorderColor { get; set; } = Theme.Border;

        public StatePillLabel()
        {
            SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint
                | ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw, true);
        }

        internal Size MeasurePreferred(Font font, int dpi)
        {
            int padX = Math.Max(6, (int)Math.Round(7 * dpi / 96d));
            int padY = Math.Max(2, (int)Math.Round(2 * dpi / 96d));
            Size textSize = TextRenderer.MeasureText(Text, font, Size.Empty,
                TextFormatFlags.SingleLine | TextFormatFlags.NoPrefix | TextFormatFlags.NoPadding);
            return new Size(textSize.Width + padX * 2, textSize.Height + padY * 2);
        }

        protected override void OnTextChanged(EventArgs e)
        {
            base.OnTextChanged(e);
            Invalidate();
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            base.OnPaint(e);
            if (ClientSize.Width < 4 || ClientSize.Height < 4) return;

            var bounds = new Rectangle(0, 0, ClientSize.Width - 1, ClientSize.Height - 1);
            int diameter = Math.Min(Math.Min(bounds.Width, bounds.Height), Math.Max(6, (int)Math.Round(10 * DeviceDpi / 96d)));
            if (diameter <= 0) return;
            using var path = new GraphicsPath();
            path.AddArc(bounds.Left, bounds.Top, diameter, diameter, 180, 90);
            path.AddArc(bounds.Right - diameter, bounds.Top, diameter, diameter, 270, 90);
            path.AddArc(bounds.Right - diameter, bounds.Bottom - diameter, diameter, diameter, 0, 90);
            path.AddArc(bounds.Left, bounds.Bottom - diameter, diameter, diameter, 90, 90);
            path.CloseFigure();

            var smoothing = e.Graphics.SmoothingMode;
            e.Graphics.SmoothingMode = SmoothingMode.AntiAlias;
            using (var fill = new SolidBrush(PillFillColor)) e.Graphics.FillPath(fill, path);
            using (var border = new Pen(PillBorderColor)) e.Graphics.DrawPath(border, path);
            e.Graphics.SmoothingMode = smoothing;

            TextRenderer.DrawText(e.Graphics, Text, Font, ClientRectangle, ForeColor,
                TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter
                | TextFormatFlags.SingleLine | TextFormatFlags.EndEllipsis | TextFormatFlags.NoPrefix);
        }
    }

    // Native double-buffered details ListView that draws centered empty/no-match text directly
    // below the header so DropSurface remains unobstructed for dropping files into empty folders.
    private sealed class RemoteListView : ListView
    {
        private const int WmPaint = 0x000F;
        private const int WmPrintClient = 0x0318;

        [DesignerSerializationVisibility(DesignerSerializationVisibility.Hidden)]
        internal string EmptyOverlayText { get; set; } = "";

        private readonly SftpBrowser owner;
        public RemoteListView(SftpBrowser owner)
        {
            this.owner = owner;
            DoubleBuffered = true;
        }

        protected override void OnResize(EventArgs e)
        {
            base.OnResize(e);
            if (Items.Count == 0 && EmptyOverlayText.Length > 0) Invalidate();
        }

        protected override void WndProc(ref Message m)
        {
            // Use the native click position, not the cursor location at mouse-up. The
            // pointer can already be over another row by the time ListView raises MouseDoubleClick.
            if (m.Msg == 0x0203) // WM_LBUTTONDBLCLK
            {
                owner.OpenAt(new Point(unchecked((int)m.LParam)), (m.WParam & 8) != 0);
                return;
            }
            base.WndProc(ref m);
            // Theme.ApplyNative on the parent can put the Explorer dividers back after tab activation.
            if (m.Msg == 0x031A && IsHandleCreated && !Disposing) owner.ApplyListLines(); // WM_THEMECHANGED
            if (m.Msg == 0x204E && m.LParam != 0 && Marshal.ReadInt32(m.LParam, 2 * IntPtr.Size) == -12)
                ShellViewHost.DrawServerRow(ref m, Handle); // OCM_NOTIFY: NM_CUSTOMDRAW
            if (m.Msg == 0x004E && m.LParam != 0 && Marshal.ReadInt32(m.LParam, 2 * IntPtr.Size) == -12)
            {
                // A themed native header otherwise paints black text on the dark list background.
                nint header = SendMessage(Handle, LvmGetHeader, 0, 0);
                if (header != 0 && Marshal.ReadIntPtr(m.LParam) == header)
                    ShellViewHost.DrawDetailsHeader(ref m, header, SendMessage(Handle, 0x0031, 0, 0));
            }
            if (m.Msg is not (WmPaint or WmPrintClient) || IsDisposed || Items.Count > 0 || EmptyOverlayText.Length == 0)
                return;

            if (m.Msg == WmPaint)
            {
                using var g = Graphics.FromHwnd(Handle);
                DrawEmptyOverlay(g);
            }
            else if (m.WParam != 0)
            {
                using var g = Graphics.FromHdc(m.WParam);
                DrawEmptyOverlay(g);
            }
        }

        private void DrawEmptyOverlay(Graphics g)
        {
            int headerHeight = HeaderHeight();
            int pad = Math.Max(12, (int)Math.Round(16 * DeviceDpi / 96d));
            var area = new Rectangle(pad, headerHeight + pad,
                Math.Max(0, ClientSize.Width - pad * 2),
                Math.Max(0, ClientSize.Height - headerHeight - pad * 2));
            if (area.Width <= 0 || area.Height <= 0) return;

            TextRenderer.DrawText(g, EmptyOverlayText, Font, area, Theme.Muted,
                TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter
                | TextFormatFlags.WordBreak | TextFormatFlags.NoPrefix);
        }

        private int HeaderHeight()
        {
            if (!IsHandleCreated) return 0;
            nint header = SendMessage(Handle, LvmGetHeader, 0, 0);
            if (header == 0 || !GetWindowRect(header, out NativeRect rect)) return 0;
            return Math.Max(0, rect.Bottom - rect.Top);
        }
    }
}

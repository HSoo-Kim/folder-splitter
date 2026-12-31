namespace QuadExplorer;

public sealed partial class ExplorerPane
{
    private readonly ToolStripButton extensionButton = new("\uE71C")
    {
        Name = "ExtensionFilter", Alignment = ToolStripItemAlignment.Right,
        Font = new Font(Theme.IconFont, 10), Overflow = ToolStripItemOverflow.Never, AutoToolTip = false
    };
    private readonly ToolStrip extensionStrip = Theme.Strip();
    private ExtensionPicker? picker;
    private Control? pickerView;
    private string? pickerLocation, displayedQuery;
    private bool syncingFilter;
    private Control? pendingView;
    private string? pendingLocation;

    private string ActiveQuery => ActiveView?.FilterText ?? ActiveRemote?.FilterText ?? "";
    private bool CanFilter => ActiveView != null || ActiveRemote?.CanTransfer == true;

    private void ConfigureExtensionFilter()
    {
        extensionStrip.Dock = DockStyle.Top;
        extensionStrip.Name = "ActiveExtensions";
        extensionStrip.Visible = false;
        extensionStrip.Padding = new Padding(6, 1, 6, 2);
        extensionButton.Click += (_, _) => ShowExtensionFilter();
        languageBindings.Add(() =>
        {
            picker?.Close();
            extensionButton.AccessibleName = text.T("Filter by extension");
            extensionButton.ToolTipText = extensionButton.AccessibleName + " (Ctrl+Shift+F)";
            extensionStrip.AccessibleName = text.T("Active extension filters");
            displayedQuery = null;
            RenderExtensions();
        });
        commands.Items.Add(extensionButton);
    }

    private void ScheduleFilter()
    {
        if (syncingFilter) return;
        filterTimer.Stop();
        pendingView = ActiveTab?.View;
        pendingLocation = CurrentPath;
        filterTimer.Start();
    }

    private bool PendingHere => filterTimer.Enabled && pendingView == ActiveTab?.View && pendingLocation == CurrentPath;

    private void SyncFolderFilter()
    {
        extensionButton.Enabled = CanFilter;
        if (picker != null && (pickerView != ActiveTab?.View || pickerLocation != CurrentPath || !CanFilter)) picker.Close();
        if (!PendingHere)
        {
            filterTimer.Stop();
            pendingView = null;
            pendingLocation = null;
            string active = ActiveQuery;
            if (filter.Text.Trim() != active)
            {
                syncingFilter = true;
                try { filter.Text = active; }
                finally { syncingFilter = false; }
            }
        }
        RenderExtensions();
    }

    internal void ShowExtensionFilter()
    {
        if (!CanFilter || FindForm() is not MainForm owner || ActiveTab?.View is not { } view) return;
        if (picker != null) { picker.Activate(); return; }
        if (PendingHere) ApplyFilter();
        var bounds = commands.Visible && extensionButton.Visible && extensionButton.Placement == ToolStripItemPlacement.Main
            ? commands.RectangleToScreen(extensionButton.Bounds) : contents.RectangleToScreen(new Rectangle(0, 0, contents.Width, 0));
        pickerView = view;
        pickerLocation = CurrentPath;
        picker = new ExtensionPicker(owner, text, FolderFilter.Parse(ActiveQuery), query =>
        {
            if (view == ActiveTab?.View && CurrentPath == pickerLocation && CanFilter) SetFolderQuery(query);
        });
        picker.FormClosed += (_, _) => { picker = null; pickerView = null; pickerLocation = null; };
        picker.Open(owner, bounds, view is ShellViewHost local ? local.GetExtensionInventoryAsync
            : _ => Task.FromResult(((SftpBrowser)view).GetExtensionInventory()));
    }

    internal void FilterBySelection(IReadOnlyList<string> extensions, bool exclude)
    {
        if (!CanFilter || extensions.Count == 0) return;
        string names = FolderFilter.Parse(PendingHere ? filter.Text : ActiveQuery).NameText;
        SetFolderQuery(FolderFilter.Format(names, exclude ? [] : extensions, exclude ? extensions : []));
    }

    private void SetFolderQuery(string query)
    {
        filter.Text = query;
        ApplyFilter();
    }

    internal bool ClearFocusedFilter()
    {
        // ToolStrip consumes Escape in its own preprocessing, before TextBox.KeyDown.
        bool editing = filter.Focused;
        if (!CanFilter || (!editing && (ActiveTab?.View?.ContainsFocus != true || ActiveQuery.Length == 0))) return false;
        SetFolderQuery("");
        if (editing) FocusFiles();
        return true;
    }

    private void RenderExtensions()
    {
        string active = ActiveQuery;
        if (displayedQuery == active) return;
        displayedQuery = active;
        var query = FolderFilter.Parse(active);
        extensionButton.Checked = query.HasExtensions;
        extensionStrip.SuspendLayout();
        try
        {
            while (extensionStrip.Items.Count != 0) extensionStrip.Items[^1].Dispose();
            extensionStrip.Visible = query.HasExtensions;
            if (!query.HasExtensions) return;
            var clear = new ToolStripButton(text.T("Clear extensions")) { Name = "ClearExtensions",
                Alignment = ToolStripItemAlignment.Right, Overflow = ToolStripItemOverflow.Never };
            clear.Click += (_, _) => SetFolderQuery(query.NameText);
            extensionStrip.Items.Add(clear);
            void Chip(string suffix, bool excluded)
            {
                string label = suffix.Length == 0 ? text.T("No extension") : suffix.ToUpperInvariant();
                string title = (excluded ? "−" : "") + label;
                string remove = text.T("Remove filter: {0}", title);
                var chip = new ToolStripButton((title.Length > 14 ? title[..13] + "…" : title).Replace("&", "&&") + "  ×")
                {
                    AccessibleName = remove, ToolTipText = remove, AutoToolTip = false,
                    Checked = true, Name = excluded ? "ExcludeExtension" : "IncludeExtension", Tag = suffix
                };
                chip.Click += (_, _) => SetFolderQuery(FolderFilter.Format(query.NameText,
                    excluded ? query.Includes : query.Includes.Where(s => s != suffix),
                    excluded ? query.Excludes.Where(s => s != suffix) : query.Excludes));
                extensionStrip.Items.Add(chip);
            }
            const int maxChips = 8;
            foreach (string s in query.Includes.Take(maxChips)) Chip(s, false);
            foreach (string s in query.Excludes.Take(maxChips - query.Includes.Length)) Chip(s, true);
            int more = query.Includes.Length + query.Excludes.Length - maxChips;
            if (more > 0) extensionStrip.Items.Add($"+{more}", null, (_, _) => ShowExtensionFilter()).ToolTipText = text.T("Filter by extension");
        }
        finally { extensionStrip.ResumeLayout(); }
    }
}

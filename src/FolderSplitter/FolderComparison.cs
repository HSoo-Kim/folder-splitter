namespace QuadExplorer;

// Compares the items directly inside two folders: what exists on one side only, and files whose
// size or modified time differ. Subfolders are compared by name only.
internal static class FolderComparison
{
    internal const int ScanLimit = 20_000;
    internal enum Kind { OnlyLeft, OnlyRight, LeftNewer, RightNewer, SizeDiffers, Different, Same }

    internal sealed record Entry(string Name, Kind Kind, FileSystemInfo? Left, FileSystemInfo? Right);
    internal sealed record Result(IReadOnlyList<Entry> Entries, bool Truncated);

    internal static Result Compare(string left, string right, int limit = ScanLimit)
    {
        var options = new EnumerationOptions { IgnoreInaccessible = true, AttributesToSkip = 0, RecurseSubdirectories = false };
        Dictionary<string, FileSystemInfo> Read(string folder, out bool truncated)
        {
            var items = new Dictionary<string, FileSystemInfo>(StringComparer.OrdinalIgnoreCase);
            foreach (var info in new DirectoryInfo(folder).EnumerateFileSystemInfos("*", options))
            {
                // Read one extra entry to distinguish reaching the cap from exceeding it.
                if (items.Count >= limit) { truncated = true; return items; }
                items.Add(info.Name, info);
            }
            truncated = false;
            return items;
        }
        var a = Read(left, out bool leftTruncated);
        var b = Read(right, out bool rightTruncated);
        var entries = new List<Entry>();
        foreach (var name in a.Keys.Union(b.Keys, StringComparer.OrdinalIgnoreCase).Order(StringComparer.CurrentCultureIgnoreCase))
        {
            a.TryGetValue(name, out var l);
            b.TryGetValue(name, out var r);
            // A missing entry is only known to be absent if its folder was scanned completely.
            if ((l is null && leftTruncated) || (r is null && rightTruncated)) continue;
            entries.Add(new Entry(l?.Name ?? r!.Name, Classify(l, r), l, r));
        }
        return new Result(entries, leftTruncated || rightTruncated);
    }

    internal static Kind Classify(FileSystemInfo? left, FileSystemInfo? right)
    {
        if (right is null) return Kind.OnlyLeft;
        if (left is null) return Kind.OnlyRight;
        if (left is DirectoryInfo != right is DirectoryInfo) return Kind.Different;
        if (left is not FileInfo l || right is not FileInfo r) return Kind.Same;
        double seconds = (l.LastWriteTimeUtc - r.LastWriteTimeUtc).TotalSeconds;
        if (Math.Abs(seconds) > 2) return seconds > 0 ? Kind.LeftNewer : Kind.RightNewer; // FAT keeps 2-second times
        return l.Length != r.Length ? Kind.SizeDiffers : Kind.Same;
    }
}

// Shows the comparison and selects the differing items in either pane.
internal sealed class CompareDialog : Form
{
    private const int DisplayLimit = 5_000;
    private readonly UiText text;
    private readonly int leftPane, rightPane, scanLimit, displayLimit;
    private readonly ListView list = new() { Dock = DockStyle.Fill, View = View.Details, FullRowSelect = true, AccessibleName = "Comparison" };
    private readonly CheckBox showSame = new() { AutoSize = true };
    private readonly Label summary = new() { Dock = DockStyle.Bottom, AutoSize = true, Padding = new Padding(10, 4, 10, 0) };
    private readonly Button selectLeft, selectRight;
    private FolderComparison.Result? result;
    private string? loadError;
    private int differingCount;
    private bool selectionInvalidated;

    internal Task Loading { get; }

    internal CompareDialog(string left, int leftPane, string right, int rightPane, UiText text,
        Func<IReadOnlyList<string>, bool> selectInLeft, Func<IReadOnlyList<string>, bool> selectInRight,
        int scanLimit = FolderComparison.ScanLimit, int displayLimit = DisplayLimit)
    {
        this.text = text;
        this.leftPane = leftPane;
        this.rightPane = rightPane;
        this.scanLimit = scanLimit;
        this.displayLimit = displayLimit;
        Text = text.T("Compare panes");
        StartPosition = FormStartPosition.CenterParent;
        ShowInTaskbar = false;
        MinimizeBox = false;
        AutoScaleMode = AutoScaleMode.Dpi;
        Size = new Size(900, 600);
        MinimumSize = new Size(600, 400);
        var top = new Label
        {
            Dock = DockStyle.Top, AutoSize = false, Height = 48, Padding = new Padding(10, 8, 10, 0), AutoEllipsis = true,
            Text = text.T("Pane {0}", leftPane) + ": " + left + "\n" + text.T("Pane {0}", rightPane) + ": " + right
        };
        list.Columns.Add(text.T("Name"), 280);
        list.Columns.Add(text.T("Pane {0}", leftPane), 200);
        list.Columns.Add(text.T("Pane {0}", rightPane), 200);
        list.Columns.Add(text.T("Result"), 160);
        showSame.Text = text.T("Show identical items");
        showSame.CheckedChanged += (_, _) => Fill();
        var buttons = new FlowLayoutPanel { Dock = DockStyle.Bottom, AutoSize = true, FlowDirection = FlowDirection.RightToLeft, Padding = new Padding(10, 6, 10, 10) };
        var close = Theme.Button(text.T("Close"), "Close", Close, 90);
        selectRight = Theme.Button(text.T("Select in pane {0}", rightPane), "Select in right pane", () => SelectDifferences(true, selectInRight), 150);
        selectLeft = Theme.Button(text.T("Select in pane {0}", leftPane), "Select in left pane", () => SelectDifferences(false, selectInLeft), 150);
        foreach (var button in new[] { close, selectRight, selectLeft }) { button.Dock = DockStyle.None; button.AutoSize = true; buttons.Controls.Add(button); }
        buttons.Controls.Add(showSame);
        var body = new Panel { Dock = DockStyle.Fill, Padding = new Padding(10, 0, 10, 0) };
        body.Controls.Add(list);
        Controls.Add(body);
        Controls.Add(summary);
        Controls.Add(buttons);
        Controls.Add(top);
        CancelButton = close;
        ClientSizeChanged += (_, _) => summary.MaximumSize = new Size(ClientSize.Width, 0);
        summary.MaximumSize = new Size(ClientSize.Width, 0);
        Theme.Apply(this);
        UpdateSummary();
        selectLeft.Enabled = selectRight.Enabled = false;
        Loading = LoadAsync(left, right);
    }

    private async Task LoadAsync(string left, string right)
    {
        try { result = await Task.Run(() => FolderComparison.Compare(left, right, scanLimit)); }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or ArgumentException)
        {
            loadError = error.Message;
            if (!IsDisposed) UpdateSummary();
            return;
        }
        if (IsDisposed) return;
        differingCount = result.Entries.Count(entry => entry.Kind != FolderComparison.Kind.Same);
        Fill();
    }

    internal void InvalidateSelection()
    {
        if (selectionInvalidated) return;
        selectionInvalidated = true;
        selectLeft.Enabled = selectRight.Enabled = false;
        UpdateSummary();
    }

    private void SelectDifferences(bool right, Func<IReadOnlyList<string>, bool> select)
    {
        if (selectionInvalidated) return;
        var paths = new List<string>();
        for (int i = 0; i < list.Items.Count; i++)
        {
            if (list.Items[i].Tag is FolderComparison.Entry entry && (right ? entry.Right : entry.Left) is { } info)
                paths.Add(info.FullName);
        }
        if (paths.Count > 0 && !select(paths)) InvalidateSelection();
    }

    private void Fill()
    {
        if (result is null) return;
        bool canSelectLeft = false, canSelectRight = false;
        list.BeginUpdate();
        list.Items.Clear();
        foreach (var entry in result.Entries.Where(entry => showSame.Checked || entry.Kind != FolderComparison.Kind.Same).Take(displayLimit))
        {
            string description = entry.Kind switch
            {
                FolderComparison.Kind.OnlyLeft => text.T("Only in pane {0}", leftPane),
                FolderComparison.Kind.OnlyRight => text.T("Only in pane {0}", rightPane),
                FolderComparison.Kind.LeftNewer => text.T("Newer in pane {0}", leftPane),
                FolderComparison.Kind.RightNewer => text.T("Newer in pane {0}", rightPane),
                FolderComparison.Kind.SizeDiffers => text.T("Different size"),
                FolderComparison.Kind.Different => text.T("Folder on one side, file on the other"),
                _ => text.T("Same")
            };
            var item = new ListViewItem([entry.Name, Describe(entry.Left), Describe(entry.Right), description]);
            if (entry.Kind != FolderComparison.Kind.Same)
            {
                item.Tag = entry;
                canSelectLeft |= entry.Left is not null;
                canSelectRight |= entry.Right is not null;
            }
            list.Items.Add(item);
        }
        list.EndUpdate();
        selectLeft.Enabled = !selectionInvalidated && canSelectLeft;
        selectRight.Enabled = !selectionInvalidated && canSelectRight;
        UpdateSummary();
    }

    private void UpdateSummary()
    {
        string message = loadError ?? text.T("Comparing...");
        if (result is not null)
        {
            message = text.T("{0} of {1} items differ", differingCount, result.Entries.Count);
            if (result.Truncated)
                message = text.T("Scan limited to {0:N0} items per folder. Unverified results are omitted.", scanLimit) + "\n" + message;
            int matching = showSame.Checked ? result.Entries.Count : differingCount;
            if (list.Items.Count < matching)
                message += "\n" + text.T("Showing {0:N0} of {1:N0} results. Only displayed differences can be selected.", list.Items.Count, matching);
        }
        if (selectionInvalidated) message += "\n" + text.T("A pane has changed since this comparison. Compare the panes again.");
        summary.Text = message;
    }

    private string Describe(FileSystemInfo? info) => info switch
    {
        null => "",
        FileInfo file => ExplorerPane.FormatSize(file.Length) + "  " + file.LastWriteTime.ToString("g"),
        _ => text.T("Folder") + "  " + info.LastWriteTime.ToString("g")
    };
}

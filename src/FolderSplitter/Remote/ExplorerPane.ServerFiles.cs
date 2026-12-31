using System.Runtime.InteropServices;

namespace QuadExplorer;

internal enum ServerAction { NewFolder, Rename, Trash, Delete, Undo, Restore, Cut, Copy, Paste, Cancel, ToggleDotfiles, EditText }

// Only the current session owns the selection. The Windows clipboard carries no
// paths, credentials or serialized SSH objects, just a marker for other panes.
internal sealed record ServerSelection(SftpSite Site, string Directory, SftpEntry[] Items, bool Cut)
{
    private const string Format = "FolderSplitter.ServerSelection";
    private uint sequence;

    [DllImport("user32.dll")]
    private static extern uint GetClipboardSequenceNumber();

    internal void Copy()
    {
        var data = new DataObject();
        data.SetData(Format, false, new MemoryStream([1]));
        Clipboard.SetDataObject(data, copy: false);
        sequence = GetClipboardSequenceNumber();
    }

    internal bool Current => sequence != 0 && sequence == GetClipboardSequenceNumber() && Site.IsConnected;
}

public sealed partial class ExplorerPane
{
    private readonly ContextMenuStrip serverFileMenu = new();
    private readonly ToolStripButton serverRestore = new()
    {
        Name = "ServerRestore", Available = false, AutoToolTip = false, Overflow = ToolStripItemOverflow.Never
    };
    private readonly ToolStripButton serverFiles = new("\uE712")
    {
        Name = "ServerFiles", Available = false, Font = new Font(Theme.IconFont, 10),
        AutoToolTip = false, Overflow = ToolStripItemOverflow.Never
    };
    internal event Action<ExplorerPane, ServerAction>? ServerActionRequested;

    private void ConfigureServerFiles()
    {
        void SetCaption() => serverFiles.AccessibleName = serverFiles.ToolTipText = text.T("Server file actions");
        SetCaption();
        languageBindings.Add(SetCaption);
        serverFiles.Click += (_, _) =>
        {
            if (ActiveRemote is not { CanTransfer: true }) return;
            FocusFiles();
            serverFileMenu.Show(commands, new Point(serverFiles.Bounds.Left, serverFiles.Bounds.Bottom));
        };
        serverFileMenu.Opening += (_, e) =>
        {
            e.Cancel = ActiveRemote is not { CanTransfer: true };
            if (!e.Cancel) PopulateServerMenu(ActiveRemote!);
        };
        serverRestore.Click += (_, _) =>
        {
            if (ActiveRemote is not { InTrash: true, CanTransfer: true, Connection: { } site } browser) return;
            if (browser.AtTrashRoot) ServerActionRequested?.Invoke(this, ServerAction.Restore);
            else
            {
                string path = browser.LocationPath.Path;
                int end = path.IndexOf("/" + SftpFileOps.TrashName + "/", StringComparison.Ordinal) + 1 + SftpFileOps.TrashName.Length;
                _ = browser.LoadAsync(site, path[..end]);
            }
        };
        commands.Items.Insert(commands.Items.IndexOf(upload), serverRestore);
        commands.Items.Add(serverFiles);
    }

    internal void SetServerDotfiles(bool visible)
    {
        foreach (var tab in tabs) tab.Remote?.SetDotfiles(visible);
        if (candidates.Visible || searchCancellation != null) ScheduleSearch();
    }

    private ToolStripMenuItem ServerDotfilesItem()
    {
        var item = new ToolStripMenuItem(text.T("Show hidden server items"))
        {
            Name = "ServerDotfiles", Checked = Servers?.ShowDotfiles == true, ShortcutKeyDisplayString = "Ctrl+Shift+."
        };
        item.Click += (_, _) => ServerActionRequested?.Invoke(this, ServerAction.ToggleDotfiles);
        return item;
    }

    internal void AddSearchFolderAction(ToolStripItemCollection menu, SftpBrowser browser)
    {
        if (Servers == null || browser.Connection is not { } site || browser.InTrash) return;
        string path = browser.LocationPath.Path;
        if (site.Searches(path)) return;
        var item = new ToolStripMenuItem(text.T(path == "/" ? "Include entire server in search" : "Include current folder in search"))
        {
            Name = "ServerIncludeFolder", ToolTipText = text.T("Index names and paths on this PC: {0}", path)
        };
        item.Click += (_, _) =>
        {
            if (browser == ActiveRemote && browser.Connection == site && browser.LocationPath.Path == path)
                Servers.IncludeFolder(this, text, site, path);
        };
        menu.Add(item);
    }

    private void PopulateServerMenu(SftpBrowser browser)
    {
        var menu = serverFileMenu;
        var site = browser.Connection!;
        var location = browser.LocationPath;
        while (menu.Items.Count > 0) menu.Items[^1].Dispose();
        void Item(string key, string shortcut, bool enabled, Action action)
        {
            var item = new ToolStripMenuItem(text.T(key)) { Enabled = enabled, ShortcutKeyDisplayString = shortcut };
            item.Click += (_, _) =>
            {
                if (browser == ActiveRemote && browser.CanTransfer && browser.Connection == site && browser.LocationPath == location)
                    action();
            };
            menu.Items.Add(item);
        }
        void Command(string key, string shortcut, ServerAction action, bool enabled = true) =>
            Item(key, shortcut, enabled && site.PendingChange == null, () => ServerActionRequested?.Invoke(this, action));

        bool selected = browser.HasTransferableSelection();
        bool single = selected && browser.SelectionCount == 1;
        if (browser.TrashBatch != null) Command("Restore to original folder", "", ServerAction.Restore);
        if (single && browser.SelectedEntry!.IsDirectory)
        {
            Item("Open", "Enter", true, () => browser.OpenSelection(false));
            Item("Open in new tab", "Ctrl+Enter", true, () => browser.OpenSelection(true));
        }
        else if (single && !browser.InTrash)
        {
            var file = browser.SelectedEntry!;
            var kind = SftpEditApp.Classify(file.Name);
            Item(kind == SftpAppKind.None ? "Open" : "Open locally with Auto Save", "Enter", true, () => browser.OpenSelection(false));
            if (kind != SftpAppKind.Document && file.Size <= SftpEditText.MaxBytes)
                Command("Edit as text here", "F4", ServerAction.EditText);
        }
        if (browser.HasSelection)
        {
            Item("Download to a local folder...", "", selected, () => DownloadRequested?.Invoke(this));
            int fileCount = 0;
            HashSet<string>? extensions = null;
            foreach (var entry in browser.SelectedEntries())
            {
                if (entry.IsDirectory) continue;
                fileCount++;
                (extensions ??= new(StringComparer.Ordinal)).Add(FolderFilter.ExtensionOf(entry.Name));
            }
            if (extensions != null)
            {
                string[] values = [..extensions];
                Item(fileCount == 1 ? "Show only this extension" : "Show only selected extensions", "", true,
                    () => FilterBySelection(values, exclude: false));
                Item(fileCount == 1 ? "Exclude this extension" : "Exclude selected extensions", "", true,
                    () => FilterBySelection(values, exclude: true));
            }
            menu.Items.Add(new ToolStripSeparator());
        }
        if (!browser.InTrash)
        {
            Command("New folder", "Ctrl+Shift+N", ServerAction.NewFolder);
            Command("Cut", "Ctrl+X", ServerAction.Cut, selected);
        }
        Command("Copy", "Ctrl+C", ServerAction.Copy, selected);
        if (!browser.InTrash)
        {
            bool paste = Servers?.ClipboardSelection != null;
            try { paste = paste || Clipboard.ContainsFileDropList(); }
            catch (ExternalException) { /* Another process has the clipboard open. */ }
            Command("Paste", "Ctrl+V", ServerAction.Paste, paste);
        }
        Item("Copy path", "Ctrl+Shift+C", true, CopySelectionPaths);
        if (!browser.InTrash)
        {
            Command("Rename", "F2", ServerAction.Rename, single);
            Command("Move to server trash", "Del", ServerAction.Trash, selected);
        }
        Command("Delete permanently...", "Shift+Del", ServerAction.Delete, selected && browser.CanPurgeSelection);
        menu.Items.Add(new ToolStripSeparator());
        if (!browser.InTrash)
        {
            if (site.LastDeletion(location.Path) != null) Command("Undo deletion", "Ctrl+Z", ServerAction.Undo);
            Item("Open this folder's trash", "", browser.HasTrash, () =>
                _ = browser.LoadAsync(site, SftpPath.Join(location.Path, SftpFileOps.TrashName)));
        }
        if (site.PendingChange is { } pending) Item("Cancel", "Esc", true, () =>
        {
            if (site.PendingChange == pending) pending.Cancel();
        });
        if (!browser.HasSelection) AddSearchFolderAction(menu.Items, browser);
        if (!browser.InTrash) menu.Items.Add(ServerDotfilesItem());
        Item("Refresh", "F5", true, RefreshFolder);
        Theme.Apply(menu);
    }
}

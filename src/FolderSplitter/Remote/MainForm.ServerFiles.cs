using System.Net.Sockets;
using System.Runtime.InteropServices;
using Renci.SshNet.Common;

namespace QuadExplorer;

public sealed partial class MainForm
{
    private void OpenServerFile(ExplorerPane pane, SftpEntry entry) => OpenServerFile(pane, entry, asText: false);

    private void OpenServerFile(ExplorerPane pane, SftpEntry entry, bool asText)
    {
        if (entry.IsDirectory || entry.IsLink || pane.ActiveRemote is not { CanTransfer: true, InTrash: false, Connection: { } site } browser) return;
        if (site.PendingChange != null) { pane.SetLocalizedStatus("Server operation in progress. Press Esc to cancel."); return; }
        string parent = browser.LocationPath.Path;
        var location = new SftpPath(site.Profile.Alias, SftpPath.Join(parent, entry.Name));
        if (Servers.Editors.TryGetValue(location, out var current)) { current.Reveal(); return; }
        var kind = SftpEditApp.Classify(entry.Name);
        if (!asText && kind != SftpAppKind.None)
        {
            var window = new SftpSyncWindow(this, text, Servers, site, location, kind);
            Servers.Editors.Add(location, window);
            window.FormClosed += (_, _) => Servers.Editors.Remove(location);
            window.Published += destination => RefreshEditedFolder(destination, parent);
            window.Show();
            return;
        }
        if (entry.Size > SftpEditText.MaxBytes)
        {
            MessageBox.Show(this, text.T(kind == SftpAppKind.None
                ? "Download this file to open it locally. This format cannot be opened automatically."
                : "The built-in editor supports text up to 4 MB. Double-click to open this file in a local app."), text.T("Server file"), MessageBoxButtons.OK, MessageBoxIcon.Information);
            return;
        }
        using var editor = new SftpEditDialog(this, text, site, location.Path);
        FileOperations.RunTransfer(() => { editor.ShowDialog(this); return editor.Published; });
        if (editor.Published) RefreshEditedFolder(site, parent);
    }

    private void RefreshEditedFolder(SftpSite site, string parent)
    {
        if (!site.IsConnected) return;
        foreach (var window in application.Windows)
        foreach (var peer in window.panes)
        foreach (var tab in peer.Tabs)
            if (tab.Remote is { } remote && remote.Connection == site && remote.LocationPath.Path == parent) remote.Reload();
    }

    private void ServerActionRequested(ExplorerPane pane, ServerAction action)
    {
        if (action == ServerAction.ToggleDotfiles)
        {
            if (pane.ActiveRemote is { InTrash: false })
                application.ChangeSettings(state => state with { ShowServerDotfiles = !state.ShowServerDotfiles });
            return;
        }
        if (action == ServerAction.EditText)
        {
            if (pane.ActiveRemote?.SelectedEntry is { } file) OpenServerFile(pane, file, asText: true);
            return;
        }
        if (action == ServerAction.Paste) { PasteServerSelection(pane); return; }
        if (pane.ActiveRemote is not { CanTransfer: true, Connection: { } site } browser) return;
        if (site.PendingChange != null)
        {
            if (action == ServerAction.Cancel) site.PendingChange.Cancel();
            else pane.SetLocalizedStatus("Server operation in progress. Press Esc to cancel.");
            return;
        }
        if (browser.InTrash && action is not (ServerAction.Restore or ServerAction.Copy) &&
            (action != ServerAction.Delete || !browser.CanPurgeSelection))
        {
            pane.SetLocalizedStatus("Choose a deletion in the trash to restore it, or use Shift+Delete to delete permanently.");
            return;
        }
        var location = browser.LocationPath;
        string directory = location.Path;
        if (action is ServerAction.Undo or ServerAction.Restore)
        {
            if (action == ServerAction.Restore) directory = SftpPath.Parent(directory);
            string? batch = action == ServerAction.Restore ? browser.TrashBatch : site.LastDeletion(directory);
            if (batch == null) { pane.SetLocalizedStatus("No deletion to undo in this folder."); return; }
            ChangeServerFiles(pane, site, directory, [], action, batch);
            return;
        }
        if (action == ServerAction.NewFolder)
        {
            string? name = SftpFileDialog.AskName(this, text, location, null, true);
            if (name != null) ChangeServerFiles(pane, site, directory, [], action, name);
            return;
        }
        if (!browser.HasTransferableSelection())
        {
            pane.SetLocalizedStatus(browser.HasSelection ? "Select regular files or folders, not links." : "Select files or folders first.");
            return;
        }
        var items = browser.SelectedEntries();
        switch (action)
        {
            case ServerAction.Cut:
            case ServerAction.Copy:
                try
                {
                    var selection = new ServerSelection(site, directory, items, action == ServerAction.Cut);
                    selection.Copy();
                    Servers.ClipboardSelection = selection;
                    pane.SetLocalizedStatus(selection.Cut ? "Cut {0} items. Paste in another folder on this server."
                        : "Copied {0} items. Paste in Folder Splitter.", items.Length);
                }
                catch (ExternalException ex) { pane.SetStatus(ex.Message); }
                break;
            case ServerAction.Rename:
                if (items.Length != 1) { pane.SetLocalizedStatus("Select one item to rename."); return; }
                string? name = SftpFileDialog.AskName(this, text, location, items[0].Name, items[0].IsDirectory);
                if (name != null) ChangeServerFiles(pane, site, directory, items, action, name);
                break;
            case ServerAction.Trash:
            case ServerAction.Delete:
                if (!SftpFileDialog.Confirm(this, text, location, items, action == ServerAction.Delete)) return;
                string batch = action == ServerAction.Delete ? "" : SftpFileOps.NewBatch();
                ChangeServerFiles(pane, site, directory, items, action, batch);
                break;
        }
    }

    private void PasteServerSelection(ExplorerPane pane)
    {
        if (!Destination(pane, out var target, out string directory))
        {
            if (pane.ActiveRemote?.InTrash == true) pane.SetLocalizedStatus("Cannot copy into the server trash.");
            return;
        }
        if (Servers.ClipboardSelection is { } selection)
        {
            if (selection.Cut) MoveSelection(pane, selection);
            else CopyToServer(selection.Site, selection.Items.Select(item => SftpPath.Join(selection.Directory, item.Name)).ToArray(),
                target, directory, pane.PaneNumber);
        }
        else if (target != null)
        {
            try
            {
                var files = Clipboard.GetFileDropList();
                if (files.Count == 0) { pane.SetLocalizedStatus("Select files or folders first."); return; }
                // A Windows cut across a filesystem boundary is never permission to delete the originals.
                CopyToServer(null, files.Cast<string>().ToArray(), target, directory, pane.PaneNumber);
            }
            catch (ExternalException ex) { pane.SetStatus(ex.Message); }
        }
    }

    private void MoveSelection(ExplorerPane target, ServerSelection selection)
    {
        if (target.ActiveRemote is not { CanTransfer: true, InTrash: false } browser || browser.Connection != selection.Site)
        { target.SetLocalizedStatus("Cut and paste only within one server. Use Copy for other destinations."); return; }
        if (selection.Items.Length == 0) { target.SetLocalizedStatus("Select files or folders first."); return; }
        if (browser.LocationPath.Path == selection.Directory) { target.SetLocalizedStatus("Choose another folder on this server."); return; }
        ChangeServerFiles(target, selection.Site, selection.Directory, selection.Items, ServerAction.Cut, browser.LocationPath.Path, selection);
    }

    // Capture the exact site, paths and metadata before the first await. Navigating a
    // pane or reconnecting the same alias cannot redirect a pending operation.
    private async void ChangeServerFiles(ExplorerPane pane, SftpSite site, string directory, SftpEntry[] items,
        ServerAction action, string value, ServerSelection? moving = null)
    {
        if (!site.IsConnected || pane.ActiveRemote is not { } source || source.Connection != site) return;
        if (action != ServerAction.Restore && source.LocationPath.Path != (action == ServerAction.Cut ? value : directory)) return;
        if (site.PendingChange != null) { pane.SetLocalizedStatus("Server operation in progress. Press Esc to cancel."); return; }
        var originalLocation = source.LocationPath;
        using var cancel = new CancellationTokenSource();
        site.PendingChange = cancel;
        pane.SetLocalizedStatus("Server operation in progress. Press Esc to cancel.");
        string? failure = null;
        bool restore = action is ServerAction.Restore or ServerAction.Undo;
        try
        {
            var token = cancel.Token;
            await FileOperations.RunServerChangeAsync(() => action switch
            {
                ServerAction.NewFolder => SftpFileOps.CreateAsync(site, directory, value, token),
                ServerAction.Rename => SftpFileOps.RenameAsync(site, directory, items[0], value, token),
                ServerAction.Cut => SftpFileOps.MoveAsync(site, directory, items, value, token),
                ServerAction.Trash => SftpFileOps.TrashAsync(site, directory, items, value, token),
                ServerAction.Delete => SftpFileOps.DeleteAsync(site, directory, items, token),
                ServerAction.Restore or ServerAction.Undo => SftpFileOps.RestoreAsync(site, directory, value, token),
                _ => throw new ArgumentOutOfRangeException(nameof(action))
            });
            if (action == ServerAction.Trash) site.RememberDeletion(directory, value);
            if (restore) site.ForgetDeletion(directory, value);
            if (action == ServerAction.Delete && SftpPath.Leaf(directory) == SftpFileOps.TrashName)
                foreach (var item in items) site.ForgetDeletion(SftpPath.Parent(directory), item.Name);
            if (moving != null && ReferenceEquals(Servers.ClipboardSelection, moving)) Servers.ClipboardSelection = null;
        }
        catch (Exception ex) when (ex is SshException or IOException or SocketException or OperationCanceledException
            or UnauthorizedAccessException or ObjectDisposedException or TimeoutException or InvalidOperationException or ArgumentException)
        {
            failure = text.T(ex switch
            {
                SftpFileException { Issue: SftpFileIssue.Conflict } => "An item with that name already exists.",
                SftpFileException { Issue: SftpFileIssue.InvalidName } => "A name contains characters that are not allowed.",
                SftpFileException { Issue: SftpFileIssue.Changed } or SftpPathNotFoundException => "The selection changed. Refresh and select again.",
                SftpFileException { Issue: SftpFileIssue.Recursive } => "Choose a destination outside the selected folder.",
                SftpFileException { Issue: SftpFileIssue.TooLarge } => "The selection is too large or deeply nested.",
                SftpFileException => "Protected folder, link or unsupported file type.",
                SftpPermissionDeniedException or UnauthorizedAccessException => "Access denied on the server.",
                OperationCanceledException when cancel.IsCancellationRequested => "Server operation cancelled.",
                _ when !site.IsConnected => "The server connection was closed.",
                _ => "Server operation failed. Check your connection and folder permissions."
            });
            if (ex is SftpFileException detail) failure += "\n" + detail.ItemPath;
        }
        finally { site.PendingChange = null; }

        if (IsDisposed || Disposing) return;
        if (site.IsConnected)
        {
            string? reveal = failure == null ? action switch
            {
                ServerAction.Rename or ServerAction.NewFolder => value,
                ServerAction.Cut => items[0].Name,
                _ => null
            } : null;
            string? destination = action == ServerAction.Cut ? value : null;
            string? trash = action == ServerAction.Trash || restore ? SftpPath.Join(directory, SftpFileOps.TrashName) : null;
            string? restoredBatch = restore ? SftpPath.Join(trash!, value) : null;
            string prefix = directory == "/" ? directory : directory + "/";
            var loads = new List<Task>();
            foreach (var window in application.Windows)
            foreach (var peer in window.panes)
            foreach (var tab in peer.Tabs)
            {
                if (tab.Remote is not { } browser || browser.Connection != site) continue;
                string path = browser.LocationPath.Path;
                string next = path;
                if (path != directory && path != destination && path != trash)
                {
                    if (restoredBatch != null && SftpTransfer.IsSameOrDescendantPosix(restoredBatch, path))
                    {
                        if (failure == null) next = directory;
                    }
                    else
                    {
                        if (items.Length == 0 || !path.StartsWith(prefix, StringComparison.Ordinal)) continue;
                        int slash = path.IndexOf('/', prefix.Length);
                        string name = path[prefix.Length..(slash < 0 ? path.Length : slash)];
                        if (!items.Any(item => item.IsDirectory && item.Name == name)) continue;
                        if (failure == null)
                        {
                            string tail = slash < 0 ? "" : path[slash..];
                            next = action switch
                            {
                                ServerAction.Rename => SftpPath.Join(directory, value) + tail,
                                ServerAction.Cut => SftpPath.Join(value, name) + tail,
                                _ => directory
                            };
                        }
                    }
                }
                loads.Add(browser.LoadAsync(site, next, browser == source && source.LocationPath == originalLocation ? reveal : null, remember: false));
            }
            Servers.Catalog.CheckFolder(site, directory, changed: true);
            if (destination != null) Servers.Catalog.CheckFolder(site, destination, changed: true);
            await Task.WhenAll(loads);
        }
        if (IsDisposed || Disposing) return;
        if (failure != null)
        {
            string message = originalLocation.Alias + " · " + directory + "\n\n" + failure;
            if (items.Length > 1 || restore || action == ServerAction.Delete)
                message += "\n\n" + text.T("Some changes may be complete. Check the folder and its trash before retrying.");
            MessageBox.Show(this, message, text.T("Server file actions"), MessageBoxButtons.OK, MessageBoxIcon.Warning);
        }
        else if (pane.ActiveRemote == source && source.LocationPath == originalLocation && source.CanTransfer)
        {
            bool hidden = !Servers.ShowDotfiles && (action is ServerAction.Rename or ServerAction.NewFolder && value.StartsWith('.') ||
                action == ServerAction.Cut && items[0].Name.StartsWith('.'));
            pane.SetLocalizedStatus(hidden ? "The item is hidden. Press Ctrl+Shift+. to show it." : action switch
            {
                ServerAction.Trash => "Moved to server trash. Ctrl+Z to restore.",
                ServerAction.Delete => "Permanently deleted on the server.",
                ServerAction.Rename => "Renamed on the server.",
                ServerAction.NewFolder => "Folder created on the server.",
                ServerAction.Cut => "Moved on the server.",
                _ => "Restored to the original folder."
            });
        }
        FileOperationFinished?.Invoke(failure == null, failure);
    }
}

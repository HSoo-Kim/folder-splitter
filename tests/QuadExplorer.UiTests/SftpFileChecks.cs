using QuadExplorer;
using Renci.SshNet.Common;

internal static partial class Program
{
    private static async Task ServerFileChecks(MainForm form, ExplorerPane pane, SftpSite site,
        string serverDisk, Action<string, Form?> capture)
    {
        var browser = pane.ActiveRemote!;
        var list = (ListView)browser.DropSurface;
        var ui = new UiText();
        const string directory = "/projects/file-actions";
        var disk = Directory.CreateDirectory(Path.Join(serverDisk, "projects", "file-actions")).FullName;
        string original = Path.Join(disk, "sample.train.py");
        File.WriteAllText(original, "original");
        Directory.CreateDirectory(Path.Join(disk, "nested", "child"));
        File.WriteAllText(Path.Join(disk, "nested", "child", "test.txt"), "child");
        await browser.LoadAsync(site, directory, "sample.train.py");
        void Select(params string[] names)
        {
            list.SelectedIndices.Clear();
            for (int i = 0; i < list.Items.Count; i++)
                if (list.Items[i].Tag is SftpEntry entry && names.Contains(entry.Name)) list.SelectedIndices.Add(i);
            if (list.SelectedIndices.Count != names.Length) throw new InvalidOperationException("Missing entries: " + string.Join(", ", names));
            list.Items[list.SelectedIndices[0]].Focused = true;
            browser.FocusFiles();
        }
        async Task Change(Keys key, Action<Form>? inspect = null)
        {
            var finished = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
            void Done(bool success, string? error) => finished.TrySetResult(success);
            form.FileOperationFinished += Done;
            try
            {
                Console.WriteLine("SFTP_ACTION " + key);
                browser.FocusFiles();
                if (inspect != null) form.BeginInvoke(() => inspect(Application.OpenForms.Cast<Form>().Single(f => f.Name is "ServerNameDialog" or "ServerDeleteDialog")));
                TgKey(list, key);
                Check(await finished.Task.WaitAsync(TimeSpan.FromSeconds(8)), key + " completes an actual server file operation");
            }
            finally { form.FileOperationFinished -= Done; }
        }
        Button Confirm(Form dialog) => (Button)dialog.Controls.Find("ServerConfirm", true).Single();
        TextBox Input(Form dialog) => (TextBox)dialog.Controls.Find("ServerNameInput", true).Single();
        var files = Descendants(pane).OfType<ToolStrip>().SelectMany(bar => bar.Items.OfType<ToolStripButton>()).Single(b => b.Name == "ServerFiles");
        Check(files.Visible && files.Enabled && files.Owner!.ClientRectangle.Contains(files.Bounds), "Server file actions are reachable on the comparison toolbar");
        files.PerformClick();
        var menu = TgVisibleMenu(ui.T("Rename"));
        if (Environment.GetEnvironmentVariable("FS_QA_SFTP_CAPTURE") is { } captures)
        {
            menu.Refresh();
            using var image = new Bitmap(menu.Width, menu.Height, System.Drawing.Imaging.PixelFormat.Format24bppRgb);
            menu.DrawToBitmap(image, menu.ClientRectangle);
            TgSave(image, Path.Join(captures, "server-actions-menu.png"));
        }
        Check(menu.Items.OfType<ToolStripMenuItem>().Single(i => i.Text == ui.T("Rename")).Enabled &&
            menu.Items.OfType<ToolStripMenuItem>().Any(i => i.Text == ui.T("Move to server trash") && i.Enabled),
            "Selected file offers Rename and recoverable Delete without a local shell");
        menu.Close();
        await Change(Keys.F2, dialog =>
        {
            var field = Input(dialog);
            capture("server-rename", dialog);
            Check(field.Text == "sample.train.py" && field.SelectedText == "sample.train", $"F2 selects only the basename, preserving the extension: '{field.SelectedText}'");
            field.Text = "../escape";
            Confirm(dialog).PerformClick();
            Check(dialog.Visible && File.Exists(original), "Traversal cannot leave the current folder through Rename");
            field.Text = "검토 #1%.py";
            Confirm(dialog).PerformClick();
        });
        string renamed = Path.Join(disk, "검토 #1%.py");
        Check(!File.Exists(original) && File.ReadAllText(renamed) == "original" && browser.SelectedEntry?.Name == "검토 #1%.py",
            "Rename preserves bytes and selects the new exact POSIX name");
        await Change(Keys.Control | Keys.Shift | Keys.N, dialog =>
        {
            Input(dialog).Text = "보관";
            capture("server-new-folder", dialog);
            Confirm(dialog).PerformClick();
        });
        Check(Directory.Exists(Path.Join(disk, "보관")) && browser.SelectedEntry?.Name == "보관", "New folder is created on the selected server");
        Select("검토 #1%.py", "nested");
        void InspectDelete(Form dialog, string name)
        {
            Check(dialog.AcceptButton != Confirm(dialog) && dialog.CancelButton != null && dialog.Text.Length != 0,
                name + " has a safe default and a keyboard escape");
            capture(name, dialog);
        }
        form.BeginInvoke(() =>
        {
            var dialog = Application.OpenForms["ServerDeleteDialog"]!;
            InspectDelete(dialog, "server-trash");
            ((Button)dialog.Controls.Find("ServerCancel", true).Single()).PerformClick();
        });
        TgKey(list, Keys.Delete);
        Check(File.Exists(renamed) && Directory.Exists(Path.Join(disk, "nested")) && !Directory.Exists(Path.Join(disk, SftpFileOps.TrashName)),
            "Cancelling Delete creates no remote trash or side effects");
        await Change(Keys.Delete, dialog => Confirm(dialog).PerformClick());
        Check(list.Focused, "After Delete, Ctrl+Z still belongs to the server list rather than a local pane");
        var vault = Path.Join(disk, SftpFileOps.TrashName);
        string batch = Directory.GetDirectories(vault).Single();
        Check(!File.Exists(renamed) && !Directory.Exists(Path.Join(disk, "nested")) && File.ReadAllText(Path.Join(batch, "nested", "child", "test.txt")) == "child"
            && browser.HasTrash && browser.ItemCount == 1, "Multi-delete moves both trees to one recoverable batch and updates the list");
        var workspace = form.ApplicationContext.Search;
        using var deadline = new CancellationTokenSource(TimeSpan.FromSeconds(8));
        while (workspace.Catalog.IsBuilding(site.Profile.Alias)) await Task.Delay(10, deadline.Token);
        Check((await workspace.QueryAsync(site.Profile.Alias + ":검토", [], 50, default)).Count == 0, "Server search excludes trashed contents");
        File.WriteAllText(renamed, "collision");
        try { await SftpFileOps.RestoreAsync(site, directory, Path.GetFileName(batch), default); throw new InvalidOperationException("Restore overwrote an existing file"); }
        catch (SftpFileException ex) when (ex.Issue == SftpFileIssue.Conflict) { }
        Check(File.ReadAllText(renamed) == "collision" && !Directory.Exists(Path.Join(disk, "nested")), "Restore checks all names before changing any file");
        File.Delete(renamed);
        await Change(Keys.Control | Keys.Z);
        Check(File.ReadAllText(renamed) == "original" && Directory.Exists(Path.Join(disk, "nested", "child")) && !Directory.Exists(batch),
            "Ctrl+Z restores the deleted file and directory together and removes only their batch");
        Select("검토 #1%.py");
        await Change(Keys.Delete, dialog => Confirm(dialog).PerformClick());
        batch = Directory.GetDirectories(vault).Single();
        site.ForgetDeletion(directory, Path.GetFileName(batch));
        void ClickCommand(string key)
        {
            string title = ui.T(key);
            list.ContextMenuStrip!.Show(list, new Point(12, 12));
            var popup = TgVisibleMenu(title);
            var action = popup.Items.OfType<ToolStripMenuItem>().Single(i => i.Text == title);
            if (!action.Enabled) throw new InvalidOperationException("Unavailable: " + title);
            action.PerformClick();
            popup.Close();
        }
        ClickCommand("Open this folder's trash");
        while (!browser.CanTransfer) await Task.Delay(10, deadline.Token);
        Select(Path.GetFileName(batch));
        Check(browser.InTrash && browser.TrashBatch == Path.GetFileName(batch) && list.Items[0].Text != Path.GetFileName(batch),
            "Server trash presents a human-readable batch independently of session history");
        var recover = files.Owner!.Items.OfType<ToolStripButton>().Single(i => i.Name == "ServerRestore");
        Check(recover is { Enabled: true, Visible: true } && recover.Text == ui.T("Restore batch") &&
            Descendants(pane).OfType<ToolStrip>().Any(bar => bar.Items.OfType<ToolStripButton>().Any(i => i.Visible && i.Text == ui.T("Server trash"))),
            "The server trash is named in the breadcrumb and the restore button replaces upload");
        capture("server-recovery", null);
        ClickCommand("Restore to original folder");
        while (site.PendingChange != null || !browser.CanTransfer) await Task.Delay(10, deadline.Token);
        Check(File.ReadAllText(renamed) == "original" && !Directory.Exists(batch), "Context menu restores after session undo history is gone");
        await browser.LoadAsync(site, directory);
        Select("검토 #1%.py");
        await Change(Keys.Delete, dialog => Confirm(dialog).PerformClick());
        ClickCommand("Open this folder's trash");
        while (!browser.CanTransfer) await Task.Delay(10, deadline.Token);
        Select(Path.GetFileName(Directory.GetDirectories(vault).Single()));
        TgKey(list, Keys.Enter);
        while (!browser.CanTransfer) await Task.Delay(10, deadline.Token);
        Select("검토 #1%.py");
        Check(!browser.CanPurgeSelection && recover.Text == ui.T("Back to trash"), "Browsing a batch cannot modify or delete its individual contents");
        recover.PerformClick();
        while (!browser.CanTransfer) await Task.Delay(10, deadline.Token);
        Select(Path.GetFileName(Directory.GetDirectories(vault).Single()));
        recover.PerformClick();
        while (site.PendingChange != null || !browser.CanTransfer) await Task.Delay(10, deadline.Token);
        Check(File.ReadAllText(renamed) == "original" && Directory.GetDirectories(vault).Length == 0, "The toolbar restores the inspected batch intact");
        await browser.LoadAsync(site, directory);
        var item = (await site.ListAsync(directory, default)).Single(e => e.Name == "검토 #1%.py");
        var folder = (await site.ListAsync(directory, default)).Single(e => e.Name == "nested");
        async Task Refused(Func<Task> action, string reason)
        {
            try { await action(); throw new InvalidOperationException(reason + " was not rejected"); }
            catch (Exception ex) when (ex is IOException or SshException or OperationCanceledException)
            { Check(File.ReadAllText(renamed) == "original" && File.ReadAllText(Path.Join(disk, "nested", "child", "test.txt")) == "child", reason + " leaves originals intact"); }
        }
        await Refused(() => SftpFileOps.MoveAsync(site, directory, [folder], directory + "/nested/child", default), "Moving a folder into its child");
        await Refused(() => SftpTransfer.CopyAsync(site, [directory + "/nested"], site, directory + "/nested/child", null, default), "Copying a folder into its child");
        await Refused(() => SftpFileOps.RenameAsync(site, directory, item, "nested", default), "Renaming over an existing directory");
        await Refused(() => SftpFileOps.DeleteAsync(site, directory, [item with { Size = item.Size + 1 }], default), "Stale selection");
        await Refused(() => SftpFileOps.DeleteAsync(site, directory, [item with { IsLink = true }], default), "Link in the selection");
        await Refused(() => SftpFileOps.DeleteAsync(site, directory, [folder], new CancellationToken(true)), "Cancelled permanent deletion");
        var unsafeTree = Directory.CreateDirectory(Path.Join(disk, "unsafe")).FullName;
        File.WriteAllText(Path.Join(unsafeTree, "keep"), "must survive");
        var unsafeFolder = (await site.ListAsync(directory, default)).Single(e => e.Name == "unsafe");
        await Refused(() => SftpFileOps.DeleteAsync(site, directory, [item, unsafeFolder], default), "Link inside recursive delete");
        Check(File.ReadAllText(Path.Join(unsafeTree, "keep")) == "must survive", "A nested symlink stops the whole delete before the first unlink");
        await SftpTransfer.CopyAsync(site, [directory + "/검토 #1%.py"], site, directory + "/보관", null, default);
        Check(File.ReadAllText(Path.Join(disk, "보관", "검토 #1%.py")) == "original" && File.Exists(renamed), "Same-server file copy keeps the original");
        var peer = form.GetPane(0);
        peer.AddTab(new SftpPath(site.Profile.Alias, directory + "/보관").ToString());
        await peer.ActiveRemote!.LoadAsync(site, directory + "/보관");
        Select("nested");
        await Change(Keys.Control | Keys.Alt | Keys.X);
        Check(!Directory.Exists(Path.Join(disk, "nested")) && File.ReadAllText(Path.Join(disk, "보관", "nested", "child", "test.txt")) == "child"
            && peer.ActiveRemote.SelectedEntry?.Name == "nested", "Move between same-server panes refreshes source and destination with subtree intact");
        peer.CloseTab(remember: false);
        peer.SelectTab(0);
        Select("보관");
        form.BeginInvoke(() => TgKey(Application.OpenForms["ServerDeleteDialog"]!, Keys.Enter));
        TgKey(list, Keys.Shift | Keys.Delete);
        Check(Directory.Exists(Path.Join(disk, "보관")) && site.PendingChange == null, "Enter does not confirm permanent server deletion");
        await Change(Keys.Shift | Keys.Delete, dialog =>
        {
            InspectDelete(dialog, "server-permanent");
            Confirm(dialog).PerformClick();
        });
        Check(!Directory.Exists(Path.Join(disk, "보관")) && File.ReadAllText(renamed) == "original" && Directory.GetDirectories(vault).Length == 0,
            "Explicit permanent deletion handles non-empty folders and leaves siblings intact");
        await browser.LoadAsync(site, "/projects/results");
    }
}

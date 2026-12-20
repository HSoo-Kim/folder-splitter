using System.Security.Cryptography;
using System.Text;
using QuadExplorer;
using Renci.SshNet.Common;

internal static partial class Program
{
    private static async Task ServerEditChecks(MainForm form, ExplorerPane pane, SftpSite site,
        string serverDisk, Action<string, Form?> capture)
    {
        const string dir = "/projects/edits";
        var disk = Directory.CreateDirectory(Path.Join(serverDisk, "projects", "edits")).FullName;
        var hiddenDir = Directory.CreateDirectory(Path.Join(disk, ".settings")).FullName;
        File.WriteAllText(Path.Join(hiddenDir, "target-details.ini"), "x=1");
        File.WriteAllText(Path.Join(disk, ".target.env"), "HOST=localhost\n");
        File.WriteAllText(Path.Join(disk, "note.txt"), "ordinary");
        const string filename = "실험 #1%.py";
        var fixture = Path.Join(disk, filename);
        File.WriteAllText(fixture, "# 실험 설정\nname = 'sample'\n");
        var workspace = form.ApplicationContext.Search;
        var browser = pane.ActiveRemote!;
        var list = (ListView)browser.DropSurface;
        using var deadline = new CancellationTokenSource(TimeSpan.FromSeconds(18));
        workspace.Catalog.Refresh(site);
        await browser.LoadAsync(site, dir, filename);
        while (workspace.Catalog.IsBuilding(site.Profile.Alias)) await Task.Delay(10, deadline.Token);
        var ui = new UiText();
        Check(browser.ItemCount == 2 && browser.SelectedEntry?.Name == filename &&
            (await workspace.QueryAsync("121.5:target", [], 30, default)).All(h => !h.FullPath.StartsWith("sftp://121.5/projects/edits/")),
            "Dotfiles and files under hidden parents are initially absent from listing and search");
        void ToggleMenu(bool expected)
        {
            list.ContextMenuStrip!.Show(list, new Point(16, 20));
            var menu = TgVisibleMenu(ui.T("Show hidden server items"));
            var option = menu.Items.OfType<ToolStripMenuItem>().Single(i => i.Name == "ServerDotfiles");
            Check(option.Checked == expected && option.Enabled, "The hidden item menu shows the current preference: " + expected);
            if (expected && Environment.GetEnvironmentVariable("FS_QA_SFTP_CAPTURE") is { } captures)
            {
                menu.Refresh();
                using var image = new Bitmap(menu.Width, menu.Height, System.Drawing.Imaging.PixelFormat.Format24bppRgb);
                menu.DrawToBitmap(image, menu.ClientRectangle);
                TgSave(image, Path.Join(captures, "server-hidden-menu.png"));
            }
            option.PerformClick();
            menu.Close();
        }
        ToggleMenu(false);
        Check(browser.ItemCount == 4 && browser.SelectedEntry?.Name == filename &&
            (await workspace.QueryAsync("121.5:target", [], 30, default)).Count(h => h.FullPath.StartsWith("sftp://121.5/projects/edits/")) == 2 &&
            (await workspace.QueryAsync("target-details", [], 30, default)).Any(h => h.FullPath.EndsWith("/.settings/target-details.ini")),
            "Enabling dotfiles preserves selection, affects global and scoped search immediately and reveals dot folders");
        Check(form.ApplicationContext.SaveSession() && SessionStore.Load(form.ApplicationContext.SessionPath).ShowServerDotfiles,
            "Server visibility preference survives session serialization");
        browser.SetFilter("target");
        Check(browser.ItemCount == 1, "The folder filter includes visible dotfiles");
        list.SelectedIndices.Add(0);
        browser.FocusFiles();
        TgKey(list, Keys.Control | Keys.Shift | Keys.OemPeriod);
        Check(browser.ItemCount == 0 && browser.SelectionCount == 0 && browser.FilterText == "target" && !workspace.ShowDotfiles,
            "Hiding an active dotfile clears the hidden selection without changing the query");
        browser.SetFilter("");
        TgKey(list, Keys.Control | Keys.Shift | Keys.OemPeriod);
        await browser.LoadAsync(site, dir, ".target.env");
        Check(browser.SelectedEntry?.Name == ".target.env", "Focusing a revealed dotfile uses its exact server name");
        capture("server-dotfiles", null);
        ToggleMenu(true);
        Check(browser.ItemCount == 2 && browser.SelectionCount == 0, "A hidden selection never moves to an adjacent regular file");

        async Task Edit(string leaf, Func<Form, TextBox, Button, Task> exercise)
        {
            await browser.LoadAsync(site, dir, leaf);
            if (leaf == filename) browser.SetFilter(".py");
            browser.FocusFiles();
            var done = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
            form.BeginInvoke(async () =>
            {
                Form? dialog = null;
                try
                {
                    while ((dialog = Application.OpenForms["ServerEditor"]) == null) await Task.Delay(10, deadline.Token);
                    var body = (TextBox)dialog.Controls.Find("ServerEditBody", true).Single();
                    var save = (Button)dialog.Controls.Find("ServerEditSave", true).Single();
                    while (!dialog.Controls.Find("ServerEditLocal", true).Single().Enabled)
                    {
                        string notice = dialog.Controls.Find("ServerEditNotice", true).Single().Text;
                        if (notice != ui.T("Loading...")) throw new IOException(notice);
                        await Task.Delay(10, deadline.Token);
                    }
                    Check(dialog.Text.Contains("121.5") && dialog.Text.Contains(leaf) && !save.Enabled &&
                        dialog.Controls.Find("ServerEditLocation", true).Single().Text.Contains(dir),
                        "A server edit names the alias and POSIX destination before enabling save: " + leaf);
                    await exercise(dialog, body, save);
                    done.SetResult();
                }
                catch (Exception ex) { done.TrySetException(ex); }
                finally
                {
                    if (dialog != null)
                    {
                        dialog.BeginInvoke(() => (Application.OpenForms["ServerDiscardDialog"]?.Controls.Find("ServerConfirm", true).Single() as Button)?.PerformClick());
                        dialog.Close();
                    }
                }
            });
            TgKey(list, leaf == "notepad.exe" ? Keys.Enter : Keys.F4);
            await done.Task.WaitAsync(deadline.Token);
            while (!browser.CanTransfer) await Task.Delay(10, deadline.Token);
        }
        await Edit(filename, async (dialog, body, save) =>
        {
            Check(body.Focused && body.Text == "# 실험 설정\r\nname = 'sample'\r\n", "F4 opens editable server text without a transfer dialog");
            body.AppendText("epochs = 40\r\n");
            Check(save.Enabled, "Editing immediately enables Save to server");
            capture("server-edit", dialog);
            TgKey(body, Keys.Control | Keys.S);
            while (body.ReadOnly) await Task.Delay(10, deadline.Token);
            Check(!save.Enabled && File.ReadAllText(fixture) == "# 실험 설정\nname = 'sample'\nepochs = 40\n",
                "Ctrl+S publishes edited Korean UTF-8 with LF only to the intended server file");
            body.AppendText("batch_size = 16");
            save.PerformClick();
            while (body.ReadOnly) await Task.Delay(10, deadline.Token);
            Check(!save.Enabled && File.ReadAllText(fixture).EndsWith("\nbatch_size = 16"), "A second save compares with the newly published version");
            capture("server-edit-saved", dialog);
        });
        Check(browser.FilterText == ".py" && browser.ItemCount == 1 && browser.SelectedEntry?.Name == filename &&
            browser.SelectedEntry.Size == new FileInfo(fixture).Length, "A save refreshes size while retaining the server filter and selection");
        browser.SetFilter("");
        browser.FocusFiles();
        TgKey(list, Keys.Control | Keys.Shift | Keys.OemPeriod);
        await Edit(".target.env", async (_, body, save) =>
        {
            body.AppendText("MODE=test\r\n");
            TgKey(body, Keys.Control | Keys.S);
            while (body.ReadOnly) await Task.Delay(10, deadline.Token);
            Check(!save.Enabled && File.ReadAllText(Path.Join(disk, ".target.env")) == "HOST=localhost\nMODE=test\n",
                "A revealed dotfile opens with F4 and saves to the exact hidden name");
        });
        browser.FocusFiles();
        TgKey(list, Keys.Control | Keys.Shift | Keys.OemPeriod);
        form.SetColorTheme("dark");
        await Edit("note.txt", async (dialog, body, save) =>
        {
            var stamp = File.GetLastWriteTimeUtc(Path.Join(disk, "note.txt"));
            File.WriteAllText(Path.Join(disk, "note.txt"), "replaced");
            File.SetLastWriteTimeUtc(Path.Join(disk, "note.txt"), stamp);
            body.Text = "my unsaved changes";
            save.PerformClick();
            while (body.ReadOnly) await Task.Delay(10, deadline.Token);
            Check(File.ReadAllText(Path.Join(disk, "note.txt")) == "replaced" && body.Text == "my unsaved changes" && !save.Enabled
                && dialog.Controls.Find("ServerEditState", true).Single().Text.Contains("원본") && dialog.Controls.Find("ServerEditLocal", true).Single().Enabled,
                "Same-size same-time remote change cannot be overwritten; local recovery stays available");
            dialog.Size = dialog.MinimumSize;
            capture("server-edit-conflict", dialog);
            bool safeDefault = false;
            dialog.BeginInvoke(() =>
            {
                var prompt = Application.OpenForms["ServerDiscardDialog"]!;
                capture("server-discard", prompt);
                var cancel = (Button)prompt.CancelButton!;
                safeDefault = cancel.Focused && prompt.AcceptButton == null;
                cancel.PerformClick();
            });
            TgKey(body, Keys.Escape);
            Check(dialog.Visible && safeDefault && body.Text == "my unsaved changes", "Cancelling close preserves unsaved text");
        });
        form.SetColorTheme("light");
        File.WriteAllBytes(Path.Join(disk, "notepad.exe"), [77, 90, 0, 1]);
        await Edit("notepad.exe", (dialog, body, save) =>
        {
            Check(!body.Visible && !save.Enabled && workspace.Editors.Count == 0,
                "An executable is not launched by Enter or handed off as a document");
            return Task.CompletedTask;
        });
        var data = new byte[] { 80, 75, 3, 4, 0, 6 };
        File.WriteAllBytes(Path.Join(disk, "sheet.xlsx"), data);
        foreach (var encoding in new Encoding[] { new UTF8Encoding(true), Encoding.Unicode, Encoding.BigEndianUnicode })
        {
            const string content = "여러 줄\r\n이름\n끝\r한글";
            byte[] bytes = [..encoding.GetPreamble(), ..encoding.GetBytes(content)];
            var doc = SftpEditText.Decode(bytes)!;
            Check(doc.Encode(doc.Text).SequenceEqual(bytes) && doc.Encode(doc.Text + "!").SequenceEqual(bytes.Concat(encoding.GetBytes("!"))),
                encoding.WebName + " preserves its original BOM and mixed line breaks");
        }
        Check(SftpEditText.Decode([0xc3, 0x28]) == null && SftpEditText.Decode([65, 0, 66]) == null && SftpEditText.Decode([])!.Text == "",
            "Malformed input and binary content are not decoded lossily; empty files remain editable");
        var working = await SftpWorkingCopy.DownloadAsync(site, dir + "/sheet.xlsx", default);
        try
        {
            bool NoTemp() => Directory.EnumerateFileSystemEntries(working.Folder)
                .SequenceEqual(new[] { working.Path }, StringComparer.OrdinalIgnoreCase);
            Check(File.ReadAllBytes(working.Path).SequenceEqual(data) && File.ReadAllText(working.Path + ":Zone.Identifier").Contains("ZoneId=3") &&
                SftpEditApp.Classify("예산.xlsx.exe") == SftpAppKind.None, "Working copy starts intact with an internet safety marker and rejects disguised executables");

            var (unchanged, none) = await working.PrepareAsync(working.Initial, default);
            using (none)
                Check(none == null && unchanged == working.Initial && NoTemp(),
                    "Unchanged working copy needs no upload and leaves no temporary file");

            File.WriteAllBytes(working.Path, []);
            var (emptyVersion, emptySnapshot) = await working.PrepareAsync(working.Initial, default);
            using (emptySnapshot)
                Check(emptySnapshot is { Position: 0, Length: 0 } && emptyVersion.Length == 0 &&
                    emptyVersion.Sha256 == Convert.ToHexString(SHA256.HashData(Array.Empty<byte>())),
                    "An intentional empty edit remains distinguishable from an unchanged file");

            byte[] edited = [1, 2, 0, 3];
            File.WriteAllBytes(working.Path, edited);
            var modified = await working.VersionAsync(default);
            Check(modified != working.Initial, "Closing an externally modified document requires confirmation");
            using (File.Open(working.Path, FileMode.Open, FileAccess.ReadWrite, FileShare.None))
            {
                try { await working.VersionAsync(default); throw new InvalidOperationException("A locked file was read during save"); }
                catch (IOException) { }
                try
                {
                    using var unexpected = (await working.PrepareAsync(working.Initial, default)).Snapshot;
                    throw new InvalidOperationException("A locked file was prepared during save");
                }
                catch (IOException) { }
            }
            Check(NoTemp(), "A locked prepare leaves no temporary file");

            using (var cancel = new CancellationTokenSource())
            using (var watch = new FileSystemWatcher(working.Folder) { NotifyFilter = NotifyFilters.FileName })
            {
                watch.Created += (_, _) => cancel.Cancel();
                watch.EnableRaisingEvents = true;
                try
                {
                    using var unexpected = (await working.PrepareAsync(working.Initial, cancel.Token)).Snapshot;
                    throw new InvalidOperationException("Cancellation during capture was ignored");
                }
                catch (OperationCanceledException) when (cancel.IsCancellationRequested) { }
            }
            Check(NoTemp() && File.ReadAllBytes(working.Path).SequenceEqual(edited),
                "Cancelling during preparation removes the snapshot but preserves the working file");

            using (var writer = File.Open(working.Path, FileMode.Open, FileAccess.ReadWrite, FileShare.ReadWrite))
            {
                var (version, snapshot) = await working.PrepareAsync(working.Initial, default);
                using var source = snapshot ?? throw new IOException("Missing upload snapshot");
                Check(version == modified && source.Position == 0 && source.Length == edited.Length,
                    "A shared editor allows capturing a complete version for upload");
                writer.Write([9, 8, 7, 6]);
                writer.Flush();
                await SftpEditStore.SaveAsync(site, dir + "/sheet.xlsx", working.Initial, source, version, default);
            }
            Check(NoTemp() && File.ReadAllBytes(working.Path).SequenceEqual(new byte[] { 9, 8, 7, 6 }),
                "An edit after capture is preserved locally without changing the bytes sent to the server");
        }
        finally { Check(working.Remove() && !File.Exists(working.Path), "Cleaning up a finished external edit removes the temporary copy"); }
        Check(File.ReadAllBytes(Path.Join(disk, "sheet.xlsx")).SequenceEqual(new byte[] { 1, 2, 0, 3 }), "External binary document bytes round-trip without text conversion");
        var guarded = Directory.CreateDirectory(Path.Join(disk, "guarded")).FullName;
        var target = Path.Join(guarded, "file.txt");
        const string guardedPath = dir + "/guarded/file.txt";
        File.WriteAllBytes(target, data);
        byte[] confirmed = "first save"u8.ToArray();
        await SftpEditStore.SaveAsync(site, guardedPath, data, confirmed, default);
        Check(File.ReadAllBytes(target).SequenceEqual(confirmed), "A staged edit sets permissions before sending content");
        bool detected = false;
        try { await SftpEditStore.SaveAsync(site, guardedPath, confirmed, "damage: second save"u8.ToArray(), default); }
        catch (IOException) { detected = true; }
        Check(detected && File.ReadAllBytes(target).SequenceEqual(confirmed) && !Directory.EnumerateFiles(guarded, ".foldersplitter-tmp-*").Any(),
            "A same-length damaged upload is rejected, leaving the original and no staging file");
        File.WriteAllBytes(Path.Join(disk, "no-replace.py"), data);
        try { await SftpEditStore.SaveAsync(site, dir + "/no-replace.py", data, [42], default); throw new InvalidOperationException("Non-atomic save was allowed"); }
        catch (Exception ex) when (ex is SshException or IOException) { }
        Check(File.ReadAllBytes(Path.Join(disk, "no-replace.py")).SequenceEqual(data) && Directory.GetFiles(disk, ".foldersplitter-tmp-*").Length == 0,
            "Unsupported atomic rename leaves the original and cleans up its staged edit");
        File.Delete(Path.Join(disk, "no-replace.py"));
        try { await SftpEditStore.SaveAsync(site, dir + "/no-replace.py", data, [42], default); throw new InvalidOperationException("Deleted server file was recreated"); }
        catch (SftpEditConflictException) { }
        Check(!File.Exists(Path.Join(disk, "no-replace.py")), "Saving never recreates a deleted original");
        var only = Directory.CreateDirectory(Path.Join(disk, "only-hidden")).FullName;
        File.WriteAllText(Path.Join(only, ".env"), "value");
        await browser.LoadAsync(site, dir + "/only-hidden");
        Check(list.Visible && browser.ItemCount == 0 && browser.CanTransfer, "A folder containing only hidden files stays navigable");
        browser.FocusFiles();
        TgKey(list, Keys.Control | Keys.Shift | Keys.OemPeriod);
        Check(browser.ItemCount == 1 && list.Items[0].Text == ".env", "The visibility shortcut works even with no rows");
        TgKey(list, Keys.Control | Keys.Shift | Keys.OemPeriod);
        await browser.LoadAsync(site, "/projects/results");
    }
}

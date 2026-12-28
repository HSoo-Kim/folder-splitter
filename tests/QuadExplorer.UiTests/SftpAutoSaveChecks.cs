using System.Diagnostics;
using QuadExplorer;

internal static partial class Program
{
    private static async Task CheckUnconfirmedSaves(MainForm form, string tree, SftpProfile source)
    {
        const string directory = "/projects/edits/commit-cases";
        string disk = Directory.CreateDirectory(Path.Join(tree, "source", "projects", "edits", "commit-cases")).FullName;
        var profile = source with { Alias = "CommitQA", KeyFile = Path.Join(tree, "test.key"), IndexEnabled = false };
        string store = Path.Join(tree, "commit-session.json");
        byte[] initial = [1, 2, 3, 4];
        SftpProfileStore.Save(store, [profile]);
        using var workspace = new SftpWorkspace(store, null);
        byte[] staged = [12, 34, 56];
        foreach (string scenario in new[] { "before", "after", "revert", "other" })
        {
            // Each case opens two fresh connections, each with its own SFTP-only handshake.
            using var deadline = new CancellationTokenSource(TimeSpan.FromSeconds(25));
            string name = $"commit-{scenario}.ppt";
            string diskFile = Path.Join(disk, name);
            string remote = directory + "/" + name;
            File.WriteAllBytes(diskFile, initial);
            File.WriteAllText(diskFile + ".drop", scenario == "before" ? "before" : "after");
            var connection = await SftpConnector.OpenAsync(profile, "", _ => false, deadline.Token);
            workspace.Register(connection);
            var copy = await SftpWorkingCopy.DownloadAsync(connection, remote, deadline.Token);
            var sync = new SftpAutoSave(workspace, connection, remote, copy);
            try
            {
                File.WriteAllBytes(copy.Path, staged);
                while (sync.Busy || sync.State != SftpSaveState.Offline) await Task.Delay(15, deadline.Token);
                workspace.Disconnect(profile.Alias);
                Check(!File.Exists(diskFile + ".drop") && File.ReadAllBytes(diskFile).SequenceEqual(scenario == "before" ? initial : staged),
                    $"The transport drops {scenario} at the atomic server rename, without an acknowledgement");
                byte[] newest = scenario == "revert" ? initial : [78, 90, 12];
                File.WriteAllBytes(copy.Path, newest);
                byte[] external = [12, 34, 57];
                if (scenario == "other") File.WriteAllBytes(diskFile, external);
                workspace.Register(await SftpConnector.OpenAsync(profile, "", _ => false, deadline.Token));
                await sync.RetryAsync(form, new UiText());
                while (sync.Busy || sync.State == SftpSaveState.Waiting) await Task.Delay(15, deadline.Token);
                Check(sync.State == (scenario == "other" ? SftpSaveState.Conflict : SftpSaveState.Saved)
                    && File.ReadAllBytes(copy.Path).SequenceEqual(newest)
                    && File.ReadAllBytes(diskFile).SequenceEqual(scenario == "other" ? external : newest),
                    $"Reconnect reconciles the unacknowledged rename ({scenario}) without losing offline edits or overwriting unrelated bytes");
            }
            finally
            {
                sync.Dispose();
                copy.Remove();
                workspace.Disconnect(profile.Alias);
            }
        }
    }

    private static async Task ServerAutoSaveChecks(MainForm form, ExplorerPane pane, SftpSite site, string tree,
        Action<string, Form?> capture)
    {
        var workspace = form.ApplicationContext.Search;
        string disk = Path.Join(tree, "source", "projects", "edits");
        const string dir = "/projects/edits";
        using var deadline = new CancellationTokenSource(TimeSpan.FromSeconds(25));
        async Task Until(Func<bool> ready, string step)
        {
            Console.WriteLine("SYNC_WAIT " + step);
            while (!ready()) await Task.Delay(20, deadline.Token);
        }
        Check(new[] { "slides.PPT", "report.doc", "book.xls", "deck.pptx", "예산.xlsx", "paper.hwpx", "design.psd", "article.pdf" }
            .All(x => SftpEditApp.Classify(x) == SftpAppKind.Document), "Old and modern presentations, documents and artwork use a local document app");
        Check(new[] { "job.py", "test.js", "run.bat", "index.ts", "script.ps1", "config.json" }
            .All(x => SftpEditApp.Classify(x) == SftpAppKind.Text), "Scripts always open as text, never via the system execution verb");
        Check(new[] { "doc.ppt.exe", "go.lnk", "trap.url", "x.hta", "x.msi", "x.chm", "demo.scr", "a.exe:read.pdf", "a\u202Eexe.jpg", "../a.txt" }
            .All(x => SftpEditApp.Classify(x) == SftpAppKind.None), "Executable, shortcut, ADS, traversal and disguised names cannot launch an app");

        const string deck = "분기 보고서 [2].ppt";
        string server = Path.Join(disk, deck);
        byte[] initial = [0xd0, 0xcf, 17, 224, 0, 2];
        File.WriteAllBytes(server, initial);
        var copy = await SftpWorkingCopy.DownloadAsync(site, dir + "/" + deck, deadline.Token);
        var sync = new SftpAutoSave(workspace, site, dir + "/" + deck, copy);
        try
        {
            var slides = SftpEditApp.StartInfo(copy.Path, SftpAppKind.Document);
            Check(slides.UseShellExecute && slides.Verb == "open" && slides.FileName == copy.Path && slides.Arguments.Length == 0,
                "A Korean PowerPoint filename is handed intact to the Windows document association");
            int saves = 0;
            byte[] newest = [9, 8, 7, 0, 2, 1];
            var phases = new HashSet<SftpSaveState>();
            sync.Changed += () =>
            {
                phases.Add(sync.State);
                if (sync.State == SftpSaveState.Uploading && saves == 0 && sync.Percent == 0)
                    File.WriteAllBytes(copy.Path, newest);
            };
            sync.Published += _ => saves++;
            string temp = Path.Join(copy.Folder, "new.tmp");
            File.WriteAllBytes(Path.Join(copy.Folder, "~$" + deck), [42]);
            File.WriteAllBytes(temp, [1, 2, 3, 0]);
            File.Move(temp, copy.Path, true);
            await Until(() => saves == 2 && !sync.Busy, "Office atomic replacement then a save during upload");
            Check(File.ReadAllBytes(server).SequenceEqual(newest) && phases.Contains(SftpSaveState.Uploading) && phases.Contains(SftpSaveState.Saved),
                "Office temp rename and a newer save during upload publish both versions in order without a second button");
            File.Delete(Path.Join(copy.Folder, "~$" + deck));
            using (var locked = File.Open(copy.Path, FileMode.Create, FileAccess.ReadWrite, FileShare.None))
            {
                locked.Write([2, 4, 6]);
                locked.Flush();
                await Until(() => sync.State == SftpSaveState.Waiting, "exclusive editor lock");
                Check(File.ReadAllBytes(server).SequenceEqual(newest), "A locked or partial local write is not uploaded");
            }
            await Until(() => saves == 3 && !sync.Busy, "auto resume on unlock");
            Check(File.ReadAllBytes(server).SequenceEqual(new byte[] { 2, 4, 6 }), "Unlocking resumes the same document without touching the editor");
            File.WriteAllBytes(copy.Path, []);
            await Until(() => sync.State == SftpSaveState.Empty && !sync.Busy, "truncation");
            Check(new FileInfo(server).Length == 3, "A transient empty save cannot erase the original");
            await sync.RetryAsync(form, new UiText());
            Check(new FileInfo(server).Length == 0 && sync.State == SftpSaveState.Saved, "Intentional empty saves require explicit confirmation");
            var stamp = File.GetLastWriteTimeUtc(server);
            File.WriteAllBytes(server, [3, 2, 1]);
            File.SetLastWriteTimeUtc(server, stamp);
            File.WriteAllBytes(copy.Path, [5, 6, 7]);
            await Until(() => sync.State == SftpSaveState.Conflict && !sync.Busy, "conflicting server version");
            Check(!await sync.CanRemoveAsync() && File.ReadAllBytes(server)[0] == 3 && File.ReadAllBytes(copy.Path)[0] == 5,
                "Automatic upload preserves both sides of a conflict");
        }
        finally { sync.Dispose(); copy.Remove(); }

        // Isolated, pinned second session: never disconnect the pane being exercised.
        var profile = site.Profile with { Alias = "AutoSaveQA", KeyFile = Path.Join(tree, "test.key"), IndexEnabled = false };
        var store = Path.Join(tree, "editor-session.json");
        SftpProfileStore.Save(store, [profile]);
        using var isolated = new SftpWorkspace(store, null);
        var connection = await SftpConnector.OpenAsync(profile, "", _ => false, default);
        isolated.Register(connection);
        File.WriteAllBytes(server, initial);
        copy = await SftpWorkingCopy.DownloadAsync(connection, dir + "/" + deck, deadline.Token);
        sync = new SftpAutoSave(isolated, connection, dir + "/" + deck, copy);
        try
        {
            isolated.Disconnect(profile.Alias);
            File.WriteAllBytes(copy.Path, [13, 14, 15]);
            Check(sync.State == SftpSaveState.Offline && !await sync.CanRemoveAsync() && File.ReadAllBytes(server).SequenceEqual(initial),
                "Disconnected editing retains the working file without replacing the server");
            isolated.Register(await SftpConnector.OpenAsync(profile, "", _ => false, default));
            await sync.RetryAsync(form, new UiText());
            Check(!sync.Busy && sync.State == SftpSaveState.Saved && File.ReadAllBytes(server).SequenceEqual(new byte[] { 13, 14, 15 }),
                $"Explicit reconnect to the same verified site publishes pending changes once (state={sync.State}, busy={sync.Busy})");
            isolated.Disconnect(profile.Alias);
            File.WriteAllBytes(copy.Path, [7, 7, 7]);
            isolated.Save(form, new UiText(), profile with { User = "different" });
            await sync.RetryAsync(form, new UiText());
            Check(sync.State == SftpSaveState.Conflict && File.ReadAllBytes(server)[0] == 13,
                "Reusing an alias for a different account never redirects outstanding edits");
        }
        finally { sync.Dispose(); copy.Remove(); }

        // Optional real-editor playtest. Vim runs on the isolated desktop, with
        // config, modelines, user sessions and swap files disabled.
        if (Environment.GetEnvironmentVariable("FS_QA_VIM") is not { Length: > 0 } editor) return;
        var browser = pane.ActiveRemote!;
        var list = (ListView)browser.DropSurface;
        const string name = "실험 #1%.py";
        string code = Path.Join(disk, name);
        File.WriteAllText(code, "# sample\n");
        await browser.LoadAsync(site, dir, name);
        var location = new SftpPath(site.Profile.Alias, dir + "/" + name);
        string config = Directory.CreateDirectory(Path.Join(tree, "editor-config")).FullName;
        Process? app = null;
        string? local = null;
        var launch = workspace.OpenLocalEditor;
        try
        {
            workspace.OpenLocalEditor = (file, kind) =>
            {
                if (kind != SftpAppKind.Text || Path.GetFileName(file) != name) throw new InvalidDataException();
                local = file;
                app = Process.Start(new ProcessStartInfo(editor)
                {
                    UseShellExecute = false, CreateNoWindow = true, WorkingDirectory = config,
                    ArgumentList = { "-N", "-u", "NONE", "-i", "NONE", "-n", "-es", "--cmd", "set nomodeline",
                        "-c", "call append(0, 'x = 42')", "-c", "write", "-c", "qa!", "--", file }
                });
            };
            const string slidesName = "대용량 발표.pptx";
            using (var deckFile = File.Create(Path.Join(disk, slidesName))) deckFile.SetLength(65L * 1024 * 1024);
            var slidesLocation = new SftpPath(site.Profile.Alias, dir + "/" + slidesName);
            await browser.LoadAsync(site, dir, slidesName);
            browser.FocusFiles();
            TgKey(list, Keys.Enter);
            var opening = workspace.Editors[slidesLocation];
            var loading = opening.Controls.Find("ServerSyncStatus", true).Single();
            await Until(() => loading.Text.Contains('%'), "65 MiB document download progress");
            capture("large-downloading", opening);
            ((Button)opening.Controls.Find("ServerSyncFinish", true).Single()).PerformClick();
            Check(opening.IsDisposed && !workspace.Editors.ContainsKey(slidesLocation) && app == null,
                "Opening a 65 MiB presentation starts a cancellable download instead of hitting a size dialog");
            form.Activate();
            await browser.LoadAsync(site, dir, name);
            browser.FocusFiles();
            var bounds = list.Items[list.SelectedIndices[0]].GetBounds(ItemBoundsPortion.Label);
            var point = new Point(bounds.Left + 9, bounds.Top + bounds.Height / 2);
            if (list.HitTest(point).Item?.Text != name) throw new InvalidOperationException("Wrong native row");
            await OitMouse(list.Handle, point, 0x201, 0x202, Keys.None, doubleClick: true);
            var window = workspace.Editors[location];
            await Until(() => app != null || window.Controls.Find("ServerSyncStatus", true).Single().ForeColor == Theme.ErrorText,
                "starting the external editor");
            if (app == null) throw new InvalidOperationException(window.Controls.Find("ServerSyncStatus", true).Single().Text);
            var live = window.Sync!;
            Check(form.Enabled && window.Visible && live.Copy.Path == local && window.Controls.Find("ServerSyncLocation", true).Single().Text.Contains("121.5"),
                "Real double-click launches a separate editor without blocking browsing and names the exact server");
            var launchInfo = SftpEditApp.StartInfo(live.Copy.Path, SftpAppKind.Text);
            Check(!launchInfo.UseShellExecute && File.Exists(launchInfo.FileName) && launchInfo.ArgumentList.Single() == live.Copy.Path &&
                Path.GetFileName(launchInfo.FileName).ToLowerInvariant() is "code.exe" or "notepad++.exe" or "notepad.exe",
                "Source opens as a single argument to an installed editor, not its interpreter");
            var rows = new[] { "ServerSyncName", "ServerSyncLocation", "ServerSyncStatus", "ServerSyncHint", "ServerSyncLocal" }
                .Select(id => window.Controls.Find(id, true).Single()).ToArray();
            Check(rows.All(c => c.Visible && c.Width >= 260 && c.Height >= c.Font.Height) &&
                rows.Zip(rows.Skip(1)).All(pair => pair.First.Bottom <= pair.Second.Top),
                "File, server, status, instruction and recovery path are all readable in separate rows: " +
                string.Join(", ", rows.Select(c => $"{c.Name} {c.Bounds} font={c.Font.Height}")));
            capture("auto-watching", window);
            await app.WaitForExitAsync(deadline.Token);
            Check(app.ExitCode == 0 && File.ReadAllText(live.Copy.Path).Contains("x = 42"),
                "Vim saved new code to the real local working file");
            await Until(() => live.LastSaved != default && !live.Busy, "Vim save -> automatic SFTP write");
            Check(File.ReadAllText(code).Contains('x') && File.ReadAllBytes(code).SequenceEqual(File.ReadAllBytes(local!)),
                "A real editor save automatically reaches the server with exact bytes");
            capture("auto-saved", window);
            byte[] saved = File.ReadAllBytes(code);
            var transfer = (Button)window.Controls.Find("ServerSyncRetry", true).Single();
            bool cancelled = false;
            void StopUpload()
            {
                if (cancelled || live.State != SftpSaveState.Uploading || live.Percent is 0 or 100) return;
                cancelled = true;
                transfer.PerformClick();
                capture("large-uploading", window);
            }
            live.Changed += StopUpload;
            using (var growth = File.OpenWrite(local!)) growth.SetLength(4 * 1024 * 1024);
            await Until(() => !live.Busy && live.State == SftpSaveState.Cancelled, "cancel an active upload");
            live.Changed -= StopUpload;
            Check(cancelled && File.ReadAllBytes(code).SequenceEqual(saved) && new FileInfo(local!).Length == 4 * 1024 * 1024
                && !Directory.EnumerateFiles(disk, ".foldersplitter-tmp-*").Any() && Directory.GetFiles(live.Copy.Folder).Length == 1,
                "Cancel during upload retains both copies and removes local and remote staging files");
            File.WriteAllText(local!, "# retry");
            transfer.PerformClick();
            await Until(() => live.State == SftpSaveState.Saved && !live.Busy, "retry latest changes after explicit cancellation");
            Check(File.ReadAllText(code) == "# retry", "Retry streams the latest local file after cancellation");
            File.WriteAllText(local!, "# final version");
            ((Button)window.Controls.Find("ServerSyncFinish", true).Single()).PerformClick();
            await Until(() => window.IsDisposed, "finish immediately after saving");
            Check(File.ReadAllText(code) == "# final version" && !File.Exists(local) && !workspace.Editors.ContainsKey(location),
                "Finishing before debounce uploads the last edit before removing a clean working file");
            app.Dispose();
            app = null;
            form.Activate();
            await browser.LoadAsync(site, dir, name);
            browser.FocusFiles();
            TgKey(list, Keys.Enter);
            await Until(() => app != null, "second editor via Enter");
            window = workspace.Editors[location];
            live = window.Sync!;
            await app!.WaitForExitAsync(deadline.Token);
            await Until(() => live.LastSaved != default && !live.Busy, "save in reopened file");
            var version = File.ReadAllBytes(code);
            var before = File.GetLastWriteTimeUtc(code);
            version[0] = 65;
            File.WriteAllBytes(code, version);
            File.SetLastWriteTimeUtc(code, before);
            File.WriteAllText(local!, "unsent code");
            await Until(() => live.State == SftpSaveState.Conflict && !live.Busy, "same-size timestamp conflict");
            capture("auto-conflict", window);
            window.BeginInvoke(() =>
            {
                var prompt = Application.OpenForms["ServerStopSyncDialog"]!;
                capture("auto-stop", prompt);
                ((Button)prompt.CancelButton!).PerformClick();
            });
            window.Close();
            Check(window.Visible && !await live.CanRemoveAsync(), "Cancelling stop keeps the recovery window open");
            window.BeginInvoke(() => ((Button)Application.OpenForms["ServerStopSyncDialog"]!.Controls.Find("ServerConfirm", true).Single()).PerformClick());
            window.Close();
            Check(!workspace.Editors.ContainsKey(location) && File.ReadAllText(local!) == "unsent code" && File.ReadAllBytes(code).SequenceEqual(version),
                "Stopping a conflict retains the local copy without overwriting the other server edit");
        }
        finally
        {
            workspace.OpenLocalEditor = launch;
            if (app is { HasExited: false }) { app.Kill(); await app.WaitForExitAsync(); }
            app?.Dispose();
            if (workspace.Editors.Remove(location, out var orphan)) orphan.Dispose();
            if (local != null) { File.Delete(local); Directory.Delete(Path.GetDirectoryName(local)!); }
        }
        await browser.LoadAsync(site, "/projects/results");
    }
}

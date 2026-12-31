using System.Diagnostics;
using QuadExplorer;
using QuadExplorer.Search;

internal static partial class Program
{
    private static void TimeCatalogSearch()
    {
        const int folders = 100, items = 500;
        var directories = new IndexDirectory[folders];
        for (int i = 0; i < folders; i++)
            directories[i] = new IndexDirectory($"/projects/run-{i:D3}", Enumerable.Range(0, items)
                .Select(j => new IndexEntry($"train-{j:D4}.csv", false)).ToArray());
        var snapshot = new SftpCatalogSnapshot(directories, folders * items, null, DateTime.UtcNow);
        long[] broad = new long[100], exact = new long[100];
        long allocated = 0;
        int invalid = 0;
        for (int i = -12; i < broad.Length * 2; i++)
        {
            long before = GC.GetAllocatedBytesForCurrentThread();
            long start = Stopwatch.GetTimestamp();
            var top = new SftpTopMatches(50);
            string term = (i & 1) == 0 ? "train" : "run-087/train-0003.csv";
            snapshot.SearchInto("Lab", PosixQuery.Parse(term), top, false, default);
            var hits = top.Results();
            if (i < 0) continue;
            ((i & 1) == 0 ? broad : exact)[i / 2] = Stopwatch.GetTimestamp() - start;
            allocated += GC.GetAllocatedBytesForCurrentThread() - before;
            if ((i & 1) == 0 ? hits.Count != 50 : hits is not [{ FullPath: "sftp://Lab/projects/run-087/train-0003.csv" }]) invalid++;
        }
        foreach (var (term, ticks) in new[] { ("train", broad), ("run-087/train-0003.csv", exact) })
        {
            Array.Sort(ticks);
            Console.WriteLine($"SFTP_SEARCH query={term} entries={folders * items} samples={ticks.Length} median_ms={ticks[49] * 1000d / Stopwatch.Frequency:F3} p95_ms={ticks[94] * 1000d / Stopwatch.Frequency:F3} mean_bytes_across_both_queries={allocated / (broad.Length + exact.Length)}");
        }
        Check(invalid == 0, "Large catalog preserves the exact path match and caps broad results");
    }
    private static int RunSftp(string root, int port, int secondPort)
    {
        string password = Environment.GetEnvironmentVariable("FS_QA_SFTP_PASSWORD") ?? throw new InvalidOperationException("Use sftp_loopback.py");
        string tree = Environment.GetEnvironmentVariable("FS_QA_SFTP_ROOT")!;
        string local = Directory.CreateDirectory(Path.Combine(root, "results")).FullName;
        string output = Directory.CreateDirectory(Path.Combine(root, "downloads")).FullName;
        string session = Path.Combine(root, "session.json");
        File.WriteAllText(Path.Combine(local, "train.py"), "local");
        var profile = new SftpProfile("121.5", "127.0.0.1", port, "qa", "/projects", IndexEnabled: true);
        var second = profile with { Alias = "Lab", Port = secondPort, KeyFile = Path.Combine(tree, "test.key") };
        SftpProfileStore.Save(session, [profile, second]);
        SessionStore.Save(session, new SessionState
        {
            Layout = 2, Language = "ko", ExplorerFavoritesImported = true,
            WindowWidth = Math.Max(1340, 1072 * (int)QaSystemDpi() / 96), WindowHeight = Math.Max(770, 616 * (int)QaSystemDpi() / 96),
            ShowSidebar = true, ShowPreview = false, ShowFolderTree = false, ShowCommandBar = true,
            Panes = [new PaneState { Tabs = [local] }, new PaneState { Tabs = ["sftp://121.5/projects/results"], PinnedCount = 1 }]
        });
        using var disk = new IndependentSearchBackend([local], Path.Combine(root, "qa.index"));
        using var form = new MainForm(session, [], disk, [local]);
        var workspace = form.ApplicationContext.Search;
        void Capture(string label, Form? window = null)
        {
            if (Environment.GetEnvironmentVariable("FS_QA_SFTP_CAPTURE") is not { } path) return;
            window ??= form;
            window.Refresh();
            using var bitmap = new Bitmap(window.Width, window.Height);
            window.DrawToBitmap(bitmap, new Rectangle(Point.Empty, window.Size));
            if (window == form)
            {
                // WM_PRINT draws the splitter behind the siblings last. Ask the visible pane HWNDs to
                // paint at their real window-relative positions, including their native list controls.
                foreach (int id in form.CurrentLayout.GetPanes())
                {
                    var pane = form.GetPane(id);
                    var origin = pane.PointToScreen(Point.Empty) - (Size)form.Location;
                    pane.DrawToBitmap(bitmap, new Rectangle(origin, pane.Size));
                    // DrawToBitmap does not include all child HWNDs of ExplorerBrowser after a tab
                    // switch. Capture the visible native list itself, in its exact client position.
                    if (pane.ActiveView is { Visible: true } localView)
                    {
                        nint list = NativeAppearanceList(localView);
                        if (!DemoIsVisible(list) || !ScrollWindowRect(list, out var bounds))
                            throw new InvalidOperationException("Active local file list is not visible.");
                        // A native WM_PRINT handler writes RGB, not alpha. PrintWindow may instead
                        // copy stale DWM pixels from outside the private desktop.
                        NativeAppearanceGetClientRect(list, out var client);
                        using var image = new Bitmap(client.Right, client.Bottom, System.Drawing.Imaging.PixelFormat.Format24bppRgb);
                        using (var pixels = Graphics.FromImage(image))
                        {
                            nint dc = pixels.GetHdc();
                            try { SendMessage(list, 0x0317, dc, 0x1C); }
                            finally { pixels.ReleaseHdc(dc); }
                        }
                        int x = bounds.Left - window.Left, y = bounds.Top - window.Top;
                        using (var graphics = Graphics.FromImage(bitmap)) graphics.DrawImageUnscaled(image, x, y);
                        var row = new NativeRect();
                        NativeAppearanceRectMessage(list, 0x100E, 0, ref row);
                        // Normalize foreground area and the icon exclusion to the 125% reference capture.
                        int dpi = pane.DeviceDpi;
                        int ink = NativeThemeCount(bitmap, new Rectangle(x + 23 * dpi / 120, y + row.Top, 155 * dpi / 120, row.Bottom - row.Top), Theme.Text, 75);
                        int header = NativeThemeCount(bitmap, new Rectangle(x + 5, y + 2, 60, row.Top - 4), Theme.Text, 75);
                        bool textVisible = ink * 120 * 120 > 20 * dpi * dpi && header * 120 * 120 > 10 * dpi * dpi;
                        if (!textVisible) bitmap.Save(Path.Combine(path, label + "-failure.png"));
                        Check(textVisible, $"{label} final screenshot has local header ({header}) and row text ({ink}) pixels at {dpi} DPI");
                        if (label is "dark" or "light") NativeThemeHeaderPixels(list, image, label);
                        if (label is "dark" or "same-name" or "disconnected" or "large" or "after-copy")
                        {
                            int totalWidth = 0;
                            for (int i = 0; i < 3; i++) totalWidth += (int)SendMessage(list, 0x101D, i, 0);
                            bool hasBar = (ScrollInfo(list, -6).State & 0x18000) == 0;
                            Check(totalWidth <= client.Right && !hasBar,
                                $"{label} comparison columns fit without horizontal scrolling: {totalWidth}/{client.Right}, bar={hasBar}");
                            var status = Descendants(pane).OfType<Label>().Single(s => s.AccessibleName == $"Pane {pane.PaneNumber} status");
                            int nativeCount = (int)SendMessage(list, 0x1032, 0, 0);
                            int first = (int)SendMessage(list, 0x102C, 0, 2), secondState = (int)SendMessage(list, 0x102C, 1, 2);
                            Console.WriteLine($"SFTP_STATUS {label} shell={localView.SelectionCount} native={nativeCount} states={first}/{secondState} width={status.Width} text={status.Text}");
                            if (label is "disconnected" or "large")
                                Check(nativeCount == localView.SelectionCount && status.Text.Contains($"{nativeCount}개 선택"), "Local selection summary matches actual selected rows in " + label);
                            Check(status.Width >= pane.Width * 0.9, "Local status spans its pane after " + label);
                        }
                    }
                }
            }
            bitmap.Save(Path.Combine(path, label + ".png"));
        }
        form.Shown += async (_, _) =>
        {
            try
            {
                var left = form.GetPane(0);
                var right = form.GetPane(1);
                var browser = right.ActiveRemote!;
                if (left.ActiveView is { HasNavigated: false } view) await NavigationSignal(view).WaitAsync(TimeSpan.FromSeconds(8));
                var redraw = new NativeAppearanceRedrawWatcher();
                redraw.AssignHandle(NativeAppearanceList(left.ActiveView!));
                await disk.BuildOrLoadAsync();
                await ItemCountKnown(left.ActiveView!);
                // Explorer can restore an icon view even for a fresh temporary folder.
                // Observe WM_SETREDRAW before changing modes, as with the native details checks.
                left.ActiveView!.SetViewModeAndSize(4, 16);
                await NativeAppearanceIdle(form.Refresh);
                async Task CaptureComparison(string name)
                {
                    await NativeAppearanceIdle(left.ActiveView!.Refresh);
                    await NativeAppearanceRedrawn(redraw, NativeAppearanceList(left.ActiveView!));
                    Capture(name);
                }
                Check(browser.Connection == null && right.ActiveView == null && right.CaptureState().PinnedCount == 1 && workspace.Profiles.Count == 2,
                    "Restored pinned server tab stays disconnected; no shell view or login on startup");
                var copySelection = Descendants(right).OfType<ToolStrip>().SelectMany(bar => bar.Items.OfType<ToolStripSplitButton>()).Single(i => i.Name == "ServerCopy");
                Check(!copySelection.Visible && !Descendants(right).OfType<ToolStrip>().Any(bar => bar.Visible && bar.Items.Cast<ToolStripItem>().Any(i => i.AccessibleName == "Upload")), "Offline view offers no transfer controls");
                await CaptureComparison("offline");
                var ui = new UiText();
                form.BeginInvoke(() =>
                {
                    var editor = Application.OpenForms.OfType<SftpProfileDialog>().Single();
                    Capture("add-server", editor);
                    editor.Close();
                });
                Check(SftpProfileDialog.Edit(form, ui, null, workspace) == null && workspace.Profiles.Count == 2,
                    "Cancelling Add Server leaves both profiles unchanged");
                var imported = SftpProfileDialog.ParseOpenSshConfig("Host *\n  ForwardAgent yes\nHost test-alias\n HostName localhost\n Port 2202\n User qa\nHost indirect\n ProxyCommand false\n");
                Check(imported is [{ Alias: "test-alias", Host: "localhost", Port: 2202, User: "qa" }], "Only explicit simple SSH hosts imported");
                string corrupt = Path.Combine(root, "corrupt.json");
                File.WriteAllText(SftpProfileStore.SidecarPath(corrupt), "{");
                using (var damaged = new SftpWorkspace(corrupt, null))
                    Check(damaged.ProfileError != null && !damaged.Save(form, ui, profile) && File.ReadAllText(SftpProfileStore.SidecarPath(corrupt)) == "{", "Broken profile file is preserved instead of overwritten");
                void EnterTestPassword()
                {
                    var prompt = Application.OpenForms["SftpSecretPrompt"]!;
                    var input = (TextBox)prompt.Controls.Find("SftpSecretInput", true).Single();
                    Capture("secret", prompt);
                    input.Text = password;
                    ((Button)prompt.Controls.Find("SftpSecretConnect", true).Single()).PerformClick();
                }
                void RejectTrust(object? sender, EventArgs e)
                {
                    if (Application.OpenForms["SftpHostKeyTrustDialog"] is not { } dialog) return;
                    Application.Idle -= RejectTrust;
                    var pin = (TextBox)dialog.Controls.Find("SftpHostKeyFingerprint", true).Single();
                    Check(pin.Font.Name == "Consolas" && pin.ReadOnly && pin.GetPositionFromCharIndex(pin.TextLength - 1).X + TextRenderer.MeasureText("W", pin.Font).Width < pin.ClientSize.Width
                        && dialog.Controls.Find("SftpHostKeyEndpoint", true).Single().Text.Contains("ssh-ed25519"),
                        "Host key type and complete read-only SHA-256 fingerprint fit without scrolling");
                    Capture("fingerprint", dialog);
                    ((Button)dialog.Controls.Find("SftpHostKeyCancel", true).Single()).PerformClick();
                }
                Application.Idle += RejectTrust;
                form.BeginInvoke(EnterTestPassword);
                try
                {
                    using var refusedSite = await workspace.ConnectAsync(form, ui, profile);
                    Check(refusedSite == null && workspace.Find(profile.Alias)?.Fingerprint == "", "Host fingerprint cancellation in the real dialog does not save trust");
                }
                finally { Application.Idle -= RejectTrust; }
                int fingerprints = 0;
                using var rejectedRequest = new CancellationTokenSource();
                bool cancelledTrust = false;
                try { using var refused = await SftpConnector.OpenAsync(profile, password, _ => false, rejectedRequest.Token); }
                catch (Renci.SshNet.Common.SshException) { cancelledTrust = true; }
                Check(cancelledTrust, "Rejecting an unknown host key aborts the connection");
                var site = await SftpConnector.OpenAsync(profile, password, pin => ++fingerprints == 1 && pin.Length > 20, default);
                using var other = await SftpConnector.OpenAsync(second, "", _ => true, default);
                Check(site.Root == "/projects" && site.Profile.Fingerprint.Length > 20 && other.IsConnected, "Password and temporary key logins validate host keys");
                bool prompted = false, rejected = false;
                try { using var wrong = await SftpConnector.OpenAsync(site.Profile with { Port = secondPort }, password, _ => prompted = true, default); }
                catch (Exception ex) { Console.WriteLine("Host pin rejected: " + ex.GetType().Name); rejected = true; }
                Check(!prompted && rejected, "Changed host key rejected without override");
                string rotationFile = Path.Join(root, "rotation.json");
                var oldSite = site.Profile with { Fingerprint = other.Profile.Fingerprint, IndexEnabled = false };
                SftpProfileStore.Save(rotationFile, [oldSite]);
                using (var rotation = new SftpWorkspace(rotationFile, null))
                {
                    form.BeginInvoke(() =>
                    {
                        var edit = Application.OpenForms.OfType<SftpProfileDialog>().Single();
                        var rotate = (CheckBox)edit.Controls.Find("SftpRotatePin", true).Single();
                        var next = (TextBox)edit.Controls.Find("SftpNewPin", true).Single();
                        var save = (Button)edit.Controls.Find("SftpSave", true).Single();
                        rotate.Checked = true;
                        next.Text = "SHA256:invalid";
                        Check(!save.Enabled, "Malformed server key cannot be submitted");
                        next.Text = site.Profile.Fingerprint;
                        Capture("rotation", edit);
                        save.PerformClick();
                    });
                    var changed = SftpProfileDialog.Edit(form, ui, oldSite, rotation)!;
                    Check(changed == (oldSite with { Fingerprint = site.Profile.Fingerprint }), "Rotation preserves alias, location and index preferences");
                    form.BeginInvoke(() => Application.OpenForms["SftpSecretPrompt"]!.Close());
                    var aborted = await rotation.ConnectAsync(form, ui, changed, oldSite);
                    Check(aborted == null && SftpProfileStore.Load(rotationFile).Single() == oldSite,
                        "Cancelling verification preserves the stored fingerprint");
                    form.BeginInvoke(EnterTestPassword);
                    var changedSite = await rotation.ConnectAsync(form, ui, changed, oldSite);
                    Check(changedSite?.IsConnected == true && SftpProfileStore.Load(rotationFile).Single() == changed,
                        "Only a verified administrator fingerprint with successful authentication replaces the old pin");
                }
                bool sawMismatch = false;
                void InspectMismatch(object? _, EventArgs e)
                {
                    if (Application.OpenForms["SftpHostKeyTrustDialog"] is not { } blocked) return;
                    Application.Idle -= InspectMismatch;
                    sawMismatch = blocked.Controls.Find("SftpHostKeyTrust", true).Length == 0 &&
                        blocked.Controls.Find("SftpHostKeyEndpoint", true).Single().Text.Contains("ssh-ed25519") &&
                        blocked.Controls.Find("SftpHostKeySaved", true).Single().Text == site.Profile.Fingerprint &&
                        blocked.Controls.Find("SftpHostKeyFingerprint", true).Single().Text == other.Profile.Fingerprint;
                    Capture("mismatch", blocked);
                    ((Button)blocked.Controls.Find("SftpHostKeySettings", true).Single()).PerformClick();
                }
                Application.Idle += InspectMismatch;
                form.BeginInvoke(EnterTestPassword);
                try
                {
                    bool editRequested = false;
                    using var blocked = await SftpConnector.ConnectAsync(form, ui, site.Profile with { Port = secondPort }, default, () => editRequested = true);
                    Check(sawMismatch && blocked == null && editRequested,
                        "Changed key compares full pins and lets the user open settings without accepting or connecting");
                }
                finally { Application.Idle -= InspectMismatch; }
                using (var pinned = await SftpConnector.OpenAsync(site.Profile, password, _ => prompted = true, default))
                    Check(!prompted && pinned.IsConnected, "Verified host pin permits reconnection without prompting");
                await ServerCredentialChecks(form, ui, root, tree, site.Profile, password, Capture);
                await ServerSearchScopeChecks(form, ui, root, tree, site.Profile, password, Capture);
                await ServerWatchChecks(root, tree, site.Profile, password);
                Check(workspace.Save(form, new UiText(), site.Profile) && SftpProfileStore.Load(session).Any(p => p == site.Profile)
                    && Directory.EnumerateFiles(root, "*.json").All(path => !File.ReadAllText(path).Contains(password)), "Profile persists pin but no password");
                workspace.Register(site);
                long startedSample = 0, lastTick = 0;
                var tickDelays = new List<double>();
                using var pulse = new System.Windows.Forms.Timer { Interval = 10 };
                void StartSampling()
                {
                    tickDelays.Clear();
                    startedSample = lastTick = Stopwatch.GetTimestamp();
                    pulse.Start();
                }
                void StopSampling(string label)
                {
                    pulse.Stop();
                    double elapsed = Stopwatch.GetElapsedTime(startedSample).TotalMilliseconds;
                    tickDelays.Sort();
                    if (tickDelays.Count == 0) throw new InvalidOperationException(label + " did not pump any timer messages");
                    Console.WriteLine($"SFTP_{label} elapsed_ms={elapsed:F1} timer_requested_ms={pulse.Interval} samples={tickDelays.Count} median_ms={tickDelays[tickDelays.Count/2]:F1} p95_interval_ms={tickDelays[(int)Math.Ceiling(0.95*tickDelays.Count)-1]:F1} max_interval_ms={tickDelays[^1]:F1}");
                }
                pulse.Tick += (_, _) =>
                {
                    long now = Stopwatch.GetTimestamp();
                    tickDelays.Add(Stopwatch.GetElapsedTime(lastTick, now).TotalMilliseconds);
                    lastTick = now;
                };
                using var tickDeadline = new CancellationTokenSource(TimeSpan.FromSeconds(10));
                while (workspace.Catalog.IsBuilding("121.5")) await Task.Delay(10, tickDeadline.Token);
                await NativeAppearanceIdle(form.Refresh);
                StartSampling();
                while (tickDelays.Count < 240) await Task.Delay(10, tickDeadline.Token);
                StopSampling("IDLE");
                StartSampling();
                workspace.Register(other);
                using var scanDeadline = new CancellationTokenSource(TimeSpan.FromSeconds(25));
                while (workspace.Catalog.IsBuilding("Lab")) await Task.Delay(10, scanDeadline.Token);
                StopSampling("SCAN");
                const int labExpectedEntries = 50018; // 50,010 generated CSVs + 7 fixture entries + the search root
                Check(tickDelays.Count > 0 && workspace.Catalog.Count("Lab") == labExpectedEntries && workspace.Catalog.Error("Lab") == null,
                    $"UI pumps real WM_TIMER messages while listing all {labExpectedEntries:N0} metadata entries");
                var navTimes = new List<double>();
                for (int i = 0; i < 10; i++)
                {
                    long started = Stopwatch.GetTimestamp();
                    await browser.LoadAsync(site, i % 2 == 0 ? "/projects" : "/projects/results");
                    browser.Refresh();
                    navTimes.Add(Stopwatch.GetElapsedTime(started).TotalMilliseconds);
                }
                navTimes.Sort();
                Console.WriteLine($"SFTP_NAV loopback_dir_changes={navTimes.Count} median_ms={navTimes[4]:F1} max_ms={navTimes[^1]:F1}");
                await browser.LoadAsync(site, "/projects/results");
                var newRemote = Path.Join(tree, "source/projects/results/fresh.txt");
                File.WriteAllText(newRemote, "visible on refresh");
                var refresh = Descendants(right).OfType<Button>().Single(b => b.AccessibleName == "Pane 2 Refresh");
                var serverChoose = Descendants(right).OfType<Button>().Single(b => b.AccessibleName == "Pane 2 Choose folder");
                Check(!serverChoose.Visible && right.ToolTipFor(refresh) == ui.T("Refresh (F5)"),
                    "Server tab hides Choose folder and uses the shared Refresh tooltip");
                refresh.PerformClick();
                while (!browser.CanTransfer) await Task.Delay(10, scanDeadline.Token);
                Check(refresh.Visible && browser.ItemCount == 2, "Server refresh button reloads the current directory after an external change");
                File.Delete(newRemote);
                browser.FocusFiles();
                TgKey(browser.DropSurface, Keys.F5);
                while (!browser.CanTransfer) await Task.Delay(10, scanDeadline.Token);
                Check(browser.ItemCount == 1, "F5 refreshes the server folder without leaving the tab");
                left.ActiveView!.Focus();
                await browser.LoadAsync(site, "/projects/results", "2026");
                Check(browser.ItemCount == 1 && right.CurrentPath == "sftp://121.5/projects/results", "Local and server folders named results have distinct addresses");
                await CaptureComparison("same-name");
                Check(copySelection is { Visible: true, Enabled: true, Text: { } title } && title.Contains("results") && title.Contains("로컬"), "Transfer button names the destination before activating the second pane");
                var initialSize = form.Size;
                await NativeAppearanceIdle(() => form.Width = Math.Max(964, form.MinimumSize.Width));
                await CaptureComparison("narrow");
                var localBar = Descendants(left).OfType<ToolStrip>().Single(bar => bar.AccessibleName == "Pane 1 commands");
                var localFilter = localBar.Items.Cast<ToolStripItem>().SingleOrDefault(i => i.Visible &&
                    i is ToolStripButton or ToolStripTextBox && i.ToolTipText == ui.T("Filter this folder (Ctrl+F)"));
                Check(localBar.Visible && localFilter is { Enabled: true, Placement: ToolStripItemPlacement.Main } &&
                    localBar.ClientRectangle.Contains(localFilter.Bounds), "Local filter field or filter button stays accessible in a narrow comparison");
                // Resizing can recreate the Shell HWND while the comparison view is repainting.
                nint narrowList = NativeAppearanceList(left.ActiveView!);
                NativeAppearanceGetClientRect(narrowList, out var area);
                int nameWidth = (int)SendMessage(narrowList, 0x101D, 0, 0), sizeWidth = (int)SendMessage(narrowList, 0x101D, 1, 0);
                int dateWidth = (int)SendMessage(narrowList, 0x101D, 2, 0);
                var headerHandle = SendMessage(narrowList, 0x101F, 0, 0);
                var columnCount = SendMessage(headerHandle, 0x1200, 0, 0);
                Check(columnCount == 3 && nameWidth > 0 && dateWidth > sizeWidth && sizeWidth > 0 && nameWidth + dateWidth + sizeWidth <= area.Right,
                    $"Local comparison fits name, size and date: {columnCount} columns with widths={nameWidth}/{sizeWidth}/{dateWidth} of {area.Right}");
                left.ActiveView!.SetServerComparison(false);
                Check(SendMessage(headerHandle, 0x1200, 0, 0) == 4 && SendMessage(narrowList, 0x101D, 2, 0) > 0,
                    "Leaving comparison restores Shell column order and type width");
                left.ActiveView!.SetServerComparison(true);
                Check(Descendants(right).OfType<ToolStrip>().Where(bar => bar.Visible).SelectMany(bar => bar.Items.OfType<ToolStripSplitButton>())
                    .Any(button => button.Text?.StartsWith('↑') == true && button.Text.Contains("121.5") && button.Text.Contains("업로드")), "Narrow upload identifies the direction and server");
                var narrowRows = (ListView)browser.DropSurface;
                Check((ScrollInfo(narrowRows.Handle, -6).State & 0x18000) != 0 && copySelection.Owner!.Height < 48 * form.DeviceDpi / 96 &&
                    Math.Abs(narrowRows.PointToScreen(Point.Empty).Y - copySelection.Owner.PointToScreen(new Point(0, copySelection.Owner.Height)).Y) <= 3,
                    "Narrow two-pane view shares a single transfer row and starts the list immediately below it, with no horizontal scrollbar");
                Check(copySelection is { Visible: true, Enabled: true, Text: { } compact } && compact.StartsWith('↓') && (compact.Contains("results") || compact.Contains('1')) && compact.Contains("로컬")
                    && copySelection.DropDownItems[0].Text == ui.T("Download to a local folder..."), "Narrow view retains both the explicit local target and the alternate folder picker");
                await NativeAppearanceIdle(() => form.Size = initialSize);
                var oldLoad = browser.LoadAsync(site, "/projects/results/2026");
                var nextLoad = browser.LoadAsync(site, "/projects");
                await Task.WhenAll(oldLoad, nextLoad);
                Check(browser.LocationPath.Path == "/projects" && browser.ItemCount == 1, "Last navigation wins over a late result");
                await browser.LoadAsync(site, "/projects/not-present");
                Check(!browser.CanTransfer && browser.SelectedPaths.Count == 0, "Missing folder cannot transfer an obsolete selection");
                await browser.LoadAsync(site, "/projects/results/2026", "train.py");
                Check(browser.SelectedPaths.SequenceEqual(["/projects/results/2026/train.py"]), "Folder opens with file selected");
                var virtualList = (ListView)browser.DropSurface;
                var smallFile = virtualList.Items[virtualList.SelectedIndices[0]];
                Check(smallFile.Text == "train.py" && smallFile.SubItems[1].Text.Replace(" ", "") == "1KB" && smallFile.ToolTipText.Contains("6바이트"),
                    "Server and local columns use Shell KB rounding; tooltip retains the exact byte count");
                right.FilterBoxText = "보고서";
                right.ApplyFilter();
                Check(((ListView)browser.DropSurface).Items.Count == 1, "Ctrl+F filter uses the current server listing");
                right.FilterBoxText = "";
                right.ApplyFilter();
                Check(((ListView)browser.DropSurface).Items.Count == 2, "Clearing filter restores both names");
                foreach (var mode in new[] { "light", "dark" })
                {
                    await NativeAppearanceIdle(() => form.SetColorTheme(mode));
                    await CaptureComparison(mode);
                    var trail = Descendants(right).OfType<ToolStrip>().Single(bar => bar.AccessibleName == $"Pane {right.PaneNumber} breadcrumb");
                    Check(trail.Items.OfType<ToolStripButton>().Any(i => i.Text == "2026" && i.Placement == ToolStripItemPlacement.Main &&
                        i.Visible && trail.ClientRectangle.Contains(i.Bounds)), $"{mode} breadcrumb retains the current folder after hiding ancestors");
                }
                form.SetColorTheme("light");
                foreach (string language in new[] { "en", "ja", "zh-CN", "ko" })
                {
                    form.SetLanguage(language);
                    Check(Descendants(left).OfType<Label>().Any(label => label.Visible && label.Text == new UiText(language).T("Local")) &&
                        Descendants(right).OfType<Label>().Any(label => label.Visible && label.Text == new UiText(language).T("Server · {0}", "121.5")), language + " labels distinguish local and server alias without color");
                }
                using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(25));
                foreach (string alias in new[] { profile.Alias, second.Alias })
                {
                    while (workspace.Catalog.IsBuilding(alias)) await Task.Delay(15, timeout.Token);
                    int expectedCount = alias == second.Alias ? labExpectedEntries : 5;
                    Check(workspace.Catalog.Count(alias) == expectedCount && workspace.Catalog.Error(alias) == null,
                        $"{alias} scans full selected subtree: {workspace.Catalog.Count(alias)} indexed, error={workspace.Catalog.Error(alias) ?? "none"}");
                }
                var question = "121.5:train.py";
                Check((await workspace.QueryAsync(question, [], 50, default)) is [{ FullPath: "sftp://121.5/projects/results/2026/train.py" }], "Alias plus file name matches exactly one server");
                var hits = await workspace.QueryAsync("train.py", [], 50, default);
                Check(hits.Count == 3 && hits.Count(h => SftpPath.HasScheme(h.FullPath)) == 2, "Address search merges local and both servers");
                var pathHits = await workspace.QueryAsync("121.5:results/2026", [], 50, default);
                Check(pathHits.Any(h => h.FullPath == "sftp://121.5/projects/results/2026" && h.IsDirectory)
                    && pathHits.All(h => h.FullPath.StartsWith("sftp://121.5/")), "Alias restricts path search to one server");
                Check((await workspace.QueryAsync("121.5:outside", [], 50, default)).Count == 0, "Search never includes names outside the chosen root");
                var address = Descendants(left).OfType<TextBox>().Single(box => box.AccessibleName == "Pane 1 address");
                var wideTimes = new List<double>();
                for (int sample = 0; sample < 20; sample++)
                {
                    long start = Stopwatch.GetTimestamp();
                    await Search(left, address, sample % 2 == 0 ? "Lab:sample" : "Lab:sample-");
                    form.OwnedForms.OfType<AddressCandidates>().Single(popup => popup.Visible).Refresh();
                    wideTimes.Add(Stopwatch.GetElapsedTime(start).TotalMilliseconds);
                    if (left.SearchCandidates.Count != 50 || left.SearchCandidates.Any(m => !m.FullPath.StartsWith("sftp://Lab/")))
                        throw new InvalidOperationException($"Invalid search limit or origin: {left.SearchCandidates.Count}");
                }
                wideTimes.Sort();
                Console.WriteLine($"SFTP_WIDE_POPUP catalog={workspace.Catalog.Count("Lab")} visible_candidates=50 samples=20 median_ms={wideTimes[9]:F1} p95_ms={wideTimes[18]:F1} max_ms={wideTimes[19]:F1} includes_debounce_ms=25");
                await Search(left, address, "Lab:sample-50009.csv");
                Check(left.SearchCandidates is [{ FullPath: "sftp://Lab/projects/catalog/batch/csv/sample-50009.csv" }],
                    "Full Lab index finds the last generated CSV entry without truncation");
                Capture("large-search", form.OwnedForms.OfType<AddressCandidates>().Single(popup => popup.Visible));
                var popupTimes = new List<double>();
                for (int sample = 0; sample < 10; sample++)
                {
                    long start = Stopwatch.GetTimestamp();
                    await Search(left, address, sample % 2 == 0 ? "train" : "train.py");
                    form.OwnedForms.OfType<AddressCandidates>().Single(popup => popup.Visible).Refresh();
                    popupTimes.Add(Stopwatch.GetElapsedTime(start).TotalMilliseconds);
                }
                popupTimes.Sort();
                Console.WriteLine($"SFTP_POPUP from_address_text_to_painted_popup_samples={popupTimes.Count} median_ms={popupTimes[4]:F1} max_ms={popupTimes[^1]:F1} includes_debounce_ms=50");
                Check(left.SearchCandidates.Count == 3, "Mixed address popup shows same names from three locations");
                Capture("mixed", form.OwnedForms.OfType<AddressCandidates>().Single(popup => popup.Visible));
                var resourcesBefore = SampleShellResources(0);
                var timer = Stopwatch.StartNew();
                for (int i = 0; i < 20; i++)
                {
                    right.FilterBoxText = "보고서";
                    right.ApplyFilter();
                    right.FilterBoxText = "";
                    right.ApplyFilter();
                    browser.Refresh();
                }
                timer.Stop();
                var resourcesAfter = SampleShellResources(20);
                Console.WriteLine($"SFTP_UI filter_pairs=20 elapsed_ms={timer.Elapsed.TotalMilliseconds:F1} gdi_delta={(int)resourcesAfter.Gdi - (int)resourcesBefore.Gdi} user_delta={(int)resourcesAfter.User - (int)resourcesBefore.User}");
                Check(browser.ItemCount == 2 && resourcesAfter.Gdi <= resourcesBefore.Gdi + 5 && resourcesAfter.User <= resourcesBefore.User + 5,
                    "Repeated filters restore all rows without accumulating native handles");
                await ServerExtensionChecks(form, right, site, tree, Capture);
                await Search(left, address, "121.5:보고서");
                Check(left.SearchCandidates.Single().FullPath.EndsWith("/보고서 #1%.txt"), "Non-ASCII, space, # and % survive the address popup");
                Capture("search", form.OwnedForms.OfType<AddressCandidates>().Single(popup => popup.Visible));
                await MoreKey(address, Keys.Enter);
                while (left.ActiveRemote?.SelectedPaths.Count != 1) await Task.Delay(15, timeout.Token);
                Check(left.TabCount == 2 && left.ActiveRemote.SelectedPaths[0].EndsWith("/보고서 #1%.txt"), "Enter opens exact server result in separate tab");
                left.CloseTab();
                Check(left.CurrentPath == local, "Closing server result returns to the unchanged local folder");
                left.ReopenTab();
                Check(left.ActiveRemote?.LocationPath.Path == "/projects/results/2026", "Reopen restores server address");
                left.CloseTab();
                void DismissTransfer(string name)
                {
                    form.BeginInvoke(() =>
                    {
                        var dialog = Application.OpenForms.Cast<Form>().Single(f => f.Modal);
                        Capture(name, dialog);
                        dialog.Close();
                    });
                }
                DismissTransfer("upload");
                Check(!SftpTransferDialog.Run(form, ui, null, [Path.Combine(local, "train.py")], site, "/projects") &&
                    !File.Exists(Path.Combine(tree, "source/projects/train.py")), "Closing upload confirmation writes nothing");
                DismissTransfer("download");
                Check(!SftpTransferDialog.Run(form, ui, site, ["/projects/results/2026/train.py"], null, output) &&
                    !File.Exists(Path.Combine(output, "train.py")), "Closing download confirmation writes nothing");
                // Drive the actual server pane action, not just the transfer engine. Source and destination
                // differ from the earlier picker examples, which deliberately used a separate folder.
                await browser.LoadAsync(site, "/projects/results/2026", "보고서 #1%.txt");
                string incoming = Path.Combine(local, "보고서 #1%.txt");
                form.BeginInvoke(() =>
                {
                    var dialog = Application.OpenForms.OfType<SftpTransferDialog>().Single();
                    Check(dialog.Controls.Find("TransferToPath", true).Single().AccessibleName == incoming,
                        "Pane action confirms the precise final local name, including # and %");
                    Capture("pane-copy", dialog);
                    ((Button)dialog.Controls.Find("TransferCopy", true).Single()).PerformClick();
                });
                copySelection.PerformButtonClick();
                Check(File.ReadAllText(incoming) == "notes" && File.ReadAllText(Path.Combine(local, "train.py")) == "local",
                    "Server pane action downloads into the displayed local pane without touching the similarly named file");
                await browser.LoadAsync(site, "/projects/results");
                left.SelectTab(0);
                var shell = left.ActiveView!;
                string localTrain = Path.Combine(local, "train.py");
                await OitReady(shell);
                // The transfer refreshes DefView asynchronously. The previous item
                // count can still be known while its rows are being replaced.
                while (!ListedPaths(shell).Contains(incoming)) await Task.Delay(15, timeout.Token);
                await CfdClick(shell, CfdRow(shell, localTrain), false);
                Check(CfdSame(SelectedPaths(shell), [localTrain]) && form.OtherPane() == right,
                    $"Local row click selects train.py for upload: selected={shell.SelectionCount}, target={form.OtherPane()?.PaneNumber}");
                form.BeginInvoke(() =>
                {
                    var dialog = Application.OpenForms.OfType<SftpTransferDialog>().Single();
                    Check(dialog.Controls.Find("TransferCopy", true).Single().Text.Contains("121.5 · results"),
                        "Final upload action names the server and target folder");
                    Check(dialog.Controls.Find("TransferToPath", true).Single().AccessibleName == "/projects/results/train.py",
                        "Upload from native local selection names the exact opposite directory");
                    var count = dialog.Controls.Find("TransferItems", true).Single();
                    void Confirm()
                    {
                        Capture("pane-upload", dialog);
                        ((Button)dialog.Controls.Find("TransferCopy", true).Single()).PerformClick();
                        Capture("progress", dialog);
                    }
                    if (count.Text.Contains('·')) Confirm();
                    else count.TextChanged += (_, _) => dialog.BeginInvoke(Confirm);
                });
                form.TransferSelection(false);
                Check(File.ReadAllText(Path.Combine(tree, "source/projects/results/train.py")) == "local" && File.ReadAllText(localTrain) == "local",
                    "Native Windows selection uploads to the chosen pane, preserving the source");
                string dropped = Path.Join(root, "drop #2.txt");
                File.WriteAllText(dropped, "drop-copy");
                var data = new DataObject(DataFormats.FileDrop, new[] { dropped });
                var drag = new DragEventArgs(data, 0, 0, 0, DragDropEffects.Copy | DragDropEffects.Move, DragDropEffects.None);
                foreach (string evt in new[] { "OnDragEnter", "OnDragOver", "OnDragDrop" })
                    typeof(Control).GetMethod(evt, System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.NonPublic)!.Invoke(browser.DropSurface, [drag]);
                Check(drag.Effect == DragDropEffects.Copy, "FileDrop on the actual server list accepts copy only, never move");
                var dropClosed = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
                form.BeginInvoke(() =>
                {
                    var dropDialog = Application.OpenForms.OfType<SftpTransferDialog>().Single();
                    dropDialog.FormClosed += (_, _) => dropClosed.SetResult();
                    Check(dropDialog.Controls.Find("TransferToPath", true).Single().AccessibleName == "/projects/results/drop #2.txt", "FileDrop requests confirmation for the exact target");
                    var count = dropDialog.Controls.Find("TransferItems", true).Single();
                    void ConfirmDrop()
                    {
                        Check(count.Text.Contains("9바이트") && dropDialog.Controls.Find("TransferToEndpoint", true).Single().Text.Contains("영역 2"),
                            "FileDrop confirms both the target pane and the computed size");
                        Capture("drop", dropDialog);
                        ((Button)dropDialog.Controls.Find("TransferCopy", true).Single()).PerformClick();
                    }
                    if (count.Text.Contains('·')) ConfirmDrop();
                    else count.TextChanged += (_, _) => dropDialog.BeginInvoke(ConfirmDrop);
                });
                string delivered = Path.Join(tree, "source/projects/results/drop #2.txt");
                await dropClosed.Task.WaitAsync(timeout.Token);
                Check(File.ReadAllText(delivered) == "drop-copy" && File.ReadAllText(dropped) == "drop-copy", "FileDrop uploads bytes without removing the local source");
                string folder = Directory.CreateDirectory(Path.Combine(local, "upload")).FullName;
                Directory.CreateDirectory(Path.Combine(folder, "empty"));
                byte[] payload = Enumerable.Range(0, 180000).Select(i => (byte)i).ToArray();
                File.WriteAllBytes(Path.Combine(folder, "한글 #1%.bin"), payload);
                form.BeginInvoke(() =>
                {
                    var dialog = Application.OpenForms.OfType<SftpTransferDialog>().Single();
                    ((Button)dialog.Controls.Find("TransferCopy", true).Single()).PerformClick();
                });
                Check(SftpTransferDialog.Run(form, ui, null, [Path.Combine(local, "train.py")], site, "/projects")
                    && File.ReadAllText(Path.Combine(tree, "source/projects/train.py")) == "local", "Upload confirmation transfers the selected file to the stated location");
                await SftpTransfer.CopyAsync(null, [folder], site, "/projects", null, default);
                await SftpTransfer.CopyAsync(site, ["/projects/upload"], other, "/projects", null, default);
                await SftpTransfer.CopyAsync(other, ["/projects/upload"], null, output, null, default);
                Check(Directory.Exists(Path.Combine(output, "upload", "empty")) && File.ReadAllBytes(Path.Combine(output, "upload", "한글 #1%.bin")).SequenceEqual(payload)
                    && File.Exists(Path.Combine(folder, "한글 #1%.bin")), "Upload, server-to-server and download preserve bytes, empty directories and originals");
                string bulk = Path.Join(root, "payload.bin");
                using (var bulkFile = File.Create(bulk)) bulkFile.SetLength(8 * 1024 * 1024);
                using (var interrupt = new CancellationTokenSource())
                {
                    var progress = new Progress<SftpProgress>(p =>
                    {
                        if (p.BytesTransferred > 0 && p.BytesTransferred < p.TotalBytes) interrupt.Cancel();
                    });
                    bool interrupted = false;
                    try { await SftpTransfer.CopyAsync(null, [bulk], site, "/", progress, interrupt.Token); }
                    catch (OperationCanceledException) when (interrupt.IsCancellationRequested) { interrupted = true; }
                    string sourceRoot = Path.Join(tree, "source");
                    Check(interrupted && new FileInfo(bulk).Length == 8 * 1024 * 1024
                        && !File.Exists(Path.Join(sourceRoot, "payload.bin"))
                        && !Directory.EnumerateFiles(sourceRoot, ".foldersplitter-tmp-*").Any(),
                        "Cancelling during an active upload keeps the source and removes the partial destination");
                }
                form.BeginInvoke(() =>
                {
                    var dialog = Application.OpenForms.OfType<SftpTransferDialog>().Single();
                    var detail = dialog.Controls.Find("TransferRate", true).Single();
                    void OnBytes(object? _, EventArgs e)
                    {
                        if (!detail.Text.Contains("초당")) return;
                        detail.TextChanged -= OnBytes;
                        dialog.BeginInvoke(() =>
                        {
                            Check(dialog.Controls.Find("TransferItems", true).Single().Text.Contains("MB") && detail.Visible && detail.Text.Contains("초"),
                                "Large transfer shows size, measured speed and approximate time remaining");
                            Capture("bytes", dialog);
                        });
                    }
                    detail.TextChanged += OnBytes;
                    StartSampling();
                    ((Button)dialog.Controls.Find("TransferCopy", true).Single()).PerformClick();
                });
                bool bulkTransferred = SftpTransferDialog.Run(form, ui, null, [bulk], site, "/");
                StopSampling("TRANSFER mib=8 server_asyncio_sleep_requested_per_write_ms=5");
                Check(bulkTransferred && new FileInfo(Path.Join(tree, "source/payload.bin")).Length == 8 * 1024 * 1024 && tickDelays.Count > 0,
                    "Upload dialog dispatches real WM_TIMER input during an 8 MiB transfer");
                bool conflict = false;
                try { await SftpTransfer.CopyAsync(site, ["/projects/results/2026/train.py"], null, local, null, default); }
                catch (IOException) { conflict = true; }
                Check(conflict && File.ReadAllText(Path.Combine(local, "train.py")) == "local", "Conflict leaves existing local file untouched");
                conflict = false;
                try { await SftpTransfer.CopyAsync(null, [Path.Combine(local, "train.py")], site, "/projects/results/2026", null, default); }
                catch (IOException) { conflict = true; }
                Check(conflict && File.ReadAllText(Path.Combine(tree, "source/projects/results/2026/train.py")) == "source", "Upload conflict does not replace server file");
                void HandleConflict(string action, Action? beforeDecision = null, bool keepAll = false, bool saveCopy = false)
                {
                    form.BeginInvoke(() =>
                    {
                        var dialog = Application.OpenForms.OfType<SftpTransferDialog>().Single();
                        var keep = (Button)dialog.Controls.Find("TransferKeepBoth", true).Single();
                        var next = (Button)dialog.Controls.Find("Transfer" + action, true).Single();
                        var close = (Button)dialog.Controls.Find("TransferClose", true).Single();
                        keep.VisibleChanged += (_, _) =>
                        {
                            if (!keep.Visible) return;
                            dialog.BeginInvoke(() =>
                            {
                                if (!next.Visible || next == dialog.AcceptButton) throw new InvalidOperationException("Missing action or unsafe conflict default");
                                if (keepAll)
                                {
                                    var allFiles = (CheckBox)dialog.Controls.Find("TransferApplyRemaining", true).Single();
                                    if (!allFiles.Visible) throw new InvalidOperationException("Missing batch option for multiple conflicts");
                                    allFiles.Checked = true;
                                    Check(!dialog.Controls.Find("TransferReplace", true).Single().Enabled && dialog.Controls.Find("TransferSkip", true).Single().Enabled,
                                        "Batch actions offer skip and keep both but never overwrite");
                                    Capture("batch", dialog);
                                }
                                else if (beforeDecision == null) Capture(action == "Skip" ? "skip" : action == "Replace" ? "replace" : "conflict", dialog);
                                close.VisibleChanged += (_, _) =>
                                {
                                    if (!close.Visible) return;
                                    dialog.BeginInvoke(() =>
                                    {
                                        if (dialog.Controls.Find("TransferErrorMessage", true).Single().Text.Contains(".bak")) Capture("transfer-failure", dialog);
                                        if (saveCopy)
                                        {
                                            var retry = (Button)dialog.Controls.Find("TransferRetry", true).Single();
                                            if (!retry.Visible || dialog.AcceptButton == retry) throw new InvalidOperationException("Missing or unsafe save-as action");
                                            retry.PerformClick();
                                        }
                                        else close.PerformClick();
                                    });
                                };
                                beforeDecision?.Invoke();
                                next.PerformClick();
                            });
                        };
                        ((Button)dialog.Controls.Find("TransferCopy", true).Single()).PerformClick();
                    });
                }
                File.WriteAllText(Path.Join(local, "train (2).py"), "previous");
                HandleConflict("KeepBoth");
                Check(SftpTransferDialog.Run(form, ui, site, ["/projects/results/2026/train.py"], null, local) &&
                    File.ReadAllText(Path.Join(local, "train.py")) == "local" && File.ReadAllText(Path.Join(local, "train (2).py")) == "previous" &&
                    File.ReadAllText(Path.Join(local, "train (3).py")) == "source", "Keep both proposes the first free local name without replacing either file");
                HandleConflict("Skip");
                Check(SftpTransferDialog.Run(form, ui, null, [localTrain, incoming], site, "/projects") &&
                    File.ReadAllText(Path.Join(tree, "source/projects/보고서 #1%.txt")) == "notes" && File.ReadAllText(Path.Join(tree, "source/projects/train.py")) == "local",
                    "Skip in the upload dialog preserves the conflicting file and copies remaining files");
                await CaptureComparison("after-copy");
                string previous = Path.Join(tree, "source/projects/results/2026/train.py");
                string backup = Path.Join(tree, "source/projects/results/2026/train.py.bak");
                HandleConflict("Replace", () => File.WriteAllText(previous, "edited elsewhere"));
                Check(!SftpTransferDialog.Run(form, ui, null, [localTrain], site, "/projects/results/2026") &&
                    File.ReadAllText(previous) == "edited elsewhere" && !File.Exists(backup), "Remote target modified after the comparison is not replaced");
                HandleConflict("Replace", () => File.WriteAllText(backup, "reserved"));
                Check(!SftpTransferDialog.Run(form, ui, null, [localTrain], site, "/projects/results/2026") &&
                    File.ReadAllText(previous) == "edited elsewhere" && File.ReadAllText(backup) == "reserved", "Losing the backup name race changes neither remote file");
                HandleConflict("Replace");
                Check(SftpTransferDialog.Run(form, ui, null, [localTrain], site, "/projects/results/2026") &&
                    File.ReadAllText(previous) == "local" && File.ReadAllText(Path.Join(tree, "source/projects/results/2026/train.py.bak.2")) == "edited elsewhere" &&
                    File.ReadAllText(backup) == "reserved", "Explicit update publishes the modified file at the original remote path and backs up existing bytes");
                var unsupported = Path.Join(root, "no-replace.py");
                string untouched = Path.Join(tree, "source/projects/no-replace.py");
                File.WriteAllText(unsupported, "updated");
                File.WriteAllText(untouched, "old server");
                HandleConflict("Replace");
                Check(!SftpTransferDialog.Run(form, ui, null, [unsupported], site, "/projects") &&
                    File.ReadAllText(untouched) == "old server" && File.ReadAllText(Path.Join(tree, "source/projects/no-replace.py.bak")) == "old server",
                    "Server rejecting atomic replacement keeps the original path and verified backup intact");
                HandleConflict("Replace", saveCopy: true);
                Check(SftpTransferDialog.Run(form, ui, null, [unsupported], site, "/projects") && File.ReadAllText(untouched) == "old server" &&
                    File.ReadAllText(Path.Join(tree, "source/projects/no-replace (2).py")) == "updated", "After atomic rejection, Save as copy leaves the original intact");
                string batchRoot = Directory.CreateDirectory(Path.Join(tree, "source", "batch")).FullName;
                File.WriteAllText(Path.Join(batchRoot, "train.py"), "old");
                HandleConflict("Replace");
                Check(SftpTransferDialog.Run(form, ui, null, [localTrain, incoming], site, "/batch") &&
                    File.ReadAllText(Path.Join(batchRoot, "train.py.bak")) == "old" && File.ReadAllText(Path.Join(batchRoot, "train.py")) == "local" &&
                    File.ReadAllText(Path.Join(batchRoot, "보고서 #1%.txt")) == "notes", "Per-file batch replacement keeps backups separate from other incoming files");
                HandleConflict("KeepBoth", keepAll: true);
                Check(SftpTransferDialog.Run(form, ui, null, [localTrain, incoming], site, "/batch") &&
                    File.ReadAllText(Path.Join(batchRoot, "train (2).py")) == "local" && File.ReadAllText(Path.Join(batchRoot, "보고서 #1% (2).txt")) == "notes" &&
                    File.ReadAllText(Path.Join(batchRoot, "train.py.bak")) == "old", "Keep-all copies both conflicts under new names and leaves the backup unchanged");
                HandleConflict("Skip", keepAll: true);
                Check(SftpTransferDialog.Run(form, ui, null, [localTrain, incoming, dropped], site, "/batch") &&
                    File.ReadAllText(Path.Join(batchRoot, "drop #2.txt")) == "drop-copy" && !File.Exists(Path.Join(batchRoot, "보고서 #1% (3).txt")) &&
                    File.ReadAllText(Path.Join(batchRoot, "train.py.bak")) == "old", "Batch skip preserves collisions and still transfers the non-conflicting file");
                string localOut = Directory.CreateDirectory(Path.Join(root, "replace-local")).FullName;
                File.WriteAllText(Path.Join(localOut, "train.py"), "previous local");
                HandleConflict("Replace");
                Check(SftpTransferDialog.Run(form, ui, site, ["/projects/results/2026/train.py"], null, localOut) &&
                    File.ReadAllText(Path.Join(localOut, "train.py")) == "local" && File.ReadAllText(Path.Join(localOut, "train.py.bak")) == "previous local",
                    "Download update also preserves a backup of the local file");
                using var cancellation = new CancellationTokenSource();
                cancellation.Cancel();
                bool cancelled = false;
                try { await SftpTransfer.CopyAsync(site, ["/projects/results/2026/train.py"], null, output, null, cancellation.Token); }
                catch (OperationCanceledException) { cancelled = true; }
                Check(cancelled && !File.Exists(Path.Combine(output, "train.py")), "Cancelled copy creates no target file");
                await ServerFileChecks(form, right, site, Path.Join(tree, "source"), Capture);
                await ServerEditChecks(form, right, site, Path.Join(tree, "source"), Capture);
                await ServerAutoSaveChecks(form, right, site, tree, Capture);
                await CheckUnconfirmedSaves(form, tree, site.Profile);
                using var tabsDeadline = new CancellationTokenSource(TimeSpan.FromSeconds(15));
                (uint Gdi, uint User) tabResources = default;
                for (int cycle = 1; cycle <= 40; cycle++)
                {
                    right.AddTab("sftp://Lab/projects/results");
                    while (right.ActiveRemote?.ItemCount != 1) await Task.Delay(10, tabsDeadline.Token);
                    if (cycle == 1)
                    {
                        await CaptureComparison("full-index");
                        Check(copySelection.Placement == ToolStripItemPlacement.Main && !copySelection.Enabled && copySelection.Visible,
                            "Connected server without selection keeps the disabled download action on the main toolbar");
                        var rows = (ListView)right.ActiveRemote!.DropSurface;
                        Console.WriteLine($"SFTP_COLUMNS visible={rows.ClientSize.Width} native={SendMessage(rows.Handle,0x101D,0,0)}+{SendMessage(rows.Handle,0x101D,1,0)}+{SendMessage(rows.Handle,0x101D,2,0)}");
                        Check((ScrollInfo(rows.Handle, -6).State & 0x18000) != 0,
                            $"Server list fits without horizontal scrolling, width={rows.ClientSize.Width} columns={string.Join(',', rows.Columns.Cast<ColumnHeader>().Select(c => c.Width))}");
                    }
                    right.CloseTab();
                    await NativeAppearanceIdle(form.Refresh);
                    // The first server tab creates one-time objects that the window keeps.
                    // Later open/close cycles must not add more, so measure them from here.
                    if (cycle == 1) tabResources = SampleShellResources(cycle);
                    else if (cycle % 10 == 0 && cycle < 40) SampleShellResources(cycle);
                }
                var afterTabs = SampleShellResources(40);
                Console.WriteLine($"SFTP_TABS new_and_close=40 warm_up=1 gdi_delta={(int)afterTabs.Gdi - (int)tabResources.Gdi} user_delta={(int)afterTabs.User - (int)tabResources.User}");
                Check(right.ActiveRemote == browser && afterTabs.Gdi <= tabResources.Gdi + 6 && afterTabs.User <= tabResources.User + 6,
                    "Opening and closing server tabs restores the pin and does not retain views");
                // Keep the independent full-GC heap measurement out of the warm tab resource baseline.
                await ServerChecksumChecks(site, other, tree);
                await ServerLargeEditChecks(form, site, tree, 64L * 1024 * 1024, "대용량 발표자료 [64MiB+].pptx");
                // Opt in: two local copies and two server copies share the loopback volume.
                if (Environment.GetEnvironmentVariable("FS_QA_SFTP_2GIB") == "1")
                    await ServerLargeEditChecks(form, site, tree, 1L << 31, "대용량 작업물 [2GiB+].raw");
                long largeStart = Stopwatch.GetTimestamp();
                await browser.LoadAsync(site, "/many", "result-0192.csv");
                browser.Refresh();
                Console.WriteLine($"SFTP_LARGE_OPEN rows=1000 sftp_list_to_first_paint_ms={Stopwatch.GetElapsedTime(largeStart).TotalMilliseconds:F1}");
                Check(browser.ItemCount == 1000 && browser.SelectedPaths.SequenceEqual(["/many/result-0192.csv"]),
                    "A file outside the first screen of a large SFTP folder is selected by name");
                long beforeFilter = GC.GetAllocatedBytesForCurrentThread();
                timer.Restart();
                for (int pass = 0; pass < 5; pass++)
                {
                    browser.SetFilter("result-019");
                    browser.Refresh();
                    if (browser.ItemCount != 10 || browser.SelectedPaths.Single() != "/many/result-0192.csv")
                        throw new InvalidOperationException("The selected file did not follow the narrowed results");
                    browser.SetFilter("");
                    browser.Refresh();
                }
                timer.Stop();
                Console.WriteLine($"SFTP_LARGE files=1000 filter_pairs=5 elapsed_ms={timer.Elapsed.TotalMilliseconds:F1} allocated_bytes={GC.GetAllocatedBytesForCurrentThread() - beforeFilter}");
                Check(browser.SelectedPaths.SequenceEqual(["/many/result-0192.csv"]) && browser.ItemCount == 1000, "Clear filter retains selection by name, not row");
                await CaptureComparison("large");
                Check(copySelection is { Visible: true, Enabled: true, Placement: ToolStripItemPlacement.Main } &&
                    copySelection.Owner!.ClientRectangle.Contains(copySelection.Bounds) && copySelection.Text!.Contains("다운로드"),
                    "Switching focus and tabs retains the visible, enabled download action for the selected CSV");
                Check(Descendants(right).OfType<Label>().Any(s => s.Text.Contains("검색 범위 밖 · /projects만 검색")), "Current directory outside the indexed subtree is explained");
                try { await site.UseAsync(client => client.GetAttributes("/.qa-disconnect"), default); }
                catch (Exception ex) when (ex is Renci.SshNet.Common.SshException or IOException or OperationCanceledException or ObjectDisposedException)
                { Console.WriteLine($"SFTP_DROP {ex.GetType().Name} connected={site.IsConnected}"); }
                using var lost = new CancellationTokenSource(TimeSpan.FromSeconds(3));
                while (browser.Connection != null) await Task.Delay(10, lost.Token);
                Check(!copySelection.Visible && browser.SelectedPaths.Count == 0 && (await workspace.QueryAsync("121.5:train", [], 50, default)).Count == 0
                    && (await workspace.QueryAsync("Lab:train", [], 50, default)).Count > 0, "Transport loss disables stale transfers and search without disrupting the other server");
                await NativeAppearanceDispatch(form);
                left.ActiveView!.RefreshItemCount();
                nint localList = NativeAppearanceList(left.ActiveView!);
                int localRows = (int)SendMessage(localList, 0x1004, 0, 0);
                Check(DemoIsVisible(localList) && localRows >= 2 && NativeAppearanceRowHeight(localList) > 0,
                    $"Transport loss keeps the native local list visible with {localRows} real rows");
                await CaptureComparison("disconnected");
                Check(Descendants(right).OfType<Label>().Any(s => s.Visible && s.Text.Contains("영역 2") && s.Text.Contains("121.5 · /many")),
                    "Offline pane identifies its pane number, server alias and last folder without pretending the alias is a host");
                Check(!Descendants(left).OfType<Label>().Any(s => s.Text.Contains("업로드 완료")), "Previous upload success is not shown after its server disconnects");
                redraw.ReleaseHandle();
                var reconnect = Descendants(browser).OfType<Button>().Single(b => b.Visible && b.Text == ui.T("Reconnect"));
                form.BeginInvoke(EnterTestPassword);
                reconnect.PerformClick();
                using var recovery = new CancellationTokenSource(TimeSpan.FromSeconds(6));
                while (!browser.CanTransfer) await Task.Delay(10, recovery.Token);
                Check(browser.ItemCount == 1000 && browser.LocationPath.Path == "/many" && browser.SelectedPaths.Count == 0,
                    "Reconnect button restores the disconnected folder, not an old selection or the login root");
                var connected = browser.Connection!;
                async Task IncludeHere()
                {
                    var list = (ListView)browser.DropSurface;
                    list.ContextMenuStrip!.Show(list, new Point(16, 20));
                    var menu = TgVisibleMenu(ui.T("Show hidden server items"));
                    var add = menu.Items.OfType<ToolStripMenuItem>().Single(i => i.Name == "ServerIncludeFolder");
                    add.PerformClick();
                    menu.Close();
                    using var deadline = new CancellationTokenSource(TimeSpan.FromSeconds(15));
                    while (workspace.Catalog.IsBuilding(profile.Alias)) await Task.Delay(15, deadline.Token);
                }
                await IncludeHere();
                Check(browser.Connection == connected && connected.Root == "/projects" && browser.LocationPath.Path == "/many"
                    && workspace.Find(profile.Alias)!.SearchPaths.Split('\n').ToHashSet().SetEquals(["/projects", "/many"])
                    && (await workspace.QueryAsync("121.5:result-0192.csv", [], 10, default)) is [{ FullPath: "sftp://121.5/many/result-0192.csv" }]
                    && (await workspace.QueryAsync("121.5:outside.txt", [], 10, default)).Count == 0,
                    "Include current folder keeps the connection, start folder and existing search scope");
                await browser.LoadAsync(connected, "/");
                await IncludeHere();
                Check(workspace.Find(profile.Alias)!.SearchPaths == "/" && connected.Root == "/projects"
                    && (await workspace.QueryAsync("121.5:outside.txt", [], 10, default)) is [{ FullPath: "sftp://121.5/outside.txt" }]
                    && (await workspace.QueryAsync("121.5:result-0192.csv", [], 10, default)).Count == 1,
                    "Selecting the server root includes files outside the start folder exactly once");
                workspace.Catalog.Refresh(other);
                workspace.Disconnect("Lab", forget: true);
                Check(!other.IsConnected && (await workspace.QueryAsync("Lab:train", [], 50, default)).Count == 0, "Explicit disconnect also removes results during refresh");
                await Task.Run(TimeCatalogSearch);
            }
            catch (Exception ex) { failures++; Console.Error.WriteLine("FAIL " + ex); }
            finally { form.ExitApplication(); }
        };
        Application.Run(form);
        Console.WriteLine($"SFTP_RESULT checks={checks} failures={failures}");
        return failures == 0 ? 0 : 1;
    }

    private static async Task ServerSearchScopeChecks(MainForm form, UiText ui, string root, string tree,
        SftpProfile pinnedSource, string password, Action<string, Form?> capture)
    {
        Check(SftpProfileStore.TryNormalizeSearchPaths("/Work #5%/한글\r\n\n/Data/\n/data\n/Data", out string paths)
            && paths == "/Work #5%/한글\n/Data\n/data", "POSIX search folders preserve spaces, Unicode, punctuation and case");
        const string scopeAlias = "Scope";
        string scopeSession = Path.Join(root, "scope.json");
        var baseProfile = pinnedSource with
        {
            Alias = scopeAlias,
            StartPath = "/projects",
            KeyFile = "",
            IndexEnabled = false,
            SearchPaths = ""
        };
        SftpProfileStore.Save(scopeSession, [baseProfile]);

        form.BeginInvoke(() =>
        {
            var edit = Application.OpenForms.OfType<SftpProfileDialog>().Single();
            var indexEnabled = (CheckBox)edit.Controls.Find("SftpIndexEnabled", true).Single();
            var searchPaths = (TextBox)edit.Controls.Find("SftpSearchPaths", true).Single();
            var save = (Button)edit.Controls.Find("SftpSave", true).Single();
            indexEnabled.Checked = true;
            searchPaths.Text = "projects";
            Check(!save.Enabled, "Relative search path disables Save in SftpProfileDialog");
            searchPaths.Text = "/projects/../many";
            Check(!save.Enabled, "Parent traversal in search paths disables Save in SftpProfileDialog");
            searchPaths.Text = "/projects\r\n/many";
            Check(save.Enabled, "Valid absolute search paths enable Save in SftpProfileDialog");
            edit.PerformLayout();
            capture("search-folders", edit);
            searchPaths.Text = "\r\n/projects\r\n\r\n/many\r\n/projects\r\n";
            Check(save.Enabled, "Blank lines and duplicate search paths remain saveable in SftpProfileDialog");
            if (save.Enabled) save.PerformClick();
            else edit.Close();
        });
        using var settings = new SftpWorkspace(scopeSession, null);
        var edited = SftpProfileDialog.Edit(form, ui, baseProfile, settings);
        var expectedMulti = baseProfile with { IndexEnabled = true, SearchPaths = "/projects\n/many" };
        Check(edited == expectedMulti, "SftpProfileDialog saves normalized multi-root SearchPaths and preserves profile fields");
        if (edited is null) return;

        SftpProfileStore.Save(scopeSession, [edited]);
        var reloaded = SftpProfileStore.Load(scopeSession).Single();
        Check(reloaded == expectedMulti, "Saved profile retains the chosen search folders");

        var rejected = new FileInfo(Path.Join(tree, "rejected-exec.log"));
        long initialRejections = rejected.Exists ? rejected.Length : 0;
        using var scopeDeadline = new CancellationTokenSource(TimeSpan.FromSeconds(25));
        async Task WaitCatalogAsync(SftpCatalog catalog)
        {
            while (catalog.IsBuilding(scopeAlias))
                await Task.Delay(15, scopeDeadline.Token);
        }
        using var site = await SftpConnector.OpenAsync(reloaded, password, _ => false, scopeDeadline.Token);
        using var catalog = new SftpCatalog(scopeSession);
        bool Has(string name, string path) => catalog.Query(name, scopeAlias, 50, false, default) is [var hit]
            && hit.FullPath == "sftp://Scope" + path;
        bool Absent(string name) => catalog.Query(name, scopeAlias, 50, false, default).Count == 0;
        catalog.Start(site);
        await WaitCatalogAsync(catalog);
        Check(catalog.Error(scopeAlias) == null && Has("many", "/many") && Has("train.py", "/projects/results/2026/train.py")
            && Has("result-0192.csv", "/many/result-0192.csv") && Absent("outside.txt"),
            "Both configured trees are searchable, without exposing sibling files");

        site.SetSearchScope(reloaded with { SearchPaths = "/projects\n/many\n/projects/results\n/missing-search-root" });
        catalog.Refresh(site);
        await WaitCatalogAsync(catalog);
        Check(catalog.Status(scopeAlias).Gaps is { Skipped: 1, Limited: false }
            && Has("train.py", "/projects/results/2026/train.py") && Has("result-0999.csv", "/many/result-0999.csv")
            && Has("results", "/projects/results") && Absent("outside.txt"),
            "A missing folder reports a partial index; overlapping folders never duplicate matches");

        var narrowed = reloaded with { SearchPaths = "/many" };
        site.SetSearchScope(narrowed);
        catalog.Start(site);
        await WaitCatalogAsync(catalog);
        Check(site.Root == "/projects" && Has("result-0192.csv", "/many/result-0192.csv") && Absent("train.py"),
            "Search folders override, rather than extend, the opening folder");
        catalog.Stop(scopeAlias);

        using var reconnect = await SftpConnector.OpenAsync(narrowed, password, _ => false, scopeDeadline.Token);
        catalog.Start(reconnect);
        await WaitCatalogAsync(catalog);
        Check(Has("result-0192.csv", "/many/result-0192.csv") && Absent("train.py"), "Reconnect respects the narrowed search scope");
        bool leaked = false;
        reconnect.SetSearchScope(reloaded with { SearchPaths = "" });
        catalog.Changed += _ => leaked |= !Absent("result-0192.csv");
        catalog.Start(reconnect);
        await WaitCatalogAsync(catalog);
        await NativeAppearanceDispatch(form);
        Check(!leaked && Has("train.py", "/projects/results/2026/train.py") && Absent("result-0192.csv"),
            "Clearing the scope restores the start folder without reusing a different scope's cache");
        if (Environment.GetEnvironmentVariable("FS_QA_SFTP_SERVER_HASH") == "1")
        {
            rejected.Refresh();
            Check(rejected.Exists && rejected.Length - initialRejections == 2,
                "A rejected catalog command is not retried on refresh or scope changes, but is probed once on reconnect");
        }
    }
}

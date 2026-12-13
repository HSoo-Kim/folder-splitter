using QuadExplorer;

internal static partial class Program
{
    private static void RunConvenienceScenario(string root)
    {
        string baseFolder = Directory.CreateDirectory(Path.Combine(root, "Convenience")).FullName;
        string left = Directory.CreateDirectory(Path.Combine(baseFolder, "Left")).FullName;
        string right = Directory.CreateDirectory(Path.Combine(baseFolder, "Right")).FullName;
        string deep = Directory.CreateDirectory(Path.Combine(left, "Sub1", "Sub2")).FullName;
        string middle = Path.GetDirectoryName(deep)!;
        string copyMe = Path.Combine(left, "copy-me.txt");
        string moveMe = Path.Combine(left, "move-me.txt");
        File.WriteAllText(copyMe, "copy");
        File.WriteAllText(moveMe, "move");
        string session = Path.Combine(root, "convenience.json");
        SessionStore.Save(session, new SessionState
        {
            Layout = 2, Language = "en", ExplorerFavoritesImported = true,
            Panes = [new PaneState { Tabs = [left] }, new PaneState { Tabs = [right] }]
        });
        using var form = new MainForm(session, []);
        Exception? failure = null;
        form.Shown += async (_, _) =>
        {
            try
            {
                var pane = form.GetPane(0);
                var other = form.GetPane(1);
                foreach (var view in new[] { pane.ActiveView!, other.ActiveView! })
                    if (!view.HasNavigated) await NavigationSignal(view).WaitAsync(TimeSpan.FromSeconds(20));

                var (header, list, column) = await ReadyColumnDivider(pane.ActiveView!);
                nint At(int x) => (nint)(((column.Top + column.Bottom) / 2 << 16) | (x & 0xFFFF));
                int widthBefore = (int)SendMessage(list, 0x101D, 0, 0); // LVM_GETCOLUMNWIDTH
                PostMessage(header, 0x201, 1, At(column.Right - 1));
                PostMessage(header, 0x200, 1, At(column.Right + 90));
                var drained = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
                void Idle(object? sender, EventArgs args) { Application.Idle -= Idle; drained.TrySetResult(); }
                Application.Idle += Idle;
                await drained.Task.WaitAsync(TimeSpan.FromSeconds(10));
                int widthDuring = (int)SendMessage(list, 0x101D, 0, 0);
                bool pendingPaint = GetUpdateRect(list, 0, false);
                bool tracking = form.ColumnDividerDragging;
                PostMessage(header, 0x200, 1, At(column.Right + 40));
                PostMessage(header, 0x202, 0, At(column.Right + 40));
                var released = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
                void Released(object? sender, EventArgs args) { Application.Idle -= Released; released.TrySetResult(); }
                Application.Idle += Released;
                await released.Task.WaitAsync(TimeSpan.FromSeconds(10));
                int widthAfter = (int)SendMessage(list, 0x101D, 0, 0);
                // The header's grab offset inside the divider differs by a pixel between 96 and 120 DPI.
                int grab = widthDuring - (widthBefore + 90);
                Check(tracking && grab is >= 0 and <= 2 && !pendingPaint,
                    $"dragging a column divider resizes and repaints the column before the button is released " +
                    $"(tracking={tracking}, before={widthBefore}, during={widthDuring}, pending={pendingPaint})");
                Check(!form.ColumnDividerDragging && widthAfter == widthDuring - 50, "releasing the divider keeps the width where the mouse stopped");
                var segments = ExplorerPane.PathSegments(@"C:\Users\Someone\Data");
                Check(segments.Select(segment => segment.Label).SequenceEqual(["C:", "Users", "Someone", "Data"])
                    && segments[2].Path == @"C:\Users\Someone", "breadcrumb splits a drive path into folders");
                var share = ExplorerPane.PathSegments(@"\\server\share\reports");
                Check(share.Count == 2 && share[0].Label == @"\\server\share" && share[1].Path == @"\\server\share\reports",
                    "breadcrumb keeps a network share as one root");
                Check(ExplorerPane.PathSegments("::{20D04FE0-3AEA-1069-A2D8-08002B30309D}").Count == 0,
                    "shell locations without a path have no breadcrumb folders");

                pane.SelectTab(0);
                await Navigate(pane.ActiveView!, () => pane.Navigate(deep));
                pane.FocusFiles();
                var crumbs = pane.Breadcrumb.Items.Cast<ToolStripItem>().Where(item => item is ToolStripButton).Select(item => item.Text).ToList();
                Check(pane.Breadcrumb.Visible && crumbs.Contains("Sub1") && crumbs.Contains("Sub2"),
                    "the address bar shows clickable path segments");
                if (Environment.GetEnvironmentVariable("FOLDERSPLITTER_TAB_CAPTURE") is { Length: > 0 } captures)
                {
                    foreach (string mode in new[] { "light", "dark" })
                    {
                        form.SetColorTheme(mode);
                        form.Refresh();
                        using var shot = PrintForm(form, 2);
                        shot.Save(Path.Combine(captures, $"breadcrumb-{mode}.png"));
                    }
                    form.SetColorTheme("light");
                }
                var chevron = pane.Breadcrumb.Items.OfType<ToolStripDropDownButton>().Single(item => item.AccessibleName == "Subfolders of Sub1");
                chevron.ShowDropDown();
                Check(chevron.DropDownItems.Cast<ToolStripItem>().Any(item => item.Text == "Sub2"), "a segment's arrow lists its subfolders");
                chevron.HideDropDown();
                var sub1 = pane.Breadcrumb.Items.OfType<ToolStripButton>().Single(item => item.Text == "Sub1");
                await Navigate(pane.ActiveView!, () => sub1.PerformClick());
                Check(string.Equals(pane.CurrentPath, middle, StringComparison.OrdinalIgnoreCase), "clicking a segment opens that folder");
                Check(pane.RecentLocationChoices.Contains(deep, StringComparer.OrdinalIgnoreCase)
                    && pane.RecentLocationChoices.Contains(left, StringComparer.OrdinalIgnoreCase)
                    && !pane.RecentLocationChoices.Contains(middle, StringComparer.OrdinalIgnoreCase),
                    "recent locations list earlier folders but not the current one");
                pane.FocusAddress();
                Check(!pane.Breadcrumb.Visible, "editing the address shows the plain text box");
                await Navigate(pane.ActiveView!, () => pane.Navigate(left));
                pane.FocusFiles();

                var plus = pane.TabStrip.Items.Cast<ToolStripItem>().Single(item => item.AccessibleName == "Pane 1 new tab");
                int before = pane.TabCount;
                plus.PerformClick();
                Check(pane.TabCount == before + 1 && pane.ActiveView is null && pane.TabButtons[^1].Title == "New tab",
                    "the new tab button opens a blank tab");
                Check(pane.CaptureState().Tabs.Count == before, "a blank tab is not saved");
                pane.Navigate(right);
                var filled = pane.ActiveView!;
                if (!filled.HasNavigated) await NavigationSignal(filled).WaitAsync(TimeSpan.FromSeconds(20));
                Check(pane.TabCount == before + 1 && string.Equals(pane.CurrentPath, right, StringComparison.OrdinalIgnoreCase),
                    "typing a path in a blank tab opens it in that tab");
                pane.CloseTab();
                pane.SelectTab(0);

                var selected = SelectionSignal(pane.ActiveView!);
                await Navigate(pane.ActiveView!, () => pane.ActiveView!.NavigateAndSelect(copyMe));
                await selected.WaitAsync(TimeSpan.FromSeconds(10));
                await pane.UpdateSelectionSummary();
                Check(pane.SelectionSummary == "1 selected \u00B7 " + ExplorerPane.FormatSize(4),
                    "the status line shows the selection count and size");
                Check(ExplorerPane.PathsForClipboard([copyMe, moveMe]) == "\"" + copyMe + "\"\r\n\"" + moveMe + "\"",
                    "copy path quotes each selected item on its own line");
                var terminal = ExplorerPane.TerminalStartInfo(left, windowsTerminal: true);
                var shell = ExplorerPane.TerminalStartInfo(left, windowsTerminal: false);
                Check(terminal.FileName == "wt.exe" && terminal.ArgumentList.SequenceEqual(["-d", left])
                    && shell.FileName == "powershell.exe" && shell.WorkingDirectory == left,
                    "open terminal starts Windows Terminal in the folder, with PowerShell as fallback");

                Check(form.OtherPane() == other, "the other pane is the remaining visible pane");
                async Task Transfer(bool move)
                {
                    var finished = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
                    void Done(bool done, string? error) => finished.TrySetResult(done && error is null);
                    form.FileOperationFinished += Done;
                    try
                    {
                        form.TransferSelection(move);
                        Check(await finished.Task.WaitAsync(TimeSpan.FromSeconds(30)), move ? "move to the other pane completes" : "copy to the other pane completes");
                    }
                    finally { form.FileOperationFinished -= Done; }
                }
                await Transfer(move: false);
                Check(File.Exists(Path.Combine(right, "copy-me.txt")) && File.Exists(copyMe), "copy leaves the original and adds it to the other pane's folder");
                selected = SelectionSignal(pane.ActiveView!);
                await Navigate(pane.ActiveView!, () => pane.ActiveView!.NavigateAndSelect(moveMe));
                await selected.WaitAsync(TimeSpan.FromSeconds(10));
                await Transfer(move: true);
                Check(File.Exists(Path.Combine(right, "move-me.txt")) && !File.Exists(moveMe), "move takes the item to the other pane's folder");

                // A selected item can disappear before the Shell resolves it on the worker.
                string missing = Path.Combine(left, "vanished.txt");
                var copyError = new TaskCompletionSource<(bool, string?)>(TaskCreationOptions.RunContinuationsAsynchronously);
                FileOperations.Start([missing], right, move: false, owner: 0,
                    (done, error) => copyError.TrySetResult((done, error)));
                var (copiedMissing, copyProblem) = await copyError.Task.WaitAsync(TimeSpan.FromSeconds(20));
                Check(!copiedMissing && !string.IsNullOrEmpty(copyProblem) && !File.Exists(Path.Combine(right, "vanished.txt")),
                    "copy reports a disappeared source without exiting the application");
                var renameError = new TaskCompletionSource<(bool, string?)>(TaskCreationOptions.RunContinuationsAsynchronously);
                FileOperations.StartRename([(missing, "renamed.txt")], owner: 0,
                    (done, error) => renameError.TrySetResult((done, error)));
                var (renamedMissing, renameProblem) = await renameError.Task.WaitAsync(TimeSpan.FromSeconds(20));
                Check(!renamedMissing && !string.IsNullOrEmpty(renameProblem) && !File.Exists(Path.Combine(left, "renamed.txt")),
                    "bulk rename reports a disappeared source without exiting the application");

                // The initiating window can close before a finished operation posts its result.
                string lateSource = Path.Combine(left, "late-copy.txt");
                File.WriteAllText(lateSource, "late copy");
                using (var closedOwner = new Form())
                {
                    var releaseCompletion = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
                    _ = closedOwner.Handle;
                    var nativeFinished = new TaskCompletionSource<(bool, string?)>(TaskCreationOptions.RunContinuationsAsynchronously);
                    var completionReturned = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
                    bool callbackRan = false;
                    FileOperations.Start([lateSource], right, move: false, owner: 0, (done, error) =>
                    {
                        nativeFinished.TrySetResult((done, error));
                        releaseCompletion.Task.GetAwaiter().GetResult();
                        FileOperations.PostCompletion(closedOwner, () => callbackRan = true);
                        completionReturned.TrySetResult();
                    });
                    try
                    {
                        var (done, error) = await nativeFinished.Task.WaitAsync(TimeSpan.FromSeconds(30));
                        bool restartLaunched = false;
                        form.RestartLauncher = _ => { restartLaunched = true; return false; };
                        form.RestartApplication();
                        Check(!restartLaunched && !form.IsDisposed,
                            "memory cleanup does not restart while a file operation is still completing");

                        bool warningSeen = false;
                        using (var dismissWarning = new System.Windows.Forms.Timer { Interval = 25 })
                        {
                            dismissWarning.Tick += (_, _) =>
                            {
                                EnumThreadWindows(GetCurrentThreadId(), (window, _) =>
                                {
                                    var name = new System.Text.StringBuilder(32);
                                    GetClassName(window, name, name.Capacity);
                                    if (name.ToString() != "#32770" || GetWindowOwner(window, 4) != form.Handle) return true;
                                    EnumChildWindows(window, (child, _) =>
                                    {
                                        var message = new System.Text.StringBuilder(512);
                                        GetCloseWarningText(child, message, message.Capacity);
                                        warningSeen |= message.ToString().Contains("file operation is still in progress", StringComparison.Ordinal);
                                        return true;
                                    }, 0);
                                    EndCloseWarning(window, 1);
                                    return false;
                                }, 0);
                            };
                            dismissWarning.Start();
                            form.ExitApplication();
                            dismissWarning.Stop();
                        }
                        Check(warningSeen && !form.IsDisposed,
                            "exit warns and keeps the application open while a file operation is still completing");
                        form.SetCloseToTray(true);
                        form.Close();
                        Check(!form.IsDisposed && !form.Visible, "a blocked exit does not prevent closing the window to the tray");
                        form.Show();
                        form.SetCloseToTray(false);
                        closedOwner.Dispose();
                        releaseCompletion.TrySetResult();
                        await completionReturned.Task.WaitAsync(TimeSpan.FromSeconds(10));
                        Check(done && error is null && File.ReadAllText(Path.Combine(right, "late-copy.txt")) == "late copy"
                            && !callbackRan && !form.IsDisposed,
                            "a completed native copy leaves the remaining window usable after its owner closes");
                    }
                    finally
                    {
                        releaseCompletion.TrySetResult();
                        await completionReturned.Task.WaitAsync(TimeSpan.FromSeconds(10));
                        for (int i = 0; i < 100 && FileOperations.InProgress; i++) await Task.Delay(10);
                    }
                }

                Check(MainForm.ShouldRestartForMemory(101L << 20, 100, TimeSpan.FromHours(1), unobtrusive: true)
                    && !MainForm.ShouldRestartForMemory(99L << 20, 100, TimeSpan.FromHours(1), unobtrusive: true)
                    && !MainForm.ShouldRestartForMemory(500L << 20, 100, TimeSpan.FromMinutes(10), unobtrusive: true)
                    && !MainForm.ShouldRestartForMemory(500L << 20, 100, TimeSpan.FromHours(1), unobtrusive: false)
                    && !MainForm.ShouldRestartForMemory(500L << 20, 0, TimeSpan.FromHours(1), unobtrusive: true),
                    "automatic restart waits for the memory threshold, uptime and a hidden or minimized window, and can be off");
                Check(form.AutoRestartMemory == 100 && SessionStore.Normalize(new SessionState { AutoRestartMemory = 7 }).AutoRestartMemory == 100,
                    "automatic restart defaults to 100 MB");
                form.SetAutoRestartMemory(300);
                IReadOnlyList<string>? restartArguments = null;
                form.RestartLauncher = arguments => { restartArguments = arguments; return false; };
                form.RestartApplication();
                Check(restartArguments is { } given && given[0] == "--wait-pid" && given.Contains("--session") && given.Contains(session)
                    && !given.Contains("--hidden") && !form.IsDisposed, "cleaning up memory restarts with the same session and state");
                form.SaveWorkspace("Research");
                form.SaveWorkspace("Scratch");
                form.DeleteWorkspace("Scratch");
                Check(form.Workspaces.Select(workspace => workspace.Name).SequenceEqual(["Research"]), "workspaces can be saved and deleted");
                form.ApplyLayout(1);
                await Navigate(pane.ActiveView!, () => pane.Navigate(deep));
                form.LoadWorkspace("Research");
                var restored = pane.ActiveView!;
                if (!restored.HasNavigated) await NavigationSignal(restored).WaitAsync(TimeSpan.FromSeconds(20));
                Check(other.Visible && string.Equals(pane.CurrentPath, left, StringComparison.OrdinalIgnoreCase)
                    && string.Equals(other.CurrentPath, right, StringComparison.OrdinalIgnoreCase),
                    "opening a workspace restores its panes and folders");
            }
            catch (Exception ex) { failure = ex; }
            finally { form.ExitApplication(); }
        };
        Application.Run(form);
        // The persistence assertions require the save step above to have run.
        if (failure is not null) System.Runtime.ExceptionServices.ExceptionDispatchInfo.Throw(failure);
        Check(SessionStore.Load(session).Workspaces.Select(workspace => workspace.Name).SequenceEqual(["Research"]),
            "saved workspaces persist");
        Check(SessionStore.Load(session).AutoRestartMemory == 300, "the automatic restart threshold persists");
    }

    private static async Task<(nint Header, nint List, HeaderRect Column)> ReadyColumnDivider(ShellViewHost host)
    {
        await ItemCountKnown(host);
        await NativeAppearanceIdle(() => host.SetViewModeAndSize(4, 16)); // Details

        // Restored view modes and widths can leave a hidden header, or put the
        // divider beyond the pane. Wait for the actual list and header to agree
        // before posting the single drag. Never retry the drag or its assertions.
        for (int i = 0; i < 100; i++)
        {
            if (i > 0) await Task.Delay(25);
            nint list = NativeAppearanceList(host);
            nint header = SendMessage(list, 0x101F, 0, 0); // LVM_GETHEADER
            if (!DemoIsVisible(header) || SendMessage(list, 0x108F, 0, 0) != 1 ||
                !NativeAppearanceGetClientRect(list, out var client) || client.Right < 220) continue;
            int width = client.Right - 140; // the 90 px move and a margin
            await NativeAppearanceIdle(() => SendMessage(list, 0x101E, 0, width)); // LVM_SETCOLUMNWIDTH
            var column = new HeaderRect();
            if (SendMessage(list, 0x101D, 0, 0) != width || SendMessage(list, 0x101F, 0, 0) != header ||
                HeaderItemRect(header, 0x1207, 0, ref column) == 0 || column.Right - column.Left != width) continue;
            Check(column.Right > 1 && column.Right + 90 < client.Right && column.Bottom > column.Top,
                "the test starts on a visible column divider with room for the full drag");
            return (header, list, column);
        }
        throw new TimeoutException("The Details header did not expose a stable divider inside the fixture.");
    }

    [System.Runtime.InteropServices.StructLayout(System.Runtime.InteropServices.LayoutKind.Sequential)]
    private struct HeaderRect { public int Left, Top, Right, Bottom; }

    [System.Runtime.InteropServices.DllImport("user32.dll", EntryPoint = "SendMessageW")]
    private static extern nint HeaderItemRect(nint window, uint message, nint index, ref HeaderRect rect);

    [System.Runtime.InteropServices.DllImport("user32.dll")]
    [return: System.Runtime.InteropServices.MarshalAs(System.Runtime.InteropServices.UnmanagedType.Bool)]
    private static extern bool EnumThreadWindows(uint thread, WindowCallback callback, nint parameter);

    [System.Runtime.InteropServices.DllImport("user32.dll", EntryPoint = "GetWindow")]
    private static extern nint GetWindowOwner(nint window, uint command);

    [System.Runtime.InteropServices.DllImport("user32.dll", EntryPoint = "GetWindowTextW", CharSet = System.Runtime.InteropServices.CharSet.Unicode)]
    private static extern int GetCloseWarningText(nint window, System.Text.StringBuilder text, int maximum);

    [System.Runtime.InteropServices.DllImport("user32.dll", EntryPoint = "EndDialog")]
    [return: System.Runtime.InteropServices.MarshalAs(System.Runtime.InteropServices.UnmanagedType.Bool)]
    private static extern bool EndCloseWarning(nint window, nint result);

    [System.Runtime.InteropServices.DllImport("user32.dll")]
    private static extern bool GetUpdateRect(nint window, nint rect, bool erase);
}

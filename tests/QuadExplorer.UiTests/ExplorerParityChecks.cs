using System.Text.RegularExpressions;
using QuadExplorer;

internal static partial class Program
{
    // Explorer-style command bar, sort/view menus, quick filter, bulk rename, pane comparison and the details pane.
    private static void RunExplorerParityScenario(string root)
    {
        string baseFolder = Directory.CreateDirectory(Path.Combine(root, "Parity")).FullName;
        string left = Directory.CreateDirectory(Path.Combine(baseFolder, "Left")).FullName;
        string right = Directory.CreateDirectory(Path.Combine(baseFolder, "Right")).FullName;
        var stamp = new DateTime(2025, 5, 1, 9, 0, 0, DateTimeKind.Local);
        void Write(string folder, string name, string content, DateTime time)
        {
            string path = Path.Combine(folder, name);
            File.WriteAllText(path, content);
            File.SetLastWriteTime(path, time);
        }
        Write(left, "same.txt", "same", stamp);
        Write(right, "same.txt", "same", stamp);
        Write(left, "sized.txt", "short", stamp);
        Write(right, "sized.txt", "a longer text", stamp);
        Write(left, "newer.txt", "n", stamp.AddHours(1));
        Write(right, "newer.txt", "n", stamp);
        Write(right, "only-right.txt", "r", stamp);
        Write(left, "note.txt", "note", stamp);
        string photo = Path.Combine(left, "photo.png");
        using (var image = new Bitmap(200, 120)) { using (var g = Graphics.FromImage(image)) g.Clear(Color.SteelBlue); image.Save(photo); }
        string session = Path.Combine(root, "parity.json");
        SessionStore.Save(session, new SessionState
        {
            Layout = 2, Language = "en", ExplorerFavoritesImported = true, ShowPreview = false,
            Panes = [new PaneState { Tabs = [left] }, new PaneState { Tabs = [right] }]
        });
        using var form = new MainForm(session, []);
        form.Shown += async (_, _) =>
        {
            try
            {
                var pane = form.GetPane(0);
                var other = form.GetPane(1);
                foreach (var view in new[] { pane.ActiveView!, other.ActiveView! })
                    if (!view.HasNavigated) await NavigationSignal(view).WaitAsync(TimeSpan.FromSeconds(20));
                var host = pane.ActiveView!;
                // Waits for the pane's own selection notification, which also refreshes the command bar.
                async Task Select(ShellViewHost view, IReadOnlyList<string> paths, Action? trigger = null)
                {
                    var owner = form.GetPane(0).ActiveView == view ? form.GetPane(0) : form.GetPane(1);
                    var done = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
                    void Changed(object? sender, EventArgs e) { if (view.SelectionCount == paths.Count) done.TrySetResult(); }
                    owner.SelectionChanged += Changed;
                    try
                    {
                        if (trigger is null) Check(view.SelectPaths(paths) == paths.Count, "the pane selects the requested items");
                        else trigger();
                        await done.Task.WaitAsync(TimeSpan.FromSeconds(10));
                    }
                    finally { owner.SelectionChanged -= Changed; }
                }
                ToolStripItem Command(string name) => Descendants(pane).OfType<ToolStrip>().SelectMany(strip => strip.Items.Cast<ToolStripItem>())
                    .Single(item => item.AccessibleName == "Pane 1 " + name);
                void ChooseMenu(string menu, string label)
                {
                    var button = (ToolStripDropDownButton)Command(menu);
                    button.ShowDropDown();
                    button.DropDownItems.Cast<ToolStripItem>().Single(item => item.Text == label).PerformClick();
                    button.HideDropDown();
                }

                // Command bar
                Check(new[] { "New folder", "Cut", "Copy", "Paste", "Rename", "Delete", "Sort", "View", "Compare", "filter" }
                    .All(name => Command(name) is not null), "every pane has File Explorer's commands above the file list");
                var search = (ToolStripTextBox)Command("filter");
                var commandStrip = search.Owner!;
                // At 200% a two-pane window can start in compact mode even with no saved servers.
                if (!search.Available)
                {
                    var find = commandStrip.Items.OfType<ToolStripButton>().Single(item => item.AccessibleName == "Filter this folder (Ctrl+F)");
                    Check(find.Visible && find.Enabled && commandStrip.ClientRectangle.Contains(find.Bounds),
                        $"Compact local pane has an accessible folder filter: {commandStrip.Width}px, button {find.Bounds}");
                    await NativeAppearanceIdle(() => form.Width = Screen.FromControl(form).WorkingArea.Width);
                }
                Check(search.Visible && commandStrip.ClientRectangle.Contains(search.Bounds), "Wide local pane displays the inline filter");
                using (var image = new Bitmap(commandStrip.Width, commandStrip.Height))
                {
                    using var graphics = Graphics.FromImage(image);
                    graphics.Clear(QuadExplorer.Theme.Canvas);
                    commandStrip.Renderer.DrawToolStripBackground(new ToolStripRenderEventArgs(graphics, commandStrip));
                    var field = QuadExplorer.Theme.SearchFieldBounds(search);
                    int middle = field.Top + field.Height / 2;
                    Check(ReferenceEquals(search.Tag, QuadExplorer.Theme.SearchField) && !search.Focused
                        && image.GetPixel(field.Left, middle).ToArgb() != image.GetPixel(field.Left - 3, middle).ToArgb(),
                        "folder filter keeps a rounded border without pointer or keyboard focus");
                }
                Check(!Command("Cut").Enabled && !Command("Delete").Enabled && Command("New folder").Enabled && Command("Paste").Enabled,
                    "selection commands wait for a selection; New folder and Paste do not");
                await Select(host, [Path.Combine(left, "note.txt")]);
                Check(Command("Cut").Enabled && Command("Copy").Enabled && Command("Rename").Enabled && Command("Delete").Enabled,
                    "selecting an item enables Cut, Copy, Rename and Delete");

                // Sort and view
                ChooseMenu("Sort", "Size");
                Check(host.FirstSortColumn is { Property.PropertyId: 12 }, "the Sort menu sorts by size");
                ChooseMenu("Sort", "Descending");
                Check(host.FirstSortColumn is { Property.PropertyId: 12, Direction: -1 }, "the Sort menu switches to descending");
                ChooseMenu("Sort", "Name");
                ChooseMenu("View", "Large icons");
                Check(host.ViewModeAndSize is (1, 96), "the View menu shows large icons");
                ChooseMenu("View", "Details");
                Check(host.ViewModeAndSize is { Mode: 4 }, "the View menu returns to details");
                var viewMenu = (ToolStripDropDownButton)Command("View");
                viewMenu.ShowDropDown();
                var items = viewMenu.DropDownItems.OfType<ToolStripMenuItem>().ToList();
                Check(items.Single(item => item.Text == "Show hidden items").Checked == ShellSettings.HiddenItemsShown
                    && items.Single(item => item.Text == "Show file name extensions").Checked == ShellSettings.ExtensionsShown,
                    "the View menu shows Windows' current hidden-item and extension settings");
                viewMenu.HideDropDown();

                // Pane comparison
                var comparison = FolderComparison.Compare(left, right).Entries.ToDictionary(entry => entry.Name, entry => entry.Kind);
                Check(comparison["same.txt"] == FolderComparison.Kind.Same && comparison["sized.txt"] == FolderComparison.Kind.SizeDiffers
                    && comparison["newer.txt"] == FolderComparison.Kind.LeftNewer && comparison["only-right.txt"] == FolderComparison.Kind.OnlyRight
                    && comparison["photo.png"] == FolderComparison.Kind.OnlyLeft, "comparison finds missing, newer and resized files");
                Button CompareSelect(CompareDialog dialog, bool rightSide = false) => Descendants(dialog).OfType<Button>().Single(button =>
                    button.AccessibleName == (rightSide ? "Select in right pane" : "Select in left pane"));
                bool Shows(Form dialog, string message) => Descendants(dialog).OfType<Label>()
                    .Any(label => label.Visible && label.Text.Contains(message, StringComparison.Ordinal));
                const string staleMessage = "A pane has changed since this comparison. Compare the panes again.";
                using (var compare = form.OpenCompare(pane)!)
                {
                    await compare.Loading.WaitAsync(TimeSpan.FromSeconds(10));
                    string[] differing = [Path.Combine(left, "newer.txt"), Path.Combine(left, "note.txt"), photo, Path.Combine(left, "sized.txt")];
                    var select = CompareSelect(compare);
                    await Select(host, differing, select.PerformClick);
                    Check(host.SelectedPaths().Paths.ToHashSet(StringComparer.OrdinalIgnoreCase).SetEquals(differing),
                        "the comparison selects only the four differing items in pane 1");

                    pane.AddTab(left);
                    var duplicate = pane.ActiveView!;
                    if (!duplicate.HasNavigated) await NavigationSignal(duplicate).WaitAsync(TimeSpan.FromSeconds(10));
                    string identical = Path.Combine(left, "same.txt");
                    await Select(duplicate, [identical]);
                    select.PerformClick();
                    Check(!select.Enabled && !CompareSelect(compare, rightSide: true).Enabled && Shows(compare, staleMessage)
                        && duplicate.SelectedPaths().Paths.SequenceEqual([identical], StringComparer.OrdinalIgnoreCase),
                        "switching to another tab of the same folder leaves its selection untouched");
                    pane.SelectTab(0, focus: false);
                    Check(!select.Enabled, "switching back does not reactivate a stale comparison");
                    pane.CloseTab(1, remember: false);
                }

                string capLeft = Directory.CreateDirectory(Path.Combine(baseFolder, "CapLeft")).FullName;
                string capRight = Directory.CreateDirectory(Path.Combine(baseFolder, "CapRight")).FullName;
                foreach (string name in new[] { "one.txt", "two.txt", "three.txt" }) Write(capRight, name, "match", stamp);
                // Mirror the overflow entry regardless of the filesystem's enumeration order.
                string overflow = Path.GetFileName(Directory.EnumerateFileSystemEntries(capRight).Last());
                Write(capLeft, overflow, "match", stamp);
                var exact = FolderComparison.Compare(capLeft, capRight, limit: 3);
                var capped = FolderComparison.Compare(capLeft, capRight, limit: 2);
                var reversed = FolderComparison.Compare(capRight, capLeft, limit: 2);
                Check(!exact.Truncated && exact.Entries.Single(entry => entry.Name == overflow).Kind == FolderComparison.Kind.Same
                    && capped.Truncated && capped.Entries.Count == 2 && capped.Entries.All(entry => entry.Kind == FolderComparison.Kind.OnlyRight)
                    && reversed.Truncated && reversed.Entries.Count == 2 && reversed.Entries.All(entry => entry.Kind == FolderComparison.Kind.OnlyLeft),
                    "an exact scan is complete; a capped scan on either side never invents a difference for the unseen match");

                var english = new UiText("en");
                IReadOnlyList<string> selectedLeft = [], selectedRight = [];
                using (var scan = new CompareDialog(capLeft, 1, capRight, 2, english,
                    paths => { selectedLeft = paths; return true; }, paths => { selectedRight = paths; return true; }, scanLimit: 2))
                {
                    scan.Show(form);
                    await scan.Loading.WaitAsync(TimeSpan.FromSeconds(10));
                    CompareSelect(scan).PerformClick();
                    CompareSelect(scan, rightSide: true).PerformClick();
                    Check(Shows(scan, "Scan limited to 2 items per folder. Unverified results are omitted.")
                        && !CompareSelect(scan).Enabled && selectedLeft.Count == 0
                        && selectedRight.ToHashSet().SetEquals(capped.Entries.Select(entry => entry.Right!.FullName)),
                        "a capped comparison discloses the limit and selects only verified differences");
                }
                selectedLeft = selectedRight = [];
                using (var display = new CompareDialog(left, 1, right, 2, english,
                    paths => { selectedLeft = paths; return true; }, paths => { selectedRight = paths; return true; }, displayLimit: 5))
                {
                    display.Show(form);
                    await display.Loading.WaitAsync(TimeSpan.FromSeconds(10));
                    var displayedRows = Descendants(display).OfType<ListView>().Single().Items;
                    Check(displayedRows.Count == 5 && !Shows(display, "Only displayed differences can be selected."),
                        "a comparison with exactly the display limit does not warn about hidden rows");
                    Descendants(display).OfType<CheckBox>().Single().Checked = true;
                    CompareSelect(display).PerformClick();
                    CompareSelect(display, rightSide: true).PerformClick();
                    Check(displayedRows.Count == 5 && displayedRows.Cast<ListViewItem>().Any(item => item.Text == "same.txt")
                        && displayedRows.Cast<ListViewItem>().All(item => item.Text != "sized.txt")
                        && Shows(display, "Showing 5 of 6 results. Only displayed differences can be selected.")
                        && selectedLeft.ToHashSet().SetEquals([Path.Combine(left, "newer.txt"), Path.Combine(left, "note.txt"), photo])
                        && selectedRight.ToHashSet().SetEquals([Path.Combine(right, "newer.txt"), Path.Combine(right, "only-right.txt")]),
                        "showing identical items respects the display cap and selects no hidden differences");
                }

                // Bulk rename
                var plans = BulkRename.Build([Path.Combine(left, "a b.txt"), Path.Combine(left, "c b.txt")], "b", "x", false, false,
                    "{name}-{n}", 7, 2, _ => false);
                Check(plans.Select(plan => plan.NewName).SequenceEqual(["a x-07.txt", "c x-08.txt"]) && plans.All(plan => plan.Problem is null),
                    "bulk rename replaces text, numbers items and keeps the extension");
                Check(BulkRename.Build([Path.Combine(left, "a.txt"), Path.Combine(left, "b.txt")], "", "", false, false, "same", 1, 1, _ => false)
                    .All(plan => plan.Problem == "duplicate"), "bulk rename refuses to give two items one name");
                Check(BulkRename.Build([Path.Combine(left, "a.txt")], "(", "", true, false, "{name}", 1, 1, _ => false)[0].Problem == "pattern"
                    && BulkRename.Build([Path.Combine(left, "a.txt")], "a", "x:", false, false, "{name}", 1, 1, _ => false)[0].Problem == "invalid"
                    && BulkRename.Build([Path.Combine(left, "a.txt")], "a", "b", false, false, "{name}", 1, 1, path => path.EndsWith("b.txt"))[0].Problem == "exists",
                    "bulk rename reports a bad expression, forbidden characters and existing names");
                string first = Path.Combine(left, "draft-1.txt"), second = Path.Combine(left, "draft-2.txt");
                File.WriteAllText(first, "1");
                File.WriteAllText(second, "2");
                using (var dialog = new BulkRenameDialog([first, second], english, (expression, stem, replacement) => stem == "draft-2"
                    ? throw new RegexMatchTimeoutException(stem, expression.ToString(), expression.MatchTimeout)
                    : expression.Replace(stem, replacement)))
                {
                    var completed = new TaskCompletionSource<(bool, string?)>(TaskCreationOptions.RunContinuationsAsynchronously);
                    dialog.Completed += (done, error) => completed.TrySetResult((done, error));
                    dialog.Show(form);
                    var apply = Descendants(dialog).OfType<Button>().Single(button => button.AccessibleName == "Rename");
                    dialog.SetOptions("draft", "final", regex: true);
                    apply.PerformClick();
                    Check(!dialog.CanApply && dialog.Plans.Count == 2 && dialog.Plans.All(plan => plan.NewName == plan.OldName)
                        && Shows(dialog, "The regular expression took too long. Simplify it and try again.")
                        && !completed.Task.IsCompleted && File.ReadAllText(first) == "1" && File.ReadAllText(second) == "2"
                        && !File.Exists(Path.Combine(left, "final-1.txt")) && !File.Exists(Path.Combine(left, "final-2.txt")),
                        "a regex timeout cancels the partial preview, disables Apply, and leaves both files untouched");
                    dialog.SetOptions("draft", "final");
                    Check(dialog.CanApply, "correcting the bulk rename preview re-enables Apply");
                    apply.PerformClick();
                    var (renamed, problem) = await completed.Task.WaitAsync(TimeSpan.FromSeconds(20));
                    Check(renamed && problem is null && File.Exists(Path.Combine(left, "final-1.txt")) && File.Exists(Path.Combine(left, "final-2.txt"))
                        && !File.Exists(first), "bulk rename renames the files through Windows");
                }

                // Quick filter
                await ItemCount(host, () => { pane.FilterBoxText = "note"; pane.ApplyFilter(); }, 1);
                Check(host.FilterText == "note" && host.ItemCount == 1, "the quick filter lists only matching names");
                await ItemCount(host, () => { pane.FilterBoxText = ""; pane.ApplyFilter(); }, Directory.GetFileSystemEntries(left).Length);
                Check(host.FilterText == "", "clearing the quick filter lists everything again");
                await ItemCount(host, () => { pane.FilterBoxText = "same"; pane.ApplyFilter(); }, 1);
                using (var stale = form.OpenCompare(pane)!)
                {
                    await Navigate(host, () => host.Navigate(right));
                    Check(host.FilterText == "" && pane.FilterBoxText == "", "the quick filter clears when the tab opens another folder");
                    await stale.Loading.WaitAsync(TimeSpan.FromSeconds(10));
                    string onlyRight = Path.Combine(right, "only-right.txt");
                    await Select(host, [onlyRight]);
                    CompareSelect(stale).PerformClick();
                    Check(!CompareSelect(stale).Enabled && !CompareSelect(stale, rightSide: true).Enabled && Shows(stale, staleMessage)
                        && host.SelectedPaths().Paths.SequenceEqual([onlyRight], StringComparer.OrdinalIgnoreCase),
                        "a comparison cannot change the selection after its tab navigates to another folder");
                    await Navigate(host, () => host.Navigate(left));
                    Check(!CompareSelect(stale).Enabled, "returning to a folder does not make an old comparison selectable");
                }

                // Details pane
                form.SetDetailsPaneVisible(true);
                Check(form.DetailsPaneVisible && form.Preview.DetailsShown, "the details pane opens together with the preview area");
                var details = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
                void DetailsChanged(object? sender, EventArgs e) { if (form.Preview.DetailsPath == photo) details.TrySetResult(); }
                form.Preview.DetailsChanged += DetailsChanged;
                await Select(host, [photo]);
                form.UpdatePreview();
                await details.Task.WaitAsync(TimeSpan.FromSeconds(15));
                form.Preview.DetailsChanged -= DetailsChanged;
                var rows = form.Preview.DetailRows;
                Check(rows.Count >= 4 && rows.Any(row => row.Value.Contains("200") && row.Value.Contains("120")),
                    "the details pane lists the image's properties, including its dimensions");

                // New folder last: it leaves the new name being edited.
                int folders = Directory.GetDirectories(left).Length;
                using var watcher = new FileSystemWatcher(left) { NotifyFilter = NotifyFilters.DirectoryName, EnableRaisingEvents = true };
                var created = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
                watcher.Created += (_, _) => created.TrySetResult();
                Command("New folder").PerformClick();
                await created.Task.WaitAsync(TimeSpan.FromSeconds(10));
                Check(Directory.GetDirectories(left).Length == folders + 1, "New folder creates a folder in the current folder");
            }
            catch (Exception ex) { failures++; Console.Error.WriteLine("FAIL " + ex); }
            finally { form.ExitApplication(); }
        };
        Application.Run(form);
        Check(SessionStore.Load(session).ShowDetails, "the details pane setting persists");
    }
}

using QuadExplorer;

internal static partial class Program
{
    private static void RunExtensionFilterScenario(string root)
    {
        string folder = Directory.CreateDirectory(Path.Combine(root, "Extension cases")).FullName;
        string child = Directory.CreateDirectory(Path.Combine(folder, "folder.pdf")).FullName;
        string[] files = ["교통량 01.PDF", "other.pdf", "교통량 02.pptx", "past.ppt", "DATA.Csv", "README", ".env",
            "other.pdf.bak", "a.tar.gz", "site.local.png", "file.py", "article.hwpx", "name.a,b", "name.a b"];
        foreach (string file in files) File.WriteAllText(Path.Combine(folder, file), "extension fixture");
        string[] all = [.. files, "folder.pdf"];
        string[] pdf = [files[0], files[1]];
        string[] slides = [.. pdf, files[2], files[3]];
        string session = Path.Combine(root, "extensions.json");
        SessionStore.Save(session, new SessionState
        {
            Layout = 4, Language = "en", ShowPreview = false, ExplorerFavoritesImported = true, CheckUpdates = false,
            KeepInTray = false, GlobalHotkey = false, StartWithWindows = false, AutoRestartMemory = 0,
            Panes = Enumerable.Range(0, 4).Select(_ => new PaneState { Tabs = [folder] }).ToList()
        });
        using var form = new MainForm(session, []);
        form.Shown += async (_, _) =>
        {
            try
            {
                var panes = Enumerable.Range(0, 4).Select(form.GetPane).ToArray();
                var pane = panes[0];
                var host = pane.ActiveView!;
                foreach (var p in panes)
                {
                    var view = p.ActiveView!;
                    if (!view.HasNavigated) await NavigationSignal(view).WaitAsync(TimeSpan.FromSeconds(15));
                    await ItemCount(view, all.Length);
                }
                static string[] Names(ShellViewHost view) => ListedPaths(view).Select(f => Path.GetFileName(f)!).Order(StringComparer.Ordinal).ToArray();
                static async Task Rows(ShellViewHost view, string[] expected, string step)
                {
                    var clock = System.Diagnostics.Stopwatch.StartNew();
                    string[] found = [];
                    while (true)
                    {
                        if (view.ItemCount == expected.Length)
                        {
                            found = Names(view);
                            if (found.SequenceEqual(expected.Order(StringComparer.Ordinal))) break;
                        }
                        if (clock.Elapsed > TimeSpan.FromSeconds(10))
                            throw new InvalidOperationException($"{step}: query={view.FilterText}, count={view.ItemCount}, actual=[{string.Join(',', Names(view))}], expected=[{string.Join(',', expected)}]");
                        await Task.Delay(35);
                    }
                    Check(view.ItemCount == found.Length, $"{step}: exact native names and count ({found.Length})");
                }
                static void Query(ExplorerPane target, string query) { target.FilterBoxText = query; target.ApplyFilter(); }
                static T Widget<T>(Control parent, string name) where T : Control => (T)parent.Controls.Find(name, true).Single();
                static void Capture(Control target, string name)
                {
                    if (Environment.GetEnvironmentVariable("FOLDERSPLITTER_QA_LOG_DIR") is not { Length: > 0 } output) return;
                    target.Refresh();
                    using var image = new Bitmap(target.Width, target.Height);
                    target.DrawToBitmap(image, new Rectangle(Point.Empty, target.Size));
                    // WM_PRINT draws the splitter over its siblings. Capture each visible pane
                    // and the native Explorer list HWND at their own screen coordinates.
                    if (target is MainForm main)
                        foreach (int id in main.CurrentLayout.GetPanes())
                        {
                            var visible = main.GetPane(id);
                            var origin = visible.PointToScreen(Point.Empty) - (Size)main.Location;
                            visible.DrawToBitmap(image, new Rectangle(origin, visible.Size));
                            nint list = NativeAppearanceList(visible.ActiveView!);
                            if (!ScrollWindowRect(list, out var bounds)) throw new InvalidOperationException("Missing Shell list");
                            NativeAppearanceGetClientRect(list, out var area);
                            using var rows = new Bitmap(area.Right, area.Bottom, System.Drawing.Imaging.PixelFormat.Format24bppRgb);
                            using (var pixels = Graphics.FromImage(rows))
                            {
                                nint dc = pixels.GetHdc();
                                try { SendMessage(list, 0x0317, dc, 0x1C); }
                                finally { pixels.ReleaseHdc(dc); }
                            }
                            using var g = Graphics.FromImage(image);
                            g.DrawImageUnscaled(rows, bounds.Left - main.Left, bounds.Top - main.Top);
                        }
                    image.Save(Path.Combine(output, name + ".png"));
                }
                async Task CaptureLists(string name, Func<Task> prepare)
                {
                    var watchers = panes.Select(_ => new NativeAppearanceRedrawWatcher()).ToArray();
                    try
                    {
                        for (int i = 0; i < panes.Length; i++) watchers[i].AssignHandle(NativeAppearanceList(panes[i].ActiveView!));
                        await prepare();
                        await NativeAppearanceIdle(form.Refresh);
                        for (int i = 0; i < panes.Length; i++)
                            await NativeAppearanceRedrawn(watchers[i], NativeAppearanceList(panes[i].ActiveView!));
                        Capture(form, name);
                    }
                    finally { foreach (var watcher in watchers) watcher.ReleaseHandle(); }
                }
                var bar = Descendants(pane).OfType<ToolStrip>().Single(t => t.AccessibleName == "Pane 1 commands");
                var button = (ToolStripButton)bar.Items["ExtensionFilter"]!;
                var chips = Widget<ToolStrip>(pane, "ActiveExtensions");
                async Task<ExtensionPicker> Open(bool keyboard = false)
                {
                    if (keyboard) { pane.FocusFiles(); TgKey(form, Keys.Control | Keys.Shift | Keys.F); }
                    else button.PerformClick();
                    var popup = Application.OpenForms.OfType<ExtensionPicker>().Single();
                    var list = Widget<CheckedListBox>(popup, "ExtensionChoices");
                    await FoUntil(() => list.Items.Count > 0 || popup.IsDisposed);
                    Check(popup.Visible && Screen.FromControl(popup).WorkingArea.Contains(popup.Bounds) && list.Height >= 3 * list.ItemHeight,
                        $"{popup.Text} opens within the work area with a scrollable file-type list");
                    return popup;
                }
                static int Index(CheckedListBox list, string row) => Enumerable.Range(0, list.Items.Count)
                    .Single(i => list.Items[i].ToString() == row);
                void Confirm(Form owner, Button action, int answer)
                {
                    bool found = false;
                    using var timer = new System.Windows.Forms.Timer { Interval = 30 };
                    timer.Tick += (_, _) => EnumThreadWindows(GetCurrentThreadId(), (dialog, _) =>
                    {
                        if (GetWindowOwner(dialog, 4) != owner.Handle || PickerGetDlgItem(dialog, answer) == 0) return true;
                        found = true;
                        EndCloseWarning(dialog, answer);
                        return false;
                    }, 0);
                    timer.Start();
                    action.PerformClick();
                    timer.Stop();
                    Check(found && owner.Visible, "preset change requires confirmation, without dismissing the editor");
                }

                string[] queries = ["ext:pdf", "ext:pdf,ppt,pptx", "교통량 ext:pdf,pptx", "-ext:csv"];
                string[][] expected = [pdf, slides, [files[0], files[2]], all.Where(f => f != files[4]).ToArray()];
                int toolbarY = bar.PointToScreen(Point.Empty).Y;
                await CaptureLists("four-panes", async () =>
                {
                    for (int i = 0; i < panes.Length; i++) Query(panes[i], queries[i]);
                    for (int i = 0; i < panes.Length; i++)
                    {
                        Check(panes[i].FilterBoxText == queries[i] && panes[i].ActiveView!.FilterText == queries[i], $"pane {i + 1} owns its query in the same folder");
                        await Rows(panes[i].ActiveView!, expected[i], queries[i]);
                    }
                });
                Check(button.Visible && button.Checked && bar.ClientRectangle.Contains(button.Bounds) && chips.Visible,
                    "the extension command and removable indicators fit a four-pane window");
                Check(toolbarY == bar.PointToScreen(Point.Empty).Y && chips.PointToScreen(Point.Empty).Y >= toolbarY + bar.Height
                    && host.PointToScreen(Point.Empty).Y >= chips.PointToScreen(Point.Empty).Y + chips.Height,
                    "activating extensions leaves the toolbar anchored and does not obscure the file list");
                var picker = await Open();
                var choices = Widget<CheckedListBox>(picker, "ExtensionChoices");
                Check(choices.Items.Count == files.Length - 2 && choices.GetItemChecked(Index(choices, "PDF   (2)"))
                    && !choices.GetItemChecked(Index(choices, "No extension   (2)")), "unfiltered counts include dotfiles, not a directory named folder.pdf");
                Capture(picker, "extension-picker");
                choices.SetItemChecked(Index(choices, "PPTX   (1)"), true);
                await Rows(host, [.. pdf, files[2]], "instant second check");
                Check(picker.Visible && choices.CheckedItems.Count == 2, "picker stays open across an Explorer refresh");
                var input = Widget<TextBox>(picker, "ExtensionSearch");
                input.Text = ".pdf";
                Check(choices.Items.Count == 1 && choices.GetItemChecked(0), "finding an extension does not uncheck the other suffixes");
                input.Text = "nonexistent";
                Check(choices.Items.Count == 0 && Descendants(picker).OfType<Label>().Any(s => s.Text == "No matching extensions."),
                    "an empty extension search explains why no choices are shown");
                input.Clear();
                var namePreset = Widget<Button>(picker, "NameExtensionPreset");
                var presetName = Widget<TextBox>(picker, "ExtensionPresetName");
                Check(!presetName.Visible && !Widget<Button>(picker, "DeleteExtensionPreset").Visible,
                    "preset management stays out of the way until requested");
                namePreset.PerformClick();
                Check(presetName.Visible && presetName.Focused, "saving a selection focuses its inline name editor");
                TgKey(picker, Keys.Escape);
                Check(!presetName.Visible && picker.Visible && choices.CheckedItems.Count == 2, "Escape dismisses just the editor without dropping checks");
                namePreset.PerformClick();
                presetName.Text = "교통 파일";
                Capture(picker, "extension-save");
                Widget<Button>(picker, "SaveExtensionPreset").PerformClick();
                Check(form.ApplicationContext.SaveSession() && SessionStore.Load(session).ExtensionPresets.Single() is { Name: "교통 파일" } saved
                    && saved.Extensions.Order().SequenceEqual(new[] { "pdf", "pptx" }), "custom preset reaches the isolated on-disk session");
                picker.Close();
                chips.Items.OfType<ToolStripButton>().Single(b => Equals(b.Tag, "pdf")).PerformClick();
                await Rows(host, [files[2]], "one chip removes only its own extension");
                chips.Items["ClearExtensions"]!.PerformClick();
                await Rows(host, all, "chip reset");
                Check(!button.Checked && !chips.Visible, "unfiltered list has no extra command row");
                picker = await Open(keyboard: true);
                var presets = Widget<ComboBox>(picker, "ExtensionPresets");
                Check(presets.Items.Count == 8 && presets.Items[7] is "교통 파일", "six groups plus the saved user group are available on reopen");
                string[][] groups = [[.. pdf, files[11]], slides, [files[4]], [files[10]], [files[9]], [files[8]], [.. pdf, files[2]]];
                for (int i = 0; i < groups.Length; i++)
                {
                    presets.SelectedIndex = i + 1;
                    await Rows(host, groups[i], "preset " + presets.Text);
                }
                var delete = Widget<Button>(picker, "DeleteExtensionPreset");
                Confirm(picker, delete, 7);
                Check(form.ApplicationContext.State.ExtensionPresets.Count == 1, "declining deletion retains the preset");
                Confirm(picker, delete, 6);
                Check(form.ApplicationContext.SaveSession() && SessionStore.Load(session).ExtensionPresets.Count == 0,
                    "confirmed deletion persists, leaving the current view alone");
                Widget<Button>(picker, "ExtensionReset").PerformClick();
                Widget<RadioButton>(picker, "ExtensionExclude").Checked = true;
                choices = Widget<CheckedListBox>(picker, "ExtensionChoices");
                choices.SetItemChecked(Index(choices, "CSV   (1)"), true);
                await Rows(host, expected[3], "exclude-only mode retains folders");
                TgKey(picker, Keys.Escape);
                Check(!picker.Visible && host.FilterText == "-ext:csv", "Escape closes the picker without clearing live choices");
                pane.FocusFiles();
                TgKey(form, Keys.Escape);
                await Rows(host, all, "list Escape clears the active filter");
                Query(pane, "ext:.");
                await Rows(host, [files[5], files[6]], "dot marker selects only extensionless files");
                Query(pane, "ext:a%20b,a%2Cb");
                await Rows(host, [files[12], files[13]], "space and comma suffixes");
                Query(pane, "ext:pdf -ext:PDF");
                await Rows(host, [], "exclusion overrides inclusion");
                Query(pane, "교통량 ext:pdf,pptx");
                await Rows(host, expected[2], "mixed query");
                chips.Items["ClearExtensions"]!.PerformClick();
                Check(host.FilterText == "교통량", "clearing extensions preserves the ordinary name query");
                Query(pane, "ext:pdf");
                await Rows(host, pdf, "before refresh");
                host.RefreshFolder();
                await Rows(host, pdf, "refresh preserves the query");
                pane.AddTab(folder);
                var second = pane.ActiveView!;
                if (!second.HasNavigated) await NavigationSignal(second).WaitAsync(TimeSpan.FromSeconds(15));
                await Rows(second, all, "new same-folder tab starts without a filter");
                Query(pane, "ext:csv");
                await Rows(second, [files[4]], "second tab");
                pane.FilterBoxText = "ext:png";
                pane.SelectTab(0);
                await NativeAppearanceIdle(() => pane.FocusFiles());
                Check(host.FilterText == pane.FilterBoxText && pane.FilterBoxText == "ext:pdf" && second.FilterText == "ext:csv",
                    "a pending edit from another tab cannot overwrite the newly active tab");
                button.PerformClick();
                var stale = Application.OpenForms.OfType<ExtensionPicker>().Single();
                pane.SelectTab(1);
                Check(stale.IsDisposed && !Application.OpenForms.OfType<ExtensionPicker>().Any(), "closing or switching tabs cancels inventory and discards stale results");
                pane.SelectTab(0);
                await Navigate(host, () => host.Navigate(child));
                Check(host.FilterText == "" && pane.FilterBoxText == "" && !chips.Visible, "navigation clears query and indicators together");
                await Navigate(host, () => host.Navigate(folder));
                for (int i = 1; i < 4; i++) await Rows(panes[i].ActiveView!, expected[i], "other panes after tab, refresh and navigation " + i);

                form.ApplyLayout(1);
                form.Width = Math.Max(form.Width, 1440);
                pane.FocusFiles();
                TgKey(form, Keys.Control | Keys.F);
                var field = bar.Items.OfType<ToolStripTextBox>().Single();
                Check(field.Focused, "Ctrl+F focuses the editable query on a wide local pane");
                field.Text = "교통량 ext:pdf,pptx";
                TgKey(form, Keys.Enter);
                await Rows(host, expected[2], "Ctrl+F Enter");
                pane.FocusFolderFilter();
                TgKey(form, Keys.Escape);
                await Rows(host, all, "Ctrl+F Escape");
                pane.FilterBoxText = "ext:png";
                host.SelectPaths([Path.Combine(folder, files[1])]);
                await Rows(host, [files[9]], "selection notification does not cancel debounced typing");
                pane.SetCommandBarVisible(false);
                pane.FocusFiles();
                picker = await Open(keyboard: true);
                Check(!bar.Visible && picker.Visible, "keyboard picker works with the command bar hidden");
                picker.Close();
                pane.SetCommandBarVisible(true);
                form.ApplyLayout(4);
                form.Width = form.MinimumSize.Width;
                await NativeAppearanceIdle(() => form.SetColorTheme("dark"));
                await CaptureLists("extensions-narrow-dark", async () =>
                {
                    Query(pane, "ext:pdf,ppt,pptx,csv,bak,py,png,gz,hwpx,txt,docx,xlsx");
                    await Rows(host, [.. files[..5], .. files[7..12]], "long extension query");
                });
                Check(chips.OverflowButton.Visible && chips.Items["ClearExtensions"]!.Placement == ToolStripItemPlacement.Main,
                    "long sets keep an operable overflow and reset at minimum window width");
                foreach (string language in new[] { "ko", "zh-CN", "ja", "en" })
                {
                    form.SetLanguage(language);
                    picker = await Open();
                    var ui = new UiText(language);
                    Check(picker.Text == ui.T("Filter by extension") && Widget<Button>(picker, "ExtensionReset").Text == ui.T("Clear extensions")
                        && picker.Controls[0].BackColor == Theme.Surface, "picker localization and dark theme " + language);
                    Capture(picker, "extension-dark-" + language);
                    picker.Close();
                }
                var context = form.ApplicationContext;
                Check(!context.SaveExtensionPreset(new("   ", ["pdf"])) && !context.SaveExtensionPreset(new("Bad", ["bad/path"]))
                    && !context.SaveExtensionPreset(new("Too many", Enumerable.Range(0, 257).Select(n => n.ToString()).ToArray())),
                    "invalid presets cannot overwrite the saved collection");
                for (int i = 0; i < 32; i++) if (!context.SaveExtensionPreset(new("Saved" + i, ["pdf"]))) throw new Exception("Failed to fill catalog");
                Check(!context.SaveExtensionPreset(new("Extra", ["csv"])) && context.SaveExtensionPreset(new("SAVED0", ["csv"]))
                    && context.State.ExtensionPresets.Count == 32 && context.State.ExtensionPresets[0].Extensions.SequenceEqual(["csv"]),
                    "full catalog rejects additions but permits case-insensitive replacement");
            }
            catch (Exception error) { failures++; Console.Error.WriteLine("FAIL " + error); }
            finally { form.ExitApplication(); }
        };
        Application.Run(form);
    }
}

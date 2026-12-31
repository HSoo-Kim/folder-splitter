using System.Formats.Tar;
using System.IO.Compression;
using QuadExplorer;

internal static partial class Program
{
    private static void RunExtractScenario(string root)
    {
        string left = Directory.CreateDirectory(Path.Combine(root, "Archives")).FullName;
        string right = Directory.CreateDirectory(Path.Combine(root, "Other")).FullName;
        string source = Directory.CreateDirectory(Path.Combine(root, "Fixture")).FullName;
        Directory.CreateDirectory(Path.Combine(source, "빈 폴더"));
        Directory.CreateDirectory(Path.Combine(source, "자료"));
        string note = Path.Combine("자료", "한글 이름.txt");
        File.WriteAllText(Path.Combine(source, note), "한글 내용");
        File.WriteAllText(Path.Combine(source, "file.txt"), "archive file");
        string zip = Path.Combine(left, "테스트 & docs.ZIP");
        string destination = Path.Combine(left, "테스트 & docs");
        string regular = Path.Combine(left, "ordinary.txt");
        string fake = Directory.CreateDirectory(Path.Combine(left, "folder.zip")).FullName;
        File.WriteAllText(regular, "ordinary");
        ZipFile.CreateFromDirectory(source, zip);
        string session = Path.Combine(root, "extract.json");
        SessionStore.Save(session, new SessionState
        {
            Language = "ko", Layout = 1, ExplorerFavoritesImported = true, CheckUpdates = false,
            ColorTheme = "light", Panes = [new PaneState { Tabs = [left, right] }, new PaneState { Tabs = [right] }]
        });
        using var form = new MainForm(session, []);
        form.Shown += async (_, _) =>
        {
            try
            {
                var pane = form.GetPane(0);
                var host = pane.ActiveView!;
                if (!host.HasNavigated) await NavigationSignal(host).WaitAsync(TimeSpan.FromSeconds(15));
                var strip = Descendants(pane).OfType<ToolStrip>().Single(s => s.AccessibleName == "Pane 1 commands");
                var button = strip.Items.OfType<ToolStripButton>().Single(b => b.AccessibleName == "Pane 1 Extract all");
                var filter = strip.Items.OfType<ToolStripTextBox>().Single();
                void Capture(Control c, string name)
                {
                    if (Environment.GetEnvironmentVariable("FOLDERSPLITTER_QA_LOG_DIR") is not { Length: > 0 } output) return;
                    using var image = new Bitmap(c.Width, c.Height);
                    c.DrawToBitmap(image, new Rectangle(Point.Empty, c.Size));
                    image.Save(Path.Combine(output, "extract-" + name + ".png"));
                }

                async Task Select(params string[] paths)
                {
                    Check(host.SelectPaths(paths) == paths.Length, "the Shell selects the requested archive test items");
                    await pane.UpdateSelectionSummary();
                }
                void Click(Action<ExtractDialog> inspect)
                {
                    bool opened = false;
                    Exception? failure = null;
                    form.BeginInvoke(() =>
                    {
                        var dialog = Application.OpenForms.OfType<ExtractDialog>().SingleOrDefault();
                        if (dialog is null) return;
                        try { opened = true; inspect(dialog); }
                        catch (Exception ex) { failure = ex; }
                        finally { if (dialog.DialogResult == DialogResult.None) dialog.DialogResult = DialogResult.Cancel; }
                    });
                    button.PerformClick();
                    if (failure is not null) throw failure;
                    Check(opened, "the contextual command opens an extraction dialog");
                }
                async Task<Exception?> Extract(string archive, string target)
                {
                    var result = new TaskCompletionSource<Exception?>(TaskCreationOptions.RunContinuationsAsynchronously);
                    FileOperations.StartExtract(archive, target, form.Handle, (done, error) =>
                        result.TrySetResult(error ?? (done ? null : new OperationCanceledException())));
                    return await result.Task.WaitAsync(TimeSpan.FromSeconds(30));
                }

                Check(!button.Available && ArchiveFile.Find(fake, null) is null, "a regular folder or .zip directory does not offer extraction");
                await Select(regular);
                Check(!button.Available, "a regular file does not show Extract all");
                await Select(fake);
                Check(!button.Available, "selecting a real directory named folder.zip keeps Extract all hidden");
                await Select(zip, regular);
                Check(!button.Available, "a mixed selection does not offer extraction");
                Check(host.SelectPaths([zip]) == 1 && await FtdEventually(() => button.Visible),
                    "a single ZIP selection automatically reveals Extract all");
                Check(button.Text == "압축 풀기" && button.ToolTipText == "압축 풀기"
                    && button.Placement == ToolStripItemPlacement.Main,
                    "Korean Extract all is directly available in the pane");
                Capture(strip, "toolbar-ko");
                int originalWidth = form.Width;
                form.ApplyLayout(2);
                form.Width = form.MinimumSize.Width;
                await pane.UpdateSelectionSummary();
                Capture(strip, "toolbar-compact");
                Check(button.Visible && button.Placement == ToolStripItemPlacement.Main
                    && button.DisplayStyle == ToolStripItemDisplayStyle.None && strip.ClientRectangle.Contains(button.Bounds)
                    && button.ToolTipText == "압축 풀기", "a narrow pane keeps the localized icon on the command bar");
                Check(!Descendants(form.GetPane(1)).OfType<ToolStrip>().Single(s => s.AccessibleName == "Pane 2 commands")
                    .Items.Cast<ToolStripItem>().Single(i => i.AccessibleName == "Pane 2 Extract all").Available,
                    "the other pane does not inherit this pane's archive");
                form.Width = originalWidth;
                form.ApplyLayout(1);
                Check(button.DisplayStyle == ToolStripItemDisplayStyle.Text && filter.Available,
                    "widening the pane brings back the label and filter");
                Check(!filter.Available || !button.Bounds.IntersectsWith(filter.Bounds), "the command leaves the filter accessible");
                Click(dialog =>
                {
                    Check(dialog.Text == "압축 풀기" && dialog.Destination == destination && dialog.ShowFiles,
                        "the Korean dialog shows the localized title and defaults to opening the sibling folder");
                    Capture(dialog, "dialog-ko");
                    var input = Descendants(dialog).OfType<TextBox>().Single();
                    input.Text = "relative";
                    Check(!((Button)dialog.AcceptButton!).Enabled, "a relative destination cannot be submitted");
                    input.Text = Path.Combine(right, "invalid*name");
                    Check(!((Button)dialog.AcceptButton!).Enabled, "an invalid destination cannot be submitted");
                    input.Text = Path.Combine(left, ".", Path.GetFileName(zip));
                    Check(!((Button)dialog.AcceptButton!).Enabled, "the archive itself cannot be the destination");
                    dialog.CancelButton!.PerformClick();
                });
                Check(!Directory.Exists(destination) && !FileOperations.InProgress, "cancel leaves the filesystem untouched");
                pane.SelectTab(1);
                Check(!button.Available, "another tab does not inherit the ZIP command even before its summary is ready");
                pane.SelectTab(0);
                Check(await FtdEventually(() => button.Visible), "returning to a selected archive restores its command");
                foreach (string language in new[] { "ja", "zh-CN", "en" })
                {
                    form.SetLanguage(language);
                    Check(button.ToolTipText == new UiText(language).T("Extract all"), "Extract all follows " + language);
                }
                form.SetColorTheme("dark");
                Capture(strip, "toolbar-en");
                pane.SetCommandBarVisible(false);
                Descendants(pane).OfType<Button>().Single(b => b.AccessibleName == "Pane 1 Pane options").PerformClick();
                var menu = (ContextMenuStrip)typeof(ExplorerPane).GetField("tabMenu",
                    System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.NonPublic)!.GetValue(pane)!;
                Check(menu.Items.Cast<ToolStripItem>().Any(i => i.Text == "Extract all"), "pane options also provide extraction with the bar hidden");
                menu.Close();
                pane.SetCommandBarVisible(true);
                string custom = Directory.CreateDirectory(Path.Combine(right, "Another destination")).FullName;
                File.WriteAllText(Path.Combine(custom, "keep.txt"), "preserve");
                Click(dialog =>
                {
                    Capture(dialog, "dialog-en");
                    Descendants(dialog).OfType<TextBox>().Single().Text = custom;
                    Descendants(dialog).OfType<CheckBox>().Single().Checked = false;
                    dialog.AcceptButton!.PerformClick();
                });
                Check(await FtdEventually(() => !FileOperations.InProgress && File.Exists(Path.Combine(custom, note)))
                    && File.ReadAllText(Path.Combine(custom, note)) == "한글 내용" && File.ReadAllText(Path.Combine(custom, "keep.txt")) == "preserve"
                    && Directory.Exists(Path.Combine(custom, "빈 폴더")) && pane.CurrentPath == left,
                    "the actual button extracts Unicode files and empty folders, preserves unrelated files and respects Show files off");
                host.SetFilter("ext:zip");
                await ItemCount(host, 1);
                Check(ListedPaths(host).SequenceEqual([zip], StringComparer.OrdinalIgnoreCase), "the ZIP file matches, the .zip directory does not");
                await Navigate(host, () => host.Navigate(zip));
                var types = await host.GetExtensionInventoryAsync(default);
                Check(types.Total == 1 && types.Counts.GetValueOrDefault("txt") == 1, "ZIP inventory counts direct files rather than subfolders");
                host.SetFilter("ext:txt");
                await ItemCount(host, 1);
                host.SetFilter("");
                await ItemCount(host, 3);
                await pane.UpdateSelectionSummary();
                Check(button.Visible && host.SelectionCount == 0, "Extract all also works when browsing a ZIP");
                await Navigate(host, () => host.Navigate(Path.Combine(zip, "자료")));
                types = await host.GetExtensionInventoryAsync(default);
                Check(types.Total == 1 && types.Counts.GetValueOrDefault("txt") == 1, "a nested ZIP folder enumerates its own extensions");
                await pane.UpdateSelectionSummary();
                Check(button.Visible && host.SelectionCount == 0, "a nested archive folder offers extraction of the entire archive");
                await Navigate(host, () => Click(dialog => dialog.AcceptButton!.PerformClick()));
                Check(pane.CurrentPath == destination && File.ReadAllText(Path.Combine(destination, "file.txt")) == "archive file"
                    && File.Exists(zip) && await FtdEventually(() => !button.Available), "the original ZIP is retained and the completed folder opens in the same pane");
                Check(await Extract(zip, regular) is IOException && File.ReadAllText(regular) == "ordinary",
                    "a destination occupied by a file fails without overwriting it");
                string bad = Path.Combine(left, "bad.zip");
                string empty = Path.Combine(left, "empty.zip");
                File.WriteAllText(bad, "not a zip");
                ZipFile.Open(empty, ZipArchiveMode.Create).Dispose();
                foreach (string path in new[] { bad, empty, Path.Combine(left, "missing.zip") })
                {
                    string output = ArchiveFile.DefaultDestination(path);
                    Check(await Extract(path, output) is not null && !Directory.Exists(output),
                        "a missing, empty or unreadable archive does not leave a new folder: " + Path.GetFileName(path));
                }
                Check(ArchiveFile.DefaultDestination(Path.Combine(left, "demo.TAR.GZ")) == Path.Combine(left, "demo")
                    && ArchiveFile.DefaultDestination(Path.Combine(left, ".zip")) != left, "compound and extension-only archive names have safe defaults");
                string tar = Path.Combine(left, "test.tar");
                TarFile.CreateFromDirectory(source, tar, false);
                if (ArchiveFile.Find(left, tar) is not null)
                {
                    string target = ArchiveFile.DefaultDestination(tar);
                    Check(await Extract(tar, target) is null && File.ReadAllText(Path.Combine(target, note)) == "한글 내용",
                        "Windows with archive support also extracts TAR files");
                }
            }
            catch (Exception ex) { failures++; Console.Error.WriteLine("FAIL " + ex); }
            finally { form.ExitApplication(); }
        };
        Application.Run(form);
    }
}

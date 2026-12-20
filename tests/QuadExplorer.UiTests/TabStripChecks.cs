using QuadExplorer;

internal static partial class Program
{
    private static void RunTabStripScenario(string root)
    {
        string parent = Directory.CreateDirectory(Path.Combine(root, "Tabs")).FullName;
        string longFolder = Directory.CreateDirectory(Path.Combine(parent,
            "\uc544\uc8fc \uae34 \uc774\ub984\uc758 \uc5f0\uad6c \ub370\uc774\ud130 \ud3f4\ub354 2026 \uac00\uc744 \ud559\uae30 \uc2e4\ud5d8 \uacb0\uacfc \uc815\ub9ac\ubcf8")).FullName;
        string shortFolder = Directory.CreateDirectory(Path.Combine(parent, "A")).FullName;
        string session = Path.Combine(root, "tabs.json");
        SessionStore.Save(session, new SessionState
        {
            Layout = 1, Language = "en", ExplorerFavoritesImported = true,
            Panes = [new PaneState { Tabs = [longFolder] }]
        });
        using var form = new MainForm(session, []);
        form.Shown += async (_, _) =>
        {
            try
            {
                var pane = form.GetPane(0);
                if (!pane.ActiveView!.HasNavigated) await NavigationSignal(pane.ActiveView!).WaitAsync(TimeSpan.FromSeconds(20));
                var strip = pane.TabStrip;
                float scale = strip.DeviceDpi / 96f;
                int Scaled(int value) => (int)Math.Round(value * scale);

                Check(pane.TabButtons[0].Width > Scaled(240) && pane.TabButtons[0].Width <= Scaled(320),
                    "a lone tab with a long name grows past the normal maximum");
                pane.AddTab(shortFolder, select: false);
                Check(pane.TabButtons[0].Width <= Scaled(240) && pane.TabButtons[0].Text!.EndsWith('\u2026'),
                    "with more tabs a long name returns to the normal maximum with an ellipsis");
                Check(pane.TabButtons[0].Width == pane.TabButtons[1].Width && pane.TabButtons[1].Text == "A",
                    "long and short folder names use equal tab widths");
                var before = pane.TabButtons.Select(button => button.Bounds).ToArray();
                var navigation = NavigationSignal(pane.ActiveView!);
                pane.Navigate(shortFolder);
                await navigation.WaitAsync(TimeSpan.FromSeconds(20));
                Check(pane.TabButtons[0].Text == "A" && before.SequenceEqual(pane.TabButtons.Select(button => button.Bounds)),
                    "navigating to a shorter name leaves every tab in place");
                navigation = NavigationSignal(pane.ActiveView!);
                pane.Navigate(longFolder);
                await navigation.WaitAsync(TimeSpan.FromSeconds(20));
                Check(pane.TabButtons[0].ToolTipText!.StartsWith(longFolder, StringComparison.OrdinalIgnoreCase)
                    && before.SequenceEqual(pane.TabButtons.Select(button => button.Bounds)),
                    "returning to a long name preserves tab positions and exposes the full path");
                pane.SelectTab(1);
                var closeTab = pane.TabButtons[1];
                Check(closeTab.CloseBounds.Width == Scaled(28) && closeTab.Padding.Right == Scaled(28),
                    "tab close target and reserved title space scale together");
                var mouseDown = typeof(FolderTabButton).GetMethod("OnMouseDown",
                    System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.NonPublic)!;
                mouseDown.Invoke(closeTab, [new MouseEventArgs(MouseButtons.Left, 1,
                    closeTab.CloseBounds.Left - 1, closeTab.Height / 2, 0)]);
                closeTab.PerformClick();
                Check(pane.TabCount == 2, "clicking beside the close target only selects the tab");
                mouseDown.Invoke(closeTab, [new MouseEventArgs(MouseButtons.Left, 1,
                    closeTab.CloseBounds.Left + 1, closeTab.Height / 2, 0)]);
                closeTab.PerformClick();
                Check(pane.TabCount == 1, "clicking the expanded close target closes its tab");
                pane.AddTab(shortFolder);
                pane.AddTab(shortFolder, select: false);
                using (var image = new Bitmap(strip.Width, strip.Height))
                {
                    strip.DrawToBitmap(image, new Rectangle(Point.Empty, strip.Size));
                    var idle = pane.TabButtons[^1].Bounds;
                    int middle = idle.Top + idle.Height / 2;
                    Color divider = image.GetPixel(idle.Right - 1, middle);
                    Color edge = image.GetPixel(idle.Left + 1, middle);
                    Color inside = image.GetPixel(idle.Left + idle.Width / 2, idle.Top + 2);
                    Check(!pane.TabButtons[^1].Checked && divider.ToArgb() != inside.ToArgb() && edge.ToArgb() == inside.ToArgb(),
                        "tabs that are not being viewed have no outline, only a thin divider");
                    var viewed = pane.TabButtons.Single(button => button.Checked).Bounds;
                    Color viewedFill = image.GetPixel(viewed.Left + viewed.Width / 2, viewed.Bottom - 1);
                    Check(viewedFill.ToArgb() == QuadExplorer.Theme.Surface.ToArgb(), "the viewed tab is drawn in the content surface color down to its bottom");
                }
                pane.CloseTab(pane.TabCount - 1);
                using (var card = new Bitmap(pane.Width, pane.Height))
                {
                    pane.DrawToBitmap(card, new Rectangle(Point.Empty, pane.Size));
                    Color edge = card.GetPixel(pane.Padding.Left - 1, pane.Height / 2), outside = card.GetPixel(0, pane.Height / 2);
                    static int Distance(Color a, Color b) => Math.Abs(a.R - b.R) + Math.Abs(a.G - b.G) + Math.Abs(a.B - b.B);
                    Check(outside.ToArgb() == QuadExplorer.Theme.Canvas.ToArgb() && Distance(edge, QuadExplorer.Theme.Accent) < 90,
                        "the active pane is a card on the window canvas with an accent edge");
                }
                if (Environment.GetEnvironmentVariable("FOLDERSPLITTER_TAB_CAPTURE") is { Length: > 0 } captures)
                {
                    for (int i = 0; i < 4; i++) pane.AddTab(shortFolder, select: false);
                    foreach (string mode in new[] { "light", "dark" })
                    {
                        form.SetColorTheme(mode);
                        form.Refresh();
                        pane.TabButtons[1].Select();
                        using var shot = new Bitmap(strip.Width, strip.Height);
                        strip.DrawToBitmap(shot, new Rectangle(Point.Empty, strip.Size));
                        shot.Save(Path.Combine(captures, $"tabs-{mode}.png"));
                        strip.Items.Cast<ToolStripItem>().Single(item => item.AccessibleName == "Pane 1 new tab").Select();
                        strip.DrawToBitmap(shot, new Rectangle(Point.Empty, strip.Size));
                        shot.Save(Path.Combine(captures, $"tabs-{mode}-hover.png"));
                        var commandStrip = Descendants(pane).OfType<ToolStrip>().Single(s => s.AccessibleName == "Pane 1 commands");
                        using var commandShot = new Bitmap(commandStrip.Width, commandStrip.Height);
                        commandStrip.DrawToBitmap(commandShot, new Rectangle(Point.Empty, commandStrip.Size));
                        commandShot.Save(Path.Combine(captures, $"filter-{mode}.png"));
                    }
                    form.SetColorTheme("light");
                    while (pane.TabCount > 2) pane.CloseTab(pane.TabCount - 1);
                }

                for (int i = 0; i < 22; i++) pane.AddTab(shortFolder, select: false);
                var plus = strip.Items.Cast<ToolStripItem>().Single(item => item.AccessibleName == "Pane 1 new tab");
                var shown = pane.TabButtons.Where(button => button.Available).ToList();
                Check(pane.TabList.Available && shown.Count < pane.TabButtons.Count,
                    "tabs that cannot fit move to the tab list button");
                Check(shown[0].Width >= Scaled(90) && shown.All(button => button.Width == shown[0].Width),
                    "overflow keeps all visible tabs equally wide and above the minimum");
                Check(plus.Available && shown.All(button => button.Bounds.Right <= plus.Bounds.Left)
                    && pane.TabList.Bounds.Right <= strip.ClientSize.Width,
                    "the new tab and tab list buttons stay inside the tab row");
                Check(pane.TabList.DropDownItems.Count == pane.TabButtons.Count, "the tab list names every tab");
                var entries = pane.TabList.DropDownItems.Cast<ToolStripItem>().ToArray();
                int oldWidth = form.Width;
                form.Width -= 12;
                form.Width = oldWidth;
                Check(entries.SequenceEqual(pane.TabList.DropDownItems.Cast<ToolStripItem>()),
                    "a width-only layout reuses every overflow menu item");

                pane.TabList.DropDownItems[^1].PerformClick();
                Check(((ToolStripMenuItem)entries[^1]).Checked && entries.OfType<ToolStripMenuItem>().Count(i => i.Checked) == 1,
                    "the reused list follows the selected tab");
                Check(pane.SelectedIndex == pane.TabButtons.Count - 1 && pane.TabButtons[^1].Available
                    && !pane.TabButtons[0].Available, "choosing a hidden tab from the list selects and reveals it");

                MsClickTab(pane, pane.Tabs[0], Keys.Control, fromList: true);
                MsSelected(pane, "Ctrl-click across overflow", pane.Tabs[0], pane.Tabs[^1]);
                MsClickTab(pane, pane.Tabs[^1], Keys.Shift, fromList: true);
                MsSelected(pane, "Shift-click across overflow", pane.Tabs.ToArray());
                pane.SelectTab(pane.TabCount - 1);
                pane.FocusFiles();
                var center = strip.PointToScreen(new Point(strip.Width / 2, strip.Height / 2));
                bool Wheel(int message, int delta, Point at)
                {
                    var wheel = Message.Create(strip.Handle, message, (nint)(delta << 16), (nint)((at.Y << 16) | (at.X & 0xFFFF)));
                    return form.PreFilterMessage(ref wheel);
                }
                int last = pane.TabButtons.Count - 1;
                Check(Wheel(0x20A, -120, center) && pane.SelectedIndex == last, "wheel past the last tab stays on it");
                Check(Wheel(0x20A, 120, center) && pane.SelectedIndex == last - 1, "wheel up over the tabs selects the previous tab");
                Check(Wheel(0x20E, 120, center) && pane.SelectedIndex == last, "tilting the wheel right selects the next tab");
                Wheel(0x20E, -60, center);
                Check(pane.SelectedIndex == last, "half a wheel notch does not switch tabs");
                Wheel(0x20E, -60, center);
                Check(pane.SelectedIndex == last - 1, "a completed notch from small steps switches one tab");
                var files = pane.ActiveView!.RectangleToScreen(pane.ActiveView.ClientRectangle);
                Wheel(0x20A, 120, new Point(files.Left + files.Width / 2, files.Top + files.Height / 2));
                Check(pane.SelectedIndex == last - 1, "wheel over the file list does not switch tabs");

                pane.SelectTab(0);
                Check(pane.TabButtons[0].Available && !pane.TabButtons[^1].Available, "selecting the first tab scrolls back to it");
                while (pane.TabCount > 1) pane.CloseTab(pane.TabCount - 1);
                Check(!pane.TabList.Available && pane.TabButtons[0].Width > Scaled(240),
                    "closing tabs hides the list and lets the last tab grow again");
                Check(entries.All(item => item.IsDisposed), "the hidden overflow list releases its old menu items");
            }
            catch (Exception ex) { failures++; Console.Error.WriteLine("FAIL " + ex); }
            finally { form.ExitApplication(); }
        };
        Application.Run(form);
    }

    // Reports layout cost per window resize step with four panes of tabs; printed for comparison only.
    private static void RunResizeMetric(string root)
    {
        var folders = Enumerable.Range(1, 4).Select(i => Directory.CreateDirectory(Path.Combine(root, "Resize", $"Folder {i}")).FullName).ToArray();
        string session = Path.Combine(root, "resize.json");
        SessionStore.Save(session, new SessionState
        {
            Layout = 4, Language = "en", ExplorerFavoritesImported = true,
            Panes = folders.Select(folder => new PaneState { Tabs = Enumerable.Repeat(folder, 6).ToList() }).ToList()
        });
        using var form = new MainForm(session, []);
        form.Shown += async (_, _) =>
        {
            try
            {
                foreach (var view in Enumerable.Range(0, 4).Select(i => form.GetPane(i).ActiveView!))
                    if (!view.HasNavigated) await NavigationSignal(view).WaitAsync(TimeSpan.FromSeconds(20));
                form.Size = new Size(1500, 950);
                form.Refresh();
                int resizes = 0;
                for (int i = 0; i < 4; i++)
                    form.GetPane(i).ActiveView!.Resize += (_, _) => resizes++;
                var watch = System.Diagnostics.Stopwatch.StartNew();
                long start = GC.GetAllocatedBytesForCurrentThread();
                const int steps = 40;
                for (int i = 0; i < steps; i++)
                {
                    form.Size = i % 2 == 0 ? new Size(1300, 850) : new Size(1500, 950);
                    form.Refresh();
                }
                watch.Stop();
                long bytes = GC.GetAllocatedBytesForCurrentThread() - start;
                Console.WriteLine($"METRIC resize_ms_per_step={watch.Elapsed.TotalMilliseconds / steps:F2} ui_bytes_per_step={bytes / steps} view_resizes={resizes} steps={steps}");
            }
            catch (Exception ex) { failures++; Console.Error.WriteLine("FAIL " + ex); }
            finally { form.ExitApplication(); }
        };
        Application.Run(form);
    }
}

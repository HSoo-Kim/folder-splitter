using System.Reflection;
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.ComTypes;
using QuadExplorer;
using FolderTab = QuadExplorer.ExplorerPane.FolderTab;

internal static partial class Program
{
    private const uint FtdButton = 1, FtdShift = 4, FtdControl = 8;

    // Files dropped on the middle of a tab go into its folder through the folder's own Shell drop target.
    // Every drag drives the tab strip's actual registered OLE IDropTarget with a native Shell data object, as an
    // Explorer drag does, and every drop is a real Windows move or copy inside the scratch fixture.
    private static void RunFolderTabDropScenario(string root)
    {
        string fixture = Directory.CreateDirectory(Path.Combine(root, "FolderTabDrop")).FullName;
        string source = Directory.CreateDirectory(Path.Combine(fixture, "Source")).FullName;
        string inboxA = Directory.CreateDirectory(Path.Combine(fixture, "Inbox A")).FullName;
        string inboxB = Directory.CreateDirectory(Path.Combine(fixture, "Inbox B")).FullName;
        string recent = Directory.CreateDirectory(Path.Combine(fixture, "Recent")).FullName;
        string File(string name) { string path = Path.Combine(source, name); System.IO.File.WriteAllText(path, name); return path; }
        string session = Path.Combine(root, "folder-tab-drop.json");
        SessionStore.Save(session, new SessionState
        {
            Language = "en", Layout = 1, WindowWidth = 1200, WindowHeight = 800, ShowSidebar = false,
            ExplorerFavoritesImported = true, CheckUpdates = false, GlobalHotkey = false, KeepInTray = false, AutoRestartMemory = 0,
            Panes = [new PaneState { Tabs = [source, inboxA, inboxB] }]
        });
        string previousRecent = ShellNative.Recent;
        ShellNative.Recent = recent;
        using var form = new MainForm(session, []);
        Exception? failure = null;
        form.Shown += async (_, _) =>
        {
            try
            {
                var pane = form.GetPane(0);
                await OitReady(pane.ActiveView!);
                FolderTab TabOf(string path) => pane.Tabs.Single(tab => string.Equals(OitPath(tab), path, StringComparison.OrdinalIgnoreCase));
                Point Center(FolderTab tab)
                {
                    pane.TabStrip.PerformLayout();
                    var bounds = tab.Button.Bounds;
                    return pane.TabStrip.PointToScreen(new Point(bounds.Left + bounds.Width / 2, bounds.Top + bounds.Height / 2));
                }
                var tabA = TabOf(inboxA);
                var tabB = TabOf(inboxB);
                var planField = typeof(ExplorerPane).GetField("externalDropPlan", BindingFlags.Instance | BindingFlags.NonPublic)!;
                var capture = (NativeDropCapture)typeof(ExplorerPane).GetField("stripDropCapture", BindingFlags.Instance | BindingFlags.NonPublic)!.GetValue(pane)!;

                Check(pane.FolderDropTabAt(Center(tabA)) == tabA
                    && pane.FolderDropTabAt(TgStripPoint(pane, tabA.Button, after: false)) is null
                    && pane.FolderDropTabAt(TgStripPoint(pane, tabA.Button, after: true)) is null,
                    "the middle of a tab is its folder drop zone and both outer edges stay insertion points");

                string first = File("first.txt");
                using (var plain = TgPrintStrip(pane.TabStrip))
                using (var drop = new OitOleDrop(pane.TabStrip, source, [first]))
                {
                    Check(drop.Enter(Center(tabA), FtdButton) == 2 && pane.FolderDropTab == tabA && planField.GetValue(pane) is null,
                        "a file over the middle of another tab offers a move into its folder, not a new tab");
                    var (image, message, insert) = FtdDescription(drop);
                    Check(image == 2 && message.Contains("%1", StringComparison.Ordinal) && insert == "Inbox A",
                        "Windows writes its own move description naming the tab's folder");
                    using (var highlighted = TgPrintStrip(pane.TabStrip))
                        Check(OitPixelDifference(plain, highlighted) >= 20, "the tab that will receive the drop is outlined");
                    Check(drop.Over(Center(tabA), FtdButton | FtdControl) == 1 && FtdDescription(drop).Image == 1,
                        "Ctrl turns the drop into a copy, as in File Explorer");
                    Check(drop.Over(Center(tabA), FtdButton | FtdShift) == 2, "Shift keeps it a move");
                    Check(drop.Over(TgStripPoint(pane, tabA.Button, after: false), FtdButton) == 4
                        && pane.FolderDropTab is null && planField.GetValue(pane) is TabDropPlan,
                        "moving on to a tab's edge goes back to opening a new tab");
                    JfAssertShellDescription(drop, 4, "Open in new tabs", "after a folder hover, the tab edge");
                    Check(drop.Over(Center(tabA), FtdButton) == 2 && pane.FolderDropTab == tabA, "back on the middle, the folder takes the drop again");
                    Check(capture.Data == drop.Data, "the folder gets the drag's own Windows data object, as in File Explorer, not WinForms' managed copy");
                    drop.Drop(Center(tabA));
                    Check(capture.Data == 0, "the strip lets go of the drag data after the drop");
                }
                string moved = Path.Combine(inboxA, "first.txt");
                Check(await FtdEventually(() => System.IO.File.Exists(moved) && !System.IO.File.Exists(first)),
                    "dropping a file on a tab of the same drive moves it into that tab's folder");
                Check(pane.TabCount == 3 && pane.FolderDropTab is null && planField.GetValue(pane) is null,
                    "a folder drop opens no tab and clears its outline");

                string copied = File("copied.txt");
                using (var drop = new OitOleDrop(pane.TabStrip, source, [copied]))
                {
                    drop.Enter(Center(tabB), FtdButton | FtdControl);
                    drop.Drop(Center(tabB), FtdControl);
                }
                Check(await FtdEventually(() => System.IO.File.Exists(Path.Combine(inboxB, "copied.txt"))) && System.IO.File.Exists(copied),
                    "a Ctrl drop on a tab copies into its folder and keeps the original");

                string folder = Directory.CreateDirectory(Path.Combine(source, "Sub folder")).FullName;
                System.IO.File.WriteAllText(Path.Combine(folder, "inside.txt"), "inside");
                string second = File("second.txt");
                using (var drop = new OitOleDrop(pane.TabStrip, source, [folder, second]))
                {
                    drop.Enter(Center(tabB), FtdButton);
                    drop.Drop(Center(tabB));
                }
                Check(await FtdEventually(() => System.IO.File.Exists(Path.Combine(inboxB, "Sub folder", "inside.txt"))
                        && System.IO.File.Exists(Path.Combine(inboxB, "second.txt")) && !Directory.Exists(folder) && !System.IO.File.Exists(second))
                    && pane.TabCount == 3,
                    "a folder dropped with a file on a tab moves into its folder instead of opening as a tab");

                pane.SetTabsPinned([tabA], true);
                string pinned = File("pinned.txt");
                using (var drop = new OitOleDrop(pane.TabStrip, source, [pinned]))
                {
                    Check(drop.Enter(Center(tabA), FtdButton) == 2, "a pinned tab takes drops into its folder too");
                    drop.Drop(Center(tabA));
                }
                Check(await FtdEventually(() => System.IO.File.Exists(Path.Combine(inboxA, "pinned.txt"))), "the drop on the pinned tab moves the file");
                pane.SetTabsPinned([tabA], false);

                using (var drop = new OitOleDrop(pane.TabStrip, fixture, [inboxB]))
                {
                    drop.Enter(Center(tabA), FtdButton);
                    Point edge = TgStripPoint(pane, tabA.Button, after: true);
                    Check(drop.Over(edge, FtdButton) == 4 && drop.Drop(edge) == 4 && pane.TabCount == 4
                        && pane.Tabs.Count(tab => string.Equals(OitPath(tab), inboxB, StringComparison.OrdinalIgnoreCase)) == 2
                        && Directory.Exists(inboxB),
                        "a folder dropped on a tab's edge after crossing its middle still opens as a new tab");
                }

                string opened = File("opened.txt");
                await OitReset(pane, source, recent);
                pane.AddBlankTab();
                var blank = pane.Tabs[^1];
                var recentTab = TabOf(recent);
                foreach (var (tab, name) in new[] { (blank, "blank tab"), (recentTab, "recent items tab") })
                {
                    int count = pane.TabCount;
                    using var plain = TgPrintStrip(pane.TabStrip);
                    using var drop = new OitOleDrop(pane.TabStrip, source, [opened]);
                    Check(drop.Enter(Center(tab), FtdButton) == 0 && pane.FolderDropTab == tab, $"the middle of a {name} refuses the drop");
                    using (var shown = TgPrintStrip(pane.TabStrip))
                        Check(OitPixelDifference(plain, shown) < 20, $"a {name} that refuses the drop is not outlined");
                    Check(drop.Drop(Center(tab)) == 0 && pane.TabCount == count, $"dropping on a {name} neither moves nor opens anything");
                }
                await Task.Delay(500);
                Check(System.IO.File.Exists(opened) && Directory.GetFiles(recent).Length == 0,
                    "files dropped on a blank or recent-items tab stay where they were");
            }
            catch (Exception ex) { failure = ex; }
            finally { form.ExitApplication(); }
        };
        try { Application.Run(form); }
        finally { ShellNative.Recent = previousRecent; }
        if (failure is not null) throw new InvalidOperationException("Folder tab drop scenario failed.", failure);
    }

    // Windows runs the move or copy on its own thread; the UI keeps pumping meanwhile.
    private static async Task<bool> FtdEventually(Func<bool> condition)
    {
        for (int i = 0; i < 200; i++)
        {
            if (condition()) return true;
            await Task.Delay(50);
        }
        return condition();
    }

    private static (int Image, string Message, string Insert) FtdDescription(OitOleDrop drop)
    {
        var data = (System.Runtime.InteropServices.ComTypes.IDataObject)Marshal.GetObjectForIUnknown(drop.Data);
        try
        {
            var format = new FORMATETC
            {
                cfFormat = unchecked((short)DataFormats.GetFormat("DropDescription").Id),
                dwAspect = DVASPECT.DVASPECT_CONTENT, lindex = -1, tymed = TYMED.TYMED_HGLOBAL
            };
            if (data.QueryGetData(ref format) < 0) return (-1, "", "");
            data.GetData(ref format, out var medium);
            try
            {
                nint memory = JfGlobalLock(medium.unionmember);
                try { return (Marshal.ReadInt32(memory), Marshal.PtrToStringUni(memory + 4) ?? "", Marshal.PtrToStringUni(memory + 4 + 520) ?? ""); }
                finally { JfGlobalUnlock(medium.unionmember); }
            }
            finally { ShellNative.ReleaseStgMedium(ref medium); }
        }
        finally { Marshal.ReleaseComObject(data); }
    }
}

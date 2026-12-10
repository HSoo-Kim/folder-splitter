using QuadExplorer;

internal static partial class Program
{
    private sealed class ClickThroughTopmostForm : Form
    {
        protected override bool ShowWithoutActivation => true;
        protected override CreateParams CreateParams
        {
            get
            {
                var cp = base.CreateParams;
                cp.ExStyle |= 0x00080020 | 0x08000000; // WS_EX_LAYERED | WS_EX_TRANSPARENT | WS_EX_NOACTIVATE
                return cp;
            }
        }
    }

    private sealed class TopmostCoverForm : Form
    {
        protected override bool ShowWithoutActivation => true;
        protected override CreateParams CreateParams
        {
            get
            {
                var cp = base.CreateParams;
                cp.ExStyle |= 0x08000080; // WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW
                return cp;
            }
        }
    }

    private static Point CdRightEdge(ExplorerPane pane)
    {
        Rectangle files = pane.FileAreaOnScreen;
        return new Point(files.Right - 4, files.Top + files.Height / 2);
    }

    private static Form CreateTopmostCover(Form form, Rectangle bounds, double opacity = 1.0)
    {
        form.FormBorderStyle = FormBorderStyle.None;
        form.StartPosition = FormStartPosition.Manual;
        form.ShowInTaskbar = false;
        form.TopMost = true;
        form.Bounds = bounds;
        form.Opacity = opacity;
        form.Show();
        Application.DoEvents();
        return form;
    }

    private static void CdOcclusion(FolderSplitterApplicationContext context, MainForm first, MainForm second, string[] paths)
    {
        CdReset(first, paths);
        CdReset(second, [paths[6]]);
        first.Bounds = second.Bounds;
        first.BringToFront();
        var source = first.GetPane(0);
        var original = source.Tabs.ToArray();
        CdDrag(context, first, source, source.Tabs[0], null, second, MdCenter(second.GetPane(0)), allowed: false, bringTargetToFront: false);
        Check(source.Tabs.SequenceEqual(original) && second.GetPane(0).TabCount == 1,
            "browser hit-testing uses native z-order rather than registration order and ignores owned overlays");
        second.WindowState = FormWindowState.Minimized;
        CdDrag(context, first, source, source.Tabs[0], null, null, MdCenter(source));
        second.WindowState = FormWindowState.Normal;
        second.Hide();
        CdDrag(context, first, source, source.Tabs[0], null, null, MdCenter(source));
        second.Show();
        Check(source.Tabs.SequenceEqual(original), "hidden and minimized browser windows have no drag overlays or mutations");

        CdForeignTopmostOcclusion(context, first, paths);
    }

    private static void CdForeignTopmostOcclusion(FolderSplitterApplicationContext context, MainForm first, string[] paths)
    {
        CdReset(first, paths);
        first.BringToFront();
        Application.DoEvents();
        var pane = first.GetPane(0);
        Point rightEdge = CdRightEdge(pane);
        var coverBounds = new Rectangle(first.Left + first.Width / 2, first.Top + 40,
            first.Width / 2 + 40, Math.Max(200, first.Height - 80));

        // 1. SIMPLEREGION-clipped topmost window (edge-docked widget pattern): excluded area does not block splitting,
        //    while a point inside the visible region still occludes.
        using (var simple = CreateTopmostCover(new TopmostCoverForm(), coverBounds))
        {
            simple.Region = new Region(new Rectangle(simple.Width - 6, simple.Height / 2 - 35, 6, 70));
            Application.DoEvents();
            CdReset(first, paths);
            first.BringToFront();
            pane = first.GetPane(0);
            rightEdge = CdRightEdge(pane);
            Check(simple.Bounds.Contains(rightEdge), "simple-region topmost fixture overlaps the right split edge");
            CdDrag(context, first, pane, pane.Tabs[0], null, first, rightEdge, allowed: true, bringTargetToFront: false);
            Check(first.CurrentLayout.GetPanes().Length == 2,
                "a region-clipped topmost window does not block edge splitting outside its window region");

            CdReset(first, paths);
            first.BringToFront();
            pane = first.GetPane(0);
            rightEdge = CdRightEdge(pane);
            var localHit = new Rectangle(rightEdge.X - simple.Left - 15, rightEdge.Y - simple.Top - 15, 30, 30);
            simple.Region = new Region(localHit);
            Application.DoEvents();
            CdDrag(context, first, pane, pane.Tabs[0], null, first, rightEdge, allowed: false, bringTargetToFront: false);
            Check(first.CurrentLayout.GetPanes().Length == 1,
                "a region-clipped topmost window still blocks edge splitting inside its window region");
        }

        // 2. COMPLEXREGION-clipped topmost window whose bounding box still covers the drop point.
        using (var complex = CreateTopmostCover(new TopmostCoverForm(), coverBounds))
        {
            var outsideRegion = new Region(new Rectangle(0, 0, 24, 24));
            outsideRegion.Union(new Rectangle(complex.Width - 24, complex.Height - 24, 24, 24));
            complex.Region = outsideRegion;
            Application.DoEvents();
            CdReset(first, paths);
            first.BringToFront();
            pane = first.GetPane(0);
            rightEdge = CdRightEdge(pane);
            CdDrag(context, first, pane, pane.Tabs[0], null, first, rightEdge, allowed: true, bringTargetToFront: false);
            Check(first.CurrentLayout.GetPanes().Length == 2,
                "a complex-region topmost window does not block edge splitting in cutouts inside its region bounding box");

            CdReset(first, paths);
            first.BringToFront();
            pane = first.GetPane(0);
            rightEdge = CdRightEdge(pane);
            var insideRegion = new Region(new Rectangle(0, 0, 24, 24));
            insideRegion.Union(new Rectangle(rightEdge.X - complex.Left - 15, rightEdge.Y - complex.Top - 15, 30, 30));
            complex.Region = insideRegion;
            Application.DoEvents();
            CdDrag(context, first, pane, pane.Tabs[0], null, first, rightEdge, allowed: false, bringTargetToFront: false);
            Check(first.CurrentLayout.GetPanes().Length == 1,
                "a complex-region topmost window still blocks edge splitting inside one of its active region parts");
        }

        // 3. NULLREGION (empty region) topmost window never blocks splitting.
        using (var empty = CreateTopmostCover(new TopmostCoverForm(), coverBounds))
        {
            var none = new Region();
            none.MakeEmpty();
            empty.Region = none;
            Application.DoEvents();
            CdReset(first, paths);
            first.BringToFront();
            pane = first.GetPane(0);
            rightEdge = CdRightEdge(pane);
            CdDrag(context, first, pane, pane.Tabs[0], null, first, rightEdge, allowed: true, bringTargetToFront: false);
            Check(first.CurrentLayout.GetPanes().Length == 2,
                "an empty-region topmost window does not block edge splitting");
        }

        // 4. Click-through layered topmost window (WS_EX_LAYERED | WS_EX_TRANSPARENT, non-zero alpha).
        using (var clickThrough = CreateTopmostCover(new ClickThroughTopmostForm(), coverBounds, opacity: 0.5))
        {
            CdReset(first, paths);
            first.BringToFront();
            pane = first.GetPane(0);
            rightEdge = CdRightEdge(pane);
            CdDrag(context, first, pane, pane.Tabs[0], null, first, rightEdge, allowed: true, bringTargetToFront: false);
            Check(first.CurrentLayout.GetPanes().Length == 2,
                "a click-through WS_EX_LAYERED|WS_EX_TRANSPARENT topmost window does not block edge splitting");
        }

        // 5. Fully transparent layered topmost window (LWA_ALPHA == 0, without WS_EX_TRANSPARENT).
        using (var invisible = CreateTopmostCover(new TopmostCoverForm(), coverBounds, opacity: 0.0))
        {
            CdReset(first, paths);
            first.BringToFront();
            pane = first.GetPane(0);
            rightEdge = CdRightEdge(pane);
            CdDrag(context, first, pane, pane.Tabs[0], null, first, rightEdge, allowed: true, bringTargetToFront: false);
            Check(first.CurrentLayout.GetPanes().Length == 2,
                "a zero-alpha layered topmost window does not block edge splitting");
        }

        // 6. Color-key transparent layered topmost window (LWA_COLORKEY): transparent background lets
        //    WindowFromPoint pass through to TabDockOverlay, while an opaque child at the point still blocks.
        using (var colorKey = CreateTopmostCover(new TopmostCoverForm { BackColor = Color.Magenta, TransparencyKey = Color.Magenta }, coverBounds))
        {
            CdReset(first, paths);
            first.BringToFront();
            pane = first.GetPane(0);
            rightEdge = CdRightEdge(pane);
            CdDrag(context, first, pane, pane.Tabs[0], null, first, rightEdge, allowed: true, bringTargetToFront: false);
            Check(first.CurrentLayout.GetPanes().Length == 2,
                "a color-key transparent layered topmost window does not block edge splitting on transparent pixels");

            CdReset(first, paths);
            first.BringToFront();
            pane = first.GetPane(0);
            rightEdge = CdRightEdge(pane);
            using var blocker = new Panel
            {
                BackColor = Color.Blue,
                Bounds = new Rectangle(rightEdge.X - colorKey.Left - 15, rightEdge.Y - colorKey.Top - 15, 30, 30)
            };
            colorKey.Controls.Add(blocker);
            Application.DoEvents();
            CdDrag(context, first, pane, pane.Tabs[0], null, first, rightEdge, allowed: false, bringTargetToFront: false);
            Check(first.CurrentLayout.GetPanes().Length == 1,
                "a color-key transparent layered topmost window still blocks edge splitting on opaque pixels");
        }

        // 7. Control case: real opaque topmost window without region clip or click-through still blocks splitting.
        using (var opaque = CreateTopmostCover(new TopmostCoverForm(), coverBounds, opacity: 1.0))
        {
            CdReset(first, paths);
            first.BringToFront();
            pane = first.GetPane(0);
            rightEdge = CdRightEdge(pane);
            CdDrag(context, first, pane, pane.Tabs[0], null, first, rightEdge, allowed: false, bringTargetToFront: false);
            Check(first.CurrentLayout.GetPanes().Length == 1,
                "an opaque topmost window still blocks edge splitting");
        }
    }
}

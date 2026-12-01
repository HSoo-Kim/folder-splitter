using ComDataObject = System.Runtime.InteropServices.ComTypes.IDataObject;

namespace QuadExplorer;

// Files dropped on the middle of a tab go into that tab's folder through the folder's own Shell drop target, the
// way File Explorer's navigation pane takes them (see ShellFolderDrop). The outer quarter of each tab, the gaps,
// the plus button and the tab list keep opening dropped items as new tabs, so the two never share a spot.
public sealed partial class ExplorerPane
{
    private NativeDropCapture? stripDropCapture;
    private FolderTab? folderDropTab;
    private ShellFolderDrop? folderDrop;
    private ComDataObject? folderDropData;
    private bool folderDropAccepted;

    internal FolderTab? FolderDropTab => folderDropTab;

    private void InitializeFolderTabDrops()
    {
        // WinForms registers the strip's OLE drop target before it raises HandleCreated.
        tabStrip.HandleCreated += (_, _) => stripDropCapture = NativeDropCapture.Attach(tabStrip.Handle);
        tabStrip.Paint += (_, e) =>
        {
            if (folderDropAccepted && folderDropTab?.Button is { Available: true } button)
                Theme.OutlineDropTarget(e.Graphics, button.Bounds, tabStrip.DeviceDpi);
        };
    }

    // The middle half of a tab, but at least all of it beyond 6 DIP from each edge.
    internal FolderTab? FolderDropTabAt(Point screen)
    {
        if (!tabStrip.RectangleToScreen(tabStrip.ClientRectangle).Contains(screen)) return null;
        Point client = tabStrip.PointToClient(screen);
        if (tabStrip.GetItemAt(client) is not FolderTabButton { Available: true } button) return null;
        int edge = Math.Max(button.Width / 4, (int)Math.Round(6 * tabStrip.DeviceDpi / 96d));
        return client.X >= button.Bounds.Left + edge && client.X < button.Bounds.Right - edge
            ? tabs.FirstOrDefault(tab => tab.Button == button) : null;
    }

    private DragDropEffects FolderDragOver(FolderTab tab, DragEventArgs e)
    {
        if (tab != folderDropTab)
        {
            LeaveFolderDrop();
            // The insertion preview and its "Open in new tabs" description give way to the folder's own.
            ClearStripDropDwell();
            externalDropPlan = null;
            externalDropAllowed = false;
            folderDropData = e.Data as ComDataObject;
            if (folderDropData is not null) ShellDropDescription.Set(folderDropData, null);
            externalDropDescription = null;
            folderDropTab = tab;
            nint data = stripDropCapture?.Data ?? 0;
            // A blank tab and the recent-items list are not folders a drop can go into.
            if (data != 0 && tab.Host?.LocationPath is { Length: > 0 } path && !ShellViewHost.IsRecent(path))
                folderDrop = ShellFolderDrop.Create(path, FindForm()?.Handle ?? tabStrip.Handle);
            return Accepted(folderDrop?.Enter(data, e) ?? DragDropEffects.None);
        }
        return Accepted(folderDrop?.Over(e) ?? DragDropEffects.None);
    }

    private DragDropEffects FolderDragDrop(FolderTab tab, DragEventArgs e)
    {
        if (tab != folderDropTab) FolderDragOver(tab, e);
        var effect = folderDrop?.Drop(stripDropCapture?.Data ?? 0, e) ?? DragDropEffects.None;
        folderDrop = null;
        return effect;
    }

    private DragDropEffects Accepted(DragDropEffects effect)
    {
        bool accepted = effect != DragDropEffects.None;
        if (accepted != folderDropAccepted)
        {
            folderDropAccepted = accepted;
            tabStrip.Invalidate();
        }
        return effect;
    }

    private void LeaveFolderDrop()
    {
        if (folderDropTab is null) return;
        folderDrop?.Leave();
        folderDrop?.Dispose();
        folderDrop = null;
        if (folderDropData is not null) ShellDropDescription.Set(folderDropData, null);
        folderDropData = null;
        externalDropDescription = null;
        folderDropTab = null;
        folderDropAccepted = false;
        tabStrip.Invalidate();
    }
}

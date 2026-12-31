using System.Runtime.InteropServices;

namespace QuadExplorer;

public sealed partial class ShellViewHost
{
    private bool showVerticalSeparators = true;
    private bool comfortableRows;
    private bool highlightSortedColumn;
    private bool applyingDetailsAppearance;
    private bool detailsAppearanceQueued;
    private bool detailsAppearanceAfterEdit;
    private readonly List<DetailsWindow> detailsWindows = [];
    private DetailsWindow? detailsList;
    private DetailsWindow? detailsHeader;
    // Comfortable rows: the list measures its rows with a taller font, and custom draw paints every
    // label with the normal font. A taller state image list would grow rows too, but the Shell
    // then stretches each file icon to the row height.
    private nint rowFont;
    private nint textFont;
    private bool rowCalibrated;
    private int sortedColumn = -1;
    private bool serverComparison, manualWidth;
    private int preferredNameWidth, fittedNameWidth;
    private int[]? comparisonWidths;
    private PropertyKey[]? originalColumns;
    private bool checkedColumns;
    private bool settingColumns;

    internal void SetServerComparison(bool enabled)
    {
        if (enabled == serverComparison) return;
        serverComparison = enabled;
        if (detailsList is { Handle: not 0 } watcher) FitComparisonColumns(watcher.Handle);
    }

    // Shell supplies values by property, not native header index. Change the standard
    // view through IColumnManager and restore it before leaving this folder or split.
    private void FitComparisonColumns(nint list)
    {
        if (settingColumns) return;
        settingColumns = true;
        try
        {
            if (!serverComparison || !navigationReady || SendMessage(list, 0x108F, 0, 0) != 1)
            {
                RestoreComparisonColumns(list);
                return;
            }
            if (manualWidth) return;
            DetailsNative.GetClientRect(list, out var client);
            // Leave room for the DefView leading inset and pixel rounding when
            // toolbar/filter rows resize the list at a fractional display scale.
            int width = client.Right - 8 * DeviceDpi / 96;
            if (width <= 0) return;
            if (!checkedColumns && view is IColumnManager columns && !showingRecent)
            {
                CompareDefaultColumns(list, columns);
                if (comparisonWidths != null)
                {
                    // The Shell reapplies persisted widths as it finishes SetColumns.
                    // Fit again once the replacement header has settled, not on every paint.
                    BeginInvoke(() =>
                    {
                        if (serverComparison && detailsList?.Handle == list && !IsDisposed) FitComparisonColumns(list);
                    });
                }
            }
            if (comparisonWidths == null) { FitNameColumn(list); return; }
            if (SendMessage(SendMessage(list, 0x101F, 0, 0), 0x1200, 0, 0) != 3) return;
            var (_, size, modified) = ComparisonWidths(width, DeviceDpi);
            SetWidth(list, 2, modified);
            if (SendMessage(list, 0x101D, 1, 0) != size)
            {
                // LVM_SETCOLUMNW uses logical units in the Shell view. The ordinary
                // LVM_SETCOLUMNWIDTH, like the measured client rectangle, uses pixels.
                var column = new DetailsNative.ListColumn { Mask = 0x40, MinWidth = 52 };
                DetailsNative.SetColumn(list, 0x1060, 1, ref column); // LVM_SETCOLUMNW, LVCF_MINWIDTH
                SetWidth(list, 1, size);
            }
            int actual = (int)SendMessage(list, 0x101D, 1, 0) + (int)SendMessage(list, 0x101D, 2, 0);
            SetWidth(list, 0, Math.Max(90 * DeviceDpi / 96, width - actual));
        }
        finally { settingColumns = false; }
    }

    internal static (int Name, int Size, int Modified) ComparisonWidths(int width, int dpi)
    {
        int size = Math.Clamp(width / 6, 52 * dpi / 96, 80 * dpi / 96);
        int modified = Math.Clamp(width - size - 142 * dpi / 96, 128 * dpi / 96, 150 * dpi / 96);
        return (Math.Max(90 * dpi / 96, width - size - modified), size, modified);
    }

    private void CompareDefaultColumns(nint list, IColumnManager columns)
    {
        nint header = SendMessage(list, 0x101F, 0, 0);
        int count = (int)SendMessage(header, 0x1200, 0, 0);
        if (count == 0) return;
        checkedColumns = true;
        if (count != 4) return;
        for (int i = 0; i < 4; i++)
            if (SendMessage(header, 0x120F, i, 0) != i) return;
        var keys = new PropertyKey[4];
        if (columns.GetColumns(2, keys, 4) < 0) return; // CM_ENUM_VISIBLE
        Guid storage = new("B725F130-47EF-101A-A5F1-02608C9EEBAC");
        if (keys.Any(key => key.FormatId != storage) || keys is not
            [{ PropertyId: 10 }, { PropertyId: 14 }, { PropertyId: 4 }, { PropertyId: 12 }]) return;
        var widths = new int[4];
        for (int i = 0; i < 4; i++) widths[i] = (int)SendMessage(list, 0x101D, i, 0);
        if (fittedNameWidth > 0) widths[0] = preferredNameWidth;
        if (columns.SetColumns([keys[0], keys[3], keys[1]], 3) < 0) return;
        originalColumns = keys;
        comparisonWidths = widths;
        fittedNameWidth = 0;
    }

    [ComImport, Guid("D8EC27BB-3F3B-4042-B10A-4ACFD924D453"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IColumnManager
    {
        [PreserveSig] int SetColumnInfo(ref PropertyKey key, nint info);
        [PreserveSig] int GetColumnInfo(ref PropertyKey key, nint info);
        [PreserveSig] int GetColumnCount(uint flags, out uint count);
        [PreserveSig] int GetColumns(uint flags, [Out, MarshalAs(UnmanagedType.LPArray, SizeParamIndex = 2)] PropertyKey[] keys, uint count);
        [PreserveSig] int SetColumns([In, MarshalAs(UnmanagedType.LPArray, SizeParamIndex = 1)] PropertyKey[] keys, uint count);
    }

    private static void SetWidth(nint list, int index, int width)
    {
        if (SendMessage(list, 0x101D, index, 0) != width) SendMessage(list, 0x101E, index, width);
    }

    private void RestoreComparisonColumns(nint list)
    {
        checkedColumns = false;
        if (comparisonWidths is { } widths && originalColumns is { } keys && view is IColumnManager columns)
        {
            comparisonWidths = null;
            originalColumns = null;
            // Respect column additions/removals or a manual reorder while comparing.
            var current = new PropertyKey[3];
            if (columns.GetColumnCount(2, out uint count) < 0 || count != 3 || columns.GetColumns(2, current, 3) < 0 ||
                !current[0].Equals(keys[0]) || !current[1].Equals(keys[3]) || !current[2].Equals(keys[1])) return;
            if (columns.SetColumns(keys, 4) < 0) return;
            for (int i = 0; i < widths.Length; i++) SetWidth(list, i, widths[i]);
        }
        else if (!manualWidth && fittedNameWidth != 0 && SendMessage(list, 0x101D, 0, 0) == fittedNameWidth)
            SendMessage(list, 0x101E, 0, preferredNameWidth);
        preferredNameWidth = fittedNameWidth = 0;
    }

    private void FitNameColumn(nint list)
    {
        int name = (int)SendMessage(list, 0x101D, 0, 0); // LVM_GETCOLUMNWIDTH
        int next = (int)SendMessage(list, 0x101D, 1, 0);
        if (name <= 0 || next <= 0) return;
        // The Shell can restore a saved width after the initial fit, especially on a DPI change.
        // Only a divider gesture is a manual override (see the header notifications below).
        if (fittedNameWidth == 0 || name != fittedNameWidth) preferredNameWidth = name;
        DetailsNative.GetClientRect(list, out var client);
        if (client.Right <= 0) return;
        int minimum = 116 * DeviceDpi / 96;
        int room = client.Right - next - 4;
        if (serverComparison && room > preferredNameWidth)
        {
            int third = (int)SendMessage(list, 0x101D, 2, 0);
            // Avoid an unreadable sliver of Type when all three columns fit by shrinking Name.
            if (third > 0 && room - third >= minimum) room -= third;
        }
        int desired = serverComparison ? Math.Min(preferredNameWidth, Math.Max(minimum, room)) : preferredNameWidth;
        if (name == desired) return;
        fittedNameWidth = desired == preferredNameWidth ? 0 : desired;
        SendMessage(list, 0x101E, 0, desired); // LVM_SETCOLUMNWIDTH
    }

    public void SetDetailsAppearance(bool showVerticalSeparators, bool comfortableRows, bool highlightSortedColumn = false)
    {
        this.showVerticalSeparators = showVerticalSeparators;
        this.comfortableRows = comfortableRows;
        this.highlightSortedColumn = highlightSortedColumn;
        ApplyDetailsAppearance();
    }

    protected override void OnDpiChangedAfterParent(EventArgs e)
    {
        base.OnDpiChangedAfterParent(e);
        ApplyListFont();
        ApplyDetailsAppearance();
    }

    private void ApplyDetailsAppearance(bool resizing = false)
    {
        if (applyingDetailsAppearance || !IsHandleCreated || Disposing || IsDisposed || view is null) return;
        applyingDetailsAppearance = true;
        try
        {
            nint list = ListWindow();
            if (list == 0) return;
            if (detailsList?.Handle != list)
            {
                resizing = false;
                ReleaseDetailsAppearance();
                detailsList = WatchDetailsWindow(list, DetailsWindowKind.List);
                // Native child creation is reported to its immediate parent, not the managed host.
                // Watch the native ancestors as well so a replacement list is discovered.
                for (nint parent = DetailsNative.GetParent(list); parent != 0 && parent != Handle;
                    parent = DetailsNative.GetParent(parent))
                    WatchDetailsWindow(parent, DetailsWindowKind.Container);
            }
            nint header = SendMessage(list, 0x101F, 0, 0); // LVM_GETHEADER
            if (header != 0 && detailsHeader?.Handle != header)
            {
                resizing = false;
                if (detailsHeader is { } oldHeader)
                {
                    oldHeader.ReleaseHandle();
                    detailsWindows.Remove(oldHeader);
                }
                detailsHeader = WatchDetailsWindow(header, DetailsWindowKind.Header);
            }
            // Changing the list font or theme while a name is being edited makes the list end the edit, and
            // with comfortable rows it also shifts the rows under the edit box. Finish once the edit is over.
            if (SendMessage(list, 0x1018, 0, 0) != 0) // LVM_GETEDITCONTROL
            {
                detailsAppearanceAfterEdit = true;
                return;
            }
            FitComparisonColumns(list);
            if (resizing)
            {
                // Setting the list style also refreshes horizontal overflow for short lists.
                // Preserve the current gridlines while avoiding a font and theme reset.
                nint styles = SendMessage(list, 0x1037, 0, 0); // LVM_GETEXTENDEDLISTVIEWSTYLE
                SendMessage(list, 0x1036, 1, styles & 1); // LVM_SETEXTENDEDLISTVIEWSTYLE, LVS_EX_GRIDLINES
                UpdateScrollbars(list);
                return;
            }
            ApplyRowSpacing(list, header);
            // Switching from Details to the icon views leaves the Shell's column header visible over the
            // items; File Explorer shows no header outside Details.
            if (header != 0 && SendMessage(list, 0x108F, 0, 0) != 1 && DetailsNative.IsWindowVisible(header))
                DetailsNative.ShowWindow(header, 0); // SW_HIDE
            // Both Explorer and ItemsView draw body separators. Disable body visual styles only
            // when requested; native list colors and the independently themed header remain intact.
            ApplyDetailsLines(list, header, showVerticalSeparators);
            // SetWindowTheme may reset the Shell's sorted-column brush. Restore its persistent colors
            // after applying the body class, rather than relying on the class's default sort highlight.
            if (view is IVisualProperties visual)
            {
                visual.SetColor(1, ColorTranslator.ToWin32(Theme.Text));
                visual.SetColor(2, ColorTranslator.ToWin32(Theme.ListBack));
                visual.SetColor(3, ColorTranslator.ToWin32(highlightSortedColumn ? Theme.SortColumn : Theme.ListBack));
                visual.SetColor(4, ColorTranslator.ToWin32(Theme.Muted));
                visual.SetColor(5, ColorTranslator.ToWin32(Theme.ListBack));
            }
            // Native sorted-column painting overwrites the custom selection on that column.
            // Keep sorting native; apply its optional color through the same draw path as selection.
            SendMessage(list, 0x108C, -1, 0); // LVM_SETSELECTEDCOLUMN
            DetailsNative.RedrawWindow(list, 0, 0, 0x0001 | 0x0004 | 0x0080);
            UpdateScrollbars(list);
        }
        finally { applyingDetailsAppearance = false; }
    }

    private DetailsWindow WatchDetailsWindow(nint window, DetailsWindowKind kind)
    {
        var watcher = new DetailsWindow(this, kind);
        watcher.AssignHandle(window);
        detailsWindows.Add(watcher);
        return watcher;
    }

    private void QueueDetailsAppearance()
    {
        if (detailsAppearanceQueued || applyingDetailsAppearance || !IsHandleCreated || Disposing || IsDisposed) return;
        detailsAppearanceQueued = true;
        BeginInvoke(() =>
        {
            detailsAppearanceQueued = false;
            ApplyDetailsAppearance();
        });
    }

    internal static void ApplyDetailsLines(nint list, nint header, bool separators)
    {
        string theme = Theme.IsDark ? "DarkMode_ItemsView" : "ItemsView";
        DetailsNative.SetWindowTheme(list, separators ? theme : "", separators ? null : "");
        if (!separators) SendMessage(list, 0x1036, 1, 0); // clear LVS_EX_GRIDLINES only
        if (header != 0) DetailsNative.SetWindowTheme(header, theme, null);
    }

    private void ApplyRowSpacing(nint list, nint header)
    {
        bool details = SendMessage(list, 0x108F, 0, 0) == 1; // LVM_GETVIEW: LV_VIEW_DETAILS
        var (face, points) = Theme.ListFont ?? Theme.SystemListFont();
        textFont = ListFonts.Get(face, -(int)Math.Round(points * DeviceDpi / 72d));
        if (!comfortableRows || !details)
        {
            if (rowFont == 0) return;
            rowFont = 0;
            SetFonts(list, header, textFont);
            return;
        }
        int dpi = (int)DetailsNative.GetDpiForWindow(list);
        int target = (int)Math.Round(28d * dpi / 96);
        SendMessage(list, 0x0030, textFont, 0); // WM_SETFONT
        int textHeight = TextHeight(list, textFont);
        int row = RowHeight(list);
        rowCalibrated = row > 0;
        if (!rowCalibrated) row = textHeight + (int)Math.Round(4d * dpi / 96);
        if (row >= target)
        {
            rowFont = 0;
            SetFonts(list, header, textFont);
            return;
        }
        int cell = textHeight + target - row;
        for (int pass = 0; pass < 3; pass++)
        {
            rowFont = ListFonts.Get(face, cell);
            SendMessage(list, 0x0030, rowFont, 0);
            int measured = RowHeight(list);
            if (measured <= 0 || measured == target) break;
            cell += target - measured;
        }
        if (header != 0) SendMessage(header, 0x0030, textFont, 1);
        nint tips = SendMessage(list, 0x104E, 0, 0); // LVM_GETTOOLTIPS: name tips for truncated labels
        if (tips != 0) SendMessage(tips, 0x0030, textFont, 0);
    }

    private static void SetFonts(nint list, nint header, nint font)
    {
        SendMessage(list, 0x0030, font, 1);
        if (header != 0) SendMessage(header, 0x0030, font, 1);
        nint tips = SendMessage(list, 0x104E, 0, 0);
        if (tips != 0) SendMessage(tips, 0x0030, font, 0);
    }

    private static int RowHeight(nint list)
    {
        var bounds = new DetailsNative.Rect(); // LVIR_BOUNDS
        return DetailsNative.SendMessage(list, 0x100E, 0, ref bounds) == 0 ? 0 : bounds.Bottom - bounds.Top;
    }

    private static int TextHeight(nint window, nint font)
    {
        nint dc = DetailsNative.GetDC(window);
        try
        {
            nint old = DetailsNative.SelectObject(dc, font);
            DetailsNative.GetTextMetricsW(dc, out var metrics);
            DetailsNative.SelectObject(dc, old);
            return metrics.Height;
        }
        finally { DetailsNative.ReleaseDC(window, dc); }
    }

    private void ReleaseDetailsAppearance()
    {
        ReleaseOpenInTabMouseGesture();
        if (detailsList is { Handle: not 0 } list)
        {
            settingColumns = true;
            try { RestoreComparisonColumns(list.Handle); }
            finally { settingColumns = false; }
        }
        comparisonWidths = null;
        originalColumns = null;
        checkedColumns = false;
        preferredNameWidth = fittedNameWidth = 0;
        manualWidth = false;
        foreach (var watcher in detailsWindows)
            if (watcher.Handle != 0) watcher.ReleaseHandle();
        detailsWindows.Clear();
        detailsList = detailsHeader = null;
        rowFont = 0;
        ReleaseScrollbars();
    }

    private enum DetailsWindowKind { Container, List, Header }

    private sealed class DetailsWindow(ShellViewHost owner, DetailsWindowKind kind) : NativeWindow
    {
        private bool horizontalHover, verticalHover;

        protected override void WndProc(ref Message message)
        {
            if (kind == DetailsWindowKind.List && message.Msg == 0x0201) owner.FileSelectionMouseDown(ref message);
            else if (kind == DetailsWindowKind.List && (message.Msg == 0x0203
                || message.Msg == 0x0100 && message.WParam == 0x1B)) owner.CancelCrossViewFileSelection();
            if (kind == DetailsWindowKind.Container && message.Msg == 0x004E
                && (owner.TryBeginCrossViewFileDrag(message.LParam) || owner.TryActivateFolderInPlace(message.LParam)))
            {
                message.Result = 0;
                return;
            }
            if (kind == DetailsWindowKind.List && owner.TryFolderContextMenuKey(ref message)) return;
            if (kind == DetailsWindowKind.List && owner.TryFolderContextMenuMessage(ref message)) return;
            if (kind == DetailsWindowKind.List && owner.TryOpenInTabListMessage(ref message)) return;
            if (kind == DetailsWindowKind.Header && message.Msg == 0x14 && message.WParam != 0) // WM_ERASEBKGND
            {
                DetailsNative.GetClientRect(Handle, out var background);
                DetailsNative.FillColor(message.WParam, background, Theme.ListBack);
                message.Result = 1;
                return;
            }
            bool external = !owner.applyingDetailsAppearance;
            if (external && kind == DetailsWindowKind.List && message.Msg == 0x004E && message.LParam != 0
                && Marshal.ReadIntPtr(message.LParam) == owner.detailsHeader?.Handle
                && Marshal.ReadInt32(message.LParam, 2 * IntPtr.Size) is -307 or -327 or -305 or -325) // HDN_ENDTRACK / HDN_DIVIDERDBLCLICK
            {
                int index = Marshal.ReadInt32(message.LParam, 3 * IntPtr.Size);
                if (owner.comparisonWidths is { } widths && (uint)index < 3)
                {
                    widths[index switch { 1 => 3, 2 => 1, _ => 0 }] = (int)SendMessage(Handle, 0x101D, index, 0);
                    owner.manualWidth = true;
                }
                else if (index == 0) owner.manualWidth = true;
            }
            if (kind == DetailsWindowKind.List && message.Msg == 0x108C)
                message.WParam = -1; // sorting still updates header flags and row order
            bool nativeDrag = kind == DetailsWindowKind.List && message.Msg is 0x00A1 or 0x00A3;
            bool horizontalDrag = nativeDrag && message.WParam == 6;
            bool verticalDrag = nativeDrag && message.WParam == 7;
            if (horizontalDrag || verticalDrag)
            {
                owner.horizontalTracking |= horizontalDrag;
                owner.verticalTracking |= verticalDrag;
                owner.UpdateScrollbars(Handle, horizontalHover || horizontalDrag, verticalHover || verticalDrag);
            }
            base.WndProc(ref message);
            // The Shell may consume button-up inside its button-down handler while detecting a
            // drag. Once that handler returns, the click's native selection is already settled.
            if (kind == DetailsWindowKind.List && message.Msg is 0x0201 or 0x0202) owner.CompleteFileSelectionClick();
            if (horizontalDrag) owner.horizontalTracking = false;
            if (verticalDrag) owner.verticalTracking = false;
            if (kind == DetailsWindowKind.List)
                owner.PaintScrollbars(ref message, ref horizontalHover, ref verticalHover);
            if (message.Msg == 0x004E && message.LParam != 0 && kind == DetailsWindowKind.List
                && Marshal.ReadIntPtr(message.LParam) == owner.detailsHeader?.Handle
                && Marshal.ReadInt32(message.LParam, 2 * IntPtr.Size) == -12)
                DrawDetailsHeader(ref message, owner.detailsHeader!.Handle, owner.textFont);
            if (kind == DetailsWindowKind.Container && message.Msg == 0x004E && message.LParam != 0)
                DrawWithTextFont(ref message);
            if (!external) return;
            if (kind == DetailsWindowKind.List && message.Msg == 0x0005 && owner.serverComparison) // WM_SIZE, after the Shell
                owner.FitComparisonColumns(Handle);
            if (message.Msg == 0x031A && kind != DetailsWindowKind.Container) // WM_THEMECHANGED
                owner.ApplyDetailsAppearance();
            // Mouse parent notifications do not change appearance. Recalibrating row fonts
            // on a click can briefly remove the scrollbar and reset the native scroll origin.
            else if (message.Msg == 0x0210 && ((long)message.WParam & 0xffff) is 1 or 2 // WM_PARENTNOTIFY: create/destroy
                    && !IsLabelEditor(message.LParam) // the rename box comes and goes without changing the list
                || message.Msg == 0x02E3 || // WM_DPICHANGED_AFTERPARENT
                kind == DetailsWindowKind.List && (message.Msg is 0x108E or 0x1003 or 0x0030
                    || message.Msg == 0x104D && !owner.rowCalibrated)) // LVM_SETVIEW / SETIMAGELIST / WM_SETFONT / INSERTITEMW
                owner.QueueDetailsAppearance();
        }

        private static bool IsLabelEditor(nint child)
        {
            if (child == 0) return false;
            var name = new System.Text.StringBuilder(16);
            GetClassName(child, name, name.Capacity);
            return name.ToString() == "Edit";
        }

        private void DrawWithTextFont(ref Message message)
        {
            nint list = owner.detailsList?.Handle ?? 0;
            if (list == 0 || Marshal.ReadIntPtr(message.LParam) != list) return;
            int code = Marshal.ReadInt32(message.LParam, 2 * IntPtr.Size);
            if (code == -175 && message.Result == 0) // LVN_BEGINLABELEDITW: rename box uses the normal font
            {
                nint edit = SendMessage(list, 0x1018, 0, 0); // LVM_GETEDITCONTROL
                if (edit != 0) SendMessage(edit, 0x0030, owner.textFont, 0);
                return;
            }
            if (code == -176) // LVN_ENDLABELEDITW: apply what was held back while the name was edited
            {
                if (owner.detailsAppearanceAfterEdit)
                {
                    owner.detailsAppearanceAfterEdit = false;
                    owner.QueueDetailsAppearance();
                }
                return;
            }
            if (code == -101) // LVN_ITEMCHANGED
            {
                InvalidateRowTail(list, message.LParam);
                return;
            }
            if (code != -12) return; // NM_CUSTOMDRAW
            var draw = Marshal.PtrToStructure<DetailsNative.ListCustomDraw>(message.LParam);
            uint stage = draw.Draw.Stage;
            nint dc = draw.Draw.Dc;
            if (draw.ItemType == 1)
            {
                // Groups use PRE/POSTPAINT, not ITEMPREPAINT. Their themed header ignores clrText.
                if (stage == 1) message.Result |= 0x30; // preserve item drawing, request group postpaint
                else if (stage == 2) owner.DrawGroupHeader(list, draw.Draw);
                return;
            }
            if (SendMessage(list, 0x108F, 0, 0) != 1) return;
            if (stage == 0x1)
            {
                // The Shell also turns its sorted-column highlight back on through its list interface, which
                // sends no LVM_SETSELECTEDCOLUMN to rewrite. Clear it before any row is drawn in this pass.
                if ((int)SendMessage(list, 0x10AE, 0, 0) != -1) SendMessage(list, 0x108C, -1, 0); // LVM_GETSELECTEDCOLUMN
                owner.sortedColumn = -1;
                nint header = owner.detailsHeader?.Handle ?? 0;
                int count = (int)SendMessage(header, 0x1200, 0, 0);
                for (int i = 0; owner.highlightSortedColumn && i < count; i++)
                {
                    var item = new DetailsNative.HeaderItem { Mask = 0x4 }; // HDI_FORMAT
                    DetailsNative.HeaderMessage(header, 0x120B, i, ref item);
                    if ((item.Format & 0x600) == 0) continue;
                    owner.sortedColumn = i;
                    var column = new DetailsNative.Rect();
                    DetailsNative.SendMessage(header, 0x1207, i, ref column);
                    DetailsNative.GetClientRect(list, out var client);
                    column.Top = column.Bottom;
                    column.Bottom = client.Bottom;
                    // Shell may reuse cached rows on an incremental repaint. Tinting the whole
                    // column here erases their names/icons without item notifications to repaint them.
                    // Item backgrounds are set below; only the space after the last row is ours.
                    int items = (int)SendMessage(list, 0x1004, 0, 0); // LVM_GETITEMCOUNT
                    if (items > 0)
                    {
                        var last = new DetailsNative.Rect();
                        if (DetailsNative.SendMessage(list, 0x100E, items - 1, ref last) != 0)
                            column.Top = Math.Max(column.Top, last.Bottom);
                    }
                    if (column.Top < column.Bottom) DetailsNative.FillColor(dc, column, Theme.SortColumn);
                    break;
                }
                message.Result |= 0x20; // CDRF_NOTIFYITEMDRAW
            }
            else DrawRow(ref message, list, draw, owner.rowFont != 0 ? owner.textFont : 0, owner.sortedColumn, owner.serverComparison);
        }

        internal static void DrawRow(ref Message message, nint list, DetailsNative.ListCustomDraw draw, nint font, int sortedColumn, bool compare)
        {
            uint stage = draw.Draw.Stage;
            nint dc = draw.Draw.Dc;
            if (stage is 0x10001 or 0x30001) // CDDS_ITEMPREPAINT, with CDDS_SUBITEM
            {
                if (font != 0) DetailsNative.SelectObject(dc, font);
                if (draw.ItemType == 0)
                {
                    bool selected = (SendMessage(list, 0x102C, (nint)draw.Draw.Item, 2) & 2) != 0; // LVIS_SELECTED
                    int column = stage == 0x10001 ? 0 : draw.SubItem;
                    Color back = selected ? Theme.Selected : column == sortedColumn ? Theme.SortColumn : Theme.ListBack;
                    draw.Text = ColorTranslator.ToWin32(Theme.Text);
                    draw.TextBack = draw.Face = ColorTranslator.ToWin32(back);
                    if (selected)
                    {
                        // Keep native icons, overlays and text, but not the system's per-cell selection boxes.
                        draw.Draw.State &= ~(1u | 0x10u);
                        if (stage == 0x10001)
                        {
                            DetailsNative.GetClientRect(list, out var client);
                            var row = draw.Draw.Bounds;
                            if (compare)
                            {
                                var actual = new DetailsNative.Rect();
                                if (DetailsNative.SendMessage(list, 0x100E, (nint)draw.Draw.Item, ref actual) != 0) row = actual;
                            }
                            row.Left = 0;
                            row.Right = client.Right;
                            DetailsNative.FillColor(dc, row, Theme.Selected);
                        }
                    }
                    Marshal.StructureToPtr(draw, message.LParam, false);
                }
                message.Result |= stage == 0x10001 ? 0x32 : 0x2; // CDRF_NEWFONT, subitem and item-postpaint notifications
            }
            else if (stage == 0x10002)
            {
                int state = (int)SendMessage(list, 0x102C, (nint)draw.Draw.Item, 3);
                bool focus = (state & 1) != 0 && DetailsNative.GetFocus() == list && (SendMessage(list, 0x0129, 0, 0) & 1) == 0;
                bool marked = compare && (state & 2) != 0;
                if (!marked && !focus) return;
                DetailsNative.GetClientRect(list, out var bounds);
                bounds.Top = draw.Draw.Bounds.Top;
                bounds.Bottom = draw.Draw.Bounds.Bottom;
                if (marked)
                {
                    var stripe = new DetailsNative.Rect();
                    if (DetailsNative.SendMessage(list, 0x100E, (nint)draw.Draw.Item, ref stripe) != 0)
                    {
                        stripe.Left = 0;
                        stripe.Right = Math.Max(2, (int)DetailsNative.GetDpiForWindow(list) / 48);
                        DetailsNative.FillColor(dc, stripe, Theme.Accent);
                    }
                }
                if (!focus) return;
                int saved = DetailsNative.SaveDC(dc);
                DetailsNative.SetTextColor(dc, ColorTranslator.ToWin32(Theme.Text));
                DetailsNative.DrawFocusRect(dc, ref bounds);
                DetailsNative.RestoreDC(dc, saved);
            }
        }

        // A selected row and the focused row are painted across the whole client width, but the list only
        // repaints a changed row up to its last column. Without this the old row keeps its fill to the right
        // of the columns and the new row never gets it until something repaints the whole list.
        private static void InvalidateRowTail(nint list, nint data)
        {
            int header = Marshal.SizeOf<DetailsNative.NotifyHeader>(); // NMLISTVIEW follows its NMHDR
            int item = Marshal.ReadInt32(data, header);
            uint newState = (uint)Marshal.ReadInt32(data, header + 8), oldState = (uint)Marshal.ReadInt32(data, header + 12);
            uint changed = (uint)Marshal.ReadInt32(data, header + 16);
            if ((changed & 0x8) == 0 || ((newState ^ oldState) & 0x3) == 0) return; // LVIF_STATE; LVIS_SELECTED | LVIS_FOCUSED
            if (SendMessage(list, 0x108F, 0, 0) != 1) return; // only Details view paints past the columns
            DetailsNative.GetClientRect(list, out var client);
            if (item < 0)
            {
                DetailsNative.InvalidateRect(list, ref client, false);
                return;
            }
            var row = new DetailsNative.Rect(); // LVIR_BOUNDS
            if (DetailsNative.SendMessage(list, 0x100E, item, ref row) == 0 || row.Right >= client.Right) return;
            row.Left = Math.Max(0, row.Right);
            row.Right = client.Right;
            DetailsNative.InvalidateRect(list, ref row, false);
        }

    }

    private static readonly int ItemOffset = Marshal.OffsetOf<DetailsNative.CustomDraw>(nameof(DetailsNative.CustomDraw.Item)).ToInt32();

    internal static void DrawServerRow(ref Message message, nint list)
    {
        // Let WinForms draw normal rows. Only selection needs the shared full-width fill.
        int stage = Marshal.ReadInt32(message.LParam, Marshal.SizeOf<DetailsNative.NotifyHeader>());
        if (stage == 1) { message.Result |= 0x20; return; }
        if (stage is not (0x10001 or 0x30001 or 0x10002)) return;
        nint item = Marshal.ReadIntPtr(message.LParam, ItemOffset);
        if ((SendMessage(list, 0x102C, item, 2) & 2) == 0) return;
        var draw = Marshal.PtrToStructure<DetailsNative.ListCustomDraw>(message.LParam);
        DetailsWindow.DrawRow(ref message, list, draw, 0, -1, true);
    }

    internal static void DrawDetailsHeader(ref Message message, nint header, nint textFont)
    {
        var draw = Marshal.PtrToStructure<DetailsNative.CustomDraw>(message.LParam);
        if (draw.Stage == 1)
        {
            DetailsNative.GetClientRect(header, out var client);
            DetailsNative.FillColor(draw.Dc, client, Theme.ListBack);
            message.Result = 0x30; // CDRF_NOTIFYITEMDRAW | CDRF_NOTIFYPOSTPAINT
            return;
        }
        if (draw.Stage == 2) // CDDS_POSTPAINT: the native theme paints the trailing empty header too.
        {
            DetailsNative.GetClientRect(header, out var tail);
            int count = (int)SendMessage(header, 0x1200, 0, 0), right = 0;
            for (int i = 0; i < count; i++)
            {
                var itemRect = new DetailsNative.Rect();
                DetailsNative.SendMessage(header, 0x1207, i, ref itemRect); // HDM_GETITEMRECT
                right = Math.Max(right, itemRect.Right);
            }
            tail.Left = right;
            if (tail.Left < tail.Right) DetailsNative.FillColor(draw.Dc, tail, Theme.ListBack);
            return;
        }
        if (draw.Stage != 0x10001) return;
        int saved = DetailsNative.SaveDC(draw.Dc);
        nint buffer = Marshal.AllocHGlobal(1024);
        try
        {
            var item = new DetailsNative.HeaderItem { Mask = 0x2 | 0x4, Text = buffer, TextMax = 512 };
            if (DetailsNative.HeaderMessage(header, 0x120B, (nint)draw.Item, ref item) == 0) return; // HDM_GETITEMW
            var bounds = draw.Bounds;
            float dpi = DetailsNative.GetDpiForWindow(header) / 96f;
            DetailsNative.FillColor(draw.Dc, bounds, (draw.State & 0x40) != 0 ? Theme.Hover : Theme.ListBack);
            DetailsNative.Line(draw.Dc, Theme.Border,
                new Point(bounds.Right - 1, bounds.Top), new Point(bounds.Right - 1, bounds.Bottom - 1));
            var textBounds = bounds;
            int padding = (int)Math.Round(6 * dpi);
            textBounds.Left += padding;
            textBounds.Right -= padding;
            if ((item.Format & 0x40) != 0) // HDF_CHECKBOX (Explorer's select-all checkbox)
            {
                int size = (int)Math.Round(13 * dpi);
                var check = new Rectangle(textBounds.Left, bounds.Top + (bounds.Bottom - bounds.Top - size) / 2, size, size);
                DetailsNative.Line(draw.Dc, Theme.Muted, new Point(check.Left, check.Top),
                    new Point(check.Right, check.Top), new Point(check.Right, check.Bottom),
                    new Point(check.Left, check.Bottom), new Point(check.Left, check.Top));
                if ((item.Format & 0x80) != 0)
                {
                    DetailsNative.Line(draw.Dc, Theme.Text, new Point(check.Left + 3, check.Top + size / 2),
                        new Point(check.Left + size / 2, check.Bottom - 3), new Point(check.Right - 2, check.Top + 3));
                }
                textBounds.Left += size + padding;
            }
            if (textFont != 0) DetailsNative.SelectObject(draw.Dc, textFont);
            DetailsNative.SetTextColor(draw.Dc, ColorTranslator.ToWin32(Theme.Text));
            DetailsNative.SetBkMode(draw.Dc, 1); // TRANSPARENT
            uint flags = 0x4 | 0x20 | 0x8000 | 0x800; // DT_VCENTER | SINGLELINE | END_ELLIPSIS | NOPREFIX
            flags |= (item.Format & 3) switch { 1 => 2u, 2 => 1u, _ => 0u };
            DetailsNative.DrawTextW(draw.Dc, buffer, -1, ref textBounds, flags);
            if ((item.Format & 0x600) != 0)
            {
                int x = (bounds.Left + bounds.Right) / 2, y = bounds.Top + (int)Math.Round(3 * dpi);
                int radius = Math.Max(2, (int)Math.Round(3 * dpi));
                bool up = (item.Format & 0x400) != 0;
                DetailsNative.Line(draw.Dc, Theme.Muted, new Point(x - radius, y + (up ? radius : 0)),
                    new Point(x, y + (up ? 0 : radius)), new Point(x + radius, y + (up ? radius : 0)));
            }
            message.Result = 4; // CDRF_SKIPDEFAULT: Windows theme text/background do not follow our palette.
        }
        finally
        {
            Marshal.FreeHGlobal(buffer);
            DetailsNative.RestoreDC(draw.Dc, saved);
        }
    }

    private static class DetailsNative
    {
        [StructLayout(LayoutKind.Sequential)]
        internal struct ListColumn
        {
            internal uint Mask;
            internal int Format, Width;
            internal nint Text;
            internal int TextMax, SubItem, Image, Order, MinWidth, DefaultWidth, IdealWidth;
        }
        [DllImport("user32.dll", EntryPoint = "SendMessageW")]
        internal static extern nint SetColumn(nint list, int message, int index, ref ListColumn column);
        internal static void FillColor(nint dc, Rect rect, Color color)
        {
            int previous = SetDCBrushColor(dc, ColorTranslator.ToWin32(color));
            FillRect(dc, ref rect, GetStockObject(18)); // DC_BRUSH
            SetDCBrushColor(dc, previous);
        }

        internal static void Line(nint dc, Color color, params Point[] points)
        {
            nint previous = SelectObject(dc, GetStockObject(19)); // DC_PEN
            int oldColor = SetDCPenColor(dc, ColorTranslator.ToWin32(color));
            Polyline(dc, points, points.Length);
            SetDCPenColor(dc, oldColor);
            SelectObject(dc, previous);
        }

        [DllImport("gdi32.dll")] internal static extern int SaveDC(nint dc);
        [DllImport("gdi32.dll")] internal static extern bool RestoreDC(nint dc, int saved);
        [DllImport("gdi32.dll")] internal static extern int SetTextColor(nint dc, int color);
        [DllImport("gdi32.dll")] internal static extern int SetBkMode(nint dc, int mode);
        [DllImport("gdi32.dll")] private static extern int SetDCBrushColor(nint dc, int color);
        [DllImport("gdi32.dll")] private static extern int SetDCPenColor(nint dc, int color);
        [DllImport("gdi32.dll")] private static extern nint GetStockObject(int index);
        [DllImport("gdi32.dll")] private static extern bool Polyline(nint dc, Point[] points, int count);
        [DllImport("user32.dll")] private static extern int FillRect(nint dc, ref Rect rect, nint brush);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        internal static extern int DrawTextW(nint dc, nint text, int length, ref Rect rect, uint format);
        [StructLayout(LayoutKind.Sequential)] internal struct Rect { public int Left, Top, Right, Bottom; }
        [StructLayout(LayoutKind.Sequential)]
        internal struct NotifyHeader
        {
            public nint Window;
            public nuint Id;
            public int Code;
        }
        [StructLayout(LayoutKind.Sequential)]
        internal struct CustomDraw
        {
            public NotifyHeader Header;
            public uint Stage;
            public nint Dc;
            public Rect Bounds;
            public nuint Item;
            public uint State;
            public nint ItemData;
        }
        [StructLayout(LayoutKind.Sequential)]
        internal struct ListCustomDraw
        {
            public CustomDraw Draw;
            public int Text, TextBack, SubItem;
            public uint ItemType;
            public int Face, IconEffect, IconPhase, Part, State;
            public Rect TextBounds;
            public uint Align;
        }
        [StructLayout(LayoutKind.Sequential)]
        internal struct HeaderItem
        {
            public uint Mask;
            public int Width;
            public nint Text, Bitmap;
            public int TextMax, Format;
            public nint Data;
            public int Image, Order;
            public uint Type;
            public nint Filter;
            public uint State;
        }
        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        internal struct TextMetric
        {
            public int Height, Ascent, Descent, InternalLeading, ExternalLeading, AveCharWidth, MaxCharWidth, Weight, Overhang,
                DigitizedAspectX, DigitizedAspectY;
            public char FirstChar, LastChar, DefaultChar, BreakChar;
            public byte Italic, Underlined, StruckOut, PitchAndFamily, CharacterSet;
        }
        [DllImport("user32.dll")] internal static extern nint GetParent(nint window);
        [DllImport("user32.dll")] internal static extern bool IsWindowVisible(nint window);
        [DllImport("user32.dll")] internal static extern bool ShowWindow(nint window, int command);
        [DllImport("user32.dll")] internal static extern uint GetDpiForWindow(nint window);
        [DllImport("user32.dll")] internal static extern nint GetFocus();
        [DllImport("user32.dll")] internal static extern bool DrawFocusRect(nint dc, ref Rect rect);
        [DllImport("user32.dll")] internal static extern bool GetClientRect(nint window, out Rect rect);
        [DllImport("user32.dll", EntryPoint = "SendMessageW")]
        internal static extern nint HeaderMessage(nint window, int message, nint wParam, ref HeaderItem item);
        [DllImport("user32.dll")] internal static extern bool RedrawWindow(nint window, nint rect, nint region, uint flags);
        [DllImport("user32.dll")] internal static extern bool InvalidateRect(nint window, ref Rect rect, bool erase);
        [DllImport("user32.dll", EntryPoint = "SendMessageW")]
        internal static extern nint SendMessage(nint window, int message, nint wParam, ref Rect rect);
        [DllImport("user32.dll")] internal static extern nint GetDC(nint window);
        [DllImport("user32.dll")] internal static extern int ReleaseDC(nint window, nint dc);
        [DllImport("gdi32.dll")] internal static extern nint SelectObject(nint dc, nint gdiObject);
        [DllImport("gdi32.dll", CharSet = CharSet.Unicode)] internal static extern bool GetTextMetricsW(nint dc, out TextMetric metrics);
        [DllImport("uxtheme.dll", CharSet = CharSet.Unicode)]
        internal static extern int SetWindowTheme(nint window, string appName, string? idList);
    }
}

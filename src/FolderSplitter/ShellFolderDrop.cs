using System.Runtime.InteropServices;

namespace QuadExplorer;

// objidl.h: IUnknown followed by DragEnter, DragOver, DragLeave and Drop.
[ComImport, Guid("00000122-0000-0000-C000-000000000046"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
internal interface IOleDropTarget
{
    [PreserveSig] int DragEnter(nint data, uint keys, OlePoint point, ref uint effect);
    [PreserveSig] int DragOver(uint keys, OlePoint point, ref uint effect);
    [PreserveSig] int DragLeave();
    [PreserveSig] int Drop(nint data, uint keys, OlePoint point, ref uint effect);
}

[StructLayout(LayoutKind.Sequential)]
internal struct OlePoint(Point point)
{
    public int X = point.X, Y = point.Y;
}

// A folder's own Shell drop target, the one File Explorer's navigation pane uses for a folder: Windows chooses
// move or copy (same drive moves, another drive copies, Shift moves, Ctrl copies, a right-drag asks), shows its
// progress and conflict dialogs, records undo, and writes the drag's "Move to <folder>" description.
internal sealed class ShellFolderDrop : IDisposable
{
    private static readonly Guid IidShellFolder = new("000214E6-0000-0000-C000-000000000046");
    private IOleDropTarget? target;

    private ShellFolderDrop(IOleDropTarget target) => this.target = target;

    // owner parents the Shell's dialogs and right-drag menu. Null when the location takes no drops.
    internal static ShellFolderDrop? Create(string path, nint owner)
    {
        if (ShellNative.SHParseDisplayName(path, 0, out nint pidl, 0, out _) < 0 || pidl == 0) return null;
        nint folder = 0, pointer = 0;
        try
        {
            Guid folderId = IidShellFolder, dropId = typeof(IOleDropTarget).GUID;
            if (SHBindToParent(pidl, ref folderId, out folder, out nint child) < 0 || folder == 0) return null;
            // GetUIObjectOf is IShellFolder's eighth method after IUnknown (shobjidl_core.h).
            var getUiObject = Marshal.GetDelegateForFunctionPointer<GetUiObjectOf>(Marshal.ReadIntPtr(Marshal.ReadIntPtr(folder), 10 * IntPtr.Size));
            if (getUiObject(folder, owner, 1, [child], ref dropId, 0, out pointer) < 0 || pointer == 0) return null;
            return new ShellFolderDrop((IOleDropTarget)Marshal.GetObjectForIUnknown(pointer));
        }
        finally
        {
            if (pointer != 0) Marshal.Release(pointer);
            if (folder != 0) Marshal.Release(folder);
            ShellNative.ILFree(pidl);
        }
    }

    internal DragDropEffects Enter(nint data, DragEventArgs e)
    {
        if (target is null) return DragDropEffects.None;
        uint effect = Allowed(e);
        try { return Result(target.DragEnter(data, Keys(e), At(e), ref effect), effect); }
        catch (COMException) { return DragDropEffects.None; }
    }

    internal DragDropEffects Over(DragEventArgs e)
    {
        if (target is null) return DragDropEffects.None;
        uint effect = Allowed(e);
        try { return Result(target.DragOver(Keys(e), At(e), ref effect), effect); }
        catch (COMException) { return DragDropEffects.None; }
    }

    internal void Leave()
    {
        try { target?.DragLeave(); }
        catch (COMException) { }
    }

    // The target is finished after a drop; DragLeave must not follow it.
    internal DragDropEffects Drop(nint data, DragEventArgs e)
    {
        if (target is null) return DragDropEffects.None;
        uint effect = Allowed(e);
        try { return Result(target.Drop(data, Keys(e), At(e), ref effect), effect); }
        catch (COMException) { return DragDropEffects.None; }
        finally { Dispose(); }
    }

    private static uint Allowed(DragEventArgs e) => unchecked((uint)e.AllowedEffect);
    private static uint Keys(DragEventArgs e) => unchecked((uint)e.KeyState);
    private static OlePoint At(DragEventArgs e) => new(new Point(e.X, e.Y));
    private static DragDropEffects Result(int hr, uint effect) => hr < 0 ? DragDropEffects.None : (DragDropEffects)unchecked((int)effect);

    public void Dispose()
    {
        if (target is not null) Marshal.ReleaseComObject(target);
        target = null;
    }

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    private delegate int GetUiObjectOf(nint self, nint owner, uint count, [In, MarshalAs(UnmanagedType.LPArray, SizeParamIndex = 2)] nint[] children,
        ref Guid interfaceId, nint reserved, out nint result);

    [DllImport("shell32.dll")]
    private static extern int SHBindToParent(nint pidl, ref Guid interfaceId, out nint folder, out nint child);
}

// WinForms hands its drag handlers a managed copy of the dragged data, which hides interfaces of the original such as
// IDataObjectAsyncCapability (asynchronous extraction). This stands in front of WinForms' registration on one window,
// passes every call on unchanged and keeps the original object for the length of the drag, so a folder's drop target
// gets what File Explorer would give it. WinForms revokes it with its own when the handle goes.
internal sealed class NativeDropCapture : IOleDropTarget
{
    private readonly nint inner;
    private readonly DragEnterCall enter;
    private readonly DragOverCall over;
    private readonly DragLeaveCall leave;
    private readonly DragEnterCall drop;

    // The dragged IDataObject while a drag is over the window; 0 otherwise.
    internal nint Data { get; private set; }

    private NativeDropCapture(nint inner)
    {
        this.inner = inner;
        nint vtable = Marshal.ReadIntPtr(inner);
        enter = Marshal.GetDelegateForFunctionPointer<DragEnterCall>(Marshal.ReadIntPtr(vtable, 3 * IntPtr.Size));
        over = Marshal.GetDelegateForFunctionPointer<DragOverCall>(Marshal.ReadIntPtr(vtable, 4 * IntPtr.Size));
        leave = Marshal.GetDelegateForFunctionPointer<DragLeaveCall>(Marshal.ReadIntPtr(vtable, 5 * IntPtr.Size));
        drop = Marshal.GetDelegateForFunctionPointer<DragEnterCall>(Marshal.ReadIntPtr(vtable, 6 * IntPtr.Size));
    }

    ~NativeDropCapture() => Marshal.Release(inner);

    // Call after WinForms registered the window (it does so before raising HandleCreated).
    internal static NativeDropCapture? Attach(nint window)
    {
        // OLE keeps the registered target in this window property.
        nint registered = GetProp(window, "OleDropTargetInterface");
        if (registered == 0) return null;
        Marshal.AddRef(registered);
        var capture = new NativeDropCapture(registered);
        if (RevokeDragDrop(window) >= 0)
        {
            if (RegisterDragDrop(window, capture) >= 0) return capture;
            _ = RegisterDragDrop(window, registered);
        }
        GC.SuppressFinalize(capture);
        Marshal.Release(registered);
        return null;
    }

    public int DragEnter(nint data, uint keys, OlePoint point, ref uint effect)
    {
        Hold(data);
        return enter(inner, data, keys, point, ref effect);
    }

    public int DragOver(uint keys, OlePoint point, ref uint effect) => over(inner, keys, point, ref effect);

    public int DragLeave()
    {
        try { return leave(inner); }
        finally { Hold(0); }
    }

    public int Drop(nint data, uint keys, OlePoint point, ref uint effect)
    {
        Hold(data);
        try { return drop(inner, data, keys, point, ref effect); }
        finally { Hold(0); }
    }

    private void Hold(nint data)
    {
        if (data == Data) return;
        if (data != 0) Marshal.AddRef(data);
        if (Data != 0) Marshal.Release(Data);
        Data = data;
    }

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    private delegate int DragEnterCall(nint self, nint data, uint keys, OlePoint point, ref uint effect);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    private delegate int DragOverCall(nint self, uint keys, OlePoint point, ref uint effect);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    private delegate int DragLeaveCall(nint self);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern nint GetProp(nint window, string name);
    [DllImport("ole32.dll")]
    private static extern int RevokeDragDrop(nint window);
    [DllImport("ole32.dll")]
    private static extern int RegisterDragDrop(nint window, IOleDropTarget target);
    [DllImport("ole32.dll")]
    private static extern int RegisterDragDrop(nint window, nint target);
}

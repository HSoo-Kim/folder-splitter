using System.Runtime.InteropServices;

namespace QuadExplorer;

// Copies or moves items with Windows' own IFileOperation, so progress, conflicts, undo and
// recycle-bin rules match File Explorer. It runs on its own STA thread to keep the window responsive.
internal static class FileOperations
{
    private const uint AllowUndo = 0x40, NoConfirmMakeDirectory = 0x200, AddUndoRecord = 0x20000000;
    // The Windows copy engine can report its own cancellation codes instead of ERROR_CANCELLED.
    private const int Cancelled = unchecked((int)0x800704C7), UserCancelled = unchecked((int)0x80270000),
        CopyCancelled = unchecked((int)0x80270001);

    // Exit and restart must wait until every native operation and its completion callback have returned.
    private static int activeOperations;
    internal static bool InProgress => Volatile.Read(ref activeOperations) != 0;

    internal static bool RunTransfer(Func<bool> run)
    {
        Interlocked.Increment(ref activeOperations);
        try { return run(); }
        finally { Interlocked.Decrement(ref activeOperations); }
    }

    internal static async Task RunServerChangeAsync(Func<Task> run)
    {
        Interlocked.Increment(ref activeOperations);
        try { await run(); }
        finally { Interlocked.Decrement(ref activeOperations); }
    }

    private static IFileOperation CreateOperation()
    {
        var type = Type.GetTypeFromCLSID(new Guid("3ad05575-8857-4850-9277-11b85bdb8e09"), throwOnError: true)!;
        return (IFileOperation)Activator.CreateInstance(type)!;
    }

    // The window may close between the worker checking its lifetime and posting the result.
    internal static void PostCompletion(Control owner, Action callback)
    {
        if (owner.IsDisposed || owner.Disposing || !owner.IsHandleCreated) return;
        try
        {
            owner.BeginInvoke(() =>
            {
                if (!owner.IsDisposed && !owner.Disposing && owner.IsHandleCreated) callback();
            });
        }
        catch (InvalidOperationException) when (owner.IsDisposed || owner.Disposing || !owner.IsHandleCreated) { }
    }

    internal static void Start(IReadOnlyList<string> sources, string destination, bool move, nint owner,
        Action<bool, string?> completed) =>
        StartOperation("File operation", () => Run(sources, destination, move, owner),
            (done, error) => completed(done, error?.Message));

    internal static void StartExtract(string archive, string destination, nint owner, Action<bool, Exception?> completed) =>
        StartOperation("Extract all", () => RunExtract(archive, destination, owner), completed);

    private static void StartOperation(string name, Func<bool> run, Action<bool, Exception?> completed)
    {
        var thread = new Thread(() =>
        {
            try
            {
                bool done = false;
                Exception? error = null;
                try { done = run(); }
                catch (COMException exception) when (exception.HResult is Cancelled or UserCancelled or CopyCancelled) { }
                catch (Exception exception) when (exception is COMException or IOException or InvalidCastException
                    or ArgumentException or UnauthorizedAccessException or InvalidDataException or NotSupportedException
                    or System.Security.SecurityException) { error = exception; }
                completed(done, error);
            }
            finally { Interlocked.Decrement(ref activeOperations); }
        }) { IsBackground = true, Name = name };
        thread.SetApartmentState(ApartmentState.STA);
        Interlocked.Increment(ref activeOperations);
        try { thread.Start(); }
        catch { Interlocked.Decrement(ref activeOperations); throw; }
    }

    private static bool Run(IReadOnlyList<string> sources, string destination, bool move, nint owner)
    {
        var operation = CreateOperation();
        var items = new List<IShellItem>();
        try
        {
            operation.SetOwnerWindow(owner);
            operation.SetOperationFlags(AllowUndo | NoConfirmMakeDirectory | AddUndoRecord);
            var target = ShellItem(destination);
            items.Add(target);
            foreach (string source in sources)
            {
                var item = ShellItem(source);
                items.Add(item);
                if (move) operation.MoveItem(item, target, null, 0);
                else operation.CopyItem(item, target, null, 0);
            }
            operation.PerformOperations();
            return !operation.GetAnyOperationsAborted();
        }
        finally
        {
            foreach (var item in items) Marshal.FinalReleaseComObject(item);
            Marshal.FinalReleaseComObject(operation);
        }
    }

    // Copy the archive's contents, including nested folders, through the same Windows copy
    // engine as Explorer. Never invoke the default Open verb or silently replace existing files.
    private static bool RunExtract(string archive, string destination, nint owner)
    {
        if (!File.Exists(archive)) throw new FileNotFoundException(null, archive);
        var source = ShellItem(archive);
        IEnumShellItems? contents = null;
        IShellItem? target = null;
        IFileOperation? operation = null;
        try
        {
            Guid enumItems = new("94f60519-2850-4924-aa5a-d15e84868039"); // BHID_EnumItems
            Guid itemsId = typeof(IEnumShellItems).GUID;
            source.BindToHandler(0, ref enumItems, ref itemsId, out contents);
            // Opening a corrupt archive can succeed. Verify it yields an item before creating anything.
            int result = contents.Next(1, out var first, out uint fetched);
            if (first is not null) Marshal.ReleaseComObject(first);
            if (result != 0 || fetched == 0) throw new InvalidDataException();
            contents.Reset();

            Directory.CreateDirectory(destination);
            target = ShellItem(destination);
            operation = CreateOperation();
            operation.SetOwnerWindow(owner);
            operation.SetOperationFlags(AllowUndo | NoConfirmMakeDirectory | AddUndoRecord);
            operation.CopyItems(contents, target);
            operation.PerformOperations();
            return !operation.GetAnyOperationsAborted();
        }
        finally
        {
            if (operation is not null) Marshal.FinalReleaseComObject(operation);
            if (target is not null) Marshal.ReleaseComObject(target);
            if (contents is not null) Marshal.ReleaseComObject(contents);
            Marshal.ReleaseComObject(source);
        }
    }

    // Renames several items in one operation, so one Undo in File Explorer restores them all.
    internal static void StartRename(IReadOnlyList<(string Path, string Name)> renames, nint owner, Action<bool, string?> completed) =>
        StartOperation("Rename operation", () => RunRename(renames, owner), (done, error) => completed(done, error?.Message));

    private static bool RunRename(IReadOnlyList<(string Path, string Name)> renames, nint owner)
    {
        var operation = CreateOperation();
        var items = new List<IShellItem>();
        try
        {
            operation.SetOwnerWindow(owner);
            operation.SetOperationFlags(AllowUndo | AddUndoRecord);
            foreach (var (path, name) in renames)
            {
                var item = ShellItem(path);
                items.Add(item);
                operation.RenameItem(item, name, 0);
            }
            operation.PerformOperations();
            return !operation.GetAnyOperationsAborted();
        }
        finally
        {
            foreach (var item in items) Marshal.FinalReleaseComObject(item);
            Marshal.FinalReleaseComObject(operation);
        }
    }

    private static IShellItem ShellItem(string path)
    {
        Guid shellItem = typeof(IShellItem).GUID;
        Marshal.ThrowExceptionForHR(SHCreateItemFromParsingName(path, 0, ref shellItem, out IShellItem item));
        return item;
    }

    [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
    private static extern int SHCreateItemFromParsingName(string path, nint bindContext, ref Guid interfaceId,
        out IShellItem item);

    [ComImport, Guid("43826d1e-e718-42ee-bc55-a1e261c37bfe"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IShellItem
    {
        void BindToHandler(nint context, ref Guid handler, ref Guid id, out IEnumShellItems items);
    }

    [ComImport, Guid("70629033-e363-4a28-a567-0db78006e6d7"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IEnumShellItems
    {
        [PreserveSig] int Next(uint count, out IShellItem? item, out uint fetched);
        void Skip(uint count);
        void Reset();
    }

    [ComImport, Guid("947aab5f-0a5c-4c13-b4d6-4bf7836fc9f8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IFileOperation
    {
        void Advise(nint sink, out uint cookie);
        void Unadvise(uint cookie);
        void SetOperationFlags(uint flags);
        void SetProgressMessage([MarshalAs(UnmanagedType.LPWStr)] string message);
        void SetProgressDialog(nint dialog);
        void SetProperties(nint properties);
        void SetOwnerWindow(nint owner);
        void ApplyPropertiesToItem(nint item);
        void ApplyPropertiesToItems(nint items);
        void RenameItem(IShellItem item, [MarshalAs(UnmanagedType.LPWStr)] string name, nint sink);
        void RenameItems(nint items, [MarshalAs(UnmanagedType.LPWStr)] string name);
        void MoveItem(IShellItem item, IShellItem destination,
            [MarshalAs(UnmanagedType.LPWStr)] string? name, nint sink);
        void MoveItems(nint items, IShellItem destination);
        void CopyItem(IShellItem item, IShellItem destination,
            [MarshalAs(UnmanagedType.LPWStr)] string? name, nint sink);
        void CopyItems(IEnumShellItems items, IShellItem destination);
        void DeleteItem(nint item, nint sink);
        void DeleteItems(nint items);
        void NewItem(nint folder, uint attributes, [MarshalAs(UnmanagedType.LPWStr)] string name,
            [MarshalAs(UnmanagedType.LPWStr)] string? template, nint sink);
        void PerformOperations();
        [return: MarshalAs(UnmanagedType.Bool)] bool GetAnyOperationsAborted();
    }
}

using System.IO.Enumeration;
using System.Runtime.InteropServices;

namespace QuadExplorer;

public sealed partial class ShellViewHost
{
    // Capture the location on the view's STA. Neither inventory path changes the view or uses its filtered rows.
    internal async Task<ExtensionInventory> GetExtensionInventoryAsync(CancellationToken token)
    {
        token.ThrowIfCancellationRequested();
        if (!navigationReady) return new ExtensionInventory();

        if (showingRecent)
        {
            string recent = ShellNative.Recent;
            return await Task.Run(() => RecentItems.GetExtensionInventory(recent, token), token)
                .WaitAsync(token).ConfigureAwait(false);
        }

        string location = LocationPath;
        var visibility = ShellNative.FileVisibility();
        if (Path.IsPathFullyQualified(location))
        {
            var inventory = await Task.Run(() => Directory.Exists(location)
                    ? ReadFileExtensions(location, visibility, token) : null, token)
                .WaitAsync(token).ConfigureAwait(false);
            if (inventory is not null) return inventory;
        }

        // ZIP and other namespace folders have their own enumerators; create them on a separate STA.
        token.ThrowIfCancellationRequested();
        var completion = new TaskCompletionSource<ExtensionInventory>(TaskCreationOptions.RunContinuationsAsynchronously);
        var worker = new Thread(() =>
        {
            try { completion.SetResult(ReadShellExtensions(location, visibility, token)); }
            catch (OperationCanceledException) when (token.IsCancellationRequested) { completion.SetCanceled(token); }
            catch (Exception error) { completion.SetException(error); }
        }) { IsBackground = true };
        worker.SetApartmentState(ApartmentState.STA);
        worker.Start();
        // Ignore a superseded result immediately even if a filesystem or Shell call is still waiting on I/O.
        return await completion.Task.WaitAsync(token).ConfigureAwait(false);
    }

    private static ExtensionInventory ReadFileExtensions(string location, (bool ShowHidden, bool ShowSuperHidden) visibility,
        CancellationToken token)
    {
        token.ThrowIfCancellationRequested();
        var files = new FileSystemEnumerable<string>(location,
            static (ref FileSystemEntry entry) => entry.FileName.ToString(),
            new EnumerationOptions { AttributesToSkip = 0, IgnoreInaccessible = false })
        {
            ShouldIncludePredicate = (ref FileSystemEntry entry) =>
            {
                token.ThrowIfCancellationRequested();
                if (entry.IsDirectory) return false;
                var attributes = entry.Attributes;
                if ((attributes & FileAttributes.Hidden) == 0) return true;
                return (attributes & FileAttributes.System) == 0 ? visibility.ShowHidden : visibility.ShowSuperHidden;
            }
        };
        var inventory = new ExtensionInventory();
        foreach (string name in files) inventory.Add(name);
        return inventory;
    }

    private static ExtensionInventory ReadShellExtensions(string location, (bool ShowHidden, bool ShowSuperHidden) visibility,
        CancellationToken token)
    {
        token.ThrowIfCancellationRequested();
        Marshal.ThrowExceptionForHR(ShellNative.SHParseDisplayName(location, 0, out nint pidl, 0, out _));
        try
        {
            token.ThrowIfCancellationRequested();
            Guid iid = typeof(IShellFolder).GUID;
            IShellFolder folder;
            int result = Marshal.ReadInt16(pidl) == 0
                ? ShellNative.SHGetDesktopFolder(out folder)
                : ShellNative.SHBindToObject(0, pidl, 0, ref iid, out folder);
            Marshal.ThrowExceptionForHR(result);
            try { return EnumerateShellExtensions(folder, pidl, visibility, token); }
            finally { Marshal.ReleaseComObject(folder); }
        }
        finally { Marshal.FreeCoTaskMem(pidl); }
    }

    private static ExtensionInventory EnumerateShellExtensions(IShellFolder folder, nint pidl,
        (bool ShowHidden, bool ShowSuperHidden) visibility, CancellationToken token)
    {
        token.ThrowIfCancellationRequested();
        // Include browsable files (for example ZIP archives), which Shell may classify as folders.
        uint flags = 0x60; // SHCONTF_FOLDERS | SHCONTF_NONFOLDERS
        if (visibility.ShowHidden) flags |= 0x80; // SHCONTF_INCLUDEHIDDEN
        if (visibility.ShowSuperHidden) flags |= 0x10000; // SHCONTF_INCLUDESUPERHIDDEN
        Marshal.ThrowExceptionForHR(folder.EnumObjects(0, flags, out var items));
        var inventory = new ExtensionInventory();
        if (items is null) return inventory;

        try
        {
            while (true)
            {
                token.ThrowIfCancellationRequested();
                Marshal.ThrowExceptionForHR(items.Next(1, out nint item, out uint fetched));
                if (fetched == 0) return inventory;
                try
                {
                    if (!ShellNative.IsFile(folder, item)) continue;
                    nint full = ShellNative.ILCombine(pidl, item);
                    if (full == 0) continue;
                    try
                    {
                        if (ShellNative.FileName(full) is { } name) inventory.Add(name);
                    }
                    finally { ShellNative.ILFree(full); }
                }
                finally { Marshal.FreeCoTaskMem(item); }
            }
        }
        finally { Marshal.ReleaseComObject(items); }
    }
}

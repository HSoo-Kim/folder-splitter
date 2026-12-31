using System.Runtime.InteropServices;

namespace QuadExplorer;

// Name fragments still search the displayed label; extension terms use the Shell's underlying item name.
[ComVisible(true), ClassInterface(ClassInterfaceType.None)]
public sealed class NameFilter : IFolderFilter
{
    private readonly FolderFilter filter;

    internal NameFilter(FolderFilter filter) => this.filter = filter;

    public int ShouldShow(object folder, nint folderIdList, nint itemIdList)
    {
        nint full = 0;
        try
        {
            if (filter.NameText.Length != 0)
            {
                full = ShellNative.ILCombine(folderIdList, itemIdList);
                if (full == 0 || ShellNative.Name(full, 0) is not { } display || !filter.MatchesName(display)) return 1;
            }
            if (!filter.HasExtensions) return 0;

            string? name = null;
            if (folder is IShellFolder shellFolder && ShellNative.IsFile(shellFolder, itemIdList))
            {
                if (full == 0) full = ShellNative.ILCombine(folderIdList, itemIdList);
                if (full != 0) name = ShellNative.FileName(full);
            }
            return filter.MatchesExtension(name ?? "", isDirectory: name is null) ? 0 : 1; // S_OK shows, S_FALSE hides
        }
        finally { if (full != 0) ShellNative.ILFree(full); }
    }

    public int GetEnumFlags(object folder, nint folderIdList, ref nint window, ref uint flags) => 0;
}

using Microsoft.Win32;

namespace QuadExplorer;

internal static class ArchiveFile
{
    // Ask the Shell which formats it handles, independently of the user's default Open app.
    // Only run this on the selection worker, and only for plausible archive names.
    private static bool Supported(string path)
    {
        string extension = Path.GetExtension(path).ToLowerInvariant();
        if (extension == ".zip") return true;
        if (extension is not (".7z" or ".rar" or ".tar" or ".gz" or ".tgz" or ".bz2" or ".tbz2"
            or ".xz" or ".txz" or ".zst" or ".tzst" or ".cpio" or ".xar")) return false;
        try
        {
            using var handler = Registry.ClassesRoot.OpenSubKey($@"SystemFileAssociations\{extension}\CLSID");
            using var archive = Registry.ClassesRoot.OpenSubKey(@"ArchiveFolder\CLSID");
            return handler?.GetValue(null) is string id && id.Equals(archive?.GetValue(null) as string, StringComparison.OrdinalIgnoreCase);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or System.Security.SecurityException)
        {
            return false;
        }
    }

    // A Shell archive looks like a folder, but only its outermost file exists on disk.
    // Conversely, a real directory called "photos.zip" is never an archive.
    internal static string? Find(string location, string? selected)
    {
        if (selected is not null && Supported(selected) && File.Exists(selected)) return selected;
        if (!Path.IsPathFullyQualified(location) || !location.Contains('.')) return null;
        for (string? path = location; path is not null; path = Path.GetDirectoryName(path))
            if (Supported(path) && File.Exists(path)) return path;
        return null;
    }

    internal static string DefaultDestination(string archive)
    {
        string name = Path.GetFileNameWithoutExtension(archive);
        if (name.EndsWith(".tar", StringComparison.OrdinalIgnoreCase)
            && Path.GetExtension(archive).ToLowerInvariant() is ".gz" or ".bz2" or ".xz" or ".zst")
            name = Path.GetFileNameWithoutExtension(name);
        name = name.TrimEnd(' ', '.');
        if (name.Length == 0) name = Path.GetFileName(archive) + " (1)";
        return Path.Combine(Path.GetDirectoryName(archive)!, name);
    }
}

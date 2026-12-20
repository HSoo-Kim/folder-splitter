using System.Buffers;
using System.Diagnostics;
using System.Security.Cryptography;
using FilePath = System.IO.Path;

namespace QuadExplorer;

// Only the working file survives a disconnect. The immutable upload snapshot is
// held open privately and automatically deleted even if the process exits.
internal sealed class SftpWorkingCopy
{
    private const int Block = 65536;
    private const int MaxBuffer = 256 * 1024;
    private static readonly TimeSpan SettleInterval = TimeSpan.FromMilliseconds(260);
    internal string Path { get; }
    internal string Folder => FilePath.GetDirectoryName(Path)!;
    internal SftpEditVersion Initial { get; private set; }
    private SftpWorkingCopy(string path) => Path = path;

    internal static string LocalName(string name)
    {
        try { SftpTransfer.ValidateWindowsName(name, null); return name; }
        catch (IOException) { return "document.txt"; }
    }

    internal static async Task<SftpWorkingCopy> DownloadAsync(SftpSite site, string remote, CancellationToken token,
        IProgress<int>? progress = null)
    {
        string name = SftpPath.Leaf(remote);
        if (SftpEditApp.Classify(name) == SftpAppKind.None) throw new InvalidOperationException();
        var root = FilePath.Join(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "FolderSplitter", "ServerEdits");
        var folder = Directory.CreateDirectory(FilePath.Join(root, Guid.NewGuid().ToString("N")));
        var copy = new SftpWorkingCopy(FilePath.Join(folder.FullName, name));
        try
        {
            await using (var file = new FileStream(copy.Path, FileMode.CreateNew, FileAccess.Write, FileShare.None, Block, FileOptions.SequentialScan))
                copy.Initial = await SftpEditStore.DownloadAsync(site, remote, file, token, progress).ConfigureAwait(false);
            await File.WriteAllTextAsync(copy.Path + ":Zone.Identifier", "[ZoneTransfer]\r\nZoneId=3\r\n", token).ConfigureAwait(false);
            return copy;
        }
        catch { copy.Remove(); throw; }
    }

    // Office may keep a shared writer open until the user closes the document.
    private FileStream OpenRead(bool exclusive = false)
    {
        if ((File.GetAttributes(Folder) & FileAttributes.ReparsePoint) != 0 ||
            (File.GetAttributes(Path) & FileAttributes.ReparsePoint) != 0) throw new IOException();
        var share = exclusive ? FileShare.None : FileShare.ReadWrite | FileShare.Delete;
        return new FileStream(Path, FileMode.Open, FileAccess.Read, share, Block, FileOptions.SequentialScan);
    }

    private FileStream CreateSnapshot() => new(FilePath.Join(Folder, FilePath.GetRandomFileName()), FileMode.CreateNew,
        FileAccess.ReadWrite, FileShare.None, Block, FileOptions.DeleteOnClose | FileOptions.SequentialScan);

    // Run hashing and local I/O off the UI thread, including the final close check.
    internal Task<SftpEditVersion> VersionAsync(CancellationToken token, bool exclusive = false) => Task.Run(() =>
    {
        using var input = OpenRead(exclusive);
        return Measure(input, null, token);
    }, token);

    internal Task<(SftpEditVersion Version, FileStream? Snapshot)> PrepareAsync(SftpEditVersion baseline, CancellationToken token) =>
        Task.Run(() => PrepareCoreAsync(baseline, token), token);

    private async Task<(SftpEditVersion Version, FileStream? Snapshot)> PrepareCoreAsync(SftpEditVersion baseline, CancellationToken token)
    {
        FileStream? snapshot = null;
        try
        {
            long started;
            SftpEditVersion version;
            using (var input = OpenRead())
            {
                started = Stopwatch.GetTimestamp();
                snapshot = CreateSnapshot();
                version = Measure(input, snapshot, token);
            }
            if (version == baseline) return (baseline, null);
            // Overlap the settle interval with capture. Reopen by name so an
            // editor's atomic replace cannot leave us checking an old handle.
            var remaining = SettleInterval - Stopwatch.GetElapsedTime(started);
            if (remaining > TimeSpan.Zero) await Task.Delay(remaining, token).ConfigureAwait(false);
            token.ThrowIfCancellationRequested();
            using (var current = OpenRead())
                VerifyUnchanged(current, snapshot, version.Length, token);
            token.ThrowIfCancellationRequested();
            snapshot.Position = 0;
            FileStream result = snapshot;
            snapshot = null;
            return (version, result);
        }
        finally { snapshot?.Dispose(); }
    }

    private static SftpEditVersion Measure(FileStream input, FileStream? output, CancellationToken token)
    {
        long length = input.Length;
        using var hash = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
        byte[] buffer = ArrayPool<byte>.Shared.Rent((int)Math.Min(MaxBuffer, length));
        try
        {
            for (long remaining = length; remaining > 0; )
            {
                token.ThrowIfCancellationRequested();
                var block = buffer.AsSpan(0, (int)Math.Min(buffer.Length, remaining));
                input.ReadExactly(block);
                hash.AppendData(block);
                output?.Write(block);
                remaining -= block.Length;
            }
            if (input.Length != length) throw new EndOfStreamException();
            return new(length, Convert.ToHexString(hash.GetHashAndReset()));
        }
        finally { ArrayPool<byte>.Shared.Return(buffer, clearArray: true); }
    }

    // Compare directly against the private copy instead of hashing the file twice.
    private static void VerifyUnchanged(FileStream current, FileStream snapshot, long length, CancellationToken token)
    {
        if (current.Length != length || snapshot.Length != length) throw new EndOfStreamException();
        snapshot.Position = 0;
        int size = (int)Math.Min(MaxBuffer, length);
        byte[] buffer = ArrayPool<byte>.Shared.Rent(2 * size);
        try
        {
            for (long remaining = length; remaining > 0; )
            {
                token.ThrowIfCancellationRequested();
                var live = buffer.AsSpan(0, (int)Math.Min(size, remaining));
                var captured = buffer.AsSpan(size, live.Length);
                current.ReadExactly(live);
                snapshot.ReadExactly(captured);
                if (!live.SequenceEqual(captured)) throw new EndOfStreamException();
                remaining -= live.Length;
            }
            if (current.Length != length) throw new EndOfStreamException();
        }
        finally { ArrayPool<byte>.Shared.Return(buffer, clearArray: true); }
    }

    internal bool Remove()
    {
        try
        {
            if ((File.GetAttributes(Folder) & FileAttributes.ReparsePoint) != 0) return false;
            File.Delete(Path);
            if (!Directory.EnumerateFileSystemEntries(Folder).Any()) Directory.Delete(Folder);
            return true;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { return false; }
    }
}

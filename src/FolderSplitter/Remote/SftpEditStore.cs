using System.Security.Cryptography;
using Renci.SshNet;
using Renci.SshNet.Common;
using Renci.SshNet.Sftp;

namespace QuadExplorer;

internal sealed class SftpEditConflictException(string message, Exception? inner = null) : IOException(message, inner);
internal sealed class SftpPublishUnconfirmedException(Exception cause) : IOException("The server did not confirm the save.", cause);

internal readonly record struct SftpEditVersion(long Length, string Sha256);

// Streaming binary-transparent read and conflict-checked atomic POSIX write-back for remote editing.
internal static class SftpEditStore
{
    private const int ChunkSize = 65536;

    internal static async Task<SftpEditVersion> DownloadAsync(SftpSite site, string path, Stream destination,
        CancellationToken token, IProgress<int>? progress = null)
    {
        int reported = -1;
        void Report(long done, long total)
        {
            if (progress == null) return;
            int percent = ComputePercent(done, total);
            if (percent != reported) progress.Report(reported = percent);
        }
        var result = await ReadRemoteAsync(site, path, _ => destination, null, token, Report).ConfigureAwait(false);
        return result.Version;
    }

    // Only the built-in text editor needs the entire file in memory. Check the
    // size returned by the server, not just the potentially stale listing entry.
    internal static async Task<byte[]> ReadAsync(SftpSite site, string path, CancellationToken token)
    {
        MemoryStream? target = null;
        try
        {
            await ReadRemoteAsync(site, path, size => target = new MemoryStream(new byte[(int)size], 0, (int)size,
                writable: true, publiclyVisible: true), SftpEditText.MaxBytes, token, null).ConfigureAwait(false);
            return target!.GetBuffer();
        }
        finally { target?.Dispose(); }
    }

    internal static async Task SaveAsync(SftpSite site, string path, byte[] original, byte[] updated, CancellationToken token)
    {
        token.ThrowIfCancellationRequested();
        static SftpEditVersion Version(byte[] data) => new(data.LongLength, Convert.ToHexString(SHA256.HashData(data)));
        using var source = new MemoryStream(updated, writable: false);
        await SaveAsync(site, path, Version(original), source, Version(updated), token).ConfigureAwait(false);
    }

    internal static async Task SaveAsync(SftpSite site, string path, SftpEditVersion original, Stream source,
        SftpEditVersion updated, CancellationToken token, IProgress<(bool Verifying, int Percent)>? progress = null)
    {
        ValidatePath(path);
        if (source.Position != 0 || source.Length != updated.Length) throw new IOException("The local snapshot changed.");
        using var linked = CancellationTokenSource.CreateLinkedTokenSource(token, site.Lifetime);
        CancellationToken ct = linked.Token;
        ct.ThrowIfCancellationRequested();

        bool lastVerifying = false;
        int lastPercent = -1;
        void Report(bool verifying, int percent)
        {
            if (progress is null) return;
            percent = Math.Clamp(percent, 0, 100);
            if (verifying == lastVerifying && percent <= lastPercent) return;
            lastVerifying = verifying;
            lastPercent = percent;
            progress.Report((verifying, percent));
        }

        string tempPath = SftpPath.Join(SftpPath.Parent(path), SftpTransfer.MakeTempName());
        bool ownsTemp = false;
        try
        {
            Int128 total = (Int128)updated.Length + original.Length;
            var staged = await site.UseAsync<SftpTransfer.RemoteMeta?>(c =>
            {
                EnsureConnected(site, c, ct);
                if (InspectRegularFile(c, site.Root, path, conflictOnMissing: true).Size != original.Length)
                    throw new SftpEditConflictException("The remote file has changed.");

                void Prepare()
                {
                    ownsTemp = true;
                    try { SftpTransfer.MatchFilePermissions(c, path, tempPath); }
                    catch (SftpPathNotFoundException ex) { throw new SftpEditConflictException("The remote file no longer exists.", ex); }
                }
                // UploadFile pipelines outstanding WRITE requests. Never reopen or
                // truncate a pathname: the native uploader must create it exclusively.
                using var input = new UploadSource(source, Prepare, count =>
                {
                    if (progress != null && count < updated.Length) Report(false, ComputePercent(count, updated.Length));
                }, ct);
                Report(false, 0);
                c.UploadFile(input, tempPath, canOverride: false);
                if (!ownsTemp) Prepare(); // A zero-length upload need not read the source.
                EnsureConnected(site, c, ct);
                Report(false, 100);
                Report(true, 0);

                // Verify the unique staged name first. A different SSH filesystem
                // namespace must not be used to look up the original on its own.
                var meta = InspectRegularFile(c, site.Root, tempPath);
                if (meta.Size != updated.Length) throw new IOException("The staged temporary file has the wrong size.");
                string? digest = site.TryServerHash(tempPath, ct);
                if (digest == null) return null;
                if (digest != updated.Sha256) throw new IOException("The staged temporary file did not match the saved content.");
                Report(true, ComputePercent(updated.Length, total));
                return meta;
            }, ct).ConfigureAwait(false);

            byte[]? buffer = null;
            if (staged == null)
            {
                buffer = new byte[(int)Math.Clamp(Math.Max(original.Length, updated.Length), 1, ChunkSize)];
                var read = await ReadRemoteAsync(site, tempPath, null, updated.Length, ct,
                    (done, _) => Report(true, ComputePercent(done, total)), buffer).ConfigureAwait(false);
                if (read.Version != updated) throw new IOException("The staged temporary file did not match the saved content.");
                staged = read.Metadata;
            }

            // Verify and rename in one site turn, preventing intra-process lost updates.
            await site.UseAsync(c =>
            {
                EnsureConnected(site, c, ct);
                VerifyOriginalRemote(site, c, path, original, buffer,
                    done => Report(true, ComputePercent((Int128)updated.Length + done, total)), ct);
                if (InspectRegularFile(c, site.Root, tempPath) != staged)
                    throw new IOException("The staged temporary file changed before publish.");
                EnsureConnected(site, c, ct);
                try { c.RenameFile(tempPath, path, isPosix: true); } // Never fall back to delete + rename.
                catch (Exception error) when (error is SshConnectionException or SshOperationTimeoutException
                    or System.Net.Sockets.SocketException or IOException or ObjectDisposedException or TimeoutException
                    or OperationCanceledException || error is SshException && !c.IsConnected)
                {
                    // The server may have committed the rename before the connection dropped.
                    throw new SftpPublishUnconfirmedException(error);
                }
                ownsTemp = false;
                return 0;
            }, ct).ConfigureAwait(false);
            Report(true, 100);
        }
        finally
        {
            if (ownsTemp) await SftpTransfer.CleanupRemoteTempFileAsync(site, tempPath).ConfigureAwait(false);
        }
    }

    private static async Task<(SftpEditVersion Version, SftpTransfer.RemoteMeta Metadata)> ReadRemoteAsync(
        SftpSite site, string path, Func<long, Stream>? getDestination, long? maxBytes, CancellationToken token,
        Action<long, long>? progress, byte[]? buffer = null)
    {
        ValidatePath(path);
        using var linked = CancellationTokenSource.CreateLinkedTokenSource(token, site.Lifetime);
        CancellationToken ct = linked.Token;
        SftpFileStream? stream = null;
        try
        {
            SftpTransfer.RemoteMeta before;
            (stream, before) = await site.UseAsync(c =>
            {
                EnsureConnected(site, c, ct);
                var meta = InspectRegularFile(c, site.Root, path);
                if (meta.Size < 0) throw new IOException("The remote file reported an invalid size.");
                if (maxBytes is long limit && meta.Size > limit)
                    throw new IOException($"File exceeds the {limit}-byte edit limit.");
                return (c.Open(path, FileMode.Open, FileAccess.Read), meta);
            }, ct).ConfigureAwait(false);

            long expected = before.Size;
            var destination = getDestination?.Invoke(expected);
            buffer ??= new byte[(int)Math.Min(ChunkSize, expected)];
            using var hash = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);

            progress?.Invoke(0, expected);
            long offset = 0;
            SftpFileStream reader = stream;
            while (offset < expected)
            {
                // Hash several read-ahead packets in one worker turn. Keep the
                // buffer bounded and yield the session regularly for browsing.
                long end = offset + Math.Min(1024 * 1024, expected - offset);
                await site.UseAsync(c =>
                {
                    while (offset < end)
                    {
                        EnsureConnected(site, c, ct);
                        int count = (int)Math.Min(buffer.Length, end - offset);
                        int read = reader.Read(buffer, 0, count);
                        if (read == 0) throw new IOException("The remote file changed while it was being read.");
                        destination?.Write(buffer, 0, read);
                        hash.AppendData(buffer, 0, read);
                        offset += read;
                        if (offset < expected) progress?.Invoke(offset, expected);
                    }
                    return 0;
                }, ct).ConfigureAwait(false);
            }

            SftpFileStream closing = stream;
            await site.UseAsync(c =>
            {
                EnsureConnected(site, c, ct);
                int extra = closing.ReadByte();
                stream = null;
                closing.Dispose();
                if (extra != -1) throw new IOException("The remote file grew while it was being read.");
                try
                {
                    if (InspectRegularFile(c, site.Root, path) != before)
                        throw new IOException("The remote file changed while it was being read.");
                }
                catch (SftpPathNotFoundException ex)
                {
                    throw new IOException("The remote file changed while it was being read.", ex);
                }
                return 0;
            }, ct).ConfigureAwait(false);

            if (destination != null) await destination.FlushAsync(ct).ConfigureAwait(false);
            progress?.Invoke(expected, expected);
            return (new SftpEditVersion(offset, Convert.ToHexString(hash.GetHashAndReset())), before);
        }
        finally { await SftpTransfer.CleanupRemoteStreamAsync(site, stream).ConfigureAwait(false); }
    }

    internal static Task<SftpEditVersion> ResolvePublishAsync(SftpSite site, string path, SftpEditVersion original,
        SftpEditVersion attempted, CancellationToken token) =>
        site.UseAsync(c => VerifyOriginalRemote(site, c, path, original, null, _ => { }, token, attempted), token);

    private static SftpEditVersion VerifyOriginalRemote(SftpSite site, SftpClient c, string path, SftpEditVersion expected,
        byte[]? buffer, Action<long> report, CancellationToken ct, SftpEditVersion? attempted = null)
    {
        var before = InspectRegularFile(c, site.Root, path, conflictOnMissing: true);
        if (before.Size != expected.Length && before.Size != attempted?.Length)
            throw new SftpEditConflictException("The remote file has changed.");
        // On reconnect no staged file has verified that the exec channel sees the same
        // filesystem. Read through SFTP until the next normal save verifies its stage.
        string? digest = attempted == null ? site.TryServerHash(path, ct) : null;
        digest ??= ReadOriginalHash(site, c, path, before.Size, buffer, report, ct);
        EnsureConnected(site, c, ct);
        var actual = new SftpEditVersion(before.Size, digest);
        if ((actual != expected && actual != attempted) || InspectRegularFile(c, site.Root, path, conflictOnMissing: true) != before)
            throw new SftpEditConflictException("The remote file has changed.");
        return actual;
    }

    private static string ReadOriginalHash(SftpSite site, SftpClient c, string path, long length,
        byte[]? buffer, Action<long> report, CancellationToken ct)
    {
        buffer ??= new byte[(int)Math.Min(ChunkSize, length)];
        using var hash = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
        try
        {
            using var stream = c.Open(path, FileMode.Open, FileAccess.Read);
            for (long done = 0; done < length; )
            {
                EnsureConnected(site, c, ct);
                int read = stream.Read(buffer, 0, (int)Math.Min(buffer.Length, length - done));
                if (read == 0) throw new SftpEditConflictException("The remote file has changed.");
                hash.AppendData(buffer, 0, read);
                done += read;
                report(done);
            }
            if (stream.ReadByte() != -1) throw new SftpEditConflictException("The remote file has changed.");
        }
        catch (SftpPathNotFoundException ex) { throw new SftpEditConflictException("The remote file no longer exists.", ex); }
        return Convert.ToHexString(hash.GetHashAndReset());
    }

    private static int ComputePercent(Int128 completed, Int128 total)
    {
        if (total <= 0) return 100;
        if (completed <= 0) return 0;
        if (completed >= total) return 100;
        return (int)(completed * 100 / total);
    }

    private static void ValidatePath(string path)
    {
        if (string.IsNullOrEmpty(path) || path.Length < 2 || !path.StartsWith('/') || path.Contains('\\') || path.Any(char.IsControl) ||
            SftpPath.Normalize(path) != path || SftpPath.InTrash(path))
            throw new IOException("Invalid or unsupported remote file path.");
    }

    private static void EnsureConnected(SftpSite site, SftpClient client, CancellationToken ct)
    {
        ct.ThrowIfCancellationRequested();
        if (site.TransportLost || !client.IsConnected) throw new SshException("The SFTP connection was lost.");
    }

    private static SftpTransfer.RemoteMeta InspectRegularFile(SftpClient c, string siteRoot, string path, bool conflictOnMissing = false)
    {
        SftpTransfer.RemoteMeta meta;
        try { meta = SftpTransfer.InspectRemotePathCore(c, siteRoot, path, null); }
        catch (SftpPathNotFoundException ex) when (conflictOnMissing) { throw new SftpEditConflictException("The remote file no longer exists.", ex); }
        if (!meta.IsRegularFile) throw new IOException("Only regular files can be edited.");
        return meta;
    }

    // SSH.NET opens the destination before the first Read. Set its permissions
    // before handing over any content. The caller retains ownership of the snapshot.
    private sealed class UploadSource(Stream snapshot, Action prepare, Action<long> progress, CancellationToken token) : Stream
    {
        private bool prepared;
        public override int Read(byte[] buffer, int offset, int count)
        {
            if (!prepared) { prepare(); prepared = true; }
            // EOF lets the uploader drain pending acknowledgements and close its
            // handle. SaveAsync checks the token before verification or publication.
            if (token.IsCancellationRequested) return 0;
            int read = snapshot.Read(buffer, offset, count);
            if (read > 0) progress(snapshot.Position);
            return read;
        }

        public override bool CanRead => true;
        public override bool CanWrite => false;
        public override bool CanSeek => false;
        public override long Length => snapshot.Length;
        public override long Position { get => snapshot.Position; set => throw new NotSupportedException(); }
        public override void Flush() => throw new NotSupportedException();
        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        public override void SetLength(long value) => throw new NotSupportedException();
        public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();
    }
}

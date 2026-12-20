using System.Diagnostics;
using System.Security.Cryptography;
using QuadExplorer;

internal static partial class Program
{
    private static async Task ServerLargeEditChecks(MainForm form, SftpSite site, string tree, long baseSize, string name)
    {
        var workspace = form.ApplicationContext.Search;
        string editsDisk = Path.Join(tree, "source", "projects", "edits");
        string serverFile = Path.Join(editsDisk, name), remotePath = "/projects/edits/" + name;
        using var deadline = new CancellationTokenSource(TimeSpan.FromSeconds(baseSize > int.MaxValue ? 600 : 65));
        var existingEntries = Directory.EnumerateFileSystemEntries(editsDisk).ToHashSet(StringComparer.OrdinalIgnoreCase);
        bool NoExtraServerFiles() => Directory.EnumerateFileSystemEntries(editsDisk)
            .All(p => existingEntries.Contains(p) || string.Equals(p, serverFile, StringComparison.OrdinalIgnoreCase));
        SftpWorkingCopy? copy = null; SftpAutoSave? sync = null;
        using var pulse = new System.Windows.Forms.Timer { Interval = 10 };
        try
        {
            var initial = await CreateLargeFixtureAsync(serverFile, baseSize + 1, deadline.Token);
            long baseHeap = GC.GetTotalMemory(true), baseAlloc = GC.GetTotalAllocatedBytes(true), peakHeap = baseHeap;
            void SampleHeap() => peakHeap = Math.Max(peakHeap, GC.GetTotalMemory(false));
            int downloadTicks = 0, uploadTicks = 0;
            bool countingDownload = true, downloadMid = false;
            pulse.Tick += (_, _) => { SampleHeap(); if (countingDownload) downloadTicks++; if (sync is { Busy: true }) uploadTicks++; };

            long totalStart = Stopwatch.GetTimestamp(), stageStart = totalStart;
            pulse.Start();
            var working = await SftpWorkingCopy.DownloadAsync(site, remotePath, deadline.Token,
                new Progress<int>(p => { SampleHeap(); if (p is > 0 and < 100) downloadMid = true; }));
            countingDownload = false; copy = working;
            double downloadMs = Stopwatch.GetElapsedTime(stageStart).TotalMilliseconds;
            Check(await HashFileAsync(working.Path, deadline.Token) == initial && working.Initial.Length == initial.Length &&
                string.Equals(working.Initial.Sha256, initial.Sha256, StringComparison.OrdinalIgnoreCase) &&
                Path.GetFileName(working.Path) == name && Path.GetDirectoryName(working.Path) == working.Folder,
                $"Downloaded {initial.Length} bytes with matching working file and baseline SHA-256: {initial.Sha256}");
            Check(downloadMid && downloadTicks > 0, $"Large download reports non-100 progress and pumps UI messages (ticks={downloadTicks})");

            var autoSave = new SftpAutoSave(workspace, site, remotePath, working);
            sync = autoSave;
            int saves = 0; bool uploadMid = false, verifyMid = false;
            long uploadStarted = 0, verificationStarted = 0;
            autoSave.Changed += () =>
            {
                SampleHeap();
                if (autoSave.State == SftpSaveState.Uploading && uploadStarted == 0) uploadStarted = Stopwatch.GetTimestamp();
                if (autoSave.State == SftpSaveState.Verifying && verificationStarted == 0) verificationStarted = Stopwatch.GetTimestamp();
                if (autoSave.Percent is not (> 0 and < 100)) return;
                if (autoSave.State == SftpSaveState.Uploading) uploadMid = true;
                if (autoSave.State == SftpSaveState.Verifying) verifyMid = true;
            };
            autoSave.Published += _ => saves++;
            async Task WaitForSyncAsync(Func<bool> ready, string step, bool allowConflict = false)
            {
                var done = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
                void Evaluate()
                {
                    if (ready()) done.TrySetResult();
                    else if (!autoSave.Busy && (autoSave.State is SftpSaveState.Cancelled or SftpSaveState.Failed or SftpSaveState.Offline or SftpSaveState.Empty ||
                        (!allowConflict && autoSave.State == SftpSaveState.Conflict)))
                        done.TrySetException(new InvalidOperationException($"{step} entered unexpected state {autoSave.State}"));
                    else if (allowConflict && !autoSave.Busy && saves > 1)
                        done.TrySetException(new InvalidOperationException($"{step} overwrote a conflicting server file"));
                }
                void OnPublished(SftpSite _) => Evaluate();
                autoSave.Changed += Evaluate; autoSave.Published += OnPublished;
                try { Evaluate(); await done.Task.WaitAsync(deadline.Token); }
                finally { autoSave.Changed -= Evaluate; autoSave.Published -= OnPublished; }
            }

            byte[] tailEdit = [0xC3, 0x7E, 0x19, 0x84, 0xD2, 0x4B, 0xF1];
            string[] ServerHashes() => File.ReadAllLines(Path.Join(tree, "hash-events.log"));
            bool withExec = Environment.GetEnvironmentVariable("FS_QA_SFTP_SERVER_HASH") == "1";
            int previousHashes = withExec ? ServerHashes().Length : 0;
            stageStart = Stopwatch.GetTimestamp();
            WriteAt(working.Path, baseSize, tailEdit);
            await WaitForSyncAsync(() => saves == 1 && !autoSave.Busy, "large auto-save publish");
            long publishedAt = Stopwatch.GetTimestamp();
            double publishMs = Stopwatch.GetElapsedTime(stageStart, publishedAt).TotalMilliseconds;
            Console.WriteLine($"SFTP_SAVE_PHASES bytes={baseSize + tailEdit.Length} " +
                $"prepare_ms={Stopwatch.GetElapsedTime(stageStart, uploadStarted).TotalMilliseconds:F0} " +
                $"upload_ms={Stopwatch.GetElapsedTime(uploadStarted, verificationStarted).TotalMilliseconds:F0} " +
                $"verify_and_publish_ms={Stopwatch.GetElapsedTime(verificationStarted, publishedAt).TotalMilliseconds:F0}");
            var published = await HashFileAsync(serverFile, deadline.Token);
            var edited = await HashFileAsync(working.Path, deadline.Token);
            Check(autoSave.State == SftpSaveState.Saved && autoSave.LastSaved != default &&
                published.Length == baseSize + tailEdit.Length && published == edited &&
                published.Sha256 != initial.Sha256 && NoExtraServerFiles(),
                $"Auto Save at offset {baseSize} left no server temp files: local_sha256={edited.Sha256} server_sha256={published.Sha256}");
            Check(uploadMid && verifyMid && uploadTicks > 0, $"Large auto-save reports upload and verification progress and pumps UI messages (ticks={uploadTicks})");
            if (withExec)
                Check(ServerHashes().Skip(previousHashes).SequenceEqual(
                    [$"{edited.Length} {edited.Sha256}", $"{initial.Length} {initial.Sha256}"], StringComparer.OrdinalIgnoreCase),
                    $"Server computed both SHA-256 values before publishing {edited.Length} bytes");

            var serverStamp = File.GetLastWriteTimeUtc(serverFile);
            WriteAt(serverFile, baseSize, [0x99, 0x7E, 0x19, 0x84, 0xD2, 0x4B, 0x0E]);
            File.SetLastWriteTimeUtc(serverFile, serverStamp);
            var serverConflict = await HashFileAsync(serverFile, deadline.Token);
            Check(serverConflict.Length == published.Length && serverConflict.Sha256 != published.Sha256 &&
                File.GetLastWriteTimeUtc(serverFile) == serverStamp, $"External server edit at offset {baseSize} preserves exact size and mtime");

            stageStart = Stopwatch.GetTimestamp();
            WriteAt(working.Path, baseSize, [0x44, 0x7E, 0x19, 0x84, 0xD2, 0x4B, 0xEE, 0x33]);
            var localConflict = await HashFileAsync(working.Path, deadline.Token);
            await WaitForSyncAsync(() => autoSave.State == SftpSaveState.Conflict && !autoSave.Busy, "same-size tail conflict", allowConflict: true);
            double conflictMs = Stopwatch.GetElapsedTime(stageStart).TotalMilliseconds;
            Check(saves == 1 && autoSave.State == SftpSaveState.Conflict &&
                await HashFileAsync(serverFile, deadline.Token) == serverConflict &&
                await HashFileAsync(working.Path, deadline.Token) == localConflict && NoExtraServerFiles(),
                "Same-size tail change with restored mtime detects conflict, preserves both copies and cleans server temp");
            if (withExec)
                Check(ServerHashes().Skip(previousHashes + 2).SequenceEqual(
                    [$"{localConflict.Length} {localConflict.Sha256}", $"{serverConflict.Length} {serverConflict.Sha256}"], StringComparer.OrdinalIgnoreCase),
                    $"Server verified the staged copy and detected the modified original at offset {baseSize}");

            pulse.Stop();
            long liveHeapDelta = GC.GetTotalMemory(true) - baseHeap, totalAlloc = GC.GetTotalAllocatedBytes(true) - baseAlloc;
            using var currentProcess = Process.GetCurrentProcess();
            Console.WriteLine($"SFTP_LARGE_EDIT bytes={initial.Length}->{published.Length} total_ms={Stopwatch.GetElapsedTime(totalStart).TotalMilliseconds:F0} " +
                $"download_ms={downloadMs:F0} publish_ms={publishMs:F0} conflict_ms={conflictMs:F0} ticks={downloadTicks}/{uploadTicks} " +
                $"live_heap_delta_mib={liveHeapDelta / (1024d * 1024d):F1} peak_heap_delta_mib={(peakHeap - baseHeap) / (1024d * 1024d):F1} " +
                $"alloc_mib={totalAlloc / (1024d * 1024d):F1} private_mib={currentProcess.PrivateMemorySize64 / (1024d * 1024d):F1}");
            Check(liveHeapDelta < 32L * 1024 * 1024, $"Large edit retains bounded managed heap while sync is active ({liveHeapDelta / (1024d * 1024d):F1} MiB delta)");
            autoSave.Dispose(); sync = null;
            Check(working.Remove() && !File.Exists(working.Path), "Cleanup removes the large working copy");
            copy = null;
        }
        finally { pulse.Stop(); sync?.Dispose(); copy?.Remove(); if (File.Exists(serverFile)) File.Delete(serverFile); }
    }

    private static async Task<(long Length, string Sha256)> CreateLargeFixtureAsync(string path, long length, CancellationToken token)
    {
        byte[] block = new byte[64 * 1024];
        for (int i = 0; i < block.Length; i++) block[i] = (byte)((i * 31 + 17) & 0xFF);
        using var hash = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
        await using var file = new FileStream(path, FileMode.Create, FileAccess.Write, FileShare.None, block.Length, FileOptions.Asynchronous | FileOptions.SequentialScan);
        for (long written = 0, index = 0; written < length; index++)
        {
            int count = (int)Math.Min(block.Length, length - written);
            if (index == 0) { block[0] = 0x50; block[1] = 0x4B; block[2] = 0x03; block[3] = 0x04; }
            else { block[0] = (byte)index; block[1] = (byte)(index >> 8); block[2] = (byte)(index >> 16); block[3] = 0xA5; }
            if (written + count == length) block[count - 1] = 0x5A;
            await file.WriteAsync(block.AsMemory(0, count), token).ConfigureAwait(false);
            hash.AppendData(block, 0, count);
            written += count;
        }
        await file.FlushAsync(token).ConfigureAwait(false);
        return (length, Convert.ToHexString(hash.GetHashAndReset()));
    }

    private static async Task<(long Length, string Sha256)> HashFileAsync(string path, CancellationToken token)
    {
        await using var file = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete, 64 * 1024, FileOptions.Asynchronous | FileOptions.SequentialScan);
        return (file.Length, Convert.ToHexString(await SHA256.HashDataAsync(file, token).ConfigureAwait(false)));
    }

    private static void WriteAt(string path, long offset, ReadOnlySpan<byte> bytes)
    {
        using var file = new FileStream(path, FileMode.Open, FileAccess.ReadWrite, FileShare.None);
        file.Seek(offset, SeekOrigin.Begin); file.Write(bytes); file.Flush();
    }
}

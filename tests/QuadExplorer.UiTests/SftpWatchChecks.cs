using QuadExplorer;

internal static partial class Program
{
    private static async Task ServerWatchChecks(string root, string tree, SftpProfile pinnedSource, string password)
    {
        const string watchAlias = "Watch";
        string tag = Guid.NewGuid().ToString("N")[..8];
        string watchSession = Path.Join(root, "watch.json");
        string rootAName = $"watch-a-{tag}";
        string rootBName = $"watch-b-{tag}";
        string rootA = "/" + rootAName;
        string rootB = "/" + rootBName;
        string diskA = Directory.CreateDirectory(Path.Join(tree, "source", rootAName)).FullName;
        string diskB = Directory.CreateDirectory(Path.Join(tree, "source", rootBName)).FullName;
        var watchProfile = pinnedSource with
        {
            Alias = watchAlias,
            StartPath = rootA,
            KeyFile = "",
            IndexEnabled = true,
            SearchPaths = $"{rootA}\n{rootB}"
        };

        SftpSite? site = null;
        SftpSite? reconnected = null;
        using var catalog = new SftpCatalog(watchSession);

        bool HasExact(string query, string path, bool isDirectory, bool showDotfiles = false) =>
            catalog.Query(query, watchAlias, 50, showDotfiles, default) is [var hit]
            && hit.FullPath == $"sftp://{watchAlias}{path}"
            && hit.IsDirectory == isDirectory;

        bool Absent(string query, bool showDotfiles = false) =>
            catalog.Query(query, watchAlias, 50, showDotfiles, default).Count == 0;

        string Diag() =>
            $"building={catalog.IsBuilding(watchAlias)}, count={catalog.Count(watchAlias)}, error={catalog.Error(watchAlias) ?? "none"}";

        async Task<bool> WaitUntilAsync(Func<bool> ready, int timeoutSeconds = 14)
        {
            if (ready()) return true;
            using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(timeoutSeconds));
            while (!ready() && !timeout.IsCancellationRequested)
            {
                var changed = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
                void OnChanged(string alias)
                {
                    if (alias.Equals(watchAlias, StringComparison.OrdinalIgnoreCase))
                        changed.TrySetResult();
                }
                catalog.Changed += OnChanged;
                try
                {
                    if (ready()) return true;
                    using var wake = CancellationTokenSource.CreateLinkedTokenSource(timeout.Token);
                    await Task.WhenAny(changed.Task, Task.Delay(200, wake.Token));
                    wake.Cancel();
                }
                finally { catalog.Changed -= OnChanged; }
            }
            return ready();
        }

        static async Task DeleteDirectoryAsync(string path)
        {
            if (!Directory.Exists(path)) return;
            for (int attempt = 0; attempt < 10; attempt++)
            {
                try
                {
                    Directory.Delete(path, recursive: true);
                    return;
                }
                catch (DirectoryNotFoundException) { return; }
                catch (IOException) when (attempt < 9) { await Task.Delay(50); }
                catch (UnauthorizedAccessException) when (attempt < 9) { await Task.Delay(50); }
            }
        }

        try
        {
            using (var openDeadline = new CancellationTokenSource(TimeSpan.FromSeconds(14)))
                site = await SftpConnector.OpenAsync(watchProfile, password, _ => false, openDeadline.Token);

            // Align near the start of a UTC second so the initial scan and first external write share the same 1-second SFTP mtime.
            int ms = DateTime.UtcNow.Millisecond;
            if (ms > 250) await Task.Delay(1020 - ms);

            string seedName = $"seed-{tag}.txt";
            string seedDisk = Path.Join(diskA, seedName);
            File.WriteAllText(seedDisk, "seed");

            string nestedDirName = $"하위 폴더 {tag}";
            string nestedFileName = $"자료 보고 {tag}.csv";
            string nestedDiskA = Directory.CreateDirectory(Path.Join(diskA, nestedDirName)).FullName;
            File.WriteAllText(Path.Join(nestedDiskA, nestedFileName), "nested");
            string deepDirName = $"deeper-{tag}";
            string staleName = $"stale-{tag}.txt";
            string deepDiskA = Directory.CreateDirectory(Path.Join(nestedDiskA, deepDirName)).FullName;
            File.WriteAllText(Path.Join(deepDiskA, staleName), "stale");

            string siblingDirName = $"sibling-{tag}";
            string siblingFileName = $"readable-{tag}.txt";
            string siblingDiskB = Directory.CreateDirectory(Path.Join(diskB, siblingDirName)).FullName;
            File.WriteAllText(Path.Join(siblingDiskB, siblingFileName), "readable");

            catalog.Start(site);
            bool built = await WaitUntilAsync(() => !catalog.IsBuilding(watchAlias));
            Check(built && catalog.Error(watchAlias) == null
                && HasExact(seedName, $"{rootA}/{seedName}", isDirectory: false)
                && HasExact($"\"{nestedDirName}\"", $"{rootA}/{nestedDirName}", isDirectory: true)
                && HasExact($"\"{nestedFileName}\"", $"{rootA}/{nestedDirName}/{nestedFileName}", isDirectory: false)
                && HasExact(siblingFileName, $"{rootB}/{siblingDirName}/{siblingFileName}", isDirectory: false)
                && Absent("train.py") && Absent("outside.txt"),
                $"Watch catalog finishes initial build for both dedicated roots without exposing sibling fixtures ({Diag()})");

            // Create .foldersplitter-trash before the visible file so discovering the file proves the watcher scanned past trash.
            string trashFileName = $"trashed-{tag}.txt";
            string trashDir = Directory.CreateDirectory(Path.Join(diskA, SftpFileOps.TrashName, "batch")).FullName;
            File.WriteAllText(Path.Join(trashDir, trashFileName), "ignored");

            string unicodeOrigName = $"초안 메모 {tag}.txt";
            string unicodeOrigDisk = Path.Join(diskA, unicodeOrigName);
            File.WriteAllText(unicodeOrigDisk, "created");

            bool created = await WaitUntilAsync(() =>
                HasExact($"\"{unicodeOrigName}\"", $"{rootA}/{unicodeOrigName}", isDirectory: false));
            Check(created && catalog.Error(watchAlias) == null
                && Absent(SftpFileOps.TrashName, showDotfiles: true)
                && Absent(trashFileName, showDotfiles: true),
                $"SFTP fallback watcher discovers same-second Unicode/space create without Refresh and ignores .foldersplitter-trash ({Diag()})");

            // Externally rename the Unicode/space file and move the nested folder with its file from rootA to rootB.
            string unicodeRenamedName = $"최종 보고서 #1 {tag}.txt";
            string unicodeRenamedDisk = Path.Join(diskA, unicodeRenamedName);
            File.Move(unicodeOrigDisk, unicodeRenamedDisk);

            string nestedDiskB = Path.Join(diskB, nestedDirName);
            Directory.Move(nestedDiskA, nestedDiskB);
            string nestedPathB = $"{rootB}/{nestedDirName}";

            bool moved = await WaitUntilAsync(() =>
                Absent($"\"{unicodeOrigName}\"")
                && HasExact($"\"{unicodeRenamedName}\"", $"{rootA}/{unicodeRenamedName}", isDirectory: false)
                && HasExact($"\"{nestedDirName}\"", nestedPathB, isDirectory: true)
                && HasExact($"\"{nestedFileName}\"", $"{nestedPathB}/{nestedFileName}", isDirectory: false)
                && HasExact(staleName, $"{nestedPathB}/{deepDirName}/{staleName}", isDirectory: false)
                && Absent($"\"{rootAName}/{nestedDirName}\"")
                && Absent($"\"{rootAName}/{nestedDirName}/{nestedFileName}\""));
            Check(moved && catalog.Error(watchAlias) == null,
                $"Watcher picks up external Unicode/space rename and cross-root nested folder move without stale paths ({Diag()})");

            // Inject permission denial for the listing only; the readable parent still names the folder.
            string denyMarker = Path.Join(nestedDiskB, ".qa-deny-listing");
            File.WriteAllText(denyMarker, "");
            catalog.CheckFolder(site, nestedPathB, changed: true);
            bool denied = await WaitUntilAsync(() =>
                catalog.Status(watchAlias).Gaps is { Skipped: 1, Limited: false }
                && Absent($"\"{nestedFileName}\"") && Absent(deepDirName) && Absent(staleName));
            Check(denied && catalog.Status(watchAlias).Failure == null
                && HasExact($"\"{nestedDirName}\"", nestedPathB, isDirectory: true)
                && HasExact(siblingFileName, $"{rootB}/{siblingDirName}/{siblingFileName}", isDirectory: false)
                && HasExact(seedName, $"{rootA}/{seedName}", isDirectory: false),
                $"Permission denial withdraws just the unreadable subtree and reports one skip ({Diag()})");

            string freshName = $"fresh-{tag}.txt";
            string deepDiskB = Path.Join(nestedDiskB, deepDirName);
            File.Move(Path.Join(deepDiskB, staleName), Path.Join(deepDiskB, freshName));
            File.Delete(denyMarker);
            catalog.CheckFolder(site, nestedPathB, changed: true);
            bool restored = await WaitUntilAsync(() =>
                catalog.Status(watchAlias).Gaps == null
                && HasExact($"\"{nestedFileName}\"", $"{nestedPathB}/{nestedFileName}", isDirectory: false)
                && HasExact(freshName, $"{nestedPathB}/{deepDirName}/{freshName}", isDirectory: false));
            Check(restored && Absent(staleName) && catalog.Error(watchAlias) == null,
                $"Urgent retry after access returns publishes fresh descendants and clears the skip ({Diag()})");

            // Externally delete the renamed file and moved nested subtree.
            File.Delete(unicodeRenamedDisk);
            Directory.Delete(nestedDiskB, recursive: true);

            bool deleted = await WaitUntilAsync(() =>
                Absent($"\"{unicodeRenamedName}\"")
                && Absent($"\"{nestedDirName}\"")
                && Absent($"\"{nestedFileName}\""));
            Check(deleted && catalog.Error(watchAlias) == null
                && HasExact(seedName, $"{rootA}/{seedName}", isDirectory: false),
                $"Watcher removes externally deleted file and nested folder while keeping remaining entries ({Diag()})");

            // Disconnect and Stop hide search results immediately.
            site.Dispose();
            Check(Absent(seedName) && catalog.Query(seedName, null, 50, false, default).Count == 0,
                "Disconnecting the SFTP site immediately hides catalog results");
            catalog.Stop(watchAlias);
            Check(Absent(seedName) && catalog.Count(watchAlias) == 0,
                "Stopping the catalog keeps results hidden while preserving the session cache");

            // Apply offline external edits on disk, then reconnect and reconcile before asserting.
            File.Delete(seedDisk);
            string offlineName = $"오프라인 추가 {tag}.txt";
            File.WriteAllText(Path.Join(diskB, offlineName), "offline");
            Check(Absent(seedName) && Absent($"\"{offlineName}\""),
                "Offline external edits remain hidden while disconnected and stopped");

            using (var reconnectDeadline = new CancellationTokenSource(TimeSpan.FromSeconds(14)))
                reconnected = await SftpConnector.OpenAsync(watchProfile, password, _ => false, reconnectDeadline.Token);

            catalog.Start(reconnected);
            bool reconciled = await WaitUntilAsync(() => !catalog.IsBuilding(watchAlias));
            Check(reconciled && catalog.Error(watchAlias) == null
                && Absent(seedName)
                && HasExact($"\"{offlineName}\"", $"{rootB}/{offlineName}", isDirectory: false),
                $"Reconnect reconciles offline deletion and creation before assertions ({Diag()})");
        }
        finally
        {
            catalog.Stop(watchAlias, forget: true);
            site?.Dispose();
            reconnected?.Dispose();
            await DeleteDirectoryAsync(diskA);
            await DeleteDirectoryAsync(diskB);
        }
    }
}

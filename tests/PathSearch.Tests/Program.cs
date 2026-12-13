using System.Buffers.Binary;
using System.Diagnostics;
using System.Reflection;
using System.Security.AccessControl;
using System.Security.Cryptography;
using System.Security.Principal;
using QuadExplorer.Search;

internal static class Program
{
    private static int _assertions;
    private static readonly TimeSpan Deadline = TimeSpan.FromSeconds(30);

    private static async Task<int> Main()
    {
        var root = Directory.CreateTempSubdirectory("path-search-tests-").FullName;
        var elapsed = Stopwatch.StartNew();
        try
        {
            QuerySemantics();
            Ranking();
            PackedQueryParity();
            await CompactIndex();
            ScopeExclusions(root);
            ReuseUnchangedFolders(root);
            ReconcilePublishedFolders(root);
            await SnapshotWrites(root);
            await DeniedReconciliation(root);
            await DeniedRootRecoveryKeepsHealthyWatcher(root);
            await UnwritableStore(root);
            await RealIndex(root);
            Console.WriteLine($"PASS: {_assertions} assertions; elapsed_ms={elapsed.Elapsed.TotalMilliseconds:F1}");
            return 0;
        }
        catch (Exception error)
        {
            Console.Error.WriteLine(error);
            return 1;
        }
        finally
        {
            Directory.Delete(root, true);
            Console.WriteLine($"CLEANUP fixture_removed={!Directory.Exists(root)}");
        }
    }

    private static void QuerySemantics()
    {
        const string target = @"C:\자료\공유용\월별연구계획_20261019";
        foreach (var text in new[]
        {
            "공유용/월별연구계획_20261019", @"공유용\월별연구계획_20261019",
            "  \"공유용//월별연구계획_20261019\"  ", "\"공유용/월별연구계획_20261019",
            "\"공유용/월별연구계획_20261019\" \"월별연구계획\""
        })
        {
            var query = SearchQuery.Parse(text);
            Check(query.Matches(target) && query.IsAnchor(target), "Slash, whitespace and quote variant");
            Check(query.Matches(target.Replace(@"\공유용\", @"\X공유용\")), "First segment suffix allowed");
            Check(!query.Matches(target.Replace(@"\공유용\", @"\공유용X\")), "First segment prefix rejected");
        }
        var path = SearchQuery.Parse("plan/2026/result");
        Check(path.Matches(@"C:\Xplan\2026\resultExtra.txt"), "Suffix first and prefix last segment");
        Check(!path.Matches(@"C:\planX\2026\result.txt"), "First segment must end at slash");
        Check(!path.Matches(@"C:\plan\2026X\result.txt"), "Middle segment must be exact");
        Check(!path.Matches(@"C:\plan\X2026\result.txt"), "Middle segment cannot have prefix");
        Check(path.Matches(@"C:\PLAN\2026\RESULT.txt"), "Ordinal ignore-case path");
        Check(SearchQuery.Parse("résumé").Matches(@"C:\work\RÉSUMÉ.txt"), "Unicode ordinal case");
        Check(!SearchQuery.Parse("é").Matches("C:\\work\\e\u0301.txt"), "No implicit Unicode normalization");
        Check(SearchQuery.Parse("\"meeting notes\" 2026").Matches(@"C:\meeting notes 2026.txt"),
            "Quoted phrase and unquoted term");
        Check(!SearchQuery.Parse("\"meeting notes\" 2026").Matches(@"C:\meeting 2026 notes.txt"),
            "Phrase remains contiguous");
        Check(SearchQuery.Parse("notes 2026").Matches(@"C:\2026 meeting notes.txt"), "Terms are AND, unordered");
        Check(!SearchQuery.Parse("notes 2026").Matches(@"C:\2026\notes.txt"), "Bare terms only search leaf");
        Check(SearchQuery.Parse("plan/2026").Matches(@"C:\plan\2026\child.txt"), "QueryAll includes descendants");
        Check(!SearchQuery.Parse("plan/2026").IsAnchor(@"C:\plan\2026\child.txt"), "Descendant is not anchor");
        Check(SearchQuery.Parse("plan/2026 child").IsAnchor(@"C:\plan\2026\child.txt"), "AND name touches leaf");
        Check(SearchQuery.Parse("plan/2026").IsAnchor(@"C:\plan\2026\plan\2026.txt"), "Later occurrence anchors");
        Check(!SearchQuery.Parse("plan/").IsAnchor(@"C:\plan\child.txt"), "Ancestor separator does not touch leaf");
        const string readmeFolder = @"D:\연구\KMA500m_15분_자료공유_20261020";
        const string readmeFile = readmeFolder + @"\Raw_data_15min_rain\rn_15m_2022_08.nc";
        Check(SearchQuery.Parse("rn 2022_08").IsAnchor(readmeFile) && SearchQuery.Parse("nc 15m 2022").IsAnchor(readmeFile)
            && SearchQuery.Parse(".NC 2022_08").IsAnchor(readmeFile) && SearchQuery.Parse("rn nc").IsAnchor(readmeFile),
            "README examples: name fragments in any order and case");
        Check(SearchQuery.Parse("자료공유").IsAnchor(readmeFolder) && !SearchQuery.Parse("자료공유").Matches(readmeFile),
            "README example: folder name fragment finds the folder");
        Check(SearchQuery.Parse("15min_rain/rn_15m").IsAnchor(readmeFile), "README example: slash follows the path");
        Check(SearchQuery.Parse("\"회의 자료\"").IsAnchor(@"C:\x\회의 자료.pptx"), "README example: quoted name with a space");
        Check(!SearchQuery.Parse("자료공유 nc").Matches(readmeFile), "README example: parent and file fragments do not mix");
        Check(SearchQuery.Parse(@"C:\plan\2026").Matches(@"C:\plan\2026.txt"), "Rooted benchmark term supported");
        Check(!SearchQuery.Parse("  \"\" ").Matches(@"C:\anything"), "Empty terms never match");
        Check(SearchQuery.Parse("  notes \t \"two words\" ").Normalized == "notes \"two words\"",
            "Normalized expression preserves phrase boundaries");
        foreach (var text in new[] { "C:", @"C:\work", "C:relative", @"\\server\share", "/tmp", "%APPDATA%",
            "~/work", "::shell", "shell:Downloads", "\"C:\\work\"" })
            Check(SearchQuery.IsRootedInput(text), "Navigation input discrimination");
        foreach (var text in new[] { "공유용/계획", "plan", "meeting notes", "Cnotes", "" })
            Check(!SearchQuery.IsRootedInput(text), "Relative input remains search");
    }

    private static void Ranking()
    {
        var query = SearchQuery.Parse("공유용/계획");
        SearchHit[] hits =
        [
            new(@"C:\global\공유용\계획", true),
            new(@"C:\favorite\공유용\계획", true),
            new(@"C:\tab\공유용\계획", true),
            new(@"C:\current\X공유용\계획", true),
            new(@"C:\current\공유용\계획.txt", false),
            new(@"C:\current\공유용\계획", true),
            new(@"C:\current-other\공유용\계획", true)
        ];
        var ranked = PathRanker.Rank(query, hits, [@"C:\current\", @"C:\tab", @"C:\favorite"], 7);
        Check(ranked[0] == hits[5] && ranked[1] == hits[4] && ranked[2] == hits[3],
            "Exact ancestor before suffix and directory before file within scope");
        Check(ranked[3] == hits[2] && ranked[4] == hits[1], "Current, tabs, favorites, then global");
        Check(ranked[5] == hits[6], "Root scope uses segment boundary");
        Check(PathRanker.Rank(query, hits, [@"C:\current"], 1)[0] == hits[5],
            "Priority rank is applied before topK truncation");
        Check(PathRanker.Rank(query, hits.Reverse(), [@"C:\current", @"C:\tab", @"C:\favorite"], 7)
            .SequenceEqual(ranked), "Stable order independent of enumeration");
        Check(PathRanker.Rank(query, hits, [], 0).Count == 0, "Zero limit");
        Check(PathRanker.Rank(query, hits, [], -1).Count == 0, "Negative limit");
        SearchHit[] ties = [new(@"C:\work\a", false), new(@"C:\work\A", false)];
        Check(PathRanker.Rank(SearchQuery.Parse("a"), ties, [], 2)[0].FullPath.EndsWith('A'),
            "Ordinal tie-break after case-insensitive ordering");
        // The address popup pages by asking again with a larger limit, so each page must start with the previous one.
        var many = Enumerable.Range(0, 700).Select(number => new SearchHit((number % 3) switch
        {
            0 => $@"C:\current\a{number:D4}\page-{number:D4}.txt",
            1 => $@"C:\tab\b{number:D4}\page-{number:D4}.txt",
            _ => $@"C:\elsewhere\c{number:D4}\page-{number:D4}.txt"
        }, false)).ToArray();
        var pageQuery = SearchQuery.Parse("page-");
        string[] pageRoots = [@"C:\current", @"C:\tab"];
        var firstPage = PathRanker.Rank(pageQuery, many, pageRoots, 50);
        foreach (var size in new[] { 51, 200, 201, 500, 501 })
        {
            var larger = PathRanker.Rank(pageQuery, many.Reverse(), pageRoots, size);
            Check(larger.Count == size && larger.Take(firstPage.Count).SequenceEqual(firstPage),
                $"A page of {size} starts with the 50 hits of the first page");
            Check(larger.Take(Math.Min(size - 1, 200)).SequenceEqual(PathRanker.Rank(pageQuery, many, pageRoots, Math.Min(size - 1, 200))),
                $"A page of {size} is a stable extension of the one before it");
        }
        Check(PathRanker.Rank(pageQuery, many.Take(50), pageRoots, 51).Count == 50,
            "Asking for one more than shown reports no further page when exactly 50 match");
        Check(PathRanker.Rank(pageQuery, many.Take(51), pageRoots, 51).Count == 51,
            "Asking for one more than shown reports a further page when 51 match");
    }

    private static void PackedQueryParity()
    {
        IndexDirectory[] directories =
        [
            new(@"C:\", [new("PLAN", true), new("file.txt", false)]),
            new(@"C:\PLAN", [new("2026", true), new("2026 early.txt", false), new("X2026.txt", false)]),
            new(@"C:\Xplan", [new("2026.txt", false), new("Résumé.TXT", false)]),
            new(@"C:\plan\2026", [new("child.txt", false), new("2026.txt", false)]),
            new(@"C:\자료", [new("보고서1.PDF", false), new("회의 자료", true), new("予定表", false), new("メモ", false)]),
            new(@"C:\empty", [])
        ];
        var index = new FileIndex([], directories, [], DateTime.UtcNow);
        var files = directories.SelectMany(d => d.Entries.Select(e =>
            new SearchHit(Path.Combine(d.Path, e.Name), e.IsDirectory))).ToArray();
        string[] priority = [@"C:\Xplan"];
        foreach (var text in new[] { "plan/2026", "PLAN/20", "plan/", "/2026", @"C:\fi", "plan/2026/child",
            "plan/2026 child", "plan/2026 2026/ch", "TXT early", "é", "보고서1", "자료/보고", "pdf 보고서",
            "\"회의 자료\"", "予定", "メモ", "df", "ffile", "missing", "" })
        {
            var query = SearchQuery.Parse(text);
            var expected = files.Where(hit => query.Matches(hit.FullPath));
            Check(index.Search(query, [], int.MaxValue, false, default).SequenceEqual(expected),
                $"Packed search matches the full-path predicate for [{text}]");
            var ranked = PathRanker.Rank(query, files.Where(hit => query.IsAnchor(hit.FullPath)), priority, 5);
            Check(index.Search(query, priority, 5, true, default).SequenceEqual(ranked),
                $"Packed search preserves anchor ranking for [{text}]");
        }
    }

    private static async Task CompactIndex()
    {
        var directories = Enumerable.Range(0, 80).Select(number =>
            new IndexDirectory($@"C:\fixture\group{number:D2}", Enumerable.Range(0, 2500)
                .Select(file => new IndexEntry($"item{file:D5}.txt", false)).ToArray())).ToArray();
        var index = new FileIndex([], directories, [], DateTime.UtcNow);
        var query = SearchQuery.Parse("item");
        _ = index.Search(query, [], 10, true, CancellationToken.None);
        var allocatedBefore = GC.GetAllocatedBytesForCurrentThread();
        var clock = Stopwatch.StartNew();
        var broad = index.Search(query, [], 10, true, CancellationToken.None);
        var milliseconds = clock.Elapsed.TotalMilliseconds;
        var allocated = GC.GetAllocatedBytesForCurrentThread() - allocatedBefore;
        Check(broad.Count == 10 && broad[0].FullPath.EndsWith("item00000.txt"), "Partitioned compact broad query");
        Check(allocated < 1_000_000, "Broad topK does not allocate full paths for every match");
        Console.WriteLine($"METRIC synthetic_entries={index.Count} broad_query_ms={milliseconds:F3} allocated_bytes={allocated}");

        var reference = directories.SelectMany(directory => directory.Entries.Select(entry =>
            new SearchHit(directory.Path + "\\" + entry.Name, entry.IsDirectory))).ToArray();
        var queries = new[] { "item12", "group01/item", "group0", "item005 txt", "\"item00001.txt\"", "missing" };
        await Task.WhenAll(Enumerable.Range(0, 24).Select(number => Task.Run(() =>
        {
            var parsed = SearchQuery.Parse(queries[number % queries.Length]);
            var expected = reference.Where(hit => parsed.Matches(hit.FullPath))
                .OrderBy(hit => hit.FullPath, StringComparer.Ordinal).ToArray();
            var actual = index.Search(parsed, [], int.MaxValue, false, CancellationToken.None)
                .OrderBy(hit => hit.FullPath, StringComparer.Ordinal).ToArray();
            Check(actual.SequenceEqual(expected), "Parallel indexed/reference QueryAll parity");
            var roots = new[] { @"C:\fixture\group39", @"C:\fixture\group03" };
            var ranked = PathRanker.Rank(parsed, reference.Where(hit => parsed.IsAnchor(hit.FullPath)), roots, 9);
            Check(index.Search(parsed, roots, 9, true, CancellationToken.None).SequenceEqual(ranked),
                "Parallel bounded topK/reference rank parity");
        })));
        using var cancellation = new CancellationTokenSource();
        cancellation.Cancel();
        Throws<OperationCanceledException>(() => index.Search(query, [], 1, true, cancellation.Token),
            "Index query cancellation");
    }

    private static void ReuseUnchangedFolders(string workspace)
    {
        string root = Directory.CreateDirectory(Path.Combine(workspace, "rescan")).FullName;
        string cache = Path.Combine(root, "owned.index");
        string sub = Directory.CreateDirectory(Path.Combine(root, "sub")).FullName;
        foreach (var name in new[] { "owned.index", "owned.index.10.tmp", "owned.index.keep", "owned.index2.tmp" })
            Write(Path.Combine(root, name));
        Write(Path.Combine(sub, "owned.index"));
        Write(Path.Combine(sub, "변경.txt"));
        var builder = new IndexBuilder([root], cache);
        var first = builder.Build(default);
        var second = new IndexBuilder([root], cache, snapshot: first).Build(default);
        IndexDirectory Folder(FileIndex index, string path) => index.Directories.Single(dir => dir.Path == path);
        Check(ReferenceEquals(Folder(first, root), Folder(second, root)) &&
            ReferenceEquals(Folder(first, sub), Folder(second, sub)), "An unchanged rescan shares the original packed folders");
        Check(Folder(first, root).Entries.Select(entry => entry.Name).Order().SequenceEqual(
            new[] { "owned.index.keep", "owned.index2.tmp", "sub" }.Order()) &&
            Folder(first, sub).Entries.Any(entry => entry.Name == "owned.index"),
            "Only the exact store and its temporary files in the store directory are excluded");
        File.Move(Path.Combine(sub, "변경.txt"), Path.Combine(sub, "변경.TXT"));
        var third = builder.Build(default);
        Check(ReferenceEquals(Folder(first, root), Folder(third, root)) &&
            Folder(first, sub).Entries.Any(entry => entry.Name == "변경.txt") &&
            Folder(third, sub).Entries.Any(entry => entry.Name == "변경.TXT"),
            "A case-only rename changes the rescanned folder without modifying the published snapshot");
    }

    private static void ReconcilePublishedFolders(string workspace)
    {
        string root = Directory.CreateDirectory(Path.Combine(workspace, "notifications")).FullName;
        string store = Path.Combine(workspace, "notifications.index");
        string folder = Directory.CreateDirectory(Path.Combine(root, "group")).FullName;
        string first = Path.Combine(folder, "first.txt"), second = Path.Combine(folder, "second.txt");
        Write(first);
        var builder = new IndexBuilder([root], store);
        var published = builder.Build(default);
        string temporary = Path.Combine(folder, "short-lived.tmp");
        Write(temporary);
        File.Delete(temporary);
        var unchanged = builder.Reconcile([temporary, temporary], default);
        Check(ReferenceEquals(published.Directories, unchanged.Directories) && unchanged.SharesContentsWith(published),
            "Notifications for a vanished file reuse the unchanged directory array");
        var seeded = new IndexBuilder([root], store, snapshot: published).Reconcile([temporary], default);
        Check(ReferenceEquals(published.Directories, seeded.Directories),
            "The first unchanged watcher batch can reuse a loaded snapshot");

        static bool Listed(FileIndex index, string name) => index.Directories.Any(
            dir => dir.Entries.Any(entry => entry.Name == name));
        File.Move(first, second);
        var renamed = builder.Reconcile([first, second], default);
        Check(renamed.Count == published.Count && !renamed.SharesContentsWith(published)
            && Listed(renamed, "second.txt") && !Listed(renamed, "first.txt")
            && Listed(published, "first.txt") && !Listed(published, "second.txt"),
            "A rename with the same entry count leaves readers of the old array untouched");
        var again = builder.Reconcile([second], default);
        Check(ReferenceEquals(renamed.Directories, again.Directories),
            "Repeated notifications share the latest array after a real change");

        File.Delete(second);
        Directory.Delete(folder);
        var removed = builder.Reconcile([folder], default);
        Check(removed.Directories.Length == 1 && removed.Count == 1 && Listed(again, "second.txt"),
            "Removing a subtree publishes a new array without changing the prior snapshot");
        Directory.CreateDirectory(folder);
        Write(first);
        var restored = builder.Reconcile([folder], default);
        Check(restored.Count == published.Count && Listed(restored, "first.txt") && !Listed(removed, "first.txt"),
            "Recreating a subtree invalidates the cached array");
        File.Move(first, second);
        var rebuilt = builder.Build(default);
        Check(Listed(rebuilt, "second.txt") && !Listed(rebuilt, "first.txt") && Listed(restored, "first.txt"),
            "A full rebuild cannot retain stale entries from an earlier notification batch");
    }

    private static async Task SnapshotWrites(string workspace)
    {
        string root = Directory.CreateDirectory(Path.Combine(workspace, "snapshot-refresh")).FullName;
        string store = Path.Combine(workspace, "snapshot-refresh.index");
        var entries = Enumerable.Range(0, 512).Select(i => new IndexEntry($"결과-資料-📁-{i}.txt", false)).ToArray();
        var large = new FileIndex([root], [new IndexDirectory(root, entries)], [], DateTime.UtcNow);
        IndexStore.Save(store, [root], large, default);
        Check(IndexStore.Load(store, [root], default)!.Directories[0].Entries.SequenceEqual(entries),
            "UTF-8 snapshot strings larger than the read buffer preserve every name");

        async Task Refresh()
        {
            using var backend = new IndependentSearchBackend([root], store);
            using var scan = new Observation(backend, () => backend.IsReady, rescan: true);
            await backend.BuildOrLoadAsync().WaitAsync(Deadline);
            await scan.Completion.Task.WaitAsync(Deadline);
        }

        Write(Path.Combine(root, "before.txt"));
        await Refresh();
        Check(IndexStore.Load(store, [root], default)!.Directories[0].Entries.Single().Name == "before.txt",
            "Startup replaces a stale snapshot after reconciliation");
        var stamp = new DateTime(2024, 1, 1, 0, 0, 0, DateTimeKind.Utc);
        File.SetLastWriteTimeUtc(store, stamp);
        await Refresh();
        Check(File.GetLastWriteTimeUtc(store) == stamp, "Unchanged startup leaves the existing snapshot untouched");
        Write(Path.Combine(root, "after.txt"));
        await Refresh();
        Check(IndexStore.Load(store, [root], default)!.Directories[0].Entries.Any(entry => entry.Name == "after.txt"),
            "An offline change still reaches the snapshot on the next start");
    }

    private static async Task RealIndex(string workspace)
    {
        var root = Path.Combine(workspace, "root");
        var external = Path.Combine(workspace, "external");
        Directory.CreateDirectory(root);
        Directory.CreateDirectory(external);
        Write(Path.Combine(root, "공유용", "월별연구계획_20261019", "descendant.txt"));
        Write(Path.Combine(root, "X공유용", "월별연구계획_20261019.txt"));
        Write(Path.Combine(root, "공유용X", "월별연구계획_20261019.txt"));
        Write(Path.Combine(root, "notes", "meeting notes 2026.txt"));
        Write(Path.Combine(root, "hidden-system.txt"));
        File.SetAttributes(Path.Combine(root, "hidden-system.txt"), FileAttributes.Hidden | FileAttributes.System);
        var longFile = Path.Combine(root, new string('a', 70), new string('b', 70), new string('c', 70),
            new string('d', 70), "long-target.txt");
        Write(longFile);
        Check(longFile.Length > 260, "Long-path fixture actually exceeds MAX_PATH");
        Write(Path.Combine(external, "do-not-follow.txt"));
        var junction = Path.Combine(root, "linked-outside");
        await Junction(junction, external);
        var denied = Path.Combine(root, "denied");
        Write(Path.Combine(denied, "unreadable-secret.txt"));
        var deniedInfo = new DirectoryInfo(denied);
        var originalAcl = deniedInfo.GetAccessControl().GetSecurityDescriptorBinaryForm();
        var restrictedAcl = deniedInfo.GetAccessControl();
        using var identity = WindowsIdentity.GetCurrent();
        restrictedAcl.AddAccessRule(new FileSystemAccessRule(
            identity.User!, FileSystemRights.ListDirectory, AccessControlType.Deny));
        deniedInfo.SetAccessControl(restrictedAcl);
        var store = Path.Combine(root, "owned.index");
        try
        {
            Throws<UnauthorizedAccessException>(() => Directory.GetFileSystemEntries(denied),
                "Denied fixture actually denies enumeration");
            var builder = new IndexBuilder([root], store);
            var index = builder.Build(CancellationToken.None);
            Check(index.DeniedPaths.Contains(denied, StringComparer.OrdinalIgnoreCase), "Denied directory recorded");
            Check(index.Search(SearchQuery.Parse("hidden-system"), [], 9, true, CancellationToken.None).Count == 1,
                "Hidden and system entries included");
            Check(index.Search(SearchQuery.Parse("long-target"), [], 9, true, CancellationToken.None)[0].FullPath
                == longFile, "Long path indexed without truncation");
            Check(index.Search(SearchQuery.Parse("linked-outside"), [], 9, true, CancellationToken.None).Count == 1,
                "Reparse point itself indexed");
            Check(index.Search(SearchQuery.Parse("do-not-follow"), [], 9, true, CancellationToken.None).Count == 0,
                "Reparse point not descended");
            StoreRoundTrip(store, root, index);

            using var backend = new IndependentSearchBackend([root, root.ToUpperInvariant(), Path.Combine(root, "notes")], store);
            Check(backend.IsAvailable && !backend.IsReady, "Available distinct from initial ready");
            using var initial = new Observation(backend, () => backend.IsReady, true);
            var buildClock = Stopwatch.StartNew();
            await backend.BuildOrLoadAsync().WaitAsync(Deadline);
            await initial.Completion.Task.WaitAsync(Deadline);
            Check(backend.Stats.SnapshotLoaded && backend.Stats.DeniedDirectories == 1, "Snapshot loaded with denied coverage");
            Check(backend.LastError is null && backend.Stats.BuiltUtc.Kind == DateTimeKind.Utc, "Ready engine diagnostics");
            Check(backend.Stats.Entries == index.Count, "Overlapping roots deduplicated");
            Console.WriteLine($"METRIC fixture_entries={backend.Stats.Entries} denied={backend.Stats.DeniedDirectories} load_reconcile_ms={buildClock.Elapsed.TotalMilliseconds:F3} snapshot_bytes={new FileInfo(store).Length}");
            const string text = "공유용/월별연구계획_20261019";
            var all = backend.QueryAll(SearchQuery.Parse(text));
            var anchors = await backend.QueryAsync(text, [], 20, CancellationToken.None);
            Check(all.Count == 3 && anchors.Count == 2, "QueryAll descendants versus popup anchors");
            Check(anchors[0].IsDirectory && anchors[0].FullPath.Contains(@"\공유용\"), "Exact Korean ancestor ranks first");
            Check(backend.QueryAll(SearchQuery.Parse("owned.index")).Count == 0, "Store excluded from own index");
            Check(!Directory.EnumerateFiles(root, "owned.index.*.tmp").Any(), "No snapshot temporary leak");

            using var canceled = new CancellationTokenSource();
            canceled.Cancel();
            await ThrowsAsync<OperationCanceledException>(() => backend.QueryAsync("notes", [], 10, canceled.Token),
                "Backend query cancellation");
            Throws<OperationCanceledException>(() => backend.QueryAll(SearchQuery.Parse("notes"), canceled.Token),
                "Backend QueryAll cancellation");
            await WatcherChanges(backend, root, workspace);
            await OverflowRecovery(backend, root);

            backend.Dispose();
            Check(!backend.IsAvailable && !backend.IsReady, "Disposed backend no longer available");
            Throws<ObjectDisposedException>(() => backend.QueryAll(SearchQuery.Parse("notes")), "Disposed query rejected");
            Write(Path.Combine(root, "offline-created.txt"));
            File.Delete(Path.Combine(root, "hidden-system.txt"));
            Directory.Move(Path.Combine(root, "notes"), Path.Combine(root, "offline-renamed"));
            using var restarted = new IndependentSearchBackend([root], store);
            using var cached = new Observation(restarted, () =>
                restarted.IsReady && restarted.Stats.SnapshotLoaded
                && !Has(restarted, "offline-created.txt") && Has(restarted, "hidden-system")
                && restarted.QueryAll(SearchQuery.Parse("notes/meeting")).Count == 1);
            using var rescanned = new Observation(restarted, () =>
                Has(restarted, "offline-created.txt") && !Has(restarted, "hidden-system")
                && restarted.QueryAll(SearchQuery.Parse("meeting notes")).Any(hit => hit.FullPath.Contains("offline-renamed")),
                true);
            await restarted.BuildOrLoadAsync().WaitAsync(Deadline);
            await cached.Completion.Task.WaitAsync(Deadline);
            Check(cached.Completion.Task.IsCompletedSuccessfully, "Ready cached snapshot visible before reconciliation");
            await rescanned.Completion.Task.WaitAsync(Deadline);
            Check(restarted.Stats.SnapshotLoaded, "Restart loaded snapshot before offline reconciliation");
            Check(!restarted.QueryAll(SearchQuery.Parse("notes/meeting")).Any(), "Offline directory rename removes old subtree");
            Check(restarted.QueryAll(SearchQuery.Parse("offline-renamed/meeting")).Count == 1,
                "Offline directory rename adds new subtree");
            Check(!Directory.EnumerateFiles(root, "owned.index.*.tmp").Any(), "No temporary leak after restart");
            await DisposeFromNotification(restarted, root);

            using var neverStarted = new IndependentSearchBackend([root], Path.Combine(workspace, "canceled.index"));
            await ThrowsAsync<OperationCanceledException>(() => neverStarted.BuildOrLoadAsync(canceled.Token),
                "Initial build cancellation");
            Check(!File.Exists(Path.Combine(workspace, "canceled.index")), "Canceled initial build leaves no store");
        }
        finally
        {
            var restoredAcl = deniedInfo.GetAccessControl();
            restoredAcl.SetSecurityDescriptorBinaryForm(originalAcl, AccessControlSections.Access);
            deniedInfo.SetAccessControl(restoredAcl);
            Directory.Delete(junction);
        }
    }

    private static async Task DeniedReconciliation(string workspace)
    {
        var root = Path.Combine(workspace, "denied-reconcile");
        var denied = Path.Combine(root, "restricted");
        var oldFile = Path.Combine(denied, "nested", "preserved-needle.txt");
        var store = Path.Combine(workspace, "denied-reconcile.index");
        Write(oldFile);
        var builder = new IndexBuilder([root], store);
        var original = builder.Build(CancellationToken.None);
        IndexStore.Save(store, [root], original, CancellationToken.None);
        var info = new DirectoryInfo(denied);
        var originalAcl = info.GetAccessControl().GetSecurityDescriptorBinaryForm();
        var restrictedAcl = info.GetAccessControl();
        using var identity = WindowsIdentity.GetCurrent();
        restrictedAcl.AddAccessRule(new FileSystemAccessRule(
            identity.User!, FileSystemRights.ListDirectory, AccessControlType.Deny));
        using var backend = new IndependentSearchBackend([root], store, TimeSpan.FromMilliseconds(500));
        using var initial = new Observation(backend, () => backend.IsReady, true);
        await backend.BuildOrLoadAsync().WaitAsync(Deadline);
        await initial.Completion.Task.WaitAsync(Deadline);
        Check(Has(backend, "preserved-needle"), "Initially accessible descendant is searchable");
        try
        {
            using (var revoked = new Observation(backend, () => !Has(backend, "preserved-needle")
                && backend.DeniedPaths.Contains(denied, StringComparer.OrdinalIgnoreCase)))
            {
                info.SetAccessControl(restrictedAcl);
                await revoked.Completion.Task.WaitAsync(Deadline);
            }
            Throws<UnauthorizedAccessException>(() => Directory.GetFileSystemEntries(denied),
                "Reconciliation fixture denies enumeration");
            Check(!Has(backend, "preserved-needle"), "Permission change removes inaccessible descendants");
            bool HasIn(FileIndex index, string text) =>
                index.Search(SearchQuery.Parse(text), [], 10, true, CancellationToken.None).Count > 0;
            var reconciled = builder.Reconcile([denied], CancellationToken.None);
            Check(!HasIn(reconciled, "preserved-needle") && reconciled.DeniedPaths.Contains(denied, StringComparer.OrdinalIgnoreCase),
                "Denied subtree refresh removes previously searchable descendants");
            var rebuilt = new IndexBuilder([root], store, snapshot: original).Build(CancellationToken.None);
            Check(!HasIn(rebuilt, "preserved-needle") && rebuilt.DeniedPaths.Contains(denied, StringComparer.OrdinalIgnoreCase),
                "Full rebuild removes cached inaccessible descendants");
            using (var cached = new IndependentSearchBackend([root], store))
            using (var rescan = new Observation(cached, () => cached.IsReady, true))
            {
                await cached.BuildOrLoadAsync().WaitAsync(Deadline);
                await rescan.Completion.Task.WaitAsync(Deadline);
                Check(cached.Stats.SnapshotLoaded && !Has(cached, "preserved-needle")
                    && cached.DeniedPaths.Contains(denied, StringComparer.OrdinalIgnoreCase),
                    "Startup reconciliation removes cached descendants when access is denied");
            }

            var watcher = (IndexWatcher)typeof(IndependentSearchBackend)
                .GetField("_watcher", BindingFlags.Instance | BindingFlags.NonPublic)!.GetValue(backend)!;
            var native = (List<FileSystemWatcher>)typeof(IndexWatcher)
                .GetField("_watchers", BindingFlags.Instance | BindingFlags.NonPublic)!.GetValue(watcher)!;
            foreach (var item in native)
                item.EnableRaisingEvents = false;
            using var recovered = new Observation(backend, () => Has(backend, "preserved-needle")
                && !backend.DeniedPaths.Contains(denied, StringComparer.OrdinalIgnoreCase));
            var restoredAcl = info.GetAccessControl();
            restoredAcl.SetSecurityDescriptorBinaryForm(originalAcl, AccessControlSections.Access);
            info.SetAccessControl(restoredAcl);
            await recovered.Completion.Task.WaitAsync(Deadline);
            Check(Has(backend, "preserved-needle"),
                "Denied subtree is retried after access returns without a watcher event or file change");
        }
        finally
        {
            var restoredAcl = info.GetAccessControl();
            restoredAcl.SetSecurityDescriptorBinaryForm(originalAcl, AccessControlSections.Access);
            info.SetAccessControl(restoredAcl);
        }
    }

    private static async Task DeniedRootRecoveryKeepsHealthyWatcher(string workspace)
    {
        var healthy = Path.Combine(workspace, "healthy-watch-root");
        var denied = Path.Combine(workspace, "denied-watch-root");
        Write(Path.Combine(healthy, "healthy-before.txt"));
        Write(Path.Combine(denied, "recovered-root-file.txt"));
        var info = new DirectoryInfo(denied);
        var originalAcl = info.GetAccessControl().GetSecurityDescriptorBinaryForm();
        var restrictedAcl = info.GetAccessControl();
        using var identity = WindowsIdentity.GetCurrent();
        restrictedAcl.AddAccessRule(new FileSystemAccessRule(
            identity.User!, FileSystemRights.ListDirectory, AccessControlType.Deny));
        info.SetAccessControl(restrictedAcl);
        try
        {
            using var backend = new IndependentSearchBackend([healthy, denied],
                Path.Combine(workspace, "root-recovery.index"), TimeSpan.FromSeconds(3));
            await backend.BuildOrLoadAsync().WaitAsync(Deadline);
            Check(backend.DeniedPaths.Contains(denied, StringComparer.OrdinalIgnoreCase),
                "Inaccessible root is queued for recovery");
            var watcher = (IndexWatcher)typeof(IndependentSearchBackend)
                .GetField("_watcher", BindingFlags.Instance | BindingFlags.NonPublic)!.GetValue(backend)!;
            var native = (List<FileSystemWatcher>)typeof(IndexWatcher)
                .GetField("_watchers", BindingFlags.Instance | BindingFlags.NonPublic)!.GetValue(watcher)!;
            // Model a root whose native watcher could not be opened while access was denied.
            var unavailable = native.FirstOrDefault(item => item.Path.Equals(denied, StringComparison.OrdinalIgnoreCase));
            if (unavailable is not null)
            {
                native.Remove(unavailable);
                unavailable.Dispose();
            }
            using var recovered = new Observation(backend, () => Has(backend, "recovered-root-file")
                && Has(backend, "healthy-during-recovery")
                && !backend.DeniedPaths.Contains(denied, StringComparer.OrdinalIgnoreCase));
            var restoredAcl = info.GetAccessControl();
            restoredAcl.SetSecurityDescriptorBinaryForm(originalAcl, AccessControlSections.Access);
            info.SetAccessControl(restoredAcl);
            Write(Path.Combine(healthy, "healthy-during-recovery.txt"));
            await recovered.Completion.Task.WaitAsync(Deadline);
            Check(Has(backend, "healthy-during-recovery"), "Healthy root change remains searchable during root recovery");
            using var later = new Observation(backend, () => Has(backend, "healthy-after-recovery")
                && Has(backend, "denied-after-recovery"));
            Write(Path.Combine(healthy, "healthy-after-recovery.txt"));
            Write(Path.Combine(denied, "denied-after-recovery.txt"));
            await later.Completion.Task.WaitAsync(Deadline);
            Check(Has(backend, "healthy-after-recovery") && Has(backend, "denied-after-recovery"),
                "Both roots continue to detect new files after access is restored");
        }
        finally
        {
            var restoredAcl = info.GetAccessControl();
            restoredAcl.SetSecurityDescriptorBinaryForm(originalAcl, AccessControlSections.Access);
            info.SetAccessControl(restoredAcl);
        }
    }

    private static async Task UnwritableStore(string workspace)
    {
        var root = Path.Combine(workspace, "unwritable-store-root");
        Write(Path.Combine(root, "store-failure-initial.txt"));
        var store = Directory.CreateDirectory(Path.Combine(workspace, "store-is-directory")).FullName;
        using var backend = new IndependentSearchBackend([root], store);
        await backend.BuildOrLoadAsync().WaitAsync(Deadline);
        Check(backend.IsReady && backend.LastError is not null && Has(backend, "store-failure-initial"),
            "Cache write failure leaves the in-memory index available");
        using var observed = new Observation(backend, () => Has(backend, "store-failure-later"));
        Write(Path.Combine(root, "store-failure-later.txt"));
        await observed.Completion.Task.WaitAsync(Deadline);
        Check(backend.IsReady && Has(backend, "store-failure-later"),
            "Watcher continues updating after a cache write failure");
    }

    private static void StoreRoundTrip(string store, string root, FileIndex index)
    {
        IndexStore.Save(store, [root], index, CancellationToken.None);
        var saved = File.ReadAllBytes(store);
        var loaded = IndexStore.Load(store, [root], CancellationToken.None);
        Check(loaded is not null && loaded.Count == index.Count && loaded.BuiltUtc == index.BuiltUtc,
            "Snapshot round-trip metadata");
        Check(loaded!.DeniedPaths.SequenceEqual(index.DeniedPaths), "Snapshot round-trip denied paths");
        var query = SearchQuery.Parse("공유용/월별연구계획_20261019");
        Check(loaded.Search(query, [], 50, false, CancellationToken.None).SequenceEqual(
            index.Search(query, [], 50, false, CancellationToken.None)), "Snapshot round-trip results");
        Check(IndexStore.Load(store, [root + "-other"], CancellationToken.None) is null, "Snapshot root scope validated");
        var corrupt = saved.ToArray();
        corrupt[corrupt.Length / 2] ^= 0x40;
        File.WriteAllBytes(store, corrupt);
        Check(IndexStore.Load(store, [root], CancellationToken.None) is null, "Corrupt checksum rejected");
        File.WriteAllBytes(store, saved[..^17]);
        Check(IndexStore.Load(store, [root], CancellationToken.None) is null, "Truncated store rejected");
        corrupt = saved.ToArray();
        BinaryPrimitives.WriteInt32LittleEndian(corrupt.AsSpan(4), 999);
        SHA256.HashData(corrupt.AsSpan(0, corrupt.Length - 32), corrupt.AsSpan(corrupt.Length - 32));
        File.WriteAllBytes(store, corrupt);
        Check(IndexStore.Load(store, [root], CancellationToken.None) is null, "Valid checksum unsupported version rejected");
        corrupt = saved.ToArray();
        BinaryPrimitives.WriteInt32LittleEndian(corrupt.AsSpan(16), -1); // configured root count
        SHA256.HashData(corrupt.AsSpan(0, corrupt.Length - 32), corrupt.AsSpan(corrupt.Length - 32));
        File.WriteAllBytes(store, corrupt);
        Check(IndexStore.Load(store, [root], CancellationToken.None) is null, "Malformed counts fall back to rebuilding the snapshot");
        File.WriteAllBytes(store, saved);
        using var canceled = new CancellationTokenSource();
        canceled.Cancel();
        Throws<OperationCanceledException>(() => IndexStore.Save(store, [root], index, canceled.Token),
            "Atomic save cancellation");
        Check(File.ReadAllBytes(store).SequenceEqual(saved), "Canceled save preserves previous store");
        Check(!Directory.EnumerateFiles(root, "owned.index.*.tmp").Any(), "Canceled save removes temporary file");
        Throws<OperationCanceledException>(() => IndexStore.Load(store, [root], canceled.Token),
            "Snapshot load cancellation");
    }

    private static async Task WatcherChanges(IndependentSearchBackend backend, string root, string workspace)
    {
        var file = Path.Combine(root, "watch-created.txt");
        var latency = Stopwatch.StartNew();
        using (var observed = new Observation(backend, () => Has(backend, "watch-created.txt")))
        {
            Write(file);
            await observed.Completion.Task.WaitAsync(Deadline);
        }
        Console.WriteLine($"METRIC watcher_create_ms={latency.Elapsed.TotalMilliseconds:F3}");
        Check(Has(backend, "watch-created.txt"), "Watcher file create");
        var renamed = Path.Combine(root, "watch-renamed.txt");
        using (var observed = new Observation(backend, () => Has(backend, "watch-renamed.txt") && !Has(backend, "watch-created.txt")))
        {
            File.Move(file, renamed);
            await observed.Completion.Task.WaitAsync(Deadline);
        }
        Check(!Has(backend, "watch-created.txt") && Has(backend, "watch-renamed.txt"), "Watcher file rename");
        using (var observed = new Observation(backend, () => !Has(backend, "watch-renamed.txt")))
        {
            File.Delete(renamed);
            await observed.Completion.Task.WaitAsync(Deadline);
        }
        Check(!Has(backend, "watch-renamed.txt"), "Watcher file delete");

        var directory = Path.Combine(root, "watch-tree");
        using (var observed = new Observation(backend, () => Has(backend, "watch-tree") && Has(backend, "deep-child.txt")))
        {
            Write(Path.Combine(directory, "nested", "deep-child.txt"));
            await observed.Completion.Task.WaitAsync(Deadline);
        }
        Check(backend.QueryAll(SearchQuery.Parse("watch-tree/nested")).Count == 2, "Watcher directory create with subtree");
        var newDirectory = Path.Combine(root, "watch-moved");
        using (var observed = new Observation(backend, () =>
            backend.QueryAll(SearchQuery.Parse("watch-moved/nested")).Count == 2 && !Has(backend, "watch-tree")))
        {
            Directory.Move(directory, newDirectory);
            await observed.Completion.Task.WaitAsync(Deadline);
        }
        Check(!backend.QueryAll(SearchQuery.Parse("watch-tree/nested")).Any(), "Watcher directory rename removes old subtree");
        var caseDirectory = Path.Combine(root, "WATCH-MOVED");
        using (var observed = new Observation(backend, () =>
            backend.QueryAll(SearchQuery.Parse("deep-child.txt")).Any(hit => hit.FullPath.Contains("WATCH-MOVED", StringComparison.Ordinal))))
        {
            Directory.Move(newDirectory, caseDirectory);
            await observed.Completion.Task.WaitAsync(Deadline);
        }
        Check(backend.QueryAll(SearchQuery.Parse("deep-child.txt")).Single().FullPath.Contains("WATCH-MOVED", StringComparison.Ordinal),
            "Case-only directory rename updates stored paths");
        using (var observed = new Observation(backend, () => !Has(backend, "watch-moved") && !Has(backend, "deep-child.txt")))
        {
            Directory.Delete(caseDirectory, true);
            await observed.Completion.Task.WaitAsync(Deadline);
        }
        Check(!Has(backend, "deep-child.txt"), "Watcher directory deletion removes entire subtree");

        var incoming = Path.Combine(workspace, "incoming");
        Write(Path.Combine(incoming, "nested", "move-in-child.txt"));
        var destination = Path.Combine(root, "moved-inside");
        using (var observed = new Observation(backend, () => Has(backend, "move-in-child.txt")))
        {
            Directory.Move(incoming, destination);
            await observed.Completion.Task.WaitAsync(Deadline);
        }
        Check(backend.QueryAll(SearchQuery.Parse("moved-inside/nested")).Count == 2, "Populated subtree moved into watched root");
        using (var observed = new Observation(backend, () => !Has(backend, "move-in-child.txt")))
        {
            Directory.Move(destination, incoming);
            await observed.Completion.Task.WaitAsync(Deadline);
        }
        Check(!Has(backend, "move-in-child.txt"), "Subtree moved outside root removed");
    }

    private static async Task OverflowRecovery(IndependentSearchBackend backend, string root)
    {
        var watcher = (IndexWatcher)typeof(IndependentSearchBackend)
            .GetField("_watcher", BindingFlags.Instance | BindingFlags.NonPublic)!.GetValue(backend)!;
        var native = (List<FileSystemWatcher>)typeof(IndexWatcher)
            .GetField("_watchers", BindingFlags.Instance | BindingFlags.NonPublic)!.GetValue(watcher)!;
        foreach (var item in native)
            item.EnableRaisingEvents = false;
        var before = backend.Stats.Overflows;
        using (var observed = new Observation(backend, () =>
            backend.Stats.Overflows > before && Has(backend, "overflow-recovered.txt"), true))
        {
            Write(Path.Combine(root, "overflow-recovered.txt"));
            typeof(IndexWatcher).GetMethod("OnError", BindingFlags.Instance | BindingFlags.NonPublic)!
                .Invoke(watcher, [watcher, new ErrorEventArgs(new InternalBufferOverflowException("Injected dropped event"))]);
            await observed.Completion.Task.WaitAsync(Deadline);
        }
        Check(backend.Stats.Overflows == before + 1 && Has(backend, "overflow-recovered.txt"),
            "Overflow invalidates snapshot and rescans dropped changes");
        using (var observed = new Observation(backend, () => Has(backend, "after-overflow.txt")))
        {
            Write(Path.Combine(root, "after-overflow.txt"));
            await observed.Completion.Task.WaitAsync(Deadline);
        }
        Check(Has(backend, "after-overflow.txt"), "Native watchers rearmed after error");
    }

    private static async Task DisposeFromNotification(IndependentSearchBackend backend, string root)
    {
        var completed = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var disposing = 0;
        EventHandler callback = (_, _) =>
        {
            if (Interlocked.Exchange(ref disposing, 1) != 0)
                return;
            backend.Dispose();
            completed.TrySetResult();
        };
        backend.IndexChanged += callback;
        try
        {
            Write(Path.Combine(root, "dispose-notification.txt"));
            await completed.Task.WaitAsync(Deadline);
            Check(!backend.IsReady, "Dispose joins worker without subscriber self-deadlock");
        }
        finally
        {
            backend.IndexChanged -= callback;
        }
    }

    private static async Task Junction(string path, string target)
    {
        var info = new ProcessStartInfo("cmd.exe") { UseShellExecute = false, CreateNoWindow = true };
        foreach (var argument in new[] { "/d", "/c", "mklink", "/J", path, target })
            info.ArgumentList.Add(argument);
        using var process = Process.Start(info)!;
        await process.WaitForExitAsync().WaitAsync(Deadline);
        Check(process.ExitCode == 0 && (File.GetAttributes(path) & FileAttributes.ReparsePoint) != 0,
            "Real unprivileged junction fixture");
    }

    private static void ScopeExclusions(string workspace)
    {
        var root = Directory.CreateDirectory(Path.Combine(workspace, "scope")).FullName;
        var appData = Path.Combine(root, "Users", "alice", "AppData");
        Write(Path.Combine(appData, "Local", "cache-entry.bin"));
        Write(Path.Combine(root, "Users", "alice", "Documents", "scope-report.txt"));
        Write(Path.Combine(root, "Win", "System32", "scope-kernel.dll"));
        var builder = new IndexBuilder([root], Path.Combine(workspace, "scope.index"),
            new IndexScope([Path.Combine(root, "Win")], Path.Combine(root, "Users")));
        var index = builder.Build(CancellationToken.None);
        int Count(FileIndex snapshot, string text) =>
            snapshot.Search(SearchQuery.Parse(text), [], int.MaxValue, false, CancellationToken.None).Count;
        Check(Count(index, "scope-report.txt") == 1 && Count(index, "AppData") == 1 && Count(index, "Win") >= 1,
            "Excluded folders stay findable by name");
        Check(Count(index, "cache-entry.bin") == 0 && Count(index, "scope-kernel.dll") == 0 && Count(index, "System32") == 0,
            "Contents of AppData and system folders are not indexed");
        var added = Path.Combine(appData, "Local", "late-cache.bin");
        Write(added);
        Check(builder.IsExcluded(added) && !builder.IsExcluded(Path.Combine(root, "Users", "alice", "Documents", "new.txt")),
            "Changes inside excluded folders are ignored by the watcher");
        index = builder.Reconcile([added, appData], CancellationToken.None);
        Check(Count(index, "late-cache.bin") == 0 && Count(index, "AppData") == 1 && Count(index, "scope-report.txt") == 1,
            "Reconciling an excluded folder keeps its contents out");
        var nested = new IndexScope([Path.Combine(root, "Win")], Path.Combine(root, "Users"))
            .Without([Path.Combine(appData, "Local"), Path.Combine(root, "Win", "System32")]);
        Check(!nested.IsInsideSkipped(Path.Combine(appData, "Local", "x.txt"))
            && !nested.IsInsideSkipped(Path.Combine(root, "Win", "System32", "x.dll")),
            "An index root inside an excluded folder is still indexed");
    }

    private static bool Has(IndependentSearchBackend backend, string text) =>
        backend.QueryAll(SearchQuery.Parse(text)).Count > 0;

    private static void Write(string path)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        File.WriteAllText(path, "fixture");
    }

    private static void Check(bool condition, string description)
    {
        if (!condition)
            throw new InvalidOperationException(description);
        Interlocked.Increment(ref _assertions);
    }

    private static void Throws<T>(Action action, string description) where T : Exception
    {
        try { action(); }
        catch (T) { Check(true, description); return; }
        throw new InvalidOperationException(description);
    }

    private static async Task ThrowsAsync<T>(Func<Task> action, string description) where T : Exception
    {
        try { await action().WaitAsync(Deadline); }
        catch (T) { Check(true, description); return; }
        throw new InvalidOperationException(description);
    }

    private sealed class Observation : IDisposable
    {
        private readonly IndependentSearchBackend _backend;
        private readonly bool _rescan;
        private readonly EventHandler _handler;
        internal TaskCompletionSource Completion { get; } = new(TaskCreationOptions.RunContinuationsAsynchronously);

        internal Observation(IndependentSearchBackend backend, Func<bool> predicate, bool rescan = false)
        {
            _backend = backend;
            _rescan = rescan;
            _handler = (_, _) =>
            {
                try
                {
                    if (predicate())
                        Completion.TrySetResult();
                }
                catch (Exception error) { Completion.TrySetException(error); }
            };
            if (rescan)
                backend.RescanCompleted += _handler;
            else
                backend.IndexChanged += _handler;
        }

        public void Dispose()
        {
            if (_rescan)
                _backend.RescanCompleted -= _handler;
            else
                _backend.IndexChanged -= _handler;
        }
    }
}

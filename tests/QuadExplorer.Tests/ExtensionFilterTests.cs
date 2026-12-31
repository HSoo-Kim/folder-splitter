using QuadExplorer;
using System.Globalization;
using System.Text.Json;

internal static class ExtensionFilterTests
{
    public static readonly (string Name, Action Run)[] Cases =
    [
        ("folder queries combine repeated extension clauses and AND name fragments", QueryExamples),
        ("deterministic folder query mutations agree with a typed-entry oracle", QueryRattle),
        ("folder filter formatting roundtrips literal suffixes and no-extension", EncodedSuffixes),
        ("extension inventory counts file suffixes independently of query", Inventory),
        ("extension presets normalize nulls, invalid entries and duplicates without mutation", PresetNormalization),
        ("extension presets enforce name, catalog and suffix limits", PresetLimits),
        ("extension presets roundtrip as shared preferences without profiles or secrets", PresetRoundtrip)
    ];

    // The expected suffixes are fixture data, not derived by the filter or inventory implementation.
    private static readonly (string Name, bool Directory, string? Extension)[] Entries =
    [
        ("분기 보고 최종.PDF", false, "pdf"),
        ("보고 분기.PpT", false, "ppt"),
        ("분기_보고.pptx", false, "pptx"),
        ("분기 보고.csv", false, "csv"),
        ("분기 PDF 초안.txt", false, "txt"),
        ("보고서.pdf", false, "pdf"),
        ("분기 보고.PDF", true, null),
        ("분기 보고.csv", true, null),
        ("draft.PDFf", false, "pdff"),
        ("draft.tar.GZ", false, "gz"),
        ("draft.pdf.txt", false, "txt"),
        ("draft.pdf.", false, ""),
        ("draft", true, null),
        ("draft", false, ""),
        (".env", false, ""),
        (".env.LOCAL", false, "local"),
        ("회계.보고,최종", false, "보고,최종"),
        ("회계.보고 최종", false, "보고 최종"),
        ("Units.k", false, "k"),
        ("Units.K", false, "k")
    ];

    private static void QueryExamples()
    {
        AssertQuery("  분기  ext:.PDF,pptx -ext:csv  보고  ", ["분기", "보고"], ["pdf", "pptx"], ["csv"]);
        AssertQuery("ext:pdf ext:ppt", [], ["pdf", "ppt"], []);
        AssertQuery("ext:pdf,ppt,pptx -ext:PDF", [], ["pdf", "ppt", "pptx"], ["pdf"]);
        AssertQuery("ext:csv -ext:csv", [], ["csv"], ["csv"]);
        AssertQuery("-ext:csv", [], [], ["csv"]);
        AssertQuery("ext:.", [], [""], []);
        AssertQuery("-ext:.", [], [], [""]);
        AssertQuery("ext:k", [], ["k"], []);
        AssertQuery("분기  보고", ["분기", "보고"], [], []);
        AssertQuery("", [], [], []);
    }

    private enum Kind { Fragment, Include, Exclude }

    private static void QueryRattle()
    {
        const int seed = 0x5e7f17;
        var random = new Random(seed);
        string[] suffixes = ["pdf", "ppt", "pptx", "csv", "txt", "local", "gz", ""];
        string[] words = ["분기", "보고", "draft", "pdf", "최종", "missing"];
        var clauses = new List<(Kind Kind, string Value)>();
        for (int step = 0; step < 240; step++)
        {
            string suffix = suffixes[random.Next(suffixes.Length)];
            switch (random.Next(7))
            {
                case 0: clauses.Add((Kind.Fragment, words[random.Next(words.Length)])); break;
                case 1: clauses.Add((Kind.Include, suffix)); break;
                case 2: clauses.Add((Kind.Exclude, suffix)); break;
                case 3: clauses.Add((Kind.Include, suffix)); clauses.Add((Kind.Exclude, suffix)); break;
                case 4: if (clauses.Count > 0) clauses.RemoveAt(random.Next(clauses.Count)); break;
                case 5: clauses.Clear(); break;
                case 6:
                    clauses.Add((Kind.Include, suffix));
                    clauses.Add((Kind.Include, suffixes[random.Next(suffixes.Length)]));
                    break;
            }

            // Build parser input separately from the expected sets; a dot is the textual empty-suffix marker.
            string query = string.Join("  ", clauses.Select(c => c.Kind switch
            {
                Kind.Include => "ext:" + RenderSuffix(c.Value.ToUpperInvariant()),
                Kind.Exclude => "-ext:" + RenderSuffix(c.Value),
                _ => c.Value
            }));
            AssertQuery(query, Values(Kind.Fragment), Values(Kind.Include), Values(Kind.Exclude), $"seed {seed}, step {step}");
        }
        string[] Values(Kind kind) => clauses.Where(c => c.Kind == kind).Select(c => c.Value).ToArray();
        static string RenderSuffix(string value) => value.Length == 0 ? "." : value;
    }

    private static void AssertQuery(string query, string[] fragments, string[] include, string[] exclude, string? trace = null)
    {
        var actual = FolderFilter.Parse(query);
        var expectedInclusions = new HashSet<string>(include, StringComparer.OrdinalIgnoreCase);
        var expectedExclusions = new HashSet<string>(exclude, StringComparer.OrdinalIgnoreCase);
        var comparer = CultureInfo.CurrentCulture.CompareInfo;
        foreach (var entry in Entries)
        {
            bool suffixMatches = entry.Extension is null
                ? expectedInclusions.Count == 0
                : (expectedInclusions.Count == 0 || expectedInclusions.Contains(entry.Extension))
                    && !expectedExclusions.Contains(entry.Extension);
            bool expected = suffixMatches && fragments.All(word => comparer.IndexOf(entry.Name, word, CompareOptions.IgnoreCase) >= 0);
            Equal(expected, actual.Matches(entry.Name, entry.Directory),
                $"{trace ?? "fixture"}, query '{query}', entry '{entry.Name}', directory={entry.Directory}");
        }
    }

    private static void EncodedSuffixes()
    {
        string query = FolderFilter.Format("한글 draft", ["", "Sheet,OLD", "text report", "%2C", "한", "   ", " leading ", "K"],
            ["CSV", "future, skip"]);
        var parsed = FolderFilter.Parse(query);
        Equal("한글 draft", parsed.NameText);
        SetEqual(["", "sheet,old", "text report", "%2c", "한", "   ", " leading ", "k"], parsed.Includes);
        SetEqual(["csv", "future, skip"], parsed.Excludes);
        Equal(true, parsed.Matches("DRAFT-한글.SHEET,OLD", false));
        Equal(true, parsed.Matches("한글 draft.%2C", false));
        Equal(true, parsed.Matches("한글 draft.k", false));
        Equal(true, parsed.Matches("한글 draft.K", false));
        Equal(false, parsed.Matches("한글 draft.sheet", false));
        Equal(false, parsed.Matches("한글 draft.sheet,old", true));

        var manual = FolderFilter.Parse("ext:a%20b,c%2cd,%252C,%ED%95%9C,. -ext:c%2Cd");
        SetEqual(["a b", "c,d", "%2c", "한", ""], manual.Includes);
        SetEqual(["c,d"], manual.Excludes);
        Equal(true, manual.Matches("item.A B", false));
        Equal(false, manual.Matches("item.C,D", false));
    }

    private static void Inventory()
    {
        var inventory = new ExtensionInventory();
        foreach (var item in Entries)
            if (!item.Directory) inventory.Add(item.Name);

        var groups = Entries.Where(item => item.Extension is not null).GroupBy(item => item.Extension!);
        Equal(Entries.Count(item => !item.Directory), inventory.Total);
        Equal(groups.Count(), inventory.Counts.Count);
        foreach (var group in groups)
            Equal(group.Count(), inventory.Counts[group.Key], $"suffix '{group.Key}'");
    }

    private static void PresetNormalization()
    {
        Equal(0, new SessionState().ExtensionPresets.Count);
        Equal(0, SessionStore.Normalize(new SessionState { ExtensionPresets = null! }).ExtensionPresets.Count);
        string[] suffixes = ["PDF", null!, ".bad", "bad.dot", "bad/path", "bad\\path", "bad\tvalue", "pDf", "", "", " Comma, Suffix ", " "];
        var before = suffixes.ToArray();
        var state = new SessionState
        {
            ExtensionPresets =
            [
                null!, new(null!, ["pdf"]), new("Missing", null!), new("Empty", []), new("   ", ["pdf"]),
                new("Line\nBreak", ["pdf"]), new("Docs", [".invalid"]), new(" Docs ", suffixes),
                new("docs", ["txt"]), new("그래프", ["PPTX"])
            ]
        };
        var normalized = SessionStore.Normalize(state);
        Sequence(["Docs", "그래프"], normalized.ExtensionPresets.Select(p => p.Name));
        Sequence(["pdf", "", " comma, suffix ", " "], normalized.ExtensionPresets[0].Extensions);
        Sequence(["pptx"], normalized.ExtensionPresets[1].Extensions);
        Sequence(before, suffixes);
        suffixes[0] = "changed";
        Equal("pdf", normalized.ExtensionPresets[0].Extensions[0]);
        Equal(JsonSerializer.Serialize(normalized.ExtensionPresets), JsonSerializer.Serialize(SessionStore.Normalize(normalized).ExtensionPresets));
    }

    private static void PresetLimits()
    {
        string name = new('N', 48);
        string[] extensions = Enumerable.Range(0, 270).Select(i => $"e{i}").ToArray();
        var catalog = new List<ExtensionPreset>
        {
            new(name + "X", ["pdf"]), new(name, [null!, "E0", .. extensions]), new(name.ToLowerInvariant(), ["txt"])
        };
        for (int i = 1; i <= 33; i++) catalog.Add(new($"Preset {i}", ["pdf"]));
        var normalized = SessionStore.Normalize(new SessionState { ExtensionPresets = catalog }).ExtensionPresets;
        Equal(32, normalized.Count);
        Equal(name, normalized[0].Name);
        Sequence(extensions.Take(256), normalized[0].Extensions);
        Equal("Preset 31", normalized[^1].Name);

        ExtensionPreset? Validate(ExtensionPreset preset) => SessionStore.NormalizeExtensionPreset(preset, rejectInvalid: true);
        Equal<int?>(256, Validate(new(name, extensions[..256]))?.Extensions.Length);
        Equal<ExtensionPreset?>(null, Validate(new(name, extensions[..257])));
        Equal<ExtensionPreset?>(null, Validate(new(name + "X", ["pdf"])));
        Equal<ExtensionPreset?>(null, Validate(new(name, ["pdf", " .bad"])));
        Sequence(["", " pdf", "sheet, old"], Validate(new(name, ["", " PDF", "Sheet, Old", ""]))!.Extensions);
    }

    private static void PresetRoundtrip()
    {
        var directory = Directory.CreateTempSubdirectory("QuadExplorer.ExtensionPresets-");
        try
        {
            string path = Path.Combine(directory.FullName, "session.json");
            File.WriteAllText(path, """{"Windows":[{}],"ExtensionPresets":null}""");
            Equal(0, SessionStore.Load(path).ExtensionPresets.Count);
            File.WriteAllText(path, """{"Windows":[{}]}""");
            Equal(0, SessionStore.Load(path).ExtensionPresets.Count);
            File.WriteAllText(path, """
                {"Windows":[{"Panes":[{"Tabs":["C:\\One"]}]},{"Panes":[{"Tabs":["C:\\Two"]}]}],
                 "LastActiveWindow":1,"Favorites":["C:\\Favorite"],
                 "ExtensionPresets":[null,{}, {"Name":" 자료 ","Extensions":["PDF",null,"","쉼표, 포함","%2C"],"Password":"sentinel-preset-secret"}],
                 "ServerProfiles":[{"Name":"sentinel-profile","Password":"sentinel-root-secret"}]}
                """);
            var loaded = SessionStore.Load(path, out var loadWarning);
            Equal<string?>(null, loadWarning);
            var projected = SessionStore.ProjectWindow(loaded, loaded.Windows[1]);
            SessionStore.Save(path, projected);
            var restored = SessionStore.Load(path, out var saveWarning);
            Equal<string?>(null, saveWarning);
            Equal("자료", restored.ExtensionPresets.Single().Name);
            Sequence(["pdf", "", "쉼표, 포함", "%2c"], restored.ExtensionPresets[0].Extensions);
            Equal(1, restored.LastActiveWindow);
            Equal(@"C:\One", restored.Windows[0].Panes[0].Tabs.Single());
            Equal(@"C:\Two", restored.Windows[1].Panes[0].Tabs.Single());
            Equal(@"C:\Favorite", restored.Favorites.Single());
            string json = File.ReadAllText(path);
            using var document = JsonDocument.Parse(json);
            Sequence(["Extensions", "Name"], document.RootElement.GetProperty("ExtensionPresets")[0]
                .EnumerateObject().Select(property => property.Name).Order(StringComparer.Ordinal));
            Equal(false, document.RootElement.TryGetProperty("ServerProfiles", out _));
            Equal(false, json.Contains("sentinel-", StringComparison.Ordinal));
        }
        finally
        {
            directory.Delete(recursive: true);
        }
    }

    private static void SetEqual(IEnumerable<string> expected, IReadOnlyList<string> actual)
    {
        var expectedSet = new HashSet<string>(expected, StringComparer.Ordinal);
        if (expectedSet.Count != actual.Count || !expectedSet.SetEquals(actual))
            throw new Exception($"Expected [{string.Join("; ", expectedSet)}]; got [{string.Join("; ", actual)}].");
    }

    private static void Sequence<T>(IEnumerable<T> expected, IEnumerable<T> actual)
    {
        if (!expected.SequenceEqual(actual))
            throw new Exception($"Expected [{string.Join("; ", expected)}]; got [{string.Join("; ", actual)}].");
    }

    private static void Equal<T>(T expected, T actual, string? context = null)
    {
        if (!EqualityComparer<T>.Default.Equals(expected, actual))
            throw new Exception($"Expected {expected}; got {actual}. {context}");
    }
}

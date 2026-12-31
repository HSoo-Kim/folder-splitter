namespace QuadExplorer;

// A tab keeps one editable query. The picker, chips and context commands all edit
// the same two sets, without changing the meaning of ordinary Ctrl+F fragments.
internal sealed class FolderFilter
{
    private readonly string[] fragments;
    private readonly HashSet<string>? included, excluded;
    internal string Text { get; }
    internal string NameText { get; }
    internal string[] Includes { get; }
    internal string[] Excludes { get; }
    internal bool HasExtensions => included != null || excluded != null;

    private FolderFilter(string text, string[] names, HashSet<string>? only, HashSet<string>? except)
    {
        Text = text;
        fragments = names;
        included = only;
        excluded = except;
        Includes = only?.ToArray() ?? [];
        Excludes = except?.ToArray() ?? [];
        NameText = HasExtensions ? string.Join(' ', names) : text;
    }

    private static readonly FolderFilter Empty = new("", [], null, null);
    internal static FolderFilter Parse(string text)
    {
        text = text.Trim();
        if (text.Length == 0) return Empty;
        string[] words = text.Split(' ', StringSplitOptions.RemoveEmptyEntries);
        if (!text.Contains("ext:", StringComparison.OrdinalIgnoreCase)) return new(text, words, null, null);
        HashSet<string>? only = null, except = null;
        int keep = 0;
        foreach (string word in words)
        {
            bool negative = word.StartsWith("-ext:", StringComparison.OrdinalIgnoreCase);
            if (!negative && !word.StartsWith("ext:", StringComparison.OrdinalIgnoreCase))
            {
                words[keep++] = word;
                continue;
            }
            string[] parts = word[(negative ? 5 : 4)..].Split(',', StringSplitOptions.RemoveEmptyEntries);
            for (int i = 0; i < parts.Length; ++i)
            {
                string raw = parts[i];
                parts[i] = raw == "." ? "" : Uri.UnescapeDataString(raw.StartsWith('.') ? raw[1..] : raw).ToLowerInvariant();
            }
            if (parts.Length == 0 || parts.Any(s => !IsValidSuffix(s)))
            {
                words[keep++] = word; // Incomplete or malformed operators remain literal text.
                continue;
            }
            var set = negative ? except ??= new(StringComparer.OrdinalIgnoreCase) : only ??= new(StringComparer.OrdinalIgnoreCase);
            set.UnionWith(parts);
        }
        return new(text, words[..keep], only, except);
    }

    internal static string Format(string nameText, IEnumerable<string> includes, IEnumerable<string> excludes)
    {
        static string Encode(string suffix) => suffix.Length == 0 ? "." : Uri.EscapeDataString(suffix);
        string only = string.Join(',', includes.Select(Encode));
        string except = string.Join(',', excludes.Select(Encode));
        return string.Concat(nameText, only.Length > 0 ? " ext:" : "", only, except.Length > 0 ? " -ext:" : "", except).Trim();
    }

    internal static bool IsValidSuffix(ReadOnlySpan<char> suffix)
    {
        foreach (char c in suffix)
            if (c is '.' or '/' or '\\' || char.IsControl(c)) return false;
        return true;
    }

    // Case-normalize non-ASCII keys consistently (e.g. Kelvin sign vs k).
    // The usual ASCII extension needs neither a substring nor a case conversion.
    internal static ReadOnlySpan<char> Suffix(ReadOnlySpan<char> fileName)
    {
        int dot = fileName.LastIndexOf('.');
        var suffix = dot > 0 ? fileName[(dot + 1)..] : [];
        return System.Text.Ascii.IsValid(suffix) ? suffix : suffix.ToString().ToLowerInvariant();
    }

    internal static string ExtensionOf(string fileName) => Suffix(fileName).ToString().ToLowerInvariant();

    internal bool MatchesName(string name)
    {
        foreach (string part in fragments)
            if (!name.Contains(part, StringComparison.CurrentCultureIgnoreCase)) return false;
        return true;
    }

    internal bool MatchesExtension(string fileName, bool isDirectory)
    {
        if (isDirectory) return included is null;
        var suffix = Suffix(fileName);
        return (included == null || included.GetAlternateLookup<ReadOnlySpan<char>>().Contains(suffix))
            && (excluded == null || !excluded.GetAlternateLookup<ReadOnlySpan<char>>().Contains(suffix));
    }

    internal bool Matches(string name, bool isDirectory) =>
        (!HasExtensions || MatchesExtension(name, isDirectory)) && MatchesName(name);
}

internal sealed class ExtensionInventory
{
    private readonly Dictionary<string, int> counts = new(StringComparer.OrdinalIgnoreCase);
    internal IReadOnlyDictionary<string, int> Counts => counts;
    internal int Total { get; private set; }

    internal void Add(string fileName)
    {
        var suffix = FolderFilter.Suffix(fileName);
        var lookup = counts.GetAlternateLookup<ReadOnlySpan<char>>();
        if (lookup.TryGetValue(suffix, out string? stored, out int count)) counts[stored] = count + 1;
        else counts.Add(suffix.ToString().ToLowerInvariant(), 1);
        Total++;
    }
}

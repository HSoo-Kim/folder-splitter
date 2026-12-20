using System.Security.Cryptography;
using QuadExplorer;

internal static partial class Program
{
    private static async Task ServerChecksumChecks(SftpSite source, SftpSite sftpOnly, string tree)
    {
        const string dir = "/projects/checksums/";
        string Folder(string name) => Directory.CreateDirectory(Path.Join(tree, name, "projects", "checksums")).FullName;
        static bool Clean(string folder) => !Directory.EnumerateFiles(folder, ".foldersplitter-tmp-*").Any();
        byte[] baseline = "opened"u8.ToArray(), edited = "changed"u8.ToArray();
        string other = Folder("target"), target = Path.Join(other, "only.txt");
        File.WriteAllBytes(target, baseline);
        using var deadline = new CancellationTokenSource(TimeSpan.FromSeconds(12));
        await SftpEditStore.SaveAsync(sftpOnly, dir + "only.txt", baseline, edited, deadline.Token);
        Check(File.ReadAllBytes(target).SequenceEqual(edited), "A server refusing exec falls back to SFTP without waiting for a large file timeout");
        File.WriteAllBytes(target, "another"u8.ToArray());
        bool conflict = false;
        try { await SftpEditStore.SaveAsync(sftpOnly, dir + "only.txt", edited, baseline, default); }
        catch (SftpEditConflictException) { conflict = true; }
        Check(conflict && File.ReadAllText(target) == "another" && Clean(other),
            "SFTP-only server accepts a verified save but rejects a same-size original change without exec");
        if (Environment.GetEnvironmentVariable("FS_QA_SFTP_SERVER_HASH") != "1") return;

        string disk = Folder("source"), log = Path.Join(tree, "hash-events.log");
        static string Entry(byte[] data) => $"{data.Length} {Convert.ToHexString(SHA256.HashData(data))}";
        const string literal = "-실험 '$(echo literal);#& %.txt";
        string file = Path.Join(disk, literal);
        File.WriteAllBytes(file, baseline);
        int before = File.Exists(log) ? File.ReadAllLines(log).Length : 0;
        await SftpEditStore.SaveAsync(source, dir + literal, baseline, edited, default);
        Check(File.ReadAllBytes(file).SequenceEqual(edited) && Clean(disk) && File.Exists(log) &&
            File.ReadAllLines(log).Skip(before).SequenceEqual([Entry(edited), Entry(baseline)], StringComparer.OrdinalIgnoreCase),
            "Server hashes literal Unicode, quotes, spaces and shell punctuation without interpreting the name");

        using var session = await SftpConnector.OpenAsync(source.Profile with { KeyFile = Path.Join(tree, "test.key") }, "", _ => false, default);
        string malformed = Path.Join(disk, "malformed.txt");
        File.WriteAllBytes(malformed, baseline);
        bool rejected = false;
        try { await SftpEditStore.SaveAsync(session, dir + "malformed.txt", baseline, edited, default); }
        catch (InvalidDataException) { rejected = true; }
        Check(rejected && File.ReadAllBytes(malformed).SequenceEqual(baseline) && Clean(disk),
            "Extra output after a valid checksum stops publication instead of silently accepting an ambiguous response");

        string pending = Path.Join(disk, "pending.txt");
        File.WriteAllBytes(pending, baseline);
        using var cancel = new CancellationTokenSource(TimeSpan.FromSeconds(10));
        using var watcher = new FileSystemWatcher(tree, "hash-started");
        watcher.Created += (_, _) => cancel.Cancel();
        watcher.EnableRaisingEvents = true;
        bool stopped = false;
        try { await SftpEditStore.SaveAsync(session, dir + "pending.txt", baseline, edited, cancel.Token); }
        catch (OperationCanceledException) { stopped = true; }
        Check(stopped && File.Exists(Path.Join(tree, "hash-started")) && File.ReadAllBytes(pending).SequenceEqual(baseline) && Clean(disk),
            "Cancelling an active SSH checksum preserves the original and removes the staged file");

        string unavailable = Path.Join(disk, "unavailable.txt");
        File.WriteAllBytes(unavailable, baseline);
        int count = File.ReadAllLines(log).Length;
        await SftpEditStore.SaveAsync(session, dir + "unavailable.txt", baseline, edited, default);
        Check(File.ReadAllBytes(unavailable).SequenceEqual(edited) && Clean(disk) &&
            File.ReadAllLines(log).Skip(count).SequenceEqual([Entry(edited)], StringComparer.OrdinalIgnoreCase),
            "If exec becomes unavailable after verifying the upload, SFTP verifies the original before replacement");
    }
}

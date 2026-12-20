using System.Net.Sockets;
using System.Text;
using Renci.SshNet;
using Renci.SshNet.Common;

namespace QuadExplorer;

internal static class SftpServerHash
{
    // A file name is data, never part of the program interpreted by the login shell.
    // Redirecting stdin also keeps names and GNU filename escaping out of the result.
    private const string CommandText = """/bin/sh -c 'PATH=/usr/bin:/bin; export PATH; command -v sha256sum >/dev/null && printf . && IFS= read -r file && [ -f "$file" ] && [ ! -L "$file" ] && exec sha256sum < "$file"'""";
    private static readonly UTF8Encoding StrictUtf8 = new(encoderShouldEmitUTF8Identifier: false, throwOnInvalidBytes: true);

    internal static string? TryCompute(SshClient client, string path, CancellationToken token)
    {
        token.ThrowIfCancellationRequested();
        if (path.Length < 2 || !path.StartsWith('/') || path.Any(char.IsControl) || path != SftpPath.Normalize(path))
            throw new ArgumentException("Expected an absolute POSIX file path.", nameof(path));

        try
        {
            if (!client.IsConnected) return null;
            using var command = client.CreateCommand(CommandText);
            command.CommandTimeout = TimeSpan.FromMinutes(5);
            byte[] payload = new byte[StrictUtf8.GetByteCount(path) + 1];
            StrictUtf8.GetBytes(path, payload);
            payload[^1] = (byte)'\n';
            // Some SFTP-only servers reject exec without closing the channel.
            // Bound startup separately from the time needed to hash a large file.
            using var startup = CancellationTokenSource.CreateLinkedTokenSource(token);
            startup.CancelAfter(TimeSpan.FromSeconds(3));
            var execution = command.ExecuteAsync(startup.Token);
            int marker;
            try
            {
                using (var input = command.CreateInputStream()) input.Write(payload);
                marker = command.OutputStream.ReadAsync(payload.AsMemory(0, 1), startup.Token)
                    .AsTask().GetAwaiter().GetResult() == 1 ? payload[0] : -1;
                if (marker == '.') startup.CancelAfter(Timeout.InfiniteTimeSpan);
            }
            finally
            {
                execution.GetAwaiter().GetResult();
            }
            token.ThrowIfCancellationRequested();
            if (command.ExitStatus != 0) return null;
            if (marker != '.') throw new InvalidDataException("Missing server checksum marker.");
            return ParseOutput(command.Result);
        }
        catch (Exception ex) when (ex is SshException or IOException or SocketException or TimeoutException
                                   or InvalidOperationException or OperationCanceledException)
        {
            token.ThrowIfCancellationRequested();
            return null;
        }
    }

    private static string ParseOutput(string? output)
    {
        if (output is not { Length: 68 or 69 } || output.AsSpan(64, 3) is not ("  -" or " *-") ||
            output.AsSpan(67) is not ("\n" or "\r\n") || output.AsSpan(0, 64).ContainsAnyExcept("0123456789abcdefABCDEF"))
            throw new InvalidDataException("Server-side SHA-256 output had an invalid format.");
        return output[..64].ToUpperInvariant();
    }
}

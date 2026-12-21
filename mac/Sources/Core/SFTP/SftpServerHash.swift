import Foundation

// Exact 1:1 port of Windows `SftpServerHash.cs`.
// Computes remote SHA-256 over the secondary SSH exec channel with the path passed
// exclusively on stdin (never interpolated into the shell command).

enum SftpServerHash {
    /// File name travels as data on stdin, never as shell syntax. Redirecting stdin into
    /// `sha256sum` keeps names and GNU filename escaping out of stdout.
    static let commandText = #"/bin/sh -c 'PATH=/usr/bin:/bin; export PATH; command -v sha256sum >/dev/null && printf . && IFS= read -r file && [ -f "$file" ] && [ ! -L "$file" ] && exec sha256sum < "$file"'"#

    static let startupTimeoutSeconds: TimeInterval = 3.0
    static let hashTimeoutSeconds: TimeInterval = 300.0

    static func tryCompute(runner: any SftpCommandRunning, path: String) async -> String? {
        guard !Task.isCancelled else { return nil }
        guard path.count >= 2,
              path.hasPrefix("/"),
              !path.unicodeScalars.contains(where: SftpPath.isControlScalar),
              (try? SftpPath.normalize(path)) == path else {
            return nil
        }
        guard runner.isConnected else { return nil }

        return await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .utility).async {
                cont.resume(returning: computeBlocking(runner: runner, path: path))
            }
        }
    }

    private static func computeBlocking(runner: any SftpCommandRunning, path: String) -> String? {
        guard let channel = try? runner.openExec(command: commandText) else { return nil }
        defer { channel.terminate() }

        let lock = NSLock()
        var timedOut = false
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now() + startupTimeoutSeconds)
        timer.setEventHandler {
            lock.lock()
            timedOut = true
            lock.unlock()
            channel.terminate()
        }
        timer.resume()
        defer { timer.cancel() }

        var payload = Data(path.utf8)
        payload.append(0x0A)
        do {
            try channel.writeStdin(payload)
            channel.closeStdin()

            // Wait for the '.' startup marker within 3s before granting the 5-minute hash deadline.
            guard let markerData = try channel.readStdoutExact(1),
                  markerData.first == UInt8(ascii: ".") else {
                _ = channel.waitForExit()
                return nil
            }
            timer.schedule(deadline: .now() + hashTimeoutSeconds)

            var output = Data()
            while output.count < 128 {
                let chunk = try channel.readStdout(maxBytes: 128 - output.count)
                if chunk.isEmpty { break }
                output.append(chunk)
            }
            let exitStatus = channel.waitForExit()
            lock.lock()
            let wasTimedOut = timedOut
            lock.unlock()
            guard !wasTimedOut, exitStatus == 0 else { return nil }

            let text = String(decoding: output, as: UTF8.self)
            return try? parseOutput(text)
        } catch {
            return nil
        }
    }

    /// Parses exact `sha256sum < "$file"` output: 64 hex chars + `"  -"` or `" *-"` + `"\n"` or `"\r\n"`.
    static func parseOutput(_ output: String) throws -> String {
        let bytes = Array(output.utf8)
        guard bytes.count == 68 || bytes.count == 69 else {
            throw SftpProtocolError.protocolViolation("Server-side SHA-256 output had an invalid length.")
        }
        for b in bytes[0..<64] {
            let isHex = (b >= 48 && b <= 57) || (b >= 65 && b <= 70) || (b >= 97 && b <= 102)
            guard isHex else {
                throw SftpProtocolError.protocolViolation("Server-side SHA-256 output contained non-hex characters.")
            }
        }
        let sep = String(decoding: bytes[64..<67], as: UTF8.self)
        guard sep == "  -" || sep == " *-" else {
            throw SftpProtocolError.protocolViolation("Server-side SHA-256 output had an invalid separator.")
        }
        let trailing = String(decoding: bytes[67...], as: UTF8.self)
        guard trailing == "\n" || trailing == "\r\n" else {
            throw SftpProtocolError.protocolViolation("Server-side SHA-256 output had an invalid line ending.")
        }
        return String(decoding: bytes[0..<64], as: UTF8.self).uppercased()
    }
}

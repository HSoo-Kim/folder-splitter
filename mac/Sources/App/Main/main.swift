import AppKit
import Darwin

// Early `--ssh-askpass` helper branch executed BEFORE `NSApplication.shared` starts.
// Forwards OpenSSH prompts over `FS_ASKPASS_SOCK` authenticated with `FS_ASKPASS_TOKEN`
// so SSH authentication works with zero extra binaries and zero secrets on disk/argv/env.
if CommandLine.arguments.count >= 2 && CommandLine.arguments[1] == "--ssh-askpass" {
    let env = ProcessInfo.processInfo.environment
    guard let sockPath = env["FS_ASKPASS_SOCK"], !sockPath.isEmpty,
          let token = env["FS_ASKPASS_TOKEN"], !token.isEmpty else {
        Darwin._exit(1)
    }
    let prompt = CommandLine.arguments.count >= 3 ? CommandLine.arguments[2] : ""

    func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return data.isEmpty }
            var offset = 0
            while offset < data.count {
                let n = Darwin.write(fd, base.advanced(by: offset), data.count - offset)
                if n > 0 { offset += n }
                else if n < 0 && errno == EINTR { continue }
                else { return false }
            }
            return true
        }
    }

    func readExact(_ fd: Int32, _ count: Int) -> Data? {
        if count == 0 { return Data() }
        var data = Data(count: count)
        var offset = 0
        let ok = data.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            while offset < count {
                let n = Darwin.read(fd, base.advanced(by: offset), count - offset)
                if n > 0 { offset += n }
                else if n < 0 && errno == EINTR { continue }
                else { return false }
            }
            return true
        }
        return ok ? data : nil
    }

    let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { Darwin._exit(1) }
    _ = fcntl(fd, F_SETNOSIGPIPE, 1)

    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let pathBytes = Array(sockPath.utf8)
    guard pathBytes.count < MemoryLayout.size(ofValue: addr.sun_path) else {
        Darwin.close(fd)
        Darwin._exit(1)
    }
    withUnsafeMutableBytes(of: &addr.sun_path) { buf in
        for i in 0..<pathBytes.count { buf[i] = pathBytes[i] }
        buf[pathBytes.count] = 0
    }
    let connected = withUnsafePointer(to: &addr) { ptr -> Int32 in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
            Darwin.connect(fd, sa, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    guard connected == 0 else {
        Darwin.close(fd)
        Darwin._exit(1)
    }

    let tokenData = Data(token.utf8)
    let promptData = Data(prompt.utf8)
    var req = Data(capacity: 8 + tokenData.count + promptData.count)
    var tLen = UInt32(tokenData.count).bigEndian
    withUnsafeBytes(of: &tLen) { req.append(contentsOf: $0) }
    req.append(tokenData)
    var pLen = UInt32(promptData.count).bigEndian
    withUnsafeBytes(of: &pLen) { req.append(contentsOf: $0) }
    req.append(promptData)
    guard writeAll(fd, req),
          let statusByte = readExact(fd, 1)?.first, statusByte == 1,
          let lenBytes = readExact(fd, 4) else {
        Darwin.close(fd)
        Darwin._exit(1)
    }
    let secretLen = Int(
        (UInt32(lenBytes[0]) << 24) | (UInt32(lenBytes[1]) << 16)
        | (UInt32(lenBytes[2]) << 8) | UInt32(lenBytes[3])
    )
    guard secretLen >= 0, secretLen <= 65536, var secretData = readExact(fd, secretLen) else {
        Darwin.close(fd)
        Darwin._exit(1)
    }
    Darwin.close(fd)

    secretData.append(0x0A) // newline for OpenSSH askpass stdout
    let ok = writeAll(STDOUT_FILENO, secretData)
    secretData.resetBytes(in: 0..<secretData.count)
    Darwin._exit(ok ? 0 : 1)
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.regular)
    withExtendedLifetime(delegate) { app.run() }
}

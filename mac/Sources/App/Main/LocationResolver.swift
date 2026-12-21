import Foundation

/// Turns any URL the user asked to open into "show this folder, select these items".
/// Folders and volumes open as themselves; files, packages and apps open their parent with the
/// item selected; aliases and symbolic links to folders open the target folder.
/// Remote `sftp://` URLs are resolved via `AppServices.shared.sftp` and never touch local disk.
enum LocationResolver {
    struct Target: Sendable, Equatable {
        let folder: URL
        let selection: [URL]
    }

    static func resolve(_ url: URL) async -> Target {
        if ArchiveReader.isArchiveLocation(url) || RecentItemsReader.isRecentLocation(url) {
            return Target(folder: url, selection: [])
        }
        if let remote = LocationURL.sftpPath(from: url) {
            return await resolveRemote(url, remote: remote)
        }
        return await Task.detached(priority: .userInitiated) { resolveNow(url) }.value
    }

    @MainActor
    private static func resolveRemote(_ url: URL, remote: SftpPath) async -> Target {
        let normalized = LocationURL.normalize(url)
        guard let sftp = AppServices.shared?.sftp,
              sftp.connectionState(for: remote.alias).isConnected else {
            return Target(folder: normalized, selection: [])
        }
        if let entry = try? await sftp.stat(alias: remote.alias, path: remote.path),
           !entry.isDirectory,
           let parent = LocationURL.parent(of: normalized) {
            return Target(folder: parent, selection: [normalized])
        }
        return Target(folder: normalized, selection: [])
    }

    /// Synchronous variant for background contexts. Touches the disk for local URLs only.
    static func resolveNow(_ url: URL) -> Target {
        if ArchiveReader.isArchiveLocation(url) || RecentItemsReader.isRecentLocation(url) {
            return Target(folder: url, selection: [])
        }
        if LocationURL.isSFTP(url) {
            return Target(folder: LocationURL.normalize(url), selection: [])
        }
        let standardized = url.standardizedFileURL
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey, .isAliasFileKey, .isSymbolicLinkKey]
        guard let values = try? standardized.resourceValues(forKeys: keys) else {
            // Missing item: open it anyway so the list can explain what is wrong.
            return Target(folder: standardized, selection: [])
        }
        if values.isAliasFile == true || values.isSymbolicLink == true {
            let resolved = values.isSymbolicLink == true
                ? standardized.resolvingSymlinksInPath()
                : (try? URL(resolvingAliasFileAt: standardized, options: [.withoutUI, .withoutMounting]))
            if let resolved,
               let target = try? resolved.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]),
               target.isDirectory == true, target.isPackage != true {
                return Target(folder: resolved.standardizedFileURL, selection: [])
            }
        }
        if values.isDirectory == true && values.isPackage != true {
            return Target(folder: standardized, selection: [])
        }
        return Target(folder: standardized.deletingLastPathComponent(), selection: [standardized])
    }
}

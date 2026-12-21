import Foundation

// Main `@MainActor` SFTP workspace engine conforming to `SftpWorkspaceProviding` and
// `SftpProfileProviding`, matching Windows `SftpWorkspace.cs` 1:1.

@MainActor
final class SftpWorkspace: SftpWorkspaceProviding {
    typealias SiteConnector = @MainActor (
        SftpProfile,
        @escaping @MainActor (SftpProfile, SftpSecretKind) async -> String?,
        @escaping @MainActor (SftpHostKeyChallenge) async -> SftpHostKeyDecision
    ) async throws -> SftpSite

    let sessionURL: URL
    let catalog: SftpCatalog

    private(set) var profiles: [SftpProfile] = []
    private(set) var profileError: String? = nil

    var showDotfiles: Bool = false {
        didSet {
            if showDotfiles != oldValue {
                NotificationCenter.default.post(name: .sftpCatalogDidChange, object: self)
            }
        }
    }

    private var sites: [String: SftpSite] = [:] // lowercased alias -> site
    private var connecting: Set<String> = []
    private var interrupted: Set<String> = []
    private var lastErrors: [String: String] = [:]
    private var activeEditors: [SftpPath: SftpAutoSave] = [:]
    private var activeTransferCount: Int = 0
    private var disposed = false

    /// Injectable connector for tests; defaults to production `SftpSession.connect`.
    var connector: SiteConnector = { profile, promptSecret, verifyHostKey in
        try await SftpSession.connect(
            profile: profile,
            promptSecret: promptSecret,
            verifyHostKey: verifyHostKey
        )
    }

    var hasActiveEditors: Bool { !activeEditors.isEmpty }
    var hasActiveTransfers: Bool { activeTransferCount > 0 }

    init(sessionURL: URL) {
        self.sessionURL = sessionURL.standardizedFileURL
        self.catalog = SftpCatalog(sessionURL: self.sessionURL)
        self.catalog.onChanged = { [weak self] alias in
            Task { @MainActor [weak self] in
                guard let self, !self.disposed else { return }
                NotificationCenter.default.post(
                    name: .sftpCatalogDidChange,
                    object: self,
                    userInfo: ["alias": alias]
                )
            }
        }
        do {
            self.profiles = try SftpProfileStore.load(sessionURL: self.sessionURL)
                .sorted { $0.alias.localizedCaseInsensitiveCompare($1.alias) == .orderedAscending }
        } catch {
            self.profileError = error.localizedDescription
        }
    }

    // MARK: - SftpProfileProviding

    func find(alias: String) -> SftpProfile? {
        let lower = alias.lowercased()
        return profiles.first { $0.alias.lowercased() == lower }
    }

    func save(_ profile: SftpProfile) throws {
        if let profileError {
            throw SftpProfileStoreError.validationFailed(profileError)
        }
        if let validationError = SftpProfileValidation.validate(profile) {
            throw validationError
        }
        let key = profile.alias.lowercased()
        let previous = find(alias: profile.alias)
        var next = profiles.filter { $0.alias.lowercased() != key }
        next.append(profile)
        next.sort { $0.alias.localizedCaseInsensitiveCompare($1.alias) == .orderedAscending }

        try SftpProfileStore.save(sessionURL: sessionURL, profiles: next)
        profiles = next

        // If a connected site's search scope changed without endpoint/fingerprint change, update live!
        if let site = connectedSite(alias: profile.alias),
           let previous,
           previous.host.caseInsensitiveCompare(profile.host) == .orderedSame,
           previous.port == profile.port,
           previous.user == profile.user,
           previous.fingerprint == profile.fingerprint {
            if previous.indexEnabled != profile.indexEnabled || previous.searchPaths != profile.searchPaths {
                changeSearchScope(site: site, updated: profile)
            }
        }

        NotificationCenter.default.post(
            name: .sftpProfilesDidChange,
            object: self,
            userInfo: ["alias": profile.alias]
        )
    }

    func remove(alias: String) throws {
        if let profileError {
            throw SftpProfileStoreError.validationFailed(profileError)
        }
        let key = alias.lowercased()
        let next = profiles.filter { $0.alias.lowercased() != key }
        try SftpProfileStore.save(sessionURL: sessionURL, profiles: next)
        profiles = next
        disconnect(alias: alias, forgetIndex: true)
        NotificationCenter.default.post(
            name: .sftpProfilesDidChange,
            object: self,
            userInfo: ["alias": alias]
        )
    }

    // MARK: - Connection State & Lifecycle

    func connectedSite(alias: String) -> SftpSite? {
        guard let site = sites[alias.lowercased()], site.isConnected else { return nil }
        return site
    }

    func connectionState(for alias: String) -> SftpConnectionState {
        let key = alias.lowercased()
        if connecting.contains(key) { return .connecting }
        if let site = sites[key], site.isConnected { return .connected }
        if interrupted.contains(key) { return .expired }
        if let err = lastErrors[key] { return .error(err) }
        return .disconnected
    }

    func rootPath(for alias: String) -> String? {
        connectedSite(alias: alias)?.root
    }

    func searchRoots(for alias: String) -> [String] {
        connectedSite(alias: alias)?.searchRoots ?? []
    }

    func isPathInSearchScope(alias: String, path: String) -> Bool {
        connectedSite(alias: alias)?.searches(path) ?? false
    }

    func connect(
        alias: String,
        replacing: SftpProfile?,
        promptSecret: @escaping @MainActor (SftpProfile, SftpSecretKind) async -> String?,
        verifyHostKey: @escaping @MainActor (SftpHostKeyChallenge) async -> SftpHostKeyDecision
    ) async throws {
        guard let profile = replacing ?? find(alias: alias) else {
            throw SftpSessionError.connectionFailed("Unknown SFTP site '\(alias)'.")
        }
        let key = profile.alias.lowercased()
        if replacing == nil, connectedSite(alias: profile.alias) != nil {
            return
        }
        guard connecting.insert(key).inserted else { return }

        lastErrors.removeValue(forKey: key)
        if replacing == nil, sites[key] != nil {
            disconnect(alias: profile.alias, forgetIndex: false)
        }
        postStateChange(alias: profile.alias)

        var opened: SftpSite? = nil
        defer {
            opened?.dispose()
            if connecting.remove(key) != nil && !disposed {
                postStateChange(alias: profile.alias)
            }
        }

        do {
            let site = try await connector(profile, promptSecret, verifyHostKey)
            opened = site
            guard !disposed else { return }

            // Persist pinned fingerprint (or rotated profile) only AFTER host key & auth succeed.
            if replacing != nil || site.profile != profile {
                try save(site.profile)
            }
            if replacing != nil {
                disconnect(alias: profile.alias, forgetIndex: true)
            }
            registerSite(site)
            opened = nil
        } catch let err as SftpSessionError {
            switch err {
            case .cancelled, .hostKeyRejected:
                throw err
            default:
                lastErrors[key] = err.localizedDescription
                throw err
            }
        } catch {
            lastErrors[key] = error.localizedDescription
            throw error
        }
    }

    /// Registers an already-connected `SftpSite` (used by `connect(...)` and integration tests).
    func registerSite(_ site: SftpSite) {
        let alias = site.profile.alias
        let key = alias.lowercased()
        if let old = sites.removeValue(forKey: key) {
            old.dispose()
        }
        sites[key] = site
        interrupted.remove(key)
        lastErrors.removeValue(forKey: key)
        connecting.remove(key)

        site.watchConnection { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, !self.disposed else { return }
                if self.sites[key] === site {
                    self.disconnect(alias: alias, forgetIndex: false)
                }
            }
        }

        if site.profile.indexEnabled {
            catalog.start(site: site)
        }
        postStateChange(alias: alias)
        NotificationCenter.default.post(name: .sftpCatalogDidChange, object: self, userInfo: ["alias": alias])
    }

    func disconnect(alias: String, forgetIndex: Bool) {
        let key = alias.lowercased()
        catalog.stop(alias: alias, forget: forgetIndex)
        if let site = sites.removeValue(forKey: key) {
            if site.transportLost && !forgetIndex {
                interrupted.insert(key)
            } else {
                interrupted.remove(key)
            }
            site.dispose()
        } else {
            interrupted.remove(key)
        }
        postStateChange(alias: alias)
        NotificationCenter.default.post(name: .sftpCatalogDidChange, object: self, userInfo: ["alias": alias])
    }

    private func changeSearchScope(site: SftpSite, updated: SftpProfile) {
        site.setSearchScope(updated)
        if updated.indexEnabled {
            catalog.start(site: site)
        } else {
            catalog.stop(alias: updated.alias, forget: true)
        }
        postStateChange(alias: updated.alias)
        NotificationCenter.default.post(name: .sftpCatalogDidChange, object: self, userInfo: ["alias": updated.alias])
    }

    // MARK: - Browsing, File Ops & Server Trash

    func listDirectory(alias: String, path: String) async throws -> [SftpEntry] {
        let site = try requireConnected(alias: alias)
        let normalized = try SftpPath.normalize(path)
        var raw = try await site.list(path: normalized)
        raw.sort { a, b in
            if a.isDirectory != b.isDirectory { return a.isDirectory }
            let cmp = a.name.localizedStandardCompare(b.name)
            if cmp != .orderedSame { return cmp == .orderedAscending }
            return a.name < b.name
        }
        catalog.checkFolder(site: site, path: normalized, changed: false)
        return raw
    }

    /// Extended listing helper returning trash & dotfile presence metadata for UI chrome.
    func listDirectoryWithMeta(alias: String, path: String) async throws -> (entries: [SftpEntry], hasTrash: Bool, hasDotfiles: Bool) {
        let site = try requireConnected(alias: alias)
        let normalized = try SftpPath.normalize(path)
        let raw = try await site.list(path: normalized)
        let filtered = SftpFileOps.filterAndSort(raw, showDotfiles: showDotfiles)
        catalog.checkFolder(site: site, path: normalized, changed: false)
        return (filtered.visible, filtered.hasTrash, filtered.hasDotfiles)
    }

    func stat(alias: String, path: String) async throws -> SftpEntry? {
        let site = try requireConnected(alias: alias)
        let normalized = try SftpPath.normalize(path)
        return try await site.statEntry(path: normalized)
    }

    func createDirectory(alias: String, in directory: String, name: String) async throws {
        let site = try requireConnected(alias: alias)
        let dir = try SftpPath.normalize(directory)
        try await SftpFileOps.createDirectory(site: site, directory: dir, name: name)
        catalog.checkFolder(site: site, path: dir, changed: true)
    }

    func rename(alias: String, in directory: String, entry: SftpEntry, to newName: String) async throws {
        let site = try requireConnected(alias: alias)
        let dir = try SftpPath.normalize(directory)
        try await SftpFileOps.rename(site: site, directory: dir, entry: entry, to: newName)
        catalog.checkFolder(site: site, path: dir, changed: true)
    }

    func move(alias: String, from directory: String, entries: [SftpEntry], to destination: String) async throws {
        let site = try requireConnected(alias: alias)
        let srcDir = try SftpPath.normalize(directory)
        let dstDir = try SftpPath.normalize(destination)
        try await SftpFileOps.move(site: site, directory: srcDir, entries: entries, to: dstDir)
        catalog.checkFolder(site: site, path: srcDir, changed: true)
        catalog.checkFolder(site: site, path: dstDir, changed: true)
    }

    func moveToTrash(alias: String, in directory: String, entries: [SftpEntry]) async throws -> SftpTrashBatch {
        let site = try requireConnected(alias: alias)
        let dir = try SftpPath.normalize(directory)
        let batchID = SftpPath.newTrashBatch()
        try await SftpFileOps.trash(site: site, directory: dir, entries: entries, batchID: batchID)
        site.rememberDeletion(directory: dir, batchID: batchID)
        catalog.checkFolder(site: site, path: dir, changed: true)
        return SftpTrashBatch(directory: dir, batchID: batchID)
    }

    func lastTrashBatch(alias: String, in directory: String) -> SftpTrashBatch? {
        guard let site = connectedSite(alias: alias),
              let dir = try? SftpPath.normalize(directory) else { return nil }
        return site.lastDeletion(in: dir)
    }

    func restoreTrashBatch(alias: String, in directory: String, batchID: String) async throws {
        let site = try requireConnected(alias: alias)
        let dir = try SftpPath.normalize(directory)
        try await SftpFileOps.restore(site: site, directory: dir, batchID: batchID)
        site.forgetDeletion(directory: dir, batchID: batchID)
        catalog.checkFolder(site: site, path: dir, changed: true)
    }

    func deletePermanently(alias: String, in directory: String, entries: [SftpEntry]) async throws {
        let site = try requireConnected(alias: alias)
        let dir = try SftpPath.normalize(directory)
        try await SftpFileOps.deletePermanently(site: site, directory: dir, entries: entries)
        if !SftpPath.inTrash(dir) {
            catalog.checkFolder(site: site, path: dir, changed: true)
        }
    }

    func cancelPendingOperation(alias: String) {
        connectedSite(alias: alias)?.cancelPendingChange()
    }

    // MARK: - Transfers

    func transfer(
        _ request: SftpTransferRequest,
        progress: @escaping @Sendable (SftpTransferProgress) -> Void,
        resolveConflict: @escaping @MainActor (SftpConflictInfo) async -> SftpConflictResolution
    ) async -> SftpTransferSummary {
        let sourceSite: SftpSite?
        if let srcAlias = request.sourceAlias {
            guard let s = connectedSite(alias: srcAlias) else {
                return SftpTransferSummary(errorMessage: uiText("Connect to {0} first.", srcAlias), nonRetryableFailure: true)
            }
            sourceSite = s
        } else {
            sourceSite = nil
        }

        let destSite: SftpSite?
        if let dstAlias = request.destinationAlias {
            guard let d = connectedSite(alias: dstAlias) else {
                return SftpTransferSummary(errorMessage: uiText("Connect to {0} first.", dstAlias), nonRetryableFailure: true)
            }
            destSite = d
        } else {
            destSite = nil
        }

        activeTransferCount += 1
        defer { activeTransferCount = max(0, activeTransferCount - 1) }

        let summary = await SftpTransfer.runInteractive(
            source: sourceSite,
            paths: request.sourcePaths,
            destination: destSite,
            directory: request.destinationDirectory,
            progress: progress,
            resolveConflict: resolveConflict
        )
        if let destSite, summary.transferredCount > 0 || summary.createdDestinationFolder {
            if let normDest = try? SftpPath.normalize(request.destinationDirectory) {
                catalog.checkFolder(site: destSite, path: normDest, changed: true)
            }
        }
        return summary
    }

    // MARK: - Remote Editing

    func readTextFile(alias: String, path: String, maxBytes: Int) async throws -> (data: Data, stamp: SftpVersionStamp) {
        let site = try requireConnected(alias: alias)
        let normalized = try SftpPath.normalize(path)
        return try await SftpEditStore.read(site: site, path: normalized, maxBytes: maxBytes)
    }

    func writeTextFile(alias: String, path: String, data: Data, expectedBaseline: SftpVersionStamp) async throws -> SftpVersionStamp {
        let site = try requireConnected(alias: alias)
        let normalized = try SftpPath.normalize(path)
        guard let expectedHash = expectedBaseline.sha256Hex else {
            throw SftpEditConflictError("Missing baseline SHA-256 checksum.")
        }
        let original = SftpEditVersion(length: expectedBaseline.size, sha256: expectedHash)
        let updatedStamp = try await SftpEditStore.saveData(
            site: site,
            path: normalized,
            originalVersion: original,
            updatedData: data
        )
        catalog.checkFolder(site: site, path: SftpPath.parent(normalized), changed: true)
        return updatedStamp
    }

    func downloadToWorkingCopy(
        alias: String,
        path: String,
        progress: @escaping @Sendable (Int) -> Void
    ) async throws -> (localURL: URL, stamp: SftpVersionStamp) {
        let site = try requireConnected(alias: alias)
        let normalized = try SftpPath.normalize(path)
        let copy = try await SftpWorkingCopy.download(site: site, remotePath: normalized, progress: progress)
        let stamp = SftpVersionStamp(
            size: copy.initial.length,
            modifiedUTC: copy.initialMetadata?.modifiedUTC ?? Date(),
            sha256Hex: copy.initial.sha256
        )
        return (copy.fileURL, stamp)
    }

    func uploadWorkingCopy(
        alias: String,
        path: String,
        localFileURL: URL,
        expectedBaseline: SftpVersionStamp,
        allowEmpty: Bool,
        progress: @escaping @Sendable (_ verifying: Bool, _ percent: Int) -> Void
    ) async throws -> SftpWorkingCopyUploadResult {
        let site = try requireConnected(alias: alias)
        let normalized = try SftpPath.normalize(path)
        guard let expectedHash = expectedBaseline.sha256Hex else {
            throw SftpEditConflictError("Missing baseline SHA-256 checksum.")
        }
        let baseline = SftpEditVersion(length: expectedBaseline.size, sha256: expectedHash)
        let workingCopy = SftpWorkingCopy(fileURL: localFileURL, initial: baseline)

        let prepared: (version: SftpEditVersion, snapshotURL: URL?)
        do {
            prepared = try await workingCopy.prepare(baseline: baseline)
        } catch is SftpWorkingCopyError {
            return .busy
        }

        guard let snapshotURL = prepared.snapshotURL else {
            return .unchanged
        }
        defer { _ = Darwin.unlink(snapshotURL.path) }

        if prepared.version.length == 0 && !allowEmpty {
            return .empty
        }

        let updatedStamp = try await SftpEditStore.saveSnapshot(
            site: site,
            path: normalized,
            original: baseline,
            snapshotURL: snapshotURL,
            updated: prepared.version,
            progress: progress
        )
        catalog.checkFolder(site: site, path: SftpPath.parent(normalized), changed: true)
        return .saved(updatedStamp)
    }

    func registerAutoSave(_ autoSave: SftpAutoSave, for location: SftpPath) {
        activeEditors[location] = autoSave
    }

    func unregisterAutoSave(for location: SftpPath) {
        activeEditors.removeValue(forKey: location)?.stop()
    }

    func autoSave(for location: SftpPath) -> SftpAutoSave? {
        activeEditors[location]
    }

    // MARK: - Catalog & Multi-Folder Search

    func catalogStatus(for alias: String) -> SftpCatalogStatus {
        catalog.status(for: alias)
    }

    func refreshCatalog(alias: String) {
        guard let site = connectedSite(alias: alias) else { return }
        catalog.refresh(site: site)
    }

    func checkFolder(alias: String, path: String, changed: Bool) {
        guard let site = connectedSite(alias: alias),
              let normalized = try? SftpPath.normalize(path) else { return }
        catalog.checkFolder(site: site, path: normalized, changed: changed)
    }

    func includeFolderInSearch(alias: String, path: String) throws {
        let site = try requireConnected(alias: alias)
        let normalized = try SftpPath.normalize(path)
        guard !site.searches(normalized), !SftpPath.inTrash(normalized) else { return }

        let existing: [String]
        if site.profile.indexEnabled {
            existing = site.searchRoots.filter { !SftpPath.isSameOrDescendant(normalized, $0) }
        } else {
            existing = []
        }
        let combined = ([normalized] + existing).joined(separator: "\n")
        guard let cleanPaths = SftpProfileValidation.normalizeSearchPaths(combined) else {
            throw SftpProfileValidation.ValidationError.invalidSearchPaths
        }
        var updated = site.profile
        updated.indexEnabled = true
        updated.searchPaths = cleanPaths
        try save(updated)
    }

    /// Parses `Alias:query` scoped queries matching Windows `SftpWorkspace.Scoped`.
    static func parseScopedQuery(_ value: String) -> (alias: String, term: String)? {
        guard !SftpPath.hasScheme(value),
              !value.lowercased().hasPrefix("shell:"),
              let colon = value.firstIndex(of: ":") else {
            return nil
        }
        let alias = String(value[..<colon])
        guard SftpPath.isValidAlias(alias) else { return nil }
        let term = String(value[value.index(after: colon)...]).trimmingCharacters(in: .whitespacesAndNewlines)
        return (alias, term)
    }

    func search(_ query: String, alias: String?, limit: Int) async -> [SftpSearchHit] {
        let effectiveAlias: String?
        let effectiveQuery: String
        if alias == nil, let scoped = Self.parseScopedQuery(query) {
            effectiveAlias = scoped.alias
            effectiveQuery = scoped.term
        } else {
            effectiveAlias = alias
            effectiveQuery = query
        }
        guard !effectiveQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        let showDots = showDotfiles
        let cat = catalog
        return await Task.detached(priority: .userInitiated) {
            cat.query(effectiveQuery, alias: effectiveAlias, limit: limit, showDotfiles: showDots)
        }.value
    }

    func serverBadgeColor(for alias: String) -> RGBColor {
        ServerBadgePalette.color(for: alias)
    }

    func dispose() {
        guard !disposed else { return }
        disposed = true
        for (_, editor) in activeEditors { editor.stop() }
        activeEditors.removeAll()
        catalog.dispose()
        for (_, site) in sites { site.dispose() }
        sites.removeAll()
    }

    // MARK: - Helpers

    private func requireConnected(alias: String) throws -> SftpSite {
        guard let site = connectedSite(alias: alias) else {
            throw SftpProtocolError.notConnected
        }
        return site
    }

    private func postStateChange(alias: String) {
        NotificationCenter.default.post(
            name: .sftpStateDidChange,
            object: self,
            userInfo: ["alias": alias]
        )
    }
}

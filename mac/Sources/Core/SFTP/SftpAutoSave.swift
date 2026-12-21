import Foundation

// Exact 1:1 port of Windows `SftpAutoSave.cs` with all 11 `SftpAutoSaveState` states.
// At most one snapshot or publication runs at a time per editor; edits arriving mid-save
// schedule one follow-up pass against the newly committed baseline.

@MainActor
final class SftpAutoSave {
    let copy: SftpWorkingCopy
    let remotePath: String

    private(set) var site: SftpSite
    private(set) var state: SftpAutoSaveState = .watching
    private(set) var isBusy: Bool = false
    private(set) var lastSaved: Date? = nil
    private(set) var baseline: SftpEditVersion

    var onStateChanged: ((SftpAutoSaveState) -> Void)?
    var onPublished: ((SftpSite) -> Void)?

    private var watch: SftpEditWatch?
    private var retryTask: Task<Void, Never>?
    private var activeSaveTask: Task<Void, Never>?
    private var stateObserver: NSObjectProtocol?
    private var queued = false
    private var disposed = false
    private var paused = false
    private var waitingAttempts = 0

    init(
        site: SftpSite,
        remotePath: String,
        copy: SftpWorkingCopy,
        debounceMs: Int = SftpEditWatch.defaultDebounceMs,
        fallbackPollMs: Int = SftpEditWatch.defaultFallbackPollMs
    ) {
        self.site = site
        self.remotePath = remotePath
        self.copy = copy
        self.baseline = copy.initial
        if !site.isConnected {
            self.state = .offline
        }

        self.watch = SftpEditWatch(
            fileURL: copy.fileURL,
            debounceMs: debounceMs,
            fallbackPollMs: fallbackPollMs
        ) { [weak self] in
            self?.handleFileChange()
        }

        self.stateObserver = NotificationCenter.default.addObserver(
            forName: .sftpStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let alias = note.userInfo?["alias"] as? String
            Task { @MainActor [weak self] in
                self?.handleConnectionChanged(alias: alias)
            }
        }
    }

    func pause() {
        paused = true
        retryTask?.cancel()
        retryTask = nil
    }

    func resume() {
        paused = false
        handleFileChange()
    }

    func cancelSave() {
        activeSaveTask?.cancel()
    }

    /// Manually nudges a check (useful after programmatic local edits or in deterministic tests).
    func triggerChange() {
        watch?.signalChange()
        handleFileChange()
    }

    /// Retries a paused/failed/empty/offline Auto Save.
    /// Never silently follows an alias to another endpoint or root after a profile change.
    func retry(
        findProfile: @MainActor (String) -> SftpProfile?,
        reconnect: @escaping @MainActor (SftpProfile) async -> SftpSite?
    ) async {
        guard !isBusy, !disposed, state != .conflict else { return }

        if !site.isConnected {
            let originalProfile = site.profile
            guard findProfile(originalProfile.alias) == originalProfile,
                  !originalProfile.fingerprint.isEmpty else {
                setState(.conflict)
                return
            }
            isBusy = true
            onStateChanged?(state)
            let connected = await reconnect(originalProfile)
            isBusy = false
            guard let connected else {
                setState(.offline)
                return
            }
            guard connected.profile == originalProfile && connected.root == site.root else {
                setState(.conflict)
                return
            }
            site = connected
        }

        waitingAttempts = 0
        let allowEmpty = (state == .empty)
        await sync(allowEmpty: allowEmpty)
    }

    func canRemove() async -> Bool {
        guard !isBusy else { return false }
        switch state {
        case .watching, .saved: break
        default: return false
        }
        let revBefore = watch?.revision ?? 0
        do {
            let local = try await copy.version(exclusive: true)
            return revBefore == (watch?.revision ?? 0) && local == baseline && site.isConnected
        } catch {
            return false
        }
    }

    func stop() {
        guard !disposed else { return }
        disposed = true
        activeSaveTask?.cancel()
        activeSaveTask = nil
        retryTask?.cancel()
        retryTask = nil
        watch?.stop()
        watch = nil
        if let obs = stateObserver {
            NotificationCenter.default.removeObserver(obs)
            stateObserver = nil
        }
        onStateChanged = nil
        onPublished = nil
    }

    deinit {
        activeSaveTask?.cancel()
        retryTask?.cancel()
        watch?.stop()
        if let obs = stateObserver {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    // MARK: - Internal State Machine

    private func setState(_ next: SftpAutoSaveState) {
        state = next
        onStateChanged?(next)
    }

    private func handleConnectionChanged(alias: String?) {
        guard !disposed, !isBusy, state != .conflict else { return }
        if let alias, alias.caseInsensitiveCompare(site.profile.alias) != .orderedSame { return }
        if !site.isConnected {
            retryTask?.cancel()
            retryTask = nil
            setState(.offline)
        }
    }

    private func handleFileChange() {
        guard !disposed, !paused else { return }
        switch state {
        case .offline, .failed, .cancelled, .conflict:
            return
        default:
            break
        }
        if isBusy {
            queued = true
            return
        }
        Task { @MainActor [weak self] in
            await self?.sync(allowEmpty: false)
        }
    }

    private func scheduleWaitForFile() {
        guard site.isConnected else {
            setState(.offline)
            return
        }
        waitingAttempts += 1
        let delayMs: UInt64 = waitingAttempts > 5 ? 4000 : 1000
        setState(.waiting)
        retryTask?.cancel()
        retryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delayMs * 1_000_000)
            guard let self, !self.disposed, !Task.isCancelled else { return }
            self.handleFileChange()
        }
    }

    func sync(allowEmpty: Bool = false) async {
        retryTask?.cancel()
        retryTask = nil
        guard !disposed else { return }
        guard site.isConnected else {
            setState(.offline)
            return
        }
        guard !isBusy else {
            queued = true
            return
        }

        isBusy = true
        let revision = watch?.revision ?? 0
        var snapshotToCleanup: URL? = nil

        let saveTask = Task<Void, Never> { @MainActor [weak self] in
            guard let self else { return }
            do {
                self.setState(.reading)
                if self.site.hasPendingChange {
                    self.scheduleWaitForFile()
                    return
                }

                let prepared: (version: SftpEditVersion, snapshotURL: URL?)
                do {
                    prepared = try await self.copy.prepare(baseline: self.baseline)
                } catch is SftpWorkingCopyError {
                    self.scheduleWaitForFile()
                    return
                }
                snapshotToCleanup = prepared.snapshotURL

                try Task.checkCancellation()
                guard self.site.isConnected else {
                    self.setState(.offline)
                    return
                }
                if revision != (self.watch?.revision ?? 0) || self.site.hasPendingChange {
                    self.scheduleWaitForFile()
                    return
                }

                self.waitingAttempts = 0
                guard let snapshotURL = prepared.snapshotURL else {
                    if let saved = self.lastSaved {
                        self.setState(.saved(at: saved))
                    } else {
                        self.setState(.watching)
                    }
                    return
                }

                // Truncation safety guard: require explicit user retry to save a 0-byte file.
                if prepared.version.length == 0 && !allowEmpty {
                    self.setState(.empty)
                    return
                }

                self.site.setPendingChange { [weak self] in
                    Task { @MainActor [weak self] in
                        self?.cancelSave()
                    }
                }
                defer { self.site.setPendingChange(cancel: nil) }

                self.setState(.uploading(percent: 0))
                let activeSite = self.site
                let path = self.remotePath
                let origBaseline = self.baseline
                let nextVersion = prepared.version

                _ = try await SftpEditStore.saveSnapshot(
                    site: activeSite,
                    path: path,
                    original: origBaseline,
                    snapshotURL: snapshotURL,
                    updated: nextVersion
                ) { [weak self] verifying, pct in
                    Task { @MainActor [weak self] in
                        guard let self, !self.disposed else { return }
                        switch self.state {
                        case .uploading, .verifying:
                            self.setState(verifying ? .verifying(percent: pct) : .uploading(percent: pct))
                        default:
                            break
                        }
                    }
                }

                self.baseline = nextVersion
                let now = Date()
                self.lastSaved = now
                self.setState(.saved(at: now))
                self.onPublished?(activeSite)
            } catch is SftpEditConflictError {
                self.setState(.conflict)
            } catch is CancellationError {
                self.setState(.cancelled)
            } catch {
                if self.site.isConnected {
                    self.setState(.failed(error.localizedDescription))
                } else {
                    self.setState(.offline)
                }
            }
        }

        activeSaveTask = saveTask
        await saveTask.value

        if let snap = snapshotToCleanup {
            _ = Darwin.unlink(snap.path)
        }
        activeSaveTask = nil
        isBusy = false

        if queued && !disposed {
            queued = false
            if (watch?.revision ?? 0) != revision {
                handleFileChange()
            }
        }
    }
}

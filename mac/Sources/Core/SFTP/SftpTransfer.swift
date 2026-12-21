import Foundation
import Darwin

// Exact 1:1 port of Windows `SftpTransfer.cs` + conflict/retry loop from `SftpTransferDialog.cs`.
// Stages and verifies in the destination directory. Never replaces without explicit per-file
// approval, an unchanged target, and an exclusive backup; never falls back to delete+rename.

enum SftpTransferError: Error, LocalizedError, Equatable {
    case nonRetryable(String)
    case io(String)
    case unsupportedReplacement(backupPath: String, alternative: String)

    var errorDescription: String? {
        switch self {
        case .nonRetryable(let msg): return msg
        case .io(let msg): return msg
        case .unsupportedReplacement:
            return uiText("The server does not support replacement. The target was not changed.")
        }
    }
}

struct SftpNameConflictError: Error, Equatable, Sendable {
    let info: SftpConflictInfo
}

enum SftpTransferRate {
    /// Formats throughput and ETA matching Windows `SftpTransferDialog.ApplyProgress`.
    static func format(bytesTransferred: Int64, totalBytes: Int64, elapsedSeconds: Double) -> String? {
        guard elapsedSeconds >= 0.5, bytesTransferred > 0, bytesTransferred < totalBytes else { return nil }
        let rate = Double(bytesTransferred) / elapsedSeconds
        guard rate > 0, rate.isFinite else { return nil }
        let remainingSeconds = Double(totalBytes - bytesTransferred) / rate
        guard remainingSeconds.isFinite, remainingSeconds < Double(Int.max) else { return nil }

        let roundedSeconds = Int(ceil(remainingSeconds))
        let remainingText: String
        if roundedSeconds <= 1 {
            remainingText = uiText("1 second")
        } else if roundedSeconds < 60 {
            remainingText = uiText("{0} seconds", String(roundedSeconds))
        } else {
            let mins = max(1, Int(ceil(remainingSeconds / 60.0)))
            remainingText = mins == 1 ? uiText("1 minute") : uiText("{0} minutes", String(mins))
        }
        let speedText = Format.bytes(Int64(max(1.0, rate)))
        return uiText("{0}/s · about {1} remaining", speedText, remainingText)
    }
}

enum SftpTransfer {
    static let chunkSize = 65536
    static let maxDepth = 256
    static let maxTempAttempts = 4
    private static let progressIntervalNs: UInt64 = 75_000_000 // 75 ms

    /// Serializing transfer sessions prevents AB-BA deadlocks across opposing A->B / B->A transfers.
    private static let transferGate = SftpAsyncGate()

    enum RemainingConflictPolicy: Equatable, Sendable {
        case ask
        case keepBoth
        case skip
    }

    final class TransferTracker: @unchecked Sendable {
        var alternateNames: [String: String] = [:]
        var replacements: [String: SftpConflictInfo] = [:]
        var remainingPolicy: RemainingConflictPolicy = .ask
        var skippedIndices: Set<Int> = []
        var backupPath: String? = nil
        var unsupportedReplacement: SftpConflictInfo? = nil
        var plannedBytes: Int64? = nil
        var completedTopLevel: Int = 0
        var completedItems: Int = 0
        var totalItems: Int = 0
        var currentTopLevelCreatedDirectory: Bool = false
        var nonRetryableFailure: Bool = false

        func approval(for targetPath: String) -> SftpConflictInfo? {
            replacements[targetPath]
        }
    }

    private struct PlannedItem: Sendable {
        let sourcePath: String
        var destinationPath: String
        var displayName: String
        let isDirectory: Bool
        let size: Int64
        let topLevelIndex: Int
        var isLastInTopLevel: Bool
        let modifiedUTC: Date
    }

    private struct RemoteChild: Sendable {
        let name: String
        let isDirectory: Bool
        let size: Int64
    }

    static func makeTempName() -> String {
        ".foldersplitter-tmp-\(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()).part"
    }

    /// Copies POSIX permission bits (rwxrwxrwx) from `original` to `copy` on the same SFTP client.
    static func matchFilePermissions(client: SftpClient, original: String, copy: String) async throws {
        let origAttrs = try await client.lstat(original)
        guard let perms = origAttrs.permissionBits else { return }
        // Preserve standard owner/group/other rwx bits (0o777) matching Windows MatchFilePermissions.
        let rwx = perms & 0o777
        try await client.setstat(copy, attrs: SftpAttributes(permissions: rwx))
    }

    // MARK: - Interactive Transfer Orchestrator (Conflict Resolution + Partial Retry Summary)

    /// Executes an SFTP transfer with interactive per-conflict resolution and honest partial summary.
    static func runInteractive(
        source: SftpSite?,
        paths: [String],
        destination: SftpSite?,
        directory: String,
        progress: @escaping @Sendable (SftpTransferProgress) -> Void,
        resolveConflict: @escaping @MainActor (SftpConflictInfo) async -> SftpConflictResolution
    ) async -> SftpTransferSummary {
        var summary = SftpTransferSummary()
        var remainingPaths = paths
        var alternateNames: [String: String] = [:]
        var replacements: [String: SftpConflictInfo] = [:]
        var remainingPolicy: RemainingConflictPolicy = .ask
        var cumulativeSkipped = 0
        var cumulativeTransferred = 0
        var anyCreatedDir = false

        while !remainingPaths.isEmpty {
            let tracker = TransferTracker()
            tracker.alternateNames = alternateNames
            tracker.replacements = replacements
            tracker.remainingPolicy = remainingPolicy

            do {
                try await copyCore(
                    source: source,
                    paths: remainingPaths,
                    destination: destination,
                    directory: directory,
                    progress: progress,
                    tracker: tracker
                )
                cumulativeSkipped += tracker.skippedIndices.count
                cumulativeTransferred += remainingPaths.count - tracker.skippedIndices.count
                if let backup = tracker.backupPath {
                    summary.backupPaths.append(backup)
                }
                summary.transferredCount = cumulativeTransferred
                summary.skippedCount = cumulativeSkipped
                summary.createdDestinationFolder = anyCreatedDir || tracker.currentTopLevelCreatedDirectory
                return summary
            } catch let conflict as SftpNameConflictError {
                let info = conflict.info
                let remainingCount = max(0, remainingPaths.count - info.index - 1)
                let adjustedInfo = SftpConflictInfo(
                    index: info.index,
                    name: info.name,
                    alternativeName: info.alternativeName,
                    sourcePath: info.sourcePath,
                    targetPath: info.targetPath,
                    incoming: info.incoming,
                    existing: info.existing,
                    backupName: info.backupName,
                    remainingCount: remainingCount
                )
                let resolution = await resolveConflict(adjustedInfo)
                switch resolution.choice {
                case .cancel:
                    summary.transferredCount = cumulativeTransferred
                    summary.skippedCount = cumulativeSkipped
                    summary.createdDestinationFolder = anyCreatedDir
                    summary.cancelled = true
                    return summary
                case .keepBoth:
                    if resolution.applyToRemaining {
                        remainingPolicy = .keepBoth
                    }
                    alternateNames[remainingPaths[info.index]] = info.alternativeName
                case .skip:
                    if resolution.applyToRemaining {
                        remainingPolicy = .skip
                    }
                    remainingPaths.remove(at: info.index)
                    cumulativeSkipped += 1
                case .backupAndReplace:
                    // Per-file only; applyToRemaining never auto-replaces.
                    guard info.isFileReplaceable else {
                        alternateNames[remainingPaths[info.index]] = info.alternativeName
                        continue
                    }
                    replacements[info.targetPath] = info
                }
            } catch is CancellationError {
                anyCreatedDir = anyCreatedDir || tracker.currentTopLevelCreatedDirectory
                summary.transferredCount = cumulativeTransferred + tracker.completedTopLevel
                summary.skippedCount = cumulativeSkipped
                summary.createdDestinationFolder = anyCreatedDir
                summary.cancelled = true
                return summary
            } catch {
                anyCreatedDir = anyCreatedDir || tracker.currentTopLevelCreatedDirectory
                if let backup = tracker.backupPath {
                    summary.backupPaths.append(backup)
                }
                if tracker.completedTopLevel > 0 {
                    let skippedDone = tracker.skippedIndices.filter { $0 < tracker.completedTopLevel }.count
                    cumulativeSkipped += skippedDone
                    cumulativeTransferred += tracker.completedTopLevel - skippedDone
                    remainingPaths = Array(remainingPaths.dropFirst(tracker.completedTopLevel))
                }
                summary.transferredCount = cumulativeTransferred
                summary.skippedCount = cumulativeSkipped
                summary.createdDestinationFolder = anyCreatedDir
                summary.nonRetryableFailure = tracker.nonRetryableFailure
                if replacements.isEmpty && canRetry(
                    error: error,
                    source: source,
                    destination: destination,
                    tracker: tracker,
                    remainingTopLevelCount: remainingPaths.count
                ) {
                    summary.retryablePaths = remainingPaths
                }
                if tracker.unsupportedReplacement != nil {
                    summary.errorMessage = uiText("The server does not support replacement. The target was not changed.")
                    summary.nonRetryableFailure = true
                } else {
                    summary.errorMessage = error.localizedDescription
                }
                return summary
            }
        }

        summary.transferredCount = cumulativeTransferred
        summary.skippedCount = cumulativeSkipped
        summary.createdDestinationFolder = anyCreatedDir
        return summary
    }

    // MARK: - Core Transfer Pipeline

    static func copy(
        source: SftpSite?,
        paths: [String],
        destination: SftpSite?,
        directory: String,
        progress: (@Sendable (SftpTransferProgress) -> Void)? = nil
    ) async throws {
        try await copyCore(
            source: source,
            paths: paths,
            destination: destination,
            directory: directory,
            progress: progress,
            tracker: nil
        )
    }

    static func copyCore(
        source: SftpSite?,
        paths: [String],
        destination: SftpSite?,
        directory: String,
        progress: (@Sendable (SftpTransferProgress) -> Void)?,
        tracker: TransferTracker?
    ) async throws {
        guard !paths.isEmpty else {
            throw SftpTransferError.nonRetryable("At least one source path is required.")
        }
        guard source != nil || destination != nil else {
            throw SftpTransferError.nonRetryable("At least one transfer endpoint must be an SFTP server.")
        }
        try Task.checkCancellation()

        try await transferGate.wait()
        defer { transferGate.signal() }

        let reporter = ProgressThrottler(callback: progress)
        reporter.report(SftpTransferProgress(
            currentName: "",
            completedItems: 0,
            totalItems: 0,
            bytesTransferred: 0,
            totalBytes: nil,
            isScanning: true
        ), force: true)

        let validatedDestination: String
        let destCanonical: String?
        if let destination {
            (validatedDestination, destCanonical) = try await validateRemoteDestination(
                destination: destination,
                directory: directory,
                tracker: tracker
            )
        } else {
            validatedDestination = try validateLocalDestination(directory: directory, tracker: tracker)
            destCanonical = nil
        }

        let plan = try await buildPlan(
            source: source,
            paths: paths,
            destination: destination,
            destDirectory: validatedDestination,
            destCanonical: destCanonical,
            reporter: reporter,
            tracker: tracker
        )

        var totalBytes = tracker?.plannedBytes ?? sumBytes(plan)
        tracker?.totalItems = plan.count

        var completedItems = 0
        var bytesTransferred: Int64 = 0
        reporter.report(SftpTransferProgress(
            currentName: plan.first?.displayName ?? "",
            completedItems: 0,
            totalItems: plan.count,
            bytesTransferred: 0,
            totalBytes: totalBytes
        ), force: true)

        for item in plan {
            try Task.checkCancellation()
            if let source, !source.isConnected { throw SftpProtocolError.notConnected }
            if let destination, !destination.isConnected { throw SftpProtocolError.notConnected }

            tracker?.backupPath = nil
            reporter.report(SftpTransferProgress(
                currentName: item.displayName,
                completedItems: completedItems,
                totalItems: plan.count,
                bytesTransferred: bytesTransferred,
                totalBytes: totalBytes
            ), force: false)

            if item.isDirectory {
                if let destination {
                    try await createRemoteDirectoryExclusive(destination: destination, path: item.destinationPath, tracker: tracker)
                } else {
                    try createLocalDirectoryExclusive(path: item.destinationPath, tracker: tracker)
                }
                completedItems += 1
                recordItemCompleted(tracker: tracker, item: item)
            } else {
                let onChunk: (Int64) -> Void = { delta in
                    bytesTransferred += delta
                    reporter.report(SftpTransferProgress(
                        currentName: item.displayName,
                        completedItems: completedItems,
                        totalItems: plan.count,
                        bytesTransferred: bytesTransferred,
                        totalBytes: totalBytes
                    ), force: false)
                }
                let adjustTotal: (Int64) -> Void = { delta in
                    totalBytes = max(0, totalBytes + delta)
                }

                if source == nil, let destination {
                    try await copyLocalToRemote(
                        sourcePath: item.sourcePath,
                        destination: destination,
                        finalPath: item.destinationPath,
                        plannedSize: item.size,
                        adjustTotalBytes: adjustTotal,
                        onChunk: onChunk,
                        tracker: tracker
                    )
                } else if let source, destination == nil {
                    try await copyRemoteToLocal(
                        source: source,
                        sourcePath: item.sourcePath,
                        finalPath: item.destinationPath,
                        plannedSize: item.size,
                        adjustTotalBytes: adjustTotal,
                        onChunk: onChunk,
                        tracker: tracker
                    )
                } else if let source, let destination {
                    try await copyRemoteToRemote(
                        source: source,
                        sourcePath: item.sourcePath,
                        destination: destination,
                        finalPath: item.destinationPath,
                        plannedSize: item.size,
                        adjustTotalBytes: adjustTotal,
                        onChunk: onChunk,
                        tracker: tracker
                    )
                }

                completedItems += 1
                recordItemCompleted(tracker: tracker, item: item)
            }

            reporter.report(SftpTransferProgress(
                currentName: item.displayName,
                completedItems: completedItems,
                totalItems: plan.count,
                bytesTransferred: bytesTransferred,
                totalBytes: totalBytes
            ), force: completedItems == plan.count)
        }
    }

    static func canRetry(
        error: Error,
        source: SftpSite?,
        destination: SftpSite?,
        tracker: TransferTracker,
        remainingTopLevelCount: Int
    ) -> Bool {
        if remainingTopLevelCount <= 0 || tracker.nonRetryableFailure || tracker.currentTopLevelCreatedDirectory {
            return false
        }
        if let source, !source.isConnected { return false }
        if let destination, !destination.isConnected { return false }
        if error is SftpTransferError {
            if case .nonRetryable = error as! SftpTransferError { return false }
            if case .unsupportedReplacement = error as! SftpTransferError { return false }
        }
        if let proto = error as? SftpProtocolError {
            if proto.isPermissionDenied || proto.isNotFound || proto.isOpUnsupported { return false }
            return true
        }
        if error is SftpFileError { return false }
        return true
    }

    // MARK: - Planning & Conflict Checking

    private static func buildPlan(
        source: SftpSite?,
        paths: [String],
        destination: SftpSite?,
        destDirectory: String,
        destCanonical: String?,
        reporter: ProgressThrottler,
        tracker: TransferTracker?
    ) async throws -> [PlannedItem] {
        let destIsLocal = destination == nil
        var seenTopLevel = Set<String>()
        var plan: [PlannedItem] = []

        func nameKey(_ name: String) -> String {
            destIsLocal ? name.lowercased() : name
        }

        for i in 0..<paths.count {
            try Task.checkCancellation()
            let rawSource = paths[i]
            guard !rawSource.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw nonRetryable(tracker, "Source path cannot be empty.")
            }
            let startIndex = plan.count
            if let source {
                try await planRemoteSource(
                    source: source,
                    rawSource: rawSource,
                    destination: destination,
                    destDirectory: destDirectory,
                    destCanonical: destCanonical,
                    topLevelIndex: i,
                    seenTopLevel: &seenTopLevel,
                    nameKey: nameKey,
                    plan: &plan,
                    reporter: reporter,
                    tracker: tracker
                )
            } else {
                try planLocalSource(
                    rawSource: rawSource,
                    destDirectory: destDirectory,
                    topLevelIndex: i,
                    seenTopLevel: &seenTopLevel,
                    nameKey: nameKey,
                    plan: &plan,
                    reporter: reporter,
                    tracker: tracker
                )
            }
            if plan.count > startIndex {
                plan[plan.count - 1].isLastInTopLevel = true
            }
        }

        tracker?.plannedBytes = sumBytes(plan)

        // Check top-level targets for conflicts before transferring any bytes.
        var previousTopLevel = -1
        for i in 0..<plan.count {
            let item = plan[i]
            if item.topLevelIndex == previousTopLevel { continue }
            previousTopLevel = item.topLevelIndex
            try Task.checkCancellation()

            let incoming: SftpVersionStamp? = item.isDirectory
                ? nil
                : SftpVersionStamp(size: item.size, modifiedUTC: wholeSecond(item.modifiedUTC))

            if let approval = tracker?.approval(for: item.destinationPath) {
                let targetExists = try await targetPathExists(destination: destination, path: approval.targetPath)
                let currentStamp = try await targetVersionStamp(destination: destination, path: approval.targetPath)
                if approval.sourcePath != item.sourcePath
                    || approval.incoming != incoming
                    || !targetExists
                    || approval.existing == nil
                    || currentStamp != approval.existing {
                    throw nonRetryable(tracker, uiText("The file changed. Check both files again."))
                }
                continue
            }

            guard try await targetPathExists(destination: destination, path: item.destinationPath) else { continue }
            guard let tracker else {
                throw nonRetryable(tracker, uiText("An item with that name already exists."))
            }

            if tracker.remainingPolicy == .skip && !item.isDirectory {
                tracker.skippedIndices.insert(item.topLevelIndex)
                continue
            }

            let name = item.displayName
            let splitIndex: String.Index
            if item.isDirectory {
                splitIndex = name.endIndex
            } else if let dot = name.lastIndex(of: "."), dot > name.startIndex {
                splitIndex = dot
            } else {
                splitIndex = name.endIndex
            }
            let stem = String(name[..<splitIndex])
            let ext = String(name[splitIndex...])

            var assigned = false
            for n in 2...100 {
                try Task.checkCancellation()
                let alternate = "\(stem) (\(n))\(ext)"
                if seenTopLevel.contains(nameKey(alternate)) { continue }
                let altPath = destIsLocal
                    ? (destDirectory as NSString).appendingPathComponent(alternate)
                    : (try SftpPath.join(destDirectory, alternate))
                if try await targetPathExists(destination: destination, path: altPath) { continue }

                if tracker.remainingPolicy == .keepBoth && !item.isDirectory {
                    seenTopLevel.insert(nameKey(alternate))
                    plan[i].destinationPath = altPath
                    plan[i].displayName = alternate
                    assigned = true
                    break
                }

                let existing = try await targetVersionStamp(destination: destination, path: item.destinationPath)
                var backupName: String? = nil
                let sameFile: Bool
                if let source, let destination, sameServer(source, destination), item.sourcePath == item.destinationPath {
                    sameFile = true
                } else {
                    sameFile = false
                }
                if incoming != nil && existing != nil && !sameFile {
                    for version in 1...100 {
                        try Task.checkCancellation()
                        let suffix = version == 1 ? ".bak" : ".bak.\(version)"
                        let candidateName = name + suffix
                        let candidatePath = item.destinationPath + suffix
                        if seenTopLevel.contains(nameKey(candidateName)) { continue }
                        if try await targetPathExists(destination: destination, path: candidatePath) { continue }
                        backupName = candidateName
                        break
                    }
                }
                throw SftpNameConflictError(info: SftpConflictInfo(
                    index: previousTopLevel,
                    name: name,
                    alternativeName: alternate,
                    sourcePath: item.sourcePath,
                    targetPath: item.destinationPath,
                    incoming: incoming,
                    existing: existing,
                    backupName: backupName,
                    remainingCount: max(0, paths.count - previousTopLevel - 1)
                ))
            }
            if !assigned {
                throw nonRetryable(tracker, uiText("An item with that name already exists."))
            }
        }

        if let tracker, !tracker.skippedIndices.isEmpty {
            plan.removeAll { tracker.skippedIndices.contains($0.topLevelIndex) }
            tracker.plannedBytes = sumBytes(plan)
        }
        return plan
    }

    private static func planLocalSource(
        rawSource: String,
        destDirectory: String,
        topLevelIndex: Int,
        seenTopLevel: inout Set<String>,
        nameKey: (String) -> String,
        plan: inout [PlannedItem],
        reporter: ProgressThrottler,
        tracker: TransferTracker?
    ) throws {
        let srcPath = try validateLocalAbsolutePath(rawSource, allowRoot: false, tracker: tracker)
        var st = stat()
        guard Darwin.lstat(srcPath, &st) == 0 else {
            tracker?.nonRetryableFailure = true
            throw SftpTransferError.nonRetryable("The source item was not found: \(srcPath)")
        }
        let type = st.st_mode & S_IFMT
        if type == S_IFLNK {
            throw nonRetryable(tracker, "Symbolic links are not supported.")
        }
        guard type == S_IFDIR || type == S_IFREG else {
            throw nonRetryable(tracker, "Only regular files and folders can be copied.")
        }

        let leaf = tracker?.alternateNames[rawSource] ?? (srcPath as NSString).lastPathComponent
        try validateRemoteChildName(leaf, tracker: tracker)
        guard seenTopLevel.insert(nameKey(leaf)).inserted else {
            throw nonRetryable(tracker, "Two items have the same name.")
        }

        let destPath = try SftpPath.join(destDirectory, leaf)
        if type == S_IFDIR {
            plan.append(PlannedItem(
                sourcePath: srcPath,
                destinationPath: destPath,
                displayName: leaf,
                isDirectory: true,
                size: 0,
                topLevelIndex: topLevelIndex,
                isLastInTopLevel: false,
                modifiedUTC: Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec))
            ))
            try walkLocalDirectory(
                sourceDir: srcPath,
                destDir: destPath,
                displayPrefix: leaf,
                topLevelIndex: topLevelIndex,
                depth: 0,
                plan: &plan,
                reporter: reporter,
                tracker: tracker
            )
        } else {
            plan.append(PlannedItem(
                sourcePath: srcPath,
                destinationPath: destPath,
                displayName: leaf,
                isDirectory: false,
                size: Int64(st.st_size),
                topLevelIndex: topLevelIndex,
                isLastInTopLevel: false,
                modifiedUTC: Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec))
            ))
        }
    }

    private static func walkLocalDirectory(
        sourceDir: String,
        destDir: String,
        displayPrefix: String,
        topLevelIndex: Int,
        depth: Int,
        plan: inout [PlannedItem],
        reporter: ProgressThrottler,
        tracker: TransferTracker?
    ) throws {
        if depth >= maxDepth {
            throw nonRetryable(tracker, "Folder nesting is too deep.")
        }
        guard let dir = Darwin.opendir(sourceDir) else {
            throw SftpTransferError.io("Could not read local folder: \(sourceDir)")
        }
        defer { Darwin.closedir(dir) }

        var names: [String] = []
        while let entryPtr = Darwin.readdir(dir) {
            try Task.checkCancellation()
            let name = withUnsafePointer(to: &entryPtr.pointee.d_name) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: Int(NAME_MAX) + 1) {
                    String(cString: $0)
                }
            }
            if name == "." || name == ".." { continue }
            names.append(name)
        }
        names.sort()

        var seenChildren = Set<String>()
        for name in names {
            try Task.checkCancellation()
            try validateRemoteChildName(name, tracker: tracker)
            guard seenChildren.insert(name).inserted else {
                throw nonRetryable(tracker, "Two items have the same name.")
            }

            let childSource = (sourceDir as NSString).appendingPathComponent(name)
            var st = stat()
            guard Darwin.lstat(childSource, &st) == 0 else {
                throw SftpTransferError.io("Could not inspect local item: \(childSource)")
            }
            let type = st.st_mode & S_IFMT
            if type == S_IFLNK {
                throw nonRetryable(tracker, "Symbolic links are not supported.")
            }
            guard type == S_IFDIR || type == S_IFREG else {
                throw nonRetryable(tracker, "Only regular files and folders can be copied.")
            }

            let childDest = try SftpPath.join(destDir, name)
            let display = "\(displayPrefix)/\(name)"
            reporter.report(SftpTransferProgress(
                currentName: display,
                completedItems: 0,
                totalItems: 0,
                bytesTransferred: 0,
                totalBytes: nil,
                isScanning: true
            ), force: false)

            if type == S_IFDIR {
                plan.append(PlannedItem(
                    sourcePath: childSource,
                    destinationPath: childDest,
                    displayName: display,
                    isDirectory: true,
                    size: 0,
                    topLevelIndex: topLevelIndex,
                    isLastInTopLevel: false,
                    modifiedUTC: Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec))
                ))
                try walkLocalDirectory(
                    sourceDir: childSource,
                    destDir: childDest,
                    displayPrefix: display,
                    topLevelIndex: topLevelIndex,
                    depth: depth + 1,
                    plan: &plan,
                    reporter: reporter,
                    tracker: tracker
                )
            } else {
                plan.append(PlannedItem(
                    sourcePath: childSource,
                    destinationPath: childDest,
                    displayName: display,
                    isDirectory: false,
                    size: Int64(st.st_size),
                    topLevelIndex: topLevelIndex,
                    isLastInTopLevel: false,
                    modifiedUTC: Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec))
                ))
            }
        }
    }

    private static func planRemoteSource(
        source: SftpSite,
        rawSource: String,
        destination: SftpSite?,
        destDirectory: String,
        destCanonical: String?,
        topLevelIndex: Int,
        seenTopLevel: inout Set<String>,
        nameKey: (String) -> String,
        plan: inout [PlannedItem],
        reporter: ProgressThrottler,
        tracker: TransferTracker?
    ) async throws {
        let destIsLocal = destination == nil
        let srcPath = try validateRemoteAbsolutePath(rawSource, allowRoot: false, tracker: tracker)
        let meta = try await inspectRemotePath(site: source, path: srcPath, tracker: tracker)

        if let destination, sameServer(source, destination), meta.isDirectory {
            if SftpPath.isSameOrDescendant(srcPath, destDirectory)
                || (destCanonical != nil && SftpPath.isSameOrDescendant(meta.canonicalPath, destCanonical!)) {
                throw nonRetryable(tracker, "Cannot copy a folder into itself.")
            }
        }

        let leaf = tracker?.alternateNames[rawSource] ?? SftpPath.leaf(srcPath)
        if destIsLocal {
            try validateLocalChildName(leaf, tracker: tracker)
        } else {
            try validateRemoteChildName(leaf, tracker: tracker)
        }
        guard seenTopLevel.insert(nameKey(leaf)).inserted else {
            throw nonRetryable(
                tracker,
                destIsLocal
                    ? "Two items have names that differ only in letter case."
                    : "Two items have the same name."
            )
        }

        let destPath = destIsLocal
            ? (destDirectory as NSString).appendingPathComponent(leaf)
            : (try SftpPath.join(destDirectory, leaf))

        if meta.isDirectory {
            plan.append(PlannedItem(
                sourcePath: srcPath,
                destinationPath: destPath,
                displayName: leaf,
                isDirectory: true,
                size: 0,
                topLevelIndex: topLevelIndex,
                isLastInTopLevel: false,
                modifiedUTC: meta.modifiedUTC
            ))
            try await walkRemoteDirectory(
                source: source,
                sourceDir: srcPath,
                destIsLocal: destIsLocal,
                destDir: destPath,
                displayPrefix: leaf,
                topLevelIndex: topLevelIndex,
                depth: 0,
                plan: &plan,
                reporter: reporter,
                tracker: tracker
            )
        } else {
            plan.append(PlannedItem(
                sourcePath: srcPath,
                destinationPath: destPath,
                displayName: leaf,
                isDirectory: false,
                size: meta.size,
                topLevelIndex: topLevelIndex,
                isLastInTopLevel: false,
                modifiedUTC: meta.modifiedUTC
            ))
        }
    }

    private static func walkRemoteDirectory(
        source: SftpSite,
        sourceDir: String,
        destIsLocal: Bool,
        destDir: String,
        displayPrefix: String,
        topLevelIndex: Int,
        depth: Int,
        plan: inout [PlannedItem],
        reporter: ProgressThrottler,
        tracker: TransferTracker?
    ) async throws {
        if depth >= maxDepth {
            throw nonRetryable(tracker, "Folder nesting is too deep.")
        }

        let children: [RemoteChild] = try await source.use { client in
            let entries = try await client.listDirectory(sourceDir)
            var list: [RemoteChild] = []
            list.reserveCapacity(entries.count)
            for entry in entries {
                try Task.checkCancellation()
                if entry.filename == "." || entry.filename == ".." { continue }
                if entry.filename == SftpFileOps.trashName && entry.attrs.isDirectory { continue }
                guard SftpPath.isValidName(entry.filename) else {
                    throw nonRetryable(tracker, "Unsafe file name from server.")
                }
                if entry.attrs.isSymbolicLink {
                    throw nonRetryable(tracker, "Symbolic links are not supported.")
                }
                guard entry.attrs.isDirectory || entry.attrs.isRegularFile else {
                    throw nonRetryable(tracker, "Only regular files and folders can be copied.")
                }
                list.append(RemoteChild(
                    name: entry.filename,
                    isDirectory: entry.attrs.isDirectory,
                    size: entry.attrs.signedSize
                ))
            }
            return list
        }

        var seenChildren = Set<String>()
        for child in children {
            try Task.checkCancellation()
            if destIsLocal {
                try validateLocalChildName(child.name, tracker: tracker)
            } else {
                try validateRemoteChildName(child.name, tracker: tracker)
            }
            let key = destIsLocal ? child.name.lowercased() : child.name
            guard seenChildren.insert(key).inserted else {
                throw nonRetryable(
                    tracker,
                    destIsLocal
                        ? "Two items have names that differ only in letter case."
                        : "Two items have the same name."
                )
            }

            let childSource = try SftpPath.join(sourceDir, child.name)
            let childDest = destIsLocal
                ? (destDir as NSString).appendingPathComponent(child.name)
                : (try SftpPath.join(destDir, child.name))
            let display = "\(displayPrefix)/\(child.name)"

            reporter.report(SftpTransferProgress(
                currentName: display,
                completedItems: 0,
                totalItems: 0,
                bytesTransferred: 0,
                totalBytes: nil,
                isScanning: true
            ), force: false)

            if child.isDirectory {
                plan.append(PlannedItem(
                    sourcePath: childSource,
                    destinationPath: childDest,
                    displayName: display,
                    isDirectory: true,
                    size: 0,
                    topLevelIndex: topLevelIndex,
                    isLastInTopLevel: false,
                    modifiedUTC: Date(timeIntervalSince1970: 0)
                ))
                try await walkRemoteDirectory(
                    source: source,
                    sourceDir: childSource,
                    destIsLocal: destIsLocal,
                    destDir: childDest,
                    displayPrefix: display,
                    topLevelIndex: topLevelIndex,
                    depth: depth + 1,
                    plan: &plan,
                    reporter: reporter,
                    tracker: tracker
                )
            } else {
                plan.append(PlannedItem(
                    sourcePath: childSource,
                    destinationPath: childDest,
                    displayName: display,
                    isDirectory: false,
                    size: child.size,
                    topLevelIndex: topLevelIndex,
                    isLastInTopLevel: false,
                    modifiedUTC: Date(timeIntervalSince1970: 0)
                ))
            }
        }
    }

    // MARK: - Exclusive Directory Creation

    private static func createLocalDirectoryExclusive(path: String, tracker: TransferTracker?) throws {
        try Task.checkCancellation()
        if Darwin.mkdir(path, 0o755) != 0 {
            let err = errno
            if err == EEXIST {
                throw nonRetryable(tracker, uiText("An item with that name already exists."))
            }
            throw POSIXError(POSIXErrorCode(rawValue: err) ?? .EIO)
        }
    }

    private static func createRemoteDirectoryExclusive(
        destination: SftpSite,
        path: String,
        tracker: TransferTracker?
    ) async throws {
        try await destination.use { client in
            try Task.checkCancellation()
            if try await client.exists(path) {
                throw nonRetryable(tracker, uiText("An item with that name already exists."))
            }
            do {
                try await client.mkdir(path)
            } catch {
                if (try? await client.exists(path)) == true {
                    throw nonRetryable(tracker, uiText("An item with that name already exists."))
                }
                throw error
            }
        }
    }

    // MARK: - File Transfers (Local -> Remote, Remote -> Local, Remote -> Remote)

    private static func copyLocalToRemote(
        sourcePath: String,
        destination: SftpSite,
        finalPath: String,
        plannedSize: Int64,
        adjustTotalBytes: (Int64) -> Void,
        onChunk: @escaping (Int64) -> Void,
        tracker: TransferTracker?
    ) async throws {
        try Task.checkCancellation()
        let fd = Darwin.open(sourcePath, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else {
            let err = errno
            if err == ELOOP { throw nonRetryable(tracker, "Symbolic links are not supported.") }
            throw POSIXError(POSIXErrorCode(rawValue: err) ?? .EIO)
        }
        defer { Darwin.close(fd) }

        var st = stat()
        guard Darwin.fstat(fd, &st) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard (st.st_mode & S_IFMT) == S_IFREG else {
            throw nonRetryable(tracker, "Expected a regular file.")
        }
        let expectedLength = Int64(st.st_size)
        if expectedLength != plannedSize { adjustTotalBytes(expectedLength - plannedSize) }

        var remoteHandle: SftpHandle? = nil
        var ownedTempPath: String? = nil
        do {
            let (handle, tempPath) = try await openRemoteTempExclusive(
                destination: destination,
                destDir: SftpPath.parent(finalPath),
                finalPath: finalPath,
                tracker: tracker
            )
            remoteHandle = handle
            ownedTempPath = tempPath

            let copied: UInt64 = try await destination.use { client in
                var rawBuf = [UInt8](repeating: 0, count: chunkSize)
                return try await client.writePipelined(
                    handle: handle,
                    chunkSize: chunkSize,
                    nextChunk: {
                        try Task.checkCancellation()
                        while true {
                            let n = Darwin.read(fd, &rawBuf, chunkSize)
                            if n > 0 { return Data(rawBuf[0..<n]) }
                            if n == 0 { return nil }
                            if errno == EINTR { continue }
                            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                        }
                    },
                    onAcknowledged: { acked in
                        onChunk(Int64(acked))
                    }
                )
            }

            if let h = remoteHandle {
                try await destination.use { client in
                    try await client.close(h)
                }
                remoteHandle = nil
            }

            guard Int64(copied) == expectedLength else {
                throw SftpTransferError.io("The copied file size did not match the source file.")
            }

            let tempToVerify = ownedTempPath!
            let remoteSize = try await destination.use { client in
                try await client.lstat(tempToVerify).signedSize
            }
            guard remoteSize == Int64(copied) else {
                throw SftpTransferError.io("The copied file size did not match the source file.")
            }

            try await finalizeRemoteTemp(
                destination: destination,
                tempPath: tempToVerify,
                finalPath: finalPath,
                tracker: tracker
            )
            ownedTempPath = nil
        } catch {
            if let h = remoteHandle {
                await cleanupRemoteHandle(site: destination, handle: h)
            }
            if let tmp = ownedTempPath {
                await cleanupRemoteTempFile(site: destination, tempPath: tmp)
            }
            throw error
        }
    }

    private static func copyRemoteToLocal(
        source: SftpSite,
        sourcePath: String,
        finalPath: String,
        plannedSize: Int64,
        adjustTotalBytes: (Int64) -> Void,
        onChunk: @escaping (Int64) -> Void,
        tracker: TransferTracker?
    ) async throws {
        var remoteHandle: SftpHandle? = nil
        var localFD: Int32 = -1
        var ownedTempPath: String? = nil

        do {
            let (handle, expectedLength) = try await openRemoteSource(
                source: source,
                sourcePath: sourcePath,
                tracker: tracker
            )
            remoteHandle = handle
            if expectedLength != plannedSize { adjustTotalBytes(expectedLength - plannedSize) }

            let destDir = (finalPath as NSString).deletingLastPathComponent
            let (fd, tempPath) = try openLocalTempExclusive(destDir: destDir, finalPath: finalPath, tracker: tracker)
            localFD = fd
            ownedTempPath = tempPath

            let copied: UInt64 = try await source.use { client in
                try await client.readPipelined(
                    handle: handle,
                    totalLength: UInt64(max(0, expectedLength)),
                    chunkSize: chunkSize
                ) { chunk in
                    try Task.checkCancellation()
                    guard SftpAskpassWire.writeAll(fd: fd, data: chunk) else {
                        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                    }
                    onChunk(Int64(chunk.count))
                }
            }

            let synced = Darwin.fsync(localFD) == 0
            let closed = Darwin.close(localFD) == 0
            localFD = -1
            guard synced && closed else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }

            if let h = remoteHandle {
                try await source.use { client in
                    try await client.close(h)
                }
                remoteHandle = nil
            }

            guard Int64(copied) == expectedLength else {
                throw SftpTransferError.io("The copied file size did not match the source file.")
            }

            var tmpStat = stat()
            guard Darwin.lstat(tempPath, &tmpStat) == 0, Int64(tmpStat.st_size) == Int64(copied) else {
                throw SftpTransferError.io("The copied file size did not match the source file.")
            }

            if let update = tracker?.approval(for: finalPath), let backupName = update.backupName {
                let backupPath = (destDir as NSString).appendingPathComponent(backupName)
                guard localVersionStamp(at: finalPath) == update.existing else {
                    throw nonRetryable(tracker, uiText("The file changed. Check both files again."))
                }
                try copyLocalFileExclusive(from: finalPath, to: backupPath)
                tracker?.backupPath = backupPath
                try Task.checkCancellation()

                var backupStat = stat()
                guard localVersionStamp(at: finalPath) == update.existing,
                      Darwin.lstat(backupPath, &backupStat) == 0,
                      Int64(backupStat.st_size) == update.existing?.size else {
                    throw nonRetryable(tracker, uiText("The file changed. Check both files again."))
                }

                // Preserve existing target file's POSIX permissions on replace.
                var targetStat = stat()
                if Darwin.lstat(finalPath, &targetStat) == 0 {
                    _ = Darwin.chmod(tempPath, targetStat.st_mode & 0o777)
                }

                // Atomic POSIX replace (same filesystem).
                guard Darwin.rename(tempPath, finalPath) == 0 else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
            } else {
                // Non-overwriting atomic rename using macOS `renamex_np(..., RENAME_EXCL)`.
                if Darwin.renamex_np(tempPath, finalPath, UInt32(RENAME_EXCL)) != 0 {
                    let err = errno
                    if err == EEXIST {
                        throw nonRetryable(tracker, uiText("An item with that name already exists."))
                    }
                    throw POSIXError(POSIXErrorCode(rawValue: err) ?? .EIO)
                }
            }
            ownedTempPath = nil
        } catch {
            if localFD >= 0 { Darwin.close(localFD) }
            if let h = remoteHandle {
                await cleanupRemoteHandle(site: source, handle: h)
            }
            if let tmp = ownedTempPath {
                _ = Darwin.unlink(tmp)
            }
            throw error
        }
    }

    private static func copyRemoteToRemote(
        source: SftpSite,
        sourcePath: String,
        destination: SftpSite,
        finalPath: String,
        plannedSize: Int64,
        adjustTotalBytes: (Int64) -> Void,
        onChunk: @escaping (Int64) -> Void,
        tracker: TransferTracker?
    ) async throws {
        var sourceHandle: SftpHandle? = nil
        var destHandle: SftpHandle? = nil
        var ownedTempPath: String? = nil

        do {
            let (sHandle, expectedLength) = try await openRemoteSource(
                source: source,
                sourcePath: sourcePath,
                tracker: tracker
            )
            sourceHandle = sHandle
            if expectedLength != plannedSize { adjustTotalBytes(expectedLength - plannedSize) }

            let (dHandle, tempPath) = try await openRemoteTempExclusive(
                destination: destination,
                destDir: SftpPath.parent(finalPath),
                finalPath: finalPath,
                tracker: tracker
            )
            destHandle = dHandle
            ownedTempPath = tempPath

            // Stream chunks between source and destination.
            // Note: If source === destination, calling both inside one `source.use` prevents self-deadlock!
            var copied: Int64 = 0
            if source === destination {
                copied = try await source.use { client in
                    var offset: UInt64 = 0
                    let total = UInt64(max(0, expectedLength))
                    let step = UInt32(min(chunkSize, client.maxReadLength, client.maxWriteLength))
                    while offset < total {
                        try Task.checkCancellation()
                        let toRead = UInt32(min(UInt64(step), total - offset))
                        guard let chunk = try await client.read(handle: sHandle, offset: offset, length: toRead), !chunk.isEmpty else {
                            break
                        }
                        try await client.write(handle: dHandle, offset: offset, data: chunk)
                        offset += UInt64(chunk.count)
                        onChunk(Int64(chunk.count))
                    }
                    return Int64(offset)
                }
            } else {
                var offset: UInt64 = 0
                let total = UInt64(max(0, expectedLength))
                while offset < total {
                    try Task.checkCancellation()
                    let currentOffset = offset
                    let chunk: Data? = try await source.use { sClient in
                        let toRead = UInt32(min(UInt64(min(chunkSize, sClient.maxReadLength)), total - currentOffset))
                        return try await sClient.read(handle: sHandle, offset: currentOffset, length: toRead)
                    }
                    guard let chunk, !chunk.isEmpty else { break }
                    try Task.checkCancellation()
                    try await destination.use { dClient in
                        let step = max(4096, min(chunkSize, dClient.maxWriteLength))
                        var pos = 0
                        while pos < chunk.count {
                            try Task.checkCancellation()
                            let end = min(pos + step, chunk.count)
                            let slice = (pos == 0 && end == chunk.count) ? chunk : Data(chunk[pos..<end])
                            try await dClient.write(handle: dHandle, offset: currentOffset + UInt64(pos), data: slice)
                            pos = end
                        }
                    }
                    offset += UInt64(chunk.count)
                    onChunk(Int64(chunk.count))
                }
                copied = Int64(offset)
            }

            if let h = destHandle {
                try await destination.use { try await $0.close(h) }
                destHandle = nil
            }
            if let h = sourceHandle {
                try await source.use { try await $0.close(h) }
                sourceHandle = nil
            }

            guard copied == expectedLength else {
                throw SftpTransferError.io("The copied file size did not match the source file.")
            }

            let tempToVerify = ownedTempPath!
            let remoteSize = try await destination.use { try await $0.lstat(tempToVerify).signedSize }
            guard remoteSize == copied else {
                throw SftpTransferError.io("The copied file size did not match the source file.")
            }

            try await finalizeRemoteTemp(
                destination: destination,
                tempPath: tempToVerify,
                finalPath: finalPath,
                tracker: tracker
            )
            ownedTempPath = nil
        } catch {
            if let h = destHandle { await cleanupRemoteHandle(site: destination, handle: h) }
            if let h = sourceHandle { await cleanupRemoteHandle(site: source, handle: h) }
            if let tmp = ownedTempPath { await cleanupRemoteTempFile(site: destination, tempPath: tmp) }
            throw error
        }
    }

    // MARK: - Staging, Finalize & Cleanup Helpers

    private static func openRemoteSource(
        source: SftpSite,
        sourcePath: String,
        tracker: TransferTracker?
    ) async throws -> (SftpHandle, Int64) {
        try await source.use { client in
            try Task.checkCancellation()
            let meta = try await SftpFileOps.inspectRemotePathCore(client: client, siteRoot: source.root, path: sourcePath)
            guard meta.isRegularFile else {
                throw nonRetryable(tracker, "Expected a regular file.")
            }
            let handle = try await client.open(sourcePath, flags: [.read])
            return (handle, meta.size)
        }
    }

    private static func openLocalTempExclusive(
        destDir: String,
        finalPath: String,
        tracker: TransferTracker?
    ) throws -> (Int32, String) {
        try Task.checkCancellation()
        if tracker?.approval(for: finalPath) == nil && FileManager.default.fileExists(atPath: finalPath) {
            throw nonRetryable(tracker, uiText("An item with that name already exists."))
        }
        for attempt in 0..<maxTempAttempts {
            try Task.checkCancellation()
            let tempPath = (destDir as NSString).appendingPathComponent(makeTempName())
            let fd = Darwin.open(tempPath, O_CREAT | O_EXCL | O_WRONLY, 0o644)
            if fd >= 0 {
                return (fd, tempPath)
            }
            if errno == EEXIST && attempt + 1 < maxTempAttempts {
                continue
            }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        throw SftpTransferError.io("Could not create a temporary file at the destination.")
    }

    private static func openRemoteTempExclusive(
        destination: SftpSite,
        destDir: String,
        finalPath: String,
        tracker: TransferTracker?
    ) async throws -> (SftpHandle, String) {
        try await destination.use { client in
            try Task.checkCancellation()
            if tracker?.approval(for: finalPath) == nil, try await client.exists(finalPath) {
                throw nonRetryable(tracker, uiText("An item with that name already exists."))
            }
            for attempt in 0..<maxTempAttempts {
                try Task.checkCancellation()
                let tempPath = try SftpPath.join(destDir, makeTempName())
                do {
                    let handle = try await client.open(tempPath, flags: [.write, .creat, .excl])
                    if tracker?.approval(for: finalPath) != nil {
                        do {
                            try await matchFilePermissions(client: client, original: finalPath, copy: tempPath)
                        } catch {
                            try? await client.close(handle)
                            try? await client.remove(tempPath)
                            throw error
                        }
                    }
                    return (handle, tempPath)
                } catch {
                    if attempt + 1 < maxTempAttempts, (try? await client.exists(tempPath)) == true {
                        continue
                    }
                    throw error
                }
            }
            throw SftpTransferError.io("Could not create a temporary file on the server.")
        }
    }

    private static func finalizeRemoteTemp(
        destination: SftpSite,
        tempPath: String,
        finalPath: String,
        tracker: TransferTracker?
    ) async throws {
        try await destination.use { client in
            try Task.checkCancellation()
            if let update = tracker?.approval(for: finalPath), let backupName = update.backupName {
                let current = try await remoteVersionStamp(client: client, siteRoot: destination.root, path: finalPath)
                guard current == update.existing else {
                    throw nonRetryable(tracker, uiText("The file changed. Check both files again."))
                }
                let parent = SftpPath.parent(finalPath)
                let backupPath = try SftpPath.join(parent, backupName)
                let stagedBackup = try SftpPath.join(parent, makeTempName())
                var ownedStagedBackup = false
                var readHandle: SftpHandle? = nil
                var writeHandle: SftpHandle? = nil

                do {
                    let rHandle = try await client.open(finalPath, flags: [.read])
                    readHandle = rHandle
                    let wHandle = try await client.open(stagedBackup, flags: [.write, .creat, .excl])
                    writeHandle = wHandle
                    ownedStagedBackup = true
                    try await matchFilePermissions(client: client, original: finalPath, copy: stagedBackup)

                    let totalToCopy = UInt64(max(0, update.existing?.size ?? 0))
                    var offset: UInt64 = 0
                    let step = UInt32(min(chunkSize, client.maxReadLength, client.maxWriteLength))
                    while offset < totalToCopy {
                        try Task.checkCancellation()
                        let toRead = UInt32(min(UInt64(step), totalToCopy - offset))
                        guard let chunk = try await client.read(handle: rHandle, offset: offset, length: toRead), !chunk.isEmpty else {
                            break
                        }
                        try await client.write(handle: wHandle, offset: offset, data: chunk)
                        offset += UInt64(chunk.count)
                    }
                    try await client.close(wHandle)
                    writeHandle = nil
                    try await client.close(rHandle)
                    readHandle = nil

                    try Task.checkCancellation()
                    let stagedSize = try await client.lstat(stagedBackup).signedSize
                    let recheck1 = try await remoteVersionStamp(client: client, siteRoot: destination.root, path: finalPath)
                    guard stagedSize == update.existing?.size && recheck1 == update.existing else {
                        throw nonRetryable(tracker, uiText("The file changed. Check both files again."))
                    }

                    // Publish backup exclusively via no-replace SFTP v3 rename.
                    try await client.rename(from: stagedBackup, to: backupPath, posix: false)
                    ownedStagedBackup = false
                    tracker?.backupPath = backupPath

                    try Task.checkCancellation()
                    let recheck2 = try await remoteVersionStamp(client: client, siteRoot: destination.root, path: finalPath)
                    guard recheck2 == update.existing else {
                        throw nonRetryable(tracker, uiText("The file changed. Check both files again."))
                    }

                    // Atomic replacement via `posix-rename@openssh.com` ONLY — NEVER delete+rename fallback!
                    do {
                        try await client.rename(from: tempPath, to: finalPath, posix: true)
                    } catch let err as SftpProtocolError where err.isOpUnsupported {
                        tracker?.unsupportedReplacement = update
                        throw SftpTransferError.unsupportedReplacement(
                            backupPath: backupPath,
                            alternative: update.alternativeName
                        )
                    }
                } catch {
                    if let h = writeHandle { try? await client.close(h) }
                    if let h = readHandle { try? await client.close(h) }
                    if ownedStagedBackup && client.isConnected {
                        try? await client.remove(stagedBackup)
                    }
                    throw error
                }
                return
            }

            if try await client.exists(finalPath) {
                throw nonRetryable(tracker, uiText("An item with that name already exists."))
            }
            do {
                try await client.rename(from: tempPath, to: finalPath, posix: false)
            } catch {
                if (try? await client.exists(finalPath)) == true {
                    throw nonRetryable(tracker, uiText("An item with that name already exists."))
                }
                throw error
            }
        }
    }

    static func cleanupRemoteHandle(site: SftpSite, handle: SftpHandle?) async {
        guard let handle, site.isConnected else { return }
        await site.useUninterruptible(timeoutSeconds: 5) { client in
            try await client.close(handle)
        }
    }

    static func cleanupRemoteTempFile(site: SftpSite, tempPath: String?) async {
        guard let tempPath, site.isConnected else { return }
        await site.useUninterruptible(timeoutSeconds: 5) { client in
            try await client.remove(tempPath)
        }
    }

    // MARK: - Path Validation & Stamps

    private static func validateLocalDestination(directory: String, tracker: TransferTracker?) throws -> String {
        let full = try validateLocalAbsolutePath(directory, allowRoot: true, tracker: tracker)
        var st = stat()
        guard Darwin.lstat(full, &st) == 0 else {
            tracker?.nonRetryableFailure = true
            throw SftpTransferError.nonRetryable("Destination folder does not exist.")
        }
        let type = st.st_mode & S_IFMT
        if type == S_IFLNK {
            throw nonRetryable(tracker, "Symbolic links are not supported.")
        }
        guard type == S_IFDIR else {
            throw nonRetryable(tracker, "Destination path is not a folder.")
        }
        return full
    }

    private static func validateRemoteDestination(
        destination: SftpSite,
        directory: String,
        tracker: TransferTracker?
    ) async throws -> (validated: String, canonical: String) {
        let validated = try validateRemoteAbsolutePath(directory, allowRoot: true, tracker: tracker)
        if SftpPath.inTrash(validated) {
            throw nonRetryable(tracker, "Cannot copy into the server trash.")
        }
        let meta = try await inspectRemotePath(site: destination, path: validated, tracker: tracker)
        guard meta.isDirectory else {
            throw nonRetryable(tracker, "Destination path is not a folder.")
        }
        return (validated, meta.canonicalPath)
    }

    private static func inspectRemotePath(
        site: SftpSite,
        path: String,
        tracker: TransferTracker?
    ) async throws -> SftpRemoteMeta {
        do {
            return try await site.use { client in
                try await SftpFileOps.inspectRemotePathCore(client: client, siteRoot: site.root, path: path)
            }
        } catch let fileErr as SftpFileError where fileErr.issue == .unsafe {
            throw nonRetryable(tracker, "Symbolic links are not supported.")
        } catch let proto as SftpProtocolError where proto.isNotFound {
            tracker?.nonRetryableFailure = true
            throw proto
        }
    }

    private static func validateLocalAbsolutePath(
        _ rawPath: String,
        allowRoot: Bool,
        tracker: TransferTracker?
    ) throws -> String {
        guard !rawPath.isEmpty,
              rawPath.hasPrefix("/"),
              !rawPath.contains("\0"),
              !rawPath.unicodeScalars.contains(where: SftpPath.isControlScalar) else {
            throw nonRetryable(tracker, "Invalid local path.")
        }

        if rawPath == "/" {
            guard allowRoot else { throw nonRetryable(tracker, "The root folder cannot be copied.") }
            return "/"
        }

        let trimmed = rawPath.hasSuffix("/") ? String(rawPath.dropLast()) : rawPath
        guard !trimmed.isEmpty else {
            guard allowRoot else { throw nonRetryable(tracker, "The root folder cannot be copied.") }
            return "/"
        }

        let segments = trimmed.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
        for seg in segments {
            let s = String(seg)
            if s.isEmpty || s == "." || s == ".." {
                throw nonRetryable(tracker, "Path traversal is not allowed.")
            }
        }

        // Check every parent component for symlinks EXCEPT macOS system firmlinks/symlinks (`/var` -> `/private/var`, `/tmp` -> `/private/tmp`).
        let systemPrefixes: Set<String> = ["/tmp", "/var", "/etc"]
        var current = ""
        for seg in segments.dropLast() {
            current += "/" + seg
            if systemPrefixes.contains(current) { continue }
            var st = stat()
            if Darwin.lstat(current, &st) == 0 && (st.st_mode & S_IFMT) == S_IFLNK {
                throw nonRetryable(tracker, "Symbolic links are not supported.")
            }
        }

        return trimmed
    }

    private static func validateRemoteAbsolutePath(
        _ rawPath: String,
        allowRoot: Bool,
        tracker: TransferTracker?
    ) throws -> String {
        guard !rawPath.isEmpty,
              rawPath.hasPrefix("/"),
              !rawPath.unicodeScalars.contains(where: SftpPath.isControlScalar) else {
            throw nonRetryable(tracker, "Expected an absolute server path.")
        }
        if rawPath == "/" {
            guard allowRoot else { throw nonRetryable(tracker, "The root folder cannot be copied.") }
            return "/"
        }
        let trimmed = rawPath.hasSuffix("/") ? String(rawPath.dropLast()) : rawPath
        guard !trimmed.isEmpty else {
            guard allowRoot else { throw nonRetryable(tracker, "The root folder cannot be copied.") }
            return "/"
        }
        let segments = trimmed.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
        for seg in segments {
            let s = String(seg)
            if s.isEmpty || s == "." || s == ".." || !SftpPath.isValidName(s) {
                throw nonRetryable(tracker, "Path traversal or invalid server path is not allowed.")
            }
        }
        return "/" + segments.joined(separator: "/")
    }

    private static func validateRemoteChildName(_ name: String, tracker: TransferTracker?) throws {
        guard SftpPath.isValidName(name), name != SftpFileOps.trashName else {
            throw nonRetryable(tracker, "Invalid server file name.")
        }
    }

    private static func validateLocalChildName(_ name: String, tracker: TransferTracker?) throws {
        guard SftpPath.isValidName(name), !name.contains("\0"), name != SftpFileOps.trashName else {
            throw nonRetryable(tracker, "Invalid local file name.")
        }
    }

    private static func targetPathExists(destination: SftpSite?, path: String) async throws -> Bool {
        if let destination {
            return try await destination.use { client in
                try await client.exists(path)
            }
        }
        var st = stat()
        return Darwin.lstat(path, &st) == 0
    }

    private static func targetVersionStamp(destination: SftpSite?, path: String) async throws -> SftpVersionStamp? {
        if let destination {
            return try await destination.use { client in
                try await remoteVersionStamp(client: client, siteRoot: destination.root, path: path)
            }
        }
        return localVersionStamp(at: path)
    }

    private static func remoteVersionStamp(
        client: SftpClient,
        siteRoot: String,
        path: String
    ) async throws -> SftpVersionStamp? {
        do {
            let meta = try await SftpFileOps.inspectRemotePathCore(client: client, siteRoot: siteRoot, path: path)
            guard meta.isRegularFile else { return nil }
            return SftpVersionStamp(size: meta.size, modifiedUTC: wholeSecond(meta.modifiedUTC))
        } catch let err as SftpProtocolError where err.isNotFound {
            return nil
        } catch is SftpFileError {
            return nil
        }
    }

    private static func localVersionStamp(at path: String) -> SftpVersionStamp? {
        var st = stat()
        guard Darwin.lstat(path, &st) == 0 else { return nil }
        guard (st.st_mode & S_IFMT) == S_IFREG else { return nil }
        guard Darwin.access(path, W_OK) == 0 else { return nil }
        return SftpVersionStamp(
            size: Int64(st.st_size),
            modifiedUTC: Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec))
        )
    }

    private static func copyLocalFileExclusive(from sourcePath: String, to backupPath: String) throws {
        let inFD = Darwin.open(sourcePath, O_RDONLY | O_NOFOLLOW)
        guard inFD >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { Darwin.close(inFD) }

        var st = stat()
        guard Darwin.fstat(inFD, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            throw SftpTransferError.nonRetryable("Expected a regular file.")
        }

        let outFD = Darwin.open(backupPath, O_CREAT | O_EXCL | O_WRONLY, st.st_mode & 0o777)
        guard outFD >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        var ok = false
        defer {
            Darwin.close(outFD)
            if !ok { _ = Darwin.unlink(backupPath) }
        }

        var buffer = [UInt8](repeating: 0, count: chunkSize)
        while true {
            let n = Darwin.read(inFD, &buffer, chunkSize)
            if n > 0 {
                guard SftpAskpassWire.writeAll(fd: outFD, data: Data(buffer[0..<n])) else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
            } else if n == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
        guard Darwin.fsync(outFD) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        ok = true
    }

    private static func sameServer(_ a: SftpSite, _ b: SftpSite) -> Bool {
        a === b || (a.profile.host.caseInsensitiveCompare(b.profile.host) == .orderedSame
            && a.profile.port == b.profile.port)
    }

    private static func sumBytes(_ items: [PlannedItem]) -> Int64 {
        items.reduce(0) { $0 + ($1.isDirectory ? 0 : $1.size) }
    }

    private static func recordItemCompleted(tracker: TransferTracker?, item: PlannedItem) {
        guard let tracker else { return }
        tracker.completedItems += 1
        if item.isDirectory && !item.isLastInTopLevel {
            tracker.currentTopLevelCreatedDirectory = true
        }
        if item.isLastInTopLevel {
            tracker.completedTopLevel = item.topLevelIndex + 1
            tracker.currentTopLevelCreatedDirectory = false
        }
    }

    private static func nonRetryable(_ tracker: TransferTracker?, _ message: String) -> SftpTransferError {
        tracker?.nonRetryableFailure = true
        return .nonRetryable(message)
    }

    private static func wholeSecond(_ date: Date) -> Date {
        Date(timeIntervalSince1970: floor(date.timeIntervalSince1970))
    }

    private final class ProgressThrottler: @unchecked Sendable {
        private let lock = NSLock()
        private var lastReportNs: UInt64 = 0
        private let callback: (@Sendable (SftpTransferProgress) -> Void)?

        init(callback: (@Sendable (SftpTransferProgress) -> Void)?) {
            self.callback = callback
        }

        func report(_ value: SftpTransferProgress, force: Bool) {
            guard let callback else { return }
            let now = DispatchTime.now().uptimeNanoseconds
            lock.lock()
            let shouldEmit = force || lastReportNs == 0 || (now - lastReportNs) >= progressIntervalNs
            if shouldEmit { lastReportNs = now }
            lock.unlock()
            if shouldEmit { callback(value) }
        }
    }
}

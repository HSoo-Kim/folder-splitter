import Foundation
import Darwin

// Exact 1:1 port of Windows `SftpProfileStore.cs`.
// Atomic JSON sidecar keyed to the active session path (`<session-stem>.sftp.json`).
// Only profile metadata and host-key pins are stored here; secrets are NEVER persisted.

enum SftpProfileStoreError: Error, LocalizedError, Equatable {
    case exceedsMaxSize
    case corruptJSON(String)
    case unsupportedFormat(String)
    case validationFailed(String)
    case duplicateAlias(String)

    var errorDescription: String? {
        switch self {
        case .exceedsMaxSize:
            return "SFTP profile file exceeds the maximum allowed size."
        case .corruptJSON(let msg):
            return "SFTP profile file is corrupt: \(msg)"
        case .unsupportedFormat(let msg):
            return msg
        case .validationFailed(let msg):
            return msg
        case .duplicateAlias(let alias):
            return "Duplicate SFTP profile alias '\(alias)'."
        }
    }
}

enum SftpProfileStore {
    static let currentVersion = SftpProfileDocument.currentVersion
    static let maxDocumentBytes = SftpProfileDocument.maxDocumentBytes

    private static let allowedTopLevelKeys: Set<String> = ["Version", "Profiles"]
    private static let allowedProfileKeys: Set<String> = [
        "Alias", "Host", "Port", "User", "StartPath", "KeyFile", "Fingerprint", "IndexEnabled", "SearchPaths"
    ]

    static func sidecarURL(for sessionURL: URL) -> URL {
        SftpProfileValidation.sidecarURL(for: sessionURL)
    }

    static func load(sessionURL: URL) throws -> [SftpProfile] {
        let url = sidecarURL(for: sessionURL)
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return [] }

        let attrs: [FileAttributeKey: Any]
        do {
            attrs = try fm.attributesOfItem(atPath: url.path)
        } catch let err as NSError where err.domain == NSCocoaErrorDomain
            && (err.code == NSFileReadNoSuchFileError || err.code == NSFileNoSuchFileError) {
            return []
        }

        if let size = (attrs[.size] as? NSNumber)?.intValue, size > maxDocumentBytes {
            throw SftpProfileStoreError.exceedsMaxSize
        }

        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch let err as NSError where err.domain == NSCocoaErrorDomain
            && (err.code == NSFileReadNoSuchFileError || err.code == NSFileNoSuchFileError) {
            return []
        }
        guard data.count <= maxDocumentBytes else {
            throw SftpProfileStoreError.exceedsMaxSize
        }

        return try parseStrictDocument(data)
    }

    static func parseStrictDocument(_ data: Data) throws -> [SftpProfile] {
        guard data.count <= maxDocumentBytes else {
            throw SftpProfileStoreError.exceedsMaxSize
        }
        let rawObject: Any
        do {
            rawObject = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            throw SftpProfileStoreError.corruptJSON(error.localizedDescription)
        }

        guard let root = rawObject as? [String: Any] else {
            throw SftpProfileStoreError.unsupportedFormat("SFTP profile file has an unsupported format or version.")
        }
        for key in root.keys where !allowedTopLevelKeys.contains(key) {
            throw SftpProfileStoreError.corruptJSON("Unexpected top-level property '\(key)'.")
        }

        guard let versionNum = root["Version"] as? NSNumber,
              CFGetTypeID(versionNum) != CFBooleanGetTypeID(),
              versionNum.doubleValue == Double(versionNum.intValue),
              versionNum.intValue == currentVersion,
              let rawProfiles = root["Profiles"] as? [Any] else {
            throw SftpProfileStoreError.unsupportedFormat("SFTP profile file has an unsupported format or version.")
        }

        var loaded: [SftpProfile] = []
        loaded.reserveCapacity(rawProfiles.count)
        var seenAliases = Set<String>()

        for entry in rawProfiles {
            guard let dict = entry as? [String: Any] else {
                throw SftpProfileStoreError.unsupportedFormat("SFTP profile list contains a null or invalid entry.")
            }
            for key in dict.keys where !allowedProfileKeys.contains(key) {
                throw SftpProfileStoreError.corruptJSON("Unexpected profile property '\(key)'.")
            }

            guard let alias = dict["Alias"] as? String,
                  let host = dict["Host"] as? String,
                  let portNum = dict["Port"] as? NSNumber,
                  CFGetTypeID(portNum) != CFBooleanGetTypeID(),
                  portNum.doubleValue == Double(portNum.intValue),
                  let user = dict["User"] as? String,
                  let startPath = dict["StartPath"] as? String,
                  let keyFile = dict["KeyFile"] as? String,
                  let fingerprint = dict["Fingerprint"] as? String else {
                throw SftpProfileStoreError.unsupportedFormat("SFTP profile entry is missing required fields.")
            }

            let indexEnabled: Bool
            if let rawIndex = dict["IndexEnabled"] {
                guard let num = rawIndex as? NSNumber, CFGetTypeID(num) == CFBooleanGetTypeID() else {
                    throw SftpProfileStoreError.corruptJSON("Invalid IndexEnabled value.")
                }
                indexEnabled = num.boolValue
            } else {
                indexEnabled = false
            }

            let searchPaths: String
            if let rawSearch = dict["SearchPaths"], !(rawSearch is NSNull) {
                guard let sp = rawSearch as? String else {
                    throw SftpProfileStoreError.corruptJSON("Invalid SearchPaths value.")
                }
                searchPaths = sp
            } else {
                searchPaths = ""
            }

            let profile = SftpProfile(
                alias: alias,
                host: host,
                port: portNum.intValue,
                user: user,
                startPath: startPath,
                keyFile: keyFile,
                fingerprint: fingerprint,
                indexEnabled: indexEnabled,
                searchPaths: searchPaths
            )
            if let validationError = SftpProfileValidation.validate(profile) {
                throw SftpProfileStoreError.validationFailed(
                    "Invalid SFTP profile '\(alias)': \(validationError.localizedDescription)"
                )
            }
            let lower = alias.lowercased()
            guard seenAliases.insert(lower).inserted else {
                throw SftpProfileStoreError.duplicateAlias(alias)
            }
            loaded.append(profile)
        }

        return loaded
    }

    static func save(sessionURL: URL, profiles: [SftpProfile]) throws {
        let targetURL = sidecarURL(for: sessionURL)

        var seenAliases = Set<String>()
        for profile in profiles {
            if let err = SftpProfileValidation.validate(profile) {
                throw SftpProfileStoreError.validationFailed(
                    "Invalid SFTP profile '\(profile.alias)': \(err.localizedDescription)"
                )
            }
            guard seenAliases.insert(profile.alias.lowercased()).inserted else {
                throw SftpProfileStoreError.duplicateAlias(profile.alias)
            }
        }

        let document = SftpProfileDocument(version: currentVersion, profiles: profiles)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        let encoded = try encoder.encode(document)
        guard encoded.count <= maxDocumentBytes else {
            throw SftpProfileStoreError.exceedsMaxSize
        }

        let directory = targetURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let tmpName = ".\(targetURL.lastPathComponent).\(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()).tmp"
        let tmpURL = directory.appendingPathComponent(tmpName)

        let fd = Darwin.open(tmpURL.path, O_CREAT | O_EXCL | O_WRONLY, 0o600)
        guard fd >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        var cleanupTmp = true
        defer {
            if cleanupTmp { _ = Darwin.unlink(tmpURL.path) }
        }

        let wrote = SftpAskpassWire.writeAll(fd: fd, data: encoded)
        let synced = wrote && (Darwin.fsync(fd) == 0)
        let closed = Darwin.close(fd) == 0
        guard wrote && synced && closed else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }

        guard Darwin.rename(tmpURL.path, targetURL.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        cleanupTmp = false
    }
}

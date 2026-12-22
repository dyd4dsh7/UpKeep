import AppKit
import Foundation

actor UpdateHistoryStore {
    static let shared = UpdateHistoryStore()

    private let root: URL
    private let historyURL: URL
    private let backupRoot: URL
    private let recoveryRoot: URL
    private var receiptRoot: URL { root.appendingPathComponent("TrashReceipts", isDirectory: true) }
    private let maximumBackupsPerApp: Int
    private let maximumBackupsTotal: Int
    private let maximumBackupBytes: Int64
    private var pendingBackupPaths = Set<String>()
    private var historyCache: (fingerprint: String, records: [UpdateRecord])?
    private var recoveryCache: [URL: (fingerprint: String, record: UpdateRecord?)] = [:]

    init(root: URL? = nil, maximumBackupsPerApp: Int = 3, maximumBackupsTotal: Int = 20,
         maximumBackupBytes: Int64 = 5 * 1_024 * 1_024 * 1_024) {
        let library = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        self.root = root ?? library.appendingPathComponent("Upkeep", isDirectory: true)
        self.maximumBackupsPerApp = max(0, maximumBackupsPerApp)
        self.maximumBackupsTotal = max(0, maximumBackupsTotal)
        self.maximumBackupBytes = max(0, maximumBackupBytes)
        backupRoot = self.root.appendingPathComponent("Backups", isDirectory: true)
        recoveryRoot = self.root.appendingPathComponent("RecoveryRecords", isDirectory: true)
        historyURL = self.root.appendingPathComponent("history.json")
    }

    func records() -> [UpdateRecord] {
        var seen = Set<UUID>()
        var merged = (loadRecords() ?? []).filter { seen.insert($0.id).inserted }
        for record in loadRecoveryRecords() where !pendingBackupPaths.contains(record.backupPath ?? "") {
            if seen.insert(record.id).inserted { merged.append(record) }
        }
        for record in trashReceipts() where seen.insert(record.id).inserted { merged.append(record) }
        merged.sort { $0.date > $1.date }
        return merged
    }

    /// Reads never delete backups. Run on startup and after committing a backup.
    func maintainStorage() async {
        // A missing history file cannot establish which existing copies expired.
        guard fileFingerprint(historyURL) != nil, let values = loadRecords(useCache: false) else { return }
        maintainBackups(referencedBy: values)
    }

    func recoveryStorage() async -> RecoveryStorage? {
        guard !Task.isCancelled, let urls = try? contents(of: backupRoot) else { return nil }
        let recovery = authoritativeRecoveryRecords()
        let history = loadRecords()
        let metadataUnavailable = recovery == nil || history == nil || (!urls.isEmpty && fileFingerprint(historyURL) == nil)
        let paths = Set(urls.lazy.map { $0.standardizedFileURL.path })
        var recoveryPaths = Set<String>()
        var byPath: [String: UpdateRecord] = [:]
        // Only retain records for bundles present in this snapshot. History can
        // contain years of expired paths, and is ordered newest first.
        for record in history ?? [] {
            if let path = record.backupPath, paths.contains(path), byPath[path] == nil {
                byPath[path] = record
            }
        }
        for record in recovery ?? [] {
            guard let path = record.backupPath, let url = managedBackupURL(for: path) else { continue }
            recoveryPaths.insert(url.path)
            byPath[url.path] = record
        }
        let entries = paths.map { path in
            let isRecovery = recoveryPaths.remove(path) != nil
            let pending = pendingBackupPaths.contains(path)
            let untracked = byPath[path] == nil && !isBackupName(URL(fileURLWithPath: path).lastPathComponent)
            return RecoveryStorage.Backup(path: path, bytes: nil,
                protected: metadataUnavailable || isRecovery || pending || untracked,
                record: byPath[path], pending: pending, isRecovery: isRecovery)
        }
        return await Self.measure(entries, directory: backupRoot, limit: maximumBackupBytes,
            metadataUnavailable: metadataUnavailable, missing: recoveryPaths.count)
    }

    /// Size reads can walk thousands of files. Keep them off the history actor
    /// and never reuse these display measurements for retention decisions.
    @concurrent
    private static func measure(_ entries: consuming [RecoveryStorage.Backup], directory: URL, limit: Int64,
                                metadataUnavailable: Bool, missing: Int) async -> RecoveryStorage? {
        var backups = consume entries
        for index in backups.indices {
            guard !Task.isCancelled else { return nil }
            let url = URL(fileURLWithPath: backups[index].path)
            backups[index].bytes = backupBytes(at: url)
            if backups[index].bytes == nil { backups[index].protected = true }
        }
        guard !Task.isCancelled else { return nil }
        return RecoveryStorage(directory: directory, byteLimit: limit, backups: backups,
            metadataUnavailable: metadataUnavailable, missingRecoveryCount: missing)
    }

    /// An absent directory is normal before the first update. An inaccessible
    /// directory or a redirected storage root must never look like an empty one.
    private func contents(of folder: URL) throws -> [URL] {
        let manager = FileManager.default
        do {
            let attributes = try manager.attributesOfItem(atPath: folder.path)
            guard attributes[.type] as? FileAttributeType == .typeDirectory else {
                throw CocoaError(.fileReadUnknown)
            }
            return try manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
                                                   options: folder == backupRoot ? [.skipsHiddenFiles] : [])
        } catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile {
            return []
        }
    }

    private static func backupBytes(at url: URL) -> Int64? {
        guard let root = try? url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey,
            .isSymbolicLinkKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey]),
            root.isSymbolicLink == false else { return nil }
        if root.isRegularFile == true {
            guard let bytes = root.totalFileAllocatedSize ?? root.fileAllocatedSize, bytes >= 0 else { return nil }
            return Int64(bytes)
        }
        guard root.isDirectory == true else { return nil }
        return try? directoryAllocatedSize(at: url)
    }

    func prepareAppBackup(app: InstalledApp, toVersion: String, kind: UpdateRecordKind) throws -> UpdateRecord {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let id = UUID()
        try FileManager.default.createDirectory(at: backupRoot, withIntermediateDirectories: true)
        let backupURL = backupRoot.appendingPathComponent("\(id.uuidString)-\(app.url.lastPathComponent)")
        do {
            try FileManager.default.copyItem(at: app.url, to: backupURL)
        } catch {
            try? FileManager.default.removeItem(at: backupURL)
            throw error
        }
        let record = UpdateRecord(
            id: id,
            date: Date(),
            name: app.name,
            fromVersion: app.installedVersion,
            toVersion: toVersion,
            kind: kind,
            originalAppPath: app.url.path,
            backupPath: backupURL.path,
            recoveryNote: nil, fromBuildVersion: app.buildVersion
        )
        // Persist recovery metadata before any installation. A failed history
        // write or app crash must not turn this backup into a cleanup orphan.
        do {
            try FileManager.default.createDirectory(at: recoveryRoot, withIntermediateDirectories: true)
            let recovery = UpdateRecord(
                id: record.id, date: record.date, name: record.name,
                fromVersion: record.fromVersion, toVersion: record.toVersion,
                kind: record.kind, originalAppPath: record.originalAppPath, backupPath: record.backupPath,
                recoveryNote: "Recovery backup from an interrupted update or history-save failure. Check the installed version before restoring.",
                fromBuildVersion: record.fromBuildVersion, toBuildVersion: record.toBuildVersion
            )
            try JSONEncoder().encode(recovery).write(to: recoveryURL(for: record), options: .atomic)
        } catch {
            try? FileManager.default.removeItem(at: backupURL)
            throw error
        }
        pendingBackupPaths.insert(backupURL.standardizedFileURL.path)
        return record
    }

    func add(_ record: UpdateRecord) throws {
        // The receipt is written before the first move, then replaced after
        // each outcome. Separate it from backup retention and legacy history.
        if record.usesTrashReceipt {
            let data = try JSONEncoder().encode(record)
            guard data.count <= CleanerFile.receiptLimit else { throw CleanerFile.Problem.large }
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try CleanerFile.withDirectory(root) { fd, info in
                guard info.st_uid == geteuid(),
                      mkdirat(fd, receiptRoot.lastPathComponent, 0o700) == 0 || errno == EEXIST
                else { throw CocoaError(.fileWriteNoPermission) }
            }
            try CleanerFile.withDirectory(receiptRoot) { _, info in
                guard info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else { throw CocoaError(.fileWriteNoPermission) }
                let url = receiptRoot.appendingPathComponent(record.id.uuidString + ".json")
                try data.write(to: url, options: .atomic)
            }
            return
        }
        defer {
            if let path = record.backupPath { pendingBackupPaths.remove(path) }
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        if let path = record.backupPath, managedBackupURL(for: path) != nil {
            // Preserve the observed result before committing normal history.
            // If history is unreadable or unwritable, recovery still describes
            // the actual installation rather than the originally requested one.
            try FileManager.default.createDirectory(at: recoveryRoot, withIntermediateDirectories: true)
            let recovery = UpdateRecord(id: record.id, date: record.date, name: record.name,
                fromVersion: record.fromVersion, toVersion: record.toVersion, kind: record.kind,
                originalAppPath: record.originalAppPath, backupPath: record.backupPath,
                recoveryNote: "Installed result recorded, but normal update history could not be committed. Check the installed version before restoring.",
                fromBuildVersion: record.fromBuildVersion, toBuildVersion: record.toBuildVersion)
            try JSONEncoder().encode(recovery).write(to: recoveryURL(for: record), options: .atomic)
        }
        guard var values = loadRecords(useCache: false) else { throw HistoryError.historyUnreadable }
        values.insert(record, at: 0)
        let data = try JSONEncoder().encode(values)
        try data.write(to: historyURL, options: .atomic)
        historyCache = fileFingerprint(historyURL).map { ($0, values) }
        try? FileManager.default.removeItem(at: recoveryURL(for: record))
        if let backupPath = record.backupPath,
           let backupURL = managedBackupURL(for: backupPath) {
            pendingBackupPaths.remove(backupURL.standardizedFileURL.path)
            // History-only writes (formulae, packages and macOS plans) do
            // not change the retained bundles. Avoid walking them per entry.
            maintainBackups(referencedBy: values)
        }
    }

    func discardBackup(for record: UpdateRecord) {
        guard let backupPath = record.backupPath,
              let backupURL = managedBackupURL(for: backupPath)
        else { return }
        pendingBackupPaths.remove(backupURL.standardizedFileURL.path)
        try? FileManager.default.removeItem(at: backupURL)
        try? FileManager.default.removeItem(at: recoveryURL(for: record))
    }

    func addMacOSPlan(update: MacOSUpdate) throws {
        try add(UpdateRecord(
            id: UUID(), date: Date(), name: update.title,
            fromVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            toVersion: update.version, kind: .macOS,
            originalAppPath: nil, backupPath: nil,
            recoveryNote: "macOS creates a pre-install local snapshot when Time Machine snapshots are enabled. Use macOS Recovery or Time Machine to restore; in-place OS downgrades are not supported."
        ))
    }

    func revert(_ record: UpdateRecord) throws {
        guard let originalPath = record.originalAppPath, let backupPath = record.backupPath else {
            throw HistoryError.noDirectRevert
        }
        let original = URL(fileURLWithPath: originalPath)
        let backup = URL(fileURLWithPath: backupPath)
        guard FileManager.default.fileExists(atPath: backup.path) else { throw HistoryError.backupMissing }
        let manager = FileManager.default
        let parent = original.deletingLastPathComponent()
        let staged = parent.appendingPathComponent(".Upkeep-Restore-\(UUID().uuidString).app")
        let displaced = parent.appendingPathComponent(".Upkeep-Previous-\(UUID().uuidString).app")
        defer { try? manager.removeItem(at: staged) }
        let originalIdentifier = Bundle(url: original)?.bundleIdentifier
        let hadInstalledApp = try AppRestoreTransaction.perform(
            backup: backup, installed: original, staged: staged, displaced: displaced,
            exists: { manager.fileExists(atPath: $0.path) },
            copy: { try manager.copyItem(at: $0, to: $1) },
            validate: { candidate in
                guard let bundle = Bundle(url: candidate),
                      let identifier = bundle.bundleIdentifier,
                      originalIdentifier == nil || identifier == originalIdentifier,
                      let version = (bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString")
                        ?? bundle.object(forInfoDictionaryKey: "CFBundleVersion")) as? String,
                      version == record.fromVersion
                else { throw AppRestoreTransaction.RestoreError.invalidBackup }
            },
            move: { try manager.moveItem(at: $0, to: $1) }
        )
        if hadInstalledApp {
            var resultingURL: NSURL?
            // Trash is housekeeping after success. If unavailable, retain the old
            // app at the displaced path rather than undoing a successful restore.
            try? manager.trashItem(at: displaced, resultingItemURL: &resultingURL)
        }
    }

    private func loadRecords(useCache: Bool = true) -> [UpdateRecord]? {
        let fingerprint = fileFingerprint(historyURL)
        if useCache, let fingerprint, let cache = historyCache, cache.fingerprint == fingerprint { return cache.records }
        do {
            let records = try JSONDecoder().decode([UpdateRecord].self, from: Data(contentsOf: historyURL))
            if let fingerprint { historyCache = (fingerprint, records) }
            return records
        } catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile {
            return []
        } catch {
            return nil
        }
    }

    private func recoveryURL(for record: UpdateRecord) -> URL {
        recoveryRoot.appendingPathComponent("\(record.id.uuidString).json")
    }

    private func trashReceipts() -> [UpdateRecord] {
        guard let names = try? CleanerFile.withDirectory(receiptRoot, listing: true, { fd, info in
            guard info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else { throw CocoaError(.fileReadNoPermission) }
            return try CleanerFile.names(in: fd)
        }) else { return [] }
        return names.compactMap { name in
            let url = receiptRoot.appendingPathComponent(name, isDirectory: false)
            guard url.pathExtension == "json", let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent),
                  let data = try? CleanerFile.readReceipt(url),
                  let record = try? JSONDecoder().decode(UpdateRecord.self, from: data),
                  record.id == id, record.usesTrashReceipt, record.backupPath == nil,
                  record.isCleanup || (record.isUninstall && record.kind == .app)
            else { return nil }
            return record
        }
    }

    private func loadRecoveryRecords() -> [UpdateRecord] {
        guard let urls = try? FileManager.default.contentsOfDirectory(at: recoveryRoot, includingPropertiesForKeys: nil) else { return [] }
        let existing = Set(urls)
        recoveryCache = recoveryCache.filter { existing.contains($0.key) }
        return urls.compactMap { url in
            let fingerprint = fileFingerprint(url)
            let value: UpdateRecord?
            if let fingerprint, let cached = recoveryCache[url], cached.fingerprint == fingerprint {
                value = cached.record
            } else {
                value = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(UpdateRecord.self, from: $0) }
                if let fingerprint { recoveryCache[url] = (fingerprint, value) }
            }
            guard let record = value,
                  let path = record.backupPath,
                  let backup = managedBackupURL(for: path),
                  FileManager.default.fileExists(atPath: backup.path) else { return nil }
            return record
        }
    }

    private func fileFingerprint(_ url: URL) -> String? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let modified = attributes[.modificationDate] as? Date,
              let size = attributes[.size] as? NSNumber,
              let inode = attributes[.systemFileNumber] as? NSNumber else { return nil }
        return "\(modified.timeIntervalSince1970)|\(size)|\(inode)"
    }

    private func maintainBackups(referencedBy records: [UpdateRecord]) {
        guard let recovery = authoritativeRecoveryRecords() else { return }
        guard let storedBackups = try? contents(of: backupRoot), !storedBackups.isEmpty else { return }
        // Recovery metadata may outlive its bundle. Only a successful directory
        // listing can establish absence. Never treat a failed size read as zero.
        let storedPaths = Set(storedBackups.map { $0.standardizedFileURL.path })
        // Cache only for this synchronous maintenance pass, including unavailable
        // readings. Later passes must measure again rather than reuse stale sizes.
        var measuredSizes: [String: Int64?] = [:]
        func measuredBytes(_ url: URL) -> Int64? {
            let path = url.standardizedFileURL.path
            if let cached = measuredSizes[path] { return cached }
            let bytes = Self.backupBytes(at: url)
            measuredSizes.updateValue(bytes, forKey: path)
            return bytes
        }
        var keptPaths = pendingBackupPaths
        for record in recovery {
            guard let path = record.backupPath, let url = managedBackupURL(for: path),
                  url.deletingLastPathComponent().path == backupRoot.standardizedFileURL.path else { return }
            if storedPaths.contains(url.path) { keptPaths.insert(url.path) }
        }
        var keptPerApp: [String: Int] = [:]
        var keptTotal = 0
        var protectedSizes: [Int64] = []
        for path in keptPaths {
            guard let bytes = measuredBytes(URL(fileURLWithPath: path)) else { return }
            protectedSizes.append(bytes)
        }
        var keptBytes = RecoveryStorage.boundedSum(protectedSizes)

        // Only existing restore points compete for space. A newer entry
        // without a backup must not displace the most recent usable copy.
        let candidates = records.compactMap { record -> (date: Date, original: String, backup: URL)? in
            guard let original = record.originalAppPath, let path = record.backupPath,
                  let url = managedBackupURL(for: path), storedPaths.contains(url.path) else { return nil }
            return (record.date, original, url)
        }.sorted { $0.date > $1.date }
        let recordedPaths = Set(candidates.lazy.map { $0.backup.path })
        for (_, originalPath, backupURL) in candidates {
            guard !Task.isCancelled else { return }
            guard keptTotal < maximumBackupsTotal else { break }
            guard keptPerApp[originalPath, default: 0] < maximumBackupsPerApp else { continue }
            let path = backupURL.path
            // Unknown sizes are retained rather than deleted based on an estimate.
            // Interrupted-update recovery records are always protected, even over budget.
            if !keptPaths.contains(path), let bytes = measuredBytes(backupURL) {
                // The newest backup is what History offers to undo first. Keep it
                // when it fits the budget on its own, even if protected recovery
                // backups already use that budget.
                let fitsRemaining = bytes <= maximumBackupBytes - min(keptBytes, maximumBackupBytes)
                guard fitsRemaining || (keptTotal == 0 && bytes <= maximumBackupBytes) else { continue }
                keptBytes = RecoveryStorage.boundedSum([keptBytes, bytes])
            }
            keptPaths.insert(path)
            keptPerApp[originalPath, default: 0] += 1
            keptTotal += 1
        }

        for backup in storedBackups where !keptPaths.contains(backup.standardizedFileURL.path) {
            // Ignore unrelated items someone placed in this folder.
            guard recordedPaths.contains(backup.standardizedFileURL.path) || isBackupName(backup.lastPathComponent) else { continue }
            // Count limits must not override protection for an unreadable size.
            guard !Task.isCancelled else { return }
            guard measuredBytes(backup) != nil, !Task.isCancelled else { continue }
            try? FileManager.default.removeItem(at: backup)
        }
    }

    /// Unrecorded copies from an interrupted backup still carry Upkeep's UUID prefix.
    private func isBackupName(_ name: String) -> Bool {
        guard name.lowercased().hasSuffix(".app"), name.dropFirst(36).first == "-" else { return false }
        return UUID(uuidString: String(name.prefix(36))) != nil
    }

    /// Pruning must not rely on cached or partially decoded recovery metadata.
    private func authoritativeRecoveryRecords() -> [UpdateRecord]? {
        guard let urls = try? contents(of: recoveryRoot) else { return nil }
        var records: [UpdateRecord] = []
        for url in urls {
            guard let data = try? Data(contentsOf: url),
                  let record = try? JSONDecoder().decode(UpdateRecord.self, from: data),
                  let path = record.backupPath, let backup = managedBackupURL(for: path),
                  backup.deletingLastPathComponent().path == backupRoot.standardizedFileURL.path else { return nil }
            records.append(record)
        }
        return records
    }

    private func managedBackupURL(for path: String) -> URL? {
        let candidate = URL(fileURLWithPath: path).standardizedFileURL
        let managedRoot = backupRoot.standardizedFileURL.path + "/"
        return candidate.path.hasPrefix(managedRoot) ? candidate : nil
    }

    enum HistoryError: LocalizedError {
        case noDirectRevert, backupMissing, historyUnreadable
        var errorDescription: String? {
            switch self {
            case .noDirectRevert: "This update requires macOS Recovery or manual package recovery."
            case .backupMissing: "The backup for this update is no longer available."
            case .historyUnreadable: "The existing update history could not be read, so it was not overwritten."
            }
        }
    }
}

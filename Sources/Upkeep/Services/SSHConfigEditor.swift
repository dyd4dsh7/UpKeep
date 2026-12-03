import Foundation

/// Adds the post-quantum key exchange line to the top of ~/.ssh/config,
/// after saving a backup. The person confirms first, and can undo it.
struct SSHConfigEditor: Sendable {
    let configURL: URL

    static let user = SSHConfigEditor(
        configURL: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh/config")
    )

    static let marker = "# Added by Upkeep: offer post-quantum key exchange (ML-KEM) first."

    struct Change: Equatable, Sendable {
        /// The file that was written. For a symlinked config, its target.
        let file: URL
        /// nil when the file did not exist before.
        let backup: URL?
    }

    enum Failure: LocalizedError {
        case alreadyApplied, unreadable(String)
        var errorDescription: String? {
            switch self {
            case .alreadyApplied: "~/.ssh/config already starts with the post-quantum setting."
            case let .unreadable(detail): "Upkeep couldn’t read ~/.ssh/config: \(detail)"
            }
        }
    }

    static func updatedContents(_ existing: String) -> String {
        let block = "\(marker)\n\(PostQuantumRules.sshConfigFix)\n"
        return existing.isEmpty ? block : block + "\n" + existing
    }

    static func isApplied(_ contents: String) -> Bool {
        // ssh uses the first KexAlgorithms it reads, so the line only works
        // above every other setting.
        for line in contents.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            return trimmed == PostQuantumRules.sshConfigFix
        }
        return false
    }

    func apply(now: Date = Date()) throws -> Change {
        let fileManager = FileManager.default
        let file = configURL.resolvingSymlinksInPath()
        let directory = file.deletingLastPathComponent()
        if !fileManager.fileExists(atPath: directory.path) {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
        }
        var existing = ""
        var backup: URL?
        var permissions = 0o600
        if fileManager.fileExists(atPath: file.path) {
            do { existing = try String(contentsOf: file, encoding: .utf8) }
            catch { throw Failure.unreadable(error.localizedDescription) }
            if Self.isApplied(existing) { throw Failure.alreadyApplied }
            if let mode = (try? fileManager.attributesOfItem(atPath: file.path))?[.posixPermissions] as? NSNumber {
                permissions = mode.intValue
            }
            let stamp = Self.stamp(now)
            let copy = directory.appendingPathComponent("\(file.lastPathComponent).upkeep-backup-\(stamp)")
            try fileManager.copyItem(at: file, to: copy)
            backup = copy
        }
        try Self.updatedContents(existing).write(to: file, atomically: true, encoding: .utf8)
        try fileManager.setAttributes([.posixPermissions: permissions], ofItemAtPath: file.path)
        return Change(file: file, backup: backup)
    }

    /// Restores the backup, or removes a config Upkeep created.
    func undo(_ change: Change) throws {
        let fileManager = FileManager.default
        if let backup = change.backup {
            let contents = try Data(contentsOf: backup)
            let permissions = (try? fileManager.attributesOfItem(atPath: backup.path))?[.posixPermissions] as? NSNumber
            try contents.write(to: change.file, options: .atomic)
            try fileManager.setAttributes([.posixPermissions: permissions?.intValue ?? 0o600], ofItemAtPath: change.file.path)
            try fileManager.removeItem(at: backup)
        } else {
            let contents = try String(contentsOf: change.file, encoding: .utf8)
            if contents == Self.updatedContents("") { try fileManager.removeItem(at: change.file) }
        }
    }

    private static func stamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: date)
    }
}

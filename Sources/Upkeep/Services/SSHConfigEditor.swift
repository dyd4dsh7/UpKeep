import Foundation

/// Adds a `Host *` block that offers post-quantum key exchange first to the
/// end of ~/.ssh/config, after saving a backup. The person confirms first,
/// and can undo it.
///
/// ssh keeps the first value it reads for each setting. At the end of the
/// file, every earlier Host block keeps its own KexAlgorithms, and the block
/// still comes before the system file (/etc/ssh/crypto.conf on macOS).
struct SSHConfigEditor: Sendable {
    let configURL: URL

    static var user: SSHConfigEditor {
        #if DEBUG
        // Fixture builds must never change the real config.
        if UIFixture.enabled {
            return SSHConfigEditor(configURL: FileManager.default.temporaryDirectory
                .appendingPathComponent("upkeep-ui-fixture-ssh/config"))
        }
        #endif
        return SSHConfigEditor(configURL: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh/config"))
    }

    static let marker = "# Added by Upkeep: offer post-quantum key exchange (ML-KEM) first."

    /// The lines Upkeep adds, without a trailing newline.
    static var block: String { "\(marker)\n\(PostQuantumRules.sshConfigBlock)" }

    /// Upkeep 0.26.0 and 0.26.1 put the bare line at the top of the file, where
    /// it overrode every Host block's own KexAlgorithms.
    static var legacyBlock: String { "\(marker)\n\(PostQuantumRules.sshConfigFix)\n" }

    struct Change: Equatable, Sendable {
        /// The file that was written. For a symlinked config, its target.
        let file: URL
        /// nil when the file did not exist before.
        let backup: URL?
        /// Apply moved the line Upkeep 0.26.0 or 0.26.1 put at the top of the
        /// file; Undo puts it back so the file is as it was.
        var restoresLegacyFix = false
    }

    enum UndoResult: Equatable, Sendable {
        /// Upkeep's lines were removed; anything else in the file was kept.
        case removed
        /// Upkeep created the file and it held only Upkeep's lines, so it was deleted.
        case deletedFile
        /// Upkeep's lines were no longer in the file, so nothing changed.
        case notFound
    }

    enum Failure: LocalizedError {
        case alreadyApplied, unreadable(String)
        var errorDescription: String? {
            switch self {
            case .alreadyApplied: "~/.ssh/config already has the post-quantum setting."
            case let .unreadable(detail): "Upkeep couldn’t read ~/.ssh/config: \(detail)"
            }
        }
    }

    static func hasLegacyFix(_ contents: String) -> Bool { contents.hasPrefix(legacyBlock) }

    static func updatedContents(_ existing: String) -> String {
        var rest = existing
        if hasLegacyFix(rest) {
            rest.removeFirst(legacyBlock.count)
            if rest.hasPrefix("\n") { rest.removeFirst() }
        }
        guard !rest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return block + "\n" }
        if !rest.hasSuffix("\n") { rest += "\n" }
        return rest + "\n" + block + "\n"
    }

    static func isApplied(_ contents: String) -> Bool { contents.contains(block) }

    /// Whether ~/.ssh/config is a link, as into a dotfiles repository. Every
    /// machine that shares the file then gets the setting.
    var isSymlink: Bool {
        (try? FileManager.default.attributesOfItem(atPath: configURL.path))?[.type] as? FileAttributeType == .typeSymbolicLink
    }

    /// ~/.ssh/config with its Include files, for listing Host blocks.
    var contentsWithIncludes: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let read: (String) -> String? = { try? String(contentsOfFile: $0, encoding: .utf8) }
        return PostQuantumRules.expandingIncludes(read(configURL.path) ?? "", sshDirectory: configURL.deletingLastPathComponent().path,
                                                  home: home, glob: Self.globPaths, read: read)
    }

    /// Paths matching a shell pattern, as ssh's Include matches them.
    static func globPaths(_ pattern: String) -> [String] {
        var result = glob_t()
        defer { globfree(&result) }
        guard glob(pattern, 0, nil, &result) == 0 else { return [] }
        return (0..<Int(result.gl_matchc)).compactMap { result.gl_pathv[$0].map { String(cString: $0) } }.sorted()
    }

    /// `contents` without Upkeep's block, or nil when the block isn't there.
    static func removingBlock(from contents: String) -> String? {
        guard let range = contents.range(of: block) else { return nil }
        var before = String(contents[..<range.lowerBound])
        let after = String(contents[range.upperBound...])
        // Settings added below the block since Apply belong to its Host *.
        // Keep that line, so they don't fall under the Host block above.
        let following = after.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .prefix { !$0.lowercased().hasPrefix("host ") && !$0.lowercased().hasPrefix("match ") }
        if following.contains(where: { !$0.isEmpty && !$0.hasPrefix("#") }) {
            return before + "Host *" + after
        }
        var rest = after
        if rest.hasPrefix("\n") { rest.removeFirst() }
        // Drop the blank line Upkeep added before its block.
        if before.hasSuffix("\n\n") { before.removeLast() }
        return before + rest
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
        var movedLegacyFix = false
        var permissions = 0o600
        if fileManager.fileExists(atPath: file.path) {
            do { existing = try String(contentsOf: file, encoding: .utf8) }
            catch { throw Failure.unreadable(error.localizedDescription) }
            if Self.isApplied(existing) { throw Failure.alreadyApplied }
            movedLegacyFix = Self.hasLegacyFix(existing)
            if let mode = (try? fileManager.attributesOfItem(atPath: file.path))?[.posixPermissions] as? NSNumber {
                permissions = mode.intValue
            }
            let stamp = Self.stamp(now)
            // Next to ~/.ssh/config, not in the folder a link points to.
            let copy = configURL.deletingLastPathComponent()
                .appendingPathComponent("\(configURL.lastPathComponent).upkeep-backup-\(stamp)")
            try fileManager.copyItem(at: file, to: copy)
            backup = copy
        }
        try Self.updatedContents(existing).write(to: file, atomically: true, encoding: .utf8)
        try fileManager.setAttributes([.posixPermissions: permissions], ofItemAtPath: file.path)
        return Change(file: file, backup: backup, restoresLegacyFix: movedLegacyFix)
    }

    /// Removes only Upkeep's lines, so edits made since Apply are kept.
    func undo(_ change: Change) throws -> UndoResult {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: change.file.path) else { return .notFound }
        let contents: String
        do { contents = try String(contentsOf: change.file, encoding: .utf8) }
        catch { throw Failure.unreadable(error.localizedDescription) }
        guard var remaining = Self.removingBlock(from: contents) else { return .notFound }
        if change.restoresLegacyFix, !Self.hasLegacyFix(remaining) {
            remaining = Self.legacyBlock + (remaining.isEmpty ? "" : "\n" + remaining)
        }
        if change.backup == nil, remaining.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            try fileManager.removeItem(at: change.file)
            return .deletedFile
        }
        let permissions = (try? fileManager.attributesOfItem(atPath: change.file.path))?[.posixPermissions] as? NSNumber
        try remaining.write(to: change.file, atomically: true, encoding: .utf8)
        try fileManager.setAttributes([.posixPermissions: permissions?.intValue ?? 0o600], ofItemAtPath: change.file.path)
        if let backup = change.backup { try? fileManager.removeItem(at: backup) }
        return .removed
    }

    private static func stamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: date)
    }
}

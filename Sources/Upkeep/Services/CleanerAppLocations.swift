import Foundation

extension AppDataLocator.Kind {
    /// Direct children of the user's Caches and Logs directories. Do not
    /// infer an owner from a prefix, substring, app name or vendor name.
    private var additionalSuffix: String? {
        switch self {
        case .cache: ".noindex"
        case .log: ".log"
        default: nil
        }
    }

    func standardNames(for identifier: String) -> Set<String> {
        guard !protected, AppDataLocator.validIdentifier(identifier, allowUnderscore: !sensitive) else { return [] }
        var names: Set<String> = [identifier + suffix]
        if let additionalSuffix { names.insert(identifier + additionalSuffix) }
        return names
    }

    func standardName(for name: String, identifier: String) -> String? {
        guard !sensitive, name.utf8.allSatisfy({ $0 < 128 }) else { return nil }
        if name.lowercased() == identifier.lowercased() { return identifier }
        if let additionalSuffix, name.lowercased() == identifier.lowercased() + additionalSuffix {
            return identifier + additionalSuffix
        }
        return nil
    }

    /// The entire filename may itself be a second app's bundle ID.
    func baseIdentifier(for name: String) -> String? {
        guard let additionalSuffix, name.lowercased().hasSuffix(additionalSuffix) else { return nil }
        let base = String(name.dropLast(additionalSuffix.count))
        return AppDataLocator.validIdentifier(base, allowUnderscore: true) ? base : nil
    }

    func validateStandardFile(_ file: CleanerFile, url: URL, identifier: String) throws {
        guard let expected = standardName(for: url.lastPathComponent, identifier: identifier) else { return }
        if expected != url.lastPathComponent {
            let canonical = url.deletingLastPathComponent().appendingPathComponent(expected, isDirectory: false)
            guard try CleanerFile.identity(at: canonical) == file.identity else { throw CleanerFile.Problem.changed }
        }
        if expected != identifier {
            guard file.isDirectory == (self == .cache) else { throw CleanerFile.Problem.unexpected }
        }
    }
}

extension CleanerScan {
    /// Both the normal scan and an uninstall review show name-only matches
    /// for Finder inspection. They cannot authorize a move or an unlock.
    static func displayNames(_ app: InstalledApp) -> Set<String> {
        let names = [app.name, app.url.deletingPathExtension().lastPathComponent]
        return Set(names.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter {
            $0.count >= 3 && $0.utf8.count <= 240 && !$0.hasPrefix(".") && CleanerFile.isComponent($0)
                && !$0.contains(where: \.isNewline) && $0.lowercased() != "upkeep"
        })
    }

    func conflictingOwner(_ url: URL, kind: Kind, identifier: String) -> Bool {
        guard !kind.sensitive || kind == .support else { return false }
        // Check the owning folder, not a nested store like GPUCache. A new
        // app can claim a profile by name or ID after the original uninstall.
        let path = url.pathComponents.dropFirst(library.pathComponents.count + 1)
        guard let root = path.first else { return true }
        let key = root.lowercased()
        let owner = identifier.lowercased()
        if namedApps[key]?.contains(where: { $0.bundleIdentifier?.lowercased() != owner }) == true {
            return true
        }
        if key != owner, installed[key] != nil { return true }
        if path.count == 1, let base = kind.baseIdentifier(for: root), key == owner {
            return installed[base.lowercased()] != nil || Self.otherCopy(of: base, except: nil) || isActive(base, path: nil)
        }
        guard key != owner, AppDataLocator.validIdentifier(root, allowUnderscore: true) else { return false }
        return Self.otherCopy(of: root, except: nil) || isActive(root, path: nil)
    }

    func nameOnlyItem(_ url: URL, kind: Kind, owner: Owner) -> Item {
        Item(url: url, kind: kind, owner: owner, file: nil,
             protection: "Only the name matches. Other apps may share this location. Check it in Finder.", lock: .owner)
    }

    /// A name-only match does not justify a recursive walk. Read at most
    /// the first entry. A failed or incomplete listing stays protected.
    static func emptyNameMatch(_ url: URL) throws -> Bool {
        do {
            return try CleanerFile.withDirectory(url, listing: true) { fd, info in
                guard info.st_uid == geteuid() else { return false }
                let listing = try CleanerFile.boundedNames(in: fd, limit: 1)
                return listing.names.isEmpty && !listing.truncated && listing.failure == nil
            }
        } catch is CancellationError { throw CancellationError() }
        catch { return false }
    }
}

/// Local, per-scan inventory. No paths or scan results go to a service.
struct CleanerAppCoverage: Identifiable, Sendable {
    let id: String
    let name: String
    let identifier: String?
    private(set) var skipped: String?

    mutating func applyExclusions(_ exclusions: CleanerExclusions) {
        if let identifier, exclusions.excludes(app: identifier) { skipped = "Excluded from this scan" }
    }

    init(unreadable url: URL) {
        id = url.path
        name = url.deletingPathExtension().lastPathComponent
        identifier = nil
        skipped = "Couldn’t read app details"
    }

    init?(_ app: InstalledApp, groups: Set<CleanupGroup>, exclusions: CleanerExclusions) {
        let identifier = app.bundleIdentifier
        guard groups.contains(.logs) || groups.contains(.caches(for: identifier ?? "")) else { return nil }
        id = app.url.path
        name = app.name
        self.identifier = identifier
        if let identifier, exclusions.excludes(app: identifier) {
            skipped = "Excluded from this scan"
        } else if app.isUpkeep {
            skipped = "Upkeep protects its own data"
        } else if identifier?.lowercased().hasPrefix("com.apple.") == true {
            skipped = "Apple app data is protected"
        } else if identifier == nil || identifier?.isEmpty == true {
            skipped = "App has no bundle ID"
        } else if identifier.map({ AppDataLocator.validIdentifier($0, allowUnderscore: true) }) != true {
            skipped = "No supported app identifier"
        } else {
            skipped = nil
        }
    }
}

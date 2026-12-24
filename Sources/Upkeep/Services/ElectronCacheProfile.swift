import Darwin
import Foundation
import Security

/// A verified desktop app and one private Chromium profile. Only fixed
/// generated stores inside the profile are eligible, never the profile itself.
struct ElectronCacheProfile: Hashable, Codable, Sendable {
    let identifier: String
    let team: String
    let product: String
    let identity: FileIdentity

    enum Store: String, CaseIterable, Sendable {
        case web = "Cache/Cache_Data"
        case unindexed = "Cache.noindex/Cache_Data"
        case scripts = "Code Cache/js"
        case webAssembly = "Code Cache/wasm"
        case graphics = "GPUCache"

        var title: String {
            switch self {
            case .web, .unindexed: "Web cache"
            case .scripts: "Compiled JavaScript"
            case .webAssembly: "Compiled WebAssembly"
            case .graphics: "Graphics cache"
            }
        }

        var entries: CleanerFile.EntryRule {
            if self != .graphics { return SignedAppLocations.chromiumEntries }
            return { name, depth, directory, _ in
                guard depth == 1, !directory else { return false }
                return ["index", "data_0", "data_1", "data_2", "data_3"].contains(name)
                    || name.wholeMatch(of: /f_[0-9a-f]{6}/) != nil
            }
        }
    }

    private static func validProduct(_ name: String) -> Bool {
        CleanerFile.isComponent(name) && name.count >= 3 && name.utf8.count <= 240
            && !name.hasPrefix(".") && !name.contains(":") && !name.contains(where: \.isNewline)
            && name == name.trimmingCharacters(in: .whitespacesAndNewlines)
            && !["apple", "electron", "upkeep", "google", "microsoft", "firefox", "bravesoftware"]
                .contains(name.lowercased()) && !SignedAppLocations.reservesProfile(name)
            && !name.lowercased().hasPrefix("com.apple.") && !name.lowercased().hasPrefix("group.")
    }

    private static func root(_ product: String, in library: URL) -> URL {
        library.appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent(product, isDirectory: true)
    }

    func url(_ store: Store, in library: URL) -> URL {
        Self.root(product, in: library).appendingPathComponent(store.rawValue, isDirectory: true)
    }

    func store(at entry: URL, owner: String, library: URL) -> Store? {
        guard owner == identifier, AppDataLocator.validIdentifier(owner), !team.isEmpty,
              Self.validProduct(product) else { return nil }
        return Store.allCases.first { url($0, in: library).path == entry.path }
    }

    static func mayHaveProfile(_ app: InstalledApp) -> Bool {
        guard let id = app.bundleIdentifier, AppDataLocator.validIdentifier(id), SignedAppLocations(id) == nil,
              !app.isWrappedIOSApp, !app.isUpkeep else { return false }
        let framework = app.url.appendingPathComponent("Contents/Frameworks/Electron Framework.framework", isDirectory: true)
        return (try? CleanerFile.withDirectory(framework) { _, _ in true }) == true
    }

    @concurrent
    func recheck(_ app: InstalledApp, among apps: [InstalledApp], library: URL) async throws {
        try Task.checkCancellation()
        guard Self.verified(app, among: apps, library: library) == self else { throw CleanerError.shared }
    }

    static func verified(_ app: InstalledApp, among apps: [InstalledApp], library: URL) -> Self? {
        guard mayHaveProfile(app), let id = app.bundleIdentifier else { return nil }
        var code: SecStaticCode?
        var requirement: SecRequirement?
        var attributes: CFDictionary?
        let policy = "anchor apple generic and identifier \"\(id)\""
        let flags: SecCSFlags = [.noNetworkAccess, SecCSFlags(rawValue: kSecCSDoNotValidateResources | kSecCSCheckAllArchitectures)]
        guard SecStaticCodeCreateWithPath(app.url as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(policy as CFString, [], &requirement) == errSecSuccess, let requirement,
              SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &attributes) == errSecSuccess,
              let details = attributes as? [String: Any],
              let team = details[kSecCodeInfoTeamIdentifier as String] as? String, !team.isEmpty,
              let info = details[kSecCodeInfoPList as String] as? [String: Any],
              info["CFBundleIdentifier"] as? String == id,
              let product = info["CFBundleName"] as? String, validProduct(product),
              CleanerScan.displayNames(app).contains(product),
              !apps.contains(where: { $0.url.path != app.url.path && ($0.bundleIdentifier?.lowercased() == id.lowercased()
                  || $0.bundleIdentifier?.lowercased() == product.lowercased()
                  || CleanerScan.displayNames($0).contains { $0.lowercased() == product.lowercased() }) }),
              let identity = try? profileIdentity(product, in: library) else { return nil }
        return Self(identifier: id, team: team, product: product, identity: identity)
    }

    /// Check only metadata. Never open the app's settings or session data.
    private static func profileIdentity(_ product: String, in library: URL, requireIdle: Bool = false) throws -> FileIdentity {
        try CleanerFile.withDirectory(root(product, in: library)) { fd, folder in
            guard folder.st_uid == geteuid(), folder.st_mode & 0o022 == 0,
                  folder.st_flags & UInt32(SF_RESTRICTED | SF_DATALESS | SF_FIRMLINK) == 0 else { throw CleanerFile.Problem.unsafe }
            for name in ["Local State", "Preferences"] {
                guard let info = try CleanerFile.attributes(in: fd, name: name), info.st_mode & S_IFMT == S_IFREG,
                      info.st_uid == geteuid(), info.st_dev == folder.st_dev, info.st_nlink == 1 else {
                    throw CleanerFile.Problem.unsafe
                }
            }
            if requireIdle, try CleanerFile.attributes(in: fd, name: "SingletonLock") != nil { throw CleanerError.inUse }
            return FileIdentity(folder)
        }
    }

    func validateProfile(in library: URL, requireIdle: Bool) throws {
        guard Self.validProduct(product), try Self.profileIdentity(product, in: library, requireIdle: requireIdle) == identity
        else { throw CleanerFile.Problem.changed }
    }

    func validate(_ entry: URL, in library: URL, requireIdle: Bool) throws {
        guard let store = store(at: entry, owner: identifier, library: library) else { throw CleanerFile.Problem.unsafe }
        try validateProfile(in: library, requireIdle: requireIdle)
        try CleanerFile.withDirectory(entry) { fd, folder in
            guard folder.st_dev == identity.device, folder.st_uid == geteuid(), folder.st_mode & 0o022 == 0,
                  let index = try CleanerFile.attributes(in: fd, name: "index"), index.st_mode & S_IFMT == S_IFREG,
                  let data = try CleanerFile.attributes(in: fd, name: store == .graphics ? "data_0" : "index-dir"),
                  data.st_mode & S_IFMT == (store == .graphics ? S_IFREG : S_IFDIR) else { throw CleanerFile.Problem.unexpected }
        }
        if requireIdle {
            try CleanerFile.checkClosed(entry)
            try CleanerFile.checkClosed(entry.appendingPathComponent("index"))
        }
    }
}

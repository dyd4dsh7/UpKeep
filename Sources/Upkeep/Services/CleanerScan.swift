import AppKit
import Foundation

/// A local snapshot. No update checks, privilege requests or cleanup during discovery.
struct CleanerScan: Sendable {
    typealias Kind = AppDataLocator.Kind
    typealias Item = AppDataLocator.Item
    typealias Owner = AppDataLocator.Owner
    typealias Progress = @MainActor @Sendable (String) -> Void

    let library: URL
    let apps: [InstalledApp]
    let running: RunningApplications
    let history: [UpdateRecord]

    static func allowsApp(_ url: URL) -> Bool {
        let roots = ["/Applications", FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path]
        return url.isFileURL && url.path == url.standardizedFileURL.path && url.pathExtension.lowercased() == "app"
            && roots.contains { url.path.hasPrefix($0 + "/") }
            && !url.deletingLastPathComponent().pathComponents.contains { $0.lowercased().hasSuffix(".app") }
    }

    static func appIdentity(at url: URL) throws -> (FileIdentity, FileIdentity) {
        guard allowsApp(url) else { throw CleanerFile.Problem.unsafe }
        return try CleanerFile.withDirectory(url.deletingLastPathComponent()) { fd, parent in
            guard let item = try CleanerFile.attributes(in: fd, name: url.lastPathComponent),
                  item.st_mode & S_IFMT == S_IFDIR, item.st_dev == parent.st_dev,
                  item.st_flags & UInt32(SF_RESTRICTED | SF_IMMUTABLE | UF_IMMUTABLE | SF_FIRMLINK | SF_DATALESS) == 0
            else { throw CleanerFile.Problem.unsafe }
            return (FileIdentity(item), FileIdentity(parent))
        }
    }

    /// Measure just the bundle, never its link destinations or mounted volumes.
    /// Keep this display estimate separate from the per-file checks for a move.
    @concurrent
    static func appSize(at url: URL) async -> Int64? {
        guard !Task.isCancelled, let original = try? appIdentity(at: url),
              let result = try? await CommandRunner.run(URL(fileURLWithPath: "/usr/bin/du"),
                  ["-skPx", url.path], environment: ["LC_ALL": "C"], timeout: 60, maximumOutputBytes: 32_768),
              result.status == 0, !Task.isCancelled, let current = try? appIdentity(at: url),
              original == current, let tab = result.stdout.firstIndex(of: 9),
              let kibibytes = Int64(String(decoding: result.stdout[..<tab], as: UTF8.self)),
              kibibytes >= 0, kibibytes <= Int64.max / 1_024 else { return nil }
        return kibibytes * 1_024
    }

    /// Copies outside the normal Applications directories matter too. An
    /// unregistered or inaccessible copy is never evidence of an uninstall.
    static func otherCopy(of identifier: String, except path: String?) -> Bool {
        let trash = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash").path + "/"
        return NSWorkspace.shared.urlsForApplications(withBundleIdentifier: identifier).contains { url in
            url.path != path && !url.path.hasPrefix(trash)
        }
    }

    func isActive(_ identifier: String, path: String?) -> Bool {
        running.usesAppData(identifier: identifier, path: path)
    }

    static func formerAppIsAbsent(_ path: String) -> Bool {
        let url = URL(fileURLWithPath: path)
        guard allowsApp(url), path == url.path else { return false }
        do { return try CleanerFile.identity(at: url) == nil }
        catch { return false }
    }

    private func protection(for owner: Owner, duringUninstall: Bool, formerPath: String? = nil) -> String? {
        let id = owner.identifier
        if let formerPath, !Self.formerAppIsAbsent(formerPath) {
            return "Couldn’t confirm that the original app is still absent."
        }
        // Launch Services can briefly remember the exact path we just
        // verified as absent. Continue to protect every other registered copy.
        if apps.contains(where: { $0.bundleIdentifier?.caseInsensitiveCompare(id) == .orderedSame && $0.url.path != owner.appPath })
            || Self.otherCopy(of: id, except: owner.appPath ?? formerPath) {
            return "Another copy of the app may use this data."
        }
        if owner.appPath != nil && owner.appIdentity == nil { return "Couldn’t verify the installed app." }
        if !duringUninstall, isActive(id, path: owner.appPath ?? formerPath) {
            return RunningApplications.manualQuitReason(id) ?? "An app or helper is running. Quit it and scan again."
        }
        return nil
    }

    private func inspect(_ url: URL, kind: Kind, owner: Owner, protected reason: String? = nil,
                         expected: FileIdentity? = nil) throws -> Item {
        try Task.checkCancellation()
        let rule = SignedAppLocations.entryRule(for: url, library: library)
        if let reason {
            // Only walk a locked folder when its app identity is known.
            // Changing files can be remeasured once that app has quit.
            let canMeasure = owner.appIdentity != nil && !kind.sensitive && isActive(owner.identifier, path: owner.appPath)
                && kind.allows(url, identifier: owner.identifier, library: library)
                && protection(for: owner, duringUninstall: true) == nil
            guard canMeasure else { return Item(url: url, kind: kind, owner: owner, file: nil, protection: reason, lock: .owner) }
            let action: Item.Resolution? = RunningApplications.manualQuitReason(owner.identifier) == nil ? .quit : nil
            do {
                return Item(url: url, kind: kind, owner: owner, file: try CleanerFile.read(url, entries: rule),
                            protection: reason, resolution: action, lock: .active)
            } catch is CancellationError { throw CancellationError() }
            catch CleanerFile.Problem.changed {
                return Item(url: url, kind: kind, owner: owner, file: nil,
                            protection: "Files changed during the scan. Quit the app to measure them.", resolution: action, lock: .active)
            } catch {
                return Item(url: url, kind: kind, owner: owner, file: nil, protection: error.localizedDescription,
                            lock: .inspectionFailure(error))
            }
        }
        do {
            let file = try CleanerFile.read(url, entries: rule)
            if SignedAppLocations(owner.identifier)?.allows(url, kind: kind, library: library) == true,
               !file.isDirectory { throw CleanerFile.Problem.unsafe }
            guard expected == nil || file.identity == expected else { throw CleanerFile.Problem.changed }
            guard file.identity.device == (try CleanerFile.identity(at: library))?.device
            else { throw CleanerFile.Problem.unsafe }
            return Item(url: url, kind: kind, owner: owner, file: file, protection: nil)
        } catch is CancellationError { throw CancellationError() }
        catch {
            return Item(url: url, kind: kind, owner: owner, file: nil, protection: error.localizedDescription,
                        lock: .inspectionFailure(error))
        }
    }

    private func names(_ kind: Kind, warnings: inout [String]) throws -> Set<String> {
        let folder = library.appendingPathComponent(kind.folder, isDirectory: true)
        do {
            guard try CleanerFile.identity(at: folder) != nil else { return [] }
            return try CleanerFile.withDirectory(folder, listing: true) { fd, info in
                guard info.st_uid == geteuid() else { throw CleanerFile.Problem.unsafe }
                let listing = try CleanerFile.boundedNames(in: fd, limit: 150_000)
                if listing.truncated || listing.failure != nil {
                    warnings.append("Couldn’t finish listing ~/Library/\(kind.folder). Only fully checked items are shown.")
                }
                return Set(listing.names)
            }
        } catch is CancellationError { throw CancellationError() }
        catch {
            warnings.append("Couldn’t inspect ~/Library/\(kind.folder). Its contents are protected.")
            return []
        }
    }

    private func publishedItems(_ app: InstalledApp, groups: Set<CleanupGroup>, duringUninstall: Bool,
                                result: inout CleanupScan) throws {
        guard let id = app.bundleIdentifier, let locations = SignedAppLocations(id) else { return }
        do {
            var candidates: [(URL, Kind)] = []
            for kind in [Kind.cache, .log] where groups.contains(kind == .cache ? .caches(for: id) : .logs) {
                candidates += try locations.candidates(kind, in: library, warnings: &result.warnings).map { ($0, kind) }
            }
            guard !candidates.isEmpty else { return }
            let verified = locations.verifies(app.url)
            let owner = Owner(name: app.name, identifier: id, appPath: app.url.path,
                              appIdentity: verified ? try? Self.appIdentity(at: app.url).0 : nil)
            let reason = verified ? protection(for: owner, duringUninstall: duringUninstall)
                : "Couldn’t verify the app’s publisher."
            for (url, kind) in candidates where !result.exclusions.excludes(url, protectContents: true) {
                let item = try inspect(url, kind: kind, owner: owner, protected: reason)
                if item.file?.count != 0 { result.items.append(item) }
            }
        } catch is CancellationError { throw CancellationError() }
        catch { result.warnings.append("Couldn’t verify all cache and log locations for \(app.name).") }
    }

    @concurrent
    func scan(_ options: CleanerOptions, progress: Progress) async throws -> CleanupScan {
        try Task.checkCancellation()
        let groups = options.groups
        let exclusions = CleanerExclusions.saved
        var result = CleanupScan(exclusions: exclusions)
        let installed = Dictionary(grouping: apps, by: { $0.bundleIdentifier?.lowercased() ?? "" })
        var seen = Set<String>()
        // Only the newest uninstall of each ID counts. Receipts for a failed
        // uninstall or an older copy may not authorize removal.
        var owners = Set<String>()
        if groups.contains(.leftovers) { await progress("Checking uninstall records…") }
        for record in history where groups.contains(.leftovers) && record.isUninstall && record.kind == .app {
            try Task.checkCancellation()
            guard let app = record.trashedItems?.first, let id = app.owner,
                  AppDataLocator.validIdentifier(id), !exclusions.excludes(app: id), owners.insert(id.lowercased()).inserted,
                  installed[id.lowercased()] == nil, [.moved, .finder, .homebrew].contains(app.outcome),
                  let retained = record.retainedData, !retained.isEmpty else { continue }
            let owner = Owner(name: record.name, identifier: id, appPath: nil, removalID: record.id)
            let reason = protection(for: owner, duringUninstall: false, formerPath: app.originalPath)
            for (path, expected) in retained {
                let url = URL(fileURLWithPath: path, isDirectory: false)
                guard !exclusions.excludes(url, protectContents: true),
                      let kind = Kind.allCases.first(where: { $0.allows(url, identifier: id, library: library) }),
                      (try? CleanerFile.identity(at: url)) == expected,
                      seen.insert(url.path).inserted else { continue }
                result.items.append(try inspect(url, kind: kind, owner: owner, protected: reason, expected: expected))
            }
        }

        if !groups.isDisjoint(with: [.caches, .games, .logs]) {
            await progress("Checking verified app locations…")
            for group in installed.values {
                try Task.checkCancellation()
                if let app = group.first, !exclusions.excludes(app: app.bundleIdentifier ?? "") {
                    try publishedItems(app, groups: groups, duringUninstall: false, result: &result)
                }
            }
        }
        for kind in [Kind.cache, .log] {
            let includeInstalled = kind == .cache ? !groups.isDisjoint(with: [.caches, .games]) : groups.contains(.logs)
            guard includeInstalled || groups.contains(.leftovers) else { continue }
            await progress(kind == .cache ? "Measuring app caches…" : "Checking app logs…")
            let entries = try names(kind, warnings: &result.warnings)
            for id in entries where AppDataLocator.validIdentifier(id) {
                try Task.checkCancellation()
                let url = kind.url(for: id, library: library)
                guard !exclusions.excludes(app: id), !exclusions.excludes(url, protectContents: true),
                      seen.insert(url.path).inserted else { continue }
                if let app = installed[id.lowercased()]?.first {
                    guard includeInstalled, app.bundleIdentifier == id,
                          groups.contains(kind == .cache ? .caches(for: id) : .logs) else { continue }
                    let owner = Owner(name: app.name, identifier: id, appPath: app.url.path,
                                      appIdentity: try? Self.appIdentity(at: app.url).0)
                    let item = try inspect(url, kind: kind, owner: owner,
                                           protected: protection(for: owner, duringUninstall: false))
                    if item.file?.count != 0 { result.items.append(item) }
                } else if groups.contains(.leftovers), Self.unverifiedLocation(url, id: id, kind: kind, library: library) {
                    let owner = Owner(name: id, identifier: id, appPath: nil)
                    var item = try inspect(url, kind: kind, owner: owner, protected: unverifiedProtection(id))
                    if item.file?.count == 0 { continue }
                    item.source = .unverified
                    if let file = item.file, file.isDirectory {
                        item.protection = "No verified owner. Review this folder individually to unlock it."
                        item.lock = .owner
                        item.resolution = .review
                    } else if item.protection == nil {
                        item.lock = .owner
                        item.protection = "Only folders can be unlocked. Review this file in Finder."
                    }
                    result.items.append(item)
                }
            }
        }
        if !groups.isDisjoint(with: [.developer, .xcode]) {
            await progress("Measuring developer caches…")
            try developerItems(groups: groups, result: &result)
        }
        if groups.contains(.logs) {
            await progress("Checking older logs and reports…")
            try reportItems(result: &result)
        }
        if groups.contains(.projects), let folder = options.projectFolder {
            await progress("Looking for project caches…")
            try await ProjectCache.append(folder: folder, includeDevelopmentChunks: options.includeDevelopmentChunks,
                                          library: library, running: running, to: &result, progress: progress)
        }
        if !groups.isDisjoint(with: CleanupGroup.personalFiles) {
            await progress("Checking the selected folder…")
            try await DownloadScan(library: library, rules: options.downloads).append(groups: groups, to: &result, progress: progress)
        }
        try Task.checkCancellation()
        result.applyExclusions(exclusions)
        result.items.sort { lhs, rhs in
            if lhs.selectable != rhs.selectable { return lhs.selectable }
            if lhs.file?.bytes != rhs.file?.bytes { return (lhs.file?.bytes ?? 0) > (rhs.file?.bytes ?? 0) }
            return lhs.owner.name.localizedStandardCompare(rhs.owner.name) == .orderedAscending
        }
        result.finished = Date()
        return result
    }

    @concurrent
    func review(_ app: InstalledApp, cask: CleanerCask?, includeData: Bool = true) async throws -> UninstallReview {
        try Task.checkCancellation()
        let (identity, parent) = try Self.appIdentity(at: app.url)
        let bytes = includeData ? await Self.appSize(at: app.url) : nil
        try Task.checkCancellation()
        var data = CleanupScan()
        if includeData, !app.isUpkeep, let id = app.bundleIdentifier, AppDataLocator.validIdentifier(id) {
            let owner = Owner(name: app.name, identifier: id, appPath: app.url.path, appIdentity: identity)
            let reason = protection(for: owner, duringUninstall: true)
            let name = app.name.trimmingCharacters(in: .whitespacesAndNewlines)
            try publishedItems(app, groups: [.caches, .games, .logs], duringUninstall: true, result: &data)
            var seen = Set(data.items.map(\.id))
            for kind in Kind.allCases where !kind.protected {
                let entries = try names(kind, warnings: &data.warnings)
                let url = kind.url(for: id, library: library)
                if entries.contains(url.lastPathComponent), seen.insert(url.path).inserted {
                    data.items.append(try inspect(url, kind: kind, owner: owner, protected: reason))
                }
                if [.cache, .log, .support].contains(kind), name.count >= 3, !name.hasPrefix("."),
                   !name.contains("/"), name.lowercased() != "upkeep", entries.contains(name) {
                    let possible = kind.url(for: name, library: library)
                    if seen.insert(possible.path).inserted {
                        data.items.append(try inspect(possible, kind: kind, owner: owner,
                            protected: "Only the name matches. Other apps may share this folder."))
                    }
                }
            }
            data.items.sort { $0.selectable && !$1.selectable }
        }
        try Task.checkCancellation()
        let activeLauncher = app.bundleIdentifier.map {
            RunningApplications.manualQuitReason($0) != nil && isActive($0, path: app.url.path)
        } ?? false
        let vendor = includeData ? SignedAppLocations.uninstaller(for: app.url) : nil
        return UninstallReview(app: app, identity: identity, parent: parent, homebrew: cask, vendorTool: vendor, bytes: bytes,
                               wasRunning: running.contains(app) || activeLauncher, data: data)
    }
}

extension RunningApplications {
    /// NSWorkspace omits command-line helpers and some background processes.
    /// Keep enclosing .app paths and known build tools, never arguments or window titles.
    @concurrent
    func includingHelpers(checkTools: Bool = false, checkProjects: Bool = false) async throws -> Self {
        let size = proc_listpids(UInt32(PROC_ALL_PIDS), 0, nil, 0)
        guard size > 0, size < 4_000_000 else { throw CleanerError.processes }
        var pids = [pid_t](repeating: 0, count: Int(size) / MemoryLayout<pid_t>.stride + 128)
        let bytes = pids.withUnsafeMutableBytes { buffer in
            proc_listpids(UInt32(PROC_ALL_PIDS), 0, buffer.baseAddress, Int32(buffer.count))
        }
        let count = Int(bytes) / MemoryLayout<pid_t>.stride
        guard count > 0 && count < pids.count else { throw CleanerError.processes }
        var result = self
        var buffer = [UInt8](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let steam = AppDataLocator.defaultLibrary.appendingPathComponent("Application Support/Steam").path
        for pid in pids.prefix(count) where pid > 0 {
            try Task.checkCancellation()
            let length = buffer.withUnsafeMutableBytes { proc_pidpath(pid, $0.baseAddress, UInt32($0.count)) }
            guard length > 0, length < buffer.count else {
                // A short process name can still identify a build runtime
                // even when macOS withholds its executable path.
                if checkTools || checkProjects {
                    let size = buffer.withUnsafeMutableBytes { proc_name(pid, $0.baseAddress, UInt32($0.count)) }
                    if size > 0, size < buffer.count {
                        let name = String(decoding: buffer.prefix(Int(size)), as: UTF8.self)
                        result.recordTool(pid: pid, path: name, checkProjects: checkProjects)
                    }
                }
                continue
            }
            let path = String(decoding: buffer.prefix(Int(length)), as: UTF8.self)
            // Steam.app launches a separate client and games from Application
            // Support. Never quit those through the launcher's bundle ID.
            if path.hasPrefix(steam + "/Steam.AppBundle/") || path.hasPrefix(steam + "/steamapps/common/") {
                result.activeTools.insert("steam")
            }
            if checkTools || checkProjects { result.recordTool(pid: pid, path: path, checkProjects: checkProjects) }
            if let end = path.range(of: ".app/", options: [.caseInsensitive])?.upperBound {
                result.paths.insert(String(path[..<end].dropLast()))
            }
        }
        return result
    }

    // Quitting a launcher can interrupt games, containers or background work.
    static func manualQuitReason(_ identifier: String) -> String? {
        switch identifier.lowercased() {
        case "com.valvesoftware.steam": "Quit Steam and any open games, then try again."
        case "com.docker.docker": "Finish container work and quit Docker Desktop, then try again."
        case "com.t3tools.t3code": "Finish active sessions and quit T3 Code, then try again."
        default: nil
        }
    }

    func usesAppData(identifier: String, path: String?) -> Bool {
        let id = identifier.lowercased()
        if id == "com.valvesoftware.steam", activeTools.contains("steam") { return true }
        if identifiers.contains(where: {
            let candidate = $0.lowercased()
            return candidate == id || candidate.hasPrefix(id + ".")
        }) { return true }
        guard let path else { return false }
        return paths.contains(where: { $0 == path || $0.hasPrefix(path + "/") })
    }
}

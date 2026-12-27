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
    let incompleteInventory: Bool
    let unreadableApps: Set<URL>
    let installed: [String: [InstalledApp]]
    let namedApps: [String: [InstalledApp]]

    static let inventoryWarning = "Some applications couldn’t be checked. App data stays protected until Upkeep can rule out other copies."

    init(library: URL, apps: [InstalledApp], running: RunningApplications, history: [UpdateRecord],
         incompleteInventory: Bool = false, unreadableApps: Set<URL> = []) {
        self.library = library
        self.apps = apps
        self.running = running
        self.history = history
        self.incompleteInventory = incompleteInventory
        self.unreadableApps = unreadableApps
        installed = Dictionary(grouping: apps, by: { $0.bundleIdentifier?.lowercased() ?? "" })
        var names = [String: [InstalledApp]]()
        for app in apps {
            for name in Set(Self.displayNames(app).map({ $0.lowercased() })) {
                names[name, default: []].append(app)
            }
        }
        namedApps = names
    }

    /// Build the lookup tables off the main actor. An unlock or move gets
    /// its own inventory, so neither can reuse stale scan-time ownership.
    @concurrent
    static func snapshot(library: URL, inventory: AppDiscovery.Inventory, running: RunningApplications,
                         history: [UpdateRecord]) async throws -> Self {
        try Task.checkCancellation()
        return Self(library: library, apps: inventory.apps, running: running, history: history,
                    incompleteInventory: inventory.incomplete, unreadableApps: inventory.unreadableApps)
    }

    static func allowsApp(_ url: URL) -> Bool {
        let roots = ["/Applications", FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path]
        return url.isFileURL && url.path == url.standardizedFileURL.path && url.pathExtension.lowercased() == "app"
            && roots.contains { url.path.hasPrefix($0 + "/") }
            && !url.deletingLastPathComponent().pathComponents.contains { $0.lowercased().hasSuffix(".app") }
    }

    static func canUninstall(_ url: URL) -> Bool {
        allowsApp(url) && !AppUninstaller.isSystemProtected(url)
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
        if incompleteInventory { return Self.inventoryWarning }
        let id = owner.identifier
        if let formerPath, !Self.formerAppIsAbsent(formerPath) {
            return "Couldn’t confirm that the original app is still absent."
        }
        // Launch Services can briefly remember the exact path we just
        // verified as absent. Continue to protect every other registered copy.
        if installed[id.lowercased()]?.contains(where: { $0.url.path != owner.appPath }) == true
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
        if owner.appPath != nil || owner.removalID != nil {
            guard kind.allows(url, identifier: owner.identifier, library: library, electron: owner.electronProfile) else {
                return Item(url: url, kind: kind, owner: owner, file: nil,
                            protection: "The name differs on this disk. Check the location in Finder.", lock: .owner)
            }
            if conflictingOwner(url, kind: kind, identifier: owner.identifier) {
                return Item(url: url, kind: kind, owner: owner, file: nil,
                            protection: "This name could belong to another app.", lock: .owner)
            }
        }
        let store = owner.electronProfile?.store(at: url, owner: owner.identifier, library: library)
        let rule = store?.entries ?? SignedAppLocations.entryRule(for: url, library: library)
        func measure() throws -> CleanerFile {
            try owner.electronProfile?.validate(url, in: library, requireIdle: reason == nil)
            let file = try CleanerFile.preview(url, entries: rule)
            if SignedAppLocations(owner.identifier)?.allows(url, kind: kind, library: library) == true,
               !file.isDirectory { throw CleanerFile.Problem.unsafe }
            try kind.validateStandardFile(file, url: url, identifier: owner.identifier)
            guard expected == nil || file.identity == expected else { throw CleanerFile.Problem.changed }
            guard file.identity.device == (try CleanerFile.identity(at: library))?.device
            else { throw CleanerFile.Problem.unsafe }
            return file
        }
        if let reason {
            // Only walk a locked folder when its app identity is known.
            // Changing files can be remeasured once that app has quit.
            let canMeasure = owner.appIdentity != nil && !kind.sensitive && isActive(owner.identifier, path: owner.appPath)
                && kind.allows(url, identifier: owner.identifier, library: library, electron: owner.electronProfile)
                && protection(for: owner, duringUninstall: true) == nil
            guard canMeasure else { return Item(url: url, kind: kind, owner: owner, file: nil, protection: reason, lock: .owner) }
            let action: Item.Resolution? = RunningApplications.manualQuitReason(owner.identifier) == nil ? .quit : nil
            do {
                return Item(url: url, kind: kind, owner: owner, file: try measure(),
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
            let file = try measure()
            if kind == .log && !file.isDirectory { try CleanerFile.checkClosed(url) }
            return Item(url: url, kind: kind, owner: owner, file: file, protection: nil)
        } catch is CancellationError { throw CancellationError() }
        catch CleanerError.inUse {
            return Item(url: url, kind: kind, owner: owner, file: nil,
                        protection: CleanerError.inUse.localizedDescription, lock: .active)
        }
        catch {
            return Item(url: url, kind: kind, owner: owner, file: nil, protection: error.localizedDescription,
                        lock: .inspectionFailure(error))
        }
    }

    private func names(_ kind: Kind, matching wanted: Set<String>? = nil, warnings: inout [String]) throws -> Set<String> {
        let folder = library.appendingPathComponent(kind.folder, isDirectory: true)
        do {
            try Task.checkCancellation()
            return try CleanerFile.withDirectory(folder, listing: true, distinguishMissing: true) { fd, info in
                guard info.st_uid == geteuid() else { throw CleanerFile.Problem.unsafe }
                // A negative lookup avoids listing an entire Library folder.
                // Always keep the exact spelling from disk for review and Put Back.
                let present = try wanted?.filter { try CleanerFile.attributes(in: fd, name: $0) != nil }
                let listing = try CleanerFile.boundedNames(in: fd, limit: 150_000, matching: present,
                                                          ignoringCase: !kind.sensitive && wanted != nil)
                if listing.truncated || listing.failure != nil {
                    warnings.append("Couldn’t finish listing ~/Library/\(kind.folder). Only fully checked items are shown.")
                }
                return Set(listing.names)
            }
        } catch CleanerFile.Problem.missing { return [] }
        catch is CancellationError { throw CancellationError() }
        catch {
            warnings.append("Couldn’t inspect ~/Library/\(kind.folder). Its contents are protected.")
            return []
        }
    }

    private func publishedItems(_ app: InstalledApp, groups: Set<CleanupGroup>, duringUninstall: Bool,
                                result: inout CleanupScan) throws {
        guard let id = app.bundleIdentifier else { return }
        guard let locations = SignedAppLocations(id) else {
            guard groups.contains(.caches), let profile = ElectronCacheProfile.verified(app, among: apps, library: library)
            else { return }
            let owner = Owner(name: app.name, identifier: id, appPath: app.url.path,
                              appIdentity: try? Self.appIdentity(at: app.url).0, electronProfile: profile)
            let reason = protection(for: owner, duringUninstall: duringUninstall)
            for store in ElectronCacheProfile.Store.allCases {
                try Task.checkCancellation()
                let url = profile.url(store, in: library)
                guard !result.exclusions.excludes(url, protectContents: true),
                      CleanerFile.scanExists(url.appendingPathComponent("index"), warnings: &result.warnings)
                else { continue }
                let item = try inspect(url, kind: .cache, owner: owner, protected: reason)
                if item.file?.count != 0 { result.items.append(item) }
            }
            return
        }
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
        if incompleteInventory { result.warnings.append(Self.inventoryWarning) }
        if !groups.isDisjoint(with: [.caches, .games, .logs]) {
            for app in apps {
                try Task.checkCancellation()
                if let entry = CleanerAppCoverage(app, groups: groups, exclusions: exclusions) {
                    result.appCoverage.append(entry)
                }
            }
            if !unreadableApps.isEmpty, !groups.isDisjoint(with: [.caches, .logs]) {
                var paths = Set(result.appCoverage.map(\.id))
                for url in unreadableApps where paths.insert(url.path).inserted {
                    result.appCoverage.append(CleanerAppCoverage(unreadable: url))
                }
                result.appCoverage.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            }
        }
        var seen = Set<String>()
        // Only the newest uninstall of each ID counts. Receipts for a failed
        // uninstall or an older copy may not authorize removal.
        var owners = Set<String>()
        if groups.contains(.leftovers) { await progress("Checking uninstall records…") }
        for record in history where groups.contains(.leftovers) && record.isUninstall && record.kind == .app {
            try Task.checkCancellation()
            guard let app = record.trashedItems?.first, let id = app.owner,
                  AppDataLocator.validIdentifier(id, allowUnderscore: true), !exclusions.excludes(app: id),
                  owners.insert(id.lowercased()).inserted,
                  installed[id.lowercased()] == nil, [.moved, .finder, .homebrew].contains(app.outcome),
                  let retained = record.retainedData, !retained.isEmpty else { continue }
            var owner = Owner(name: record.name, identifier: id, appPath: nil, removalID: record.id)
            let reason = protection(for: owner, duringUninstall: false, formerPath: app.originalPath)
            for (path, expected) in retained {
                let url = URL(fileURLWithPath: path, isDirectory: false)
                owner.electronProfile = app.electronProfile.flatMap {
                    $0.store(at: url, owner: id, library: library) == nil ? nil : $0
                }
                guard !exclusions.excludes(url, protectContents: true),
                      let kind = Kind.allCases.first(where: {
                          $0.allows(url, identifier: id, library: library, electron: owner.electronProfile)
                      }),
                      (try? CleanerFile.identity(at: url)) == expected,
                      seen.insert(url.path).inserted else { continue }
                result.items.append(try inspect(url, kind: kind, owner: owner, protected: reason, expected: expected))
            }
        }

        try await measureLocations(groups, result: &result, progress: progress)
        // Never present an entire profile or developer folder again by name.
        let measuredPaths = result.items.map { $0.id.lowercased() }
        seen.formUnion(result.items.map(\.id))
        for kind in [Kind.cache, .log] {
            let includeInstalled = kind == .cache ? !groups.isDisjoint(with: [.caches, .games]) : groups.contains(.logs)
            guard includeInstalled || groups.contains(.leftovers) else { continue }
            await progress(kind == .cache ? "Measuring app caches…" : "Checking app logs…")
            let entries = try names(kind, warnings: &result.warnings)
            for name in entries {
                try Task.checkCancellation()
                let key = name.lowercased()
                let base = kind.baseIdentifier(for: name)
                let identified = installed[key]?.first ?? base.flatMap { installed[$0.lowercased()]?.first }
                let byName = namedApps[key]
                guard identified != nil || byName != nil || groups.contains(.leftovers) else { continue }
                let url = kind.url(for: name, library: library)
                guard !exclusions.excludes(app: name), !exclusions.excludes(url, protectContents: true),
                      seen.insert(url.path).inserted else { continue }
                if let app = identified ?? byName?.first {
                    guard includeInstalled, !app.isUpkeep, let id = app.bundleIdentifier,
                          AppDataLocator.validIdentifier(id, allowUnderscore: true), !exclusions.excludes(app: id),
                          groups.contains(kind == .cache ? .caches(for: id) : .logs) else { continue }
                    let owner = Owner(name: app.name, identifier: id, appPath: app.url.path,
                                      appIdentity: try? Self.appIdentity(at: app.url).0)
                    guard identified != nil else {
                        let path = url.path.lowercased()
                        if byName?.count == 1, !measuredPaths.contains(where: { $0 == path || $0.hasPrefix(path + "/") }),
                           try !Self.emptyNameMatch(url) {
                            result.items.append(nameOnlyItem(url, kind: kind, owner: owner))
                        }
                        continue
                    }
                    let item = try inspect(url, kind: kind, owner: owner,
                                           protected: protection(for: owner, duringUninstall: false))
                    if item.file?.count != 0 { result.items.append(item) }
                } else if groups.contains(.leftovers), Self.unverifiedLocation(url, id: name, kind: kind, library: library) {
                    let owner = Owner(name: name, identifier: name, appPath: nil)
                    var item = try inspect(url, kind: kind, owner: owner, protected: unverifiedProtection(name))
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
        if groups.contains(.logs) {
            await progress("Checking older logs and reports…")
            try reportItems(result: &result)
        }
        if groups.contains(.projects), let folder = options.projectFolder {
            await progress("Looking for project caches…")
            try await ProjectCache.append(folder: folder, options: options, library: library, running: running, to: &result, progress: progress)
        }
        if !groups.isDisjoint(with: CleanupGroup.personalFiles) {
            await progress("Checking the selected folder…")
            try await DownloadScan(library: library, rules: options.downloads).append(groups: groups, to: &result, progress: progress)
        }
        try Task.checkCancellation()
        result.applyExclusions(exclusions)
        result.items.sort { lhs, rhs in
            if lhs.selectable != rhs.selectable { return lhs.selectable }
            let left = lhs.file?.freedBytes ?? -1, right = rhs.file?.freedBytes ?? -1
            if left != right { return left > right }
            let order = lhs.owner.name.localizedStandardCompare(rhs.owner.name)
            return order == .orderedSame ? lhs.id < rhs.id : order == .orderedAscending
        }
        try Task.checkCancellation()
        result.finished = Date()
        return result
    }

    /// App publishers and developer tools have separate location rules.
    private func measureLocations(_ groups: Set<CleanupGroup>, result: inout CleanupScan, progress: Progress) async throws {
        enum Location: Sendable {
            case developer(DeveloperCache)
            case publisher(InstalledApp)
        }
        var locations = try DeveloperCache.locations(in: library, groups: groups, warnings: &result.warnings).map(Location.developer)
        let tools = locations.count
        if !groups.isDisjoint(with: [.caches, .games, .logs]) {
            for group in installed.values {
                try Task.checkCancellation()
                guard let app = group.first, let id = app.bundleIdentifier, !result.exclusions.excludes(app: id),
                      SignedAppLocations(id) != nil || (groups.contains(.caches) && ElectronCacheProfile.mayHaveProfile(app))
                else { continue }
                locations.append(.publisher(app))
            }
        }
        let label = tools == 0 ? "Checking verified app locations…"
            : tools == locations.count ? "Measuring developer caches…" : "Checking app and developer locations…"
        try await Self.measure(locations, label: label, result: &result, progress: progress) { location, scan in
            switch location {
            case .developer(let cache): try developerItem(cache, result: &scan)
            case .publisher(let app): try publishedItems(app, groups: groups, duringUninstall: false, result: &scan)
            }
        }
    }

    /// Give the next location to whichever worker finishes first. Only the
    /// parent task merges results, and no removal or unlock uses this queue.
    static func measure<Location: Sendable>(_ locations: [Location], label: String, result: inout CleanupScan, progress: Progress,
                                            work: @escaping @Sendable (Location, inout CleanupScan) throws -> Void) async throws {
        guard !locations.isEmpty else { return }
        let exclusions = result.exclusions
        let process = ProcessInfo.processInfo
        // Most of the time goes on file metadata. More than four workers
        // wait on the same disk and slow down everything else.
        let workers = process.isLowPowerModeEnabled ? 1 : min(4, max(2, process.activeProcessorCount / 2))
        var pending = locations.makeIterator()
        var completed = 0
        var active = 0
        var nextUpdate = ContinuousClock.now
        try await withThrowingTaskGroup(of: CleanupScan.self) { tasks in
            while completed < locations.count {
                try Task.checkCancellation()
                if ContinuousClock.now >= nextUpdate {
                    await progress(locations.count == 1 ? label : "\(label) \(completed) of \(locations.count)")
                    nextUpdate = .now + .milliseconds(120)
                }
                while active < workers, let location = pending.next() {
                    active += 1
                    tasks.addTask {
                        try Task.checkCancellation()
                        var scan = CleanupScan(exclusions: exclusions)
                        try work(location, &scan)
                        return scan
                    }
                }
                guard let scan = try await tasks.next() else { break }
                active -= 1
                completed += 1
                result.items += scan.items
                result.warnings += scan.warnings
            }
        }
    }

    @concurrent
    func review(_ app: InstalledApp, cask: CleanerCask?, includeData: Bool = true) async throws -> UninstallReview {
        try Task.checkCancellation()
        let (identity, parent) = try Self.appIdentity(at: app.url)
        var data = CleanupScan()
        if includeData, incompleteInventory { data.warnings.append(Self.inventoryWarning) }
        if includeData, !app.isUpkeep, let id = app.bundleIdentifier,
           AppDataLocator.validIdentifier(id, allowUnderscore: true) {
            let owner = Owner(name: app.name, identifier: id, appPath: app.url.path, appIdentity: identity)
            let reason = protection(for: owner, duringUninstall: true)
            let aliases = Self.displayNames(app)
            try publishedItems(app, groups: [.caches, .games, .logs], duringUninstall: true, result: &data)
            var seen = Set(data.items.map(\.id))
            for kind in Kind.allCases where !kind.protected {
                let standard = kind.standardNames(for: id)
                guard !standard.isEmpty else { continue }
                let wanted = [.cache, .log, .support].contains(kind) ? standard.union(aliases) : standard
                let entries = try names(kind, matching: wanted, warnings: &data.warnings)
                for name in entries.sorted() {
                    let url = library.appendingPathComponent(kind.folder, isDirectory: true)
                        .appendingPathComponent(name, isDirectory: false)
                    guard seen.insert(url.path).inserted else { continue }
                    if standard.contains(name) || kind.standardName(for: name, identifier: id) != nil {
                        data.items.append(try inspect(url, kind: kind, owner: owner, protected: reason))
                    } else {
                        data.items.append(nameOnlyItem(url, kind: kind, owner: owner))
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
        try Task.checkCancellation()
        guard try Self.appIdentity(at: app.url) == (identity, parent) else { throw CleanerFile.Problem.changed }
        return UninstallReview(app: app, identity: identity, parent: parent, homebrew: cask, vendorTool: vendor,
                               wasRunning: running.contains(app) || activeLauncher, data: data)
    }
}

extension RunningApplications {
    /// NSWorkspace omits command-line helpers and some background processes.
    /// Keep enclosing .app paths and known build tools, never arguments or window titles.
    @concurrent
    func includingHelpers(checkTools: Bool = false, checkProjects: Bool = false,
                          checkScratch: Bool = false) async throws -> Self {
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
                if checkScratch { result.recordScratch(pid: pid, executable: nil) }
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
            if checkScratch { result.recordScratch(pid: pid, executable: path) }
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

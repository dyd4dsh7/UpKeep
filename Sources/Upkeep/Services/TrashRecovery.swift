import AppKit
import Darwin
import Foundation

/// Availability belongs to one item. A reinstall can occupy the app's path
/// while its settings and other files are still available in Trash.
struct TrashRecovery: Identifiable, Sendable {
    enum Status: String, Sendable {
        case ready = "Ready to put back"
        case restored = "Back in place"
        case occupied = "Location occupied · Nothing will be replaced"
        case missing = "No longer in Trash"
        case unavailable = "Already gone before cleanup"
        case blocked = "Can’t verify this item or its original folder. Check Finder."
        case changed = "The item in Trash has changed. Check Finder."
        case manual = "Check Finder’s Trash"
        case kept = "Kept"
        case homebrew = "Reinstall with Homebrew"
        case deleted = "Deleted"
        case unconfirmed = "Deletion wasn’t confirmed"
    }

    let item: TrashedItem
    let status: Status
    var url: URL?
    private var identity: FileIdentity?
    private var parent: FileIdentity?
    private var modified: timespec?
    var id: String { item.id }
    var canRestore: Bool { status == .ready }

    static var trash: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash", isDirectory: true)
    }

    @concurrent
    static func review(_ record: UpdateRecord) async -> [Self] {
        inspect(record, findInterrupted: true)
    }

    static func inspect(_ record: UpdateRecord, findInterrupted: Bool = false) -> [Self] {
        guard record.isUninstall || record.isCleanup, let items = record.trashedItems else { return [] }
        var missingDestinations: [FileIdentity: URL] = [:]
        // A crash between a move and saving its destination, or an authorized
        // Finder move, can leave only the identity. Never guess by name.
        if findInterrupted {
            let wanted = Set(items.filter { $0.trashPath.isEmpty && ($0.outcome == .pending || $0.outcome == .finder) }
                .compactMap(\.identity))
            if !wanted.isEmpty {
                try? CleanerFile.withDirectory(trash, listing: true) { fd, _ in
                    for name in try CleanerFile.names(in: fd) {
                        try Task.checkCancellation()
                        if let info = try? CleanerFile.attributes(in: fd, name: name), wanted.contains(FileIdentity(info)) {
                            missingDestinations[FileIdentity(info)] = trash.appendingPathComponent(name)
                        }
                    }
                }
            }
        }
        var seen = Set<String>()
        return items.compactMap { item in
            guard !Task.isCancelled, seen.insert(item.originalPath).inserted else { return nil }
            let found = item.identity.flatMap { missingDestinations[$0] }
            return check(item, found: found)
        }
    }

    private static func validOriginal(_ item: TrashedItem) -> URL? {
        let url = URL(fileURLWithPath: item.originalPath)
        guard item.originalPath.hasPrefix("/"), item.originalPath == url.path, url.isStandardizedFile,
              !item.originalPath.utf8.contains(0),
              !url.lastPathComponent.hasPrefix(".") || item.cleanupSource == .project else { return nil }
        if let source = item.cleanupSource {
            guard item.identity != nil, item.parent != nil, item.outcome != nil,
                  source.allows(url, owner: item.owner, library: AppDataLocator.defaultLibrary,
                                location: item.fileLocation, electron: item.electronProfile)
            else { return nil }
            if let profile = item.electronProfile {
                guard source == .application else { return nil }
                do { try profile.validateProfile(in: AppDataLocator.defaultLibrary, requireIdle: true) }
                catch { return nil }
            }
            return url
        }
        if CleanerScan.allowsApp(url) { return url }
        if item.outcome == nil { return AppDataLocator.allowedOriginal(url) ? url : nil }
        guard let id = item.owner, AppDataLocator.Kind.allCases.contains(where: {
            $0.allows(url, identifier: id, library: AppDataLocator.defaultLibrary)
        }) else { return nil }
        return url
    }

    private static func check(_ item: TrashedItem, found: URL?) -> Self {
        if item.outcome == .homebrew { return Self(item: item, status: .homebrew) }
        if item.outcome == .unavailable { return Self(item: item, status: .unavailable) }
        if item.outcome == .kept { return Self(item: item, status: .kept) }
        if item.outcome == .deleted { return Self(item: item, status: .deleted) }
        if item.outcome == .deleting {
            let present = item.identity != nil && (try? CleanerFile.identity(at: URL(fileURLWithPath: item.originalPath))) == item.identity
            return Self(item: item, status: present ? .kept : .unconfirmed)
        }
        guard let original = validOriginal(item) else { return Self(item: item, status: .blocked) }
        do {
            return try CleanerFile.withDirectory(original.deletingLastPathComponent()) { target, directory in
                let parent = FileIdentity(directory)
                guard item.parent == nil || parent == item.parent else { return Self(item: item, status: .blocked) }
                let existing = try CleanerFile.attributes(in: target, name: original.lastPathComponent)
                if let existing, FileIdentity(existing) == item.identity { return Self(item: item, status: .restored) }
                let source = item.trashPath.isEmpty ? found : URL(fileURLWithPath: item.trashPath)
                guard let source else { return Self(item: item, status: .manual) }
                guard source.deletingLastPathComponent().path == trash.path,
                      source.path == source.standardizedFileURL.path,
                      !source.lastPathComponent.hasPrefix(".") || original.lastPathComponent.hasPrefix("."),
                      item.identity != nil || (item.outcome == nil && source.lastPathComponent == original.lastPathComponent)
                else { return Self(item: item, status: .blocked) }
                return try CleanerFile.withDirectory(trash) { fd, trashInfo in
                    guard trashInfo.st_uid == geteuid(), let info = try CleanerFile.attributes(in: fd, name: source.lastPathComponent)
                    else { return Self(item: item, status: existing == nil ? .missing : .occupied) }
                    let identity = FileIdentity(info)
                    guard sourceAllowed(info, app: CleanerScan.allowsApp(original)), info.st_dev == directory.st_dev,
                          item.identity == nil || identity == item.identity else { return Self(item: item, status: .changed) }
                    if existing != nil { return Self(item: item, status: .occupied, url: source) }
                    return Self(item: item, status: .ready, url: source, identity: identity, parent: parent, modified: info.st_ctimespec)
                }
            }
        } catch {
            return Self(item: item, status: .blocked)
        }
    }

    private static func sourceAllowed(_ info: stat, app: Bool) -> Bool {
        guard info.st_flags & UInt32(SF_RESTRICTED | SF_IMMUTABLE | UF_IMMUTABLE | SF_DATALESS | SF_FIRMLINK) == 0
        else { return false }
        let kind = info.st_mode & S_IFMT
        if app { return kind == S_IFDIR }
        return info.st_uid == geteuid() && (kind == S_IFDIR || (kind == S_IFREG && info.st_nlink == 1))
    }

    /// Pin both directories, recheck the exact reviewed object and require a
    /// no-replace rename even if another app recreates the target mid-restore.
    @concurrent
    func putBack() async throws {
        guard canRestore, let url, let identity, let parent, let modified,
              let original = Self.validOriginal(item), url.deletingLastPathComponent().path == Self.trash.path
        else { throw CleanerFile.Problem.unsafe }
        try CleanerFile.withDirectory(Self.trash) { source, folder in
            try CleanerFile.withDirectory(original.deletingLastPathComponent()) { target, directory in
                guard folder.st_uid == geteuid(), FileIdentity(directory) == parent,
                      try CleanerFile.attributes(in: target, name: original.lastPathComponent) == nil,
                      let info = try CleanerFile.attributes(in: source, name: url.lastPathComponent),
                      Self.sourceAllowed(info, app: CleanerScan.allowsApp(original)), FileIdentity(info) == identity,
                      info.st_ctimespec.tv_sec == modified.tv_sec, info.st_ctimespec.tv_nsec == modified.tv_nsec
                else { throw CleanerFile.Problem.changed }
                try Task.checkCancellation()
                guard renameatx_np(source, url.lastPathComponent, target, original.lastPathComponent, UInt32(RENAME_EXCL)) == 0
                else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            }
        }
    }
}

@MainActor
extension UpkeepStore {
    func putBack(_ record: UpdateRecord, selected: [TrashRecovery]) async -> [String: String] {
        let operation = OperationID.historyRestore(record.id)
        let blocked = ["": "Another operation is using these files. Try again when it finishes."]
        guard !isWorking(operation), !selected.isEmpty, selected.allSatisfy({ $0.canRestore && record.trashedItems?.contains($0.item) == true })
        else { return blocked }
        var targets = Set<MutationTarget>()
        for entry in selected {
            targets.insert(.applicationPath(entry.item.originalPath))
            if let id = entry.item.owner { targets.insert(.bundleIdentifier(id)) }
            if entry.item.cleanupSource == .project,
               let project = ProjectCache.match(URL(fileURLWithPath: entry.item.originalPath), library: dependencies.appDataLibrary) {
                targets.insert(.applicationPath(project.root.path))
            }
            if entry.item.cleanupSource == .developer,
               let cache = DeveloperCache.match(URL(fileURLWithPath: entry.item.originalPath), library: dependencies.appDataLibrary) {
                targets.formUnion(cache.targets)
            }
        }
        return await mutationCoordinator.withAccess(to: targets, otherwise: blocked) {
            updateExecutionState.activeOperations.insert(operation)
            defer { updateExecutionState.activeOperations.remove(operation) }
            var failures: [String: String] = [:]
            for entry in selected {
                do {
                    let url = URL(fileURLWithPath: entry.item.originalPath)
                    if !CleanerScan.allowsApp(url) {
                        let tools = entry.item.cleanupSource == .developer
                        let projects = entry.item.cleanupSource == .project
                        let running = try await dependencies.applicationLifecycle.runningApplications()
                            .includingHelpers(checkTools: tools, checkProjects: projects)
                        if projects {
                            guard let cache = ProjectCache.match(url, library: dependencies.appDataLibrary),
                                  cache.protection(running: running) == nil else { throw CleanerError.inUse }
                        }
                        if tools {
                            guard let cache = DeveloperCache.match(url, library: dependencies.appDataLibrary),
                                  // Reopening the chat is a reason to want these back.
                                  // The move itself never replaces a newer folder.
                                  cache.isScratch || cache.protection(running: running, library: dependencies.appDataLibrary) == nil
                            else { throw CleanerError.inUse }
                        }
                        // A reinstalled copy may have a different path. Its
                        // helpers can still be using these settings or caches.
                        if let id = entry.item.owner {
                            let copies = NSWorkspace.shared.urlsForApplications(withBundleIdentifier: id)
                            guard !running.usesAppData(identifier: id, path: nil),
                                  !copies.contains(where: { running.paths.contains($0.path) })
                            else { throw CleanerError.running }
                        }
                        if record.isUninstall, let originalApp = record.trashedItems?.first?.originalPath,
                           running.paths.contains(originalApp) { throw CleanerError.running }
                    }
                    try await entry.putBack()
                    if CleanerScan.allowsApp(url), let restored = await dependencies.applicationDiscovery.discover(at: url) {
                        apps = (apps.filter { $0.url.path != url.path } + [restored]).sorted {
                            $0.name.localizedStandardCompare($1.name) == .orderedAscending
                        }
                    }
                } catch { failures[entry.id] = error.localizedDescription }
            }
            updateHistory = await dependencies.history.records()
            return failures
        }
    }
}

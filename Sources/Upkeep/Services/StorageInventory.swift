import Darwin
import Foundation

/// A read-only size inventory. There is deliberately no conversion from a
/// StorageEntry to a cleanup item. Cleaner must do its own fresh discovery.
struct StorageInventory {
    typealias Progress = @MainActor @Sendable (String, Int, Int, Int) -> Void

    @concurrent
    static func scan(_ request: StorageRequest, progress: @escaping Progress) async throws -> StorageListing {
        switch request {
        case .overview:
            var rows = [StorageEntry]()
            var breakdowns: [StorageArea: StorageListing] = [:]
            var visited = 0
            for (index, area) in StorageArea.allCases.enumerated() {
                try Task.checkCancellation()
                await progress(area.title, index, StorageArea.allCases.count, visited)
                do {
                    var walk = SizeWalk()
                    defer { visited += walk.visited }
                    if area != .recovery { walk.capture = area }
                    walk.track(area.title, index, StorageArea.allCases.count, progress, offset: visited)
                    let row = try walk.measure(area.url, area: area, title: area.title)
                    rows.append(row)
                    if row.canInspect, !row.incomplete, walk.capture != nil {
                        var entries = walk.children
                        if area == .simulators {
                            entries = entries.filter { $0.folder && UUID(uuidString: $0.title) != nil }.map(deviceEntry)
                        }
                        let notices = walk.skippedChildren > 0 ? [skippedNotice(walk.skippedChildren)] : []
                        breakdowns[area] = listing(.directory(row), entries, notices: notices)
                    }
                } catch is CancellationError { throw CancellationError() }
                catch CleanerFile.Problem.missing {
                    rows.append(StorageEntry(url: area.url, title: area.title, area: area, identity: nil,
                                             bytes: 0, incomplete: false, folder: false))
                } catch {
                    rows.append(unavailable(area.url, area: area, title: area.title))
                }
            }
            var result = listing(request, rows)
            result.breakdowns = breakdowns
            return result
        case .directory(let entry):
            guard entry.canInspect, let expected = entry.identity else { throw CleanerFile.Problem.unsafe }
            return try await contents(request, folder: entry.url, identity: expected, progress: progress)
        case .folder(let url):
            let pin = try FileScanLocation.localFolder(url, in: AppDataLocator.defaultLibrary, excludingProjects: false)
            return try await contents(request, folder: url, identity: pin, progress: progress)
        case .temporary(let url):
            guard url.isFileURL, StorageRequest.temporaryFolder(url.path)?.path == url.path,
                  let pin = try CleanerFile.identity(at: url)
            else { throw CleanerFile.Problem.unsafe }
            return try await contents(request, folder: url, identity: pin, progress: progress)
        case .projects(let folder):
            return try await projects(folder, progress: progress)
        }
    }

    // Recheck the original private directory on drill-down and refresh too.
    // Never enumerate the shared temporary directory itself.
    private static func temporaryOwnerRoot(for folder: URL) throws -> FileIdentity {
        let base = StorageRequest.temporaryRoot
        // standardizedFileURL rewrites /private/tmp to /tmp on macOS.
        // Normalize dot segments only and keep the physical no-follow path.
        guard folder.isFileURL, folder.path == folder.standardized.path,
              folder.path.hasPrefix(base.path + "/"),
              let name = folder.pathComponents.dropFirst(base.pathComponents.count).first,
              let root = StorageRequest.temporaryFolder(name),
              let device = try CleanerFile.identity(at: base)?.device else { throw CleanerFile.Problem.unsafe }
        return try CleanerFile.withDirectory(root, listing: true) { fd, info in
            guard info.st_uid == geteuid(), info.st_dev == device, info.st_mode & 0o077 == 0,
                  SizeWalk.local(fd, info) else { throw CleanerFile.Problem.unsafe }
            return FileIdentity(info)
        }
    }

    private static func contents(_ request: StorageRequest, folder: URL, identity: FileIdentity,
                                 progress: @escaping Progress) async throws -> StorageListing {
        let temporaryRoot = request.isTemporary ? try temporaryOwnerRoot(for: folder) : nil
        let children = try CleanerFile.withDirectory(folder, listing: true) { fd, info in
            guard FileIdentity(info) == identity, SizeWalk.local(fd, info) else { throw CleanerFile.Problem.changed }
            if request.isTemporary && info.st_uid != geteuid() { throw CleanerFile.Problem.unsafe }
            return try CleanerFile.boundedNames(in: fd, limit: 10_000)
        }
        var rows = [StorageEntry]()
        var walk = SizeWalk()
        walk.onlyCurrentUser = request.isTemporary
        var skipped = 0
        for (index, name) in children.names.enumerated() {
            try Task.checkCancellation()
            if children.names.count <= 250 || index.isMultiple(of: 50) {
                await progress(request.title, index, children.names.count, walk.visited)
            }
            walk.track(request.title, index, children.names.count, progress)
            if walk.full { break }
            if request.area == .simulators && UUID(uuidString: name) == nil { continue }
            let child = folder.appendingPathComponent(name, isDirectory: false)
            do {
                var row = try walk.measure(child, area: request.area, title: name, parent: identity)
                if request.area == .simulators { row = deviceEntry(row) }
                rows.append(row)
            } catch is CancellationError { throw CancellationError() }
            catch CleanerFile.Problem.unsafe { skipped += 1 }
            catch CleanerFile.Problem.missing { skipped += 1 }
            catch { rows.append(unavailable(child, area: request.area, title: name)) }
        }
        guard try CleanerFile.identity(at: folder) == identity else { throw CleanerFile.Problem.changed }
        if let temporaryRoot, try temporaryOwnerRoot(for: folder) != temporaryRoot { throw CleanerFile.Problem.changed }
        var notices = [String]()
        if children.truncated || children.failure != nil || walk.full {
            notices.append("Partial listing. Choose a smaller folder to see more.")
        }
        if skipped > 0 { notices.append(skippedNotice(skipped)) }
        return listing(request, rows, notices: notices)
    }

    private static func skippedNotice(_ count: Int) -> String {
        "Skipped \(count.formatted()) linked, protected or unavailable \(count == 1 ? "entry" : "entries")."
    }

    private static func projects(_ folder: URL, progress: @escaping Progress) async throws -> StorageListing {
        let library = AppDataLocator.defaultLibrary
        let pin = try FileScanLocation.localFolder(folder, in: library, excludingProjects: false)
        var roots = [folder]
        var notices = [String]()
        if !ProjectCache.recognizes(folder, in: library) {
            let listing = try CleanerFile.withDirectory(folder, listing: true) { fd, info in
                guard FileIdentity(info) == pin else { throw CleanerFile.Problem.changed }
                return try CleanerFile.boundedNames(in: fd, limit: 250)
            }
            if listing.truncated { notices.append("Only 250 entries were checked. Choose a smaller project folder to see more.") }
            if listing.failure != nil { notices.append("Couldn’t finish listing projects. Choose an individual project to measure it.") }
            roots = listing.names.filter { !$0.hasPrefix(".") }.map { folder.appendingPathComponent($0, isDirectory: true) }
        }
        var rows = [StorageEntry]()
        let targets = [(".next/dev/server", "Next.js dev server"), (".next/dev/static", "Next.js dev assets"),
                       (".next/dev/cache", "Next.js dev cache"), (".next/cache", "Next.js cache"),
                       ("node_modules", "Installed dependencies"), (".turbo/cache", "Turborepo cache")]
        var visited = 0
        for (index, root) in roots.enumerated() {
            try Task.checkCancellation()
            guard ProjectCache.recognizes(root, in: library) else { continue }
            await progress(root.lastPathComponent, index, roots.count, visited)
            for (path, type) in targets {
                let url = root.appendingPathComponent(path, isDirectory: true)
                let title = "\(root.lastPathComponent) · \(type)"
                do {
                    var walk = SizeWalk()
                    defer { visited += walk.visited }
                    walk.track(title, index, roots.count, progress, offset: visited)
                    var entry = try walk.measure(url, area: nil, title: title)
                    guard entry.folder else { continue }
                    entry.detail = (url.path as NSString).abbreviatingWithTildeInPath
                    rows.append(entry)
                } catch is CancellationError { throw CancellationError() }
                catch CleanerFile.Problem.missing { continue }
                catch { rows.append(unavailable(url, area: nil, title: title)) }
            }
        }
        guard try CleanerFile.identity(at: folder) == pin else { throw CleanerFile.Problem.changed }
        return listing(.projects(folder), rows, notices: notices)
    }

    private static func listing(_ request: StorageRequest, _ rows: [StorageEntry], notices: [String] = []) -> StorageListing {
        var messages = notices
        if rows.contains(where: \.incomplete) {
            messages.append("Some items couldn’t be measured completely. A + marks a lower estimate.")
        }
        let entries = rows.sorted { lhs, rhs in
            if lhs.bytes != rhs.bytes { return (lhs.bytes ?? -1) > (rhs.bytes ?? -1) }
            return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
        }
        return StorageListing(request: request, entries: entries, notices: messages)
    }

    private static func unavailable(_ url: URL, area: StorageArea?, title: String) -> StorageEntry {
        StorageEntry(url: url, title: title, area: area, identity: nil, bytes: nil, incomplete: true, folder: false,
                     detail: "Check folder access or review in the owning app.")
    }

    /// Read only the simulator's device description, never its apps or settings.
    /// Recorded state is informational. Nothing depends on a device being idle.
    private struct Device: Decodable {
        let name: String
        let runtime: String?
        let state: Int?
        let UDID: String?
    }

    private static func deviceEntry(_ entry: StorageEntry) -> StorageEntry {
        let plist = entry.url.appendingPathComponent("device.plist")
        guard let data = try? CleanerFile.readReceipt(plist, limit: 256 * 1_024),
              let device = try? PropertyListDecoder().decode(Device.self, from: data),
              device.UDID?.lowercased() == entry.url.lastPathComponent.lowercased(), !device.name.isEmpty else { return entry }
        let state: StorageEntry.DeviceState = switch device.state {
        case 3: .booted
        case 1: .shutDown
        default: .unknown
        }
        let runtime = device.runtime?.split(separator: ".").last.map { value in
            let parts = value.split(separator: "-")
            let version = parts.dropFirst().prefix { $0.allSatisfy(\.isNumber) }.joined(separator: ".")
            return [parts.first.map(String.init), version.isEmpty ? nil : version].compactMap { $0 }.joined(separator: " ")
        }
        let status = state == .unknown ? "Check state in Xcode" : "Recorded as \(state.rawValue.lowercased())"
        return StorageEntry(url: entry.url, title: device.name, area: .simulators, identity: entry.identity,
                            bytes: entry.bytes, incomplete: entry.incomplete, folder: entry.folder,
                            detail: [runtime, status, String(entry.url.lastPathComponent.prefix(8))].compactMap { $0 }.joined(separator: " · "),
                            deviceState: state)
    }
}

/// Read allocated blocks, never file contents. Symlinks and mount points
/// cannot expand a walk. Memoize only multiply-linked files within one walk.
private struct SizeWalk {
    var onlyCurrentUser = false
    var capture: StorageArea?
    private(set) var children = [StorageEntry]()
    private(set) var skippedChildren = 0
    private var checkpoint: (@Sendable (Int) -> Void)?
    private static let limit = 1_000_000
    private var remaining = Self.limit
    var visited: Int { Self.limit - remaining }
    private var seen = Set<ino_t>()
    private var partial = false
    var full: Bool { remaining <= 0 }

    mutating func track(_ name: String, _ index: Int, _ total: Int, _ report: @escaping StorageInventory.Progress,
                        offset: Int = 0) {
        checkpoint = { entries in
            Task { @MainActor in report(name, index, total, offset + entries) }
        }
    }

    static func local(_ fd: Int32, _ info: stat) -> Bool {
        guard info.st_flags & UInt32(SF_DATALESS | SF_RESTRICTED | SF_FIRMLINK) == 0 else { return false }
        return fgetxattr(fd, "com.apple.file-provider-domain-id", nil, 0, 0, 0) < 0 && (errno == ENOATTR || errno == ENOTSUP)
    }

    mutating func measure(_ url: URL, area: StorageArea?, title: String, parent expected: FileIdentity? = nil) throws -> StorageEntry {
        partial = false
        return try CleanerFile.withDirectory(url.deletingLastPathComponent(), distinguishMissing: true) { fd, parent in
            guard expected == nil || FileIdentity(parent) == expected else { throw CleanerFile.Problem.changed }
            let name = url.lastPathComponent
            guard let info = try CleanerFile.attributes(in: fd, name: name) else { throw CleanerFile.Problem.missing }
            let bytes = try count(name, in: fd, info: info, device: parent.st_dev, depth: 0)
            return StorageEntry(url: url, title: title, area: area, identity: FileIdentity(info), bytes: bytes,
                                incomplete: partial, folder: info.st_mode & S_IFMT == S_IFDIR)
        }
    }

    private mutating func count(_ name: String, in parent: Int32, info: stat, device: dev_t, depth: Int) throws -> Int64 {
        remaining -= 1
        if visited.isMultiple(of: 10_000) { checkpoint?(visited) }
        if onlyCurrentUser && info.st_uid != geteuid() { throw CleanerFile.Problem.unsafe }
        guard info.st_dev == device, info.st_flags & UInt32(SF_RESTRICTED | SF_FIRMLINK | SF_DATALESS) == 0,
              depth < 64 else { throw CleanerFile.Problem.unsafe }
        let type = info.st_mode & S_IFMT
        if type == S_IFLNK { throw CleanerFile.Problem.unsafe }
        guard type == S_IFDIR || type == S_IFREG else { throw CleanerFile.Problem.unsafe }
        if type == S_IFREG, info.st_nlink > 1, !seen.insert(info.st_ino).inserted { return 0 }
        let allocation = info.st_blocks.multipliedReportingOverflow(by: 512)
        guard !allocation.overflow, allocation.partialValue >= 0 else { throw CleanerFile.Problem.large }
        var bytes = allocation.partialValue
        if type == S_IFREG { return bytes }
        try Task.checkCancellation()
        let fd = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw CleanerFile.Problem.unavailable }
        defer { close(fd) }
        var current = stat()
        guard fstat(fd, &current) == 0, FileIdentity(current) == FileIdentity(info), Self.local(fd, current)
        else { throw CleanerFile.Problem.unsafe }
        let listing = try CleanerFile.boundedNames(in: fd, limit: min(100_000, remaining))
        if listing.truncated || listing.failure != nil { partial = true }
        if depth == 0 && listing.names.count > 10_000 { capture = nil }
        for child in listing.names {
            if remaining <= 0 { partial = true; break }
            if remaining.isMultiple(of: 256) { try Task.checkCancellation() }
            do {
                guard let item = try CleanerFile.attributes(in: fd, name: child) else { partial = true; continue }
                // We intentionally exclude links, pipes and sockets from all estimates.
                let type = item.st_mode & S_IFMT
                if type != S_IFDIR && type != S_IFREG {
                    if depth == 0 { skippedChildren += 1 }
                    continue
                }
                let size = try count(child, in: fd, info: item, device: device, depth: depth + 1)
                if depth == 0, let area = capture {
                    let directory = type == S_IFDIR
                    children.append(StorageEntry(url: area.url.appendingPathComponent(child, isDirectory: directory),
                        title: child, area: area, identity: FileIdentity(item), bytes: size, incomplete: false, folder: directory))
                }
                let sum = bytes.addingReportingOverflow(size)
                guard !sum.overflow else { throw CleanerFile.Problem.large }
                bytes = sum.partialValue
            } catch is CancellationError { throw CancellationError() }
            catch { partial = true }
        }
        return bytes
    }
}

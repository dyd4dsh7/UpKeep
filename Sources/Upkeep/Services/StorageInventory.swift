import Darwin
import Foundation

/// A read-only size inventory. There is deliberately no conversion from a
/// StorageEntry to a cleanup item. Cleaner must do its own fresh discovery.
struct StorageInventory {
    typealias Progress = @MainActor @Sendable (String, Int, Int, Int) -> Void
    typealias MeasuredArea = @MainActor @Sendable (StorageEntry) -> Void

    @concurrent
    static func scan(_ request: StorageRequest, onArea: @escaping MeasuredArea = { _ in },
                     progress: @escaping Progress) async throws -> StorageListing {
        switch request {
        case .overview:
            return try await overview(progress, onArea: onArea)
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

    private struct Measurement: Sendable {
        let area: StorageArea
        let row: StorageEntry
        let breakdown: StorageListing?
        let visited: Int
    }

    @MainActor
    private final class OverviewProgress {
        var active = [StorageArea: Int]()
        var finished = 0
        var visited = 0

        func update(_ area: StorageArea, _ count: Int, _ progress: Progress) {
            guard let old = active[area], count >= old else { return }
            active[area] = count
            let areas = StorageArea.allCases
            let title = areas.filter { active[$0] != nil }.map(\.title).joined(separator: " · ")
            progress(title, finished, areas.count, visited + active.values.reduce(0, +))
        }
    }

    /// Only coordinate counters here. Independent, disjoint areas are walked
    /// off the main actor, with one worker on low power and at most two otherwise.
    @MainActor
    private static func overview(_ progress: @escaping Progress, onArea: MeasuredArea) async throws -> StorageListing {
        var pending = StorageArea.allCases.makeIterator()
        var rows = [StorageEntry]()
        var breakdowns = [StorageArea: StorageListing]()
        let status = OverviewProgress()
        let workers = ProcessInfo.processInfo.isLowPowerModeEnabled ? 1 : 2
        try await withThrowingTaskGroup(of: Measurement.self) { group in
            while true {
                try Task.checkCancellation()
                while status.active.count < workers, let area = pending.next() {
                    status.active[area] = 0
                    status.update(area, 0, progress)
                    group.addTask {
                        try await measure(area) { _, _, _, count in status.update(area, count, progress) }
                    }
                }
                guard let result = try await group.next() else { break }
                try Task.checkCancellation()
                status.active[result.area] = nil
                status.visited += result.visited
                status.finished += 1
                rows.append(result.row)
                breakdowns[result.area] = result.breakdown
                if result.row.identity != nil || result.row.incomplete { onArea(result.row) }
                if let next = status.active.first { status.update(next.key, next.value, progress) }
            }
        }
        var result = listing(.overview, rows)
        result.breakdowns = breakdowns
        return result
    }

    @concurrent
    private static func measure(_ area: StorageArea, progress: @escaping Progress) async throws -> Measurement {
        try Task.checkCancellation()
        var walk = SizeWalk()
        if area != .recovery { walk.capture = area }
        walk.track(area.title, 0, 1, progress)
        let row: StorageEntry
        do {
            let measured = try walk.measure(area.url, area: area, title: area.title)
            guard try CleanerFile.identity(at: area.url) == measured.identity else { throw CleanerFile.Problem.changed }
            row = measured
        } catch is CancellationError { throw CancellationError() }
        catch CleanerFile.Problem.missing {
            row = StorageEntry(url: area.url, title: area.title, area: area, identity: nil,
                               bytes: 0, incomplete: false, folder: false)
        } catch {
            row = unavailable(area.url, area: area, title: area.title)
        }
        try Task.checkCancellation()
        var breakdown: StorageListing?
        if row.canInspect, walk.capture != nil {
            var entries = walk.children
            if area == .simulators {
                entries = try entries.compactMap { item in
                    try Task.checkCancellation()
                    guard item.folder && UUID(uuidString: item.title) != nil else { return nil }
                    return deviceEntry(item)
                }
            }
            let notices = walk.skippedChildren > 0 ? [skippedNotice(walk.skippedChildren)] : []
            breakdown = listing(.directory(row), entries, notices: notices)
        }
        return Measurement(area: area, row: row, breakdown: breakdown, visited: walk.visited)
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
        let area = request.area
        let title = request.title
        let temporary = request.isTemporary
        var rows = [StorageEntry]()
        var walk = SizeWalk()
        if temporary { walk.requiredOwner = geteuid() }
        var skipped = 0
        let partial = try CleanerFile.withDirectory(folder, listing: true) { fd, info in
            guard FileIdentity(info) == identity, SizeWalk.local(fd, info) else { throw CleanerFile.Problem.changed }
            if temporary && info.st_uid != geteuid() { throw CleanerFile.Problem.unsafe }
            let children = try CleanerFile.boundedNames(in: fd, limit: 10_000)
            let total = children.names.count
            rows.reserveCapacity(total)
            var nextUpdate = ContinuousClock.now
            for (index, name) in children.names.enumerated() {
                try Task.checkCancellation()
                if walk.full { return true }
                if ContinuousClock.now >= nextUpdate {
                    walk.track(title, index, total, progress)
                    walk.reportProgress()
                    nextUpdate = .now + .milliseconds(100)
                }
                if area == .simulators && UUID(uuidString: name) == nil { continue }
                let child = folder.appendingPathComponent(name, isDirectory: false)
                do {
                    let row = try walk.measure(child, area: area, title: name, in: fd, device: info.st_dev)
                    if area == .simulators && !row.folder { continue }
                    rows.append(area == .simulators ? deviceEntry(row) : row)
                } catch is CancellationError { throw CancellationError() }
                catch CleanerFile.Problem.unsafe { skipped += 1 }
                catch CleanerFile.Problem.missing { skipped += 1 }
                catch { rows.append(unavailable(child, area: area, title: name)) }
            }
            return children.truncated || children.failure != nil || !SizeWalk.unchanged(fd, info)
        }
        try Task.checkCancellation()
        guard try CleanerFile.identity(at: folder) == identity else { throw CleanerFile.Problem.changed }
        if let temporaryRoot, try temporaryOwnerRoot(for: folder) != temporaryRoot { throw CleanerFile.Problem.changed }
        var notices = [String]()
        if partial { notices.append("Partial listing. Choose a smaller folder to see more.") }
        if skipped > 0 { notices.append(skippedNotice(skipped)) }
        var result = listing(request, rows, notices: notices)
        // Resolve the shortcut once off the main thread. Both destination
        // scans still revalidate the folder when the user starts them.
        if area == nil && !temporary {
            let library = AppDataLocator.defaultLibrary
            if ProjectCache.recognizes(folder, in: library) {
                result.folderAction = .projectOutput
            } else if let pin = try? FileScanLocation.pin(folder, in: library, includeSubfolders: false),
                      pin.identity == identity {
                result.folderAction = .largeFiles
            }
        }
        return result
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

    fileprivate static func unavailable(_ url: URL, area: StorageArea?, title: String) -> StorageEntry {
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
    var requiredOwner: uid_t?
    var capture: StorageArea?
    private(set) var children = [StorageEntry]()
    private(set) var skippedChildren = 0
    private var checkpoint: (@Sendable (Int) -> Void)?
    private static let limit = 1_000_000
    private var remaining = Self.limit
    var visited: Int { Self.limit - remaining }
    private var seen = Set<ino_t>()
    private var partial = false
    // Nested enumeration holds the parent's buffer until its callback
    // returns. Siblings can safely reuse the slot for their depth.
    private var batches = [DirectoryBatch]()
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

    func reportProgress() { checkpoint?(visited) }

    static func unchanged(_ fd: Int32, _ original: stat) -> Bool {
        var now = stat()
        return fstat(fd, &now) == 0 && FileIdentity(now) == FileIdentity(original)
            && now.st_ctimespec.tv_sec == original.st_ctimespec.tv_sec
            && now.st_ctimespec.tv_nsec == original.st_ctimespec.tv_nsec
    }

    mutating func measure(_ url: URL, area: StorageArea?, title: String) throws -> StorageEntry {
        try CleanerFile.withDirectory(url.deletingLastPathComponent(), distinguishMissing: true) { fd, parent in
            try measure(url, area: area, title: title, in: fd, device: parent.st_dev)
        }
    }

    mutating func measure(_ url: URL, area: StorageArea?, title: String, in fd: Int32, device: dev_t) throws -> StorageEntry {
        partial = false
        try recordVisit()
        let name = url.lastPathComponent
        guard let info = try CleanerFile.attributes(in: fd, name: name) else { throw CleanerFile.Problem.missing }
        let bytes = try count(name, in: fd, info: info, device: device, depth: 0)
        return StorageEntry(url: url, title: title, area: area, identity: FileIdentity(info), bytes: bytes,
                            incomplete: partial, folder: info.st_mode & S_IFMT == S_IFDIR)
    }

    // A link, vanished name or denied entry consumes the same scan budget
    // as a readable file. Charge once, before the metadata lookup.
    private mutating func recordVisit() throws {
        guard !full else { throw CleanerFile.Problem.large }
        remaining -= 1
        if visited.isMultiple(of: 10_000) { reportProgress() }
    }

    private func validate(owner: uid_t, flags: UInt32, device: dev_t, expected: dev_t, depth: Int) throws {
        guard (requiredOwner == nil || owner == requiredOwner), device == expected,
              flags & UInt32(SF_RESTRICTED | SF_FIRMLINK | SF_DATALESS) == 0,
              depth < 64 else { throw CleanerFile.Problem.unsafe }
    }

    private mutating func allocated(_ bytes: Int64, inode: ino_t, links: UInt32) throws -> Int64 {
        guard bytes >= 0 else { throw CleanerFile.Problem.large }
        if links > 1, !seen.insert(inode).inserted { return 0 }
        return bytes
    }

    private mutating func count(_ name: String, in parent: Int32, info: stat, device: dev_t, depth: Int) throws -> Int64 {
        try validate(owner: info.st_uid, flags: info.st_flags, device: info.st_dev, expected: device, depth: depth)
        let type = info.st_mode & S_IFMT
        if type == S_IFDIR { return try directory(name, in: parent, expected: FileIdentity(info), depth: depth) }
        guard type == S_IFREG else { throw CleanerFile.Problem.unsafe }
        let allocation = info.st_blocks.multipliedReportingOverflow(by: 512)
        guard !allocation.overflow else { throw CleanerFile.Problem.large }
        return try allocated(allocation.partialValue, inode: info.st_ino, links: UInt32(info.st_nlink))
    }

    private mutating func directory(_ name: String, in parent: Int32, expected: FileIdentity, depth: Int) throws -> Int64 {
        try Task.checkCancellation()
        let fd = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw CleanerFile.Problem.unavailable }
        defer { close(fd) }
        var current = stat()
        guard fstat(fd, &current) == 0, FileIdentity(current) == expected, Self.local(fd, current),
              requiredOwner == nil || current.st_uid == requiredOwner else { throw CleanerFile.Problem.unsafe }
        let device = current.st_dev
        let allocation = current.st_blocks.multipliedReportingOverflow(by: 512)
        guard !allocation.overflow, allocation.partialValue >= 0 else { throw CleanerFile.Problem.large }
        var bytes = allocation.partialValue

        let limit = min(100_000, remaining)
        if depth == 0, let area = capture {
            // Keep the names and identities for one level of drill-down.
            let listing = try CleanerFile.boundedNames(in: fd, limit: limit)
            if listing.names.count > 10_000 || listing.truncated || listing.failure != nil { capture = nil }
            if listing.truncated || listing.failure != nil { partial = true }
            for child in listing.names {
                if full { capture = nil; partial = true; break }
                try Task.checkCancellation()
                try add(.inspect(child), to: &bytes, in: fd, device: device, depth: 1, capturing: capture == nil ? nil : area)
            }
        } else {
            while batches.count <= depth { batches.append(DirectoryBatch()) }
            let before = visited
            do {
                let complete = try StorageDirectory.enumerate(fd, using: batches[depth], limit: limit) { entry in
                    guard !full else { return false }
                    try add(entry, to: &bytes, in: fd, device: device, depth: depth + 1, capturing: nil)
                    return true
                }
                if !complete { partial = true }
            } catch let error as CleanerFile.Problem where visited > before && (error == .unavailable || error == .denied) {
                // An interrupted listing still has a measured lower bound.
                // If nothing was read, keep reporting the folder as unavailable.
                partial = true
            }
        }
        if !Self.unchanged(fd, current) {
            partial = true
            if depth == 0 { capture = nil }
        }
        return bytes
    }

    private mutating func add(_ entry: StorageDirectory.Entry, to bytes: inout Int64, in fd: Int32,
                              device: dev_t, depth: Int, capturing area: StorageArea?) throws {
        try recordVisit()
        do {
            let size: Int64
            switch entry {
            case let .file(volume, owner, flags, inode, links, allocation):
                try validate(owner: owner, flags: flags, device: volume, expected: device, depth: depth)
                size = try allocated(allocation, inode: inode, links: links)
            case let .directory(name, identity, owner, flags):
                try validate(owner: owner, flags: flags, device: identity.device, expected: device, depth: depth)
                size = try directory(name, in: fd, expected: identity, depth: depth)
            case .inspect(let name):
                guard let item = try CleanerFile.attributes(in: fd, name: name) else { throw CleanerFile.Problem.missing }
                let type = item.st_mode & S_IFMT
                guard type == S_IFDIR || type == S_IFREG else {
                    if area != nil { skippedChildren += 1 }
                    return
                }
                let earlierPartial = partial
                if area != nil { partial = false }
                size = try count(name, in: fd, info: item, device: device, depth: depth)
                if let area {
                    let directory = type == S_IFDIR
                    children.append(StorageEntry(url: area.url.appendingPathComponent(name, isDirectory: directory),
                        title: name, area: area, identity: FileIdentity(item), bytes: size, incomplete: partial, folder: directory))
                    partial = earlierPartial || partial
                }
            }
            let sum = bytes.addingReportingOverflow(size)
            guard !sum.overflow else { partial = true; return }
            bytes = sum.partialValue
        } catch is CancellationError { throw CancellationError() }
        catch {
            partial = true
            guard let area, case .inspect(let name) = entry else { return }
            switch error {
            case CleanerFile.Problem.missing, CleanerFile.Problem.unsafe:
                skippedChildren += 1
            default:
                let url = area.url.appendingPathComponent(name, isDirectory: false)
                children.append(StorageInventory.unavailable(url, area: area, title: name))
            }
        }
    }
}

import CryptoKit
import Darwin
import Foundation

/// Only groups that would exceed the automatic read budget land here.
/// They cannot enter a cleanup request until a separate comparison succeeds.
struct DuplicateComparison: Identifiable, Sendable {
    let files: [DownloadKeeper]
    let location: FileScanLocation
    let groups: Set<CleanupGroup>
    let rules: DownloadRules
    var id: Int64 { files.first?.file.logicalSize ?? 0 }
    var bytes: Int64 { RecoveryStorage.boundedSum(files.map { $0.file.logicalSize }) }

    @concurrent
    func run(progress: @escaping @Sendable (Int64) -> Void) async throws -> [AppDataLocator.Item] {
        let preferences = CleanerExclusions.saved
        guard id > 0, id <= Int64.max / Int64(max(1, files.count)),
              files.allSatisfy({ $0.file.logicalSize == id && !preferences.excludes($0.url) })
        else { throw CleanerFile.Problem.changed }
        let scan = DownloadScan(library: AppDataLocator.defaultLibrary, rules: rules)
        return try scan.compare(self, progress: progress)
    }
}

/// Opt-in, one chosen folder and optionally its immediate subfolders.
/// Only compare contents when the separate exact-copy scan is enabled.
struct DownloadScan {
    let library: URL
    var rules = DownloadRules()
    private var root: URL { rules.root(in: library) }

    private static let installers: Set<String> = ["dmg", "pkg", "xip"]
    private static let archives: Set<String> = ["zip", "7z", "rar", "tar", "gz", "bz2", "bz", "xz", "tgz", "zst", "tbz2", "txz"]

    private static func largeType(_ ext: String) -> DownloadRules.LargeFileType? {
        switch ext {
        case "mov", "mp4", "webm", "mkv", "m4v", "avi", "mpeg", "mpg", "wmv": .video
        case "wav", "m4a", "mp3", "flac", "m4b", "aiff", "m4p", "ogg", "aac": .audio
        case "jpg", "jpeg", "heic", "png", "webp", "tiff", "tif", "avif": .images
        case "pdf", "docx", "pptx", "xlsx", "key", "numbers", "pages": .documents
        default: ext == "iso" || archives.contains(ext) ? .archives : nil
        }
    }

    func allows(_ url: URL, source: CleanupSource, location: FileScanLocation?) -> Bool {
        guard Self.matches(url, source: source) else { return false }
        if let location { return location.allows(url, in: library) }
        // Older receipts only ever covered direct children of Downloads.
        return [.installer, .largeFile, .duplicate].contains(source)
            && url.deletingLastPathComponent().path == DownloadRules().root(in: library).path
    }

    private static func matches(_ url: URL, source: CleanupSource) -> Bool {
        let ext = url.pathExtension.lowercased()
        let name = url.lastPathComponent
        guard !name.hasPrefix("."), !name.contains(where: \.isNewline), !FileScanLocation.isBackupName(name)
        else { return false }
        switch source {
        case .installer: return Self.installers.contains(ext)
        case .largeFile: return largeType(ext) != nil
        case .duplicate: return installers.contains(ext) || largeType(ext) != nil
        case .archive: return archives.contains(ext)
        case .partialDownload:
            guard ext == "crdownload" || ext == "part" else { return false }
            let original = url.deletingPathExtension().pathExtension.lowercased()
            return installers.contains(original) || largeType(original) != nil
        case .screenCapture:
            guard ["png", "jpg", "jpeg", "heic", "tiff", "mov", "mp4"].contains(ext) else { return false }
            return url.deletingPathExtension().lastPathComponent.wholeMatch(
                of: /(?:Screenshot|Screen Shot|Screen Recording) [0-9]{4}-[0-9]{2}-[0-9]{2} at [0-9]{1,2}\.[0-9]{2}\.[0-9]{2}(?:\s?[AP]M)?(?: \([0-9]+\)| [0-9]+)?/
            ) != nil
        default: return false
        }
    }

    private func requestedType(_ url: URL, as source: CleanupSource) -> Bool {
        if source == .largeFile, rules.largeFileType != .all {
            guard Self.largeType(url.pathExtension.lowercased()) == rules.largeFileType else { return false }
        }
        return Self.matches(url, source: source)
    }

    private func eligible(_ entry: DownloadKeeper, as source: CleanupSource) -> Bool {
        guard requestedType(entry.url, as: source), !entry.file.isDirectory, rules.includes(entry.file),
              entry.file.bytes > 0 else { return false }
        switch source {
        case .installer, .archive, .screenCapture: return true
        case .partialDownload: return entry.file.lastChange.timeIntervalSinceNow <= -Double(rules.partialDays) * 86_400
        case .largeFile: return entry.file.logicalSize >= rules.size.bytes
        case .duplicate: return entry.file.logicalSize >= rules.duplicateSize.bytes
        default: return false
        }
    }

    private static let categories: [(CleanupGroup, CleanupSource)] = [
        (.installers, .installer), (.partials, .partialDownload), (.captures, .screenCapture),
        (.archives, .archive), (.downloads, .largeFile)
    ]

    private static func localFile(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isAliasFileKey, .isUbiquitousItemKey]) else { return false }
        return values.isAliasFile == false && values.isUbiquitousItem != true
    }

    func append(groups: Set<CleanupGroup>, to result: inout CleanupScan, progress: CleanerScan.Progress) async throws {
        var summary = FileScanSummary(folder: root)
        let initialCount = result.items.count
        defer {
            summary.matches = result.items.count - initialCount
            result.fileSummary = summary
        }
        let requested = Self.categories.filter { groups.contains($0.0) }.map(\.1)
        let sources = groups.contains(.duplicates) ? requested + [.duplicate] : requested
        let preferences = result.exclusions
        guard !preferences.excludes(root) else {
            summary.excludedByUser += 1
            return
        }
        let location: FileScanLocation
        do {
            location = try FileScanLocation.pin(root, in: library, includeSubfolders: rules.includeSubfolders)
        } catch let restriction as FileScanLocation.Restriction {
            result.warnings.append(restriction.guidance(for: root))
            return
        } catch CleanerFile.Problem.unsafe {
            result.warnings.append("Choose a local folder outside apps, projects, backups and cloud storage. The selected folder was skipped.")
            return
        } catch {
            summary.needsFolderAccess = (error as? CleanerFile.Problem) == .denied
            result.warnings.append("Couldn’t read \(root.lastPathComponent). Check Files & Folders in System Settings or choose a different folder.")
            return
        }

        var files = [DownloadKeeper]()
        var folders = [(root, location.identity)]
        var remaining = 10_000
        var index = 0
        var entryLimit = false
        var folderLimit = false
        var lastFolder = root.lastPathComponent
        while index < folders.count {
            try Task.checkCancellation()
            let (folder, identity) = folders[index]
            if remaining == 0 { entryLimit = true; break }
            if index > 0 { await progress("Checking subfolder \(index) of \(folders.count - 1)…") }
            defer { index += 1 }
            let initialFiles = files.count
            do {
                try CleanerFile.withDirectory(folder, listing: true) { fd, info in
                    guard FileIdentity(info) == identity else { throw CleanerFile.Problem.changed }
                    let listing = try CleanerFile.boundedNames(in: fd, limit: remaining)
                    lastFolder = folder.lastPathComponent
                    remaining -= listing.names.count
                    if listing.truncated { entryLimit = true }
                    if let failure = listing.failure {
                        summary.incomplete = true
                        if failure == .denied { summary.needsFolderAccess = true }
                        if result.warnings.count < 12 {
                            result.warnings.append("Couldn’t finish listing \(lastFolder). Kept the files checked before the interruption.")
                        }
                    }
                    summary.foldersChecked += 1
                    for name in listing.names where !name.hasPrefix(".") {
                        try Task.checkCancellation()
                        let url = folder.appendingPathComponent(name, isDirectory: false)
                        if preferences.excludes(url) { summary.excludedByUser += 1; continue }
                        let attributes: stat
                        do {
                            guard let value = try CleanerFile.attributes(in: fd, name: name) else { continue }
                            attributes = value
                        } catch {
                            summary.unreadable += 1
                            if case CleanerFile.Problem.denied = error { summary.needsFolderAccess = true }
                            continue
                        }
                        if attributes.st_mode & S_IFMT == S_IFDIR && index == 0 && rules.includeSubfolders {
                            let child = folder.appendingPathComponent(name, isDirectory: true)
                            let pin: FileScanLocation
                            do {
                                pin = try FileScanLocation.pin(child, in: library, includeSubfolders: false)
                                guard pin.identity == FileIdentity(attributes) else { throw CleanerFile.Problem.changed }
                            } catch {
                                summary.foldersSkipped += 1
                                if case FileScanLocation.Restriction.project = error, !groups.contains(.projects),
                                   ProjectCache.recognizes(child, in: library) { summary.skippedProjects += 1 }
                                switch error {
                                case FileScanLocation.Restriction.cloud, FileScanLocation.Restriction.project,
                                     CleanerFile.Problem.unsafe: break
                                case CleanerFile.Problem.denied: summary.unreadable += 1; summary.needsFolderAccess = true
                                default: summary.unreadable += 1
                                }
                                continue
                            }
                            guard folders.count <= 100 else {
                                folderLimit = true
                                summary.foldersSkipped += 1
                                continue
                            }
                            folders.append((child, pin.identity))
                            continue
                        }
                        guard attributes.st_mode & S_IFMT == S_IFREG else { continue }
                        summary.filesChecked += 1
                        guard sources.contains(where: { requestedType(url, as: $0) }) else {
                            summary.otherTypes += 1
                            continue
                        }
                        let file: CleanerFile
                        do { file = try CleanerFile.read(name, in: fd, parent: info, regularFileOnly: true) }
                        catch is CancellationError { throw CancellationError() }
                        catch CleanerFile.Problem.unsafe { summary.excluded += 1; continue }
                        catch {
                            summary.unreadable += 1
                            if case CleanerFile.Problem.denied = error { summary.needsFolderAccess = true }
                            continue
                        }
                        guard file.parent == identity, file.identity == FileIdentity(attributes),
                              file.bytes > 0, Self.localFile(url) else { summary.excluded += 1; continue }
                        let entry = DownloadKeeper(url: url, file: file)
                        guard sources.contains(where: { eligible(entry, as: $0) }) else {
                            if !rules.includes(file) || Self.matches(url, source: .partialDownload) {
                                summary.tooRecent += 1
                            } else { summary.belowMinimum += 1 }
                            continue
                        }
                        files.append(entry)
                    }
                }
                guard try CleanerFile.identity(at: folder) == identity else { throw CleanerFile.Problem.changed }
            } catch is CancellationError { throw CancellationError() }
            catch {
                files.removeLast(files.count - initialFiles)
                summary.incomplete = true
                summary.foldersSkipped += 1
                if case CleanerFile.Problem.denied = error { summary.needsFolderAccess = true }
                if result.warnings.count < 12 {
                    result.warnings.append("Couldn’t finish \(folder.lastPathComponent). Check Files & Folders access or choose a different folder.")
                }
            }
        }
        if entryLimit {
            result.warnings.append("Reached 10,000 entries while scanning \(lastFolder). Choose a smaller folder to see more.")
        }
        if folderLimit {
            result.warnings.append("Reached 100 subfolders in \(root.lastPathComponent). Scan the remaining folders separately.")
        }
        if summary.unreadable > 0 {
            result.warnings.append("Some entries changed or couldn’t be read. Their contents were skipped.")
        }
        summary.incomplete = summary.incomplete || entryLimit || folderLimit || summary.unreadable > 0
        guard (try? FileScanLocation.pin(root, in: library, includeSubfolders: rules.includeSubfolders)) == location else {
            summary.incomplete = true
            result.warnings.append("The selected folder changed. Scan again to review it.")
            return
        }

        var reserved = Set<String>()
        if groups.contains(.duplicates) {
            let possible = files.filter { eligible($0, as: .duplicate) }
            // Even a single visible candidate may have an unseen twin. If
            // coverage is partial it must not fall through to another group.
            if summary.incomplete {
                reserved.formUnion(possible.map { $0.url.path })
                summary.heldForComparison = possible.count
            }
            let bySize = Dictionary(grouping: summary.incomplete ? [] : possible, by: { $0.file.logicalSize })
            var budget: Int64 = 8_000_000_000
            let count = bySize.values.reduce(0) { $0 + ($1.count > 1 ? $1.count : 0) }
            var compared = 0
            var buffer = [UInt8]()
            var nextUpdate = ContinuousClock.now
            for (size, matches) in bySize.sorted(by: { $0.key < $1.key }) where matches.count > 1 {
                try Task.checkCancellation()
                // Unverified groups never fall through to Large files or Archives.
                reserved.formUnion(matches.map { $0.url.path })
                let batch = DuplicateComparison(files: matches.sorted(by: Self.oldestFirst), location: location,
                                                groups: groups, rules: rules)
                guard size <= budget / Int64(matches.count) else {
                    result.comparisons.append(batch)
                    continue
                }
                budget -= size * Int64(matches.count)
                if .now >= nextUpdate {
                    await progress("Comparing files \(compared + 1)–\(compared + matches.count) of \(count)…")
                    nextUpdate = .now + .milliseconds(100)
                }
                compared += matches.count
                do {
                    let verified = try compare(batch, buffer: &buffer)
                    result.items += verified
                    summary.withoutCopy += matches.count - verified.count - Set(verified.compactMap { $0.keeper?.url.path }).count
                } catch is CancellationError { throw CancellationError() }
                catch { summary.heldForComparison += matches.count }
            }
            if summary.heldForComparison > 0 {
                result.warnings.append("Unverified copies were kept out of cleanup. Scan the complete folder or choose a smaller one.")
            }
            result.comparisons.reverse()
        }
        for file in files where !reserved.contains(file.url.path) {
            try Task.checkCancellation()
            if let candidate = ordinaryItem(file, requested: requested, location: location) {
                result.items.append(candidate)
            } else { summary.withoutCopy += 1 }
        }
    }

    private func ordinaryItem(_ file: DownloadKeeper, requested: [CleanupSource],
                              location: FileScanLocation) -> AppDataLocator.Item? {
        guard let source = requested.first(where: { eligible(file, as: $0) }) else { return nil }
        var candidate = item(file, location: location, source: source)
        if source == .partialDownload {
            do { try CleanerFile.checkClosed(file.url) }
            catch {
                candidate.protection = error.localizedDescription
                if case CleanerError.inUse = error { candidate.lock = .active }
            }
        }
        return candidate
    }

    /// Compare the complete size group before releasing any of its members.
    /// Reserve one copy for each distinct digest across all file categories.
    func compare(_ batch: DuplicateComparison, progress: ((Int64) -> Void)? = nil) throws -> [AppDataLocator.Item] {
        var buffer = [UInt8]()
        return try compare(batch, buffer: &buffer, progress: progress)
    }

    private func compare(_ batch: DuplicateComparison, buffer: inout [UInt8],
                         progress: ((Int64) -> Void)? = nil) throws -> [AppDataLocator.Item] {
        guard batch.rules == rules, batch.location.path == root.path, batch.files.count > 1 else {
            throw CleanerFile.Problem.changed
        }
        var originals: [SHA256.Digest: DownloadKeeper] = [:]
        var copies = [AppDataLocator.Item]()
        var keepers = Set<String>()
        var finished: Int64 = 0
        var parents = Set<String>()
        for file in batch.files {
            try Task.checkCancellation()
            let parent = file.url.deletingLastPathComponent().path
            if parents.insert(parent).inserted, !batch.location.allows(file.url, in: library) {
                throw CleanerFile.Problem.changed
            }
            guard eligible(file, as: .duplicate), Self.localFile(file.url) else { throw CleanerFile.Problem.changed }
            let hash = try digest(file, buffer: &buffer) { bytes in progress?(finished + bytes) }
            if let keeper = originals[hash] {
                keepers.insert(keeper.url.path)
                copies.append(item(file, location: batch.location, source: .duplicate, keeper: keeper))
            } else { originals[hash] = file }
            finished += file.file.logicalSize
        }
        for file in batch.files {
            try Task.checkCancellation()
            try file.file.checkRoot(file.url)
        }
        let requested = Self.categories.filter { batch.groups.contains($0.0) }.map(\.1)
        for file in originals.values where !keepers.contains(file.url.path) {
            if let candidate = ordinaryItem(file, requested: requested, location: batch.location) { copies.append(candidate) }
        }
        return copies
    }

    private static func oldestFirst(_ lhs: DownloadKeeper, _ rhs: DownloadKeeper) -> Bool {
        if lhs.file.identity.birth != rhs.file.identity.birth { return lhs.file.identity.birth < rhs.file.identity.birth }
        if lhs.file.identity.nanoseconds != rhs.file.identity.nanoseconds {
            return lhs.file.identity.nanoseconds < rhs.file.identity.nanoseconds
        }
        return lhs.url.path.localizedStandardCompare(rhs.url.path) == .orderedAscending
    }

    fileprivate func item(_ entry: DownloadKeeper, location: FileScanLocation, source: CleanupSource,
                          keeper: DownloadKeeper? = nil) -> AppDataLocator.Item {
        let owner = AppDataLocator.Owner(name: entry.url.lastPathComponent, identifier: "", appPath: nil)
        return AppDataLocator.Item(url: entry.url, kind: .cache, owner: owner, file: entry.file,
                                   protection: nil, source: source, keeper: keeper, downloadRules: rules, fileLocation: location)
    }

    func verify(_ item: AppDataLocator.Item) throws {
        guard let file = item.file else { throw CleanerFile.Problem.missing }
        let chosen = DownloadKeeper(url: item.url, file: file)
        guard let location = item.fileLocation, location.path == root.path,
              location.includeSubfolders == rules.includeSubfolders, location.allows(item.url, in: library),
              item.downloadRules == rules, Self.localFile(item.url), eligible(chosen, as: item.source)
        else { throw CleanerFile.Problem.unsafe }
        if item.source == .duplicate {
            var buffer = [UInt8]()
            guard let keeper = item.keeper, keeper.file.identity != file.identity,
                  location.allows(keeper.url, in: library), Self.localFile(keeper.url),
                  eligible(keeper, as: .duplicate), keeper.file.logicalSize == file.logicalSize,
                  try digest(chosen, buffer: &buffer) == digest(keeper, buffer: &buffer) else { throw CleanerFile.Problem.changed }
        }
        try CleanerFile.checkClosed(item.url)
    }

    // Read bounded chunks from a pinned descriptor only for potential matches.
    // Check metadata at both ends, including after the final read.
    private func digest(_ entry: DownloadKeeper, buffer: inout [UInt8], progress: ((Int64) -> Void)? = nil) throws -> SHA256.Digest {
        try entry.file.checkRoot(entry.url)
        let fd = open(entry.url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK)
        guard fd >= 0 else { throw CleanerFile.Problem.unavailable }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, FileIdentity(info) == entry.file.identity, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == geteuid(),
              info.st_nlink == 1, info.st_size == entry.file.logicalSize, info.st_flags & UInt32(SF_DATALESS) == 0
        else { throw CleanerFile.Problem.changed }
        // A data-fork match alone cannot establish an exact copy of a file with a resource fork.
        let resourceBytes = fgetxattr(fd, "com.apple.ResourceFork", nil, 0, 0, 0)
        guard resourceBytes == 0 || (resourceBytes < 0 && errno == ENOATTR) else { throw CleanerFile.Problem.unsafe }
        var hash = SHA256()
        if buffer.isEmpty { buffer = [UInt8](repeating: 0, count: 1024 * 1024) }
        var remaining = info.st_size
        while remaining > 0 {
            try Task.checkCancellation()
            let count = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, min($0.count, Int(remaining))) }
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { throw CleanerFile.Problem.changed }
            buffer.withUnsafeBytes { hash.update(bufferPointer: UnsafeRawBufferPointer(rebasing: $0[..<count])) }
            remaining -= Int64(count)
            if remaining == 0 || (info.st_size - remaining).isMultiple(of: 32 * 1_024 * 1_024) {
                progress?(info.st_size - remaining)
            }
        }
        try entry.file.checkRoot(entry.url)
        return hash.finalize()
    }
}

extension CleanupScan {
    /// Reserve the chosen copy everywhere in this scan. A previous selection
    /// never transfers to the old keeper, even if a filter hides the change.
    mutating func keepCopy(_ item: AppDataLocator.Item, selection: inout Set<String>) {
        guard item.source == .duplicate, item.selectable, let old = item.keeper, let file = item.file,
              let index = items.firstIndex(of: item), let rules = item.downloadRules, let location = item.fileLocation,
              !items.contains(where: { $0.id == old.url.path }) else { return }
        let keep = DownloadKeeper(url: item.url, file: file)
        for i in items.indices where items[i].keeper == old {
            selection.remove(items[i].id)
            items[i].keeper = keep
        }
        selection.remove(old.url.path)
        items[index] = DownloadScan(library: AppDataLocator.defaultLibrary, rules: rules)
            .item(old, location: location, source: .duplicate, keeper: keep)
    }
}

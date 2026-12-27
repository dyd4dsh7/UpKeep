import Darwin
import Foundation

/// An on-disk object, independent of its name. Birth time also guards against
/// an inode being reused after the original object has been removed.
struct FileIdentity: Codable, Hashable, Sendable {
    let device: dev_t
    let inode: ino_t
    let birth: Int
    let nanoseconds: Int

    init(_ info: stat) {
        self.init(device: info.st_dev, inode: info.st_ino, created: info.st_birthtimespec)
    }

    init(device: dev_t, inode: ino_t, created: timespec) {
        self.device = device
        self.inode = inode
        birth = created.tv_sec
        nanoseconds = created.tv_nsec
    }
}

/// Snapshot a local item without opening file contents. A folder is a single
/// reviewable unit. If any child is unsafe or unreadable, protect the whole unit.
struct CleanerFile: Equatable, Sendable {
    let identity: FileIdentity
    let parent: FileIdentity
    let bytes: Int64
    /// The part of `bytes` that clones elsewhere on the disk also use. Only a
    /// scan measures it, and it can change without this item changing.
    let sharedBytes: Int64
    let logicalSize: Int64
    let count: Int
    let modified: Date
    let lastChange: Date
    let isDirectory: Bool
    /// A Git repository sits somewhere inside, with or without unpushed work.
    let hasRepository: Bool
    private let changedAt: Int
    private let changedNS: Int
    private let revision: Int

    /// What the disk gets back if only this item goes.
    var freedBytes: Int64 { bytes - sharedBytes }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.identity == rhs.identity && lhs.parent == rhs.parent && lhs.bytes == rhs.bytes
            && lhs.logicalSize == rhs.logicalSize && lhs.count == rhs.count
            && lhs.modified == rhs.modified && lhs.lastChange == rhs.lastChange && lhs.isDirectory == rhs.isDirectory
            && lhs.changedAt == rhs.changedAt && lhs.changedNS == rhs.changedNS && lhs.revision == rhs.revision
    }

    enum Problem: String, Error, LocalizedError {
        case missing = "No longer in its original location."
        case unsafe = "Contains a link, shared file, special item or protected location."
        case unexpected = "Contains files outside the expected cache format. Review the folder in Finder."
        case unavailable = "Couldn’t read all the metadata. This item will be kept."
        case denied = "macOS denied access. Review folder permissions in Finder or Files & Folders in System Settings, then scan again."
        case changed = "Changed since review. Scan again to review the current item."
        case large = "Too many entries to check safely. Review this folder in Finder."
        var errorDescription: String? { rawValue }
        static var readFailure: Self { errno == EACCES || errno == EPERM ? .denied : .unavailable }
    }

    static func withDirectory<T>(_ url: URL, listing: Bool = false, distinguishMissing: Bool = false,
                                 _ body: (Int32, stat) throws -> T) throws -> T {
        // Looking up an exact child needs search permission only. In particular,
        // checking a recorded Trash path should not ask to list all of Trash.
        let mode = listing ? O_RDONLY | O_DIRECTORY : O_SEARCH
        let fd = open(url.path, mode | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else {
            if distinguishMissing && (errno == ENOENT || errno == ENOTDIR) { throw Problem.missing }
            throw errno == ELOOP ? Problem.unsafe : Problem.readFailure
        }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw Problem.unavailable }
        return try body(fd, info)
    }

    static func isComponent(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.utf8.contains(0x2f) && !name.utf8.contains(0)
    }

    static func attributes(in parent: Int32, name: String) throws -> stat? {
        guard isComponent(name) else { throw Problem.unsafe }
        var info = stat()
        if fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0 { return info }
        if errno == ENOENT { return nil }
        throw Problem.readFailure
    }

    /// Never use fileExists to decide that a missing or inaccessible path is free.
    static func identity(at url: URL, distinguishMissing: Bool = false) throws -> FileIdentity? {
        try withDirectory(url.deletingLastPathComponent(), distinguishMissing: distinguishMissing) { fd, _ in
            guard let info = try attributes(in: fd, name: url.lastPathComponent) else { return nil }
            guard [S_IFREG, S_IFDIR].contains(info.st_mode & S_IFMT) else { throw Problem.unsafe }
            return FileIdentity(info)
        }
    }

    /// Missing parent folders are normal during discovery. Permission failures
    /// are not evidence that an optional location was empty.
    static func scanExists(_ url: URL, warnings: inout [String]) -> Bool {
        do { return try identity(at: url, distinguishMissing: true) != nil }
        catch Problem.missing { return false }
        catch Problem.unsafe { return false }
        catch {
            let short = (url.path as NSString).abbreviatingWithTildeInPath
            warnings.append("Couldn’t inspect \(short). This location was skipped.")
            return false
        }
    }

    /// Only local metadata, never a cleanup candidate. Open the actual file
    /// without following a redirected receipt or blocking on a special file.
    static let receiptLimit = 16 * 1_024 * 1_024

    static func readReceipt(_ url: URL, limit: Int = receiptLimit) throws -> Data {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw Problem.unavailable }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              info.st_flags & UInt32(SF_DATALESS) == 0, info.st_size > 0, info.st_size <= min(limit, receiptLimit),
              let data = try file.read(upToCount: Int(info.st_size)), data.count == info.st_size
        else { throw Problem.unavailable }
        return data
    }

    typealias EntryRule = @Sendable (_ name: String, _ depth: Int, _ directory: Bool, _ parent: String) -> Bool

    /// Only discovery can batch regular-file metadata. The independent
    /// checks before unlocking or moving an item re-stat every child.
    ///
    /// `buildOutput` is for recognized tool output only. Compilers and package
    /// managers fill those folders with links and app bundles, and a move
    /// carries them along without following them. `scratch` also allows
    /// the sockets, pipes and long file lists that a finished chat leaves.
    static func preview(_ url: URL, regularFileOnly: Bool = false, entries: EntryRule? = nil,
                        buildOutput: Bool = false, scratch: Bool = false) throws -> Self {
        try withDirectory(url.deletingLastPathComponent()) { parent, info in
            try snapshot(url.lastPathComponent, in: parent, parent: info, regularFileOnly: regularFileOnly,
                         entries: entries, batchFiles: true, buildOutput: buildOutput, scratch: scratch)
        }
    }

    static func read(_ url: URL, regularFileOnly: Bool = false, entries: EntryRule? = nil,
                     buildOutput: Bool = false, scratch: Bool = false) throws -> Self {
        try withDirectory(url.deletingLastPathComponent()) { parent, info in
            try snapshot(url.lastPathComponent, in: parent, parent: info, regularFileOnly: regularFileOnly,
                         entries: entries, batchFiles: false, buildOutput: buildOutput, scratch: scratch)
        }
    }

    /// For scans already holding the pinned parent. Always re-stat the entry
    /// through that descriptor, even if discovery has just seen its name.
    static func read(_ name: String, in parent: Int32, parent info: stat,
                     regularFileOnly: Bool, entries: EntryRule? = nil) throws -> Self {
        try snapshot(name, in: parent, parent: info, regularFileOnly: regularFileOnly, entries: entries, batchFiles: false)
    }

    private static func snapshot(_ name: String, in parent: Int32, parent info: stat,
                                 regularFileOnly: Bool, entries: EntryRule?, batchFiles: Bool,
                                 buildOutput: Bool = false, scratch: Bool = false) throws -> Self {
        // `/private/tmp` belongs to the system. Its sticky bit still stops
        // anyone else moving what's inside.
        let shared = scratch && info.st_uid == 0 && info.st_mode & S_ISVTX != 0
        guard info.st_uid == geteuid() || shared else { throw Problem.unsafe }
        var tree = Tree(device: info.st_dev, regularFileOnly: regularFileOnly, permits: entries, batchFiles: batchFiles,
                        buildOutput: buildOutput, scratch: scratch)
        let root = try tree.visit(name, in: parent, depth: 0)
        return Self(identity: FileIdentity(root), parent: FileIdentity(info),
                    bytes: tree.bytes, sharedBytes: tree.shared, logicalSize: root.st_size, count: tree.files,
                    modified: Date(timeIntervalSince1970: Double(root.st_mtimespec.tv_sec)),
                    lastChange: Date(timeIntervalSince1970: Double(tree.lastChange)),
                    isDirectory: root.st_mode & S_IFMT == S_IFDIR, hasRepository: tree.repository,
                    changedAt: root.st_ctimespec.tv_sec, changedNS: root.st_ctimespec.tv_nsec,
                    revision: tree.metadata.finalize())
    }

    func checkRoot(_ url: URL) throws {
        try Self.withDirectory(url.deletingLastPathComponent()) { fd, info in
            guard FileIdentity(info) == parent,
                  let current = try Self.attributes(in: fd, name: url.lastPathComponent),
                  FileIdentity(current) == identity, current.st_ctimespec.tv_sec == changedAt,
                  current.st_ctimespec.tv_nsec == changedNS else { throw Problem.changed }
        }
    }

    static func names(in parent: Int32, limit: Int = 150_000) throws -> [String] {
        let listing = try boundedNames(in: parent, limit: limit)
        if let failure = listing.failure { throw failure }
        guard !listing.truncated else { throw Problem.large }
        return listing.names
    }

    /// Only an inventory of independent entries may use a partial listing.
    /// Every tree considered for a move still requires a complete traversal.
    static func boundedNames(in parent: Int32, limit: Int, matching names: Set<String>? = nil,
                             ignoringCase: Bool = false) throws
        -> (names: [String], truncated: Bool, failure: Problem?) {
        try Task.checkCancellation()
        var wanted = ignoringCase ? names.map { Set($0.map { $0.lowercased() }) } : names
        if wanted?.isEmpty == true { return ([], false, nil) }
        let fd = dup(parent)
        guard fd >= 0 else { throw Problem.unavailable }
        guard let directory = fdopendir(fd) else {
            close(fd)
            throw Problem.unavailable
        }
        defer { closedir(directory) }
        var children: [String] = []
        var visited = 0
        while true {
            errno = 0
            guard let entry = readdir(directory) else {
                return (children, false, errno == 0 ? nil : Problem.readFailure)
            }
            let length = Int(entry.pointee.d_namlen)
            let child = withUnsafeBytes(of: &entry.pointee.d_name) { raw in
                String(bytes: raw.prefix(length), encoding: .utf8)
            }
            guard let child else { return (children, false, .unavailable) }
            if child == "." || child == ".." { continue }
            if visited == limit { return (children, true, nil) }
            visited += 1
            if visited.isMultiple(of: 256) { try Task.checkCancellation() }
            if wanted == nil || wanted?.remove(ignoringCase ? child.lowercased() : child) != nil {
                children.append(child)
                if wanted?.isEmpty == true { return (children, false, nil) }
            }
        }
    }

    /// Hold the reviewed parent open while walking it. Only names relative to
    /// that descriptor are read, including dotfiles. Never follow a symlink.
    private struct Tree {
        let device: dev_t
        let regularFileOnly: Bool
        let permits: EntryRule?
        let batchFiles: Bool
        let buildOutput: Bool
        let scratch: Bool
        let owner = geteuid()
        lazy var quietSince = scratch ? ClaudeScratch.quietSince : nil
        // Reserve siblings before descending so nested listings cannot each
        // allocate the whole entry budget. The root counts as one entry.
        lazy var remaining = scratch ? 1_999_999 : buildOutput ? 999_999 : 149_999
        // Moving some of a file's hard links frees nothing. Count its blocks
        // once every link has turned up inside this folder.
        var links = [ino_t: nlink_t]()
        var files = 0
        var repository = false
        var bytes: Int64 = 0
        var shared: Int64 = 0
        var lastChange = 0
        // Only compared within this scan's process. No file names or contents
        // from inside the folder need to be retained or stored in History.
        var metadata = Hasher()

        @discardableResult
        mutating func visit(_ name: String, in parent: Int32, depth: Int, parentName: String = "",
                            regular: (info: stat, shared: Int64)? = nil) throws -> stat {
            try Task.checkCancellation()
            guard depth < 64 else { throw Problem.large }
            guard let info = try regular?.info ?? CleanerFile.attributes(in: parent, name: name) else { throw Problem.changed }
            guard info.st_dev == device, info.st_uid == owner,
                  info.st_flags & UInt32(SF_RESTRICTED | SF_IMMUTABLE | UF_IMMUTABLE | SF_DATALESS | SF_FIRMLINK) == 0
            else { throw Problem.unsafe }
            if depth > 0, let permits, !permits(name, depth, info.st_mode & S_IFMT == S_IFDIR, parentName) {
                throw Problem.unexpected
            }
            if regularFileOnly {
                guard info.st_mode & S_IFMT == S_IFREG, info.st_flags & UInt32(UF_HIDDEN) == 0 else { throw Problem.unsafe }
            }
            lastChange = max(lastChange, info.st_ctimespec.tv_sec, info.st_mtimespec.tv_sec, info.st_birthtimespec.tv_sec)
            if depth > 0, name == ".git" { repository = true }
            // One recent file rules out the whole folder. Don't count the rest.
            if batchFiles, let quietSince, lastChange > quietSince { throw Problem.changed }
            metadata.combine(name)
            metadata.combine(FileIdentity(info))
            metadata.combine(info.st_mode)
            metadata.combine(info.st_flags)
            metadata.combine(info.st_size)
            metadata.combine(info.st_ctimespec.tv_sec)
            metadata.combine(info.st_ctimespec.tv_nsec)
            metadata.combine(info.st_mtimespec.tv_sec)
            metadata.combine(info.st_mtimespec.tv_nsec)
            switch info.st_mode & S_IFMT {
            case S_IFREG:
                files += 1
                if info.st_nlink > 1 {
                    guard buildOutput, depth > 0 else { throw Problem.unsafe }
                    let found = links[info.st_ino, default: 0] + 1
                    links[info.st_ino] = found
                    guard found == info.st_nlink else { break }
                }
                let allocated = info.st_blocks.multipliedReportingOverflow(by: 512)
                let sum = bytes.addingReportingOverflow(allocated.partialValue)
                guard !allocated.overflow, allocated.partialValue >= 0, !sum.overflow else { throw Problem.large }
                bytes = sum.partialValue
                shared += regular?.shared ?? 0
            case S_IFDIR:
                guard (buildOutput && depth > 0) || !name.lowercased().hasSuffix(".app") else { throw Problem.unsafe }
                let fd = openat(parent, name, O_RDONLY | O_NOFOLLOW | O_DIRECTORY | O_CLOEXEC)
                guard fd >= 0 else { throw Problem.readFailure }
                defer { close(fd) }
                var check = stat()
                guard fstat(fd, &check) == 0, FileIdentity(check) == FileIdentity(info) else { throw Problem.changed }
                // Link count is only a hint on APFS. Always enumerate to EOF.
                // Package managers clone files, so always batch their folders.
                if batchFiles, buildOutput || info.st_nlink >= 64 {
                    let children = try CleanerDirectory.children(in: fd, limit: remaining, measuringClones: buildOutput)
                    remaining -= children.names.count
                    for child in children.names {
                        try visit(child.name, in: fd, depth: depth + 1, parentName: name,
                                  regular: child.index.map { children.files[$0] })
                    }
                } else {
                    var names = try CleanerFile.names(in: fd, limit: remaining)
                    remaining -= names.count
                    names.sort()
                    for child in names {
                        try visit(child, in: fd, depth: depth + 1, parentName: name)
                    }
                }
                guard fstat(fd, &check) == 0,
                      check.st_ctimespec.tv_sec == info.st_ctimespec.tv_sec,
                      check.st_ctimespec.tv_nsec == info.st_ctimespec.tv_nsec else { throw Problem.changed }
            // Never the root. The link itself moves, not whatever it points to.
            case S_IFLNK where buildOutput && depth > 0: break
            // Sockets and pipes outlive the process that made them.
            case S_IFSOCK where scratch && depth > 0, S_IFIFO where scratch && depth > 0: break
            default: throw Problem.unsafe
            }
            return info
        }
    }
}

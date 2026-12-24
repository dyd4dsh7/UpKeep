import Darwin
import Foundation

/// The preview needs the same sorted metadata fingerprint as an independent
/// fstatat walk. Sort the names, keeping the larger stat values in place.
struct CleanerDirectory {
    private(set) var names: [(name: String, index: Int?)] = []
    private(set) var files: [stat] = []

    static func children(in fd: Int32, limit: Int) throws -> Self {
        var result = Self()
        let datesAndMode = UInt32(ATTR_CMN_CRTIME | ATTR_CMN_MODTIME | ATTR_CMN_CHGTIME | ATTR_CMN_ACCESSMASK)
        let complete = try DirectoryBatch().read(fd, limit: limit, addingCommon: datesAndMode,
            addingFile: UInt32(ATTR_FILE_DATALENGTH), fallback: { ($0, nil as stat?) }, decode: { data, range, type in
                guard let name = String(bytes: data[range], encoding: .utf8), CleanerFile.isComponent(name) else { return nil }
                // Directories, links and incomplete records use fstatat through
                // the pinned parent, just like a filesystem without bulk reads.
                let info = type == VREG.rawValue && range.lowerBound >= 132 ? regularFile(data) : nil
                return (name, info)
            }) { name, info in
                result.names.append((name, info == nil ? nil : result.files.count))
                if let info { result.files.append(info) }
                return true
            }
        guard complete else { throw CleanerFile.Problem.large }
        try Task.checkCancellation()
        result.names.sort { $0.name < $1.name }
        return result
    }

    /// Darwin packs requested attributes in bitmap order on four-byte
    /// boundaries. Never infer a missing value or truncate a link count.
    private static func regularFile(_ data: UnsafeRawBufferPointer) -> stat? {
        let mode = data.loadUnaligned(fromByteOffset: 96, as: UInt32.self)
        let links = data.loadUnaligned(fromByteOffset: 112, as: UInt32.self)
        let allocated = data.loadUnaligned(fromByteOffset: 116, as: Int64.self)
        guard links == 1, allocated >= 0, allocated.isMultiple(of: 512) else { return nil }
        var info = stat()
        info.st_dev = data.loadUnaligned(fromByteOffset: 36, as: dev_t.self)
        info.st_birthtimespec = data.loadUnaligned(fromByteOffset: 44, as: timespec.self)
        info.st_mtimespec = data.loadUnaligned(fromByteOffset: 60, as: timespec.self)
        info.st_ctimespec = data.loadUnaligned(fromByteOffset: 76, as: timespec.self)
        info.st_uid = data.loadUnaligned(fromByteOffset: 92, as: uid_t.self)
        info.st_mode = S_IFREG | (mode_t(truncatingIfNeeded: mode) & ~S_IFMT)
        info.st_flags = data.loadUnaligned(fromByteOffset: 100, as: UInt32.self)
        info.st_ino = data.loadUnaligned(fromByteOffset: 104, as: ino_t.self)
        info.st_nlink = 1
        info.st_blocks = allocated / 512
        info.st_size = data.loadUnaligned(fromByteOffset: 124, as: Int64.self)
        return info
    }
}

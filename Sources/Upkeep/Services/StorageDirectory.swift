import Darwin
import Foundation

/// Read-only Storage Explorer estimates. Directories still go through openat,
/// identity, volume and provider checks. Cleaner always does its own traversal.
enum StorageDirectory {
    enum Entry {
        case file(device: dev_t, owner: uid_t, flags: UInt32, inode: ino_t, links: UInt32, bytes: Int64)
        case directory(String, FileIdentity, owner: uid_t, flags: UInt32)
        case inspect(String)
    }

    static func enumerate(_ fd: Int32, using batch: DirectoryBatch, limit: Int, visit: (Entry) throws -> Bool) throws -> Bool {
        try batch.read(fd, limit: limit, addingCommon: UInt32(ATTR_CMN_CRTIME), fallback: Entry.inspect,
                       decode: { record, name, type in
            if type == VREG.rawValue, name.lowerBound >= 88 {
                return .file(device: record.loadUnaligned(fromByteOffset: 36, as: dev_t.self),
                             owner: record.loadUnaligned(fromByteOffset: 60, as: uid_t.self),
                             flags: record.loadUnaligned(fromByteOffset: 64, as: UInt32.self),
                             inode: record.loadUnaligned(fromByteOffset: 68, as: ino_t.self),
                             links: record.loadUnaligned(fromByteOffset: 76, as: UInt32.self),
                             bytes: record.loadUnaligned(fromByteOffset: 80, as: Int64.self))
            }
            guard let child = String(bytes: record[name], encoding: .utf8), CleanerFile.isComponent(child) else { return nil }
            if type == VDIR.rawValue, name.lowerBound >= 76 {
                let identity = FileIdentity(device: record.loadUnaligned(fromByteOffset: 36, as: dev_t.self),
                                            inode: record.loadUnaligned(fromByteOffset: 68, as: ino_t.self),
                                            created: record.loadUnaligned(fromByteOffset: 44, as: timespec.self))
                return .directory(child, identity, owner: record.loadUnaligned(fromByteOffset: 60, as: uid_t.self),
                                  flags: record.loadUnaligned(fromByteOffset: 64, as: UInt32.self))
            }
            return .inspect(child)
        }, visit: visit)
    }
}

/// Descriptor-relative directory metadata. Each reader supplies its own
/// attribute layout and consumes records before the next kernel read.
final class DirectoryBatch {
    private static let common = ATTR_CMN_RETURNED_ATTRS | UInt32(ATTR_CMN_NAME | ATTR_CMN_DEVID
        | ATTR_CMN_OBJTYPE | ATTR_CMN_OWNERID | ATTR_CMN_FLAGS | ATTR_CMN_FILEID)
    private static let file = UInt32(ATTR_FILE_LINKCOUNT | ATTR_FILE_ALLOCSIZE)
    private let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 32 * 1024, alignment: 8)

    deinit { buffer.deallocate() }

    /// False is an incomplete listing, never an empty folder. Cleaner requires
    /// a complete listing. Storage Explorer can show an explicitly partial size.
    ///
    /// `addingExtended` fields follow the file fields. A volume without them
    /// still returns the record, so check `returned.forkattr` in the record.
    func read<Entry>(_ fd: Int32, limit: Int, addingCommon: UInt32, addingFile: UInt32 = 0, addingExtended: UInt32 = 0,
                     fallback: (String) -> Entry,
                     decode: (UnsafeRawBufferPointer, Range<Int>, fsobj_type_t?) -> Entry?,
                     visit: (Entry) throws -> Bool) throws -> Bool {
        let requested = Self.common | addingCommon
        var attributes = attrlist()
        attributes.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attributes.commonattr = requested | UInt32(ATTR_CMN_ERROR)
        attributes.fileattr = Self.file | addingFile
        attributes.forkattr = addingExtended
        let options = FSOPT_PACK_INVAL_ATTRS | (addingExtended == 0 ? 0 : FSOPT_ATTR_CMN_EXTENDED)
        var visited = 0
        while true {
            try Task.checkCancellation()
            let count = getattrlistbulk(fd, &attributes, buffer.baseAddress!, buffer.count, UInt64(options))
            if count == 0 { return true }
            if count < 0 {
                if errno == EINTR { continue }
                // Do not mix readdir with a bulk cursor or replay a partial batch.
                guard visited == 0, errno == EINVAL || errno == ENOTSUP || errno == ENOSYS || errno == ERANGE
                else { throw CleanerFile.Problem.readFailure }
                let copy = openat(fd, ".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard copy >= 0 else { throw CleanerFile.Problem.readFailure }
                defer { close(copy) }
                let listing = try CleanerFile.boundedNames(in: copy, limit: limit)
                for name in listing.names {
                    try Task.checkCancellation()
                    if try !visit(fallback(name)) { return false }
                }
                if let failure = listing.failure { throw failure }
                return !listing.truncated
            }
            var offset = 0
            for _ in 0..<count {
                guard visited < limit else { return false }
                guard buffer.count - offset >= 4 else { throw CleanerFile.Problem.unavailable }
                let length = Int(buffer.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
                guard length >= 36, length <= buffer.count - offset else { throw CleanerFile.Problem.unavailable }
                let record = UnsafeRawBufferPointer(rebasing: buffer[offset..<(offset + length)])
                // Length, returned bitmap, error, then a relative name reference.
                // PACK_INVAL_ATTRS reserves space for unsupported fields too.
                let returned = record.loadUnaligned(fromByteOffset: 4, as: attribute_set_t.self)
                let ref = record.loadUnaligned(fromByteOffset: 28, as: attrreference_t.self)
                let start = 28 + Int(ref.attr_dataoffset)
                let end = start + Int(ref.attr_length)
                guard returned.commonattr & UInt32(ATTR_CMN_NAME) != 0,
                      start >= 36, end > start + 1, end <= length, record[end - 1] == 0
                else { throw CleanerFile.Problem.unavailable }
                var type: fsobj_type_t?
                if start >= 44, returned.commonattr & requested == requested,
                   record.loadUnaligned(fromByteOffset: 24, as: UInt32.self) == 0 {
                    let kind = record.loadUnaligned(fromByteOffset: 40, as: fsobj_type_t.self)
                    let hasFileFields = returned.fileattr & attributes.fileattr == attributes.fileattr
                    if kind == VDIR.rawValue || (kind == VREG.rawValue && hasFileFields) {
                        type = kind
                    }
                }
                guard let entry = decode(record, start..<(end - 1), type) else { throw CleanerFile.Problem.unavailable }
                if try !visit(entry) { return false }
                offset += length
                visited += 1
            }
        }
    }
}

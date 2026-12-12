import Foundation

/// Count allocated file data, including hidden files and nested bundles. Never report a partial traversal.
func directoryAllocatedSize(at directory: URL, fileManager: FileManager = .default) throws -> Int64 {
    try Task.checkCancellation()
    guard try directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
        throw CocoaError(.fileReadUnknown)
    }
    let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileAllocatedSizeKey, .totalFileAllocatedSizeKey]
    var traversalError: (any Error)?
    guard let enumerator = fileManager.enumerator(
        at: directory,
        includingPropertiesForKeys: Array(keys),
        errorHandler: { _, error in traversalError = error; return false }
    ) else { throw CocoaError(.fileReadUnknown) }

    var bytes: Int64 = 0
    // Drain Foundation's temporary URLs and resource dictionaries in batches
    // instead of retaining them until the entire bundle or cache has been read.
    var finished = false
    while !finished {
        try Task.checkCancellation()
        try autoreleasepool {
            for _ in 0..<256 {
                guard let entry = enumerator.nextObject() else { finished = true; break }
                guard let url = entry as? URL else { throw CocoaError(.fileReadUnknown) }
                let values = try url.resourceValues(forKeys: keys)
                guard values.isRegularFile == true else { continue }
                guard let allocated = values.totalFileAllocatedSize ?? values.fileAllocatedSize, allocated >= 0 else {
                    throw CocoaError(.fileReadUnknown)
                }
                let sum = bytes.addingReportingOverflow(Int64(allocated))
                guard !sum.overflow else { throw CocoaError(.fileReadTooLarge) }
                bytes = sum.partialValue
            }
        }
    }
    try Task.checkCancellation()
    if let traversalError { throw traversalError }
    return bytes
}

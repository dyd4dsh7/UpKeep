import Darwin
import Foundation

/// Permanent deletion for Cleaner. One rename takes the reviewed item out of
/// place, so an app never finds it half deleted and nothing can be swapped in
/// while its contents go.
enum CleanerDeletion {
    struct Incomplete: LocalizedError {
        let path: String
        var errorDescription: String? { "Some of this item couldn’t be deleted. What’s left is in \(path)." }
    }

    /// Callers verify the whole item first. `file` is what they verified.
    static func delete(_ url: URL, matching file: CleanerFile) throws {
        let manager = FileManager.default
        // A private folder on the same disk. macOS clears it if Upkeep can't.
        let holding = try manager.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true)
        var emptied = false
        defer { if emptied { try? manager.removeItem(at: holding) } }
        guard let resolved = realpath(holding.path, nil) else { throw CleanerFile.Problem.unavailable }
        let folder = URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
        free(resolved)

        let name = url.lastPathComponent
        try CleanerFile.withDirectory(folder) { target, _ in
            do {
                try CleanerFile.withDirectory(url.deletingLastPathComponent()) { source, info in
                    guard FileIdentity(info) == file.parent else { throw CleanerFile.Problem.changed }
                    guard renameatx_np(source, name, target, name, UInt32(RENAME_EXCL)) == 0 else {
                        throw errno == ENOENT ? CleanerFile.Problem.missing : CleanerFile.Problem.readFailure
                    }
                    guard let moved = try? CleanerFile.attributes(in: target, name: name), FileIdentity(moved) == file.identity else {
                        // Something else took its place after the last check.
                        guard renameatx_np(target, name, source, name, UInt32(RENAME_EXCL)) == 0 else {
                            throw Incomplete(path: folder.path)
                        }
                        throw CleanerFile.Problem.changed
                    }
                }
            } catch let error as Incomplete { throw error }
            catch {
                emptied = true
                throw error
            }
            do { try remove(name, in: target, device: file.identity.device) }
            catch { throw Incomplete(path: folder.path) }
            emptied = true
        }
    }

    /// Never follows a link or leaves the disk. Tools such as Go make their
    /// cache folders read-only, which stops their contents being deleted.
    private static func remove(_ name: String, in parent: Int32, device: dev_t) throws {
        guard let info = try CleanerFile.attributes(in: parent, name: name) else { return }
        guard info.st_dev == device else { throw CleanerFile.Problem.unsafe }
        guard info.st_mode & S_IFMT == S_IFDIR else {
            guard unlinkat(parent, name, 0) == 0 || errno == ENOENT else { throw CleanerFile.Problem.readFailure }
            return
        }
        if info.st_mode & S_IRWXU != S_IRWXU {
            _ = fchmodat(parent, name, info.st_mode & 0o7777 | S_IRWXU, AT_SYMLINK_NOFOLLOW)
        }
        let fd = openat(parent, name, O_RDONLY | O_NOFOLLOW | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { throw CleanerFile.Problem.readFailure }
        defer { close(fd) }
        for child in try CleanerFile.names(in: fd, limit: .max) { try remove(child, in: fd, device: device) }
        guard unlinkat(parent, name, AT_REMOVEDIR) == 0 || errno == ENOENT else { throw CleanerFile.Problem.readFailure }
    }
}

import Darwin
import Foundation

/// Folders that scripts and tools make directly in `/tmp` and forget. macOS
/// can leave them there until the Mac restarts, or longer. They follow the
/// same quiet period and open file checks as Claude's scratch folders.
enum TemporaryFolder {
    static let root = "/private/tmp"
    static let manager = "temporary"

    static func matches(_ path: String) -> Bool {
        guard path.hasPrefix(root + "/") else { return false }
        let name = path.dropFirst(root.count + 1)
        // Claude's folder holds every chat, so it has its own category.
        return !name.isEmpty && !name.contains("/") && !name.contains(where: \.isNewline)
            && !name.hasPrefix(".") && !name.hasPrefix("com.apple.") && !name.hasPrefix("claude-")
    }

    static func paths(warnings: inout [String]) throws -> [String] {
        do {
            return try CleanerFile.withDirectory(URL(fileURLWithPath: root, isDirectory: true), listing: true) { fd, _ in
                try CleanerFile.boundedNames(in: fd, limit: 10_000).names.filter { name in
                    guard matches("\(root)/\(name)"), let info = try? CleanerFile.attributes(in: fd, name: name) else { return false }
                    return info.st_mode & S_IFMT == S_IFDIR && info.st_uid == geteuid()
                }.map { "\(root)/\($0)" }
            }
        } catch is CancellationError { throw CancellationError() }
        catch {
            warnings.append("Couldn’t inspect temporary folders. They were left alone.")
            return []
        }
    }
}

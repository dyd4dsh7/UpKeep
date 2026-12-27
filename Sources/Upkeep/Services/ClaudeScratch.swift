import Darwin
import Foundation

/// Claude Code gives each chat a scratch folder in temporary storage and
/// leaves it behind. In the `tasks` folder beside it, only the saved output
/// of a command qualifies. Links there lead to chat transcripts, and nothing
/// under `~/.claude` is ever a candidate.
enum ClaudeScratch {
    static let root = "/private/tmp/claude-\(geteuid())"
    static let manager = "claude"
    static let hours = 24
    private static let minimum: Int64 = 10_000_000

    static func permits(_ file: CleanerFile, path: String) -> Bool {
        file.isDirectory != isOutput(path) && file.freedBytes >= minimum && isQuiet(file.lastChange)
    }

    static var quietSince: Int { Int(Date().timeIntervalSince1970) - hours * 3_600 }
    private static func isQuiet(_ date: Date) -> Bool { Int(date.timeIntervalSince1970) <= quietSince }

    static func isOutput(_ path: String) -> Bool { path.hasSuffix(".output") }

    /// `<root>/<project>/<chat>/scratchpad` or `…/tasks/<command>.output`,
    /// with nothing in between or below.
    static func parts(_ path: String) -> (project: String, chat: String)? {
        guard path.hasPrefix(root + "/") else { return nil }
        let parts = path.dropFirst(root.count + 1).split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 3, parts[0].hasPrefix("-"), !parts[0].contains(where: \.isNewline),
              UUID(uuidString: parts[1]) != nil else { return nil }
        switch parts.count {
        case 3: guard parts[2] == "scratchpad" else { return nil }
        case 4: guard parts[2] == "tasks", parts[3].wholeMatch(of: /[a-z0-9]{9}\.output/) != nil else { return nil }
        default: return nil
        }
        return (parts[0], parts[1])
    }

    /// The folder name is the project path with its separators replaced.
    static func title(_ project: String, home: URL) -> String {
        var name = project[...]
        let prefix = home.path.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" }
        if name.hasPrefix(String(prefix) + "-") { name = name.dropFirst(prefix.count) }
        for folder in ["--t3-worktrees-", "--codex-worktrees-", "--t3-", "-Github-", "-Developer-", "-Projects-", "-Code-", "-Sites-"]
        where name.hasPrefix(folder) && name.count > folder.count {
            name = name.dropFirst(folder.count)
            break
        }
        // T3 Code adds its own ID to the folder of each worktree.
        let title = name.replacing(/-t3-[0-9a-f]{8}-[0-9a-f]{16}$/, with: "").drop { $0 == "-" }
        return title.isEmpty ? "Home folder" : String(title)
    }

    /// Scratch folders and large command output from closed chats.
    static func paths(home: URL, warnings: inout [String]) throws -> [String] {
        let folder = URL(fileURLWithPath: root, isDirectory: true)
        guard CleanerFile.scanExists(folder, warnings: &warnings) else { return [] }
        var result: [String] = []
        do {
            let activity = Activity(home: home)
            for project in try names(in: folder) {
                try Task.checkCancellation()
                // One unreadable project doesn't hide the others.
                guard let chats = try? names(in: folder.appendingPathComponent(project, isDirectory: true)) else { continue }
                for chat in chats {
                    let folder = "\(root)/\(project)/\(chat)"
                    let output = ((try? names(in: URL(fileURLWithPath: folder + "/tasks", isDirectory: true))) ?? [])
                        .filter(isOutput).map { "\(folder)/tasks/\($0)" }
                    let found = ([folder + "/scratchpad"] + output).filter { path in
                        var info = stat()
                        guard parts(path) != nil, lstat(path, &info) == 0 else { return false }
                        return isOutput(path) ? info.st_mode & S_IFMT == S_IFREG && info.st_size >= minimum
                                              : info.st_mode & S_IFMT == S_IFDIR
                    }
                    if !found.isEmpty, !activity.isActive(project: project, chat: chat) { result += found }
                }
            }
        } catch is CancellationError { throw CancellationError() }
        catch { warnings.append("Couldn’t inspect Claude scratch files. They were left alone.") }
        return result
    }

    private static func names(in folder: URL) throws -> [String] {
        try CleanerFile.withDirectory(folder, listing: true) { fd, info in
            guard info.st_uid == geteuid() else { throw CleanerFile.Problem.unsafe }
            return try CleanerFile.names(in: fd, limit: 10_000)
        }
    }

    /// Reads the IDs of open chats and the dates of transcripts, never what a
    /// transcript says.
    struct Activity {
        private let folders: [URL]
        private let open: Set<String>

        init(home: URL) {
            let names = (try? CleanerFile.withDirectory(home, listing: true) { fd, _ in
                try CleanerFile.boundedNames(in: fd, limit: 10_000).names
            }) ?? []
            folders = names.filter { $0 == ".claude" || $0.hasPrefix(".claude_") || $0.hasPrefix(".claude-") }
                .map { home.appendingPathComponent($0, isDirectory: true) }
            open = folders.reduce(into: []) { result, folder in
                let sessions = folder.appendingPathComponent("sessions", isDirectory: true)
                for name in (try? ClaudeScratch.names(in: sessions)) ?? [] where name.hasSuffix(".json") {
                    guard let data = try? CleanerFile.readReceipt(sessions.appendingPathComponent(name), limit: 256 * 1_024),
                          let session = try? JSONDecoder().decode(Session.self, from: data),
                          kill(session.pid, 0) == 0 || errno == EPERM else { continue }
                    result.insert(session.sessionId.lowercased())
                }
            }
        }

        private struct Session: Decodable {
            let pid: pid_t
            let sessionId: String
        }

        func isActive(project: String, chat: String) -> Bool {
            if open.contains(chat.lowercased()) { return true }
            return folders.contains { folder in
                var info = stat()
                guard lstat(folder.path + "/projects/\(project)/\(chat).jsonl", &info) == 0 else { return false }
                return !ClaudeScratch.isQuiet(Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec)))
            }
        }
    }
}

extension RunningApplications {
    /// A server or watcher can sit in a scratch folder for days without
    /// writing to it. Record what each of the user's processes has open there.
    mutating func recordScratch(pid: pid_t, executable: String?) {
        let prefix = TemporaryFolder.root + "/"
        if let executable, executable.hasPrefix(prefix) { scratchPaths.insert(executable) }
        var process = proc_bsdshortinfo()
        let size = Int32(MemoryLayout.size(ofValue: process))
        guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &process, size) == size, process.pbsi_uid == geteuid() else { return }

        func text(_ info: vnode_info_path) -> String? {
            withUnsafeBytes(of: info.vip_path) { bytes in
                bytes.firstIndex(of: 0).flatMap { String(bytes: bytes[..<$0], encoding: .utf8) }
            }
        }
        var folders = proc_vnodepathinfo()
        let capacity = Int32(MemoryLayout.size(ofValue: folders))
        errno = 0
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &folders, capacity) == capacity else {
            if errno != ESRCH { uncheckedTools.formUnion([ClaudeScratch.manager, TemporaryFolder.manager]) }
            return
        }
        if let path = text(folders.pvi_cdir), path.hasPrefix(prefix) { scratchPaths.insert(path) }

        let stride = MemoryLayout<proc_fdinfo>.stride
        errno = 0
        let needed = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard needed > 0, needed < 8_000_000 else {
            if needed > 0 || (errno != 0 && errno != ESRCH) { uncheckedTools.formUnion([ClaudeScratch.manager, TemporaryFolder.manager]) }
            return
        }
        var descriptors = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(needed) / stride + 32)
        errno = 0
        let read = descriptors.withUnsafeMutableBytes { proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count)) }
        guard read > 0, Int(read) < descriptors.count * stride else {
            if read > 0 || (errno != 0 && errno != ESRCH) { uncheckedTools.formUnion([ClaudeScratch.manager, TemporaryFolder.manager]) }
            return
        }
        for descriptor in descriptors.prefix(Int(read) / stride) where descriptor.proc_fdtype == PROX_FDTYPE_VNODE {
            var info = vnode_fdinfowithpath()
            let capacity = Int32(MemoryLayout.size(ofValue: info))
            guard proc_pidfdinfo(pid, descriptor.proc_fd, PROC_PIDFDVNODEPATHINFO, &info, capacity) == capacity else { continue }
            if let path = text(info.pvip), path.hasPrefix(prefix) { scratchPaths.insert(path) }
        }
    }

    func usesScratch(_ path: String) -> Bool {
        scratchPaths.contains { $0 == path || $0.hasPrefix(path + "/") }
    }
}

extension URL {
    /// Foundation shortens `/private/tmp` to `/tmp`, which is a link. Accept
    /// the real spelling as well, but nothing else that needs cleaning up.
    var isStandardizedFile: Bool {
        let standard = standardizedFileURL.path
        return isFileURL && (path == standard || path == "/private" + standard)
    }
}

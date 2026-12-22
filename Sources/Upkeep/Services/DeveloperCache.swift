import Darwin
import Foundation

/// Downloaded metadata, compiler output and reproducible package caches only.
/// Never node_modules, the pnpm store, a Corepack runtime, Xcode archives,
/// simulators, installed tools, package sources or a developer's project.
struct DeveloperCache: Equatable, Sendable {
    let path: String
    let name: String
    let label: String
    let manager: String

    var group: CleanupGroup { manager == "xcode" ? .xcode : .developer }
    var isArchive: Bool { path.hasPrefix(Self.brewDownloads + "/") }

    func permits(_ file: CleanerFile) -> Bool {
        isArchive ? !file.isDirectory && file.lastChange.timeIntervalSinceNow <= -120 * 86_400 : file.isDirectory
    }

    var targets: Set<MutationTarget> {
        var result: Set<MutationTarget> = [.packageEnvironment(manager)]
        if manager == "pip" { result.insert(.packageEnvironment("python-runtime")) }
        return result
    }

    private init(_ path: String, _ name: String, _ label: String, _ manager: String) {
        self.path = path
        self.name = name
        self.label = label
        self.manager = manager
    }

    private static let fixed: [Self] = [
        Self(".npm/_cacache", "npm", "Package downloads", "npm"),
        Self("Library/Caches/bun/@t@", "Bun", "Transpiler cache", "bun"),
        Self("Library/Caches/Yarn/v6", "Yarn", "Package cache", "yarn"),
        Self("Library/Caches/pip/http-v2", "pip", "HTTP downloads", "pip"),
        Self("Library/Caches/pip/wheels", "pip", "Built wheels", "pip"),
        Self("Library/Caches/Homebrew/api", "Homebrew", "Package catalog", "homebrew"),
        Self("Library/Caches/Homebrew/bootsnap", "Homebrew", "Ruby bytecode", "homebrew"),
        Self("Library/Caches/org.swift.swiftpm/manifests", "SwiftPM", "Package manifests", "swiftpm"),
        Self("Library/Caches/org.swift.swiftpm/artifacts", "SwiftPM", "Downloaded artifacts", "swiftpm"),
        Self("Library/Developer/Xcode/DerivedData/SDKExplicitPrecompiledModules", "Xcode", "Precompiled SDK modules", "xcode"),
        Self("Library/Developer/Xcode/DerivedData/SDKStatCaches.noindex", "Xcode", "SDK file metadata", "xcode"),
        Self("Library/Developer/Xcode/DerivedData/CompilationCache.noindex", "Xcode", "Compilation cache", "xcode"),
        Self("Library/Developer/Xcode/DerivedData/ModuleCache.noindex", "Xcode", "Module cache", "xcode")
    ]

    private static let pnpm = "Library/Caches/pnpm"
    private static let derived = "Library/Developer/Xcode/DerivedData"
    private static let brewDownloads = "Library/Caches/Homebrew/downloads"

    private static func dynamic(root: String, name: String) -> [Self] {
        if root == brewDownloads {
            // Only completed, hash-prefixed downloads. Ignore partial downloads and lock files.
            guard name.wholeMatch(of: /[a-f0-9]{64}--[A-Za-z0-9_+@%.-]+\.(?:tar\.gz|tar\.xz|tar\.bz2|tgz|zip|dmg|pkg)/) != nil
            else { return [] }
            return [Self("\(root)/\(name)", "Homebrew", String(name.dropFirst(66)), "homebrew")]
        }
        if root == pnpm {
            let version = name.dropFirst()
            guard name.hasPrefix("v"), (1...3).contains(version.count), version.allSatisfy({ $0.isASCII && $0.isNumber })
            else { return [] }
            return ["metadata", "metadata-full", "metadata-full-filtered"].map {
                Self("\(pnpm)/\(name)/\($0)", "pnpm", "Registry \($0.replacingOccurrences(of: "-", with: " "))", "pnpm")
            }
        }
        guard root == derived, !name.hasPrefix("."), !name.contains("/"), let dash = name.lastIndex(of: "-"),
              dash != name.startIndex else { return [] }
        let hash = name[name.index(after: dash)...]
        guard hash.count == 28, hash.allSatisfy({ $0.isASCII && $0.isLowercase }) else { return [] }
        let project = "Xcode · " + name[..<dash]
        return [
            Self("\(derived)/\(name)/Build/Intermediates.noindex", String(project), "Build intermediates", "xcode"),
            Self("\(derived)/\(name)/Index.noindex", String(project), "Project index", "xcode")
        ]
    }

    func url(in library: URL) -> URL {
        library.deletingLastPathComponent().appendingPathComponent(path, isDirectory: !isArchive)
    }

    /// Matching doesn't require the original item to exist during Put Back.
    static func match(_ url: URL, library: URL) -> Self? {
        if let cache = fixed.first(where: { $0.url(in: library).path == url.path }) { return cache }
        for root in [pnpm, derived, brewDownloads] {
            let prefix = library.deletingLastPathComponent().appendingPathComponent(root).path + "/"
            guard url.path.hasPrefix(prefix),
                  let name = url.path.dropFirst(prefix.count).split(separator: "/").first else { continue }
            return dynamic(root: root, name: String(name)).first { $0.url(in: library).path == url.path }
        }
        return nil
    }

    static func locations(in library: URL, groups: Set<CleanupGroup>, warnings: inout [String]) throws -> [Self] {
        var result = fixed.filter { groups.contains($0.group) }
        for root in [pnpm, derived, brewDownloads] {
            guard groups.contains(root == derived ? .xcode : .developer) else { continue }
            try Task.checkCancellation()
            let directory = library.deletingLastPathComponent().appendingPathComponent(root, isDirectory: true)
            guard CleanerFile.scanExists(directory, warnings: &warnings) else { continue }
            do {
                let listing = try CleanerFile.withDirectory(directory, listing: true) { fd, info in
                    guard info.st_uid == geteuid() else { throw CleanerFile.Problem.unsafe }
                    return try CleanerFile.boundedNames(in: fd, limit: 5_000)
                }
                if listing.truncated || listing.failure != nil {
                    warnings.append("Partial listing of ~/\(root). Checked \(listing.names.count.formatted()) entries.")
                }
                for name in listing.names { result += dynamic(root: root, name: name) }
            } catch is CancellationError { throw CancellationError() }
            catch { warnings.append("Couldn’t inspect ~/\(root). Its contents are protected.") }
        }
        return result
    }

    func protection(running: RunningApplications, file: CleanerFile? = nil) -> String? {
        if running.activeTools.contains(manager)
            || (["xcode", "swiftpm"].contains(manager) && running.identifiers.contains("com.apple.dt.Xcode")) {
            return "\(name) is in use. Finish work in the tool and scan again."
        }
        if running.uncheckedTools.contains(manager) {
            return "Couldn’t check all open files for \(name). Finish work in the tool and scan again."
        }
        if let file, file.lastChange.timeIntervalSinceNow > -300 {
            return "This cache changed within five minutes of the scan. Wait and rescan or review it individually."
        }
        return nil
    }
}

extension RunningApplications {
    /// Node, Bun and Python can be long-running servers unrelated to package
    /// installs. Distinguish a checked, idle runtime from an incomplete check.
    mutating func recordTool(pid: pid_t, path: String, checkProjects: Bool) {
        guard var program = path.split(separator: "/").last else { return }
        if program.hasPrefix("python3.") && program.dropFirst(8).allSatisfy(\.isNumber) { program = "python3" }
        if program == "pip3" || (program.hasPrefix("pip3.") && program.dropFirst(5).allSatisfy(\.isNumber)) { program = "pip" }
        let isBuildTool = checkProjects && ["node", "bun", "deno", "pnpm", "yarn", "npm", "turbo", "vite",
                                             "rspack", "rsbuild", "tsc", "tsgo"].contains(program)
        switch program {
        case "brew": activeTools.insert("homebrew")
        case "ruby" where path.contains("/Homebrew/"): activeTools.insert("homebrew")
        case "swift-build", "swift-package", "swift-run", "swift-test": activeTools.insert("swiftpm")
        case "xcodebuild", "XCBBuildService", "XCBuildService", "swift-frontend", "swiftc", "clang", "clang++":
            activeTools.formUnion(["xcode", "swiftpm"])
        case "pip": activeTools.insert("pip")
        case "node", "bun", "deno", "python", "python3", "Python", "pnpm", "yarn", "npm",
             "turbo", "vite", "rspack", "rsbuild", "tsc", "tsgo":
            let managers: [String]
            switch program {
            case "node": managers = ["npm", "pnpm", "yarn"]
            case "bun": managers = ["bun"]
            case "python", "python3", "Python": managers = ["pip"]
            case "pnpm", "yarn", "npm":
                activeTools.insert(String(program))
                managers = []
            default: managers = []
            }
            guard isBuildTool || !managers.isEmpty else { return }
            var process = proc_bsdshortinfo()
            let capacity = Int32(MemoryLayout.size(ofValue: process))
            errno = 0
            guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &process, capacity) == capacity else {
                if errno != ESRCH { markUnchecked(managers, project: isBuildTool) }
                return
            }
            guard process.pbsi_uid == geteuid() else { return }
            if isBuildTool { recordBuildDirectory(pid: pid) }
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            let roots = managers.map { manager in
                let suffix = manager == "npm" ? "/.npm/_cacache" : "/Library/Caches/" + (manager == "yarn" ? "Yarn" : manager)
                return (manager, home + suffix)
            }
            let stride = MemoryLayout<proc_fdinfo>.stride
            errno = 0
            let needed = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
            guard needed > 0, needed < 8_000_000 else {
                if needed > 0 || errno != ESRCH { markUnchecked(managers, project: isBuildTool) }
                return
            }
            var descriptors = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(needed) / stride + 32)
            errno = 0
            let size = descriptors.withUnsafeMutableBytes {
                proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count))
            }
            guard size > 0, Int(size) < descriptors.count * stride, Int(size) % stride == 0 else {
                if size > 0 || errno != ESRCH { markUnchecked(managers, project: isBuildTool) }
                return
            }
            for fd in descriptors.prefix(Int(size) / stride) where fd.proc_fdtype == PROX_FDTYPE_VNODE {
                var info = vnode_fdinfowithpath()
                let capacity = Int32(MemoryLayout.size(ofValue: info))
                errno = 0
                guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDVNODEPATHINFO, &info, capacity) == capacity else {
                    // A descriptor may close or its process exit during enumeration.
                    if errno == ESRCH { return }
                    if errno == EBADF { continue }
                    markUnchecked(managers, project: isBuildTool)
                    return
                }
                let value = withUnsafeBytes(of: &info.pvip.vip_path) { bytes -> String? in
                    guard let end = bytes.firstIndex(of: 0) else { return nil }
                    return String(bytes: bytes[..<end], encoding: .utf8)
                }
                guard let value, value.hasPrefix("/") else {
                    markUnchecked(managers, project: isBuildTool)
                    continue
                }
                if isBuildTool, value.contains("/.next/") || value.contains("/node_modules/.vite/")
                    || value.contains("/node_modules/.cache/") || value.hasSuffix("/tsconfig.tsbuildinfo") {
                    buildPaths.insert(value)
                }
                for (manager, root) in roots where value == root || value.hasPrefix(root + "/") {
                    activeTools.insert(manager)
                }
            }
        default: break
        }
    }

    private mutating func markUnchecked(_ managers: [String], project: Bool) {
        uncheckedTools.formUnion(managers)
        if project { buildPathsIncomplete = true }
    }
}

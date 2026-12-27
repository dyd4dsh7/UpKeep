import Darwin
import Foundation

/// Downloads, compiler output and other files a tool can fetch or build again.
/// Never the pnpm store or npx environments, which installed commands can link
/// into or run from. Never a Corepack runtime, Xcode archives, installed tools
/// or a simulator's apps and documents.
struct DeveloperCache: Equatable, Sendable {
    let path: String
    let name: String
    let label: String
    let manager: String
    /// Costs more than a quick rebuild. Never selected in bulk.
    var individual = false
    var note: String?
    /// The simulator that owns this folder.
    var device: String?

    var group: CleanupGroup {
        switch manager {
        case "xcode": .xcode
        case "simulator", "android-emulator": .simulators
        case ClaudeScratch.manager: .scratch
        case TemporaryFolder.manager: .temporary
        default: .developer
        }
    }
    var isArchive: Bool { path.hasPrefix(Self.brewDownloads + "/") }
    static let archiveDays = 30
    /// The chat’s project folder, for a Claude scratch folder.
    var scratchProject: String? { isScratch ? ClaudeScratch.parts(path)?.project : nil }
    var scratchChat: String? { isScratch ? ClaudeScratch.parts(path)?.chat : nil }
    /// Made for one job and left behind. Never a cache a tool will rebuild.
    var isScratch: Bool { manager == ClaudeScratch.manager || isTemporary }
    var isTemporary: Bool { manager == TemporaryFolder.manager }
    /// Everything a command printed, which can run to gigabytes.
    var isOutput: Bool { isScratch && ClaudeScratch.isOutput(path) }
    var isFile: Bool { isArchive || isOutput }

    func permits(_ file: CleanerFile) -> Bool {
        if isScratch { return ClaudeScratch.permits(file, path: path) }
        return isArchive ? !file.isDirectory && file.lastChange.timeIntervalSinceNow <= -Double(Self.archiveDays) * 86_400
                         : file.isDirectory
    }

    /// Folders identified by their name alone must also hold only what the
    /// tool writes there. Anything else keeps the whole folder.
    var entries: CleanerFile.EntryRule? {
        if manager == "updater" {
            return { name, depth, directory, parent in
                if directory { return depth == 1 && name == "pending" }
                guard depth == 1 || (depth == 2 && parent == "pending") else { return false }
                return name == "update-info.json" || name.hasSuffix(".blockmap")
                    || [".zip", ".dmg", ".pkg"].contains(where: name.lowercased().hasSuffix)
            }
        }
        if path.hasPrefix(Self.userCache + "/") {
            return { name, depth, _, _ in depth > 1 || Self.derivedContents.contains(name) }
        }
        return nil
    }

    var targets: Set<MutationTarget> {
        var result: Set<MutationTarget> = [.packageEnvironment(manager)]
        if manager == "pip" { result.insert(.packageEnvironment("python-runtime")) }
        if manager == "cargo" { result.insert(.packageEnvironment("rust-toolchain")) }
        return result
    }

    private init(_ path: String, _ name: String, _ label: String, _ manager: String,
                 individual: Bool = false, note: String? = nil, device: String? = nil) {
        self.path = path
        self.name = name
        self.label = label
        self.manager = manager
        self.individual = individual
        self.note = note
        self.device = device
    }

    private static let fixed: [Self] = [
        Self(".npm/_cacache", "npm", "Package downloads", "npm"),
        Self("Library/Caches/node-gyp", "node-gyp", "Node.js headers", "npm"),
        Self("Library/Caches/bun/@t@", "Bun", "Transpiler cache", "bun"),
        Self(".bun/install/cache", "Bun", "Package downloads", "bun", individual: true,
             note: "Bun will download packages again. Installed copies can share disk space with this cache, so you may get back less than shown."),
        Self("Library/Caches/Yarn/v6", "Yarn", "Package cache", "yarn"),
        Self("Library/Caches/pip/http-v2", "pip", "HTTP downloads", "pip"),
        Self("Library/Caches/pip/wheels", "pip", "Built wheels", "pip"),
        Self("Library/Caches/Homebrew/api", "Homebrew", "Package catalog", "homebrew"),
        Self("Library/Caches/Homebrew/bootsnap", "Homebrew", "Ruby bytecode", "homebrew"),
        Self("Library/Caches/org.swift.swiftpm/manifests", "SwiftPM", "Package manifests", "swiftpm"),
        Self("Library/Caches/org.swift.swiftpm/artifacts", "SwiftPM", "Downloaded artifacts", "swiftpm"),
        Self("Library/Caches/org.swift.swiftpm/repositories", "SwiftPM", "Package repositories", "swiftpm"),
        Self("Library/Caches/CocoaPods", "CocoaPods", "Pod downloads", "cocoapods"),
        Self("Library/Caches/go-build", "Go", "Build cache", "go"),
        Self(".cargo/registry/cache", "Cargo", "Crate downloads", "cargo"),
        Self(".cargo/registry/src", "Cargo", "Extracted crates", "cargo"),
        Self(".gradle/caches", "Gradle", "Build and dependency cache", "gradle", individual: true,
             note: "The next Android or Gradle build will download its dependencies again."),
        Self(".gradle/wrapper/dists", "Gradle", "Downloaded Gradle versions", "gradle", individual: true,
             note: "Each project will download the Gradle version it needs again."),
        Self("Library/Caches/electron", "Electron", "Runtime downloads", "electron"),
        Self("Library/Caches/electron-builder", "electron-builder", "Packaging tools", "electron"),
        Self("Library/Developer/Xcode/DerivedData/SDKExplicitPrecompiledModules", "Xcode", "Precompiled SDK modules", "xcode"),
        Self("Library/Developer/Xcode/DerivedData/SDKStatCaches.noindex", "Xcode", "SDK file metadata", "xcode"),
        Self("Library/Developer/Xcode/DerivedData/CompilationCache.noindex", "Xcode", "Compilation cache", "xcode"),
        Self("Library/Developer/Xcode/DerivedData/ModuleCache.noindex", "Xcode", "Module cache", "xcode")
    ]

    private static let pnpm = "Library/Caches/pnpm"
    private static let derived = "Library/Developer/Xcode/DerivedData"
    private static let brewDownloads = "Library/Caches/Homebrew/downloads"
    private static let caches = "Library/Caches"
    private static let playwright = "Library/Caches/ms-playwright"
    private static let userCache = ".cache"
    private static let androidDevices = ".android/avd"
    private static let deviceSupport = ["iOS", "watchOS", "tvOS", "visionOS"].map { "Library/Developer/Xcode/\($0) DeviceSupport" }
    private static let roots = [pnpm, derived, brewDownloads, playwright, caches, userCache, androidDevices, SimulatorDevice.root] + deviceSupport

    /// Custom -derivedDataPath folders one level inside ~/.cache/<name>.
    private static let derivedNames = ["dd", "DerivedData", "derived-data"]
    private static let derivedContents: Set<String> = [
        "Build", "Logs", "Index.noindex", "ModuleCache.noindex", "CompilationCache.noindex", "SDKExplicitPrecompiledModules",
        "SDKStatCaches.noindex", "SourcePackages", "TextIndex", "info.plist", ".DS_Store"
    ]

    private static func group(of root: String) -> CleanupGroup {
        if root == SimulatorDevice.root || root == androidDevices { return .simulators }
        return root == derived || root == userCache || deviceSupport.contains(root) ? .xcode : .developer
    }

    private static func dynamic(root: String, name: String, library: URL) -> [Self] {
        guard !name.hasPrefix("."), !name.contains("/"), !name.contains(where: \.isNewline) else { return [] }
        switch root {
        case brewDownloads:
            // Only completed, hash-prefixed downloads. Ignore partial downloads and lock files.
            guard name.wholeMatch(of: /[a-f0-9]{64}--[A-Za-z0-9_+@%.-]+\.(?:tar\.gz|tar\.xz|tar\.bz2|tgz|zip|dmg|pkg)/) != nil
            else { return [] }
            return [Self("\(root)/\(name)", "Homebrew", String(name.dropFirst(66)), "homebrew")]
        case pnpm:
            let version = name.dropFirst()
            guard name.hasPrefix("v"), (1...3).contains(version.count), version.allSatisfy({ $0.isASCII && $0.isNumber })
            else { return [] }
            return ["metadata", "metadata-full", "metadata-full-filtered"].map {
                Self("\(pnpm)/\(name)/\($0)", "pnpm", "Registry \($0.replacingOccurrences(of: "-", with: " "))", "pnpm")
            }
        case playwright:
            guard name.wholeMatch(of: /(?:chromium|chromium_headless_shell|firefox|webkit|ffmpeg)-[0-9]+/) != nil else { return [] }
            return [Self("\(root)/\(name)", "Playwright", name.replacingOccurrences(of: "_", with: " "), "playwright",
                         individual: true, note: "Run “npx playwright install” to download this browser again.")]
        case caches:
            guard name.hasSuffix("-updater"), name.count > 8 else { return [] }
            return [Self("\(root)/\(name)", String(name.dropLast(8)), "Downloaded app updates", "updater", individual: true,
                         note: "The app may download a waiting update again.")]
        case userCache:
            return derivedNames.map {
                Self("\(root)/\(name)/\($0)", "Xcode · \(name)", "Build folder", "xcode", individual: true,
                     note: "Holds built apps and indexes. The next build starts from scratch.")
            }
        case androidDevices:
            // Only the state the emulator saves by itself on exit. Snapshots
            // someone named, apps and storage live beside it and stay in place.
            guard name.hasSuffix(".avd"), name.count > 4 else { return [] }
            let device = name.dropLast(4).replacingOccurrences(of: "_", with: " ")
            return [Self("\(root)/\(name)/snapshots/default_boot", "\(device) · Android", "Quick Boot state", "android-emulator",
                         individual: true, note: "The emulator does a full start next time. Apps and files stay. Anything left open in it closes.")]
        case SimulatorDevice.root:
            return simulator(name, library: library)
        case derived:
            guard let dash = name.lastIndex(of: "-"), dash != name.startIndex else { return [] }
            let hash = name[name.index(after: dash)...]
            guard hash.count == 28, hash.allSatisfy({ $0.isASCII && $0.isLowercase }) else { return [] }
            let project = String("Xcode · " + name[..<dash])
            return [
                Self("\(derived)/\(name)/Build/Intermediates.noindex", project, "Build intermediates", "xcode"),
                Self("\(derived)/\(name)/Index.noindex", project, "Project index", "xcode"),
                Self("\(derived)/\(name)/SourcePackages", project, "Swift package checkouts", "xcode"),
                Self("\(derived)/\(name)/Build/Products", project, "Built apps", "xcode", individual: true,
                     note: "Quit any app you run from this folder first. Xcode builds it again.")
            ]
        default:
            guard deviceSupport.contains(root), name.first?.isNumber == true || name.contains("(") else { return [] }
            return [Self("\(root)/\(name)", name, "Device support files", "xcode", individual: true,
                         note: "Xcode copies these again the next time you connect a device running this version.")]
        }
    }

    /// Only system files iOS writes again after the next boot. Installed apps,
    /// their data, accounts, photos and settings stay in place.
    private static func simulator(_ name: String, library: URL) -> [Self] {
        let folder = library.deletingLastPathComponent().appendingPathComponent(SimulatorDevice.root, isDirectory: true)
            .appendingPathComponent(name, isDirectory: true)
        guard UUID(uuidString: name) != nil, let device = SimulatorDevice.read(folder) else { return [] }
        let title = [device.name, device.runtimeName].compactMap { $0 }.joined(separator: " · ")
        func item(_ path: String, _ label: String, individual: Bool = false, note: String? = nil) -> Self {
            Self("\(SimulatorDevice.root)/\(name)/data/\(path)", title, label, "simulator",
                 individual: individual, note: note, device: name)
        }
        return [
            item("private/var/MobileAsset", "Downloaded system assets",
                 note: "iOS downloads the voices, fonts and models it needs again after the next boot."),
            item("var/db/diagnostics", "System logs", note: "Removes this simulator’s past system logs."),
            item("var/db/uuidtext", "Log symbols", note: "Removes the text used to read this simulator’s past system logs."),
            item("Library/Caches", "System caches", note: "iOS rebuilds these after the next boot."),
            item("Library/Application Support/PRBPosterExtensionDataStore", "Wallpaper snapshots", individual: true,
                 note: "Resets this simulator’s wallpaper and Lock Screen.")
        ]
    }

    private static func scratch(_ path: String, library: URL) -> Self? {
        if TemporaryFolder.matches(path) {
            return Self(path, (path as NSString).lastPathComponent, "Temporary folder", TemporaryFolder.manager, individual: true,
                        note: "Can hold work a script or tool never copied out. Check it in Finder first.")
        }
        guard let (project, chat) = ClaudeScratch.parts(path) else { return nil }
        let title = ClaudeScratch.title(project, home: library.deletingLastPathComponent())
        if ClaudeScratch.isOutput(path) {
            return Self(path, "\(title) · Claude", "Command output · Chat \(chat.prefix(8))", ClaudeScratch.manager, individual: true,
                        note: "Holds everything a command printed. If you reopen this chat, Claude can’t read it again.")
        }
        return Self(path, "\(title) · Claude", "Chat \(chat.prefix(8))", ClaudeScratch.manager, individual: true,
                    note: "Can hold work Claude never copied out. If you reopen this chat, it won’t find these files.")
    }

    func url(in library: URL) -> URL {
        if isScratch { return URL(fileURLWithPath: path, isDirectory: !isOutput) }
        return library.deletingLastPathComponent().appendingPathComponent(path, isDirectory: !isArchive)
    }

    /// Matching doesn't require the original item to exist during Put Back.
    static func match(_ url: URL, library: URL) -> Self? {
        if let cache = scratch(url.path, library: library) { return cache }
        if let cache = fixed.first(where: { $0.url(in: library).path == url.path }) { return cache }
        for root in roots {
            let prefix = library.deletingLastPathComponent().appendingPathComponent(root).path + "/"
            guard url.path.hasPrefix(prefix),
                  let name = url.path.dropFirst(prefix.count).split(separator: "/").first else { continue }
            if let cache = dynamic(root: root, name: String(name), library: library).first(where: {
                $0.url(in: library).path == url.path
            }) { return cache }
        }
        return nil
    }

    static func locations(in library: URL, groups: Set<CleanupGroup>, warnings: inout [String]) throws -> [Self] {
        var result = fixed.filter { groups.contains($0.group) }
        if groups.contains(.scratch) {
            result += try ClaudeScratch.paths(home: library.deletingLastPathComponent(), warnings: &warnings)
                .compactMap { scratch($0, library: library) }
        }
        if groups.contains(.temporary) {
            result += try TemporaryFolder.paths(warnings: &warnings).compactMap { scratch($0, library: library) }
        }
        for root in roots where groups.contains(group(of: root)) {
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
                for name in listing.names { result += dynamic(root: root, name: name, library: library) }
            } catch is CancellationError { throw CancellationError() }
            catch { warnings.append("Couldn’t inspect ~/\(root). Its contents are protected.") }
        }
        return result
    }

    func protection(running: RunningApplications, library: URL, file: CleanerFile? = nil) -> String? {
        if let device {
            let folder = library.deletingLastPathComponent().appendingPathComponent(SimulatorDevice.root, isDirectory: true)
                .appendingPathComponent(device, isDirectory: true)
            guard SimulatorDevice.read(folder)?.isShutDown == true else {
                return "This simulator is running. Shut it down and scan again."
            }
        }
        if isTemporary {
            if running.usesScratch(path) { return "Something is still using this folder. Close it and scan again." }
        } else if isScratch {
            let used = running.usesScratch(path) || ClaudeScratch.parts(path).map {
                ClaudeScratch.Activity(home: library.deletingLastPathComponent()).isActive(project: $0.project, chat: $0.chat)
            } ?? true
            if used { return "This chat or something it started is still active. Close it and scan again." }
        }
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
        if path.contains("/ms-playwright/") { activeTools.insert("playwright") }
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
        case "emulator" where path.contains("/emulator/"): activeTools.insert("android-emulator")
        case _ where program.hasPrefix("qemu-system-"): activeTools.insert("android-emulator")
        case "java": activeTools.insert("gradle")
        case "go", "gopls": activeTools.insert("go")
        case "cargo", "rustc", "rust-analyzer": activeTools.insert("cargo")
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
            } + (managers.contains("bun") ? [("bun", home + "/.bun/install/cache")] : [])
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

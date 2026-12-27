import Darwin
import Foundation

/// A project inside the selected folder. Look for manifests by name in nearby
/// folders. Never read a manifest, open source files or run project tools.
struct ProjectCache: Equatable, Sendable {
    enum Kind: String, CaseIterable, Sendable {
        case turbo = ".next/cache/turbopack"
        case devTurbo = ".next/dev/cache/turbopack"
        case webpack = ".next/cache/webpack"
        case devWebpack = ".next/dev/cache/webpack"
        case images = ".next/cache/images"
        case devImages = ".next/dev/cache/images"
        case fetch = ".next/cache/fetch-cache"
        case devFetch = ".next/dev/cache/fetch-cache"
        case devServer = ".next/dev/server/chunks"
        case devStatic = ".next/dev/static/chunks"
        case vite = "node_modules/.vite/deps"
        case webpackModules = "node_modules/.cache/webpack"
        case rspack = "node_modules/.cache/rspack"
        case brotli = "node_modules/.cache/brotli"
        case ark = "node_modules/.cache/ark"
        case turborepo = ".turbo/cache"
        case typeScript = "tsconfig.tsbuildinfo"
        case packages = "node_modules"
        case swift = ".build"
        case android = "build/intermediates"
        case cargoDebug = "target/debug"
        case cargoRelease = "target/release/deps"

        var isFile: Bool { self == .typeScript }
        /// Compilers and package managers write links and app bundles here.
        var buildOutput: Bool {
            switch self {
            case .packages, .swift, .android, .cargoDebug, .cargoRelease: true
            default: false
            }
        }
        /// The file that makes this folder generated output rather than an
        /// ordinary directory with the same name.
        var markers: [String] {
            switch self {
            case .packages: ["package-lock.json", "npm-shrinkwrap.json", "pnpm-lock.yaml", "yarn.lock", "bun.lock", "bun.lockb"]
            case .swift: ["Package.swift"]
            case .android: ["build.gradle", "build.gradle.kts"]
            case .cargoDebug, .cargoRelease: ["target/CACHEDIR.TAG"]
            default: ["package.json"]
            }
        }
        /// A tool that works on the project without its folder as the working directory.
        var tool: String? {
            switch self {
            case .swift: "swiftpm"
            case .android: "gradle"
            case .cargoDebug, .cargoRelease: "cargo"
            default: nil
            }
        }
        var isDevelopmentChunk: Bool { self == .devServer || self == .devStatic }

        var label: String {
            switch self {
            case .turbo: "Turbopack build"
            case .devTurbo: "Turbopack dev"
            case .webpack: "Webpack build"
            case .devWebpack: "Webpack dev"
            case .images: "Next.js images"
            case .devImages: "Next.js dev images"
            case .fetch: "Next.js fetch cache"
            case .devFetch: "Next.js dev fetch cache"
            case .devServer: "Next.js dev server chunks"
            case .devStatic: "Next.js dev browser chunks"
            case .vite: "Vite pre-bundles"
            case .webpackModules: "Webpack modules"
            case .rspack: "Rspack build cache"
            case .brotli: "Brotli compression cache"
            case .ark: "ArkType cache"
            case .turborepo: "Turborepo cache"
            case .typeScript: "TypeScript build info"
            case .packages: "Installed packages"
            case .swift: "Swift build folder"
            case .android: "Android build files"
            case .cargoDebug: "Rust debug build"
            case .cargoRelease: "Rust release build files"
            }
        }

        var warning: String {
            switch self {
            case .devServer, .devStatic:
                "Next.js will need to rebuild these development chunks. Stop the development server before removing them."
            case .packages:
                "The project won’t run until you install its packages again. Any edits made inside node_modules will be lost."
            case .swift: "The next Swift build starts from scratch and may download packages again."
            default: "The next build may be slower. Stop any development servers and builds first."
            }
        }

        var evidence: String {
            switch self {
            case .devServer, .devStatic:
                "Generated scripts, styles and source maps under .next/dev. Production builds, source files and installed packages stay in place."
            case .packages: "This project has a lockfile, so its package manager can install the same versions again."
            case .android: "Files Gradle makes while building. Finished APK and AAB files stay in place."
            case .cargoRelease: "Compiled dependencies. Finished release programs stay in place."
            default: "Generated files in a recognized project cache. Source files stay in place."
            }
        }

        private static let swiftContents: Set<String> = [
            "artifacts", "checkouts", "repositories", "registry", "plugins", "prebuilts", "index-build", "debug", "release", "out",
            "CACHEDIR.TAG", ".lock", "manifest.pif", "build.db", "workspace-state.json", ".DS_Store"
        ]

        private static func rspackEntry(_ name: String, depth: Int, directory: Bool, parent: String) -> Bool {
            if directory {
                switch depth {
                case 1: return name.wholeMatch(of: /(?:development|production)-[A-Za-z0-9_-]+-compiler-default/) != nil
                case 2: return name == "_stale" || name == "arktype" || name.wholeMatch(of: /rspack_v_[a-f0-9]{16}/) != nil
                case 3:
                    return parent.hasPrefix("rspack_v_") && ["meta", "snapshot_build", "snapshot_file", "snapshot_missing",
                        "snapshot_context", "occasion_make_module_graph", "occasion_minimize"].contains(name)
                default: return false
                }
            }
            switch depth {
            case 2: return name == "_meta"
            case 3: return parent == "arktype" && name.wholeMatch(of: /[A-Za-z0-9_%.-]*[a-z0-9]{10,}\.json/) != nil
            case 4: return name == "_meta" || name.wholeMatch(of: /[0-9]+\.pack/) != nil
            default: return false
            }
        }

        // Refuse the entire cache if an unexpected file or another level of
        // directories is present. New tool formats require an explicit review.
        var entries: CleanerFile.EntryRule {
            { name, depth, directory, parent in
                if self == .swift {
                    // A tool or script can keep its own files beside the build.
                    return depth > 1 || Self.swiftContents.contains(name) || name.hasPrefix(".buildSystem_")
                        || name.wholeMatch(of: /(?:arm64|arm64e|x86_64)-[a-z0-9.-]+/) != nil
                        || name.wholeMatch(of: /[a-z-]+\.(?:yaml|db|json|pif)/) != nil
                }
                if buildOutput { return true }
                guard !name.hasPrefix("."), !name.contains(where: \.isNewline) else { return false }
                switch self {
                case .typeScript: return false
                case .turborepo:
                    return !directory && depth == 1
                        && name.wholeMatch(of: /[0-9a-f]{16}(?:\.tar\.zst|-meta\.json|-manifest\.json)/) != nil
                case .devServer, .devStatic:
                    // Turbopack output only. A route tree, arbitrary JS file
                    // or media asset keeps the entire folder protected.
                    if directory { return depth == 1 && name == (self == .devServer ? "ssr" : "pages") }
                    if self == .devStatic, depth == 2, parent == "pages" { return name == "_app.js" || name == "_error.js" }
                    guard depth == 1 || (self == .devServer && depth == 2 && parent == "ssr") else { return false }
                    if name == "[turbopack]_runtime.js" || name == "[turbopack]_runtime.js.map" { return true }
                    if name.wholeMatch(of: /(?:[0-9a-z_-]{4}|node_modules)_next_dist_build_polyfills_polyfill-nomodule\.js(?:\.map)?/) != nil {
                        return true
                    }
                    // An anonymous chunk starts with the separator itself.
                    // A bare filename without a separator and hash is never enough.
                    return name.wholeMatch(of: /[a-zA-Z0-9_@%+().\[\]-]*_(?:[0-9a-f]{8}|[0-9a-z_-]{13})(?:\._(?:\.single)?)?\.(?:js|css)(?:\.map)?/) != nil
                case .fetch, .devFetch:
                    return !directory && depth == 1 && name.utf8.count == 64 && name.allSatisfy(\.isHexDigit)
                case .brotli:
                    return !directory && depth == 1 && name.utf8.count == 67 && name.hasSuffix(".br")
                        && name.dropLast(3).allSatisfy(\.isHexDigit)
                case .ark:
                    if directory { return depth == 1 && name.wholeMatch(of: /[A-Za-z0-9_-]{43}/) != nil }
                    return depth == 2 && name.wholeMatch(of: /[as]-[A-Za-z0-9_-]{43}\.json/) != nil
                case .rspack:
                    return Self.rspackEntry(name, depth: depth, directory: directory, parent: parent)
                default: break
                }
                if directory {
                    guard depth == 1 else { return false }
                    switch self {
                    case .vite: return false
                    case .turbo, .devTurbo: return name.first == "v" && name.contains("-")
                    case .images, .devImages: return name.count >= 32
                    default: return name.contains("production") || name.contains("development")
                    }
                }
                if self == .vite {
                    return depth == 1 && (name == "package.json" || name == "_metadata.json"
                        || name.hasSuffix(".js") || name.hasSuffix(".js.map"))
                }
                guard depth == 2 else { return false }
                switch self {
                case .turbo, .devTurbo:
                    if name == "CURRENT" || name == "LOG" { return true }
                    let parts = name.split(separator: ".", omittingEmptySubsequences: false)
                    return parts.count == 2 && !parts[0].isEmpty && parts[0].allSatisfy(\.isNumber)
                        && ["sst", "meta", "del"].contains(parts[1])
                case .webpack, .devWebpack, .webpackModules:
                    let parts = name.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
                    guard parts.count == 2, !parts[0].isEmpty, parts[0] == "index" || parts[0].allSatisfy(\.isNumber)
                    else { return false }
                    return ["pack", "pack.gz", "pack.br", "pack.old", "pack.gz.old", "pack.br.old"].contains(parts[1])
                case .images, .devImages:
                    let parts = name.split(separator: ".")
                    return parts.count >= 4 && parts[0].allSatisfy(\.isNumber) && parts[1].allSatisfy(\.isNumber)
                        && ["avif", "webp", "jpg", "jpeg", "png", "gif"].contains(parts.last ?? "")
                default: return false
                }
            }
        }
    }

    let root: URL
    let kind: Kind
    let manifest: FileIdentity
    private let developmentMarkers: [FileIdentity]
    var url: URL { root.appendingPathComponent(kind.rawValue, isDirectory: !kind.isFile) }

    private init?(root: URL, kind: Kind, manifest: FileIdentity) {
        self.root = root
        self.kind = kind
        self.manifest = manifest
        if kind == .typeScript, Self.manifest(in: root, named: "tsconfig.json") == nil { return nil }
        if kind.isDevelopmentChunk {
            let dev = root.appendingPathComponent(".next/dev", isDirectory: true)
            guard let build = Self.manifest(in: dev, named: "build-manifest.json"),
                  let routes = Self.manifest(in: dev, named: "routes-manifest.json"),
                  build.device == manifest.device, routes.device == manifest.device else { return nil }
            developmentMarkers = [build, routes]
        } else {
            developmentMarkers = []
        }
    }

    // Keep a stale, inaccessible or linked lock in place as well. Never
    // remove the lock or treat a failed lookup as evidence of inactivity.
    func checkDevelopmentLock() throws {
        guard kind.rawValue.hasPrefix(".next/dev/") else { return }
        let lock = root.appendingPathComponent(".next/dev/lock", isDirectory: false)
        guard try CleanerFile.identity(at: lock) == nil else { throw CleanerError.inUse }
    }

    /// A Next.js server records where it is listening in its own lock.
    private var developmentPort: Int? {
        struct Lock: Decodable { let port: Int? }
        let lock = root.appendingPathComponent(".next/dev/lock", isDirectory: false)
        guard let data = try? CleanerFile.readReceipt(lock, limit: 4_096) else { return nil }
        return (try? JSONDecoder().decode(Lock.self, from: data))?.port
    }

    static func suggestedFolder(in library: URL) -> URL? {
        let home = library.deletingLastPathComponent()
        return ["Github", "Developer", "Projects", "Code", "Sites"]
            .map { home.appendingPathComponent($0, isDirectory: true) }
            .first { validFolder($0, library: library) }
    }

    static func validFolder(_ url: URL, library: URL) -> Bool {
        (try? FileScanLocation.localFolder(url, in: library, excludingProjects: false)) != nil
    }

    private static func manifest(in root: URL, named name: String = "package.json") -> FileIdentity? {
        try? CleanerFile.withDirectory(root) { fd, folder in
            guard folder.st_uid == geteuid(), let file = try CleanerFile.attributes(in: fd, name: name),
                  file.st_mode & S_IFMT == S_IFREG, file.st_uid == geteuid(), file.st_nlink == 1,
                  file.st_dev == folder.st_dev, file.st_flags & UInt32(SF_DATALESS) == 0 else { return nil }
            return FileIdentity(file)
        }
    }

    static func recognizes(_ root: URL, in library: URL) -> Bool {
        validFolder(root, library: library) && manifest(in: root) != nil
    }

    private static func marker(for kind: Kind, in root: URL) -> FileIdentity? {
        kind.markers.lazy.compactMap { path in
            let url = root.appendingPathComponent(path, isDirectory: false)
            return manifest(in: url.deletingLastPathComponent(), named: url.lastPathComponent)
        }.first
    }

    /// Reconstruct only a recognized suffix beneath a real project. This
    /// works even when its cache is already in Trash.
    static func match(_ url: URL, library: URL) -> Self? {
        guard let kind = Kind.allCases.first(where: { url.path.hasSuffix("/" + $0.rawValue) }) else { return nil }
        let root = URL(fileURLWithPath: String(url.path.dropLast(kind.rawValue.count + 1)), isDirectory: true)
        guard validFolder(root, library: library), let marker = marker(for: kind, in: root) else { return nil }
        return Self(root: root, kind: kind, manifest: marker)
    }

    func protection(running: RunningApplications, file: CleanerFile? = nil) -> String? {
        if running.buildPathsIncomplete { return "Couldn’t check all running build tools. Try again after they finish." }
        do { try checkDevelopmentLock() }
        catch {
            if let port = developmentPort { return "The Next.js server on port \(port) is using this project. Stop it and scan again." }
            return "The Next.js development lock is present or couldn’t be checked. Stop the server and scan again."
        }
        if let tool = kind.tool, running.activeTools.contains(tool)
            || (tool == "swiftpm" && running.identifiers.contains("com.apple.dt.Xcode")) {
            return "A build tool is running and could be using this folder. Let it finish and scan again."
        }
        let project = root.path.lowercased()
        if running.buildPaths.contains(where: { path in
            let working = path.lowercased()
            if working == project || working.hasPrefix(project + "/") { return true }
            // A server started at the top of a monorepo can serve this package.
            return project.hasPrefix(working + "/") && Self.manifest(in: URL(fileURLWithPath: path, isDirectory: true)) != nil
        }) { return "A build tool or development server is using this project. Stop it and scan again." }
        if let file, file.lastChange.timeIntervalSinceNow > -3_600 {
            return "This cache changed within an hour of the scan. Let it settle and scan again."
        }
        return nil
    }

    private static let projectFiles: Set<String> = [
        "package.json", "Package.swift", "Cargo.toml", "build.gradle", "build.gradle.kts"
    ]
    private static let skippedFolders: Set<String> = [
        "node_modules", "build", "dist", "out", "target", "pods", "vendor", "library", "applications", "deriveddata", "carthage"
    ]

    /// Breadth first, so a large repository can't use the whole budget before
    /// its neighbours are checked. Packages in a monorepo and native folders
    /// inside a JavaScript app are often three or four levels down.
    private static func roots(in folder: URL, result: inout CleanupScan) throws -> [URL] {
        var found = [URL]()
        var level = [folder]
        var checked = 0, truncated = false, failed = false
        for depth in 0...5 {
            var next = [URL]()
            for directory in level {
                try Task.checkCancellation()
                guard checked < 10_000 else { truncated = true; break }
                checked += 1
                do {
                    try CleanerFile.withDirectory(directory, listing: true) { fd, info in
                        guard info.st_uid == geteuid() else { return }
                        let listing = try CleanerFile.boundedNames(in: fd, limit: 2_000)
                        if listing.truncated { truncated = true }
                        if listing.failure != nil { failed = true }
                        if !projectFiles.isDisjoint(with: listing.names) { found.append(directory) }
                        guard depth < 5 else { return }
                        for name in listing.names.sorted() where !name.hasPrefix(".") && !skippedFolders.contains(name.lowercased()) {
                            guard let item = try? CleanerFile.attributes(in: fd, name: name),
                                  item.st_mode & S_IFMT == S_IFDIR, item.st_dev == info.st_dev else { continue }
                            next.append(directory.appendingPathComponent(name, isDirectory: true))
                        }
                    }
                } catch is CancellationError { throw CancellationError() }
                catch {
                    if depth == 0 { throw error }
                    failed = true
                }
            }
            level = next
        }
        if truncated { result.warnings.append("Partial project scan. Choose a smaller folder to check every project.") }
        if failed { result.warnings.append("Some project folders couldn’t be listed. Choose one directly to check it.") }
        return found
    }

    static func append(folder: URL, options: CleanerOptions, library: URL, running: RunningApplications,
                       to result: inout CleanupScan,
                       progress: CleanerScan.Progress) async throws {
        guard validFolder(folder, library: library) else {
            result.warnings.append("Choose a local project folder in your home directory, outside Library and Applications.")
            return
        }
        let candidates: [URL]
        do { candidates = try roots(in: folder, result: &result) }
        catch is CancellationError { throw CancellationError() }
        catch {
            result.warnings.append("Couldn’t list projects here. Choose an accessible project folder or a smaller parent folder.")
            return
        }
        let projects = try candidates.filter { root in
            try Task.checkCancellation()
            return !result.exclusions.excludes(root) && validFolder(root, library: library)
        }
        if projects.isEmpty { result.warnings.append("No JavaScript, Swift, Android or Rust projects found here. Choose a project or its parent folder.") }
        // Removing a folder takes its contents too. List a cache inside
        // node_modules only when the whole folder isn't on offer.
        let kinds = Kind.allCases.filter { kind in
            if kind == .packages { return options.includeInstalledPackages }
            return options.includeDevelopmentChunks || !kind.isDevelopmentChunk
        }
        try await CleanerScan.measure(projects, label: "Checking projects…", result: &result, progress: progress) { root, result in
            let parent = String(root.path.dropFirst(folder.path.count).drop { $0 == "/" })
            let name = parent.isEmpty ? root.lastPathComponent : parent
            let packages = options.includeInstalledPackages && marker(for: .packages, in: root) != nil
            for kind in kinds {
                try Task.checkCancellation()
                if packages, kind != .packages, kind.rawValue.hasPrefix(Kind.packages.rawValue + "/") { continue }
                guard let marker = marker(for: kind, in: root),
                      let cache = Self(root: root, kind: kind, manifest: marker) else { continue }
                let url = cache.url
                guard !result.exclusions.excludes(url, protectContents: true),
                      CleanerFile.scanExists(url, warnings: &result.warnings) else { continue }
                let owner = AppDataLocator.Owner(name: name, identifier: "", appPath: nil)
                do {
                    let file = try CleanerFile.preview(url, regularFileOnly: kind.isFile, entries: kind.entries,
                                                       buildOutput: kind.buildOutput)
                    guard file.isDirectory != kind.isFile, file.identity.device == marker.device,
                          file.identity.device == (try CleanerFile.identity(at: library))?.device else { throw CleanerFile.Problem.unsafe }
                    guard file.count > 0, file.bytes > 0 else { continue }
                    let status: CleanupLock = running.buildPathsIncomplete ? .unknownActivity :
                        cache.protection(running: running) != nil ? .active : .recent
                    result.items.append(.init(url: url, kind: .cache, owner: owner, file: file,
                        protection: cache.protection(running: running, file: file), source: .project, project: cache, lock: status))
                } catch is CancellationError { throw CancellationError() }
                catch {
                    result.items.append(.init(url: url, kind: .cache, owner: owner, file: nil,
                                             protection: error.localizedDescription, source: .project, project: cache,
                                             lock: .inspectionFailure(error)))
                }
            }
        }
    }
}

extension RunningApplications {
    /// Only inspect working directories for recognized build runtimes during
    /// an opt-in project scan. No command lines or source contents are read.
    mutating func recordBuildDirectory(pid: pid_t) {
        var paths = proc_vnodepathinfo()
        let capacity = Int32(MemoryLayout.size(ofValue: paths))
        errno = 0
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &paths, capacity) == capacity else {
            if errno != ESRCH { buildPathsIncomplete = true }
            return
        }
        let path = withUnsafeBytes(of: &paths.pvi_cdir.vip_path) { bytes -> String? in
            guard let end = bytes.firstIndex(of: 0) else { return nil }
            return String(bytes: bytes[..<end], encoding: .utf8)
        }
        if let path, path.hasPrefix("/") { buildPaths.insert(path) }
        else { buildPathsIncomplete = true }
    }
}

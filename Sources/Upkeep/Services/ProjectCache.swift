import Darwin
import Foundation

/// A user-selected project (or a direct child of the selected folder).
/// Never traverse the workspace, read manifests or run project tools.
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
        case typeScript = "tsconfig.tsbuildinfo"

        var isFile: Bool { self == .typeScript }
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
            case .typeScript: "TypeScript build info"
            }
        }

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
                guard !name.hasPrefix("."), !name.contains(where: \.isNewline) else { return false }
                switch self {
                case .typeScript: return false
                case .devServer, .devStatic:
                    // Turbopack output only. A route tree, arbitrary JS file
                    // or media asset keeps the entire folder protected.
                    if directory { return self == .devServer && name == "ssr" && depth == 1 }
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

    /// Reconstruct only a recognized suffix beneath a real project. This
    /// works even when its cache is already in Trash.
    static func match(_ url: URL, library: URL) -> Self? {
        guard let kind = Kind.allCases.first(where: { url.path.hasSuffix("/" + $0.rawValue) }) else { return nil }
        let root = URL(fileURLWithPath: String(url.path.dropLast(kind.rawValue.count + 1)), isDirectory: true)
        guard validFolder(root, library: library), let marker = manifest(in: root) else { return nil }
        return Self(root: root, kind: kind, manifest: marker)
    }

    func protection(running: RunningApplications, file: CleanerFile? = nil) -> String? {
        if running.buildPathsIncomplete { return "Couldn’t check all running build tools. Try again after they finish." }
        do { try checkDevelopmentLock() }
        catch { return "The Next.js development lock is present or couldn’t be checked. Stop the server and scan again." }
        let project = root.path.lowercased()
        if running.buildPaths.contains(where: { path in
            let working = path.lowercased()
            return working == project || working.hasPrefix(project + "/")
        }) { return "A build tool or development server is using this project. Stop it and scan again." }
        if let file, file.lastChange.timeIntervalSinceNow > -3_600 {
            return "This cache changed within an hour of the scan. Let it settle and scan again."
        }
        return nil
    }

    static func append(folder: URL, includeDevelopmentChunks: Bool, library: URL, running: RunningApplications,
                       to result: inout CleanupScan,
                       progress: CleanerScan.Progress) async throws {
        guard validFolder(folder, library: library) else {
            result.warnings.append("Choose a local project folder in your home directory, outside Library and Applications.")
            return
        }
        var roots = [folder]
        if manifest(in: folder) == nil {
            do {
                let listing = try CleanerFile.withDirectory(folder, listing: true) { fd, _ in
                    try CleanerFile.boundedNames(in: fd, limit: 250)
                }
                if listing.truncated {
                    result.warnings.append("Partial project scan. Only 250 entries were checked. Choose a smaller folder to see more.")
                }
                if listing.failure != nil {
                    result.warnings.append("Couldn’t finish listing projects. Choose a project folder directly to check it.")
                }
                roots = listing.names.filter { !$0.hasPrefix(".") }.sorted().map { folder.appendingPathComponent($0, isDirectory: true) }
            } catch is CancellationError { throw CancellationError() }
            catch {
                result.warnings.append("Couldn’t list projects here. Choose an accessible project folder or a smaller parent folder.")
                return
            }
        }
        let projects = try roots.compactMap { root -> (URL, FileIdentity)? in
            try Task.checkCancellation()
            guard !result.exclusions.excludes(root), validFolder(root, library: library),
                  let marker = manifest(in: root) else { return nil }
            return (root, marker)
        }
        if projects.isEmpty { result.warnings.append("No package.json found here or one folder down. Choose a JavaScript project or its parent.") }
        for (index, project) in projects.enumerated() {
            let (root, marker) = project
            await progress("Checking project \(index + 1) of \(projects.count)…")
            for kind in Kind.allCases where includeDevelopmentChunks || !kind.isDevelopmentChunk {
                try Task.checkCancellation()
                guard let cache = Self(root: root, kind: kind, manifest: marker) else { continue }
                let url = cache.url
                guard !result.exclusions.excludes(url, protectContents: true),
                      CleanerFile.scanExists(url, warnings: &result.warnings) else { continue }
                let owner = AppDataLocator.Owner(name: root.lastPathComponent, identifier: "", appPath: nil)
                do {
                    let file = try CleanerFile.preview(url, regularFileOnly: kind.isFile, entries: kind.entries)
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

import Foundation

/// Disjoint, local storage areas. The raw keys, never folder or device
/// names, identify the totals kept between on-demand scans.
enum StorageArea: String, CaseIterable, Sendable {
    // Give even a single worker two quick locations first. On normal
    // power, the deep simulator tree can then overlap the remaining work.
    case userApplications, logs, simulators, caches, applications, xcode, archives
    case pnpm, bun, npm, npx, corepack, recovery

    var title: String {
        switch self {
        case .applications: "Applications"
        case .userApplications: "My Applications"
        case .caches: "App caches"
        case .logs: "Logs"
        case .xcode: "Xcode build data"
        case .simulators: "Simulator devices"
        case .archives: "Xcode archives"
        case .pnpm: "pnpm package store"
        case .bun: "Bun package cache"
        case .npm: "npm package cache"
        case .npx: "npx environments"
        case .corepack: "Corepack runtimes"
        case .recovery: "Upkeep backups"
        }
    }

    var url: URL {
        if self == .applications { return URL(fileURLWithPath: "/Applications", isDirectory: true) }
        let relative = switch self {
        case .applications, .userApplications: "Applications"
        case .caches: "Library/Caches"
        case .logs: "Library/Logs"
        case .xcode: "Library/Developer/Xcode/DerivedData"
        case .simulators: "Library/Developer/CoreSimulator/Devices"
        case .archives: "Library/Developer/Xcode/Archives"
        case .pnpm: "Library/pnpm/store"
        case .bun: ".bun/install/cache"
        case .npm: ".npm/_cacache"
        case .npx: ".npm/_npx"
        case .corepack: ".cache/node/corepack"
        case .recovery: "Library/Application Support/Upkeep/Backups"
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(relative, isDirectory: true)
    }

    var symbol: String {
        switch self {
        case .applications, .userApplications: "square.grid.2x2"
        case .caches: "square.stack.3d.up"
        case .logs: "doc.text"
        case .xcode: "hammer"
        case .simulators: "iphone.gen3"
        case .archives: "archivebox"
        case .recovery: "clock.arrow.circlepath"
        default: "shippingbox"
        }
    }

    var guidance: String {
        switch self {
        case .applications, .userApplications: "Review individual apps in Uninstaller. Some apps use vendor tools or Homebrew."
        case .caches: "Cleaner checks supported cache locations and protects active apps and unknown data."
        case .logs: "Review supported logs in Cleaner. You may need recent reports for troubleshooting."
        case .xcode: "Use Cleaner to find build files, module caches, package checkouts and indexes."
        case .simulators: "Cleaner can remove logs, caches and system downloads from shut-down devices. Delete whole devices in Xcode’s Devices and Simulators window."
        case .archives: "These builds can include signing and crash symbol data. Review them in Xcode’s Organizer."
        case .pnpm: "The store is shared by projects. Only pnpm can determine which packages it no longer needs."
        case .bun: "Cleaner can remove this cache. Packages may share disk blocks with installed copies, so you may get back less than shown."
        case .npm: "Cleaner checks the npm download cache. Package installs may download files again."
        case .npx: "Command environments can contain tools you still use. Review with npm."
        case .corepack: "Package manager versions are installed here. Projects can depend on specific versions."
        case .recovery: "Use Recovery Storage to check which backup copies are protected and which you can remove."
        }
    }

    var cleanerGroups: Set<CleanupGroup>? {
        switch self {
        case .caches: [.caches, .games]
        case .logs: [.logs]
        case .xcode: [.xcode]
        case .simulators: [.simulators]
        case .npm, .bun: [.developer]
        default: nil
        }
    }

    var isApplications: Bool { self == .applications || self == .userApplications }
}

struct StorageEntry: Identifiable, Sendable {
    enum DeviceState: String, CaseIterable, Sendable {
        case booted = "Booted"
        case shutDown = "Shut down"
        case unknown = "Unknown"
    }

    let url: URL
    let title: String
    let area: StorageArea?
    let identity: FileIdentity?
    let bytes: Int64?
    let incomplete: Bool
    let folder: Bool
    var detail: String?
    var deviceState: DeviceState?
    var id: String { url.path }
    var isArea: Bool { area?.url.path == url.path }
    var canInspect: Bool {
        guard folder, identity != nil, area != .recovery else { return false }
        if isArea { return true }
        if area == .simulators || area == .archives { return false }
        return !["app", "bundle", "framework", "xcarchive", "photoslibrary"].contains(url.pathExtension.lowercased())
    }
    var size: String {
        guard let bytes else { return "Unavailable" }
        if incomplete, bytes == 0 { return "Unmeasured" }
        return CleanupScan.size(bytes) + (incomplete ? "+" : "")
    }
}

enum StorageRequest: Sendable {
    case overview
    case directory(StorageEntry)
    case folder(URL)
    case temporary(URL)
    case projects(URL)

    static let temporaryRoot = URL(fileURLWithPath: "/private/tmp", isDirectory: true)

    /// Accept only a single component. Interpret the common /tmp spelling
    /// here without following a symlink or resolving arbitrary file paths.
    static func temporaryFolder(_ input: String) -> URL? {
        var name = input[...]
        for prefix in ["/private/tmp/", "/tmp/"] where name.hasPrefix(prefix) {
            name = name.dropFirst(prefix.count)
            break
        }
        if name.hasSuffix("/") { name = name.dropLast() }
        guard !name.isEmpty, !name.hasPrefix("."), !name.contains("/"), name.utf8.count <= 255,
              name.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        return temporaryRoot.appendingPathComponent(String(name), isDirectory: true)
    }

    var isTemporary: Bool {
        if case .temporary = self { return true }
        return url?.path.hasPrefix(Self.temporaryRoot.path + "/") == true
    }

    var area: StorageArea? {
        if case .directory(let entry) = self { return entry.area }
        return nil
    }

    var url: URL? {
        switch self {
        case .overview: nil
        case .directory(let entry): entry.url
        case .folder(let url), .temporary(let url), .projects(let url): url
        }
    }

    var title: String {
        switch self {
        case .overview: "Storage on this Mac"
        case .directory(let entry): entry.title
        case .folder(let url), .temporary(let url): url.lastPathComponent
        case .projects: "Project output"
        }
    }
}

struct StorageListing: Sendable {
    enum FolderAction: Sendable { case projectOutput, largeFiles }

    let request: StorageRequest
    let entries: [StorageEntry]
    let notices: [String]
    let date = Date()
    var folderAction: FolderAction?

    // A complete first-level listing can contain lower estimates for individual
    // children. Preserve their warnings in these in-memory snapshots, which
    // are never persisted or used as authorization for Cleaner.
    var breakdowns: [StorageArea: StorageListing] = [:]
}

struct StorageSample: Identifiable, Codable, Sendable {
    let date: Date
    let available: Int64?
    let totals: [String: Int64]
    var id: Date { date }

    struct Growth: Identifiable {
        let area: StorageArea
        let bytes: Int64
        var id: String { area.rawValue }
    }

    func growth(since earlier: Self) -> [Growth] {
        StorageArea.allCases.compactMap { area -> Growth? in
            guard let now = totals[area.rawValue], let before = earlier.totals[area.rawValue],
                  now > before, before >= 0 else { return nil }
            return Growth(area: area, bytes: now - before)
        }.sorted { $0.bytes > $1.bytes }
    }
}

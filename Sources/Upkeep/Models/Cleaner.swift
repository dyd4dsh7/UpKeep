import Foundation

enum CleanupGroup: String, CaseIterable, Sendable {
    case caches = "App & web caches"
    case games = "Game caches"
    case logs = "Logs & reports"
    case developer = "Package caches"
    case xcode = "Xcode caches"
    case simulators = "Simulators"
    case scratch = "Claude scratch files"
    case temporary = "Temporary folders"
    case leftovers = "Leftovers"
    case projects = "Project caches"
    case installers = "Installers"
    case downloads = "Large files"
    case duplicates = "Duplicate files"
    case archives = "Archives"
    case partials = "Partial downloads"
    case captures = "Screen captures"

    static let standard: Set<Self> = [.caches, .games, .developer, .xcode, .simulators, .scratch, .temporary, .logs, .leftovers]
    static let personalFiles: Set<Self> = [.installers, .downloads, .duplicates, .archives, .partials, .captures]

    static func caches(for id: String) -> Self {
        id.lowercased() == "com.valvesoftware.steam" ? .games : .caches
    }
}

enum CleanupLock: String, CaseIterable, Sendable {
    case active = "In use"
    case recent = "Recently changed"
    case unknownActivity = "Activity unknown"
    case owner = "App ownership"
    case access = "Access denied"
    case inspection = "Couldn’t verify"

    static func inspectionFailure(_ error: Error) -> Self {
        switch error {
        case CleanerFile.Problem.denied: .access
        case CleanerFile.Problem.changed: .recent
        default: .inspection
        }
    }
}

struct CleanerOptions: Equatable, Sendable {
    var groups = CleanupGroup.standard
    var projectFolder: URL?
    var includeDevelopmentChunks = false
    var includeInstalledPackages = false
    var downloads = DownloadRules()

    /// Include project caches when there is an obvious folder to check.
    static func suggested(in library: URL) -> Self {
        guard let folder = ProjectCache.suggestedFolder(in: library) else { return Self() }
        return Self(groups: CleanupGroup.standard.union([.projects]), projectFolder: folder)
    }

    var canScan: Bool { !groups.isEmpty && (!groups.contains(.projects) || projectFolder != nil) }
}

enum CleanupAge: Int, CaseIterable, Sendable {
    case day = 1, week = 7, fortnight = 14, month = 30, quarter = 90

    var label: String { self == .day ? "24+ hours" : "\(rawValue)+ days" }

    func includes(_ file: CleanerFile?, at date: Date) -> Bool {
        guard let file else { return false }
        return date.timeIntervalSince(file.lastChange) >= Double(rawValue) * 86_400
    }
}

struct DownloadRules: Equatable, Sendable {
    enum LargeFileType: String, CaseIterable, Sendable {
        case all = "All supported types"
        case video = "Videos"
        case audio = "Audio"
        case images = "Images"
        case documents = "Documents"
        case archives = "Archives & ISO files"
    }

    enum Size: Int, CaseIterable, Sendable {
        case one = 1, ten = 10, small = 25, medium = 50, standard = 100, large = 250, extraLarge = 500, gigabyte = 1_000
        var label: String { self == .gigabyte ? "1 GB" : "\(rawValue) MB" }
        var bytes: Int64 { Int64(rawValue) * 1_000_000 }
    }
    var folder: URL?
    var includeSubfolders = false
    var age = CleanupAge.week
    var size = Size.standard
    var largeFileType = LargeFileType.all
    var duplicateSize = Size.one

    func root(in library: URL) -> URL {
        folder ?? library.deletingLastPathComponent().appendingPathComponent("Downloads", isDirectory: true)
    }

    var partialDays: Int { max(30, age.rawValue) }
    func includes(_ file: CleanerFile) -> Bool {
        age.includes(file, at: Date())
    }
}

/// Persist the kind of location for Put Back, never a general permission
/// to write to a path supplied by a history record.
enum CleanupSource: String, Codable, Sendable {
    case application, unverified, developer, project, report, installer, largeFile, duplicate
    case archive, partialDownload, screenCapture

    var isPersonalFile: Bool {
        switch self {
        case .installer, .largeFile, .duplicate, .archive, .partialDownload, .screenCapture: true
        default: false
        }
    }
    var hasAppOwner: Bool { self == .application || self == .unverified }
}

struct DownloadKeeper: Equatable, Sendable {
    let url: URL
    let file: CleanerFile
}

enum AppDataLocator {
    static var defaultLibrary: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library", isDirectory: true)
    }

    /// App data lives at an exact bundle-ID path or a verified cache or log location.
    enum Kind: String, CaseIterable, Sendable {
        case cache = "Caches"
        case log = "Logs"
        case support = "Application Support"
        case preferences = "Preferences"
        case saved = "Saved Application State"
        case http = "HTTPStorages"
        case httpCookies = "HTTP cookies"
        case web = "WebKit"
        case cookies = "Cookies"
        case container = "Containers"
        case scripts = "Application Scripts"

        var folder: String { self == .httpCookies ? "HTTPStorages" : rawValue }
        var suffix: String {
            switch self {
            case .preferences: ".plist"
            case .saved: ".savedState"
            case .cookies, .httpCookies: ".binarycookies"
            default: ""
            }
        }
        var sensitive: Bool { self != .cache && self != .log }
        // Retain legacy locations for Put Back without scanning them again.
        var protected: Bool { self == .container || self == .scripts || self == .cookies }
        var warning: String {
            switch self {
            case .cache: "May need to download or rebuild cached files."
            case .log: "Removes diagnostic logs that may help with support."
            case .support: "Can contain local projects, databases and unsynced work."
            case .preferences: "Resets this app’s settings."
            case .saved: "May discard open windows or unsaved sessions."
            case .http, .httpCookies, .web, .cookies: "May sign you out or remove offline website data."
            case .container: "May contain documents and private app data. Kept automatically."
            case .scripts: "May contain your scripts. Kept automatically."
            }
        }
        func url(for identifier: String, library: URL) -> URL {
            library.appendingPathComponent(folder, isDirectory: true)
                .appendingPathComponent(identifier + suffix, isDirectory: false)
        }

        func allows(_ entry: URL, identifier: String, library: URL, electron: ElectronCacheProfile? = nil) -> Bool {
            guard !protected, AppDataLocator.validIdentifier(identifier, allowUnderscore: !sensitive) else { return false }
            if let electron { return self == .cache && electron.store(at: entry, owner: identifier, library: library) != nil }
            if sensitive { return entry.path == url(for: identifier, library: library).path }
            if let expected = standardName(for: entry.lastPathComponent, identifier: identifier),
               entry.deletingLastPathComponent().path == library.appendingPathComponent(folder).path {
                if expected == entry.lastPathComponent { return true }
                // A case-only variant must resolve to the same slot even when
                // Put Back checks an empty destination. Unknown disks fail closed.
                let values = try? entry.deletingLastPathComponent().resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
                return values?.volumeSupportsCaseSensitiveNames == false
            }
            return SignedAppLocations(identifier)?.allows(entry, kind: self, library: library) == true
        }
    }

    struct Owner: Hashable, Sendable {
        let name: String
        let identifier: String
        /// Nil for leftovers and items outside the app inventory.
        let appPath: String?
        var appIdentity: FileIdentity?
        var removalID: UUID?
        var electronProfile: ElectronCacheProfile?
    }

    struct Item: Identifiable, Equatable, Sendable {
        var id: String { url.path }
        let url: URL
        let kind: Kind
        let owner: Owner
        let file: CleanerFile?
        var protection: String?
        var source: CleanupSource = .application
        var resolution: Resolution?
        var keeper: DownloadKeeper?
        var unlocked = false
        var project: ProjectCache?
        var downloadRules: DownloadRules?
        var fileLocation: FileScanLocation?
        var report: CachedReport?
        var developer: DeveloperCache?
        var lock: CleanupLock = .inspection

        enum Resolution: Sendable {
            case quit, review
        }

        var selectable: Bool {
            guard file != nil, !kind.protected else { return false }
            if unlocked {
                return resolution == .review && protection != nil && (source == .unverified || source == .developer)
            }
            return protection == nil && source != .unverified
        }
        var isLeftover: Bool { source == .unverified || (source == .application && owner.appPath == nil) }
        /// Always its own row, so a group checkbox never includes it.
        var scratchRepository: Bool { developer?.isScratch == true && file?.hasRepository == true }
        var needsApproval: Bool {
            unlocked || source.isPersonalFile || source == .project || group == .games || report == .actions
                || developer?.isArchive == true || developer?.individual == true || additionalAppLocation
        }
        var additionalAppLocation: Bool {
            if owner.electronProfile != nil { return true }
            guard source == .application, !kind.sensitive,
                  kind.standardName(for: url.lastPathComponent, identifier: owner.identifier) != nil else { return false }
            return url.lastPathComponent != owner.identifier || owner.identifier.contains("_")
        }
        var bulkEligible: Bool { selectable && !needsApproval && !kind.sensitive && !isLeftover }
        var group: CleanupGroup {
            switch source {
            case .developer: return developer?.group ?? .developer
            case .project: return .projects
            case .report: return .logs
            case .installer: return .installers
            case .largeFile: return .downloads
            case .duplicate: return .duplicates
            case .archive: return .archives
            case .partialDownload: return .partials
            case .screenCapture: return .captures
            case .application, .unverified:
                if isLeftover { return .leftovers }
                return kind == .cache ? .caches(for: owner.identifier) : .logs
            }
        }
        var label: String {
            switch source {
            case .project: return project?.kind.label ?? "Build cache"
            case .developer: return (developer?.label ?? "Developer cache") + (scratchRepository ? " · Git repository" : "")
            case .report: return report?.title ?? "Diagnostic report"
            case .installer: return "Installer"
            case .largeFile: return "Large file"
            case .duplicate: return "Exact copy"
            case .archive: return "Archive"
            case .partialDownload: return "Partial download"
            case .screenCapture: return "Screen capture"
            case .unverified: return "Unverified \(kind == .cache ? "cache" : "log")"
            case .application: break
            }
            if owner.electronProfile != nil,
               let store = ElectronCacheProfile.Store.allCases.first(where: { url.path.hasSuffix("/" + $0.rawValue) }) {
                return store.title
            }
            if additionalAppLocation, kind == .log, url.pathExtension.lowercased() == "log", file?.isDirectory == false {
                return "App log"
            }
            if kind == .cache, SignedAppLocations(owner.identifier) != nil,
               kind.standardName(for: url.lastPathComponent, identifier: owner.identifier) == nil {
                let parent = url.deletingLastPathComponent().lastPathComponent
                let description = switch url.lastPathComponent {
                case "Cache", "cache2", "Cache_Data": "Web cache"
                case "Code Cache": "Code cache"
                case "GPUCache": "Graphics cache"
                case "DawnGraphiteCache", "GraphiteDawnCache", "GrShaderCache", "ShaderCache": "Graphics shaders"
                case "DawnWebGPUCache": "WebGPU shaders"
                case "CachedData": "Compiled scripts"
                case "librarycache": "Library artwork"
                case "avatarcache": "Profile images"
                case "httpcache": "Web downloads"
                default: url.lastPathComponent
                }
                if parent.hasPrefix("t3code-preview-") { return "Preview browser · \(description)" }
                return parent == "Default" || parent.hasPrefix("Profile ") || parent == "t3code-v2" || url.lastPathComponent == "cache2"
                    ? "\(parent) · \(description)" : description
            }
            return kind.rawValue
        }
        var warning: String {
            if group == .games { return "Steam may download artwork and other cached files again. Games and saves stay in place." }
            if developer?.isArchive == true { return "Keep this installer if you need to reinstall offline." }
            return switch source {
            case .project: project?.kind.warning ?? ""
            case .developer: unlocked ? "Recently changed cache. Finish any builds or installs before removing it."
                                      : scratchRepository ? "Contains a Git repository. Check for commits you haven’t pushed."
                                      : developer?.note ?? "The tool may download or rebuild these files next time."
            case .unverified: "Upkeep couldn’t verify the owner. Only remove this if you recognize it."
            case .report: report == .actions ? "Workflow logs can expire online. Keep this copy if you need it."
                                             : "You may need this report for troubleshooting."
            case .installer: "You’ll need another copy to reinstall offline."
            case .largeFile, .archive, .screenCapture: "This may be your only copy. Check it in Finder first."
            case .partialDownload: "Removing this file may prevent the download from resuming."
            case .duplicate: "The matching copy stays in its folder. File dates and tags may differ."
            case .application: kind.warning
            }
        }
        var evidence: String {
            if let protection, !unlocked { return protection }
            if unlocked, source == .developer { return "Manually unlocked for this scan. The tool may download or rebuild these files." }
            switch source {
            case .project:
                return project?.kind.evidence ?? ""
            case .developer:
                if developer?.isArchive == true { return "Homebrew download at least \(DeveloperCache.archiveDays) days old. Homebrew may download it again." }
                if developer?.isTemporary == true {
                    return "A folder in the Mac’s shared temporary storage, unchanged for at least \(ClaudeScratch.hours) hours."
                }
                if developer?.isScratch == true {
                    return "\(developer?.isOutput == true ? "Saved output" : "Temporary files") from a closed chat, unchanged for at least \(ClaudeScratch.hours) hours. The chat itself stays."
                }
                if developer?.device != nil { return "System files inside a shut-down simulator. Its apps, accounts and photos stay in place." }
                return "Known cache location. Finish any builds and package installs first."
            case .report: return "Local log or report at least \(report?.days ?? 7) days old."
            case .installer, .largeFile, .archive: return "Unchanged for \(downloadRules?.age.label ?? "7+ days")."
            case .partialDownload: return "The filename suggests an incomplete download. Unchanged for at least \(downloadRules?.partialDays ?? 30) days."
            case .screenCapture: return "Matches a macOS screenshot or screen recording filename. Check the file before removing it."
            case .duplicate: return "Identical file contents. Keep \(keeper?.url.path ?? "the matching file")."
            case .unverified: return "Manually unlocked for this scan. No matching uninstall record."
            case .application: break
            }
            if isLeftover { return "Same item recorded when Upkeep removed \(owner.name)." }
            if owner.electronProfile != nil {
                return "Signed Electron app and recognized cache format. Only this generated cache is included."
            }
            if additionalAppLocation { return "Matches \(owner.identifier) in \(kind.folder). Review this item individually." }
            if !kind.sensitive, SignedAppLocations(owner.identifier) != nil, url.lastPathComponent != owner.identifier {
                return "Verified app publisher and standard \(kind == .log ? "log" : "cache") location."
            }
            return "Exact bundle ID · \(owner.identifier)"
        }
    }

    static func validIdentifier(_ value: String, allowUnderscore: Bool = false) -> Bool {
        let id = value.lowercased()
        guard value.utf8.count <= 232, id != "com.apple", !id.hasPrefix("com.apple."),
              id != InstalledApp.upkeepBundleIdentifier.lowercased(),
              !id.hasPrefix(InstalledApp.upkeepBundleIdentifier.lowercased() + "."),
              id != Bundle.main.bundleIdentifier?.lowercased(),
              !id.hasPrefix("group."), !id.hasPrefix("system."), !id.hasPrefix("apple.")
        else { return false }
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count >= 2 && parts.allSatisfy { part in
            !part.isEmpty && part.allSatisfy {
                $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || (allowUnderscore && $0 == "_"))
            }
        }
    }

    /// Older History entries may include ByHost or display-name matches.
    /// Restore only to a direct child of a recognized Library folder.
    static func allowedOriginal(_ url: URL, library: URL = defaultLibrary) -> Bool {
        let parent = url.deletingLastPathComponent().path
        if Kind.allCases.contains(where: { library.appendingPathComponent($0.folder).path == parent }) { return true }
        return parent == library.appendingPathComponent("Preferences/ByHost").path
    }
}

struct CleanupScan: Sendable {
    var items: [AppDataLocator.Item] = []
    var warnings: [String] = []
    var appCoverage: [CleanerAppCoverage] = []
    var fileSummary: FileScanSummary?
    var comparisons: [DuplicateComparison] = []
    var exclusions = CleanerExclusions()
    var finished = Date()

    mutating func applyExclusions(_ preferences: CleanerExclusions) {
        exclusions = preferences
        if !preferences.rules.isEmpty {
            for index in appCoverage.indices { appCoverage[index].applyExclusions(preferences) }
        }
        items.removeAll(where: preferences.excludes)
        comparisons.removeAll { batch in batch.files.contains { preferences.excludes($0.url) } }
        if var summary = fileSummary {
            let matches = items.count { $0.source.isPersonalFile }
            summary.excludedByUser += max(0, summary.matches - matches)
            summary.matches = matches
            fileSummary = summary
        }
    }

    static func size(_ bytes: Int64?) -> String {
        guard let bytes else { return "Unknown size" }
        if bytes == 0 { return "0 bytes" }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /// Counts only what these items free on their own. Shared blocks come
    /// back once every copy is gone, so a total is never an overestimate.
    static func total(_ items: [AppDataLocator.Item]) -> Int64 {
        items.reduce(into: Totals()) { $0.add($1) }.bytes
    }

    static func sizeEstimate(_ items: [AppDataLocator.Item]) -> String {
        items.reduce(into: Totals()) { $0.add($1) }.estimate
    }

    struct Totals {
        private(set) var count = 0
        private(set) var bytes: Int64 = 0
        private var measured = 0

        mutating func add(_ item: AppDataLocator.Item) {
            count += 1
            guard let size = item.file?.freedBytes else { return }
            measured += 1
            let sum = bytes.addingReportingOverflow(size)
            bytes = sum.overflow || size < 0 ? .max : sum.partialValue
        }

        var estimate: String {
            if measured == count { return CleanupScan.size(bytes) }
            return measured == 0 ? "Unmeasured" : CleanupScan.size(bytes) + "+"
        }
    }
}

struct FinderAppReview: Identifiable {
    let id = UUID()
    let url: URL
    let identity: FileIdentity
    let parent: FileIdentity

    init?(_ urls: [URL]) {
        guard urls.count == 1, let url = urls.first, url.isFileURL,
              url.host == nil || url.host == "" || url.host == "localhost",
              let (identity, parent) = try? CleanerScan.appIdentity(at: url) else { return nil }
        self.url = url
        self.identity = identity
        self.parent = parent
    }
}

/// When a package was chosen explicitly, never replace it with a different
/// cask or a plain Trash operation while looking up the app.
struct AppRemovalTarget: Identifiable {
    let app: InstalledApp
    var package: HomebrewPackage?
    var id: String { app.id }
}

/// Review retains both app and data identities. A different install, cask,
/// source folder or file requires another review.
struct UninstallReview: Sendable {
    let app: InstalledApp
    let identity: FileIdentity
    let parent: FileIdentity
    let homebrew: CleanerCask?
    var cask: HomebrewPackage? { homebrew?.package }
    let vendorTool: URL?
    let wasRunning: Bool
    let data: CleanupScan

    var manualQuitReason: String? {
        wasRunning ? app.bundleIdentifier.flatMap(RunningApplications.manualQuitReason) : nil
    }
}

struct CleanupRequest: Identifiable, Sendable {
    let id = UUID()
    let uninstall: UninstallReview?
    let items: [AppDataLocator.Item]
}

struct CleanupOutcome: Sendable {
    var record: UpdateRecord?
    var message: String?
    var removedApp = false
    var removed: [TrashedItem] {
        record?.trashedItems?.filter { [.moved, .finder, .deleted].contains($0.outcome) } ?? []
    }
}

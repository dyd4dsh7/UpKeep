import Foundation

struct InstalledApp: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let bundleIdentifier: String?
    let installedVersion: String
    let buildVersion: String?
    let url: URL
    /// Resolved once during background discovery for badges and filtering.
    /// Operations always resolve the current bundle path before acting.
    let discoveredPath: String
    let sparkleFeedURL: URL?
    let fallbackAppcast: PublicAppcast?
    let githubRepository: String?
    let fallbackGitHubProduct: GitHubMacProduct?
    let hasUnresolvedUpdateChannel: Bool
    let hasAppStoreReceipt: Bool
    let updateManagement: AppUpdateManagement
    let hasBuiltInUpdater: Bool
    let mozillaUpdateProduct: MozillaUpdateProduct?
    let mozillaUpdateChannel: MozillaUpdateChannel?
    let chromiumUpdateChannel: ChromiumUpdateChannel?
    let braveUpdateChannel: BraveUpdateChannel?
    /// The channel's Mac manifest for electron-updater.
    let electronUpdateFeedURL: URL?
    let vendorUpdateProduct: VendorUpdateProduct?
    /// Resolved after discovery, once installed casks are known.
    var catalogRelease: CatalogRelease?
    /// An iPhone or iPad app running on Apple silicon, wrapped in a Mac bundle.
    let isWrappedIOSApp: Bool
    let steamAppID: String?
    let managedUpdateStatus: ManagedUpdateStatus?
    let installedAt: Date?
    let modifiedAt: Date?
    let architectures: [String]
    var architecture: AppArchitecture { AppArchitecture(architectures: architectures) }
    var needsAppleSiliconMigration: Bool {
        architecture.needsMigration(onAppleSilicon: AppArchitectureInspector.isAppleSilicon)
    }
    /// A translated cask must not replace a native, universal or unknown build.
    var canMatchRosettaCask: Bool {
        architecture == .intel && architectures.contains("x86_64")
    }
    var prereleaseChannel: PrereleaseChannel? {
        vendorUpdateProduct?.prereleaseChannel ?? fallbackAppcast?.channel ?? browserPrereleaseChannel
            ?? VersionComparator.prereleaseChannel(for: installedVersion)
    }
    var browserPrereleaseChannel: PrereleaseChannel? {
        if mozillaUpdateChannel == .nightly || chromiumUpdateChannel == .canary || braveUpdateChannel == .nightly { return .nightly }
        if chromiumUpdateChannel == .dev || braveUpdateChannel == .dev { return .development }
        if mozillaUpdateChannel == .beta || mozillaUpdateChannel == .developerEdition
            || chromiumUpdateChannel == .beta || braveUpdateChannel == .beta { return .beta }
        return nil
    }
    /// Checked through a publisher's own version service (the `.developer` source).
    var usesDeveloperUpdateService: Bool {
        mozillaUpdateChannel != nil || chromiumUpdateChannel != nil
            || braveUpdateChannel != nil || electronUpdateFeedURL != nil
            || vendorUpdateProduct != nil
    }

    init(
        name: String,
        bundleIdentifier: String?,
        installedVersion: String,
        buildVersion: String?,
        url: URL,
        sparkleFeedURL: URL?,
        fallbackAppcast: PublicAppcast? = nil,
        githubRepository: String?,
        fallbackGitHubProduct: GitHubMacProduct? = nil,
        hasUnresolvedUpdateChannel: Bool = false,
        hasAppStoreReceipt: Bool,
        updateManagement: AppUpdateManagement? = nil,
        hasBuiltInUpdater: Bool? = nil,
        mozillaUpdateProduct: MozillaUpdateProduct? = nil,
        mozillaUpdateChannel: MozillaUpdateChannel? = nil,
        chromiumUpdateChannel: ChromiumUpdateChannel? = nil,
        braveUpdateChannel: BraveUpdateChannel? = nil,
        electronUpdateFeedURL: URL? = nil,
        vendorUpdateProduct: VendorUpdateProduct? = nil,
        isWrappedIOSApp: Bool = false,
        steamAppID: String? = nil,
        managedUpdateStatus: ManagedUpdateStatus? = nil,
        installedAt: Date? = nil,
        modifiedAt: Date? = nil,
        architectures: [String] = [],
        discoveredPath: String? = nil
    ) {
        self.id = bundleIdentifier.map { "\($0)|\(url.path)" } ?? url.path
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.installedVersion = installedVersion
        self.buildVersion = buildVersion
        self.url = url
        self.discoveredPath = discoveredPath ?? url.resolvingSymlinksInPath().standardizedFileURL.path
        self.sparkleFeedURL = sparkleFeedURL
        self.fallbackAppcast = fallbackAppcast
        self.githubRepository = githubRepository
        self.fallbackGitHubProduct = fallbackGitHubProduct
        self.hasUnresolvedUpdateChannel = hasUnresolvedUpdateChannel
        self.hasAppStoreReceipt = hasAppStoreReceipt
        self.updateManagement = updateManagement ?? (hasAppStoreReceipt ? .appStore : .direct)
        self.hasBuiltInUpdater = hasBuiltInUpdater ?? (
            sparkleFeedURL != nil || mozillaUpdateChannel != nil
                || chromiumUpdateChannel != nil || braveUpdateChannel != nil
                || electronUpdateFeedURL != nil || vendorUpdateProduct?.usesBuiltInUpdater == true
        )
        self.mozillaUpdateProduct = mozillaUpdateChannel == nil
            ? nil
            : (mozillaUpdateProduct ?? .firefox)
        self.mozillaUpdateChannel = mozillaUpdateChannel
        self.chromiumUpdateChannel = chromiumUpdateChannel
        self.braveUpdateChannel = braveUpdateChannel
        self.electronUpdateFeedURL = electronUpdateFeedURL
        self.vendorUpdateProduct = vendorUpdateProduct
        self.isWrappedIOSApp = isWrappedIOSApp
        self.steamAppID = steamAppID
        self.managedUpdateStatus = managedUpdateStatus
        self.installedAt = installedAt
        self.modifiedAt = modifiedAt
        self.architectures = architectures
    }

    var updateExclusionKey: String {
        if let bundleIdentifier, !bundleIdentifier.isEmpty {
            return "app|bundle|\(bundleIdentifier.lowercased())"
        }
        return "app|path|\(url.standardizedFileURL.path)"
    }

    /// Adoption is an explicit ownership change. Direct developer downloads
    /// remain eligible even when they embed an updater; the Homebrew catalog
    /// separately excludes casks that declare `auto_updates`.
    /// `brew install --adopt` only adopts the bundle at the cask's target in
    /// `/Applications`. Elsewhere it installs a second copy instead.
    var allowsHomebrewAdoption: Bool {
        updateManagement == .direct && !isWrappedIOSApp && !hasAppStoreReceipt && !hasUnresolvedUpdateChannel
            && url.standardizedFileURL.deletingLastPathComponent().path == "/Applications"
    }

    var homebrewMatchKeys: Set<String> {
        homebrewProductNameVariants(name).union([url.standardizedFileURL.path])
    }

    func replacingGitHubRepository(_ repository: String?) -> InstalledApp {
        InstalledApp(
            name: name,
            bundleIdentifier: bundleIdentifier,
            installedVersion: installedVersion,
            buildVersion: buildVersion,
            url: url,
            sparkleFeedURL: sparkleFeedURL,
            fallbackAppcast: fallbackAppcast,
            githubRepository: repository,
            hasUnresolvedUpdateChannel: hasUnresolvedUpdateChannel,
            hasAppStoreReceipt: hasAppStoreReceipt,
            updateManagement: updateManagement,
            hasBuiltInUpdater: hasBuiltInUpdater,
            mozillaUpdateProduct: mozillaUpdateProduct,
            mozillaUpdateChannel: mozillaUpdateChannel,
            chromiumUpdateChannel: chromiumUpdateChannel,
            braveUpdateChannel: braveUpdateChannel,
            electronUpdateFeedURL: electronUpdateFeedURL,
            vendorUpdateProduct: vendorUpdateProduct,
            isWrappedIOSApp: isWrappedIOSApp,
            steamAppID: steamAppID,
            managedUpdateStatus: managedUpdateStatus,
            installedAt: installedAt,
            modifiedAt: modifiedAt,
            architectures: architectures,
            discoveredPath: discoveredPath
        )
    }
}

enum MozillaUpdateProduct: String, Hashable, Sendable {
    case firefox
    case thunderbird
}

enum MozillaUpdateChannel: String, Hashable, Sendable {
    case release
    case beta
    case developerEdition
    case nightly
    case esr
}

enum ChromiumUpdateChannel: String, Hashable, Sendable {
    case stable
    case beta
    case dev
    case canary
}

enum BraveUpdateChannel: String, Hashable, Sendable {
    case release
    case beta
    case dev
    case nightly
}

enum AppUpdateManagement: String, Codable, Hashable, Sendable {
    case direct = "Developer"
    case appStore = "App Store"
    case testFlight = "TestFlight"
    case setapp = "Setapp"
    case microsoftAutoUpdate = "Microsoft AutoUpdate"
    case steam = "Steam"
    case adobeCreativeCloud = "Adobe Creative Cloud"
    case jetBrainsToolbox = "JetBrains Toolbox"
    case spotify = "Spotify"
    case discord = "Discord"
    case epicGames = "Epic Games"
    case tailscale = "Tailscale"
    case thincast = "Thincast Client"
    case claudeCode = "Claude Code"
    case macOS = "macOS"

    var isExternallyManaged: Bool {
        switch self {
        case .testFlight, .setapp, .microsoftAutoUpdate, .steam,
             .adobeCreativeCloud, .jetBrainsToolbox, .spotify, .discord, .epicGames,
             .tailscale, .thincast, .claudeCode, .macOS:
            true
        case .direct, .appStore: false
        }
    }

    var actionTitle: String {
        switch self {
        case .testFlight: "Open TestFlight"
        case .setapp: "Open Setapp"
        case .microsoftAutoUpdate: "Open Microsoft AutoUpdate"
        case .steam: "Open Steam Downloads"
        case .adobeCreativeCloud: "Open Adobe Creative Cloud"
        case .jetBrainsToolbox: "Open JetBrains Toolbox"
        case .spotify: "Open Spotify"
        case .discord: "Open Discord"
        case .epicGames: "Open Epic Games"
        case .tailscale: "Open Tailscale"
        case .thincast: "Open Thincast Downloads"
        case .claudeCode: "Open Claude Code Docs"
        case .macOS: "Open Software Update"
        case .appStore: "Open App Store"
        case .direct: "Open App"
        }
    }

    var systemImage: String {
        switch self {
        case .testFlight: "paperplane.fill"
        case .setapp: "square.stack.3d.up.fill"
        case .microsoftAutoUpdate: "arrow.triangle.2.circlepath"
        case .steam: "gamecontroller.fill"
        case .adobeCreativeCloud: "cloud.fill"
        case .jetBrainsToolbox: "shippingbox.fill"
        case .spotify: "music.note"
        case .discord: "bubble.left.and.bubble.right.fill"
        case .epicGames: "gamecontroller.fill"
        case .tailscale: "network"
        case .thincast: "desktopcomputer"
        case .claudeCode: "terminal.fill"
        case .macOS: "gear.badge"
        case .appStore: "storefront.fill"
        case .direct: "arrow.up.forward.app"
        }
    }

    var updateExplanation: String {
        switch self {
        case .testFlight: "This beta is updated through TestFlight, not the Mac App Store."
        case .setapp: "This edition is managed and updated by Setapp."
        case .microsoftAutoUpdate: "This installation is managed by Microsoft AutoUpdate."
        case .steam: "This app or game is installed and updated through Steam."
        case .adobeCreativeCloud: "This app is managed by Adobe Creative Cloud."
        case .jetBrainsToolbox: "This app is managed by JetBrains Toolbox."
        case .spotify: "Spotify manages updates through its built-in updater."
        case .discord: "Discord manages updates through its built-in updater."
        case .epicGames: "This app or game is managed by Epic Games Launcher."
        case .tailscale: "This standalone edition uses Tailscale’s built-in updater."
        case .thincast: "One Thincast Client installer updates Remote Desktop, RD WebAccess and the updater together."
        case .claudeCode: "Claude Code creates this helper and keeps it with the Claude Code command-line tool."
        case .macOS: "This Apple app is updated as part of macOS."
        case .appStore: "This app is updated through the Mac App Store."
        case .direct: "This app is updated by its developer."
        }
    }
}

struct ManagedUpdateStatus: Hashable, Sendable {
    enum State: String, Hashable, Sendable {
        case managed = "Managed"
        case queued = "Queued"
        case downloading = "Downloading"
        case installing = "Installing"
    }

    let state: State
    let detail: String
    let progress: Double?

    init(state: State, detail: String, progress: Double? = nil) {
        self.state = state
        self.detail = detail
        self.progress = progress.map { min(max($0, 0), 1) }
    }
}

enum ReleaseVerification: String, Hashable, Sendable {
    case platformManaged = "Platform-managed"
    case packageManager = "Package-manager verified"
    case publisherFeed = "Publisher feed"
    case sparkleSignature = "Sparkle signature declared"
    case repositoryMatch = "Repository matched"
    case catalogMatch = "Catalog match"
}

enum UpdateSource: String, Codable, CaseIterable, Identifiable, Sendable {
    case appStore = "App Store"
    case developer = "Developer"
    case sparkle = "Sparkle"
    case homebrew = "Homebrew"
    case github = "GitHub"
    case catalog = "App Catalog"

    var id: Self { self }

    var confidenceDetail: String {
        switch self {
        case .appStore: "Apple-managed distribution"
        case .developer: "Developer-published update service"
        case .sparkle: "Developer-published update feed"
        case .homebrew: "Homebrew-managed package"
        case .github: "Matched GitHub repository"
        case .catalog: "Bundle ID and filename matched in the Homebrew catalog"
        }
    }

    /// Where Upkeep sends you to finish an update from this source, for
    /// sentences such as "Opened the App Store."
    var openedPlace: String {
        switch self {
        case .appStore: "the App Store"
        case .developer, .sparkle: "the developer’s download page"
        case .homebrew: "Homebrew"
        case .github: "the GitHub release page"
        case .catalog: "the Homebrew catalog listing"
        }
    }
}

enum PrereleaseChannel: String, Codable, Hashable, Sendable {
    case development = "DEV"
    case nightly = "NIGHTLY"
    case snapshot = "SNAPSHOT"
    case alpha = "ALPHA"
    case beta = "BETA"
    case preview = "PREVIEW"
    case releaseCandidate = "RC"
    case prerelease = "PRERELEASE"
}

struct UpdateCandidate: Identifiable, Hashable, Sendable {
    var id: UpdateSource { source }
    let availableBuildVersion: String?
    let usesBuildVersionOnly: Bool
    let availableVersion: String
    let source: UpdateSource
    let releaseNotes: String?
    let actionURL: URL?
    let homebrewToken: String?
    let sourcePrereleaseChannel: PrereleaseChannel?
    let requiresHomebrewAdoption: Bool
    let requiresInAppInstallation: Bool
    let verification: ReleaseVerification

    init(
        availableVersion: String,
        source: UpdateSource,
        releaseNotes: String?,
        actionURL: URL?,
        homebrewToken: String?,
        sourcePrereleaseChannel: PrereleaseChannel?,
        requiresHomebrewAdoption: Bool,
        requiresInAppInstallation: Bool = false,
        verification: ReleaseVerification? = nil,
        availableBuildVersion: String? = nil,
        usesBuildVersionOnly: Bool = false
    ) {
        self.availableVersion = availableVersion
        self.availableBuildVersion = availableBuildVersion
        self.usesBuildVersionOnly = usesBuildVersionOnly
        self.source = source
        self.releaseNotes = releaseNotes
        self.actionURL = actionURL
        self.homebrewToken = homebrewToken
        self.sourcePrereleaseChannel = sourcePrereleaseChannel
        self.requiresHomebrewAdoption = requiresHomebrewAdoption
        self.requiresInAppInstallation = requiresInAppInstallation
        self.verification = verification ?? Self.defaultVerification(for: source)
    }

    private static func defaultVerification(for source: UpdateSource) -> ReleaseVerification {
        switch source {
        case .appStore: .platformManaged
        case .homebrew: .packageManager
        case .developer: .publisherFeed
        case .sparkle: .publisherFeed
        case .github: .repositoryMatch
        case .catalog: .catalogMatch
        }
    }

    var availablePrereleaseChannel: PrereleaseChannel? {
        sourcePrereleaseChannel ?? VersionComparator.prereleaseChannel(for: availableVersion)
    }

    /// App Store updates install with `mas` when it is installed and the
    /// listing gives the app's ID.
    var usesMacAppStoreCLI: Bool {
        source == .appStore && MacAppStoreCLI.isInstalled && MacAppStoreCLI.appID(from: actionURL) != nil
    }

    var actionTitle: String {
        if requiresHomebrewAdoption { return "Update & Adopt" }
        if requiresInAppInstallation { return "Open App" }
        return switch source {
        case .homebrew: "Update"
        case .appStore: usesMacAppStoreCLI ? "Update" : "Open App Store"
        case .developer: actionURL?.scheme == "https" ? "View Download" : "Open App"
        case .sparkle: "Download"
        case .github: "View Release"
        case .catalog: "View Listing"
        }
    }
}

struct AvailableUpdate: Identifiable, Hashable, Sendable {
    var id: String { app.id }
    let app: InstalledApp
    let candidates: [UpdateCandidate]

    var primaryCandidate: UpdateCandidate { candidates[0] }
    var availableVersion: String { primaryCandidate.availableVersion }
    var source: UpdateSource { primaryCandidate.source }
    var releaseNotes: String? { primaryCandidate.releaseNotes }
    var actionURL: URL? { primaryCandidate.actionURL }
    var homebrewToken: String? { app.isUpkeep ? nil : primaryCandidate.homebrewToken }
    var sourcePrereleaseChannel: PrereleaseChannel? { primaryCandidate.sourcePrereleaseChannel }

    init(
        app: InstalledApp,
        availableVersion: String,
        source: UpdateSource,
        releaseNotes: String?,
        actionURL: URL?,
        homebrewToken: String?,
        sourcePrereleaseChannel: PrereleaseChannel? = nil,
        requiresHomebrewAdoption: Bool = false,
        requiresInAppInstallation: Bool = false,
        verification: ReleaseVerification? = nil,
        availableBuildVersion: String? = nil,
        usesBuildVersionOnly: Bool = false
    ) {
        self.app = app
        self.candidates = [UpdateCandidate(
            availableVersion: availableVersion,
            source: source,
            releaseNotes: releaseNotes,
            actionURL: actionURL,
            homebrewToken: homebrewToken,
            sourcePrereleaseChannel: sourcePrereleaseChannel,
            requiresHomebrewAdoption: requiresHomebrewAdoption,
            requiresInAppInstallation: requiresInAppInstallation,
            verification: verification,
            availableBuildVersion: availableBuildVersion,
            usesBuildVersionOnly: usesBuildVersionOnly
        )]
    }

    init(app: InstalledApp, candidates: [UpdateCandidate]) {
        precondition(!candidates.isEmpty, "An available update requires at least one source candidate.")
        self.app = app
        self.candidates = Self.preferredCandidates(candidates)
    }

    static func merging(_ updates: [AvailableUpdate]) -> AvailableUpdate? {
        guard let app = updates.first?.app else { return nil }
        return AvailableUpdate(app: app, candidates: updates.flatMap(\.candidates))
    }

    func selecting(_ candidate: UpdateCandidate) -> AvailableUpdate {
        AvailableUpdate(
            app: app,
            availableVersion: candidate.availableVersion,
            source: candidate.source,
            releaseNotes: candidate.releaseNotes,
            actionURL: candidate.actionURL,
            homebrewToken: candidate.homebrewToken,
            sourcePrereleaseChannel: candidate.sourcePrereleaseChannel,
            requiresHomebrewAdoption: candidate.requiresHomebrewAdoption,
            requiresInAppInstallation: candidate.requiresInAppInstallation,
            verification: candidate.verification,
            availableBuildVersion: candidate.availableBuildVersion,
            usesBuildVersionOnly: candidate.usesBuildVersionOnly
        )
    }

    private static func preferredCandidates(_ candidates: [UpdateCandidate]) -> [UpdateCandidate] {
        let bestBySource = Dictionary(grouping: candidates, by: \.source).compactMap { _, values in
            values.sorted { left, right in
                if left.requiresHomebrewAdoption != right.requiresHomebrewAdoption {
                    return !left.requiresHomebrewAdoption
                }
                let order = VersionComparator.compare(left.availableVersion, right.availableVersion)
                if order != .orderedSame { return order == .orderedDescending }
                return VersionComparator.isNewer(left.availableBuildVersion ?? "", than: right.availableBuildVersion ?? "")
            }.first
        }
        return bestBySource.sorted { left, right in
            let leftRank = sourceRank(left)
            let rightRank = sourceRank(right)
            if leftRank != rightRank { return leftRank < rightRank }
            return left.source.rawValue < right.source.rawValue
        }
    }

    private static func sourceRank(_ candidate: UpdateCandidate) -> Int {
        switch candidate.source {
        case .appStore: 0
        case .homebrew: candidate.requiresHomebrewAdoption ? 6 : 1
        case .developer: 2
        case .sparkle: 3
        case .github: 4
        case .catalog: 5
        }
    }

    var availablePrereleaseChannel: PrereleaseChannel? {
        sourcePrereleaseChannel ?? VersionComparator.prereleaseChannel(for: availableVersion)
    }
    var prereleaseChannel: PrereleaseChannel? {
        availablePrereleaseChannel ?? app.prereleaseChannel
    }
    var prereleaseIsInstalled: Bool { availablePrereleaseChannel == nil && app.prereleaseChannel != nil }
    var requiresInAppInstallation: Bool { !app.isUpkeep && primaryCandidate.requiresInAppInstallation }
    var directInstallURL: URL? {
        guard !app.isUpkeep, !requiresInAppInstallation,
              source == .sparkle || source == .github,
              let actionURL,
              actionURL.scheme?.lowercased() == "https",
              ["zip", "dmg"].contains(actionURL.pathExtension.lowercased())
        else { return nil }
        return actionURL
    }
    var canInstallDirectly: Bool { directInstallURL != nil }

    /// Microsoft AutoUpdate apps report updates from Microsoft's manifests but
    /// install through AutoUpdate itself.
    private var opensManagingUpdater: Bool { source == .developer && app.updateManagement == .microsoftAutoUpdate }

    var actionTitle: String {
        if app.isUpkeep { return "Update…" }
        if canInstallDirectly { return "Update" }
        if opensManagingUpdater { return app.updateManagement.actionTitle }
        return primaryCandidate.actionTitle
    }

    var actionDescription: String {
        if app.isUpkeep { return "Download and verify the signed release, then quit, replace, and reopen Upkeep" }
        if canInstallDirectly { return "Download, verify, and install with Upkeep" }
        if opensManagingUpdater { return "Install it with \(app.updateManagement.rawValue)" }
        if requiresInAppInstallation { return "Open the app to run its built-in updater" }
        return switch source {
        case .homebrew: "Install with Homebrew"
        case .appStore: primaryCandidate.usesMacAppStoreCLI ? "Install with mas in Terminal (asks for your password)" : "Open in the App Store"
        case .developer: actionURL?.scheme == "https" ? "Open the developer’s download page" : "Open the app's built-in updater"
        case .sparkle: "Open the developer download"
        case .github: "Open the GitHub release"
        case .catalog: "Review the version on Homebrew’s website"
        }
    }
}

enum BatchUpdateItem: Identifiable, Hashable, Sendable {
    case application(AvailableUpdate)
    case homebrew(HomebrewPackage)
    case developer(DeveloperPackage)
    case model(LocalLLMModel)

    var id: String {
        switch self {
        case let .application(update): "app|\(update.id)"
        case let .homebrew(package): "homebrew|\(package.id)"
        case let .developer(package): "developer|\(package.id)"
        case let .model(model): "model|\(model.id)"
        }
    }

    var name: String {
        switch self {
        case let .application(update): update.app.name
        case let .homebrew(package): package.displayName
        case let .developer(package): package.name
        case let .model(model): model.name
        }
    }

    var currentVersion: String {
        switch self {
        case let .application(update): update.app.installedVersion
        case let .homebrew(package): package.installedVersion
        case let .developer(package): package.currentVersion
        case let .model(model): model.installedRevision
        }
    }

    var availableVersion: String {
        switch self {
        case let .application(update): update.availableVersion
        case let .homebrew(package): package.currentVersion
        case let .developer(package): package.latestVersion
        case let .model(model): model.latestRevision
        }
    }

    var actionDescription: String {
        switch self {
        case let .application(update): update.actionDescription
        case let .homebrew(package): "Upgrade \(package.kind.rawValue.lowercased()) with Homebrew"
        case let .developer(package):
            package.canUpdateAutomatically ? "Install with \(package.managerLabel)" : "Open \(package.manager.rawValue) to finish updating"
        case let .model(model): "Pull with \(model.runtime.rawValue)"
        }
    }

    var opensExternalUpdater: Bool {
        switch self {
        case let .application(update): update.homebrewToken == nil && !update.canInstallDirectly
        case let .developer(package): !package.canUpdateAutomatically
        case .homebrew, .model: false
        }
    }

    var mayRequireAdministratorPassword: Bool {
        switch self {
        case let .application(update): update.homebrewToken != nil
        case let .homebrew(package): package.kind == .cask
        case .developer, .model: false
        }
    }
}

struct BatchUpdateResult: Identifiable, Hashable, Sendable {
    enum Outcome: String, Hashable, Sendable {
        case updated = "Updated"
        case opened = "Action Required"
        case failed = "Failed"
        case notStarted = "Not Started"
    }

    let item: BatchUpdateItem
    let outcome: Outcome
    let detail: String
    var warning: String? = nil
    var id: String { item.id }
}

struct BatchUpdateSummary: Hashable, Sendable {
    let results: [BatchUpdateResult]

    private let indicesByOutcome: [BatchUpdateResult.Outcome: [Int]]

    init(results: [BatchUpdateResult]) {
        self.results = results
        indicesByOutcome = Dictionary(grouping: results.indices) { results[$0].outcome }
    }

    func indices(for outcome: BatchUpdateResult.Outcome) -> [Int] {
        indicesByOutcome[outcome] ?? []
    }

    var updatedCount: Int { indices(for: .updated).count }
    var openedCount: Int { indices(for: .opened).count }
    var failedCount: Int { indices(for: .failed).count }
    var notStartedCount: Int { indices(for: .notStarted).count }
}

struct BatchUpdateProgress: Equatable, Sendable {
    let completed: Int
    let total: Int
    let current: BatchUpdateItem?
    var isFinishing: Bool = false

    var canStop: Bool { !isFinishing && (current == nil || completed + 1 < total) }
}

struct ScanReport: Sendable {
    let apps: [InstalledApp]
    let updates: [AvailableUpdate]
    let checkedAt: Date
    let warnings: [ScanWarning]
    let failedAppSources: [String: Set<UpdateSource>]
    let homebrewInventoryStatus: ScanStatus
    let homebrewCatalogStatus: ScanStatus
    let macOSUpdatesStatus: ScanStatus
    let macOSInstallersStatus: ScanStatus
    let failedDeveloperManagers: Set<DeveloperPackageManager>
    let failedDeveloperExecutablePaths: Set<String>
    let localModelsStatus: ScanStatus
    let failedLocalModelIDs: Set<String>
    let failedLocalModelRuntimes: Set<LocalModelRuntime>
    let homebrewPackages: [HomebrewPackage]
    let adoptableApps: [AdoptableApp]
    let macOSUpdates: [MacOSUpdate]
    let developerPackages: [DeveloperPackage]
    let installedDeveloperManagers: [DeveloperPackageManager]
    let localModels: [LocalLLMModel]

    static let empty = ScanReport(
        apps: [], updates: [], checkedAt: Date(), warnings: [], failedAppSources: [:],
        homebrewInventoryStatus: .disabled, homebrewCatalogStatus: .disabled,
        macOSUpdatesStatus: .disabled, macOSInstallersStatus: .disabled,
        failedDeveloperManagers: [], failedDeveloperExecutablePaths: [],
        localModelsStatus: .disabled, failedLocalModelIDs: [], failedLocalModelRuntimes: [],
        homebrewPackages: [], adoptableApps: [], macOSUpdates: [], developerPackages: [],
        installedDeveloperManagers: [], localModels: []
    )
}

enum ScanStatus: Equatable, Sendable {
    case disabled
    case succeeded
    case failed
}

enum ScanWarningSource: String, Codable, Sendable {
    case catalog = "App Catalog"
    case appStore = "App Store"
    case developer = "Developer"
    case sparkle = "Sparkle"
    case github = "GitHub"
    case homebrew = "Homebrew"
    case macOS = "macOS"
    case developerPackages = "Developer Packages"
    case localModels = "AI Models"
}

struct ScanWarning: Identifiable, Hashable, Codable, Sendable {
    let source: ScanWarningSource
    let itemNames: [String]
    let affectedItemCount: Int
    let message: String
    let itemNamesByID: [String: String]?

    init(source: ScanWarningSource, itemNames: [String] = [], affectedItemCount: Int? = nil,
         itemNamesByID: [String: String]? = nil, message: String) {
        self.source = source
        let uniqueNames = Array(Set(itemNames)).sorted()
        self.itemNames = uniqueNames.prefix(20).map { $0 }
        self.itemNamesByID = itemNamesByID
        self.affectedItemCount = max(affectedItemCount ?? uniqueNames.count, uniqueNames.count, itemNamesByID?.count ?? 0)
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        self.message = trimmed.count > 600 ? String(trimmed.prefix(600)) + "…" : trimmed
    }

    func removingItems(ids: Set<String>) -> ScanWarning? {
        guard let ownership = itemNamesByID else { return self }
        let remaining = ownership.filter { !ids.contains($0.key) }
        guard !remaining.isEmpty else { return nil }
        return ScanWarning(source: source, itemNames: Array(remaining.values),
                           affectedItemCount: remaining.count, itemNamesByID: remaining, message: message)
    }

    var id: String { "\(source.rawValue)|\(message)" }
    var title: String {
        affectedItemCount == 0 ? source.rawValue : "\(source.rawValue) · \(affectedItemCount) item\(affectedItemCount == 1 ? "" : "s")"
    }
    var detail: String {
        guard affectedItemCount > 0, !itemNames.isEmpty else { return message }
        let shown = itemNames.prefix(3).joined(separator: ", ")
        let remainder = affectedItemCount - min(itemNames.count, 3)
        return message + " Affected: " + shown + (remainder > 0 ? " and \(remainder) more." : ".")
    }
}

enum SidebarDestination: String, CaseIterable, Identifiable {
    case dashboard = "Dashboard"
    case monitor = "Monitor"
    case storage = "Storage"
    case cleaner = "Cleaner"
    case uninstaller = "Uninstaller"
    case updates = "Updates"
    case allApps = "Applications"
    case adoptable = "Adoptable"
    case appStore = "App Store"
    case testFlight = "TestFlight"
    case setapp = "Setapp"
    case microsoftAutoUpdate = "Microsoft AutoUpdate"
    case steam = "Steam"
    case otherUpdaters = "Other Updaters"
    case sparkle = "Sparkle"
    case homebrewApps = "Homebrew Apps"
    case github = "GitHub"
    case noSource = "No Source"
    case homebrewPackages = "Homebrew"
    case macOSUpdates = "macOS"
    case history = "History"
    case duplicates = "Duplicates"
    case cveChecker = "CVE Checker"
    case postQuantum = "Post-Quantum"
    case developerPackages = "Developer"
    case localModels = "AI Models"

    var id: Self { self }

    /// Bundled third-party logo for source pages that represent a tool.
    var logoName: String? {
        switch self {
        case .sparkle: "sparkle"
        case .github: "github"
        case .homebrewApps: "homebrew"
        default: nil
        }
    }

    /// Apps whose own icon represents this source. The icon is read from the
    /// installed app at runtime, never bundled, so it is not redistributed.
    var installedAppPaths: [String] {
        switch self {
        case .appStore: ["/System/Applications/App Store.app"]
        case .testFlight: ["/Applications/TestFlight.app"]
        case .setapp: ["/Applications/Setapp.app", NSHomeDirectory() + "/Applications/Setapp.app"]
        case .microsoftAutoUpdate: ["/Library/Application Support/Microsoft/MAU2.0/Microsoft AutoUpdate.app"]
        case .steam: ["/Applications/Steam.app", NSHomeDirectory() + "/Applications/Steam.app"]
        default: []
        }
    }

    var systemImage: String {
        switch self {
        case .dashboard: "gauge.with.dots.needle.50percent"
        case .monitor: "waveform.path.ecg"
        case .storage: "internaldrive"
        case .cleaner: "sparkles"
        case .uninstaller: "trash"
        case .updates: "arrow.down.circle"
        case .allApps: "square.grid.2x2"
        case .adoptable: "arrow.down.app"
        case .appStore: "storefront"
        case .testFlight: "paperplane"
        case .setapp: "square.stack.3d.up"
        case .microsoftAutoUpdate: "arrow.triangle.2.circlepath"
        case .steam: "gamecontroller"
        case .otherUpdaters: "arrow.triangle.2.circlepath.circle"
        case .sparkle: "wand.and.stars"
        case .homebrewApps: "shippingbox"
        case .github: "chevron.left.forwardslash.chevron.right"
        case .noSource: "questionmark.app"
        case .homebrewPackages: "terminal"
        case .macOSUpdates: "apple.logo"
        case .cveChecker: "shield.lefthalf.filled"
        case .postQuantum: "lock.shield"
        case .history: "clock.arrow.circlepath"
        case .duplicates: "square.on.square"
        case .developerPackages: "curlybraces.square"
        case .localModels: "brain.head.profile"
        }
    }

    var headerSystemImage: String {
        switch self {
        case .dashboard: "gauge.with.dots.needle.50percent"
        case .monitor: "waveform.path.ecg"
        case .storage: "internaldrive.fill"
        case .cleaner: "sparkles"
        case .uninstaller: "trash"
        case .updates: "arrow.down.circle.fill"
        case .allApps: "square.grid.2x2.fill"
        case .adoptable: "arrow.down.app.fill"
        case .appStore: "storefront.fill"
        case .testFlight: "paperplane.fill"
        case .setapp: "square.stack.3d.up.fill"
        case .microsoftAutoUpdate: "arrow.triangle.2.circlepath"
        case .steam: "gamecontroller.fill"
        case .otherUpdaters: "arrow.triangle.2.circlepath.circle.fill"
        case .sparkle: "wand.and.stars.inverse"
        case .homebrewApps: "shippingbox.fill"
        case .github: "chevron.left.forwardslash.chevron.right"
        case .noSource: "questionmark.app.fill"
        case .homebrewPackages: "terminal.fill"
        case .macOSUpdates: "apple.logo"
        case .cveChecker: "shield.lefthalf.filled"
        case .postQuantum: "lock.shield.fill"
        case .history: "clock.arrow.circlepath"
        case .duplicates: "square.on.square"
        case .developerPackages: "curlybraces.square.fill"
        case .localModels: "brain.head.profile.fill"
        }
    }
}

enum LocalModelRuntime: String, Codable, CaseIterable, Identifiable, Sendable {
    case ollama = "Ollama"
    case lmStudio = "LM Studio"
    case huggingFace = "Hugging Face"
    var id: Self { self }
    var systemImage: String {
        switch self {
        case .ollama: "circle.hexagongrid.fill"
        case .lmStudio: "brain.head.profile.fill"
        case .huggingFace: "shippingbox.fill"
        }
    }
    var assetName: String {
        switch self {
        case .ollama: "ollama"
        case .lmStudio: "lmstudio"
        case .huggingFace: "huggingface"
        }
    }
}

struct LocalLLMModel: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let variant: String?
    let runtime: LocalModelRuntime
    let installedRevision: String
    let latestRevision: String
    let sizeBytes: Int64?
    let modifiedAt: Date?
    let homepage: URL?
    let executablePath: String?
    let updateReference: String
    let isOutdated: Bool
    var requiresHuggingFaceCLI: Bool { runtime == .huggingFace && executablePath == nil }
    var updateActionTitle: String { requiresHuggingFaceCLI ? "Install hf…" : "Update" }
    var prereleaseChannel: PrereleaseChannel? {
        ModelReleaseChannel.detect(in: variant)
    }
}

enum HomebrewPackageKind: String, Codable, Sendable {
    case formula = "Formula"
    case cask = "Cask"

    var commandFlag: String { self == .formula ? "--formula" : "--cask" }
}

/// "Docker Desktop", "docker-desktop" and "Docker" all name the same product.
func homebrewProductNameVariants(_ value: String) -> Set<String> {
    let normalized = value.lowercased().filter { $0.isLetter || $0.isNumber }
    guard !normalized.isEmpty else { return [] }
    var values: Set<String> = [normalized]
    for suffix in ["desktop", "app"] where normalized.hasSuffix(suffix) && normalized.count > suffix.count {
        values.insert(String(normalized.dropLast(suffix.count)))
    }
    return values
}

extension HomebrewPackage {
    /// A pinned copy: still knows the newer version, but is not outdated.
    init(pinning package: HomebrewPackage) {
        self = HomebrewPackage(token: package.token, displayName: package.displayName, description: package.description,
            homepage: package.homepage, license: package.license, installedVersion: package.installedVersion,
            currentVersion: package.currentVersion, kind: package.kind, isOutdated: false,
            isDependency: package.isDependency, dependencies: package.dependencies, versionScheme: package.versionScheme,
            tap: package.tap, autoUpdates: package.autoUpdates, appArtifactNames: package.appArtifactNames,
            isCommandLineCask: package.isCommandLineCask, isPinned: true)
    }
}

struct HomebrewPackage: Identifiable, Hashable, Sendable {
    var id: String { "\(kind.rawValue):\(token)" }
    var brewName: String {
        guard kind == .formula, let tap, !tap.isEmpty, tap != "homebrew/core" else { return token }
        return "\(tap)/\(token)"
    }
    let token: String
    let displayName: String
    let description: String?
    let homepage: URL?
    let license: String?
    let installedVersion: String
    let currentVersion: String
    let kind: HomebrewPackageKind
    let isOutdated: Bool
    let isDependency: Bool
    let dependencies: [String]
    var versionScheme: Int = 0
    var tap: String? = nil
    /// The cask declares `auto_updates`, so `brew outdated` skips it unless
    /// `--greedy`. Upkeep compares such casks with the installed app instead.
    var autoUpdates = false
    /// App bundles the cask installs, such as `Docker.app` for docker-desktop.
    var appArtifactNames: [String] = []
    /// Casks such as copilot-cli install executables without an app bundle.
    var isCommandLineCask = false
    /// The version in Homebrew's receipt, kept when `installedVersion` is
    /// replaced with the app's own version, so reconciling twice agrees.
    var homebrewRecordedVersion: String? = nil
    /// `brew pin` holds a formula at its installed version; `brew upgrade`
    /// skips it, so Upkeep shows it as current.
    var isPinned = false

    /// A known bundle destination takes precedence over similar product names.
    /// Only casks without a declared app target need the legacy name lookup.
    var appMatchNames: Set<String> {
        guard kind == .cask, !isCommandLineCask else { return [] }
        if !appArtifactNames.isEmpty { return Set(appArtifactNames.map(homebrewAppTarget)) }
        return homebrewProductNameVariants(displayName).union(homebrewProductNameVariants(token))
    }
    var exclusionVersion: String {
        versionScheme == 0 ? currentVersion : "scheme:\(versionScheme)|\(currentVersion)"
    }
    var isRevisionUpdate: Bool {
        kind == .formula && installedVersion.split(separator: "_").first == currentVersion.split(separator: "_").first
            && installedVersion != currentVersion
    }
    /// Homebrew moved the formula back to an older release, usually with a
    /// `version_scheme` bump (openssl@3 3.6.5 → 3.5.9). `brew upgrade` still
    /// installs it, so the row says so instead of looking like an update.
    var isVersionRollback: Bool {
        VersionComparator.compare(currentVersion, installedVersion) == .orderedAscending
    }
    var availablePrereleaseChannel: PrereleaseChannel? {
        VersionComparator.prereleaseChannel(for: currentVersion)
    }
    var prereleaseChannel: PrereleaseChannel? {
        availablePrereleaseChannel
            ?? VersionComparator.prereleaseChannel(for: installedVersion)
    }
    var prereleaseIsInstalled: Bool {
        availablePrereleaseChannel == nil && VersionComparator.isPrerelease(installedVersion)
    }
}

struct AdoptableApp: Identifiable, Hashable, Sendable {
    var id: String { app.id }
    let app: InstalledApp
    let caskToken: String
    let caskVersion: String
    var prereleaseChannel: PrereleaseChannel? { VersionComparator.prereleaseChannel(for: caskVersion) }

    var update: AvailableUpdate? {
        guard UpdateScanner.caskIsNewer(caskVersion, than: app, token: caskToken) else { return nil }
        return AvailableUpdate(
            app: app, availableVersion: caskVersion, source: .homebrew,
            releaseNotes: "A newer version is available from Homebrew. Updating will move this app under Homebrew management.",
            actionURL: nil, homebrewToken: caskToken, requiresHomebrewAdoption: true
        )
    }
}

struct MacOSUpdate: Identifiable, Hashable, Sendable {
    var id: String { label }
    let label: String
    let title: String
    let version: String
    let size: String?
    let requiresRestart: Bool
    let isBeta: Bool
    let isFullInstaller: Bool
    var prereleaseChannel: PrereleaseChannel? {
        VersionComparator.prereleaseChannel(for: "\(title) \(label) \(version)")
            ?? (isBeta ? .beta : nil)
    }
}

enum UpdateRecordKind: String, Codable, Sendable {
    case app = "App"
    case cleanup = "Cleanup"
    case homebrew = "Homebrew"
    case macOS = "macOS"
    case developer = "Developer"
    case model = "AI Model"

    var systemImage: String {
        switch self {
        case .app: "app"
        case .cleanup: "sparkles"
        case .homebrew: "shippingbox"
        case .macOS: "apple.logo"
        case .developer: "chevron.left.forwardslash.chevron.right"
        case .model: "brain.head.profile"
        }
    }

}

enum UpdateRecordAction: String, Codable, Sendable {
    case update
    case uninstall
}

/// A receipt starts before the first move. Fields added to the original
/// two-path format are optional so existing History remains readable.
struct TrashedItem: Codable, Hashable, Sendable, Identifiable {
    enum Outcome: String, Codable, Sendable {
        case pending, moved, kept, unavailable, finder, homebrew
        /// Cleaner deletes for good. `deleting` was never confirmed.
        case deleting, deleted
    }
    var id: String { originalPath }
    let originalPath: String
    var trashPath: String
    var identity: FileIdentity?
    var parent: FileIdentity?
    var owner: String?
    var cleanupSource: CleanupSource?
    var fileLocation: FileScanLocation?
    var electronProfile: ElectronCacheProfile?
    var outcome: Outcome?
    var note: String?
}

struct UpdateRecord: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    let date: Date
    let name: String
    let fromVersion: String
    let toVersion: String
    let kind: UpdateRecordKind
    let originalAppPath: String?
    let backupPath: String?
    let recoveryNote: String?
    var fromBuildVersion: String? = nil
    var toBuildVersion: String? = nil
    /// nil for records saved before uninstalls were recorded; those are updates.
    var action: UpdateRecordAction? = nil
    /// The removed item first, then any app data moved with it.
    var trashedItems: [TrashedItem]? = nil
    /// Retained Library objects actually observed at uninstall. A later scan
    /// must match the same object, not just a folder with the same spelling.
    var retainedData: [String: FileIdentity]? = nil

    var isUninstall: Bool { action == .uninstall }
    var isCleanup: Bool { kind == .cleanup }
    /// A cleanup with nothing in Trash to put back.
    var isPermanent: Bool {
        isCleanup && trashedItems?.allSatisfy { item in
            item.outcome.map { [.deleted, .deleting, .kept, .unavailable].contains($0) } ?? false
        } == true
    }
    var usesTrashReceipt: Bool { trashedItems?.contains { $0.outcome != nil } == true }
    var removalLabel: String? {
        if isCleanup { return "Cleanup" }
        guard isUninstall else { return nil }
        switch trashedItems?.first?.outcome {
        case .pending: return "Check removal"
        case .kept, .unavailable: return "App kept"
        default: return "Uninstalled"
        }
    }

    var fromVersionLabel: String { versionLabel(fromVersion, build: fromBuildVersion) }
    var toVersionLabel: String { versionLabel(toVersion, build: toBuildVersion) }

    private func versionLabel(_ version: String, build: String?) -> String {
        guard let build, !build.isEmpty else { return version }
        return "\(version) (build \(build))"
    }

    var canRevertDirectly: Bool {
        originalAppPath != nil && backupPath.map(FileManager.default.fileExists(atPath:)) == true
    }
}

enum DeveloperPackageManager: String, Codable, CaseIterable, Identifiable, Sendable {
    case node = "Node.js"
    case bun = "Bun"
    case deno = "Deno"
    case npm = "npm"
    case pnpm = "pnpm"
    case yarn = "Yarn"
    case vsCode = "VS Code Extensions"
    case uv = "uv"
    case pipx = "pipx"
    case python = "Python"
    case rubyGems = "RubyGems"
    case rustup = "Rustup"
    case cargo = "Cargo"
    case githubCLI = "GitHub CLI"
    case go = "Go Tools"
    case composer = "Composer"
    case dotnet = ".NET Tools"
    case macPorts = "MacPorts"
    case nix = "Nix"
    case mise = "mise"
    case asdf = "asdf"
    case volta = "Volta"
    case fnm = "fnm"
    case dockerImages = "Docker Images"
    case pixi = "pixi"
    case krew = "Krew"
    case juliaup = "juliaup"
    case opam = "opam"
    case dart = "Dart"
    case poetry = "Poetry"
    case flutter = "Flutter"
    case ghcup = "GHCup"
    case swiftly = "swiftly"
    case conda = "Conda"
    case sdkman = "SDKMAN!"
    case claudeCode = "Claude Code"
    case nvm = "nvm"
    case pyenv = "pyenv"
    case rbenv = "rbenv"
    case googleCloud = "Google Cloud CLI"
    case azureCLI = "Azure CLI Extensions"
    case xcodeSimulators = "Xcode Simulator Runtimes"
    case androidSDK = "Android SDK"
    var id: Self { self }
    /// Docker images change by content digest, and SDKMAN identifiers carry a
    /// vendor suffix ("21.0.5-tem") that reads like a prerelease. Their
    /// scanners only offer a newer target, so any difference is an update.
    /// Simulator runtimes are named by build ("24B8117"), which has no order.
    var comparesExactVersions: Bool { self == .dockerImages || self == .sdkman || self == .xcodeSimulators }
    var belongsToJavaScriptEcosystem: Bool {
        switch self {
        case .node, .bun, .deno, .npm, .pnpm, .yarn, .volta, .fnm: true
        case .vsCode, .uv, .pipx, .python, .rubyGems, .rustup, .cargo,
             .githubCLI, .go, .composer, .dotnet, .macPorts, .nix, .mise, .asdf, .dockerImages,
             .pixi, .krew, .juliaup, .opam, .dart, .poetry, .flutter, .ghcup, .swiftly, .conda, .sdkman, .claudeCode, .nvm,
             .pyenv, .rbenv, .googleCloud, .azureCLI, .xcodeSimulators, .androidSDK: false
        }
    }
    var assetName: String {
        switch self {
        case .node: "node"
        case .bun: "bun"
        case .deno: "deno"
        case .npm: "npm"
        case .pnpm: "pnpm"
        case .yarn: "yarn"
        case .vsCode: "vscode"
        case .uv: "uv"
        case .pipx: "pipx"
        case .python: "python"
        case .rubyGems: "rubygems"
        case .rustup: "rustup"
        case .cargo: "cargo"
        case .githubCLI: "github"
        case .go: "go"
        case .composer: "composer"
        case .dotnet: "dotnet"
        case .macPorts: "macports"
        case .nix: "nix"
        case .mise: "mise"
        case .asdf: "asdf"
        case .volta: "volta"
        case .fnm: "fnm"
        case .dockerImages: "docker"
        case .pixi: "pixi"
        case .krew: "krew"
        case .juliaup: "julia"
        case .opam: "opam"
        case .dart: "dart"
        case .poetry: "poetry"
        case .flutter: "flutter"
        case .ghcup: "haskell"
        case .swiftly: "swift"
        case .conda: "conda"
        case .sdkman: "sdkman"
        case .claudeCode: "claude"
        case .nvm: "nvm"
        case .pyenv: "pyenv"
        case .rbenv: "rbenv"
        case .googleCloud: "googlecloud"
        case .azureCLI: "azure"
        case .xcodeSimulators: "xcode"
        case .androidSDK: "android"
        }
    }
    var packageLabel: String {
        switch self {
        case .node: "JavaScript runtime"
        case .bun: "JavaScript runtime and toolkit"
        case .deno: "JavaScript runtime"
        case .npm, .pnpm: "JavaScript package"
        case .yarn: "JavaScript package manager"
        case .vsCode: "Editor extension"
        case .uv: "uv-managed Python tool"
        case .pipx: "pipx-managed Python tool"
        case .python: "Python package"
        case .rubyGems: "Ruby gem"
        case .rustup: "Rust toolchain"
        case .cargo: "Rust crate"
        case .githubCLI: "GitHub CLI extension"
        case .go: "Go command"
        case .composer: "Composer package"
        case .dotnet: ".NET global tool"
        case .macPorts: "MacPorts port"
        case .nix: "Nix profile package"
        case .mise, .asdf: "Managed developer tool"
        case .volta, .fnm: "Managed JavaScript runtime"
        case .dockerImages: "Docker image"
        case .pixi: "pixi global package"
        case .krew: "kubectl plugin"
        case .juliaup: "Julia release channel"
        case .opam: "OCaml package"
        case .dart: "Dart global package"
        case .poetry: "Python packaging tool"
        case .flutter: "Flutter SDK"
        case .ghcup: "Haskell tool"
        case .swiftly: "Swift toolchain"
        case .conda: "Conda package"
        case .sdkman: "SDKMAN! candidate"
        case .claudeCode: "Command-line coding agent"
        case .nvm: "Node.js version manager"
        case .pyenv: "pyenv Python version"
        case .rbenv: "rbenv Ruby version"
        case .googleCloud: "Cloud command-line tools"
        case .azureCLI: "Azure CLI extension"
        case .xcodeSimulators: "Simulator runtime"
        case .androidSDK: "Android development tool"
        }
    }
    var homepage: URL? {
        switch self {
        case .node: URL(string: "https://nodejs.org")
        case .bun: URL(string: "https://bun.com")
        case .deno: URL(string: "https://deno.com")
        case .npm: URL(string: "https://www.npmjs.com")
        case .pnpm: URL(string: "https://pnpm.io")
        case .yarn: URL(string: "https://yarnpkg.com")
        case .vsCode: URL(string: "https://marketplace.visualstudio.com/vscode")
        case .uv: URL(string: "https://docs.astral.sh/uv")
        case .pipx: URL(string: "https://pipx.pypa.io")
        case .python: URL(string: "https://pypi.org")
        case .rubyGems: URL(string: "https://rubygems.org")
        case .rustup: URL(string: "https://rustup.rs")
        case .cargo: URL(string: "https://crates.io")
        case .githubCLI: URL(string: "https://cli.github.com/manual/gh_extension")
        case .go: URL(string: "https://pkg.go.dev")
        case .composer: URL(string: "https://packagist.org")
        case .dotnet: URL(string: "https://www.nuget.org")
        case .macPorts: URL(string: "https://www.macports.org")
        case .nix: URL(string: "https://nixos.org")
        case .mise: URL(string: "https://mise.jdx.dev")
        case .asdf: URL(string: "https://asdf-vm.com")
        case .volta: URL(string: "https://volta.sh")
        case .fnm: URL(string: "https://github.com/Schniz/fnm")
        case .dockerImages: URL(string: "https://hub.docker.com")
        case .pixi: URL(string: "https://pixi.sh")
        case .krew: URL(string: "https://krew.sigs.k8s.io")
        case .juliaup: URL(string: "https://github.com/JuliaLang/juliaup")
        case .opam: URL(string: "https://opam.ocaml.org")
        case .dart: URL(string: "https://pub.dev")
        case .poetry: URL(string: "https://python-poetry.org")
        case .flutter: URL(string: "https://flutter.dev")
        case .ghcup: URL(string: "https://www.haskell.org/ghcup")
        case .swiftly: URL(string: "https://www.swift.org/install")
        case .conda: URL(string: "https://anaconda.org/conda-forge")
        case .sdkman: URL(string: "https://sdkman.io")
        case .claudeCode: URL(string: "https://code.claude.com/docs/en/setup")
        case .nvm: URL(string: "https://github.com/nvm-sh/nvm")
        case .pyenv: URL(string: "https://github.com/pyenv/pyenv")
        case .rbenv: URL(string: "https://github.com/rbenv/rbenv")
        case .googleCloud: URL(string: "https://cloud.google.com/sdk")
        case .azureCLI: URL(string: "https://learn.microsoft.com/cli/azure/azure-cli-extensions-list")
        case .xcodeSimulators: URL(string: "https://developer.apple.com/documentation/xcode/installing-additional-simulator-runtimes")
        case .androidSDK: URL(string: "https://developer.android.com/cli")
        }
    }
}

struct DeveloperPackage: Identifiable, Hashable, Sendable {
    let id: String
    let isOutdated: Bool
    let name: String
    let currentVersion: String
    let latestVersion: String
    let manager: DeveloperPackageManager
    let executablePath: String
    let registryIdentifier: String?
    let installationContext: String?
    let canUpdateAutomatically: Bool
    let extensionGallery: EditorExtensionGallery?

    /// Keep the executable path as the identity even when two Rubies have
    /// the same gem. Human-readable labels must not change saved exclusions.
    var installationLabel: String? {
        guard manager == .rubyGems, installationContext == nil else { return installationContext }
        if executablePath == "/usr/bin/gem" { return "macOS Ruby (user)" }
        if executablePath.contains("/opt/ruby/") || executablePath == "/opt/homebrew/bin/gem" {
            return "Homebrew Ruby"
        }
        return (executablePath as NSString).deletingLastPathComponent
    }

    var managerLabel: String {
        [manager.rawValue, installationLabel].compactMap { $0 }.joined(separator: " · ")
    }

    init(
        name: String,
        currentVersion: String,
        latestVersion: String,
        manager: DeveloperPackageManager,
        executablePath: String,
        registryIdentifier: String? = nil,
        installationContext: String? = nil,
        canUpdateAutomatically: Bool = true,
        extensionGallery: EditorExtensionGallery? = nil
    ) {
        // Android can change the descriptive title between releases.
        // Its package path stays the same across an update.
        if manager == .androidSDK, let registryIdentifier {
            id = "\(manager.rawValue):\(registryIdentifier):\(executablePath)"
        } else {
            id = "\(manager.rawValue):\(name):\(installationContext ?? executablePath)"
        }
        isOutdated = latestVersion != currentVersion &&
            (manager.comparesExactVersions || VersionComparator.isNewer(latestVersion, than: currentVersion))
        self.name = name
        self.currentVersion = currentVersion
        self.latestVersion = latestVersion
        self.manager = manager
        self.executablePath = executablePath
        self.registryIdentifier = registryIdentifier
        self.installationContext = installationContext
        self.canUpdateAutomatically = canUpdateAutomatically
        self.extensionGallery = extensionGallery
    }

    var availablePrereleaseChannel: PrereleaseChannel? {
        manager.comparesExactVersions ? nil : VersionComparator.prereleaseChannel(for: latestVersion)
    }
    var prereleaseChannel: PrereleaseChannel? {
        if manager.comparesExactVersions { return nil }
        return availablePrereleaseChannel
            ?? VersionComparator.prereleaseChannel(for: currentVersion)
    }
    var prereleaseIsInstalled: Bool {
        !manager.comparesExactVersions
            && availablePrereleaseChannel == nil && VersionComparator.isPrerelease(currentVersion)
    }

    func replacingLatestVersion(with version: String) -> DeveloperPackage {
        DeveloperPackage(
            name: name,
            currentVersion: currentVersion,
            latestVersion: version,
            manager: manager,
            executablePath: executablePath,
            registryIdentifier: registryIdentifier,
            installationContext: installationContext,
            canUpdateAutomatically: canUpdateAutomatically,
            extensionGallery: extensionGallery
        )
    }
}

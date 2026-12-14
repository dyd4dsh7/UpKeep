import Combine
import Foundation
import Observation

enum OperationID: Hashable, Sendable {
    case applicationUpdate(String)
    case homebrewPackage(String)
    case homebrewAdoption(String)
    case developerPackage(String)
    case localModel(String)
    case macOSUpdate(String)
    case historyRestore(UUID)
    case applicationRefresh(String)
    case applicationUninstall(String)
    case homebrewRefresh(String)
    case appManagementPermissionCheck
    case developerRefresh(String)
    case developerScan(DeveloperPackageManager?)
    case packageCleanup(String)
    /// Installing a Homebrew formula to replace a duplicate group.
    case duplicateReplacement(String)
    case localModelScan
    case localModelRuntimeScan(LocalModelRuntime)
    case homebrewInventoryScan
    case homebrewCatalogScan
    case macOSSourceScan
    case unifiedBatch
    case batchItem(String)
}

@MainActor
@Observable
final class UpkeepLibraryState: ObservableObject {
    private(set) var appGeneration: UInt64 = 0
    private(set) var adoptableGeneration: UInt64 = 0
    private(set) var historyGeneration: UInt64 = 0
    private(set) var localModelGeneration: UInt64 = 0
    private(set) var developerGeneration: UInt64 = 0
    private(set) var homebrewGeneration: UInt64 = 0
    private(set) var primaryUpdateGeneration: UInt64 = 0
    private(set) var appUpdateGeneration: UInt64 = 0
    /// App source detection depends on installed apps, casks and app updates.
    /// Changes to models, macOS and developer packages leave these rows intact.
    var applicationSourceGeneration: UInt64 {
        appGeneration &+ homebrewGeneration &+ appUpdateGeneration
    }
    // Stable legacy publisher; all sends remain inside this MainActor model.
    @ObservationIgnored nonisolated(unsafe) let objectWillChange = ObservableObjectPublisher()
    private(set) var generation: UInt64 = 0
    private func changed() { generation &+= 1 }
    var apps: [InstalledApp] = [] { willSet { objectWillChange.send() } didSet { appGeneration &+= 1; changed(); rebuildAppLookups() } }
    var updates: [AvailableUpdate] = [] { willSet { objectWillChange.send() } didSet { appUpdateGeneration &+= 1; primaryUpdateGeneration &+= 1; changed(); rebuildUpdateLookup() } }
    var homebrewPackages: [HomebrewPackage] = [] { willSet { objectWillChange.send() } didSet { homebrewGeneration &+= 1; primaryUpdateGeneration &+= 1; changed(); rebuildHomebrewLookups() } }
    var homebrewServices: [HomebrewService] = [] { willSet { objectWillChange.send() } }
    var homebrewServicesCheckedAt: Date? { willSet { objectWillChange.send() } }
    var homebrewServicesSucceededAt: Date? { willSet { objectWillChange.send() } }
    var homebrewServicesFailure: String? { willSet { objectWillChange.send() } }
    var isCheckingHomebrewServices = false { willSet { objectWillChange.send() } }
    var adoptableApps: [AdoptableApp] = [] { willSet { objectWillChange.send() } didSet { adoptableGeneration &+= 1; changed(); rebuildAdoptableLookups() } }
    var macOSUpdates: [MacOSUpdate] = [] { willSet { objectWillChange.send() } didSet { primaryUpdateGeneration &+= 1; changed() } }
    var updateHistory: [UpdateRecord] = [] { willSet { objectWillChange.send() } didSet { historyGeneration &+= 1; changed() } }
    var developerPackages: [DeveloperPackage] = [] { willSet { objectWillChange.send() } didSet { developerGeneration &+= 1; primaryUpdateGeneration &+= 1; changed(); rebuildDeveloperPackageLookup() } }
    var installedDeveloperManagers: [DeveloperPackageManager] = [] { willSet { objectWillChange.send() } }
    var localModels: [LocalLLMModel] = [] { willSet { objectWillChange.send() } didSet { localModelGeneration &+= 1; primaryUpdateGeneration &+= 1; changed(); rebuildLocalModelLookup() } }

    // Keep records in their inventory arrays. Each array's didSet rebuilds
    // its indices synchronously, including after reordering or removal.
    private var appIndexByID: [String: Int] = [:]
    private var appIndexByProductName: [String: Int] = [:]
    private var appNameVariants: [String: Set<String>] = [:]
    private var updateIndexByAppID: [String: Int] = [:]
    private var homebrewIndexByID: [String: Int] = [:]
    private var caskIndexByProductName: [String: Int] = [:]
    private var homebrewNameVariants: [String: Set<String>] = [:]
    private var adoptableIndexByID: [String: Int] = [:]
    private var developerIndexByID: [String: Int] = [:]
    private var localModelIndexByID: [String: Int] = [:]

    /// Only publish changes. Each write rebuilds indexes and invalidates list projections.
    func reconcileVerifiedApp(_ installed: InstalledApp) {
        if let index = appIndexByID[installed.id], apps[index] != installed {
            apps[index] = installed
        }
        if let index = updateIndexByAppID[installed.id] {
            let update = updates[index]
            let candidates = update.candidates.filter { $0.isNewer(than: installed) }
            if candidates.isEmpty {
                updates.remove(at: index)
            } else if update.app != installed || candidates.count != update.candidates.count {
                updates[index] = AvailableUpdate(app: installed, candidates: candidates)
            }
        }
        if let index = adoptableIndexByID[installed.id], adoptableApps[index].app != installed {
            let item = adoptableApps[index]
            adoptableApps[index] = AdoptableApp(app: installed, caskToken: item.caskToken, caskVersion: item.caskVersion)
        }
    }

    func app(forID id: String) -> InstalledApp? {
        appIndexByID[id].map { apps[$0] }
    }

    func update(for appID: String) -> AvailableUpdate? {
        updateIndexByAppID[appID].map { updates[$0] }
    }

    func homebrewPackage(forID id: String) -> HomebrewPackage? {
        homebrewIndexByID[id].map { homebrewPackages[$0] }
    }

    func adoptableApp(forID id: String) -> AdoptableApp? {
        adoptableIndexByID[id].map { adoptableApps[$0] }
    }

    func adoptableApp(forAppID id: String) -> AdoptableApp? {
        // AdoptableApp uses the installed app's identifier.
        adoptableApp(forID: id)
    }

    func developerPackage(forID id: String) -> DeveloperPackage? {
        developerIndexByID[id].map { developerPackages[$0] }
    }

    func localModel(forID id: String) -> LocalLLMModel? {
        localModelIndexByID[id].map { localModels[$0] }
    }

    /// Immutable references to the same indexes used by the app list. Searches can
    /// resolve sources on a worker without touching observable state.
    struct SourceLookup: Sendable {
        let updates: [AvailableUpdate]
        let updateIndices: [String: Int]
        let appNames: [String: Set<String>]
        let casks: [String: Int]

        func sources(for app: InstalledApp) -> [UpdateSource] {
            var detected = Set<UpdateSource>()
            let update = updateIndices[app.id].map { updates[$0] }
            if let update {
                detected.formUnion(update.candidates.lazy.map(\.source))
            }
            if app.updateManagement == .appStore { detected.insert(.appStore) }
            if app.updateManagement == .microsoftAutoUpdate, app.usesDeveloperUpdateService { detected.insert(.developer) }
            if !casks.isEmpty {
                let names = appNames[app.name] ?? homebrewProductNameVariants(app.name)
                if names.contains(where: { casks[$0] != nil }) { detected.insert(.homebrew) }
            }
            if app.updateManagement == .direct {
                if app.usesDeveloperUpdateService { detected.insert(.developer) }
                if app.sparkleFeedURL != nil { detected.insert(.sparkle) }
                if app.githubRepository != nil { detected.insert(.github) }
            }
            let preferredOrder: [UpdateSource] = [.appStore, .homebrew, .developer, .sparkle, .github]
            let ordered = preferredOrder.filter(detected.contains)
            guard let primary = update?.source else { return ordered }
            return [primary] + ordered.filter { $0 != primary }
        }
    }

    var sourceLookup: SourceLookup {
        SourceLookup(updates: updates, updateIndices: updateIndexByAppID,
                     appNames: appNameVariants, casks: caskIndexByProductName)
    }

    func homebrewPackage(forAppNamed name: String) -> HomebrewPackage? {
        guard !caskIndexByProductName.isEmpty else { return nil }
        return (appNameVariants[name] ?? Self.productNameVariants(name))
            .lazy.compactMap { self.caskIndexByProductName[$0] }
            .min()
            .map { homebrewPackages[$0] }
    }

    func app(for package: HomebrewPackage) -> InstalledApp? {
        (homebrewNameVariants[package.displayName] ?? Self.productNameVariants(package.displayName))
            .union(homebrewNameVariants[package.token] ?? Self.productNameVariants(package.token))
            .union(package.appMatchNames)
            .lazy.compactMap { self.appIndexByProductName[$0] }
            .min()
            .map { apps[$0] }
    }

    private static func firstIndices<Item>(in items: [Item], by id: (Item) -> String) -> [String: Int] {
        var indices = [String: Int](minimumCapacity: items.count)
        // Earlier entries win when discovery reports the same ID twice.
        for index in items.indices.reversed() { indices[id(items[index])] = index }
        return indices
    }

    private func rebuildAppLookups() {
        appIndexByID = Self.firstIndices(in: apps, by: \.id)
        appIndexByProductName.removeAll(keepingCapacity: true)
        appNameVariants.removeAll(keepingCapacity: true)
        for (index, app) in apps.enumerated() {
            let variants = appNameVariants[app.name] ?? Self.productNameVariants(app.name)
            appNameVariants[app.name] = variants
            for name in variants where appIndexByProductName[name] == nil {
                appIndexByProductName[name] = index
            }
        }
    }

    private func rebuildUpdateLookup() {
        updateIndexByAppID = Self.firstIndices(in: updates, by: \.app.id)
    }

    private func rebuildHomebrewLookups() {
        homebrewIndexByID = Self.firstIndices(in: homebrewPackages, by: \.id)
        caskIndexByProductName.removeAll(keepingCapacity: true)
        // Retain only names in the current inventory, keeping memory bounded and
        // allowing lookups of external snapshots to fall back to normalization.
        homebrewNameVariants.removeAll(keepingCapacity: true)
        for (index, package) in homebrewPackages.enumerated() where package.kind == .cask {
            let displayNames = homebrewNameVariants[package.displayName]
                ?? Self.productNameVariants(package.displayName)
            homebrewNameVariants[package.displayName] = displayNames
            let tokenNames = homebrewNameVariants[package.token] ?? Self.productNameVariants(package.token)
            homebrewNameVariants[package.token] = tokenNames
            let names = displayNames.union(tokenNames).union(package.appMatchNames)
            for name in names where caskIndexByProductName[name] == nil {
                caskIndexByProductName[name] = index
            }
        }
    }

    private func rebuildAdoptableLookups() {
        adoptableIndexByID = Self.firstIndices(in: adoptableApps, by: \.id)
    }

    private func rebuildDeveloperPackageLookup() {
        developerIndexByID = Self.firstIndices(in: developerPackages, by: \.id)
    }

    private func rebuildLocalModelLookup() {
        localModelIndexByID = Self.firstIndices(in: localModels, by: \.id)
    }

    private static func productNameVariants(_ value: String) -> Set<String> {
        homebrewProductNameVariants(value)
    }
}

@MainActor
@Observable
final class UpkeepNavigationState: ObservableObject {
    // Stable legacy publisher; all sends remain inside this MainActor model.
    @ObservationIgnored nonisolated(unsafe) let objectWillChange = ObservableObjectPublisher()
    var selection: SidebarDestination = .updates {
        willSet { objectWillChange.send() }
        didSet { selectionClearedByUninstall = false }
    }
    /// After an uninstall the list shows nothing selected instead of jumping to
    /// the next item, until the user picks something or changes section.
    var selectionClearedByUninstall = false { willSet { objectWillChange.send() } }
    var homebrewFilter: HomebrewFilter = .all { willSet { objectWillChange.send() } }
    var appListFilter: AppListFilter = .all { willSet { objectWillChange.send() } }
    var appSortOrder: AppSortOrder = .recommended { willSet { objectWillChange.send() } }
    var appSortAscending = true { willSet { objectWillChange.send() } }
    var homebrewSortOrder: HomebrewSortOrder = .recommended { willSet { objectWillChange.send() } }
    var homebrewSortAscending = true { willSet { objectWillChange.send() } }
    var developerManagerFilter: DeveloperManagerFilter = .all { willSet { objectWillChange.send() } }
    var selectedPackageID: String? {
        willSet { objectWillChange.send() }
        didSet { if selectedPackageID != nil { selectionClearedByUninstall = false } }
    }
    var selectedDeveloperPackageID: String? {
        willSet { objectWillChange.send() }
        didSet { if selectedDeveloperPackageID != nil { selectionClearedByUninstall = false } }
    }
    var selectedDeveloperVersion = "" { willSet { objectWillChange.send() } }
    var selectedLocalModelID: String? {
        willSet { objectWillChange.send() }
        didSet { if selectedLocalModelID != nil { selectionClearedByUninstall = false } }
    }
    var availableDeveloperVersions: [String] = [] { willSet { objectWillChange.send() } }
    var isLoadingDeveloperVersions = false { willSet { objectWillChange.send() } }
    var selectedApp: InstalledApp? {
        willSet { objectWillChange.send() }
        didSet { if selectedApp != nil { selectionClearedByUninstall = false } }
    }
    var updateInspectorSelection: UpdateInspectorSelection? { willSet { objectWillChange.send() } }
    var requestedSearchResult: SearchResultSelection? { willSet { objectWillChange.send() } }
    var inventoryReveal: InventoryReveal? { willSet { objectWillChange.send() } }
    var searchText = "" { willSet { objectWillChange.send() } }
    var pendingRevert: UpdateRecord? { willSet { objectWillChange.send() } }
    var pendingRunningAppConfirmation: RunningAppConfirmation? { willSet { objectWillChange.send() } }
    var pendingHomebrewAuthorizationConfirmation: HomebrewAuthorizationConfirmation? { willSet { objectWillChange.send() } }
    var isShowingBatchReview = false { willSet { objectWillChange.send() } }
    /// Applied after a destination change clears the previous inspector selection.
    @ObservationIgnored var pendingUpdateReveal: PendingUpdateTarget?
}

enum OperationAlert {
    case failure(String)
    case appUninstalled(name: String, remaining: [AppDataLocator.Item])

    var title: String {
        switch self {
        case .failure: "The operation couldn’t be completed"
        case let .appUninstalled(name, _): "\(name) was uninstalled"
        }
    }

    var message: String {
        switch self {
        case let .failure(message): message
        case let .appUninstalled(_, remaining):
            "Some data in \(AppDataLocator.locationSummary(remaining)) couldn’t be moved to the Trash. You can review it in Finder."
        }
    }
}

@MainActor
@Observable
final class UpkeepScanState: ObservableObject {
    // Stable legacy publisher; all sends remain inside this MainActor model.
    @ObservationIgnored nonisolated(unsafe) let objectWillChange = ObservableObjectPublisher()
    var generation: UUID?
    var revision: UInt64 = 0
    var latestFullRevision: UInt64 = 0
    var sourceRevisions: [String: UInt64] = [:]
    var progress: ScanProgress? { willSet { objectWillChange.send() } }
    var firstResultSeconds: TimeInterval? { willSet { objectWillChange.send() } }
    var isScanning = false { willSet { objectWillChange.send() } }
    var lastChecked: Date? { willSet { objectWillChange.send() } }
    var nextScheduledCheck: Date? { willSet { objectWillChange.send() } }
    var operationAlert: OperationAlert? { willSet { objectWillChange.send() } }
    var errorMessage: String? {
        get { operationAlert?.message }
        set { operationAlert = newValue.map(OperationAlert.failure) }
    }
    var scanWarnings: [ScanWarning] = [] { willSet { objectWillChange.send() } }
    var failedAppSources: [String: Set<UpdateSource>] = [:] { willSet { objectWillChange.send() } }
    var completedCheckState: UpdateCheckState? { willSet { objectWillChange.send() } }
    var macOSStatus: ScanStatus? { willSet { objectWillChange.send() } }

    init(lastChecked: Date?) {
        self.lastChecked = lastChecked
    }
}

@MainActor
@Observable
final class UpkeepUpdateExecutionState: ObservableObject {
    // Stable legacy publisher; all sends remain inside this MainActor model.
    @ObservationIgnored nonisolated(unsafe) let objectWillChange = ObservableObjectPublisher()
    var activeOperations = Set<OperationID>() { willSet { objectWillChange.send() } }
    private(set) var activities: [OperationID: UpdateActivity] = [:] { willSet { objectWillChange.send() } }
    static let recentLimit = 100
    private(set) var completedOperations: [CompletedOperation] = [] { willSet { objectWillChange.send() } }
    var batchUpdateProgress: BatchUpdateProgress? { willSet { objectWillChange.send() } }
    /// Checked between batch items; never interrupts an install in progress.
    var isBatchStopRequested = false { willSet { objectWillChange.send() } }
    var appManagementPermissionCheck: AppManagementPermissionCheck? { willSet { objectWillChange.send() } }
    var runningApplications = RunningApplications(identifiers: [], paths: []) { willSet { objectWillChange.send() } }
    var externalUpdateVerifications: [String: ExternalUpdateVerification] = [:] { willSet { objectWillChange.send() } }

    func begin(_ operation: OperationID, targets: Set<MutationTarget>, phase: UpdatePhase,
               label: String, at date: Date = Date()) {
        activities[operation] = UpdateActivity(targets: targets, phase: phase, startedAt: date, label: label)
    }

    func setPhase(_ phase: UpdatePhase, for operation: OperationID) {
        guard let current = activities[operation]?.phase, current != phase else { return }
        activities[operation]?.phase = phase
    }

    func recordVerification(_ result: OperationResult, for operation: OperationID,
                            commandError: String? = nil, verification: OperationVerificationDetail? = nil) {
        guard var activity = activities[operation] else { return }
        activity.result = result
        activity.commandError = commandError
        activity.verification = verification
        activities[operation] = activity
    }

    /// Input has already passed command-log redaction. Bound the aggregate too,
    /// since an operation can execute multiple individually bounded commands.
    func appendRedactedCommandLog(_ text: String, for operation: OperationID) {
        guard !text.isEmpty, let previous = activities[operation]?.commandLog,
              !previous.hasSuffix(OperationCommandLog.truncationMarker) else { return }
        let limit = OperationCommandLog.limit
        if previous.utf8.count + text.utf8.count <= limit {
            activities[operation]?.commandLog = previous.isEmpty ? text : previous + text
        } else {
            let marker = OperationCommandLog.truncationMarker
            let capacity = limit - marker.utf8.count
            let prefix = OperationCommandLog.prefix(previous, maximumBytes: capacity)
            let suffix = OperationCommandLog.prefix(text, maximumBytes: capacity - prefix.utf8.count)
            activities[operation]?.commandLog = prefix + suffix + marker
        }
    }

    func finish(_ operation: OperationID, at date: Date = Date()) {
        guard let activity = activities.removeValue(forKey: operation) else { return }
        completedOperations.insert(CompletedOperation(id: UUID(), operation: operation,
            startedAt: activity.startedAt, finishedAt: date, result: activity.result ?? .unverified,
            label: activity.label, commandError: activity.commandError, verification: activity.verification,
            commandLog: activity.commandLog), at: 0)
        if completedOperations.count > Self.recentLimit { completedOperations.removeLast() }
    }

}

struct ExternalUpdateVerification: Equatable, Sendable {
    enum State: Equatable, Sendable {
        case waiting
        case completed
        case attention
    }

    let state: State
    let detail: String
}

@MainActor
@Observable
final class UpkeepDiagnosticsState: ObservableObject {
    // Stable legacy publisher; all sends remain inside this MainActor model.
    @ObservationIgnored nonisolated(unsafe) let objectWillChange = ObservableObjectPublisher()
    // The log store owns the history. Only retain a display copy while the
    // diagnostics pane is open.
    @ObservationIgnored var isVisible = false
    @ObservationIgnored var displayedRevision: UInt64?
    var lastScanOnly = false { willSet { objectWillChange.send() } }
    private(set) var lastScan: DiagnosticScan?
    var diagnosticEntries: [DiagnosticEntry] = [] {
        willSet { objectWillChange.send() }
        didSet { lastScan = DiagnosticScan(entries: diagnosticEntries) }
    }
    var diagnosticsSearchText = "" { willSet { objectWillChange.send() } }
    var diagnosticsLevelFilter = DiagnosticLevelFilter.all { willSet { objectWillChange.send() } }
    var diagnosticsCategoryFilter: DiagnosticCategory? { willSet { objectWillChange.send() } }
}

/// Bounds refer to the newest-first display copy. A truncated log can lose
/// the start of a scan, so never count unrelated activity as part of it.
struct DiagnosticScan {
    let range: ClosedRange<Int>
    let warnings: Int
    let errors: Int
    let duration: String?

    init?(entries: [DiagnosticEntry]) {
        guard let end = entries.firstIndex(where: {
            $0.category == .scan && $0.message == "Update scan completed"
        }), let start = entries[(end + 1)...].firstIndex(where: {
            $0.category == .scan && ($0.message == "Update scan started" || $0.message == "Update scan completed")
        }), entries[start].message == "Update scan started" else { return nil }
        range = end...start
        warnings = entries[range].count { $0.level == .warning }
        errors = entries[range].count { $0.level == .error }
        duration = entries[end].metadata["Duration"]
    }
}

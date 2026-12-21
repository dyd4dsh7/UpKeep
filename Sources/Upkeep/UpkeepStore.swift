import AppKit
import Combine
import Foundation
import UniformTypeIdentifiers
import UserNotifications

struct RunningAppConfirmation: Identifiable {
    enum Action {
        case update(AvailableUpdate)
        case package(HomebrewPackage)
        case adopt(AdoptableApp)
        case restore(UpdateRecord)
    }

    let id = UUID()
    let apps: [InstalledApp]
    let action: Action

    var title: String { apps.count == 1 ? "Quit \(apps[0].name) and Continue?" : "Quit Running Apps and Continue?" }
    var message: String {
        let names = apps.map(\.name).formatted()
        return "\(names) \(apps.count == 1 ? "is" : "are") currently running. Upkeep must quit \(apps.count == 1 ? "it" : "them") before changing the application files and will reopen \(apps.count == 1 ? "it" : "them") after it finishes."
    }
    var buttonTitle: String {
        switch action {
        case .adopt: "Quit and Adopt"
        case .restore: "Quit and Restore"
        default: "Quit and Update"
        }
    }
}

struct HomebrewAuthorizationConfirmation: Identifiable {
    enum Action {
        case update(AvailableUpdate)
        case package(HomebrewPackage)
        case adopt(AdoptableApp)
    }

    let id = UUID()
    let itemName: String
    let action: Action
}

private enum BatchUpdateError: LocalizedError {
    case couldNotOpen(String)
    case verification(String)

    var errorDescription: String? {
        switch self {
        case let .couldNotOpen(source): "Could not open \(source)."
        case let .verification(message): message
        }
    }
}

@MainActor
final class UpkeepStore: ObservableObject {
    let settings: AppSettings
    private let dependencies: UpkeepDependencies

    // Shared update routines record errors for single-item alerts. A batch item
    // reads the same information into its result without publishing a second
    // alert or overwriting an unrelated operation's error.
    @MainActor
    private final class BatchItemError {
        let owner: ObjectIdentifier
        var message: String?

        init(owner: UpkeepStore) {
            self.owner = ObjectIdentifier(owner)
        }
    }

    @TaskLocal private static var batchItemError: BatchItemError?

    var errorMessage: String? {
        get {
            if let item = Self.batchItemError, item.owner == ObjectIdentifier(self) { return item.message }
            return scanState.errorMessage
        }
        set {
            if let item = Self.batchItemError, item.owner == ObjectIdentifier(self) {
                item.message = newValue
            } else {
                scanState.errorMessage = newValue
            }
        }
    }

    func scanHomebrewServices() async {
        guard !library.isCheckingHomebrewServices else { return }
        library.isCheckingHomebrewServices = true
        library.homebrewServicesCheckedAt = Date()
        defer { library.isCheckingHomebrewServices = false }
        do {
            library.homebrewServices = try await dependencies.homebrew.services()
            library.homebrewServicesSucceededAt = Date()
            library.homebrewServicesFailure = nil
        } catch {
            library.homebrewServicesFailure = error.localizedDescription
        }
    }
    let cveScanState = CVEScanState()
    let postQuantumState: PostQuantumState
    private var automaticCVETask: Task<Void, Never>?
    private var automaticCVEGeneration: UUID?
    private var automaticCVEOwnsScan = false
    let library = UpkeepLibraryState()
    var navigation = UpkeepNavigationState()
    let scanState: UpkeepScanState
    let updateExecutionState = UpkeepUpdateExecutionState()
    let mutationCoordinator = MutationCoordinator()
    var diagnostics = UpkeepDiagnosticsState()
    let descriptions: ItemDescriptionState

    private let refreshScheduler = RefreshScheduler()
    private let fullScanCoordinator = FullScanCoordinator()
    private var developerVersionRequestID: UUID?
    private var runningApplicationObservers = Set<AnyCancellable>()
    private var featureStateObservers = Set<AnyCancellable>()
    private var isRootChangeScheduled = false
    private var didStart = false
    private let startedAt = Date()
    private let cveProjection = ListProjectionCache<CVEInventoryItem, UInt64>()
    private let adoptionProjection = ProjectionCache<InventorySnapshot<AdoptableApp>, VisibleUpdateCountKey>()
    private let developerListProjection = ListProjectionCache<DeveloperPackage, ListProjectionKey<DeveloperListFilterKey>>()
    private let homebrewListProjection = ListProjectionCache<HomebrewPackage, ListProjectionKey<HomebrewFilter>>()
    private struct VisibleInventory {
        let plan: UpdatePlan
        // Manual developer updates count towards badges but cannot enter the batch.
        let developer: [DeveloperPackage]
        let total: Int
    }
    private var visibleProjection: (inventory: UInt64, exclusions: UInt64, expiresAt: Date?, value: VisibleInventory)?
    private var applicationCountProjection: (generation: UInt64, counts: [SidebarDestination: Int])?
    private struct VisibleUpdateCountKey: Equatable { let generation, exclusions: UInt64 }
    private var visibleUpdateCountProjection: (key: VisibleUpdateCountKey, expiresAt: Date?, counts: [SidebarDestination: Int])?
    private var versionCache: [String: [String]] = [:]
    private var versionCacheRequests: [String: UUID] = [:]
    /// Tries automatic updates again after they waited for power or a network.
    private var automaticUpdateRetryTask: Task<Void, Never>?
    /// Whether Homebrew has a formula by this name, looked up once per session.
    private var homebrewFormulaAvailability: [String: Bool] = [:]
    static let automaticUpdateRetryDelay: Duration = .seconds(30 * 60)
    private let externalUpdateVerifier: ExternalUpdateVerifier

    init(
        settings: AppSettings = AppSettings(),
        dependencies: UpkeepDependencies = .live
    ) {
        self.settings = settings
        self.dependencies = dependencies
        self.externalUpdateVerifier = ExternalUpdateVerifier(discovery: dependencies.applicationDiscovery,
            interval: dependencies.externalVerificationInterval)
        self.scanState = UpkeepScanState(lastChecked: settings.lastCompletedScanDate)
        self.postQuantumState = PostQuantumState(defaults: settings.userDefaults)
        self.descriptions = ItemDescriptionState(describer: dependencies.itemDescriber,
                                                 cacheURL: dependencies.descriptionCacheURL)
        bindFeatureState()
    }

    private func bindFeatureState() {
        [library.objectWillChange, navigation.objectWillChange, scanState.objectWillChange,
         updateExecutionState.objectWillChange, diagnostics.objectWillChange, mutationCoordinator.objectWillChange]
            .forEach { publisher in
                publisher
                    .sink { [weak self] _ in self?.scheduleRootChange() }
                    .store(in: &featureStateObservers)
            }
    }

    /// Child feature objects can update several related properties in one
    /// synchronous phase. Publish once after that phase so SwiftUI does not
    /// invalidate the entire root view tree for every individual assignment.
    private func scheduleRootChange() {
        guard !isRootChangeScheduled else { return }
        isRootChangeScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            isRootChangeScheduled = false
            objectWillChange.send()
        }
    }

    func isWorking(_ operation: OperationID) -> Bool {
        if operation == .localModelScan, updateExecutionState.activeOperations.contains(where: {
            if case .localModelRuntimeScan = $0 { return true }
            return false
        }) { return true }
        return updateExecutionState.activeOperations.contains(operation)
            || mutationCoordinator.isBusy(mutationTargets(for: operation))
    }

    func isUpdating(_ update: AvailableUpdate) -> Bool {
        if mutationCoordinator.isBusy(mutationTargets(for: .application(update))) { return true }
        if isWorking(.applicationUpdate(update.id)) { return true }
        guard let token = update.homebrewToken else { return false }
        if let package = homebrewCask(token: token) {
            return isWorking(.homebrewPackage(package.id))
        }
        if let item = adoptableApp(for: update.app), item.caskToken == token {
            return isWorking(.homebrewAdoption(item.id))
        }
        return false
    }

    var isDeveloperScanRunning: Bool {
        updateExecutionState.activeOperations.contains {
            if case .developerScan = $0 { return true }
            return false
        }
    }

    var globalSearchResults: GlobalSearchResults { GlobalSearch(store: self).results }

    var visibleUpdates: [AvailableUpdate] { visibleInventory.plan.applicationUpdates }
    var filteredUpdates: [AvailableUpdate] { matching(visibleUpdates, name: { $0.app.name }) }
    var adoptionSnapshot: InventorySnapshot<AdoptableApp> {
        let key = VisibleUpdateCountKey(generation: library.adoptableGeneration &+ library.appUpdateGeneration,
                                        exclusions: settings.exclusionCacheRevision)
        return adoptionProjection.values(for: key, expiresAt: settings.nextExclusionExpiration) {
            let updated = Set(adoptableApps.compactMap { visibleUpdate(for: $0.app)?.id })
            let sorted = adoptableApps.sorted { left, right in
                let leftUpdated = updated.contains(left.id)
                if leftUpdated != updated.contains(right.id) { return leftUpdated }
                return left.app.name.localizedStandardCompare(right.app.name) == .orderedAscending
            }
            return InventorySnapshot(sorted) { updated.contains($0.id) }
        }
    }

    var outdatedPackageCount: Int { updatePlan.homebrewUpdates.count }
    var visibleDeveloperUpdates: [DeveloperPackage] { visibleInventory.developer }
    var outdatedDeveloperPackageCount: Int { visibleDeveloperUpdates.count }
    var outdatedLocalModelCount: Int { updatePlan.modelUpdates.count }
    var totalUpdateCount: Int { visibleInventory.total }

    private var visibleInventory: VisibleInventory {
        // Casks match apps by name, so the app list is an input too.
        let inventory = library.primaryUpdateGeneration &+ library.appGeneration
        let exclusions = settings.exclusionCacheRevision
        let now = Date()
        if let cached = visibleProjection, cached.inventory == inventory,
           cached.exclusions == exclusions, cached.expiresAt.map({ now < $0 }) ?? true {
            return cached.value
        }
        let developer = developerPackages.filter { $0.isOutdated && !isExcluded($0) }
        let plan = UpdatePlan(
            applicationUpdates: updates.filter { !isExcluded($0) },
            homebrewUpdates: homebrewPackages.filter { $0.isOutdated && !isExcluded($0) },
            macOSUpdates: macOSUpdates,
            developerUpdates: developer.filter(\.canUpdateAutomatically),
            modelUpdates: localModels.filter { $0.isOutdated && !isExcluded($0) }
        )
        let total = plan.primaryUpdateCount + (developer.count - plan.developerUpdates.count)
        let value = VisibleInventory(plan: plan, developer: developer, total: total)
        visibleProjection = (inventory, exclusions, settings.nextExclusionExpiration, value)
        return value
    }

    var filteredDeveloperPackages: [DeveloperPackage] {
        let filter = DeveloperListFilterKey(manager: developerManagerFilter, showCurrent: settings.showCurrentDeveloperPackages)
        return developerListProjection.values(for: ListProjectionKey(generation: library.developerGeneration, query: searchText, filter: filter)) {
            let scoped = filter.showCurrent && filter.manager == .all ? developerPackages : developerPackages.filter {
                (filter.showCurrent || $0.isOutdated) && filter.manager.includes($0.manager)
            }
            return matching(scoped, name: { $0.name })
        }
    }

    var packageCleanupTargets: [PackageCleanupTarget] {
        PackageCleanupTarget.available(
            homebrewURL: HomebrewClient.brewURL,
            installedManagers: installedDeveloperManagers,
            packages: developerPackages
        )
    }

    func scanCleanup(_ target: PackageCleanupTarget, onError: ((String) -> Void)? = nil) async -> PackageCleanupEstimate? {
        guard !mutationCoordinator.isBusy(mutationTargets(for: target)) else {
            let message = "Cleanup review must wait until this package environment finishes changing."
            if let onError { onError(message) } else { errorMessage = message }
            return nil
        }
        return await mutationCoordinator.withAccess(to: mutationTargets(for: target), otherwise: nil) {
            await scanCleanupUnlocked(target, onError: onError)
        }
    }

    private func scanCleanupUnlocked(_ target: PackageCleanupTarget, onError: ((String) -> Void)?) async -> PackageCleanupEstimate? {
        let operationID = OperationID.packageCleanup(target.id)
        guard !isWorking(operationID) else { return nil }
        updateExecutionState.activeOperations.insert(operationID)
        defer { updateExecutionState.activeOperations.remove(operationID) }

        let startedAt = Date()
        errorMessage = nil
        do {
            let estimate = try await dependencies.packageCleanup.scan(target)
            guard !Task.isCancelled else { return nil }
            DiagnosticsStore.shared.record(.info, category: .command, "Package cleanup scan completed", metadata: [
                "Manager": target.title,
                estimate.measurementTitle: estimate.formattedSize,
                "Duration": formattedDiagnosticDuration(since: startedAt)
            ])
            refreshDiagnostics()
            return estimate
        } catch {
            guard !Task.isCancelled else { return nil }
            if let onError { onError(error.localizedDescription) }
            else { errorMessage = error.localizedDescription }
            DiagnosticsStore.shared.record(.error, category: .command, "Package cleanup scan failed", metadata: [
                "Manager": target.title,
                "Duration": formattedDiagnosticDuration(since: startedAt),
                "Error": error.localizedDescription
            ])
            refreshDiagnostics()
            return nil
        }
    }

    func cleanUp(_ target: PackageCleanupTarget, onError: ((String) -> Void)? = nil) async -> PackageCleanupResult? {
        guard !mutationCoordinator.isBusy(mutationTargets(for: target)) else {
            let message = "Cleanup must wait until this package environment finishes changing."
            if let onError { onError(message) } else { errorMessage = message }
            return nil
        }
        return await mutationCoordinator.withAccess(to: mutationTargets(for: target), otherwise: nil) {
            await cleanUpUnlocked(target, onError: onError)
        }
    }

    private func cleanUpUnlocked(_ target: PackageCleanupTarget, onError: ((String) -> Void)?) async -> PackageCleanupResult? {
        let operationID = OperationID.packageCleanup(target.id)
        guard !isWorking(operationID) else { return nil }
        updateExecutionState.activeOperations.insert(operationID)
        defer { updateExecutionState.activeOperations.remove(operationID) }

        let startedAt = Date()
        errorMessage = nil
        do {
            let result = try await dependencies.packageCleanup.cleanup(target)
            DiagnosticsStore.shared.record(.info, category: .command, "Package cleanup completed", metadata: [
                "Manager": target.title,
                "Command": target.commandDescription,
                "Measurement": result.message,
                "Duration": formattedDiagnosticDuration(since: startedAt)
            ])
            refreshDiagnostics()
            return result
        } catch {
            if let onError { onError(error.localizedDescription) }
            else { errorMessage = error.localizedDescription }
            DiagnosticsStore.shared.record(.error, category: .command, "Package cleanup failed", metadata: [
                "Manager": target.title,
                "Command": target.commandDescription,
                "Duration": formattedDiagnosticDuration(since: startedAt),
                "Error": error.localizedDescription
            ])
            refreshDiagnostics()
            return nil
        }
    }

    var visibleOutdatedLocalModels: [LocalLLMModel] { updatePlan.modelUpdates }
    var availableBatchUpdateItems: [BatchUpdateItem] { updatePlan.batchItems }
    var recommendedBatchUpdateItems: [BatchUpdateItem] { updatePlan.recommendedBatchItems }
    var updatePlan: UpdatePlan { visibleInventory.plan }

    var filteredHomebrewPackages: [HomebrewPackage] {
        let key = ListProjectionKey(generation: library.homebrewGeneration,
            // Casks inherit their app's skip rule, which depends on app updates.
            // Both counters only grow, so their sum changes whenever either does.
            relatedGeneration: homebrewFilter == .unmapped ? library.appGeneration
                : homebrewFilter == .updates ? library.appGeneration &+ library.primaryUpdateGeneration : 0,
            exclusions: homebrewFilter == .updates ? settings.exclusionCacheRevision : 0,
            query: searchText, filter: homebrewFilter)
        return homebrewListProjection.values(for: key,
            expiresAt: homebrewFilter == .updates ? settings.nextExclusionExpiration : nil) {
            let scoped = key.filter == .all ? homebrewPackages : homebrewPackages.filter { package in
                switch key.filter {
                case .all: true
                case .updates: package.isOutdated && !isExcluded(package)
                case .requested: !package.isDependency
                case .dependencies: package.isDependency
                case .casks: package.kind == .cask
                case .unmapped: isUnmapped(package)
                }
            }
            return matching(scoped, name: { $0.displayName })
        }
    }

    func app(forID id: String) -> InstalledApp? {
        library.app(forID: id)
    }

    func update(for app: InstalledApp) -> AvailableUpdate? {
        library.update(for: app.id)
    }

    func visibleUpdate(for app: InstalledApp) -> AvailableUpdate? {
        guard let update = library.update(for: app.id), !isExcluded(update) else { return nil }
        return update
    }

    private func homebrewCask(token: String) -> HomebrewPackage? {
        homebrewPackage(forID: "\(HomebrewPackageKind.cask.rawValue):\(token)")
    }

    func homebrewPackage(forID id: String) -> HomebrewPackage? {
        library.homebrewPackage(forID: id)
    }

    func adoptableApp(forID id: String) -> AdoptableApp? {
        library.adoptableApp(forID: id)
    }

    func adoptableApp(for app: InstalledApp) -> AdoptableApp? {
        library.adoptableApp(forAppID: app.id)
    }

    func developerPackage(forID id: String) -> DeveloperPackage? {
        library.developerPackage(forID: id)
    }

    func localModel(forID id: String) -> LocalLLMModel? {
        library.localModel(forID: id)
    }

    func applications(for destination: SidebarDestination) -> [InstalledApp] {
        apps.filter { application($0, belongsTo: destination) }
    }

    /// Source sidebar destinations whose counts come from `applications(for:)`.
    static let applicationSourceDestinations: [SidebarDestination] = [
        .appStore, .testFlight, .setapp, .microsoftAutoUpdate, .steam,
        .otherUpdaters, .homebrewApps, .sparkle, .github, .noSource
    ]

    /// Counts for every `applicationSourceDestinations` entry, computed in one
    /// pass over `apps` and cached until apps, Homebrew packages or updates change.
    func applicationSourceCounts() -> [SidebarDestination: Int] {
        let generation = library.applicationSourceGeneration
        if let cached = applicationCountProjection, cached.generation == generation {
            return cached.counts
        }
        var counts = Dictionary(uniqueKeysWithValues: Self.applicationSourceDestinations.map { ($0, 0) })
        for app in apps {
            for destination in Self.applicationSourceDestinations where application(app, belongsTo: destination) {
                counts[destination, default: 0] += 1
            }
        }
        applicationCountProjection = (generation, counts)
        return counts
    }

    func application(_ app: InstalledApp, belongsTo destination: SidebarDestination) -> Bool {
        switch destination {
        case .allApps: true
        case .appStore: app.updateManagement == .appStore
        case .testFlight: app.updateManagement == .testFlight
        case .setapp: app.updateManagement == .setapp
        case .microsoftAutoUpdate: app.updateManagement == .microsoftAutoUpdate
        case .steam: app.updateManagement == .steam
        case .otherUpdaters:
            [.adobeCreativeCloud, .jetBrainsToolbox, .spotify, .discord, .epicGames, .tailscale, .thincast, .claudeCode]
                .contains(app.updateManagement)
        case .sparkle: sources(for: app).contains(.sparkle)
        case .homebrewApps: homebrewPackage(for: app) != nil
        case .github: sources(for: app).contains(.github)
        case .noSource:
            // An embedded framework alone doesn't tell us where to check.
            !app.updateManagement.isExternallyManaged && sources(for: app).isEmpty
        default: false
        }
    }

    func source(for app: InstalledApp) -> UpdateSource? {
        library.update(for: app.id)?.source ?? sources(for: app).first
    }

    func sources(for app: InstalledApp) -> [UpdateSource] {
        library.sourceLookup.sources(for: app)
    }

    /// Sidebar badge: pending updates that are not skipped or ignored. Pages
    /// without updates of their own (History, CVE Checker) have no badge.
    /// Source-row visibility uses the inventory `applicationSourceCounts()`.
    func count(for destination: SidebarDestination) -> Int {
        switch destination {
        case .updates: totalUpdateCount
        case .allApps: visibleUpdates.count
        case .adoptable: adoptionSnapshot.updateCount
        case .homebrewPackages: outdatedPackageCount
        case .macOSUpdates: macOSUpdates.count { !$0.isFullInstaller }
        case .history, .cveChecker, .postQuantum, .duplicates: 0
        case .developerPackages: outdatedDeveloperPackageCount
        case .localModels: outdatedLocalModelCount
        default: visibleUpdateSourceCounts()[destination]
            ?? visibleUpdates.count { application($0.app, belongsTo: destination) }
        }
    }

    /// Visible (non-excluded) update counts per `applicationSourceDestinations`
    /// entry, computed in one pass and cached until inventory or exclusions change.
    func visibleUpdateSourceCounts() -> [SidebarDestination: Int] {
        let key = VisibleUpdateCountKey(generation: library.applicationSourceGeneration,
                                        exclusions: settings.exclusionCacheRevision)
        let now = Date()
        if let cached = visibleUpdateCountProjection, cached.key == key,
           cached.expiresAt.map({ now < $0 }) ?? true {
            return cached.counts
        }
        var counts = Dictionary(uniqueKeysWithValues: Self.applicationSourceDestinations.map { ($0, 0) })
        for update in visibleUpdates {
            for destination in Self.applicationSourceDestinations where application(update.app, belongsTo: destination) {
                counts[destination, default: 0] += 1
            }
        }
        visibleUpdateCountProjection = (key, settings.nextExclusionExpiration, counts)
        return counts
    }

    func scan() async {
        let ownedRun = await fullScanCoordinator.run {
            await scanOnce()
        } runningChanged: { isScanning = $0 }
        if ownedRun { refreshCVEsAutomatically() }
        if ownedRun && didStart { scheduleNextRefresh() }
        if ownedRun { MemoryRelief.scheduleRelease() }
        if ownedRun && didStart { SelfUpdateController.shared.checkAutomatically() }
    }

    var cveInventoryGeneration: UInt64 {
        library.appGeneration &+ library.homebrewGeneration &+ library.developerGeneration
    }

    var cveInventory: [CVEInventoryItem] {
        cveProjection.values(for: cveInventoryGeneration) {
            var items: [CVEInventoryItem] = []
            items.reserveCapacity(apps.count + homebrewPackages.count + developerPackages.count)
            items.append(contentsOf: apps.lazy.map(CVEInventoryItem.init))
            items.append(contentsOf: homebrewPackages.lazy.map(CVEInventoryItem.init))
            items.append(contentsOf: developerPackages.lazy.map(CVEInventoryItem.init))
            return items
        }
    }

    func makeCVEClient() -> CVEInventoryClient {
        dependencies.makeCVEClient?() ?? CVEInventoryClient()
    }

    /// Coalesces inventory changes while a manual or automatic check is active.
    /// A CVE request never holds up the updater's own scan or operation queue.
    /// Unchanged inventory with fresh, successful results is not re-checked,
    /// and a changed inventory only re-checks new, changed or failed items.
    /// `force` re-checks everything (used when automatic checks are enabled).
    func refreshCVEsAutomatically(force: Bool = false) {
        guard settings.automaticallyCheckCVEs, dependencies.makeCVEClient != nil,
              automaticCVETask == nil, !cveInventory.isEmpty else { return }
        if !force, cveScanState.isCurrent(for: cveInventory) { return }
        let generation = UUID()
        automaticCVEGeneration = generation
        automaticCVETask = Task { [weak self] in
            guard let self else { return }
            defer {
                if automaticCVEGeneration == generation {
                    automaticCVETask = nil; automaticCVEGeneration = nil; automaticCVEOwnsScan = false
                }
            }
            if cveScanState.running {
                await cveScanState.waitForCompletion()
                if cveScanState.inventory == cveInventory && !cveScanState.results.contains(where: { $0.failure != nil }) { return }
            }
            repeat {
                guard settings.automaticallyCheckCVEs, !Task.isCancelled else { return }
                let inventory = cveInventory
                automaticCVEOwnsScan = cveScanState.start(inventory: inventory, client: makeCVEClient(),
                                                          reuseFreshResults: !force)
                await cveScanState.waitForCompletion()
                if inventory == cveInventory { return }
            } while settings.automaticallyCheckCVEs
        }
    }

    func setAutomaticCVEChecking(_ enabled: Bool) {
        settings.automaticallyCheckCVEs = enabled
        if enabled { refreshCVEsAutomatically(force: true) }
        else {
            if automaticCVEOwnsScan { cveScanState.cancel() }
            automaticCVETask?.cancel()
            automaticCVETask = nil
            automaticCVEGeneration = nil
            automaticCVEOwnsScan = false
        }
    }

    func waitForAutomaticCVECheck() async { await automaticCVETask?.value }

    var showsDeveloperInventory: Bool {
        settings.sidebarViewMode == .advanced
            && installedDeveloperManagers.contains(where: settings.enabledDeveloperManagers.contains)
    }

    private var pendingCVESoftware: CVEInventoryItem?

    func showCVESoftware(_ item: CVEInventoryItem) {
        if let id = item.id.removingPrefix("brew|"), !settings.checkHomebrew {
            showSoftwareInSearch(named: item.name, result: .homebrew(id))
        } else if let id = item.id.removingPrefix("developer|"), !showsDeveloperInventory {
            showSoftwareInSearch(named: item.name, result: .developer(id))
        } else {
            pendingCVESoftware = item
            navigation.searchText = ""
            if item.id.hasPrefix("app|") {
                navigation.selection = .allApps
                appListFilter = .all
            } else if item.id.hasPrefix("brew|") {
                navigation.selection = .homebrewPackages
                homebrewFilter = .all
            } else {
                navigation.selection = .developerPackages
                developerManagerFilter = .all
                settings.showCurrentDeveloperPackages = true
            }
        }
    }

    private func showSoftwareInSearch(named name: String, result: SearchResultSelection) {
        selectedApp = nil
        updateInspectorSelection = nil
        navigation.searchText = name
        navigation.requestedSearchResult = result
    }

    /// Apply focus after the destination change clears the previous inspector selection.
    func completeCVESoftwareNavigation() {
        guard let item = pendingCVESoftware else { return }
        pendingCVESoftware = nil
        if navigation.selection == .allApps, let id = item.id.removingPrefix("app|") {
            selectedApp = app(forID: id)
        } else if navigation.selection == .homebrewPackages, let id = item.id.removingPrefix("brew|") {
            selectedPackageID = homebrewPackage(forID: id)?.id
        } else if navigation.selection == .developerPackages, let id = item.id.removingPrefix("developer|") {
            selectedDeveloperPackageID = developerPackage(forID: id)?.id
        }
    }

    func showCVEInfo(for item: CVEInventoryItem) {
        selectedApp = nil
        updateInspectorSelection = nil
        navigation.searchText = ""
        cveScanState.filter = .all
        cveScanState.searchText = item.name
        cveScanState.requestedItemID = item.id
        navigation.selection = .cveChecker
    }

    func revealInventoryResult(_ result: InventoryReveal) {
        navigation.inventoryReveal = result
        navigation.searchText = ""
        navigation.selection = result.destination
    }

    private func publishScanProgress(_ event: ScanProgressEvent, generation: UUID, revision: UInt64, started: Date) {
        guard scanState.generation == generation else { return }
        switch event {
        case let .localModels(report, runtimes):
            if scanState.firstResultSeconds == nil { scanState.firstResultSeconds = Date().timeIntervalSince(started) }
            let owned = Set(LocalModelRuntime.allCases.filter { scanState.sourceRevisions["model.runtime|\($0.rawValue)", default: 0] > revision })
            var merged = Dictionary(report.models.filter { runtimes.contains($0.runtime) && !owned.contains($0.runtime) }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for previous in localModels where report.failedModelIDs.contains(previous.id)
                || report.failedRuntimes.contains(previous.runtime) || owned.contains(previous.runtime)
                || !runtimes.contains(previous.runtime) { merged[previous.id] = previous }
            localModels = merged.values.sorted(by: ScanResultReconciliation.modelOrder)
            if needsModelSelection {
                selectedLocalModelID = localModels.first?.id
            }
        case let .developerPackages(report, managers):
            if scanState.firstResultSeconds == nil { scanState.firstResultSeconds = Date().timeIntervalSince(started) }
            let checkedManagers = managers.filter { scanState.sourceRevisions["developer|\($0.rawValue)", default: 0] <= revision }
            applyDeveloperResults(report, for: checkedManagers)
        case let .macOS(report, includeInstallers, includePrereleases):
            if scanState.firstResultSeconds == nil { scanState.firstResultSeconds = Date().timeIntervalSince(started) }
            let status: ScanStatus = report.updatesSucceeded ? .succeeded : .failed
            let next = ScanResultReconciliation.macOS(
                fresh: report.updates, previous: macOSUpdates, updates: status,
                installers: includeInstallers ? (report.installersSucceeded ? .succeeded : .failed) : .disabled,
                includePrereleases: includePrereleases
            )
            if macOSUpdates != next { macOSUpdates = next }
            scanState.macOSStatus = status
        case let .homebrewInventory(packages):
            if scanState.firstResultSeconds == nil { scanState.firstResultSeconds = Date().timeIntervalSince(started) }
            homebrewPackages = preservingOwnedHomebrewPackages(packages, after: revision)
        case let .discovered(discovered):
            let current = Dictionary(apps.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            apps = discovered.map { app in
                let owned = UpdateSource.allCases.contains {
                    scanState.sourceRevisions["app|\(app.id)|\($0.rawValue)", default: 0] > revision
                }
                return owned ? current[app.id] ?? app : app
            }
        case let .appSource(appID, source, update, warning, completed, total):
            if scanState.firstResultSeconds == nil { scanState.firstResultSeconds = Date().timeIntervalSince(started) }
            scanState.progress = ScanProgress(completed: completed, total: total, lastSource: source)
            guard scanState.sourceRevisions["app|\(appID)|\(source.rawValue)", default: 0] <= revision else { return }
            guard let app = library.app(forID: appID) else { return }
            let previous = library.update(for: appID)
            var candidates = previous?.candidates ?? []
            if warning == nil {
                candidates.removeAll { $0.source == source }
                scanState.failedAppSources[appID]?.remove(source)
            } else {
                scanState.failedAppSources[appID, default: []].insert(source)
            }
            if let update { candidates.append(contentsOf: update.candidates) }
            candidates = candidates.filter { $0.isNewer(than: app) }
            // Most sources have no change. Avoid copying and comparing the
            // entire list for every completed check.
            let replacement = candidates.isEmpty ? nil : AvailableUpdate(app: app, candidates: candidates)
            guard replacement != previous else { return }
            var next = updates
            if previous != nil { next.removeAll { $0.app.id == appID } }
            if let replacement { Self.insertSortedByName(replacement, into: &next) }
            updates = next
        }
    }

    /// Equivalent to appending and then stable-sorting by name, without
    /// re-sorting an already sorted list.
    static func insertSortedByName(_ update: AvailableUpdate, into list: inout [AvailableUpdate]) {
        func ascending(_ left: AvailableUpdate, _ right: AvailableUpdate) -> Bool {
            left.app.name.localizedStandardCompare(right.app.name) == .orderedAscending
        }
        guard zip(list, list.dropFirst()).allSatisfy({ !ascending($1, $0) }) else {
            list.append(update)
            list.sort(by: ascending)
            return
        }
        // Upper bound: after every element that does not sort after `update`.
        var low = 0, high = list.count
        while low < high {
            let mid = (low + high) / 2
            if ascending(update, list[mid]) { high = mid } else { low = mid + 1 }
        }
        list.insert(update, at: low)
    }

    private func scanOnce() async {
        let generation = UUID()
        scanState.revision &+= 1
        let revision = scanState.revision
        scanState.latestFullRevision = revision
        scanState.sourceRevisions = scanState.sourceRevisions.filter { $0.value > revision }
        let started = Date()
        scanState.generation = generation
        scanState.progress = nil
        scanState.firstResultSeconds = nil
        defer { if scanState.generation == generation { scanState.progress = nil; scanState.generation = nil } }
        errorMessage = nil
        let previousCount = totalUpdateCount
        let scanSettings = settings.scanSettings
        let report = await SourceRequestPriority.$current.withValue(.background) {
            await dependencies.scanner.scan(settings: scanSettings) { event in
                await self.publishScanProgress(event, generation: generation, revision: revision, started: started)
            }
        }
        let history = await dependencies.history.records()
        let protectedKeys = Set(scanState.sourceRevisions.filter { $0.value > revision }.keys)
        let hasProtectedApps = protectedKeys.contains { $0.hasPrefix("app|") }
        let protectedUpdates = hasProtectedApps
            ? Dictionary(updates.map { ($0.app.id, $0) }, uniquingKeysWith: { first, _ in first }) : [:]
        let protectedApps = hasProtectedApps
            ? Dictionary(apps.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }) : [:]
        let protectedFailures = scanState.failedAppSources
        recordScanFreshness(report, settings: scanSettings, protecting: protectedKeys)
        scanState.completedCheckState = UpdateCheckState.completed(report: report, settings: scanSettings)
        scanState.macOSStatus = report.macOSUpdatesStatus
        scanState.homebrewInventoryStatus = report.homebrewInventoryStatus
        scanState.failedAppSources = report.failedAppSources
        apps = report.apps
        for app in apps {
            settings.migrateExclusion(from: legacyExclusionKey(for: app), to: exclusionKey(for: app))
        }
        updates = mergedUpdates(from: report)
        if hasProtectedApps {
            var restored: [AvailableUpdate] = []
            var restoredApps = apps
            for (index, app) in apps.enumerated() {
                let sources = Set(UpdateSource.allCases.filter { protectedKeys.contains("app|\(app.id)|\($0.rawValue)") })
                let installed = sources.isEmpty ? app : protectedApps[app.id] ?? app
                if !sources.isEmpty { restoredApps[index] = installed }
                var candidates = library.update(for: app.id)?.candidates.filter { !sources.contains($0.source) } ?? []
                candidates += protectedUpdates[app.id]?.candidates.filter { sources.contains($0.source) } ?? []
                candidates = candidates.filter { $0.isNewer(than: installed) }
                if !candidates.isEmpty { restored.append(AvailableUpdate(app: installed, candidates: candidates)) }
                var failures = scanState.failedAppSources[app.id] ?? []
                failures.subtract(sources)
                failures.formUnion((protectedFailures[app.id] ?? []).intersection(sources))
                scanState.failedAppSources[app.id] = failures.isEmpty ? nil : failures
            }
            apps = restoredApps
            updates = restored.sorted { $0.app.name.localizedStandardCompare($1.app.name) == .orderedAscending }
        }
        var nextPackages = homebrewPackages
        var nextAdoptable = adoptableApps
        switch report.homebrewInventoryStatus {
        case .disabled:
            nextPackages = []
            nextAdoptable = []
        case .failed:
            break
        case .succeeded:
            nextPackages = report.homebrewPackages
            if report.homebrewCatalogStatus == .succeeded { nextAdoptable = report.adoptableApps }
            else if report.homebrewCatalogStatus == .disabled { nextAdoptable = [] }
        }
        homebrewPackages = preservingOwnedHomebrewPackages(nextPackages, after: revision)
        if let selectedApp, let current = library.app(forID: selectedApp.id), selectedApp != current {
            self.selectedApp = current
        }
        let registeredCasks = Set(homebrewPackages.lazy.filter { $0.kind == .cask }.map(\.token))
        adoptableApps = nextAdoptable.filter { !registeredCasks.contains($0.caskToken) }
        let nextSystem = ScanResultReconciliation.macOS(report, previous: macOSUpdates,
                                                        includePrereleases: scanSettings.includePrereleaseUpdates)
        if macOSUpdates != nextSystem { macOSUpdates = nextSystem }
        if updateHistory != history { updateHistory = history }
        let protectedManagers = Set(DeveloperPackageManager.allCases.filter { protectedKeys.contains("developer|\($0.rawValue)") })
        var nextDeveloper = ScanResultReconciliation.developer(report, previous: developerPackages)
        if !protectedManagers.isEmpty {
            nextDeveloper.removeAll { protectedManagers.contains($0.manager) }
            nextDeveloper += developerPackages.filter { protectedManagers.contains($0.manager) }
            nextDeveloper.sort(by: ScanResultReconciliation.developerOrder)
        }
        if developerPackages != nextDeveloper { developerPackages = nextDeveloper }
        let nextManagers = Array(Set(report.installedDeveloperManagers.filter { !protectedManagers.contains($0) })
            .union(installedDeveloperManagers.filter { protectedManagers.contains($0) })).sorted { $0.rawValue < $1.rawValue }
        if installedDeveloperManagers != nextManagers { installedDeveloperManagers = nextManagers }
        let protectedRuntimes = Set(LocalModelRuntime.allCases.filter { protectedKeys.contains("model.runtime|\($0.rawValue)") })
        var nextModels = ScanResultReconciliation.models(report, previous: localModels)
        if !protectedRuntimes.isEmpty {
            nextModels.removeAll { protectedRuntimes.contains($0.runtime) }
            nextModels += localModels.filter { protectedRuntimes.contains($0.runtime) }
            nextModels.sort(by: ScanResultReconciliation.modelOrder)
        }
        if localModels != nextModels { localModels = nextModels }
        let verifiedApps = report.apps.filter { app in
            guard !UpdateSource.allCases.contains(where: {
                protectedKeys.contains("app|\(app.id)|\($0.rawValue)")
            }) else { return false }
            let sources = enabledAppUpdateSources(for: app, settings: scanSettings)
            return !sources.isEmpty && (report.failedAppSources[app.id] ?? []).isEmpty
        }
        settings.recordChecks(
            for: verifiedApps.map(exclusionKey(for:))
                + (report.homebrewInventoryStatus == .succeeded ? report.homebrewPackages.filter {
                    !protectedKeys.contains("homebrew|\($0.kind.rawValue)|\($0.token)")
                }.map(exclusionKey(for:)) : [])
                + report.developerPackages.filter { !protectedManagers.contains($0.manager) && !report.failedDeveloperManagers.contains($0.manager)
                    && !report.failedDeveloperExecutablePaths.contains($0.executablePath) }.map(exclusionKey(for:))
                + report.localModels.filter { !protectedRuntimes.contains($0.runtime) && !report.failedLocalModelIDs.contains($0.id)
                    && !report.failedLocalModelRuntimes.contains($0.runtime) }.map(exclusionKey(for:)),
            at: report.checkedAt
        )
        // Forget check records for items that are no longer installed.
        var itemKeys = Set(apps.lazy.map(exclusionKey(for:)))
        itemKeys.formUnion(homebrewPackages.lazy.map(exclusionKey(for:)))
        itemKeys.formUnion(developerPackages.lazy.map(exclusionKey(for:)))
        itemKeys.formUnion(localModels.lazy.map(exclusionKey(for:)))
        settings.pruneCheckRecords(keepingItemKeys: itemKeys, appIDs: Set(apps.lazy.map(\.id)),
                                   report: report, protecting: protectedKeys)
        scanWarnings = reconciledScanWarnings(report.warnings, protectedKeys: protectedKeys)
        if scanState.completedCheckState == .complete,
           (scanState.failedAppSources.values.contains(where: { !$0.isEmpty })
            || protectedKeys.contains(where: { settings.sourceCheckFreshness[$0]?.failure != nil })) {
            scanState.completedCheckState = .partial
        }
        if !developerManagerFilter.isAvailable(in: installedDeveloperManagers) {
            developerManagerFilter = .all
        }
        lastChecked = report.checkedAt
        settings.lastCompletedScanDate = report.checkedAt
        if selectedPackageID == nil, !selectionClearedByUninstall {
            let advanced = settings.sidebarViewMode == .advanced
            selectedPackageID = filteredHomebrewPackages.first { advanced || !$0.isDependency }?.id
        }
        if needsDeveloperPackageSelection {
            let first = filteredDeveloperPackages.first
            selectedDeveloperPackageID = first?.id
            selectedDeveloperVersion = first?.latestVersion ?? ""
        }
        if needsModelSelection {
            selectedLocalModelID = localModels.first?.id
        }
        refreshDiagnostics()
        notifyIfNeeded(previousCount: previousCount)
    }

    /// Local verification also detects a same-version Intel-to-ARM replacement.
    func verifyAppleSiliconMigration(_ app: InstalledApp) async -> AppleSiliconVerification {
        let installed = await dependencies.applicationDiscovery.discover(at: app.url)
        let result = AppleSiliconVerification.result(original: app, installed: installed)
        guard !Task.isCancelled, let installed, installed.id == app.id, result != .differentApp else { return result }

        library.reconcileVerifiedApp(installed)
        if selectedApp?.id == app.id, selectedApp != installed { selectedApp = installed }
        return result
    }

    private func reconciledScanWarnings(_ reported: [ScanWarning], protectedKeys: Set<String>) -> [ScanWarning] {
        guard !protectedKeys.isEmpty else { return reported }
        var warnings: [ScanWarning] = []
        for warning in reported {
            if warning.itemNamesByID != nil {
                let protectedIDs = Set(apps.filter { app in
                    UpdateSource.allCases.contains { source in
                        source.warningSource == warning.source && protectedKeys.contains("app|\(app.id)|\(source.rawValue)")
                    }
                }.map(\.id))
                if let remaining = warning.removingItems(ids: protectedIDs) { warnings.append(remaining) }
                continue
            }
            var removed = Set(apps.filter { app in
                UpdateSource.allCases.contains { source in
                    source.warningSource == warning.source && protectedKeys.contains("app|\(app.id)|\(source.rawValue)")
                }
            }.map(\.name)).intersection(warning.itemNames)
            if warning.source == .developerPackages {
                removed.formUnion(DeveloperPackageManager.allCases.filter { protectedKeys.contains("developer|\($0.rawValue)") }.map(\.rawValue).filter { warning.itemNames.contains($0) })
            }
            if warning.source == .localModels {
                removed.formUnion(LocalModelRuntime.allCases.filter { protectedKeys.contains("model.runtime|\($0.rawValue)") }.map(\.rawValue).filter { warning.itemNames.contains($0) })
            }
            guard !removed.isEmpty else { warnings.append(warning); continue }
            let count = max(0, warning.affectedItemCount - removed.count)
            if count > 0 {
                warnings.append(ScanWarning(source: warning.source, itemNames: warning.itemNames.filter { !removed.contains($0) },
                    affectedItemCount: count, message: warning.message))
            }
        }
        for app in apps {
            for source in scanState.failedAppSources[app.id] ?? [] {
                let key = "app|\(app.id)|\(source.rawValue)"
                guard protectedKeys.contains(key) else { continue }
                warnings.append(ScanWarning(source: source.warningSource, itemNames: [app.name], itemNamesByID: [app.id: app.name],
                    message: settings.sourceCheckFreshness[key]?.failure ?? "This source could not be verified."))
            }
        }
        for manager in DeveloperPackageManager.allCases {
            let key = "developer|\(manager.rawValue)"
            if protectedKeys.contains(key), let failure = settings.sourceCheckFreshness[key]?.failure {
                warnings.append(ScanWarning(source: .developerPackages, itemNames: [manager.rawValue], message: failure))
            }
        }
        for runtime in LocalModelRuntime.allCases {
            let key = "model.runtime|\(runtime.rawValue)"
            if protectedKeys.contains(key), let failure = settings.sourceCheckFreshness[key]?.failure {
                warnings.append(ScanWarning(source: .localModels, itemNames: [runtime.rawValue], message: failure))
            }
        }
        return warnings
    }

    func refresh(_ app: InstalledApp, sources sourceFilter: Set<UpdateSource>? = nil) async {
        defer { refreshCVEsAutomatically() }
        let operationID = OperationID.applicationRefresh(app.id)
        guard !isWorking(operationID) else { return }
        updateExecutionState.activeOperations.insert(operationID)
        defer { updateExecutionState.activeOperations.remove(operationID) }
        scanState.revision &+= 1
        let revision = scanState.revision
        for source in enabledUpdateSources(for: app).filter({ sourceFilter?.contains($0) ?? true }) {
            scanState.sourceRevisions["app|\(app.id)|\(source.rawValue)"] = scanState.revision
        }

        var refreshedApp = await dependencies.applicationDiscovery.discover(at: app.url) ?? app
        guard !isAppRefreshSuperseded(app.id, revision: revision) else { return }
        let allowCatalog = settings.checkHomebrew && !needsHomebrewInventory && homebrewPackage(for: refreshedApp) == nil
        refreshedApp.catalogRelease = allowCatalog && app.catalogRelease?.matches(refreshedApp) == true ? app.catalogRelease : nil
        if refreshedApp.updateManagement == .macOS {
            replaceApp(app, with: refreshedApp)
            if settings.checkMacOS, sourceFilter == nil { await scanMacOSSource(.updates) }
            return
        }

        var scanSettings = settings.scanSettings
        scanSettings.appSourceFilter = sourceFilter
        if !allowCatalog {
            scanSettings.appSourceFilter = (sourceFilter ?? Set(UpdateSource.allCases)).subtracting([.catalog])
        }
        let report = await dependencies.scanner.scan(app: refreshedApp, settings: scanSettings)
        guard !isAppRefreshSuperseded(app.id, revision: revision) else { return }
        // The cask may be registered under another name, or an inventory
        // refresh may have finished while the catalog was being fetched.
        refreshedApp.catalogRelease = report.catalogRelease.flatMap { release in
            guard settings.checkHomebrew, !needsHomebrewInventory, homebrewPackage(for: refreshedApp) == nil,
                  !homebrewPackages.contains(where: { $0.kind == .cask && $0.token == release.token }) else { return nil }
            return release
        }
        if let index = apps.firstIndex(where: { $0.id == app.id }), apps[index] != refreshedApp { apps[index] = refreshedApp }
        if selectedApp?.id == app.id, selectedApp != refreshedApp { selectedApp = refreshedApp }
        let checkedAt = Date()
        recordAppSourceChecks(app: refreshedApp, settings: scanSettings, failed: report.failedSources, warnings: report.warnings, at: checkedAt)
        var enabledSources = enabledUpdateSources(for: refreshedApp).filter { sourceFilter?.contains($0) ?? true }
        if (app.catalogRelease != nil && (sourceFilter?.contains(.catalog) ?? true)) || report.failedSources.contains(.catalog) {
            enabledSources.insert(.catalog)
        }
        let remainingFailures = sourceFilter == nil ? report.failedSources
            : (scanState.failedAppSources[app.id] ?? []).subtracting(enabledSources).union(report.failedSources)
        scanState.failedAppSources[app.id] = remainingFailures.isEmpty ? nil : remainingFailures
        var candidates = (updates.first(where: { $0.app.id == app.id })?.candidates ?? [])
            .filter { $0.isNewer(than: refreshedApp) }
        candidates.removeAll { candidate in
            if candidate.source == .catalog && refreshedApp.catalogRelease == nil { return true }
            return candidate.source != .homebrew
                && enabledSources.contains(candidate.source)
                && !report.failedSources.contains(candidate.source)
        }
        candidates.append(contentsOf: report.updates.flatMap(\.candidates).filter {
            $0.source != .catalog || refreshedApp.catalogRelease != nil
        })

        if let existingPackage = homebrewPackage(for: refreshedApp), settings.checkHomebrew,
           sourceFilter?.contains(.homebrew) ?? true {
            do {
                if let refreshedPackage = try await dependencies.homebrew.package(
                    token: existingPackage.token,
                    kind: existingPackage.kind,
                    includePrereleases: settings.includePrereleaseUpdates
                ) {
                    replaceHomebrewPackage(refreshedPackage)
                    candidates.removeAll { $0.source == .homebrew && !$0.requiresHomebrewAdoption }
                    if UpdateScanner.allowsHomebrewCandidate(for: refreshedApp),
                       refreshedPackage.reconciled(with: refreshedApp).isOutdated {
                        candidates.append(UpdateCandidate(
                            availableVersion: refreshedPackage.currentVersion,
                            source: .homebrew,
                            releaseNotes: nil,
                            actionURL: nil,
                            homebrewToken: refreshedPackage.token,
                            sourcePrereleaseChannel: nil,
                            requiresHomebrewAdoption: false
                        ))
                    }
                }
            } catch {
                errorMessage = "Could not refresh \(existingPackage.displayName): \(error.localizedDescription)"
            }
        }

        // An install or newer scan may have claimed this app during the Homebrew request.
        guard !isAppRefreshSuperseded(app.id, revision: revision) else { return }
        candidates = candidates.filter {
            guard $0.isNewer(than: refreshedApp) else { return false }
            return !$0.requiresHomebrewAdoption
                || (refreshedApp.allowsHomebrewAdoption
                    && !settings.isHomebrewAdoptionIgnored(key: exclusionKey(for: refreshedApp)))
        }
        updates.removeAll { $0.app.id == app.id }
        if !candidates.isEmpty { updates.append(AvailableUpdate(app: refreshedApp, candidates: candidates)) }
        updates.sort { $0.app.name.localizedStandardCompare($1.app.name) == .orderedAscending }

        let affectedSources = Set(enabledSources.map(\.warningSource))
        for source in affectedSources {
            scanWarnings = reconcileSourceWarnings(existing: scanWarnings,
                fresh: report.warnings.filter { $0.source == source }, source: source,
                checkedName: app.name, checkedID: app.id)
        }
        scanWarnings.append(contentsOf: report.warnings.filter { !affectedSources.contains($0.source) })
        if sourceFilter == nil && !enabledUpdateSources(for: refreshedApp).isEmpty && report.failedSources.isEmpty {
            settings.recordCheck(for: exclusionKey(for: refreshedApp), at: checkedAt)
        }
        refreshDiagnostics()
    }

    /// A per-app refresh must not publish a bundle snapshot older than one an
    /// install or later scan has already claimed for the same app.
    private func isAppRefreshSuperseded(_ appID: String, revision: UInt64) -> Bool {
        guard scanState.latestFullRevision <= revision else { return true }
        return UpdateSource.allCases.contains {
            scanState.sourceRevisions["app|\(appID)|\($0.rawValue)", default: 0] > revision
        }
    }

    /// Manual checks bypass the automatic scan's cached Apple listings.
    func refreshMacOS() async {
        guard settings.checkMacOS else { return }
        await scanMacOSSource(settings.sidebarViewMode == .advanced ? .all : .updates)
    }

    func retryMacOS() async {
        guard settings.checkMacOS else { return }
        let retryInstallers = settings.sidebarViewMode == .advanced && scanWarnings.contains {
            $0.source == .macOS && $0.message.hasPrefix("Full installers:")
        }
        let retryUpdates = scanState.macOSStatus == .failed
        if retryInstallers && retryUpdates { await scanMacOSSource(.all) }
        else { await scanMacOSSource(retryInstallers ? .installers : .updates) }
    }

    func scanMacOSSource(_ scope: MacOSScanScope) async {
        guard !isScanning, !isWorking(.macOSSourceScan) else { return }
        updateExecutionState.activeOperations.insert(.macOSSourceScan)
        defer { updateExecutionState.activeOperations.remove(.macOSSourceScan) }
        let fullRevision = scanState.latestFullRevision
        let attempt = Date()
        let report: MacOSUpdateClient.Report
        do {
            report = try await dependencies.scanner.macOS(scope: scope)
        } catch {
            report = .init(updates: [], currentVersion: "", currentBuild: "", isRunningBeta: false,
                           updatesSucceeded: false, installersSucceeded: false, warnings: [error.localizedDescription])
        }
        guard !Task.isCancelled, scanState.latestFullRevision == fullRevision else { return }

        var attempts: [String: String] = [:]
        var warnings = scanWarnings
        func record(_ key: String, prefix: String, succeeded: Bool) -> ScanStatus {
            warnings.removeAll { $0.source == .macOS && $0.message.hasPrefix(prefix) }
            if succeeded {
                attempts[key] = ""
                return .succeeded
            }
            let matching = report.warnings.first { $0.hasPrefix(prefix) }
            let message = matching.map { $0.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces) }
                ?? report.warnings.first ?? "The source check failed."
            attempts[key] = message
            warnings.append(ScanWarning(source: .macOS, message: "\(prefix) \(message)"))
            return .failed
        }
        let updates = scope.checksUpdates
            ? record("macos.updates", prefix: "Available updates:", succeeded: report.updatesSucceeded) : nil
        let installers = scope.checksInstallers
            ? record("macos.installers", prefix: "Full installers:", succeeded: report.installersSucceeded) : nil
        let advanced = settings.sidebarViewMode == .advanced
        if !advanced, scope == .updates {
            // The user may have switched modes since the last full scan.
            warnings.removeAll { $0.source == .macOS && $0.message.hasPrefix("Full installers:") }
        }
        let next = ScanResultReconciliation.macOS(
            fresh: report.updates, previous: macOSUpdates, updates: updates,
            installers: !advanced && scope == .updates ? .disabled : installers,
            includePrereleases: settings.scanSettings.includePrereleaseUpdates
        )
        if macOSUpdates != next { macOSUpdates = next }
        if let updates { scanState.macOSStatus = updates }
        if warnings != scanWarnings {
            scanWarnings = warnings
            finishRecoveredCheck()
        }
        settings.recordSourceAttempts(attempts, at: attempt)
    }

    private func finishRecoveredCheck() {
        if scanWarnings.isEmpty, scanState.completedCheckState != nil,
           !scanState.failedAppSources.values.contains(where: { !$0.isEmpty }) {
            scanState.completedCheckState = .complete
        }
    }

    private var needsHomebrewInventory: Bool {
        scanState.homebrewInventoryStatus != .succeeded && HomebrewClient.brewURL != nil
    }

    func scanHomebrewCatalog() async {
        await refreshHomebrewChecks(inventory: false)
    }

    func scanHomebrewInventory() async {
        defer { refreshCVEsAutomatically() }
        await refreshHomebrewChecks(inventory: true)
    }

    /// A catalog retry first has to know which casks are already installed.
    /// Recover both checks together when a previous inventory was unavailable.
    private func refreshHomebrewChecks(inventory: Bool) async {
        await mutationCoordinator.withAccess(to: [.packageEnvironment("homebrew")], otherwise: ()) {
            guard self.settings.checkHomebrew, !self.isScanning, !self.isWorking(.homebrewCatalogScan),
                  !self.isWorking(.homebrewInventoryScan) else { return }
            let fullRevision = self.scanState.latestFullRevision
            let needsInventory = self.needsHomebrewInventory
            if inventory || needsInventory {
                self.updateExecutionState.activeOperations.insert(.homebrewInventoryScan)
                defer { self.updateExecutionState.activeOperations.remove(.homebrewInventoryScan) }
                let attempt = Date()
                do {
                    let packages = try await self.dependencies.scanner.homebrewInventory(includePrereleases: self.settings.includePrereleaseUpdates)
                    guard self.settings.checkHomebrew, self.scanState.latestFullRevision == fullRevision else { return }
                    self.scanState.homebrewInventoryStatus = .succeeded
                    self.reconcileHomebrewInventory(packages)
                    self.scanWarnings.removeAll { $0.source == .homebrew && $0.message.hasPrefix("Installed packages:") }
                    self.settings.recordSourceAttempt("homebrew.inventory", at: attempt)
                } catch {
                    guard self.settings.checkHomebrew, self.scanState.latestFullRevision == fullRevision else { return }
                    self.scanState.homebrewInventoryStatus = .failed
                    self.settings.recordSourceAttempt("homebrew.inventory", at: attempt, failure: error.localizedDescription)
                    self.scanWarnings.removeAll { $0.source == .homebrew && $0.message.hasPrefix("Installed packages:") }
                    self.scanWarnings.append(ScanWarning(source: .homebrew, message: "Installed packages: \(error.localizedDescription)"))
                    self.errorMessage = "Could not refresh Homebrew inventory: \(error.localizedDescription)"
                    return
                }
            }
            if inventory && !needsInventory {
                self.finishRecoveredCheck()
                return
            }
            self.updateExecutionState.activeOperations.insert(.homebrewCatalogScan)
            defer { self.updateExecutionState.activeOperations.remove(.homebrewCatalogScan) }
            let attempt = Date()
            do {
                let catalog = try await self.dependencies.scanner.homebrewCatalog()
                guard self.settings.checkHomebrew, self.scanState.latestFullRevision == fullRevision else { return }
                self.applyAppCatalog(catalog, at: attempt)
                self.scanWarnings.removeAll { $0.source == .homebrew && $0.message.hasPrefix("Cask catalog:") }
                self.finishRecoveredCheck()
                self.settings.recordSourceAttempt("homebrew.catalog", at: attempt)
            } catch {
                guard self.settings.checkHomebrew, self.scanState.latestFullRevision == fullRevision else { return }
                self.settings.recordSourceAttempt("homebrew.catalog", at: attempt, failure: error.localizedDescription)
                self.scanWarnings.removeAll { $0.source == .homebrew && $0.message.hasPrefix("Cask catalog:") }
                self.scanWarnings.append(ScanWarning(source: .homebrew, message: "Cask catalog: \(error.localizedDescription)"))
                self.errorMessage = "Could not refresh Homebrew catalogue: \(error.localizedDescription)"
            }
        }
    }

    /// A retry in Check Health must replace the same advisories and adoption
    /// choices as a full scan, without discarding unrelated publisher results.
    private func applyAppCatalog(_ catalog: [CatalogCask], at date: Date) {
        let next = AppReleaseCatalog(catalog).matching(apps, excluding: homebrewPackages)
        if next != apps { apps = next }
        if let selectedApp, let current = library.app(forID: selectedApp.id), selectedApp != current {
            self.selectedApp = current
        }
        let options = settings.scanSettings
        adoptableApps = options.includeAdvancedSources && HomebrewClient.brewURL != nil
            ? HomebrewClient.adoptableApps(from: apps, catalog: catalog, excluding: homebrewPackages)
                .filter { options.includePrereleaseUpdates || !VersionComparator.isPrerelease($0.caskVersion) }
            : []
        var attempts: [String: String] = [:]
        var checked: [String] = []
        updates = apps.compactMap { app in
            var candidates = library.update(for: app.id)?.candidates.filter {
                $0.source != .catalog && !$0.requiresHomebrewAdoption
            } ?? []
            if scanState.failedAppSources[app.id]?.remove(.catalog) != nil {
                if scanState.failedAppSources[app.id]?.isEmpty == true { scanState.failedAppSources[app.id] = nil }
                attempts["app|\(app.id)|\(UpdateSource.catalog.rawValue)"] = ""
            }
            if let listing = app.catalogRelease {
                attempts["app|\(app.id)|\(UpdateSource.catalog.rawValue)"] = ""
                checked.append(exclusionKey(for: app))
                if let update = listing.update(for: app) { candidates += update.candidates }
            }
            if !isHomebrewAdoptionIgnored(app), let update = adoptableApp(for: app)?.update {
                candidates += update.candidates
            }
            return candidates.isEmpty ? nil : AvailableUpdate(app: app, candidates: candidates)
        }
        settings.recordSourceAttempts(attempts, at: date)
        settings.recordChecks(for: checked, at: date)
        scanWarnings.removeAll { $0.source == .catalog }
    }

    private func reconcileHomebrewInventory(_ packages: [HomebrewPackage]) {
        homebrewPackages = packages.map { package in
            guard package.kind == .cask, let app = matchingApp(for: package) else { return package }
            return package.reconciled(with: app)
        }
        removeOwnedCatalogMatches()
        var byApp: [String: AvailableUpdate] = [:]
        for update in updates {
            let retained = update.candidates.filter { $0.source != .homebrew || $0.requiresHomebrewAdoption }
            if !retained.isEmpty { byApp[update.app.id] = AvailableUpdate(app: update.app, candidates: retained) }
        }
        for package in homebrewPackages where package.kind == .cask && package.isOutdated {
            guard let app = matchingApp(for: package), UpdateScanner.allowsHomebrewCandidate(for: app) else { continue }
            let offer = AvailableUpdate(app: app, availableVersion: package.currentVersion, source: .homebrew,
                releaseNotes: nil, actionURL: nil, homebrewToken: package.token)
            let candidates = (byApp[app.id]?.candidates ?? []) + offer.candidates
            byApp[app.id] = AvailableUpdate(app: app, candidates: candidates)
        }
        updates = byApp.values.sorted { $0.app.name.localizedStandardCompare($1.app.name) == .orderedAscending }
        let installedTokens = Set(homebrewPackages.filter { $0.kind == .cask }.map(\.token))
        adoptableApps.removeAll { installedTokens.contains($0.caskToken) }
    }

    private func removeOwnedCatalogMatches() {
        let tokens = Set(homebrewPackages.lazy.filter { $0.kind == .cask }.map(\.token))
        let claimed = apps.filter { app in
            guard let release = app.catalogRelease else { return false }
            return tokens.contains(release.token) || homebrewPackage(for: app) != nil
        }
        for var app in claimed {
            app.catalogRelease = nil
            library.reconcileVerifiedApp(app)
            if selectedApp?.id == app.id { selectedApp = app }
        }
        updates = updates.compactMap { update in
            let retained = update.candidates.filter {
                if $0.requiresHomebrewAdoption, let token = $0.homebrewToken { return !tokens.contains(token) }
                return $0.source != .catalog || update.app.catalogRelease != nil
            }
            return retained.isEmpty ? nil : AvailableUpdate(app: update.app, candidates: retained)
        }
    }

    func refresh(_ package: HomebrewPackage) async {
        defer { refreshCVEsAutomatically() }
        let operationID = OperationID.homebrewRefresh(package.id)
        guard !isWorking(operationID) else { return }
        updateExecutionState.activeOperations.insert(operationID)
        defer { updateExecutionState.activeOperations.remove(operationID) }
        let key = "homebrew|\(package.kind.rawValue)|\(package.token)"
        let attemptedAt = Date()
        do {
            guard let refreshed = try await dependencies.homebrew.package(
                token: package.brewName,
                kind: package.kind,
                includePrereleases: settings.includePrereleaseUpdates
            ) else {
                errorMessage = "Homebrew no longer reports \(package.displayName) as installed."
                settings.recordSourceAttempt(key, at: attemptedAt, failure: errorMessage)
                return
            }
            settings.recordSourceAttempt(key, at: attemptedAt)
            replaceHomebrewPackage(refreshed)
            if let app = homebrewPackageApp(for: refreshed) { await refresh(app) }
            settings.recordCheck(for: exclusionKey(for: refreshed), at: Date())
            refreshDiagnostics()
        } catch {
            errorMessage = "Could not refresh \(package.displayName): \(error.localizedDescription)"
            settings.recordSourceAttempt(key, at: attemptedAt, failure: errorMessage)
        }
    }

    func refresh(_ package: DeveloperPackage) async {
        defer { refreshCVEsAutomatically() }
        let operationID = OperationID.developerRefresh(package.id)
        guard !isWorking(operationID) else { return }
        updateExecutionState.activeOperations.insert(operationID)
        defer { updateExecutionState.activeOperations.remove(operationID) }
        let sourceKey = "developer.versions|\(package.id)"
        let attemptedAt = Date()
        let versions = await dependencies.developerPackages.availableVersions(
            for: package,
            includePrereleases: settings.includePrereleaseUpdates
        )
        guard let latest = versions.first else {
            errorMessage = "No published versions were returned for \(package.name)."
            settings.recordSourceAttempt(sourceKey, at: attemptedAt, failure: errorMessage)
            return
        }
        settings.recordSourceAttempt(sourceKey, at: attemptedAt)
        let refreshed = package.replacingLatestVersion(with: latest)
        if let index = developerPackages.firstIndex(where: { $0.id == package.id }) {
            developerPackages[index] = refreshed
        }
        versionCache[developerVersionCacheKey(for: refreshed)] = versions
        if selectedDeveloperPackageID == package.id {
            availableDeveloperVersions = versions
            selectedDeveloperVersion = latest
        }
        settings.recordCheck(for: exclusionKey(for: refreshed), at: Date())
        refreshDiagnostics()
    }

    func start() async {
        guard !didStart else { return }
        didStart = true
        // Allow discovery and network checks to start while the history actor
        // measures retained bundles. History reads and mutations remain serialized.
        async let maintenance: Void = prepareLocalHistory()
        refreshRunningApplications()
        observeRunningApplications()
        configureSelfUpdate()
        if settings.checkOnLaunch { await scan() }
        scheduleNextRefresh()
        postQuantumState.notifyServerChanges = { [weak self] changes in await self?.notifyServerChanges(changes) }
        postQuantumState.scheduleSavedServerCheck()
        SelfUpdateController.shared.checkAutomatically()
        await maintenance
    }

    /// History is local and must also be available when launch checks are off.
    /// A scan or a completed update may already have published newer records.
    private func prepareLocalHistory() async {
        let generation = library.historyGeneration
        await dependencies.history.maintainStorage()
        guard generation == library.historyGeneration else { return }
        let records = await dependencies.history.records()
        guard generation == library.historyGeneration, records != updateHistory else { return }
        updateHistory = records
    }

    /// One notification for everything a daily saved-server check found.
    func notifyServerChanges(_ changes: [String]) async {
        guard settings.notificationsEnabled, !changes.isEmpty else { return }
        let content = UNMutableNotificationContent()
        content.title = changes.count == 1 ? "A saved server changed" : "\(changes.count) saved server changes"
        var lines = Array(changes.prefix(3))
        if changes.count > 3 { lines.append("And \(changes.count - 3) more. Open Post-Quantum to see them.") }
        content.body = lines.joined(separator: "\n")
        content.sound = .default
        try? await UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "upkeep-post-quantum-servers", content: content, trigger: nil))
    }

    private func configureSelfUpdate() {
        let controller = SelfUpdateController.shared
        controller.isBusy = { [weak self] in
            guard let self else { return false }
            return !self.updateExecutionState.activeOperations.isEmpty
        }
        controller.includePrereleases = { [weak self] in self?.settings.scanSettings.includePrereleaseUpdates ?? false }
        controller.notificationsEnabled = { [weak self] in self?.settings.notificationsEnabled ?? false }
        controller.automaticChecksEnabled = { [weak self] in self?.settings.automaticallyCheckForUpkeepUpdates ?? true }
    }

    func scheduleNextRefresh() {
        let nextDate = settings.refreshInterval.nextDate(
            after: lastChecked ?? startedAt,
            dailyTimeMinutes: settings.dailyRefreshTimeMinutes
        )
        nextScheduledCheck = nextDate
        refreshScheduler.schedule(at: nextDate) { [weak self] in
            await self?.scan()
            await self?.installAutomaticUpdates()
        }
    }

    /// Publish each changed manager once. Keep other managers in their existing
    /// order so a small refresh does not re-sort the entire inventory.
    private func applyDeveloperResults(_ report: DeveloperPackageClient.Report, for managers: Set<DeveloperPackageManager>) {
        guard !managers.isEmpty else { return }
        let previous = developerPackages.filter { managers.contains($0.manager) }
        let replacements = ScanResultReconciliation.developerPackages(
            fresh: report.packages.filter { managers.contains($0.manager) },
            previous: previous, failedManagers: report.failedManagers,
            failedExecutablePaths: report.failedExecutablePaths
        ).sorted(by: ScanResultReconciliation.developerOrder)
        if previous != replacements {
            var merged = developerPackages.filter { !managers.contains($0.manager) }
            if managers.count == 1, let manager = managers.first {
                let index = merged.firstIndex { $0.manager.rawValue > manager.rawValue } ?? merged.endIndex
                merged.insert(contentsOf: replacements, at: index)
            } else if !replacements.isEmpty {
                merged.append(contentsOf: replacements)
                merged.sort(by: ScanResultReconciliation.developerOrder)
            }
            developerPackages = merged
        }
        var installed = Set(installedDeveloperManagers)
        installed.subtract(managers.subtracting(report.failedManagers))
        installed.formUnion(report.installedManagers.filter(managers.contains))
        let ordered = installed.sorted { $0.rawValue < $1.rawValue }
        if installedDeveloperManagers != ordered { installedDeveloperManagers = ordered }
    }

    func scanDeveloperPackages(manager: DeveloperPackageManager?) async {
        defer { refreshCVEsAutomatically() }
        let identifier = OperationID.developerScan(manager)
        guard !isWorking(identifier) else { return }
        updateExecutionState.activeOperations.insert(identifier)
        defer { updateExecutionState.activeOperations.remove(identifier) }
        let managers = manager.map { Set([$0]) } ?? settings.enabledDeveloperManagers
        scanState.revision &+= 1
        let revision = scanState.revision
        for checked in managers { scanState.sourceRevisions["developer|\(checked.rawValue)"] = revision }
        let report = await dependencies.developerPackages.scan(
            enabledManagers: managers,
            includePrereleases: settings.includePrereleaseUpdates
        )
        guard scanState.latestFullRevision <= revision else { return }
        settings.recordSourceAttempts(Dictionary(uniqueKeysWithValues: managers.map { manager in
            let failed = report.hasFailures(for: manager)
            return ("developer|\(manager.rawValue)", failed ? "Some packages in this environment could not be verified." : "")
        }), at: Date())
        scanWarnings = reconcileSourceWarnings(
            existing: scanWarnings, fresh: report.scanWarnings, source: .developerPackages,
            checkedName: manager?.rawValue
        )
        if let manager {
            guard !report.failedManagers.contains(manager) else { return }
            applyDeveloperResults(report, for: managers)
            if !developerManagerFilter.isAvailable(in: installedDeveloperManagers) {
                developerManagerFilter = .all
            }
            versionCache = versionCache.filter { !$0.key.hasPrefix("\(manager.rawValue):") }
        } else {
            developerPackages = ScanResultReconciliation.developerPackages(
                fresh: report.packages, previous: developerPackages,
                failedManagers: report.failedManagers,
                failedExecutablePaths: report.failedExecutablePaths
            ).sorted(by: ScanResultReconciliation.developerOrder)
            installedDeveloperManagers = report.installedManagers
            versionCache.removeAll()
        }
        if let package = selectedDeveloperPackage { await loadAvailableVersions(for: package, force: true) }
    }

    func loadAvailableVersions(for package: DeveloperPackage, force: Bool = false) async {
        guard selectedDeveloperPackageID == package.id else { return }
        let requestID = UUID()
        developerVersionRequestID = requestID
        defer {
            if developerVersionRequestID == requestID {
                isLoadingDeveloperVersions = false
            }
        }
        if selectedDeveloperVersion != package.latestVersion {
            selectedDeveloperVersion = package.latestVersion
        }
        isLoadingDeveloperVersions = true
        if availableDeveloperVersions != [package.latestVersion] {
            availableDeveloperVersions = [package.latestVersion]
        }
        let versions = await developerVersions(for: package, force: force)
        guard !Task.isCancelled, developerVersionRequestID == requestID else { return }
        if selectedDeveloperPackageID == package.id {
            availableDeveloperVersions = versions
            selectedDeveloperVersion = versions.contains(package.latestVersion)
                ? package.latestVersion
                : (versions.first ?? package.currentVersion)
            isLoadingDeveloperVersions = false
        }
    }

    func developerVersions(for package: DeveloperPackage, force: Bool = false) async -> [String] {
        let cacheKey = developerVersionCacheKey(for: package)
        if !force, let cached = versionCache[cacheKey] {
            return cached
        }
        let requestID = UUID()
        versionCacheRequests[cacheKey] = requestID
        let versions = await dependencies.developerPackages.availableVersions(
            for: package, includePrereleases: settings.includePrereleaseUpdates
        )
        if versionCacheRequests[cacheKey] == requestID {
            versionCache[cacheKey] = versions
            versionCacheRequests[cacheKey] = nil
        }
        return versions
    }

    private func developerVersionCacheKey(for package: DeveloperPackage) -> String {
        "\(package.id)|prereleases:\(settings.includePrereleaseUpdates)"
    }

    func performUpdate(_ update: AvailableUpdate) async {
        defer { refreshCVEsAutomatically() }
        guard !isUpdating(update) else { return }
        if update.homebrewToken != nil {
            pendingHomebrewAuthorizationConfirmation = HomebrewAuthorizationConfirmation(
                itemName: update.app.name,
                action: .update(update)
            )
            return
        }
        await continueApplicationUpdate(update)
    }

    private func continueApplicationUpdate(_ update: AvailableUpdate) async {
        if update.homebrewToken != nil || update.canInstallDirectly,
           queueRunningAppConfirmation(for: [update.app], action: .update(update)) { return }
        _ = await performApplicationUpdate(update)
    }

    private func performApplicationUpdate(_ update: AvailableUpdate) async -> Bool {
        await mutationCoordinator.withAccess(to: mutationTargets(for: .application(update)), otherwise: false) {
            await performApplicationUpdateUnlocked(update)
        }
    }

    private func performApplicationUpdateUnlocked(_ update: AvailableUpdate) async -> Bool {
        let operationID = OperationID.applicationUpdate(update.id)
        guard !isWorking(operationID) else { return false }
        updateExecutionState.activeOperations.insert(operationID)
        defer { updateExecutionState.activeOperations.remove(operationID) }
        return await performUpdateNow(update)
    }

    private func performUpdateNow(_ update: AvailableUpdate) async -> Bool {
        if update.app.isUpkeep, SelfUpdateController.shared.isEnabled {
            // The packaged app replaces itself through the verified self-update
            // flow, which runs after this action returns and quits Upkeep.
            // Elsewhere, and in batches, the release page opens as before.
            Task { @MainActor in SelfUpdateController.shared.updateFromList() }
            return true
        }
        if let token = update.homebrewToken {
            if let package = homebrewCask(token: token) {
                return await updatePackageNow(package)
            } else if let item = adoptableApp(for: update.app), item.caskToken == token {
                return await updateAdoptableAppNow(item)
            } else {
                let operationID = OperationID.applicationUpdate(update.id)
                beginUpdateActivity(operationID, targets: mutationTargets(for: .application(update)), phase: .backingUp)
                defer { endUpdateActivity(operationID) }
                let record: UpdateRecord
                do {
                    record = try await dependencies.history.prepareAppBackup(
                        app: update.app, toVersion: update.availableVersion, kind: .homebrew
                    )
                } catch {
                    errorMessage = "Could not create a rollback backup: \(error.localizedDescription)"
                    recordUpdateFailure(item: update.app.name, action: "Prepare rollback backup", error: error)
                    return false
                }
                setUpdatePhase(.updating, for: operationID)
                let succeeded = await execute(
                    label: update.app.name,
                    activity: operationID,
                    metadata: updateDiagnosticMetadata(update)
                ) { try await self.dependencies.homebrew.upgradeCask(token: token) }
                let package = HomebrewPackage(token: token, displayName: update.app.name,
                    description: nil, homepage: nil, license: nil,
                    installedVersion: update.app.installedVersion, currentVersion: update.availableVersion,
                    kind: .cask, isOutdated: true, isDependency: false, dependencies: [])
                return await verifyCaskMutation(package, original: update.app, record: record,
                    commandSucceeded: succeeded, commandError: errorMessage, operationID: operationID)

            }
        } else if update.canInstallDirectly {
            let operationID = OperationID.applicationUpdate(update.id)
            beginUpdateActivity(operationID, targets: mutationTargets(for: .application(update)), phase: .backingUp)
            defer { endUpdateActivity(operationID) }
            let record: UpdateRecord
            do {
                record = try await dependencies.history.prepareAppBackup(
                    app: update.app, toVersion: update.availableVersion, kind: .app
                )
            } catch {
                errorMessage = "Could not create a rollback backup: \(error.localizedDescription)"
                recordUpdateFailure(
                    item: update.app.name,
                    action: "Prepare rollback backup",
                    error: error
                )
                return false
            }
            let succeeded = await execute(
                label: update.app.name,
                activity: operationID,
                metadata: updateDiagnosticMetadata(update)
            ) {
                try await self.dependencies.directAppInstaller.install(update: update) { phase in
                    await self.setUpdatePhase(phase, for: operationID)
                }
            }
            return await verifyDirectInstallation(update, record: record, commandSucceeded: succeeded,
                commandError: errorMessage, operationID: operationID)

        } else if update.source == .appStore, dependencies.appStoreUpdater.isAvailable,
                  let appID = MacAppStoreCLI.appID(from: update.primaryCandidate.actionURL) {
            // mas installs the update without the App Store app; sudo asks for
            // the password in Terminal. The App Store keeps the app's data.
            let operationID = OperationID.applicationUpdate(update.id)
            beginUpdateActivity(operationID, targets: mutationTargets(for: .application(update)), phase: .updating)
            defer { endUpdateActivity(operationID) }
            var metadata = updateDiagnosticMetadata(update)
            metadata["Command"] = "sudo mas update \(appID)"
            let succeeded = await execute(label: update.app.name, activity: operationID, metadata: metadata) {
                try await self.dependencies.appStoreUpdater.update(appID: appID)
            }
            if succeeded { await refresh(update.app) }
            return succeeded
        } else if let actionURL = update.externalActionURL {
            let operationID = OperationID.applicationUpdate(update.id)
            beginUpdateActivity(operationID, targets: mutationTargets(for: .application(update)), phase: .opening)
            defer { endUpdateActivity(operationID) }
            let opened = dependencies.externalOpener.open(actionURL)
            recordExternalUpdateAction(update, opened: opened)
            return opened
        }
        return false
    }

    func updatePackage(_ package: HomebrewPackage) async {
        defer { refreshCVEsAutomatically() }
        if package.kind == .cask {
            pendingHomebrewAuthorizationConfirmation = HomebrewAuthorizationConfirmation(
                itemName: package.displayName,
                action: .package(package)
            )
            return
        }
        await continuePackageUpdate(package)
    }

    private func continuePackageUpdate(_ package: HomebrewPackage) async {
        if package.kind == .cask,
           let app = matchingApp(for: package),
           queueRunningAppConfirmation(for: [app], action: .package(package)) { return }
        _ = await updatePackageNow(package)
    }

    private func updatePackageNow(_ package: HomebrewPackage) async -> Bool {
        await mutationCoordinator.withAccess(to: mutationTargets(for: .homebrew(package)), otherwise: false) {
            await updatePackageUnlocked(package)
        }
    }

    private func updatePackageUnlocked(_ package: HomebrewPackage) async -> Bool {
        let operationID = OperationID.homebrewPackage(package.id)
        guard !isWorking(operationID) else { return false }
        updateExecutionState.activeOperations.insert(operationID)
        defer { updateExecutionState.activeOperations.remove(operationID) }
        beginUpdateActivity(operationID, targets: mutationTargets(for: .homebrew(package)), phase: .backingUp)
        defer { endUpdateActivity(operationID) }

        let record = await recoveryRecord(for: package)
        if package.kind == .cask, matchingApp(for: package) != nil, record == nil { return false }
        setUpdatePhase(.updating, for: operationID)
        let succeeded = await execute(label: package.displayName, activity: operationID, metadata: [
            "Source": "Homebrew",
            "From": package.installedVersion,
            "To": package.currentVersion
        ]) { try await self.dependencies.homebrew.upgrade(package) }
        if package.kind == .formula {
            return await verifyFormulaMutation(package, record: record, commandSucceeded: succeeded,
                commandError: errorMessage, operationID: operationID)
        }
        guard let original = matchingApp(for: package) else {
            return await verifyFormulaMutation(package, record: record, commandSucceeded: succeeded,
                commandError: errorMessage, operationID: operationID)
        }
        return await verifyCaskMutation(package, original: original, record: record,
            commandSucceeded: succeeded, commandError: errorMessage, operationID: operationID)
    }

    private func claimVerifiedAppState(_ app: InstalledApp) {
        scanState.revision &+= 1
        for source in UpdateSource.allCases {
            scanState.sourceRevisions["app|\(app.id)|\(source.rawValue)"] = scanState.revision
        }
    }

    private func verifyDirectInstallation(_ update: AvailableUpdate, record: UpdateRecord,
                                          commandSucceeded: Bool, commandError: String?,
                                          operationID: OperationID) async -> Bool {
        setUpdatePhase(.refreshing, for: operationID)
        let installed = await dependencies.applicationDiscovery.discover(at: update.app.url)
        let verification = AppInstallationVerification.evaluate(original: update.app, observed: installed,
            targetVersion: update.availableVersion, targetBuild: update.primaryCandidate.availableBuildVersion,
            comparesBuild: update.primaryCandidate.comparesBuildVersion)
        recordOperationVerification(verification == .unverified ? .unverified : verification == .unchanged ? .unchanged : .verified,
                                    for: operationID, commandError: commandError,
                                    verification: verification == .unverified ? nil : installed.map { app in
                                        OperationVerificationDetail(requested: update.availableVersion + (update.primaryCandidate.availableBuildVersion.map { " (build \($0))" } ?? ""),
                                            observed: app.installedVersion + (app.buildVersion.map { " (build \($0))" } ?? ""),
                                            targetReached: AppInstallationVerification.targetReached(observed: app,
                                                version: update.availableVersion, build: update.primaryCandidate.availableBuildVersion,
                                                comparesBuild: update.primaryCandidate.comparesBuildVersion))
                                    })
        guard verification != .unverified, let installed else {
            errorMessage = commandError ?? "The installed bundle for \(update.app.name) could not be verified. Its recovery backup was retained."
            return false
        }
        claimVerifiedAppState(installed)
        if let index = apps.firstIndex(where: { $0.id == update.app.id }) { apps[index] = installed }
        updates = updates.compactMap { candidate in
            guard candidate.app.id == update.app.id else { return candidate }
            let remaining = candidate.candidates.filter { $0.isNewer(than: installed) }
            return remaining.isEmpty ? nil : AvailableUpdate(app: installed, candidates: remaining)
        }
        guard verification != .unchanged else {
            await dependencies.history.discardBackup(for: record)
            errorMessage = commandError ?? "The installer finished, but \(update.app.name) is still installed at \(installed.installedVersion)."
            return false
        }
        let warning = await saveUpdateHistory(UpdateRecord(id: record.id, date: record.date, name: record.name,
            fromVersion: record.fromVersion, toVersion: installed.installedVersion, kind: record.kind,
            originalAppPath: record.originalAppPath, backupPath: record.backupPath, recoveryNote: record.recoveryNote,
            fromBuildVersion: update.app.buildVersion, toBuildVersion: installed.buildVersion))
        settings.recordCheck(for: exclusionKey(for: installed), at: Date())
        errorMessage = commandError.map { "Installed \(installed.installedVersion), but the installer reported: \($0)" } ?? warning
        if verification == .changed(targetReached: false), errorMessage == nil {
            errorMessage = "Installed \(installed.installedVersion), but the requested version or build for \(update.app.name) was not reached."
        }
        return commandSucceeded && verification == .changed(targetReached: true)
    }

    private func verifyCaskMutation(_ package: HomebrewPackage, original: InstalledApp,
                                    record: UpdateRecord?, commandSucceeded: Bool,
                                    commandError: String?, operationID: OperationID) async -> Bool {
        setUpdatePhase(.refreshing, for: operationID)
        let key = "homebrew|Cask|\(package.token)"
        let target = package.currentVersion.split(separator: ",", maxSplits: 1).map(String.init)
        let installedBundle = await dependencies.applicationDiscovery.discover(at: original.url)
        let verification = AppInstallationVerification.evaluate(original: original, observed: installedBundle,
            targetVersion: target.first ?? package.currentVersion, targetBuild: target.count == 2 ? target[1] : nil)
        recordOperationVerification(verification == .unverified ? .unverified : verification == .unchanged ? .unchanged : .verified,
                                    for: operationID, commandError: commandError,
                                    verification: verification == .unverified ? nil : installedBundle.map { app in
                                        OperationVerificationDetail(requested: package.currentVersion,
                                            observed: app.installedVersion + (app.buildVersion.map { " (build \($0))" } ?? ""),
                                            targetReached: AppInstallationVerification.targetReached(observed: app,
                                                version: target.first ?? package.currentVersion, build: target.count == 2 ? target[1] : nil))
                                    })
        guard verification != .unverified, let installed = installedBundle else {
            let message = "The installed bundle for \(package.displayName) could not be verified. Its recovery backup was retained."
            settings.recordSourceAttempt(key, at: Date(), failure: message)
            errorMessage = commandError ?? message
            return false
        }
        claimVerifiedAppState(installed)
        if let index = apps.firstIndex(where: { $0.id == original.id }) { apps[index] = installed }
        let versionComparison = VersionComparator.compare(installed.installedVersion, target.first ?? package.currentVersion)
        let buildPending = versionComparison == .orderedSame && target.count == 2
            && VersionComparator.isNewer(target[1], than: installed.buildVersion ?? "")
        let observed = HomebrewPackage(token: package.token, displayName: package.displayName,
            description: package.description, homepage: package.homepage, license: package.license,
            installedVersion: installed.installedVersion, currentVersion: package.currentVersion, kind: .cask,
            isOutdated: versionComparison == .orderedAscending || buildPending,
            isDependency: package.isDependency, dependencies: package.dependencies, tap: package.tap)
        replaceHomebrewPackage(observed)
        settings.recordSourceAttempt(key, at: Date())
        settings.recordCheck(for: exclusionKey(for: observed), at: Date())
        updates = updates.compactMap { update in
            guard update.app.id == original.id else { return update }
            let candidates = update.candidates.filter { $0.isNewer(than: installed) }
            return candidates.isEmpty ? nil : AvailableUpdate(app: installed, candidates: candidates)
        }
        guard verification != .unchanged else {
            if let record { await dependencies.history.discardBackup(for: record) }
            errorMessage = commandError ?? "Homebrew finished, but \(package.displayName) is still installed at \(installed.installedVersion)."
            return false
        }
        var historyWarning: String?
        if let record {
            historyWarning = await saveUpdateHistory(UpdateRecord(id: record.id, date: record.date, name: record.name,
                fromVersion: record.fromVersion, toVersion: installed.installedVersion, kind: record.kind,
                originalAppPath: record.originalAppPath, backupPath: record.backupPath, recoveryNote: record.recoveryNote,
                fromBuildVersion: original.buildVersion, toBuildVersion: installed.buildVersion))
        }
        errorMessage = commandError.map { "Installed \(installed.installedVersion), but Homebrew reported: \($0)" } ?? historyWarning
        if errorMessage == nil && observed.isOutdated {
            errorMessage = "Installed \(installed.installedVersion), but \(package.currentVersion) is still available for \(package.displayName)."
        }
        return commandSucceeded && errorMessage == nil && !observed.isOutdated
    }

    private func verifyFormulaMutation(
        _ package: HomebrewPackage, record: UpdateRecord?, commandSucceeded: Bool,
        commandError: String?, operationID: OperationID
    ) async -> Bool {
        setUpdatePhase(.refreshing, for: operationID)
        recordOperationVerification(.unverified, for: operationID, commandError: commandError)
        let attempt = Date()
        let sourceKey = "homebrew|\(package.kind.rawValue)|\(package.token)"
        do {
            guard let observed = try await dependencies.homebrew.package(token: package.brewName,
                kind: package.kind, includePrereleases: settings.includePrereleaseUpdates) else {
                settings.recordSourceAttempt(sourceKey, at: attempt, failure: "Package is no longer reported as installed.")
                errorMessage = "Homebrew finished, but \(package.displayName) is no longer reported as installed. Check Homebrew before retrying."
                return false
            }
            replaceHomebrewPackage(observed)
            settings.recordSourceAttempt(sourceKey, at: attempt, failure: nil)
            settings.recordCheck(for: exclusionKey(for: observed), at: attempt)
            let changed = observed.installedVersion != package.installedVersion
            recordOperationVerification(changed ? .verified : .unchanged, for: operationID, commandError: commandError,
                verification: OperationVerificationDetail(requested: package.currentVersion, observed: observed.installedVersion,
                    targetReached: !observed.isOutdated))
            if changed, let record {
                let actual = UpdateRecord(id: record.id, date: record.date, name: record.name,
                    fromVersion: record.fromVersion, toVersion: observed.installedVersion, kind: record.kind,
                    originalAppPath: record.originalAppPath, backupPath: record.backupPath,
                    recoveryNote: record.recoveryNote)
                let warning = await saveUpdateHistory(actual)
                if let warning { errorMessage = warning }
            }
            updateHistory = await dependencies.history.records()
            if let commandError, !commandSucceeded { errorMessage = commandError }
            else if !changed {
                errorMessage = "Homebrew completed the command, but \(package.displayName) is still installed at \(observed.installedVersion)."
            } else if observed.isOutdated {
                errorMessage = "Homebrew changed \(package.displayName) to \(observed.installedVersion), but \(observed.currentVersion) is still available."
            }
            return changed && !observed.isOutdated && errorMessage == nil
        } catch {
            settings.recordSourceAttempt(sourceKey, at: attempt, failure: error.localizedDescription)
            errorMessage = commandError ?? "Could not refresh \(package.displayName): \(error.localizedDescription)"
            return false
        }
    }

    func adopt(_ item: AdoptableApp) async {
        pendingHomebrewAuthorizationConfirmation = HomebrewAuthorizationConfirmation(
            itemName: item.app.name,
            action: .adopt(item)
        )
    }

    func checkAppManagementPermission() async {
        let operationID = OperationID.appManagementPermissionCheck
        guard !isWorking(operationID) else { return }
        updateExecutionState.activeOperations.insert(operationID)
        defer { updateExecutionState.activeOperations.remove(operationID) }

        appManagementPermissionCheck = await AppManagementPermissionChecker.check(
            using: homebrewPermissionCheckApps
        )
    }

    func openAppManagementSettings() {
        guard let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AppBundles"
        ), dependencies.externalOpener.open(url) else {
            errorMessage = "Could not open App Management settings."
            return
        }
    }

    var homebrewPermissionCheckApps: [InstalledApp] {
        var appsByID = Dictionary(uniqueKeysWithValues: adoptableApps.map { ($0.app.id, $0.app) })
        for package in homebrewPackages where package.kind == .cask {
            if let app = homebrewPackageApp(for: package) {
                appsByID[app.id] = app
            }
        }
        return appsByID.values.sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    private func continueAdoption(_ item: AdoptableApp) async {
        if queueRunningAppConfirmation(for: [item.app], action: .adopt(item)) { return }
        _ = await adoptNow(item)
    }

    private func adoptNow(_ item: AdoptableApp) async -> Bool {
        await mutationCoordinator.withAccess(to: mutationTargets(for: item), otherwise: false) {
            await adoptUnlocked(item)
        }
    }

    private func adoptUnlocked(_ item: AdoptableApp) async -> Bool {
        let operationID = OperationID.homebrewAdoption(item.id)
        guard !isWorking(operationID) else { return false }
        updateExecutionState.activeOperations.insert(operationID)
        defer { updateExecutionState.activeOperations.remove(operationID) }
        beginUpdateActivity(operationID, targets: mutationTargets(for: item), phase: .adopting)
        defer { endUpdateActivity(operationID) }

        setUpdatePhase(.adopting, for: operationID)
        let succeeded = await execute(label: item.app.name, activity: operationID, metadata: [
            "Source": "Homebrew adoption",
            "Installed": item.app.installedVersion,
            "Catalog": item.caskVersion
        ]) { try await self.dependencies.homebrew.adopt(item) }
        let commandError = errorMessage
        recordOperationVerification(.unverified, for: operationID, commandError: commandError)
        setUpdatePhase(.refreshing, for: operationID)
        let key = "homebrew|Cask|\(item.caskToken)"
        do {
            guard let observed = try await dependencies.homebrew.package(token: item.caskToken,
                kind: .cask, includePrereleases: settings.includePrereleaseUpdates) else {
                let message = "Homebrew adoption could not be verified for \(item.app.name). Check Homebrew before retrying."
                settings.recordSourceAttempt(key, at: Date(), failure: message)
                errorMessage = commandError ?? message
                return false
            }
            replaceHomebrewPackage(observed)
            adoptableApps.removeAll { $0.id == item.id }
            recordOperationVerification(.registered, for: operationID, commandError: commandError)
            settings.recordSourceAttempt(key, at: Date())
            settings.recordCheck(for: exclusionKey(for: observed), at: Date())
            errorMessage = commandError.map { "Homebrew registered \(item.app.name), but reported: \($0)" }
            return succeeded
        } catch {
            let message = "Homebrew adoption could not be verified for \(item.app.name): \(error.localizedDescription)"
            settings.recordSourceAttempt(key, at: Date(), failure: message)
            errorMessage = commandError ?? message
            return false
        }
    }

    private func updateAdoptableAppNow(_ item: AdoptableApp) async -> Bool {
        await mutationCoordinator.withAccess(to: mutationTargets(for: item), otherwise: false) {
            await updateAdoptableAppUnlocked(item)
        }
    }

    private func updateAdoptableAppUnlocked(_ item: AdoptableApp) async -> Bool {
        let operationID = OperationID.homebrewAdoption(item.id)
        guard !isWorking(operationID) else { return false }
        updateExecutionState.activeOperations.insert(operationID)
        defer { updateExecutionState.activeOperations.remove(operationID) }
        beginUpdateActivity(operationID, targets: mutationTargets(for: item), phase: .backingUp)
        defer { endUpdateActivity(operationID) }

        let record: UpdateRecord
        do {
            record = try await dependencies.history.prepareAppBackup(
                app: item.app, toVersion: item.caskVersion, kind: .homebrew
            )
        } catch {
            errorMessage = "Could not create a rollback backup: \(error.localizedDescription)"
            recordUpdateFailure(item: item.app.name, action: "Prepare rollback backup", error: error)
            return false
        }
        setUpdatePhase(.updating, for: operationID)
        let succeeded = await execute(label: item.app.name, activity: operationID, metadata: [
            "Source": "Homebrew adoption",
            "From": item.app.installedVersion,
            "To": item.caskVersion
        ]) { try await self.dependencies.homebrew.installOrReplace(item) }
        let package = HomebrewPackage(token: item.caskToken, displayName: item.app.name,
            description: nil, homepage: nil, license: nil,
            installedVersion: item.app.installedVersion, currentVersion: item.caskVersion,
            kind: .cask, isOutdated: true, isDependency: false, dependencies: [])
        let verified = await verifyCaskMutation(package, original: item.app, record: record,
            commandSucceeded: succeeded, commandError: errorMessage, operationID: operationID)
        if verified { adoptableApps.removeAll { $0.id == item.id } }
        return verified
    }

    func isRunning(_ app: InstalledApp) -> Bool {
        updateExecutionState.runningApplications.contains(app)
    }

    func isRunningForDisplay(_ app: InstalledApp) -> Bool {
        updateExecutionState.runningApplications.containsForDisplay(app)
    }

    func openUpdateManager(for app: InstalledApp) {
        let fileManager = FileManager.default
        let target: URL?
        switch app.updateManagement {
        case .testFlight:
            let installed = URL(fileURLWithPath: "/Applications/TestFlight.app")
            target = fileManager.fileExists(atPath: installed.path)
                ? installed
                : URL(string: "macappstore://apps.apple.com/app/testflight/id899247664")
        case .setapp:
            let installed = URL(fileURLWithPath: "/Applications/Setapp.app")
            target = fileManager.fileExists(atPath: installed.path)
                ? installed
                : URL(string: "https://setapp.com/apps")
        case .microsoftAutoUpdate:
            let installed = URL(fileURLWithPath: "/Library/Application Support/Microsoft/MAU2.0/Microsoft AutoUpdate.app")
            target = fileManager.fileExists(atPath: installed.path) ? installed : app.url
        case .steam:
            target = URL(string: "steam://open/downloads")
        case .adobeCreativeCloud:
            let candidates = [
                URL(fileURLWithPath: "/Applications/Utilities/Adobe Creative Cloud/ACC/Creative Cloud.app"),
                URL(fileURLWithPath: "/Applications/Adobe Creative Cloud.app")
            ]
            target = candidates.first { fileManager.fileExists(atPath: $0.path) } ?? app.url
        case .jetBrainsToolbox:
            let candidates = [
                URL(fileURLWithPath: "/Applications/JetBrains Toolbox.app"),
                fileManager.homeDirectoryForCurrentUser
                    .appendingPathComponent("Applications/JetBrains Toolbox.app")
            ]
            target = candidates.first { fileManager.fileExists(atPath: $0.path) } ?? app.url
        case .spotify, .discord:
            target = app.url
        case .epicGames:
            let installed = URL(fileURLWithPath: "/Applications/Epic Games Launcher.app")
            target = fileManager.fileExists(atPath: installed.path) ? installed : app.url
        case .tailscale:
            target = app.url
        case .thincast:
            target = VendorUpdateProduct.thincast.downloadPage
        case .claudeCode:
            target = URL(string: "https://code.claude.com/docs/en/setup")
        case .macOS:
            target = URL(string: "x-apple.systempreferences:com.apple.Software-Update-Settings.extension")
        case .appStore:
            target = URL(string: "macappstore://showUpdatesPage")
        case .direct:
            target = app.url
        }
        guard let target, dependencies.externalOpener.open(target) else {
            errorMessage = "Could not open \(app.updateManagement.rawValue)."
            return
        }
    }

    func confirmRunningAppUpdate(_ confirmation: RunningAppConfirmation) async {
        await mutationCoordinator.withAccess(to: mutationTargets(for: confirmation), otherwise: ()) {
            await confirmRunningAppUpdateUnlocked(confirmation)
        }
    }

    private func confirmRunningAppUpdateUnlocked(_ confirmation: RunningAppConfirmation) async {
        pendingRunningAppConfirmation = nil
        let progressID = confirmation.operationID
        beginUpdateActivity(progressID, targets: mutationTargets(for: confirmation), phase: .quitting)
        defer { endUpdateActivity(progressID) }
        do {
            try await quitRunningApplications(for: confirmation.apps)
        } catch {
            errorMessage = error.localizedDescription
            return
        }

        endUpdateActivity(progressID)
        let succeeded: Bool
        switch confirmation.action {
        case let .update(update): succeeded = await performApplicationUpdate(update)
        case let .package(package): succeeded = await updatePackageNow(package)
        case let .adopt(item): succeeded = await adoptNow(item)
        case let .restore(record): succeeded = await revertNow(record)
        }
        if succeeded {
            reopenApplications(confirmation.apps)
        } else {
            // Most failures leave the original bundle in place; don't leave an
            // app the user was running closed because its update did not complete.
            await reopenIntactApplications(confirmation.apps)
        }
    }

    func confirmHomebrewAuthorization(_ confirmation: HomebrewAuthorizationConfirmation) async {
        pendingHomebrewAuthorizationConfirmation = nil
        switch confirmation.action {
        case let .update(update): await continueApplicationUpdate(update)
        case let .package(package): await continuePackageUpdate(package)
        case let .adopt(item): await continueAdoption(item)
        }
    }

    func updateDeveloperPackage(_ package: DeveloperPackage) async {
        defer { refreshCVEsAutomatically() }
        guard package.canUpdateAutomatically else {
            if let url = package.manager.homepage { _ = dependencies.externalOpener.open(url) }
            else { errorMessage = "\(package.name) must be updated with \(package.manager.rawValue)." }
            return
        }
        await installDeveloperPackage(package, version: package.latestVersion)
    }

    func installDeveloperPackage(_ package: DeveloperPackage, version: String) async {
        _ = await mutationCoordinator.withAccess(to: mutationTargets(for: .developer(package)), otherwise: false) {
            await installDeveloperPackageUnlocked(package, version: version)
        }
    }

    private func installDeveloperPackageUnlocked(_ package: DeveloperPackage, version: String) async -> Bool {
        guard package.canUpdateAutomatically else {
            if let url = package.manager.homepage { _ = dependencies.externalOpener.open(url) }
            else { errorMessage = "\(package.name) must be updated with \(package.manager.rawValue)." }
            return false
        }
        let selectedVersion = version.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !selectedVersion.isEmpty else {
            errorMessage = "Enter a version to install."
            return false
        }
        let operationID = OperationID.developerPackage(package.id)
        guard !isWorking(operationID) else { return false }
        updateExecutionState.activeOperations.insert(operationID)
        defer { updateExecutionState.activeOperations.remove(operationID) }
        beginUpdateActivity(operationID, targets: mutationTargets(for: .developer(package)), phase: .installing)
        defer { endUpdateActivity(operationID) }

        setUpdatePhase(.installing, for: operationID)
        let succeeded = await execute(label: package.name, activity: operationID, metadata: [
            "Source": package.manager.rawValue,
            "From": package.currentVersion,
            "To": selectedVersion
        ]) {
            try await self.dependencies.developerPackages.install(package, version: selectedVersion)
        }
        let commandError = errorMessage
        recordOperationVerification(.unverified, for: operationID, commandError: commandError)
        setUpdatePhase(.refreshing, for: operationID)
        let report = await dependencies.developerPackages.scan(enabledManagers: [package.manager],
            includePrereleases: settings.includePrereleaseUpdates)
        scanState.revision &+= 1
        scanState.sourceRevisions["developer|\(package.manager.rawValue)"] = scanState.revision
        settings.recordSourceAttempt("developer|\(package.manager.rawValue)", at: Date(),
            failure: report.failedManagers.isEmpty && report.failedExecutablePaths.isEmpty ? nil : "Some packages could not be verified.")
        applyDeveloperResults(report, for: [package.manager])
        guard let observed = report.observedPackage(afterUpdating: package, to: selectedVersion) else {
            errorMessage = commandError ?? "The command finished, but \(package.name)'s installed version could not be verified. Refresh its manager before retrying."
            return false
        }
        if observed.id != package.id {
            if selectedDeveloperPackageID == package.id { selectedDeveloperPackageID = observed.id }
            if updateInspectorSelection == .developer(package.id) { updateInspectorSelection = .developer(observed.id) }
        }
        recordOperationVerification(observed.currentVersion != package.currentVersion ? .verified : .unchanged,
                                    for: operationID, commandError: commandError,
                                    verification: OperationVerificationDetail(requested: selectedVersion, observed: observed.currentVersion,
                                        targetReached: VersionComparator.compare(observed.currentVersion, selectedVersion) == .orderedSame))
        if observed.currentVersion != package.currentVersion {
            let record = UpdateRecord(id: UUID(), date: Date(), name: package.name,
                fromVersion: package.currentVersion, toVersion: observed.currentVersion,
                kind: .developer, originalAppPath: nil, backupPath: nil,
                recoveryNote: "Package-manager updates do not have a universal rollback mechanism. Reinstall the previous version with \(package.manager.rawValue) if needed.")
            let historyWarning = await saveUpdateHistory(record)
            errorMessage = commandError ?? historyWarning
        }
        if !succeeded {
            if observed.currentVersion != package.currentVersion, let commandError {
                errorMessage = "Installed \(observed.currentVersion) for \(package.name), but the command reported: \(commandError)"
            } else { errorMessage = commandError }
        }
        else if observed.currentVersion == package.currentVersion {
            errorMessage = "The command finished, but \(package.name) is still installed at \(observed.currentVersion)."
        } else if VersionComparator.compare(observed.currentVersion, selectedVersion) != .orderedSame {
            errorMessage = "Installed \(observed.currentVersion) for \(package.name); the requested version was \(selectedVersion)."
        }
        settings.recordCheck(for: exclusionKey(for: observed), at: Date())
        return succeeded && errorMessage == nil
    }

    func uninstallDeveloperPackage(_ package: DeveloperPackage, rescan: Bool = true) async {
        await mutationCoordinator.withAccess(to: mutationTargets(for: .developer(package)), otherwise: ()) {
            await uninstallDeveloperPackageUnlocked(package, rescan: rescan)
        }
    }

    private func uninstallDeveloperPackageUnlocked(_ package: DeveloperPackage, rescan: Bool) async {
        let operationID = OperationID.developerPackage(package.id)
        guard !isWorking(operationID) else { return }
        updateExecutionState.activeOperations.insert(operationID)
        defer { updateExecutionState.activeOperations.remove(operationID) }

        let succeeded = await execute(label: package.name, activity: operationID, metadata: [
            "Source": package.manager.rawValue,
            "Version": package.currentVersion,
            "Action": "Uninstall"
        ]) {
            try await self.dependencies.developerPackages.uninstall(package)
        }
        if succeeded {
            await recordUninstall(name: package.name, version: package.currentVersion, kind: .developer,
                                  note: "Uninstalled with \(package.manager.rawValue).")
            developerPackages.removeAll { $0.id == package.id }
            if selectedDeveloperPackageID == package.id {
                clearSelectionAfterUninstall { $0.selectedDeveloperPackageID = nil }
            }
            if rescan { await scan() }
        }
    }

    /// Adds an uninstall to History. A failure to save it is logged but does
    /// not undo or fail the uninstall.
    private func recordUninstall(name: String, version: String, build: String? = nil, kind: UpdateRecordKind,
                                 note: String, trashed: [TrashedItem] = []) async {
        let record = UpdateRecord(id: UUID(), date: Date(), name: name, fromVersion: version, toVersion: "",
            kind: kind, originalAppPath: nil, backupPath: nil, recoveryNote: note,
            fromBuildVersion: build, action: .uninstall, trashedItems: trashed.isEmpty ? nil : trashed)
        do { try await dependencies.history.add(record) }
        catch {
            DiagnosticsStore.shared.record(.warning, category: .update, "Uninstall could not be added to History", metadata: [
                "Item": name, "Error": error.localizedDescription
            ])
        }
        updateHistory = await dependencies.history.records()
    }

    /// Moves an uninstalled item, and any data removed with it, back from the
    /// Trash. Items whose original location is taken again are left alone.
    func putBack(_ record: UpdateRecord) async {
        guard record.canPutBack, let items = record.trashedItems else { return }
        let operationID = OperationID.historyRestore(record.id)
        guard !isWorking(operationID) else { return }
        updateExecutionState.activeOperations.insert(operationID)
        defer { updateExecutionState.activeOperations.remove(operationID) }
        let succeeded = await execute(label: "Put back \(record.name)", activity: operationID, metadata: [
            "Source": "History", "Items": "\(items.count)"
        ]) {
            let fileManager = FileManager.default
            for item in items where fileManager.fileExists(atPath: item.trashPath)
                && !fileManager.fileExists(atPath: item.originalPath) {
                let original = URL(fileURLWithPath: item.originalPath)
                try fileManager.createDirectory(at: original.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fileManager.moveItem(at: URL(fileURLWithPath: item.trashPath), to: original)
            }
        }
        updateHistory = await dependencies.history.records()
        if succeeded, record.kind == .app { await scan() }
    }

    /// Clears a selection without letting the list jump to the next item.
    private func clearSelectionAfterUninstall(_ clear: (UpkeepStore) -> Void) {
        clear(self)
        selectionClearedByUninstall = true
    }

    private var needsModelSelection: Bool {
        guard let selectedLocalModelID else { return !selectionClearedByUninstall }
        return library.localModel(forID: selectedLocalModelID) == nil
    }

    private var needsDeveloperPackageSelection: Bool {
        guard let selectedDeveloperPackageID else { return !selectionClearedByUninstall }
        return library.developerPackage(forID: selectedDeveloperPackageID) == nil
    }

    /// A list picks its first item when nothing valid is selected, except right after an uninstall.
    func needsReselection(_ selection: String?, in ids: [String]) -> Bool {
        guard let selection else { return !selectionClearedByUninstall }
        return !ids.contains(selection)
    }

    /// Only bundles macOS protects with System Integrity Protection, such as Safari, cannot be removed.
    func canUninstall(_ app: InstalledApp) -> Bool {
        !AppUninstaller.isSystemProtected(app.url)
    }

    /// The Homebrew cask that owns this app, when both sides map to each other.
    func uninstallingCask(for app: InstalledApp) -> HomebrewPackage? {
        guard let package = homebrewPackage(for: app), package.kind == .cask,
              homebrewPackageApp(for: package)?.id == app.id
        else { return nil }
        return package
    }

    /// Settings and caches the app keeps in ~/Library that an uninstall can
    /// also move to the Trash.
    func appData(for app: InstalledApp) -> [AppDataLocator.Item] {
        app.isUpkeep ? [] : AppDataLocator.items(for: app, otherApps: apps, library: dependencies.appDataLibrary)
    }

    func uninstallApp(_ app: InstalledApp, removingData: Bool = false) async {
        var targets = mutationTargets(for: app)
        if let cask = uninstallingCask(for: app) {
            targets.formUnion([.homebrew(cask.id), .packageEnvironment("homebrew")])
        }
        await mutationCoordinator.withAccess(to: targets, otherwise: ()) {
            await uninstallAppUnlocked(app, removingData: removingData)
        }
    }

    private func uninstallAppUnlocked(_ app: InstalledApp, removingData: Bool) async {
        guard canUninstall(app) else {
            errorMessage = "\(app.name) cannot be uninstalled by Upkeep."
            return
        }
        let operationID = OperationID.applicationUninstall(app.id)
        guard !isWorking(operationID) else { return }
        updateExecutionState.activeOperations.insert(operationID)
        defer { updateExecutionState.activeOperations.remove(operationID) }

        let cask = uninstallingCask(for: app)
        // Found before the app goes, while it can still be told apart from others.
        let data = removingData ? appData(for: app) : []
        var trashedApp: URL?
        let succeeded = await execute(label: app.name, activity: operationID, metadata: [
            "Source": cask.map { "Homebrew cask \($0.token)" } ?? "Trash",
            "App data": removingData ? "\(data.count) items" : "Kept",
            "Version": app.installedVersion,
            "Path": app.url.path,
            "Action": "Uninstall"
        ]) {
            if !app.isUpkeep, self.dependencies.applicationLifecycle.runningApplications().contains(app) {
                try await self.dependencies.applicationLifecycle.quit([app])
            }
            if let cask {
                try await self.dependencies.homebrew.uninstall(cask)
            } else {
                trashedApp = try await self.dependencies.appUninstaller.moveToTrash(app.url)
            }
        }
        guard succeeded else { return }
        var trashed = trashedApp.map { [TrashedItem(originalPath: app.url.path, trashPath: $0.path)] } ?? []
        if app.isUpkeep {
            // Upkeep is now in the Trash; quit so it is not left running from there.
            NSApplication.shared.terminate(nil)
            return
        }
        if !data.isEmpty {
            let result = await dependencies.appUninstaller.moveDataToTrash(data.map(\.url))
            trashed += result.moved
            let remaining = data.filter { result.failed.contains($0.url) }
            if !remaining.isEmpty {
                scanState.operationAlert = .appUninstalled(name: app.name, remaining: remaining)
            }
        }
        await recordUninstall(name: app.name, version: app.installedVersion, build: app.buildVersion, kind: .app,
            note: cask.map { "Uninstalled with Homebrew (brew uninstall --cask \($0.token))." }
                ?? (trashedApp == nil ? "Moved to the Trash by Finder. Use Put Back in the Trash to restore it." : "Moved to the Trash."),
            trashed: trashed)
        if let cask { homebrewPackages.removeAll { $0.id == cask.id } }
        apps.removeAll { $0.id == app.id }
        updates.removeAll { $0.app.id == app.id }
        adoptableApps.removeAll { $0.app.id == app.id }
        if selectedApp?.id == app.id { clearSelectionAfterUninstall { $0.selectedApp = nil } }
    }

    /// Pins or unpins a Homebrew formula. A pinned formula stays at its
    /// installed version, so Upkeep shows it as current until it is unpinned.
    func setPinned(_ package: HomebrewPackage, _ pinned: Bool) async {
        guard package.kind == .formula, package.isPinned != pinned else { return }
        await mutationCoordinator.withAccess(to: mutationTargets(for: .homebrew(package)), otherwise: ()) {
            let operationID = OperationID.homebrewPackage(package.id)
            guard !isWorking(operationID) else { return }
            updateExecutionState.activeOperations.insert(operationID)
            defer { updateExecutionState.activeOperations.remove(operationID) }
            let succeeded = await execute(label: package.displayName, activity: operationID, metadata: [
                "Source": "Homebrew formula \(package.token)",
                "Action": pinned ? "Pin" : "Unpin"
            ]) { try await self.dependencies.homebrew.setPinned(package, pinned) }
            guard succeeded, let index = homebrewPackages.firstIndex(where: { $0.id == package.id }) else { return }
            if pinned {
                homebrewPackages[index] = HomebrewPackage(pinning: homebrewPackages[index])
            } else if let refreshed = try? await dependencies.homebrew.package(
                token: package.brewName, kind: .formula, includePrereleases: settings.scanSettings.includePrereleaseUpdates
            ), let current = homebrewPackages.firstIndex(where: { $0.id == package.id }) {
                homebrewPackages[current] = refreshed
            } else if let current = homebrewPackages.firstIndex(where: { $0.id == package.id }) {
                homebrewPackages[current].isPinned = false
            }
        }
    }

    func releaseNotes(for package: HomebrewPackage) async -> PackageReleaseNotes? {
        guard let request = PackageReleaseNotesRequest.make(for: package) else { return nil }
        return await dependencies.packageReleaseNotes.releaseNotes(for: request)
    }

    func releaseNotes(for package: DeveloperPackage) async -> PackageReleaseNotes? {
        guard let request = PackageReleaseNotesRequest.make(for: package) else { return nil }
        return await dependencies.packageReleaseNotes.releaseNotes(for: request)
    }

    /// "Update Recommended" from a notification. Updates that would quit a
    /// running app or ask for a password open the review instead, so nothing
    /// interrupts the user without them seeing it first.
    func updateRecommendedFromNotification() async {
        refreshRunningApplications()
        let items = recommendedBatchUpdateItems
        let needsReview = items.contains { item in
            item.mayRequireAdministratorPassword || (batchApp(for: item).map(isRunning) ?? false)
        }
        guard !items.isEmpty, !needsReview, updateExecutionState.activeOperations.isEmpty else {
            showBatchReview()
            return
        }
        let summary = await performBatchUpdates(items)
        await postInstallSummary(summary)
    }

    func postInstallSummary(_ summary: BatchUpdateSummary) async {
        guard settings.notificationsEnabled, summary.updatedCount > 0 || summary.failedCount > 0 else { return }
        let content = UNMutableNotificationContent()
        content.title = "Upkeep installed updates"
        var parts = ["\(summary.updatedCount) update\(summary.updatedCount == 1 ? " was" : "s were") installed."]
        if summary.failedCount > 0 {
            parts.append("\(summary.failedCount) couldn’t be installed; open Upkeep to see why.")
        }
        content.body = parts.joined(separator: " ")
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "upkeep-installed-updates", content: content, trigger: nil))
    }

    /// Apps, packages and runtimes installed more than once, without the
    /// groups marked "Not a Duplicate".
    var duplicateGroups: [DuplicateGroup] {
        DuplicateFinder.groups(apps: apps, developerPackages: developerPackages, homebrewPackages: homebrewPackages)
            .filter { !settings.ignoredDuplicateGroups.contains($0.id) }
    }

    /// Copies Terminal or Finder uses now, from the shell's PATH and the
    /// default app for each bundle identifier.
    func activeDuplicateMemberIDs(_ groups: [DuplicateGroup]) async -> Set<String> {
        guard !groups.isEmpty, !Task.isCancelled else { return [] }
        let needsPath = groups.contains { $0.kind != .appCopies }
        let path = needsPath ? await LoginShellPath.shared.directories() : []
        guard !Task.isCancelled else { return [] }
        return await Task.detached(priority: .utility) {
            ActiveInstallations.activeIDs(in: groups, path: path)
        }.value
    }

    /// A Homebrew formula that can replace a JavaScript tool installed with
    /// npm, pnpm or Yarn more than once, so one copy works whichever Node.js
    /// version is active.
    func homebrewReplacement(for group: DuplicateGroup) async -> String? {
        guard group.kind == .packageCopies, settings.checkHomebrew,
              case let .developer(first)? = group.members.first,
              [.npm, .pnpm, .yarn].contains(first.manager) else { return nil }
        let name = first.name.lowercased()
        guard HomebrewClient.isFormulaName(name),
              !homebrewPackages.contains(where: { $0.kind == .formula && $0.token == name }) else { return nil }
        if let known = homebrewFormulaAvailability[name] { return known ? name : nil }
        let exists = await dependencies.homebrew.formulaExists(name)
        guard !Task.isCancelled else { return nil }
        homebrewFormulaAvailability[name] = exists
        return exists ? name : nil
    }

    /// Installs the Homebrew formula, then removes the copies it replaces. If
    /// the install fails, nothing is removed.
    func replaceWithHomebrew(_ group: DuplicateGroup, formula: String) async {
        let operationID = OperationID.duplicateReplacement(group.id)
        guard !isWorking(operationID) else { return }
        updateExecutionState.activeOperations.insert(operationID)
        let installed = await mutationCoordinator.withAccess(to: [.packageEnvironment("homebrew")], otherwise: false) {
            await execute(label: formula, activity: operationID, metadata: [
                "Source": "Homebrew formula \(formula)", "Action": "Install to replace duplicates"
            ]) { try await self.dependencies.homebrew.installFormula(formula) }
        }
        updateExecutionState.activeOperations.remove(operationID)
        guard installed else { return }
        for member in group.members where canRemove(member) {
            await remove(member, rescan: false)
        }
        await scan()
    }

    func isReplacingWithHomebrew(_ group: DuplicateGroup) -> Bool {
        isWorking(.duplicateReplacement(group.id))
    }

    func canRemove(_ member: DuplicateMember) -> Bool {
        switch member {
        case let .app(app): canUninstall(app)
        case let .developer(package): DeveloperPackageUninstallAdapters.supports(package)
        case .homebrew: true
        }
    }

    func isWorking(on member: DuplicateMember) -> Bool {
        switch member {
        case let .app(app): isWorking(.applicationUninstall(app.id))
        case let .developer(package): isWorking(.developerPackage(package.id))
        case let .homebrew(package): isWorking(.homebrewPackage(package.id))
        }
    }

    /// Removes one copy with the same flow as its Uninstall button, so apps
    /// go to the Trash and every removal is recorded in History.
    func remove(_ member: DuplicateMember, rescan: Bool = true) async {
        switch member {
        case let .app(app): await uninstallApp(app)
        case let .developer(package): await uninstallDeveloperPackage(package, rescan: rescan)
        case let .homebrew(package): await uninstallHomebrewPackage(package)
        }
    }

    /// Keeps one copy and removes the others that can be removed. Developer
    /// packages are checked again once, after the last removal.
    func keepOnly(_ kept: DuplicateMember, in group: DuplicateGroup) async {
        let others = group.members.filter { $0.id != kept.id && canRemove($0) }
        for member in others {
            await remove(member, rescan: false)
        }
        if others.contains(where: { if case .developer = $0 { return true } else { return false } }) {
            await scan()
        }
    }

    /// Installed packages that list this one as a dependency.
    func homebrewDependents(of package: HomebrewPackage) -> [HomebrewPackage] {
        guard package.kind == .formula, let root = homebrewPackages.firstIndex(where: { $0.id == package.id }) else { return [] }
        let index = HomebrewFormulaIndex(homebrewPackages)
        return homebrewPackages.filter { candidate in
            candidate.id != package.id && candidate.dependencies.contains { index.resolve($0) == root }
        }
    }

    func uninstallHomebrewPackage(_ package: HomebrewPackage) async {
        await mutationCoordinator.withAccess(to: mutationTargets(for: .homebrew(package)), otherwise: ()) {
            await uninstallHomebrewPackageUnlocked(package)
        }
    }

    private func uninstallHomebrewPackageUnlocked(_ package: HomebrewPackage) async {
        let operationID = OperationID.homebrewPackage(package.id)
        guard !isWorking(operationID) else { return }
        updateExecutionState.activeOperations.insert(operationID)
        defer { updateExecutionState.activeOperations.remove(operationID) }

        let app = package.kind == .cask ? homebrewPackageApp(for: package) : nil
        let succeeded = await execute(label: package.displayName, activity: operationID, metadata: [
            "Source": "Homebrew \(package.kind.rawValue.lowercased()) \(package.token)",
            "Version": package.installedVersion,
            "Action": "Uninstall"
        ]) {
            if let app, self.dependencies.applicationLifecycle.runningApplications().contains(app) {
                try await self.dependencies.applicationLifecycle.quit([app])
            }
            try await self.dependencies.homebrew.uninstall(package)
        }
        guard succeeded else { return }
        await recordUninstall(name: package.displayName, version: package.installedVersion, kind: .homebrew,
            note: "Uninstalled with Homebrew (brew uninstall\(package.kind == .cask ? " --cask" : "") \(package.token)).")
        homebrewPackages.removeAll { $0.id == package.id }
        if selectedPackageID == package.id { clearSelectionAfterUninstall { $0.selectedPackageID = nil } }
        if let app {
            apps.removeAll { $0.id == app.id }
            updates.removeAll { $0.app.id == app.id }
            adoptableApps.removeAll { $0.app.id == app.id }
            if selectedApp?.id == app.id { clearSelectionAfterUninstall { $0.selectedApp = nil } }
        }
    }

    func uninstallLocalModel(_ model: LocalLLMModel) async {
        await mutationCoordinator.withAccess(to: mutationTargets(for: .model(model)), otherwise: ()) {
            await uninstallLocalModelUnlocked(model)
        }
    }

    private func uninstallLocalModelUnlocked(_ model: LocalLLMModel) async {
        let operationID = OperationID.localModel(model.id)
        guard !isWorking(operationID) else { return }
        updateExecutionState.activeOperations.insert(operationID)
        defer { updateExecutionState.activeOperations.remove(operationID) }

        let succeeded = await execute(label: model.name, activity: operationID, metadata: [
            "Source": model.runtime.rawValue,
            "Revision": model.installedRevision,
            "Action": "Uninstall"
        ]) { try await self.dependencies.localModels.uninstall(model) }
        guard succeeded else { return }
        await recordUninstall(name: model.name, version: model.installedRevision, kind: .model,
                              note: "Uninstalled from \(model.runtime.rawValue).")
        localModels.removeAll { $0.id == model.id }
        if selectedLocalModelID == model.id { clearSelectionAfterUninstall { $0.selectedLocalModelID = nil } }
    }

    @discardableResult
    func scanLocalModels(runtime: LocalModelRuntime? = nil) async -> LocalModelClient.Report? {
        let targets = Set((runtime.map { [$0] } ?? LocalModelRuntime.allCases).map(MutationTarget.modelRuntime))
        return await mutationCoordinator.withAccess(to: targets, otherwise: nil) {
            await scanLocalModelsUnlocked(runtime: runtime)
        }
    }

    private func scanLocalModelsUnlocked(runtime: LocalModelRuntime?) async -> LocalModelClient.Report? {
        let identifier = runtime.map(OperationID.localModelRuntimeScan) ?? .localModelScan
        guard !isWorking(identifier) else { return nil }
        updateExecutionState.activeOperations.insert(identifier)
        defer { updateExecutionState.activeOperations.remove(identifier) }
        scanState.revision &+= 1
        let revision = scanState.revision
        let checkedRuntimes = runtime.map { [$0] } ?? LocalModelRuntime.allCases
        for checked in checkedRuntimes { scanState.sourceRevisions["model.runtime|\(checked.rawValue)"] = revision }
        for model in localModels where checkedRuntimes.contains(model.runtime) { scanState.sourceRevisions["model|\(model.id)"] = revision }
        let report: LocalModelClient.Report
        if let runtime { report = await dependencies.localModels.scan(runtime: runtime) }
        else { report = await dependencies.localModels.scan() }
        guard scanState.latestFullRevision <= revision else { return nil }
        for model in report.models { scanState.sourceRevisions["model|\(model.id)"] = revision }
        var modelAttempts: [String: String] = [:]
        for model in report.models + localModels.filter({
            (runtime == nil || $0.runtime == runtime)
                && (report.failedModelIDs.contains($0.id) || report.failedRuntimes.contains($0.runtime))
        }) {
            modelAttempts["model|\(model.id)"] = report.failedModelIDs.contains(model.id) || report.failedRuntimes.contains(model.runtime)
                ? "The model source could not be verified." : ""
        }
        for checked in runtime.map({ [$0] }) ?? LocalModelRuntime.allCases {
            modelAttempts["model.runtime|\(checked.rawValue)"] = report.failedRuntimes.contains(checked)
                ? "This runtime could not be checked." : ""
        }
        settings.recordSourceAttempts(modelAttempts, at: Date())
        var merged = Dictionary(report.models.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for previous in localModels where (runtime != nil && previous.runtime != runtime)
            || report.failedModelIDs.contains(previous.id) || report.failedRuntimes.contains(previous.runtime) {
            merged[previous.id] = previous
        }
        localModels = merged.values.sorted(by: ScanResultReconciliation.modelOrder)
        scanWarnings = reconcileSourceWarnings(
            existing: scanWarnings, fresh: report.scanWarnings, source: .localModels,
            checkedName: runtime?.rawValue
        )
        if needsModelSelection {
            selectedLocalModelID = localModels.first?.id
        }
        return report
    }

    func updateLocalModel(_ model: LocalLLMModel) async {
        if model.requiresHuggingFaceCLI {
            if !dependencies.externalOpener.open(LocalModelClient.huggingFaceCLIInstallURL) {
                errorMessage = "Could not open the Hugging Face CLI installation guide."
            }
            return
        }
        _ = await mutationCoordinator.withAccess(to: mutationTargets(for: .model(model)), otherwise: false) {
            await updateLocalModelUnlocked(model)
        }
    }

    private func updateLocalModelUnlocked(_ model: LocalLLMModel) async -> Bool {
        let operationID = OperationID.localModel(model.id)
        guard !isWorking(operationID) else { return false }
        updateExecutionState.activeOperations.insert(operationID)
        defer { updateExecutionState.activeOperations.remove(operationID) }
        beginUpdateActivity(operationID, targets: mutationTargets(for: .model(model)), phase: .updating)
        defer { endUpdateActivity(operationID) }

        setUpdatePhase(.updating, for: operationID)
        let succeeded = await execute(label: model.name, activity: operationID, metadata: [
            "Source": model.runtime.rawValue,
            "From": model.installedRevision,
            "To": model.latestRevision
        ]) { try await self.dependencies.localModels.update(model) }
        let commandError = errorMessage
        recordOperationVerification(.unverified, for: operationID, commandError: commandError)
        setUpdatePhase(.refreshing, for: operationID)
        guard let report = await scanLocalModels(runtime: model.runtime),
              !report.failedRuntimes.contains(model.runtime), !report.failedModelIDs.contains(model.id),
              let observed = report.models.first(where: { $0.id == model.id }) else {
            errorMessage = commandError ?? "The command finished, but the installed revision of \(model.name) could not be verified. Refresh its runtime before retrying."
            return false
        }
        recordOperationVerification(observed.installedRevision != model.installedRevision ? .verified : .unchanged,
                                    for: operationID, commandError: commandError,
                                    verification: OperationVerificationDetail(requested: model.latestRevision, observed: observed.installedRevision,
                                        targetReached: observed.installedRevision == model.latestRevision))
        guard observed.installedRevision != model.installedRevision else {
            errorMessage = commandError ?? "The command finished, but \(model.name) is still installed at \(observed.installedRevision)."
            return false
        }
        let record = UpdateRecord(
            id: UUID(), date: Date(), name: model.name,
            fromVersion: model.installedRevision, toVersion: observed.installedRevision,
            kind: .model, originalAppPath: nil, backupPath: nil,
            recoveryNote: "Model files are managed by \(model.runtime.rawValue). Download the earlier model revision again if rollback is required."
        )
        let historyWarning = await saveUpdateHistory(record)
        errorMessage = commandError ?? historyWarning
        if errorMessage == nil && observed.isOutdated {
            errorMessage = "Installed \(observed.installedRevision), but \(observed.latestRevision) is still available for \(model.name)."
        }
        return succeeded && errorMessage == nil && !observed.isOutdated
    }

    /// Updates the Automatic updates setting allows without asking. Running
    /// apps would be interrupted and Homebrew casks may ask for a password in
    /// Terminal, so those wait for the user.
    var automaticUpdateItems: [BatchUpdateItem] {
        let scope = settings.automaticUpdates
        guard scope != .off else { return [] }
        refreshRunningApplications()
        return recommendedBatchUpdateItems.filter { item in
            if let app = batchApp(for: item), isRunning(app) { return false }
            switch item {
            case let .homebrew(package):
                return package.kind == .formula
            case let .application(update):
                return scope == .recommended && update.homebrewToken == nil && !update.app.isUpkeep
            case .developer, .model:
                return false
            }
        }
    }

    /// Runs after a scheduled check when Automatic updates is on.
    @discardableResult
    func installAutomaticUpdates() async -> BatchUpdateSummary? {
        automaticUpdateRetryTask?.cancel()
        automaticUpdateRetryTask = nil
        let items = automaticUpdateItems
        guard !items.isEmpty, updateExecutionState.activeOperations.isEmpty else { return nil }
        if let reason = await dependencies.unattendedConditions.reasonToWait() {
            DiagnosticsStore.shared.record(.info, category: .scan, "Automatic updates are waiting", metadata: [
                "Reason": reason, "Items": "\(items.count)", "Next try": "30 minutes"
            ])
            automaticUpdateRetryTask = Task { [weak self] in
                try? await Task.sleep(for: Self.automaticUpdateRetryDelay)
                guard !Task.isCancelled else { return }
                await self?.installAutomaticUpdates()
            }
            return nil
        }
        DiagnosticsStore.shared.record(.info, category: .scan, "Installing automatic updates", metadata: [
            "Setting": settings.automaticUpdates.title,
            "Items": items.map(\.name).joined(separator: ", ")
        ])
        let summary = await performBatchUpdates(items)
        await postInstallSummary(summary)
        return summary
    }

    func performBatchUpdates(_ items: [BatchUpdateItem]) async -> BatchUpdateSummary {
        // Resolve paths once so progress tracks exactly the targets we locked.
        let targets = items.map { mutationTargets(for: $0) }
        let allTargets = targets.reduce(into: Set<MutationTarget>()) { $0.formUnion($1) }
        return await mutationCoordinator.withAccess(to: allTargets, otherwise: BatchUpdateSummary(results: items.map {
            BatchUpdateResult(item: $0, outcome: .failed,
                detail: "A selected item is already being changed. Wait for that operation to finish, then try again.")
        })) {
            await performBatchUpdatesUnlocked(items, targets: targets)
        }
    }

    private func performBatchUpdatesUnlocked(
        _ items: [BatchUpdateItem], targets: [Set<MutationTarget>]
    ) async -> BatchUpdateSummary {
        let batchID = OperationID.unifiedBatch
        guard !items.isEmpty, !isWorking(batchID) else { return BatchUpdateSummary(results: []) }
        updateExecutionState.activeOperations.insert(batchID)
        updateExecutionState.isBatchStopRequested = false
        defer {
            updateExecutionState.activeOperations.remove(batchID)
            updateExecutionState.isBatchStopRequested = false
            batchUpdateProgress = nil
            for item in items { endUpdateActivity(item.updateOperationID) }
        }

        for (item, itemTargets) in zip(items, targets) {
            beginUpdateActivity(item.updateOperationID, targets: itemTargets, phase: .queued)
        }
        refreshRunningApplications()
        // Keep the original app identities even if a cask refresh changes its match.
        var quitting: [Int: InstalledApp.ID] = [:]
        let runningApps = runningAppsForBatch(items, matching: isRunning) { index, appID in
            quitting[index] = appID
            setUpdatePhase(.quitting, for: items[index].updateOperationID)
        }
        if !runningApps.isEmpty { try? await quitRunningApplications(for: runningApps) }
        let closedApps = runningApps.filter { !isRunning($0) }
        for index in quitting.keys { setUpdatePhase(.queued, for: items[index].updateOperationID) }

        var updatedAppIDs = Set<InstalledApp.ID>()
        var results: [BatchUpdateResult] = []
        results.reserveCapacity(items.count)
        for (index, item) in items.enumerated() {
            // Stop requests take effect only between items, never mid-install.
            if updateExecutionState.isBatchStopRequested {
                for remaining in items[index...] {
                    results.append(BatchUpdateResult(item: remaining, outcome: .notStarted,
                        detail: "Not started because the batch was stopped."))
                    endUpdateActivity(remaining.updateOperationID)
                }
                break
            }
            batchUpdateProgress = BatchUpdateProgress(completed: index, total: items.count, itemName: item.name)
            let result: BatchUpdateResult
            if let app = batchApp(for: item), isRunning(app) {
                result = BatchUpdateResult(
                    item: item,
                    outcome: .failed,
                    detail: "\(app.name) could not be quit. Quit it manually and try again."
                )
                recordOperationVerification(.unverified, for: item.updateOperationID, commandError: result.detail)
            } else {
                result = await Self.$batchItemError.withValue(BatchItemError(owner: self)) {
                    await performBatchItem(item)
                }
            }
            results.append(result)
            if result.outcome == .updated {
                if let appID = quitting[index] { updatedAppIDs.insert(appID) }
                setUpdatePhase(.queued, for: item.updateOperationID)
            } else {
                endUpdateActivity(item.updateOperationID)
            }
            DiagnosticsStore.shared.record(
                result.outcome == .failed ? .error : .info,
                category: .update,
                "Batch item \(result.outcome.rawValue.lowercased())",
                metadata: [
                    "Item": item.name,
                    "From": item.currentVersion,
                    "To": item.availableVersion,
                    "Detail": result.detail
                ]
            )
        }
        batchUpdateProgress = BatchUpdateProgress(completed: items.count, total: items.count, itemName: "Finishing updates")

        // Reopen every app the batch quit. Updated apps reopen as before; apps
        // whose update failed or did not start reopen only if still intact.
        reopenApplications(closedApps.filter { updatedAppIDs.contains($0.id) })
        await reopenIntactApplications(closedApps.filter { !updatedAppIDs.contains($0.id) })
        refreshDiagnostics()
        return BatchUpdateSummary(results: results)
    }

    private func performBatchItem(_ item: BatchUpdateItem) async -> BatchUpdateResult {
        let workID = OperationID.batchItem(item.id)
        updateExecutionState.activeOperations.insert(workID)
        defer { updateExecutionState.activeOperations.remove(workID) }

        let progressID = item.updateOperationID
        setUpdatePhase(.backingUp, for: progressID)
        var historyWarning: String?
        do {
            switch item {
            case let .application(update):
                guard let token = update.homebrewToken else {
                    if update.canInstallDirectly {
                        let record = try await dependencies.history.prepareAppBackup(
                            app: update.app, toVersion: update.availableVersion, kind: .app
                        )
                        let succeeded = await execute(label: update.app.name, activity: progressID) {
                            try await self.dependencies.directAppInstaller.install(update: update) { phase in
                                await self.setUpdatePhase(phase, for: progressID)
                            }
                        }
                        guard await verifyDirectInstallation(update, record: record, commandSucceeded: succeeded,
                            commandError: errorMessage, operationID: progressID) else {
                            throw BatchUpdateError.verification(errorMessage ?? "Could not verify \(update.app.name).")
                        }
                        let installedVersion = app(forID: update.app.id)?.installedVersion ?? update.availableVersion
                        return BatchUpdateResult(item: item, outcome: .updated,
                            detail: "Updated to \(installedVersion).", warning: errorMessage)

                    }
                    let target = update.externalActionURL
                    guard let target, dependencies.externalOpener.open(target) else {
                        throw BatchUpdateError.couldNotOpen(update.source.openedPlace)
                    }
                    recordExternalUpdateAction(update, opened: true)
                    return BatchUpdateResult(
                        item: item,
                        outcome: .opened,
                        detail: update.requiresInAppInstallation
                            ? "Opened \(update.app.name). Complete the update with its built-in updater."
                            : update.source == .catalog
                            ? "Opened the Homebrew listing. Review this release with the developer."
                            : "Opened \(update.source.openedPlace). Complete the update there."
                    )
                }
                if let package = homebrewCask(token: token) {
                    historyWarning = try await upgradeBatchPackage(package, progressID: progressID)
                } else if let adoptable = adoptableApp(for: update.app), adoptable.caskToken == token {
                    guard await updateAdoptableAppUnlocked(adoptable) else {
                        throw BatchUpdateError.verification(errorMessage ?? "Could not verify \(update.app.name).")
                    }
                } else {
                    let record = try await dependencies.history.prepareAppBackup(
                        app: update.app, toVersion: update.availableVersion, kind: .homebrew
                    )
                    setUpdatePhase(.updating, for: progressID)
                    let succeeded = await execute(label: update.app.name, activity: progressID) {
                        try await self.dependencies.homebrew.upgradeCask(token: token)
                    }
                    let package = HomebrewPackage(token: token, displayName: update.app.name,
                        description: nil, homepage: nil, license: nil,
                        installedVersion: update.app.installedVersion, currentVersion: update.availableVersion,
                        kind: .cask, isOutdated: true, isDependency: false, dependencies: [])
                    guard await verifyCaskMutation(package, original: update.app, record: record,
                        commandSucceeded: succeeded, commandError: errorMessage, operationID: progressID) else {
                        throw BatchUpdateError.verification(errorMessage ?? "Could not verify \(update.app.name).")
                    }
                }


            case let .homebrew(package):
                historyWarning = try await upgradeBatchPackage(package, progressID: progressID)

            case let .developer(package):
                if !package.canUpdateAutomatically {
                    guard let url = package.manager.homepage, dependencies.externalOpener.open(url) else {
                        throw BatchUpdateError.couldNotOpen(package.manager.rawValue)
                    }
                    return BatchUpdateResult(item: item, outcome: .opened,
                        detail: "Opened \(package.manager.rawValue). Complete the update there.")
                }
                guard await installDeveloperPackageUnlocked(package, version: package.latestVersion) else {
                    throw BatchUpdateError.verification(errorMessage ?? "Could not verify \(package.name).")
                }

            case let .model(model):
                if model.requiresHuggingFaceCLI {
                    return BatchUpdateResult(item: item, outcome: .notStarted,
                        detail: "Install the Hugging Face CLI (hf) from the model’s update row, then refresh.")
                }
                guard await updateLocalModelUnlocked(model) else {
                    throw BatchUpdateError.verification(errorMessage ?? "Could not verify \(model.name).")
                }

            }
            let installedVersion: String
            if case let .model(model) = item {
                installedVersion = localModel(forID: model.id)?.installedRevision ?? item.availableVersion
            } else if case let .developer(package) = item {
                installedVersion = developerPackage(forID: package.id)?.currentVersion ?? item.availableVersion
            } else if case let .homebrew(package) = item {
                installedVersion = homebrewPackage(forID: package.id)?.installedVersion ?? item.availableVersion
            } else if case let .application(update) = item, update.homebrewToken != nil {
                installedVersion = app(forID: update.app.id)?.installedVersion ?? item.availableVersion
            } else { installedVersion = item.availableVersion }
            return BatchUpdateResult(item: item, outcome: .updated, detail: "Updated to \(installedVersion).", warning: historyWarning)
        } catch {
            return BatchUpdateResult(item: item, outcome: .failed, detail: error.localizedDescription)
        }
    }

    private func upgradeBatchPackage(_ package: HomebrewPackage, progressID: OperationID) async throws -> String? {
        setUpdatePhase(.updating, for: progressID)
        guard await updatePackageUnlocked(package) else {
            throw BatchUpdateError.verification(errorMessage ?? "Could not verify \(package.displayName).")
        }
        return nil
    }

    /// Lets the current batch item finish, then reports the rest as not started.
    func requestBatchStop() {
        guard isWorking(.unifiedBatch) else { return }
        updateExecutionState.isBatchStopRequested = true
    }

    func runningAppsForBatch(
        _ items: some Sequence<BatchUpdateItem>,
        matching isRunning: (InstalledApp) -> Bool,
        onRunning: (Int, InstalledApp.ID) -> Void = { _, _ in }
    ) -> [InstalledApp] {
        var running: [InstalledApp.ID: InstalledApp] = [:]
        for (index, item) in items.enumerated() {
            guard let app = batchApp(for: item), isRunning(app) else { continue }
            running[app.id] = app
            onRunning(index, app.id)
        }
        return running.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func batchApp(for item: BatchUpdateItem) -> InstalledApp? {
        switch item {
        case let .application(update):
            return update.homebrewToken == nil && !update.canInstallDirectly ? nil : update.app
        case let .homebrew(package): return package.kind == .cask ? matchingApp(for: package) : nil
        case .developer, .model: return nil
        }
    }

    func isExcluded(_ update: AvailableUpdate) -> Bool {
        exclusion(for: update) != nil
    }

    func isExcluded(_ package: HomebrewPackage) -> Bool {
        exclusion(for: package) != nil
    }

    /// A cask that installs an app follows that app's skip or ignore rule;
    /// otherwise hiding the app row would resurface the same update as a cask.
    private func inheritedAppExclusion(for package: HomebrewPackage) -> UpdateExclusion? {
        guard package.kind == .cask, let app = matchingApp(for: package) else { return nil }
        if let ignored = settings.ignoredExclusion(for: exclusionKey(for: app)) { return ignored }
        guard let update = update(for: app),
              update.candidates.contains(where: { $0.homebrewToken == package.token }) else { return nil }
        return exclusion(for: update)
    }

    func exclusion(for update: AvailableUpdate) -> UpdateExclusion? {
        settings.exclusion(for: exclusionKey(for: update.app)) {
            update.primaryCandidate.matchesExclusionVersion($0)
        }
    }

    func isExcluded(_ package: DeveloperPackage) -> Bool {
        settings.isExcluded(key: exclusionKey(for: package), version: package.latestVersion)
    }

    func isExcluded(_ model: LocalLLMModel) -> Bool {
        settings.isExcluded(key: exclusionKey(for: model), version: model.latestRevision)
    }

    func exclusion(for app: InstalledApp, version: String) -> UpdateExclusion? {
        guard let candidate = update(for: app)?.candidates.first(where: { $0.availableVersion == version }) else {
            return settings.exclusion(for: exclusionKey(for: app), version: version)
        }
        // Same matching as isExcluded, so a hidden update always shows its rule.
        return settings.exclusion(for: exclusionKey(for: app)) { candidate.matchesExclusionVersion($0) }
    }

    func exclusion(for package: HomebrewPackage) -> UpdateExclusion? {
        settings.exclusion(for: exclusionKey(for: package), version: package.exclusionVersion)
            ?? inheritedAppExclusion(for: package)
    }

    func exclusion(for package: DeveloperPackage) -> UpdateExclusion? {
        settings.exclusion(for: exclusionKey(for: package), version: package.latestVersion)
    }

    func exclusion(for model: LocalLLMModel) -> UpdateExclusion? {
        settings.exclusion(for: exclusionKey(for: model), version: model.latestRevision)
    }

    func ignoredExclusion(for app: InstalledApp) -> UpdateExclusion? {
        settings.ignoredExclusion(for: exclusionKey(for: app))
    }

    func skip(_ update: AvailableUpdate, duration: UpdateExclusionDuration? = nil) {
        exclude(.skipped, key: exclusionKey(for: update.app), name: update.app.name, category: "App", version: update.exclusionVersion, duration: duration)
    }

    func ignore(_ app: InstalledApp, duration: UpdateExclusionDuration? = nil) {
        exclude(.ignored, key: exclusionKey(for: app), name: app.name, category: "App", version: nil, duration: duration)
    }

    func skip(_ package: HomebrewPackage, duration: UpdateExclusionDuration? = nil) {
        exclude(.skipped, key: exclusionKey(for: package), name: package.displayName, category: "Homebrew", version: package.exclusionVersion, duration: duration)
    }

    func ignore(_ package: HomebrewPackage, duration: UpdateExclusionDuration? = nil) {
        exclude(.ignored, key: exclusionKey(for: package), name: package.displayName, category: "Homebrew", version: nil, duration: duration)
    }

    func skip(_ package: DeveloperPackage, duration: UpdateExclusionDuration? = nil) {
        exclude(.skipped, key: exclusionKey(for: package), name: package.name, category: package.manager.rawValue, version: package.latestVersion, duration: duration)
    }

    func ignore(_ package: DeveloperPackage, duration: UpdateExclusionDuration? = nil) {
        exclude(.ignored, key: exclusionKey(for: package), name: package.name, category: package.manager.rawValue, version: nil, duration: duration)
    }

    func skip(_ model: LocalLLMModel, duration: UpdateExclusionDuration? = nil) {
        exclude(.skipped, key: exclusionKey(for: model), name: model.name, category: model.runtime.rawValue, version: model.latestRevision, duration: duration)
    }

    func ignore(_ model: LocalLLMModel, duration: UpdateExclusionDuration? = nil) {
        exclude(.ignored, key: exclusionKey(for: model), name: model.name, category: model.runtime.rawValue, version: nil, duration: duration)
    }

    func restore(_ exclusion: UpdateExclusion) {
        settings.restore(exclusion)
        objectWillChange.send()
    }

    func restore(app: InstalledApp) {
        settings.restore(key: exclusionKey(for: app))
        objectWillChange.send()
    }

    func restoreAllExclusions() {
        settings.restoreAllExclusions()
        objectWillChange.send()
    }

    func isHomebrewAdoptionIgnored(_ app: InstalledApp) -> Bool {
        settings.isHomebrewAdoptionIgnored(key: exclusionKey(for: app))
    }

    func ignoreHomebrewAdoption(_ app: InstalledApp) {
        settings.setHomebrewAdoptionIgnored(true, key: exclusionKey(for: app))
        removeIgnoredHomebrewAdoptionCandidates(for: app)
    }

    func restoreHomebrewAdoption(_ app: InstalledApp) {
        settings.setHomebrewAdoptionIgnored(false, key: exclusionKey(for: app))
        objectWillChange.send()
    }

    func prepareMacOSUpdate(_ update: MacOSUpdate) async {
        let operationID = OperationID.macOSUpdate(update.id)
        guard !isWorking(operationID) else { return }
        updateExecutionState.activeOperations.insert(operationID)
        defer { updateExecutionState.activeOperations.remove(operationID) }

        do {
            try await dependencies.history.addMacOSPlan(update: update)
            updateHistory = await dependencies.history.records()
            openSoftwareUpdateSettings()
        } catch { errorMessage = error.localizedDescription }
    }

    func openBetaSettings() { openSoftwareUpdateSettings() }

    func revert(_ record: UpdateRecord) async {
        await mutationCoordinator.withAccess(to: mutationTargets(for: record), otherwise: ()) {
            guard let path = record.originalAppPath else { return }
            let url = URL(fileURLWithPath: path)
            var app = apps.first { $0.url.standardizedFileURL == url.standardizedFileURL }
            if app == nil { app = await dependencies.applicationDiscovery.discover(at: url) }
            if app?.isUpkeep == true || Bundle(url: url)?.bundleIdentifier == InstalledApp.upkeepBundleIdentifier {
                errorMessage = "Upkeep cannot restore itself while running. Quit Upkeep and copy the backup from \(record.backupPath ?? "History") to \(path) using Finder."
                return
            }
            if let app, queueRunningAppConfirmation(for: [app], action: .restore(record)) { return }
            _ = await revertNow(record)
        }
    }

    private func revertNow(_ record: UpdateRecord) async -> Bool {
        let operationID = OperationID.historyRestore(record.id)
        guard !isWorking(operationID) else { return false }
        updateExecutionState.activeOperations.insert(operationID)
        defer { updateExecutionState.activeOperations.remove(operationID) }

        let succeeded = await execute(label: "Restore \(record.name)", activity: operationID, metadata: [
            "From": record.toVersion,
            "To": record.fromVersion,
            "Source": "History"
        ]) {
            try await dependencies.history.revert(record)
        }
        if succeeded { await scan() }
        return succeeded
    }

    func openMacOSRecoveryHelp() {
        if let url = URL(string: "https://support.apple.com/102551") { _ = dependencies.externalOpener.open(url) }
    }

    private func openSoftwareUpdateSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.Software-Update-Settings.extension"),
              dependencies.externalOpener.open(url)
        else {
            errorMessage = "Could not open Software Update settings."
            return
        }
    }

    func openMainWindow() {
        MainWindow.open()
    }

    var selectedDeveloperPackage: DeveloperPackage? {
        guard let id = selectedDeveloperPackageID else { return nil }
        return developerPackage(forID: id)
    }

    private func notifyIfNeeded(previousCount: Int) {
        guard settings.notificationsEnabled, totalUpdateCount > 0, totalUpdateCount != previousCount else { return }
        let content = UNMutableNotificationContent()
        content.title = "Upkeep found updates"
        content.body = "\(totalUpdateCount) update\(totalUpdateCount == 1 ? " is" : "s are") available."
        content.sound = .default
        content.categoryIdentifier = UpdateNotificationAction.categoryIdentifier
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "upkeep-updates", content: content, trigger: nil))
    }

    private func exclude(_ mode: UpdateExclusionMode, key: String, name: String, category: String, version: String?, duration: UpdateExclusionDuration?) {
        if mode == .skipped, let version { settings.skip(key: key, name: name, category: category, version: version, duration: duration) }
        else { settings.ignore(key: key, name: name, category: category, duration: duration) }
        objectWillChange.send()
    }

    private func exclusionKey(for app: InstalledApp) -> String { app.updateExclusionKey }
    private func legacyExclusionKey(for app: InstalledApp) -> String { "app|\(app.id)" }
    private func exclusionKey(for package: HomebrewPackage) -> String { "homebrew|\(package.id)" }
    private func exclusionKey(for package: DeveloperPackage) -> String { "developer|\(package.id)" }
    private func exclusionKey(for model: LocalLLMModel) -> String { "model|\(model.id)" }

    private func execute(
        label: String,
        activity: OperationID? = nil,
        metadata: [String: String] = [:],
        operation: () async throws -> Void
    ) async -> Bool {
        let startedAt = Date()
        let commandLog = OperationCommandLog()
        defer {
            if let activity { updateExecutionState.appendRedactedCommandLog(commandLog.text, for: activity) }
        }
        errorMessage = nil
        do {
            try await OperationCommandLogContext.$current.withValue(commandLog) { try await operation() }
            DiagnosticsStore.shared.record(.info, category: .update, "Update action completed", metadata: metadata.merging([
                "Item": label,
                "Duration": formattedDiagnosticDuration(since: startedAt)
            ]) { _, new in new })
            refreshDiagnostics()
            return true
        } catch {
            let summary = OperationCommandLog.errorSummary(error.localizedDescription)
            errorMessage = summary
            DiagnosticsStore.shared.record(.error, category: .update, "Update action failed", metadata: metadata.merging([
                "Item": label,
                "Duration": formattedDiagnosticDuration(since: startedAt),
                "Error": summary
            ]) { _, new in new })
            refreshDiagnostics()
            return false
        }
    }

    func refreshDiagnostics() {
        guard diagnostics.isVisible,
              let snapshot = DiagnosticsStore.shared.entries(ifChangedSince: diagnostics.displayedRevision) else { return }
        diagnostics.displayedRevision = snapshot.revision
        diagnosticEntries = snapshot.entries
        if diagnostics.lastScan == nil { diagnostics.lastScanOnly = false }
    }

    func clearDiagnostics() {
        DiagnosticsStore.shared.clear()
        refreshDiagnostics()
    }

    func exportDiagnostics() {
        let panel = NSSavePanel()
        panel.title = "Export Upkeep Diagnostics"
        panel.nameFieldStringValue = "Upkeep Diagnostics.txt"
        panel.allowedContentTypes = [.plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try DiagnosticsStore.shared.exportText().write(to: url, atomically: true, encoding: .utf8)
        } catch {
            errorMessage = "Could not export diagnostics: \(error.localizedDescription)"
        }
    }

    private func recordExternalUpdateAction(_ update: AvailableUpdate, opened: Bool) {
        DiagnosticsStore.shared.record(
            opened ? .info : .error,
            category: .update,
            opened ? "External update action opened" : "External update action could not open",
            metadata: [
                "Item": update.app.name,
                "Source": update.source.rawValue,
                "Installed": update.app.installedVersion,
                "Available": update.availableVersion
            ]
        )
        if opened {
            beginExternalUpdateVerification(update)
        } else {
            errorMessage = "Could not open the update action for \(update.app.name)."
        }
        refreshDiagnostics()
    }

    private func beginExternalUpdateVerification(_ update: AvailableUpdate) {
        externalUpdateVerifications[update.id] = ExternalUpdateVerification(
            state: .waiting,
            detail: "Waiting for \(update.app.name) to finish the update…"
        )
        externalUpdateVerifier.start(update) { [weak self] result in
            guard let self else { return }
            switch result {
            case let .installed(refreshed):
                await self.refresh(refreshed)
                guard !Task.isCancelled else { return }
                self.externalUpdateVerifications[update.id] = ExternalUpdateVerification(
                    state: .completed,
                    detail: "Verified \(refreshed.installedVersion) from the installed app bundle."
                )
                DiagnosticsStore.shared.record(.info, category: .update, "External update verified", metadata: [
                    "Item": update.app.name, "Installed": refreshed.installedVersion
                ])
                self.refreshDiagnostics()
            case let .attention(lastObserved, stillWatching):
                let reported = lastObserved?.installedVersion
                if stillWatching {
                    // Many apps install an update only when they restart, so this
                    // is expected and not yet worth a warning.
                    let detail = reported.map {
                        "\(update.app.name) still reports \($0). Finish its updater or restart the app. Upkeep keeps checking."
                    } ?? "Waiting for \(update.app.name) to finish the update…"
                    self.externalUpdateVerifications[update.id] = ExternalUpdateVerification(state: .waiting, detail: detail)
                    return
                }
                let detail = reported.map {
                    "\(update.app.name) still reports \($0). Finish its updater or restart the app, then refresh."
                } ?? "Could not read \(update.app.name)'s installed bundle. Finish its updater, then refresh."
                self.externalUpdateVerifications[update.id] = ExternalUpdateVerification(state: .attention, detail: detail)
                DiagnosticsStore.shared.record(.warning, category: .update,
                    "External update still needs verification", metadata: [
                        "Item": update.app.name, "Expected": update.availableVersion,
                        "Reported": reported ?? "Unavailable"
                    ])
                self.refreshDiagnostics()
            }
        }
    }

    func externalUpdateVerification(for app: InstalledApp) -> ExternalUpdateVerification? {
        externalUpdateVerifications[app.id]
    }

    func setGitHubRepository(_ value: String, for app: InstalledApp) async {
        guard let bundleIdentifier = app.bundleIdentifier else {
            errorMessage = "This app does not declare a bundle identifier, so Upkeep cannot save a reliable mapping."
            return
        }
        do {
            let repository = try await GitHubClient().validateRepository(value)
            settings.setGitHubRepository(repository, for: bundleIdentifier)
            let mappedApp = app.replacingGitHubRepository(repository)
            replaceApp(app, with: mappedApp)
            await refresh(mappedApp)
        } catch {
            errorMessage = "Could not use that GitHub source: \(error.localizedDescription)"
        }
    }

    func removeCustomGitHubRepository(for app: InstalledApp) async {
        guard let bundleIdentifier = app.bundleIdentifier else { return }
        settings.setGitHubRepository(nil, for: bundleIdentifier)
        let repository = AppDiscovery.trustedGitHubRepository(bundleIdentifier: bundleIdentifier)
        let remappedApp = app.replacingGitHubRepository(repository)
        replaceApp(app, with: remappedApp)
        await refresh(remappedApp)
    }

    private func replaceApp(_ oldApp: InstalledApp, with newApp: InstalledApp) {
        if let index = apps.firstIndex(where: { $0.id == oldApp.id }) {
            apps[index] = newApp
        }
        if selectedApp?.id == oldApp.id { selectedApp = newApp }
        updates = updates.map { update in
            update.app.id == oldApp.id
                ? AvailableUpdate(app: newApp, candidates: update.candidates)
                : update
        }
    }

    private func updateDiagnosticMetadata(_ update: AvailableUpdate) -> [String: String] {
        [
            "Source": update.source.rawValue,
            "From": update.app.installedVersion,
            "To": update.availableVersion
        ]
    }

    private func recordUpdateFailure(item: String, action: String, error: Error) {
        DiagnosticsStore.shared.record(.error, category: .update, "Update preparation failed", metadata: [
            "Item": item,
            "Action": action,
            "Error": error.localizedDescription
        ])
        refreshDiagnostics()
    }

    private func saveUpdateHistory(_ record: UpdateRecord) async -> String? {
        var warning: String?
        do { try await dependencies.history.add(record) }
        catch {
            recordHistoryFailure(item: record.name, error: error)
            warning = errorMessage
        }
        updateHistory = await dependencies.history.records()
        return warning
    }

    private func recordHistoryFailure(item: String, error: Error) {
        errorMessage = "\(item) was updated, but its rollback history could not be saved: \(error.localizedDescription)"
        DiagnosticsStore.shared.record(.error, category: .update, "Rollback history could not be saved", metadata: [
            "Item": item,
            "Error": error.localizedDescription
        ])
        refreshDiagnostics()
    }

    private func recoveryRecord(for package: HomebrewPackage) async -> UpdateRecord? {
        if package.kind == .cask, let app = matchingApp(for: package) {
            do {
                return try await dependencies.history.prepareAppBackup(
                    app: app, toVersion: package.currentVersion, kind: .homebrew
                )
            } catch {
                errorMessage = "Could not create a rollback backup: \(error.localizedDescription)"
                recordUpdateFailure(item: package.displayName, action: "Prepare rollback backup", error: error)
                return nil
            }
        }
        return UpdateRecord(
            id: UUID(), date: Date(), name: package.displayName,
            fromVersion: package.installedVersion, toVersion: package.currentVersion,
            kind: .homebrew, originalAppPath: nil, backupPath: nil,
            recoveryNote: "Homebrew formula versions cannot always be rolled back automatically. Restore from Time Machine or install a versioned formula when available."
        )
    }

    private func matchingApp(for package: HomebrewPackage) -> InstalledApp? {
        library.app(for: package)
    }

    func isUnmapped(_ package: HomebrewPackage) -> Bool {
        package.kind == .cask && !package.isCommandLineCask && matchingApp(for: package) == nil
    }

    func homebrewPackage(for app: InstalledApp) -> HomebrewPackage? {
        library.homebrewPackage(for: app)
    }

    func homebrewPackageApp(for package: HomebrewPackage) -> InstalledApp? {
        matchingApp(for: package)
    }

    func isRefreshing(_ app: InstalledApp) -> Bool {
        isWorking(.applicationRefresh(app.id)) || (app.updateManagement == .macOS && isWorking(.macOSSourceScan))
    }

    func isRefreshing(_ package: HomebrewPackage) -> Bool {
        isWorking(.homebrewRefresh(package.id))
            || homebrewPackageApp(for: package).map(isRefreshing) == true
    }

    func isRefreshing(_ package: DeveloperPackage) -> Bool {
        isWorking(.developerRefresh(package.id))
    }

    func lastChecked(for app: InstalledApp) -> Date? {
        if app.updateManagement == .macOS { return settings.sourceCheckFreshness["macos.updates"]?.lastSuccess }
        return settings.lastChecked(for: exclusionKey(for: app))
    }

    func lastChecked(for package: HomebrewPackage) -> Date? {
        settings.lastChecked(for: exclusionKey(for: package))
    }

    func lastChecked(for package: DeveloperPackage) -> Date? {
        settings.lastChecked(for: exclusionKey(for: package))
    }

    private func queueRunningAppConfirmation(for apps: [InstalledApp], action: RunningAppConfirmation.Action) -> Bool {
        refreshRunningApplications()
        let runningApps = Dictionary(uniqueKeysWithValues: apps.filter(isRunning).map { ($0.id, $0) })
            .values
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        guard !runningApps.isEmpty else { return false }
        pendingRunningAppConfirmation = RunningAppConfirmation(apps: runningApps, action: action)
        return true
    }

    private func refreshRunningApplications() {
        let running = dependencies.applicationLifecycle.runningApplications()
        if running != updateExecutionState.runningApplications {
            updateExecutionState.runningApplications = running
        }
    }

    private func observeRunningApplications() {
        guard runningApplicationObservers.isEmpty else { return }
        let notifications = NSWorkspace.shared.notificationCenter
        // A launch may start several helpers. Batch notifications, while keeping
        // the explicit snapshot immediately before any update or quit.
        notifications.publisher(for: NSWorkspace.didLaunchApplicationNotification)
            .merge(with: notifications.publisher(for: NSWorkspace.didTerminateApplicationNotification))
            .throttle(for: .milliseconds(200), scheduler: RunLoop.main, latest: true)
            .sink { [weak self] _ in self?.refreshRunningApplications() }
            .store(in: &runningApplicationObservers)
    }

    private func quitRunningApplications(for apps: [InstalledApp]) async throws {
        // A failed quit can still have closed some of the requested apps.
        defer { refreshRunningApplications() }
        try await dependencies.applicationLifecycle.quit(apps)
    }

    /// After a failed or skipped update, reopen only bundles that still carry the
    /// original identity at the original path. A partial or unverified
    /// replacement is never launched.
    private func reopenIntactApplications(_ apps: [InstalledApp]) async {
        var intact: [InstalledApp] = []
        for app in apps {
            guard let identifier = app.bundleIdentifier, !identifier.isEmpty,
                  let observed = await dependencies.applicationDiscovery.discover(at: app.url),
                  observed.bundleIdentifier == identifier,
                  canonicalPath(observed.url) == canonicalPath(app.url) else { continue }
            intact.append(app)
        }
        guard !intact.isEmpty else { return }
        reopenApplications(intact)
    }

    func reopenApplications(_ apps: [InstalledApp]) {
        var reopened = Set<String>()
        for app in apps where reopened.insert(canonicalPath(app.url)).inserted
            && !dependencies.externalOpener.open(app.url) {
            if errorMessage == nil { errorMessage = "Upkeep could not reopen \(app.name)." }
            DiagnosticsStore.shared.record(
                .warning,
                category: .update,
                "Could not reopen updated app",
                metadata: ["Item": app.name, "Path": app.url.path]
            )
        }
        refreshDiagnostics()
    }

    private func canonicalPath(_ url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path
    }

    private func matching<T>(_ values: [T], name: (T) -> String) -> [T] {
        let query = searchText
        return query.isEmpty ? values : values.filter { name($0).localizedCaseInsensitiveContains(query) }
    }

    private func enabledUpdateSources(for app: InstalledApp) -> Set<UpdateSource> {
        Set(enabledAppUpdateSources(for: app, settings: settings.scanSettings).map(\.source))
    }

    private func replaceHomebrewPackage(_ package: HomebrewPackage) {
        scanState.revision &+= 1
        scanState.sourceRevisions["homebrew|\(package.kind.rawValue)|\(package.token)"] = scanState.revision
        let package = homebrewPackageApp(for: package).map { package.reconciled(with: $0) } ?? package
        if let index = homebrewPackages.firstIndex(where: { $0.id == package.id }) {
            homebrewPackages[index] = package
        } else {
            homebrewPackages.append(package)
        }
        homebrewPackages.sort {
            $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
        }
        if package.kind == .cask { removeOwnedCatalogMatches() }
    }

    private func preservingOwnedHomebrewPackages(_ fresh: [HomebrewPackage], after revision: UInt64) -> [HomebrewPackage] {
        let owned = homebrewPackages.filter {
            scanState.sourceRevisions["homebrew|\($0.kind.rawValue)|\($0.token)", default: 0] > revision
        }
        let ownedIDs = Set(owned.map(\.id))
        return (fresh.filter { !ownedIDs.contains($0.id) } + owned).sorted {
            $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
        }
    }

    private func mergedUpdates(from report: ScanReport) -> [AvailableUpdate] {
        var merged = Dictionary(uniqueKeysWithValues: report.updates.map { ($0.id, $0) })
        let currentApps = Dictionary(uniqueKeysWithValues: report.apps.map { ($0.id, $0) })

        for previous in updates {
            guard let currentApp = currentApps[previous.id] else { continue }
            let failedSources = report.failedAppSources[previous.app.id] ?? []
            let retained = Self.retainableCandidates(
                in: previous, currentApp: currentApp, failedSources: failedSources
            )
            guard !retained.isEmpty else { continue }
            let retainedUpdate = AvailableUpdate(app: currentApp, candidates: retained)
            if let fresh = merged[previous.id] {
                merged[previous.id] = AvailableUpdate.merging([fresh, retainedUpdate])
            } else {
                merged[previous.id] = retainedUpdate
            }
        }

        if report.homebrewInventoryStatus == .failed {
            for previous in updates {
                guard let currentApp = currentApps[previous.id] else { continue }
                let retained = Self.retainableCandidates(
                    in: previous, currentApp: currentApp, failedSources: [.homebrew]
                ).filter { !$0.requiresHomebrewAdoption }
                guard !retained.isEmpty else { continue }
                let retainedUpdate = AvailableUpdate(app: currentApp, candidates: retained)
                if let fresh = merged[previous.id] {
                    merged[previous.id] = AvailableUpdate.merging([fresh, retainedUpdate])
                } else {
                    merged[previous.id] = retainedUpdate
                }
            }
        } else if report.homebrewCatalogStatus == .failed {
            for previous in updates {
                guard let currentApp = currentApps[previous.id] else { continue }
                let retained = Self.retainableCandidates(
                    in: previous, currentApp: currentApp, failedSources: [.homebrew]
                ).filter(\.requiresHomebrewAdoption)
                guard !retained.isEmpty else { continue }
                let retainedUpdate = AvailableUpdate(app: currentApp, candidates: retained)
                if let fresh = merged[previous.id] {
                    merged[previous.id] = AvailableUpdate.merging([fresh, retainedUpdate])
                } else {
                    merged[previous.id] = retainedUpdate
                }
            }
        }

        return merged.values.compactMap { update in
            let candidates = update.candidates.filter {
                !$0.requiresHomebrewAdoption || !settings.isHomebrewAdoptionIgnored(key: exclusionKey(for: update.app))
            }
            return candidates.isEmpty ? nil : AvailableUpdate(app: update.app, candidates: candidates)
        }
        .sorted { $0.app.name.localizedStandardCompare($1.app.name) == .orderedAscending }
    }

    private func removeIgnoredHomebrewAdoptionCandidates(for app: InstalledApp) {
        updates = updates.compactMap { update in
            guard update.app.id == app.id else { return update }
            let candidates = update.candidates.filter { !$0.requiresHomebrewAdoption }
            return candidates.isEmpty ? nil : AvailableUpdate(app: update.app, candidates: candidates)
        }
    }

    static func retainableCandidates(
        in previous: AvailableUpdate,
        currentApp: InstalledApp,
        failedSources: Set<UpdateSource>
    ) -> [UpdateCandidate] {
        previous.candidates.filter {
            failedSources.contains($0.source)
                && $0.isNewer(than: currentApp)
        }
    }

    func recoveryStorage() async -> RecoveryStorage? {
        await dependencies.history.recoveryStorage()
    }
}

extension String {
    func removingPrefix(_ prefix: String) -> String? {
        guard hasPrefix(prefix) else { return nil }
        return String(dropFirst(prefix.count))
    }
}

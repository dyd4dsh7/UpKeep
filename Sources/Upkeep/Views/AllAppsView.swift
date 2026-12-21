import AppKit
import SwiftUI

struct AllAppsView: View {
    @UpkeepStoreReference private var store
    let destination: SidebarDestination
    private var title: String { destination == .allApps ? "All Apps" : destination.rawValue }
    @UpkeepState private var projection = AllAppsProjection()
    @UpkeepState private var compactHeader = false
    @UpkeepState private var appPendingUninstall: InstalledApp?

    var body: some View {
        let snapshot = displayedApps
        // Capture the inventory beside its indices so outgoing rows keep their
        // original values while SwiftUI animates a refresh or removal.
        let apps = store.apps
        let duplicateBundleIDs = projection.duplicateBundleIDs(in: apps, generation: store.library.appGeneration)
        VStack(spacing: 0) {
            if snapshot.rows.isEmpty {
                emptyState
                    .upkeepStateTransition()
            } else {
                List(selection: selectedAppID(in: snapshot.rows)) {
                    ForEach(snapshot.rows) { row in
                    let app = apps[row.index]
                    let update = store.update(for: app)
                    let exclusion = update.flatMap { store.exclusion(for: $0) } ?? store.ignoredExclusion(for: app)
                    let hasAdoptionOption = hasHomebrewAdoptionOption(for: app, update: update)
                    StandardItemRow(isSelected: store.selectedApp?.id == app.id) {
                        AppIcon(app: app, size: 36)
                    } content: {
                        ItemIdentityView(
                            title: app.name,
                            detail: rowDetail(for: app, isDuplicate: app.bundleIdentifier.map(duplicateBundleIDs.contains) == true),
                            isRunning: store.isRunningForDisplay(app),
                            prereleaseChannel: update?.prereleaseChannel ?? app.prereleaseChannel,
                            prereleaseIsInstalled: update?.prereleaseIsInstalled ?? (app.prereleaseChannel != nil),
                            showsIntelWarning: app.needsAppleSiliconMigration,
                            cveItem: CVEInventoryItem(app)
                        )
                    } accessories: {
                        if store.isRefreshing(app) {
                            RefreshingIndicator(itemName: app.name)
                        }
                        UpdateVersionAccessory(
                            currentVersion: app.installedVersion,
                            availableVersion: update?.displayAvailableVersion ?? app.installedVersion,
                            showsUpdate: update != nil,
                            exclusion: exclusion
                        )
                        .transformEnvironment(\.listColumns) { columns in
                            // This list has no action column. Keep the version arrows
                            // aligned while giving names and advisory badges more room.
                            if compactHeader {
                                columns = ListColumnMetrics(currentVersion: 50, latestVersion: 64, action: columns.action)
                            }
                        }
                    }
                    .tag(app.id)
                    .contentShape(Rectangle())
                    .contextMenu {
                        if let update {
                            Button(update.actionTitle) { Task { await store.performUpdate(update) } }
                                .disabled(store.isUpdating(update))
                        }
                        Button("Refresh") { Task { await store.refresh(app) } }
                            .disabled(store.isWorking(.applicationRefresh(app.id)))
                        Divider()
                        if let exclusion {
                            Button("Restore Updates") { store.restore(exclusion) }
                        } else {
                            if let update {
                                UpdateExclusionOptions(
                                    skipTitle: "Skip Version \(update.displayAvailableVersion)",
                                    ignoreTitle: "Ignore \(app.name) Indefinitely",
                                    skip: { store.skip(update) }, ignore: { store.ignore(app) },
                                    skipFor: { store.skip(update, duration: $0) },
                                    ignoreFor: { store.ignore(app, duration: $0) }
                                )
                            } else {
                                Menu("Ignore") {
                                    Button("Ignore \(app.name) Indefinitely") { store.ignore(app) }
                                    Divider()
                                    ForEach(UpdateExclusionDuration.allCases) { duration in
                                        Button("For \(duration.title)") { store.ignore(app, duration: duration) }
                                    }
                                }
                            }
                        }
                        if hasAdoptionOption {
                            if store.isHomebrewAdoptionIgnored(app) {
                                Button("Restore Homebrew Adoption") { store.restoreHomebrewAdoption(app) }
                            } else {
                                Button("Ignore Homebrew Adoption") { store.ignoreHomebrewAdoption(app) }
                            }
                        }
                        Divider()
                        Button("Open") { NSWorkspace.shared.open(app.url) }
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([app.url]) }
                        Button("View Details") { store.selectedApp = app }
                        if store.canUninstall(app) {
                            Divider()
                            Button("Uninstall…", role: .destructive) { appPendingUninstall = app }
                                .disabled(store.isWorking(.applicationUninstall(app.id)))
                        }
                    }
                    }
                }
                .upkeepContentList()
                .id(store.appListFilter)
                .upkeepStateTransition()
                .task(id: snapshot.rows) {
                    await store.loadDescriptions(for: snapshot.rows.lazy.map { apps[$0.index] })
                }
            }
        }
        .onChange(of: snapshot.rows) { _, rows in
            // An exclusion or filter can remove a row while its details are open.
            if let selected = store.selectedApp, !rows.contains(where: { $0.id == selected.id }) {
                store.selectedApp = nil
            }
        }
        .upkeepAnimated(for: snapshot.rows)
        .safeAreaInset(edge: .top, spacing: 0) {
            WorkspaceSummary(title: title, detail: summary(snapshot), systemImage: destination.headerSystemImage) {
                if destination == .allApps, !apps.isEmpty, !compactHeader,
                   [.all, .updates, .running].contains(store.appListFilter) {
                    Picker("Filter applications by status", selection: Binding(
                        get: { store.appListFilter },
                        set: { store.appListFilter = $0 }
                    )) {
                        Text("All").tag(AppListFilter.all)
                        Text("Updates").tag(AppListFilter.updates)
                        Text("Running").tag(AppListFilter.running)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .help("Show all applications, available updates, or running apps")
                } else if !snapshot.rows.isEmpty {
                    if store.appListFilter != .all {
                        Button("Clear Filter", systemImage: "xmark.circle") { store.appListFilter = .all }
                    } else if snapshot.updateCount > 0 {
                        Button("Show Updates", systemImage: "arrow.down.circle") { store.appListFilter = .updates }
                            .help("Show only apps with available updates")
                    }
                }
            }
        }
        .onGeometryChange(for: Bool.self) { $0.size.width < 450 } action: {
            compactHeader = $0
        }
        .toolbar { listToolbar }
        .appUninstallConfirmation($appPendingUninstall)
    }

    private func summary(_ snapshot: AllAppsProjection.Snapshot) -> String {
        let count = WorkspaceSummary.count(snapshot.rows.count, "app", "apps")
        let updates = WorkspaceSummary.count(snapshot.updateCount, "update", "updates")
        switch store.appListFilter {
        case .all: return "\(count) · \(updates)"
        case .updates: return "\(count) with updates"
        case .running: return "\(snapshot.rows.count.formatted()) running · \(updates)"
        default: return "\(store.appListFilter.rawValue) · \(count)"
        }
    }

    private func hasHomebrewAdoptionOption(
        for app: InstalledApp,
        update: AvailableUpdate?
    ) -> Bool {
        store.adoptableApp(for: app) != nil ||
            update?.candidates.contains(where: \.requiresHomebrewAdoption) == true
    }

    @ToolbarContentBuilder private var listToolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            appSortMenu
            appFilterMenu
        }
        upkeepToolbarSpacer()
        ToolbarItem(placement: .primaryAction) {
            ScanToolbarButton()
        }
    }

    private var appSortMenu: some View {
        Menu {
            Section("Sort") {
                appSortButton("Default", order: .recommended)
                appSortButton("Name: A–Z", order: .name)
                appSortButton("Name: Z–A", order: .name, ascending: false)
                appSortButton("Install Date", order: .installDate, ascending: false)
                appSortButton("Recently Updated", order: .recentlyUpdated, ascending: false)
                appSortButton("Update Source", order: .source)
                appSortButton("Installed Version", order: .installedVersion)
                appSortButton("Available Version", order: .availableVersion)
            }
        } label: {
            ListControlLabel(
                systemImage: "list.bullet",
                isActive: store.appSortOrder != .recommended
            )
        }
        .menuIndicator(.hidden)
        .toolbarControlLabel("Sort applications")
    }

    private var appFilterMenu: some View {
        Menu {
            Section("Status") {
                appFilterButton(.all)
                appFilterButton(.updates)
                appFilterButton(.running)
                appFilterButton(.adoptable)
                appFilterButton(.intel)
                appFilterButton(.unmapped)
            }
            Section("Update Source") {
                appFilterButton(.appStore)
                appFilterButton(.testFlight)
                appFilterButton(.setapp)
                appFilterButton(.microsoftAutoUpdate)
                appFilterButton(.homebrew)
                appFilterButton(.sparkle)
                appFilterButton(.github)
            }
        } label: {
            ListControlLabel(
                systemImage: "line.3.horizontal.decrease",
                isActive: store.appListFilter != .all
            )
        }
        .menuIndicator(.hidden)
        .toolbarControlLabel("Filter applications")
    }

    private func appFilterButton(_ filter: AppListFilter) -> some View {
        Button {
            store.appListFilter = filter
        } label: {
            MenuSelectionLabel(title: filter.rawValue, isSelected: store.appListFilter == filter)
        }
    }

    private func appSortButton(_ title: String, order: AppSortOrder, ascending: Bool = true) -> some View {
        Button {
            store.appSortOrder = order
            store.appSortAscending = ascending
        } label: {
            MenuSelectionLabel(
                title: title,
                isSelected: store.appSortOrder == order &&
                    (order == .recommended || store.appSortAscending == ascending)
            )
        }
    }

    @ViewBuilder private var emptyState: some View {
        if store.isScanning && store.searchText.isEmpty {
            WorkspaceScanningState(
                title: store.appListFilter == .updates ? "Checking for updates…" : "Finding apps…",
                detail: "Results appear here when the current check finishes."
            )
        } else {
            populatedEmptyState
        }
    }

    private var populatedEmptyState: some View {
        WorkspaceEmptyState(title: emptyTitle, systemImage: emptySystemImage,
                            description: Text(emptyDescription)) {
            if store.appListFilter != .all {
                Button("Clear Filter") { store.appListFilter = .all }
                    .buttonStyle(.borderedProminent)
            } else if store.searchText.isEmpty {
                Button("Check Again") { Task { await store.scan() } }
                    .buttonStyle(.borderedProminent)
                    .disabled(store.isScanning)
            } else {
                Button("Clear Search") { store.searchText = "" }
                    .buttonStyle(.borderedProminent)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyTitle: String {
        if store.appListFilter == .running { return "No Running Apps" }
        if store.appListFilter == .intel { return "No Intel-only Apps Found" }
        if store.appListFilter == .unmapped { return "Every App Is Mapped" }
        if store.appListFilter == .updates { return "No App Updates" }
        if store.appListFilter == .adoptable { return "No Homebrew Suggestions" }
        if store.appListFilter != .all || !store.searchText.isEmpty { return "No Matching Apps" }
        return switch title {
        case "Setapp": "No Setapp Apps"
        case "TestFlight": "No TestFlight Apps"
        case "Microsoft AutoUpdate": "No Microsoft Apps"
        case "No Source": "Every App Has a Source"
        case "All Apps": "No Apps Found"
        case "Other Updaters": "No Apps With Other Updaters"
        default: title.hasSuffix("Apps") ? "No \(title)" : "No \(title) Apps"
        }
    }

    private var emptyDescription: String {
        if store.appListFilter == .running { return "Apps in this list appear here when you open them." }
        if store.appListFilter == .intel { return "No apps in this list were identified as Intel-only. Apps with unknown architecture are excluded." }
        if store.appListFilter == .unmapped { return "Every app in this list has a supported source or external update manager." }
        if store.appListFilter == .updates { return "No apps in this list currently have an available update." }
        if store.appListFilter == .adoptable { return "No installed apps can currently be moved under Homebrew management." }
        if store.appListFilter != .all {
            return "No applications in this list match the \(store.appListFilter.rawValue) filter."
        }
        if !store.searchText.isEmpty {
            return "No apps in \(title) match “\(store.searchText)”."
        }
        return switch title {
        case "Setapp": "No installed apps managed by Setapp were detected."
        case "TestFlight": "No installed TestFlight beta apps were detected."
        case "Microsoft AutoUpdate": "No installed apps managed by Microsoft AutoUpdate were detected."
        case "No Source": "Every installed app has a supported update source or update manager."
        case "All Apps": "Upkeep didn’t find any installed apps. Check again to rescan."
        default: "No installed apps associated with \(title) were detected."
        }
    }

    private var emptySystemImage: String {
        if store.appListFilter == .running { return "app.dashed" }
        if store.appListFilter == .intel { return "cpu" }
        if store.appListFilter == .unmapped { return "link.badge.plus" }
        if store.appListFilter != .all { return "line.3.horizontal.decrease.circle" }
        return title == "No Source" ? "checkmark.seal" : destination.headerSystemImage
    }

    /// Filtered and sorted once per inventory/filter/sort change, not per body.
    private var displayedApps: AllAppsProjection.Snapshot {
        let library = store.library
        let key = AllAppsProjection.Key(
            destination: destination, exclusions: store.settings.exclusionCacheRevision,
            sourceGeneration: library.applicationSourceGeneration,
            adoptableGeneration: store.appListFilter == .adoptable ? library.adoptableGeneration : 0,
            running: store.appListFilter == .running ? store.updateExecutionState.runningApplications : nil,
            filter: store.appListFilter, sortOrder: store.appSortOrder, ascending: store.appSortAscending)
        return projection.values(for: key, expiresAt: store.settings.nextExclusionExpiration, build: sortedFilteredApps)
    }

    private func sortedFilteredApps() -> AllAppsProjection.Snapshot {
        let sortOrder = store.appSortOrder
        let ascending = store.appSortAscending
        let apps = store.apps
        let filter = store.appListFilter
        // Sort small keys, looking up update availability just once per app.
        var rows: [(index: Int, version: String?, summary: String)] = []
        var updateCount = 0
        for (index, app) in apps.enumerated() {
            guard store.application(app, belongsTo: destination), matchesFilter(app, filter: filter) else { continue }
            let update = store.visibleUpdate(for: app)
            if update != nil { updateCount += 1 }
            else if filter == .updates { continue }
            rows.append((index, update?.availableVersion, sortOrder == .source ? sourceSummary(for: app) : ""))
        }
        rows.sort { leftEntry, rightEntry in
            let left = apps[leftEntry.index], right = apps[rightEntry.index]
            let comparison: ComparisonResult
            switch sortOrder {
            case .recommended:
                let leftHasUpdate = leftEntry.version != nil
                let rightHasUpdate = rightEntry.version != nil
                if leftHasUpdate != rightHasUpdate { return leftHasUpdate }
                comparison = left.name.localizedStandardCompare(right.name)
            case .name:
                comparison = left.name.localizedStandardCompare(right.name)
            case .source:
                comparison = leftEntry.summary.localizedStandardCompare(rightEntry.summary)
            case .installedVersion:
                comparison = VersionComparator.compare(left.installedVersion, right.installedVersion)
            case .availableVersion:
                comparison = VersionComparator.compare(
                    leftEntry.version ?? left.installedVersion,
                    rightEntry.version ?? right.installedVersion
                )
            case .installDate:
                comparison = ListSorting.compareDates(
                    left.installedAt, right.installedAt,
                    leftName: left.name, rightName: right.name
                )
            case .recentlyUpdated:
                comparison = ListSorting.compareDates(
                    left.modifiedAt, right.modifiedAt,
                    leftName: left.name, rightName: right.name
                )
            }
            return ascending ? comparison == .orderedAscending : comparison == .orderedDescending
        }
        let visible = rows.map { AllAppsProjection.Row(id: apps[$0.index].id, index: $0.index) }
        return AllAppsProjection.Snapshot(rows: visible, updateCount: updateCount)
    }

    private func matchesFilter(_ app: InstalledApp, filter: AppListFilter) -> Bool {
        switch filter {
        case .all, .updates: true
        case .running: store.isRunningForDisplay(app)
        case .adoptable: store.adoptableApp(for: app) != nil
        case .intel: app.architecture == .intel
        case .appStore: app.updateManagement == .appStore
        case .testFlight: app.updateManagement == .testFlight
        case .setapp: app.updateManagement == .setapp
        case .microsoftAutoUpdate: app.updateManagement == .microsoftAutoUpdate
        case .homebrew: store.homebrewPackage(for: app) != nil
        case .sparkle: store.application(app, belongsTo: .sparkle)
        case .github: store.application(app, belongsTo: .github)
        case .unmapped: store.application(app, belongsTo: .noSource)
        }
    }

    private func selectedAppID(in rows: [AllAppsProjection.Row]) -> Binding<String?> {
        Binding(
            get: {
                guard let selected = store.selectedApp, rows.contains(where: { $0.id == selected.id }) else { return nil }
                return selected.id
            },
            set: { identifier in
                store.selectedApp = identifier.flatMap { store.app(forID: $0) }
            }
        )
    }

    /// Copies of the same app show where each one is; others say what the app is.
    private func rowDetail(for app: InstalledApp, isDuplicate: Bool) -> String {
        let summary = sourceSummary(for: app)
        if isDuplicate { return summary + " · " + app.url.deletingLastPathComponent().path }
        return store.itemDescription(for: app).map { $0 + " · " + summary } ?? summary
    }

    private func sourceSummary(for app: InstalledApp) -> String {
        let sources = store.sources(for: app)
        guard let first = sources.first else {
            if app.updateManagement.isExternallyManaged { return app.updateManagement.rawValue }
            return app.hasBuiltInUpdater ? "Check manually" : "No update source"
        }
        return sources.count == 1 ? first.rawValue : "\(first.rawValue) + \(sources.count - 1) more"
    }

}

struct AppDetailView: View {
    @UpkeepStoreReference private var store
    @EnvironmentObject private var settings: AppSettings
    @StateObject private var detailState = AppDetailState()
    let app: InstalledApp
    let showMigration: () -> Void

    private var update: AvailableUpdate? { store.update(for: app) }
    private var adoptableItem: AdoptableApp? { store.adoptableApp(for: app) }
    private var updateAdoptsWithHomebrew: Bool {
        guard let update, let adoptableItem else { return false }
        return update.source == .homebrew && update.primaryCandidate.requiresHomebrewAdoption && update.homebrewToken == adoptableItem.caskToken
    }
    private var adoptionHandledByUpdate: Bool { updateAdoptsWithHomebrew && exclusion == nil }
    private var exclusion: UpdateExclusion? {
        if let update, let exclusion = store.exclusion(for: app, version: update.availableVersion) { return exclusion }
        return store.ignoredExclusion(for: app)
    }

    var body: some View {
        InfoPanel {
            header
        } content: {
                    CVESecuritySummary(item: CVEInventoryItem(app))
                    if app.needsAppleSiliconMigration {
                        AppleSiliconMigrationWarning(showGuide: showMigration)
                    }
                    updateStatus
                    releaseNotes
                    homebrewManagement
                    VStack(alignment: .leading, spacing: 8) {
                        RelatedInstallations(app: app)
                        if settings.sidebarViewMode == .advanced {
                            if let update, update.candidates.count > 1 {
                                DisclosureGroup("Update sources") { updateSources }
                            }
                            if app.bundleIdentifier != nil {
                                DisclosureGroup("Manage GitHub repository") { githubSourceManagement }
                            }
                            technicalDisclosure
                        }
                    }
        }
        .frame(minHeight: 0)
        .appUninstallConfirmation($detailState.appPendingUninstall)
        .task(id: app.id) {
            detailState.githubRepositoryEntry = settings.githubRepository(for: app.bundleIdentifier)
                ?? app.githubRepository
                ?? ""
        }
    }

    private var checkStatus: ItemCheckStatus? {
        // Apps with only a handoff have no check timestamp to wait for.
        guard !store.sources(for: app).isEmpty || (app.updateManagement == .macOS && settings.checkMacOS) else { return nil }
        return ItemCheckStatus(isRefreshing: store.isRefreshing(app), lastChecked: store.lastChecked(for: app))
    }

    private var header: some View {
        InfoPanelHeader(
            title: app.name,
            subtitle: store.itemDescription(for: app),
            status: checkStatus
        ) {
            AppIcon(app: app, size: InfoPanelHeader<EmptyView, EmptyView>.iconSize)
        } facts: {
            InspectorVersionChip(current: app.installedVersion, latest: update?.displayAvailableVersion)
                .help(versionHelp)
            if store.isRunningForDisplay(app) { RunningBadge() }
            ForEach(store.sources(for: app)) { source in SourceBadge(source: source) }
            if app.updateManagement.isExternallyManaged {
                ManagementBadge(management: app.updateManagement)
            }
            if let channel = update?.prereleaseChannel ?? app.prereleaseChannel {
                PrereleaseBadge(
                    channel: channel,
                    isInstalled: update?.prereleaseIsInstalled ?? (app.prereleaseChannel != nil),
                    isChip: true
                )
            }
            if let exclusion {
                InfoChip(text: exclusion.mode.rawValue,
                         systemImage: exclusion.mode == .ignored ? "eye.slash.fill" : "forward.end.fill",
                         tint: .orange)
            }
        }
        .task(id: app.id) { await store.loadDescriptions(for: [app]) }
    }

    private var versionHelp: String {
        if case .steamClient = app.vendorUpdateProduct { return app.installedVersion }
        return app.buildVersion.map { "Version \(app.installedVersion), build \($0)" } ?? "Version \(app.installedVersion)"
    }

    private var technicalDisclosure: some View {
        DisclosureGroup("Technical details", isExpanded: $detailState.showsTechnicalDetails) {
            if detailState.showsTechnicalDetails {
                AppInspectionSections(app: app, includeSize: true) { report in
                    technicalDetails(report: report)
                }
                .id(app)
            }
        }
    }

    @ViewBuilder
    private var updateSources: some View {
        if let update, update.candidates.count > 1 {
            VStack(alignment: .leading, spacing: 12) {
                Text("Upkeep prefers the first source below, but every source that reported a newer version remains available.")
                    .font(.callout)
                    .foregroundStyle(.secondary)

                VStack(spacing: 0) {
                    ForEach(Array(update.candidates.enumerated()), id: \.element.id) { index, candidate in
                        if index > 0 { Divider() }
                        HStack(spacing: 12) {
                            SourceBadge(source: candidate.source)
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 7) {
                                    Text("Version \(update.selecting(candidate).displayAvailableVersion)")
                                        .font(.callout.weight(.medium))
                                        .monospacedDigit()
                                    if index == 0 {
                                        Text("PREFERRED")
                                            .font(.system(size: 9, weight: .bold))
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                if candidate.requiresHomebrewAdoption {
                                    Text("Using this source will move the app under Homebrew management.")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                } else if candidate.requiresInAppInstallation {
                                    Text(candidate.source == .sparkle
                                        ? "This update uses a package installer and must be started from the app."
                                        : "This update is installed by the app's built-in updater.")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Text(candidate.verification.rawValue)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if index > 0 {
                                Button(candidateActionTitle(candidate)) {
                                    Task { await store.performUpdate(update.selecting(candidate)) }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(store.isUpdating(update.selecting(candidate)))
                            }
                        }
                        .padding(12)
                    }
                }
                .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
    }

    @ViewBuilder
    private var githubSourceManagement: some View {
        if app.bundleIdentifier != nil {
            VStack(alignment: .leading, spacing: 12) {
                Text("Attach a publisher repository when Upkeep cannot discover one from the app. The repository must have published releases.")
                    .font(.callout)
                    .foregroundStyle(.secondary)

                HStack(spacing: 10) {
                    TextField("owner/project", text: $detailState.githubRepositoryEntry)
                        .textFieldStyle(.roundedBorder)
                        .disabled(detailState.isSavingGitHubRepository)
                    Button(settings.githubRepository(for: app.bundleIdentifier) == nil ? "Verify & Use" : "Update") {
                        detailState.isSavingGitHubRepository = true
                        Task {
                            await store.setGitHubRepository(detailState.githubRepositoryEntry, for: app)
                            detailState.isSavingGitHubRepository = false
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(
                        detailState.isSavingGitHubRepository
                            || GitHubClient.normalizedRepository(detailState.githubRepositoryEntry) == nil
                    )
                    if settings.githubRepository(for: app.bundleIdentifier) != nil {
                        Button("Remove") {
                            detailState.isSavingGitHubRepository = true
                            Task {
                                await store.removeCustomGitHubRepository(for: app)
                                detailState.githubRepositoryEntry = store.selectedApp?.githubRepository ?? ""
                                detailState.isSavingGitHubRepository = false
                            }
                        }
                        .buttonStyle(.bordered)
                        .disabled(detailState.isSavingGitHubRepository)
                    }
                }
                if detailState.isSavingGitHubRepository {
                    ProgressView("Validating publisher releases…")
                        .controlSize(.small)
                }
            }
        }
    }

    private var updateStatus: some View {
        InspectorActionCard(
            systemImage: statusIcon,
            color: statusColor,
            optionsLabel: "App options",
            optionsHelp: "Refresh, update, exclusion, and app options"
        ) {
            Text(statusTitle).font(.headline)
            if let statusSubtitle {
                Text(statusSubtitle)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if app.updateManagement != .steam || app.steamAppID != nil,
               let detail = Self.additionalManagedDetail(
                app.managedUpdateStatus?.detail,
                primaryDescription: primaryDescription
            ) {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let verification = store.externalUpdateVerification(for: app) {
                Text(verification.detail)
                    .font(.caption)
                    .foregroundStyle(
                        verification.state == .attention ? Color.orange : Color.secondary
                    )
            }
        } primary: {
            if let progress = app.managedUpdateStatus?.progress {
                ProgressView(value: progress)
                    .accessibilityLabel(app.managedUpdateStatus?.state.rawValue ?? "Update progress")
            }
            primaryAction
        } secondary: {
            secondaryActions
        } options: {
            updateOptionCommands
        }
        .upkeepAnimated(for: statusTitle)
    }

    @ViewBuilder
    private var releaseNotes: some View {
        if let update {
            InspectorSection(title: "What’s New") {
                Text("Version \(update.displayAvailableVersion)")
            } content: {
                ReleaseNotesText(notes: update.releaseNotes ?? "")
                    .id(app.id)
            }
        }
    }

    @ViewBuilder
    private var homebrewManagement: some View {
        if let adoptableItem, !adoptionHandledByUpdate, !homebrewAdoptionIgnored {
            InspectorSection(title: "Homebrew") {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Image(systemName: "shippingbox.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(.orange)
                        .frame(width: 24)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Manage this app with Homebrew").font(.headline)
                        Text("Adopt the existing installation with the \(adoptableItem.caskToken) cask.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private func technicalDetails(report: AppSecurityReport?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("App Information").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                GridRow { detailLabel("Bundle ID"); Text(app.bundleIdentifier ?? "Not declared").textSelection(.enabled) }
                GridRow { detailLabel("Location"); Text(app.url.path).lineLimit(2).textSelection(.enabled) }
                GridRow { detailLabel("Installed version"); Text(app.installedVersion).monospacedDigit() }
                GridRow { detailLabel("App architecture"); Text(app.architecture.rawValue) }
                if let build = app.buildVersion { GridRow { detailLabel("Build"); Text(build).monospacedDigit() } }
                if let report {
                    GridRow {
                        detailLabel("Size on disk")
                        Text(report.fileSize.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "Unavailable")
                    }
                }
                if let minimum = report?.minimumSystemVersion { GridRow { detailLabel("Minimum macOS"); Text(minimum).monospacedDigit() } }
                if let installedAt = app.installedAt { GridRow { detailLabel("Installed"); Text(installedAt.formatted(date: .abbreviated, time: .shortened)) } }
                if let modifiedAt = app.modifiedAt { GridRow { detailLabel("Modified"); Text(modifiedAt.formatted(date: .abbreviated, time: .shortened)) } }
                if let architectures = report?.architectures, !architectures.isEmpty {
                    GridRow { detailLabel("Architectures"); Text(architectures.joined(separator: ", ")) }
                }
                GridRow {
                    detailLabel("Update sources")
                    Text(sourceNames)
                }
                if app.isWrappedIOSApp { GridRow { detailLabel("Platform"); Text("iPhone and iPad app") } }
                GridRow { detailLabel("Update management"); Text(app.updateManagement.rawValue) }
                GridRow { detailLabel("App Store receipt"); Text(app.hasAppStoreReceipt ? "Present" : "Not found") }
                if let feed = app.sparkleFeedURL { GridRow { detailLabel("Sparkle feed"); Link(feed.host() ?? feed.absoluteString, destination: feed) } }
                if let feed = app.electronUpdateFeedURL { GridRow { detailLabel("Update server"); Link(feed.host() ?? feed.absoluteString, destination: feed) } }
                if let repository = app.githubRepository,
                   let url = URL(string: "https://github.com/\(repository)") {
                    GridRow { detailLabel("GitHub"); Link(repository, destination: url) }
                }
                if let adoptableItem { GridRow { detailLabel("Homebrew cask"); Text(adoptableItem.caskToken).textSelection(.enabled) } }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var primaryAction: some View {
        if let exclusion {
            Button { store.restore(exclusion) } label: {
                Label("Restore Updates", systemImage: "arrow.uturn.backward")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
        } else if let update {
            Button {
                Task { await store.performUpdate(update) }
            } label: {
                WorkingActionLabel(
                    isWorking: store.isUpdating(update),
                    idleTitle: primaryActionTitle,
                    phase: store.updatePhase(for: .applicationUpdate(update.id))
                )
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(store.isUpdating(update))
        }
    }

    @ViewBuilder
    private var secondaryActions: some View {
        if let adoptableItem, !adoptionHandledByUpdate, !homebrewAdoptionIgnored {
            Button {
                Task { await store.adopt(adoptableItem) }
            } label: {
                Label {
                    WorkingActionLabel(
                        isWorking: store.isWorking(.homebrewAdoption(adoptableItem.id)),
                        idleTitle: "Adopt",
                        workingTitle: "Adopting…",
                        phase: store.updatePhase(for: .homebrewAdoption(adoptableItem.id))
                    )
                } icon: {
                    Image(systemName: "shippingbox")
                }
            }
            .disabled(store.isWorking(.homebrewAdoption(adoptableItem.id)))
            .help("Adopt with Homebrew using the \(adoptableItem.caskToken) cask")
        }
        let managerOpensApp = [.spotify, .discord, .tailscale].contains(app.updateManagement)
            || app.bundleIdentifier?.lowercased() == "com.jetbrains.toolbox"
        let primaryOpensManager = update != nil && (app.updateManagement == .thincast || (managerOpensApp && update?.requiresInAppInstallation == true))
        if app.updateManagement.isExternallyManaged && !primaryOpensManager {
            Button { store.openUpdateManager(for: app) } label: {
                Label(app.updateManagement.actionTitle, systemImage: app.updateManagement.systemImage)
            }
        }
        if !managerOpensApp && update?.actionTitle != "Open App" {
            Button { NSWorkspace.shared.open(app.url) } label: {
                Label("Open App", systemImage: "arrow.up.forward.app")
            }
        }
        Button { NSWorkspace.shared.activateFileViewerSelecting([app.url]) } label: {
            Label("Show in Finder", systemImage: "folder")
        }
        if let sourceURL, sourceURL.standardizedFileURL != app.url.standardizedFileURL {
            Button { NSWorkspace.shared.open(sourceURL) } label: {
                Label(sourceActionTitle, systemImage: sourceActionSystemImage)
            }
        }
        if store.canUninstall(app) {
            Button(role: .destructive) { detailState.appPendingUninstall = app } label: {
                Label {
                    WorkingActionLabel(
                        isWorking: store.isWorking(.applicationUninstall(app.id)),
                        idleTitle: "Uninstall",
                        workingTitle: "Uninstalling…"
                    )
                } icon: {
                    Image(systemName: "trash")
                }
            }
            .disabled(store.isWorking(.applicationUninstall(app.id)))
            .help(store.uninstallingCask(for: app).map { "Uninstall with Homebrew (\($0.token))" } ?? "Move \(app.name) to the Trash")
        }
    }

    private var primaryActionTitle: String {
        update?.actionTitle ?? "Update"
    }

    @ViewBuilder
    private var updateOptionsMenu: some View {
        Menu { updateOptionCommands } label: {
            Image(systemName: "ellipsis.circle").font(.body).frame(width: 24, height: 24)
        }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Refresh, update, exclusion, and app options")
            .accessibilityLabel("App options")
    }

    @ViewBuilder
    private var updateOptionCommands: some View {
        if let update {
            Button(update.actionTitle) { Task { await store.performUpdate(update) } }
                .disabled(store.isUpdating(update))
        }
        Button("Refresh") { Task { await store.refresh(app) } }
            .disabled(store.isWorking(.applicationRefresh(app.id)))
        Divider()
        if let exclusion {
            Button("Restore Updates") { store.restore(exclusion) }
        } else if let update {
                UpdateExclusionOptions(
                    skipTitle: "Skip Version \(update.displayAvailableVersion)",
                    ignoreTitle: "Ignore Updates Indefinitely",
                    skip: { store.skip(update) },
                    ignore: { store.ignore(app) },
                    skipFor: { store.skip(update, duration: $0) },
                    ignoreFor: { store.ignore(app, duration: $0) }
                )
        }
        if hasHomebrewAdoptionOption {
            if homebrewAdoptionIgnored {
                Button("Restore Homebrew Adoption") { store.restoreHomebrewAdoption(app) }
            } else {
                Button("Ignore Homebrew Adoption") { store.ignoreHomebrewAdoption(app) }
            }
        }
        Divider()
        Button("Open") { NSWorkspace.shared.open(app.url) }
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([app.url]) }
        if store.canUninstall(app) {
            Divider()
            Button("Uninstall…", role: .destructive) { detailState.appPendingUninstall = app }
                .disabled(store.isWorking(.applicationUninstall(app.id)))
        }
    }

    private var hasHomebrewAdoptionOption: Bool {
        adoptableItem != nil || update?.candidates.contains(where: \.requiresHomebrewAdoption) == true
    }

    private var homebrewAdoptionIgnored: Bool { store.isHomebrewAdoptionIgnored(app) }

    private func candidateActionTitle(_ candidate: UpdateCandidate) -> String {
        app.isUpkeep ? "Update…" : candidate.actionTitle
    }

    private var failedSources: [UpdateSource] {
        (store.scanState.failedAppSources[app.id] ?? []).sorted { $0.rawValue < $1.rawValue }
    }

    private var statusTitle: String {
        if let exclusion { return exclusion.mode == .ignored ? "Updates ignored" : "Version skipped" }
        if update == nil, !failedSources.isEmpty { return "Update check incomplete" }
        if update == nil, app.updateManagement.isExternallyManaged {
            if let status = app.managedUpdateStatus, status.state != .managed {
                return status.state.rawValue
            }
            return "Managed by \(app.updateManagement.rawValue)"
        }
        guard update == nil else { return "Update available" }
        // Only claim "Up to date" when a source actually answered for this app.
        if store.sources(for: app).isEmpty { return app.hasBuiltInUpdater ? "Check manually" : "No update source" }
        if store.lastChecked(for: app) == nil { return "Not checked yet" }
        if app.catalogRelease != nil { return "No newer catalog version" }
        return "Up to date"
    }

    /// The status line under the card title. A lone update source is already
    /// shown as a badge in the header, so it isn't repeated here.
    private var statusSubtitle: String? {
        guard let update else { return statusDescription }
        if !update.requiresInAppInstallation, store.sources(for: app) == [update.source] { return nil }
        return primaryDescription
    }

    private var primaryDescription: String {
        guard let update else { return statusDescription }
        if case .steamClient = app.vendorUpdateProduct {
            return "Open Steam to update the client on its current channel."
        }
        if app.vendorUpdateProduct == .claude, update.requiresInAppInstallation {
            return "Restart Claude once the update has downloaded."
        }
        if update.source == .catalog, app.updateManagement == .spotify {
            return "Homebrew lists a newer version. Open Spotify to check availability."
        }
        return update.requiresInAppInstallation
            ? "Open \(app.name) to install this update."
            : "Available through \(update.source.rawValue)"
    }

    /// The managed-updater detail, unless it repeats the description above it. Most
    /// externally managed apps report their `updateExplanation` as both.
    static func additionalManagedDetail(_ detail: String?, primaryDescription: String) -> String? {
        guard let detail, detail != primaryDescription else { return nil }
        return detail
    }

    private var statusDescription: String {
        if let exclusion {
            return exclusion.mode == .ignored
                ? "Upkeep will not show updates for this app until you restore them."
                : "This version is skipped. A later release will appear automatically."
        }
        if !failedSources.isEmpty {
            let sources = failedSources.map(\.rawValue).joined(separator: ", ")
            return "\(sources) could not be checked. Upkeep cannot confirm this app is up to date. Review Source details or try Refresh again."
        }
        if let version = app.catalogRelease?.version {
            if app.updateManagement == .spotify {
                return "Homebrew lists \(version)."
            }
            return "Homebrew lists \(version). The developer may have a newer release."
        }
        if case .steamClient = app.vendorUpdateProduct {
            return "Upkeep checks the installed Steam client build against Valve’s release for this channel. Steam manages game downloads separately."
        }
        if app.updateManagement.isExternallyManaged { return app.updateManagement.updateExplanation }
        if store.source(for: app) == nil {
            return app.hasBuiltInUpdater
                ? "This app includes an updater framework, but Upkeep couldn’t find a release feed. Check in the app or with its developer."
                : "No supported update source was detected for this app."
        }
        return "No newer version was reported by the configured update source."
    }

    private var statusIcon: String {
        if let exclusion { return exclusion.mode == .ignored ? "eye.slash.circle.fill" : "forward.end.circle.fill" }
        if update == nil, !failedSources.isEmpty { return "exclamationmark.triangle.fill" }
        if update == nil, app.updateManagement.isExternallyManaged { return "gearshape.2.fill" }
        if update == nil, app.hasBuiltInUpdater { return "arrow.triangle.2.circlepath.circle.fill" }
        return update == nil ? "checkmark.circle.fill" : "arrow.down.circle.fill"
    }

    private var statusColor: Color {
        if exclusion != nil { return .orange }
        if update == nil, !failedSources.isEmpty { return .orange }
        if update == nil, app.updateManagement.isExternallyManaged { return .blue }
        if update == nil, app.hasBuiltInUpdater { return .blue }
        return update == nil ? .green : .accentColor
    }

    private var sourceURL: URL? {
        // The suite already has a download action. In-app installations
        // must not offer a second button that bypasses the updater.
        if update?.source == .catalog || app.updateManagement == .thincast || (update != nil && app.vendorUpdateProduct?.downloadPage != nil)
            || (update?.source == .sparkle && update?.requiresInAppInstallation == true) { return nil }
        if let actionURL = update?.actionURL { return actionURL }
        switch update?.source ?? store.source(for: app) {
        case .catalog: return app.catalogRelease?.page
        case .homebrew:
            guard let token = store.homebrewPackage(for: app)?.token ?? adoptableItem?.caskToken ?? update?.homebrewToken else { return nil }
            return URL(string: "https://formulae.brew.sh/cask/\(token)")
        case .github:
            guard let repository = app.githubRepository else { return nil }
            return URL(string: "https://github.com/\(repository)")
        case .developer:
            return app.vendorUpdateProduct?.downloadPage ?? app.url
        case .sparkle:
            return app.sparkleFeedURL
        case .appStore:
            return URL(string: "macappstore://showUpdatesPage")
        case nil:
            return nil
        }
    }

    private var sourceActionTitle: String {
        switch update?.source ?? store.source(for: app) {
        case .appStore: "Open App Store"
        case .homebrew: "Open Homebrew"
        case .catalog: "View Listing"
        case .developer: sourceURL?.isFileURL == true ? "Open App" : "Open Update Page"
        case .github: update == nil ? "Open GitHub" : "Open Release"
        case .sparkle: update?.actionURL == nil ? "Open Sparkle" : "Open Download"
        case nil: "Open Source"
        }
    }

    private var sourceActionSystemImage: String {
        switch update?.source ?? store.source(for: app) {
        case .appStore: "storefront"
        case .homebrew: "shippingbox"
        case .catalog: "book.closed"
        case .developer: sourceURL?.isFileURL == true ? "arrow.triangle.2.circlepath" : "arrow.up.right.square"
        case .github: "arrow.up.right.square"
        case .sparkle: update?.requiresInAppInstallation == true ? "arrow.down.circle" : "wand.and.stars"
        case nil: "arrow.up.right.square"
        }
    }

    private var sourceNames: String {
        let names = store.sources(for: app).map(\.rawValue).joined(separator: ", ")
        if !names.isEmpty { return names }
        if app.updateManagement.isExternallyManaged { return app.updateManagement.rawValue }
        return app.hasBuiltInUpdater ? "Check manually" : "No source"
    }
    private func detailLabel(_ text: String) -> some View { Text(text).foregroundStyle(.secondary) }
}

@MainActor
private final class AppDetailState: ObservableObject {
    @Published var showsTechnicalDetails = false
    @Published var githubRepositoryEntry = ""
    @Published var isSavingGitHubRepository = false
    @Published var appPendingUninstall: InstalledApp?
}


struct SourceBadge: View {
    let source: UpdateSource
    var body: some View {
        InfoChip(text: source.rawValue, tint: color)
    }
    private var color: Color {
        switch source {
        case .appStore: .blue
        case .developer: .teal
        case .sparkle: .purple
        case .homebrew: .orange
        case .catalog: .teal
        case .github: .primary
        }
    }
}

struct ManagementBadge: View {
    let management: AppUpdateManagement
    var body: some View {
        InfoChip(text: management.rawValue, tint: .teal)
            .help(management.updateExplanation)
    }
}

struct RunningBadge: View {
    var body: some View {
        InfoChip(text: "Running", systemImage: "circle.fill", tint: .green)
            .help("This app is currently running")
            .accessibilityLabel("Running")
    }
}

/// Holds AllAppsView projections across body evaluations. Mutating it does
/// not invalidate the view; keys include every input the projection reads.
@MainActor
final class AllAppsProjection {
    struct Row: Identifiable, Equatable {
        let id: String
        let index: Int
    }

    struct Snapshot {
        let rows: [Row]
        let updateCount: Int
    }

    struct Key: Equatable {
        let destination: SidebarDestination
        let exclusions: UInt64
        let sourceGeneration: UInt64
        let adoptableGeneration: UInt64
        let running: RunningApplications?
        let filter: AppListFilter
        let sortOrder: AppSortOrder
        let ascending: Bool
    }

    private var cache: (key: Key, expiresAt: Date?, snapshot: Snapshot)?
    private var duplicates: (generation: UInt64, ids: Set<String>)?

    func values(for key: Key, expiresAt: Date?, build: () -> Snapshot) -> Snapshot {
        if let cache, cache.key == key, cache.expiresAt.map({ Date() < $0 }) ?? true {
            return cache.snapshot
        }
        let snapshot = build()
        cache = (key, expiresAt, snapshot)
        return snapshot
    }

    /// Bundle IDs shared by more than one installed app.
    func duplicateBundleIDs(in apps: [InstalledApp], generation: UInt64) -> Set<String> {
        if let duplicates, duplicates.generation == generation { return duplicates.ids }
        var seen = Set<String>(), shared = Set<String>()
        for bundleID in apps.lazy.compactMap(\.bundleIdentifier) where !seen.insert(bundleID).inserted {
            shared.insert(bundleID)
        }
        duplicates = (generation, shared)
        return shared
    }
}

private struct AppUninstallConfirmation: ViewModifier {
    @UpkeepStoreReference private var store
    @Binding var app: InstalledApp?

    func body(content: Content) -> some View {
        content.confirmationDialog(
            app.map { "Uninstall \($0.name)?" } ?? "Uninstall App?",
            isPresented: Binding(get: { app != nil }, set: { if !$0 { app = nil } }),
            titleVisibility: .visible,
            presenting: app
        ) { app in
            let isCask = store.uninstallingCask(for: app) != nil
            if !store.appData(for: app).isEmpty {
                Button(isCask ? "Uninstall and Remove Data" : "Move App and Data to Trash", role: .destructive) {
                    Task { await store.uninstallApp(app, removingData: true) }
                }
                Button(isCask ? "Uninstall, Keep Data" : "Move App to Trash, Keep Data", role: .destructive) {
                    Task { await store.uninstallApp(app) }
                }
            } else {
                Button(isCask ? "Uninstall" : "Move to Trash", role: .destructive) {
                    Task { await store.uninstallApp(app) }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { app in
            Text(message(for: app))
        }
    }

    private func message(for app: InstalledApp) -> String {
        if app.isUpkeep {
            return "Upkeep will move itself to the Trash and quit. Settings and data in your Library folder are kept."
        }
        let quit = store.isRunning(app) ? "Upkeep will quit \(app.name) first. " : ""
        let data = store.appData(for: app)
        let dataText = data.isEmpty
            ? "No settings or caches were found in your Library folder."
            : "Its settings and caches in \(AppDataLocator.locationSummary(data)) can also be moved to the Trash, so you can still restore them."
        if let cask = store.uninstallingCask(for: app) {
            return quit + "Homebrew will uninstall the \(cask.token) cask and remove \(app.name). " + dataText
        }
        return quit + "\(app.name) will be moved to the Trash. " + dataText + " macOS may ask for an administrator password."
    }
}

extension View {
    func appUninstallConfirmation(_ app: Binding<InstalledApp?>) -> some View {
        modifier(AppUninstallConfirmation(app: app))
    }
}

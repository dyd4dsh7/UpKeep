import SwiftUI

struct HomebrewView: View {
    @UpkeepStoreReference private var store
    @EnvironmentObject private var settings: AppSettings
    @UpkeepState private var cleanupResult: PackageCleanupResult?
    @UpkeepState private var packagePendingUninstall: HomebrewPackage?

    private struct Options: Equatable {
        let filter: HomebrewFilter
        let order: HomebrewSortOrder
        let ascending: Bool
        let advanced: Bool
    }

    @UpkeepState private var projection = ProjectionCache<InventorySnapshot<HomebrewPackage>, ListProjectionKey<Options>>()

    var body: some View {
        let snapshot = packageSnapshot
        let packages = snapshot.items
        let brewURL = HomebrewClient.brewURL
        PackageCleanupContainer(result: $cleanupResult, contentIdentity: snapshot.ids) {
            if brewURL == nil {
                WorkspaceEmptyState(title: "Homebrew not installed", systemImage: "terminal",
                                    description: Text("Install Homebrew to manage packages here.")) {
                    if let url = URL(string: "https://brew.sh") {
                        Link("Get Homebrew at brew.sh", destination: url)
                    }
                }
                    .upkeepStateTransition()
            } else if packages.isEmpty, store.homebrewPackages.isEmpty,
                      store.isScanning || store.isWorking(.homebrewInventoryScan) {
                WorkspaceScanningState(title: "Checking Homebrew…",
                                       detail: "Installed packages appear here when the check finishes.")
                    .upkeepStateTransition()
            } else if packages.isEmpty {
                let filtered = store.homebrewFilter != .all
                WorkspaceEmptyState(filtered ? "No matching packages" : "No packages to show",
                    systemImage: "shippingbox",
                    description: Text(filtered ? "Clear the filter to see all packages."
                        : store.homebrewPackages.isEmpty ? "Check for updates to refresh your Homebrew inventory."
                        : "Switch to Advanced view to see dependencies."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                packageList(packages)
                    .upkeepStateTransition()
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            let count = WorkspaceSummary.count(packages.count, "package", "packages")
            let updates = WorkspaceSummary.count(snapshot.updateCount, "update", "updates")
            WorkspaceSummary(title: "Homebrew",
                detail: store.homebrewFilter == .all ? "\(count) · \(updates)"
                    : "\(store.homebrewFilter.rawValue) · \(count)",
                systemImage: "shippingbox") {
                if store.homebrewFilter != .all {
                    Button("Clear Filter") { store.homebrewFilter = .all }
                } else if snapshot.updateCount > 0 {
                    Button("Show Updates") { store.homebrewFilter = .updates }
                }
            }
        }
        .onChange(of: settings.sidebarViewMode, initial: true) { _, _ in normalizeBasicFilter() }
        .onChange(of: snapshot.ids, initial: true) { _, ids in
            if store.needsReselection(store.selectedPackageID, in: ids), store.selectedPackageID != ids.first {
                store.selectedPackageID = ids.first
            }
        }
        .toolbar { packageToolbar(brewURL: brewURL) }
        .homebrewUninstallConfirmation($packagePendingUninstall)
    }

    @ToolbarContentBuilder private func packageToolbar(brewURL: URL?) -> some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            PackageCleanupMenu(
                targets: brewURL.map { [PackageCleanupTarget(kind: .homebrew, executablePath: $0.path)] } ?? [],
                result: $cleanupResult
            )
        }
        upkeepToolbarSpacer()
        ToolbarItemGroup(placement: .primaryAction) {
            homebrewSortMenu
            homebrewFilterMenu
        }
        upkeepToolbarSpacer()
        ToolbarItem(placement: .primaryAction) {
            ScanToolbarButton()
        }
    }

    private var homebrewSortMenu: some View {
        Menu {
            Section("Sort") {
                homebrewSortButton("Default", order: .recommended)
                homebrewSortButton("Name: A–Z", order: .name)
                homebrewSortButton("Name: Z–A", order: .name, ascending: false)
                homebrewSortButton("Installed Version", order: .installedVersion)
                homebrewSortButton("Available Version", order: .availableVersion)
                homebrewSortButton("Package Type", order: .kind)
            }
        } label: {
            ListControlLabel(
                systemImage: "list.bullet",
                isActive: store.homebrewSortOrder != .recommended
            )
        }
        .menuIndicator(.hidden)
        .toolbarControlLabel("Sort Homebrew packages")
    }

    private var homebrewFilterMenu: some View {
        Menu {
            Section("Filter") {
                ForEach(visibleHomebrewFilters) { filter in
                    Button {
                        store.homebrewFilter = filter
                    } label: {
                        MenuSelectionLabel(title: filter.rawValue, isSelected: store.homebrewFilter == filter)
                    }
                }
            }
        } label: {
            ListControlLabel(
                systemImage: "line.3.horizontal.decrease",
                isActive: store.homebrewFilter != .all
            )
        }
        .menuIndicator(.hidden)
        .toolbarControlLabel("Filter Homebrew packages")
    }

    private func homebrewSortButton(
        _ title: String,
        order: HomebrewSortOrder,
        ascending: Bool = true
    ) -> some View {
        Button {
            store.homebrewSortOrder = order
            store.homebrewSortAscending = ascending
        } label: {
            MenuSelectionLabel(
                title: title,
                isSelected: store.homebrewSortOrder == order &&
                    (order == .recommended || store.homebrewSortAscending == ascending)
            )
        }
    }

    private func packageList(_ packages: [HomebrewPackage]) -> some View {
        List(packages, selection: $store.navigation.selectedPackageID) { package in
            PackageRow(
                store: store,
                package: package,
                isSelected: package.id == store.selectedPackageID,
                isRefreshing: store.isRefreshing(package),
                isUnmapped: store.isUnmapped(package),
                exclusion: store.exclusion(for: package),
                isWorking: store.isWorking(.homebrewPackage(package.id)),
                requestUninstall: { store.reviewRemoval(of: package, confirmation: $packagePendingUninstall) }
            )
            .equatable()
            .tag(package.id)
        }
        .upkeepContentList()
        .id(store.homebrewFilter)
    }

    private var packageSnapshot: InventorySnapshot<HomebrewPackage> {
        let options = Options(filter: store.homebrewFilter, order: store.homebrewSortOrder,
                              ascending: store.homebrewSortAscending, advanced: settings.sidebarViewMode == .advanced)
        let key = ListProjectionKey(generation: store.library.applicationSourceGeneration,
            exclusions: settings.exclusionCacheRevision, query: store.searchText, filter: options)
        return projection.values(for: key, expiresAt: settings.nextExclusionExpiration) {
            let packages = store.filteredHomebrewPackages
            var visible = options.advanced ? packages : packages.filter { !$0.isDependency }
            visible.sort { left, right in
                let comparison: ComparisonResult
                switch options.order {
                case .recommended:
                    if left.isOutdated != right.isOutdated { return left.isOutdated }
                    comparison = left.displayName.localizedStandardCompare(right.displayName)
                case .name:
                    comparison = left.displayName.localizedStandardCompare(right.displayName)
                case .installedVersion:
                    comparison = VersionComparator.compare(left.installedVersion, right.installedVersion)
                case .availableVersion:
                    comparison = VersionComparator.compare(left.currentVersion, right.currentVersion)
                case .kind:
                    comparison = left.kind.rawValue.localizedStandardCompare(right.kind.rawValue)
                }
                return options.ascending ? comparison == .orderedAscending : comparison == .orderedDescending
            }
            return InventorySnapshot(visible) { $0.isOutdated && !store.isExcluded($0) }
        }
    }

    private var visibleHomebrewFilters: [HomebrewFilter] {
        HomebrewFilter.allCases.filter {
            settings.sidebarViewMode == .advanced || !$0.requiresAdvancedView
        }
    }

    private func normalizeBasicFilter() {
        if settings.sidebarViewMode == .basic, store.homebrewFilter.requiresAdvancedView {
            store.homebrewFilter = .all
        }
    }
}

private struct PackageRow: View, Equatable {
    let store: UpkeepStore
    let package: HomebrewPackage
    let isSelected: Bool
    let isRefreshing: Bool
    let isUnmapped: Bool
    let exclusion: UpdateExclusion?
    let isWorking: Bool
    let requestUninstall: () -> Void

    nonisolated static func == (left: Self, right: Self) -> Bool {
        left.package == right.package
            && left.isSelected == right.isSelected
            && left.isRefreshing == right.isRefreshing
            && left.isUnmapped == right.isUnmapped
            && left.exclusion == right.exclusion
            && left.isWorking == right.isWorking
    }

    var body: some View {
        StandardItemRow(isSelected: isSelected) {
            PackageSourceIcon(name: "homebrew", size: 36)
        } content: {
            ItemIdentityView(
                title: package.displayName,
                detail: rowDetail,
                prereleaseChannel: package.prereleaseChannel,
                prereleaseIsInstalled: package.prereleaseIsInstalled,
                cveItem: CVEInventoryItem(package)
            )
        } accessories: {
            if isRefreshing {
                RefreshingIndicator(itemName: package.displayName)
            }
            if package.isPinned {
                Image(systemName: "pin.fill")
                    .foregroundStyle(.blue)
                    .help("Pinned with brew pin. Homebrew and Upkeep leave it at \(package.installedVersion).")
                    .accessibilityLabel("Pinned")
            }
            if isUnmapped {
                Image(systemName: "questionmark.diamond.fill")
                    .foregroundStyle(.orange)
                    .help(package.appArtifactNames.isEmpty
                        ? "Homebrew lists this cask without a matching app bundle."
                        : "Homebrew has an installation record, but Upkeep couldn’t find the expected app.")
                    .accessibilityLabel("Unmapped Homebrew cask")
            }
            UpdateVersionAccessory(
                currentVersion: package.installedVersion,
                availableVersion: package.currentVersion,
                showsUpdate: package.isOutdated,
                exclusion: exclusion
            )
            if package.isOutdated && exclusion == nil {
                Button { Task { await store.updatePackage(package) } } label: {
                    WorkingActionLabel(
                        isWorking: isWorking,
                        idleTitle: "Update",
                        phase: store.updatePhase(for: .homebrewPackage(package.id))
                    )
                }
                    .listRowPrimaryAction()
                    .disabled(isWorking)
            } else {
                ListActionPlaceholder()
            }
        }
        .contextMenu {
            Button("Refresh") { Task { await store.refresh(package) } }
                .disabled(isRefreshing)
            Divider()
            if let exclusion {
                Button("Restore Updates") { store.restore(exclusion) }
            } else {
                if package.isOutdated {
                    Button("Update") { Task { await store.updatePackage(package) } }
                        .disabled(isWorking)
                    Divider()
                }
                UpdateExclusionOptions(
                    skipTitle: "Skip Version \(package.currentVersion)",
                    ignoreTitle: "Ignore \(package.displayName) Indefinitely",
                    skip: { store.skip(package) }, ignore: { store.ignore(package) },
                    skipFor: { store.skip(package, duration: $0) },
                    ignoreFor: { store.ignore(package, duration: $0) }
                )
            }
            if package.kind == .formula {
                Button(package.isPinned ? "Unpin" : "Pin Version \(package.installedVersion)") {
                    Task { await store.setPinned(package, !package.isPinned) }
                }
                .disabled(isWorking)
            }
            Divider()
            Button("Uninstall…", role: .destructive, action: requestUninstall)
                .disabled(isWorking)
        }
    }

    private var rowDetail: String {
        var details = [package.kind.rawValue]
        if package.isRevisionUpdate { details.append("Rebuild update") }
        if package.isOutdated && package.isVersionRollback { details.append("Older version") }
        if package.isDependency { details.append("Dependency") }
        if package.isPinned { details.append("Pinned") }
        // The description leads so a narrow list still shows it.
        if let description = store.itemDescription(for: package) {
            details.insert(description, at: 0)
        } else if package.kind == .cask {
            details.append("May require password")
        }
        if isUnmapped, !package.appArtifactNames.isEmpty { details.insert("App not found", at: 0) }
        if package.isCommandLineCask { details.insert("Command line", at: 0) }
        return details.joined(separator: " · ")
    }

}

struct PackageDetail: View {
    @UpkeepStoreReference private var store
    @EnvironmentObject private var settings: AppSettings
    @UpkeepState private var packagePendingUninstall: HomebrewPackage?
    @State private var releaseNotes = LoadedReleaseNotes()
    let package: HomebrewPackage?

    private func releaseNotesKey(_ package: HomebrewPackage) -> String {
        "\(package.id)|\(package.isOutdated ? package.currentVersion : package.installedVersion)"
    }

    var body: some View {
        if let package {
            let installedApp = store.homebrewPackageApp(for: package)
            InfoPanel {
                    InfoPanelHeader(
                        title: package.displayName,
                        subtitle: store.itemDescription(for: package),
                        status: ItemCheckStatus(isRefreshing: store.isRefreshing(package),
                                                lastChecked: store.lastChecked(for: package))
                    ) {
                        // A cask shows the app it installs; formulae show Homebrew.
                        if let app = installedApp {
                            AppIcon(app: app, size: InfoPanelHeader<EmptyView, EmptyView>.iconSize)
                        } else {
                            PackageSourceIcon(name: "homebrew", size: InfoPanelHeader<EmptyView, EmptyView>.iconSize)
                        }
                    } facts: {
                        InspectorVersionChip(current: package.installedVersion,
                                             latest: package.isOutdated ? package.currentVersion : nil)
                        InfoChip(text: package.kind.rawValue, tint: .orange)
                        if package.isCommandLineCask { InfoChip(text: "Command line") }
                        if installedApp == nil, !package.appArtifactNames.isEmpty {
                            InfoChip(text: "App not found", systemImage: "questionmark.diamond.fill", tint: .orange)
                        }
                        if package.isDependency { InfoChip(text: "Dependency") }
                        if package.isPinned {
                            InfoChip(text: "Pinned", systemImage: "pin.fill", tint: .blue)
                                .help(VersionComparator.isNewer(package.currentVersion, than: package.installedVersion)
                                      ? "Version \(package.currentVersion) is available. Unpin to update."
                                      : "brew upgrade leaves this formula at its installed version.")
                        }
                        if let channel = package.prereleaseChannel {
                            PrereleaseBadge(channel: channel, isInstalled: package.prereleaseIsInstalled, isChip: true)
                        }
                    }
                } content: {
                    CVESecuritySummary(item: CVEInventoryItem(package))
                    if package.isOutdated {
                        updateCard(package)
                        HomebrewImpactView(library: store.library, package: package)
                            .id(package.id)
                    }
                    if let notes = releaseNotes.notes(for: releaseNotesKey(package)) {
                        PackageReleaseNotesSection(notes: notes)
                    }
                    detailCard(package)
                    uninstallButton(package)
                    if settings.sidebarViewMode == .advanced {
                        DisclosureGroup("Version options") {
                            versionSupport(package).padding(.top, 8)
                        }
                    }
                    if settings.sidebarViewMode == .advanced, !package.dependencies.isEmpty {
                        DisclosureGroup("Dependencies (\(package.dependencies.count))") {
                            FlowLayout(spacing: 7) {
                                ForEach(package.dependencies, id: \.self) { Text($0).font(.caption).padding(7).background(.quaternary, in: RoundedRectangle(cornerRadius: 6)) }
                            }
                        }
                    }
                    if let app = installedApp {
                        AppInspectionSections(app: app, includeSize: false) { _ in EmptyView() }
                            .id(app)
                    } else {
                        PackageSecurityExplanation(manager: "Homebrew")
                    }
                }
            .homebrewUninstallConfirmation($packagePendingUninstall)
            .task(id: releaseNotesKey(package)) {
                let key = releaseNotesKey(package)
                let notes = await store.releaseNotes(for: package)
                guard !Task.isCancelled else { return }
                releaseNotes = LoadedReleaseNotes(key: key, notes: notes)
            }
        } else {
            WorkspaceEmptyState("Select a package", systemImage: "shippingbox")
        }
    }

    private func updateCard(_ package: HomebrewPackage) -> some View {
        let isUpdating = store.isWorking(.homebrewPackage(package.id))
        let phase = store.updatePhase(for: .homebrewPackage(package.id))
        return InspectorUpdateStatusCard(
            title: phase?.title ?? (isUpdating ? "Updating…" : "Update available"),
            subtitle: isUpdating
                ? "Preparing and running Homebrew"
                : (package.kind == .cask
                    ? "May require administrator password in Terminal"
                    : "Available through Homebrew"),
            systemImage: isUpdating ? "arrow.triangle.2.circlepath.circle.fill" : "arrow.down.circle.fill"
        ) {
            if let exclusion = store.exclusion(for: package) {
                Label(exclusion.mode.rawValue, systemImage: exclusion.mode == .ignored ? "eye.slash" : "forward.end")
                    .foregroundStyle(.orange)
                Button("Restore Updates") { store.restore(exclusion) }
                    .buttonStyle(.borderedProminent)
            } else {
                Button { Task { await store.updatePackage(package) } } label: {
                    WorkingActionLabel(isWorking: isUpdating, idleTitle: "Update", phase: phase)
                }
                    .buttonStyle(.borderedProminent)
                    .disabled(isUpdating || phase != nil)
            }
        } options: {
            Button("Refresh") { Task { await store.refresh(package) } }
                .disabled(isUpdating || store.isWorking(.homebrewRefresh(package.id)))
            Divider()
            if let exclusion = store.exclusion(for: package) {
                Button("Restore Updates") { store.restore(exclusion) }
            } else {
                UpdateExclusionOptions(
                    skipTitle: "Skip Version \(package.currentVersion)",
                    ignoreTitle: "Ignore \(package.displayName) Indefinitely",
                    skip: { store.skip(package) }, ignore: { store.ignore(package) },
                    skipFor: { store.skip(package, duration: $0) },
                    ignoreFor: { store.ignore(package, duration: $0) }
                )
            }
            if package.kind == .formula {
                Button("Pin Version \(package.installedVersion)") { Task { await store.setPinned(package, true) } }
                    .disabled(isUpdating)
            }
            Divider()
            Button("Uninstall…", role: .destructive) { store.reviewRemoval(of: package, confirmation: $packagePendingUninstall) }
                .disabled(isUpdating)
        }
    }

    private func uninstallButton(_ package: HomebrewPackage) -> some View {
        let isWorking = store.isWorking(.homebrewPackage(package.id))
        return HStack {
            if package.kind == .formula {
                Button { Task { await store.setPinned(package, !package.isPinned) } } label: {
                    Label(package.isPinned ? "Unpin" : "Pin Version", systemImage: package.isPinned ? "pin.slash" : "pin")
                }
                .buttonStyle(.bordered)
                .disabled(isWorking)
                .help(package.isPinned
                      ? "Let Homebrew and Upkeep update \(package.token) again"
                      : "Keep \(package.token) at \(package.installedVersion); brew upgrade will skip it")
            }
            Spacer(minLength: 0)
            Button(role: .destructive) { store.reviewRemoval(of: package, confirmation: $packagePendingUninstall) } label: {
                Label {
                    WorkingActionLabel(isWorking: isWorking, idleTitle: "Uninstall", workingTitle: "Uninstalling…")
                } icon: {
                    Image(systemName: "trash")
                }
            }
            .buttonStyle(.bordered)
            .tint(.red)
            .disabled(isWorking)
            .help("Uninstall \(package.token) with Homebrew")
        }
    }

    private func detailCard(_ package: HomebrewPackage) -> some View {
        InspectorSection(title: "Package information") {
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 10) {
                GridRow { label("Token"); Text(package.token).textSelection(.enabled) }
                GridRow { label("Install Type"); Text(package.isDependency ? "\(package.kind.rawValue) · Dependency" : package.kind.rawValue) }
                GridRow { label("Installed"); Text(package.installedVersion).monospacedDigit() }
                GridRow { label("Latest"); Text(package.currentVersion).monospacedDigit() }

                if let license = package.license { GridRow { label("License"); Text(license) } }
                if let homepage = package.homepage { GridRow { label("Homepage"); Link(homepage.host() ?? homepage.absoluteString, destination: homepage) } }
            }
        }
    }

    private func versionSupport(_ package: HomebrewPackage) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Version Selection").font(.headline)
            if package.kind == .formula {
                Text("Homebrew exposes supported older releases as separately named versioned formulae, such as python@3.13. Select that formula from the package list to install or update it.")
            } else {
                Text("Homebrew casks normally expose only the current release, so historical cask installation is unavailable unless the cask itself is versioned.")
            }
        }
        .font(.callout).foregroundStyle(.secondary)
        .padding(16).background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))
    }

    private func label(_ text: String) -> some View { Text(text).foregroundStyle(.secondary) }
}

private extension UpkeepStore {
    func reviewRemoval(of package: HomebrewPackage, confirmation: Binding<HomebrewPackage?>) {
        if package.kind == .cask, let app = homebrewPackageApp(for: package) {
            navigation.pendingUninstall = AppRemovalTarget(app: app, package: package)
        } else {
            confirmation.wrappedValue = package
        }
    }
}

private struct HomebrewUninstallConfirmation: ViewModifier {
    @UpkeepStoreReference private var store
    @Binding var package: HomebrewPackage?

    func body(content: Content) -> some View {
        content.confirmationDialog(
            package.map { "Uninstall \($0.displayName)?" } ?? "Uninstall Package?",
            isPresented: Binding(get: { package != nil }, set: { if !$0 { package = nil } }),
            titleVisibility: .visible,
            presenting: package
        ) { package in
            Button("Uninstall", role: .destructive) {
                Task { await store.uninstallHomebrewPackage(package) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { package in
            Text(message(for: package))
        }
    }

    private func message(for package: HomebrewPackage) -> String {
        var parts = ["Homebrew will uninstall the \(package.token) \(package.kind == .cask ? "cask" : "formula")."]
        if let app = store.homebrewPackageApp(for: package) {
            parts.append("This removes \(app.name)\(store.isRunning(app) ? ", which Upkeep will quit first" : "").")
        }
        let dependents = store.homebrewDependents(of: package)
        if !dependents.isEmpty {
            parts.append("\(dependents.map(\.displayName).formatted()) \(dependents.count == 1 ? "depends" : "depend") on it, so Homebrew may refuse.")
        }
        if package.kind == .cask {
            parts.append("Homebrew may ask for an administrator password in Terminal. Its scripts can remove files outside Trash.")
        }
        return parts.joined(separator: " ")
    }
}

extension View {
    func homebrewUninstallConfirmation(_ package: Binding<HomebrewPackage?>) -> some View {
        modifier(HomebrewUninstallConfirmation(package: package))
    }
}

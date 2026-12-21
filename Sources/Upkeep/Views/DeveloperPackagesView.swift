import AppKit
import SwiftUI

struct DeveloperPackagesView: View {
    @UpkeepStoreReference private var store
    @UpkeepState private var cleanupResult: PackageCleanupResult?

    private struct Snapshot {
        let list: InventorySnapshot<DeveloperPackage>
        let repeatedNames: Set<String>
    }

    @UpkeepState private var projection = ProjectionCache<Snapshot, ListProjectionKey<DeveloperListFilterKey>>()
    @UpkeepState private var compactHeader = false
    @UpkeepState private var cleanupProjection = ListProjectionCache<PackageCleanupTarget, CleanupKey>()

    private struct CleanupKey: Equatable {
        let generation: UInt64
        let managers: [DeveloperPackageManager]
    }

    var body: some View {
        let snapshot = packageSnapshot
        let packages = snapshot.list.items
        let filtered = store.developerManagerFilter != .all
        PackageCleanupContainer(result: $cleanupResult, contentIdentity: snapshot.list.ids) {
            if packages.isEmpty, store.developerPackages.isEmpty, store.isScanning || store.isDeveloperScanRunning {
                WorkspaceScanningState(title: "Checking developer packages…",
                                       detail: "Packages appear here when the check finishes.")
                    .upkeepStateTransition()
            } else if packages.isEmpty {
                let currentHidden = !store.settings.showCurrentDeveloperPackages && !store.developerPackages.isEmpty
                WorkspaceEmptyState(
                    filtered ? "No matching packages" : currentHidden ? "No outdated packages" : "No packages found",
                    systemImage: filtered ? "line.3.horizontal.decrease.circle" : "curlybraces.square",
                    description: Text(filtered ? "Clear the filter to see all managers."
                        : currentHidden ? "Up-to-date packages are hidden in Settings."
                        : "Installed package managers are checked automatically.")
                ).frame(maxWidth: .infinity, maxHeight: .infinity)
                    .upkeepStateTransition()
            } else {
                packageList(snapshot)
                    .upkeepStateTransition()
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            let count = WorkspaceSummary.count(packages.count, "package", "packages")
            let updates = WorkspaceSummary.count(snapshot.list.updateCount, "update", "updates")
            let manager = store.developerManagerFilter.title
            let scope = compactHeader ? "\(manager) · \(count)" : "\(manager) · \(count) · \(updates)"
            WorkspaceSummary(title: filtered && compactHeader ? "Developer" : "Developer Packages",
                detail: filtered ? scope : "\(count) · \(updates) available",
                systemImage: "curlybraces.square") {
                if filtered {
                    Button("Clear Filter") { store.developerManagerFilter = .all }
                }
            }
        }
        .onGeometryChange(for: Bool.self) { $0.size.width < 495 } action: { compactHeader = $0 }
        .onChange(of: snapshot.list.ids, initial: true) { _, ids in
            if store.needsReselection(store.selectedDeveloperPackageID, in: ids), store.selectedDeveloperPackageID != ids.first {
                store.selectedDeveloperPackageID = ids.first
            }
        }
        .toolbar { packageToolbar }
    }

    @ToolbarContentBuilder private var packageToolbar: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            PackageCleanupMenu(targets: developerCleanupTargets, result: $cleanupResult)
        }
        upkeepToolbarSpacer()
        ToolbarItem(placement: .primaryAction) {
            Menu {
                ForEach(developerFilters, id: \.self) { filter in
                    Button {
                        store.developerManagerFilter = filter
                    } label: {
                        if filter == store.developerManagerFilter {
                            Label(filter.title, systemImage: "checkmark")
                        } else {
                            Text(filter.title)
                        }
                    }
                }
            } label: {
                Label(store.developerManagerFilter.title, systemImage: "line.3.horizontal.decrease.circle")
                    .lineLimit(1)
            }
            .fixedSize()
            .toolbarControlLabel("Filter developer packages")
        }
        upkeepToolbarSpacer()
        ToolbarItem(placement: .primaryAction) {
            Menu {
                Button("Check All Managers") { Task { await store.scanDeveloperPackages(manager: nil) } }
                Divider()
                let javaScriptManagers = store.installedDeveloperManagers.filter(\.belongsToJavaScriptEcosystem)
                if !javaScriptManagers.isEmpty {
                    Button("Check JavaScript") {
                        Task {
                            for manager in javaScriptManagers { await store.scanDeveloperPackages(manager: manager) }
                        }
                    }
                }
                ForEach(store.installedDeveloperManagers.filter { !$0.belongsToJavaScriptEcosystem }) { manager in
                    Button("Check \(manager.rawValue)") { Task { await store.scanDeveloperPackages(manager: manager) } }
                }
            } label: {
                WorkingToolbarLabel(
                    title: "Check Packages",
                    systemImage: "arrow.clockwise",
                    isWorking: isCheckingDeveloperPackages
                )
            }
            .toolbarControlLabel("Check developer packages")
            .disabled(isCheckingDeveloperPackages)
        }
    }

    private var developerCleanupTargets: [PackageCleanupTarget] {
        let key = CleanupKey(generation: store.library.developerGeneration, managers: store.installedDeveloperManagers)
        return cleanupProjection.values(for: key) {
            PackageCleanupTarget.available(homebrewURL: nil, installedManagers: key.managers, packages: store.developerPackages)
        }
    }

    private func packageList(_ snapshot: Snapshot) -> some View {
        let packages = snapshot.list.items
        return List(packages, selection: $store.navigation.selectedDeveloperPackageID) { package in
            DeveloperPackageRow(
                store: store,
                package: package,
                description: store.itemDescription(for: package),
                isRepeatedName: snapshot.repeatedNames.contains(package.name),
                isSelected: package.id == store.selectedDeveloperPackageID,
                isRefreshing: store.isRefreshing(package),
                exclusion: store.exclusion(for: package),
                isWorking: store.isWorking(.developerPackage(package.id))
            )
            .equatable()
            .tag(package.id)
        }
        .upkeepContentList()
        // Keep selection in navigation, but give each scope its own native
        // table. Expanding a filtered list in place re-enters row sizing.
        .id(store.developerManagerFilter)
        .task(id: snapshot.list.ids) { await store.loadDescriptions(for: packages) }
    }

    private var packageSnapshot: Snapshot {
        let filter = DeveloperListFilterKey(manager: store.developerManagerFilter,
                                            showCurrent: store.settings.showCurrentDeveloperPackages)
        let key = ListProjectionKey(generation: store.library.developerGeneration,
            exclusions: store.settings.exclusionCacheRevision, query: store.searchText, filter: filter)
        return projection.values(for: key, expiresAt: store.settings.nextExclusionExpiration) {
            let packages = store.filteredDeveloperPackages.sorted { left, right in
                if left.isOutdated != right.isOutdated { return left.isOutdated }
                let nameOrder = left.name.localizedStandardCompare(right.name)
                if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
                return (left.installationContext ?? left.executablePath)
                    .localizedStandardCompare(right.installationContext ?? right.executablePath) == .orderedAscending
            }
            return Snapshot(list: InventorySnapshot(packages) { $0.isOutdated && !store.isExcluded($0) },
                            repeatedNames: DeveloperPackageRow.repeatedNames(in: packages))
        }
    }

    private var isCheckingDeveloperPackages: Bool {
        store.isDeveloperScanRunning
    }

    private var developerFilters: [DeveloperManagerFilter] {
        var filters: [DeveloperManagerFilter] = [.all]
        if store.installedDeveloperManagers.contains(where: \.belongsToJavaScriptEcosystem) {
            filters.append(.javaScript)
        }
        filters.append(contentsOf: store.installedDeveloperManagers
            .filter { !$0.belongsToJavaScriptEcosystem }
            .map(DeveloperManagerFilter.manager))
        return filters
    }
}

struct PackageManagerIcon: View {
    let manager: DeveloperPackageManager
    var size: CGFloat = 36

    var body: some View {
        PackageSourceIcon(name: manager.assetName, size: size)
            .accessibilityLabel(manager.rawValue)
    }
}

struct PackageSourceIcon: View {
    @Environment(\.colorScheme) private var colorScheme
    let name: String
    let size: CGFloat

    private var systemImage: String {
        switch name {
        case "node", "bun", "deno", "npm", "pnpm", "yarn", "volta", "fnm": "curlybraces.square.fill"
        case "python", "pipx", "uv": "terminal.fill"
        case "cargo", "rustup": "gearshape.fill"
        case "vscode": "chevron.left.forwardslash.chevron.right"
        case "github": "point.3.connected.trianglepath.dotted"
        case "rubygems": "diamond.fill"
        case "android": "smartphone"
        default: "shippingbox.fill"
        }
    }

    var body: some View {
        Group {
            if let logo = ThirdPartyLogo.image(named: name, in: colorScheme) {
                Image(nsImage: logo).resizable().scaledToFit()
            } else {
                Image(systemName: systemImage)
                    .resizable().scaledToFit().padding(size * 0.2)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

func openDeveloperPackageFolder(_ package: DeveloperPackage) {
    let folderURL = URL(fileURLWithPath: package.executablePath)
        .deletingLastPathComponent()
        .standardizedFileURL
    NSWorkspace.shared.open(folderURL)
}

struct DeveloperPackageRow: View, Equatable {
    let store: UpkeepStore
    let package: DeveloperPackage
    let description: String?
    let isRepeatedName: Bool
    let isSelected: Bool
    let isRefreshing: Bool
    let exclusion: UpdateExclusion?
    let isWorking: Bool

    static func repeatedNames(in packages: [DeveloperPackage]) -> Set<String> {
        var seen = Set<String>(), repeated = Set<String>()
        for package in packages where !seen.insert(package.name).inserted { repeated.insert(package.name) }
        return repeated
    }

    nonisolated static func == (left: Self, right: Self) -> Bool {
        left.package == right.package
            && left.description == right.description
            && left.isRepeatedName == right.isRepeatedName
            && left.isSelected == right.isSelected
            && left.isRefreshing == right.isRefreshing
            && left.exclusion == right.exclusion
            && left.isWorking == right.isWorking
    }

    var body: some View {
        StandardItemRow(isSelected: isSelected) {
            PackageManagerIcon(manager: package.manager)
        } content: {
            ItemIdentityView(
                title: package.manager == .androidSDK
                    ? package.name.replacingOccurrences(of: "Android SDK ", with: "", options: .anchored)
                    : package.name,
                detail: rowDetail,
                prereleaseChannel: package.prereleaseChannel,
                prereleaseIsInstalled: package.prereleaseIsInstalled,
                cveItem: CVEInventoryItem(package)
            )
        } accessories: {
            if isRefreshing {
                RefreshingIndicator(itemName: package.name)
            }
            UpdateVersionAccessory(
                currentVersion: package.currentVersion,
                availableVersion: package.latestVersion,
                showsUpdate: package.isOutdated,
                exclusion: exclusion
            )
            if package.isOutdated && exclusion == nil {
                Button { Task { await store.updateDeveloperPackage(package) } } label: {
                    WorkingActionLabel(
                        isWorking: isWorking,
                        idleTitle: package.canUpdateAutomatically ? "Update" : "View Update",
                        phase: store.updatePhase(for: .developerPackage(package.id))
                    )
                }
                    .listRowPrimaryAction()
                    .disabled(isWorking)
            } else {
                ListActionPlaceholder()
            }
        }
        .contentShape(Rectangle())
        .contextMenu {
            Button("Refresh") { Task { await store.refresh(package) } }
                .disabled(isRefreshing)
            Button("Open Folder") { openDeveloperPackageFolder(package) }
            Divider()
            if let exclusion {
                Button("Restore Updates") { store.restore(exclusion) }
            } else {
                if package.isOutdated {
                    Button(package.canUpdateAutomatically ? "Update" : "View Update") { Task { await store.updateDeveloperPackage(package) } }
                        .disabled(isWorking)
                    Divider()
                }
                UpdateExclusionOptions(
                    skipTitle: "Skip Version \(package.latestVersion)",
                    ignoreTitle: "Ignore \(package.name) Indefinitely",
                    skip: { store.skip(package) }, ignore: { store.ignore(package) },
                    skipFor: { store.skip(package, duration: $0) },
                    ignoreFor: { store.ignore(package, duration: $0) }
                )
            }
        }
    }

    /// The description comes first so a narrow list still shows it. Repeated
    /// names, such as one Node.js per nvm version, keep the label that tells
    /// them apart.
    private var rowDetail: String {
        Self.rowDetail(for: package, description: description, isRepeatedName: isRepeatedName)
    }

    static func rowDetail(for package: DeveloperPackage, description: String?, isRepeatedName: Bool) -> String {
        if package.manager == .rubyGems, let context = package.installationLabel,
           !package.canUpdateAutomatically || isRepeatedName {
            return context
        }
        if package.manager == .androidSDK { return package.managerLabel }
        let folder = URL(fileURLWithPath: package.executablePath).deletingLastPathComponent().path
        let parts: [String?]
        switch (description, isRepeatedName, package.installationLabel) {
        case let (_, true, context?):
            parts = [package.manager.rawValue, context]
        case let (description?, true, nil):
            parts = [description, folder]
        case let (description?, false, _):
            parts = [description, package.manager.rawValue]
        case (nil, _, _):
            parts = [package.manager.rawValue, package.installationLabel ?? folder]
        }
        return parts.compactMap { $0 }.joined(separator: " · ")
    }

}

struct DeveloperPackageDetail: View {
    @UpkeepStoreReference private var store
    let package: DeveloperPackage?

    var body: some View {
        if let package {
            DeveloperPackageDetailContent(package: package)
        } else {
            WorkspaceEmptyState("Select a package", systemImage: "shippingbox")
        }
    }
}

private struct DeveloperPackageDetailContent: View {
    @UpkeepStoreReference private var store
    @StateObject private var detailState = DeveloperPackageDetailState()
    @State private var releaseNotes = LoadedReleaseNotes()
    let package: DeveloperPackage

    private var releaseNotesKey: String {
        "\(package.id)|\(package.isOutdated ? package.latestVersion : package.currentVersion)"
    }

    var body: some View {
        InfoPanel {
                    InfoPanelHeader(
                        title: package.name,
                        subtitle: store.itemDescription(for: package) ?? package.manager.packageLabel,
                        status: ItemCheckStatus(isRefreshing: store.isRefreshing(package),
                                                lastChecked: store.lastChecked(for: package))
                    ) {
                        PackageManagerIcon(manager: package.manager, size: InfoPanelHeader<EmptyView, EmptyView>.iconSize)
                    } facts: {
                        InspectorVersionChip(current: package.currentVersion,
                                             latest: package.isOutdated ? package.latestVersion : nil)
                        InfoChip(text: package.manager.rawValue)
                        if let context = package.installationLabel { InfoChip(text: context) }
                        if let channel = package.prereleaseChannel {
                            PrereleaseBadge(channel: channel, isInstalled: package.prereleaseIsInstalled, isChip: true)
                        }
                    }
                } content: {
                CVESecuritySummary(item: CVEInventoryItem(package))
                if package.isOutdated { updateCard }
                if let notes = releaseNotes.notes(for: releaseNotesKey) {
                    PackageReleaseNotesSection(notes: notes)
                }

                InspectorSection(title: "Installation") {
                    Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 12) {
                        GridRow { label("Installed"); Text(package.currentVersion).monospacedDigit() }
                        if package.manager != .rubyGems || package.canUpdateAutomatically {
                            GridRow { label("Latest"); Text(package.latestVersion).monospacedDigit().foregroundStyle(package.isOutdated ? .blue : .primary) }
                        }
                        GridRow { label("Manager"); Text(package.manager.rawValue) }
                        if let context = package.installationLabel { GridRow { label("Installation"); Text(context) } }
                        GridRow { label("Executable"); Text(package.executablePath).lineLimit(2).textSelection(.enabled) }
                        if let homepage = package.manager.homepage { GridRow { label("Registry"); Link(homepage.host() ?? homepage.absoluteString, destination: packageURL ?? homepage) } }
                    }
                }

                RelatedInstallations(package: package)
                actionGrid

                if package.canUpdateAutomatically && package.manager != .androidSDK {
                    DisclosureGroup("Install a specific version") {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Choose a release to install for this package.")
                                .font(.callout).foregroundStyle(.secondary)
                            Picker("Version", selection: Binding(
                                get: { detailState.versionState.selectedVersion },
                                set: { detailState.selectVersion($0) }
                            )) {
                                ForEach(detailState.versionState.availableVersions, id: \.self) { version in
                                    Text(versionMenuLabel(version, package: package)).tag(version)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .disabled(detailState.versionState.isLoading || store.isWorking(.developerPackage(package.id)))

                            if detailState.versionState.isLoading {
                                ProgressView("Loading published versions…")
                                    .controlSize(.small)
                            } else {
                                Button("Load Versions", systemImage: "arrow.clockwise") {
                                    Task {
                                        detailState.beginLoadingVersions()
                                        let versions = await store.developerVersions(for: package)
                                        guard detailState.packageID == package.id else { return }
                                        detailState.finishLoadingVersions(versions, for: package)
                                    }
                                }
                                .buttonStyle(.link)
                                .disabled(store.isWorking(.developerPackage(package.id)))
                                .help("Load all published releases for this package")
                            }
                            Divider()
                            HStack {
                                Spacer(minLength: 0)
                                Button {
                                    Task { await store.installDeveloperPackage(package, version: detailState.versionState.selectedVersion) }
                                } label: {
                                    WorkingActionLabel(
                                        isWorking: store.isWorking(.developerPackage(package.id)),
                                        idleTitle: "Install Version",
                                        workingTitle: "Installing…",
                                        phase: store.updatePhase(for: .developerPackage(package.id))
                                    )
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(detailState.versionState.isLoading || detailState.versionState.selectedVersion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || store.isWorking(.developerPackage(package.id)))
                            }
                        }
                        .upkeepOutlinedInspectorCard()
                        .padding(.top, 10)
                    }
                }
                PackageSecurityExplanation(manager: package.manager.rawValue)
            }
        .confirmationDialog(
            "Uninstall \(package.name)?",
            isPresented: $detailState.isConfirmingUninstall,
            titleVisibility: .visible
        ) {
            Button("Uninstall Package", role: .destructive) {
                Task { await store.uninstallDeveloperPackage(package) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(uninstallConfirmationMessage)
        }
        .onAppear {
            detailState.prepare(for: package)
        }
        .task(id: package.id) { await store.loadDescriptions(for: [package]) }
        .task(id: releaseNotesKey) {
            let key = releaseNotesKey
            let notes = await store.releaseNotes(for: package)
            guard !Task.isCancelled else { return }
            releaseNotes = LoadedReleaseNotes(key: key, notes: notes)
        }
        .onChange(of: package.id) { _, _ in
            detailState.prepare(for: package)
        }
    }

    private var actionGrid: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 10)], alignment: .leading, spacing: 10) {
            Button { openDeveloperPackageFolder(package) } label: {
                Label("Open Folder", systemImage: "folder")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .help("Open the folder containing the \(package.manager.rawValue) executable")

            if let packageURL {
                Button { NSWorkspace.shared.open(packageURL) } label: {
                    Label("Open Package Page", systemImage: "arrow.up.right.square")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }

            if let homepage = package.manager.homepage, homepage != packageURL {
                Button { NSWorkspace.shared.open(homepage) } label: {
                    Label("Manager Website", systemImage: "safari")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }

            if DeveloperPackageUninstallAdapters.supports(package) {
                Button(role: .destructive) { detailState.isConfirmingUninstall = true } label: {
                    WorkingActionLabel(
                        isWorking: store.isWorking(.developerPackage(package.id)),
                        idleTitle: "Uninstall",
                        workingTitle: "Uninstalling…"
                    )
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(.red)
                .disabled(store.isWorking(.developerPackage(package.id)))
            }
        }
        .controlSize(.regular)
    }

    private var uninstallConfirmationMessage: String {
        let undo = " This cannot be undone by Upkeep."
        guard let plan = try? DeveloperPackageUninstallAdapters.plan(for: package) else {
            return "This removes \(package.name) \(package.currentVersion) using \(package.manager.rawValue).\(undo)"
        }
        switch plan.action {
        case let .trash(paths):
            let names = paths.map { ($0 as NSString).abbreviatingWithTildeInPath }.formatted()
            return "This moves \(names) to the Trash, so you can restore it from there. Remove any lines that add it to your shell profile yourself."
        case .administratorCommand:
            return "This removes \(package.name) \(package.currentVersion). macOS will ask for an administrator password.\(undo)"
        case .simulatorRuntime:
            return "This deletes the \(package.name) runtime (build \(package.currentVersion)). Simulators that use it stop working until it is downloaded again."
        case let .command(executable, arguments):
            if executable.lastPathComponent == "brew" {
                return "Homebrew will run brew \(arguments.joined(separator: " ")).\(undo)"
            }
            switch package.manager {
            case .node, .fnm, .rustup, .pyenv, .rbenv, .swiftly, .ghcup, .mise, .asdf, .sdkman:
                return "This removes version \(package.currentVersion) and may also remove tools installed into that runtime.\(undo)"
            case .uv where package.registryIdentifier?.hasPrefix("python:") == true:
                return "This removes version \(package.currentVersion) and may also remove tools installed into that runtime.\(undo)"
            case .npm where package.name == "npm", .pnpm where package.name == "pnpm":
                return "This removes \(package.name) itself, so its commands stop working until you reinstall it.\(undo)"
            case .dockerImages:
                return "Docker will remove the \(package.name) image tag. It refuses if a container still uses the image."
            default:
                return "This removes \(package.name) \(package.currentVersion) using \(package.manager.rawValue).\(undo)"
            }
        }
    }

    private var updateCard: some View {
        let isUpdating = store.isWorking(.developerPackage(package.id))
        return InspectorUpdateStatusCard(
            title: isUpdating ? "Updating…" : "Update available",
            subtitle: isUpdating ? "Running \(package.manager.rawValue)" : "Available through \(package.manager.rawValue)",
            systemImage: isUpdating ? "arrow.triangle.2.circlepath.circle.fill" : "arrow.down.circle.fill"
        ) {
            if let exclusion = store.exclusion(for: package) {
                Label(exclusion.mode.rawValue, systemImage: exclusion.mode == .ignored ? "eye.slash" : "forward.end")
                    .foregroundStyle(.orange)
                Button("Restore Updates") { store.restore(exclusion) }.buttonStyle(.borderedProminent)
            } else {
                Button { Task { await store.updateDeveloperPackage(package) } } label: {
                    WorkingActionLabel(
                        isWorking: isUpdating,
                        idleTitle: package.canUpdateAutomatically ? "Update" : "View Update",
                        phase: store.updatePhase(for: .developerPackage(package.id))
                    )
                }
                    .buttonStyle(.borderedProminent)
                    .disabled(isUpdating)
            }
        } options: {
            Button("Refresh") { Task { await store.refresh(package) } }
                .disabled(isUpdating || store.isWorking(.developerRefresh(package.id)))
            Button("Open Folder") { openDeveloperPackageFolder(package) }
            Divider()
            if let exclusion = store.exclusion(for: package) {
                Button("Restore Updates") { store.restore(exclusion) }
            } else {
                UpdateExclusionOptions(
                    skipTitle: "Skip Version \(package.latestVersion)",
                    ignoreTitle: "Ignore \(package.name) Indefinitely",
                    skip: { store.skip(package) }, ignore: { store.ignore(package) },
                    skipFor: { store.skip(package, duration: $0) },
                    ignoreFor: { store.ignore(package, duration: $0) }
                )
            }
        }
    }

    private func versionMenuLabel(_ version: String, package: DeveloperPackage) -> String {
        var labels: [String] = []
        if version == package.latestVersion { labels.append("Latest") }
        if version == package.currentVersion { labels.append("Installed") }
        if let channel = VersionComparator.prereleaseChannel(for: version) {
            labels.append(channel.rawValue)
        }
        return labels.isEmpty ? version : "\(version) — \(labels.joined(separator: " · "))"
    }

    private var packageURL: URL? {
        let identifier = package.registryIdentifier ?? package.name
        let encoded = identifier.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? identifier
        switch package.manager {
        case .node: return URL(string: "https://nodejs.org/en/download")
        case .bun: return URL(string: "https://bun.com/docs/installation")
        case .deno: return URL(string: "https://deno.com/runtime")
        case .npm, .pnpm: return URL(string: "https://www.npmjs.com/package/\(encoded)")
        case .yarn: return URL(string: "https://yarnpkg.com")
        case .vsCode:
            return EditorExtensionGallery.forEditorCLI(package.executablePath)?.itemPage(for: identifier)
                ?? URL(string: "https://marketplace.visualstudio.com/items?itemName=\(encoded)")
        case .uv, .pipx, .python: return URL(string: "https://pypi.org/project/\(encoded)")
        case .rubyGems: return URL(string: "https://rubygems.org/gems/\(encoded)")
        case .rustup: return URL(string: "https://rustup.rs")
        case .cargo: return URL(string: "https://crates.io/crates/\(encoded)")
        case .githubCLI: return URL(string: "https://github.com/\(identifier)")
        case .go: return URL(string: "https://pkg.go.dev/\(identifier)")
        case .composer: return URL(string: "https://packagist.org/packages/\(identifier)")
        case .dotnet: return URL(string: "https://www.nuget.org/packages/\(encoded)")
        case .macPorts: return URL(string: "https://ports.macports.org/port/\(encoded)")
        case .nix: return URL(string: "https://search.nixos.org/packages")
        case .mise: return URL(string: "https://mise.jdx.dev")
        case .asdf: return URL(string: "https://asdf-vm.com")
        case .volta: return URL(string: "https://volta.sh")
        case .fnm: return URL(string: "https://github.com/Schniz/fnm")
        case .dockerImages: return DockerImageReference.pageURL(forPullReference: identifier)
        case .pixi:
            let name = identifier.split(separator: "/").last.map(String.init) ?? identifier
            return URL(string: "https://prefix.dev/channels/conda-forge/packages/\(name)")
        case .krew: return URL(string: "https://krew.sigs.k8s.io/plugins/")
        case .juliaup: return URL(string: "https://julialang.org/downloads/")
        case .opam: return URL(string: "https://opam.ocaml.org/packages/\(encoded)/")
        case .dart: return URL(string: "https://pub.dev/packages/\(encoded)")
        case .poetry: return URL(string: "https://python-poetry.org/history/")
        case .flutter: return URL(string: "https://docs.flutter.dev/release/release-notes")
        case .ghcup: return URL(string: "https://www.haskell.org/ghcup/")
        case .swiftly: return URL(string: "https://www.swift.org/install/")
        case .conda: return URL(string: "https://anaconda.org/conda-forge/\(encoded)")
        case .sdkman: return URL(string: "https://sdkman.io/sdks/\(encoded)")
        case .claudeCode: return URL(string: "https://github.com/anthropics/claude-code/blob/main/CHANGELOG.md")
        case .nvm: return URL(string: "https://github.com/nvm-sh/nvm/releases")
        case .pyenv: return URL(string: "https://www.python.org/downloads/")
        case .rbenv: return URL(string: "https://www.ruby-lang.org/en/downloads/releases/")
        case .googleCloud: return URL(string: "https://cloud.google.com/sdk/docs/release-notes")
        case .azureCLI: return URL(string: "https://learn.microsoft.com/cli/azure/azure-cli-extensions-list")
        case .xcodeSimulators: return URL(string: "https://developer.apple.com/documentation/xcode/installing-additional-simulator-runtimes")
        case .androidSDK: return package.manager.homepage
        }
    }

    private func label(_ text: String) -> some View { Text(text).foregroundStyle(.secondary) }
}

@MainActor
private final class DeveloperPackageDetailState: ObservableObject {
    struct VersionState {
        var selectedVersion = ""
        var availableVersions: [String] = []
        var isLoading = false
    }

    @Published var isConfirmingUninstall = false
    @Published private(set) var versionState = VersionState()
    private(set) var packageID: String?

    func prepare(for package: DeveloperPackage) {
        packageID = package.id
        versionState = VersionState(
            selectedVersion: package.latestVersion,
            availableVersions: [package.latestVersion],
            isLoading: false
        )
    }

    func selectVersion(_ version: String) {
        versionState.selectedVersion = version
    }

    func beginLoadingVersions() {
        versionState.isLoading = true
    }

    func finishLoadingVersions(_ versions: [String], for package: DeveloperPackage) {
        versionState = VersionState(
            selectedVersion: versions.contains(package.latestVersion)
                ? package.latestVersion
                : (versions.first ?? package.currentVersion),
            availableVersions: versions,
            isLoading: false
        )
    }
}

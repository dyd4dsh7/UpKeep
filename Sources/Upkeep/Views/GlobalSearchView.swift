import SwiftUI

struct GlobalSearchView: View {
    @UpkeepStoreReference private var store
    // AppKit can update List selection while SwiftUI reconciles its rows.
    // Keep this view-local value in State so it does not synchronously publish
    // an ObservableObject change from inside that update.
    @UpkeepState private var selection: SearchResultSelection?

    @UpkeepState private var scope = SearchScope.all
    @UpkeepState private var usesCompactHeader = false

    @UpkeepState private var response: GlobalSearch.Response?

    var body: some View {
        let request = GlobalSearch.Request(store: store)
        let current = response?.request == request
        let results = response?.results.inScope(scope)
        VStack(spacing: 0) {
            if let allResults = response?.results, let results {
                searchHeader(allResults, count: results.count)
                if results.isEmpty {
                    emptyState(allResults)
                } else {
                    resultList(results)
                }
            } else {
                ProgressView("Searching…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        // Keep the layout steady while typing, but never activate an old match.
        .disabled(!current)
        .task(id: request) {
            guard !Task.isCancelled, request == GlobalSearch.Request(store: store) else { return }
            guard let next = await GlobalSearch(store: store).load(reusing: response),
                  !Task.isCancelled, next.request == GlobalSearch.Request(store: store) else { return }
            response = next
        }
        .onGeometryChange(for: Bool.self) { $0.size.width < 440 } action: {
            usesCompactHeader = $0
        }
        .onChange(of: request.query) { _, _ in resetSelection() }
        .onChange(of: inspectorIsOpen) { wasOpen, isOpen in
            guard wasOpen, !isOpen else { return }
            switch selection {
            case .macOS, .history: break
            default: selection = nil
            }
        }
        .onChange(of: selection.map { results?.contains($0) ?? true } ?? true) { _, stillVisible in
            if !stillVisible { resetSelection() }
        }
        .onChange(of: current ? store.navigation.requestedSearchResult : nil, initial: true) { _, requested in
            guard let requested, let response else { return }
            store.navigation.requestedSearchResult = nil
            if response.results.contains(requested) {
                scope = .all
                selection = requested
                activate(requested)
            }
        }
    }

    private func searchHeader(_ results: GlobalSearchResults, count: Int) -> some View {
        let summary = searchSummary(count, allResults: results)
        let sources = SearchScope.allCases.filter { $0 == .all || $0 == scope || results.count(in: $0) > 0 }
        return ViewThatFits(in: .horizontal) {
            if sources.count > 2 {
                WorkspaceSummary(title: "Search Results", detail: summary, systemImage: "magnifyingglass") {
                    HStack(spacing: 8) {
                        Picker("Search sources", selection: scopeBinding) {
                            ForEach(sources) { source in
                                Text("\(source.shortTitle) \(results.count(in: source).formatted())").tag(source)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .controlSize(.small)
                        .tint(.blue)
                        scopePicker(results, iconOnly: true)
                    }
                }
            }
            WorkspaceSummary(title: "Search Results", detail: summary, systemImage: "magnifyingglass") {
                scopePicker(results, iconOnly: usesCompactHeader)
            }
        }
    }

    private var scopeBinding: Binding<SearchScope> {
        Binding(get: { scope }, set: { newValue in
            guard newValue != scope else { return }
            resetSelection()
            scope = newValue
        })
    }

    private func searchSummary(_ count: Int, allResults: GlobalSearchResults) -> String {
        let summary = WorkspaceSummary.count(count, "match", "matches")
        if usesCompactHeader, scope != .all { return "\(scope.rawValue) · \(summary)" }
        if scope == .all, allResults.sourceCount > 1 {
            return "\(summary) across \(allResults.sourceCount) sources"
        }
        return summary
    }

    private var inspectorIsOpen: Bool {
        store.selectedApp != nil || store.updateInspectorSelection != nil
    }

    private func emptyState(_ allResults: GlobalSearchResults) -> some View {
        let count = WorkspaceSummary.count(allResults.count, "match", "matches")
        let sources = SearchScope.allCases.filter { $0 != .all && allResults.count(in: $0) > 0 }
        let location = sources.count == 1 ? sources[0].rawValue : "\(sources.count) other sources"
        return WorkspaceEmptyState(
            title: allResults.isEmpty ? "No matches" : "No matches in \(scope.rawValue)",
            systemImage: "magnifyingglass",
            description: Text(allResults.isEmpty ? "Try a name, source, or version." : "\(count) in \(location).")
        ) {
            if allResults.isEmpty {
                Button("Clear Search") { store.searchText = "" }
                    .buttonStyle(.bordered)
            } else {
                Button("Show All Sources") { scopeBinding.wrappedValue = .all }
                    .buttonStyle(.bordered)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func scopePicker(_ results: GlobalSearchResults, iconOnly: Bool) -> some View {
        Menu {
            ForEach(SearchScope.allCases) { option in
                Button {
                    scopeBinding.wrappedValue = option
                } label: {
                    MenuSelectionLabel(
                        title: "\(option.rawValue) (\(results.count(in: option).formatted()))",
                        isSelected: option == scope
                    )
                }
            }
        } label: {
            Label(scope.rawValue, systemImage: "line.3.horizontal.decrease")
                .labelStyle(SearchScopeLabelStyle(compact: iconOnly))
        }
        .help("Filter search results by source")
        .accessibilityLabel("Search sources")
        .accessibilityValue(scope.rawValue)
    }

    private func resultList(_ results: GlobalSearchResults) -> some View {
        List(selection: $selection) {
            resultSection(.apps, items: results.apps, key: SearchResultSelection.application, row: appRow)
            resultSection(.adoptable, items: results.adoptableApps, key: SearchResultSelection.adoptable, row: adoptableRow)
            resultSection(.homebrew, items: results.homebrewPackages, key: SearchResultSelection.homebrew, row: homebrewRow)
            resultSection(.developer, items: results.developerPackages, key: SearchResultSelection.developer, row: developerRow)
            resultSection(.models, items: results.models, key: SearchResultSelection.model, row: modelRow)
            resultSection(.macOS, items: results.macOSUpdates, key: SearchResultSelection.macOS, row: macOSRow)
            resultSection(.history, items: results.history, key: SearchResultSelection.history, row: historyRow)
        }
        .upkeepContentList()
        .accessibilityLabel("Search results")
        .onChange(of: selection) { _, newSelection in
            if let newSelection {
                activate(newSelection)
            } else {
                store.selectedApp = nil
                store.updateInspectorSelection = nil
            }
        }
        .onKeyPress(.return) {
            switch selection {
            case let .macOS(id): store.revealInventoryResult(.macOS(id))
            case let .history(id): store.revealInventoryResult(.history(id))
            default: return .ignored
            }
            return .handled
        }
    }

    @ViewBuilder
    private func resultSection<Item: Identifiable, Row: View>(
        _ scope: SearchScope,
        items: [Item],
        key: @escaping (Item.ID) -> SearchResultSelection,
        @ViewBuilder row: @escaping (Item) -> Row
    ) -> some View {
        if !items.isEmpty {
            Section {
                ForEach(items.lazy.map { SearchRow(item: $0, id: key($0.id)) }) { result in
                    row(result.item).tag(result.id)
                }
            } header: {
                WorkspaceSectionLabel(title: scope.rawValue, count: items.count)
            }
        }
    }

    private func resetSelection() {
        selection = nil
        store.selectedApp = nil
        store.updateInspectorSelection = nil
    }

    private func appRow(_ app: InstalledApp) -> some View {
        let update = store.update(for: app)
        let prerelease = app.prereleaseChannel
        return StandardItemRow(isSelected: selection == .application(app.id)) {
            AppIcon(app: app, size: 36)
        } content: {
            ItemIdentityView(
                title: app.name,
                detail: appSourceSummary(app),
                isRunning: store.isRunningForDisplay(app),
                prereleaseChannel: update?.prereleaseChannel ?? prerelease,
                prereleaseIsInstalled: update?.prereleaseIsInstalled ?? (prerelease != nil),
                showsIntelWarning: app.needsAppleSiliconMigration,
                cveItem: CVEInventoryItem(app)
            )
        } accessories: {
            UpdateVersionAccessory(
                currentVersion: app.installedVersion,
                availableVersion: update?.displayAvailableVersion ?? app.installedVersion,
                showsUpdate: update != nil,
                exclusion: update.flatMap { store.exclusion(for: $0) } ?? store.ignoredExclusion(for: app)
            )
        }
    }

    private func adoptableRow(_ item: AdoptableApp) -> some View {
        StandardItemRow(isSelected: selection == .adoptable(item.id)) {
            AppIcon(app: item.app, size: 36)
        } content: {
            ItemIdentityView(title: item.app.name, detail: item.caskToken,
                             tag: store.isHomebrewAdoptionIgnored(item.app) ? "Ignored" : nil,
                             showsIntelWarning: item.app.needsAppleSiliconMigration)
        } accessories: {
            AdoptionVersions(item: item)
        }
    }

    private func homebrewRow(_ package: HomebrewPackage) -> some View {
        StandardItemRow(isSelected: selection == .homebrew(package.id)) {
            PackageSourceIcon(name: "homebrew", size: 36)
        } content: {
            ItemIdentityView(
                title: package.displayName,
                detail: "Homebrew \(package.kind.rawValue)" + (package.isDependency ? " · Dependency" : ""),
                cveItem: CVEInventoryItem(package)
            )
        } accessories: {
            UpdateVersionAccessory(
                currentVersion: package.installedVersion, availableVersion: package.currentVersion,
                showsUpdate: package.isOutdated, exclusion: store.exclusion(for: package)
            )
        }
    }

    private func developerRow(_ package: DeveloperPackage) -> some View {
        StandardItemRow(isSelected: selection == .developer(package.id)) {
            PackageManagerIcon(manager: package.manager)
        } content: {
            ItemIdentityView(title: package.name, detail: package.manager.rawValue, cveItem: CVEInventoryItem(package))
        } accessories: {
            UpdateVersionAccessory(
                currentVersion: package.currentVersion, availableVersion: package.latestVersion,
                showsUpdate: package.isOutdated, exclusion: store.exclusion(for: package)
            )
        }
    }

    private func modelRow(_ model: LocalLLMModel) -> some View {
        StandardItemRow(isSelected: selection == .model(model.id)) {
            LocalModelRuntimeIcon(runtime: model.runtime, size: 36)
        } content: {
            ItemIdentityView(
                title: model.name,
                detail: model.variant.map { "\(model.runtime.rawValue) · \($0)" } ?? model.runtime.rawValue
            )
        } accessories: {
            UpdateVersionAccessory(
                currentVersion: model.installedRevision, availableVersion: model.latestRevision,
                showsUpdate: model.isOutdated, exclusion: store.exclusion(for: model)
            )
        }
    }

    private func macOSRow(_ update: MacOSUpdate) -> some View {
        MacOSUpdateRow(update: update, isSelected: selection == .macOS(update.id), isSearchResult: true)
    }

    private func historyRow(_ record: UpdateRecord) -> some View {
        let timestamp = record.date.formatted(date: .abbreviated, time: .shortened)
        let action = record.isUninstall ? "Uninstalled" : record.kind.rawValue
        let date = record.date.formatted(date: .abbreviated, time: .omitted)
        return StandardItemRow(isSelected: selection == .history(record.id)) {
            WorkspaceGlyph(systemImage: record.isUninstall ? "trash" : record.kind.systemImage, size: 34,
                           color: selection == .history(record.id) ? .primary : nil)
        } content: {
            VStack(alignment: .leading, spacing: 4) {
                Text(record.name).font(.body.weight(.semibold)).lineLimit(1).help(record.name)
                ViewThatFits(in: .horizontal) {
                    Text("\(action) · \(timestamp)")
                    Text("\(action) · \(date)")
                    Text(record.isUninstall ? action : date)
                }
                .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                .help("\(action) · \(timestamp)")
            }
        } accessories: {
            HistoryVersion(record: record)
            Button("Show Record") { store.revealInventoryResult(.history(record.id)) }
                .listRowPrimaryAction()
        }
    }

    private func activate(_ selection: SearchResultSelection) {
        switch selection {
        case let .application(id):
            store.updateInspectorSelection = nil
            store.selectedApp = store.app(forID: id)
        case let .adoptable(id):
            store.updateInspectorSelection = nil
            store.selectedApp = store.adoptableApp(forID: id)?.app
        case let .homebrew(id):
            store.selectedApp = nil
            store.updateInspectorSelection = .homebrew(id)
        case let .developer(id):
            store.selectedApp = nil
            store.updateInspectorSelection = .developer(id)
        case let .model(id):
            store.selectedApp = nil
            store.updateInspectorSelection = .model(id)
        case .macOS, .history:
            store.selectedApp = nil
            store.updateInspectorSelection = nil
        }
    }

    private func appSourceSummary(_ app: InstalledApp) -> String {
        let sources = store.sources(for: app)
        if sources.isEmpty {
            if app.updateManagement.isExternallyManaged { return app.updateManagement.rawValue }
            return app.hasBuiltInUpdater ? "Built-in updater" : "No update source"
        }
        return sources.map(\.rawValue).joined(separator: " · ")
    }

}

private struct SearchRow<Item>: Identifiable {
    let item: Item
    let id: SearchResultSelection
}

private struct SearchScopeLabelStyle: LabelStyle {
    let compact: Bool

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.icon
            if !compact { configuration.title }
        }
    }
}

private extension SearchScope {
    var shortTitle: String {
        switch self {
        case .all: "All"
        case .apps: "Apps"
        case .adoptable: "Adoption"
        case .homebrew: "Homebrew"
        case .developer: "Developer"
        case .models: "Models"
        case .macOS: "macOS"
        case .history: "History"
        }
    }
}

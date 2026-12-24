import SwiftUI

struct UninstallerView: View {
    @UpkeepStoreReference private var store
    @UpkeepState private var inventory: UninstallerInventory?
    @UpkeepState private var reload = UUID()
    @UpkeepState private var search = ""
    @UpkeepState private var filter = Filter.all
    @UpkeepState private var sort = Sort.name
    @UpkeepState private var reviewing: InstalledApp?

    private enum Filter: String, CaseIterable {
        case all = "All apps"
        case running = "Running"
        case appStore = "App Store"
        case protected = "Protected"
    }

    private enum Sort: String, CaseIterable {
        case name = "Name"
        case largest = "Largest first"
        case newest = "Newest first"
    }

    private func visible(_ inventory: UninstallerInventory) -> [InstalledApp] {
        let apps = switch sort {
        case .name: inventory.apps
        case .largest: inventory.largest ?? inventory.apps
        case .newest: inventory.newest
        }
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty && filter == .all { return apps }
        return apps.filter { app in
            guard query.isEmpty || [app.name, app.url.path, app.bundleIdentifier ?? ""].contains(where: {
                $0.localizedCaseInsensitiveContains(query)
            }) else { return false }
            switch filter {
            case .all: return true
            case .running: return store.isRunningForDisplay(app)
            case .appStore: return app.hasAppStoreReceipt
            case .protected: return inventory.protectedIDs.contains(app.id)
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            WorkspaceSummary(title: "Uninstaller", detail: "Choose an app or drop one here from Finder to review it.",
                             systemImage: SidebarDestination.uninstaller.headerSystemImage) {
                Button("Refresh Apps", systemImage: "arrow.clockwise", action: refresh)
                    .labelStyle(.iconOnly).help("Refresh installed apps").disabled(inventory == nil)
                RemovalHistoryButton()
            }
            if let inventory {
                appList(inventory)
            } else {
                WorkspaceScanningState(title: "Finding apps…", detail: "Checking the Applications folders on this Mac.")
            }
        }
        .task(id: reload) { [reload] in
            guard let snapshot = await store.installedAppsForUninstall(),
                  self.reload == reload, !Task.isCancelled else { return }
            inventory = snapshot
            if let request = store.navigation.finderReview {
                store.navigation.finderReview = nil
                guard let app = snapshot.apps.first(where: { $0.url.path == request.url.path }),
                      store.canUninstall(app),
                      let current = try? CleanerScan.appIdentity(at: app.url),
                      current == (request.identity, request.parent), reviewing == nil else {
                    store.errorMessage = "Upkeep couldn’t verify that installed app. Check its location and review it again."
                    return
                }
                reviewing = app
            }
        }
        .onChange(of: store.navigation.finderReview?.id) { _, id in
            if id != nil { refresh() }
        }
        .onDisappear { store.navigation.finderReview = nil }
        .dropDestination(for: URL.self) { urls, _ in
            guard reviewing == nil, let request = FinderAppReview(urls) else {
                store.errorMessage = "Choose one installed app from Applications."
                return false
            }
            store.navigation.finderReview = request
            return true
        }
        .sheet(item: $reviewing) { app in
            AppRemovalReviewView(app: app, inventory: inventory, measuringList: sort == .largest, onChanged: refresh)
        }
    }

    private func refresh() {
        inventory = nil
        reload = UUID()
    }

    private func appList(_ inventory: UninstallerInventory) -> some View {
        let results = visible(inventory)
        let apps = inventory.apps
        let measured = inventory.sizes.count
        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                SettingsSearchField(prompt: "Find an app", text: $search)
                    .frame(maxWidth: 320)
                Spacer(minLength: 0)
                Picker("Filter apps", selection: $filter) {
                    ForEach(Filter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().fixedSize()
                Picker("Sort by", selection: $sort) {
                    ForEach(Sort.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().fixedSize()
            }
            .padding(.horizontal, UpkeepLayout.pageInset).padding(.vertical, 15)
            HStack {
                WorkspaceSectionLabel(title: "Applications", count: results.count)
                Spacer()
                if sort == .largest, measured < apps.count {
                    ProgressView(value: Double(measured), total: Double(apps.count))
                        .frame(width: 72)
                        .accessibilityLabel("App sizes")
                    Text("Measured \(measured) of \(apps.count)").monospacedDigit()
                    Button("Stop") { sort = .name }.controlSize(.small)
                } else {
                    Label("App data starts unchecked", systemImage: "checkmark.shield")
                }
            }
            .font(.callout).foregroundStyle(.secondary)
            .padding(.horizontal, UpkeepLayout.pageInset).padding(.bottom, 10)
            Divider()
            if results.isEmpty {
                WorkspaceEmptyState(title: "No matching apps", systemImage: "magnifyingglass",
                                    description: Text("Try a different name or filter.")) {
                    Button("Reset Filters") { search = ""; filter = .all }
                }
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(results) { app in
                            row(app, in: inventory)
                            Divider().padding(.leading, 56)
                        }
                    }
                    .padding(.horizontal, UpkeepLayout.pageInset)
                }
                .id(filter)
            }
        }
        .task(id: sort == .largest ? ObjectIdentifier(inventory) : nil, priority: .utility) {
            guard sort == .largest else { return }
            await inventory.measure()
        }
    }

    private func row(_ app: InstalledApp, in inventory: UninstallerInventory) -> some View {
        HStack(spacing: 12) {
            AppIcon(app: app, size: 42)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Text(app.name).font(.headline).lineLimit(1).truncationMode(.middle).help(app.name)
                    if store.isRunningForDisplay(app) {
                        Text("Running").font(.caption.weight(.medium)).foregroundStyle(.tint)
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background(.tint.opacity(0.10), in: Capsule()).fixedSize()
                    }
                }
                Text("\(app.installedVersion)  ·  \((app.url.path as NSString).abbreviatingWithTildeInPath)")
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    .help(app.url.path)
            }
            Spacer(minLength: 0)
            if sort == .largest, let measurement = inventory.sizes[app.id] {
                Text(CleanupScan.size(measurement.bytes)).monospacedDigit().foregroundStyle(.secondary)
            } else if sort == .newest, let date = app.installedAt {
                Text(date.formatted(date: .abbreviated, time: .omitted)).foregroundStyle(.secondary)
            }
            RevealFileButton(url: app.url)
            if !inventory.protectedIDs.contains(app.id) {
                Button("Review…") { reviewing = app }
                    .accessibilityLabel("Review uninstall of \(app.name)")
                    .disabled(store.isWorking(.applicationUninstall(app.id)))
            } else {
                Label("Protected", systemImage: "lock").font(.callout).foregroundStyle(.secondary)
                    .help("This app is protected by macOS or outside a supported Applications folder.")
            }
        }
        .padding(.vertical, 11)
    }
}

struct RemovalHistoryButton: View {
    @UpkeepStoreReference private var store

    var body: some View {
        Button("History", systemImage: "clock.arrow.circlepath") {
            store.revealInventoryResult(.removalHistory)
        }.help("Review cleanups and uninstalls or put items back")
    }
}

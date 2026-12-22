import SwiftUI

struct UninstallerView: View {
    @UpkeepStoreReference private var store
    @UpkeepState private var apps: [InstalledApp]?
    @UpkeepState private var reload = UUID()
    @UpkeepState private var search = ""
    @UpkeepState private var filter = Filter.all
    @UpkeepState private var sort = Sort.name
    @UpkeepState private var sizes: [String: Measurement] = [:]
    @UpkeepState private var reviewing: InstalledApp?

    /// A completed measurement can have an unknown size, e.g. a protected app.
    private struct Measurement {
        let bytes: Int64?
    }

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

    private func visible(_ apps: [InstalledApp]) -> [InstalledApp] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return apps.filter { app in
            guard query.isEmpty || [app.name, app.url.path, app.bundleIdentifier ?? ""].contains(where: {
                $0.localizedCaseInsensitiveContains(query)
            }) else { return false }
            switch filter {
            case .all: return true
            case .running: return store.isRunningForDisplay(app)
            case .appStore: return app.hasAppStoreReceipt
            case .protected: return !store.canUninstall(app)
            }
        }.sorted { lhs, rhs in
            switch sort {
            case .largest where sizes.count == apps.count && sizes[lhs.id]?.bytes != sizes[rhs.id]?.bytes:
                return (sizes[lhs.id]?.bytes ?? -1) > (sizes[rhs.id]?.bytes ?? -1)
            case .newest where lhs.installedAt != rhs.installedAt:
                return (lhs.installedAt ?? .distantPast) > (rhs.installedAt ?? .distantPast)
            default:
                let order = lhs.name.localizedStandardCompare(rhs.name)
                return order == .orderedSame ? lhs.url.path < rhs.url.path : order == .orderedAscending
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            WorkspaceSummary(title: "Uninstaller", detail: "Choose an app or drop one here from Finder to review it.",
                             systemImage: SidebarDestination.uninstaller.headerSystemImage) {
                Button("Refresh Apps", systemImage: "arrow.clockwise", action: refresh)
                    .labelStyle(.iconOnly).help("Refresh installed apps").disabled(apps == nil)
                RemovalHistoryButton()
            }
            if let apps {
                inventory(apps)
            } else {
                WorkspaceScanningState(title: "Finding apps…", detail: "Checking the Applications folders on this Mac.")
            }
        }
        .task(id: reload) {
            let inventory = await store.installedAppsForUninstall()
            guard !Task.isCancelled else { return }
            apps = inventory
            if let request = store.navigation.finderReview {
                store.navigation.finderReview = nil
                guard let app = inventory.first(where: { $0.url.path == request.url.path }),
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
            AppRemovalReviewView(app: app, onChanged: refresh)
        }
    }

    private func refresh() {
        apps = nil
        sizes.removeAll()
        reload = UUID()
    }

    private func inventory(_ apps: [InstalledApp]) -> some View {
        let results = visible(apps)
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
                if sort == .largest, sizes.count < apps.count {
                    ProgressView(value: Double(sizes.count), total: Double(apps.count))
                        .frame(width: 72)
                        .accessibilityLabel("App sizes")
                    Text("Measured \(sizes.count) of \(apps.count)").monospacedDigit()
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
                            row(app)
                            Divider().padding(.leading, 56)
                        }
                    }
                    .padding(.horizontal, UpkeepLayout.pageInset)
                }
                .id(filter)
            }
        }
        .task(id: sort, priority: .utility) {
            guard sort == .largest, sizes.count < apps.count else { return }
            await measure(apps.filter { sizes[$0.id] == nil })
        }
    }

    // Publish sizes as they arrive but keep rows in place until the last
    // result. Stopping and switching back resumes the same inventory.
    private func measure(_ apps: [InstalledApp]) async {
        await withTaskGroup(of: (String, Int64?).self) { group in
            var pending = apps.makeIterator()
            for _ in 0..<2 {
                guard let app = pending.next() else { break }
                group.addTask { (app.id, await CleanerScan.appSize(at: app.url)) }
            }
            for await (id, bytes) in group {
                guard !Task.isCancelled else { return }
                sizes[id] = Measurement(bytes: bytes)
                if let app = pending.next() {
                    group.addTask { (app.id, await CleanerScan.appSize(at: app.url)) }
                }
            }
        }
    }

    private func row(_ app: InstalledApp) -> some View {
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
            if sort == .largest, let measurement = sizes[app.id] {
                Text(CleanupScan.size(measurement.bytes)).monospacedDigit().foregroundStyle(.secondary)
            } else if sort == .newest, let date = app.installedAt {
                Text(date.formatted(date: .abbreviated, time: .omitted)).foregroundStyle(.secondary)
            }
            RevealFileButton(url: app.url)
            if store.canUninstall(app) {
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

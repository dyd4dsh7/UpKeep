import Foundation

enum SearchScope: String, CaseIterable, Identifiable {
    case all = "All Sources"
    case apps = "Applications"
    case adoptable = "Homebrew Adoption"
    case homebrew = "Homebrew Packages"
    case developer = "Developer Packages"
    case models = "AI Models"
    case macOS = "macOS"
    case history = "History"

    var id: Self { self }
}

enum SearchResultSelection: Hashable {
    case application(String)
    case adoptable(String)
    case homebrew(String)
    case developer(String)
    case model(String)
    case macOS(String)
    case history(UUID)
}

enum InventoryReveal: Equatable {
    case macOS(String)
    case history(UUID)
    case removalHistory

    var destination: SidebarDestination {
        switch self {
        case .macOS: .macOSUpdates
        case .history, .removalHistory: .history
        }
    }
}

struct GlobalSearchResults: Sendable {
    let apps: [InstalledApp]
    let adoptableApps: [AdoptableApp]
    let homebrewPackages: [HomebrewPackage]
    let developerPackages: [DeveloperPackage]
    let models: [LocalLLMModel]
    let macOSUpdates: [MacOSUpdate]
    let history: [UpdateRecord]

    var count: Int {
        apps.count + adoptableApps.count + homebrewPackages.count + developerPackages.count
            + models.count + macOSUpdates.count + history.count
    }

    var isEmpty: Bool { count == 0 }

    func count(in scope: SearchScope) -> Int {
        switch scope {
        case .all: count
        case .apps: apps.count
        case .adoptable: adoptableApps.count
        case .homebrew: homebrewPackages.count
        case .developer: developerPackages.count
        case .models: models.count
        case .macOS: macOSUpdates.count
        case .history: history.count
        }
    }

    var sourceCount: Int {
        SearchScope.allCases.count { $0 != .all && count(in: $0) > 0 }
    }

    func inScope(_ scope: SearchScope) -> GlobalSearchResults {
        guard scope != .all else { return self }
        return GlobalSearchResults(
            apps: scope == .apps ? apps : [],
            adoptableApps: scope == .adoptable ? adoptableApps : [],
            homebrewPackages: scope == .homebrew ? homebrewPackages : [],
            developerPackages: scope == .developer ? developerPackages : [],
            models: scope == .models ? models : [],
            macOSUpdates: scope == .macOS ? macOSUpdates : [],
            history: scope == .history ? history : []
        )
    }

    func contains(_ selection: SearchResultSelection) -> Bool {
        switch selection {
        case let .application(id): apps.contains { $0.id == id }
        case let .adoptable(id): adoptableApps.contains { $0.id == id }
        case let .homebrew(id): homebrewPackages.contains { $0.id == id }
        case let .developer(id): developerPackages.contains { $0.id == id }
        case let .model(id): models.contains { $0.id == id }
        case let .macOS(id): macOSUpdates.contains { $0.id == id }
        case let .history(id): history.contains { $0.id == id }
        }
    }

    var identity: String {
        [
            apps.map(\.id),
            adoptableApps.map(\.id),
            homebrewPackages.map(\.id),
            developerPackages.map(\.id),
            models.map(\.id),
            macOSUpdates.map(\.id),
            history.map { $0.id.uuidString }
        ].flatMap { $0 }.joined(separator: "|")
    }
}

/// Snapshot all seven inventories together. The arrays share storage with the
/// library until it changes, and matching never needs to call back into the UI.
struct GlobalSearch: Sendable {
    struct Request: Equatable, Sendable {
        let generation: UInt64
        let query: String

        @MainActor init(store: UpkeepStore) {
            generation = store.library.generation
            query = store.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    struct Response: Sendable {
        let request: Request
        let results: GlobalSearchResults
        fileprivate let fields: Fields
    }

    private let request: Request
    private let inventory: GlobalSearchResults
    private let sourceGeneration: UInt64
    private let lookup: UpkeepLibraryState.SourceLookup

    @MainActor init(store: UpkeepStore) {
        request = Request(store: store)
        inventory = GlobalSearchResults(
            apps: store.apps, adoptableApps: store.adoptableApps, homebrewPackages: store.homebrewPackages,
            developerPackages: store.developerPackages, models: store.localModels,
            macOSUpdates: store.macOSUpdates, history: store.updateHistory
        )
        sourceGeneration = store.library.applicationSourceGeneration
        lookup = store.library.sourceLookup
    }

    /// Derived strings belong to one search session. Their positions are valid
    /// only while the app, cask and update inventories are unchanged.
    fileprivate struct Fields: Sendable {
        let generation: UInt64
        let apps: [(path: String, sources: String)]
        let dependencies: [String]

        init(_ search: GlobalSearch) throws {
            generation = search.sourceGeneration
            apps = try search.inventory.apps.map { app in
                try Task.checkCancellation()
                return (app.url.path, search.lookup.sources(for: app).map(\.rawValue).joined(separator: " "))
            }
            dependencies = try search.inventory.homebrewPackages.map { package in
                try Task.checkCancellation()
                return package.dependencies.joined(separator: " ")
            }
        }
    }

    @concurrent
    func load(reusing previous: Response?) async -> Response? {
        evaluate(reusing: previous)
    }

    private func evaluate(reusing previous: Response?) -> Response? {
        guard !Task.isCancelled else { return nil }
        let fields: Fields
        if let previous, previous.fields.generation == sourceGeneration {
            fields = previous.fields
        } else {
            guard let fresh = try? Fields(self) else { return nil }
            fields = fresh
        }
        let results = matchingResults(fields)
        guard !Task.isCancelled else { return nil }
        return Response(request: request, results: results, fields: fields)
    }

    var results: GlobalSearchResults {
        evaluate(reusing: nil)?.results ?? GlobalSearchResults(
            apps: [], adoptableApps: [], homebrewPackages: [], developerPackages: [],
            models: [], macOSUpdates: [], history: []
        )
    }

    private func matchingResults(_ fields: Fields) -> GlobalSearchResults {
        GlobalSearchResults(
            apps: filtered(inventory.apps, matching: { app, index in
                matches(app.name) || matches(app.bundleIdentifier) || matches(app.installedVersion)
                    || matches(fields.apps[index].path) || matches(app.updateManagement.rawValue)
                    || matches(fields.apps[index].sources)
            }, by: { before($0.name, $1.name) }),
            adoptableApps: filtered(inventory.adoptableApps, matching: { item, _ in
                matches(item.app.name) || matches(item.caskToken) || matches(item.caskVersion)
            }, by: { before($0.app.name, $1.app.name) }),
            homebrewPackages: filtered(inventory.homebrewPackages, matching: { package, index in
                matches(package.displayName) || matches(package.token) || matches(package.description)
                    || matches(package.kind.rawValue) || matches(package.installedVersion)
                    || matches(package.currentVersion) || matches(fields.dependencies[index])
            }, by: { before($0.displayName, $1.displayName) }),
            developerPackages: filtered(inventory.developerPackages, matching: { package, _ in
                matches(package.name) || matches(package.manager.rawValue) || matches(package.currentVersion)
                    || matches(package.latestVersion) || matches(package.executablePath)
                    || matches(package.installationLabel) || matches(package.registryIdentifier)
            }, by: { before($0.name, $1.name) }),
            models: filtered(inventory.models, matching: { model, _ in
                matches(model.name) || matches(model.variant) || matches(model.runtime.rawValue)
                    || matches(model.installedRevision) || matches(model.latestRevision)
            }, by: { before($0.name, $1.name) }),
            macOSUpdates: filtered(inventory.macOSUpdates, matching: { update, _ in
                matches(update.title) || matches(update.label) || matches(update.version) || matches(update.size)
            }, by: { before($0.title, $1.title) }),
            history: filtered(inventory.history, matching: { record, _ in
                matches(record.name) || matches(record.kind.rawValue) || matches(record.fromVersion)
                    || matches(record.toVersion) || matches(record.recoveryNote) || matches(record.removalLabel)
                    || record.trashedItems?.contains { matches($0.owner) || matches($0.originalPath) } == true
            }, by: { $0.date > $1.date })
        )
    }

    private func matches(_ value: String?) -> Bool {
        value?.localizedCaseInsensitiveContains(request.query) == true
    }

    private func before(_ lhs: String, _ rhs: String) -> Bool {
        lhs.localizedStandardCompare(rhs) == .orderedAscending
    }

    /// Sort offsets instead of moving full app and package records through the sort.
    private func filtered<Item>(_ items: [Item], matching: (Item, Int) -> Bool,
                                by precedes: (Item, Item) -> Bool) -> [Item] {
        var offsets: [Int] = []
        for index in items.indices {
            if index.isMultiple(of: 64), Task.isCancelled { return [] }
            if matching(items[index], index) { offsets.append(index) }
        }
        guard !Task.isCancelled else { return [] }
        do {
            try offsets.sort {
                try Task.checkCancellation()
                return precedes(items[$0], items[$1])
            }
        } catch { return [] }
        return offsets.map { items[$0] }
    }
}

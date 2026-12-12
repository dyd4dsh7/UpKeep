import Foundation
import Observation

/// One-line "what is this" descriptions for apps, packages and models. Lists
/// ask for the items they show; results fill in as lookups finish and are kept
/// on disk so later launches show them straight away.
@MainActor
@Observable
final class ItemDescriptionState {
    // The cache owns the strings. Notify rows once per chunk only when
    // displayed text changes, not when we refresh its timestamp.
    private var textRevision: UInt64 = 0
    @ObservationIgnored private let writes = DispatchQueue(label: "Upkeep.ItemDescriptions", qos: .utility)
    @ObservationIgnored private var cache: ItemDescriptionCache?
    @ObservationIgnored private var inFlight: Set<String> = []
    @ObservationIgnored private let describer: any ItemDescribing
    @ObservationIgnored private let cacheURL: URL?
    @ObservationIgnored private let now: @Sendable () -> Date

    /// Results are applied in chunks so a long list fills in progressively.
    static let chunkSize = 24
    /// Entries unused for this long are dropped from the cache file.
    static let pruneAge: TimeInterval = 90 * 24 * 60 * 60

    init(describer: any ItemDescribing, cacheURL: URL?, now: @escaping @Sendable () -> Date = { Date() }) {
        self.describer = describer
        self.cacheURL = cacheURL
        self.now = now
    }

    func text(for key: String?) -> String? {
        guard let key else { return nil }
        loadCacheIfNeeded()
        _ = textRevision
        return cache?.entries[key]?.text
    }

    func load(_ requests: [ItemDescriptionRequest]) async {
        loadCacheIfNeeded()
        var seen = Set<String>()
        var changed = false
        var position = requests.startIndex
        while position < requests.endIndex && !Task.isCancelled {
            let date = now()
            var chunk: [ItemDescriptionRequest] = []
            while position < requests.endIndex && chunk.count < Self.chunkSize {
                let request = requests[position]
                position += 1
                let key = request.key
                guard seen.insert(key).inserted, cache?.isFresh(key, now: date) != true,
                      inFlight.insert(key).inserted else { continue }
                chunk.append(request)
            }
            guard !chunk.isEmpty else { break }
            // Reserve only work we actually started. If a filter cancels this
            // list, the next list can still request any unstarted items.
            let results = await describer.describe(chunk)
            for request in chunk { inFlight.remove(request.key) }
            guard !results.isEmpty else { continue }
            changed = true
            apply(results, checkedAt: now())
        }
        if changed { saveCache() }
    }

    private func apply(_ results: [String: ItemDescriptionLookup], checkedAt: Date) {
        var textChanged = false
        for (key, lookup) in results {
            let text: String? = switch lookup {
            case let .found(value): value
            case .notFound: nil
            }
            if cache?.entries[key]?.text != text { textChanged = true }
            cache?.entries[key] = .init(text: text, checkedAt: checkedAt)
        }
        if textChanged { textRevision &+= 1 }
    }

    private func loadCacheIfNeeded() {
        guard cache == nil else { return }
        cache = ItemDescriptionCache.load(from: cacheURL)
    }

    private func saveCache() {
        guard let cache, let cacheURL else { return }
        let cutoff = now().addingTimeInterval(-Self.pruneAge)
        // Finish older snapshots first so a slow write cannot undo a newer one.
        writes.async {
            var snapshot = cache
            snapshot.entries = cache.entries.filter { $0.value.checkedAt > cutoff }
            snapshot.save(to: cacheURL)
        }
    }
}

@MainActor
extension UpkeepStore {
    func itemDescription(for package: DeveloperPackage) -> String? {
        ItemDescriptions.builtIn(for: package)
            ?? descriptions.text(for: ItemDescriptions.request(for: package)?.key)
    }

    func itemDescription(for package: HomebrewPackage) -> String? {
        ItemDescriptions.clean(package.description, name: package.displayName)
    }

    func itemDescription(for app: InstalledApp) -> String? {
        if let cask = uninstallingCask(for: app), let text = itemDescription(for: cask) { return text }
        return ItemDescriptions.builtIn(for: app)
            ?? descriptions.text(for: ItemDescriptions.request(for: app)?.key)
    }

    func itemDescription(for model: LocalLLMModel) -> String? {
        if let text = ItemDescriptions.builtIn(for: model) { return text }
        guard let request = ItemDescriptions.request(for: model) else {
            return ItemDescriptions.modelFamilyDescription(for: model.name)
        }
        return descriptions.text(for: request.key)
    }

    func loadDescriptions(for packages: [DeveloperPackage]) async {
        await descriptions.load(packages.compactMap(ItemDescriptions.request(for:)))
    }

    func loadDescriptions(for apps: some Sequence<InstalledApp>) async {
        await descriptions.load(apps.compactMap { app in
            uninstallingCask(for: app)?.description == nil ? ItemDescriptions.request(for: app) : nil
        })
    }

    func loadDescriptions(for models: [LocalLLMModel]) async {
        await descriptions.load(models.compactMap(ItemDescriptions.request(for:)))
    }
}

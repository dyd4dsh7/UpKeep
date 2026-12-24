import Foundation
import Observation

@MainActor
@Observable
final class StorageExplorerState {
    private static let historyKey = "storageSnapshots.v1"
    private static let privateKey = "storageSnapshotsDisabled"
    private(set) var history: [StorageSample] = []
    private(set) var tracksChanges: Bool
    private(set) var overview: StorageListing?
    private(set) var trail: [StorageListing] = []
    private(set) var volume: MacReading.Storage?
    private(set) var progress: (name: String, index: Int, total: Int, visited: Int)?
    // These rows are transient. Only a completed scan can replace the
    // explorer's navigation, breakdowns and optional storage history.
    private(set) var measuredAreas = [StorageEntry]()
    var message: String?
    @ObservationIgnored private var operation: Task<Void, Never>?
    private var generation: UUID?

    init() {
        tracksChanges = !UserDefaults.standard.bool(forKey: Self.privateKey)
        if let data = UserDefaults.standard.data(forKey: Self.historyKey),
           let saved = try? JSONDecoder().decode([StorageSample].self, from: data) {
            history = Array(saved.suffix(12))
        }
    }

    var current: StorageListing? { trail.last ?? overview }
    var scanning: Bool { generation != nil }
    var growth: [StorageSample.Growth] {
        guard tracksChanges, history.count >= 2, let latest = history.last else { return [] }
        return latest.growth(since: history[history.count - 2])
    }

    func refreshCapacity() { volume = MacSampler.storage() }

    func scan(_ request: StorageRequest, refreshing: Bool = false) {
        guard !scanning else { return }
        message = nil
        if !refreshing, case .directory(let entry) = request, entry.isArea, let area = entry.area,
           let measured = overview?.breakdowns[area], case .directory(let original) = measured.request,
           original.identity == entry.identity {
            trail.append(measured)
            return
        }
        let token = UUID()
        generation = token
        progress = (request.title, 0, 0, 0)
        operation = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            defer { if generation == token { endScan() } }
            do {
                let result = try await StorageInventory.scan(request, onArea: { [weak self] row in
                    guard let self, self.generation == token else { return }
                    self.measuredAreas.append(row)
                }) { [weak self] name, current, total, visited in
                    guard let self, self.generation == token, current >= (self.progress?.index ?? 0),
                          visited >= (self.progress?.visited ?? 0) else { return }
                    self.progress = (name, current, total, visited)
                }
                guard !Task.isCancelled, generation == token else { return }
                refreshCapacity()
                switch request {
                case .overview:
                    overview = result
                    trail = []
                    if tracksChanges { remember(result) }
                case .projects, .folder, .temporary: trail = [result]
                case .directory(let entry):
                    if refreshing && !trail.isEmpty { trail.removeLast() }
                    if refreshing, entry.isArea, let area = entry.area { overview?.breakdowns[area] = result }
                    trail.append(result)
                }
            } catch is CancellationError { return }
            catch {
                guard generation == token else { return }
                if request.isTemporary {
                    message = "Couldn’t measure \(request.title). Check the folder name and permissions. Choose a private folder you own directly inside /private/tmp. Shared folders and links are skipped."
                } else if let restriction = error as? FileScanLocation.Restriction, let url = request.url {
                    message = restriction.guidance(for: url)
                } else {
                    message = "Couldn’t inspect \(request.title). Choose an accessible local folder in your home directory or check access in System Settings."
                }
            }
        }
    }

    func cancel() {
        operation?.cancel()
        endScan()
    }

    private func endScan() {
        generation = nil
        operation = nil
        progress = nil
        measuredAreas.removeAll()
    }

    func back(to depth: Int) {
        guard !scanning, depth >= 0, depth <= trail.count else { return }
        message = nil
        trail.removeLast(trail.count - depth)
    }

    func setTracking(_ enabled: Bool) {
        tracksChanges = enabled
        UserDefaults.standard.set(!enabled, forKey: Self.privateKey)
    }

    func clearHistory() {
        history = []
        UserDefaults.standard.removeObject(forKey: Self.historyKey)
    }

    private func remember(_ listing: StorageListing) {
        var totals: [String: Int64] = [:]
        for row in listing.entries where !row.incomplete {
            if let area = row.area, let bytes = row.bytes { totals[area.rawValue] = bytes }
        }
        guard !totals.isEmpty else { return }
        let sample = StorageSample(date: listing.date, available: volume.map { Int64($0.available) }, totals: totals)
        history = Array(history.suffix(11)) + [sample]
        if let data = try? JSONEncoder().encode(history) { UserDefaults.standard.set(data, forKey: Self.historyKey) }
    }
}

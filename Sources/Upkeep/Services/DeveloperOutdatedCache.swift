import CryptoKit
import Foundation

typealias DeveloperCommandResult = (data: Data, status: Int32)

/// Reuses a package manager's slow "outdated" result while its installed
/// inventory is byte-for-byte unchanged. Installing, updating, or removing a
/// package (in Upkeep or elsewhere) changes the inventory and so forces a fresh
/// check; otherwise a result is reused for at most `maximumAge`.
///
/// The packaged app keeps entries in its Caches folder so the first check after
/// launch can reuse them too. Tests and benchmarks use memory only.
actor DeveloperOutdatedCache {
    static let shared = DeveloperOutdatedCache(
        fileURL: Bundle.main.bundleIdentifier == InstalledApp.upkeepBundleIdentifier ? defaultFileURL() : nil
    )
    static let maximumAge: TimeInterval = 30 * 60
    static let maximumEntries = 64

    // Bound the retained command output as well as the number of executables.
    private static let maximumResultBytes = 4 * 1_024 * 1_024
    private static let maximumFileBytes = 8 * 1_024 * 1_024

    private struct Entry: Codable {
        let inventoryDigest: Data
        let outdated: Data
        let outdatedStatus: Int32
        let date: Date
    }

    private let fileURL: URL?
    private var entries: [String: Entry] = [:]
    private var loaded = false

    init(fileURL: URL? = nil) {
        self.fileURL = fileURL
    }

    static func defaultFileURL() -> URL {
        let root = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return root.appendingPathComponent("\(InstalledApp.upkeepBundleIdentifier)/developer-outdated.json")
    }

    private func isFresh(_ entry: Entry, now: Date) -> Bool {
        let age = now.timeIntervalSince(entry.date)
        // A date in the future (for example after a clock change) is not trusted.
        return age >= -60 && age < Self.maximumAge
    }

    private func fresh(for key: String, now: Date) -> Entry? {
        loadIfNeeded()
        guard let entry = entries[key], isFresh(entry, now: now) else {
            entries[key] = nil
            return nil
        }
        return entry
    }

    private func store(_ key: String, digest: Data, outdated: DeveloperCommandResult, at date: Date) {
        guard outdated.data.count <= Self.maximumResultBytes, !Task.isCancelled else { return }
        loadIfNeeded()
        entries[key] = Entry(inventoryDigest: digest, outdated: outdated.data,
                             outdatedStatus: outdated.status, date: date)
        trim(now: date)
        persist()
    }

    func removeAll() {
        entries.removeAll()
        loaded = true
        if let fileURL { try? FileManager.default.removeItem(at: fileURL) }
    }

    private func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        guard let fileURL,
              let attributes = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? NSNumber, size.intValue <= Self.maximumFileBytes,
              let data = try? Data(contentsOf: fileURL, options: .mappedIfSafe),
              let stored = try? JSONDecoder().decode([String: Entry].self, from: data) else { return }
        entries = stored
        trim(now: Date())
    }

    private func trim(now: Date) {
        var bytes = 0
        for (key, entry) in entries {
            if !isFresh(entry, now: now) { entries[key] = nil }
            else { bytes += entry.outdated.count }
        }
        guard entries.count > Self.maximumEntries || bytes > Self.maximumResultBytes else { return }
        for (key, entry) in entries.sorted(by: { $0.value.date < $1.value.date }) {
            entries[key] = nil
            bytes -= entry.outdated.count
            if entries.count <= Self.maximumEntries, bytes <= Self.maximumResultBytes { break }
        }
    }

    private func persist() {
        guard let fileURL, let data = try? JSONEncoder().encode(entries),
              data.count <= Self.maximumFileBytes else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }

    /// Runs the inventory and outdated commands for one executable.
    /// - With no fresh entry, both run together (the fastest cold path).
    /// - With a fresh entry, only the inventory runs; the cached outdated
    ///   result is used if the inventory matches, otherwise outdated runs too.
    /// Only successful, parseable results are stored.
    func inventoryAndOutdated(
        key: String,
        now: @Sendable () -> Date = Date.init,
        inventory runInventory: @Sendable () async -> DeveloperCommandResult,
        outdated runOutdated: @Sendable () async -> DeveloperCommandResult,
        isCacheable: @Sendable (_ inventory: DeveloperCommandResult, _ outdated: DeveloperCommandResult) -> Bool
    ) async -> (inventory: DeveloperCommandResult, outdated: DeveloperCommandResult, reused: Bool) {
        let inventory: DeveloperCommandResult
        let outdated: DeveloperCommandResult
        let digest: Data
        if let cached = fresh(for: key, now: now()) {
            inventory = await runInventory()
            digest = Data(SHA256.hash(data: inventory.data))
            if inventory.status == 0, isFresh(cached, now: now()), digest == cached.inventoryDigest {
                return (inventory, (cached.outdated, cached.outdatedStatus), true)
            }
            outdated = await runOutdated()
        } else {
            async let inventoryCommand = runInventory()
            async let outdatedCommand = runOutdated()
            inventory = await inventoryCommand
            digest = Data(SHA256.hash(data: inventory.data))
            outdated = await outdatedCommand
        }
        if inventory.status == 0, !Task.isCancelled, isCacheable(inventory, outdated) {
            store(key, digest: digest, outdated: outdated, at: now())
        }
        return (inventory, outdated, false)
    }
}

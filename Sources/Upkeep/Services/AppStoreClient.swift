import Foundation

struct AppStoreClient: Sendable {
    /// iTunes lookup accepts a comma-separated `bundleId` list. Keep URLs short
    /// and the blast radius of a failed request small.
    static let lookupBatchSize = 50

    func update(for app: InstalledApp) async throws -> AvailableUpdate? {
        guard app.updateManagement == .appStore, let bundleID = app.bundleIdentifier else { return nil }
        do {
            let results = try await lookup(bundleIDs: [bundleID], platform: app.isWrappedIOSApp ? .mobile : .mac)
            return Self.update(for: app, lookupResult: results[Self.lookupKey(bundleID)])
        } catch { throw UpdateSourceError(error) }
    }

    /// Batched equivalent of `update(for:)`, keyed by `InstalledApp.id`. Apps
    /// that are not App Store managed map to `.success(nil)`; a failed lookup
    /// request fails every app in that batch.
    func updates(for apps: [InstalledApp]) async -> [String: Swift.Result<AvailableUpdate?, any Error>] {
        var outcomes: [String: Swift.Result<AvailableUpdate?, any Error>] = [:]
        var eligible: [(app: InstalledApp, bundleID: String)] = []
        for app in apps {
            if app.updateManagement == .appStore, let bundleID = app.bundleIdentifier {
                eligible.append((app, bundleID))
            } else {
                outcomes[app.id] = .success(nil)
            }
        }
        await withTaskGroup(of: [(String, Swift.Result<AvailableUpdate?, any Error>)].self) { group in
            // A universal purchase can have different Mac and iOS versions under one ID.
            for (wrapped, apps) in Dictionary(grouping: eligible, by: { $0.app.isWrappedIOSApp }) {
                for start in stride(from: 0, to: apps.count, by: Self.lookupBatchSize) {
                    let chunk = apps[start..<min(start + Self.lookupBatchSize, apps.count)]
                    group.addTask {
                        let bundleIDs = Array(Set(chunk.map(\.bundleID))).sorted()
                        do {
                            let results = try await lookup(bundleIDs: bundleIDs, platform: wrapped ? .mobile : .mac)
                            return chunk.map { entry in
                                let result = results[Self.lookupKey(entry.bundleID)]
                                return (entry.app.id, .success(Self.update(for: entry.app, lookupResult: result)))
                            }
                        } catch {
                            let failure = UpdateSourceError(error)
                            return chunk.map { ($0.app.id, .failure(failure)) }
                        }
                    }
                }
            }
            for await chunkOutcomes in group {
                for (id, outcome) in chunkOutcomes { outcomes[id] = outcome }
            }
        }
        return outcomes
    }

    /// Single place that turns an iTunes lookup result (or its absence) into
    /// an update for one installed app. `nil` means the bundle ID was not in
    /// the lookup response.
    static func update(for app: InstalledApp, lookupResult result: LookupResult?) -> AvailableUpdate? {
        guard let result, let id = app.bundleIdentifier, result.bundleId?.lowercased() == lookupKey(id),
              app.isWrappedIOSApp || AppCompatibility.current.permits(minimum: result.minimumOsVersion),
              VersionComparator.isNewer(result.version, than: app.installedVersion) else { return nil }
        return AvailableUpdate(
            app: app,
            availableVersion: result.version,
            source: .appStore,
            releaseNotes: result.releaseNotes,
            actionURL: result.trackViewUrl.flatMap(URL.init(string:)),
            homebrewToken: nil
        )
    }

    static func lookupKey(_ bundleID: String) -> String { bundleID.lowercased() }

    /// The iTunes lookup defaults to the US storefront; apps sold only in other
    /// regions are missing there.
    static var storefrontCountry: String? {
        Locale.current.region?.identifier.lowercased()
    }

    enum Platform: String {
        case mac = "desktopSoftware"
        case mobile = "software"
    }

    /// Descriptions may use either platform. Updates use only the installed one.
    func lookup(bundleIDs: [String]) async throws -> [String: LookupResult] {
        var results: [String: LookupResult] = [:]
        var remaining = bundleIDs
        for platform in [Platform.mac, .mobile] where !remaining.isEmpty {
            let found = try await lookup(bundleIDs: remaining, platform: platform)
            results.merge(found) { first, _ in first }
            remaining = remaining.filter { results[Self.lookupKey($0)] == nil }
        }
        return results
    }

    func lookup(bundleIDs: [String], platform: Platform) async throws -> [String: LookupResult] {
        guard !bundleIDs.isEmpty else { return [:] }
        let data = try await request(items: [.init(name: "bundleId", value: bundleIDs.joined(separator: ","))],
                                     platform: platform)
        return try Self.decodeLookup(data, requestedBundleIDs: bundleIDs, platform: platform)
    }

    func request(path: String = "lookup", items: [URLQueryItem], platform: Platform = .mac,
                 publicChart: Bool = false) async throws -> Data {
        var components = URLComponents(string: "https://itunes.apple.com/" + path)
        components?.queryItems = items + [
            URLQueryItem(name: "entity", value: platform.rawValue),
            URLQueryItem(name: "country", value: Self.storefrontCountry ?? "us")
        ]
        // A literal '+' (e.g. C++) must survive form-style decoding.
        if let query = components?.percentEncodedQuery {
            components?.percentEncodedQuery = query.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let url = components?.url else { throw UpdateSourceError.invalidResponse }
        return try await fetch(url, publicChart: publicChart)
    }

    func fetch(_ url: URL, publicChart: Bool) async throws -> Data {
        guard publicChart else { return try await PublisherHTTPClient.data(from: url) }
        return try await PublisherResponseCache.shared.data(for: url.absoluteString, maximumAge: 15 * 60) {
            try await PublisherHTTPClient.data(from: url)
        }
    }

    static func decodeLookup(_ data: Data, requestedBundleIDs: [String],
                             platform: Platform? = nil) throws -> [String: LookupResult] {
        let requested = Set(requestedBundleIDs.map(lookupKey))
        var results: [String: LookupResult] = [:]
        for result in try decodeResults(data) {
            // Select the platform before deduplicating a universal purchase.
            if let platform, result.platform != platform { continue }
            guard let bundleID = result.bundleId else { continue }
            let key = lookupKey(bundleID)
            if requested.contains(key), results[key] == nil { results[key] = result }
        }
        return results
    }

    static func decodeResults(_ data: Data) throws -> [LookupResult] {
        do { return try JSONDecoder().decode(LookupResponse.self, from: data).results }
        catch { throw UpdateSourceError.malformedData(error.localizedDescription) }
    }

    private struct LookupResponse: Decodable {
        let results: [LookupResult]
    }

    struct LookupResult: Decodable, Sendable {
        let bundleId: String?
        let version: String
        let releaseNotes: String?
        let trackViewUrl: String?
        var description: String? = nil
        var trackId: Int64?
        var trackName: String?
        var artistName: String?
        var price: Double?
        var minimumOsVersion: String?
        var kind: String?
        var supportedDevices: [String]?

        var platform: Platform? {
            if kind == "mac-software" { return .mac }
            guard kind == "software", let supportedDevices else { return nil }
            // Some iOS records also list the Mac. The desktop result for a
            // universal purchase can list a companion Apple Watch as well.
            if supportedDevices.contains(where: { $0.hasPrefix("iPhone") || $0.hasPrefix("iPad") || $0.hasPrefix("iPod") }) {
                return .mobile
            }
            return supportedDevices.contains("MacDesktop-MacDesktop") ? .mac : nil
        }
    }
}

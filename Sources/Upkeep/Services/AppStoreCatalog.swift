import Foundation

/// Apple uses these category identifiers on its Mac chart pages. The old
/// genre-filtered RSS feed can return iPhone rankings for the same numbers.
struct StoreChart: Hashable, Sendable {
    struct Category: Hashable, Sendable {
        let id: Int
        let name: String

        init(_ id: Int, _ name: String) {
            self.id = id
            self.name = name
        }
    }

    static let all = Category(36, "All Categories")
    static let categories: [Category] = [
        all, .init(6000, "Business"), .init(6026, "Developer Tools"), .init(6017, "Education"),
        .init(6016, "Entertainment"), .init(6015, "Finance"), .init(6014, "Games"),
        .init(6027, "Graphics & Design"), .init(6013, "Health & Fitness"), .init(6012, "Lifestyle"),
        .init(6020, "Medical"), .init(6011, "Music"), .init(6009, "News"), .init(6008, "Photo & Video"),
        .init(6007, "Productivity"), .init(6006, "Reference"), .init(6005, "Social Networking"),
        .init(6004, "Sports"), .init(6003, "Travel"), .init(6002, "Utilities"), .init(6001, "Weather")
    ]

    var paid = false
    var category = all
}

/// Read-only Mac listings. An App Store search never changes who manages a local app.
struct StoreListing: Identifiable, Sendable {
    let id: Int64
    let name: String
    let developer: String?
    let bundleID: String
    let version: String
    let minimumOS: String?
    let page: URL

    var requiresNewerSystem: Bool { !AppCompatibility.current.permits(minimum: minimumOS) }

    init?(_ item: AppStoreClient.LookupResult) {
        let country = AppStoreClient.storefrontCountry ?? "us"
        guard item.platform == .mac, let id = item.trackId, id > 0,
              let name = item.trackName, !name.isEmpty, !item.version.isEmpty,
              let bundle = item.bundleId, !bundle.isEmpty,
              let page = URL(string: "https://apps.apple.com/\(country)/app/id\(id)?mt=12") else { return nil }
        self.id = id
        self.name = name
        developer = item.artistName
        bundleID = bundle
        version = item.version
        minimumOS = item.minimumOsVersion
        self.page = page
    }
}

extension AppStoreClient {
    static var storefrontName: String {
        let code = (storefrontCountry ?? "us").uppercased()
        return Locale.current.localizedString(forRegionCode: code) ?? code
    }

    func catalog(search: String, chart: StoreChart = StoreChart()) async throws -> [StoreListing] {
        let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
        if term.isEmpty { return try await chartApps(chart) }
        let domain = term.prefix(while: { $0 != "/" }).lowercased()
        let stores = ["apps.apple.com", "itunes.apple.com"]
        let isBareLink = stores.contains(domain) && term.contains("/")
        if isBareLink || term.contains("://") {
            // Extract only the numeric ID. Never request a pasted URL or submit its query string.
            guard let url = URL(string: isBareLink ? "https://" + term : term),
                  let host = url.host?.lowercased(), stores.contains(host),
                  url.lastPathComponent.hasPrefix("id"),
                  let id = Int64(url.lastPathComponent.dropFirst(2)), id > 0 else {
                throw UpdateSourceError.malformedData("Enter a Mac App Store link, name or ID.")
            }
            return try await macApps(ids: [id])
        }
        if let match = term.wholeMatch(of: /(?:id)?([0-9]{6,})/), let id = Int64(match.1), id > 0 {
            return try await macApps(ids: [id])
        }
        let dotted = term.wholeMatch(of: /[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+/) != nil
        if dotted {
            let matches = try await lookup(bundleIDs: [term], platform: .mac)
            // Two-part names like Any.do can also look like bundle IDs.
            // Keep exact matches and longer identifiers unambiguous.
            if !matches.isEmpty || term.split(separator: ".").count > 2 {
                return matches.values.compactMap(StoreListing.init)
            }
        }
        let data = try await request(path: "search", items: [
            .init(name: "term", value: term), .init(name: "media", value: "software"),
            .init(name: "limit", value: "100")
        ])
        var seen = Set<Int64>()
        return try Self.decodeResults(data).compactMap(StoreListing.init).filter {
            (!dotted || $0.name.localizedCaseInsensitiveContains(term)) && seen.insert($0.id).inserted
        }
    }

    private struct Chart: Decodable {
        struct Feed: Decodable { let entry: [Entry]? }
        struct Entry: Decodable { let id: Identifier }
        struct Identifier: Decodable { let attributes: [String: String] }
        let feed: Feed
    }

    private func chartApps(_ chart: StoreChart) async throws -> [StoreListing] {
        let country = Self.storefrontCountry ?? "us"
        // The general free feed is longer than the visible chart. Some
        // storefronts have an empty RSS feed even when the chart is live.
        if !chart.paid, chart.category == StoreChart.all,
           let ids = try? await topFreeIDs(country: country), !ids.isEmpty {
            return try await macApps(ids: ids, publicChart: true, paid: false)
        }
        try Task.checkCancellation()
        let mode = chart.paid ? "top-paid" : "top-free"
        let address = "https://apps.apple.com/\(country)/mac/charts/\(chart.category.id)?chart=\(mode)"
        guard let url = URL(string: address) else { throw UpdateSourceError.invalidResponse }
        let data = try await fetch(url, publicChart: true)
        let html = String(decoding: data, as: UTF8.self)
        // Only public links on the selected chart. Embedded data can include
        // the other chart too. Never follow a link taken from this page.
        guard html.contains("href=\"\(address)\"") else { throw UpdateSourceError.invalidResponse }
        let links = html.matches(of: /href="https:\/\/apps\.apple\.com\/([a-z]{2})\/app\/[^"\/?]+\/id([0-9]+)\?(?:platform=mac|mt=12)"/)
        var seen = Set<Int64>()
        let ids = links.prefix(100).compactMap { link -> Int64? in
            guard link.1 == country, let id = Int64(link.2), id > 0, seen.insert(id).inserted else { return nil }
            return id
        }
        return try await macApps(ids: ids, publicChart: true, paid: chart.paid)
    }

    private func topFreeIDs(country: String) async throws -> [Int64] {
        guard let url = URL(string: "https://itunes.apple.com/\(country)/rss/topfreemacapps/limit=100/json")
        else { throw UpdateSourceError.invalidResponse }
        let data = try await fetch(url, publicChart: true)
        let chart = try JSONDecoder().decode(Chart.self, from: data)
        var seen = Set<Int64>()
        return (chart.feed.entry ?? []).prefix(100).compactMap { entry -> Int64? in
            guard let value = entry.id.attributes["im:id"], let id = Int64(value), id > 0,
                  seen.insert(id).inserted else { return nil }
            return id
        }
    }

    /// Apple's chart supplies IDs, but only a desktop lookup supplies the Mac
    /// version. Lookups can be out of order or omit unavailable titles.
    private func macApps(ids: [Int64], publicChart: Bool = false, paid: Bool? = nil) async throws -> [StoreListing] {
        var found: [Int64: StoreListing] = [:]
        for start in stride(from: 0, to: ids.count, by: Self.lookupBatchSize) {
            try Task.checkCancellation()
            let batch = ids[start..<min(start + Self.lookupBatchSize, ids.count)]
            let data = try await request(items: [.init(name: "id", value: batch.map(String.init).joined(separator: ","))],
                                         publicChart: publicChart)
            for item in try Self.decodeResults(data) {
                guard let app = StoreListing(item) else { continue }
                if let paid {
                    guard let price = item.price, paid ? price > 0 : price == 0 else { continue }
                }
                found[app.id] = app
            }
        }
        return ids.compactMap { found[$0] }
    }
}

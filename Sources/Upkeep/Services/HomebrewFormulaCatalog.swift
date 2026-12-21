import Foundation

/// Public formulae with a prebuilt package for this Mac. This is independent
/// of the installed inventory, pinned versions and taps reported by brew.
/// https://formulae.brew.sh/docs/api/
struct FormulaListing: Codable, Identifiable, Sendable {
    let name: String
    let aliases: [String]
    let summary: String?
    let version: String
    var id: String { name }
    var isPreview: Bool { CatalogOnlyKind.hasPreviewLabel(version) }
    var page: URL? { URL(string: "https://formulae.brew.sh/formula/\(name)") }

    static func matching(_ entries: [Self], search: String) -> [Self] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return entries }
        var exact: [Self] = [], matches: [Self] = []
        for entry in entries {
            if entry.name == query || entry.aliases.contains(query) {
                exact.append(entry)
            } else if entry.name.contains(query) || entry.aliases.contains(where: { $0.contains(query) }) {
                matches.append(entry)
            }
        }
        return exact + matches
    }

    @concurrent
    static func load() async throws -> [Self] {
        let platform = CatalogCask.platform
        let mac = AppCompatibility.current
        guard !platform.hasSuffix("unknown") else {
            throw UpdateSourceError.malformedData("Homebrew’s Mac platform could not be identified.")
        }
        // Cache only the public listing fields. The full index includes
        // dependency trees and binary metadata for other operating systems.
        let data = try await PublisherResponseCache.shared.data(
            for: "homebrew-formulae-v1-\(platform)-\(mac.systemVersion)", maximumAge: 6 * 60 * 60
        ) {
            let url = URL(string: "https://formulae.brew.sh/api/formula.json")!
            let raw = try await PublisherHTTPClient.data(from: url, timeout: 30)
            let records = try JSONDecoder().decode([Record].self, from: raw)
            let listings = records.compactMap { $0.listing(for: platform, mac: mac) }
            guard !listings.isEmpty else { throw UpdateSourceError.invalidResponse }
            return try JSONEncoder().encode(listings)
        }
        return try JSONDecoder().decode([Self].self, from: data)
    }

    private struct Record: Decodable {
        struct Versions: Decodable { let stable: String? }
        struct Bottle: Decodable {
            struct Build: Decodable {
                struct File: Decodable { let url, sha256: String }
                let files: [String: File]
            }
            let stable: Build?
        }
        struct Variation: Decodable {
            let disabled, deprecated: Bool?
            let requirements: [Requirement]?
        }
        struct Requirement: Decodable {
            let name: String
            let version: String?
            let specs: [String]

            // An "all" bottle can still be Linux-only. Xcode and local
            // installation prerequisites remain Homebrew's responsibility.
            func allows(_ mac: AppCompatibility) -> Bool {
                guard specs.contains("stable") else { return true }
                switch name {
                case "macos": return mac.permits(minimum: version)
                case "arch": return version == (mac.isAppleSilicon ? "arm64" : "x86_64")
                case "xcode": return true
                default: return false
                }
            }
        }

        let name: String
        let aliases: [String]
        let desc: String?
        let versions: Versions
        let revision: Int
        let disabled, deprecated: Bool
        let requirements: [Requirement]
        let variations: [String: Variation]
        let bottle: Bottle

        func listing(for platform: String, mac: AppCompatibility) -> FormulaListing? {
            let variation = variations[platform]
            guard !(variation?.disabled ?? disabled), !(variation?.deprecated ?? deprecated),
                  name.wholeMatch(of: /[a-z0-9][a-z0-9._+-]*(?:@[a-z0-9][a-z0-9._+-]*)?/) != nil,
                  let stable = versions.stable, stable != "latest", !stable.isEmpty, revision >= 0,
                  let files = bottle.stable?.files, let file = files[platform] ?? files["all"],
                  file.url.hasPrefix("https://ghcr.io/v2/homebrew/core/"),
                  file.sha256.wholeMatch(of: /[a-f0-9]{64}/) != nil,
                  (variation?.requirements ?? requirements).allSatisfy({ $0.allows(mac) })
            else { return nil }
            let version = revision == 0 ? stable : "\(stable)_\(revision)"
            return FormulaListing(name: name, aliases: aliases, summary: desc, version: version)
        }
    }
}

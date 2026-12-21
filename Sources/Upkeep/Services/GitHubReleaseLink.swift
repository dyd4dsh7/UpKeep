import Foundation

/// A single product with a stable release link and predictable Mac archive.
/// https://docs.github.com/en/repositories/releasing-projects-on-github/linking-to-releases
struct GitHubReleaseLink: Hashable, Sendable {
    let name: String
    let bundleID: String
    let repository: String
    let tagPrefix: String
    private let archive: String
    private let intelArchive: String?
    private let requiresAppleSilicon: Bool
    private let minimumOS: String?
    let isCatalogOnly: Bool

    init(_ name: String, _ bundleID: String, _ repository: String, _ archive: String,
         prefix: String = "v", intel: String? = nil, armOnly: Bool = false, minimumOS: String? = nil,
         catalogOnly: Bool = false) {
        self.name = name
        self.bundleID = bundleID
        self.repository = repository
        self.tagPrefix = prefix
        self.archive = archive
        self.intelArchive = intel
        self.requiresAppleSilicon = armOnly
        self.minimumOS = minimumOS
        self.isCatalogOnly = catalogOnly
    }

    func supports(intel: Bool) -> Bool {
        (!intel || !requiresAppleSilicon) && AppCompatibility.current.permits(minimum: minimumOS)
    }

    private func version(from tag: String) -> String? {
        guard tag.hasPrefix(tagPrefix) else { return nil }
        let value = tag.dropFirst(tagPrefix.count)
        if bundleID == "com.github.wez.wezterm" {
            guard value.wholeMatch(of: /[0-9]{8}-[0-9]{6}-[0-9a-f]{8}/) != nil else { return nil }
            return String(value)
        }
        // UTM sometimes respins the Mac package without changing its marketing version.
        if bundleID == "com.utmapp.utm",
           let match = value.wholeMatch(of: /([0-9]+\.[0-9]+\.[0-9]+)-[0-9]+/) {
            return String(match.1)
        }
        guard value.wholeMatch(of: /[0-9]+(?:\.[0-9]+){1,4}/) != nil else { return nil }
        return String(value)
    }

    func latestRelease(intel: Bool, checkEarlierTags: Bool = true) async throws -> (version: String, page: URL) {
        let unavailable = UpdateSourceError.malformedData("The latest \(name) release did not include the expected Mac archive.")
        let base = "https://github.com/\(repository)/releases"
        guard supports(intel: intel) else { throw unavailable }
        let template = intel ? intelArchive ?? archive : archive
        // A tag alone could refer to a release for another platform. Confirm
        // the exact file on that tag, including its CPU designation.
        let data = try await PublisherResponseCache.shared.data(
            for: "github-mac-link-\(repository)-\(tagPrefix)-\(template)", maximumAge: 60 * 60
        ) {
            let page = try await githubLatestReleasePage(repository: repository)
            guard page.deletingLastPathComponent().path.lowercased() == "/\(repository.lowercased())/releases/tag",
                  let version = version(from: page.lastPathComponent) else { throw unavailable }
            func checkedTag(_ tag: String, version: String) async throws -> Data {
                let expected = template.replacingOccurrences(of: "{version}", with: version)
                guard let asset = URL(string: "\(base)/download/\(tag)/\(expected)") else { throw unavailable }
                let headers = try await PublisherHTTPClient.headers(from: asset)
                guard headers.url?.host?.lowercased() == "release-assets.githubusercontent.com",
                      PublisherHTTPClient.attachmentName(in: headers) == expected,
                      headers.mimeType != "text/html" else { throw unavailable }
                return Data(tag.utf8)
            }
            do {
                return try await checkedTag(page.lastPathComponent, version: version)
            } catch UpdateSourceError.httpStatus(404) where checkEarlierTags {
                // Publishers can create a tag before the Mac build is ready.
                // Require the same download checks for any earlier release.
                try Task.checkCancellation()
                guard let previous = try await earlierRelease(than: version, template: template) else { throw unavailable }
                return try await checkedTag(previous.tag, version: previous.version)
            }
        }
        let tag = String(decoding: data, as: UTF8.self)
        guard let version = version(from: tag), let page = URL(string: "\(base)/tag/\(tag)") else { throw unavailable }
        return (version, page)
    }

    private func earlierRelease(than latest: String, template: String) async throws -> (tag: String, version: String)? {
        struct Release: Codable, Sendable {
            struct Asset: Codable {
                let name, state: String
                let size: Int
            }
            let tag_name: String
            let prerelease, draft: Bool
            let assets: [Asset]
        }
        guard let url = URL(string: "https://api.github.com/repos/\(repository)/releases?per_page=10") else { return nil }
        let releases: [Release] = try await GitHubClient.cachedReleases(
            at: url, key: "github-mac-earlier-\(repository)", maximumAge: 60 * 60
        )
        var best: (tag: String, version: String)?
        for release in releases where !release.draft && !release.prerelease {
            guard let value = version(from: release.tag_name),
                  VersionComparator.isNewer(latest, than: value) else { continue }
            let file = template.replacingOccurrences(of: "{version}", with: value)
            guard release.assets.contains(where: { $0.name == file && $0.state == "uploaded" && $0.size > 0 })
            else { continue }
            if let best, !VersionComparator.isNewer(value, than: best.version) { continue }
            best = (release.tag_name, value)
        }
        return best
    }

    static let t3Code = Self("T3 Code (Beta)", "com.t3tools.t3code", "pingdotgg/t3code",
                             "T3-Code-{version}-arm64.dmg", intel: "T3-Code-{version}-x64.dmg")

    static let all: [Self] = [
        t3Code,
        // Donut's nightly can use the same version and identifier as stable.
        // WezTerm publishes a timestamp and commit instead of a dotted version.
        .init("Donut Browser", "com.donutbrowser", "donutbrowser/donutbrowser",
              "Donut_{version}_aarch64.dmg", armOnly: true, catalogOnly: true),
        .init("WezTerm", "com.github.wez.wezterm", "wezterm/wezterm",
              "WezTerm-macos-{version}.zip", prefix: "", catalogOnly: true),
        .init("OpenUsage", "com.robinebers.openusage", "robinebers/openusage", "OpenUsage-{version}.dmg", minimumOS: "15"),
        .init("PureMac", "com.puremac.app", "momenbasel/PureMac", "PureMac-{version}.dmg"),
        .init("SideX", "dev.sidex.app", "Sidenai/sidex", "SideX_{version}_universal.dmg"),
        .init("Stats", "eu.exelban.stats", "exelban/stats", "Stats.dmg"),
        .init("Witsy", "com.nabocorp.witsy", "Kochava-Studios/witsy", "Witsy-{version}-darwin-arm64.dmg",
              intel: "Witsy-{version}-darwin-x64.dmg")
    ] + ["AniCraft", "DeckCraft", "DesignCraft", "EffectCraft", "FigCraft", "FilmCraft",
         "MaterialCraft", "PdfCraft", "TextureCraft", "WordCraft"].map { name in
        // The packaging/macos/Info.plist.in in each repository sets the main bundle identifier.
        let slug = name.lowercased()
        return Self(name, "ai.storyteller.\(slug)", "storytold/\(slug)", "\(slug)-{version}-macos-universal.dmg")
    } + reviewed
}

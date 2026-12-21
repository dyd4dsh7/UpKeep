import Foundation

struct MozillaUpdateClient: Sendable {
    var onSource: (@Sendable (URL) async -> Void)? = nil

    /// Browser channels follow the installed build and vendor services report
    /// stable releases. `includePrereleases` only applies to Electron feeds,
    /// whose manifest can offer any version.
    func update(for app: InstalledApp, includePrereleases: Bool = false) async throws -> AvailableUpdate? {
        if let product = app.vendorUpdateProduct {
            return try await VendorUpdateClient().update(for: app, product: product)
        }
        do {
            let latest: String?
            let comparisonLatest: String?
            let sourceName: String
            if let channel = app.mozillaUpdateChannel,
               let product = app.mozillaUpdateProduct {
                latest = try await mozillaVersion(for: product, channel: channel, installedVersion: app.installedVersion)
                comparisonLatest = latest
                sourceName = product == .firefox ? "Mozilla Firefox" : "Mozilla Thunderbird"
            } else if let channel = app.chromiumUpdateChannel {
                latest = try await chromiumVersion(for: channel, intel: app.architecture == .intel || !AppArchitectureInspector.isAppleSilicon)
                comparisonLatest = latest
                sourceName = "Google Chrome"
            } else if let channel = app.braveUpdateChannel {
                let brave = try await braveVersion(
                    for: channel,
                    installedBundleVersion: app.installedVersion,
                    intel: app.architecture == .intel || !AppArchitectureInspector.isAppleSilicon
                )
                latest = brave?.display
                comparisonLatest = brave?.product
                sourceName = "Brave"
            } else if let manifestURL = app.electronUpdateFeedURL {
                latest = ElectronUpdateFeed.offeredVersion(
                    try await ElectronUpdateFeed.latestVersion(from: manifestURL),
                    installedVersion: app.installedVersion,
                    includePrereleases: includePrereleases
                )
                comparisonLatest = latest
                sourceName = app.name
            } else {
                return nil
            }

            let installed = app.braveUpdateChannel == nil
                ? app.installedVersion
                : Self.braveProductVersion(app.installedVersion)
            guard let latest,
                  let comparisonLatest,
                  VersionComparator.isNewer(comparisonLatest, than: installed)
            else { return nil }

            return AvailableUpdate(
                app: app,
                availableVersion: latest,
                source: .developer,
                releaseNotes: "Available from \(sourceName)’s official update service.",
                actionURL: nil,
                homebrewToken: nil,
                sourcePrereleaseChannel: app.browserPrereleaseChannel,
                requiresInAppInstallation: true
            )
        } catch let error as UpdateSourceError {
            throw error
        } catch {
            throw UpdateSourceError(error)
        }
    }

    static func latestVersion(
        for channel: MozillaUpdateChannel,
        product: MozillaUpdateProduct = .firefox,
        installedVersion: String,
        versions: [String: String]
    ) -> String? {
        if product == .thunderbird {
            return latestThunderbirdVersion(
                for: channel,
                installedVersion: installedVersion,
                versions: versions
            )
        }
        switch channel {
        case .release:
            return versions["LATEST_FIREFOX_VERSION"]
        case .beta:
            return versions["LATEST_FIREFOX_RELEASED_DEVEL_VERSION"]
                ?? versions["LATEST_FIREFOX_DEVEL_VERSION"]
        case .developerEdition:
            return versions["FIREFOX_DEVEDITION"]
                ?? versions["LATEST_FIREFOX_DEVEL_VERSION"]
        case .nightly:
            return versions["FIREFOX_NIGHTLY"]
        case .esr:
            let installedMajor = installedVersion.prefix { $0.isNumber }
            return versions
                .filter { $0.key.hasPrefix("FIREFOX_ESR") }
                .map(\.value)
                .filter { $0.prefix { $0.isNumber } == installedMajor }
                .max {
                    VersionComparator.compare($0, $1) == .orderedAscending
                }
        }
    }

    private static func latestThunderbirdVersion(
        for channel: MozillaUpdateChannel,
        installedVersion: String,
        versions: [String: String]
    ) -> String? {
        switch channel {
        case .release:
            return versions["LATEST_THUNDERBIRD_VERSION"]
        case .beta, .developerEdition:
            return versions["LATEST_THUNDERBIRD_DEVEL_VERSION"]
        case .nightly:
            return versions["LATEST_THUNDERBIRD_NIGHTLY_VERSION"]
        case .esr:
            let installedMajor = installedVersion.prefix { $0.isNumber }
            return versions
                .filter { $0.key.hasPrefix("THUNDERBIRD_ESR") }
                .map(\.value)
                .filter { !$0.isEmpty && $0.prefix { $0.isNumber } == installedMajor }
                .max {
                    VersionComparator.compare($0, $1) == .orderedAscending
                }
        }
    }

    static func braveProductVersion(_ bundleVersion: String) -> String {
        let components = bundleVersion.split(separator: ".")
        guard components.count >= 4, components[1] == "1" else { return bundleVersion }
        return components.dropFirst().joined(separator: ".")
    }

    static func newestBraveRelease(
        for channel: BraveUpdateChannel,
        releases: [BraveRelease]
    ) -> BraveRelease? {
        let prefix = switch channel {
        case .release: "Release "
        case .beta: "Beta "
        case .dev: "Dev "
        case .nightly: "Nightly "
        }
        return releases
            .filter {
                $0.draft != true
                    && $0.name.hasPrefix(prefix)
                    && (channel != .release || $0.prerelease != true)
            }
            .max {
                let left = $0.tagName.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
                let right = $1.tagName.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
                return VersionComparator.compare(left, right) == .orderedAscending
            }
    }

    static func braveBundleVersion(productVersion: String, releaseName: String) -> String {
        let pattern = #"Chromium\s+(\d+)\."#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(
                in: releaseName,
                range: NSRange(releaseName.startIndex..., in: releaseName)
              ),
              let range = Range(match.range(at: 1), in: releaseName)
        else { return productVersion }
        return "\(releaseName[range]).\(productVersion)"
    }

    func mozillaVersion(for product: MozillaUpdateProduct, channel: MozillaUpdateChannel,
                        installedVersion: String? = nil) async throws -> String? {
        let url = URL(string: "https://product-details.mozilla.org/1.0/\(product.rawValue)_versions.json")!
        let versions = try await JSONDecoder().decode([String: String].self, from: fetch(url))
        // Browsing shows the current ESR. Installed copies stay on their own ESR major.
        if channel == .esr, installedVersion == nil {
            return versions[product == .firefox ? "FIREFOX_ESR" : "THUNDERBIRD_ESR"]
        }
        return Self.latestVersion(for: channel, product: product, installedVersion: installedVersion ?? "", versions: versions)
    }

    func chromiumVersion(for channel: ChromiumUpdateChannel, intel: Bool) async throws -> String? {
        let platform = intel ? "mac" : "mac_arm64"
        let url = URL(
            string: "https://versionhistory.googleapis.com/v1/chrome/platforms/\(platform)/channels/\(channel.rawValue)/versions?page_size=20"
        )!
        let response = try JSONDecoder().decode(
            ChromiumVersionsResponse.self,
            from: try await fetch(url)
        )
        return response.versions.map(\.version).max {
            VersionComparator.compare($0, $1) == .orderedAscending
        }
    }

    private func braveVersion(
        for channel: BraveUpdateChannel,
        installedBundleVersion: String,
        intel: Bool
    ) async throws -> (product: String, display: String)? {
        // Current Mac builds use Brave's product version. Older builds include
        // the Chromium major, which is only published in the release name.
        if channel != .dev, Self.braveProductVersion(installedBundleVersion) == installedBundleVersion {
            let feed = PublicAppcast.brave(channel)
            let url = feed.url(intel: intel)
            let data = try await SparkleClient.appcastData(from: url)
            guard let item = SparkleFeedParser(data: data, baseURL: url).parse(includePrereleases: channel != .release),
                  item.hasMarketingVersion else { throw UpdateSourceError.malformedData("No compatible Brave Mac release.") }
            return (item.version, item.version)
        }
        let url = URL(
            string: "https://api.github.com/repos/brave/brave-browser/releases?per_page=100"
        )!
        let releases: [BraveRelease]
        do {
            releases = try await GitHubClient.cachedReleases(at: url, key: "github-brave_brave-browser")
        } catch {
            releases = try await GitHubAtomClient.entries(
                repository: "brave/brave-browser"
            ).map {
                BraveRelease(
                    tagName: $0.tagName,
                    name: $0.title,
                    prerelease: !$0.title.hasPrefix("Release "),
                    draft: false
                )
            }
        }
        guard let release = Self.newestBraveRelease(for: channel, releases: releases) else {
            return nil
        }
        let product = release.tagName.trimmingCharacters(
            in: CharacterSet(charactersIn: "vV")
        )
        let display = installedBundleVersion.split(separator: ".").count >= 4
            ? Self.braveBundleVersion(productVersion: product, releaseName: release.name)
            : product
        return (product, display)
    }

    private func fetch(_ url: URL) async throws -> Data {
        await onSource?(url)
        return try await PublisherResponseCache.shared.data(for: "browser-" + url.absoluteString, maximumAge: 10 * 60) {
            try await PublisherHTTPClient.data(from: url, accepting: "application/json")
        }
    }

    struct BraveRelease: Codable, Equatable, Sendable {
        let tagName: String
        let name: String
        let prerelease: Bool?
        let draft: Bool?

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case name, prerelease, draft
        }
    }

    private struct ChromiumVersionsResponse: Decodable {
        struct Version: Decodable { let version: String }
        let versions: [Version]
    }
}

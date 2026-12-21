import Foundation

struct GitHubClient: Sendable {
    static func normalizedRepository(_ value: String) -> String? {
        var candidate = value.trimmingCharacters(in: .whitespacesAndNewlines)
        candidate = candidate.replacingOccurrences(
            of: #"^https?://github\.com/"#,
            with: "",
            options: [.regularExpression, .caseInsensitive]
        )
        candidate = candidate.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if candidate.hasSuffix(".git") { candidate.removeLast(4) }
        let parts = candidate.split(separator: "/", omittingEmptySubsequences: true)
        guard parts.count == 2,
              parts.allSatisfy({ part in
                  !part.isEmpty && part.allSatisfy {
                      $0.isLetter || $0.isNumber || "-._".contains($0)
                  }
              })
        else { return nil }
        return parts.map(String.init).joined(separator: "/")
    }

    func validateRepository(_ value: String) async throws -> String {
        guard let repository = Self.normalizedRepository(value) else {
            throw UpdateSourceError.malformedData("Enter a GitHub repository as owner/project.")
        }
        let releases = try await fetchReleases(repository: repository)
        guard releases.contains(where: { $0.draft != true }) else {
            throw UpdateSourceError.malformedData(
                "That repository does not have any published releases."
            )
        }
        return repository
    }

    func update(for app: InstalledApp, includePrereleases: Bool = false) async throws -> AvailableUpdate? {
        guard let repository = app.githubRepository else { return nil }

        do {
            if let product = app.fallbackGitHubProduct {
                let intel = app.architecture == .intel || !AppArchitectureInspector.isAppleSilicon
                let release = try await product.latestRelease(intel: intel)
                guard VersionComparator.isNewer(release.version, than: app.installedVersion) else { return nil }
                return AvailableUpdate(
                    app: app, availableVersion: release.version, source: .github,
                    releaseNotes: "The publisher lists a Mac release of \(product.name) on GitHub.",
                    actionURL: release.page, homebrewToken: nil, requiresInAppInstallation: app.hasBuiltInUpdater
                )
            }
            let releases = try await fetchReleases(repository: repository)
            let release = Self.newestRelease(
                in: releases,
                matching: app,
                includePrereleases: includePrereleases
            )
            guard let release else { return nil }
            guard let version = Self.version(from: release.tagName, matching: app) else { return nil }
            guard VersionComparator.isNewer(version, than: app.installedVersion) else { return nil }
            return AvailableUpdate(
                app: app,
                availableVersion: version,
                source: .github,
                releaseNotes: release.body.map(ReleaseNotesHTML.markdown(fromMarkdownWithHTML:)),
                actionURL: Self.installableAsset(in: release, for: app)?.downloadURL
                    ?? URL(string: release.htmlUrl),
                homebrewToken: nil,
                sourcePrereleaseChannel: release.prereleaseChannel,
                requiresInAppInstallation: app.hasBuiltInUpdater
            )
        } catch { throw UpdateSourceError(error) }
    }

    /// Store the validator alongside the exact release list it describes in
    /// one atomic write. Older cache files contain a bare array of releases.
    private struct ReleasePage<Item: Codable>: Codable {
        let etag: String?
        let releases: [Item]

        static func decode(_ data: Data) throws -> ReleasePage {
            if data.first == 0x7B {
                return try JSONDecoder().decode(ReleasePage.self, from: data)
            }
            return ReleasePage(etag: nil, releases: try JSONDecoder().decode([Item].self, from: data))
        }
    }

    static func cachedReleases<Item: Codable & Sendable>(
        at url: URL,
        key: String,
        maximumAge: TimeInterval = 30 * 60,
        missingIsEmpty: Bool = false,
        compact: @Sendable @escaping ([Item]) -> [Item] = { $0 }
    ) async throws -> [Item] {
        let data = try await PublisherResponseCache.shared.revalidatedData(
            for: key, maximumAge: maximumAge
        ) { expired in
            var request = URLRequest(url: url)
            // Only send a validator when its cached body is still decodable.
            if let expired, expired.first == 0x7B,
               let etag = try? ReleasePage<Item>.decode(expired).etag,
               etag.utf8.count <= 256, etag.wholeMatch(of: /(?:W\/)?"[A-Za-z0-9._-]+"/) != nil {
                request.setValue(etag, forHTTPHeaderField: "If-None-Match")
            }
            request.timeoutInterval = 15
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("Upkeep/1.0", forHTTPHeaderField: "User-Agent")
            let (data, http) = try await PublisherHTTPClient.data(for: request)
            if http.statusCode == 304, http.url == url, request.value(forHTTPHeaderField: "If-None-Match") != nil {
                return .notModified
            }
            if missingIsEmpty && http.statusCode == 404 { return .updated(Data("[]".utf8)) }
            guard http.statusCode == 200 else { throw UpdateSourceError.httpStatus(http.statusCode) }

            // Re-encoding drops uploader profiles and other unused fields.
            let releases = compact(try JSONDecoder().decode([Item].self, from: data))
            let etag = http.url == url ? http.value(forHTTPHeaderField: "ETag") : nil
            return .updated(try JSONEncoder().encode(ReleasePage(etag: etag, releases: releases)))
        }
        return try ReleasePage<Item>.decode(data).releases
    }

    private func fetchReleases(repository: String) async throws -> [Release] {
        guard let url = URL(string: "https://api.github.com/repos/\(repository)/releases?per_page=100") else { return [] }
        do {
            // An inferred repository may be private, renamed or missing. An empty
            // list still rejects a user-entered mapping in validateRepository.
            return try await Self.cachedReleases(
                at: url, key: "github-\(repository.lowercased())", missingIsEmpty: true
            ) { releases in
                releases.map { release in
                    Release(tagName: release.tagName, htmlUrl: release.htmlUrl, body: release.body,
                            prerelease: release.prerelease, draft: release.draft,
                            assets: release.assets.filter(\.isMacInstaller))
                }
            }
        } catch {
            return try await atomReleases(repository: repository)
        }
    }

    /// The Atom feed has no prerelease flag, so stability falls back to the tag.
    /// Used only when the API is unavailable (for example, rate limited).
    private func atomReleases(repository: String) async throws -> [Release] {
        let entries = try await GitHubAtomClient.entries(repository: repository)
        return entries.map {
            Release(
                tagName: $0.tagName,
                htmlUrl: $0.htmlURL,
                body: $0.content,
                prerelease: VersionComparator.isPrerelease($0.tagName),
                draft: false
            )
        }
    }

    static func newestRelease(in releases: [Release]) -> Release? {
        releases
            .filter { $0.draft != true }
            .max {
                let left = $0.tagName.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
                let right = $1.tagName.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
                return VersionComparator.compare(left, right) == .orderedAscending
            }
    }

    static func newestRelease(
        in releases: [Release],
        matching app: InstalledApp,
        includePrereleases: Bool
    ) -> Release? {
        // An installed prerelease is already on that channel, so it keeps
        // following it instead of being offered the older stable release.
        let followsPrereleases = includePrereleases || VersionComparator.isPrerelease(app.installedVersion)
        let prefixes = allowedTagPrefixes(for: app)
        var newest: (release: Release, version: String)?
        for release in releases where release.draft != true {
            guard let version = version(from: release.tagName, allowedPrefixes: prefixes) else { continue }
            if !followsPrereleases && (release.prerelease == true || VersionComparator.isPrerelease(version)) { continue }
            if let current = newest, VersionComparator.compare(current.version, version) != .orderedAscending { continue }
            newest = (release, version)
        }
        return newest?.release
    }

    /// GitHub repositories often publish releases for several products. Only accept
    /// unqualified version tags or tags explicitly qualified with this app/repository name.
    static func version(from tag: String, matching app: InstalledApp) -> String? {
        version(from: tag, allowedPrefixes: allowedTagPrefixes(for: app))
    }

    private static func allowedTagPrefixes(for app: InstalledApp) -> Set<String> {
        let name = normalizeTagComponent(app.name)
        let repository = normalizeTagComponent(app.githubRepository?.split(separator: "/").last.map(String.init) ?? "")
        return ["", "v", "version", "release", name, repository, name + "v", repository + "v"]
    }

    private static func version(from tag: String, allowedPrefixes: Set<String>) -> String? {
        let trimmed = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let firstDigit = trimmed.firstIndex(where: \.isNumber) else { return nil }
        let normalizedPrefix = normalizeTagComponent(String(trimmed[..<firstDigit]))
        guard allowedPrefixes.contains(normalizedPrefix) else { return nil }

        return String(trimmed[firstDigit...])
    }

    private static func normalizeTagComponent(_ value: String) -> String {
        value.lowercased().filter(\.isLetter)
    }

    static func installableAsset(in release: Release, for app: InstalledApp) -> Release.Asset? {
        let appName = normalizeAssetComponent(app.name)
        let repositoryName = normalizeAssetComponent(
            app.githubRepository?.split(separator: "/").last.map(String.init) ?? ""
        )
        return release.assets
            .filter { asset in
                guard asset.isMacInstaller else { return false }
                let name = asset.name.lowercased()
                let normalized = normalizeAssetComponent(name)
                return normalized.contains(appName) || normalized.contains(repositoryName)
            }
            .filter { assetMatchesCurrentArchitecture($0.name) }
            .sorted { left, right in
                let leftRank = assetRank(left.name)
                let rightRank = assetRank(right.name)
                return leftRank == rightRank
                    ? left.name.localizedStandardCompare(right.name) == .orderedAscending
                    : leftRank < rightRank
            }
            .first
    }

    private static func normalizeAssetComponent(_ value: String) -> String {
        value.lowercased().filter(\.isLetter)
    }

    private static func assetMatchesCurrentArchitecture(_ name: String) -> Bool {
        let value = name.lowercased()
        let declaresIntel = value.contains("x86_64") || value.contains("x64")
            || value.contains("amd64") || value.contains("intel")
        let declaresArm = value.contains("arm64") || value.contains("aarch64")
        if value.contains("universal") || (!declaresIntel && !declaresArm) { return true }
        #if arch(arm64)
        return declaresArm
        #else
        return declaresIntel
        #endif
    }

    private static func assetRank(_ name: String) -> Int {
        let value = name.lowercased()
        let isDiskImage = value.hasSuffix(".dmg")
        if value.contains("desktop") && isDiskImage { return 0 }
        if value.contains("desktop") { return 1 }
        if isDiskImage { return 2 }
        return 3
    }

    struct Release: Codable, Equatable {
        let tagName: String
        let htmlUrl: String
        let body: String?
        let prerelease: Bool?
        let draft: Bool?
        let assets: [Asset]

        init(
            tagName: String,
            htmlUrl: String,
            body: String?,
            prerelease: Bool?,
            draft: Bool?,
            assets: [Asset] = []
        ) {
            self.tagName = tagName
            self.htmlUrl = htmlUrl
            self.body = body
            self.prerelease = prerelease
            self.draft = draft
            self.assets = assets
        }

        var prereleaseChannel: PrereleaseChannel? {
            guard prerelease == true else { return nil }
            let version = tagName.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
            return VersionComparator.prereleaseChannel(for: version) ?? .prerelease
        }

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case htmlUrl = "html_url"
            case body, prerelease, draft, assets
        }

        struct Asset: Codable, Equatable {
            let name: String
            let browserDownloadUrl: String

            var downloadURL: URL? { URL(string: browserDownloadUrl) }

            var isMacInstaller: Bool {
                let value = name.lowercased()
                guard value.contains("mac") || value.contains("darwin") || value.contains("osx")
                        || value.hasSuffix(".dmg"), let url = downloadURL else { return false }
                return ["zip", "dmg"].contains(url.pathExtension.lowercased())
            }

            enum CodingKeys: String, CodingKey {
                case name
                case browserDownloadUrl = "browser_download_url"
            }
        }
    }
}

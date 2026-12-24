import Foundation

/// Public channels a person can browse without installing the app. The lookup
/// uses the same feed clients and compatibility rules as an installed app scan.
enum PublisherListing: Hashable, Sendable {
    case vendor(VendorUpdateProduct)
    case appcast(PublicAppcast)
    case github(GitHubMacProduct)
    case mozilla(MozillaUpdateProduct, MozillaUpdateChannel)
    case chrome(ChromiumUpdateChannel)

    static func listings(includingSparkle: Bool, includingGitHub: Bool) -> [Self] {
        var entries = VendorUpdateProduct.publicReleases.filter { includingGitHub || !$0.needsGitHubReleases }.map(Self.vendor)
        if includingSparkle {
            entries += PublicAppcast.feeds.filter { includingGitHub || !$0.needsGitHubReleases }.map(Self.appcast)
        }
        if includingGitHub { entries += GitHubMacProduct.supported.map(Self.github) }
        for channel in [MozillaUpdateChannel.release, .beta, .esr, .nightly] {
            entries += [.mozilla(.firefox, channel), .mozilla(.thunderbird, channel)]
        }
        entries.append(.mozilla(.firefox, .developerEdition))
        entries += [ChromiumUpdateChannel.stable, .beta, .dev, .canary].map(Self.chrome)
        return entries.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    var name: String {
        switch self {
        case let .vendor(product): return product.publisherName
        case let .appcast(feed): return feed.name
        case let .github(product): return product.name
        case let .chrome(channel): return channel == .stable ? "Google Chrome" : "Google Chrome \(channel.rawValue.capitalized)"
        case let .mozilla(product, channel):
            let title = product == .firefox ? "Firefox" : "Thunderbird"
            switch channel {
            case .release: return title
            case .beta: return "\(title) Beta"
            case .esr: return "\(title) ESR"
            case .nightly: return product == .firefox ? "Firefox Nightly" : "Thunderbird Daily"
            case .developerEdition: return "Firefox Developer Edition"
            }
        }
    }

    var isCatalogOnly: Bool {
        switch self {
        case let .github(product): product.isCatalogOnly
        case let .appcast(feed): feed == .geminiBuild
        case let .vendor(.tauri(channel)): channel == .livebookNightly
        case let .vendor(.download(channel)): channel.isCatalogOnly
        case let .vendor(.releasePage(page)): page.isCatalogOnly
        case .vendor(.stremio(edition: 5)): true
        default: false
        }
    }

    var bundleIdentifiers: [String] {
        switch self {
        case let .vendor(product): product.bundleIdentifiers
        case let .appcast(feed): [feed.bundleID]
        case let .github(product): [product.source.bundleID]
        case let .chrome(channel): ["com.google.chrome" + (channel == .stable ? "" : ".\(channel.rawValue)")]
        case .mozilla(.firefox, .developerEdition): ["org.mozilla.firefoxdeveloperedition"]
        case .mozilla(.firefox, .nightly): ["org.mozilla.nightly"]
        case .mozilla(.firefox, _): ["org.mozilla.firefox"]
        case .mozilla(.thunderbird, .nightly): ["org.mozilla.thunderbird-daily", "org.mozilla.thunderbirddaily"]
        case .mozilla(.thunderbird, .beta): ["org.mozilla.thunderbirdbeta"]
        case .mozilla(.thunderbird, _): ["org.mozilla.thunderbird"]
        }
    }

    static func matching(_ listings: [Self], search: String) -> [Self] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return listings }
        let key = CatalogCask.matchKey(query)
        return listings.filter { entry in
            entry.name.localizedCaseInsensitiveContains(query) || entry.bundleIdentifiers.contains {
                $0.localizedCaseInsensitiveContains(query) || (!key.isEmpty && CatalogCask.matchKey($0).contains(key))
            }
        }
    }

    /// The sheet and CSV export share the same check. Bound work before
    /// starting network requests so cancellation leaves queued channels alone.
    @MainActor
    static func check(_ requested: [Self],
                      source: (@MainActor @Sendable (Self, URL) -> Void)? = nil,
                      record: (Self, Result<String, Error>) -> Void) async {
        let intel = !AppArchitectureInspector.isAppleSilicon
        await withTaskGroup(of: (Self, Result<String, Error>).self) { group in
            for (index, product) in requested.enumerated() {
                if index >= 8, let (finished, result) = await group.next() { record(finished, result) }
                guard !Task.isCancelled else { return }
                group.addTask {
                    do {
                        let version = try await product.latestVersion(intel: intel) { url in
                            await source?(product, url)
                        }
                        guard let version, !version.isEmpty else {
                            throw UpdateSourceError.malformedData("No current release for this Mac.")
                        }
                        return (product, .success(version))
                    } catch { return (product, .failure(error)) }
                }
            }
            for await (product, result) in group { record(product, result) }
        }
    }

    private func latestVersion(intel: Bool, onSource: @escaping @Sendable (URL) async -> Void) async throws -> String? {
        switch self {
        case let .vendor(product):
            return try await VendorUpdateClient(onSource: onSource).latestRelease(for: product, intel: intel)?.version
        case let .github(product):
            return try await product.latestRelease(intel: intel).version
        case let .appcast(feed):
            let url = feed.url(intel: intel)
            let data = try await SparkleClient.appcastData(from: url)
            let item = SparkleFeedParser(data: data, baseURL: url)
                .parse(includePrereleases: feed.channel != nil, edition: feed.edition)
            if feed == .geminiBuild {
                guard let build = item?.buildVersion, build.wholeMatch(of: /[0-9]+/) != nil,
                      item?.downloadURL?.host == "dl.devmate.com",
                      item?.downloadURL?.lastPathComponent == "Gemini2-\(build).zip" else { return nil }
                return "Build \(build)"
            }
            return item?.version
        case let .mozilla(product, channel):
            return try await MozillaUpdateClient(onSource: onSource).mozillaVersion(for: product, channel: channel)
        case let .chrome(channel):
            return try await MozillaUpdateClient(onSource: onSource).chromiumVersion(for: channel, intel: intel)
        }
    }
}

/// A version advisory, never an installer or evidence that Homebrew owns an app.
struct CatalogRelease: Identifiable, Hashable, Sendable {
    let token: String
    let name: String
    /// Missing for browse-only casks. These never enter the installed app index.
    let bundleID: String?
    /// Rolling downloads and opaque release keys have no public version.
    let version: String?
    var requiresRosetta = false
    var kind: CatalogOnlyKind?
    /// A search alias only. A package title must never become an app filename.
    var catalogFilename: String?

    var id: String { token }
    var filename: String? { bundleID == nil ? nil : name + ".app" }
    var status: String {
        let label = bundleID != nil ? "Listed" : kind.map { "Catalog only · " + $0.rawValue } ?? "Catalog only"
        return requiresRosetta ? label + " · Requires Rosetta" : label
    }
    var detail: String {
        guard let bundleID else { return "\(status) · \(token)" }
        return requiresRosetta ? "Requires Rosetta · \(bundleID)" : bundleID
    }
    var page: URL? { URL(string: "https://formulae.brew.sh/cask/\(token)") }

    static func matching(_ listings: [Self], search: String) -> [Self] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return listings }
        let key = CatalogCask.matchKey(query)
        return listings.filter {
            $0.name.localizedCaseInsensitiveContains(query) || $0.token.localizedCaseInsensitiveContains(query)
                || $0.filename?.localizedCaseInsensitiveContains(query) == true
                || $0.catalogFilename?.localizedCaseInsensitiveContains(query) == true
                || $0.bundleID?.localizedCaseInsensitiveContains(query) == true
                || (!key.isEmpty && query.contains(" ") && (CatalogCask.matchKey($0.bundleID ?? "").contains(key)
                    || CatalogCask.matchKey($0.token).contains(key) || CatalogCask.matchKey($0.name).contains(key)))
        }
    }

    static func canCheck(_ app: InstalledApp) -> Bool {
        guard app.updateManagement == .direct || app.updateManagement == .spotify,
              !app.isWrappedIOSApp, !app.hasAppStoreReceipt, !app.isUpkeep,
              !app.usesDeveloperUpdateService, !app.hasUnresolvedUpdateChannel,
              app.sparkleFeedURL == nil, app.githubRepository == nil,
              app.bundleIdentifier != nil, app.installedVersion.wholeMatch(of: /[0-9]+(?:\.[0-9]+){1,4}/) != nil
        else { return false }
        return true
    }

    func matches(_ app: InstalledApp) -> Bool {
        guard let bundleID, version != nil, !requiresRosetta || app.canMatchRosettaCask else { return false }
        return Self.canCheck(app) && app.url.lastPathComponent == filename
            && app.bundleIdentifier?.lowercased() == bundleID.lowercased()
            && (app.updateManagement != .spotify || token == "spotify")
    }

    func update(for app: InstalledApp) -> AvailableUpdate? {
        guard matches(app), let page, let version, VersionComparator.isNewer(version, than: app.installedVersion) else { return nil }
        let opensSpotify = app.updateManagement == .spotify
        return AvailableUpdate(
            app: app, availableVersion: version, source: .catalog,
            releaseNotes: opensSpotify
                ? "Homebrew lists a newer release. Open Spotify to check whether it’s available to you."
                : "Homebrew lists a newer release. Check the developer’s site or the app’s own updater before upgrading.",
            actionURL: page, homebrewToken: nil, requiresInAppInstallation: opensSpotify
        )
    }
}

struct AppReleaseCatalog: Sendable {
    private struct Target: Hashable {
        let filename: String
        let bundleID: String

        init(_ filename: String, _ bundleID: String) {
            self.filename = filename.lowercased()
            self.bundleID = bundleID.lowercased()
        }
    }

    private let releasesByTarget: [Target: CatalogRelease]
    private let catalogOnly: [CatalogRelease]
    var releases: [CatalogRelease] {
        (Array(releasesByTarget.values) + catalogOnly).sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.token < $1.token : order == .orderedAscending
        }
    }

    init(_ catalog: [CatalogCask], includeCatalogOnly: Bool = false) {
        // Different products can ship the same filename (e.g. Loop). Resolve
        // collisions only if every target has a distinct, verified identity.
        // Include disabled casks and other channels when looking for ambiguity.
        var seen = Set<Target>()
        var ambiguous = Set<String>()
        for cask in catalog {
            let paths = cask.advisoryTargets
            for path in paths {
                let name = (path as NSString).lastPathComponent
                guard paths.count == 1, let id = cask.bundleIdentifier,
                      seen.insert(Target(name, id)).inserted else {
                    ambiguous.insert(name.lowercased())
                    continue
                }
            }
        }
        var releases: [Target: CatalogRelease] = [:]
        var additional: [CatalogRelease] = []
        for cask in catalog where cask.isAvailable {
            guard cask.token.wholeMatch(of: /[a-z0-9][a-z0-9.+-]*(?:@[a-z0-9][a-z0-9.+-]*)?/) != nil,
                  !cask.token.hasPrefix("font-") else { continue }
            let targets = cask.advisoryTargets
            let filename = targets.count == 1 ? (targets[0] as NSString).lastPathComponent : nil
            let version = Self.stableVersion(cask)
            if cask.catalogOnlyKind == nil, !cask.token.contains("@"),
               let filename, filename.hasSuffix(".app"), !ambiguous.contains(filename.lowercased()),
               let bundleID = cask.bundleIdentifier, let version {
                releases[Target(filename, bundleID)] = CatalogRelease(
                    token: cask.token, name: String(filename.dropLast(4)), bundleID: bundleID,
                    version: version, requiresRosetta: cask.requiresRosetta)
            } else if includeCatalogOnly {
                // The package name can differ from an app's filename, and
                // two release tracks often install to the very same path.
                let name = cask.name.first(where: { !$0.isEmpty }) ?? cask.token
                additional.append(CatalogRelease(token: cask.token, name: name, bundleID: nil,
                                                 version: version ?? Self.displayVersion(cask),
                                                 requiresRosetta: cask.requiresRosetta,
                                                 kind: cask.catalogOnlyKind, catalogFilename: filename))
            }
        }
        releasesByTarget = releases
        catalogOnly = additional
    }

    /// Preserve release labels for browsing. A rolling download or opaque key
    /// cannot identify the version Homebrew would adopt.
    static func displayVersion(_ cask: CatalogCask) -> String? {
        let raw = cask.version
        if cask.token == "instantview", let version = PublicAppcast.instantViewVersion(raw) { return version }
        let parts = raw.split(separator: ",", omittingEmptySubsequences: false)
        guard let first = parts.first,
              first.wholeMatch(of: /(?:[0-9]|[a-zA-Z]{1,3}[0-9])[a-zA-Z0-9+._-]{0,63}/) != nil else { return nil }
        if parts.count == 2, parts[1].lowercased().wholeMatch(of: /(?:alpha|beta|canary|nightly|preview|rc|snapshot)[0-9._-]{0,15}/) != nil {
            return raw
        }
        // Some casks encode the update and build as separate numbers, e.g. Temurin 8.
        if parts.count > 1, parts.count <= 3, first.allSatisfy(\.isNumber),
           parts.dropFirst().allSatisfy({ $0.wholeMatch(of: /[0-9][0-9._-]{0,15}/) != nil }) { return raw }
        return String(first)
    }

    private static func stableVersion(_ cask: CatalogCask) -> String? {
        if let version = CaskVersion.marketingVersion(cask.version, token: cask.token) { return version }
        let parts = cask.version.split(separator: ",", omittingEmptySubsequences: false)
        guard let version = parts.first, parts.count <= 4,
              version.wholeMatch(of: /[0-9]+(?:\.[0-9]+){1,4}/) != nil else { return nil }
        guard parts.dropFirst().allSatisfy({
            $0.wholeMatch(of: /[0-9]+(?:[._-][0-9]+)*|[a-fA-F0-9]{7,64}/) != nil || UUID(uuidString: String($0)) != nil
        }) else { return nil }
        return String(version)
    }

    func release(for app: InstalledApp) -> CatalogRelease? {
        guard let id = app.bundleIdentifier,
              let release = releasesByTarget[Target(app.url.lastPathComponent, id)],
              release.matches(app) else { return nil }
        return release
    }

    func matching(_ apps: [InstalledApp], excluding packages: [HomebrewPackage]) -> [InstalledApp] {
        let casks = packages.filter { $0.kind == .cask }
        let owned = Set(casks.flatMap(\.appMatchNames))
        let tokens = Set(casks.map(\.token))
        return apps.map { app in
            var resolved = app
            resolved.catalogRelease = nil
            if let release = release(for: app), !tokens.contains(release.token), owned.isDisjoint(with: app.homebrewMatchKeys) {
                resolved.catalogRelease = release
            }
            return resolved
        }
    }
}

/// Published cask versions sometimes include a package revision, download
/// key or platform label. Only strip a known suffix for the corresponding
/// product. An unknown suffix could designate a prerelease or another edition.
enum CaskVersion {
    static func marketingVersion(_ value: String, token: String) -> String? {
        switch token {
        case "apache-couchdb", "curseforge", "devcleaner", "emacs-app", "gnucash",
             "jupyterlab-app", "mkvtoolnix-app", "parallels", "positron", "screen-studio", "syncthing-app", "utm",
             "vernier-graphical-analysis", "vernier-instrumental-analysis", "vernier-spectral-analysis":
            return value.wholeMatch(of: /([0-9]+(?:\.[0-9]+){1,2})-[0-9]+/).map { String($0.1) }
        case "adguard", "i1profiler":
            return value.wholeMatch(of: /([0-9]+\.[0-9]+\.[0-9]+)\.[0-9]+/).map { String($0.1) }
        case "ungoogled-chromium":
            return value.wholeMatch(of: /([0-9]+(?:\.[0-9]+){3})-[0-9]+\.[0-9]+/).map { String($0.1) }
        case "github", "draw-things":
            return value.wholeMatch(of: /([0-9]+\.[0-9]+\.[0-9]+)-[a-f0-9]{8}/).map { String($0.1) }
        default: break
        }
        let parts = value.split(separator: ",", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0].wholeMatch(of: /[0-9]+(?:\.[0-9]+){1,4}/) != nil else { return nil }
        let suffix = parts[1]
        let known = switch token {
        case "clickup", "comfy", "dynobase", "getoutline", "morgen", "paper-design",
             "plane", "slite", "sunsama", "tandem", "whimsical":
            suffix.wholeMatch(of: /[0-9]{6}[a-z0-9]{9}/) != nil
        case "cap", "conductor": suffix.wholeMatch(of: /[0-9A-HJKMNP-TV-Z]{26}/) != nil
        case "copilot-money": suffix.wholeMatch(of: /[0-9]+-[0-9a-f]{8}/) != nil
        case "feedflow": suffix == "all"
        case "find-my-ports": suffix.wholeMatch(of: /[a-zA-Z0-9]{30}/) != nil
        case "liclipse": suffix.wholeMatch(of: /[a-z0-9]{15}/) != nil
        case "midiview": suffix.wholeMatch(of: /[a-zA-Z0-9]{8}/) != nil
        case "multiviewer": suffix.wholeMatch(of: /[a-zA-Z0-9]{32}/) != nil
        case "mumu", "mumu-x": suffix.wholeMatch(of: /[a-zA-Z0-9]{20}/) != nil
        case "paraview": suffix.wholeMatch(of: /MPI-OSX[0-9]+\.[0-9]+-Python[0-9]+\.[0-9]+/) != nil
        default: false
        }
        return known ? String(parts[0]) : nil
    }
}

/// Cask uninstall and cleanup declarations are data only. Look for the same
/// exact identifier in distinct fields or a separately reviewed source.
/// Never expand or access these paths or substitute wildcards for an ID.
struct CaskIdentityEvidence: Decodable {
    let quits: [String]
    let paths: [String]

    private enum Keys: String, CodingKey { case quit, signal, trash }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: Keys.self)
        func strings(_ key: Keys) -> [String] {
            if let value = try? values.decode(String.self, forKey: key) { return [value] }
            return (try? values.decode([String].self, forKey: key)) ?? []
        }
        // Casks can declare one signal/ID pair, or a list of pairs, instead
        // of quit. Only the literal bundle identifier is useful here.
        let pairs = (try? values.decode([[String]].self, forKey: .signal)) ?? [strings(.signal)]
        quits = strings(.quit) + pairs.compactMap { $0.count == 2 ? $0[1] : nil }
        paths = strings(.trash)
    }

    struct Patterns {
        let bundleID = /[a-z][a-z0-9-]*(?:\.[a-z0-9-]+)+/
        let recentDocuments = /~\/Library\/Application Support\/com\.apple\.sharedfilelist\/com\.apple\.LSSharedFileList\.ApplicationRecentDocuments\/([A-Za-z0-9.-]+)\.sfl(?:[0-9]+|\*)?/
        let libraryFile = /~\/Library\/(Preferences|Saved Application State|HTTPStorages|WebKit|Caches|Containers|Application Scripts|Application Support|Cookies|Logs)\/([A-Za-z0-9.-]+)/
    }

    static func identifier(quit: [String], paths: [String], reviewed: String?, patterns: Patterns = .init()) -> String? {
        var fields: [String: Set<String>] = [:]
        // Process names, shell patterns and team-prefixed helpers do not
        // identify the main bundle. Never turn a partial name into an ID.
        let identifiers = quit.map { $0.lowercased() }.filter {
            $0.wholeMatch(of: patterns.bundleID) != nil
        }
        for id in identifiers { fields[id, default: []].insert("quit") }
        for path in paths {
            // A launch agent usually belongs to a helper. Accept its exact
            // name only if the publisher also confirms this main bundle ID.
            if let reviewed, path.lowercased() == "~/library/launchagents/\(reviewed).plist" {
                fields[reviewed, default: []].insert("LaunchAgents")
                continue
            }
            if let document = path.wholeMatch(of: patterns.recentDocuments) {
                fields[document.1.lowercased(), default: []].insert("Recent Documents")
                continue
            }
            guard let match = path.wholeMatch(of: patterns.libraryFile) else { continue }
            let field = String(match.1)
            var id = String(match.2)
            let suffix = switch field {
            case "Preferences": ".plist"
            case "Saved Application State": ".savedState"
            case "Cookies": ".binarycookies"
            default: ""
            }
            if !suffix.isEmpty {
                guard id.hasSuffix(suffix) else { continue }
                id.removeLast(suffix.count)
            }
            fields[id.lowercased(), default: []].insert(field)
        }
        if let reviewed {
            guard let evidence = fields[reviewed],
                  identifiers.isEmpty || evidence.contains("quit") || evidence.count >= 2 else { return nil }
            return reviewed
        }
        let matches = fields.filter { id, evidence in
            let primary = !evidence.isDisjoint(with: ["quit", "Preferences", "Saved Application State", "Recent Documents"])
            let sandbox = evidence.isSuperset(of: ["Containers", "Application Scripts"])
            return evidence.count >= 2 && (primary || sandbox)
                && (identifiers.isEmpty || evidence.contains("quit"))
                && !id.hasPrefix("group.") && !id.hasSuffix(".shipit") && !id.hasSuffix("helper")
                && !id.hasSuffix(".finder-ext") && !id.hasSuffix(".appex") && !id.hasSuffix(".updater")
                && !id.hasSuffix(".quicklook") && !id.hasSuffix(".qlgenerator")
                && !id.hasSuffix(".thumbnail") && !id.hasSuffix(".fileprovider")
                && id.wholeMatch(of: patterns.bundleID) != nil
        }
        return matches.count == 1 ? matches.keys.first : nil
    }
}

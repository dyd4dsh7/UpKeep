import Foundation

struct SparkleClient: Sendable {
    func update(for app: InstalledApp, includePrereleases: Bool = false) async throws -> AvailableUpdate? {
        guard let feedURL = app.sparkleFeedURL else { return nil }
        do {
            let data = try await Self.appcastData(from: feedURL)

            let parser = SparkleFeedParser(data: data, baseURL: feedURL)
            // An installed prerelease keeps its channel, like GitHub and Electron feeds.
            let followsPrereleases = app.fallbackAppcast.map { $0.channel != nil }
                ?? (includePrereleases || VersionComparator.isPrerelease(app.installedVersion))
            guard let item = parser.parse(includePrereleases: followsPrereleases, newerThan: app) else {
                if parser.hasParsedItems { return nil }
                throw UpdateSourceError.malformedData("No valid release entries were found.")
            }
            if app.bundleIdentifier?.lowercased() == "net.whatsapp.whatsapp",
               let requested = URLComponents(url: feedURL, resolvingAgainstBaseURL: false)?.queryItems?
                .first(where: { $0.name == "configuration" })?.value,
               let url = item.downloadURL,
               let received = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                .first(where: { $0.name == "configuration" })?.value,
               requested != received {
                throw UpdateSourceError.malformedData("WhatsApp returned a release for a different channel.")
            }
            return item.availableUpdate(for: app, fallbackURL: feedURL)
        } catch { throw UpdateSourceError(error) }
    }

    /// Appcasts change rarely; repeat scans within this window reuse the
    /// cached response, matching how GitHub release metadata is cached.
    static let appcastCacheMaximumAge: TimeInterval = 10 * 60

    static func appcastCacheKey(for feedURL: URL) -> String { "sparkle-" + feedURL.absoluteString }

    static func appcastData(from feedURL: URL) async throws -> Data {
        try await PublisherResponseCache.shared.data(
            for: appcastCacheKey(for: feedURL),
            maximumAge: appcastCacheMaximumAge
        ) {
            var request = URLRequest(url: feedURL)
            request.timeoutInterval = 15
            request.setValue("Upkeep/1.0", forHTTPHeaderField: "User-Agent")
            request.setValue("gzip", forHTTPHeaderField: "Accept-Encoding")
            let (data, http) = try await PublisherHTTPClient.data(for: request)
            // Only successful responses reach the cache.
            guard 200..<300 ~= http.statusCode else { throw UpdateSourceError.httpStatus(http.statusCode) }
            return data
        }
    }
}

enum SparkleInstallationType: String, Equatable, Sendable {
    case application
    case package
}

struct SparkleFeedItem: Equatable {
    let version: String
    let buildVersion: String?
    let hasMarketingVersion: Bool
    let sourcePrereleaseChannel: PrereleaseChannel?
    var releaseNotes: String?
    let downloadURL: URL?
    let installationType: SparkleInstallationType
    let hasEdSignature: Bool
    let minimumSystemVersion: String?
    let maximumSystemVersion: String?
    let hardwareRequirements: String?

    func availableUpdate(for app: InstalledApp, fallbackURL: URL) -> AvailableUpdate {
        AvailableUpdate(
            app: app, availableVersion: version, source: .sparkle,
            releaseNotes: releaseNotes, actionURL: downloadURL ?? fallbackURL,
            homebrewToken: nil, sourcePrereleaseChannel: app.fallbackAppcast?.channel ?? prereleaseChannel,
            requiresInAppInstallation: app.fallbackAppcast != nil || installationType == .package || app.updateManagement == .tailscale
                || app.bundleIdentifier?.lowercased() == "net.whatsapp.whatsapp",
            verification: hasEdSignature ? .sparkleSignature : .publisherFeed,
            availableBuildVersion: buildVersion, usesBuildVersionOnly: !hasMarketingVersion
        )
    }

    var prereleaseChannel: PrereleaseChannel? {
        sourcePrereleaseChannel ?? VersionComparator.prereleaseChannel(for: version)
    }

    func isNewer(than app: InstalledApp) -> Bool {
        // Sparkle compares sparkle:version with CFBundleVersion when both exist.
        if let buildVersion, !buildVersion.isEmpty, let installedBuild = app.buildVersion, !installedBuild.isEmpty {
            return VersionComparator.isNewer(buildVersion, than: installedBuild)
        }
        if hasMarketingVersion {
            let marketingComparison = VersionComparator.compare(version, app.installedVersion)
            if marketingComparison != .orderedSame { return marketingComparison == .orderedDescending }
        }
        guard let buildVersion else { return false }
        return VersionComparator.isNewer(buildVersion, than: app.buildVersion ?? app.installedVersion)
    }
}

final class SparkleFeedParser: XMLTextParser {
    private static let maximumItems = 1_000
    private static let maximumFieldCharacters = 256_000
    private let data: Data
    private let baseURL: URL
    private var parsedCount = 0
    private var best: SparkleFeedItem?
    private var bestNotesAreMarkdown = false
    private var accepts: ((SparkleFeedItem) -> Bool)?
    private var inItem = false
    private var deltaDepth = 0
    private var targetsMac = true
    private var hasEnclosure = false
    private var hasMacEnclosure = false
    private var intel = false
    private var currentText = ""
    private var version: String?
    private var buildVersion: String?
    private var hasMarketingVersion = false
    private var sourcePrereleaseChannel: PrereleaseChannel?
    private var releaseNotes: String?
    private var descriptionIsMarkdown = false
    private var downloadURL: URL?
    private var installationType: SparkleInstallationType = .application
    private var hasEdSignature = false
    private var minimumSystemVersion: String?
    private var maximumSystemVersion: String?
    private var hardwareRequirements: String?
    private let isOmniFeed: Bool
    var hasParsedItems: Bool { parsedCount > 0 }

    init(data: Data, baseURL: URL) {
        self.data = data
        self.baseURL = baseURL
        isOmniFeed = baseURL.host == "update.omnigroup.com" && baseURL.path.hasPrefix("/appcast/com.omnigroup.")
    }

    func parse(includePrereleases: Bool = true, compatibility: AppCompatibility = .current,
               newerThan app: InstalledApp? = nil, edition: Int? = nil) -> SparkleFeedItem? {
        parsedCount = 0
        inItem = false
        deltaDepth = 0
        intel = app?.architecture == .intel || !compatibility.isAppleSilicon
        let requiredEdition = edition ?? app?.fallbackAppcast?.edition
        accepts = { item in
            (includePrereleases || item.prereleaseChannel == nil)
                && (requiredEdition.map {
                    item.version.hasPrefix("\($0).") || (item.hasMarketingVersion && item.version == String($0))
                } ?? true)
                && compatibility.permits(minimum: item.minimumSystemVersion,
                                         maximum: item.maximumSystemVersion,
                                         hardware: item.hardwareRequirements)
        }
        defer {
            accepts = nil
            best = nil
            currentText = ""
            releaseNotes = nil
        }
        let parser = XMLParser(data: data)
        parser.delegate = self
        guard parser.parse() else {
            parsedCount = 0
            return nil
        }

        // Keep only the winning description and convert it once the entire feed is valid.
        guard var result = best else { return nil }
        if let app, !result.isNewer(than: app) { return nil }
        if !bestNotesAreMarkdown, let notes = result.releaseNotes, ReleaseNotesHTML.isHTML(notes) {
            result.releaseNotes = ReleaseNotesHTML.markdown(fromHTML: notes)
        }
        return result
    }

    private static func precedes(_ left: SparkleFeedItem, _ right: SparkleFeedItem) -> Bool {
        if let leftBuild = left.buildVersion, let rightBuild = right.buildVersion {
            let buildComparison = VersionComparator.compare(leftBuild, rightBuild)
            if buildComparison != .orderedSame { return buildComparison == .orderedAscending }
        }
        let versionComparison = VersionComparator.compare(left.version, right.version)
        if versionComparison != .orderedSame { return versionComparison == .orderedAscending }
        return left.buildVersion == nil && right.buildVersion != nil
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        if elementName == "sparkle:deltas" || elementName == "deltas" || deltaDepth > 0 {
            deltaDepth += 1
            return
        }
        currentText = ""
        if elementName == "description" {
            // Sparkle 2 lets feeds declare Markdown release notes; otherwise they are HTML.
            let format = attributeDict["sparkle:format"] ?? attributeDict["format"]
            descriptionIsMarkdown = format?.lowercased() == "markdown"
        }
        if elementName == "item" {
            inItem = true
            targetsMac = Self.isMac(attributeDict["sparkle:os"])
            hasEnclosure = false
            hasMacEnclosure = false
            version = nil
            buildVersion = nil
            hasMarketingVersion = false
            sourcePrereleaseChannel = nil
            releaseNotes = nil
            descriptionIsMarkdown = false
            downloadURL = nil
            installationType = .application
            hasEdSignature = false
            minimumSystemVersion = nil
            maximumSystemVersion = nil
            hardwareRequirements = nil
        }
        guard inItem, elementName == "enclosure" else { return }
        // Mixed feeds can carry separate items or multiple enclosures. An
        // excluded enclosure must not overwrite a matching release or its URL.
        hasEnclosure = true
        guard Self.isMac(attributeDict["sparkle:os"] ?? attributeDict["os"]) else { return }
        if let architecture = attributeDict["sparkle:architecture"]?.lowercased(),
           !["universal", "universal2"].contains(architecture) {
            let supported = intel ? ["x64", "x86_64", "amd64"] : ["arm64", "aarch64"]
            guard supported.contains(architecture) else { return }
        }
        hasMacEnclosure = true
        let shortVersion = attributeDict["sparkle:shortVersionString"]
            ?? attributeDict["shortVersionString"]
        let enclosureBuildVersion = attributeDict["sparkle:version"] ?? attributeDict["version"]
        if let enclosureBuildVersion { buildVersion = enclosureBuildVersion }
        if let channel = attributeDict["sparkle:channel"] ?? attributeDict["channel"] {
            sourcePrereleaseChannel = Self.channel(named: channel) ?? sourcePrereleaseChannel
        }
        if let shortVersion, !shortVersion.isEmpty {
            version = Self.marketingVersion(shortVersion, build: enclosureBuildVersion ?? buildVersion)
            hasMarketingVersion = true
        } else if !hasMarketingVersion, let enclosureBuildVersion {
            // Some appcasts (e.g. Melodics) put a different generic value on
            // the item. Keep the displayed version and selected Mac build together.
            version = enclosureBuildVersion
        }
        if let urlString = attributeDict["url"] {
            downloadURL = URL(string: urlString, relativeTo: baseURL)?.absoluteURL
        }
        hasEdSignature = !(attributeDict["sparkle:edSignature"]
            ?? attributeDict["edSignature"]
            ?? "").isEmpty
        let declaredInstallationType = attributeDict["sparkle:installationType"]
            ?? attributeDict["installationType"]
        let extensionName = downloadURL?.pathExtension.lowercased()
        if declaredInstallationType?.lowercased().contains("package") == true
            || extensionName == "pkg" || extensionName == "mpkg" {
            installationType = .package
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        if deltaDepth > 0 {
            deltaDepth -= 1
            return
        }
        guard inItem else { return }
        let qualified = qName ?? elementName
        let text = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
        let localName = qualified.split(separator: ":").last.map(String.init) ?? elementName
        if qualified == "sparkle:os" {
            targetsMac = targetsMac && Self.isMac(text)
        } else if localName == "minimumSystemVersion", !text.isEmpty {
            minimumSystemVersion = isOmniFeed && text.hasPrefix("v") ? String(text.dropFirst()) : text
        } else if localName == "maximumSystemVersion" {
            maximumSystemVersion = text
        } else if localName == "hardwareRequirements" {
            hardwareRequirements = text
        } else if qualified == "sparkle:shortVersionString" || elementName == "shortVersionString"
                    || (isOmniFeed && qualified == "omniappcast:marketingVersion") {
            if !text.isEmpty {
                version = Self.marketingVersion(text, build: buildVersion)
                hasMarketingVersion = true
            }
        } else if qualified == "sparkle:version" || elementName == "version"
                    || (isOmniFeed && qualified == "omniappcast:buildVersion") {
            if !text.isEmpty {
                buildVersion = text
                if version == nil { version = text }
            }
        } else if qualified == "sparkle:channel" || elementName == "channel"
                    || (isOmniFeed && qualified == "omniappcast:updateTrack") {
            if let channel = Self.channel(named: text) { sourcePrereleaseChannel = channel }
        } else if elementName == "description" {
            releaseNotes = text
        } else if elementName == "item" {
            defer { inItem = false }
            guard parsedCount < Self.maximumItems else {
                parser.abortParsing()
                return
            }
            // Omni also advertises paid major upgrades as links with no archive.
            guard targetsMac, hasMacEnclosure || (!hasEnclosure && !isOmniFeed) else { return }
            if baseURL.host == "rogueamoeba.net", baseURL.path == "/ping/versionCheck.cgi" {
                // The service puts the marketing version in sparkle:version.
                // Comparing it against the installed numeric build skips every update.
                guard version?.wholeMatch(of: /[0-9]+(?:\.[0-9]+){1,3}/) != nil else { return }
                hasMarketingVersion = true
                buildVersion = nil
            }
            if baseURL.host == "handbrake.fr",
               let label = version?.wholeMatch(of: /([0-9]+(?:\.[0-9]+)+) (?:x86_64|arm64)/) {
                version = String(label.1)
            }
            if baseURL.host == "www.xquartz.org",
               let label = version?.wholeMatch(of: /XQuartz-([0-9]+(?:\.[0-9]+)+)/) {
                // The appcast's numeric build is distinct from the release name.
                version = String(label.1)
            }
            if baseURL.host == "www.siliconmotion.com",
               baseURL.path == "/downloads/InstantView/Mac/MacAppupdate.V4.xml",
               let label = version.flatMap(PublicAppcast.instantViewVersion) {
                version = label
            }
            if baseURL.host == "app.hubstaff.com" {
                // Hubstaff appends a commit hash, shared by all Mac architectures.
                guard let path = downloadURL?.path, path.contains("-standard-mac-os-x-"), path.hasSuffix("-release/dmg"),
                      let release = version?.wholeMatch(of: /([0-9]+\.[0-9]+\.[0-9]+)(?:-[a-f0-9]{7,40})?/) else { return }
                version = String(release.1)
                buildVersion = nil
            }
            if let version {
                parsedCount += 1
                let item = SparkleFeedItem(
                    version: version,
                    buildVersion: buildVersion,
                    hasMarketingVersion: hasMarketingVersion,
                    sourcePrereleaseChannel: sourcePrereleaseChannel,
                    releaseNotes: releaseNotes,
                    downloadURL: downloadURL,
                    installationType: installationType,
                    hasEdSignature: hasEdSignature,
                    minimumSystemVersion: minimumSystemVersion,
                    maximumSystemVersion: maximumSystemVersion,
                    hardwareRequirements: hardwareRequirements
                )
                if accepts?(item) == true, best.map({ Self.precedes($0, item) }) ?? true {
                    best = item
                    bestNotesAreMarkdown = descriptionIsMarkdown
                }
            }
        }
        currentText = ""
    }

    private static func isMac(_ os: String?) -> Bool {
        guard let os else { return true }
        return ["macos", "macosx", "osx", "mac", "darwin"].contains(os.lowercased())
    }

    /// Sparkle offers items on any named channel only to users who opt in.
    /// Unknown names such as "canary" or "insider" are therefore prereleases.
    static func channel(named rawName: String) -> PrereleaseChannel? {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !name.isEmpty, !["default", "release", "stable", "production"].contains(name) else { return nil }
        return VersionComparator.prereleaseChannel(for: name) ?? .prerelease
    }

    /// Some feeds annotate shortVersionString with the build, e.g. "1.4.2 (812)".
    static func marketingVersion(_ value: String, build: String?) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasSuffix(")"), let open = trimmed.lastIndex(of: "(") else { return trimmed }
        let annotation = trimmed[trimmed.index(after: open)..<trimmed.index(before: trimmed.endIndex)]
            .trimmingCharacters(in: .whitespaces).lowercased()
        let normalizedBuild = build?.trimmingCharacters(in: .whitespaces).lowercased()
        let isBuildAnnotation = annotation == normalizedBuild
            || annotation.hasPrefix("build") || annotation.allSatisfy(\.isNumber)
        let base = trimmed[..<open].trimmingCharacters(in: .whitespaces)
        return isBuildAnnotation && base.contains(where: \.isNumber) ? base : trimmed
    }

    override func appendXMLText(_ string: String, parser: XMLParser) {
        guard inItem, deltaDepth == 0 else { return }
        // UTF-8 length bounds the character count without rescanning each growing field.
        if currentText.utf8.count + string.utf8.count > Self.maximumFieldCharacters,
           currentText.count + string.count > Self.maximumFieldCharacters {
            parser.abortParsing()
            return
        }
        currentText += string
    }
}

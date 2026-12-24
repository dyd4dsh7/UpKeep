import CoreServices
import Foundation

enum AppDiscovery {
    struct Inventory: Sendable {
        var apps: [InstalledApp] = []
        var incomplete = false
        var unreadableApps = Set<URL>()

        mutating func recordFailure(_ url: URL) {
            incomplete = true
            if url.pathExtension.lowercased() == "app" { unreadableApps.insert(url) }
        }
    }

    static func discover() async -> [InstalledApp] {
        await Task.detached(priority: .userInitiated) {
            discoverSynchronously().apps
        }.value
    }

    /// Scan-only inventory. Retain the same roots, bundle IDs and paths,
    /// including wrapped apps and Safari. A cancelled scan must never see
    /// a partial list as evidence that an owner is absent.
    @concurrent
    static func discoverForCleanup(ownersOnly: Bool) async throws -> Inventory {
        try Task.checkCancellation()
        let inventory = discoverSynchronously(ownersOnly: ownersOnly)
        try Task.checkCancellation()
        return inventory
    }

    /// Re-reads one application bundle without enumerating either Applications folder.
    static func discover(at url: URL) async -> InstalledApp? {
        await Task.detached(priority: .userInitiated) {
            let registrations = microsoftAutoUpdateRegistrations()
            return app(at: url, microsoftRegistrations: registrations, registeredPaths: Set(registrations.keys))
        }.value
    }

    private static func discoverSynchronously(ownersOnly: Bool = false) -> Inventory {
        let fileManager = FileManager.default
        let microsoftRegistrations = ownersOnly ? [:] : microsoftAutoUpdateRegistrations()
        let registeredPaths = Set(microsoftRegistrations.keys)
        func discoverBundle(_ url: URL) -> InstalledApp? {
            app(at: url, microsoftRegistrations: microsoftRegistrations, registeredPaths: registeredPaths,
                ownersOnly: ownersOnly)
        }
        let roots = [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
        ]

        var inventory = Inventory()
        var seenPaths = Set<String>()

        for root in roots {
            var info = stat()
            if lstat(root.path, &info) != 0 {
                // The per-user Applications folder is optional. Access denied
                // cannot be interpreted as proof that a bundle is absent.
                if errno != ENOENT || root == roots.first { inventory.incomplete = true }
                continue
            }
            guard let enumerator = fileManager.enumerator(
                at: root,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles, .skipsPackageDescendants],
                errorHandler: { url, _ in
                    inventory.recordFailure(url)
                    return true
                }
            ) else { inventory.incomplete = true; continue }

            for case let url as URL in enumerator where url.pathExtension.lowercased() == "app" {
                if ownersOnly && Task.isCancelled { return Inventory(incomplete: true) }
                guard seenPaths.insert(url.standardizedFileURL.path).inserted else { continue }
                guard let app = autoreleasepool(invoking: { discoverBundle(url) }) else {
                    // Ignore aliases and empty .app folders, but keep track of
                    // actual bundles whose metadata we couldn't read.
                    if lstat(url.appendingPathComponent("Contents/Info.plist").path, &info) == 0
                        || (errno != ENOENT && errno != ENOTDIR) { inventory.recordFailure(url) }
                    continue
                }
                inventory.apps.append(app)
            }
        }

        // Recent macOS releases hide Safari's protected link into the system
        // volume. Keep ignoring other hidden bundles, including update staging.
        let safari = URL(fileURLWithPath: "/Applications/Safari.app", isDirectory: true)
        if !seenPaths.contains(safari.path), AppUninstaller.isSystemProtected(safari),
           let browser = discoverBundle(safari),
           browser.bundleIdentifier?.lowercased() == "com.apple.safari" {
            inventory.apps.append(browser)
        }

        inventory.apps.sort {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        return inventory
    }

    private static func app(
        at url: URL,
        microsoftRegistrations: [String: MicrosoftAutoUpdateRegistration],
        registeredPaths: Set<String>,
        ownersOnly: Bool = false
    ) -> InstalledApp? {
        let infoURL = url.appendingPathComponent("Contents/Info.plist")
        guard let infoData = try? Data(contentsOf: infoURL, options: .mappedIfSafe),
              let info = try? PropertyListSerialization.propertyList(
                from: infoData,
                options: [],
                format: nil
              ) as? [String: Any]
        else { return wrappedIOSApp(at: url) }
        let bundleIdentifier = info["CFBundleIdentifier"] as? String
        let name = displayName(info: info, fallback: url.deletingPathExtension().lastPathComponent)
        let shortVersion = (info["CFBundleShortVersionString"] as? String)
            ?? (info["CFBundleVersion"] as? String)
            ?? "Unknown"
        let build = info["CFBundleVersion"] as? String
        let receiptURL = url.appendingPathComponent("Contents/_MASReceipt/receipt")
        let hasReceipt = FileManager.default.fileExists(atPath: receiptURL.path)
        if ownersOnly {
            return InstalledApp(name: name, bundleIdentifier: bundleIdentifier, installedVersion: shortVersion,
                                buildVersion: build, url: url, sparkleFeedURL: nil, githubRepository: nil,
                                hasAppStoreReceipt: hasReceipt)
        }
        let dates = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
        let architectures = AppArchitectureInspector.architectures(at: url, info: info)
        let intel = AppArchitecture(architectures: architectures) == .intel || !AppArchitectureInspector.isAppleSilicon
        let feed = sparkleFeedURL(
            info: info,
            bundleIdentifier: bundleIdentifier,
            defaults: .standard,
            intel: intel
        )
        let electronUpdate = electronUpdateMetadata(at: url)
        let identifier = bundleIdentifier?.lowercased()
        let macProduct = GitHubMacProduct.match(bundleID: identifier, url: url, intel: intel)
        // A private Electron configuration must never be redirected to a
        // similarly named public release. Preserve explicit user mappings.
        let declaredRepository = electronUpdate.isConfigured
            ? electronUpdate.repository ?? customGitHubRepository(bundleIdentifier: identifier)
            : githubRepository(from: info, feedURL: feed) ?? trustedGitHubRepository(bundleIdentifier: identifier)
        let contentsURL = url.appendingPathComponent("Contents", isDirectory: true)
        let appPath = url.standardizedFileURL.path
        let mozillaUpdate = mozillaUpdateMetadata(
            bundleIdentifier: bundleIdentifier,
            installedVersion: shortVersion,
            contentsURL: contentsURL
        )
        let chromiumUpdateChannel = chromiumUpdateChannel(bundleIdentifier: bundleIdentifier)
        let braveUpdateChannel = braveUpdateChannel(bundleIdentifier: bundleIdentifier)
        let steamAppID = steamAppID(at: url)
        let management = updateManagement(
            bundleIdentifier: bundleIdentifier,
            appPath: appPath,
            hasReceipt: hasReceipt,
            receiptType: appStoreReceiptType(at: url),
            hasEmbeddedProvisioningProfile: FileManager.default.fileExists(
                atPath: contentsURL.appendingPathComponent("embedded.provisionprofile").path
            ),
            hasSetappFramework: containsSetappFramework(in: contentsURL),
            isSteamLauncher: steamAppID != nil,
            microsoftRegisteredPaths: registeredPaths
        )
        let steamClient = management == .steam && steamAppID == nil && identifier == "com.valvesoftware.steam"
            ? SteamClientRelease.installed() : nil
        let positron = management == .direct && identifier == "co.posit.positron"
            && !electronUpdate.isConfigured && feed == nil && declaredRepository == nil
            ? PositronInstallation.read(in: contentsURL) : nil
        let defold = management == .direct && !hasReceipt && identifier == "com.defold.editor"
            && url.lastPathComponent == "Defold.app" && !electronUpdate.isConfigured && feed == nil && declaredRepository == nil
            ? DefoldInstallation.read(in: contentsURL) : nil
        // Microsoft AutoUpdate records each app's ID and channel; its public
        // manifests give the newest build for that channel.
        var vendorUpdateProduct: VendorUpdateProduct? = switch management {
        case .microsoftAutoUpdate: microsoftRegistrations[appPath].flatMap { registration in
            guard registration.manifestURL != nil else { return nil }
            if let product = registration.product, identifier != product.bundleID { return nil }
            return .microsoftAutoUpdate(registration)
        }
        case .steam: steamClient.map { .steamClient(beta: $0.beta) }
        case .jetBrainsToolbox where identifier == "com.jetbrains.toolbox":
            VendorUpdateProduct.product(bundleIdentifier: bundleIdentifier)
        case .direct where macProduct == .history(.idea) || macProduct == .history(.pycharm):
            // OSS and legacy Community share bundle IDs, but not release streams.
            nil
        case .direct where electronUpdate.isConfigured || feed != nil:
            // Respect the publisher's configured stream, including private
            // Electron channels which cannot be checked by Upkeep.
            nil
        case .direct where intel && (identifier == "ai.elementlabs.lmstudio" || identifier == "ai.lykos.stabilitymatrix"):
            nil
        case .direct where identifier == "co.posit.positron":
            positron.map { .positron(daily: $0.daily) }
        case .direct where identifier == "com.defold.editor":
            defold.map { .defold($0.channel) }
        case .direct where identifier == "com.github.githubclient" && declaredRepository != nil:
            // Preserve a repository explicitly selected by its owner.
            nil
        case .direct, .discord, .thincast: VendorUpdateProduct.product(bundleIdentifier: bundleIdentifier, info: info)
        default: nil
        }
        let managedStatus = managedUpdateStatus(
            management: management,
            steamAppID: steamAppID
        )
        let permitsPublicFeed = management == .direct && !hasReceipt && feed == nil && declaredRepository == nil
            && !electronUpdate.isConfigured && vendorUpdateProduct == nil && mozillaUpdate.product == nil
            && chromiumUpdateChannel == nil && braveUpdateChannel == nil
        if permitsPublicFeed, let identifier {
            if let channel = PublicElectronRelease.channels[identifier],
               channel.matches(filename: url.lastPathComponent, version: shortVersion, intel: intel) {
                vendorUpdateProduct = .electron(channel)
            } else if let channel = PublicTauriRelease.channels[identifier],
                      channel.matches(filename: url.lastPathComponent, version: shortVersion, intel: intel) {
                vendorUpdateProduct = .tauri(channel)
            } else if let channel = PublicDownloadRelease.channels[identifier]?.first(where: {
                $0.matches(filename: url.lastPathComponent, version: shortVersion, intel: intel)
            }) {
                vendorUpdateProduct = .download(channel)
            } else if let page = MacReleasePage.channels[identifier],
                      page.matches(filename: url.lastPathComponent, version: shortVersion, intel: intel) {
                vendorUpdateProduct = .releasePage(page)
            } else if identifier == "com.scootersoftware.beyondcompare", url.lastPathComponent == "Beyond Compare.app",
                      let match = shortVersion.wholeMatch(of: /([45])\.[0-9]+\.[0-9]+(?:\.[0-9]+)?/),
                      let edition = Int(match.1) {
                vendorUpdateProduct = .beyondCompare(edition: edition)
            } else if identifier == "com.smartcodeltd.stremio", url.lastPathComponent == "Stremio.app",
                      shortVersion.wholeMatch(of: /4\.[0-9]+\.[0-9]+/) != nil {
                // The v5 beta shares the stable ID, filename and numeric version format.
                // Keep v5 available for browsing only unless the app declares its own feed.
                vendorUpdateProduct = .stremio(edition: 4)
            }
        }
        let canUseFallback = permitsPublicFeed && vendorUpdateProduct == nil
        // A publisher may use one repository and bundle ID for several builds.
        // Respect an explicit public Electron channel only when every field agrees.
        let githubFallback = macProduct.flatMap { product -> GitHubMacProduct? in
            if let channel = product.electronChannel {
                guard product.acceptsVersion(shortVersion) else { return nil }
                if management == .direct, !hasReceipt, feed == nil,
                   electronUpdate.repository?.lowercased() == product.source.repository.lowercased(),
                   electronUpdate.channel == channel { return product }
                return canUseFallback ? product : nil
            }
            return canUseFallback && product.acceptsVersion(shortVersion) ? product : nil
        }
        let fallback = canUseFallback && githubFallback == nil
            ? PublicAppcast.fallback(for: identifier, filename: url.lastPathComponent, version: shortVersion, intel: intel) : nil
        let zenBuild: String?
        if case .zen = vendorUpdateProduct {
            zenBuild = zenBuildID(in: contentsURL, version: shortVersion)
        } else {
            zenBuild = nil
        }

        let instantView = identifier == "com.smi-inc.instantview" ? PublicAppcast.instantViewVersion(shortVersion) : nil
        return InstalledApp(
            name: name,
            bundleIdentifier: bundleIdentifier,
            installedVersion: steamClient.map { "Build \($0.build)" } ?? positron?.version ?? defold?.version ?? instantView ?? shortVersion,
            buildVersion: steamClient?.build ?? zenBuild ?? build,
            url: url,
            sparkleFeedURL: feed ?? fallback?.url(intel: intel),
            fallbackAppcast: fallback,
            githubRepository: declaredRepository ?? githubFallback?.source.repository,
            fallbackGitHubProduct: githubFallback,
            hasUnresolvedUpdateChannel: (electronUpdate.isConfigured && electronUpdate.feedURL == nil && electronUpdate.repository == nil)
                || (mozillaUpdate.product != nil && mozillaUpdate.channel == nil)
                || (canUseFallback && fallback == nil && githubFallback == nil
                    && (PublicAppcast.hasStandaloneFeed(for: identifier)
                        || VendorUpdateProduct.hasKnownChannel(for: identifier)
                        || identifier.map(GitHubMacProduct.knownIDs.contains) == true)),
            hasAppStoreReceipt: hasReceipt,
            updateManagement: management,
            hasBuiltInUpdater: feed != nil || fallback != nil || electronUpdate.isConfigured
                || mozillaUpdate.channel != nil
                || chromiumUpdateChannel != nil || braveUpdateChannel != nil
                || vendorUpdateProduct?.usesBuiltInUpdater == true || containsBuiltInUpdaterFramework(in: contentsURL),
            mozillaUpdateProduct: mozillaUpdate.product,
            mozillaUpdateChannel: mozillaUpdate.channel,
            chromiumUpdateChannel: chromiumUpdateChannel,
            braveUpdateChannel: braveUpdateChannel,
            electronUpdateFeedURL: electronUpdate.feedURL,
            vendorUpdateProduct: vendorUpdateProduct,
            steamAppID: steamAppID,
            managedUpdateStatus: managedStatus,
            installedAt: dates?.creationDate,
            modifiedAt: dates?.contentModificationDate,
            architectures: architectures
        )
    }

    // MARK: - iPhone and iPad apps

    /// iPhone and iPad apps on Apple silicon install as `Name.app/Wrapper/Name.app`,
    /// with a `WrappedBundle` link and no `Contents` folder. The App Store writes
    /// `Wrapper/iTunesMetadata.plist` instead of a `_MASReceipt`.
    static func wrappedIOSBundle(at url: URL) -> URL? {
        let fileManager = FileManager.default
        guard !fileManager.fileExists(atPath: url.appendingPathComponent("Contents/Info.plist").path) else { return nil }
        let wrapper = url.appendingPathComponent("Wrapper", isDirectory: true)
        let bundles = ((try? fileManager.contentsOfDirectory(at: wrapper, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension.lowercased() == "app" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        return bundles.first { fileManager.fileExists(atPath: $0.appendingPathComponent("Info.plist").path) }
    }

    private static func wrappedIOSApp(at url: URL) -> InstalledApp? {
        guard let bundle = wrappedIOSBundle(at: url),
              let infoData = try? Data(contentsOf: bundle.appendingPathComponent("Info.plist"), options: .mappedIfSafe),
              let info = try? PropertyListSerialization.propertyList(from: infoData, format: nil) as? [String: Any]
        else { return nil }
        let fileManager = FileManager.default
        let hasStoreMetadata = fileManager.fileExists(
            atPath: url.appendingPathComponent("Wrapper/iTunesMetadata.plist").path
        )
        let management = wrappedIOSUpdateManagement(
            hasStoreMetadata: hasStoreMetadata,
            hasEmbeddedProvisioningProfile: fileManager.fileExists(
                atPath: bundle.appendingPathComponent("embedded.mobileprovision").path
            )
        )
        let dates = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
        return InstalledApp(
            name: displayName(info: info, fallback: url.deletingPathExtension().lastPathComponent),
            bundleIdentifier: info["CFBundleIdentifier"] as? String,
            installedVersion: (info["CFBundleShortVersionString"] as? String)
                ?? (info["CFBundleVersion"] as? String) ?? "Unknown",
            buildVersion: info["CFBundleVersion"] as? String,
            url: url,
            sparkleFeedURL: nil,
            githubRepository: nil,
            hasAppStoreReceipt: hasStoreMetadata,
            updateManagement: management,
            hasBuiltInUpdater: false,
            isWrappedIOSApp: true,
            managedUpdateStatus: management.isExternallyManaged
                ? ManagedUpdateStatus(state: .managed, detail: management.updateExplanation) : nil,
            installedAt: dates?.creationDate,
            modifiedAt: dates?.contentModificationDate,
            architectures: AppArchitectureInspector.architectures(atIOSBundle: bundle, info: info)
        )
    }

    /// App Store builds carry store metadata. TestFlight builds keep their
    /// provisioning profile, which the App Store strips. Anything else was
    /// installed another way and has no update source.
    static func wrappedIOSUpdateManagement(
        hasStoreMetadata: Bool,
        hasEmbeddedProvisioningProfile: Bool
    ) -> AppUpdateManagement {
        if hasEmbeddedProvisioningProfile { return .testFlight }
        return hasStoreMetadata ? .appStore : .direct
    }

    static func updateManagement(
        bundleIdentifier: String?,
        appPath: String,
        hasReceipt: Bool,
        receiptType: @autoclosure () -> String?,
        hasEmbeddedProvisioningProfile: @autoclosure () -> Bool,
        hasSetappFramework: @autoclosure () -> Bool,
        isSteamLauncher: Bool = false,
        microsoftRegisteredPaths: Set<String>
    ) -> AppUpdateManagement {
        let identifier = bundleIdentifier?.lowercased() ?? ""
        if identifier.contains("-setapp") || hasSetappFramework() { return .setapp }

        if hasReceipt {
            let receiptType = receiptType()
            let normalizedReceiptType = receiptType?.lowercased() ?? ""
            if normalizedReceiptType.contains("sandbox")
                || (receiptType == nil && hasEmbeddedProvisioningProfile()) {
                return .testFlight
            }
            return .appStore
        }

        let standardizedPath = URL(fileURLWithPath: appPath).standardizedFileURL.path
        if isSteamLauncher || identifier == "com.valvesoftware.steam" { return .steam }
        if identifier == "com.apple.safari" { return .macOS }
        // Apple's utilities outside the App Store, such as Feedback Assistant,
        // come with macOS or its beta program.
        if identifier.hasPrefix("com.apple."), standardizedPath.hasPrefix("/Applications/Utilities/") { return .macOS }
        if identifier == "com.anthropic.claude-code-url-handler" { return .claudeCode }
        if identifier == "io.tailscale.ipn.macsys" { return .tailscale }
        if ["com.thincast.rdc.app", "com.thincast.client.rdwebaccessclient", "com.thincast.tcc.updater.app"]
            .contains(identifier) { return .thincast }
        if identifier == "com.spotify.client" { return .spotify }
        if identifier.hasPrefix("com.hnc.discord"),
           VendorUpdateProduct.product(bundleIdentifier: identifier)?.discordChannel != nil { return .discord }
        if identifier == "com.epicgames.epicgameslauncher" { return .epicGames }
        if identifier == "com.jetbrains.toolbox" { return .jetBrainsToolbox }

        if microsoftRegisteredPaths.contains(standardizedPath) || microsoftAutoUpdateBundleIdentifiers.contains(identifier) {
            return .microsoftAutoUpdate
        }
        if identifier.hasPrefix("com.adobe.") { return .adobeCreativeCloud }
        if standardizedPath.localizedCaseInsensitiveContains("/JetBrains Toolbox/") {
            return .jetBrainsToolbox
        }
        return .direct
    }

    private static func appStoreReceiptType(at url: URL) -> String? {
        guard let item = MDItemCreate(kCFAllocatorDefault, url.path as CFString) else { return nil }
        return MDItemCopyAttribute(item, "kMDItemAppStoreReceiptType" as CFString) as? String
    }

    private static func containsSetappFramework(in contentsURL: URL) -> Bool {
        let candidates = [
            contentsURL.appendingPathComponent("Frameworks/Setapp.framework"),
            contentsURL.appendingPathComponent("Frameworks/Setapp.xcframework"),
            contentsURL.appendingPathComponent("Resources/SetappFramework-Resources.bundle"),
            contentsURL.appendingPathComponent("Resources/setappPublicKey.pem")
        ]
        return candidates.contains { FileManager.default.fileExists(atPath: $0.path) }
    }

    private static func containsBuiltInUpdaterFramework(in contentsURL: URL) -> Bool {
        let frameworks = contentsURL.appendingPathComponent("Frameworks", isDirectory: true)
        return ["Sparkle.framework", "Squirrel.framework", "ShipIt.framework"].contains {
            FileManager.default.fileExists(atPath: frameworks.appendingPathComponent($0).path)
        }
    }

    static func mozillaUpdateMetadata(
        bundleIdentifier: String?,
        installedVersion: String,
        contentsURL: URL? = nil
    ) -> (product: MozillaUpdateProduct?, channel: MozillaUpdateChannel?) {
        switch bundleIdentifier?.lowercased() {
        case "org.mozilla.firefox":
            return (.firefox, mozillaChannel(from: installedVersion, contentsURL: contentsURL))
        case "org.mozilla.firefoxdeveloperedition":
            return (.firefox, .developerEdition)
        case "org.mozilla.nightly":
            return (.firefox, .nightly)
        case "org.mozilla.thunderbird":
            return (.thunderbird, mozillaChannel(from: installedVersion, contentsURL: contentsURL))
        case "org.mozilla.thunderbirdbeta":
            return (.thunderbird, .beta)
        case "org.mozilla.thunderbird-daily", "org.mozilla.thunderbirddaily":
            return (.thunderbird, .nightly)
        default:
            return (nil, nil)
        }
    }

    static func mozillaUpdateChannel(
        bundleIdentifier: String?,
        installedVersion: String
    ) -> MozillaUpdateChannel? {
        mozillaUpdateMetadata(
            bundleIdentifier: bundleIdentifier,
            installedVersion: installedVersion
        ).channel
    }

    private static func zenBuildID(in contents: URL, version: String) -> String? {
        let file = contents.appendingPathComponent("Resources/application.ini")
        guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 65_536,
              let ini = try? String(contentsOf: file, encoding: .utf8),
              let section = ini.firstMatch(of: /(?m)^\[App\]\r?\n([^\[]+)/),
              let release = section.1.firstMatch(of: /(?m)^Version=([^\r\n]+)/), release.1 == version,
              let build = section.1.firstMatch(of: /(?m)^BuildID=([0-9]{14})\r?$/) else { return nil }
        return String(build.1)
    }

    private static func mozillaChannel(from version: String, contentsURL: URL?) -> MozillaUpdateChannel? {
        // Firefox release, beta and ESR can share the same bundle ID and
        // marketing version. Read the one preference as text, never as JS.
        if let prefs = contentsURL?.appendingPathComponent("Resources/defaults/pref/channel-prefs.js"),
           let contents = try? String(contentsOf: prefs, encoding: .utf8),
           let entry = contents.firstMatch(of: /(?m)^[ \t]*pref\([ \t]*"app\.update\.channel",[ \t]*"([^"]+)"[ \t]*\)/) {
            switch entry.1 {
            case "release": return .release
            case "beta": return .beta
            case "aurora": return .developerEdition
            case "esr": return .esr
            case "nightly": return .nightly
            default: return nil
            }
        }
        let normalized = version.lowercased()
        if normalized.contains("esr") { return .esr }
        if normalized.contains("a") { return .nightly }
        if normalized.contains("b") { return .beta }
        return .release
    }

    static func chromiumUpdateChannel(bundleIdentifier: String?) -> ChromiumUpdateChannel? {
        switch bundleIdentifier?.lowercased() {
        case "com.google.chrome": .stable
        case "com.google.chrome.beta": .beta
        case "com.google.chrome.dev": .dev
        case "com.google.chrome.canary": .canary
        default: nil
        }
    }

    static func braveUpdateChannel(bundleIdentifier: String?) -> BraveUpdateChannel? {
        switch bundleIdentifier?.lowercased() {
        case "com.brave.browser": .release
        case "com.brave.browser.beta": .beta
        case "com.brave.browser.dev": .dev
        case "com.brave.browser.nightly": .nightly
        default: nil
        }
    }

    private static func steamAppID(at appURL: URL) -> String? {
        let launcher = appURL.appendingPathComponent("Contents/MacOS/run.sh")
        guard let contents = try? String(contentsOf: launcher, encoding: .utf8),
              let regex = try? NSRegularExpression(pattern: #"steam://run/(\d+)"#),
              let match = regex.firstMatch(
                in: contents,
                range: NSRange(contents.startIndex..., in: contents)
              ),
              let range = Range(match.range(at: 1), in: contents)
        else { return nil }
        return String(contents[range])
    }

    /// Each entry was checked against the repository's source (bundle ID) and
    /// its releases (a macOS ZIP or DMG asset).
    private static let trustedGitHubRepositories: [String: String] = [
        "com.electron.ollama": "ollama/ollama",
        "com.puremac.app": "momenbasel/PureMac",
        "com.utmapp.utm": "utmapp/UTM",
        "dev.ahmed.blitztree": "ahmedkhaleel2004/blitztree",
        "eu.exelban.stats": "exelban/stats",
        "io.github.marticliment.unigetui": "Devolutions/UniGetUI",
        "rocks.spotifast.spotifast": "crmne/spotifast"
    ]

    /// ChatGPT (Codex) packages a public appcast in app.asar. Use the feed for
    /// the installed binary, including Intel copies running through Rosetta.
    /// The per-installation backend requires an installation ID.
    static func trustedSparkleFeedURL(bundleIdentifier: String?, intel: Bool = !AppArchitectureInspector.isAppleSilicon) -> URL? {
        guard bundleIdentifier?.lowercased() == PublicAppcast.chatGPT.bundleID else { return nil }
        return PublicAppcast.chatGPT.url(intel: intel)
    }

    static func trustedGitHubRepository(bundleIdentifier: String?) -> String? {
        guard let identifier = bundleIdentifier?.lowercased() else { return nil }
        return customGitHubRepository(bundleIdentifier: identifier)
            ?? trustedGitHubRepositories[identifier]
    }

    static func customGitHubRepository(
        bundleIdentifier: String?,
        defaults: UserDefaults = .standard
    ) -> String? {
        guard let identifier = bundleIdentifier?.lowercased(),
              let mappings = defaults.dictionary(forKey: "customGitHubRepositories") as? [String: String]
        else { return nil }
        return mappings[identifier]
    }

    static func sparkleFeedURL(
        info: [String: Any],
        bundleIdentifier: String?,
        defaults: UserDefaults,
        intel: Bool = !AppArchitectureInspector.isAppleSilicon
    ) -> URL? {
        let infoCandidates = [
            info["SUFeedURL"] as? String,
            info["SUSparkleFeedURL"] as? String,
            info["SparkleFeedURL"] as? String,
            (info["Sparkle"] as? [String: Any])?["FeedURL"] as? String
        ]
        let preferenceCandidates: [String?]
        if let bundleIdentifier,
           let domain = defaults.persistentDomain(forName: bundleIdentifier) {
            preferenceCandidates = [
                domain["SUFeedURL"] as? String,
                domain["SUSparkleFeedURL"] as? String,
                domain["SparkleFeedURL"] as? String
            ]
        } else {
            preferenceCandidates = []
        }
        let declared = (infoCandidates + preferenceCandidates)
            .compactMap { $0 }
            .compactMap(URL.init(string:))
            .first { $0.scheme?.lowercased() == "https" }
        if let declared { return declared }

        // Both standalone apps select a channel at runtime. App Store receipts
        // and TestFlight still take precedence when choosing sources.
        switch bundleIdentifier?.lowercased() {
        case "net.whatsapp.whatsapp":
            guard let configuration = info["ConfigType"] as? String,
                  configuration == "Release" || configuration == "Beta" else { return nil }
            if configuration == "Release" { return PublicAppcast.whatsApp.url(intel: intel) }
            return URL(string: "https://web.whatsapp.com/desktop/mac_native/updates/?branch=master&configuration=Beta")
        case "io.tailscale.ipn.macsys":
            let unstable = defaults.persistentDomain(forName: "io.tailscale.ipn.macsys")?["UnstableUpdatesEnabled"] as? Bool == true
            return PublicAppcast.tailscale(unstable: unstable).url(intel: intel)
        default:
            return trustedSparkleFeedURL(bundleIdentifier: bundleIdentifier, intel: intel)
        }
    }

    private static func managedUpdateStatus(
        management: AppUpdateManagement,
        steamAppID: String?
    ) -> ManagedUpdateStatus? {
        if management == .steam, let steamAppID,
           let status = steamUpdateStatus(appID: steamAppID) {
            return status
        }
        guard management.isExternallyManaged else { return nil }
        return ManagedUpdateStatus(
            state: .managed,
            detail: management.updateExplanation
        )
    }

    static func steamUpdateStatus(
        appID: String,
        applicationSupportURL: URL? = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first
    ) -> ManagedUpdateStatus? {
        guard let applicationSupportURL else { return nil }
        let manifest = applicationSupportURL
            .appendingPathComponent("Steam/steamapps/appmanifest_\(appID).acf")
        guard let contents = try? String(contentsOf: manifest, encoding: .utf8) else { return nil }

        func value(_ key: String) -> String? {
            let pattern = "\"\(NSRegularExpression.escapedPattern(for: key))\"\\s+\"([^\"]*)\""
            guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
                  let match = regex.firstMatch(
                    in: contents,
                    range: NSRange(contents.startIndex..., in: contents)
                  ),
                  let range = Range(match.range(at: 1), in: contents)
            else { return nil }
            return String(contents[range])
        }

        let flags = Int(value("StateFlags") ?? "") ?? 0
        let downloaded = Double(value("BytesDownloaded") ?? "") ?? 0
        let total = Double(value("BytesToDownload") ?? "") ?? 0
        let progress = total > 0 ? downloaded / total : nil

        if flags & 4096 != 0 {
            return ManagedUpdateStatus(
                state: .downloading,
                detail: "Steam is downloading this update.",
                progress: progress
            )
        }
        if flags & (8 | 32 | 1024 | 2048 | 8192 | 16384) != 0 {
            return ManagedUpdateStatus(
                state: .installing,
                detail: "Steam is preparing or installing this update.",
                progress: progress
            )
        }
        if flags & 16 != 0 {
            return ManagedUpdateStatus(
                state: .queued,
                detail: "The Steam update is paused or queued.",
                progress: progress
            )
        }
        if flags & 2 != 0 {
            return ManagedUpdateStatus(
                state: .queued,
                detail: "Steam reports an update is required."
            )
        }
        return ManagedUpdateStatus(
            state: .managed,
            detail: "Steam reports the installed files are current."
        )
    }

    /// Apps registered with Microsoft AutoUpdate, keyed by standardized path.
    private static func microsoftAutoUpdateRegistrations() -> [String: MicrosoftAutoUpdateRegistration] {
        guard let defaults = UserDefaults(suiteName: "com.microsoft.autoupdate2") else { return [:] }
        return microsoftAutoUpdateRegistrations(
            applications: defaults.dictionary(forKey: "Applications") ?? [:],
            globalChannel: defaults.string(forKey: "ChannelName")
        )
    }

    /// Each entry carries its "Application ID" (such as MSWD2019) and may pin
    /// its own "ChannelName"; otherwise the global channel applies.
    static func microsoftAutoUpdateRegistrations(
        applications: [String: Any],
        globalChannel: String?
    ) -> [String: MicrosoftAutoUpdateRegistration] {
        var output: [String: MicrosoftAutoUpdateRegistration] = [:]
        for (path, value) in applications {
            let entry = value as? [String: Any]
            let identifier = entry?["Application ID"] as? String ?? ""
            var channel = MicrosoftAutoUpdateChannel(name: entry?["ChannelName"] as? String ?? globalChannel)
            // Microsoft's CurrentThrottle is Outlook-only. Other applications
            // on that setting follow Current, as in Microsoft AutoUpdate.
            if channel == .currentThrottle && identifier != "OPIM2019" { channel = .production }
            output[URL(fileURLWithPath: path).standardizedFileURL.path] = MicrosoftAutoUpdateRegistration(
                applicationID: identifier.range(of: #"^[A-Za-z][A-Za-z0-9]{3,15}$"#, options: .regularExpression) == nil
                    ? nil : identifier,
                channel: channel
            )
        }
        return output
    }

    /// Display names can carry invisible format characters, such as the
    /// left-to-right mark at the start of WhatsApp's.
    static func displayName(info: [String: Any], fallback: String) -> String {
        let candidates = [info["CFBundleDisplayName"] as? String, info["CFBundleName"] as? String, fallback]
        for case let candidate? in candidates {
            let cleaned = String(String.UnicodeScalarView(candidate.unicodeScalars.filter {
                $0.properties.generalCategory != .format
            })).trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty { return cleaned }
        }
        return fallback
    }

    private static let microsoftAutoUpdateBundleIdentifiers = MicrosoftAutoUpdateRegistration.bundleIdentifiers.union([
        "com.microsoft.companyportal", "com.microsoft.defender", "com.microsoft.quickassist",
        "com.microsoft.skypeforbusiness", "com.microsoft.teams"
    ])

    private static func githubRepository(from info: [String: Any], feedURL: URL?) -> String? {
        let keys = ["GitHubRepository", "GithubRepository", "GitHubURL", "GithubURL", "RepositoryURL"]
        for key in keys {
            if let value = info[key] as? String, let repository = parseGitHubRepository(value) {
                return repository
            }
        }
        return feedURL.flatMap { parseGitHubRepository($0.absoluteString) }
    }

    private static func parseGitHubRepository(_ value: String) -> String? {
        let patterns = [
            #"github\.com/([^/]+)/([^/#?]+)"#,
            #"raw\.githubusercontent\.com/([^/]+)/([^/]+)"#
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
                  let match = regex.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)),
                  match.numberOfRanges >= 3,
                  let ownerRange = Range(match.range(at: 1), in: value),
                  let repoRange = Range(match.range(at: 2), in: value)
            else { continue }
            let owner = value[ownerRange]
            let repo = value[repoRange].replacingOccurrences(of: ".git", with: "")
            return "\(owner)/\(repo)"
        }
        return nil
    }

    private static func electronUpdateMetadata(
        at appURL: URL
    ) -> (repository: String?, feedURL: URL?, isConfigured: Bool, channel: String?) {
        let resources = appURL.appendingPathComponent("Contents/Resources", isDirectory: true)
        for filename in ["app-update.yml", "app-update.yaml"] {
            let configURL = resources.appendingPathComponent(filename)
            guard let contents = try? String(contentsOf: configURL, encoding: .utf8) else { continue }
            guard ElectronUpdateFeed.topLevelValue(named: "provider", in: contents) == "github" else {
                return (nil, ElectronUpdateFeed.manifestURL(fromConfig: contents), true, nil)
            }
            guard ElectronUpdateFeed.topLevelValue(named: "private", in: contents, missing: "false") == "false",
                  ElectronUpdateFeed.topLevelValue(named: "host", in: contents, missing: "github.com") == "github.com",
                  let owner = ElectronUpdateFeed.topLevelValue(named: "owner", in: contents),
                  let repo = ElectronUpdateFeed.topLevelValue(named: "repo", in: contents)
            else { return (nil, nil, true, nil) }
            let channel = ElectronUpdateFeed.topLevelValue(named: "channel", in: contents, missing: "latest")
            return (GitHubClient.normalizedRepository("\(owner)/\(repo)"), nil, true, channel)
        }
        return (nil, nil, false, nil)
    }

}

import Foundation

extension VendorUpdateClient {
    /// Only read version metadata. Download URLs supplied in responses are
    /// never used as installation targets.
    func metadata(_ address: String) async throws -> Data {
        guard let url = URL(string: address) else { throw UpdateSourceError.malformedData("Invalid release address.") }
        return try await fetch(url, key: address)
    }

    private func electronVersion(_ url: URL) async throws -> String? {
        await onSource?(url)
        return try await ElectronUpdateFeed.latestVersion(from: url)
    }

    private func unavailable(_ product: VendorUpdateProduct) -> UpdateSourceError {
        .malformedData("\(product.publisherName) did not list a compatible Mac release.")
    }

    private func numbered(_ version: String?, for product: VendorUpdateProduct) throws -> VendorRelease {
        guard let version, version.wholeMatch(of: /[0-9]+(?:\.[0-9]+){1,4}/) != nil else { throw unavailable(product) }
        return VendorRelease(version: version, build: nil)
    }

    /// Bare Bones publishes old and current paid editions in one property list.
    /// Only compare entries for the selected edition that run on this Mac.
    private func bareBonesVersion(_ name: String, edition: Int) async throws -> String? {
        struct Feed: Decodable {
            struct Entry: Decodable {
                let SUFeedEntryShortVersionString: String
                let SUFeedEntryMinimumSystemVersion: String?
                let SUFeedEntryDownloadURL: String?
            }
            let SUFeedEntries: [Entry]
        }
        let data = try await metadata("https://versioncheck.barebones.com/\(name).xml")
        let feed = try PropertyListDecoder().decode(Feed.self, from: data)
        let versions = feed.SUFeedEntries.compactMap { entry -> String? in
            let version = entry.SUFeedEntryShortVersionString
            guard version.hasPrefix("\(edition)."), version.wholeMatch(of: /[0-9]+(?:\.[0-9]+){1,3}/) != nil,
                  AppCompatibility.current.permits(minimum: entry.SUFeedEntryMinimumSystemVersion),
                  entry.SUFeedEntryDownloadURL?.hasSuffix("/\(name)_\(version).dmg") == true else { return nil }
            return version
        }
        return versions.max { VersionComparator.isNewer($1, than: $0) }
    }

    private func parallelsRelease(edition: Int, intel: Bool) async throws -> VendorRelease {
        let error = unavailable(.parallels(edition: edition))
        guard VendorUpdateProduct.parallelsEditions.contains(edition), !intel || edition != 27 else { throw error }
        let data = try await metadata("https://update.parallels.com/desktop/v\(edition)/parallels/parallels_updates.xml")
        let document = try XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever])
        guard let product = document.rootElement()?.elements(forName: "Product").first,
              product.elements(forName: "ProductName").first?.stringValue == "Parallels Desktop",
              product.elements(forName: "UpdateEnabled").first?.stringValue == "1",
              let version = product.elements(forName: "Version").first,
              let update = version.elements(forName: "Update").first,
              let path = update.elements(forName: "FilePath").first?.stringValue,
              let match = path.wholeMatch(of: /https:\/\/download\.parallels\.com\/desktop\/v([0-9]+)\/([0-9]+\.[0-9]+\.[0-9]+)-([0-9]+)\/ParallelsDesktop-\2-\3\.dmg/),
              match.1 == String(edition), match.2.hasPrefix("\(edition).") else { throw error }
        return VendorRelease(version: String(match.2), build: String(match.3))
    }

    func desktopRelease(_ product: VendorUpdateProduct, intel: Bool) async throws -> VendorRelease? {
        struct Release: Decodable { let version: String }
        let decoder = JSONDecoder()
        let url: String
        switch product {
        case let .bbEdit(edition):
            return try numbered(await bareBonesVersion("BBEdit", edition: edition), for: product)
        case .yojimbo:
            return try numbered(await bareBonesVersion("Yojimbo", edition: 4), for: product)
        case let .parallels(edition):
            return try await parallelsRelease(edition: edition, intel: intel)
        case .rStudio:
            // Posit returns form-encoded fields, including the build as %2B<number>.
            let data = try await metadata("https://www.rstudio.org/links/check_for_update?version=0.0.0&os=mac")
            guard let query = String(data: data, encoding: .utf8),
                  let fields = URLComponents(string: "?" + query)?.queryItems,
                  let version = fields.first(where: { $0.name == "update-version" })?.value,
                  let match = version.wholeMatch(of: /v?([0-9]{4}\.[0-9]+\.[0-9]+)\+([0-9]+)/)
            else { throw unavailable(product) }
            return VendorRelease(version: String(match.1), build: String(match.2))
        case .insomnia:
            struct Update: Decodable { let name, url: String }
            // The service requires a nonzero reference version to return the stable Mac build.
            let data = try await metadata("https://updates.insomnia.rest/builds/check/mac?v=13.0.0&app=com.insomnia.app&channel=stable")
            let update = try decoder.decode(Update.self, from: data)
            guard update.url == "https://github.com/Kong/insomnia/releases/download/core@\(update.name)/Insomnia.Core-\(update.name).zip"
            else { throw unavailable(product) }
            return try numbered(update.name, for: product)
        case .copilotMoney:
            struct Update: Decodable {
                let version, channel, url, sha256: String
                let enabled: Bool
                let build_number: Int
            }
            let data = try await metadata("https://releases.copilot.money/last_release?channel=production")
            let update = try decoder.decode(Update.self, from: data)
            let name = "Copilot-\(update.version)-\(update.build_number)-\(update.sha256.prefix(8)).dmg"
            guard update.enabled, update.channel == "production",
                  update.url == "https://storage.googleapis.com/copilot-mac-releases/images/\(name)"
            else { throw unavailable(product) }
            return try numbered(update.version, for: product)
        case .multiViewer:
            struct Release: Decodable {
                struct Download: Decodable { let version, platform, type, name: String }
                let version: String
                let downloads: [Download]
            }
            let data = try await metadata("https://api.multiviewer.dev/api/v1/releases/latest")
            let release = try decoder.decode(Release.self, from: data)
            let arch = intel ? "x64" : "arm64"
            guard release.downloads.contains(where: {
                $0.type == "download" && $0.platform == "darwin_\(arch)" && $0.version == release.version
                    && $0.name == "MultiViewer-\(release.version)-\(arch).dmg"
            }) else { throw unavailable(product) }
            return try numbered(release.version, for: product)
        case .screenStudio:
            struct Response: Decodable {
                struct Result: Decodable {
                    struct Update: Decodable { let type, version, downloadUrl: String }
                    let data: Update
                }
                let result: Result
            }
            let arch = intel ? "x64" : "arm64"
            let input = #"{"architecture":"\#(arch)","currentVersion":"0.0.0","channel":"stable"}"#
            let data = try await metadata("https://screen.studio/api/trpc/updates.checkForUpdates?input=\(input)")
            let update = try decoder.decode(Response.self, from: data).result.data
            let filename = "Screen%20Studio-\(update.version)\(intel ? "" : "-arm64")-mac.zip"
            guard update.type == "update-available",
                  update.downloadUrl == "https://screenstudioassets.com/releases/\(update.version)/\(filename)",
                  let match = update.version.wholeMatch(of: /([0-9]+\.[0-9]+\.[0-9]+)-([0-9]+)/)
            else { throw unavailable(product) }
            return VendorRelease(version: String(match.1), build: String(match.2))
        case .stabilityMatrix:
            struct Manifest: Decodable {
                struct Entry: Decodable { let channel, version, url: String }
                struct Channels: Decodable { let stable: [String: Entry] }
                let updates: Channels
            }
            guard !intel else { throw unavailable(product) }
            let data = try await metadata("https://cdn.lykos.ai/update-v3.json")
            let stable = try decoder.decode(Manifest.self, from: data).updates.stable
            guard let mac = stable["macos-arm64"], mac.channel == "stable",
                  mac.url == "https://github.com/LykosAI/StabilityMatrix/releases/download/v\(mac.version)/StabilityMatrix-macos-arm64.dmg"
            else { throw unavailable(product) }
            return try numbered(mac.version, for: product)
        case .gitKraken:
            struct Package: Decodable { let name, url: String }
            // Omitting the Darwin major can return an older compatibility build.
            guard let darwin = ElectronUpdateFeed.kernelVersion?.split(separator: ".").first,
                  Int(darwin) != nil else { throw unavailable(product) }
            let platform = intel ? "darwin" : "darwin-arm64"
            let arch = intel ? "x64" : "arm64"
            let data = try await metadata("https://release.gitkraken.com/\(platform)/RELEASES?v=0.0.0&darwin=\(darwin)")
            let package = try decoder.decode(Package.self, from: data)
            guard package.url == "https://api.gitkraken.dev/releases/production/darwin/\(arch)/\(package.name)/GitKraken-v\(package.name).zip"
            else { throw unavailable(product) }
            return try numbered(package.name, for: product)
        case .zotero:
            // The downloads page lists each current platform, then a
            // separate set of releases for obsolete operating systems.
            let html = try await String(decoding: metadata("https://www.zotero.org/download/"), as: UTF8.self)
            let version = html.firstMatch(of: /"standaloneVersions"\s*:\s*\{[^{}]*"mac"\s*:\s*"([0-9.]+)"/)
            return try numbered(version.map { String($0.1) }, for: product)
        case let .gitHubDesktop(beta):
            // The archive directory has a commit suffix. GitHub's changelog
            // gives the same version string as the app, including -betaN.
            let changes = try await metadata("https://central.github.com/deployments/desktop/desktop/changelog.json" + (beta ? "?env=beta" : ""))
            let releases = try decoder.decode([Release].self, from: changes)
            let latest = releases.map(\.version).filter {
                guard let match = $0.wholeMatch(of: /[0-9]+\.[0-9]+\.[0-9]+(-beta[0-9]+)?/) else { return false }
                return (match.1 != nil) == beta
            }.max { VersionComparator.isNewer($1, than: $0) }
            guard let latest else { throw unavailable(product) }
            return VendorRelease(version: latest, build: nil)
        case .openCode:
            let data = try await metadata("https://opencode.ai/update/api/latest/desktop/opencode/latest-mac.yml")
            let manifest = String(decoding: data, as: UTF8.self)
            guard let version = ElectronUpdateFeed.version(fromManifest: manifest) else { return nil }
            let arch = intel ? "x64" : "arm64"
            guard manifest.contains("https://opencode.ai/files/bin/\(version)/opencode-desktop-mac-\(arch).zip")
            else { throw unavailable(product) }
            return try numbered(version, for: product)
        case .lmStudio:
            guard !intel else { return nil }
            struct Studio: Decodable { let os, arch, version: String }
            let data = try await metadata("https://versions-prod.lmstudio.ai/update/darwin/arm64/0.0.0")
            let release = try decoder.decode(Studio.self, from: data)
            guard release.os == "darwin", release.arch == "arm64" else { throw unavailable(product) }
            return try numbered(release.version, for: product)
        case .grokBuild:
            // The renamed app and Cursor share the same ID and production stream.
            struct Build: Decodable { let name, url: String }
            let arch = intel ? "x64" : "arm64"
            let data = try await metadata("https://api2.cursor.sh/updates/api/update/darwin-\(arch)/cursor/0.0.0/stable")
            let build = try decoder.decode(Build.self, from: data)
            guard build.url.hasPrefix("https://downloads.cursor.com/production/"),
                  build.url.hasSuffix("/darwin/\(arch)/Cursor-darwin-\(arch).zip") else { throw unavailable(product) }
            return try numbered(build.name, for: product)
        case .antigravity:
            let arch = intel ? "x64" : "arm64"
            let manifest = URL(string: "https://antigravity-hub-auto-updater-974169037036.us-central1.run.app/manifest/latest-\(arch)-mac.yml")!
            guard let version = try await electronVersion(manifest) else { return nil }
            return try numbered(version, for: product)
        case .antigravityIDE:
            // name and productVersion describe the underlying editor engine.
            // The stable Mac archive carries the version of the IDE itself.
            struct IDE: Decodable { let ideVersion, url: String }
            let platform = intel ? "darwin" : "darwin-arm64"
            let data = try await metadata("https://antigravity-ide-auto-updater-974169037036.us-central1.run.app/api/update/\(platform)/stable/latest")
            let release = try decoder.decode(IDE.self, from: data)
            guard release.ideVersion == "Antigravity IDE",
                  let match = release.url.firstMatch(of: /\/antigravity\/stable\/([0-9.]+)-[0-9]+\/darwin-(arm|x64)\/Antigravity(?: |%20)IDE\.zip$/),
                  match.2 == (intel ? "x64" : "arm") else { throw unavailable(product) }
            return try numbered(String(match.1), for: product)
        case .vsCode, .vsCodeInsiders, .codium, .codiumInsiders:
            let insiders = product == .vsCodeInsiders || product == .codiumInsiders
            let channel = insiders ? "insider" : "stable"
            let version: String
            if product == .codium || product == .codiumInsiders {
                // VSCodium's productVersion includes an extra component.
                // Its published Mac bundle follows the release name instead.
                struct Codium: Decodable { let name: String }
                let arch = intel ? "x64" : "arm64"
                let data = try await metadata("https://raw.githubusercontent.com/VSCodium/versions/refs/heads/master/\(channel)/darwin/\(arch)/latest.json")
                version = try decoder.decode(Codium.self, from: data).name
            } else if !AppCompatibility.current.permits(minimum: "15") {
                // Microsoft's latest endpoint also serves 1.151+ to Sonoma.
                // Only the 1.150 series is supported there. Insiders has no
                // corresponding supported stream on that OS.
                guard !insiders else { return nil }
                let data = try await metadata("https://update.code.visualstudio.com/api/releases/stable")
                let compatible = try decoder.decode([String].self, from: data)
                    .filter { $0.wholeMatch(of: /1\.150\.[0-9]+/) != nil }
                    .max { VersionComparator.isNewer($1, than: $0) }
                return try numbered(compatible, for: product)
            } else {
                struct Code: Decodable { let productVersion: String }
                let platform = intel ? "darwin" : "darwin-arm64"
                let data = try await metadata("https://update.code.visualstudio.com/api/update/\(platform)/\(channel)/latest")
                version = try decoder.decode(Code.self, from: data).productVersion
            }
            if !insiders { return try numbered(version, for: product) }
            guard version.wholeMatch(of: /[0-9]+\.[0-9]+\.[0-9]+-insider/) != nil else { throw unavailable(product) }
            return VendorRelease(version: version, build: nil)
        case .zed, .zedPreview:
            let arch = intel ? "x86_64" : "aarch64"
            let channel = product == .zed ? "stable" : "preview"
            url = "https://cloud.zed.dev/releases/\(channel)/latest/asset?asset=zed&os=macos&arch=\(arch)"
        case .postman:
            let platform = intel ? "osx64" : "osx_arm64"
            url = "https://dl.pstmn.io/api/version/latest?platform=\(platform)&channel=stable"
        case .figma:
            let platform = intel ? "mac" : "mac-arm"
            url = "https://desktop.figma.com/\(platform)/RELEASE.json"
        case .notion:
            let channel = intel ? "latest" : "arm64"
            let manifest = URL(string: "https://desktop-release.notion-static.com/\(channel)-mac.yml")!
            guard let version = try await electronVersion(manifest) else { return nil }
            return try numbered(version, for: product)
        case .signal, .signalBeta:
            let channel = product == .signalBeta ? "beta" : "latest"
            let manifest = URL(string: "https://updates.signal.org/desktop/\(channel)-mac.yml")!
            guard let version = try await electronVersion(manifest) else { return nil }
            if product == .signal { return try numbered(version, for: product) }
            guard version.wholeMatch(of: /[0-9]+\.[0-9]+\.[0-9]+-beta\.[0-9]+/) != nil else { throw unavailable(product) }
            return VendorRelease(version: version, build: nil)
        case .raycast:
            if !intel && AppCompatibility.current.permits(minimum: "26.0") {
                url = "https://x.raycast-releases.com/releases/latest?platform=macos&architecture=arm64"
            } else {
                let arch = intel ? "x86_64" : "arm"
                url = "https://releases.raycast.com/releases/latest?build=\(arch)"
            }
        case .kitty:
            let data = try await metadata("https://sw.kovidgoyal.net/kitty/current-version.txt")
            return try numbered(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines), for: product)
        case .kiro:
            struct Manifest: Decodable { let currentRelease: String }
            let arch = intel ? "x64" : "arm64"
            let data = try await metadata("https://prod.download.desktop.kiro.dev/stable/metadata-dmg-darwin-\(arch)-stable.json")
            return try numbered(decoder.decode(Manifest.self, from: data).currentRelease, for: product)
        case .vlc:
            let index = try await String(decoding: metadata("https://download.videolan.org/pub/vlc/last/macosx/"), as: UTF8.self)
            let arch = intel ? "intel64" : "arm64"
            let latest = index.matches(of: /href="vlc-([0-9]+(?:\.[0-9]+)+)-(arm64|intel64|universal)\.dmg"/)
                .filter { $0.2 == arch || $0.2 == "universal" }
                .map { String($0.1) }
                .max { VersionComparator.isNewer($1, than: $0) }
            return try numbered(latest, for: product)
        case .warp, .warpPreview:
            let data = try await metadata("https://releases.warp.dev/channel_versions.json")
            struct Warp: Decodable { let stable, preview: Release }
            let feeds = try decoder.decode(Warp.self, from: data)
            let value = product == .warp ? feeds.stable.version : feeds.preview.version
            guard let match = value.wholeMatch(of: /v(0\.[0-9]{4}(?:\.[0-9]{2}){4}\.(stable|preview)_[0-9]+)/),
                  match.2 == (product == .warp ? "stable" : "preview") else { throw unavailable(product) }
            return VendorRelease(version: String(match.1), build: nil)
        default: throw unavailable(product)
        }
        let release = try await decoder.decode(Release.self, from: metadata(url))
        return try numbered(release.version, for: product)
    }

    func zenRelease(twilight: Bool, intel: Bool, installedBuild: String?) async throws -> VendorRelease {
        let channel = twilight ? "twilight" : "release"
        let arch = intel ? "x86_64" : "aarch64"
        let url = "https://updates.zen-browser.app/updates/browser/Darwin_\(arch)-gcc3/\(channel)/update.xml"
        let xml = try await String(decoding: metadata(url), as: UTF8.self)
        guard let item = xml.firstMatch(of: /<update\s[^>]*>/),
              let match = item.output.firstMatch(of: /\bappVersion="([0-9]+(?:\.[0-9]+){1,3}([bt]))"/),
              match.2 == (twilight ? "t" : "b"),
              let build = item.output.firstMatch(of: /\bbuildID="([0-9]{14})"/),
              xml.contains("/\(twilight ? "twilight-1" : String(match.1))/macos.mar\"")
        else { throw unavailable(.zen(twilight: twilight)) }
        // The bundle version is a date in a different format. Only compare
        // daily rebuilds when we have Mozilla's actual application.ini BuildID.
        let canCompare = installedBuild?.wholeMatch(of: /[0-9]{14}/) != nil
        return VendorRelease(version: String(match.1), build: canCompare ? String(build.1) : nil)
    }

    func alfredRelease(installedVersion: String?) async throws -> VendorRelease {
        // Alfred 4, 5 and 6 use the same ID but have separate licensing and feeds.
        let major = installedVersion?.split(separator: ".").first.map(String.init) ?? "6"
        guard ["4", "5", "6"].contains(major) else { throw unavailable(.alfred) }
        struct Release: Decodable { let version: String; let build: Int }
        let data = try await metadata("https://www.alfredapp.com/app/update\(major)/general.xml")
        let release = try PropertyListDecoder().decode(Release.self, from: data)
        guard release.version.hasPrefix(major + "."), release.build > 0 else { throw unavailable(.alfred) }
        return VendorRelease(version: try numbered(release.version, for: .alfred).version, build: String(release.build))
    }

    func sublimeRelease(_ product: VendorUpdateProduct, installedBuild: String?) async throws -> VendorRelease {
        struct Manifest: Decodable {
            let latest_version: Int
            let minimum_platform_version_osx: String
            let update_path_osx: String
        }
        let isText = product == .sublimeText
        let site = isText ? "https://www.sublimetext.com" : "https://www.sublimemerge.com"
        var channel = "stable"
        // Development and stable builds share the bundle ID. Compare the build
        // to the publisher's release history before choosing an update stream.
        if let installedBuild {
            guard Int(installedBuild) != nil else { throw unavailable(product) }
            let heading = "<h3>Build \(installedBuild)</h3>"
            let stable = try await metadata("\(site)/download")
            if !String(decoding: stable, as: UTF8.self).contains(heading) {
                let dev = try await metadata("\(site)/dev")
                guard String(decoding: dev, as: UTF8.self).contains(heading) else { throw unavailable(product) }
                channel = "dev"
            }
        }
        let path = isText ? "updates/4" : "updates"
        let data = try await metadata("\(site)/\(path)/\(channel)_update_check")
        let release = try JSONDecoder().decode(Manifest.self, from: data)
        guard release.latest_version > 0, release.update_path_osx.hasSuffix("_\(release.latest_version).pak.xz"),
              AppCompatibility.current.permits(minimum: release.minimum_platform_version_osx) else { throw unavailable(product) }
        return VendorRelease(version: "Build \(release.latest_version)", build: String(release.latest_version),
                             channel: channel == "dev" ? .development : nil)
    }

    func operaRelease(_ product: VendorUpdateProduct) async throws -> VendorRelease {
        let (folder, name): (String, String) = switch product {
        case .opera: ("opera/desktop", "Opera")
        case .operaAir: ("opera_air", "Opera_Air")
        case .operaGX: ("opera_gx", "Opera_GX")
        case .operaDeveloper: ("opera-developer", "Opera_Developer")
        default: throw unavailable(product)
        }
        let base = "https://ftp.opera.com/pub/\(folder)/"
        let index = try await String(decoding: metadata(base), as: UTF8.self)
        // A folder can contain only Linux or Windows files. Require the Mac
        // installer for this exact edition before announcing the release.
        let versions = index.matches(of: /href="([0-9]+(?:\.[0-9]+){3})\/"/).map { String($0.1) }
        guard let latest = versions.max(by: { VersionComparator.isNewer($1, than: $0) }) else { throw unavailable(product) }
        let mac = try await String(decoding: metadata("\(base)\(latest)/mac/"), as: UTF8.self)
        guard mac.contains("href=\"\(name)_\(latest)_Setup.dmg\"") else { throw unavailable(product) }
        return VendorRelease(version: latest, build: nil)
    }

    func androidStudioRelease(intel: Bool, installedBuild: String?) async throws -> VendorRelease {
        struct Index: Decodable {
            struct Content: Decodable {
                struct Item: Decodable {
                    struct Download: Decodable { let link: String }
                    let build, version, channel: String
                    let download: [Download]?
                }
                let item: [Item]
            }
            let content: Content
        }
        let data = try await metadata("https://jb.gg/android-studio-releases-list.json")
        let items = try JSONDecoder().decode(Index.self, from: data).content.item
        let suffix = intel ? "-mac.dmg" : "-mac_arm.dmg"
        let releases = items.filter { item in
            (item.channel == "Release" || item.channel == "Patch")
                && item.build.wholeMatch(of: /AI-[0-9]+(?:\.[0-9]+)+/) != nil
                && item.download?.contains(where: { $0.link.hasSuffix(suffix) }) == true
        }
        guard let latest = releases.max(by: { VersionComparator.isNewer($1.version, than: $0.version) }) else {
            throw unavailable(.androidStudio)
        }
        let version = try numbered(latest.version, for: .androidStudio).version
        let build = installedBuild?.hasPrefix("AI-") == false ? Self.numericBuild(latest.build) : latest.build
        return VendorRelease(version: version, build: build)
    }

    /// Use only the publisher's Mac entries. In particular, a new source
    /// release doesn't mean an Intel or Apple silicon build is available.
    func downloadRelease(_ product: VendorUpdateProduct, intel: Bool, installedVersion: String?) async throws -> VendorRelease {
        guard let page = product.downloadPage else { throw unavailable(product) }
        switch product {
        case let .beyondCompare(edition):
            let html = try await String(decoding: metadata(page.absoluteString), as: UTF8.self)
            let mac = html.matches(of: /href="\/files\/BCompareOSX-([0-9]+\.[0-9]+\.[0-9]+)\.([0-9]+)\.zip"/)
            guard let current = mac.first(where: { $0.1.hasPrefix("\(edition).") }) else { throw unavailable(product) }
            return VendorRelease(version: String(current.1), build: String(current.2))
        case let .stremio(edition):
            let html = try await String(decoding: metadata(page.absoluteString), as: UTF8.self)
            if edition == 4 {
                let mac = html.firstMatch(of: /href="https:\/\/dl\.strem\.io\/mac\/v(4\.[0-9]+\.[0-9]+)\/Stremio\+\1\.dmg[?"]/)
                return try numbered(mac.map { String($0.1) }, for: product)
            }
            let mac = html.matches(of: /href="https:\/\/dl\.strem\.io\/stremio-shell-macos\/v(5\.[0-9]+\.[0-9]+)\/Stremio_(arm64|x64)\.dmg"/)
            let current = mac.first { $0.2 == (intel ? "x64" : "arm64") }
            return try numbered(current.map { String($0.1) }, for: product)
        case .anyDesk:
            let log = try await String(decoding: metadata("https://download.anydesk.com/changelog.txt"), as: UTF8.self)
            let mac = log.matches(of: /[0-9]{2}\.[0-9]{2}\.[0-9]{4} - ([0-9]+\.[0-9]+\.[0-9]+) \(macOS\)/)
            return try numbered(mac.first.map { String($0.1) }, for: product)
        case .virtualBox:
            let html = try await String(decoding: metadata(page.absoluteString), as: UTF8.self)
            let platform = intel ? "OSX" : "macOSArm64"
            let releases = html.matches(of: /href="https:\/\/download\.virtualbox\.org\/virtualbox\/([0-9.]+)\/VirtualBox-([0-9.]+)-[0-9]+-(OSX|macOSArm64)\.dmg"/)
            let release = releases.first { $0.1 == $0.2 && $0.3 == platform }
            return try numbered(release.map { String($0.1) }, for: product)
        case .pgAdmin:
            let html = try await String(decoding: metadata(page.absoluteString), as: UTF8.self)
            guard let link = html.firstMatch(of: /href="https:\/\/www\.postgresql\.org\/ftp\/pgadmin\/pgadmin4\/v([0-9]+\.[0-9]+)\/macos\/"/)
            else { throw unavailable(product) }
            let version = String(link.1)
            let folder = "https://www.postgresql.org/ftp/pgadmin/pgadmin4/v\(version)/macos/"
            let files = try await String(decoding: metadata(folder), as: UTF8.self)
            guard files.contains("/macos/pgadmin4-\(version)-\(intel ? "x64" : "arm64").dmg\"") else { throw unavailable(product) }
            return VendorRelease(version: version, build: nil)
        case let .compass(readonly):
            // The same manifest includes beta and isolated editions.
            struct Manifest: Decodable {
                struct Edition: Decodable {
                    struct Platform: Decodable { let arch, os, download_link: String }
                    let _id, version: String
                    let platform: [Platform]
                }
                let versions: [Edition]
            }
            let data = try await metadata("https://info-mongodb-com.s3.amazonaws.com/com-download-center/compass.json")
            let manifest = try JSONDecoder().decode(Manifest.self, from: data)
            let arch = intel ? "x64" : "arm64"
            let suffix = readonly ? "-readonly" : ""
            let label = readonly ? "Readonly Edition Stable" : "Stable"
            for edition in manifest.versions {
                let version = String(edition._id.prefix(while: { $0 != "-" }))
                let file = "https://downloads.mongodb.com/compass/mongodb-compass\(suffix)-\(version)-darwin-\(arch).dmg"
                guard edition._id == version + suffix, edition.version == "\(version) (\(label))",
                      edition.platform.contains(where: { $0.os == "darwin" && $0.arch == arch && $0.download_link == file })
                else { continue }
                return try numbered(version, for: product)
            }
            throw unavailable(product)
        case .obsidian:
            // The in-app .asar can be newer than the installer in Info.plist.
            // Compare only the native installer published on the download page.
            let html = try await String(decoding: metadata(page.absoluteString), as: UTF8.self)
            let image = html.firstMatch(of: /\/obsidianmd\/obsidian-releases\/releases\/download\/v([0-9.]+)\/Obsidian-([0-9.]+)\.dmg"/)
            guard let image, image.1 == image.2 else { throw unavailable(product) }
            return try numbered(String(image.1), for: product)
        case .dbeaver:
            let data = try await metadata("https://dbeaver.io/product/dbeaver-ce-version.xml")
            let xml = String(decoding: data, as: UTF8.self)
            guard let entry = xml.firstMatch(of: /<version>\s*<name>DBeaver CE<\/name>\s*<number>([0-9.]+)<\/number>/)
            else { throw unavailable(product) }
            return try numbered(String(entry.1), for: product)
        case .gimp:
            struct Feed: Decodable {
                struct Item: Decodable {
                    struct Image: Decodable {
                        let filename: String
                        let minimum: String?
                        enum CodingKeys: String, CodingKey { case filename, minimum = "min-support" }
                    }
                    let version: String
                    let macos: [Image]?
                }
                let STABLE: [Item]
            }
            let arch = intel ? "x86_64" : "arm64"
            let data = try await metadata("https://www.gimp.org/gimp_versions.json")
            let releases = try JSONDecoder().decode(Feed.self, from: data).STABLE
            let compatible = releases.filter { item in
                item.macos?.contains { image in
                    guard image.filename.hasPrefix("gimp-\(item.version)-\(arch)"),
                          image.filename.hasSuffix(".dmg") else { return false }
                    guard let minimum = image.minimum else { return true }
                    guard let version = minimum.firstMatch(of: /macOS ([0-9]+(?:\.[0-9]+)*)/) else { return false }
                    return AppCompatibility.current.permits(minimum: String(version.1))
                } == true
            }
            return try numbered(compatible.map(\.version).max(by: { VersionComparator.isNewer($1, than: $0) }), for: product)
        case .blender:
            return try await blenderRelease(intel: intel, installedVersion: installedVersion)
        case .libreOffice:
            let html = try await String(decoding: metadata(page.absoluteString), as: UTF8.self)
            let arch = intel ? "x86-64" : "aarch64"
            let packages = html.matches(of: /\/stable\/([0-9.]+)\/mac\/[a-z0-9_]+\/LibreOffice_([0-9.]+)_MacOS_(aarch64|x86-64)\.dmg"/)
            let match = packages.first { $0.1 == $0.2 && $0.3 == arch }
            return try numbered(match.map { String($0.1) }, for: product)
        case .godot:
            let html = try await String(decoding: metadata(page.absoluteString), as: UTF8.self)
            let packages = html.matches(of: /\?version=([0-9.]+)&flavor=stable&slug=macos\.(arm64|x86_64)\.zip/)
            let match = packages.first { $0.2 == (intel ? "x86_64" : "arm64") }
            return try numbered(match.map { String($0.1) }, for: product)
        case .calibre:
            let html = try await String(decoding: metadata(page.absoluteString), as: UTF8.self)
            guard let minimum = html.firstMatch(of: /calibre works on macOS ([0-9.]+)/),
                  AppCompatibility.current.permits(minimum: String(minimum.1)),
                  let release = html.firstMatch(of: /href="\/dist\/osx"[^<]*<\/a><br\/>Version: ([0-9.]+)/)
            else { throw unavailable(product) }
            return try numbered(String(release.1), for: product)
        default: throw unavailable(product)
        }
    }

    private func blenderRelease(intel: Bool, installedVersion: String?) async throws -> VendorRelease {
        let base = "https://download.blender.org/release/"
        let series: String
        let installedSeries = installedVersion?.split(separator: ".").prefix(2).joined(separator: ".")
        // The Intel line ends at 4.5. Keep supported LTS installations on
        // their own series even when a newer feature release is published.
        if intel {
            series = "4.5"
        } else if let installedSeries, ["4.5", "5.2"].contains(installedSeries) {
            series = installedSeries
        } else {
            let index = try await String(decoding: metadata(base), as: UTF8.self)
            let folders = index.matches(of: /href="Blender([0-9]+\.[0-9]+)\/"/).map { String($0.1) }
            guard let latest = folders.max(by: { VersionComparator.isNewer($1, than: $0) }) else { throw unavailable(.blender) }
            series = latest
        }
        let html = try await String(decoding: metadata("\(base)Blender\(series)/"), as: UTF8.self)
        let images = html.matches(of: /href="blender-([0-9]+\.[0-9]+\.[0-9]+)-macos-(arm64|x64)\.dmg"/)
        let versions = images.filter { $0.2 == (intel ? "x64" : "arm64") && $0.1.hasPrefix(series + ".") }
        return try numbered(versions.map { String($0.1) }.max(by: { VersionComparator.isNewer($1, than: $0) }), for: .blender)
    }
}

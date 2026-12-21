import Foundation

/// Standalone apps with a known release repository and Mac archive. Some
/// repositories publish other products, architectures and debug symbol ZIPs.
/// Only the release page is offered, never an asset URL from the response.
enum GitHubMacProduct: Hashable, Sendable {
    case history(GitHubReleaseHistory)
    case latest(GitHubReleaseLink)

    static let supported = GitHubReleaseHistory.supported.map(Self.history)
        + GitHubReleaseLink.all.filter { $0.supports(intel: !AppArchitectureInspector.isAppleSilicon) }.map(Self.latest)
    private static let byID = Dictionary(grouping: supported.filter { !$0.isCatalogOnly }, by: { $0.source.bundleID })
    static let knownIDs = Set(GitHubReleaseHistory.allCases.map { $0.source.bundleID } + GitHubReleaseLink.all.map(\.bundleID))

    var name: String {
        switch self {
        case let .history(product): product.rawValue
        case let .latest(product): product.name
        }
    }

    var isCatalogOnly: Bool {
        switch self {
        case let .history(product): product.isPreview
        case let .latest(product): product.isCatalogOnly
        }
    }

    var source: (bundleID: String, repository: String, tagPrefix: String) {
        switch self {
        case let .history(product): product.source
        case let .latest(product): (product.bundleID, product.repository, product.tagPrefix)
        }
    }

    static func match(bundleID: String?, url: URL, intel: Bool) -> Self? {
        guard let identifier = bundleID?.lowercased() else { return nil }
        return byID[identifier]?.first { product in
            if case let .latest(link) = product, !link.supports(intel: intel) { return false }
            if product == .history(.virtualBuddy), intel { return false }
            // Homebrew renames the Desktop build to avoid colliding with the native Swift app.
            if product == .history(.telegramDesktop), url.lastPathComponent == "Telegram.app" { return true }
            return url.lastPathComponent == product.name + ".app"
        }
    }

    var electronChannel: String? {
        if case .history(.t3CodeNightly) = self { return "nightly" }
        if case let .latest(product) = self, product == .t3Code { return "latest" }
        return nil
    }

    func acceptsVersion(_ version: String) -> Bool {
        if case .history(.t3CodeNightly) = self {
            return version.wholeMatch(of: /[0-9]+\.[0-9]+\.[0-9]+-nightly\.[0-9]{8}\.[0-9]+/) != nil
        }
        if case .history(.quickLookVideo) = self {
            return version.hasPrefix(AppCompatibility.current.permits(minimum: "15") ? "3." : "2.")
                && version.wholeMatch(of: /[23]\.[0-9]+/) != nil
        }
        return version.wholeMatch(of: /[0-9]+(?:\.[0-9]+){1,4}/) != nil
    }

    func latestRelease(intel: Bool) async throws -> (version: String, page: URL) {
        switch self {
        case let .history(product): try await product.latestRelease(intel: intel)
        case let .latest(product): try await product.latestRelease(intel: intel)
        }
    }
}

/// Repositories where the latest release alone is insufficient. Keep release
/// history for shared repositories, varying filenames and non-default tracks.
enum GitHubReleaseHistory: String, CaseIterable, Sendable {
    case activityWatch = "ActivityWatch", arduino = "Arduino IDE", freeCAD = "FreeCAD"
    case anki = "Anki", audacity = "Audacity 4", bambu = "BambuStudio"
    case alcom = "ALCOM", beutl = "Beutl", bluej = "BlueJ", blueWallet = "BlueWallet"
    case cline = "Cline", cubicSDR = "CubicSDR", diri = "diri"
    case calibritePreview = "calibrite PROFILER (Preview)", cuaDriverPreview = "CuaDriver (Preview)"
    case devToysPreview = "DevToys (Preview)", storyboarderPreview = "Storyboarder (Preview)"
    case firezone = "Firezone", focusAny = "FocusAny", gaphor = "Gaphor", greenfoot = "Greenfoot", incy = "INCY"
    case splayer = "SPlayer"
    case copilot = "GitHub Copilot", helium = "Helium"
    case imager = "Raspberry Pi Imager"
    case altTab = "AltTab", bitwarden = "Bitwarden", bruno = "Bruno", drawio = "draw.io"
    case ccSwitch = "CC Switch", enteAuth = "Ente Auth", etcher = "Etcher", homebrew = "Homebrew"
    case t3CodeNightly = "T3 Code (Nightly)"
    case donutNightly = "Donut Browser Nightly", kittyNightly = "kitty Nightly"
    case hammerspoon = "Hammerspoon", handy = "Handy", hiddenBar = "Hidden Bar"
    case idea = "IntelliJ IDEA OSS", joplin = "Joplin", keepass = "KeePassXC"
    case localSend = "LocalSend", lulu = "LuLu", maccy = "Maccy", mindRoom = "MindRoom"
    case monitorControl = "MonitorControl"
    case openMTP = "OpenMTP", podman = "Podman Desktop", pycharm = "PyCharm OSS"
    case quickLookVideo = "QuickLook Video"
    case rectangle = "Rectangle", rsCode = "RSCode", rustDesk = "RustDesk", swiftBar = "SwiftBar"
    case telegramDesktop = "Telegram Desktop", transmission = "Transmission", virtualBuddy = "VirtualBuddy"
    static let supported = allCases.filter {
        switch $0 {
        case .cuaDriverPreview: AppCompatibility.current.permits(minimum: "13")
        case .devToysPreview: AppCompatibility.current.permits(minimum: "12")
        case .donutNightly: AppCompatibility.current.permits(minimum: "10.13", hardware: "arm64")
        case .kittyNightly: AppCompatibility.current.permits(minimum: "14")
        case .homebrew: AppCompatibility.current.permits(minimum: "26")
        case .virtualBuddy: AppCompatibility.current.permits(minimum: "14", hardware: "arm64")
        default: true
        }
    }

    // A plain numeric version in these builds does not establish that the
    // user opted into previews. Only show them in the public catalog.
    var isPreview: Bool {
        switch self {
        case .calibritePreview, .cuaDriverPreview, .devToysPreview, .storyboarderPreview,
             .donutNightly, .kittyNightly: true
        default: false
        }
    }

    var source: (bundleID: String, repository: String, tagPrefix: String) {
        switch self {
        case .activityWatch: ("net.activitywatch.activitywatch", "ActivityWatch/activitywatch", "v")
        case .alcom: ("com.anataw12.vrc-get", "vrc-get/vrc-get", "gui-v")
        case .altTab: ("com.lwouis.alt-tab-macos", "lwouis/alt-tab-macos", "v")
        case .anki: ("net.ankiweb.anki", "ankitects/anki", "")
        case .arduino: ("cc.arduino.ide2", "arduino/arduino-ide", "")
        case .audacity: ("org.audacityteam.audacity4", "audacity/audacity", "Audacity-")
        case .bambu: ("com.bambulab.bambu-studio", "bambulab/BambuStudio", "v")
        case .beutl: ("net.beditor.beutl", "b-editor/beutl", "v")
        case .bitwarden: ("com.bitwarden.desktop", "bitwarden/clients", "desktop-v")
        case .bluej: ("org.bluej.bluej", "k-pet-group/BlueJ-Greenfoot", "BLUEJ-RELEASE-")
        case .blueWallet: ("io.bluewallet.bluewallet", "BlueWallet/BlueWallet", "v")
        case .bruno: ("com.usebruno.app", "usebruno/bruno", "v")
        case .calibritePreview: ("com.calibrite.profiler", "LUMESCA/calibrite-profiler-releases", "v")
        case .ccSwitch: ("com.ccswitch.desktop", "farion1231/cc-switch", "v")
        case .cline: ("bot.cline.app", "cline/cline", "desktop-v")
        case .copilot: ("com.github.githubapp", "github/app", "v")
        case .cuaDriverPreview: ("com.trycua.driver", "trycua/cua", "cua-driver-rs-v")
        case .cubicSDR: ("com.cubicproductions.cubicsdr", "cjcliffe/CubicSDR", "")
        case .devToysPreview: ("com.devtoys", "DevToys-app/DevToys", "v")
        case .diri: ("com.dirijor.diri", "cristicretu/diri", "v")
        case .donutNightly: ("com.donutbrowser", "donutbrowser/donutbrowser", "nightly")
        case .drawio: ("com.jgraph.drawio.desktop", "jgraph/drawio-desktop", "v")
        case .enteAuth: ("io.ente.auth.mac", "ente/ente", "auth-v")
        case .etcher: ("io.balena.etcher", "balena-io/etcher", "v")
        case .firezone: ("dev.firezone.firezone", "firezone/firezone", "apple-client-")
        case .focusAny: ("com.focusany.app", "modstart-lib/focusany", "v")
        case .freeCAD: ("org.freecad.freecad", "FreeCAD/FreeCAD", "")
        case .gaphor: ("org.gaphor.gaphor", "gaphor/gaphor", "")
        case .greenfoot: ("org.greenfoot.greenfoot", "k-pet-group/BlueJ-Greenfoot", "GREENFOOT-RELEASE-")
        case .hammerspoon: ("org.hammerspoon.hammerspoon", "Hammerspoon/hammerspoon", "")
        case .handy: ("com.pais.handy", "cjpais/Handy", "v")
        case .helium: ("net.imput.helium", "imputnet/helium-macos", "")
        case .hiddenBar: ("com.dwarvesv.minimalbar", "consolelabs/hidden", "v")
        case .homebrew: ("sh.brew.app", "Homebrew/BrewUI", "v")
        case .idea: ("com.jetbrains.intellij.ce", "JetBrains/intellij-community", "idea/")
        case .imager: ("com.raspberrypi.rpi-imager", "raspberrypi/rpi-imager", "v")
        case .incy: ("llc.itdev.incy", "INCY-DEV/incy-platforms", "desktop-v")
        case .joplin: ("net.cozic.joplin-desktop", "laurent22/joplin", "v")
        case .keepass: ("org.keepassxc.keepassxc", "keepassxreboot/keepassxc", "")
        case .kittyNightly: ("net.kovidgoyal.kitty", "kovidgoyal/kitty", "nightly")
        case .localSend: ("org.localsend.localsendapp", "localsend/localsend", "v")
        case .lulu: ("com.objective-see.lulu.app", "objective-see/LuLu", "v")
        case .maccy: ("org.p0deje.maccy", "p0deje/Maccy", "")
        case .mindRoom: ("chat.mindroom.menubar", "mindroom-ai/mindroom", "v")
        case .monitorControl: ("app.monitorcontrol.monitorcontrol", "MonitorControl/MonitorControl", "v")
        case .openMTP: ("io.ganeshrvel.openmtp", "ganeshrvel/openmtp", "v")
        case .podman: ("io.podmandesktop.podmandesktop", "podman-desktop/podman-desktop", "v")
        case .pycharm: ("com.jetbrains.pycharm.ce", "JetBrains/intellij-community", "pycharm/")
        case .quickLookVideo:
            // The 3.x app changed its bundle ID and requires Sequoia.
            (AppCompatibility.current.permits(minimum: "15") ? "uk.org.marginal.qlvideo" : "com.apple.uk.org.marginal.qlvideo",
             "Marginal/QuickLookVideo", "rel-")
        case .rectangle: ("com.knollsoft.rectangle", "rxhanson/Rectangle", "v")
        case .rsCode: ("com.rokartur.rscode", "rokartur/rscode", "v")
        case .rustDesk: ("com.carriez.rustdesk", "rustdesk/rustdesk", "")
        case .splayer: ("org.splayer.splayerx", "chiflix/splayerx", "")
        case .storyboarderPreview: ("com.wonderunit.storyboarder", "wonderunit/storyboarder", "v")
        case .swiftBar: ("com.ameba.swiftbar", "swiftbar/SwiftBar", "v")
        case .t3CodeNightly: ("com.t3tools.t3code", "pingdotgg/t3code", "v")
        case .telegramDesktop: ("com.tdesktop.telegram", "telegramdesktop/tdesktop", "v")
        case .transmission: ("org.m0k.transmission", "transmission/transmission", "")
        case .virtualBuddy: ("codes.rambo.virtualbuddy", "insidegui/VirtualBuddy", "")
        }
    }

    private func exactArchive(version: String, intel: Bool) -> String? {
        let arch = intel ? "x64" : "arm64"
        let expected: String
        switch self {
        case .activityWatch: expected = "activitywatch-v\(version)-macos-\(intel ? "x86_64" : "arm64").dmg"
        case .alcom: expected = "ALCOM-\(version)-universal.dmg"
        case .altTab: expected = "AltTab-\(version).zip"
        case .anki: expected = "anki-\(version)-mac-\(intel ? "intel" : "apple").dmg"
        case .arduino: expected = "arduino-ide_\(version)_macOS_\(intel ? "64bit" : "arm64").dmg"
        case .audacity:
            guard version.hasPrefix("4.") else { return nil }
            expected = "audacity-macOS-\(version)-universal.dmg"
        case .beutl: expected = "Beutl.osx_\(arch).app.zip"
        case .bitwarden: expected = "bit-Bitwarden-\(version)-universal.dmg"
        case .bluej: expected = "BlueJ-mac-\(intel ? "x64" : "aarch64")-\(version).dmg"
        case .blueWallet: expected = "BlueWallet.\(version).dmg"
        case .bruno: expected = "bruno_\(version)_\(arch)_mac.dmg"
        case .calibritePreview: expected = "calibrite-PROFILER-\(version).dmg"
        case .ccSwitch: expected = "CC-Switch-v\(version)-macOS.dmg"
        case .cline: expected = "Cline_\(version)_universal.dmg"
        case .copilot: expected = "GitHub-Copilot-darwin-\(arch).dmg"
        case .cuaDriverPreview: expected = "cua-driver-rs-\(version)-darwin-universal.tar.gz"
        case .cubicSDR: expected = "CubicSDR-\(version)-Darwin.dmg"
        case .devToysPreview: expected = "devtoys_osx_\(arch).zip"
        case .diri: expected = "diri-\(version)-universal.dmg"
        case .donutNightly: return intel ? nil : "Donut_nightly_aarch64.dmg"
        case .kittyNightly: return "kitty-nightly.dmg"
        case .drawio: expected = "draw.io-universal-\(version).dmg"
        case .enteAuth: expected = "ente-auth-v\(version).dmg"
        case .etcher: expected = "Etcher-\(version)-\(arch).dmg"
        case .firezone: expected = "firezone-macos-client-\(version).dmg"
        case .focusAny: expected = "FocusAny-\(version)-mac-\(arch).dmg"
        case .freeCAD:
            let appleBuild = AppCompatibility.current.permits(minimum: "15") ? "macOS15-arm64" : "macOS11-arm64"
            expected = "FreeCAD_\(version)-\(intel ? "macOS10-x86_64" : appleBuild).dmg"
        case .gaphor: expected = "Gaphor-\(version)-\(intel ? "intel" : "arm").dmg"
        case .greenfoot: expected = "Greenfoot-mac-\(intel ? "x64" : "aarch64")-\(version).dmg"
        case .hammerspoon: expected = "Hammerspoon-\(version).zip"
        case .handy: expected = "Handy_\(version)_\(intel ? "x64" : "aarch64").dmg"
        case .helium: expected = "helium_\(version)_\(intel ? "x86_64" : "arm64")-macos.dmg"
        case .hiddenBar: expected = "Hidden-Bar-v\(version)-macos.zip"
        case .homebrew: expected = "Homebrew-\(version).zip"
        case .imager: expected = "imager_\(version).dmg"
        case .incy: expected = "incy-macos-\(intel ? "intel" : "arm64").dmg"
        case .idea, .pycharm:
            let prefix = self == .idea ? "idea" : "pycharm"
            expected = "\(prefix)-\(version)\(intel ? "" : "-aarch64").dmg"
        case .joplin: expected = "Joplin-\(version)\(intel ? "" : "-arm64").dmg"
        case .localSend: expected = "LocalSend-\(version).dmg"
        case .lulu: expected = "LuLu_\(version).dmg"
        case .maccy: expected = "Maccy.app.zip"
        case .mindRoom: expected = "MindRoom.dmg"
        case .monitorControl: expected = "MonitorControl.\(version).dmg"
        case .openMTP: expected = "openmtp-\(version)-mac-\(arch).dmg"
        case .podman: expected = "podman-desktop-\(version)-universal.dmg"
        case .quickLookVideo: expected = "QLVideo_\(version.replacingOccurrences(of: ".", with: "")).dmg"
        case .rectangle: expected = "Rectangle\(version).dmg"
        case .rsCode: expected = "RSCode-\(version)-darwin-\(arch).dmg"
        case .rustDesk: expected = "rustdesk-\(version)-\(intel ? "x86_64" : "aarch64").dmg"
        case .splayer: expected = "SPlayer-\(version).dmg"
        case .storyboarderPreview: expected = "Storyboarder-\(version)\(intel ? "" : "-arm64").dmg"
        case .t3CodeNightly: expected = "T3-Code-\(version)-\(arch).dmg"
        case .telegramDesktop: expected = "td-setup-mac-\(version).dmg"
        case .transmission: expected = "Transmission-\(version).dmg"
        case .bambu, .keepass, .swiftBar, .virtualBuddy: return nil
        }
        return expected
    }

    private func matches(_ name: String, version: String, intel: Bool) -> Bool {
        switch self {
        case .bambu:
            guard let match = name.wholeMatch(of: /Bambu_Studio_(?:mac-)?v([0-9.]+)-[0-9]{14}\.dmg/) else { return false }
            return match.1 == version
        case .keepass:
            let arch = intel ? "x86_64" : "arm64"
            guard let match = name.wholeMatch(of: /KeePassXC-([0-9.]+)(?:-[0-9]+)?-(arm64|x86_64)\.dmg/) else { return false }
            return match.1 == version && match.2 == arch
        case .swiftBar:
            guard let match = name.wholeMatch(of: /SwiftBar\.v([0-9.]+)\.b[0-9]+\.zip/) else { return false }
            return match.1 == version
        case .virtualBuddy:
            guard !intel, let match = name.wholeMatch(of: /VirtualBuddy_v([0-9.]+)-[0-9]+\.dmg/) else { return false }
            return match.1 == version
        default:
            return exactArchive(version: version, intel: intel)?.caseInsensitiveCompare(name) == .orderedSame
        }
    }

    /// Single-product repositories with a predictable stable tag and archive.
    /// History remains authoritative for mixed repositories and preview tracks.
    private func stableLink(intel: Bool) -> GitHubReleaseLink? {
        switch self {
        case .activityWatch, .altTab, .anki, .arduino, .bruno, .ccSwitch, .copilot, .drawio,
             .etcher, .freeCAD, .gaphor, .hammerspoon, .handy, .helium, .hiddenBar, .homebrew,
             .imager, .joplin, .localSend, .lulu, .maccy, .monitorControl, .openMTP, .podman,
             .rectangle, .rsCode, .rustDesk, .telegramDesktop, .transmission:
            guard let archive = exactArchive(version: "{version}", intel: intel) else { return nil }
            return GitHubReleaseLink(rawValue, source.bundleID, source.repository, archive, prefix: source.tagPrefix)
        default:
            return nil
        }
    }

    /// The tag and filename are reused. Only show a build identified by the
    /// publisher's release notes alongside a completed Mac upload.
    private func nightlyBuild(intel: Bool) async throws -> (version: String, page: URL) {
        struct Nightly: Decodable {
            struct Asset: Decodable {
                let name, state: String
                let size: Int
            }
            let tag_name, body: String
            let prerelease, draft: Bool
            let assets: [Asset]
        }
        let repo = source.repository
        let error = UpdateSourceError.malformedData("No identifiable Mac build for \(rawValue).")
        guard let file = exactArchive(version: "nightly", intel: intel),
              let endpoint = URL(string: "https://api.github.com/repos/\(repo)/releases/tags/nightly"),
              let page = URL(string: "https://github.com/\(repo)/releases/tag/nightly") else { throw error }
        let data = try await PublisherResponseCache.shared.data(for: "github-nightly-\(repo)-\(file)", maximumAge: 60 * 60) {
            var request = URLRequest(url: endpoint, timeoutInterval: 15)
            request.setValue("Upkeep/1.0", forHTTPHeaderField: "User-Agent")
            let bytes = try await PublisherHTTPClient.data(for: request, requiring: 200, maximumBytes: 2 * 1_024 * 1_024)
            let release = try JSONDecoder().decode(Nightly.self, from: bytes)
            guard release.tag_name == "nightly", release.prerelease, !release.draft,
                  release.assets.contains(where: { $0.name == file && $0.state == "uploaded" && $0.size > 0 })
            else { throw error }
            if self == .donutNightly {
                guard let commit = release.body.split(whereSeparator: \.isNewline)
                    .compactMap({ $0.wholeMatch(of: /Commit: ([a-f0-9]{40})/)?.1 }).first else { throw error }
                return Data("Commit \(commit.prefix(7))".utf8)
            }
            guard let item = release.body.prefixMatch(of: /Nightly release, generated on: ([0-9]{4}-[0-9]{2}-[0-9]{2}) [0-9]{2}:[0-9]{2}:[0-9]{2} UTC from commit: ([a-f0-9]{40})\./),
                  (try? Date(String(item.1), strategy: .iso8601.year().month().day())) != nil else { throw error }
            return Data("\(item.1) (\(item.2.prefix(7)))".utf8)
        }
        return (String(decoding: data, as: UTF8.self), page)
    }

    func latestRelease(intel: Bool) async throws -> (version: String, page: URL) {
        if self == .donutNightly || self == .kittyNightly { return try await nightlyBuild(intel: intel) }
        if let link = stableLink(intel: intel) {
            do {
                return try await link.latestRelease(intel: intel, checkEarlierTags: false)
            } catch UpdateSourceError.httpStatus(404) {
                // A current release might not ship a Mac archive for this CPU.
            } catch UpdateSourceError.malformedData {
                // A different tag or filename still needs the full history check.
            }
        }
        try Task.checkCancellation()
        struct Release: Codable, Sendable {
            struct Asset: Codable { let name: String }
            let tag_name: String
            let name: String?
            let prerelease, draft: Bool
            let assets: [Asset]
        }
        let repo = source.repository
        let count = switch self {
        case .enteAuth: 100 // Auth shares a release stream with Photos, Locker and other apps.
        case .beutl: 50 // The latest stable Mac release precedes a long run of previews.
        case .gaphor: 30 // Intel disk images stop before the current Apple silicon releases.
        case .mindRoom: 30 // Backend releases can precede the next menu bar disk image.
        case .quickLookVideo: 30 // Include the last release for Sonoma.
        case .alcom, .bitwarden, .cline, .cuaDriverPreview, .cubicSDR, .firezone, .idea, .pycharm: 30
        default: 10
        }
        let url = URL(string: "https://api.github.com/repos/\(repo)/releases?per_page=\(count)")!
        let key = "mac-assets-\(repo)-\(count)"
        // Two full catalog checks can otherwise exceed the anonymous hourly limit.
        let releases: [Release] = try await GitHubClient.cachedReleases(at: url, key: key, maximumAge: 60 * 60)
        let prefix = source.tagPrefix
        var newest: (version: String, tag: String)?
        for release in releases where !release.draft && release.prerelease == (isPreview || self == .t3CodeNightly)
            && release.tag_name.hasPrefix(prefix) {
            let version: String
            if self == .quickLookVideo {
                // "rel-314" alone does not specify where the dot belongs.
                guard let title = release.name?.wholeMatch(of: /Release ([23]\.[0-9]+)/),
                      release.tag_name == prefix + title.1.replacingOccurrences(of: ".", with: "") else { continue }
                version = String(title.1)
            } else {
                version = String(release.tag_name.dropFirst(prefix.count))
            }
            guard GitHubMacProduct.history(self).acceptsVersion(version),
                  release.assets.contains(where: { matches($0.name, version: version, intel: intel) }) else { continue }
            if let newest, !VersionComparator.isNewer(version, than: newest.version) { continue }
            newest = (version, release.tag_name)
        }
        guard let newest, let page = URL(string: "https://github.com/\(repo)/releases/tag/\(newest.tag)") else {
            throw UpdateSourceError.malformedData("No \(rawValue) release on this channel included an archive for this Mac.")
        }
        return (newest.version, page)
    }
}

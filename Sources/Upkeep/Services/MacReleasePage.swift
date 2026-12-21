import Foundation

/// Publisher listings for standalone Mac apps. Only compare a known app
/// filename and ID when the installation has no configured update service.
enum MacReleasePage: String, CaseIterable, Sendable {
    case onyx = "OnyX", maintenance = "Maintenance", deeper = "Deeper", calHash = "CalHash"
    case foobar = "foobar2000", mounty = "Mounty", shottr = "Shottr"
    case herdr = "Herdr", baidu = "BaiduNetdisk", mkv = "MKVToolNix", qt = "Qt Creator"
    case emacs = "Emacs for Mac OS X", hyperFrames = "HyperFrames"
    case retroArchMetal = "RetroArch Metal", retroArchNightly = "RetroArch Metal Nightly"
    case kdiff3 = "KDiff3", littleSnitch = "Little Snitch"
    case dolphin = "Dolphin", dolphinDev = "Dolphin Dev"
    case factory = "Factory", neo4j = "Neo4j Desktop 2"

    var bundleID: String? {
        switch self {
        case .onyx, .maintenance, .deeper, .calHash: "com.titanium." + rawValue.lowercased()
        case .foobar: "com.foobar2000.mac"
        case .mounty: "com.cu4uc.mounty"
        case .shottr: "cc.ffitch.shottr"
        case .herdr: "dev.herdr.app"
        case .baidu: "com.baidu.baidunetdisk-mac"
        case .mkv: "download.mkvtoolnix.mkvtoolnix"
        case .qt: "org.qt-project.qtcreator"
        case .emacs: "org.gnu.emacs"
        case .hyperFrames: "dev.hyperframes.desktop"
        case .retroArchMetal: "com.libretro.retroarch"
        case .retroArchNightly: nil  // The dated disk image does not establish the installed ID.
        case .kdiff3: "org.kde.kdiff3"
        case .littleSnitch: "at.obdev.littlesnitch"
        case .dolphin, .dolphinDev: "org.dolphin-emu.dolphin"
        case .factory, .neo4j: nil  // Multiple historical identifiers in the cask.
        }
    }

    var website: String {
        switch self {
        case .onyx, .maintenance, .deeper, .calHash:
            "https://www.titanium-software.fr/en/\(rawValue.lowercased()).html"
        case .foobar: "https://www.foobar2000.org/mac"
        case .mounty: "https://mounty.app/"
        case .shottr: "https://shottr.cc/"
        case .herdr: "https://herdr.dev/"
        case .baidu: "https://pan.baidu.com/"
        case .mkv: "https://mkvtoolnix.download/macos/releases/"
        case .qt: "https://download.qt.io/official_releases/qtcreator/"
        case .emacs: "https://emacsformacosx.com/"
        case .hyperFrames: "https://hyperframes.studio/studio/download"
        case .retroArchMetal: "https://buildbot.libretro.com/stable/"
        case .retroArchNightly: "https://buildbot.libretro.com/nightly/apple/osx/universal/"
        case .kdiff3: "https://download.kde.org/stable/kdiff3/"
        case .littleSnitch: "https://www.obdev.at/products/littlesnitch/download.html"
        case .dolphin, .dolphinDev: "https://dolphin-emu.org/download/"
        case .factory: "https://www.factory.ai/"
        case .neo4j: "https://neo4j.com/deployment-center/"
        }
    }

    // Emacs distributions and Qt Creator or OnyX previews can share the
    // stable identity. Dolphin and Little Snitch have the same ambiguity.
    // HyperFrames publishes builds, not app versions.
    var isCatalogOnly: Bool {
        bundleID == nil || [.emacs, .hyperFrames, .qt, .onyx, .retroArchMetal,
                            .littleSnitch, .dolphin, .dolphinDev].contains(self)
    }

    private func supports(intel: Bool) -> Bool {
        switch self {
        case .herdr: return !intel
        case .littleSnitch: return AppCompatibility.current.permits(minimum: "15.4")
        case .onyx, .maintenance, .deeper, .calHash:
            let os = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
            return [14, 15, 26].contains(os) || (os == 27 && !intel)
        default: return true
        }
    }

    static let supported = allCases.filter { $0.supports(intel: !AppArchitectureInspector.isAppleSilicon) }
    static let channels = Dictionary(uniqueKeysWithValues: allCases.filter { !$0.isCatalogOnly }.compactMap { page in
        page.bundleID.map { ($0, page) }
    })

    func matches(filename: String, version: String, intel: Bool) -> Bool {
        let target = switch self {
        case .baidu: "BaiduNetdisk_mac.app"
        case .kdiff3: "kdiff3.app"
        default: rawValue + ".app"
        }
        return !isCatalogOnly && filename == target && supports(intel: intel)
            && version.wholeMatch(of: /[0-9]+(?:\.[0-9]+){1,3}/) != nil
    }

    func release(using client: VendorUpdateClient, intel: Bool) async throws -> VendorRelease {
        let error = UpdateSourceError.malformedData("\(rawValue) did not list a compatible Mac release.")
        guard supports(intel: intel) else { throw error }
        func text(_ address: String) async throws -> String {
            try await String(decoding: client.metadata(address), as: UTF8.self)
        }
        func newestFolder(_ index: String, prefix: String = "") throws -> String {
            let versions = index.matches(of: /href="(?:\.\/)?([0-9]+(?:\.[0-9]+){1,2})\/"/)
                .map { String($0.1) }.filter { $0.hasPrefix(prefix) }
            guard let newest = versions.max(by: { VersionComparator.isNewer($1, than: $0) }) else { throw error }
            return newest
        }
        let version: String
        switch self {
        case .onyx, .maintenance, .deeper, .calHash:
            // Each section targets one macOS major, including older systems.
            let os = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
            let sections = try await text(website).components(separatedBy: "<h2>")
            guard let section = sections.first(where: {
                $0.hasPrefix(rawValue + " ") && $0.contains("href=\"https://www.titanium-software.fr/download/\(os)/\(rawValue).dmg\"")
            }), let title = section.firstMatch(of: /^[A-Za-z]+ ([0-9.]+) for macOS [A-Za-z ]+ ([0-9]+)<\/h2>/),
               Int(title.2) == os, section.contains(intel ? "Intel-based Mac" : "Mac with Apple silicon") else { throw error }
            version = String(title.1)
        case .foobar:
            let html = try await text(website)
            guard let match = html.firstMatch(of: /<div class="fooversion">([0-9.]+)\s/),
                  html.contains("href=\"/downloads/foobar2000-v\(match.1).dmg\""),
                  let os = html.firstMatch(of: /<p>macOS ([0-9.]+)\s/),
                  AppCompatibility.current.permits(minimum: String(os.1)),
                  html.contains("Intel or Apple Silicon processor") else { throw error }
            version = String(match.1)
        case .mounty:
            let html = try await text(website)
            guard let match = html.firstMatch(of: /Latest version: ([0-9.]+)<\/p>/),
                  html.contains("href=\"releases/Mounty-\(match.1).dmg\"") else { throw error }
            version = String(match.1)
        case .shottr:
            // The publisher labels 1.10.0b.dmg as version 1.10.
            struct Software: Decodable { let name, softwareVersion, operatingSystem, downloadUrl: String }
            let html = try await text(website)
            let scripts = html.matches(of: /<script type="application\/ld\+json">([^<]+)<\/script>/)
            guard let item = scripts.lazy.compactMap({
                try? JSONDecoder().decode(Software.self, from: Data($0.1.utf8))
            }).first(where: { $0.name == "Shottr" }),
                  let os = item.operatingSystem.wholeMatch(of: /macOS ([0-9.]+) and higher/),
                  AppCompatibility.current.permits(minimum: String(os.1)),
                  let file = item.downloadUrl.wholeMatch(of: /https:\/\/shottr\.cc\/dl\/Shottr-([0-9.]+)[a-z]?\.dmg/),
                  file.1 == item.softwareVersion || file.1 == item.softwareVersion + ".0" else { throw error }
            version = item.softwareVersion
        case .herdr:
            struct Manifest: Decodable {
                struct Target: Decodable { let url: String }
                let version: String
                let targets: [String: Target]
            }
            let data = try await client.metadata("https://releases.herdr.dev/app/latest.json")
            let release = try JSONDecoder().decode(Manifest.self, from: data)
            guard release.targets["macos-aarch64"]?.url == "https://releases.herdr.dev/app/\(release.version)/herdr-app-macos-aarch64.tar.gz"
            else { throw error }
            version = release.version
        case .baidu:
            struct Manifest: Decodable {
                struct Mac: Decodable { let url, url_1, system: String }
                let mac: Mac
            }
            let data = try await client.metadata("https://pan.baidu.com/disk/cmsdata?do=client")
            let mac = try JSONDecoder().decode(Manifest.self, from: data).mac
            let archive = intel ? mac.url : mac.url_1
            guard let item = archive.wholeMatch(of: /https:\/\/pkg-ant\.baidu\.com\/issue\/netdisk\/MACguanjia\/([0-9.]+)\/BaiduNetdisk_mac_\1_(arm64|x64)\.dmg/),
                  item.2 == (intel ? "x64" : "arm64"),
                  let os = mac.system.wholeMatch(of: /Mac OS X ([0-9.]+)\+/),
                  AppCompatibility.current.permits(minimum: String(os.1)) else { throw error }
            version = String(item.1)
        case .mkv:
            // Use the Mac release directory, without the DMG packaging revision.
            version = try await newestFolder(text(website))
            let files = try await text(website + version + "/")
            let archives = files.matches(of: /href="\.\/MKVToolNix-([0-9.]+)(?:-[0-9]+)?-(arm64|x86_64)\.dmg"/)
            guard archives.contains(where: { $0.1 == version && $0.2 == (intel ? "x86_64" : "arm64") }) else { throw error }
        case .qt:
            let series = try await newestFolder(text(website))
            let base = website + series + "/"
            version = try await newestFolder(text(base), prefix: series + ".")
            let files = try await text(base + version + "/")
            guard files.contains("href=\"qt-creator-opensource-mac-universal-\(version).dmg\"") else { throw error }
        case .kdiff3:
            // Some source releases have no Mac disk images.
            let index = try await text(website)
            let files = index.matches(of: /href="kdiff3-([0-9]+\.[0-9]+\.[0-9]+)-macos-(arm64|x86_64)\.dmg"/)
            let versions = files.filter { $0.2 == (intel ? "x86_64" : "arm64") }.map { String($0.1) }
            guard let newest = versions.max(by: { VersionComparator.isNewer($1, than: $0) }) else { throw error }
            version = newest
        case .littleSnitch:
            let html = try await text(website)
            guard let entry = html.firstMatch(of: /<h2>Little Snitch <span class="version-number">([0-9.]+)<\/span><\/h2>/),
                  let os = html.firstMatch(of: /class="product-support__value">macOS ([0-9.]+) – ([0-9]+)<\/span>/),
                  AppCompatibility.current.permits(minimum: String(os.1)),
                  let maximum = Int(os.2), ProcessInfo.processInfo.operatingSystemVersion.majorVersion <= maximum,
                  html.contains("href=\"https://www.obdev.at/downloads/littlesnitch/LittleSnitch-\(entry.1).dmg\"")
            else { throw error }
            version = String(entry.1)
        case .dolphin, .dolphinDev:
            struct Update: Decodable {
                struct Artifact: Decodable { let system, url: String }
                let shortrev: String
                let artifacts: [Artifact]
            }
            // Dolphin's updater calls the regular release track "beta".
            let track = self == .dolphin ? "beta" : "dev"
            let data = try await client.metadata("https://dolphin-emu.org/update/latest/\(track)/")
            let update = try JSONDecoder().decode(Update.self, from: data)
            let build = update.shortrev
            guard let mac = update.artifacts.first(where: { $0.system == "macOS (ARM/Intel Universal)" }) else { throw error }
            if self == .dolphin {
                guard build.wholeMatch(of: /[0-9]{4}[a-z]?/) != nil,
                      mac.url == "https://dl.dolphin-emu.org/releases/\(build)/dolphin-\(build)-universal.dmg"
                else { throw error }
            } else {
                guard let file = mac.url.wholeMatch(of: /https:\/\/dl\.dolphin-emu\.org\/builds\/[0-9a-f]{2}\/[0-9a-f]{2}\/dolphin-master-([0-9]{4}-[0-9]+)-universal\.dmg/),
                      file.1 == build else { throw error }
            }
            return VendorRelease(version: build, build: nil)
        case .factory:
            let root = "https://downloads.factory.ai/factory-desktop/"
            version = try await text(root + "LATEST").trimmingCharacters(in: .whitespacesAndNewlines)
            let arch = intel ? "x64" : "arm64"
            guard version.wholeMatch(of: /[0-9]+\.[0-9]+\.[0-9]+/) != nil,
                  let file = URL(string: root + "releases/\(version)/darwin/\(arch)/Factory-\(version)-\(arch).dmg")
            else { throw error }
            let headers = try await PublisherHTTPClient.headers(from: file)
            guard headers.url == file, headers.expectedContentLength > 0,
                  ["binary/octet-stream", "application/octet-stream", "application/x-apple-diskimage"].contains(headers.mimeType)
            else { throw error }
        case .neo4j:
            let html = try await text(website)
            guard let item = html.firstMatch(of: /<span class="desktop-version-name">Neo4j Desktop (2\.[0-9]+\.[0-9]+)<\/span>/),
                  html.contains("data-url=\"/download/neo4j-desktop/?edition=desktop&flavour=osx&release=\(item.1)&offline=false\">Mac <em><span class=\"select-text-italic\">(Universal dmg)")
            else { throw error }
            version = String(item.1)
        case .retroArchMetal:
            // Stable and Metal use the same app name. Require the universal
            // Metal disk image in the newest version's Mac directory.
            let index = try await text(website)
            let folders = index.matches(of: /href="\/stable\/([0-9]+\.[0-9]+\.[0-9]+)\/"/).map { String($0.1) }
            guard let latest = folders.max(by: { VersionComparator.isNewer($1, than: $0) }) else { throw error }
            let path = "/stable/\(latest)/apple/osx/universal/"
            let files = try await text("https://buildbot.libretro.com" + path)
            guard files.contains("href=\"\(path)RetroArch_Metal.dmg\"") else { throw error }
            version = latest
        case .retroArchNightly:
            let index = try await text(website)
            let dates = index.matches(of: /href="\/nightly\/apple\/osx\/universal\/([0-9]{4}-[0-9]{2}-[0-9]{2})_RetroArch_Metal\.dmg"/)
            guard let newest = dates.map({ String($0.1) }).max(),
                  (try? Date(newest, strategy: .iso8601.year().month().day())) != nil else { throw error }
            return VendorRelease(version: newest, build: nil)
        case .emacs:
            let feed = try await text(website + "atom/release")
            guard let item = feed.firstMatch(of: /<link type="binary\/octet-stream" href="https:\/\/emacsformacosx\.com\/emacs-builds\/Emacs-([0-9]+\.[0-9]+(?:-[0-9]+)?)-universal\.dmg"/)
            else { throw error }
            return VendorRelease(version: String(item.1), build: nil)
        case .hyperFrames:
            struct Manifest: Decodable {
                struct Mac: Decodable { let url: String }
                let build, sha: String
                let arm64, x64: Mac
            }
            let root = "https://static.heygen.ai/hyperframes-oss/desktop/"
            let data = try await client.metadata(root + "latest.json")
            let release = try JSONDecoder().decode(Manifest.self, from: data)
            let arch = intel ? "x64" : "arm64"
            guard release.build.wholeMatch(of: /b[0-9]+/) != nil, release.sha.wholeMatch(of: /[0-9a-f]{40}/) != nil,
                  (intel ? release.x64 : release.arm64).url == root + "HyperFrames-\(release.build)-\(release.sha.prefix(9))-\(arch).zip"
            else { throw error }
            return VendorRelease(version: release.build, build: nil)
        }
        guard version.wholeMatch(of: /[0-9]+(?:\.[0-9]+){1,3}/) != nil else { throw error }
        return VendorRelease(version: version, build: nil)
    }
}

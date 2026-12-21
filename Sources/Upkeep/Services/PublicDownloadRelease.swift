import Foundation

/// Some publishers expose a stable Mac download whose final filename carries
/// the version. Only request headers. The manual action opens a reviewed web
/// page, never the endpoint, a redirect or a filename returned by the server.
struct PublicDownloadRelease: Hashable, Sendable {
    let name: String
    let bundleID: String
    let website: String
    private let endpoint: String
    private let host: String
    private let archive: String
    private let intelEndpoint: String?
    private let intelArchive: String?
    private let useDisposition: Bool
    private let edition: Int?
    private let filename: String
    private let minimumOS: String?
    private let requiresAppleSilicon: Bool

    private init(_ name: String, _ bundleID: String, _ website: String,
                 _ endpoint: String, _ host: String, _ archive: String,
                 intelEndpoint: String? = nil, intelArchive: String? = nil,
                 useDisposition: Bool = false, edition: Int? = nil, filename: String? = nil,
                 minimumOS: String? = nil, requiresAppleSilicon: Bool = false) {
        self.name = name
        self.bundleID = bundleID
        self.website = website
        self.endpoint = endpoint
        self.host = host
        self.archive = archive
        self.intelEndpoint = intelEndpoint
        self.intelArchive = intelArchive
        self.useDisposition = useDisposition
        self.edition = edition
        self.filename = filename ?? name + ".app"
        self.minimumOS = minimumOS
        self.requiresAppleSilicon = requiresAppleSilicon
    }

    static let channels = Dictionary(grouping: all.filter { !$0.isCatalogOnly }, by: \.bundleID)
    static let supported = all.filter { $0.supports(intel: !AppArchitectureInspector.isAppleSilicon) }
    var hostedOnGitHub: Bool { host == "release-assets.githubusercontent.com" }
    // Arduino's nightly is a dated build with the same app name and ID
    // as stable. That date is never comparable with the installed IDE version.
    var isCatalogOnly: Bool { bundleID == "cc.arduino.ide2" }

    private func supports(intel: Bool) -> Bool {
        (!intel || !requiresAppleSilicon) && AppCompatibility.current.permits(minimum: minimumOS)
    }

    private func accepts(_ version: String) -> Bool {
        if isCatalogOnly {
            return version.wholeMatch(of: /20[0-9]{2}(?:0[1-9]|1[0-2])(?:0[1-9]|[12][0-9]|3[01])/) != nil
        }
        return version.wholeMatch(of: /[0-9]+(?:\.[0-9]+){1,3}/) != nil
            && (edition.map { version.hasPrefix("\($0).") } ?? true)
    }

    func matches(filename: String, version: String, intel: Bool) -> Bool {
        self.filename == filename && supports(intel: intel) && accepts(version)
    }

    func release(intel: Bool) async throws -> VendorRelease {
        let unavailable = UpdateSourceError.malformedData("\(name) did not identify a matching Mac download.")
        let address = intel ? intelEndpoint ?? endpoint : endpoint
        guard supports(intel: intel), let url = URL(string: address) else { throw unavailable }
        let template = intel ? intelArchive ?? archive : archive
        let data = try await PublisherResponseCache.shared.data(
            for: "download-headers-\(address)-\(host)-\(template)", maximumAge: VendorUpdateClient.cacheMaximumAge
        ) {
            let response = try await PublisherHTTPClient.headers(from: url)
            guard let destination = response.url, destination.host?.lowercased() == host,
                  response.mimeType != "text/html" else { throw unavailable }
            let file: String
            if useDisposition {
                guard let name = PublisherHTTPClient.attachmentName(in: response) else { throw unavailable }
                file = name
            } else {
                file = destination.lastPathComponent
            }
            guard let version = version(in: file, matching: template), accepts(version) else { throw unavailable }
            // A CDN redirect can carry short-lived tokens. Cache only the version.
            return Data(version.utf8)
        }
        let version = String(decoding: data, as: UTF8.self)
        guard accepts(version) else { throw unavailable }
        return VendorRelease(version: version, build: nil)
    }

    private func version(in file: String, matching template: String) -> String? {
        let parts = template.components(separatedBy: "{version}")
        guard parts.count == 2, file.hasPrefix(parts[0]), file.hasSuffix(parts[1]) else { return nil }
        let value = file.dropFirst(parts[0].count).dropLast(parts[1].count)
        // These filenames include a package build or timestamp after the version.
        switch bundleID {
        case "com.bombich.ccc":
            return value.wholeMatch(of: /([0-9]+\.[0-9]+\.[0-9]+)\.[0-9]+/).map { String($0.1) }
        case "com.crashplan.desktop":
            return value.wholeMatch(of: /([0-9]+\.[0-9]+\.[0-9]+)_[0-9]+/).map { String($0.1) }
        case "com.busymac.busycontacts":
            return value.wholeMatch(of: /([0-9]+\.[0-9]+\.[0-9]+)-[0-9]{4}(?:-[0-9]{2}){5}/).map { String($0.1) }
        default:
            return String(value)
        }
    }

    // Homebrew livecheck header_match endpoints, verified against the publishers'
    // Mac archives. Keep CPU-specific filenames and paid editions separate.
    private static let all: [Self] = [
        .init("AirDroid", "com.sandstudio.airdroid", "https://www.airdroid.com/",
              "https://srv3.airdroid.com/p20/web/getbinaryredirect?type=dmg&channel=&version=", "dl.airdroid.com", "AirDroid_Desktop_Client_{version}.dmg"),
        .init("Airflow", "com.bitcavehq.airflow", "https://airflowapp.com/",
              "https://airflowapp.com/download/latest?mac", "cdn.downloads.iocave.net", "Airflow {version}.zip"),
        .init("Airtame", "com.airtame.airtame-application", "https://airtame.com/",
              "https://downloads-website.airtame.com/get.php?platform=mac", "airtame-app.b-cdn.net", "Airtame-{version}.dmg"),
        .init("Aphera", "co.latentco.aphera", "https://aphera.co/",
              "https://releases.aphera.app/latest", "releases.aphera.app", "Aphera.{version}.dmg",
              minimumOS: "15"),
        .init("Arduino IDE (Nightly)", "cc.arduino.ide2", "https://www.arduino.cc/en/software",
              "https://downloads.arduino.cc/arduino-ide/nightly/arduino-ide_nightly-latest_macOS_arm64.dmg",
              "downloads.arduino.cc", "arduino-ide_nightly-{version}_macOS_arm64.dmg",
              intelEndpoint: "https://downloads.arduino.cc/arduino-ide/nightly/arduino-ide_nightly-latest_macOS_64bit.dmg",
              intelArchive: "arduino-ide_nightly-{version}_macOS_64bit.dmg"),
        .init("BetterZip", "com.macitbetter.betterzip", "https://macitbetter.com/",
              "https://macitbetter.com/BetterZip.zip", "macitbetter.com", "BetterZip-{version}.zip",
              edition: 6),
        .init("Blitz", "com.blitz.app", "https://blitz.gg/",
              "https://blitz.gg/download/mac", "blitz-main.blitz.gg", "Blitz-universal-{version}.dmg",
              edition: 3),
        .init("BookletCreator", "com.bookletcreator.bookletcreator", "https://www.bookletcreator.com/",
              "https://www.bookletcreator.com/download/BookletCreatorMac", "www.bookletcreator.com", "BookletCreator-{version}.dmg"),
        .init("BusyContacts", "com.busymac.busycontacts", "https://www.busymac.com/busycontacts/index.html",
              "https://www.busymac.com/download/BusyContacts.zip", "downloads.busymac.com", "bct-{version}.zip"),
        .init("Carbon Copy Cloner 6", "com.bombich.ccc", "https://bombich.com/download",
              "https://api.bombich.com/download/ccc?v=ccc6&l=alternate", "bombich.com", "ccc-{version}.zip",
              edition: 6, filename: "Carbon Copy Cloner.app"),
        .init("Carbon Copy Cloner 7", "com.bombich.ccc", "https://bombich.com/download",
              "https://bombich.com/software/download_ccc.php?v=latest", "files.bombich.com", "ccc-{version}.zip",
              edition: 7, filename: "Carbon Copy Cloner.app"),
        .init("Clipaste", "com.ntwind.clipaste", "https://www.ntwind.com/cross-platform/clipaste.html",
              "https://www.ntwind.com/download/Clipaste_latest-mac.dmg", "www.ntwind.com", "Clipaste_{version}-mac.dmg"),
        .init("Clipboard Remote", "com.ntwind.remote.clipboard", "https://www.ntwind.com/remote/clipboard.html",
              "https://www.ntwind.com/download/ClipboardRemote_latest-mac.dmg", "www.ntwind.com", "ClipboardRemote_{version}-mac.dmg"),
        .init("CrashPlan", "com.crashplan.desktop", "https://www.crashplan.com/",
              "https://download.crashplan.com/installs/agent/latest-mac.dmg", "download.crashplan.com", "CrashPlan_{version}_Mac.dmg"),
        .init("Cyd", "systems.lockdown.cyd", "https://cyd.social/",
              "https://api.cyd.social/download?platform=macos", "lockdownsystems-releases.sfo3.cdn.digitaloceanspaces.com", "Cyd {version}.dmg"),
        .init("DJ.Studio", "dj.studio.app", "https://dj.studio/",
              "https://dj.studio/download/latest/mac-apple", "download.dj.studio", "DJ.Studio-{version}-arm64.dmg",
              intelEndpoint: "https://dj.studio/download/latest/mac", intelArchive: "DJ.Studio-{version}.dmg", edition: 5),
        .init("Doxie", "com.getdoxie.doxie", "https://www.getdoxie.com/",
              "https://r.getdoxie.com/app/download_mac/", "download.getdoxie.com", "Doxie-{version}.dmg"),
        .init("eM Client", "com.emclient.mail.client", "https://www.emclient.com/",
              "https://www.emclient.com/dist/latest/setup.pkg", "cdn-dist.emclient.com", "emclient-{version}.pkg",
              useDisposition: true),
        .init("Fellow", "com.electron.fellow", "https://fellow.app/",
              "https://fellow.app/desktop/download/darwin/latest/", "cdn.fellow.app", "Fellow-{version}-universal.dmg"),
        .init("FireAlpaca", "com.firealpaca", "https://firealpaca.com/",
              "https://firealpaca.com/download/mac", "firealpaca.com", "FireAlpacaMac_{version}.zip",
              useDisposition: true),
        .init("Firecamp", "com.firecamp.app", "https://firecamp.io/",
              "https://firecamp.netlify.app/.netlify/functions/download?pt=mac", "firecamp.ams3.digitaloceanspaces.com", "Firecamp-{version}.dmg"),
        .init("Flock", "to.go.osx", "https://flock.com/",
              "https://bingo.flock.co/dl.php?client=mac", "updates.flock.co", "Flock-macOS-{version}.dmg"),
        .init("Focus", "bradjasper.focus", "https://heyfocus.com/",
              "https://heyfocus.com/focus.zip", "heyfocus.com", "Focus-v{version}.zip",
              edition: 2),
        .init("inMusic Software Center", "com.electron.inmusic-software-center", "https://www.airmusictech.com/downloads/",
              "https://inmusic.to/ISCMAC", "cdn.inmusicbrands.com", "inMusic Software Center-darwin-universal-{version}.zip"),
        .init("iStat Menus 5", "com.bjango.istatmenus", "https://bjango.com/mac/istatmenus6/",
              "https://download.bjango.com/istatmenus5/", "files.bjango.com", "istatmenus{version}.zip",
              edition: 5, filename: "iStat Menus.app"),
        .init("iStat Menus 6", "com.bjango.istatmenus", "https://bjango.com/mac/istatmenus6/",
              "https://download.bjango.com/istatmenus6/", "cdn.istatmenus.app", "istatmenus{version}.zip",
              edition: 6, filename: "iStat Menus.app"),
        .init("iStat Menus 7", "com.bjango.istatmenus", "https://bjango.com/mac/istatmenus/",
              "https://download.istatmenus.app/istatmenus7/download/", "cdn.istatmenus.app", "iStatMenus{version}.zip",
              edition: 7, filename: "iStat Menus.app"),
        .init("iStat Server", "com.bjango.istatserver", "https://bjango.com/istatserver/",
              "https://download.bjango.com/istatserver", "files.bjango.com", "istatserver{version}.zip",
              edition: 3),
        .init("Kiwix", "self.kiwix", "https://www.kiwix.org/",
              "https://download.kiwix.org/release/kiwix-desktop-macos/kiwix-desktop-macos.dmg", "master.download.kiwix.org", "kiwix-macos_{version}.dmg"),
        .init("KKBOX", "com.kkbox.electron-app", "https://play.kkbox.com/",
              "https://play.kkbox.com/download/macos", "dl-universal-v2.kfs.io", "KKBOX-{version}-universal.dmg"),
        .init("Linear", "com.linear", "https://linear.app/",
              "https://releases.linear.app/mac", "releases.linear.app", "Linear-{version}-universal.dmg",
              useDisposition: true),
        .init("Local", "com.getflywheel.lightning.local", "https://localwp.com/",
              "https://cdn.localwp.com/stable/latest/mac-arm64", "cdn.localwp.com", "local-{version}-mac-arm64.dmg",
              intelEndpoint: "https://cdn.localwp.com/stable/latest/mac", intelArchive: "local-{version}-mac.dmg"),
        .init("Mailbird", "com.getmailbird.mailbird", "https://www.getmailbird.com/",
              "https://links.getmailbird.com/mailbird_mac_universal_installer", "download.getmailbird.com", "Mailbird-for-Mac-{version}.dmg"),
        .init("MDB ACCDB Viewer", "at.eggerapps.mdbviewer", "https://eggerapps.at/mdbviewer/",
              "https://eggerapps.at/mdbviewer/download/download.php", "downloads.eggerapps.at", "mdbviewer-{version}.zip"),
        .init("MindManager", "com.mindjet.mindmanager.26", "https://www.mindmanager.com/en/",
              "https://www.mindmanager.com/mm-mac-dmg", "download.mindjet.com", "MindManager_Mac_{version}.dmg",
              edition: 26),
        .init("Mirror", "com.panic.mirror", "https://play.date/mirror",
              "https://download.panic.com/mirror/Mirror-latest.zip", "download.panic.com", "Mirror-{version}.zip"),
        .init("Modern CSV", "net.galliumdigital.modern-csv", "https://www.moderncsv.com/",
              "https://www.moderncsv.com/download-mac", "www.moderncsv.com", "ModernCSV-Mac-v{version}.dmg",
              edition: 3),
        .init("MuteMe-Client", "com.electron.muteme-client", "https://muteme.com/",
              "https://downloads.muteme.com/download/latest/osx_arm64", "downloads.muteme.com", "MuteMe-Client-{version}-arm64.dmg",
              intelEndpoint: "https://downloads.muteme.com/download/latest/osx_64", intelArchive: "MuteMe-Client-{version}-x64.dmg", useDisposition: true),
        .init("ocenaudio", "com.ocenaudio", "https://www.ocenaudio.com/en",
              "https://www.ocenaudio.com/downloads/index.php/ocenaudio_universal.dmg?", "3c80cb58ada14a02e3df326d2a3095cf.r2.cloudflarestorage.com", "ocenaudio_universal_{version}.dmg",
              useDisposition: true),
        .init("OpenFrame Console", "com.openframe.console", "https://openframe.ai/",
              "https://openframe.ai/v0/api/assets/download?agent=desktop&platform=macos", "release-assets.githubusercontent.com", "OpenFrame-Console_{version}_universal.dmg",
              useDisposition: true),
        .init("Paste", "com.wiheads.paste-direct", "https://pasteapp.io/",
              "https://hub.pasteapp.io/downloads/stable/latest", "downloads.pasteapp.io", "Paste-{version}.zip",
              edition: 7),
        .init("Pickle", "com.pickle.desktop", "https://pickle.com/",
              "https://pickle.com/download/mac", "downloads.pickle.com", "Pickle-{version}-Installer.dmg",
              minimumOS: "15", requiresAppleSilicon: true),
        .init("Polymail", "io.polymail.osx", "https://polymail.io/",
              "https://builds.polymail.io/macos-arm/current", "builds.polymail.io", "Polymail-v{version}.dmg",
              intelEndpoint: "https://builds.polymail.io/macos-intel/current", useDisposition: true),
        .init("Pomello", "com.tinynudge.pomello", "https://pomelloapp.com/",
              "https://pomelloapp.com/download/mac/latest", "pomelloapp.com", "Pomello-{version}.dmg",
              useDisposition: true),
        .init("Postman Agent", "com.postmanlabs.agent.mac", "https://www.postman.com/downloads/postman-agent/",
              "https://dl-agent.pstmn.io/download/latest/osx_arm64", "dl-agent.pstmn.io", "Postman Agent v{version} for macOS (arm64).zip",
              intelEndpoint: "https://dl-agent.pstmn.io/download/latest/osx_64", intelArchive: "Postman Agent v{version} for macOS (x64).zip", useDisposition: true),
        .init("ProtoPie", "io.protopie", "https://www.protopie.io/",
              "https://download.protopie.io/darwin/latest", "release.protopie.io", "ProtoPie-{version}.dmg"),
        .init("Ray", "be.spatie.ray", "https://myray.app/",
              "https://spatie.be/products/ray/v4/download/macos/latest", "ray-app.s3.eu-west-1.amazonaws.com", "ray-{version}-stable-mac-universal.dmg",
              edition: 4),
        .init("RemNote", "io.remnote", "https://www.remnote.com/",
              "https://backend.remnote.com/desktop/mac_m1", "download2.remnote.io", "RemNote-{version}-arm64.dmg",
              intelEndpoint: "https://backend.remnote.com/desktop/mac", intelArchive: "RemNote-{version}.dmg"),
        .init("Restream Chat", "io.restream.chat", "https://restream.io/chat/",
              "https://website-backend.restream.io/v2/public/chat/download/mac", "chat-client.restream.io", "Restream Chat-{version}.dmg"),
        .init("Saleae Logic", "com.saleae.saleae", "https://www.saleae.com/",
              "https://logic2api.saleae.com/download?os=osx&arch=arm64", "downloads2.saleae.com", "Logic-{version}-macos-arm64.zip",
              intelEndpoint: "https://logic2api.saleae.com/download?os=osx&arch=x64", intelArchive: "Logic-{version}-macos-x64.zip", edition: 2),
        .init("Scape", "com.todesktop.250714ze0s6yf", "https://scape.app/",
              "https://api.v2.scape.app/desktop/download?arch=arm64&platform=darwin", "storage.googleapis.com", "Scape-{version}.dmg",
              intelEndpoint: "https://api.v2.scape.app/desktop/download?arch=x64&platform=darwin"),
        .init("Scratch 3", "edu.mit.scratch.scratch-desktop", "https://scratch.mit.edu/download",
              "https://downloads.scratch.mit.edu/desktop/Scratch.dmg", "downloads.scratch.mit.edu", "Scratch {version}.dmg",
              edition: 3),
        .init("Screenshot Remote", "com.ntwind.remote.screenshot", "https://www.ntwind.com/remote/screenshot.html",
              "https://www.ntwind.com/download/ScreenshotRemote_latest-mac.dmg", "www.ntwind.com", "ScreenshotRemote_{version}-mac.dmg"),
        .init("Shapr3D", "com.shapr3d.shapr", "https://www.shapr3d.com/",
              "https://download.shapr3d.com/mac/latest", "download.shapr3d.com", "Shapr3D-{version}.dmg"),
        .init("Sizzy", "com.kitze.sizzy", "https://sizzy.co/",
              "https://proxy.sizzy.co/updates/download/mac?arch=arm64", "proxy.sizzy.co", "Sizzy-{version}-arm64.dmg",
              intelEndpoint: "https://proxy.sizzy.co/updates/download/mac?arch=x64", intelArchive: "Sizzy-{version}.dmg", useDisposition: true),
        .init("Snipaste", "com.snipaste", "https://www.snipaste.com/",
              "https://dl.snipaste.com/mac", "download.snipaste.com", "Snipaste-{version}.dmg"),
        .init("SoftRAID", "com.softraid.softraid", "https://www.softraid.com/",
              "https://download.owcdigital.com/softraid9/mac", "downloads.owc.com", "softraid-{version}.dmg",
              edition: 9),
        .init("Sound Control", "com.staticz.soundcontrol", "https://staticz.com/soundcontrol/",
              "https://staticz.com/download/4297/", "s3.us-east-1.amazonaws.com", "SoundControl_{version}.dmg",
              edition: 3),
        .init("Sound Siphon", "com.staticz.soundsiphon3", "https://staticz.com/soundsiphon/",
              "https://staticz.com/download/1837/", "s3.amazonaws.com", "SoundSiphon_{version}.dmg",
              edition: 3),
        .init("Spitfire Audio", "com.spitfireaudio.spitfireaudio", "https://www.spitfireaudio.com/info/library-manager/",
              "https://www2.spitfireaudio.com/library-manager/download/mac/", "d1t3zg51rvnesz.cloudfront.net", "SpitfireAudio.Mac-{version}.dmg"),
        .init("SQLPro for MSSQL", "com.hankinsoft.osx.tinysqlstudio", "https://www.macsqlclient.com/",
              "https://www.macsqlclient.com/download.php", "d3fwkemdw8spx3.cloudfront.net", "SQLProMSSQL.{version}.dmg"),
        .init("SQLPro for MySQL", "com.hankinsoft.osx.mysql", "https://www.mysqlui.com/",
              "https://www.mysqlui.com/download.php", "d3fwkemdw8spx3.cloudfront.net", "SQLProMySQL.{version}.dmg"),
        .init("SQLPro for Postgres", "com.hankinsoft.osx.sqlpropostgres", "https://www.macpostgresclient.com/SQLProPostgres",
              "https://www.macpostgresclient.com/download.php", "d3fwkemdw8spx3.cloudfront.net", "SQLProPostgres.{version}.dmg"),
        .init("SQLPro for SQLite", "com.hankinsoft.osx.sqliteprofessional", "https://www.sqlitepro.com/",
              "https://www.sqlitepro.com/download.php", "d3fwkemdw8spx3.cloudfront.net", "SQLProSQLite.{version}.dmg"),
        .init("SQLPro Studio", "com.hankinsoft.osx.sqlprostudio", "https://www.sqlprostudio.com/",
              "https://www.sqlprostudio.com/download.php", "d3fwkemdw8spx3.cloudfront.net", "SQLProStudio.{version}.dmg"),
        .init("TextSniper", "com.valerijs.boguckis.gumroad.textsniper", "https://textsniper.app/",
              "https://textsniper.app/api/downloads/mac-latest", "s3.us-east-1.amazonaws.com", "TextSniper{version}.dmg"),
        .init("The Archive", "de.zettelkasten.thearchive", "https://zettelkasten.de/the-archive/",
              "https://zettelkasten.de/the-archive/download", "dlyfuw95744jo.cloudfront.net", "TheArchive-v{version}.dmg",
              edition: 1),
        .init("Topaz Gigapixel", "com.topazlabs.topazgigapixel", "https://www.topazlabs.com/topaz-gigapixel",
              "https://topazlabs.com/d/gigapixelstudio/latest/mac/full", "downloads.topazlabs.com", "TopazGigapixel-{version}-arm64.pkg",
              intelEndpoint: "https://topazlabs.com/d/gigapixelstudio/latest/mac/intel/full", intelArchive: "TopazGigapixel-{version}-x86_64.pkg", edition: 1),
        .init("Topaz Photo", "com.topazlabs.topazphoto", "https://www.topazlabs.com/topaz-photo",
              "https://topazlabs.com/d/photostudio/latest/mac/full", "downloads.topazlabs.com", "TopazPhoto-{version}-arm64.pkg",
              intelEndpoint: "https://topazlabs.com/d/photostudio/latest/mac/intel/full", intelArchive: "TopazPhoto-{version}-x86_64.pkg", edition: 1),
        .init("Topaz Video", "com.topazlabs.topaz-video", "https://www.topazlabs.com/topaz-video",
              "https://topazlabs.com/d/videostudio/latest/mac/full", "downloads.topazlabs.com", "TopazVideo-{version}.pkg",
              edition: 1, requiresAppleSilicon: true),
        .init("Upload Remote", "com.ntwind.remote.upload", "https://www.ntwind.com/remote/upload.html",
              "https://www.ntwind.com/download/UploadRemote_latest-mac.dmg", "www.ntwind.com", "UploadRemote_{version}-mac.dmg"),
        .init("UURemote", "com.netease.uuremote", "https://uuyc.163.com/",
              "https://api.nrd.nie.163.com/api/v1/release/dl/4?channel=gwqd", "a56.gdl.netease.com", "uuyc_{version}_nochannel.pkg"),
        .init("VoceVista Basic", "com.sygyt.mac.overtoneanalyzer", "https://www.sygyt.com/",
              "https://www.sygyt.com/dwnld/512/", "download.sygyt.com", "VoceVistaBasic_macOS_{version}.dmg",
              edition: 6),
        .init("VoceVista Pro", "com.sygyt.mac.vocevistavideopro", "https://www.vocevista.com/en/",
              "https://www.vocevista.com/downloads/vocevista-pro-mac/", "download.sygyt.com", "VoceVistaPro_macOS_{version}.dmg",
              edition: 6),
        .init("VoceVista Video", "com.sygyt.mac.vocevistavideo", "https://www.sygyt.com/",
              "https://www.sygyt.com/dwnld/516/", "download.sygyt.com", "VoceVistaVideo_macOS_{version}.dmg",
              edition: 6),
    ]
}

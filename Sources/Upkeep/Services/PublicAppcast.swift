import Foundation

/// Public appcasts for applications which can select a feed at runtime.
/// A declared URL always takes priority. Advisory fallbacks only open the app.
struct PublicAppcast: Hashable, Sendable {
    let bundleID: String
    let name: String
    let address: String
    var intelAddress: String? = nil
    var channel: PrereleaseChannel? = nil
    var minimumOS: String? = nil
    var requiresAppleSilicon = false
    var edition: Int? = nil
    var integerVersion = false
    var originalFilename: String? = nil

    static let chatGPT = Self(
        bundleID: "com.openai.codex", name: "ChatGPT (Codex)",
        address: "https://persistent.oaistatic.com/codex-app-prod/appcast.xml",
        intelAddress: "https://persistent.oaistatic.com/codex-app-prod/appcast-x64.xml"
    )

    static let whatsApp = Self(bundleID: "net.whatsapp.whatsapp", name: "WhatsApp",
        address: "https://web.whatsapp.com/desktop/mac_native/updates/?branch=master&configuration=Release")

    static func tailscale(unstable: Bool) -> Self {
        Self(bundleID: "io.tailscale.ipn.macsys", name: unstable ? "Tailscale Unstable" : "Tailscale",
             address: "https://pkgs.tailscale.com/\(unstable ? "unstable" : "stable")/appcast.xml",
             channel: unstable ? .development : nil)
    }

    static func brave(_ channel: BraveUpdateChannel) -> Self {
        let track = channel == .release ? "stable" : channel.rawValue
        let path = "https://updates.bravesoftware.com/sparkle/Brave-Browser/\(track)"
        return Self(bundleID: "com.brave.browser" + (channel == .release ? "" : ".\(track)"),
                    name: channel == .release ? "Brave" : "Brave \(track.capitalized)",
                    address: "\(path)-arm64/appcast.xml", intelAddress: "\(path)/appcast.xml",
                    channel: channel == .nightly ? .nightly : (channel == .beta ? .beta : nil))
    }

    // This DevMate feed can repeat a build number as the app version.
    // Keep it out of installed fallbacks, even when the bundle ID matches.
    static let geminiBuild = Self(bundleID: "com.macpaw.site.gemini2", name: "Gemini 2",
                                  address: "https://updates.devmate.com/com.macpaw.site.Gemini2.xml")

    static let feeds = [
        geminiBuild, chatGPT, whatsApp, tailscale(unstable: false), tailscale(unstable: true),
        brave(.release), brave(.beta), brave(.nightly)
    ] + fallbacks + standalone

    private static func omni(_ product: String, major: Int? = nil) -> Self {
        let identifier = "com.omnigroup.\(product)" + (major.map(String.init) ?? "")
        return Self(bundleID: identifier.lowercased(), name: product + (major.map { " \($0)" } ?? ""),
                    address: "https://update.omnigroup.com/appcast/\(identifier)")
    }

    /// With no edition or macOS version, this service returns legacy versions.
    /// Use the first stable build of each edition as a public baseline.
    private static func rogueAmoeba(_ name: String, id: String, edition: Int, minimum: String) -> Self {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let identifier = "com.rogueamoeba.\(id)"
        let url = "https://rogueamoeba.net/ping/versionCheck.cgi?format=sparkle&system=\(os.majorVersion)\(os.minorVersion)"
            + "&bundleid=\(identifier)&platform=osx&version=\(edition)008000"
        return Self(bundleID: identifier.lowercased(), name: name, address: url, minimumOS: minimum, edition: edition)
    }

    private static let fallbacks: [Self] = [
        omni("OmniDiskSweeper"), omni("OmniPresence"), omni("OmniPlan", major: 4),
        omni("OmniFocus", major: 3), omni("OmniFocus", major: 4), omni("OmniGraffle", major: 7),
        omni("OmniOutliner", major: 5),
        .init(bundleID: "com.canva.affinity", name: "Affinity",
              address: "https://things.seriflabs.com/affinity-update-mac-retail-studiopro"),
        .init(bundleID: "company.thebrowser.browser", name: "Arc", address: "https://releases.arc.net/updates.xml"),
        .init(bundleID: "com.mitchellh.ghostty", name: "Ghostty", address: "https://release.files.ghostty.org/appcast.xml"),
        .init(bundleID: "com.grammarly.projectllama", name: "Grammarly Desktop", address: "https://download-mac.grammarly.com/appcast.xml"),
        .init(bundleID: "ch.protonmail.drive", name: "Proton Drive", address: "https://proton.me/download/drive/macos/appcast.xml"),
        .init(bundleID: "com.readdle.sparkdesktop", name: "Spark Desktop", address: "https://downloads.sparkmailapp.com/Spark3/mac/dist/appcast.xml"),
        .init(bundleID: "org.wireshark.wireshark", name: "Wireshark",
              address: "https://www.wireshark.org/update/0/Wireshark/0.0.0/macOS/arm64/en-US/stable.xml",
              intelAddress: "https://www.wireshark.org/update/0/Wireshark/0.0.0/macOS/x86-64/en-US/stable.xml"),
        .init(bundleID: "com.vivaldi.vivaldi", name: "Vivaldi", address: "https://update.vivaldi.com/update/1.0/public/mac/appcast.xml"),
        .init(bundleID: "com.vivaldi.vivaldi.snapshot", name: "Vivaldi Snapshot",
              address: "https://update.vivaldi.com/update/1.0/snapshot/mac/appcast.xml", channel: .snapshot),
        .init(bundleID: "com.bohemiancoding.sketch3", name: "Sketch", address: "https://download.sketch.com/sketch-versions.xml"),
        .init(bundleID: "com.googlecode.iterm2", name: "iTerm2", address: "https://iterm2.com/appcasts/final_modern.xml"),
        .init(bundleID: "com.aone.keka", name: "Keka", address: "https://u.keka.io/keka.xml"),
        .init(bundleID: "com.obsproject.obs-studio", name: "OBS Studio", address: "https://obsproject.com/osx_update/updates_arm64_v2.xml",
              intelAddress: "https://obsproject.com/osx_update/updates_x86_64_v2.xml"),
        .init(bundleID: "dev.kdrag0n.macvirt", name: "OrbStack", address: "https://cdn-updates.orbstack.dev/arm64/appcast.new.xml",
              intelAddress: "https://cdn-updates.orbstack.dev/amd64/appcast.new.xml")
    ] + (AppCompatibility.current.permits(minimum: "15") ? [
        omni("OmniOutliner", major: 6),
        .init(bundleID: "ai.perplexity.macv3", name: "Perplexity",
              address: "https://macos-download.perplexity.ai/appcast.xml")
    ] : [])
    + (AppArchitectureInspector.isAppleSilicon ? [
        .init(bundleID: "com.openai.chat", name: "ChatGPT Classic",
              address: "https://persistent.oaistatic.com/sidekick/public/sparkle_public_appcast.xml")
    ] : [])

    /// Don't switch an older paid edition or an unsupported platform to
    /// Homebrew's latest release just because its public feed was ineligible.
    static func hasStandaloneFeed(for identifier: String?) -> Bool {
        guard let id = identifier?.lowercased() else { return false }
        return standaloneByID[id] != nil || fallbacks.contains { $0.bundleID == id }
    }

    static func fallback(for identifier: String?, filename: String, version: String, intel: Bool) -> Self? {
        guard let id = identifier?.lowercased() else { return nil }
        guard let feed = fallbacks.first(where: { $0.bundleID == id }) else {
            // Different paid editions can share both a bundle ID and a filename.
            guard let found = standaloneByID[id]?.first(where: { feed in
                feed.isSupported && (!intel || !feed.requiresAppleSilicon)
                    && (filename == feed.name + ".app" || filename == feed.originalFilename)
                    && (feed.edition.map { version.hasPrefix("\($0).") || (feed.integerVersion && version == String($0)) } ?? true)
            }) else { return nil }
            if found.integerVersion {
                return version.wholeMatch(of: /[0-9]+/) == nil ? nil : found
            }
            // These exact publisher formats designate production releases.
            switch id {
            case "com.gifox.gifox2" where version.wholeMatch(of: /2\.[0-9]+\.[0-9]+\+[0-9]+/) != nil,
                 "com.softwareambience.unclutter" where version.wholeMatch(of: /2\.[0-9]+\.[0-9]+d/) != nil,
                 "com.smi-inc.instantview" where instantViewVersion(version) != nil:
                return found
            default: break
            }
            // Syncthing's Mac wrapper appends a numeric packaging revision.
            if id == "com.github.xor-gate.syncthing-macosx" {
                return version.wholeMatch(of: /v?[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9]+)?/) == nil ? nil : found
            }
            guard version.wholeMatch(of: /[0-9]+(?:\.[0-9]+){1,4}/) != nil else { return nil }
            return found
        }
        // A single bundle ID can cover betas, nightlies and older products.
        if feed.channel == nil, VersionComparator.isPrerelease(version) { return nil }
        if ["com.googlecode.iterm2", "com.mitchellh.ghostty"].contains(feed.bundleID),
           version.wholeMatch(of: /[0-9]+\.[0-9]+(?:\.[0-9]+)?/) == nil { return nil }
        if feed.bundleID == "com.readdle.sparkdesktop", !version.hasPrefix("3.") { return nil }
        return feed
    }

    func url(intel: Bool) -> URL { URL(string: intel ? intelAddress ?? address : address)! }

    // Silicon Motion's R-number is a packaging revision. Keep it visible
    // as build metadata. Sparkle compares the separate numeric bundle build.
    static func instantViewVersion(_ value: String) -> String? {
        guard let parts = value.wholeMatch(of: /([0-9]+\.[0-9]+)[ ,](R[0-9]{4})/) else { return nil }
        return "\(parts.1)+\(parts.2)"
    }

    var needsGitHubReleases: Bool {
        address.hasPrefix("https://github.com/") && address.contains("/releases/")
    }

    private static let standaloneByID = Dictionary(grouping: standaloneFeeds, by: \.bundleID)
    private static let standalone = standaloneFeeds.filter(\.isSupported)

    private var isSupported: Bool {
        (!requiresAppleSilicon || AppArchitectureInspector.isAppleSilicon)
            && AppCompatibility.current.permits(minimum: minimumOS)
    }

    // Stable standalone builds only. Names are the exact on-disk app targets.
    // Publisher feeds are cross-referenced with Homebrew's casks and Fleet's
    // Mac bundle identifiers. No release versions or installer URLs are pinned.
    private static let standaloneFeeds: [Self] = [
        rogueAmoeba("Airfoil", id: "airfoil", edition: 5, minimum: "14.4"),
        rogueAmoeba("Audio Hijack", id: "audiohijack", edition: 4, minimum: "14.4"),
        rogueAmoeba("Farrago", id: "farrago", edition: 2, minimum: "14"),
        rogueAmoeba("Fission", id: "fission", edition: 2, minimum: "14"),
        rogueAmoeba("Loopback", id: "Loopback", edition: 2, minimum: "14.5"),
        rogueAmoeba("Piezo", id: "Piezo", edition: 1, minimum: "14.4"),
        rogueAmoeba("SoundSource", id: "soundsource", edition: 6, minimum: "15"),
        .init(bundleID: "codes.rambo.airbuddy", name: "AirBuddy", address: "https://su.airbuddy.app/lleMaylxgd/appcast_taeyang.xml"),
        .init(bundleID: "com.pratikkumar.airserver-mac", name: "AirServer", address: "https://www.airserver.com/downloads/mac/appcast.xml"),
        .init(bundleID: "com.eltima.airy", name: "Airy", address: "https://cdn.airy-youtube-downloader.com/products/airy/mac/update/airy.xml"),
        .init(bundleID: "com.apphousekitchen.aldente-pro", name: "AlDente", address: "https://apphousekitchen.com/aldente/aldenteproappcast.xml"),
        .init(bundleID: "com.rileytestut.altserver", name: "AltServer", address: "https://altstore.io/altserver/sparkle-macos.xml"),
        .init(bundleID: "com.belightsoft.amadine", name: "Amadine", address: "https://www.belightsoft.com/download/updates/appcast_Amadine.xml"),
        .init(bundleID: "com.amethyst.amethyst", name: "Amethyst", address: "https://ianyh.com/amethyst/appcast.xml"),
        .init(bundleID: "com.ampcode.amp.macos", name: "Amp", address: "https://static.ampcode.com/mac/appcast.xml", minimumOS: "26"),
        .init(bundleID: "com.chabomakers.antinote", name: "Antinote", address: "https://antinote.io/updates/appcast.xml"),
        .init(bundleID: "dev.aerolite.applite", name: "Applite", address: "https://milanvarady.github.io/Applite/appcast.xml"),
        .init(bundleID: "com.trankynam.atext", name: "aText", address: "https://www.trankynam.com/atext/appcast.mac.xml"),
        .init(bundleID: "com.ebullioscopic.atoll", name: "Atoll", address: "https://raw.githubusercontent.com/Ebullioscopic/Atoll/refs/heads/main/Updates/appcast.xml"),
        .init(bundleID: "com.surteesstudios.bartender", name: "Bartender 7", address: "https://downloads.macbartender.com/Bartender7/updates/AppcastB7.xml", edition: 7),
        .init(bundleID: "software.micropixels.batfi", name: "BatFi", address: "https://files.micropixels.software/batfi/appcast.xml", requiresAppleSilicon: true),
        .init(bundleID: "pro.betterdisplay.betterdisplay", name: "BetterDisplay", address: "https://betterdisplay.pro/betterdisplay/sparkle/appcast.xml"),
        .init(bundleID: "com.naotanhaocan.bettermouse", name: "BetterMouse", address: "https://better-mouse.com/wp-content/uploads/appcast.xml"),
        .init(bundleID: "com.hegenberg.bettertouchtool", name: "BetterTouchTool", address: "https://updates.folivora.ai/appcast_manual.xml"),
        .init(bundleID: "com.nonstrict.bezel-direct", name: "Bezel", address: "https://download.nonstrict.eu/bezel/appcast.xml"),
        .init(bundleID: "edu.ucsd.cs.mmccrack.bibdesk", name: "BibDesk", address: "https://bibdesk.sourceforge.io/bibdesk.xml"),
        .init(bundleID: "net.blip.macos", name: "Blip", address: "https://f000.backblazeb2.com/file/push-mac/appcast.xml"),
        .init(bundleID: "com.asiafu.bloom", name: "Bloom", address: "https://bloomapp.club/downloads/bloom/appcast.xml"),
        .init(bundleID: "com.brettterpstra.bunch", name: "Bunch", address: "https://cdn3.brettterpstra.com/updates/bunch/appcast.xml"),
        .init(bundleID: "net.domzilla.caffeine", name: "Caffeine", address: "https://dr-caffeine-mac.s3.amazonaws.com/appcast.xml"),
        .init(bundleID: "com.reincubate.macos.cam", name: "Camo Studio", address: "https://uds.reincubate.com/release-notes/camo/?format=sparkle"),
        .init(bundleID: "com.flexibits.cardhop.mac", name: "Cardhop", address: "https://flexibits.com/cardhop/appcast.php"),
        .init(bundleID: "com.chimehq.edit", name: "Chime", address: "https://updates.chimehq.com/com.chimehq.Edit/release/appcast.xml"),
        .init(bundleID: "com.anthropic.aibo.macos", name: "Claude Duet", address: "https://downloads.claude.ai/claude-duet/mac/appcast.xml", minimumOS: "26", requiresAppleSilicon: true),
        .init(bundleID: "com.antiless.cleanclip.mac", name: "CleanClip", address: "https://cleanclip.cc/appcast.xml"),
        .init(bundleID: "com.macpaw.cleanmymac5", name: "CleanMyMac", address: "https://updates.cleanmymac.com/com.macpaw.cleanmymac5/updates.xml", edition: 5),
        .init(bundleID: "codes.rambo.cleanupbuddy", name: "CleanupBuddy", address: "https://sparkle.cleanupbuddy.app/appcast.xml"),
        .init(bundleID: "com.lowtechguys.cling", name: "Cling", address: "https://files.lowtechguys.com/cling/appcast.xml"),
        .init(bundleID: "com.clipy-app.clipy", name: "Clipy", address: "https://clipy-app.com/appcast.xml"),
        .init(bundleID: "coing.clockifydesktop", name: "Clockify Desktop", address: "https://clockify.me/downloads/appcast.xml"),
        .init(bundleID: "com.lowtechguys.clop", name: "Clop", address: "https://files.lowtechguys.com/clop/appcast.xml"),
        .init(bundleID: "com.eltima.cloudmounter", name: "CloudMounter", address: "https://cdn.electronic.us/products/cloudmounter/mac/update/settings.xml"),
        .init(bundleID: "com.coconut-flavour.coconutbattery", name: "coconutBattery", address: "https://coconut-flavour.com/updates/coconutBattery_4.xml", edition: 4),
        .init(bundleID: "com.krill.coderunner", name: "CodeRunner", address: "https://coderunnerapp.com/appcast.xml"),
        .init(bundleID: "com.steipete.codexbar", name: "CodexBar", address: "https://raw.githubusercontent.com/steipete/CodexBar/main/appcast.xml"),
        .init(bundleID: "com.koolesache.colorsnapper2", name: "ColorSnapper2", address: "https://cs2-appcast.s3.amazonaws.com/appcast.xml"),
        .init(bundleID: "com.eltima.cmd1", name: "Commander One", address: "https://cdn.electronic.us/products/commander/mac/update/settings.xml"),
        .init(bundleID: "ch.sudo.cyberduck", name: "Cyberduck", address: "https://version.cyberduck.io/changelog.rss"),
        .init(bundleID: "com.daisydiskapp.daisydiskstandalone", name: "DaisyDisk", address: "https://daisydiskapp.com/downloads/appcastFeed.php"),
        .init(bundleID: "com.kapeli.dashdoc", name: "Dash", address: "https://kapeli.com/Dash.xml"),
        .init(bundleID: "teleportlabs.com.dayflow", name: "Dayflow", address: "https://jerryzliu.github.io/Dayflow/appcast.xml"),
        .init(bundleID: "com.tinyapp.dbngin", name: "DBngin", address: "https://dbngin.com/osx/version.xml"),
        .init(bundleID: "com.unsignedinteger.deckset-paddle", name: "Deckset", address: "https://dl.decksetapp.com/appcast.xml"),
        .init(bundleID: "com.solotuna.devknife", name: "DevKnife", address: "https://files.solotuna.com/devknife/appcast.xml"),
        .init(bundleID: "com.devon-technologies.sphereexpress", name: "DEVONsphere Express", address: "https://api.devontechnologies.com/2/apps/sparkle/sparkle.php?id=900000028"),
        .init(bundleID: "tonyapp.devutils", name: "DevUtils", address: "https://devutils.com/archives/appcast.xml"),
        .init(bundleID: "company.thebrowser.dia", name: "Dia", address: "https://releases.diabrowser.com/BoostBrowser-updates.xml", requiresAppleSilicon: true),
        .init(bundleID: "io.dictionaries.dictionaries", name: "Dictionaries", address: "https://dictionaries.io/updates/mac/v2/appcast"),
        .init(bundleID: "com.cleverfiles.diskdrill", name: "Disk Drill", address: "https://www.cleverfiles.com/releases/auto-update/dd-newestr.xml"),
        .init(bundleID: "com.hachipoo.dockside", name: "Dockside", address: "https://prajwalsd.github.io/Dockside/releases/appcast.xml"),
        .init(bundleID: "com.macplus-software.com.dockview-2", name: "DockView 2", address: "https://macplus-software.com/downloads/DockView%202.xml"),
        .init(bundleID: "com.cdyer.doughnut", name: "Doughnut", address: "https://raw.githubusercontent.com/dyerc/Doughnut/master/appcast.xml"),
        .init(bundleID: "com.charliemonroe.downie-4", name: "Downie 4", address: "https://software.charliemonroe.net/trial/downie/v4/updates.xml", edition: 4),
        .init(bundleID: "com.duckduckgo.macos.browser", name: "DuckDuckGo", address: "https://staticcdn.duckduckgo.com/macos-desktop-browser/appcast2.xml"),
        .init(bundleID: "com.kairos.duetmac", name: "duet", address: "https://updater.duetdownload.com/dd/sparkle.xml"),
        .init(bundleID: "com.izual.easydict", name: "Easydict", address: "https://raw.githubusercontent.com/tisfeng/Easydict/main/appcast.xml"),
        .init(bundleID: "com.elgato.capturedeviceutility", name: "Elgato Capture Device Utility", address: "https://gc-updates.elgato.com/mac/ecdu-update/feed.xml"),
        .init(bundleID: "com.eltima.elmediaplayer", name: "Elmedia Player", address: "https://cdn.electronic.us/products/elmedia/mac/update/settings.xml"),
        .init(bundleID: "com.chocoford.excalidraw", name: "ExcalidrawZ", address: "https://excalidrawz.chocoford.com/downloads/appcast.xml"),
        .init(bundleID: "dignicy.extradock", name: "extraDock", address: "https://raw.githubusercontent.com/AppitStudio/extra-dock-updates/refs/heads/main/appcast.xml"),
        .init(bundleID: "org.tempel.findanyfile", name: "Find Any File", address: "https://findanyfile.app/appcast2.php", edition: 2),
        .init(bundleID: "com.finetuneapp.finetune", name: "FineTune", address: "https://raw.githubusercontent.com/ronitsingh10/FineTune/main/appcast.xml", minimumOS: "15"),
        .init(bundleID: "org.herf.flux", name: "Flux", address: "https://justgetflux.com/mac/macflux.xml"),
        .init(bundleID: "com.focusrite.control", name: "Focusrite Control 2", address: "https://releases.focusrite.com/com.focusrite.focusrite-control/release/focusrite-control.release.mac.xml"),
        .init(bundleID: "com.eltima.folx3", name: "Folx", address: "https://cdn.electronic.us/products/folx/mac/update/settings.xml"),
        .init(bundleID: "fm.overcast.forecast-encoder", name: "Forecast", address: "https://overcast.fm/appcast/Forecast.xml"),
        .init(bundleID: "com.danpristupov.fork", name: "Fork", address: "https://fork.dev/update/feed-stable.xml"),
        .init(bundleID: "com.binarynights.forklift", name: "ForkLift", address: "https://updates.binarynights.com/ForkLift/update.xml"),
        .init(bundleID: "com.tristan.fsmonitor", name: "FSMonitor", address: "https://fsmonitor.com/FSMonitor/Archives/appcast2.xml"),
        .init(bundleID: "com.primatelabs.parkdale", name: "Geekbench 7", address: "https://www.primatelabs.com/appcast/geekbench7.xml", minimumOS: "15", edition: 7),
        .init(bundleID: "com.gifox.gifox2", name: "Gifox", address: "https://d1fqctmfkpkkcg.cloudfront.net/gifox/appcast.xml", edition: 2),
        .init(bundleID: "com.github.copilotforxcode", name: "GitHub Copilot for Xcode", address: "https://githubcopilotide.z13.web.core.windows.net/appcast.xml"),
        .init(bundleID: "co.gitup.mac", name: "GitUp", address: "https://raw.githubusercontent.com/git-up/GitUp/master/appcasts/stable/appcast.xml"),
        .init(bundleID: "fr.handbrake.handbrake", name: "HandBrake", address: "https://handbrake.fr/appcast.arm64.xml", intelAddress: "https://handbrake.fr/appcast.x86_64.xml"),
        .init(bundleID: "com.pointum.hazeover", name: "HazeOver", address: "https://hazeover.com/updates.xml"),
        .init(bundleID: "com.ridiculousfish.hexfiend", name: "Hex Fiend", address: "https://raw.githubusercontent.com/hexfiend/HexFiend/master/app/appcast.xml"),
        .init(bundleID: "com.superultra.homerow", name: "Homerow", address: "https://www.homerow.app/appcast.xml"),
        .init(bundleID: "com.netsoft.hubstaff", name: "Hubstaff", address: "https://app.hubstaff.com/appcast.xml"),
        .init(bundleID: "com.knollsoft.hyperkey", name: "Hyperkey", address: "https://hyperkey.app/downloads/updates.xml"),
        .init(bundleID: "com.jordanbaird.ice", name: "Ice", address: "https://jordanbaird.github.io/ice-releases/appcast.xml"),
        .init(bundleID: "com.colliderli.iina", name: "IINA", address: "https://www.iina.io/appcast.xml"),
        .init(bundleID: "net.pornel.imageoptim", name: "ImageOptim", address: "https://imageoptim.com/appcast.xml"),
        .init(bundleID: "com.digidna.imazing3mac", name: "iMazing", address: "https://downloads.imazing.com/com.DigiDNA.iMazing3Mac.xml", edition: 3),
        .init(bundleID: "com.digidna.imazingheicconvertermac", name: "iMazing Converter", address: "https://downloads.imazing.com/com.DigiDNA.iMazingConverterMac.xml"),
        .init(bundleID: "com.digidna.imazingprofileeditormac", name: "iMazing Profile Editor", address: "https://downloads.imazing.com/com.DigiDNA.iMazingProfileEditorMac.xml"),
        .init(bundleID: "com.runjuu.input-source-pro", name: "Input Source Pro", address: "https://inputsource.pro/stable/appcast.xml"),
        .init(bundleID: "com.lowtechguys.istherenet", name: "IsThereNet", address: "https://files.lowtechguys.com/istherenet/appcast.xml"),
        .init(bundleID: "com.p5sys.jump.mac.viewer.web", name: "Jump Desktop", address: "https://mirror.jumpdesktop.com/downloads/viewer/jdmac-web-appcast.xml"),
        .init(bundleID: "org.pqrs.karabiner-elements.settings", name: "Karabiner-Elements", address: "https://appcast.pqrs.org/karabiner-elements-appcast.xml"),
        .init(bundleID: "info.marcel-dierkes.keepingyouawake", name: "KeepingYouAwake", address: "https://newmarcel.github.io/KeepingYouAwake/appcast.xml"),
        .init(bundleID: "com.hegenberg.keyboardcleantool", name: "KeyboardCleanTool", address: "https://updates.folivora.ai/keyboardcleantool.xml"),
        .init(bundleID: "io.github.keycastr", name: "KeyCastr", address: "https://keycastr.github.io/appcast.xml"),
        .init(bundleID: "com.0804team.keyclu", name: "KeyClu", address: "https://sergii.tatarenkov.name/apps/keyclu/appcast.xml"),
        .init(bundleID: "org.ladybird.ladybird", name: "Ladybird", address: "https://download.ladybird.org/macos/appcast.xml", requiresAppleSilicon: true),
        .init(bundleID: "com.heavylightapps.lasso", name: "Lasso", address: "https://f003.backblazeb2.com/file/lasso-app/appcast.xml"),
        .init(bundleID: "com.lastpass.lastpassmacdesktop", name: "LastPass", address: "https://download.cloud.lastpass.com/mac/AppCast.xml"),
        .init(bundleID: "com.max-langer.latest", name: "Latest", address: "https://max.codes/latest/update.xml"),
        .init(bundleID: "com.soma-zone.launchcontrol", name: "LaunchControl", address: "https://www.soma-zone.com/LaunchControl/a/appcast-update-2.xml", edition: 2),
        .init(bundleID: "com.lujjjh.linearmouse", name: "LinearMouse", address: "https://linearmouse.app/appcast.xml"),
        .init(bundleID: "fyi.lunar.lunar", name: "Lunar", address: "https://files.lunar.fyi/appcast2.xml"),
        .init(bundleID: "com.nuebling.mac-mouse-fix", name: "Mac Mouse Fix", address: "https://raw.githubusercontent.com/noah-nuebling/mac-mouse-fix/update-feed/appcast.xml"),
        .init(bundleID: "com.smi-inc.instantview", name: "macOS InstantView", address: "https://www.siliconmotion.com/downloads/InstantView/Mac/MacAppupdate.V4.xml", minimumOS: "12"),
        .init(bundleID: "com.sarensx.macpacker", name: "MacPacker", address: "https://macpacker-releases.s3.amazonaws.com/appcast.xml"),
        .init(bundleID: "com.sw33tlie.macshot.macshot", name: "macshot", address: "https://raw.githubusercontent.com/sw33tLie/macshot/main/appcast.xml"),
        .init(bundleID: "com.mactrackerapp.mactracker", name: "Mactracker", address: "https://update.mactracker.ca/appcast-b.xml"),
        .init(bundleID: "com.goodsnooze.macwhisper", name: "MacWhisper", address: "https://macwhisper-site.vercel.app/appcast.xml", minimumOS: "15"),
        .init(bundleID: "com.brettterpstra.marked", name: "Marked", address: "https://updates.markedapp.com/updates/marked3.xml"),
        .init(bundleID: "org.yanex.marta", name: "Marta", address: "https://updates.marta.sh/release/appcast.xml"),
        .init(bundleID: "com.timeapp.devlpmp.timely-mac-tracker", name: "Memory", address: "https://memorymacapp.s3.amazonaws.com/sparkle.xml"),
        .init(bundleID: "com.fabriceleyne.menubarstats", name: "MenuBar Stats", address: "https://www.seense.com/menubarstats/updateapp/appcast.xml"),
        .init(bundleID: "com.tw93.miaoyan", name: "MiaoYan", address: "https://miaoyan.app/appcast.xml"),
        .init(bundleID: "com.mimecast.mimecast-mail", name: "Mimecast", address: "https://updates-us.mimecast.com/update/descriptor/msm/latest"),
        .init(bundleID: "com.mimestream.mimestream", name: "Mimestream", address: "https://mimestream.com/appcast.xml"),
        .init(bundleID: "app.mindmac.macos", name: "MindMac", address: "https://mindmacapp.github.io/appcast.xml"),
        .init(bundleID: "com.motionvfx.minstaller", name: "mInstaller", address: "https://s3.motionvfx.com/mvfxpublic/mInstaller/sparkle/appcast.xml"),
        .init(bundleID: "com.tw93.moleapp", name: "Mole", address: "https://mole.fit/appcast.xml"),
        .init(bundleID: "com.moneymoney-app.retail", name: "MoneyMoney", address: "https://service.moneymoney-app.com/1/Appcast.xml"),
        .init(bundleID: "com.manytricks.moom", name: "Moom", address: "https://manytricks.com/moom/appcast/"),
        .init(bundleID: "com.caldis.mos", name: "Mos", address: "https://mos.caldis.me/appcast.xml"),
        .init(bundleID: "com.manytricks.namemangler", name: "Name Mangler", address: "https://manytricks.com/namemangler/appcast/"),
        .init(bundleID: "de.wfs-apps.neofinder", name: "NeoFinder", address: "https://www.wfs-apps.de/updates/neofinder-appcast-64.xml"),
        .init(bundleID: "com.etwok.netspotwifi", name: "NetSpot", address: "https://cdn.netspotapp.com/download/Mac/netspot6-appcast.xml", edition: 6),
        .init(bundleID: "com.dmitrynikolaev.numi", name: "Numi", address: "https://cdn.numi.app/appcast/updates-prod.xml"),
        .init(bundleID: "studio.fireball.oneswitch", name: "One Switch", address: "https://fireball.studio/api/release_manager/studio.fireball.OneSwitchOfficial.xml"),
        .init(bundleID: "jacklandrin.onlyswitch", name: "Only Switch", address: "https://jacklandrin.github.io/appcast.xml"),
        .init(bundleID: "com.opalcamera.opal.v2", name: "Opal Composer", address: "https://updates.opal.camera/release/appcast.xml"),
        .init(bundleID: "ideals.opendisk", name: "OpenDisk", address: "https://opendisk.app/appcast.xml"),
        .init(bundleID: "mo.darren.optimus.player.mac", name: "Optimus Player", address: "https://download.optimusplayer.com/appcast.xml"),
        .init(bundleID: "com.charlessoft.pacifist", name: "Pacifist", address: "https://www.charlessoft.com/cgi-bin/pacifist_sparkle.cgi"),
        .init(bundleID: "com.pagico.mac", name: "Pagico", address: "https://www.pagico.com/api/pagico10.macOS.xml", edition: 10, integerVersion: true),
        .init(bundleID: "io.appmakes.paletro", name: "Paletro", address: "https://appmakes.io/paletro/update.xml"),
        .init(bundleID: "com.readdle.pdfexpert-mac", name: "PDF Expert", address: "https://downloads.pdfexpert.com/pem3/release/appcast.xml"),
        .init(bundleID: "co.podzim.pdfpals", name: "PDF Pals", address: "https://pdfpals.com/sparkle/appcast.xml"),
        .init(bundleID: "com.witt-software.pdf-squeezer", name: "PDF Squeezer", address: "https://www.witt-software.com/downloads/pdfsqueezer/pdfsq4-appcast.xml", edition: 4),
        .init(bundleID: "com.charliemonroe.permute-4", name: "Permute 4", address: "https://software.charliemonroe.net/trial/permute/v4/updates.xml", minimumOS: "26", requiresAppleSilicon: true, edition: 4),
        .init(bundleID: "com.superhighfives.pika", name: "Pika", address: "https://superhighfives.com/releases/pika"),
        .init(bundleID: "com.fatcatsoftware.pledpro", name: "PlistEdit Pro", address: "https://www.fatcatsoftware.com/plisteditpro/downloads/appcast.xml"),
        .init(bundleID: "com.pilotmoon.popclip", name: "PopClip", address: "https://softwareupdate.pilotmoon.com/update/popclip/appcast.xml"),
        .init(bundleID: "at.eggerapps.postico", name: "Postico 2", address: "https://releases.eggerapps.at/postico2/appcast.xml?update_channel=2", edition: 2),
        .init(bundleID: "com.danielhooper.principle", name: "Principle", address: "https://principleformac.com/update2.xml"),
        .init(bundleID: "ch.protonvpn.mac", name: "ProtonVPN", address: "https://protonvpn.com/download/macos/updates/v5/sparkle.xml"),
        .init(bundleID: "com.proxyman.nsproxy", name: "Proxyman", address: "https://proxyman.com/osx/version.xml"),
        .init(bundleID: "org.sbarex.qlmarkdown", name: "QLMarkdown", address: "https://sbarex.github.io/QLMarkdown/appcast.xml"),
        .init(bundleID: "com.quip.desktop", name: "Quip", address: "https://api.quip.com/-/sparkle-feed?manual=0"),
        .init(bundleID: "com.colinkim.radix", name: "Radix", address: "https://tryradix.app/appcast.xml"),
        .init(bundleID: "com.luckymarmot.paw", name: "RapidAPI", address: "https://paw.cloud/api/v2/updates/appcast"),
        .init(bundleID: "com.lowtechguys.rcmd", name: "rcmd", address: "https://files.lowtechguys.com/rcmd/appcast.xml"),
        .init(bundleID: "com.lapier.recents", name: "Recents", address: "https://recentsapp.com/releases/recents-appcast.xml"),
        .init(bundleID: "com.knollsoft.hookshot", name: "Rectangle Pro", address: "https://rectangleapp.com/pro/downloads/updates.xml"),
        .init(bundleID: "com.devolutions.remotedesktopmanager", name: "Remote Desktop Manager", address: "https://cdn.devolutions.net/download/Mac/RemoteDesktopManager.xml"),
        .init(bundleID: "garden.lemon.retcon", name: "Retcon", address: "https://downloads.lemon.garden/retcon/appcast.xml"),
        .init(bundleID: "com.superlogical.rex", name: "Rex",
              address: "https://dl.superlogical.com/public/rex-app/stable-arm64/appcast.xml",
              intelAddress: "https://dl.superlogical.com/public/rex-app/stable-x86_64/appcast.xml", minimumOS: "15"),
        .init(bundleID: "com.m91michel.rewritebar", name: "RewriteBar", address: "https://rewritebar.com/app/appcast.xml"),
        .init(bundleID: "app.rive.editor", name: "Rive", address: "https://releases.rive.app/release.xml"),
        .init(bundleID: "net.matthewpalmer.rocket", name: "Rocket", address: "https://macrelease.matthewpalmer.net/distribution/appcasts/rocket.xml"),
        .init(bundleID: "com.apptorium.screenfocus-dm", name: "ScreenFocus", address: "https://www.apptorium.com/updates/screenfocus"),
        .init(bundleID: "com.pilotmoon.scroll-reverser", name: "Scroll Reverser", address: "https://softwareupdate.pilotmoon.com/update/scrollreverser/appcast.xml"),
        .init(bundleID: "org.eyebeam.selfcontrol", name: "SelfControl", address: "https://update.selfcontrolapp.com/feeds/selfcontrol"),
        .init(bundleID: "io.natethompson.shifty", name: "Shifty", address: "https://shifty.natethompson.io/ShiftyAppcast.xml"),
        .init(bundleID: "com.apptorium.sidenotes-paddle", name: "SideNotes", address: "https://www.apptorium.com/updates/sidenotes"),
        .init(bundleID: "org.sveinbjorn.sloth", name: "Sloth", address: "https://sveinbjorn.org/files/appcasts/SlothAppcast.xml"),
        .init(bundleID: "com.galambalazs.smoothscroll", name: "SmoothScroll", address: "https://updater.smoothscroll.net/mac/updater.xml"),
        .init(bundleID: "me.kopiro.soundanchor", name: "SoundAnchor", address: "https://cdn.kopiro.me/soundanchor/appcast.xml"),
        .init(bundleID: "com.torusknot.sourcetreenotmas", name: "Sourcetree", address: "https://product-downloads.atlassian.com/software/sourcetree/Appcast/SparkleAppcast.xml"),
        .init(bundleID: "app.spokenly", name: "Spokenly", address: "https://spokenly.app/appcast.xml"),
        .init(bundleID: "app.supabit.supacode", name: "supacode", address: "https://supacode.sh/download/latest/appcast.xml", minimumOS: "26"),
        .init(bundleID: "com.superduper.superwhisper", name: "superwhisper", address: "https://builds.superwhisper.com/appcast-v2.xml"),
        .init(bundleID: "com.surfshark.vpnclient.macos.direct", name: "Surfshark", address: "https://downloads.surfshark.com/macOS/stable/appcast.xml"),
        .init(bundleID: "co.highlyopinionated.swish", name: "Swish", address: "https://highlyopinionated.co/swish/appcast.xml"),
        .init(bundleID: "com.github.xor-gate.syncthing-macosx", name: "Syncthing",
              address: "https://upgrades.syncthing.net/syncthing-macos/appcast.xml"),
        .init(bundleID: "org.sbarex.sourcecodesyntaxhighlight", name: "Syntax Highlight", address: "https://sbarex.github.io/SourceCodeSyntaxHighlight/appcast.xml"),
        .init(bundleID: "com.tinyapp.tableplus", name: "TablePlus", address: "https://tableplus.com/osx/version.xml"),
        .init(bundleID: "com.tablepro", name: "TablePro", address: "https://updates.tablepro.app/appcast.xml"),
        .init(bundleID: "riccqi.tabtab", name: "TabTab", address: "https://raw.githubusercontent.com/riccqi/TabTabApp/refs/heads/main/appcast.xml"),
        .init(bundleID: "com.apptorium.teacode-dm", name: "TeaCode", address: "https://www.apptorium.com/updates/teacode"),
        .init(bundleID: "ru.keepcoder.telegram", name: "Telegram", address: "https://osx.telegram.org/updates/versions.xml"),
        .init(bundleID: "com.smileonmymac.textexpander", name: "TextExpander", address: "https://cgi.textexpander.com/appcast/TextExpander-macOS.xml"),
        .init(bundleID: "com.ticktick.task.mac", name: "TickTick", address: "https://pull.ticktick.com/mac/release_note/mac_appcast.xml"),
        .init(bundleID: "com.dejal.timeout", name: "Time Out", address: "https://dejal.net/appcast/?prod=timeout", minimumOS: "26"),
        .init(bundleID: "info.eurocomp.timing2", name: "Timing", address: "https://updates.timingapp.com/updates/timing2.xml"),
        .init(bundleID: "pl.maketheweb.topnotch", name: "TopNotch", address: "https://updates.topnotch.app/appcast.xml"),
        .init(bundleID: "com.fournova.tower3", name: "Tower", address: "https://updates.fournova.com/tower3-mac/stable/updates"),
        .init(bundleID: "com.adriangranados.transfer", name: "Transfer", address: "https://www.intuitibits.com/appcasts/transfercast.xml"),
        .init(bundleID: "com.panic.transmit", name: "Transmit", address: "https://www.panic.com/updates/update.php?appName=Transmit%205&appVersion=5", edition: 5),
        .init(bundleID: "com.brnbw.tuna", name: "Tuna", address: "https://tunaformac.com/appcast.xml", minimumOS: "15"),
        .init(bundleID: "net.tunnelblick.tunnelblick", name: "Tunnelblick", address: "https://tunnelblick.net/appcast-s.rss"),
        .init(bundleID: "app.tuple.app", name: "Tuple", address: "https://d32ifkf9k9ezcg.cloudfront.net/production/sparkle/appcast.xml", minimumOS: "15"),
        .init(bundleID: "com.criminalbird.typeface.standalone", name: "Typeface", address: "https://dcdn.typefaceapp.com/appcast.xml"),
        .init(bundleID: "abnerworks.typora", name: "Typora", address: "https://typora.io/releases/macos.xml"),
        .init(bundleID: "tracesof.uebersicht", name: "Übersicht", address: "https://raw.githubusercontent.com/felixhageloh/uebersicht/gh-pages/updates.xml.rss"),
        .init(bundleID: "org.sil.ukelele", name: "Ukelele", address: "https://software.sil.org/downloads/r/ukelele/Ukelele_appcast.xml"),
        // Without an OS version this endpoint serves the legacy build.
        .init(bundleID: "com.softwareambience.unclutter", name: "Unclutter",
              address: "https://unclutterapp.com/updates/feed/?osVersion=\(AppCompatibility.current.systemVersion)", edition: 2),
        .init(bundleID: "net.earthlingsoft.unicodechecker", name: "UnicodeChecker", address: "https://earthlingsoft.net/UnicodeChecker/appcast.xml"),
        .init(bundleID: "app.updatest.updatest", name: "Updatest", address: "https://updatest.app/download/appcast.xml", minimumOS: "15"),
        .init(bundleID: "co.180g.vellum", name: "Vellum", address: "https://get.180g.co/updates/vellum/"),
        .init(bundleID: "com.qvacua.vimr", name: "VimR", address: "https://raw.githubusercontent.com/qvacua/vimr/refs/heads/master/appcast.xml"),
        .init(bundleID: "com.viscosityvpn.viscosity", name: "Viscosity", address: "https://swupdate.sparklabs.com/appcast/mac/release/viscosity/"),
        .init(bundleID: "com.visualdiffer", name: "VisualDiffer", address: "https://app.visualdiffer.com/appcast.xml"),
        .init(bundleID: "com.goodsnooze.vivid", name: "Vivid", address: "https://lumen-digital.com/apps/vivid/appcast.xml"),
        .init(bundleID: "com.prakashjoshipax.voiceink", name: "VoiceInk", address: "https://beingpax.github.io/VoiceInk/appcast.xml", minimumOS: "15"),
        .init(bundleID: "com.tencent.xinwechat", name: "WeChat", address: "https://dldir1.qq.com/weixin/mac/mac-release.xml"),
        .init(bundleID: "io.gechr.whichspace", name: "WhichSpace", address: "https://raw.githubusercontent.com/gechr/WhichSpace/updates/appcast.xml"),
        .init(bundleID: "com.seewillow.willowmac", name: "Willow Voice", address: "https://liulawrence45.github.io/stt-sparkle-update/appcast.xml"),
        .init(bundleID: "cools.wins.main", name: "Wins", address: "https://wins.cool/update/appcast.xml"),
        .init(bundleID: "com.xcodesorg.xcodesapp", name: "Xcodes", address: "https://www.xcodes.app/appcast.xml", minimumOS: "14.6"),
        .init(bundleID: "au.com.moso.xmplify", name: "Xmplify", address: "https://xmplifyapp.com/appcast.xml"),
        .init(bundleID: "org.xquartz.x11", name: "XQuartz", address: "https://www.xquartz.org/releases/sparkle-r1/release.xml"),
        .init(bundleID: "uk.co.wearecocoon.yt-music", name: "YT Music", address: "https://raw.githubusercontent.com/steve228uk/YouTube-Music/master/Appcast.xml"),
        .init(bundleID: "com.linebreak.cloudappmacosx", name: "Zight", address: "https://share.zight.com/api/v4/clients/mac/current-version"),
    ] + reviewedStandaloneFeeds
}

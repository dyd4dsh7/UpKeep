import Foundation

/// Public stable Mac manifests. The installed app's own update configuration
/// always wins. Even when a version is found, installation stays with the app.
struct PublicElectronRelease: Hashable, Sendable {
    private enum Builds: Hashable, Sendable {
        case named                  // Universal ZIP or archives labelled for each CPU
        case shared                 // One Mac package for both architectures
        case untaggedIntel          // Unmarked Intel ZIP alongside an explicit ARM build
        case appleSilicon
        case separate(intel: String)
    }

    let name: String
    let bundleID: String
    private let address: String
    private let builds: Builds
    private let archive: String?
    private let minimumOS: String?
    private let edition: Int?

    private init(_ name: String, _ bundleID: String, _ address: String, _ builds: Builds = .named,
                 archive: String? = nil, minimumOS: String? = nil, edition: Int? = nil) {
        self.name = name
        self.bundleID = bundleID
        self.address = address
        self.builds = builds
        self.archive = archive
        self.minimumOS = minimumOS
        self.edition = edition
    }

    static let supported = all.filter { $0.supports(intel: !AppArchitectureInspector.isAppleSilicon) }
    static let channels = Dictionary(uniqueKeysWithValues: all.map { ($0.bundleID, $0) })

    var hostedOnGitHub: Bool { address.hasPrefix("https://github.com/") }

    private func supports(intel: Bool) -> Bool {
        (!intel || builds != .appleSilicon) && AppCompatibility.current.permits(minimum: minimumOS)
    }

    func matches(filename: String, version: String, intel: Bool) -> Bool {
        filename == name + ".app" && supports(intel: intel) && releaseVersion(version) != nil
    }

    private func releaseVersion(_ version: String) -> VendorRelease? {
        // These stable channels append a numeric package build. Other apps
        // can use the same suffix for prereleases.
        if ["com.nvidia.nvidia-sync", "com.overwolf.curseforge", "vernier.graphicalanalysis",
            "vernier.instrumentalanalysis", "vernier.spectralanalysis"].contains(bundleID),
           let match = version.wholeMatch(of: /([0-9]+\.[0-9]+\.[0-9]+)-([0-9]+)/) {
            return VendorRelease(version: String(match.1), build: String(match.2))
        }
        if bundleID == "io.pitch.pitch-macos",
           let match = version.wholeMatch(of: /([0-9]+\.[0-9]+\.[0-9]+)-stable\.([0-9]+)/) {
            return VendorRelease(version: String(match.1), build: String(match.2))
        }
        guard version.wholeMatch(of: /[0-9]+(?:\.[0-9]+){1,4}/) != nil,
              edition.map({ version.hasPrefix("\($0).") }) ?? true else { return nil }
        return VendorRelease(version: version, build: nil)
    }

    func address(intel: Bool) -> String {
        if intel, case let .separate(intelAddress) = builds { return intelAddress }
        return address
    }

    func release(intel: Bool) async throws -> VendorRelease? {
        let unavailable = UpdateSourceError.malformedData("\(name) did not list a compatible stable Mac release.")
        guard let url = URL(string: address(intel: intel)), url.scheme == "https",
              supports(intel: intel) else { throw unavailable }
        let data = try await ElectronUpdateFeed.manifestData(from: url)
        let version: String
        let filenames: [String]
        if url.pathExtension == "json" {
            // Squirrel.Mac publishes history as well as the active release.
            let manifest = try JSONDecoder().decode(SquirrelManifest.self, from: data)
            version = manifest.currentRelease
            filenames = manifest.releases.compactMap { item in
                guard item.version == version, item.updateTo.version == version,
                      let archive = URL(string: item.updateTo.url), archive.scheme == "https"
                else { return nil }
                return archive.lastPathComponent
            }
        } else {
            guard let yaml = String(data: data, encoding: .utf8),
                  ElectronUpdateFeed.topLevelValue(named: "version", in: yaml) != nil else { throw unavailable }
            // Leave phased and segmented rollouts to the built-in updater.
            guard let offered = ElectronUpdateFeed.version(fromManifest: yaml),
                  !yaml.split(whereSeparator: \.isNewline).contains(where: { $0.hasPrefix("rollout:") })
            else { return nil }
            version = offered
            filenames = macFilenames(in: yaml, version: version)
        }
        guard let release = releaseVersion(version), supports(version, filenames: filenames, intel: intel)
        else { throw unavailable }
        return release
    }

    private func macFilenames(in manifest: String, version: String) -> [String] {
        let lines = manifest.split(whereSeparator: \.isNewline)
        let keys = lines.indices.filter { lines[$0].hasPrefix("files:") }
        guard let start = keys.first else {
            // Older manifests only have a path. Require the publisher's
            // exact Mac path, including the current release number.
            let expected: String
            switch bundleID {
            case "com.tradingview.tradingviewapp.desktop": expected = "../../\(version)/darwin/TradingView.zip"
            case "com.ricoh.thetasphericalviewer": expected = "RICOH THETA.\(version).app.zip"
            default: return []
            }
            let paths = lines.filter { $0.hasPrefix("path:") }
            return paths.count == 1 && paths.first == "path: \(expected)" ? [(expected as NSString).lastPathComponent] : []
        }
        guard keys.count == 1, lines[start].dropFirst(6).allSatisfy(\.isWhitespace) else { return [] }
        // Accept indented and flush sequences. A URL can follow the hash
        // or size in an item. Ignore nested keys and any later YAML fields.
        let files = lines[(start + 1)...].prefix { $0.hasPrefix(" ") || $0.hasPrefix("- ") || $0.hasPrefix("#") }
        var indentation: Int?
        var names: [String] = []
        for index in files.indices {
            let line = files[index]
            let spaces = line.prefix(while: { $0 == " " }).count
            var field = line.dropFirst(spaces)
            if field.hasPrefix("- ") {
                if indentation == nil { indentation = spaces }
                guard indentation == spaces else { continue }
                field = field.dropFirst(2)
            } else {
                guard let indentation, spaces == indentation + 2 else { continue }
            }
            guard field.hasPrefix("url: ") else { continue }
            var value = String(field.dropFirst(5))
            if value == ">-" {
                // Apidog folds long URLs at spaces in the archive name.
                let folded = files[(index + 1)...].prefix { $0.prefix(while: { $0 == " " }).count > spaces + 2 }
                guard (1...4).contains(folded.count) else { continue }
                value = folded.map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
            }
            let path = value.trimmingCharacters(in: CharacterSet(charactersIn: "'\" "))
                .prefix { $0 != "?" && $0 != "#" }
            // NVIDIA doesn't put the release number in the filename.
            if bundleID == "com.nvidia.nvidia-sync", path != "\(version)/NVIDIA-Sync.zip" { continue }
            guard !path.hasSuffix("/"), let file = path.split(separator: "/").last,
                  let decoded = file.removingPercentEncoding, !decoded.contains("/") else { continue }
            names.append(decoded)
        }
        return names
    }

    /// Only inspect archive names. No URL from a feed is opened or downloaded.
    private func supports(_ version: String, filenames: [String], intel: Bool) -> Bool {
        if bundleID == "io.pitch.pitch-macos" {
            return filenames.contains {
                guard let match = $0.wholeMatch(of: /Pitch-([0-9]+\.[0-9]+\.[0-9]+-stable\.[0-9]+)-ci[0-9]+-mac\.zip/)
                else { return false }
                return match.1 == version
            }
        }
        // Pin the exact Mac filename for fixed archive names and DMG-only feeds.
        if let archive {
            let expected = archive.replacingOccurrences(of: "{arch}", with: intel ? "x64" : "arm64")
                .replacingOccurrences(of: "{version}", with: version)
            return filenames.contains(expected)
        }
        var untagged = false
        var arm = false
        for filename in filenames where filename.hasSuffix(".zip") {
            let name = filename.lowercased()
            let stem = name.dropLast(name.hasSuffix(".mac.zip") ? 8 : 4)
            let parts = stem.split(whereSeparator: { "-_ +".contains($0) })
            guard parts.contains(where: { $0 == version || $0 == "v" + version }),
                  !parts.contains(where: { ["win", "win32", "linux", "beta", "alpha", "nightly", "preview"].contains($0) })
            else { continue }
            if parts.contains("universal") { return true }
            if parts.contains("arm64") {
                if !intel { return true }
                arm = true
            } else if parts.contains("x64") || parts.contains("amd64") || name.contains("x86_64") {
                if intel { return true }
            } else {
                untagged = true
            }
        }
        guard untagged else { return false }
        switch builds {
        case .named: return false
        case .untaggedIntel: return intel && arm
        case .separate, .appleSilicon, .shared: return true
        }
    }

    private struct SquirrelManifest: Decodable {
        let currentRelease: String
        let releases: [Release]
        struct Release: Decodable {
            let version: String
            let updateTo: Update
        }
        struct Update: Decodable { let version, url: String }
    }

    // Confirmed against publisher manifests and the corresponding Homebrew
    // cask app targets, bundle identifiers and Mac artifacts. Names are exact.
    private static let all: [Self] = [
        .init("AbleSet", "org.leolabs.ableset", "https://s3.amazonaws.com/download.ableset.app/mac-arm64/latest-mac.yml", .separate(intel: "https://s3.amazonaws.com/download.ableset.app/mac/latest-mac.yml")),
        .init("AdvancedRestClient", "com.mulesoft.arc", "https://github.com/advanced-rest-client/arc-electron/releases/latest/download/latest-mac.yml", .shared, archive: "arc-macos.zip"),
        .init("AFFiNE", "pro.affine.app", "https://github.com/toeverything/AFFiNE/releases/latest/download/latest-mac.yml"),
        .init("Agent Orchestrator", "dev.agent-orchestrator.desktop", "https://github.com/OrchestratorInc/agent-orchestrator/releases/latest/download/latest-mac.yml"),
        .init("airi", "ai.moeru.airi", "https://github.com/moeru-ai/airi/releases/latest/download/latest-arm64-mac.yml", .appleSilicon),
        .init("All-in-One Messenger", "im.allinone.messenger", "https://all-in-one-messenger.ams3.digitaloceanspaces.com/latest-mac.yml", archive: "All-in-One Messenger-{version}-universal-mac.zip"),
        .init("Alma", "com.yetone.alma", "https://updates.alma.now/latest-mac.yml"),
        .init("Altar AI", "com.electron.altar-app", "https://altar-prototype.sgp1.cdn.digitaloceanspaces.com/latest/latest-mac.yml", .appleSilicon),
        .init("Amie", "so.amie.electron-app", "https://github.com/amieso/electron-releases/releases/latest/download/latest-mac.yml", .untaggedIntel, edition: 261216),
        .init("Anchor Wallet", "com.greymass.anchordesktop.release", "https://github.com/greymass/anchor/releases/latest/download/latest-mac.yml"),
        .init("Anydo", "com.anydo.mac", "https://electron-app.any.do/latest-mac.yml"),
        .init("Anytype", "com.anytype.anytype", "https://anytype-release.fra1.cdn.digitaloceanspaces.com/latest-mac.yml"),
        .init("Apidog", "com.apidog.app", "https://api.apidog.com/api/v1/configs/client-updates/latest/mac-arm64/latest-mac.yml", .separate(intel: "https://api.apidog.com/api/v1/configs/client-updates/latest/mac/latest-mac.yml")),
        .init("Apidog Europe", "com.apidog.eu.app", "https://api.eu.apidog.com/api/v1/configs/client-updates/latest/mac-arm64/latest-mac.yml", .separate(intel: "https://api.eu.apidog.com/api/v1/configs/client-updates/latest/mac/latest-mac.yml")),
        .init("Aqua Voice", "com.electron.aqua-voice", "https://aqua-desktop-builds.s3.amazonaws.com/aqua-voice-updates/darwin/arm64/RELEASES.json", .separate(intel: "https://aqua-desktop-builds.s3.amazonaws.com/aqua-voice-updates/darwin/x64/RELEASES.json"), archive: "Aqua Voice-darwin-{arch}-{version}.zip"),
        .init("Asana", "com.electron.asana", "https://desktop-downloads.asana.com/darwin_arm64/prod/RELEASES.json", .separate(intel: "https://desktop-downloads.asana.com/darwin_x64/prod/RELEASES.json")),
        .init("Astrofox", "io.astrofox.app", "https://github.com/astrofox-io/astrofox/releases/latest/download/latest-mac.yml", archive: "Astrofox-mac-{arch}.zip"),
        .init("atemOSC", "dev.steffey.atemosc", "https://atemosc.com/download/latest-mac.yml", .untaggedIntel),
        .init("Audius", "co.audius.app", "https://download.audius.co/latest-mac.yml", .appleSilicon),
        .init("Auto-Tune Central", "com.antares.autotunecentral", "https://antares.sfo2.digitaloceanspaces.com/auto-tune-central/auto-update/mac/latest-mac.yml"),
        .init("Badlion Client", "net.badlion.client", "https://client-updates.badlion.net/latest-mac.yml", .untaggedIntel),
        .init("Banana Cake Pop", "com.chillicream.bananacakepop", "https://download.chillicream.com/bananacakepop/latest-mac.yml"),
        .init("Beekeeper Studio", "io.beekeeperstudio.desktop", "https://github.com/beekeeper-studio/beekeeper-studio/releases/latest/download/latest-mac.yml", .untaggedIntel),
        .init("Binance", "com.binance.binancedesktop", "https://ftp.binance.com/electron-desktop/mac/production/latest-mac.yml"),
        .init("Biscuit", "com.eatbiscult.biscult", "https://github.com/agata/dl.biscuit/releases/latest/download/latest-mac.yml", .untaggedIntel, edition: 2),
        .init("Blockbench", "blockbench", "https://github.com/JannisX11/blockbench/releases/latest/download/latest-mac.yml"),
        .init("Brain.fm", "com.electron.brain.fm", "https://storage.googleapis.com/brainfm-desktop-app-v1/production/brain.fm/darwin/arm64/RELEASES.json", .separate(intel: "https://storage.googleapis.com/brainfm-desktop-app-v1/production/brain.fm/darwin/x64/RELEASES.json")),
        .init("BreakTimer", "com.tomjwatson.breaktimer", "https://github.com/tom-james-watson/breaktimer-app/releases/latest/download/latest-mac.yml", .shared, archive: "BreakTimer.zip"),
        .init("Buckets", "com.github.buckets.application", "https://github.com/buckets/application/releases/latest/download/latest-arm64-mac.yml", .separate(intel: "https://github.com/buckets/application/releases/latest/download/latest-amd64-mac.yml"), edition: 0),
        .init("Cacher", "net.penguinlabs.cacher", "https://cacher-download.nyc3.digitaloceanspaces.com/latest-mac.yml"),
        .init("Canva", "com.canva.canvadesktop", "https://desktop-release.canva.com/latest-mac.yml"),
        .init("Capacities", "io.capacities.app", "https://2vks4.upcloudobjects.com/capacities-desktop-app/latest-mac.yml", .untaggedIntel),
        .init("Capy", "ai.capy.desktop", "https://downloads.capy.ai/stable/latest-mac.yml"),
        .init("Cardo Update", "com.cardo.fwupdater", "https://update.cardosystems.com/cardo-app/latest-mac.yml", .shared),
        .init("CashNotify", "com.baguetteengineering.cashnotify", "https://github.com/BaguetteEngineering/download.cashnotify.com/releases/latest/download/latest-mac.yml", edition: 3),
        .init("Cate", "com.cate.app", "https://github.com/0-AI-UG/cate/releases/latest/download/latest-mac.yml", .untaggedIntel),
        .init("Chatbox", "xyz.chatboxapp.app", "https://download.chatboxai.app/releases/latest-mac.yml", .untaggedIntel),
        .init("ChatCut", "io.chatcut.desktop", "https://api.chatcut.io/desktop/update/global/latest-mac.yml"),
        .init("Cherry Studio", "com.kangfenmao.cherrystudio", "https://github.com/CherryHQ/cherry-studio/releases/latest/download/latest-mac.yml"),
        .init("Clarify", "com.clarify.desktop", "https://github.com/clarifyhq/desktop-app-releases/releases/latest/download/latest-mac.yml", .appleSilicon, archive: "Clarify.zip"),
        .init("claude-devtools", "com.claudecode.context", "https://github.com/matt1398/claude-devtools/releases/latest/download/latest-mac.yml"),
        .init("ClickUp", "com.clickup.desktop-app", "https://download.todesktop.com/221003ra4tebclw/latest-mac.yml"),
        .init("CloudPouch", "dev.cloudpouch.cloudpouch", "https://github.com/CloudPouch/CloudPouch.dev/releases/latest/download/latest-mac.yml", edition: 2),
        .init("CodeBurn", "org.agentseal.codeburn-desktop", "https://github.com/getagentseal/codeburn/releases/latest/download/latest-mac.yml", .untaggedIntel),
        .init("ColaMD", "ai.marswave.colamd", "https://github.com/marswaveai/ColaMD/releases/latest/download/latest-mac.yml"),
        .init("Comfy Desktop", "com.todesktop.241012ess7yxs0e", "https://download.todesktop.com/241130tqe9q3y/latest-mac.yml", .appleSilicon),
        .init("CoScreen", "org.coscreen.coscreen", "https://update.coscreen.org/stable-mac.yml"),
        .init("Cue", "ai.manus.agents", "https://download.cue.im/latest-mac.yml", .appleSilicon),
        .init("CurseForge", "com.overwolf.curseforge", "https://curseforge.overwolf.com/electron/mac/latest-mac.yml", archive: "CurseForge-{version}-universal-mac.zip"),
        .init("DataScienceStudio", "com.dataiku.datasciencestudio", "https://cdn.downloads.dataiku.com/public/launcher/macos/latest-mac.yml", .appleSilicon),
        .init("DB Pro", "com.dbpro.app", "https://releases.dbpro.app/macos-arm64/latest-mac.yml", .separate(intel: "https://releases.dbpro.app/macos-x64/latest-mac.yml")),
        .init("DeepChat", "com.wefonk.deepchat", "https://github.com/ThinkInAIXYZ/deepchat/releases/latest/download/latest-mac.yml"),
        .init("DeskTime", "com.desktime.desktime", "https://desktime.com/storage/updates/electro-builder-auto-updater/stable/latest-mac.yml", .untaggedIntel),
        .init("DevKinsta", "org.kinsta.devkinsta", "https://devkinsta-updates.s3.amazonaws.com/latest-mac.yml"),
        .init("Dex", "com.todesktop.201210b49whoa4k", "https://download.todesktop.com/201210b49whoa4k/latest-mac.yml"),
        .init("Diversion Desktop", "com.todesktop.240506tnendbebc", "https://download.todesktop.com/240506tnendbebc/latest-mac.yml"),
        .init("EasyDevo", "dev.strrl.easydevo", "https://github.com/boring-design/easydevo-distro/releases/latest/download/latest-mac.yml", .shared, edition: 0),
        .init("Ellipsus", "com.ellipsus.app", "https://desktop-releases.ellipsus.com/production/darwin/arm64/squirrel/RELEASES.json", .separate(intel: "https://desktop-releases.ellipsus.com/production/darwin/x64/squirrel/RELEASES.json")),
        .init("Empoche", "com.empoche.app", "https://empoche-desktop.s3.amazonaws.com/latest-mac.yml", .shared),
        .init("equibop", "org.equicord.equibop", "https://github.com/Equicord/Equibop/releases/latest/download/latest-mac.yml"),
        .init("eve-online", "com.ccpgames.eve-online-launcher", "https://launcher.ccpgames.com/eve-online/release/darwin/universal/latest.json"),
        .init("Fabric", "com.todesktop.220930m1ahpjvoh", "https://download.todesktop.com/220930m1ahpjvoh/latest-mac.yml"),
        .init("Fastmail", "com.fastmail.mac.fastmail", "https://dl.fastmailcdn.com/desktop/production/mac/arm64/latest-mac.yml", .separate(intel: "https://dl.fastmailcdn.com/desktop/production/mac/x64/latest-mac.yml")),
        .init("Ferdium", "com.ferdium.ferdium-app", "https://github.com/ferdium/ferdium-app/releases/latest/download/latest-mac.yml"),
        .init("Festnetz-Check", "com.zafaco.breitbandmessung", "https://download.breitbandmessung.de/bbm/latest-mac.yml", .shared),
        .init("Filen", "io.filen.desktop", "https://cdn.filen.io/@filen/desktop/release/latest/latest-mac.yml", archive: "Filen_mac_{arch}.zip"),
        .init("Fing", "com.fing.app", "https://get.fing.com/fing-desktop-releases/mac/latest-mac.yml", .appleSilicon, archive: "Fing-{version}-mac.zip"),
        .init("Fitbit OS Simulator", "com.fitbit.os.simulator", "https://simulator-updates.fitbit.com/stable-mac.yml", .shared),
        .init("FlyEnv", "phpstudy.xpfme.com", "https://github.com/xpf0000/FlyEnv/releases/latest/download/latest-mac-arm64.yml", .separate(intel: "https://github.com/xpf0000/FlyEnv/releases/latest/download/latest-mac.yml")),
        .init("focusatwill", "com.focusatwill.desktop", "https://faw-desktop.s3.amazonaws.com/latest-mac.yml"),
        .init("Folo", "is.follow", "https://github.com/RSSNext/Folo/releases/latest/download/latest-mac.yml"),
        .init("FontBase", "com.dominiklevitsky.fontbase", "https://releases.fontba.se/mac/latest-mac.yml", .shared),
        .init("Foxglove", "dev.foxglove.studio", "https://get.foxglove.dev/desktop/latest/stable-mac.yml"),
        .init("Frame0", "com.electron.frame0", "https://files.frame0.app/releases/darwin/arm64/RELEASES.json", .separate(intel: "https://files.frame0.app/releases/darwin/x64/RELEASES.json")),
        .init("Franz", "com.meetfranz.franz", "https://github.com/meetfranz/franz-6/releases/latest/download/latest-mac.yml", .untaggedIntel),
        .init("FreeLLMAPI", "com.freellmapi.desktop", "https://github.com/tashfeenahmed/freellmapi/releases/latest/download/latest-mac.yml"),
        .init("FreeShow", "app.freeshow", "https://github.com/ChurchApps/FreeShow/releases/latest/download/latest-mac.yml"),
        .init("FreeYourMusic", "com.freeyourmusic.app", "https://s3.nl-ams.scw.cloud/fym-app-production/latest-mac.yml"),
        .init("Gather", "com.gather.gather", "https://github.com/gathertown/gather-town-desktop-releases/releases/latest/download/latest-mac.yml", edition: 1),
        .init("Gitify", "com.electron.gitify", "https://github.com/gitify-app/gitify/releases/latest/download/latest-mac.yml"),
        .init("Glean", "com.glean.desktop", "https://storage.googleapis.com/glean-downloads/glean-desktop-app/latest-mac.yml"),
        .init("GoPanda2", "pandanet.gopanda", "https://pandanet-igs.com/gopanda2/download/latest-mac.yml", .shared, edition: 2),
        .init("Granola", "com.granola.app", "https://api.granola.ai/v1/check-for-update/latest-mac.yml"),
        .init("Groove OmniDialer", "com.electron.dialer", "https://groove-dialer.s3.us-west-2.amazonaws.com/electron/latest-mac.yml"),
        .init("HAMRS Pro", "app.hamrs.pro", "https://hamrs-dist.s3.amazonaws.com/latest-mac.yml"),
        .init("Harvest", "com.getharvest.harvestxapp", "https://downloads.harvestfiles.com/harvest-desktop/darwin/universal/RELEASES.json"),
        .init("HELO", "de.beyondco.helo", "https://helo.fra1.digitaloceanspaces.com/helo/latest-mac.yml", .untaggedIntel),
        .init("Heptabase", "app.projectmeta.projectmeta", "https://github.com/heptameta/project-meta/releases/latest/download/latest-mac.yml", .untaggedIntel, edition: 1),
        .init("Heroic", "com.electron.heroic", "https://github.com/Heroic-Games-Launcher/HeroicGamesLauncher/releases/latest/download/latest-mac.yml"),
        .init("HEY", "com.hey.app.desktop", "https://hey.com/desktop/latest-mac.yml", .untaggedIntel),
        .init("Heynote", "com.heynote.app", "https://github.com/heyman/heynote/releases/latest/download/latest-mac.yml"),
        .init("Highlight", "tv.medal.highlight", "https://cdn.highlightai.com/releases/darwin/arm64/latest-mac.yml", .separate(intel: "https://cdn.highlightai.com/releases/darwin/x64/latest-mac.yml")),
        .init("Hive", "com.hive.app", "https://github.com/morapelker/hive/releases/latest/download/latest-mac.yml", .untaggedIntel),
        .init("Icon Shelf", "com.iconshelf.app", "https://github.com/Icon-Shelf/icon-shelf/releases/latest/download/latest-mac.yml", .untaggedIntel),
        .init("IDAGIO", "com.idagio.desktop", "https://dl.idagio.com/latest-mac.yml", .shared),
        .init("Image Optimizer", "com.antonreshetov.image-optimizer", "https://github.com/antonreshetov/image-optimizer/releases/latest/download/latest-mac.yml"),
        .init("Inkdrop", "info.pkpk.inkdrop", "https://dist.inkdrop.app/releases/latest-mac.yml"),
        .init("input", "it.focusense.input-app", "https://github.com/worklouder/input-releases/releases/latest/download/latest-mac.yml", .untaggedIntel, edition: 1),
        .init("Invoker", "de.beyondco.invoker", "https://invokerdev.fra1.digitaloceanspaces.com/invoker/latest-mac.yml", .untaggedIntel),
        .init("IPFS Desktop", "io.ipfs.desktop", "https://github.com/ipfs/ipfs-desktop/releases/latest/download/latest-mac.yml", .shared),
        .init("IPTVnator", "com.fourgray.iptvnator", "https://github.com/4gray/iptvnator/releases/latest/download/latest-mac.yml"),
        .init("iSlide", "com.islide.islidetools", "https://static.islide.cc/site/product/package/dmg/latest-mac.yml", .shared),
        .init("Jitsi Meet", "org.jitsi.jitsi-meet", "https://github.com/jitsi/jitsi-meet-electron/releases/latest/download/latest-mac.yml", .shared, archive: "jitsi-meet.zip"),
        .init("JLCONE", "com.jlcpcb.www", "https://rs.jlcone.com/static/APP/app_version/latest-mac.yml"),
        .init("JumpCloud Password Manager", "com.jumpcloud.pwm.desktop.live", "https://cdn.pwm.jumpcloud.com/DA/release/arm64/latest-mac.yml", .separate(intel: "https://cdn.pwm.jumpcloud.com/DA/release/latest-mac.yml")),
        .init("Kap", "com.wulkano.kap", "https://github.com/wulkano/Kap/releases/latest/download/latest-mac.yml", .untaggedIntel),
        .init("Kettu", "sh.kettu.app", "https://github.com/KettuAI/Kettu/releases/latest/download/latest-mac.yml"),
        .init("KeyCombiner", "com.keycombiner.app", "https://keycombiner.com/download/latest-mac.yml"),
        .init("KiroCrew", "com.amazon.kiro.crew", "https://updates.crew.kiro.dev/feed/stable/latest-mac.yml", archive: "KiroCrew.zip"),
        .init("kMeet", "com.infomaniak.meet", "https://download.storage5.infomaniak.com/meet/latest-mac.yml", .shared),
        .init("kogiQA", "com.atagon.kogi.app", "https://updater.kogiqa.com/release/latest-mac.yml", .appleSilicon),
        .init("KopiaUI", "io.kopia.ui", "https://github.com/kopia/kopia/releases/latest/download/latest-mac.yml", .untaggedIntel),
        .init("Label LIVE", "com.semireg.labellive", "https://s3.amazonaws.com/labellive.semireg.com/latest-mac.yml", .shared),
        .init("Layout Department", "com.anemone.layout-department", "https://downloads.layoutdepartment.com/latest-mac.yml"),
        .init("Leapp", "com.leapp.app", "https://asset.noovolari.com/latest/latest-mac.yml", .appleSilicon),
        .init("Ledger Wallet", "com.ledger.live", "https://download.live.ledger.com/latest-mac.yml", .shared),
        .init("Littlebird", "com.genos.littlebird", "https://downloads.littlebird.ai/arm64/latest-mac.yml", .appleSilicon),
        .init("Locu", "app.locu", "https://locu.sfo2.digitaloceanspaces.com/latest-mac.yml", .untaggedIntel),
        .init("Lody", "ai.lody.desktop", "https://updates.lody.ai/production/latest-mac.yml"),
        .init("Logseq", "com.logseq.logseq", "https://github.com/logseq/logseq/releases/latest/download/latest-arm64-mac.yml", .separate(intel: "https://github.com/logseq/logseq/releases/latest/download/latest-x64-mac.yml")),
        .init("Longbridge Pro", "global.longbridge.app.desktop", "https://download.wbrks.com/longbridge-desktop/prod/latest-mac.yml"),
        .init("LTX Desktop", "com.lightricks.ltx-desktop", "https://github.com/Lightricks/LTX-Desktop/releases/latest/download/latest-mac.yml", .appleSilicon, archive: "LTX-Desktop-arm64.zip"),
        .init("LycheeSlicer", "com.mango3d.lychee", "https://mango-lychee.nyc3.digitaloceanspaces.com/latest-mac.yml", .shared),
        .init("Manus Studio", "im.manus.desktop", "https://download.manus.im/latest-mac.yml", .appleSilicon),
        .init("Marvin", "com.amazingmarvin.marvindesktop", "https://amarm.s3.amazonaws.com/latest-mac.yml", .separate(intel: "https://amazingmarvin.s3.amazonaws.com/latest-mac.yml")),
        .init("Mathcha Notebook", "mathcha.com.mathnotebook", "https://notebook-downloads.mathcha.io/public/latest-mac.yml", .untaggedIntel),
        .init("Mem", "org.memlabs.mem", "https://storage.googleapis.com/mem-desktop-stable-releases/latest-mac.yml", .shared),
        .init("Meridiem", "com.electron.meridiem", "https://storage.googleapis.com/markwhen_binaries/Meridiem/darwin/arm64/RELEASES.json", .appleSilicon),
        .init("Mesh", "com.clay.mac", "https://assets.me.sh/mesh-desktop/mac/latest-mac.yml"),
        .init("Meta VR Developer Hub", "com.oculus.odh", "https://www.oculus.com/electron-updates/mqdh/latest-mac.yml", .shared, archive: "Meta Quest Developer Hub-{version}.zip"),
        .init("Milanote", "com.milanote.app", "https://milanote-app-releases.s3.amazonaws.com/latest-mac.yml", .shared),
        .init("Missive", "com.missiveapp.osx", "https://missiveapp.com/update/stable/latest-mac.yml", .shared),
        .init("Mochi", "com.msteedman.mochi", "https://download.mochi.cards/releases/latest-mac.yml", .untaggedIntel),
        .init("MoneyManager", "com.realbyteapps.moneymanagerpc", "https://download.realbyteapps.com/latest-mac.yml"),
        .init("Morgen", "com.todesktop.210203cqcj00tw1", "https://download.todesktop.com/210203cqcj00tw1/latest-mac.yml"),
        .init("Motionik", "com.motionik.screenrecorder", "https://assets.motionik.com/releases/latest-mac.yml", archive: "Motionik-{version}-{arch}.zip"),
        .init("Motrix", "app.motrix.native", "https://github.com/agalwood/Motrix/releases/latest/download/latest-mac.yml"),
        .init("MURAL", "co.mural.macos", "https://download.mural.co/mac-app/latest-mac.yml", .shared),
        .init("Nani", "jp.kiok.nani", "https://nani-desktop.kiok.jp/artifacts/latest-mac.yml", .appleSilicon),
        .init("Nanoleaf Desktop", "me.nanoleaf.desktop-app", "https://desktop-app-prod-3.s3.us-west-2.amazonaws.com/latest-mac.yml", .untaggedIntel),
        .init("Native Access", "com.native-instruments.nativeaccess2", "https://na-update.native-instruments.com/arm64/latest-mac.yml", .separate(intel: "https://na-update.native-instruments.com/latest-mac.yml"), archive: "Native-Access-{arch}-mac-latest.zip"),
        .init("Navigraph Charts", "com.navigraph.charts.desktop", "https://download.navigraph.com/software/charts/mac/latest-mac.yml", .shared),
        .init("NethLink", "com.nethesis.nethlink.app", "https://github.com/NethServer/nethlink/releases/latest/download/latest-mac.yml", .appleSilicon, archive: "nethlink-{version}-arm64.dmg"),
        .init("Netron", "com.lutzroeder.netron", "https://github.com/lutzroeder/netron/releases/latest/download/latest-mac.yml", .shared),
        .init("Nimbalyst", "com.nimbalyst.electron", "https://github.com/nimbalyst/nimbalyst/releases/latest/download/latest-mac.yml", archive: "Nimbalyst-macOS-{arch}.zip", edition: 0),
        .init("nodeterm", "com.nodeterm.app", "https://github.com/eneskirca/nodeterm/releases/latest/download/latest-mac.yml", .untaggedIntel),
        .init("NordPass", "com.nordsec.nordpass", "https://downloads.npass.app/mac/arm/latest-mac.yml", .separate(intel: "https://downloads.npass.app/mac/latest-mac.yml"), archive: "NordPass.zip"),
        .init("NoSQL Workbench", "com.dynamodb.workbench", "https://nosql-workbench.s3.amazonaws.com/latest-mac.yml", archive: "NoSQL Workbench-mac-{arch}-{version}.zip"),
        .init("Notesnook", "org.streetwriters.notesnook", "https://notesnook.com/api/v1/releases/darwin/latest/latest-mac.yml", archive: "notesnook_mac_{arch}.zip"),
        .init("Notion Calendar", "com.cron.electron", "https://calendar-desktop-release.notion-static.com/latest-mac.yml"),
        .init("Notion Mail", "notion.mail.id", "https://mail-desktop-release.notion-static.com/notion-mail-arm64-mac.yml", .separate(intel: "https://mail-desktop-release.notion-static.com/notion-mail-latest-mac.yml")),
        .init("Numara", "com.numara.app", "https://github.com/bornova/numara-calculator/releases/latest/download/latest-mac.yml"),
        .init("NVIDIA Sync", "com.nvidia.nvidia-sync", "https://workbench.download.nvidia.com/stable/nvidia-sync/stable-mac.yml", archive: "NVIDIA-Sync.zip", minimumOS: "13"),
        .init("Omnigent", "ai.omnigent.desktop", "https://omnigent.ai/_desktop/updates/latest-mac.yml"),
        .init("OP.GG", "desktop.op.gg", "https://desktop-patch.op.gg/update/general/latest-mac.yml"),
        .init("Open WebUI", "com.openwebui.desktop", "https://github.com/open-webui/desktop/releases/latest/download/latest-mac.yml", archive: "open-webui-{arch}-mac.zip"),
        .init("Open-Science", "com.aipoch.open-science", "https://github.com/aipoch/open-science/releases/latest/download/arm64-mac.yml", .separate(intel: "https://github.com/aipoch/open-science/releases/latest/download/x64-mac.yml")),
        .init("OpenChamber", "dev.openchamber.desktop", "https://github.com/openchamber/openchamber/releases/latest/download/latest-mac.yml"),
        .init("OpenWhispr", "com.gizmolabs.openwhispr", "https://github.com/OpenWhispr/openwhispr/releases/latest/download/latest-arm64-mac.yml", .separate(intel: "https://github.com/OpenWhispr/openwhispr/releases/latest/download/latest-x64-mac.yml")),
        .init("OpenWork", "com.differentai.openwork", "https://github.com/different-ai/openwork/releases/latest/download/latest-mac.yml"),
        .init("ossapp", "xyz.tea.gui", "https://gui.pkgx.dev/release/latest-mac.yml", .untaggedIntel),
        .init("Outerbase Studio", "com.outerbase.studio", "https://github.com/outerbase/studio-desktop/releases/latest/download/latest-mac.yml", .shared),
        .init("Outline", "com.generaloutline.outline", "https://download.todesktop.com/2211128hgkdcltv/latest-mac.yml"),
        .init("Overflow", "io.overflow.mac.app", "https://prod-overflow-release-server.s3.amazonaws.com/packages/updates/osx_64/d37e5a83f1842cf59085310d43389b17dc73069b/latest-mac.yml", .shared, archive: "Overflow-{version}.zip", edition: 3),
        .init("OwlOCR", "jonluca-decaro.owlocr", "https://owlocr.com/updates/mac/latest-mac.yml", archive: "OwlOCR-{version}-universal.zip", edition: 7),
        .init("p2p.kiwi", "kiwi.p2p.desktop", "https://github.com/dont-be-evil-company/p2p.kiwi/releases/latest/download/latest-mac.yml", .shared, archive: "p2p-kiwi_universal.zip"),
        .init("Paper", "com.todesktop.2601167vjw8xe", "https://download.todesktop.com/2601167vjw8xe/latest-mac.yml", .appleSilicon),
        .init("Paperpile", "com.paperpile.paperpile", "https://paperpile-desktop.s3.amazonaws.com/production/latest-mac.yml", .untaggedIntel),
        .init("Paradev", "com.superset.desktop", "https://github.com/ParadevAI/Paradev/releases/latest/download/latest-mac.yml", .untaggedIntel),
        .init("Parallel Code", "com.parallel-code.app", "https://github.com/johannesjo/parallel-code/releases/latest/download/latest-mac.yml"),
        .init("ParseHub", "com.parsehub.client", "https://parsehub.com/static/client/latest-mac.yml", .shared),
        .init("Paseo", "sh.paseo.desktop", "https://github.com/getpaseo/paseo/releases/latest/download/latest-mac.yml"),
        .init("Pen", "dev.pencil.desktop", "https://github.com/highagency/pen-desktop-releases/releases/latest/download/latest-mac.yml"),
        .init("PicList", "com.kuingsmile.piclist", "https://release.piclist.cn/latest/latest-mac.yml"),
        .init("Pile", "pile.un.ms", "https://github.com/UdaraJay/Pile/releases/latest/download/latest-mac.yml", .untaggedIntel),
        .init("Pitch", "io.pitch.pitch-macos", "https://desktop-app-builds.pitch.com/latest-mac.yml", minimumOS: "13"),
        .init("PLaMo翻訳", "com.pfn.plamo-translation", "https://storage.googleapis.com/plamo-translate-web-downloads-prd/desktop/latest-mac.yml", .appleSilicon),
        .init("Plane", "com.todesktop.2405288gp0ar3qc", "https://download.todesktop.com/260130r75i625/latest-mac.yml"),
        .init("Plaud", "ai.plaud.desktop.plaud", "https://plaud-web-download-prod.s3.amazonaws.com/desktop/v1/latest-mac.yml", .untaggedIntel),
        .init("Pomatez", "com.roldanjr.pomatez", "https://github.com/zidoro/pomatez/releases/latest/download/latest-mac.yml"),
        .init("PopSQL", "org.electron.popsql", "https://popsql-releases.s3.amazonaws.com/mac/latest-mac.yml", .untaggedIntel),
        .init("Pretzel", "rocks.pretzel", "https://download.pretzel.rocks/latest-mac.yml"),
        .init("Productive", "io.productive", "https://download.productive.io/desktop/electron/latest-mac.yml", .untaggedIntel),
        .init("Qoder", "com.qoder.app", "https://download.qoder.com/qoder-app/releases/latest-mac.yml", .appleSilicon, archive: "Qoder-mac-arm64.zip"),
        .init("Qoder CN", "com.qodercn.app", "https://static.qoder.com.cn/qoder-app/releases/latest-mac.yml", .appleSilicon, archive: "Qoder-CN-mac-arm64.zip"),
        .init("Quo", "ca.illusive.openphone", "https://s3-us-west-2.amazonaws.com/download.openphone.co/latest-mac.yml"),
        .init("Radar", "com.syncwithtech.radar", "https://getradar.co/latest-mac.yml"),
        .init("Raindrop.io", "io.raindrop.macapp", "https://github.com/raindropio/desktop/releases/latest/download/latest-mac.yml"),
        .init("Rambox", "com.rambox", "https://github.com/ramboxapp/download/releases/latest/download/latest-mac.yml", .shared),
        .init("Raven Reader", "app.ravenreader", "https://github.com/mrgodhani/raven-reader/releases/latest/download/latest-mac.yml"),
        .init("Rayon", "com.electron.rayon", "https://rayon-electron.s3.eu-west-3.amazonaws.com/rayon-electron/rayon-electron/latest-mac.yml"),
        // Redis Insight 3 retains the V2 bundle identifier.
        .init("Redis Insight", "org.redislabs.redisinsight-v2", "https://s3.amazonaws.com/redisinsight.download/public/upgrades-v3/latest-mac.yml", archive: "Redis-Insight-mac-{arch}.zip", edition: 3),
        .init("Renamer", "com.incrediblebee.renamer", "https://github.com/incbee/renamer-7-releases/releases/latest/download/latest-mac.yml", minimumOS: "15", edition: 7),
        .init("Replit", "com.electron.replit", "https://desktop-updates.replit.com/desktop-app/updates/stable/darwin/arm64/latest-mac.yml", .appleSilicon),
        .init("ResponsivelyApp", "app.responsively", "https://github.com/responsively-org/responsively-app-releases/releases/latest/download/latest-mac.yml", .untaggedIntel),
        .init("RICOH THETA", "com.ricoh.thetasphericalviewer", "https://theta360-statics.s3.amazonaws.com/app/viewer/SphericalViewerUpdate/latest-mac.yml", .shared, archive: "RICOH THETA.{version}.app.zip"),
        .init("Roam Research", "com.roam-research.desktop-app", "https://roam-electron-deploy.s3.amazonaws.com/latest-mac.yml", .untaggedIntel),
        .init("Rocket.Chat", "chat.rocket", "https://github.com/RocketChat/Rocket.Chat.Electron/releases/latest/download/latest-mac.yml", .shared),
        .init("RunJS", "me.lukehaas.runjs", "https://github.com/lukehaas/RunJS/releases/latest/download/latest-mac.yml", edition: 4),
        .init("Runway", "com.runwayai.runway", "https://runway-releases.s3.amazonaws.com/latest-mac.yml", .shared),
        .init("Sable", "moe.sable.client", "https://git.sable.moe/SableClient/sable-next/releases/download/latest/latest-mac.yml", .appleSilicon),
        .init("satyrn", "com.satyrn.app", "https://satyrn-updates.s3.amazonaws.com/latest-mac.yml", .untaggedIntel),
        .init("Sculptor", "com.electron.sculptor", "https://imbue-sculptor-releases.s3.us-west-2.amazonaws.com/sculptor/zip/darwin/arm64/latest-mac.yml", .separate(intel: "https://imbue-sculptor-releases.s3.us-west-2.amazonaws.com/sculptor/zip/darwin/x64/latest-mac.yml")),
        .init("Session", "com.loki-project.messenger-desktop", "https://github.com/session-foundation/session-desktop/releases/latest/download/latest-mac.yml"),
        .init("Shadow PC", "com.electron.shadow", "https://update.shadow.tech/launcher/prod/mac/arm64/latest-mac.yml", .separate(intel: "https://update.shadow.tech/launcher/prod/mac/x64/latest-mac.yml")),
        .init("Shadow", "com.taperlabs.shadow", "https://cdn.shadow.do/releases/mac/latest/latest-mac.yml", .appleSilicon),
        .init("Shortwave", "com.electron.shortwave", "https://storage.googleapis.com/shortwave-downloads/desktop_app/darwin/universal/RELEASES.json"),
        .init("Singlebox", "com.webcatalog.singlebox2", "https://cdn-2.webcatalog.io/singlebox2/latest-mac.yml"),
        .init("sipgate", "com.sipgate.desktop", "https://s3-eu-central-1.amazonaws.com/desktop.download.sipgate.com/latest-mac.yml", .shared),
        .init("Slite", "com.slite.desktop", "https://download.todesktop.com/20062929x31pwfi/latest-mac.yml"),
        .init("Snapmaker Luban", "com.snapmaker.luban", "https://github.com/Snapmaker/Luban/releases/latest/download/latest-mac.yml"),
        .init("Softube Central", "org.softube.com.softubecentral", "https://softubestorage.b-cdn.net/softubecentraldata/softubecentral/latest-mac.yml", archive: "Softube Central-{version}-universal-mac.zip"),
        .init("solidtime", "io.solidtime.desktop", "https://github.com/solidtime-io/solidtime-desktop/releases/latest/download/latest-arm64-mac.yml", .separate(intel: "https://github.com/solidtime-io/solidtime-desktop/releases/latest/download/latest-x64-mac.yml")),
        .init("Spectrolite", "com.electron.spectrolite", "https://d398dq9v5f85fz.cloudfront.net/latest-mac.yml"),
        .init("Spline", "com.design.spline", "https://ejtmihpcmqboccdhutyk.supabase.co/storage/v1/object/public/desktop-releases/latest-mac.yml"),
        .init("Standard Notes", "org.standardnotes.standardnotes", "https://github.com/standardnotes/app/releases/latest/download/latest-mac.yml"),
        .init("StarUML", "io.staruml.staruml", "https://update.staruml.io/releases-v6/latest-mac.yml", .untaggedIntel, edition: 6),
        .init("Strawberry", "com.mirror-browser", "https://strawberrybucket.com/latest-mac.yml"),
        .init("Sunsama", "com.sunsama.native-app", "https://download.todesktop.com/2003096gmmnl0g1/latest-mac.yml"),
        .init("Supaterm", "com.supaterm.desktop", "https://github.com/supabitapp/supaterm/releases/latest/download/latest-mac.yml"),
        .init("Super Productivity", "com.super-productivity.app", "https://github.com/super-productivity/super-productivity/releases/latest/download/latest-mac.yml", .shared, archive: "superProductivity-universal.dmg"),
        .init("Superhuman Docs", "com.superhuman.codaapp.desktop", "https://docs-desktop.superhuman.com/releases/latest-mac.yml"),
        .init("Superhuman", "com.superhuman.electron", "https://storage.googleapis.com/download.superhuman.com/supertron-update/latest-mac.yml", .untaggedIntel),
        .init("Switchbar", "com.webcatalog.switchbar", "https://cdn-2.webcatalog.io/switchbar/latest-mac.yml"),
        .init("Tabby", "org.tabby", "https://github.com/Eugeny/tabby/releases/latest/download/latest-arm64-mac.yml", .separate(intel: "https://github.com/Eugeny/tabby/releases/latest/download/latest-x86_64-mac.yml")),
        .init("Tamery", "com.wannabespace.tamery", "https://download.todesktop.com/2610172p48e2t/latest-mac.yml"),
        .init("Tandem", "tandem.app", "https://download.todesktop.com/200527auaqaacsy/latest-mac.yml"),
        .init("Texpile", "com.texpile.desktop", "https://dl.texpile.com/latest-mac.yml", .shared),
        .init("TheiaIDE", "eclipse.theia", "https://download.eclipse.org/theia/ide/latest/macos-arm/latest-mac.yml", .separate(intel: "https://download.eclipse.org/theia/ide/latest/macos/latest-mac.yml")),
        .init("ThoughtDAG", "io.github.chenxiachan.thoughtdag", "https://github.com/chenxiachan/thoughtdag/releases/latest/download/latest-mac.yml", .untaggedIntel),
        .init("Threat-Dragon-ng", "org.owasp.threatdragon", "https://github.com/OWASP/threat-dragon/releases/latest/download/latest-mac.yml", .untaggedIntel),
        .init("Tight Studio", "tight.studio", "https://downloads.tight.studio/latest-mac.yml", .appleSilicon, archive: "TightStudio.zip"),
        .init("TimeScribe", "de.amplussoftware.timescribe", "https://github.com/WINBIGFOX/TimeScribe/releases/latest/download/latest-mac.yml"),
        .init("Tinkerwell", "de.beyondco.tinkerwell", "https://download.tinkerwell.app/tinkerwell/latest-mac.yml", .untaggedIntel),
        .init("Tint", "de.beyondco.tint", "https://assets.beyondco.de/tint/latest-mac.yml", .shared),
        .init("tldv", "io.tldv.desktop", "https://releases.tldv.io/latest-mac.yml", .untaggedIntel),
        .init("Todoist", "com.todoist.mac.todoist", "https://electron-dl.todoist.com/mac/latest-mac.yml"),
        .init("todometer", "co.cassidoo.todometer", "https://github.com/cassidoo/todometer/releases/latest/download/latest-mac.yml", .appleSilicon),
        .init("Token Monitor", "com.javis.tokenmonitor", "https://github.com/Javis603/token-monitor/releases/latest/download/latest-mac.yml"),
        .init("TradingView", "com.tradingview.tradingviewapp.desktop", "https://tvd-packages.tradingview.com/stable/latest/darwin/stable-mac.yml", .shared, archive: "TradingView.zip"),
        .init("Trezor Suite", "io.trezor.trezorsuite", "https://data.trezor.io/suite/releases/desktop/latest/latest-mac.yml"),
        .init("TuneIn", "com.tunein.desktop", "https://gemini-desktop-prod.s3.amazonaws.com/release/latest-mac.yml"),
        .init("Tuta Mail", "de.tutao.tutanota", "https://app.tuta.com/desktop/latest-mac.yml", archive: "tutanota-desktop-mac.zip"),
        .init("Tutti", "sh.tutti.desktop", "https://github.com/tutti-os/tutti/releases/latest/download/latest-mac.yml"),
        .init("Twist", "com.twistapp.mac-sparkle.twist", "https://downloads.twist.com/mac/latest-mac.yml", .shared),
        .init("Twobird", "com.gingerlabs.bagel", "https://dl.twobird.com/latest-mac.yml", archive: "Twobird-{arch}.zip"),
        .init("Typefully", "com.todesktop.2304250k2av6yux", "https://download.todesktop.com/2304250k2av6yux/latest-mac.yml"),
        .init("Typeless", "now.typeless.desktop", "https://typeless-static.com/desktop-release/arm64-mac.yml", .separate(intel: "https://typeless-static.com/desktop-release/latest-mac.yml")),
        .init("U.GG", "com.electron.u.gg", "https://static.bigbrain.gg/electron-app-lol/latest-mac.yml", .shared),
        .init("UHK Agent", "com.ultimategadgetlabs.agent", "https://github.com/UltimateHackingKeyboard/agent/releases/latest/download/latest-mac.yml", .shared),
        .init("Unity Hub", "com.unity3d.unityhub", "https://public-cdn.cloud.unity3d.com/hub/prod/latest-mac.yml"),
        .init("Upscayl", "org.upscayl.app", "https://github.com/upscayl/upscayl/releases/latest/download/latest-mac.yml", .shared),
        .init("Vernier Graphical Analysis", "vernier.graphicalanalysis", "https://software-releases.graphicalanalysis.com/ga/mac/release/release-mac.yml", .shared, archive: "Vernier-Graphical-Analysis-{version}.zip", minimumOS: "14"),
        .init("Vernier Instrumental Analysis", "vernier.instrumentalanalysis", "https://software-releases.graphicalanalysis.com/ia/mac/release/release-mac.yml", .shared, archive: "Vernier-Instrumental-Analysis-{version}.zip"),
        .init("Vernier Spectral Analysis", "vernier.spectralanalysis", "https://software-releases.graphicalanalysis.com/sa/mac/release/release-mac.yml", .shared, archive: "Vernier-Spectral-Analysis-{version}.zip"),
        .init("vesktop", "dev.vencord.vesktop", "https://github.com/Vencord/Vesktop/releases/latest/download/latest-mac.yml"),
        .init("Vibe", "ai.mistral.lechat.desktop", "https://storage.googleapis.com/mistralai-ci-desktop-app/latest-mac.yml", .appleSilicon),
        .init("Vimcal", "com.vimcal.app", "https://vimcal-m1.s3.amazonaws.com/latest-mac.yml", .separate(intel: "https://vimcal-production.s3.amazonaws.com/latest-mac.yml")),
        .init("Voiden", "com.electron.voiden", "https://voiden-releases.s3.eu-west-1.amazonaws.com/voiden/darwin/arm64/RELEASES.json", .separate(intel: "https://voiden-releases.s3.eu-west-1.amazonaws.com/voiden/darwin/x64/RELEASES.json"), archive: "Voiden-darwin-{arch}-{version}.zip"),
        .init("Volanta", "orbx.volanta", "https://api.volanta.app/api/v1/ClientUpdate/latest-mac.yml", .shared, archive: "volanta-{version}.zip"),
        .init("Vrew", "com.voyagerx.vrew", "https://s3-ap-northeast-2.amazonaws.com/vrew-files.voyagerx.com/latest-mac.yml", .shared),
        .init("Waves Central", "com.wavesaudio.central", "https://register.waves.com/Autoupdate/Updates/ByProductId/1/latest-mac.yml", archive: "Waves Central-{version}-universal-mac.zip"),
        .init("WebCatalog", "com.webcatalog.jordan", "https://cdn-2.webcatalog.io/webcatalog/latest-mac.yml"),
        .init("Webkinz", "ganz.webkinz", "https://downloads.webkinz.com/apps/latest-mac.yml", .shared),
        .init("WeftCut", "dev.weftcut.desktop", "https://github.com/WeftCut/WeftCut/releases/latest/download/latest-mac.yml", .appleSilicon, archive: "WeftCut-mac-arm64.zip"),
        .init("Whimsical", "com.whimsical.desktop", "https://download.todesktop.com/2402209z4j37b73/latest-mac.yml"),
        .init("Wispr Flow", "com.electron.wispr-flow", "https://dl.wisprflow.com/wispr-flow/darwin/arm64/RELEASES.json", .separate(intel: "https://dl.wisprflow.com/wispr-flow/darwin/x64/RELEASES.json")),
        .init("Wootility", "com.wooting.wootility", "https://wootility-updates.ams3.digitaloceanspaces.com/wootility-mac/latest-mac.yml", .untaggedIntel),
        .init("WordPress.com", "com.automattic.wordpress", "https://github.com/Automattic/wp-desktop/releases/latest/download/latest-mac.yml"),
        .init("WorkFlowy", "com.workflowy.desktop", "https://github.com/workflowy/desktop/releases/latest/download/latest-mac.yml", .shared, archive: "WorkFlowy.zip", edition: 4),
        .init("WowUp", "io.wowup.jliddev", "https://github.com/WowUp/WowUp/releases/latest/download/latest-mac.yml", .untaggedIntel),
        .init("WowUp-CF", "io.wowupcf.jliddev", "https://github.com/WowUp/WowUp.CF/releases/latest/download/latest-mac.yml", .untaggedIntel),
        .init("Yandex Music Unofficial", "dev.juvs.yandex-music", "https://github.com/juvirez/yandex-music-app/releases/latest/download/latest-mac.yml", .untaggedIntel),
        .init("Yogurt", "so.yogurt.app", "https://github.com/FrigadeHQ/yogurt/releases/latest/download/latest-mac.yml", .appleSilicon, archive: "Yogurt-mac-arm64.zip"),
        .init("Zo", "computer.zo.desktop", "https://github.com/zocomputer/Zo/releases/latest/download/latest-mac.yml"),
        .init("Zoo Design Studio", "com.zoo.design-studio", "https://dl.zoo.dev/releases/modeling-app/latest-mac.yml"),
        .init("Zulip", "org.zulip.zulip-electron", "https://github.com/zulip/zulip-desktop/releases/latest/download/latest-mac.yml"),
        .init("哔哩哔哩", "com.bilibili.bilibilipc", "https://api.bilibili.com/x/elec-frontend/update/latest-mac.yml", .shared),
        .init("智谱清言", "com.zhipu.chatglm", "https://sfile.chatglm.cn/apk/xinyu/windows/latest-mac.yml"),
        .init("石墨文档", "com.shimo.desktop.main", "https://as.smvm.cn/panther/shimo/release/darwin/arm64/shimo-mac.yml", .separate(intel: "https://as.smvm.cn/panther/shimo/release/darwin/x64/shimo-mac.yml")),
        .init("腾讯新闻", "com.tencent.macnet", "https://h5.news.qq.com/qqnews-desk/mac-arm64/latest-mac.yml", .separate(intel: "https://h5.news.qq.com/qqnews-desk/mac-intel/latest-mac.yml")),
    ]
}

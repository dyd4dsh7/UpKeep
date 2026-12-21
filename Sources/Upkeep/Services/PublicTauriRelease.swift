import Foundation

/// Public Tauri release metadata from the app's updater configuration or
/// Homebrew livecheck. Never follow an archive URL or handle installation.
struct PublicTauriRelease: Hashable, Sendable {
    let name: String
    let bundleID: String
    private let endpoint: String
    private let appleSiliconOnly: Bool
    private let minimumOS: String?
    private let intelMinimumOS: String?

    private init(_ name: String, _ bundleID: String, _ endpoint: String,
                 appleSiliconOnly: Bool = false, minimumOS: String? = nil, intelMinimumOS: String? = nil) {
        self.name = name
        self.bundleID = bundleID
        self.endpoint = endpoint
        self.appleSiliconOnly = appleSiliconOnly
        self.minimumOS = minimumOS
        self.intelMinimumOS = intelMinimumOS
    }

    // Nightly uses the stable filename and ID and can publish the same dev
    // version for many days. Keep the dated build out of installed matching.
    static let livebookNightly = Self("Livebook Nightly", "dev.livebook.livebook",
                                      "https://github.com/livebook-dev/livebook/releases/download/nightly/latest.json")
    static let channels = Dictionary(uniqueKeysWithValues: all.map { ($0.bundleID, $0) })
    static let supported = (all + [livebookNightly]).filter { $0.supports(intel: !AppArchitectureInspector.isAppleSilicon) }
    var hostedOnGitHub: Bool { endpoint.hasPrefix("https://github.com/") }

    private func supports(intel: Bool) -> Bool {
        let minimum = intel ? intelMinimumOS ?? minimumOS : minimumOS
        return (!intel || !appleSiliconOnly) && AppCompatibility.current.permits(minimum: minimum)
    }

    func matches(filename: String, version: String, intel: Bool) -> Bool {
        self != .livebookNightly && supports(intel: intel) && filename == name + ".app"
            && version.wholeMatch(of: /[0-9]+\.[0-9]+\.[0-9]+/) != nil
    }

    func address(intel: Bool) -> String {
        endpoint.replacingOccurrences(of: "{arch}", with: intel ? "x86_64" : "aarch64")
    }

    func release(using client: VendorUpdateClient, intel: Bool) async throws -> VendorRelease {
        struct Archive: Decodable {
            let url, signature: String
        }
        struct Manifest: Decodable {
            let version, name: String?
            let platforms: [String: Archive]?
        }
        let unavailable = UpdateSourceError.malformedData("\(name) did not list a compatible release for this Mac.")
        guard supports(intel: intel) else { throw unavailable }
        let data = try await client.metadata(address(intel: intel))
        let decoder = JSONDecoder()
        let manifest = try decoder.decode(Manifest.self, from: data)
        // Clash Verge publishes the tag under "name".
        let tag = manifest.version ?? (bundleID == "io.github.clash-verge-rev.clash-verge-rev" ? manifest.name : nil)
        // Static feeds contain an OS/architecture map. A dynamic endpoint
        // already selects a single Mac architecture in the request.
        let archive: Archive
        if endpoint.contains("{arch}") {
            archive = try decoder.decode(Archive.self, from: data)
        } else {
            let platform = intel ? "darwin-x86_64" : "darwin-aarch64"
            guard let offered = manifest.platforms?[platform] else { throw unavailable }
            archive = offered
        }
        // Check that the entry describes a complete update. The publisher's
        // updater is responsible for verifying its signature and installing it.
        guard !archive.signature.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let url = URL(string: archive.url), url.scheme == "https", url.host != nil,
              url.user == nil, url.password == nil else { throw unavailable }
        if self == .livebookNightly {
            struct Publication: Decodable { let pub_date: String }
            let stamp = try decoder.decode(Publication.self, from: data).pub_date
            let arch = intel ? "x64" : "aarch64"
            guard let tag, tag.wholeMatch(of: /[0-9]+\.[0-9]+\.[0-9]+-dev/) != nil,
                  archive.url == "https://github.com/livebook-dev/livebook/releases/download/nightly/Livebook-darwin-\(arch).app.tar.gz",
                  stamp.hasSuffix("Z"),
                  (try? Date(stamp, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))) != nil
            else { throw unavailable }
            return VendorRelease(version: "\(tag) (\(stamp.prefix(10)))", build: nil)
        }
        guard let match = tag?.wholeMatch(of: /v?([0-9]+\.[0-9]+\.[0-9]+)/) else { throw unavailable }
        if bundleID == Self.livebookNightly.bundleID {
            let arch = intel ? "x64" : "aarch64"
            guard archive.url == "https://github.com/livebook-dev/livebook/releases/download/v\(match.1)/Livebook-darwin-\(arch).app.tar.gz"
            else { throw unavailable }
        }
        // A numeric manifest version can still point at a beta Mac build.
        // Only inspect the asset name. Repositories can have names like livebook-dev.
        guard !url.lastPathComponent.lowercased().contains(
            /(?:^|[-_. ])(?:alpha|beta|rc|nightly|preview|snapshot|canary)(?:[0-9]|[-_. ]|$)/
        ) else { throw unavailable }
        return VendorRelease(version: String(match.1), build: nil)
    }

    // https://v2.tauri.app/plugin/updater/
    private static let all: [Self] = [
        .init("Agentkube", "platform.agentkube.app", "https://raw.githubusercontent.com/agentkube/agentkube/release/download/agentkube-latest.json"),
        .init("AgentsView", "io.agentsview.desktop", "https://github.com/kenn-io/agentsview/releases/download/updater/latest.json"),
        .init("Aptakube", "com.aptakube.aptakube", "https://aptakube.com/api/latest", minimumOS: "11"),
        .init("Astro Editor", "is.danny.astroeditor", "https://github.com/dannysmith/astro-editor/releases/latest/download/latest.json"),
        .init("Athas", "com.code.athas", "https://github.com/athasdev/athas/releases/latest/download/latest.json"),
        .init("Atomic Chat", "chat.atomic.app", "https://github.com/AtomicBot-ai/Atomic-Chat/releases/latest/download/latest.json", appleSiliconOnly: true),
        .init("AutoClip Desktop", "com.autoclip.desktop", "https://github.com/zhouxiaoka/autoclip/releases/latest/download/latest.json", appleSiliconOnly: true),
        .init("Blood on the Clocktower Online", "com.thepandemoniuminstitute.botc.app", "https://github.com/ThePandemoniumInstitute/botc-release/releases/latest/download/latest.json"),
        .init("Cap", "so.cap.desktop", "https://cdn.crabnebula.app/update/cap/cap/darwin-{arch}/0.0.0", minimumOS: "12.3"),
        .init("Chiri", "garden.chiri.chiri", "https://github.com/chiriapp/chiri/releases/latest/download/latest.json"),
        .init("Clash Verge", "io.github.clash-verge-rev.clash-verge-rev", "https://github.com/clash-verge-rev/clash-verge-rev/releases/download/updater/update.json"),
        .init("CMTrace Open", "com.cmtrace.open", "https://github.com/adamgell/cmtraceopen/releases/latest/download/latest.json", appleSiliconOnly: true),
        .init("CodeExpander", "com.codeexpander.pro", "https://download.floweb.cn/codeexpander-latest.json"),
        .init("Codex Monitor", "com.dimillian.codexmonitor", "https://github.com/Dimillian/CodexMonitor/releases/latest/download/latest.json", appleSiliconOnly: true),
        .init("Conductor", "com.conductor.app", "https://cdn.crabnebula.app/update/melty/conductor/darwin-{arch}/latest"),
        .init("Dataflare", "app.dataflare.desktop", "https://assets.dataflare.app/release/darwin/{arch}/latest.json"),
        .init("DBCode", "io.dbcode.desktop", "https://dbcode.io/app/latest.json", appleSiliconOnly: true),
        .init("DevPod", "sh.loft.devpod", "https://github.com/loft-sh/devpod/releases/latest/download/latest.json"),
        .init("DevToolsApp", "com.meshaon.devtoolsapp", "https://github.com/me-shaon/devtools/releases/latest/download/latest.json"),
        .init("elasticvue", "com.elasticvue.app", "https://update.elasticvue.com/api/update/0.0.0/tauri/darwin/{arch}"),
        .init("ESPHome Device Builder", "io.esphome.builder", "https://github.com/esphome/esphome-desktop/releases/latest/download/latest.json"),
        .init("ethui", "dev.ethui", "https://github.com/ethui/ethui/releases/latest/download/latest.json"),
        .init("Focu", "app.focu.focu", "https://github.com/focu-app/focu-app/releases/latest/download/latest.json", appleSiliconOnly: true),
        .init("GitLight", "app.gitlight", "https://gitlight.app/version/darwin/0.0.0?arch={arch}"),
        .init("Hark", "com.harklabs.hark.mac", "https://assets.hark.com/desktop/stable/latest.json"),
        .init("Headroom", "com.extraheadroom.headroom", "https://github.com/gglucass/headroom-desktop/releases/latest/download/latest.json", appleSiliconOnly: true),
        .init("HOP", "net.golbin.hop", "https://github.com/golbin/hop/releases/latest/download/latest.json"),
        .init("iloader", "me.nabdev.iloader", "https://github.com/nab138/iloader/releases/latest/download/latest.json"),
        .init("Input0", "com.input0", "https://github.com/10xChengTu/input0/releases/latest/download/latest.json", appleSiliconOnly: true),
        .init("Jan", "jan.ai.app", "https://github.com/janhq/jan/releases/latest/download/latest.json"),
        .init("JET Pilot", "com.unxsist.jetpilot", "https://updates.jet-pilot.app/latest.json"),
        .init("KeyEcho", "app.keyecho.keyecho", "https://keyecho.app/releases/update.json"),
        .init("Keymapp", "io.zsa.keymapp", "https://cdn.crabnebula.app/update/zsa-technology-labs-inc/io-zsa-keymapp/darwin-{arch}/0.0.0", minimumOS: "10.13"),
        .init("KKTerm", "com.kkterm.app", "https://github.com/ryantsai/KKTerm/releases/latest/download/latest.json"),
        .init("Koharu", "koharu", "https://github.com/koharu-rs/koharu/releases/latest/download/latest.json", appleSiliconOnly: true, minimumOS: "26"),
        .init("Lap", "com.julyx10.lap", "https://github.com/julyx10/lap/releases/latest/download/latest.json"),
        .init("Lattice", "app.leo1oel.researchwriter", "https://github.com/lattice-writer/lattice/releases/latest/download/latest.json"),
        .init("Livebook", "dev.livebook.livebook", "https://github.com/livebook-dev/livebook/releases/latest/download/latest.json"),
        .init("MailX", "com.mailxapp.desktop", "https://github.com/GuqierMcl/MailX/releases/latest/download/latest.json"),
        .init("Markpad", "com.alecdotdev.markpad", "https://github.com/sftwrdotdev/Markpad/releases/latest/download/latest.json"),
        .init("MarkViewer", "com.markviewer.markviewer", "https://github.com/SeungbinBaik/markviewer-releases/releases/latest/download/latest.json"),
        .init("MDHero", "com.mdhero.app", "https://github.com/vaibhav-kakde-in/mdhero/releases/latest/download/latest.json", appleSiliconOnly: true),
        .init("Mirai", "com.mirai.tech.chat", "https://github.com/trymirai/uzu/releases/latest/download/latest.json", appleSiliconOnly: true, minimumOS: "27"),
        .init("Monet", "io.github.zenolab124.monet", "https://github.com/zenolab124/monet/releases/latest/download/latest.json", appleSiliconOnly: true),
        .init("Oleafly", "com.oleafly.app", "https://github.com/Oleafly/Oleafly/releases/latest/download/latest.json"),
        .init("Open Video Downloader", "com.jelleglebbeek.youtube-dl-gui", "https://github.com/jely2002/youtube-dl-gui/releases/latest/download/latest.json"),
        .init("OpenCodex", "com.opencodex.desktop", "https://github.com/lidge-jun/opencodex/releases/latest/download/latest.json"),
        .init("OpenHuman", "com.openhuman.app", "https://github.com/tinyhumansai/openhuman/releases/latest/download/latest.json"),
        .init("OpenList-Desktop", "io.github.openlistteam.openlist.desktop", "https://github.com/OpenListTeam/openlist-desktop/releases/latest/download/latest.json"),
        .init("OpenPencil", "net.dannote.open-pencil", "https://github.com/open-pencil/open-pencil/releases/latest/download/latest.json"),
        .init("OpenWorker", "com.openworker.desktop", "https://github.com/andrewyng/openworker/releases/latest/download/latest.json", appleSiliconOnly: true),
        .init("Overlayed", "com.overlayed.dev", "https://github.com/overlayeddev/overlayed/releases/latest/download/latest.json"),
        .init("OxideTerm", "com.oxideterm.app", "https://github.com/AnalyseDeCircuit/oxideterm/releases/latest/download/latest.json"),
        .init("Phoenix Code", "io.phcode", "https://updates.phcode.io/tauri/update-latest-stable-prod.json"),
        .init("Plexamp", "tv.plex.plexamp", "https://plexamp.plex.tv/desktop/tauri-update.json"),
        .init("PrivacyNotes", "app.privacynotes", "https://releases.privacynotes.app/latest.json"),
        .init("Psysonic", "dev.psysonic.player", "https://github.com/Psysonic/psysonic/releases/latest/download/latest.json"),
        .init("Read AI", "com.readai.desktop", "https://desktop.read.ai/updates/latest.json"),
        .init("Reader", "io.readwise.read", "https://github.com/readwiseio/reader-desktop-releases/releases/latest/download/latest.json"),
        .init("Readest", "com.bilingify.readest", "https://github.com/readest/readest/releases/latest/download/latest.json"),
        .init("renCal", "org.ren.rencal", "https://github.com/t4t5/rencal/releases/latest/download/latest.json", appleSiliconOnly: true),
        .init("RiverScript client", "com.riverscript.desktop", "https://downloads.riverscript.com/latest.json"),
        .init("Rivet", "com.ironcladapp.rivet", "https://github.com/Ironclad/rivet/releases/latest/download/latest.json"),
        .init("Rowel", "app.rowel.desktop", "https://github.com/fwdai/rowel/releases/latest/download/latest.json", minimumOS: "16"),
        .init("SDRmm", "dev.newspicel.sdrmm", "https://github.com/Newspicel/sdrmm/releases/latest/download/latest.json"),
        .init("Shell360", "com.nashaofu.shell360", "https://github.com/nashaofu/shell360/releases/latest/download/latest.json"),
        .init("skills-manager", "com.agentskills.desktop", "https://github.com/xingkongliang/skills-manager/releases/latest/download/latest.json"),
        .init("SmoothCSV", "com.smoothcsv.desktop", "https://github.com/kohii/smoothcsv3/releases/latest/download/latest.json"),
        .init("Stirling PDF", "stirling.pdf.dev", "https://github.com/Stirling-Tools/Stirling-PDF/releases/latest/download/latest.json"),
        .init("SwitchHosts", "net.oldj.switchhosts", "https://github.com/oldj/SwitchHosts/releases/latest/download/latest.json"),
        .init("tabularis", "com.debba.tabularis", "https://github.com/TabularisDB/tabularis/releases/latest/download/latest.json"),
        .init("Tavotto", "com.tavotto.tavotto", "https://github.com/Tavotto/Tavotto/releases/latest/download/latest.json", intelMinimumOS: "15"),
        .init("Terax", "app.crynta.terax", "https://github.com/crynta/terax-ai/releases/latest/download/latest.json"),
        .init("Textus", "com.catvinci.textus", "https://github.com/CatVinci-Studio/Textus/releases/latest/download/textus-latest.json"),
        .init("TikZ Editor", "com.tikz.editor", "https://github.com/DominikPeters/tikz-editor/releases/latest/download/latest.json"),
        .init("Tine", "page.tine.tine", "https://github.com/martinkoutecky/tine/releases/latest/download/latest.json"),
        .init("Tolaria", "club.refactoring.tolaria", "https://github.com/refactoringhq/tolaria/releases/latest/download/stable-latest.json"),
        .init("Writer", "com.writer-computer", "https://github.com/joelbqz/writer-computer/releases/latest/download/latest.json", appleSiliconOnly: true),
        .init("Yaak", "app.yaak.desktop", "https://github.com/mountain-loop/yaak/releases/latest/download/latest.json"),
        .init("Zephium", "app.zephium", "https://github.com/zephium-browser/Zephium/releases/latest/download/latest.json", appleSiliconOnly: true),
    ]
}

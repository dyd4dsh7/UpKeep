import Foundation

/// Apps whose publisher runs a public version service. Each mapping and
/// endpoint was checked against the vendor's shipped bundle or build sources.
enum VendorUpdateProduct: Hashable, Sendable {
    case jetBrains(code: String, eap: Bool = false)
    case edge(EdgeUpdateChannel)
    case zoom
    case slack
    case onePassword, onePasswordBeta
    case claude
    case dockerDesktop
    case steamClient(beta: Bool)
    case dropbox(beta: Bool), googleDrive, oneDrive(OneDriveRing)
    case discord
    case discordPTB, discordCanary, discordDevelopment
    case vsCode, vsCodeInsiders, zed, zedPreview, postman, androidStudio
    case grokBuild, antigravity, antigravityIDE
    case gitHubDesktop(beta: Bool), zen(twilight: Bool), openCode, lmStudio
    case devin(next: Bool), positron(daily: Bool), trae(china: Bool)
    case defold(DefoldInstallation.Channel)
    case electron(PublicElectronRelease)
    case tauri(PublicTauriRelease)
    case download(PublicDownloadRelease)
    case releasePage(MacReleasePage)
    case anyDesk, virtualBox, pgAdmin, compass(readonly: Bool), zotero
    case beyondCompare(edition: Int), stremio(edition: Int)
    case bbEdit(edition: Int), yojimbo, gitKraken, stabilityMatrix
    case copilotMoney, insomnia, multiViewer, rStudio, screenStudio, parallels(edition: Int)
    case codium, codiumInsiders, opera, operaAir, operaGX, operaDeveloper
    case alfred, raycast, dbeaver, obsidian, signal, signalBeta
    case sublimeText, sublimeMerge, kitty, warp, warpPreview, kiro, vlc
    case figma, notion, libreOffice, calibre, gimp, blender, godot
    case ports
    case thincast
    case microsoftAutoUpdate(MicrosoftAutoUpdateRegistration)

    /// Public Mac releases that can be looked up without a registration, a
    /// private configuration file or an installation identifier.
    private static let publicProducts: [String: Self] = [
        "com.microsoft.vscode": .vsCode, "com.microsoft.vscodeinsiders": .vsCodeInsiders,
        "com.todesktop.230313mzl4w4u92": .grokBuild, "com.google.antigravity": .antigravity,
        "com.google.antigravity-ide": .antigravityIDE,
        "com.google.drivefs": .googleDrive,
        "com.philandro.anydesk": .anyDesk, "org.virtualbox.app.virtualbox": .virtualBox,
        "org.pgadmin.pgadmin4": .pgAdmin, "org.zotero.zotero": .zotero,
        "com.axosoft.gitkraken": .gitKraken,
        "com.mongodb.compass": .compass(readonly: false), "com.mongodb.compass.readonly": .compass(readonly: true),
        "ai.opencode.desktop": .openCode, "ai.elementlabs.lmstudio": .lmStudio,
        "com.exafunction.windsurf": .devin(next: false), "com.exafunction.windsurfnext": .devin(next: true),
        "com.trae.app": .trae(china: false), "cn.trae.app": .trae(china: true),
        "com.vscodium": .codium, "com.vscodium.vscodiuminsiders": .codiumInsiders,
        "com.operasoftware.opera": .opera, "com.operasoftware.operaair": .operaAir,
        "com.operasoftware.operagx": .operaGX, "com.operasoftware.operadeveloper": .operaDeveloper,
        "com.runningwithcrayons.alfred": .alfred, "com.raycast.macos": .raycast,
        "org.jkiss.dbeaver.core.product": .dbeaver, "md.obsidian": .obsidian,
        "org.whispersystems.signal-desktop": .signal, "org.whispersystems.signal-desktop-beta": .signalBeta,
        "dev.zed.zed": .zed, "dev.zed.zed-preview": .zedPreview,
        "com.postmanlabs.mac": .postman, "com.google.android.studio": .androidStudio,
        "com.sublimetext.4": .sublimeText, "com.sublimemerge": .sublimeMerge,
        "net.kovidgoyal.kitty": .kitty, "dev.kiro.desktop": .kiro, "org.videolan.vlc": .vlc,
        "dev.warp.warp-stable": .warp, "dev.warp.warp-preview": .warpPreview,
        "com.figma.desktop": .figma, "notion.id": .notion,
        "org.libreoffice.script": .libreOffice, "net.kovidgoyal.calibre": .calibre,
        "org.gimp.gimp-3.2": .gimp, "org.gimp.gimp-3.0": .gimp,
        "org.blenderfoundation.blender": .blender, "org.godotengine.godot": .godot,
        "com.hnc.discord": .discord, "com.hnc.discordptb": .discordPTB,
        "com.hnc.discordcanary": .discordCanary, "com.hnc.discorddevelopment": .discordDevelopment,
        "us.zoom.xos": .zoom, "com.tinyspeck.slackmacgap": .slack,
        "com.1password.1password": .onePassword, "com.anthropic.claudefordesktop": .claude,
        "com.atapper.ports": .ports, "ai.lykos.stabilitymatrix": .stabilityMatrix,
        "com.copilot.production": .copilotMoney, "com.insomnia.app": .insomnia,
        "com.electron.multiviewer-for-f1": .multiViewer, "com.rstudio.desktop": .rStudio,
        "com.timpler.screenstudio": .screenStudio
    ]

    private static let bbEditEditions = [14, 15, 16]

    // Parallels uses one bundle ID for paid editions. Each has a separate
    // release feed and host requirements. https://kb.parallels.com/en/124223
    static let parallelsEditions: [Int] = {
        let mac = AppCompatibility.current
        var editions = mac.permits(minimum: "27") ? [] : [20]
        let minimum = mac.systemVersion.hasPrefix("15.") ? "15.5" : "14.7"
        if mac.permits(minimum: minimum) {
            editions.append(26)
            if mac.isAppleSilicon { editions.append(27) }
        }
        return editions
    }()

    static let publicReleases = Set(publicProducts.values)
        .union(bbEditEditions.map { Self.bbEdit(edition: $0) })
        .union(parallelsEditions.map { Self.parallels(edition: $0) })
        .union([.yojimbo, .onePasswordBeta])
        .union([.beyondCompare(edition: 4), .beyondCompare(edition: 5), .stremio(edition: 4), .stremio(edition: 5)])
        .union([.dockerDesktop, .edge(.stable), .edge(.beta), .edge(.dev), .edge(.canary), .thincast,
                .steamClient(beta: false), .steamClient(beta: true), .dropbox(beta: false), .dropbox(beta: true)])
        .union(OneDriveRing.supported.map(Self.oneDrive))
        .union([.gitHubDesktop(beta: false), .gitHubDesktop(beta: true), .zen(twilight: false), .zen(twilight: true)])
        .union([.positron(daily: false), .positron(daily: true)])
        .union(DefoldInstallation.Channel.allCases.map(Self.defold))
        .union(PublicElectronRelease.supported.map(Self.electron))
        .union(PublicTauriRelease.supported.map(Self.tauri))
        .union(PublicDownloadRelease.supported.map(Self.download))
        .union(MacReleasePage.supported.map(Self.releasePage))
        .union(MicrosoftAutoUpdateRegistration.publicReleases.map(Self.microsoftAutoUpdate))
        .union(jetBrainsProducts.values.filter {
            !["IIC", "PCC"].contains($0.code) && ($0.code != "MPS" || AppArchitectureInspector.isAppleSilicon)
        }.map { .jetBrains(code: $0.code) })
        .union(earlyAccess.values.map { .jetBrains(code: $0, eap: true) })
        .filter { $0 != .vsCodeInsiders || AppCompatibility.current.permits(minimum: "15") }
        .filter { ![.lmStudio, .stabilityMatrix].contains($0) || AppArchitectureInspector.isAppleSilicon }
        .filter { $0 != .bbEdit(edition: 16) || AppCompatibility.current.permits(minimum: "14.0.1") }
        .sorted { $0.publisherName.localizedStandardCompare($1.publisherName) == .orderedAscending }

    /// When a channel cannot be resolved, a generic catalog version could
    /// cross a release track or offer an incompatible Mac build.
    static func hasKnownChannel(for identifier: String?) -> Bool {
        guard let identifier else { return false }
        return publicProducts[identifier] != nil || PublicElectronRelease.channels[identifier] != nil
            || PublicTauriRelease.channels[identifier] != nil || PublicDownloadRelease.channels[identifier] != nil
            || MacReleasePage.channels[identifier] != nil ||
            ["com.github.githubclient", "app.zen-browser.zen", "com.microsoft.onedrive",
             "com.getdropbox.dropbox", "co.posit.positron", "com.defold.editor", "com.docker.docker",
             "com.scootersoftware.beyondcompare", "com.smartcodeltd.stremio",
             "com.barebones.bbedit", "com.barebones.yojimbo4", "com.parallels.desktop.console"].contains(identifier)
    }

    static func product(bundleIdentifier: String?, info: [String: Any] = [:]) -> VendorUpdateProduct? {
        guard let identifier = bundleIdentifier?.lowercased() else { return nil }
        if let product = jetBrainsProducts[identifier] { return .jetBrains(code: product.code) }
        if let code = earlyAccess[identifier] { return .jetBrains(code: code, eap: true) }
        if let product = publicProducts[identifier] {
            // Release, beta and nightly share a bundle ID. A nightly or
            // unrecognized build must never be redirected to the stable feed.
            if product == .onePassword, !info.isEmpty {
                guard let version = info["CFBundleShortVersionString"] as? String else { return nil }
                if Self.isOnePasswordBeta(version) { return .onePasswordBeta }
                guard version.wholeMatch(of: /8\.[0-9]+\.[0-9]+/) != nil else { return nil }
            }
            if product == .vsCodeInsiders && !AppCompatibility.current.permits(minimum: "15") { return nil }
            if [.lmStudio, .stabilityMatrix].contains(product) && !AppArchitectureInspector.isAppleSilicon { return nil }
            if [.anyDesk, .virtualBox, .pgAdmin, .zotero, .compass(readonly: true), .compass(readonly: false)].contains(product),
               let version = info["CFBundleShortVersionString"] as? String,
               version.wholeMatch(of: /[0-9]+(?:\.[0-9]+){1,3}/) == nil { return nil }
            if case .devin = product, let version = info["CFBundleShortVersionString"] as? String,
               version.wholeMatch(of: /[0-9]+\.[0-9]+\.[0-9]+(?:\+next\.[0-9a-f]+)?/) == nil { return nil }
            if case .trae = product, let version = info["CFBundleShortVersionString"] as? String,
               version.wholeMatch(of: /[0-9]+\.[0-9]+\.[0-9]{4,}/) == nil { return nil }
            if [.grokBuild, .antigravity, .antigravityIDE, .openCode, .lmStudio, .gitKraken, .stabilityMatrix,
                .insomnia, .multiViewer, .copilotMoney].contains(product),
               let version = info["CFBundleShortVersionString"] as? String,
               version.wholeMatch(of: /[0-9]+\.[0-9]+\.[0-9]+/) == nil { return nil }
            if product == .rStudio, let version = info["CFBundleShortVersionString"] as? String,
               version.wholeMatch(of: /[0-9]{4}\.[0-9]+\.[0-9]+(?:\+[0-9]+)?/) == nil { return nil }
            if product == .screenStudio, let version = info["CFBundleShortVersionString"] as? String,
               version.wholeMatch(of: /[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9]+)?/) == nil { return nil }
            return product
        }
        switch identifier {
        case "com.parallels.desktop.console":
            guard let version = info["CFBundleShortVersionString"] as? String,
                  let match = version.wholeMatch(of: /([0-9]+)\.[0-9]+\.[0-9]+(?:[.-][0-9]+)?/),
                  let edition = Int(match.1), parallelsEditions.contains(edition) else { return nil }
            return .parallels(edition: edition)
        case "com.barebones.bbedit", "com.barebones.yojimbo4":
            guard let version = info["CFBundleShortVersionString"] as? String,
                  let match = version.wholeMatch(of: /([0-9]+)(?:\.[0-9]+){1,3}/),
                  let edition = Int(match.1) else { return nil }
            if identifier == "com.barebones.yojimbo4" { return edition == 4 ? .yojimbo : nil }
            return bbEditEditions.contains(edition) ? .bbEdit(edition: edition) : nil
        case "com.github.githubclient":
            guard let version = info["CFBundleShortVersionString"] as? String,
                  let match = version.wholeMatch(of: /[0-9]+\.[0-9]+\.[0-9]+(-beta[0-9]+)?/) else { return nil }
            return .gitHubDesktop(beta: match.1 != nil)
        case "app.zen-browser.zen":
            guard let version = info["CFBundleShortVersionString"] as? String,
                  let match = version.wholeMatch(of: /[0-9]+(?:\.[0-9]+){1,3}([bt])/) else { return nil }
            return .zen(twilight: match.1 == "t")
        case "com.microsoft.onedrive": return OneDriveRing.configured.map(Self.oneDrive)
        case "com.getdropbox.dropbox":
            guard let version = info["CFBundleShortVersionString"] as? String,
                  let build = version.wholeMatch(of: /[0-9]+\.(3|4)\.[0-9]+/) else { return nil }
            return .dropbox(beta: build.1 == "3")
        case "com.microsoft.edgemac": return .edge(.stable)
        case "com.microsoft.edgemac.beta": return .edge(.beta)
        case "com.microsoft.edgemac.dev": return .edge(.dev)
        case "com.microsoft.edgemac.canary": return .edge(.canary)
        case "com.docker.docker": return info["channelID"] as? String == "main" ? .dockerDesktop : nil
        case "com.thincast.rdc.app":
            // The main client owns the single installer for all three bundles.
            // Leave non-stable channels to the suite's own updater.
            let settings = UserDefaults.standard.persistentDomain(forName: "com.thincast.Updater")
            return (settings?["tcc.channel"] as? Int ?? 0) == 0 ? .thincast : nil
        default: return nil
        }
    }

    /// These publishers provide a manual installer. Never follow a download
    /// link scraped from the response or install a suite over one of its apps.
    var downloadPage: URL? {
        switch self {
        case let .download(channel): URL(string: channel.website)
        case let .releasePage(page): URL(string: page.website)
        case let .beyondCompare(edition):
            URL(string: "https://www.scootersoftware.com/download" + (edition == 4 ? "/v4" : ""))
        case .stremio: URL(string: "https://www.stremio.com/downloads")
        case .libreOffice: URL(string: "https://www.libreoffice.org/download/")
        case .calibre: URL(string: "https://calibre-ebook.com/download_osx")
        case .gimp: URL(string: "https://www.gimp.org/downloads/")
        case .blender: URL(string: "https://www.blender.org/download/")
        case .godot: URL(string: "https://godotengine.org/download/macos/")
        case .kitty: URL(string: "https://sw.kovidgoyal.net/kitty/binary/")
        case .obsidian: URL(string: "https://obsidian.md/download")
        case .dbeaver: URL(string: "https://dbeaver.io/download/")
        case .anyDesk: URL(string: "https://anydesk.com/en/downloads/mac-os")
        case .virtualBox: URL(string: "https://www.virtualbox.org/wiki/Downloads")
        case .pgAdmin: URL(string: "https://www.pgadmin.org/download/pgadmin-4-macos/")
        case .compass: URL(string: "https://www.mongodb.com/try/download/compass")
        case .ports: URL(string: "https://ports-mac-app.vercel.app/")
        case .thincast: URL(string: "https://thincast.com/software/download/tcc")
        default: nil
        }
    }

    var usesBuiltInUpdater: Bool { downloadPage == nil }

    var needsGitHubReleases: Bool {
        if case let .electron(channel) = self { return channel.hostedOnGitHub }
        if case let .tauri(channel) = self { return channel.hostedOnGitHub }
        if case let .download(channel) = self { return channel.hostedOnGitHub }
        return false
    }

    var discordChannel: String? {
        switch self {
        case .discord: "stable"
        case .discordPTB: "ptb"
        case .discordCanary: "canary"
        case .discordDevelopment: "development"
        default: nil
        }
    }

    static func isOnePasswordBeta(_ version: String) -> Bool {
        version.wholeMatch(of: /8\.[0-9]+\.[0-9]+-[0-9]+\.BETA/) != nil
    }

    var prereleaseChannel: PrereleaseChannel? {
        switch self {
        case .defold(.alpha): .alpha
        case .defold(.beta), .onePasswordBeta: .beta
        case .vsCodeInsiders, .codiumInsiders, .zedPreview, .warpPreview, .jetBrains(_, true), .devin(true): .preview
        case .discordPTB, .edge(.beta), .signalBeta, .steamClient(true), .dropbox(true), .oneDrive(.insiders),
             .gitHubDesktop(true), .zen(false): .beta
        case .discordCanary, .edge(.canary), .zen(true), .positron(true): .nightly
        case .discordDevelopment, .edge(.dev), .operaDeveloper: .development
        default: nil
        }
    }

    private static let jetBrainsProducts: [String: (code: String, name: String)] = [
        "com.jetbrains.intellij": ("IIU", "IntelliJ IDEA"),
        "com.jetbrains.intellij.ce": ("IIC", "IntelliJ IDEA Community"),
        "com.jetbrains.pycharm": ("PCP", "PyCharm"),
        "com.jetbrains.pycharm.ce": ("PCC", "PyCharm Community"),
        "com.jetbrains.webstorm": ("WS", "WebStorm"),
        "com.jetbrains.goland": ("GO", "GoLand"),
        "com.jetbrains.clion": ("CL", "CLion"),
        "com.jetbrains.rider": ("RD", "Rider"),
        "com.jetbrains.datagrip": ("DG", "DataGrip"),
        "com.jetbrains.rubymine": ("RM", "RubyMine"),
        "com.jetbrains.phpstorm": ("PS", "PhpStorm"),
        "com.jetbrains.rustrover": ("RR", "RustRover"),
        "com.jetbrains.gateway": ("GW", "JetBrains Gateway"),
        "com.jetbrains.toolbox": ("TBA", "JetBrains Toolbox"),
        "com.jetbrains.mps": ("MPS", "JetBrains MPS"),
        "com.jetbrains.dataspell": ("DS", "DataSpell")
    ]

    // Only follow EAP for a separate, verified EAP bundle identifier.
    private static let earlyAccess = [
        "com.jetbrains.intellij-eap": "IIU",
        "com.jetbrains.clion-eap": "CL"
    ]

    var bundleIdentifiers: [String] {
        switch self {
        case let .jetBrains(code, true): return Self.earlyAccess.compactMap { $0.value == code ? $0.key : nil }
        case let .jetBrains(code, false): return Self.jetBrainsProducts.compactMap { $0.value.code == code ? $0.key : nil }
        case let .edge(channel): return ["com.microsoft.edgemac" + (channel == .stable ? "" : ".\(channel.rawValue.lowercased())")]
        case .dockerDesktop: return ["com.docker.docker"]
        case .onePasswordBeta: return ["com.1password.1password"]
        case .steamClient: return ["com.valvesoftware.steam"]
        case .dropbox: return ["com.getdropbox.dropbox"]
        case .bbEdit: return ["com.barebones.bbedit"]
        case .parallels: return ["com.parallels.desktop.console"]
        case .yojimbo: return ["com.barebones.yojimbo4"]
        case .gitHubDesktop: return ["com.github.githubclient"]
        case .zen: return ["app.zen-browser.zen"]
        case .positron: return ["co.posit.positron"]
        case .defold: return ["com.defold.editor"]
        case .beyondCompare: return ["com.scootersoftware.beyondcompare"]
        case .stremio: return ["com.smartcodeltd.stremio"]
        case let .electron(channel): return [channel.bundleID]
        case let .tauri(channel): return [channel.bundleID]
        case let .download(channel): return [channel.bundleID]
        case let .releasePage(page): return page.bundleID.map { [$0] } ?? []
        case .oneDrive: return ["com.microsoft.onedrive"]
        case let .microsoftAutoUpdate(registration): return registration.product.map { [$0.bundleID] } ?? []
        case .thincast: return ["com.thincast.rdc.app"]
        default: return Self.publicProducts.compactMap { $0.value == self ? $0.key : nil }
        }
    }

    var publisherName: String {
        switch self {
        case let .jetBrains(code, eap):
            (Self.jetBrainsProducts.values.first { $0.code == code }?.name ?? "JetBrains") + (eap ? " EAP" : "")
        case let .edge(channel): channel == .stable ? "Microsoft Edge" : "Microsoft Edge \(channel.rawValue)"
        case .zoom: "Zoom"
        case .slack: "Slack"
        case .onePassword: "1Password"
        case .onePasswordBeta: "1Password Beta"
        case .claude: "Claude Desktop"
        case let .electron(channel): channel.name == "eve-online" ? "EVE Online Launcher" : channel.name
        case let .tauri(channel): channel.name
        case let .defold(channel): channel == .stable ? "Defold" : "Defold \(channel.rawValue.capitalized)"
        case let .download(channel): channel.name
        case let .releasePage(page): page.rawValue
        case .dockerDesktop: "Docker Desktop"
        case let .steamClient(beta): beta ? "Steam Client Beta" : "Steam Client"
        case let .dropbox(beta): beta ? "Dropbox Beta" : "Dropbox"
        case let .oneDrive(ring): "OneDrive (\(ring.rawValue))"
        case .googleDrive: "Google Drive"
        case let .gitHubDesktop(beta): beta ? "GitHub Desktop Beta" : "GitHub Desktop"
        case let .zen(twilight): twilight ? "Zen Twilight" : "Zen Browser"
        case .openCode: "OpenCode"
        case .lmStudio: "LM Studio"
        case let .devin(next): next ? "Devin Desktop Next" : "Devin Desktop (Windsurf)"
        case let .positron(daily): daily ? "Positron Daily" : "Positron"
        case let .trae(china): china ? "TRAE CN" : "TRAE"
        case .discord: "Discord"
        case .discordPTB: "Discord PTB"
        case .discordCanary: "Discord Canary"
        case .discordDevelopment: "Discord Development"
        case .vsCode: "Visual Studio Code"
        case .grokBuild: "Grok Build (Cursor)"
        case .antigravity: "Google Antigravity"
        case .antigravityIDE: "Google Antigravity IDE"
        case .kiro: "Kiro"
        case .vlc: "VLC"
        case .vsCodeInsiders: "Visual Studio Code Insiders"
        case .codium: "VSCodium"
        case .codiumInsiders: "VSCodium Insiders"
        case .opera: "Opera"
        case .operaAir: "Opera Air"
        case .operaGX: "Opera GX"
        case .operaDeveloper: "Opera Developer"
        case .alfred: "Alfred"
        case .raycast: "Raycast"
        case .dbeaver: "DBeaver Community"
        case .anyDesk: "AnyDesk"
        case .virtualBox: "VirtualBox"
        case let .beyondCompare(edition): "Beyond Compare \(edition)"
        case let .stremio(edition): "Stremio \(edition)"
        case .zotero: "Zotero"
        case let .bbEdit(edition): "BBEdit \(edition)"
        case .yojimbo: "Yojimbo 4"
        case .gitKraken: "GitKraken"
        case .pgAdmin: "pgAdmin 4"
        case let .compass(readonly): readonly ? "MongoDB Compass Readonly" : "MongoDB Compass"
        case .obsidian: "Obsidian Installer"
        case .signal: "Signal"
        case .signalBeta: "Signal Beta"
        case .zed: "Zed"
        case .zedPreview: "Zed Preview"
        case .postman: "Postman"
        case .androidStudio: "Android Studio"
        case .sublimeText: "Sublime Text"
        case .sublimeMerge: "Sublime Merge"
        case .kitty: "kitty"
        case .warp: "Warp"
        case .warpPreview: "Warp Preview"
        case .figma: "Figma"
        case .notion: "Notion"
        case .libreOffice: "LibreOffice"
        case .calibre: "calibre"
        case .gimp: "GIMP"
        case .blender: "Blender"
        case .godot: "Godot"
        case .stabilityMatrix: "Stability Matrix"
        case .copilotMoney: "Copilot Money"
        case .insomnia: "Insomnia"
        case .multiViewer: "MultiViewer"
        case .rStudio: "RStudio"
        case .screenStudio: "Screen Studio"
        case let .parallels(edition): "Parallels Desktop \(edition)"
        case .ports: "Ports"
        case .thincast: "Thincast Client"
        case let .microsoftAutoUpdate(registration):
            (registration.product?.name ?? "Microsoft AutoUpdate") + " (\(registration.channel.rawValue))"
        }
    }
}

/// Microsoft AutoUpdate channels and the manifest folder each one reads.
/// The channel names and IDs were checked against AutoUpdate's preferences and
/// Microsoft's CDN; "InsiderFast", "External" and "InsiderSlow" are older names.
enum MicrosoftAutoUpdateChannel: String, Hashable, Sendable {
    case production = "Current"
    case preview = "Preview"
    case beta = "Beta"
    case currentThrottle = "CurrentThrottle"
    case custom = "Custom"

    init(name: String?) {
        switch name?.lowercased() {
        case "beta", "insiderfast": self = .beta
        case "preview", "external", "insiderslow": self = .preview
        case "currentthrottle": self = .currentThrottle
        case "custom": self = .custom
        default: self = .production
        }
    }

    var manifestFolder: String? {
        switch self {
        case .production: "C1297A47-86C4-4C1F-97FA-950631F94777"
        case .preview: "1ac37578-5a24-40fb-892e-b89d85b6dfaa"
        case .beta: "4B2D7701-0A4F-49C8-B4CB-0C2D4043F51F"
        case .currentThrottle: "A1E15C18-4D18-40B0-8577-616A9470BB10"
        case .custom: nil
        }
    }
}

struct MicrosoftAutoUpdateRegistration: Hashable, Sendable {
    /// Such as MSWD2019 for Word. Nil when AutoUpdate did not record one.
    let applicationID: String?
    let channel: MicrosoftAutoUpdateChannel

    /// Public listings are independent of the local MAU registrations. Only
    /// the installed app's own registration can enable an installed check.
    private static let products: [String: (name: String, bundleID: String)] = [
        "MSWD2019": ("Microsoft Word", "com.microsoft.word"),
        "XCEL2019": ("Microsoft Excel", "com.microsoft.excel"),
        "PPT32019": ("Microsoft PowerPoint", "com.microsoft.powerpoint"),
        "OPIM2019": ("Microsoft Outlook", "com.microsoft.outlook"),
        "ONMC2019": ("Microsoft OneNote", "com.microsoft.onenote.mac"),
        "TEAMS21": ("Microsoft Teams", "com.microsoft.teams2"),
        "MSRD10": ("Windows App", "com.microsoft.rdc.macos"),
        "IMCP01": ("Microsoft Intune Company Portal", "com.microsoft.companyportalmac"),
        "MSCP10": ("Microsoft 365 Copilot", "com.microsoft.m365copilot"),
        "MSRH01": ("Microsoft Remote Help", "com.microsoft.remotehelp"),
        "WDAV00": ("Microsoft Defender", "com.microsoft.wdav"),
        "MSau04": ("Microsoft AutoUpdate", "com.microsoft.autoupdate2")
    ]

    var product: (name: String, bundleID: String)? { applicationID.flatMap { Self.products[$0] } }

    static let bundleIdentifiers = Set(products.values.map(\.bundleID))

    static let publicReleases: [Self] = products.keys.flatMap { id -> [Self] in
        // On earlier systems the same MSRD10 manifest serves Remote Desktop 10.
        if id == "MSRD10", !AppCompatibility.current.permits(minimum: "15") { return [] }
        let channels: [MicrosoftAutoUpdateChannel] = id.hasSuffix("2019") || id == "TEAMS21"
            ? [.production, .preview, .beta] : [.production]
        return channels.map { Self(applicationID: id, channel: $0) }
    }

    var manifestURL: URL? {
        guard let applicationID, let folder = channel.manifestFolder else { return nil }
        return URL(string: "https://res.public.onecdn.static.microsoft/mro1cdnstorage/\(folder)/MacAutoupdate/0409\(applicationID).xml")
    }
}

enum EdgeUpdateChannel: String, Hashable, Sendable {
    case stable = "Stable"
    case beta = "Beta"
    case dev = "Dev"
    case canary = "Canary"
}

/// A publisher's newest release. `build` is written the way the app's own
/// CFBundleVersion is, so pending in-app updates can be confirmed later.
struct VendorRelease: Equatable, Sendable {
    let version: String
    let build: String?
    var channel: PrereleaseChannel? = nil
}

struct VendorUpdateClient: Sendable {
    static let cacheMaximumAge: TimeInterval = 30 * 60
    var onSource: (@Sendable (URL) async -> Void)? = nil

    func update(for app: InstalledApp, product: VendorUpdateProduct) async throws -> AvailableUpdate? {
        do {
            let intel = app.architecture == .intel || !AppArchitectureInspector.isAppleSilicon
            let release: VendorRelease?
            if product == .claude, let downloaded = Self.downloadedClaudeVersion(for: app) {
                // Claude's rollout can lead the public feed. A failed feed check
                // must not hide an update already waiting on this Mac.
                guard let published = try? await latestRelease(for: product, intel: intel),
                      VersionComparator.isNewer(published.version, than: downloaded) else {
                    try Task.checkCancellation()
                    return AvailableUpdate(
                        app: app, availableVersion: downloaded, source: .developer,
                        releaseNotes: "Claude has downloaded this update. It’s ready to install.",
                        actionURL: nil, homebrewToken: nil, requiresInAppInstallation: true
                    )
                }
                release = published
            } else {
                release = try await latestRelease(for: product, intel: intel,
                                                  installedVersion: app.installedVersion, installedBuild: app.buildVersion)
            }
            guard let release, Self.isNewer(release, than: app, product: product)
            else { return nil }
            if case let .microsoftAutoUpdate(registration) = product {
                // AutoUpdate installs the update; the build number confirms it afterwards.
                return AvailableUpdate(
                    app: app,
                    availableVersion: release.version,
                    source: .developer,
                    releaseNotes: "Available from Microsoft AutoUpdate (\(registration.channel.rawValue) channel).",
                    actionURL: URL(fileURLWithPath: Self.microsoftAutoUpdateApplication),
                    homebrewToken: nil,
                    availableBuildVersion: release.build,
                    usesBuildVersionOnly: true
                )
            }
            let notes: String
            if case .steamClient = product {
                notes = "Open Steam to update the client on its current channel. Steam manages game downloads separately."
            } else if product == .googleDrive {
                notes = "Google lists a newer Mac release of Drive for desktop. Google rolls out updates gradually, so it may take time to reach this Mac."
            } else if case .oneDrive = product {
                notes = "OneDrive checks for updates on its configured release ring. Your organisation may control when the update runs."
            } else if product == .obsidian {
                notes = "A newer Obsidian installer is available. The installer updates the underlying desktop framework separately from in-app updates."
            } else if product.usesBuiltInUpdater {
                notes = "Available from the \(product.publisherName) update service."
            } else {
                notes = "Download the macOS installer from the \(product.publisherName) website."
            }
            return AvailableUpdate(
                app: app,
                availableVersion: release.version,
                source: .developer,
                releaseNotes: notes,
                actionURL: product.downloadPage,
                homebrewToken: nil,
                sourcePrereleaseChannel: release.channel ?? product.prereleaseChannel,
                requiresInAppInstallation: product.usesBuiltInUpdater,
                availableBuildVersion: release.build,
                usesBuildVersionOnly: product == .androidStudio && release.build != nil && app.buildVersion != nil
            )
        } catch let error as UpdateSourceError {
            throw error
        } catch {
            throw UpdateSourceError(error)
        }
    }

    static let microsoftAutoUpdateApplication = "/Library/Application Support/Microsoft/MAU2.0/Microsoft AutoUpdate.app"

    static func isNewer(_ release: VendorRelease, than app: InstalledApp, product: VendorUpdateProduct) -> Bool {
        switch product {
        case .download:
            // A fourth component can be an installer build omitted by the app.
            // Compare that component only when the installed version includes it.
            let installed = app.installedVersion
            if installed.split(separator: ".").count == 3, release.version.hasPrefix(installed + ".") {
                return false
            }
            return VersionComparator.isNewer(release.version, than: installed)
        case .rStudio, .screenStudio, .parallels, .electron, .beyondCompare:
            // Some apps include the package build in the short version.
            // Compare it only if the same version explicitly contains both numbers.
            if let build = release.build,
               let installed = app.installedVersion.wholeMatch(of: /([0-9]+\.[0-9]+\.[0-9]+)(?:[+.-]|-stable\.)([0-9]+)/),
               VersionComparator.compare(release.version, String(installed.1)) == .orderedSame {
                return VersionComparator.isNewer(build, than: String(installed.2))
            }
            return VersionComparator.isNewer(release.version, than: app.installedVersion)
        case .jetBrains, .zoom, .microsoftAutoUpdate, .androidStudio, .sublimeText, .sublimeMerge, .steamClient:
            // Marketing strings carry annotations ("7.2.5 (90525)") or omit patch
            // builds; the build number is exact for both.
            if let build = release.build, let installed = app.buildVersion {
                return VersionComparator.isNewer(numericBuild(build), than: numericBuild(installed))
            }
            return VersionComparator.isNewer(release.version, than: app.installedVersion)
        case .dockerDesktop, .alfred, .oneDrive, .zen:
            if release.version == app.installedVersion, let build = release.build, let installed = app.buildVersion {
                return VersionComparator.isNewer(build, than: installed)
            }
            return VersionComparator.isNewer(release.version, than: app.installedVersion)
        default:
            return VersionComparator.isNewer(release.version, than: app.installedVersion)
        }
    }

    /// "IU-263.7307.200" → "263.7307.200".
    static func numericBuild(_ build: String) -> String {
        guard let first = build.firstIndex(where: \.isNumber) else { return build }
        return String(build[first...])
    }

    func latestRelease(for product: VendorUpdateProduct, intel: Bool,
                       installedVersion: String? = nil, installedBuild: String? = nil) async throws -> VendorRelease? {
        switch product {
        case .googleDrive, .dropbox, .oneDrive:
            return try await storageRelease(for: product, intel: intel, installedVersion: installedVersion)
        case let .zen(twilight):
            return try await zenRelease(twilight: twilight, intel: intel, installedBuild: installedBuild)
        case .positron, .devin, .trae, .defold:
            return try await editorRelease(product, intel: intel)
        case let .electron(channel):
            return try await channel.release(intel: intel)
        case let .tauri(channel):
            return try await channel.release(using: self, intel: intel)
        case let .download(channel):
            return try await channel.release(intel: intel)
        case let .releasePage(page):
            return try await page.release(using: self, intel: intel)
        case let .jetBrains(code, eap):
            // The catalog can share one request per stream across the whole suite.
            let codes = installedVersion != nil ? code : VendorUpdateProduct.publicReleases.compactMap { entry -> String? in
                guard case let .jetBrains(id, preview) = entry, preview == eap else { return nil }
                return id
            }.sorted().joined(separator: ",")
            let type = eap ? "eap" : "release"
            let url = URL(string: "https://data.services.jetbrains.com/products/releases?code=\(codes)&latest=true&type=\(type)")!
            return try Self.jetBrainsRelease(from: await fetch(url, key: "jetbrains-\(codes)-\(type)"), code: code,
                installedBuild: installedBuild, intel: intel, type: type)
        case let .edge(channel):
            let url = URL(string: "https://edgeupdates.microsoft.com/api/products")!
            return try Self.edgeRelease(from: await fetch(url, key: "edge-products"), channel: channel)
        case .zoom:
            let url = URL(string: "https://zoom.us/rest/download?os=mac")!
            return try Self.zoomRelease(from: await fetch(url, key: "zoom-mac"))
        case .slack:
            let url = URL(string: "https://slack.com/api/desktop.latestRelease?arch=universal&variant=dmg")!
            return try Self.slackRelease(from: await fetch(url, key: "slack-mac"))
        case .onePassword:
            let url = URL(string: "https://releases.1password.com/mac/stable/index.xml")!
            return try Self.onePasswordRelease(from: await fetch(url, key: "1password-mac-stable"))
        case .onePasswordBeta:
            return try await onePasswordBetaRelease(intel: intel)
        case .claude:
            let url = URL(string: "https://downloads.claude.ai/releases/darwin/universal/RELEASES.json")!
            return try Self.claudeRelease(from: await fetch(url, key: "claude-mac-universal"))
        case let .steamClient(beta):
            let name = beta ? "steam_client_publicbeta_osx" : "steam_client_osx"
            let url = URL(string: "https://client-update.steamstatic.com/\(name)")!
            let manifest = try await String(decoding: fetch(url, key: name), as: UTF8.self)
            guard let version = SteamClientRelease.buildNumber(in: manifest) else {
                throw UpdateSourceError.malformedData("Steam did not list a Mac client build.")
            }
            return VendorRelease(version: "Build \(version)", build: version)
        case .dockerDesktop:
            let arch = intel ? "amd64" : "arm64"
            let url = URL(string: "https://desktop.docker.com/mac/main/\(arch)/appcast.json")!
            return try Self.dockerRelease(from: await fetch(url, key: "docker-mac-\(arch)"))
        case .discord, .discordPTB, .discordCanary, .discordDevelopment:
            guard let channel = product.discordChannel else { return nil }
            let arch = intel ? "x64" : "arm64"
            let url = URL(string: "https://updates.discord.com/distributions/app/manifests/latest?channel=\(channel)&platform=osx&arch=\(arch)")!
            return try Self.discordRelease(from: await fetch(url, key: "discord-\(channel)-mac-\(arch)"))
        case .vsCode, .vsCodeInsiders, .codium, .codiumInsiders, .grokBuild, .antigravity, .antigravityIDE,
             .zed, .zedPreview, .postman, .figma, .gitHubDesktop, .openCode, .lmStudio,
             .notion, .signal, .signalBeta, .kitty, .warp, .warpPreview, .raycast, .kiro, .vlc, .zotero,
             .bbEdit, .yojimbo, .gitKraken, .stabilityMatrix,
             .copilotMoney, .insomnia, .multiViewer, .rStudio, .screenStudio, .parallels:
            return try await desktopRelease(product, intel: intel)
        case .alfred:
            return try await alfredRelease(installedVersion: installedVersion)
        case .opera, .operaAir, .operaGX, .operaDeveloper:
            return try await operaRelease(product)
        case .sublimeText, .sublimeMerge:
            return try await sublimeRelease(product, installedBuild: installedBuild)
        case .androidStudio:
            return try await androidStudioRelease(intel: intel, installedBuild: installedBuild)
        case .libreOffice, .calibre, .godot, .blender, .gimp, .obsidian, .dbeaver,
             .virtualBox, .anyDesk, .pgAdmin, .compass, .beyondCompare, .stremio:
            return try await downloadRelease(product, intel: intel, installedVersion: installedVersion)
        case .ports, .thincast:
            guard let url = product.downloadPage else { return nil }
            let data = try await fetch(url, key: url.absoluteString)
            // Thincast lists nightlies first. Only its recommended release
            // applies to the stable client. Ports names its current disk image.
            let pattern = product == .thincast
                ? #"Recommended:\s*<strong>([0-9]+(?:\.[0-9]+)+)</strong>"#
                : #"href=["']/Ports-([0-9]+(?:\.[0-9]+)+)\.dmg["']"#
            let page = String(decoding: data, as: UTF8.self)
            let regex = try NSRegularExpression(pattern: pattern)
            guard let match = regex.firstMatch(in: page, range: NSRange(page.startIndex..., in: page)),
                  let range = Range(match.range(at: 1), in: page) else {
                throw UpdateSourceError.malformedData("\(product.publisherName) did not list a stable Mac release.")
            }
            return VendorRelease(version: String(page[range]), build: nil)
        case let .microsoftAutoUpdate(registration):
            guard let url = registration.manifestURL, let id = registration.applicationID else { return nil }
            return try Self.microsoftAutoUpdateRelease(
                from: await fetch(url, key: "mau-\(registration.channel.rawValue)-\(id)"),
                installedVersion: installedVersion, applicationID: id
            )
        }
    }

    func fetch(_ url: URL, key: String) async throws -> Data {
        await onSource?(url)
        return try await PublisherResponseCache.shared.data(for: "vendor-" + key, maximumAge: Self.cacheMaximumAge) {
            try await PublisherHTTPClient.data(from: url)
        }
    }

    // MARK: - Parsers

    /// ShipItState.plist is JSON. Only the active request identifies the
    /// download for this copy of Claude. Old update folders can remain on disk.
    private static func downloadedClaudeVersion(for app: InstalledApp) -> String? {
        struct Request: Decodable {
            let bundleIdentifier: String
            let targetBundleURL: URL
            let updateBundleURL: URL
        }
        let cache = URL.cachesDirectory.appendingPathComponent("com.anthropic.claudefordesktop.ShipIt")
            .resolvingSymlinksInPath()
        guard let data = try? Data(contentsOf: cache.appendingPathComponent("ShipItState.plist")),
              let request = try? JSONDecoder().decode(Request.self, from: data),
              request.bundleIdentifier == app.bundleIdentifier,
              request.targetBundleURL.isFileURL, request.updateBundleURL.isFileURL,
              (request.updateBundleURL.host() ?? "").isEmpty,
              request.targetBundleURL.standardizedFileURL.path == app.url.standardizedFileURL.path
        else { return nil }

        let bundle = request.updateBundleURL.resolvingSymlinksInPath()
        let folder = bundle.deletingLastPathComponent()
        let info = bundle.appendingPathComponent("Contents/Info.plist")
        guard folder.deletingLastPathComponent().path == cache.path,
              folder.lastPathComponent.hasPrefix("update."), bundle.pathExtension == "app",
              info.resolvingSymlinksInPath().path == info.path,
              let contents = try? Data(contentsOf: info),
              let metadata = try? PropertyListSerialization.propertyList(from: contents, format: nil) as? [String: Any],
              metadata["CFBundleIdentifier"] as? String == request.bundleIdentifier,
              let version = metadata["CFBundleShortVersionString"] as? String,
              version.wholeMatch(of: /[0-9]+(?:\.[0-9]+)+/) != nil,
              VersionComparator.isNewer(version, than: app.installedVersion)
        else { return nil }
        return version
    }

    static func claudeRelease(from data: Data) throws -> VendorRelease {
        struct Manifest: Decodable { let currentRelease: String }
        let version = try JSONDecoder().decode(Manifest.self, from: data).currentRelease
        guard version.range(of: #"^[0-9]+(?:\.[0-9]+)+$"#, options: .regularExpression) != nil else {
            throw UpdateSourceError.malformedData("Claude Desktop did not return a release version.")
        }
        return VendorRelease(version: version, build: nil)
    }

    static func discordRelease(from data: Data) throws -> VendorRelease {
        struct Manifest: Decodable {
            struct Package: Decodable { let hostVersion: [Int] }
            let full: Package
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let parts = try decoder.decode(Manifest.self, from: data).full.hostVersion
        guard parts.count == 3, parts.allSatisfy({ $0 >= 0 }) else {
            throw UpdateSourceError.malformedData("Discord did not return a release version.")
        }
        return VendorRelease(version: parts.map(String.init).joined(separator: "."), build: nil)
    }

    static func dockerRelease(from data: Data) throws -> VendorRelease? {
        struct Feed: Decodable {
            struct Item: Decodable {
                let version, build, visibility: String
                let minimumOS: String?
                enum CodingKeys: String, CodingKey {
                    case version = "AppVersion", build = "BuildNumber", visibility = "Visibility", minimumOS = "MinOSVersion"
                }
            }
            let items: [Item]
            enum CodingKeys: String, CodingKey { case items = "Items" }
        }
        let items = try JSONDecoder().decode(Feed.self, from: data).items
        guard !items.isEmpty, items.allSatisfy({
            $0.version.wholeMatch(of: /[0-9]+(?:\.[0-9]+)+/) != nil
                && Int($0.build) != nil && Int($0.visibility) != nil
        }) else { throw UpdateSourceError.malformedData("Docker Desktop returned an invalid release list.") }
        return items.filter { $0.visibility == "100" && AppCompatibility.current.permits(minimum: $0.minimumOS) }
            .max { VersionComparator.isNewer($1.build, than: $0.build) }
            .map { VendorRelease(version: $0.version, build: $0.build) }
    }

    static func jetBrainsRelease(from data: Data, code: String, installedBuild: String?,
                                 intel: Bool, type: String) throws -> VendorRelease? {
        struct Release: Decodable {
            struct Image: Decodable { let link: String }
            struct Downloads: Decodable { let mac, macM1: Image? }
            let version, type, build: String
            let downloads: Downloads
        }
        let releases = try JSONDecoder().decode([String: [Release]].self, from: data)
        guard let release = releases[code]?.first, release.type == type,
              release.version.wholeMatch(of: /[0-9]+(?:\.[0-9]+)+/) != nil,
              release.build.wholeMatch(of: /[0-9]+(?:\.[0-9]+)+/) != nil,
              (intel ? release.downloads.mac : release.downloads.macM1)?.link.hasSuffix(".dmg") == true else { return nil }
        // CFBundleVersion is "<product code>-<build>"; keep the installed prefix.
        let prefix = installedBuild.flatMap { installed -> String? in
            guard let dash = installed.firstIndex(of: "-"),
                  installed[..<dash].allSatisfy(\.isLetter) else { return nil }
            return String(installed[...dash])
        } ?? ""
        return VendorRelease(version: release.version, build: prefix + release.build)
    }

    static func edgeRelease(from data: Data, channel: EdgeUpdateChannel) throws -> VendorRelease? {
        struct Product: Decodable {
            struct Release: Decodable {
                let platform: String
                let productVersion: String
                enum CodingKeys: String, CodingKey {
                    case platform = "Platform"
                    case productVersion = "ProductVersion"
                }
            }
            let product: String
            let releases: [Release]
            enum CodingKeys: String, CodingKey {
                case product = "Product"
                case releases = "Releases"
            }
        }
        let products = try JSONDecoder().decode([Product].self, from: data)
        return products
            .first { $0.product == channel.rawValue }?
            .releases
            .filter { $0.platform == "MacOS" }
            .map(\.productVersion)
            .max { VersionComparator.compare($0, $1) == .orderedAscending }
            .map { VendorRelease(version: $0, build: nil) }
    }

    /// Zoom's `version` ("7.2.5.90525") matches CFBundleVersion and its
    /// `displayVersion` ("7.2.5 (90525)") matches CFBundleShortVersionString.
    static func zoomRelease(from data: Data) throws -> VendorRelease? {
        struct Response: Decodable {
            struct Result: Decodable {
                struct Downloads: Decodable {
                    struct Package: Decodable { let version: String; let displayVersion: String? }
                    let zoom: Package?
                }
                let downloadVO: Downloads?
            }
            let result: Result?
        }
        guard let package = try JSONDecoder().decode(Response.self, from: data).result?.downloadVO?.zoom,
              package.version.contains(where: \.isNumber) else { return nil }
        return VendorRelease(version: package.displayVersion ?? package.version, build: package.version)
    }

    static func slackRelease(from data: Data) throws -> VendorRelease? {
        struct Response: Decodable { let ok: Bool; let version: String? }
        let response = try JSONDecoder().decode(Response.self, from: data)
        guard response.ok, let version = response.version else {
            throw UpdateSourceError.malformedData("Slack did not return a release version.")
        }
        return VendorRelease(version: version, build: nil)
    }

    /// A Microsoft AutoUpdate manifest: a plist array with one entry per
    /// baseline build, each naming the "Update Version" it moves to. Entries
    /// for another architecture or a newer macOS are skipped.
    static func microsoftAutoUpdateRelease(
        from data: Data,
        installedVersion: String?,
        applicationID: String? = nil,
        operatingSystem: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion
    ) throws -> VendorRelease? {
        guard let entries = try PropertyListSerialization.propertyList(from: data, format: nil) as? [[String: Any]] else {
            throw UpdateSourceError.malformedData("The Microsoft AutoUpdate manifest is not a list.")
        }
        #if arch(arm64)
        let architectures: Set<String> = ["arm64", "arm64e", "universal"]
        #else
        let architectures: Set<String> = ["x86_64", "universal"]
        #endif
        let system = "\(operatingSystem.majorVersion).\(operatingSystem.minorVersion).\(operatingSystem.patchVersion)"
        let releases = entries.compactMap { entry -> VendorRelease? in
            if let applicationID, entry["Application ID"] as? String != applicationID { return nil }
            if let architecture = (entry["Architecture"] as? String)?.lowercased(), !architectures.contains(architecture) {
                return nil
            }
            if let minimum = (entry["Minimum OS"] ?? entry["Minimum OS Version"]) as? String,
               VersionComparator.isNewer(minimum, than: system) { return nil }
            guard let build = entry["Update Version"] as? String,
                  build.wholeMatch(of: /[0-9]+(?:\.[0-9]+)*/) != nil else { return nil }
            let title = entry["Title"] as? String ?? ""
            // These products use a different public version and internal build.
            // MSCP10 is shared with a different Copilot release on the Beta feed.
            if applicationID == "MSCP10", !title.hasPrefix("Microsoft 365 Copilot ") { return nil }
            if ["MSRD10", "IMCP01", "ONDR18"].contains(applicationID),
               let publicVersion = title.firstMatch(of: /[0-9]+(?:\.[0-9]+)+/) {
                return VendorRelease(version: String(publicVersion.output), build: build)
            }
            // In the catalog keep the full build, since there is no installed
            // version that tells us how many components the app normally shows.
            let count = installedVersion.map { max(1, $0.split(separator: ".").count) }
            let version = count.map { build.split(separator: ".").prefix($0).joined(separator: ".") } ?? build
            return VendorRelease(version: version, build: build)
        }
        if releases.isEmpty, applicationID != nil {
            throw UpdateSourceError.malformedData("Microsoft AutoUpdate did not list a compatible release for this app and channel.")
        }
        return releases.max { VersionComparator.compare($0.build ?? $0.version, $1.build ?? $1.version) == .orderedAscending }
    }

    /// The beta release notes can lag the actual Mac updater. Only accept
    /// a beta whose published archive agrees with the requested CPU.
    private func onePasswordBetaRelease(intel: Bool) async throws -> VendorRelease? {
        struct Offer: Decodable {
            struct Source: Decodable { let url: String }
            let available, version: String
            let sources: [Source]
        }
        let arch = intel ? "x86_64" : "aarch64"
        let system = AppCompatibility.current.systemVersion
        let data = try await metadata("https://app-updates.agilebits.com/check/2/\(system)/\(arch)/OPM8/en/0/A1/Y")
        let offer = try JSONDecoder().decode(Offer.self, from: data)
        let archive = "https://c.1password.com/dist/1P/mac8/1Password-\(offer.version)-\(arch).zip"
        guard offer.available == "1", VendorUpdateProduct.isOnePasswordBeta(offer.version),
              offer.sources.contains(where: { $0.url == archive }) else { return nil }
        return VendorRelease(version: offer.version, build: nil, channel: .beta)
    }

    /// The stable feed lists every release, oldest first.
    static func onePasswordRelease(from data: Data) throws -> VendorRelease? {
        guard let feed = String(data: data, encoding: .utf8) else {
            throw UpdateSourceError.malformedData("The 1Password release feed is not text.")
        }
        let regex = try NSRegularExpression(pattern: #"<title>1Password for Mac (\d+(?:\.\d+)+)</title>"#)
        return regex.matches(in: feed, range: NSRange(feed.startIndex..., in: feed))
            .compactMap { Range($0.range(at: 1), in: feed).map { String(feed[$0]) } }
            .max { VersionComparator.compare($0, $1) == .orderedAscending }
            .map { VendorRelease(version: $0, build: nil) }
    }
}

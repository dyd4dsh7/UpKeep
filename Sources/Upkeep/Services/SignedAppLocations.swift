import Foundation
import Security

/// Publisher-bound cache and log locations. A matching folder name alone is never
/// enough to remove anything from an app's profile or Application Support.
struct SignedAppLocations: Sendable {
    let identifier: String
    private let profiles: String?
    private let electron: String?
    private let team: String

    private var profileCaches: [String] {
        if identifier == "org.mozilla.firefox" { return ["cache2"] }
        if identifier == "com.valvesoftware.steam" { return ["Cache", "Code Cache"] }
        return Self.electronCaches
    }
    private static let graphicsCaches = ["GPUCache", "DawnGraphiteCache", "DawnWebGPUCache", "GraphiteDawnCache",
                                         "GrShaderCache", "ShaderCache"]
    private static let electronCaches = ["Cache", "Code Cache"] + graphicsCaches

    /// Generic app discovery cannot claim a publisher-specific profile.
    static func reservesProfile(_ name: String) -> Bool {
        ["steam", "codex", "claude", "github desktop", "code", "discord", "docker desktop", "t3code", "t3code-v2"]
            .contains(name.lowercased())
    }

    init?(_ identifier: String) {
        self.identifier = identifier
        switch identifier {
        case "com.brave.Browser": (profiles, electron, team) = ("BraveSoftware/Brave-Browser", nil, "KL8N8XSYF4")
        case "com.brave.Browser.beta": (profiles, electron, team) = ("BraveSoftware/Brave-Browser-Beta", nil, "KL8N8XSYF4")
        case "com.google.Chrome": (profiles, electron, team) = ("Google/Chrome", nil, "EQHXZ8M8AV")
        case "com.google.Chrome.beta": (profiles, electron, team) = ("Google/Chrome Beta", nil, "EQHXZ8M8AV")
        case "com.google.Chrome.dev": (profiles, electron, team) = ("Google/Chrome Dev", nil, "EQHXZ8M8AV")
        case "com.google.Chrome.canary": (profiles, electron, team) = ("Google/Chrome Canary", nil, "EQHXZ8M8AV")
        case "org.mozilla.firefox": (profiles, electron, team) = ("Firefox/Profiles", nil, "43AQ936H96")
        case "com.microsoft.edgemac": (profiles, electron, team) = ("Microsoft Edge", nil, "UBF8T346G9")
        case "com.valvesoftware.steam": (profiles, electron, team) = ("Steam/config/htmlcache", nil, "MXGJJ98X76")
        case "com.openai.codex": (profiles, electron, team) = ("Codex", "Codex", "2DC432GLL2")
        case "com.anthropic.claudefordesktop": (profiles, electron, team) = (nil, "Claude", "Q6L2SF6YDW")
        case "com.github.GitHubClient": (profiles, electron, team) = (nil, "GitHub Desktop", "VEKTX9H2N7")
        case "com.microsoft.VSCode": (profiles, electron, team) = (nil, "Code", "UBF8T346G9")
        case "com.hnc.Discord": (profiles, electron, team) = (nil, "discord", "53Q6R32WPB")
        case "com.docker.docker": (profiles, electron, team) = (nil, "Docker Desktop", "9BNSXJN65R")
        case "com.t3tools.t3code": (profiles, electron, team) = (nil, "t3code", "ARK85ZXQ4Z")
        default: return nil
        }
    }

    func verifies(_ app: URL) -> Bool {
        var code: SecStaticCode?
        var requirement: SecRequirement?
        let policy = "anchor apple generic and identifier \"\(identifier)\" and certificate leaf[subject.OU] = \"\(team)\""
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(policy as CFString, [], &requirement) == errSecSuccess, let requirement
        else { return false }
        let flags: SecCSFlags = [.noNetworkAccess, SecCSFlags(rawValue: kSecCSDoNotValidateResources | kSecCSCheckAllArchitectures)]
        return SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess
    }

    /// Finder reveal only. Never run a tool on the strength of its name.
    static func uninstaller(for app: URL) -> URL? {
        let name = app.deletingPathExtension().lastPathComponent
        let names = ["Uninstall \(name).app", "\(name) Uninstaller.app"]
        let resources = app.appendingPathComponent("Contents/Resources", isDirectory: true)
        let candidates = names.map { app.deletingLastPathComponent().appendingPathComponent($0) }
            + (names + ["Uninstaller.app", "Uninstall.app"]).map { resources.appendingPathComponent($0) }
            + [app.appendingPathComponent("Contents/MacOS/uninstall")]
        func publisher(_ url: URL) -> String? {
            var code: SecStaticCode?
            var attributes: CFDictionary?
            let flags = SecCSFlags([.noNetworkAccess, SecCSFlags(rawValue: kSecCSDoNotValidateResources)])
            guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
                  SecStaticCodeCheckValidity(code, flags, nil) == errSecSuccess,
                  SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &attributes) == errSecSuccess,
                  let details = attributes as? [String: Any],
                  let team = details[kSecCodeInfoTeamIdentifier as String] as? String, !team.isEmpty else { return nil }
            return team
        }
        for url in candidates where (try? CleanerFile.identity(at: url)) != nil {
            if let team = publisher(app), publisher(url) == team { return url }
        }
        return nil
    }

    private func directPaths(_ kind: AppDataLocator.Kind, in library: URL) -> [URL] {
        if identifier == "com.valvesoftware.steam" {
            let root = library.appendingPathComponent("Application Support/Steam", isDirectory: true)
            if kind == .log { return [root.appendingPathComponent("logs", isDirectory: true)] }
            guard kind == .cache else { return [] }
            let images = ["appcache/librarycache", "appcache/httpcache", "appcache/avatarcache"]
            let graphics = ["config/htmlcache/GrShaderCache", "config/htmlcache/GraphiteDawnCache",
                            "config/htmlcache/ShaderCache", "config/htmlcache/Default/GPUCache",
                            "config/htmlcache/Default/DawnGraphiteCache", "config/htmlcache/Default/DawnWebGPUCache"]
            return (images + graphics).map { root.appendingPathComponent($0, isDirectory: true) }
        }
        guard let electron else { return [] }
        let root = library.appendingPathComponent("Application Support/" + electron, isDirectory: true)
        if kind == .log {
            switch identifier {
            case "com.microsoft.VSCode", "com.github.GitHubClient":
                return [root.appendingPathComponent("logs", isDirectory: true)]
            case "com.anthropic.claudefordesktop":
                return [library.appendingPathComponent("Logs/Claude", isDirectory: true)]
            default: return []
            }
        }
        guard kind == .cache else { return [] }
        var names = Self.electronCaches
        if identifier == "com.microsoft.VSCode" { names.append("CachedData") }
        // Some Claude builds link Cache to Cache.noindex. Leave the link and
        // its destination directory intact and inspect only the data store.
        if identifier == "com.anthropic.claudefordesktop" { names.append("Cache.noindex/Cache_Data") }
        var roots = [root]
        if identifier == "com.t3tools.t3code" {
            roots.append(library.appendingPathComponent("Application Support/t3code-v2", isDirectory: true))
        }
        return roots.flatMap { directory in names.map { directory.appendingPathComponent($0, isDirectory: true) } }
    }

    /// T3 Code keeps one browser profile for each project it previews.
    private var partitions: String? {
        identifier == "com.t3tools.t3code" ? "Application Support/t3code-v2/Partitions" : nil
    }

    private static func isPreview(_ name: String) -> Bool {
        name.wholeMatch(of: /t3code-preview-[0-9a-f]{20}/) != nil
    }

    private func isProfile(_ name: String) -> Bool {
        if identifier == "org.mozilla.firefox" {
            let parts = name.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
            return parts.count == 2 && parts[0].count == 8
                && parts[0].allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
                && parts[1].wholeMatch(of: /default(?:-release|-esr)?(?:-[0-9]{1,16})?/) != nil
        }
        if name == "Default" || name == "Guest Profile" { return true }
        if identifier == "com.openai.codex", name == "codex-browser-app" { return true }
        let suffix = name.dropFirst("Profile ".count)
        return name.hasPrefix("Profile ") && !suffix.isEmpty && suffix.allSatisfy { $0.isASCII && $0.isNumber }
    }

    // These two cache formats can contain tens of thousands of files.
    // Match their fixed ASCII keys directly, with no Unicode hex lookalikes.
    private static func hasHexKey(_ name: String, length: Int, suffixes: [String]) -> Bool {
        let bytes = name.utf8
        guard suffixes.contains(where: { bytes.count == length + $0.utf8.count && name.hasSuffix($0) })
        else { return false }
        return bytes.prefix(length).allSatisfy {
            (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0)
                || (UInt8(ascii: "a")...UInt8(ascii: "f")).contains($0)
        }
    }

    static let chromiumEntries: CleanerFile.EntryRule = { name, depth, directory, parent in
        if directory { return depth == 1 && name == "index-dir" }
        if depth == 2 { return parent == "index-dir" && name == "the-real-index" }
        return depth == 1 && (name == "index" || hasHexKey(name, length: 16, suffixes: ["_0", "_1", "_s"]))
    }

    static func entryRule(for url: URL, library: URL) -> CleanerFile.EntryRule? {
        if url.path == library.appendingPathComponent("Application Support/Claude/Cache.noindex/Cache_Data").path {
            return chromiumEntries
        }
        if url.path == library.appendingPathComponent("Application Support/Steam/appcache/avatarcache").path {
            return { name, depth, directory, parent in
                if directory { return depth == 1 && name.count == 2 && name.allSatisfy(\.isHexDigit) }
                return depth == 2 && name.hasPrefix(parent)
                    && hasHexKey(name, length: 40, suffixes: [".jpg", "_medium.jpg", "_full.jpg"])
            }
        }
        guard url.path == library.appendingPathComponent("Application Support/Steam/appcache/librarycache").path
        else { return nil }
        return { name, depth, directory, _ in
            if directory {
                if depth == 1 { return !name.isEmpty && name.allSatisfy(\.isNumber) }
                return depth == 2 && name.count == 40 && name.allSatisfy(\.isHexDigit)
            }
            if depth == 1 { return name == "assetcache.vdf" }
            guard depth == 2 || depth == 3 else { return false }
            if ["header.jpg", "library_600x900.jpg", "library_hero.jpg", "library_hero_blur.jpg",
                "library_header.jpg", "library_capsule.jpg", "logo.jpg", "logo.png", "markers.svg"].contains(name) {
                return true
            }
            let key = (name as NSString).deletingPathExtension
            return key.count == 40 && key.allSatisfy(\.isHexDigit)
                && ["jpg", "png", "webp", "jpeg"].contains((name as NSString).pathExtension.lowercased())
        }
    }

    func allows(_ url: URL, kind: AppDataLocator.Kind, library: URL) -> Bool {
        if directPaths(kind, in: library).contains(where: { $0.path == url.path }) { return true }
        guard kind == .cache else { return false }
        let profile = url.deletingLastPathComponent()
        if let partitions, Self.electronCaches.contains(url.lastPathComponent), Self.isPreview(profile.lastPathComponent),
           profile.deletingLastPathComponent().path == library.appendingPathComponent(partitions).path { return true }
        guard let profiles else { return false }
        return profileCaches.contains(url.lastPathComponent) && isProfile(profile.lastPathComponent)
            && profile.deletingLastPathComponent().path == library.appendingPathComponent("Caches/" + profiles).path
    }

    func candidates(_ kind: AppDataLocator.Kind, in library: URL, warnings: inout [String]) throws -> [URL] {
        var urls = directPaths(kind, in: library).filter { CleanerFile.scanExists($0, warnings: &warnings) }
        guard kind == .cache else { return urls }
        if let partitions {
            urls += try nested(in: library.appendingPathComponent(partitions, isDirectory: true), named: Self.isPreview,
                               caches: Self.electronCaches, title: "T3 Code previews", warnings: &warnings)
        }
        if let profiles {
            urls += try nested(in: library.appendingPathComponent("Caches/" + profiles, isDirectory: true), named: isProfile,
                               caches: profileCaches, title: profiles, warnings: &warnings)
        }
        return urls
    }

    private func nested(in root: URL, named matches: (String) -> Bool, caches: [String], title: String,
                        warnings: inout [String]) throws -> [URL] {
        var urls = [URL]()
        guard CleanerFile.scanExists(root, warnings: &warnings) else { return urls }
        do {
            let listing = try CleanerFile.withDirectory(root, listing: true) { fd, info in
                guard info.st_uid == geteuid() else { throw CleanerFile.Problem.unsafe }
                return try CleanerFile.boundedNames(in: fd, limit: 10_000)
            }
            if listing.truncated || listing.failure != nil {
                warnings.append("Partial profile listing in \(title). Only fully checked locations are shown.")
            }
            for profile in listing.names.filter(matches).sorted() {
                try Task.checkCancellation()
                let directory = root.appendingPathComponent(profile, isDirectory: true)
                for name in caches {
                    let url = directory.appendingPathComponent(name, isDirectory: true)
                    if CleanerFile.scanExists(url, warnings: &warnings) { urls.append(url) }
                }
            }
        } catch is CancellationError { throw CancellationError() }
        catch { warnings.append("Couldn’t inspect every profile in \(title). Other checked locations are shown.") }
        return urls
    }
}

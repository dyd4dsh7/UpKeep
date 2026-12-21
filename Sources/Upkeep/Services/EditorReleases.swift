import Foundation

/// Defold's Info.plist contains a fixed launcher version. The bundle script
/// writes the editor version and channel to Contents/Resources/config.
/// https://github.com/defold/defold/blob/dev/editor/scripts/bundle.py
struct DefoldInstallation {
    enum Channel: String, CaseIterable, Sendable { case stable, beta, alpha }
    let version: String
    let channel: Channel

    static func read(in contents: URL) -> Self? {
        let file = contents.appendingPathComponent("Resources/config")
        guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey]),
              values.isRegularFile == true, values.isSymbolicLink == false,
              let size = values.fileSize, size <= 64 * 1_024,
              let config = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        var readingBuild = false
        var fields: [String: String] = [:]
        for raw in config.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") { readingBuild = line == "[build]"; continue }
            guard readingBuild, !line.hasPrefix("#"), let split = line.firstIndex(of: "=") else { continue }
            let key = line[..<split].trimmingCharacters(in: .whitespaces)
            guard fields[key] == nil else { return nil }
            fields[key] = line[line.index(after: split)...].trimmingCharacters(in: .whitespaces)
        }
        guard fields["archive_domain"] == "d.defold.com",
              let channel = fields["channel"].flatMap(Channel.init(rawValue:)),
              let version = fields["version"], version.wholeMatch(of: /[0-9]+\.[0-9]+\.[0-9]+/) != nil
        else { return nil }
        return Self(version: version, channel: channel)
    }
}

/// Positron's product.json carries both its own release and the version of
/// Code OSS used to build it. Compare the same version-build as its updater.
struct PositronInstallation {
    let version: String
    let daily: Bool

    static func read(in contents: URL) -> Self? {
        let product = contents.appendingPathComponent("Resources/app/product.json")
        guard let data = try? Data(contentsOf: product), data.count < 2_000_000,
              let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              fields["darwinBundleIdentifier"] as? String == "co.posit.positron",
              let version = fields["positronVersion"] as? String,
              version.wholeMatch(of: /20[0-9]{2}\.[0-9]{2}\.[0-9]+/) != nil,
              let build = (fields["positronBuildNumber"] as? String) ?? (fields["positronBuildNumber"] as? Int).map(String.init),
              build.wholeMatch(of: /[1-9][0-9]*/) != nil else { return nil }

        struct Preferences: Decodable {
            let channel: String?
            enum CodingKeys: String, CodingKey { case channel = "update.positron.channel" }
        }
        var channel = ProcessInfo.processInfo.environment["POSITRON_UPDATE_CHANNEL"]
        let settings = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Positron/User/settings.json")
        if channel == nil, FileManager.default.fileExists(atPath: settings.path) {
            let decoder = JSONDecoder()
            decoder.allowsJSON5 = true
            guard let size = try? settings.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 2_000_000,
                  let data = try? Data(contentsOf: settings),
                  let preferences = try? decoder.decode(Preferences.self, from: data) else { return nil }
            channel = preferences.channel
        }
        // Positron migrated the old "prereleases" preference to "releases".
        switch channel {
        case nil, "releases", "prereleases": return Self(version: "\(version)-\(build)", daily: false)
        case "dailies": return Self(version: "\(version)-\(build)", daily: true)
        default: return nil
        }
    }
}

extension VendorUpdateClient {
    func editorRelease(_ product: VendorUpdateProduct, intel: Bool) async throws -> VendorRelease {
        let arch = intel ? "x64" : "arm64"
        let decoder = JSONDecoder()
        let unavailable = UpdateSourceError.malformedData("\(product.publisherName) did not list a compatible Mac release.")
        switch product {
        case let .defold(channel):
            struct Release: Decodable { let version, sha1: String }
            let release = try await decoder.decode(Release.self, from: metadata("https://d.defold.com/\(channel.rawValue)/info.json"))
            guard release.version.wholeMatch(of: /[0-9]+\.[0-9]+\.[0-9]+/) != nil,
                  release.sha1.wholeMatch(of: /[0-9a-f]{40}/) != nil else { throw unavailable }
            return VendorRelease(version: release.version, build: nil)
        case let .positron(daily):
            struct Release: Decodable { let version, url: String }
            let folder = daily ? "dailies" : "releases"
            let base = "https://cdn.posit.co/positron/\(folder)/mac/\(arch)"
            let release = try await decoder.decode(Release.self, from: metadata("\(base)/releases.json"))
            guard release.version.wholeMatch(of: /20[0-9]{2}\.[0-9]{2}\.[0-9]+-[0-9]+/) != nil,
                  release.url == "\(base)/Positron-darwin-\(release.version)-\(arch).zip" else { throw unavailable }
            return VendorRelease(version: release.version, build: nil)
        case let .devin(next):
            // productVersion describes the editor engine. The app kept
            // Windsurf's updater and bundle IDs when it changed its name.
            struct Release: Decodable { let windsurfVersion, url: String }
            let channel = next ? "next" : "stable"
            let platform = "darwin-\(arch)-dmg"
            let feed = "https://windsurf-\(channel).codeium.com/api/update/\(platform)/\(channel)/latest"
            let release = try await decoder.decode(Release.self, from: metadata(feed))
            let version = release.windsurfVersion
            guard let match = version.wholeMatch(of: /[0-9]+\.[0-9]+\.[0-9]+(\+next\.[0-9a-f]+)?/),
                  (match.1 != nil) == next,
                  release.url.hasPrefix("https://windsurf-stable.codeiumdata.com/\(platform)/\(channel)/"),
                  release.url.hasSuffix("/Devin-darwin-\(arch)-\(version).dmg") else { throw unavailable }
            return VendorRelease(version: version, build: nil)
        case let .trae(china):
            // TRAE's display version and the package version on disk differ.
            // Use only the stable Mac package number, with agreement across
            // regions. Exclude Solo, mobile, enterprise and the other edition.
            struct Response: Decodable {
                struct Entry: Decodable { let arch, url: String }
                struct Platform: Decodable { let versions: [Entry] }
                struct Manifest: Decodable { let darwin: Platform }
                struct Payload: Decodable { let manifest: Manifest }
                let success: Bool
                let data: Payload
            }
            let feed = "https://api.trae.ai/icube/api/v1/native/version/trae/\(china ? "cn/" : "")latest"
            let response = try await decoder.decode(Response.self, from: metadata(feed))
            let file = (china ? "TRAE_CN" : "TRAE") + "-darwin-\(arch).dmg"
            let versions = Set(response.data.manifest.darwin.versions.compactMap { entry -> String? in
                guard entry.arch == (intel ? "intel" : "apple"), entry.url.hasSuffix("/\(file)"),
                      let version = entry.url.firstMatch(of: #/\/releases/stable/([0-9]+\.[0-9]+\.[0-9]+)/darwin/#)
                else { return nil }
                return String(version.1)
            })
            guard response.success, versions.count == 1, let version = versions.first else { throw unavailable }
            return VendorRelease(version: version, build: nil)
        default: throw unavailable
        }
    }
}

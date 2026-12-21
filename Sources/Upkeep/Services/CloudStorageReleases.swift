import Foundation

/// Standalone OneDrive uses its own update rings. App Store receipts and
/// explicit Microsoft AutoUpdate registrations take priority in discovery.
enum OneDriveRing: String, Sendable {
    case production = "Production"
    case deferred = "Deferred"
    case insiders = "Insiders"

    static var supported: [Self] {
        AppCompatibility.current.permits(minimum: "15") ? [.production, .deferred, .insiders] : [.production]
    }

    static var configured: Self? {
        var selected: Self?
        for domain in ["com.microsoft.OneDriveUpdater", "com.microsoft.OneDrive"] {
            guard let value = CFPreferencesCopyAppValue("Tier" as CFString, domain as CFString) else { continue }
            guard let tier = value as? String else { return nil }
            let ring: Self
            switch tier.lowercased() {
            case "production": ring = .production
            case "enterprise", "deferred": ring = .deferred
            case "insiders": ring = .insiders
            default: return nil
            }
            if let selected, selected != ring { return nil }
            selected = ring
        }
        let ring = selected ?? .production
        return supported.contains(ring) ? ring : nil
    }

    var manifest: String {
        // The version in the name marks the first OS *after* the final
        // supported build. The two parts of Sonoma have different cutoffs.
        if !AppCompatibility.current.permits(minimum: "14.4") { return "MacOS14_4Manifest" }
        if !AppCompatibility.current.permits(minimum: "15") { return "MacOS15_0Manifest" }
        return switch self {
        case .production: "StandaloneProductManifest"
        case .deferred: "StandaloneEnterpriseManifest"
        case .insiders: "StandaloneInsidersManifest"
        }
    }
}

extension VendorUpdateClient {
    func storageRelease(for product: VendorUpdateProduct, intel: Bool, installedVersion: String?) async throws -> VendorRelease? {
        switch product {
        case .googleDrive:
            // The download URL is unversioned. Google documents release lines
            // and can roll out patch builds before publishing them generally.
            let url = URL(string: "https://knowledge.workspace.google.com/admin/drive/google-drive-for-desktop-release-notes?hl=en")!
            let page = try await String(decoding: fetch(url, key: "drive-desktop-macos"), as: UTF8.self)
            guard let release = page.firstMatch(of: /<strong>(?:Windows and )?macOS:<\/strong><\/em>\s*<em>Version ([0-9]+\.[0-9]+(?:\.[0-9]+)*)<\/em>/)
            else { throw UpdateSourceError.malformedData("Google Drive did not list a macOS release.") }
            return VendorRelease(version: String(release.1), build: nil)
        case let .dropbox(beta):
            // The generic installer redirect can serve an early build. Match
            // the official release title and the Mac download for this CPU.
            let url = URL(string: "https://community.dropbox.com/en/categories/dropbox-desktop-client-builds")!
            let page = try await String(decoding: fetch(url, key: "dropbox-desktop-builds"), as: UTF8.self)
            let posts = page.matches(of: /<a href="https:\/\/community\.dropbox\.com\/en\/discussion\/[0-9]+\/(?:stable|beta)-build-[0-9-]+">(Stable|Beta) Build ([0-9]+\.(3|4)\.[0-9]+)<\/a>/)
            guard let build = posts.first(where: { $0.1 == (beta ? "Beta" : "Stable") && $0.3 == (beta ? "3" : "4") }),
                  page.contains("www.dropbox.com%2Fdownloading%3Fbuild%3D\(build.2)%26plat%3Dmac%26type%3Dfull"
                    + (intel ? "" : "%26arch%3Darm64") + "%26buildid%3Dmain")
            else { throw UpdateSourceError.malformedData("Dropbox did not list a Mac build on this channel.") }
            return VendorRelease(version: String(build.2), build: nil)
        case let .oneDrive(ring):
            let name = ring.manifest
            let url = URL(string: "https://g.live.com/0USSDMC_W5T/\(name)")!
            let data = try await fetch(url, key: "onedrive-" + name)
            return try oneDriveRelease(from: data, installedVersion: installedVersion)
        default: return nil
        }
    }

    private func oneDriveRelease(from data: Data, installedVersion: String?) throws -> VendorRelease? {
        struct Manifest: Decodable {
            struct Entry: Decodable {
                let CFBundleShortVersionString, CFBundleVersion, MinApplicable, MaxApplicable, UniversalPkgBinaryURL: String
                let Throttle: Double
            }
            let ManifestArray: [Entry]
        }
        let entries = try PropertyListDecoder().decode(Manifest.self, from: data).ManifestArray
        guard entries.count == 1, let entry = entries.first,
              let version = entry.CFBundleShortVersionString.wholeMatch(of: /[0-9]+\.[0-9]+\.([0-9]+)/),
              let build = entry.CFBundleVersion.wholeMatch(of: /([0-9]+)\.([0-9]+)/), version.1 == build.1,
              entry.UniversalPkgBinaryURL == "https://oneclient.sfx.ms/Mac/Installers/\(version.0).\(build.2)/universal/OneDrive.pkg"
        else { throw UpdateSourceError.malformedData("OneDrive did not list an unambiguous Mac release.") }
        guard entry.Throttle == 100 else { return nil }
        if let installedVersion {
            guard VersionComparator.compare(installedVersion, entry.MinApplicable) != .orderedAscending,
                  VersionComparator.compare(installedVersion, entry.MaxApplicable) != .orderedDescending else { return nil }
        }
        return VendorRelease(version: entry.CFBundleShortVersionString, build: entry.CFBundleVersion)
    }
}

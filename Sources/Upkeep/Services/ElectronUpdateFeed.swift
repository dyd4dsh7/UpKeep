import Darwin
import Foundation

/// electron-updater reads the same channel manifest for its generic and
/// public object storage providers. It installs the update itself.
enum ElectronUpdateFeed {
    static let cacheMaximumAge: TimeInterval = 10 * 60
    static let manifestLimit = 1_024 * 1_024

    static func manifestURL(fromConfig contents: String) -> URL? {
        guard let provider = topLevelValue(named: "provider", in: contents)?.lowercased(),
              let base = baseURL(provider: provider, config: contents),
              !base.contains("${"),
              var components = URLComponents(string: base),
              components.scheme?.lowercased() == "https",
              components.user == nil, components.password == nil,
              components.host?.isEmpty == false
        else { return nil }
        guard let channel = topLevelValue(named: "channel", in: contents, missing: "latest"),
              channel.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9._-]*/) != nil else {
            return nil
        }
        components.fragment = nil
        var path = components.percentEncodedPath
        if !path.hasSuffix("/") { path += "/" }
        components.percentEncodedPath = path + "\(channel)-mac.yml"
        return components.url
    }

    // Mirror electron-builder's getS3LikeProviderBaseUrl. Private endpoints,
    // credentials and unresolved templates stay with the app's updater.
    private static func baseURL(provider: String, config: String) -> String? {
        func value(_ key: String) -> String? { topLevelValue(named: key, in: config) }
        guard config.range(of: #"(?im)^(?:endpoint|token|accessKeyId|secretAccessKey|requestHeaders)[ \t]*:"#,
                           options: .regularExpression) == nil else { return nil }
        guard topLevelValue(named: "private", in: config, missing: "false") == "false" else { return nil }
        if provider == "generic" { return value("url") }
        guard let path = topLevelValue(named: "path", in: config, missing: ""),
              path.wholeMatch(of: /[A-Za-z0-9._\/-]*/) != nil,
              !path.split(separator: "/").contains(where: { $0 == ".." || $0 == "." }) else { return nil }
        let suffix = path.isEmpty || path.hasPrefix("/") ? path : "/" + path
        let root: String
        switch provider {
        case "s3":
            guard let region = topLevelValue(named: "region", in: config, missing: ""),
                  region.wholeMatch(of: /[a-z0-9-]*/) != nil,
                  let accelerate = topLevelValue(named: "accelerate", in: config, missing: "false"),
                  ["false", "true"].contains(accelerate),
                  let bucket = value("bucket"), (3...63).contains(bucket.count),
                  bucket.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({
                      $0.wholeMatch(of: /[a-z0-9](?:[a-z0-9-]*[a-z0-9])?/) != nil
                  }) else { return nil }
            if accelerate == "true" {
                guard !bucket.contains(".") else { return nil }
                root = "https://\(bucket).s3-accelerate.amazonaws.com"
            } else if bucket.contains(".") {
                guard !region.isEmpty else { return nil }
                let host = region == "us-east-1" ? "s3" : "s3-\(region)"
                root = "https://\(host).amazonaws.com/\(bucket)"
            } else if region == "cn-north-1" {
                root = "https://\(bucket).s3.cn-north-1.amazonaws.com.cn"
            } else {
                root = "https://\(bucket).s3.amazonaws.com"
            }
        case "spaces":
            guard let name = value("name"), let region = value("region"),
                  name.wholeMatch(of: /[a-z0-9-]+/) != nil, region.wholeMatch(of: /[a-z0-9-]+/) != nil else { return nil }
            root = "https://\(name).\(region).digitaloceanspaces.com"
        case "r2":
            guard let publicURL = value("publicUrl"), let parts = URLComponents(string: publicURL),
                  parts.port == nil, parts.query == nil, parts.fragment == nil,
                  parts.host?.lowercased().hasSuffix(".r2.cloudflarestorage.com") == false else { return nil }
            root = publicURL.hasSuffix("/") ? String(publicURL.dropLast()) : publicURL
        default: return nil
        }
        return root + suffix
    }

    // electron-updater uses Node's os.release(), the Darwin kernel release.
    static let kernelVersion: String? = {
        var value = utsname()
        guard uname(&value) == 0 else { return nil }
        return withUnsafeBytes(of: &value.release) {
            String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
    }()

    /// The release version a `latest-mac.yml` manifest offers to every install.
    /// A staged rollout (`stagingPercentage` below 100) only reaches some installs,
    /// and Upkeep cannot tell whether the app's own updater would accept it, so
    /// those releases are left until the rollout finishes.
    static func version(fromManifest contents: String) -> String? {
        guard let staging = topLevelValue(named: "stagingPercentage", in: contents, missing: "100"),
              Double(staging) == 100,
              let minimum = topLevelValue(named: "minimumSystemVersion", in: contents, missing: "0"),
              let kernelVersion, minimum.wholeMatch(of: /[0-9]+(?:\.[0-9]+){0,2}/) != nil,
              !VersionComparator.isNewer(minimum, than: kernelVersion) else { return nil }
        return topLevelValue(named: "version", in: contents)
    }

    /// Hides a prerelease from a stable install unless prereleases are included.
    /// An installed prerelease is already on that channel, so it keeps its feed.
    static func offeredVersion(
        _ version: String?,
        installedVersion: String,
        includePrereleases: Bool
    ) -> String? {
        guard let version else { return nil }
        guard !includePrereleases,
              VersionComparator.isPrerelease(version),
              !VersionComparator.isPrerelease(installedVersion)
        else { return version }
        return nil
    }

    /// Nil when the manifest is valid but its release is still being staged.
    static func latestVersion(from manifestURL: URL) async throws -> String? {
        let data = try await manifestData(from: manifestURL)
        guard let contents = String(data: data, encoding: .utf8),
              topLevelValue(named: "version", in: contents) != nil
        else { throw UpdateSourceError.malformedData("The update manifest has no version.") }
        return version(fromManifest: contents)
    }

    static func manifestData(from manifestURL: URL) async throws -> Data {
        try await PublisherResponseCache.shared.data(
            for: "electron-" + manifestURL.absoluteString,
            maximumAge: cacheMaximumAge
        ) {
            var request = URLRequest(url: manifestURL)
            request.timeoutInterval = 15
            request.setValue("Upkeep/1.0", forHTTPHeaderField: "User-Agent")
            let (data, http) = try await PublisherHTTPClient.data(
                for: request,
                maximumBytes: manifestLimit
            )
            guard 200..<300 ~= http.statusCode else {
                throw UpdateSourceError.httpStatus(http.statusCode)
            }
            return data
        }
    }

    /// Reads an unindented `key: value` line. Indented keys belong to nested
    /// entries such as `files`, whose `url` is a download, not the feed.
    /// Only an absent key may use its default. Duplicate keys, templates,
    /// block scalars and partially parsed strings are not safe defaults.
    static func topLevelValue(named key: String, in contents: String, missing: String? = nil) -> String? {
        var result: String?
        for line in contents.split(whereSeparator: \.isNewline) where line.hasPrefix(key) {
            let suffix = line.dropFirst(key.count).drop(while: { $0 == " " || $0 == "\t" })
            guard suffix.first == ":" else { continue }
            guard result == nil,
                  let match = suffix.dropFirst().wholeMatch(of: /[ \t]*(['"]?)([^'"\s#]+)\1(?:[ \t]+#.*)?[ \t]*/),
                  !match.2.contains("${"), !["|", ">", "~", "null"].contains(match.2) else { return nil }
            result = String(match.2)
        }
        return result ?? missing
    }
}

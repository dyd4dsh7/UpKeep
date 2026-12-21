import Foundation

/// "gem outdated" compares version numbers without checking the selected Ruby,
/// RubyGems version or the platform of the published gem.
struct RubyGemRuntime: Sendable {
    private let ruby: String
    private let rubyGems: String
    private let platform: String
    private let systemUserSpecs: Set<String>?
    private let usesPublicRegistry: Bool
    var hasUserGems: Bool { systemUserSpecs?.contains { $0.hasSuffix(".gemspec") } == true }

    static func load(_ path: String) async -> Self? {
        // The full environment can contain authenticated source URLs. Keep it out of operation logs.
        let result = await OperationCommandLogContext.$current.withValue(nil) {
            await captureDeveloperStandardOutput(URL(fileURLWithPath: path), ["environment"])
        }
        guard result.status == 0 else { return nil }
        let lines = String(decoding: result.data, as: UTF8.self).components(separatedBy: .newlines)
        func field(_ name: String) -> String? {
            let prefix = "  - \(name): "
            return lines.first { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
        }
        guard let ruby = field("RUBY VERSION")?.split(separator: " ").first,
              let rubyGems = field("RUBYGEMS VERSION"),
              let platform = lines.firstIndex(of: "  - RUBYGEMS PLATFORMS:"),
              let sources = lines.firstIndex(of: "  - REMOTE SOURCES:") else { return nil }
        func entries(after index: Int) -> [String] {
            lines.dropFirst(index + 1).prefix { $0.hasPrefix("    ") }
                .map { String($0.trimmingCharacters(in: .whitespaces).dropFirst(2)) }
        }
        let registries = entries(after: sources)
        var specs: Set<String>?
        if path == "/usr/bin/gem" || field("RUBY EXECUTABLE")?.hasPrefix("/System/Library/Frameworks/Ruby.framework/") == true {
            guard let user = field("USER INSTALLATION DIRECTORY") else { return nil }
            specs = Set((try? FileManager.default.contentsOfDirectory(atPath: user + "/specifications")) ?? [])
        }
        return Self(ruby: String(ruby), rubyGems: rubyGems,
                    platform: entries(after: platform).last ?? "ruby",
                    systemUserSpecs: specs,
                    usesPublicRegistry: registries.count == 1 && registries.first.flatMap { URL(string: $0)?.host } == "rubygems.org")
    }

    func canManage(_ package: DeveloperPackage) -> Bool {
        guard let specs = systemUserSpecs else { return true }
        let stem = "\(package.name)-\(package.currentVersion)"
        return specs.contains(stem + ".gemspec") || specs.contains { $0.hasPrefix(stem + "-") && $0.hasSuffix(".gemspec") }
    }

    func checkedPackage(_ package: DeveloperPackage, includePrereleases: Bool = false) async -> (package: DeveloperPackage, unverified: Bool) {
        guard canManage(package) else {
            return (DeveloperPackage(name: package.name, currentVersion: package.currentVersion,
                latestVersion: package.currentVersion, manager: .rubyGems, executablePath: package.executablePath,
                installationContext: "Managed by macOS", canUpdateAutomatically: false), false)
        }
        // Keep custom registries under gem's control. Never look up their names on rubygems.org.
        guard package.isOutdated || includePrereleases, usesPublicRegistry else { return (package, false) }
        guard let versions = await versions(for: package.name, includePrereleases: includePrereleases) else {
            return (includePrereleases ? package : package.replacingLatestVersion(with: package.currentVersion), true)
        }
        let latest = versions.first {
            VersionComparator.isNewer($0, than: package.currentVersion) &&
                (includePrereleases || !VersionComparator.isNewer($0, than: package.latestVersion))
        }
        return (package.replacingLatestVersion(with: latest ?? package.currentVersion), false)
    }

    func versions(for name: String, includePrereleases: Bool) async -> [String]? {
        guard usesPublicRegistry, let encoded = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: "https://rubygems.org/api/v1/versions/\(encoded).json"),
              let data = await registryData(from: url),
              let releases = try? JSONDecoder().decode([Release].self, from: data), !releases.isEmpty else { return nil }
        let compatible = releases.filter {
            (includePrereleases || !$0.prerelease) &&
            ($0.platform == "ruby" || $0.platform == platform || platform.hasPrefix($0.platform + "-")) &&
            Self.satisfies(ruby, $0.ruby_version) && Self.satisfies(rubyGems, $0.rubygems_version)
        }
        return VersionComparator.sortedNewestFirst(Set(compatible.map(\.number)))
    }

    static func checkInstall(_ package: DeveloperPackage, version: String) async throws {
        guard let runtime = await load(package.executablePath), runtime.canManage(package) else {
            throw DeveloperPackageClient.ClientError.failed("Couldn’t confirm compatibility for \(package.name). Refresh RubyGems before retrying.")
        }
        guard runtime.usesPublicRegistry else { return }
        guard let versions = await runtime.versions(for: package.name, includePrereleases: true) else {
            throw DeveloperPackageClient.ClientError.failed("Couldn’t load published versions for \(package.name). Refresh RubyGems before retrying.")
        }
        guard versions.contains(version) else {
            throw DeveloperPackageClient.ClientError.failed("\(package.name) \(version) isn’t available for Ruby \(runtime.ruby) and RubyGems \(runtime.rubyGems) on \(runtime.platform).")
        }
    }

    private struct Release: Decodable {
        let number: String
        let platform: String
        let prerelease: Bool
        let ruby_version: String?
        let rubygems_version: String?
    }

    private static func satisfies(_ version: String, _ requirements: String?) -> Bool {
        guard let requirements else { return true }
        return requirements.split(separator: ",").allSatisfy { clause in
            let value = clause.trimmingCharacters(in: .whitespaces)
            let op = value.prefix { "<>=!~".contains($0) }
            let bound = value.dropFirst(op.count).trimmingCharacters(in: .whitespaces)
            guard bound.first?.isNumber == true else { return false }
            let order = VersionComparator.compare(version, bound)
            switch op {
            case ">=": return order != .orderedAscending
            case "<=": return order != .orderedDescending
            case ">": return order == .orderedDescending
            case "<": return order == .orderedAscending
            case "!=": return order != .orderedSame
            case "=", "": return order == .orderedSame
            case "~>":
                // ~> 2.6.1 stays within 2.6, while ~> 2.6 stays within 2.
                let parts = bound.split(separator: ".")
                return order != .orderedAscending && version.split(separator: ".").starts(with: parts.prefix(max(1, parts.count - 1)))
            default: return false
            }
        }
    }
}

func rubyGemFailure(_ output: String, fallback: String) -> String {
    let lines = output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
    if let requirement = lines.first(where: { $0.contains("requires Ruby version") || $0.contains("requires RubyGems version") }) {
        return requirement + " Choose an earlier release or switch Ruby versions."
    }
    if output.contains("yaml.h not found") {
        return "The YAML headers are missing. Install libyaml for this Ruby, then retry."
    }
    if let fatal = lines.first(where: { $0.contains("fatal error:") }) { return fatal }
    if let index = lines.firstIndex(where: { $0.hasPrefix("ERROR:") }) {
        return lines[index...].prefix(2).joined(separator: " ")
    }
    return fallback
}

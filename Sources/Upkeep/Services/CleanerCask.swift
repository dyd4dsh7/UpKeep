import CryptoKit
import Foundation

/// Before the first update check the package inventory can be empty. A direct
/// Caskroom link plus its local receipt establishes ownership without running
/// brew, refreshing the catalogue or falling back to a similar product name.
struct CleanerCask: Equatable, Sendable {
    let package: HomebrewPackage
    let effects: [String]
    let permanentRemovals: [String]
    let hasUnknownActions: Bool
    let usesTerminal: Bool
    private let receiptURL: URL
    private let executable: URL
    private let receiptDigest: Data

    /// Both execution paths and the preview share the same scoped arguments.
    /// Suppress unrelated package removal and implicit Homebrew updates.
    var command: [String] {
        ["HOMEBREW_NO_AUTOREMOVE=1", "HOMEBREW_NO_AUTO_UPDATE=1", executable.path, "uninstall", "--cask", package.brewName]
    }

    func verifyReceipt() throws {
        guard HomebrewClient.brewURL?.path == executable.path,
              let current = try? CleanerFile.readReceipt(receiptURL),
              Data(SHA256.hash(data: current)) == receiptDigest else { throw CleanerFile.Problem.changed }
    }

    @concurrent
    static func owner(of app: InstalledApp, suggested: HomebrewPackage?) async throws -> Self? {
        let manager = FileManager.default
        var match: Self?
        for prefix in ["/opt/homebrew", "/usr/local"] {
            let root = URL(fileURLWithPath: prefix + "/Caskroom", isDirectory: true)
            let tokens: [String]
            do {
                guard try CleanerFile.identity(at: root, distinguishMissing: true) != nil else { continue }
                tokens = try children(of: root)
            } catch CleanerFile.Problem.missing { continue }
            catch is CancellationError { throw CancellationError() }
            catch { throw CleanerError.cask }
            for token in tokens where !token.hasPrefix(".") {
                try Task.checkCancellation()
                let folder = root.appendingPathComponent(token, isDirectory: true)
                guard let versions = try? children(of: folder) else { continue }
                for version in versions where !version.hasPrefix(".") {
                    let directory = folder.appendingPathComponent(version, isDirectory: true)
                    guard let files = try? children(of: directory) else { continue }
                    for name in files where name.hasSuffix(".app") {
                        let link = directory.appendingPathComponent(name)
                        guard let destination = try? manager.destinationOfSymbolicLink(atPath: link.path),
                              URL(fileURLWithPath: destination, relativeTo: directory).standardizedFileURL.path == app.url.path
                        else { continue }
                        let receipt = folder.appendingPathComponent(".metadata/INSTALL_RECEIPT.json")
                        guard match == nil, suggested == nil || suggested?.token == token,
                              let brew = HomebrewClient.brewURL, brew.path == prefix + "/bin/brew",
                              token.first?.isLetter == true || token.first?.isNumber == true,
                              token.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "+-@._".contains($0)) }),
                              files.filter({ $0.hasSuffix(".app") }).count == 1,
                              let data = try? CleanerFile.readReceipt(receipt),
                              let local = try? JSONDecoder().decode(Receipt.self, from: data),
                              local.source.version == version, local.source.tap == "homebrew/cask" || suggested?.tap == local.source.tap
                        else { throw CleanerError.cask }
                        let package = HomebrewPackage(token: token, displayName: app.name, description: nil, homepage: nil,
                            license: nil, installedVersion: version, currentVersion: version, kind: .cask,
                            isOutdated: false, isDependency: false, dependencies: [], tap: local.source.tap,
                            appArtifactNames: [name])
                        match = Self(package: package, executable: brew, receiptURL: receipt, receipt: data)
                    }
                }
            }
        }
        if suggested != nil, match == nil { throw CleanerError.cask }
        return match
    }

    /// Interpret only declarative, installed metadata. Never extract or
    /// execute scripts, expand globs, or use receipt paths as cleanup targets.
    private init(package: HomebrewPackage, executable: URL, receiptURL: URL, receipt: Data) {
        self.package = package
        self.executable = executable
        self.receiptURL = receiptURL
        receiptDigest = Data(SHA256.hash(data: receipt))
        let object = try? JSONSerialization.jsonObject(with: receipt) as? [String: Any]
        let artifacts = object?["uninstall_artifacts"] as? [[String: Any]]
        var unknown = artifacts == nil || object?["uninstall_flight_blocks"] as? Bool != false
        var mayRequireAdmin = unknown
        var notes: [String] = []
        var permanent: [String] = []
        let actions = ["delete": "Delete", "rmdir": "Remove empty folder", "launchctl": "Unload service",
                       "pkgutil": "Remove package", "trash": "Move to Trash", "quit": "Quit",
                       "login_item": "Remove login item", "kext": "Unload extension"]
        for artifact in artifacts ?? [] {
            if !artifact.keys.allSatisfy({ ["app", "binary", "zap", "uninstall"].contains($0) }) { unknown = true }
            if let binary = (artifact["binary"] as? [Any])?.first as? String {
                let options = (artifact["binary"] as? [Any])?.dropFirst().first as? [String: Any]
                let link = URL(fileURLWithPath: options?["target"] as? String ?? binary).lastPathComponent
                if !link.isEmpty, link.count <= 255, link.rangeOfCharacter(from: .controlCharacters) == nil {
                    notes.append("Unlink command · \(link)")
                } else { unknown = true }
            } else if artifact["binary"] != nil { unknown = true }
            guard let uninstall = artifact["uninstall"] else { continue }
            mayRequireAdmin = true
            guard let rules = uninstall as? [[String: Any]] else { unknown = true; continue }
            for rule in rules {
                for key in rule.keys.sorted() {
                    guard let label = actions[key] else { unknown = true; continue }
                    let values = rule[key] as? [String] ?? (rule[key] as? String).map { [$0] } ?? []
                    if values.isEmpty { unknown = true }
                    for value in values {
                        guard !value.isEmpty, value.count <= 512, value.rangeOfCharacter(from: .controlCharacters) == nil
                        else { unknown = true; continue }
                        if key == "delete" || key == "pkgutil" {
                            permanent.append("\(label) · \(value)")
                        } else {
                            notes.append("\(label) · \(value)")
                        }
                    }
                }
            }
        }
        effects = Array(notes.prefix(40))
        permanentRemovals = Array(permanent.prefix(40))
        hasUnknownActions = unknown || notes.count > effects.count || permanent.count > permanentRemovals.count
        usesTerminal = mayRequireAdmin || hasUnknownActions
    }

    private static func children(of folder: URL) throws -> [String] {
        try CleanerFile.withDirectory(folder, listing: true) { fd, _ in try CleanerFile.names(in: fd) }
    }

    private struct Receipt: Decodable {
        struct Source: Decodable {
            let tap: String
            let version: String
        }
        let source: Source
    }
}

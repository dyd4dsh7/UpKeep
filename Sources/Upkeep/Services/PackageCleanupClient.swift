import Foundation

enum PackageCleanupKind: String, CaseIterable, Sendable {
    case homebrew = "Homebrew"
    case npm
    case pnpm
    case uv

    var checkArguments: [String] {
        switch self {
        case .homebrew: ["cleanup", "--dry-run"]
        case .npm: ["config", "get", "cache"]
        case .pnpm: ["store", "path"]
        case .uv: ["cache", "dir"]
        }
    }

    private var command: String { self == .homebrew ? "brew" : rawValue }
    var checkDescription: String { ([command] + checkArguments).joined(separator: " ") }
    var commandDescription: String { ([command] + cleanupArguments(for: self)).joined(separator: " ") }

    var confirmationMessage: String {
        switch self {
        case .homebrew:
            "Homebrew will remove stale locks, outdated downloads, and old installed formula versions."
        case .npm:
            "npm will verify cached packages and remove unused data. It can download packages again as needed."
        case .pnpm:
            "pnpm will remove packages that are not referenced by any project. They will be downloaded again if needed."
        case .uv:
            "uv will remove unused cache entries and disposable centralized project environments. They will be recreated if needed."
        }
    }
}

struct PackageCleanupTarget: Identifiable, Hashable, Sendable {
    let kind: PackageCleanupKind
    let executablePath: String

    var id: String { "\(kind.rawValue):\(executablePath)" }
    var title: String { kind.rawValue }
    var commandDescription: String { kind.commandDescription }

    static func available(
        homebrewURL: URL?,
        installedManagers: [DeveloperPackageManager],
        packages: [DeveloperPackage]
    ) -> [PackageCleanupTarget] {
        var targets: [PackageCleanupTarget] = []
        if let homebrewURL {
            targets.append(PackageCleanupTarget(kind: .homebrew, executablePath: homebrewURL.path))
        }

        let supportedManagers: [(DeveloperPackageManager, PackageCleanupKind)] = [
            (.npm, .npm), (.pnpm, .pnpm), (.uv, .uv)
        ]
        for (manager, kind) in supportedManagers where installedManagers.contains(manager) {
            let packagePath = packages.first { $0.manager == manager }?.executablePath
            if let executablePath = packagePath ?? detectedCleanupExecutable(for: manager) {
                targets.append(PackageCleanupTarget(kind: kind, executablePath: executablePath))
            }
        }
        return targets
    }
}

struct PackageCleanupResult: Identifiable, Equatable, Sendable {
    let id = UUID()
    let target: PackageCleanupTarget
    let bytesFreed: Int64
    var measurement: CleanupMeasurement = .reported

    var title: String { "\(target.title) Cleanup Complete" }
    var message: String {
        switch measurement {
        case .unknown: return "Cleanup finished. Recovered disk space could not be measured."
        case .reported:
            return "The manager reported \(ByteCountFormatter.string(fromByteCount: bytesFreed, countStyle: .file)) reclaimed."
        case .cacheEstimate:
            guard bytesFreed > 0 else { return "Cleanup finished. No decrease in cache size was measured. Other cache activity may affect this estimate." }
            return "The cache footprint decreased by approximately \(ByteCountFormatter.string(fromByteCount: bytesFreed, countStyle: .file)). Other cache activity may affect this estimate."
        }
    }
}

enum CleanupMeasurement: Equatable, Sendable { case reported, cacheEstimate, unknown }

enum PackageCleanupEstimateBasis: Equatable, Sendable {
    case reclaimable
    case cacheFootprintOnly
    case unavailable
}

struct PackageCleanupEstimate: Identifiable, Equatable, Sendable {
    let id = UUID()
    let target: PackageCleanupTarget
    let bytes: Int64
    let basis: PackageCleanupEstimateBasis

    var formattedSize: String {
        basis == .unavailable ? "Unavailable" : ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    var measurementTitle: String {
        switch basis {
        case .reclaimable: "Estimated space to recover"
        case .cacheFootprintOnly: target.kind == .pnpm ? "Current store size" : "Current cache size"
        case .unavailable: "Cleanup estimate"
        }
    }

    var shouldOfferCleanup: Bool {
        basis != .reclaimable || bytes > 0
    }

    var confirmationMessage: String {
        switch basis {
        case .unavailable:
            return "The amount of space \(target.title) can recover is unavailable."
        case .reclaimable:
            if bytes == 0 {
                return "Homebrew's dry run found no files that can currently be removed."
            }
            return "Estimated cleanup size: \(formattedSize)."
        case .cacheFootprintOnly:
            return "Cleanup estimate unavailable. \(formattedSize) is the total size of the \(target.kind.cleanupSubject), not the amount cleanup will remove."
        }
    }

    var cleanupConfirmationMessage: String {
        "\(confirmationMessage) The files identified by the package manager will be removed. This cannot be undone in Upkeep."
    }
}

extension PackageCleanupKind {
    var cleanupSubject: String {
        switch self {
        case .homebrew: "Homebrew"
        case .npm: "npm Cache"
        case .pnpm: "pnpm Store"
        case .uv: "uv Cache"
        }
    }
}

struct PackageCleanupClient: Sendable {
    @concurrent
    func scan(_ target: PackageCleanupTarget) async throws -> PackageCleanupEstimate {
        try Task.checkCancellation()
        if target.kind == .homebrew {
            let result = await captureDeveloperCommandAsync(
                URL(fileURLWithPath: target.executablePath), target.kind.checkArguments, qos: .userInitiated
            )
            try Task.checkCancellation()
            guard result.status == 0 else { throw scanError(target, result.data) }
            return homebrewCleanupEstimate(target: target, output: String(decoding: result.data, as: UTF8.self))
        }
        let cache = try await cacheDirectory(for: target)
        return PackageCleanupEstimate(target: target, bytes: try directoryAllocatedSize(at: cache), basis: .cacheFootprintOnly)
    }

    @concurrent
    func cleanup(_ target: PackageCleanupTarget) async throws -> PackageCleanupResult {
        let executable = URL(fileURLWithPath: target.executablePath)
        try Task.checkCancellation()
        let cache = target.kind == .homebrew ? nil : try? await cacheDirectory(for: target)
        let before = cache.flatMap { try? directoryAllocatedSize(at: $0) }
        try Task.checkCancellation()
        let result = await captureDeveloperCommandAsync(
            executable,
            cleanupArguments(for: target.kind),
            qos: .userInitiated
        )
        guard result.status == 0 else {
            let output = String(data: result.data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw CleanupError.failed(
                output?.isEmpty == false ? output! : "\(target.title) cleanup failed."
            )
        }

        let output = String(data: result.data, encoding: .utf8) ?? ""
        let reported = cleanupReportedBytes(in: output)
        let after = reported == nil && before != nil ? cache.flatMap { try? directoryAllocatedSize(at: $0) } : nil
        return cleanupMeasurement(target: target, reported: reported, before: before, after: after)
    }

    private func cacheDirectory(for target: PackageCleanupTarget) async throws -> URL {
        // Warnings on stderr must not become part of the directory name.
        let result = await captureDeveloperStandardOutput(
            URL(fileURLWithPath: target.executablePath), target.kind.checkArguments
        )
        try Task.checkCancellation()
        guard result.status == 0 else { throw scanError(target, result.data) }
        guard let path = String(data: result.data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              path.hasPrefix("/"), !path.contains(where: \.isNewline), !path.contains("\0") else {
            throw CleanupError.failed("\(target.title) did not report a valid cache location.")
        }
        let directory = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
        guard directory.path != "/" else { throw CleanupError.failed("The cache location points to the entire disk.") }
        return directory
    }

    private func scanError(_ target: PackageCleanupTarget, _ data: Data) -> CleanupError {
        let output = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return .failed(output?.isEmpty == false ? output! : "\(target.title) cleanup scan failed.")
    }

    enum CleanupError: LocalizedError {
        case failed(String)

        var errorDescription: String? {
            if case let .failed(message) = self { return message }
            return nil
        }
    }
}

func homebrewCleanupEstimate(target: PackageCleanupTarget, output: String) -> PackageCleanupEstimate {
    if let bytes = cleanupReportedBytes(in: output) {
        return PackageCleanupEstimate(target: target, bytes: bytes, basis: .reclaimable)
    }
    return PackageCleanupEstimate(target: target, bytes: 0, basis: .unavailable)
}

func cleanupArguments(for kind: PackageCleanupKind) -> [String] {
    switch kind {
    case .homebrew: ["cleanup"]
    case .npm: ["cache", "verify"]
    case .pnpm: ["store", "prune"]
    case .uv: ["cache", "prune"]
    }
}

private let cleanupSizePattern = try? NSRegularExpression(
    pattern: #"([0-9]+(?:\.[0-9]+)?)\s*(bytes?|[kmgt]i?b)\b"#, options: .caseInsensitive
)

func cleanupReportedBytes(in output: String) -> Int64? {
    guard let regex = cleanupSizePattern else { return nil }
    var largest: Int64?
    output.enumerateLines { value, _ in
        let line = value.lowercased()
        guard line.contains("freed") || line.contains("would free") || line.contains("removed") ||
            line.contains("reclaimed") || line.contains("garbage-collected") else { return }
        regex.enumerateMatches(in: value, range: NSRange(value.startIndex..., in: value)) { match, _, _ in
            guard let match, let numberRange = Range(match.range(at: 1), in: value),
                  let unitRange = Range(match.range(at: 2), in: value),
                  let number = Double(value[numberRange]) else { return }
            let unit = value[unitRange].lowercased()
            let multiplier: Double = switch unit {
            case "kb": 1_000
            case "kib": 1_024
            case "mb": 1_000_000
            case "mib": 1_048_576
            case "gb": 1_000_000_000
            case "gib": 1_073_741_824
            case "tb": 1_000_000_000_000
            case "tib": 1_099_511_627_776
            default: 1
            }
            let bytes = number * multiplier
            guard bytes.isFinite, bytes >= 0, bytes < Double(Int64.max) else { return }
            largest = max(largest ?? 0, Int64(bytes))
        }
    }
    return largest
}

func cleanupMeasurement(target: PackageCleanupTarget, reported: Int64?, before: Int64?, after: Int64?) -> PackageCleanupResult {
    if let reported, reported >= 0 { return PackageCleanupResult(target: target, bytesFreed: reported) }
    guard let before, let after, before >= 0, after >= 0 else {
        return PackageCleanupResult(target: target, bytesFreed: 0, measurement: .unknown)
    }
    return PackageCleanupResult(target: target, bytesFreed: max(0, before - after), measurement: .cacheEstimate)
}

private func detectedCleanupExecutable(for manager: DeveloperPackageManager) -> String? {
    let fileManager = FileManager.default
    let home = fileManager.homeDirectoryForCurrentUser
    let name: String
    let extra: [String]
    switch manager {
    case .npm, .pnpm:
        name = manager.assetName
        let nvmRoot = home.appendingPathComponent(".nvm/versions/node", isDirectory: true)
        let nvmVersions = (try? fileManager.contentsOfDirectory(at: nvmRoot, includingPropertiesForKeys: nil)) ?? []
        extra = nvmVersions.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedDescending }
            .map { $0.appendingPathComponent("bin/\(name)").path }
            + [home.appendingPathComponent("Library/pnpm/\(name)").path]
    case .uv:
        name = "uv"
        extra = [home.appendingPathComponent(".local/bin/uv").path]
    default:
        return nil
    }
    return (extra + ["/opt/homebrew/bin/\(name)", "/usr/local/bin/\(name)", "/usr/bin/\(name)"])
        .first { fileManager.isExecutableFile(atPath: $0) }
}

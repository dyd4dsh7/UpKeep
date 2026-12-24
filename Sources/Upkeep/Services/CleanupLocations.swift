import Darwin
import Foundation

extension CleanerScan {
    // Do not let an unverified parent swallow a known cache, updater or
    // app profile. Only a direct reverse-DNS cache/log folder can be unlocked.
    static func unverifiedLocation(_ url: URL, id: String, kind: Kind, library: URL) -> Bool {
        guard kind == .cache || kind == .log, AppDataLocator.validIdentifier(id),
              id.split(separator: ".").count >= 3, url.path == kind.url(for: id, library: library).path else { return false }
        let name = id.lowercased()
        return name != "org.swift.swiftpm" && ![".log", ".noindex", ".plist", ".shipit", ".backup", ".updater"].contains {
            name.hasSuffix($0)
        }
    }

    func unverifiedProtection(_ id: String, current: RunningApplications? = nil) -> String? {
        if incompleteInventory { return Self.inventoryWarning }
        let identifier = id.lowercased()
        func related(_ value: String) -> Bool {
            let other = value.lowercased()
            return other == identifier || other.hasPrefix(identifier + ".") || identifier.hasPrefix(other + ".")
        }
        if namedApps[identifier] != nil || installed.keys.contains(where: related)
            || (current ?? running).identifiers.contains(where: related) || Self.otherCopy(of: id, except: nil) {
            return "May belong to an installed app or a running helper. Check this folder in Finder."
        }
        return nil
    }

    func developerItems(groups: Set<CleanupGroup>, result: inout CleanupScan) throws {
        for cache in try DeveloperCache.locations(in: library, groups: groups, warnings: &result.warnings) {
            try Task.checkCancellation()
            let url = cache.url(in: library)
            guard !result.exclusions.excludes(url, protectContents: true),
                  CleanerFile.scanExists(url, warnings: &result.warnings) else { continue }
            let owner = Owner(name: cache.name, identifier: "", appPath: nil)
            do {
                let file = try CleanerFile.preview(url, regularFileOnly: cache.isArchive)
                guard cache.permits(file) else {
                    if cache.isArchive { continue }
                    throw CleanerFile.Problem.unsafe
                }
                guard file.identity.device == (try CleanerFile.identity(at: library))?.device
                else { throw CleanerFile.Problem.unsafe }
                guard file.count > 0, file.bytes > 0 else { continue }
                let reason = cache.protection(running: running, file: file)
                let recentOnly = reason != nil && cache.protection(running: running) == nil
                result.items.append(Item(url: url, kind: .cache, owner: owner, file: file,
                    protection: reason, source: .developer, resolution: recentOnly ? .review : nil, developer: cache,
                    lock: recentOnly ? .recent : running.uncheckedTools.contains(cache.manager) ? .unknownActivity : .active))
            } catch is CancellationError { throw CancellationError() }
            catch {
                result.items.append(Item(url: url, kind: .cache, owner: owner, file: nil,
                    protection: error.localizedDescription, source: .developer, developer: cache, lock: .inspectionFailure(error)))
            }
        }
    }

    func reportItems(result: inout CleanupScan) throws {
        for scope in CachedReport.allCases {
            try appendReports(scope, result: &result)
        }
    }

    private func appendReports(_ scope: CachedReport, result: inout CleanupScan) throws {
        let root = scope.directory(in: library)
        guard !result.exclusions.excludes(root),
              CleanerFile.scanExists(root, warnings: &result.warnings) else { return }
        do {
            let listing = try CleanerFile.withDirectory(root, listing: true) { fd, folder in
                guard folder.st_uid == geteuid() else { throw CleanerFile.Problem.unsafe }
                return try CleanerFile.boundedNames(in: fd, limit: 10_000)
            }
            if listing.truncated {
                result.warnings.append("Only 10,000 entries were checked in \(scope.title).")
            }
            if listing.failure != nil {
                result.warnings.append("Couldn’t finish listing \(scope.title). Only fully checked reports are shown.")
            }
            for name in listing.names {
                try Task.checkCancellation()
                let url = root.appendingPathComponent(name, isDirectory: false)
                guard !result.exclusions.excludes(url), scope.permits(name),
                      let file = try? CleanerFile.read(url, regularFileOnly: true),
                      scope.permits(file), file.bytes > 0 else { continue }
                result.items.append(Item(url: url, kind: .log, owner: Owner(name: name, identifier: "", appPath: nil),
                                         file: file, protection: nil, source: .report, report: scope))
            }
        } catch is CancellationError { throw CancellationError() }
        catch { result.warnings.append("Couldn’t check \(scope.title). Upkeep left these files alone.") }
    }
}

enum CachedReport: String, CaseIterable, Sendable {
    case diagnostics = "Library/Logs/DiagnosticReports"
    case retired = "Library/Logs/DiagnosticReports/Retired"
    case npm = ".npm/_logs"
    case actions = ".cache/gh"

    var title: String {
        switch self {
        case .diagnostics, .retired: "Diagnostic reports"
        case .npm: "npm debug logs"
        case .actions: "GitHub Actions logs"
        }
    }
    var days: Int { self == .actions ? 30 : 7 }

    func directory(in library: URL) -> URL {
        library.deletingLastPathComponent().appendingPathComponent(rawValue, isDirectory: true)
    }

    func permits(_ name: String) -> Bool {
        guard !name.hasPrefix("."), !name.contains(where: \.isNewline) else { return false }
        switch self {
        case .diagnostics, .retired:
            return ["ips", "crash", "diag", "spin", "hang"].contains((name as NSString).pathExtension)
        case .npm:
            return name.wholeMatch(of: /[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}_[0-9]{2}_[0-9]{2}_[0-9]{3}Z-debug-[0-9]+\.log/) != nil
        case .actions:
            return name.wholeMatch(of: /run-log-[0-9]+-[0-9]+\.zip/) != nil
        }
    }

    func permits(_ file: CleanerFile) -> Bool {
        !file.isDirectory && file.lastChange.timeIntervalSinceNow <= -Double(days) * 86_400
    }

    static func match(_ url: URL, library: URL) -> Self? {
        allCases.first { $0.directory(in: library).path == url.deletingLastPathComponent().path && $0.permits(url.lastPathComponent) }
    }
}

extension CleanerFile {
    static func checkClosed(_ url: URL) throws {
        var pid: pid_t = 0
        let bytes = proc_listpidspath(UInt32(PROC_ALL_PIDS), 0, url.path, UInt32(PROC_LISTPIDSPATH_EXCLUDE_EVTONLY),
                                      &pid, Int32(MemoryLayout<pid_t>.stride))
        guard bytes == 0 else { throw bytes > 0 ? CleanerError.inUse : CleanerError.processes }
    }
}

extension CleanupSource {
    /// The identical allowlist gates scanning, the final move and recovery.
    func allows(_ url: URL, owner: String?, library: URL, location: FileScanLocation? = nil,
                electron: ElectronCacheProfile? = nil) -> Bool {
        guard url.isFileURL, url.path == url.standardizedFileURL.path, !url.path.utf8.contains(0) else { return false }
        switch self {
        case .application:
            guard let owner else { return false }
            return AppDataLocator.Kind.allCases.contains {
                $0.allows(url, identifier: owner, library: library, electron: electron)
            }
        case .unverified:
            guard let owner else { return false }
            return [AppDataLocator.Kind.cache, .log].contains {
                CleanerScan.unverifiedLocation(url, id: owner, kind: $0, library: library)
            }
        case .developer: return DeveloperCache.match(url, library: library) != nil
        case .project: return ProjectCache.match(url, library: library) != nil
        case .report: return CachedReport.match(url, library: library) != nil
        case .installer, .largeFile, .duplicate, .archive, .screenCapture, .partialDownload:
            return DownloadScan(library: library).allows(url, source: self, location: location)
        }
    }
}

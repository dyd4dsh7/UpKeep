import AppKit

struct RunningApplications: Equatable {
    var identifiers: Set<String>
    var paths: Set<String>
    var activeTools: Set<String> = []
    var uncheckedTools: Set<String> = []
    var buildPaths: Set<String> = []
    var buildPathsIncomplete = false
    var scratchPaths: Set<String> = []

    func contains(_ app: InstalledApp) -> Bool {
        matches(app, path: app.url.resolvingSymlinksInPath().standardizedFileURL.path)
    }

    func containsForDisplay(_ app: InstalledApp) -> Bool {
        matches(app, path: app.discoveredPath)
    }

    private func matches(_ app: InstalledApp, path: @autoclosure () -> String) -> Bool {
        if let identifier = app.bundleIdentifier, identifiers.contains(identifier) { return true }
        return !paths.isEmpty && paths.contains(path())
    }
}

@MainActor
protocol ApplicationLifecycleManaging: Sendable {
    func runningApplications() -> RunningApplications
    func quit(_ apps: [InstalledApp]) async throws
}

struct WorkspaceApplicationLifecycle: ApplicationLifecycleManaging {
    func runningApplications() -> RunningApplications {
        var identifiers = Set<String>()
        var paths = Set<String>()
        var seenURLs = Set<URL>()
        for process in NSWorkspace.shared.runningApplications where !process.isTerminated {
            if let id = process.bundleIdentifier { identifiers.insert(id) }
            if let url = process.bundleURL, seenURLs.insert(url).inserted {
                paths.insert(url.resolvingSymlinksInPath().standardizedFileURL.path)
            }
        }
        return RunningApplications(identifiers: identifiers, paths: paths)
    }

    func quit(_ apps: [InstalledApp]) async throws {
        guard !apps.contains(where: \.isUpkeep) else { throw LifecycleError.cannotQuitUpkeep }
        let targets = RunningApplications(
            identifiers: Set(apps.compactMap(\.bundleIdentifier)),
            paths: Set(apps.map { $0.url.resolvingSymlinksInPath().standardizedFileURL.path })
        )
        let processes = NSWorkspace.shared.runningApplications.filter { process in
            if let identifier = process.bundleIdentifier, targets.identifiers.contains(identifier) { return true }
            return process.bundleURL.map { targets.paths.contains($0.resolvingSymlinksInPath().standardizedFileURL.path) } ?? false
        }
        guard !processes.contains(where: { $0.processIdentifier == ProcessInfo.processInfo.processIdentifier }) else {
            throw LifecycleError.cannotQuitUpkeep
        }
        for process in processes where !process.isTerminated { process.terminate() }
        for _ in 0..<40 {
            // While a target is still quitting, skip enumerating and resolving
            // every running bundle. Check for relaunches before reporting success.
            if processes.allSatisfy(\.isTerminated) {
                let snapshot = runningApplications()
                if !apps.contains(where: snapshot.contains) { return }
            }
            try await Task.sleep(for: .milliseconds(250))
        }
        let snapshot = runningApplications()
        let remaining = apps.filter(snapshot.contains)
        if !remaining.isEmpty { throw LifecycleError.couldNotQuit(remaining.map(\.name)) }
    }

    enum LifecycleError: LocalizedError {
        case cannotQuitUpkeep
        case couldNotQuit([String])
        var errorDescription: String? {
            switch self {
            case .cannotQuitUpkeep: "Upkeep cannot quit itself to perform an update. Download its signed release and replace it after quitting."
            case let .couldNotQuit(names): "Could not quit \(names.formatted()). Quit these apps manually, then try again."
            }
        }
    }
}

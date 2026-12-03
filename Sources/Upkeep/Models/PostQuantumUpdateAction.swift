import Foundation

/// Updates in Upkeep's own inventory that can fix a post-quantum finding.
/// Offers are re-read from the current inventory, never from the finding.
@MainActor extension UpkeepStore {
    func postQuantumUpdates(for finding: PostQuantumFinding) -> [BatchUpdateItem] {
        guard finding.status == .actionNeeded else { return [] }
        var items: [BatchUpdateItem] = []
        if finding.kind == .browser || finding.kind == .app, let path = finding.path,
           let app = apps.first(where: { $0.url.path == path }),
           let update = visibleUpdate(for: app), !isUpdating(update) {
            items.append(.application(update))
        }
        for token in finding.homebrewFormulae {
            if let package = homebrewPackages.first(where: { $0.kind == .formula && $0.token == token }),
               package.isOutdated, !isExcluded(package), !isWorking(.homebrewPackage(package.id)) {
                items.append(.homebrew(package))
            }
        }
        if let path = finding.path, finding.homebrewFormulae.isEmpty {
            let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
            if let package = developerPackages.first(where: {
                $0.isOutdated && URL(fileURLWithPath: $0.executablePath).resolvingSymlinksInPath().path == resolved
            }), !isExcluded(package), !isWorking(.developerPackage(package.id)) {
                items.append(.developer(package))
            }
        }
        return items
    }

    /// Every update that can help, one per installation.
    var postQuantumBatchUpdateItems: [BatchUpdateItem] {
        var seen: Set<String> = []
        return postQuantumState.findings.flatMap(postQuantumUpdates(for:))
            .filter { seen.insert($0.id).inserted }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    var hasMacOSUpdate: Bool { macOSUpdates.contains { !$0.isFullInstaller } }

    func checkPostQuantum() {
        #if DEBUG
        // Fixture screenshots use a made-up Mac, never this one.
        if UIFixture.enabled {
            postQuantumState.start(apps: UIFixture.postQuantumApps, inspector: UIFixture.postQuantumInspector)
            return
        }
        #endif
        postQuantumState.start(apps: apps)
    }
}

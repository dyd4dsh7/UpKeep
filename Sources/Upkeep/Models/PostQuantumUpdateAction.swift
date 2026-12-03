import Foundation

/// The inventory indexed once, so a redraw can find offers for every finding
/// without rescanning every app and resolving every tool's links each time.
struct PostQuantumUpdateLookup {
    fileprivate let appsByPath: [String: InstalledApp]
    fileprivate let formulaeByToken: [String: HomebrewPackage]
    fileprivate let outdatedDeveloperByPath: [String: DeveloperPackage]
}

/// Updates in Upkeep's own inventory that can fix a post-quantum finding.
/// Offers are re-read from the current inventory, never from the finding.
@MainActor extension UpkeepStore {
    func postQuantumUpdateLookup() -> PostQuantumUpdateLookup {
        func firstWins<Value>(_ pairs: some Sequence<(String, Value)>) -> [String: Value] {
            Dictionary(pairs, uniquingKeysWith: { first, _ in first })
        }
        return PostQuantumUpdateLookup(
            appsByPath: firstWins(apps.lazy.map { ($0.url.path, $0) }),
            formulaeByToken: firstWins(homebrewPackages.lazy.filter { $0.kind == .formula }.map { ($0.token, $0) }),
            outdatedDeveloperByPath: firstWins(developerPackages.lazy.filter(\.isOutdated).map {
                (URL(fileURLWithPath: $0.executablePath).resolvingSymlinksInPath().path, $0)
            }))
    }

    func postQuantumUpdates(for finding: PostQuantumFinding) -> [BatchUpdateItem] {
        postQuantumUpdates(for: finding, in: postQuantumUpdateLookup())
    }

    func postQuantumUpdates(for finding: PostQuantumFinding, in lookup: PostQuantumUpdateLookup) -> [BatchUpdateItem] {
        guard finding.status == .actionNeeded else { return [] }
        var items: [BatchUpdateItem] = []
        if finding.kind == .browser || finding.kind == .app, let path = finding.path,
           let app = lookup.appsByPath[path],
           let update = visibleUpdate(for: app), !isUpdating(update) {
            items.append(.application(update))
        }
        for token in finding.homebrewFormulae {
            if let package = lookup.formulaeByToken[token],
               package.isOutdated, !isExcluded(package), !isWorking(.homebrewPackage(package.id)) {
                items.append(.homebrew(package))
            }
        }
        if let path = finding.path, finding.homebrewFormulae.isEmpty,
           let package = lookup.outdatedDeveloperByPath[URL(fileURLWithPath: path).resolvingSymlinksInPath().path],
           !isExcluded(package), !isWorking(.developerPackage(package.id)) {
            items.append(.developer(package))
        }
        return items
    }

    /// Offers for every finding that has one, keyed by finding ID.
    func postQuantumOffers(for findings: [PostQuantumFinding]) -> [String: [BatchUpdateItem]] {
        let needed = findings.filter { $0.status == .actionNeeded }
        guard !needed.isEmpty else { return [:] }
        let lookup = postQuantumUpdateLookup()
        var offers: [String: [BatchUpdateItem]] = [:]
        for finding in needed {
            let items = postQuantumUpdates(for: finding, in: lookup)
            if !items.isEmpty { offers[finding.id] = items }
        }
        return offers
    }

    /// Every update that can help, one per installation.
    func postQuantumBatchUpdateItems(for findings: [PostQuantumFinding], from offers: [String: [BatchUpdateItem]]) -> [BatchUpdateItem] {
        var seen: Set<String> = []
        return findings.flatMap { offers[$0.id] ?? [] }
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

import Foundation

/// Uses the current inventory/update offer, never a version or command supplied by an advisory.
enum CVEUpdateAction {
    case application(AvailableUpdate)
    case homebrew(HomebrewPackage)
    case developer(DeveloperPackage)

    var title: String {
        switch self {
        case let .application(update): update.actionTitle
        case .homebrew: "Update"
        case let .developer(package): package.canUpdateAutomatically ? "Update" : "View Update"
        }
    }
    var version: String {
        switch self {
        case let .application(update): update.displayAvailableVersion
        case let .homebrew(package): package.currentVersion
        case let .developer(package): package.latestVersion
        }
    }
    var batchItem: BatchUpdateItem {
        switch self {
        case let .application(update): .application(update)
        case let .homebrew(package): .homebrew(package)
        case let .developer(package): .developer(package)
        }
    }
    var operation: OperationID {
        switch self {
        case let .application(update): .applicationUpdate(update.id)
        case let .homebrew(package): .homebrewPackage(package.id)
        case let .developer(package): .developerPackage(package.id)
        }
    }
}

@MainActor extension UpkeepStore {
    func cveUpdateAction(for item: CVEInventoryItem) -> CVEUpdateAction? {
        guard let result = cveScanState.resultsByID[item.id], !result.advisories.isEmpty,
              result.item.hasSameCheckIdentity(as: item) else { return nil }
        return currentOffer(for: item)
    }

    private func currentOffer(for item: CVEInventoryItem) -> CVEUpdateAction? {
        if let id = item.id.removingPrefix("app|"), let app = app(forID: id),
           item.hasSameCheckIdentity(as: CVEInventoryItem(app)),
           let update = visibleUpdate(for: app),
           item.hasSameCheckIdentity(as: CVEInventoryItem(update.app)) {
            return .application(update)
        }
        if let id = item.id.removingPrefix("brew|"), let package = homebrewPackage(forID: id),
           package.isOutdated, item.hasSameCheckIdentity(as: CVEInventoryItem(package)), !isExcluded(package) {
            return .homebrew(package)
        }
        if let id = item.id.removingPrefix("developer|"), let package = developerPackage(forID: id),
           package.isOutdated, item.hasSameCheckIdentity(as: CVEInventoryItem(package)), !isExcluded(package) {
            return .developer(package)
        }
        return nil
    }

    /// All findings, independent of the checker's current search/filter. One update per installation.
    private var cveBatchOffers: [String: BatchUpdateItem] {
        var offers: [String: BatchUpdateItem] = [:]
        var representedCasks = Set<String>()
        var caskIDs: [String: String] = [:]
        for result in cveScanState.results where !result.advisories.isEmpty {
            guard let action = currentOffer(for: result.item), !isUpdatingCVESoftware(action) else { continue }
            let item = action.batchItem
            let id = item.id
            guard offers[id] == nil else { continue }
            offers[id] = item
            if case let .application(update) = item, let token = update.homebrewToken {
                representedCasks.insert(token)
            } else if case let .homebrew(package) = item, package.kind == .cask {
                caskIDs[package.token] = id
            }
        }
        for token in representedCasks {
            if let id = caskIDs[token] { offers.removeValue(forKey: id) }
        }
        return offers
    }

    var cveBatchUpdateCount: Int { cveBatchOffers.count }

    var cveBatchUpdateItems: [BatchUpdateItem] {
        cveBatchOffers.values.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }

    func performCVEBatchUpdates(_ reviewed: [BatchUpdateItem]) async -> BatchUpdateSummary {
        // Revalidate current offers just before installation, preserving review order.
        let current = cveBatchOffers
        var seen: Set<String> = []
        var valid: [BatchUpdateItem] = []
        var changed: [BatchUpdateResult] = []
        for item in reviewed {
            let id = item.id
            guard seen.insert(id).inserted else { continue }
            if current[id] == item {
                valid.append(item)
            } else {
                changed.append(BatchUpdateResult(item: item, outcome: .failed,
                    detail: "This update offer or installed version changed, was excluded, or is already in progress. Refresh and review it again."))
            }
        }
        let summary = await performBatchUpdates(valid)
        refreshCVEsAutomatically()
        return changed.isEmpty ? summary : BatchUpdateSummary(results: summary.results + changed)
    }

    func isUpdatingCVESoftware(_ action: CVEUpdateAction) -> Bool {
        if case let .application(update) = action { return isUpdating(update) }
        return isWorking(action.operation)
    }

    func updateCVESoftware(_ item: CVEInventoryItem) async {
        // Re-resolve on click so an old scan row cannot install against a changed inventory.
        guard let action = cveUpdateAction(for: item), !isUpdatingCVESoftware(action) else { return }
        switch action {
        case let .application(update): await performUpdate(update)
        case let .homebrew(package): await updatePackage(package)
        case let .developer(package): await updateDeveloperPackage(package)
        }
    }
}

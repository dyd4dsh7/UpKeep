import Foundation

/// Pure source-result policies; failed scopes retain their previous inventory.
enum ScanResultReconciliation {
    static func macOS(_ report: ScanReport, previous: [MacOSUpdate], includePrereleases: Bool = true) -> [MacOSUpdate] {
        macOS(fresh: report.macOSUpdates, previous: previous, updates: report.macOSUpdatesStatus,
              installers: report.macOSInstallersStatus, includePrereleases: includePrereleases)
    }

    /// An unrequested scope keeps its results. A disabled scope clears them.
    static func macOS(fresh: [MacOSUpdate], previous: [MacOSUpdate], updates: ScanStatus?,
                      installers: ScanStatus?, includePrereleases: Bool) -> [MacOSUpdate] {
        func items(_ status: ScanStatus?, fullInstaller: Bool) -> [MacOSUpdate] {
            guard status != .disabled else { return [] }
            let source = status == .succeeded ? fresh : previous
            return source.filter { $0.isFullInstaller == fullInstaller && (includePrereleases || !$0.isBeta) }
        }
        let available = items(updates, fullInstaller: false)
        let versions = Set(available.map(\.version))
        return available + items(installers, fullInstaller: true).filter { !versions.contains($0.version) }
    }

    static func developer(_ report: ScanReport, previous: [DeveloperPackage]) -> [DeveloperPackage] {
        developerPackages(
            fresh: report.developerPackages,
            previous: previous,
            failedManagers: report.failedDeveloperManagers,
            failedExecutablePaths: report.failedDeveloperExecutablePaths
        ).sorted(by: developerOrder)
    }

    static func models(_ report: ScanReport, previous: [LocalLLMModel]) -> [LocalLLMModel] {
        guard report.localModelsStatus != .disabled else { return [] }
        var merged = Dictionary(report.localModels.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for retained in previous where report.failedLocalModelIDs.contains(retained.id)
            || report.failedLocalModelRuntimes.contains(retained.runtime) {
            merged[retained.id] = retained
        }
        return merged.values.sorted(by: modelOrder)
    }

    static func developerOrder(_ lhs: DeveloperPackage, _ rhs: DeveloperPackage) -> Bool {
        if lhs.manager != rhs.manager { return lhs.manager.rawValue < rhs.manager.rawValue }
        let nameOrder = lhs.name.localizedStandardCompare(rhs.name)
        if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
        return (lhs.installationContext ?? lhs.executablePath).localizedStandardCompare(rhs.installationContext ?? rhs.executablePath) == .orderedAscending
    }

    static func modelOrder(_ lhs: LocalLLMModel, _ rhs: LocalLLMModel) -> Bool {
        if lhs.runtime != rhs.runtime { return lhs.runtime.rawValue < rhs.runtime.rawValue }
        return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
    }

    static func developerPackages(
        fresh: [DeveloperPackage],
        previous: [DeveloperPackage],
        failedManagers: Set<DeveloperPackageManager>,
        failedExecutablePaths: Set<String>
    ) -> [DeveloperPackage] {
        // A failed executable retains its last known packages, even if its
        // partial inventory also reports one of the same IDs.
        var seen = Set<String>()
        var merged: [DeveloperPackage] = []
        merged.reserveCapacity(fresh.count)
        for package in previous where failedManagers.contains(package.manager)
            || failedExecutablePaths.contains(package.executablePath) {
            if seen.insert(package.id).inserted { merged.append(package) }
        }
        for package in fresh where !failedManagers.contains(package.manager) && seen.insert(package.id).inserted {
            merged.append(package)
        }
        return merged
    }
}

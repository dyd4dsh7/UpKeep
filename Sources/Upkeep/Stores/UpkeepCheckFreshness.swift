import Foundation

@MainActor
extension UpkeepStore {
    func recordAppSourceChecks(app: InstalledApp, settings scanSettings: ScanSettings,
                               failed: Set<UpdateSource>, warnings: [ScanWarning], at date: Date) {
        var attempts: [String: String] = [:]
        addAppAttempts(to: &attempts, app: app, settings: scanSettings, failed: failed, warnings: warnings)
        settings.recordSourceAttempts(attempts, at: date)
    }

    private func addAppAttempts(to attempts: inout [String: String], app: InstalledApp, settings scanSettings: ScanSettings,
                                failed: Set<UpdateSource>, warnings: [ScanWarning]) {
        let sources = enabledAppUpdateSources(for: app, checkAppStore: scanSettings.checkAppStore,
            checkSparkle: scanSettings.checkSparkle, checkGitHub: scanSettings.checkGitHub)
        for check in sources {
            let source = check.source
            guard scanSettings.appSourceFilter?.contains(source) ?? true else { continue }
            let key = "app|\(app.id)|\(source.rawValue)"
            guard failed.contains(source) else {
                attempts[key] = ""
                continue
            }
            let warning = warnings.first {
                $0.source == source.warningSource && ($0.itemNamesByID.map { $0[app.id] != nil } ?? $0.itemNames.contains(app.name))
            } ?? warnings.first {
                $0.source == source.warningSource && $0.affectedItemCount == 0 && $0.itemNames.isEmpty
            }
            attempts[key] = warning?.detail ?? "This source could not be verified."
        }
    }

    func recordScanFreshness(_ report: ScanReport, settings scanSettings: ScanSettings, protecting keys: Set<String> = []) {
        var attempts: [String: String] = [:]
        attempts.reserveCapacity(report.apps.count + report.localModels.count)
        for app in report.apps {
            addAppAttempts(to: &attempts, app: app, settings: scanSettings,
                           failed: report.failedAppSources[app.id] ?? [], warnings: report.warnings)
        }
        for (key, status) in [("homebrew.inventory", report.homebrewInventoryStatus),
                              ("homebrew.catalog", report.homebrewCatalogStatus),
                              ("macos.updates", report.macOSUpdatesStatus),
                              ("macos.installers", report.macOSInstallersStatus)] where status != .disabled {
            attempts[key] = status == .failed ? "The source check failed. See source details." : ""
        }
        var failedManagers = report.failedDeveloperManagers
        if !report.failedDeveloperExecutablePaths.isEmpty {
            for package in report.developerPackages where report.failedDeveloperExecutablePaths.contains(package.executablePath) {
                failedManagers.insert(package.manager)
            }
        }
        for manager in Set(report.installedDeveloperManagers).union(report.failedDeveloperManagers) {
            let failed = failedManagers.contains(manager)
                || (!report.failedDeveloperExecutablePaths.isEmpty
                    && report.warnings.contains { $0.source == .developerPackages && $0.itemNames.contains(manager.rawValue) })
            attempts["developer|\(manager.rawValue)"] = failed ? "Some packages in this environment could not be verified." : ""
        }
        for model in report.localModels where !keys.contains("model.runtime|\(model.runtime.rawValue)") {
            attempts["model|\(model.id)"] = report.failedLocalModelIDs.contains(model.id) || report.failedLocalModelRuntimes.contains(model.runtime)
                ? "The model source could not be verified." : ""
        }
        for runtime in LocalModelRuntime.allCases where scanSettings.checkLocalModels {
            attempts["model.runtime|\(runtime.rawValue)"] = report.failedLocalModelRuntimes.contains(runtime)
                ? "This runtime could not be checked." : ""
        }
        for key in keys { attempts.removeValue(forKey: key) }
        settings.recordSourceAttempts(attempts, at: report.checkedAt)
    }
}

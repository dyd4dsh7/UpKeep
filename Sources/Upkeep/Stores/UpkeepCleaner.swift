import AppKit

@MainActor
extension UpkeepStore {
    private func cleanerInventory(for groups: Set<CleanupGroup>? = nil, includeHistory: Bool = true) async throws -> CleanerScan {
        let needsApps = groups?.isDisjoint(with: [.caches, .games, .logs, .leftovers]) != true
        let needsHistory = includeHistory && groups?.contains(.leftovers) != false
        let checkTools = groups?.isDisjoint(with: [.developer, .xcode, .simulators]) == false
        let checkProjects = groups?.contains(.projects) == true
        let checkScratch = groups?.isDisjoint(with: [.scratch, .temporary]) == false
        // Personal file scans skip app discovery and process enumeration.
        if !needsApps && !checkTools && !checkProjects && !checkScratch {
            return CleanerScan(library: dependencies.appDataLibrary, apps: [],
                               running: RunningApplications(identifiers: [], paths: []), history: [])
        }
        let discovery = dependencies.applicationDiscovery
        async let inventory = !needsApps ? AppDiscovery.Inventory()
            : discovery.discoverForCleanup(ownersOnly: groups != nil)
        async let records = needsHistory ? dependencies.history.records() : []
        async let active = dependencies.applicationLifecycle.runningApplications()
            .includingHelpers(checkTools: checkTools, checkProjects: checkProjects, checkScratch: checkScratch)
        return try await CleanerScan.snapshot(library: dependencies.appDataLibrary, inventory: inventory,
                                              running: active, history: records)
    }

    func installedAppsForUninstall() async -> UninstallerInventory? {
        await UninstallerInventory.load(dependencies.applicationDiscovery)
    }

    func scanForCleanup(_ options: CleanerOptions, progress: CleanerScan.Progress) async throws -> CleanupScan {
        guard options.canScan else { throw CleanerFile.Problem.unsafe }
        return try await cleanerInventory(for: options.groups).scan(options, progress: progress)
    }

    /// A reviewed exception applies to this exact snapshot only. The same
    /// ownership and filesystem checks also run immediately before the move.
    func unlockForCleanup(_ item: AppDataLocator.Item) async throws -> AppDataLocator.Item {
        guard item.resolution == .review, item.source == .unverified || item.source == .developer, item.protection != nil,
              item.file?.isDirectory == true else { throw CleanerFile.Problem.unsafe }
        var unlocked = item
        unlocked.unlocked = true
        let inventory = try await cleanerInventory()
        try await CleanerScan.verifyFile(unlocked, library: inventory.library)
        try await validateOwnership(unlocked, uninstall: nil, inventory: inventory)
        return unlocked
    }

    /// A separate, explicit request to quit. Never use force-quit, terminate
    /// a different copy or move any data as part of resolving a lock.
    func quitForCleanup(_ item: AppDataLocator.Item) async throws {
        let owner = item.owner
        guard item.resolution == .quit, item.source == .application, !item.kind.sensitive,
              let path = owner.appPath, let identity = owner.appIdentity,
              let app = await dependencies.applicationDiscovery.discover(at: URL(fileURLWithPath: path)),
              app.url.path == path, !app.isUpkeep, app.bundleIdentifier == owner.identifier,
              item.kind.allows(item.url, identifier: owner.identifier, library: dependencies.appDataLibrary,
                               electron: owner.electronProfile)
        else { throw CleanerFile.Problem.unsafe }
        let result: Result<Void, Error> = await mutationCoordinator.withAccess(
            to: mutationTargets(for: app), otherwise: .failure(CleanerError.inUse)
        ) {
            do {
                guard try CleanerScan.appIdentity(at: app.url).0 == identity,
                      !CleanerScan.otherCopy(of: owner.identifier, except: path) else { throw CleanerError.shared }
                let lifecycle = dependencies.applicationLifecycle
                guard RunningApplications.manualQuitReason(owner.identifier) == nil else { throw CleanerError.running }
                let processes = NSWorkspace.shared.runningApplications.filter { !$0.isTerminated && $0.bundleIdentifier == owner.identifier }
                guard processes.allSatisfy({ $0.bundleURL?.path == path }) else { throw CleanerError.shared }
                if !processes.isEmpty { try await lifecycle.quit([app]) }
                let active = try await lifecycle.runningApplications().includingHelpers()
                guard !active.usesAppData(identifier: owner.identifier, path: path) else { throw CleanerError.running }
                return .success(())
            } catch { return .failure(error) }
        }
        try result.get()
    }

    func reviewUninstall(_ app: InstalledApp, package: HomebrewPackage? = nil,
                         includeData: Bool = true) async throws -> UninstallReview {
        guard canUninstall(app) else { throw CleanerFile.Problem.unsafe }
        // Review checks current ownership. Historical receipts are only
        // relevant to the separate leftovers scan and move validation.
        let inventory = try await cleanerInventory(includeHistory: false)
        try Task.checkCancellation()
        guard let current = inventory.apps.first(where: { $0.url.path == app.url.path }),
              current.id == app.id, current.installedVersion == app.installedVersion,
              current.buildVersion == app.buildVersion, current.installedAt == app.installedAt,
              current.modifiedAt == app.modifiedAt else { throw CleanerFile.Problem.changed }
        let cask = try await CleanerCask.owner(of: current, suggested: uninstallingCask(for: app))
        if let package {
            guard cask?.package.id == package.id,
                  cask?.package.installedVersion == (package.homebrewRecordedVersion ?? package.installedVersion)
            else { throw CleanerError.cask }
        }
        return try await inventory.review(current, cask: cask, includeData: includeData)
    }

    /// Removing a duplicate never includes app data, even when a prior scan
    /// found caches. Preserve the separate duplicate confirmation.
    func uninstallApp(_ app: InstalledApp) async {
        do {
            let review = try await reviewUninstall(app, includeData: false)
            // A bulk duplicate confirmation authorizes Trash only. Never
            // substitute a package-manager command for the promised move.
            if review.cask != nil { throw CleanerError.cask }
            guard !review.wasRunning, !app.isUpkeep else { throw CleanerError.running }
            let result = await performCleanup(CleanupRequest(uninstall: review, items: []))
            if let message = result.message { errorMessage = message }
        } catch { errorMessage = error.localizedDescription }
    }

    func performCleanup(_ request: CleanupRequest, acknowledgedData: Bool = false,
                        acknowledgedHomebrew: Bool = false, acknowledgedReview: Bool = false,
                        progress: (Int) -> Void = { _ in }) async -> CleanupOutcome {
        let items = request.items
        let paths = Set(items.map(\.id))
        let identities = Set(items.compactMap { $0.file?.identity })
        let exclusions = CleanerExclusions.saved
        guard request.uninstall != nil || (!items.isEmpty && !items.contains(where: exclusions.excludes)),
              items.allSatisfy(\.selectable), paths.count == items.count, identities.count == items.count,
              !request.hasOverlappingPaths,
              !items.compactMap(\.keeper).contains(where: { paths.contains($0.url.path) || identities.contains($0.file.identity) }),
              acknowledgedHomebrew || request.uninstall?.cask == nil,
              acknowledgedReview || !items.contains(where: \.needsApproval),
              acknowledgedData || !items.contains(where: { $0.kind.sensitive }) else {
            return CleanupOutcome(message: "Review your selection again before continuing.")
        }
        var targets = Set<MutationTarget>()
        for item in items {
            targets.insert(.applicationPath(item.url.path))
            if item.source.hasAppOwner { targets.insert(.bundleIdentifier(item.owner.identifier)) }
            if let keeper = item.keeper { targets.insert(.applicationPath(keeper.url.path)) }
            if let project = item.project { targets.insert(.applicationPath(project.root.path)) }
            if item.source == .developer, let cache = DeveloperCache.match(item.url, library: dependencies.appDataLibrary) {
                targets.formUnion(cache.targets)
            }
            if let path = item.owner.appPath { targets.insert(.applicationPath(path)) }
        }
        if let review = request.uninstall {
            guard items.allSatisfy({ review.data.items.contains($0) }) else {
                return CleanupOutcome(message: "The selection changed. Review the app again.")
            }
            targets.formUnion(mutationTargets(for: review.app))
            if let cask = review.cask {
                targets.formUnion([.homebrew(cask.id), .packageEnvironment("homebrew")])
            }
        }
        let busy = CleanupOutcome(message: "Another operation is using these items. Try again when it finishes.")
        let operation = request.uninstall.map { OperationID.applicationUninstall($0.app.id) } ?? .cleaner
        var operations: Set<OperationID> = [operation]
        if let cask = request.uninstall?.cask { operations.insert(.homebrewPackage(cask.id)) }
        guard operations.isDisjoint(with: updateExecutionState.activeOperations) else { return busy }
        return await mutationCoordinator.withAccess(to: targets, otherwise: busy) {
            updateExecutionState.activeOperations.formUnion(operations)
            defer { updateExecutionState.activeOperations.subtract(operations) }
            let result = await applyCleanup(request, progress: progress)
            updateHistory = await dependencies.history.records()
            if let review = request.uninstall, result.removedApp {
                finishUninstall(review.app, cask: review.cask)
                if review.app.isUpkeep, result.message == nil { NSApplication.shared.terminate(nil) }
            }
            return result
        }
    }

    private func applyCleanup(_ request: CleanupRequest, progress: (Int) -> Void) async -> CleanupOutcome {
        let review = request.uninstall
        var record = request.receipt
        do { try await dependencies.history.add(record) }
        catch {
            return CleanupOutcome(message: "Nothing was \(review == nil ? "deleted" : "moved"). Upkeep couldn’t save a record in History. \(error.localizedDescription)")
        }

        var result = CleanupOutcome()
        var stopped = false
        if let review {
            do {
                let destination = try await removeReviewedApp(review, profile: request.items.compactMap(\.owner.electronProfile).first)
                result.removedApp = true
                record.trashedItems?[0].trashPath = destination?.path ?? ""
                record.trashedItems?[0].outcome = review.cask != nil ? .homebrew : destination == nil ? .finder : .moved
            } catch {
                let stillInstalled = (try? CleanerFile.identity(at: review.app.url)) == review.identity
                record.trashedItems?[0].outcome = stillInstalled ? .kept : .pending
                record.trashedItems?[0].note = error.localizedDescription
                result.message = "Couldn’t confirm removal of \(review.app.name). Upkeep skipped all optional cleanup. \(error.localizedDescription)"
                for index in request.items.indices { record.trashedItems?[index + 1].outcome = .kept }
            }
            do { try await dependencies.history.add(record) }
            catch { stopped = true }
        }

        if !stopped, !request.items.isEmpty, review == nil || result.removedApp {
            let inventory = try? await cleanerInventory()
            for (offset, item) in request.items.enumerated() {
                let index = offset + (review == nil ? 0 : 1)
                progress(offset)
                do {
                    try Task.checkCancellation()
                    guard let inventory else { throw CleanerError.processes }
                    let destination = try await removeReviewedData(item, uninstall: review, inventory: inventory)
                    // Only count a removal after confirming the original object
                    // has left its location. A permission prompt can be cancelled.
                    guard try CleanerFile.identity(at: item.url) != item.file?.identity else {
                        throw CleanerError.unconfirmed
                    }
                    let confirmed = try Self.confirmedDestination(destination, expected: item.file?.identity)
                    record.trashedItems?[index].trashPath = confirmed?.path ?? ""
                    record.trashedItems?[index].outcome = review == nil ? .deleted : confirmed == nil ? .finder : .moved
                    record.retainedData?[item.id] = nil
                } catch CleanerFile.Problem.missing {
                    record.trashedItems?[index].outcome = .unavailable
                    record.trashedItems?[index].note = "Gone before cleanup. Quitting or uninstalling an app can remove its files."
                    record.retainedData?[item.id] = nil
                } catch {
                    let stillPresent = (try? CleanerFile.identity(at: item.url)) == item.file?.identity
                    record.trashedItems?[index].outcome = stillPresent ? .kept : review == nil ? .deleting : .pending
                    if !stillPresent { record.retainedData?[item.id] = nil }
                    record.trashedItems?[index].note = error.localizedDescription
                }
                do { try await dependencies.history.add(record) }
                catch {
                    stopped = true
                    break
                }
            }
        }
        result.record = record
        if stopped {
            result.message = "History couldn’t save the latest result. Upkeep stopped here. \(review == nil ? "Check the paths below in Finder." : "Check the paths below and use Finder’s Trash for recovery.")"
        } else if result.message == nil, let skipped = record.trashedItems?.filter({
            [.kept, .unavailable, .pending, .deleting].contains($0.outcome)
        }), !skipped.isEmpty {
            // Leaving a changed file alone is a decision, not a failure.
            let unclear = skipped.count { $0.outcome == .pending || $0.outcome == .deleting }
            let left = skipped.count - unclear
            result.message = [
                left == 0 ? nil : "Upkeep didn’t \(review == nil ? "delete" : "move") \(WorkspaceSummary.count(left, "item", "items")).",
                unclear == 0 ? nil : "Upkeep couldn’t confirm \(review == nil ? WorkspaceSummary.count(unclear, "deletion", "deletions") : WorkspaceSummary.count(unclear, "move", "moves")).",
                "The details below say why."
            ].compactMap { $0 }.joined(separator: " ")
        }
        return result
    }

    private func removeReviewedApp(_ review: UninstallReview, profile: ElectronCacheProfile?) async throws -> URL? {
        let app = review.app
        guard review.manualQuitReason == nil else { throw CleanerError.running }
        try await checkInstallation(review)
        let lifecycle = dependencies.applicationLifecycle
        if !app.isUpkeep, lifecycle.runningApplications().contains(app) {
            // Never quit a different copy sharing this bundle identifier or an
            // app that was launched after the confirmation was prepared.
            guard review.wasRunning, lifecycle.runningApplications().paths.contains(app.url.path),
                  !NSWorkspace.shared.runningApplications.contains(where: {
                      $0.bundleIdentifier != nil && $0.bundleIdentifier == app.bundleIdentifier && $0.bundleURL?.path != app.url.path
                  }) else { throw CleanerError.running }
            try await lifecycle.quit([app])
            try await checkInstallation(review)
        }
        if !app.isUpkeep {
            let active = try await lifecycle.runningApplications().includingHelpers()
            guard !active.contains(app),
                  app.bundleIdentifier.map({ active.usesAppData(identifier: $0, path: app.url.path) }) != true
            else { throw CleanerError.running }
        }
        if let profile {
            let current = try await dependencies.applicationDiscovery.discoverForCleanup(ownersOnly: true)
            guard !current.incomplete else { throw CleanerError.shared }
            try await profile.recheck(app, among: current.apps, library: dependencies.appDataLibrary)
        }
        guard try CleanerScan.appIdentity(at: app.url) == (review.identity, review.parent)
        else { throw CleanerFile.Problem.changed }
        try Task.checkCancellation()
        let destination: URL?
        if let receipt = review.homebrew {
            try await dependencies.homebrew.uninstallReviewedCask(receipt)
            destination = nil
        } else {
            destination = try await dependencies.appUninstaller.moveToTrash(app.url)
        }
        guard try CleanerFile.identity(at: app.url) == nil else { throw AppUninstaller.UninstallError.stillInstalled }
        return try Self.confirmedDestination(destination, expected: review.identity)
    }

    /// A moved item may be renamed, and macOS may deny access to Trash.
    /// Leave an unreadable destination for History's identity-based lookup.
    private static func confirmedDestination(_ destination: URL?, expected: FileIdentity?) throws -> URL? {
        guard let destination, let expected else { return nil }
        let found: FileIdentity?
        do { found = try CleanerFile.identity(at: destination) }
        catch CleanerFile.Problem.unavailable, CleanerFile.Problem.denied { return nil }
        guard found == expected else { throw CleanerError.unconfirmed }
        return destination
    }

    private func checkInstallation(_ review: UninstallReview) async throws {
        let app = review.app
        guard let current = await dependencies.applicationDiscovery.discover(at: app.url),
              current.id == app.id, current.installedVersion == app.installedVersion, current.buildVersion == app.buildVersion,
              current.modifiedAt == app.modifiedAt, canUninstall(current),
              try await CleanerCask.owner(of: current, suggested: uninstallingCask(for: current)) == review.homebrew,
              try CleanerScan.appIdentity(at: app.url) == (review.identity, review.parent)
        else { throw CleanerFile.Problem.changed }
        try Task.checkCancellation()
    }

    /// Cleaner deletes for good. Data removed along with an app goes to Trash.
    private func removeReviewedData(_ item: AppDataLocator.Item, uninstall: UninstallReview?,
                                  inventory: CleanerScan) async throws -> URL? {
        func revalidate() async throws {
            if uninstall == nil, CleanerExclusions.saved.excludes(item) { throw CleanerFile.Problem.changed }
            // Check both sides of slow ownership checks for folders. A change
            // below the first level does not change the root's timestamps.
            if item.file?.isDirectory == true {
                try await CleanerScan.verifyFile(item, library: inventory.library)
            }
            try await validateOwnership(item, uninstall: uninstall, inventory: inventory)
            try Task.checkCancellation()
        }
        try await revalidate()
        guard uninstall != nil else {
            try await CleanerScan.delete(item, library: inventory.library)
            return nil
        }
        do { return try await CleanerScan.trash(item, library: inventory.library) }
        catch {
            switch error {
            case CocoaError.fileWriteNoPermission, CocoaError.fileReadNoPermission, POSIXError.EACCES, POSIXError.EPERM:
                // Retain the native macOS permission retry for this reviewed
                // entry only. Never retry a missing, replaced or protected item.
                try await revalidate()
                try await CleanerScan.verifyFile(item, library: inventory.library)
                try Task.checkCancellation()
                try CleanerScan.checkAtRemoval(item, library: inventory.library, respectExclusions: false)
                return try await withCheckedThrowingContinuation { continuation in
                    NSWorkspace.shared.recycle([item.url]) { destinations, failure in
                        if let destination = destinations.first(where: { $0.key.path == item.id })?.value {
                            continuation.resume(returning: destination)
                        } else if let failure {
                            continuation.resume(throwing: failure)
                        } else {
                            continuation.resume(throwing: CleanerError.unconfirmed)
                        }
                    }
                }
            default: throw error
            }
        }
    }

    private func validateOwnership(_ item: AppDataLocator.Item, uninstall: UninstallReview?,
                                   inventory: CleanerScan) async throws {
        let owner = item.owner
        let id = owner.identifier
        if item.source != .application {
            guard uninstall == nil, owner.appPath == nil, owner.removalID == nil else { throw CleanerFile.Problem.unsafe }
            switch item.source {
            case .unverified:
                let active = try await dependencies.applicationLifecycle.runningApplications().includingHelpers()
                guard item.file?.isDirectory == true, inventory.unverifiedProtection(id, current: active) == nil,
                      CleanerScan.unverifiedLocation(item.url, id: id, kind: item.kind, library: inventory.library)
                else { throw CleanerError.shared }
            case .developer:
                let active = try await dependencies.applicationLifecycle.runningApplications()
                    .includingHelpers(checkTools: true, checkScratch: item.developer?.isScratch == true)
                guard let cache = item.developer, cache == DeveloperCache.match(item.url, library: inventory.library),
                      let file = item.file, cache.permits(file) else { throw CleanerFile.Problem.changed }
                guard !active.uncheckedTools.contains(cache.manager) else { throw CleanerError.processes }
                guard cache.protection(running: active, library: inventory.library, file: item.unlocked ? nil : file) == nil else { throw CleanerError.inUse }
                try CleanerFile.checkClosed(item.url)
            case .project:
                let active = try await dependencies.applicationLifecycle.runningApplications().includingHelpers(checkProjects: true)
                guard !active.buildPathsIncomplete else { throw CleanerError.processes }
                guard let project = item.project, project == ProjectCache.match(item.url, library: inventory.library),
                      project.protection(running: active, file: item.file) == nil else { throw CleanerError.inUse }
                try CleanerFile.checkClosed(item.url)
            case .installer, .largeFile, .duplicate, .archive, .screenCapture, .partialDownload, .report:
                break // Verified on pinned files in verifyFile.
            case .application: throw CleanerFile.Problem.unsafe
            }
            return
        }
        guard !inventory.incompleteInventory else { throw CleanerError.shared }
        let matches = inventory.installed[id.lowercased()] ?? []
        let reviewedPath: String
        if let uninstall {
            guard owner.appPath == uninstall.app.url.path, owner.appIdentity == uninstall.identity,
                  id == uninstall.app.bundleIdentifier, matches.isEmpty,
                  CleanerScan.formerAppIsAbsent(uninstall.app.url.path) else { throw CleanerError.shared }
            reviewedPath = uninstall.app.url.path
        } else if let path = owner.appPath {
            guard !item.kind.sensitive, matches.count == 1, let app = matches.first,
                  app.url.path == path, app.bundleIdentifier == id,
                  let current = await dependencies.applicationDiscovery.discover(at: app.url),
                  current.bundleIdentifier == id, try CleanerScan.appIdentity(at: app.url).0 == owner.appIdentity
            else { throw CleanerError.shared }
            if let locations = SignedAppLocations(id), locations.allows(item.url, kind: item.kind, library: inventory.library),
               !locations.verifies(current.url) { throw CleanerError.shared }
            try await owner.electronProfile?.recheck(current, among: inventory.apps, library: inventory.library)
            reviewedPath = path
        } else {
            guard matches.isEmpty, let receipt = inventory.history.first(where: {
                $0.isUninstall && $0.kind == .app && $0.trashedItems?.first?.owner == id
            }), receipt.id == owner.removalID, let first = receipt.trashedItems?.first,
                  [.moved, .finder, .homebrew].contains(first.outcome), receipt.retainedData?[item.id] == item.file?.identity,
                  CleanerScan.formerAppIsAbsent(first.originalPath)
            else { throw CleanerError.shared }
            if let profile = owner.electronProfile, profile != first.electronProfile { throw CleanerError.shared }
            reviewedPath = first.originalPath
        }
        guard !CleanerScan.otherCopy(of: id, except: reviewedPath),
              !inventory.conflictingOwner(item.url, kind: item.kind, identifier: id)
        else { throw CleanerError.shared }
        let running = try await dependencies.applicationLifecycle.runningApplications().includingHelpers()
        guard !running.usesAppData(identifier: id, path: reviewedPath) else { throw CleanerError.running }
    }
}

enum CleanerError: LocalizedError {
    case running, shared, processes, cask, unconfirmed, inUse
    var errorDescription: String? {
        switch self {
        case .running: "The app or one of its helpers is running. Quit it and review again."
        case .inUse: "This item is in use. Finish work in the app or tool, then scan again."
        case .shared: "App ownership changed or another copy may be using this data."
        case .processes: "Couldn’t verify which apps are running. Try again before removing anything."
        case .cask: "This app may be managed by Homebrew. Review the cask in Homebrew before uninstalling it."
        case .unconfirmed: "macOS didn’t confirm a move to Trash. Check the original folder and Trash in Finder."
        }
    }
}

private extension CleanerScan {
    @concurrent
    static func verifyFile(_ item: Item, library: URL) async throws {
        try verifySnapshot(item, library: library)
    }

    private static func verifySnapshot(_ item: Item, library: URL) throws {
        let id = item.owner.identifier
        guard item.selectable, let file = item.file,
              item.source.allows(item.url, owner: id, library: library, location: item.fileLocation, electron: item.owner.electronProfile),
              item.source != .application || item.kind.allows(item.url, identifier: id, library: library, electron: item.owner.electronProfile),
              file.identity.device == (try CleanerFile.identity(at: library))?.device else { throw CleanerFile.Problem.unsafe }
        guard try CleanerFile.identity(at: item.url) != nil else { throw CleanerFile.Problem.missing }
        try file.checkRoot(item.url)
        if item.source == .application {
            try item.kind.validateStandardFile(file, url: item.url, identifier: id)
        }
        var rule = SignedAppLocations.entryRule(for: item.url, library: library)
        if let profile = item.owner.electronProfile {
            guard item.source == .application, file.isDirectory,
                  let store = profile.store(at: item.url, owner: id, library: library) else { throw CleanerFile.Problem.unsafe }
            rule = store.entries
        }
        if item.source == .project {
            guard let project = item.project, file.isDirectory != project.kind.isFile, project.manifest.device == file.identity.device,
                  project == ProjectCache.match(item.url, library: library) else { throw CleanerFile.Problem.changed }
            rule = project.kind.entries
        }
        // Recognized tool output can hold links and app bundles. The same
        // allowlist applied during the scan decides which items those are.
        let buildOutput = file.isDirectory && (item.source == .developer || item.project?.kind.buildOutput == true)
        if item.source == .developer { rule = item.developer?.entries }
        guard try CleanerFile.read(item.url, regularFileOnly: !file.isDirectory, entries: rule, buildOutput: buildOutput,
                                   scratch: item.developer?.isScratch == true) == file
        else { throw CleanerFile.Problem.changed }
        if item.source.isPersonalFile {
            guard let rules = item.downloadRules else { throw CleanerFile.Problem.unsafe }
            try DownloadScan(library: library, rules: rules).verify(item)
        }
        if item.source == .report {
            guard let report = item.report, report == CachedReport.match(item.url, library: library), report.permits(file)
            else { throw CleanerFile.Problem.unsafe }
            try CleanerFile.checkClosed(item.url)
        }
    }

    @concurrent
    static func trash(_ item: Item, library: URL) async throws -> URL? {
        // Keep the final comparison and the native move on the same worker,
        // without suspension or a return to the main actor in between.
        try verifySnapshot(item, library: library)
        try Task.checkCancellation()
        try checkAtRemoval(item, library: library, respectExclusions: false)
        var destination: NSURL?
        try FileManager.default.trashItem(at: item.url, resultingItemURL: &destination)
        return destination as URL?
    }

    /// The same final checks as a move. Once deletion starts, it can't be
    /// cancelled partway through an item.
    @concurrent
    static func delete(_ item: Item, library: URL) async throws {
        try verifySnapshot(item, library: library)
        try Task.checkCancellation()
        try checkAtRemoval(item, library: library, respectExclusions: true)
        guard let file = item.file else { throw CleanerFile.Problem.unsafe }
        try CleanerDeletion.delete(item.url, matching: file)
    }

    static func checkAtRemoval(_ item: Item, library: URL, respectExclusions: Bool) throws {
        guard let file = item.file else { throw CleanerFile.Problem.unsafe }
        if respectExclusions && CleanerExclusions.saved.excludes(item) { throw CleanerFile.Problem.changed }
        try item.owner.electronProfile?.validate(item.url, in: library, requireIdle: true)
        if item.source == .developer || item.source == .project
            || (item.source == .application && item.kind == .log && !file.isDirectory) {
            try CleanerFile.checkClosed(item.url)
        }
        if let keeper = item.keeper { try keeper.file.checkRoot(keeper.url) }
        try file.checkRoot(item.url)
        try item.project?.checkDevelopmentLock()
    }
}

private extension CleanupRequest {
    /// Reject a parent/descendant pair as well as any parent of a reserved
    /// copy. Moving the parent would implicitly move the other item too.
    var hasOverlappingPaths: Bool {
        let folders = Set(items.filter { $0.file?.isDirectory == true }.map { $0.id.lowercased() })
        guard !folders.isEmpty else { return false }
        for item in items {
            for url in [item.url, item.keeper?.url].compactMap({ $0 }) {
                var parent = url.deletingLastPathComponent()
                while parent.pathComponents.count > 1 {
                    if folders.contains(parent.path.lowercased()) { return true }
                    parent.deleteLastPathComponent()
                }
            }
        }
        return false
    }

    var receipt: UpdateRecord {
        var entries: [TrashedItem] = []
        if let uninstall {
            entries.append(TrashedItem(originalPath: uninstall.app.url.path, trashPath: "",
                identity: uninstall.identity, parent: uninstall.parent, owner: uninstall.app.bundleIdentifier,
                electronProfile: uninstall.data.items.compactMap(\.owner.electronProfile).first, outcome: .pending))
        }
        entries += items.map {
            TrashedItem(originalPath: $0.url.path, trashPath: "", identity: $0.file?.identity,
                        parent: $0.file?.parent, owner: $0.source.hasAppOwner ? $0.owner.identifier : nil,
                        cleanupSource: $0.source, fileLocation: $0.fileLocation,
                        electronProfile: $0.owner.electronProfile, outcome: uninstall == nil ? .deleting : .pending)
        }
        let app = uninstall?.app
        let retained = uninstall?.data.items.reduce(into: [String: FileIdentity]()) { values, item in
            if item.selectable { values[item.id] = item.file?.identity }
        }
        return UpdateRecord(id: id, date: Date(), name: app?.name ?? "Mac Cleaner",
            fromVersion: app?.installedVersion ?? "", toVersion: "", kind: app == nil ? .cleanup : .app,
            originalAppPath: nil, backupPath: nil, recoveryNote: app == nil ? "Deleted by Cleaner. These files can’t be put back." : "Review individual items and recovery options in History.",
            fromBuildVersion: app?.buildVersion, action: app == nil ? nil : .uninstall, trashedItems: entries, retainedData: retained)
    }
}

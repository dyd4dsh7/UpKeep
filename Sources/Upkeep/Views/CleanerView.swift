import SwiftUI

struct CleanerView: View {
    @UpkeepStoreReference private var store
    @UpkeepState private var options = CleanerOptions.suggested(in: AppDataLocator.defaultLibrary)
    @UpkeepState private var scannedOptions = CleanerOptions()
    @UpkeepState private var result: CleanupScan?
    @UpkeepState private var configuring = true
    @UpkeepState private var scanID: UUID?
    @UpkeepState private var scanStage = ""
    @UpkeepState private var selection: Set<String> = []
    @UpkeepState private var review: CleanupRequest?
    @UpkeepState private var protectedItem: AppDataLocator.Item?
    @UpkeepState private var scope = CleanupScope.suggested
    @UpkeepState private var comparison: DuplicateComparison?
    @UpkeepState private var exclusions = CleanerExclusions.saved
    @UpkeepState private var showingExclusions = false
    @UpkeepState private var notice: String?
    @UpkeepState private var error: String?
    @UpkeepState private var compactHeader = false
    @UpkeepState private var backupBytes: Int64 = 0
    @UpkeepState private var largeItems: [LargeItem] = []
    @UpkeepState private var showingLargeItems = false
    @UpkeepState private var showingBackups = false

    private var subtitle: String {
        guard let result, !configuring, scanID == nil else { return "Choose where to scan. Review before deleting files." }
        let title = result.warnings.isEmpty ? "Estimated sizes" : "Partial scan"
        return "\(title) at \(result.finished.formatted(date: .omitted, time: .shortened))"
    }

    var body: some View {
        VStack(spacing: 0) {
            WorkspaceSummary(title: "Mac Cleaner", detail: subtitle, systemImage: "sparkles") {
                if result != nil, scanID == nil {
                    if configuring {
                        Button("Back to Results") { options = scannedOptions; configuring = false }
                    } else {
                        let settings = Button("Scan Options", systemImage: "slider.horizontal.3") { configuring = true }
                            .help("Choose scan locations")
                        if compactHeader { settings.labelStyle(.iconOnly) } else { settings }
                        Button("Scan Again", systemImage: "arrow.clockwise", action: startScan)
                    }
                }
                if scanID == nil {
                    let manage = Button(exclusions.rules.isEmpty ? "Exclusions" : "Exclusions (\(exclusions.rules.count))",
                                        systemImage: "eye.slash") { showingExclusions = true }
                        .help("Manage Cleaner exclusions")
                    if result != nil || compactHeader { manage.labelStyle(.iconOnly) } else { manage }
                }
                if compactHeader { RemovalHistoryButton().labelStyle(.iconOnly) } else { RemovalHistoryButton() }
            }
            if let error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, UpkeepLayout.pageInset).padding(.top, 12)
            }
            if scanID != nil {
                WorkspaceScanningState(title: scanStage, detail: "Nothing is deleted until you review and confirm.")
                Button("Cancel Scan") { scanID = nil }.padding(.bottom, 24)
            } else if let result, !configuring {
                if let notice {
                    HStack {
                        Label(notice, systemImage: "info.circle").font(.callout).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("Dismiss") { self.notice = nil }.buttonStyle(.link)
                    }.padding(.horizontal, UpkeepLayout.pageInset).padding(.top, 10)
                }
                CleanerResultsView(scan: result, compact: compactHeader, selection: $selection, scope: $scope,
                                   resolve: { protectedItem = $0 }, configure: { configuring = true },
                                   configureProjects: { folder in
                                       options = CleanerOptions(groups: [.projects], projectFolder: folder)
                                       configuring = true
                                   },
                                   keepCopy: { self.result?.keepCopy($0, selection: &selection) },
                                   compare: { comparison = $0 },
                                   exclude: { rule in
                                       if !exclusions.rules.contains(rule) { exclusions.rules.append(rule) }
                                   },
                                   manageExclusions: { showingExclusions = true },
                                   backupBytes: backupBytes,
                                   reviewBackups: { showingBackups = true },
                                   largeItems: largeItems,
                                   reviewLargeItems: { showingLargeItems = true },
                                   review: { review = CleanupRequest(uninstall: nil, items: $0) })
                    .id(result.finished)
            } else {
                CleanerStartView(options: $options, start: startScan)
            }
        }
        .onGeometryChange(for: Bool.self) { $0.size.width < 660 } action: { compactHeader = $0 }
        .onAppear {
            if let preset = store.navigation.cleanerOptions {
                options = preset
                store.navigation.cleanerOptions = nil
                configuring = true
            }
        }
        .task(id: scanID) { [id = scanID] in
            guard let id, id == scanID, !Task.isCancelled else { return }
            defer { if scanID == id { scanID = nil } }
            do {
                let latest = try await store.scanForCleanup(options) { stage in
                    guard !Task.isCancelled, scanID == id else { return }
                    scanStage = stage
                }
                guard !Task.isCancelled, id == scanID else { return }
                // Preserve only unchanged selections. Unlocks expire on rescan.
                if !selection.isEmpty {
                    let selected = selection
                    let previous = Dictionary(grouping: (result?.items ?? []).lazy.filter { selected.contains($0.id) }, by: \.id)
                    selection = Set(latest.items.lazy.filter {
                        $0.selectable && previous[$0.id]?.first == $0
                    }.map(\.id))
                }
                result = latest
                scannedOptions = options
                configuring = false
                scope = latest.firstScope
            } catch is CancellationError { return }
            catch {
                guard !Task.isCancelled, scanID == id else { return }
                self.error = error.localizedDescription
            }
        }
        // Upkeep's own backups have separate recovery rules, and personal
        // libraries belong to other apps. Point to both here because either
        // can be larger than everything else in a scan.
        .task(id: result?.finished) {
            guard result != nil else { return }
            backupBytes = await store.recoveryStorage()?.measuredBytes ?? 0
            let found = await LargeItem.find(in: FileManager.default.homeDirectoryForCurrentUser)
            if !Task.isCancelled { largeItems = found }
        }
        .sheet(isPresented: $showingLargeItems) { LargeItemsSheet(items: $largeItems) }
        .sheet(isPresented: $showingBackups) { RecoveryStorageSheet() }
        .sheet(isPresented: $showingExclusions) {
            CleanerExclusionsView(exclusions: $exclusions)
        }
        .onChange(of: exclusions) { old, current in
            current.save()
            guard var updated = result else { return }
            updated.applyExclusions(current)
            selection.formIntersection(updated.items.map(\.id))
            if updated.items.isEmpty { scope = updated.firstScope }
            result = updated
            notice = current.rules.count > old.rules.count
                ? "Excluded from Cleaner. You can include it again in Exclusions."
                : "Scan again to check locations you included."
        }
        .sheet(item: $comparison) { batch in
            CompareLargeFilesView(batch: batch) { verified in
                guard var current = result, current.comparisons.contains(where: { $0.id == batch.id }) else { return }
                current.comparisons.removeAll { $0.id == batch.id }
                current.items += verified
                let reserved = Set(verified.compactMap { $0.keeper?.url.path })
                current.fileSummary?.withoutCopy += batch.files.count - verified.count - reserved.count
                current.applyExclusions(exclusions)
                result = current
                let count = verified.count { $0.source == .duplicate }
                notice = count == 0 ? "No identical copies in this group." :
                    "\(WorkspaceSummary.count(count, "duplicate", "duplicates")) found. One copy of each match is reserved."
            }
        }
        .sheet(item: $review) { request in
            AppRemovalReviewView(selected: request.items) {
                selection = []
                result = nil
                configuring = true
            }
        }
        .onChange(of: selection) { previous, current in
            let removed = previous.subtracting(current)
            guard !removed.isEmpty, var updated = result else { return }
            var changed = false
            for index in updated.items.indices where updated.items[index].unlocked && removed.contains(updated.items[index].id) {
                updated.items[index].unlocked = false
                changed = true
            }
            if changed { result = updated }
        }
        .sheet(item: $protectedItem) { item in
            CleanerProtectionView(item: item) { unlocked in
                if let unlocked, let index = result?.items.firstIndex(of: item) {
                    result?.items[index] = unlocked
                    selection.insert(unlocked.id)
                    scope = .selected
                } else if unlocked == nil {
                    startScan()
                }
            }
        }
    }

    private func startScan() {
        guard options.canScan else { return }
        error = nil
        notice = nil
        scanStage = "Preparing your scan…"
        scanID = UUID()
    }
}

private struct CleanerProtectionView: View {
    @UpkeepStoreReference private var store
    @Environment(\.dismiss) private var dismiss
    let item: AppDataLocator.Item
    let resolved: (AppDataLocator.Item?) -> Void
    @UpkeepState private var working = false
    @UpkeepState private var error: String?

    private var quit: Bool { item.resolution == .quit }
    private var explanation: String {
        if quit {
            return "Upkeep will ask this app to quit, then scan again. If it stays open or a helper is still using the files, they’ll stay protected."
        }
        if item.source == .developer {
            return "Finish any builds or package installs first. Upkeep checks the cache again and skips it if it changed or is in use. Clearing the selection locks it again."
        }
        return "The app may still exist on another disk. Check the folder in Finder first. Clearing the selection locks it again."
    }

    var body: some View {
        VStack(spacing: 0) {
            WorkspaceSummary(title: quit ? "Quit \(item.owner.name)?" : "Review Locked Folder",
                             detail: quit ? "Save your work in the app first." : "Unlocking selects just this folder for review.",
                             systemImage: quit ? "power" : "lock.open")
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    CleanupItemRow(item: item, selection: .constant([]), confirming: true)
                    Text(explanation)
                        .fixedSize(horizontal: false, vertical: true)
                    Label("Nothing is deleted until you confirm a cleanup.", systemImage: "checkmark.shield")
                        .font(.callout).foregroundStyle(.secondary)
                    if let error { Label(error, systemImage: "exclamationmark.triangle").textSelection(.enabled) }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(UpkeepLayout.pageInset)
            }
            WorkspaceDialogFooter {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
                Spacer()
                if working { ProgressView().controlSize(.small) }
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(quit ? "Quit & Rescan" : "Unlock & Select") {
                    guard !working else { return }
                    working = true
                    Task {
                        do {
                            let unlocked: AppDataLocator.Item?
                            if quit { try await store.quitForCleanup(item); unlocked = nil }
                            else { unlocked = try await store.unlockForCleanup(item) }
                            dismiss()
                            resolved(unlocked)
                        } catch { self.error = error.localizedDescription }
                        working = false
                    }
                }.buttonStyle(.borderedProminent)
            }.disabled(working)
        }
        .frame(width: 560, height: 420)
        .upkeepWorkspaceAppearance()
        .interactiveDismissDisabled(working)
    }
}

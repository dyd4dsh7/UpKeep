import AppKit
import SwiftUI

/// Both entry points end at the same immutable list. The confirmation never
/// discovers more data or selects a new candidate on behalf of the user.
struct AppRemovalReviewView: View {
    @UpkeepStoreReference private var store
    @Environment(\.dismiss) private var dismiss
    var app: InstalledApp?
    var package: HomebrewPackage?
    var selected: [AppDataLocator.Item] = []
    var inventory: UninstallerInventory?
    var measuringList = false
    var onChanged: () -> Void = {}
    @UpkeepState private var review: UninstallReview?
    @UpkeepState private var appSize: UninstallerInventory.Measurement?
    @UpkeepState private var selection: Set<String> = []
    @UpkeepState private var request: CleanupRequest?
    @UpkeepState private var error: String?
    @UpkeepState private var acknowledged = false
    @UpkeepState private var acknowledgedHomebrew = false
    @UpkeepState private var acknowledgedReview = false
    @UpkeepState private var working = false
    @UpkeepState private var checked = 0
    @UpkeepState private var outcome: CleanupOutcome?

    private var choices: [AppDataLocator.Item] {
        review?.data.items.filter { selection.contains($0.id) && $0.selectable } ?? selected
    }

    var body: some View {
        VStack(spacing: 0) {
            if let outcome {
                resultView(outcome)
            } else if working {
                let total = request?.uninstall == nil ? request?.items.count ?? 0 : 0
                WorkspaceScanningState(title: total > 1 ? "Deleting item \(checked + 1) of \(total)…" : "Checking your selection…",
                    detail: "Saving progress to History and keeping any items that changed.")
            } else if let request {
                confirmation(request)
            } else if let review {
                customize(review)
            } else {
                if let error {
                    WorkspaceEmptyState("Can’t verify this app", systemImage: "lock.shield",
                        description: Text(error))
                } else {
                    WorkspaceScanningState(title: "Reviewing \(app?.name ?? "your selection")…",
                        detail: "Checking the app and measuring local files. Nothing has been moved.")
                }
                WorkspaceDialogFooter { Spacer(); cancel }
            }
        }
        .frame(width: 640, height: 500)
        .upkeepWorkspaceAppearance()
        .interactiveDismissDisabled(working)
        .task {
            if let app {
                do {
                    let snapshot = try await store.reviewUninstall(app, package: package)
                    guard !Task.isCancelled else { return }
                    review = snapshot
                    // Let the user inspect the verified choices immediately.
                    // Dismissing the sheet also cancels its optional size walk.
                    guard !measuringList, inventory?.sizes[app.id] == nil else { return }
                    let size = await UninstallerInventory.Measurement.read(snapshot.app.url, matching: snapshot)
                    guard !Task.isCancelled else { return }
                    appSize = size
                    inventory?.remember(size, for: snapshot)
                } catch is CancellationError { return }
                catch {
                    guard !Task.isCancelled else { return }
                    self.error = error.localizedDescription
                }
            } else {
                request = CleanupRequest(uninstall: nil, items: selected)
            }
        }
    }

    private var cancel: some View {
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
    }

    private func customize(_ review: UninstallReview) -> some View {
        let chosen = choices
        let usesHomebrew = review.cask != nil
        return VStack(spacing: 0) {
            WorkspaceSummary(title: "Uninstall App", detail: usesHomebrew
                             ? "Homebrew manages this app. Extra cleanup is optional."
                             : "App data stays on your Mac unless you select it.",
                             systemImage: "trash")
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    appDetails(review)
                    WorkspaceSectionLabel(title: "Optional app data", count: review.data.items.count).padding(.top, 6)
                    ScanWarnings(messages: review.data.warnings)
                    if review.data.items.isEmpty {
                        Text("No additional app data is eligible for cleanup.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(review.data.items) { item in
                        CleanupItemRow(item: item, selection: $selection)
                    }
                    Label("Upkeep skips containers, shared folders, the Cookies folder and personal scripts.",
                          systemImage: "lock.shield")
                        .font(.callout).foregroundStyle(.secondary).padding(.vertical, 4)
                }.padding(UpkeepLayout.pageInset)
            }
            WorkspaceDialogFooter {
                if chosen.isEmpty {
                    Label(usesHomebrew ? "No extra data selected" : "Keep all app data", systemImage: "checkmark.shield")
                } else {
                    Text("\(chosen.count) optional · \(CleanupScan.size(CleanupScan.total(chosen)))").monospacedDigit()
                    Button(usesHomebrew ? "Clear Selection" : "Keep All Data") { selection = [] }
                }
                Spacer()
                cancel
                Button("Review Uninstall…") {
                    acknowledged = false
                    acknowledgedHomebrew = false
                    acknowledgedReview = false
                    request = CleanupRequest(uninstall: review, items: chosen)
                }.buttonStyle(.borderedProminent).disabled(review.manualQuitReason != nil)
            }
        }
    }

    private func appDetails(_ review: UninstallReview) -> some View {
        let app = review.app
        return HStack(alignment: .top, spacing: 12) {
            AppIcon(app: app, size: 42)
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(app.name).font(.headline).lineLimit(2).help(app.name)
                    Spacer(minLength: 0)
                    let size = inventory?.sizes[app.id] ?? appSize
                    Text(size.map { CleanupScan.size($0.bytes(for: review)) } ?? "Measuring…")
                        .monospacedDigit().foregroundStyle(.secondary).fixedSize()
                        .help("Estimated size of this app on disk")
                }
                Text(app.url.path).font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled).foregroundStyle(.secondary)
                if let tool = review.vendorTool {
                    Button("Show Publisher’s Uninstaller in Finder", systemImage: "folder") {
                        NSWorkspace.shared.activateFileViewerSelecting([tool])
                    }
                    .help(tool.path)
                    Text("This app includes a separate removal tool. Upkeep won’t run it. Check the publisher’s instructions before using it.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if let receipt = review.homebrew {
                    Text(verbatim: receipt.command.joined(separator: " "))
                        .font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    if receipt.usesTerminal {
                        Label("This command opens in Terminal and may ask for an administrator password.", systemImage: "terminal")
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text("Unused dependency removal is off. Homebrew can still remove files outside Trash. Use Homebrew to reinstall this app.")
                        .fixedSize(horizontal: false, vertical: true)
                    Group {
                        if !receipt.permanentRemovals.isEmpty {
                            Label("Removal outside Trash", systemImage: "exclamationmark.triangle")
                                .fontWeight(.semibold).padding(.top, 4)
                            ForEach(receipt.permanentRemovals.indices, id: \.self) { index in
                                Text(verbatim: receipt.permanentRemovals[index])
                                    .font(.caption).textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        if !receipt.effects.isEmpty {
                            DisclosureGroup("Installed removal actions (\(receipt.effects.count))") {
                                VStack(alignment: .leading, spacing: 5) {
                                    ForEach(receipt.effects.indices, id: \.self) { index in
                                        Text(verbatim: receipt.effects[index])
                                            .font(.caption).textSelection(.enabled)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 5)
                            }
                        }
                        if receipt.hasUnknownActions {
                            Label("Some actions or scripts can’t be previewed. Other files may be removed.",
                                  systemImage: "exclamationmark.triangle")
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                } else if app.isUpkeep {
                    Text("Upkeep will move itself to Trash and quit. Your settings and History stay here.")
                } else {
                    Text("The app will move to Trash. Finder may ask for an administrator password.")
                }
                if let reason = review.manualQuitReason {
                    Label(reason, systemImage: "lock.shield").fixedSize(horizontal: false, vertical: true)
                } else if review.wasRunning && !app.isUpkeep {
                    Label("Upkeep will ask the app to quit first. Save your work before continuing.",
                          systemImage: "exclamationmark.triangle")
                }
            }.font(.callout)
            RevealFileButton(url: app.url)
        }.padding(13).upkeepSurface()
    }

    private func confirmation(_ request: CleanupRequest) -> some View {
        let items = request.items
        let count = WorkspaceSummary.count(items.count, "data item", "data items")
        let sensitive = items.contains { $0.kind.sensitive }
        let permanent = request.uninstall == nil
        let manual = items.contains(where: \.needsApproval)
        let manualTypes = [
            items.contains(where: \.unlocked) ? "unlocked folders" : nil,
            items.contains { $0.source.isPersonalFile } ? "personal files" : nil,
            items.contains { $0.source == .project } ? "project caches" : nil,
            items.contains { $0.report == .actions } ? "workflow logs" : nil,
            items.contains(where: \.additionalAppLocation) ? "additional app caches or logs" : nil,
            items.contains { $0.developer?.isArchive == true } ? "Homebrew downloads" : nil,
            items.contains { $0.group == .scratch } ? "Claude scratch files" : nil,
            items.contains { $0.group == .temporary } ? "temporary folders" : nil,
            items.contains { $0.group == .games } ? "game caches" : nil
        ].compactMap { $0 }
        let usesHomebrew = request.uninstall?.cask != nil
        let appOnly = usesHomebrew ? "Homebrew · No extra data selected" : "App only · All app data will be kept"
        return VStack(spacing: 0) {
            WorkspaceSummary(title: request.uninstall == nil ? "Review Cleanup" : "Review Uninstall",
                             detail: items.isEmpty ? appOnly :
                                 "\(count) · About \(CleanupScan.size(CleanupScan.total(items))) on disk",
                             systemImage: "checklist")
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if let review = request.uninstall {
                        appDetails(review)
                    } else {
                        Label("Upkeep deletes these files right away. They don’t go to Trash and you can’t put them back.",
                              systemImage: "exclamationmark.triangle")
                            .font(.callout.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                    }
                    if !items.isEmpty {
                        WorkspaceSectionLabel(title: permanent ? "Delete permanently" : "Move to Trash", count: items.count)
                        ForEach(items) { item in
                            CleanupItemRow(item: item, selection: .constant([]), confirming: true)
                        }
                    }
                    if !permanent, !usesHomebrew || !items.isEmpty {
                        Label("Items in Trash keep using space until you empty it. Upkeep never empties Trash. Check History for recovery options.",
                              systemImage: "arrow.uturn.backward.circle")
                            .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
                            .padding(.vertical, 6)
                    }
                }.padding(UpkeepLayout.pageInset)
            }
            if usesHomebrew {
                Toggle("I understand that Homebrew may remove files outside Trash.", isOn: $acknowledgedHomebrew)
                    .toggleStyle(.checkbox).font(.callout.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, UpkeepLayout.pageInset).padding(.vertical, 12)
            }
            if sensitive {
                Toggle("I understand that removing this data can reset settings, sign me out or remove local work.",
                       isOn: $acknowledged)
                    .toggleStyle(.checkbox).font(.callout.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, UpkeepLayout.pageInset).padding(.vertical, 12)
            }
            if manual {
                Toggle("I checked the selected \(manualTypes.formatted()) and want to \(permanent ? "delete them permanently" : "move them to Trash").",
                       isOn: $acknowledgedReview)
                    .toggleStyle(.checkbox).font(.callout.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, UpkeepLayout.pageInset).padding(.vertical, 12)
            }
            WorkspaceDialogFooter {
                if request.uninstall != nil {
                    Button("Back") { self.request = nil }
                }
                Spacer()
                cancel
                Button(usesHomebrew ? "Uninstall with Homebrew" : permanent ? "Delete Permanently" : "Move to Trash",
                       role: .destructive) {
                    guard !working else { return }
                    working = true
                    checked = 0
                    Task {
                        let result = await store.performCleanup(request, acknowledgedData: acknowledged,
                                                                acknowledgedHomebrew: acknowledgedHomebrew,
                                                                acknowledgedReview: acknowledgedReview,
                                                                progress: { checked = $0 })
                        outcome = result
                        working = false
                        if result.record != nil { onChanged() }
                    }
                }
                .disabled((sensitive && !acknowledged) || (usesHomebrew && !acknowledgedHomebrew)
                          || (manual && !acknowledgedReview))
            }
        }
    }

    private func resultView(_ result: CleanupOutcome) -> some View {
        let entries = result.record?.trashedItems ?? []
        let title = result.message != nil ? "Review Results" : result.removedApp ? "App Removed" : "Cleanup Complete"
        let removed = Set(result.removed.map(\.originalPath))
        let permanent = request?.uninstall == nil
        let bytes = CleanupScan.total(request?.items.filter { removed.contains($0.url.path) } ?? [])
        let size = bytes > 0 ? " · About \(CleanupScan.size(bytes))" + (permanent ? " freed" : "") : ""
        return VStack(spacing: 0) {
            WorkspaceSummary(title: title, detail: "\(removed.count) \(permanent ? "deleted" : "moved to Trash")" + size,
                             systemImage: result.message == nil ? "checkmark.circle" : "exclamationmark.triangle")
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let message = result.message { Text(message).textSelection(.enabled) }
                    if bytes > 0, !permanent {
                        Label("Your Mac gets this space back when you empty Trash. Until then you can put items back from History.",
                              systemImage: "trash")
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(entries) { item in
                        HStack {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(item.outcomeDescription).font(.headline)
                                Text(item.originalPath).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                                if !item.trashPath.isEmpty {
                                    Text(item.trashPath).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                                }
                                if let note = item.note { Text(note).font(.callout) }
                            }
                            Spacer()
                            if item.outcome == .moved || item.outcome == .kept {
                                RevealFileButton(url: URL(fileURLWithPath: item.trashPath.isEmpty ? item.originalPath : item.trashPath))
                            }
                        }.padding(12).upkeepSurface()
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(UpkeepLayout.pageInset)
            }
            WorkspaceDialogFooter {
                if let record = result.record, store.updateHistory.contains(where: { $0.id == record.id }) {
                    Button("Show in History") {
                        dismiss()
                        store.revealInventoryResult(.history(record.id))
                    }
                }
                Spacer()
                if !removed.isEmpty, !permanent {
                    Button("Open Trash") { NSWorkspace.shared.open(TrashRecovery.trash) }
                }
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
    }
}

extension TrashedItem {
    var outcomeDescription: String {
        switch outcome {
        case .homebrew: "Removed by Homebrew · Reinstall with Homebrew"
        case .pending: "Removal unconfirmed · Check Finder"
        case .deleting: "Deletion unconfirmed · Check Finder"
        case .deleted: "Deleted"
        case .kept: "Kept"
        case .unavailable: "Unavailable"
        case .finder: "Moved to Trash · Use Finder to put it back"
        case .moved, nil: "Moved to Trash"
        }
    }
}

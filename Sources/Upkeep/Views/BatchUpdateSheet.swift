import SwiftUI

struct BatchUpdateSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @UpkeepStoreReference private var store
    @EnvironmentObject private var settings: AppSettings
    @ScaledMetric(relativeTo: .largeTitle) private var titleSize: CGFloat = 25
    let items: [BatchUpdateItem]
    let isCVEReview: Bool
    /// Updates that can turn on post-quantum key exchange. All start selected.
    let isPostQuantumReview: Bool

    private struct Entry: Identifiable {
        let id: String
        let index: Int
        let opensExternalUpdater: Bool
        let mayRequireAdministratorPassword: Bool
    }

    private let entries: [Entry]
    private let groups: [UpdateRiskGroup: [Entry]]
    @UpkeepState private var savedExpansion: Set<UpdateRiskGroup>?
    private var selectedOnly: Bool { savedExpansion != nil }
    private let recommendedIDs: Set<String>
    @StateObject private var state: BatchUpdateSheetState

    init(items: [BatchUpdateItem], isCVEReview: Bool = false, isPostQuantumReview: Bool = false) {
        self.items = items
        self.isCVEReview = isCVEReview
        self.isPostQuantumReview = isPostQuantumReview
        // Risk classification parses versions. Do it once per input list,
        // independent of selection, group expansion and progress changes.
        let entries = items.enumerated().map { index, item in
            Entry(id: item.id, index: index, opensExternalUpdater: item.opensExternalUpdater,
                  mayRequireAdministratorPassword: item.mayRequireAdministratorPassword)
        }
        let groups = Dictionary(grouping: entries) { items[$0.index].riskGroup }
        let recommended = Set((groups[.automatic] ?? []).lazy.map(\.id))
        self.entries = entries
        self.groups = groups
        self.recommendedIDs = recommended
        _state = StateObject(wrappedValue: BatchUpdateSheetState(
            selectedIDs: isCVEReview || isPostQuantumReview ? Set(entries.lazy.map(\.id)) : recommended,
            expandedGroups: isCVEReview || isPostQuantumReview ? Set(groups.keys) : [.automatic, .manual, .major]
        ))
    }

    var body: some View {
        let selected = state.summary == nil ? selectedEntries : []
        let running = store.runningAppsForBatch(selected.lazy.map { items[$0.index] }, matching: store.isRunningForDisplay)
        VStack(spacing: 0) {
            header(count: selected.count)
            Divider()
            Group {
                if let summary = state.summary {
                    resultsView(summary)
                        .upkeepStateTransition()
                } else {
                    reviewView(selected: selected, running: running)
                        .disabled(state.isRunning)
                        .upkeepStateTransition()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .upkeepAnimated(for: state.summary != nil, animation: UpkeepMotion.quick)
            footer(selected: selected, running: running)
        }
        .frame(minWidth: 680, idealWidth: 720, minHeight: 420, idealHeight: items.count <= 2 ? 420 : 560)
        .upkeepWorkspaceAppearance()
        .interactiveDismissDisabled(state.isRunning)
        .onReceive(NotificationCenter.default.publisher(for: SelfUpdateController.willRelaunch)) { _ in
            if !state.isRunning { dismiss() }
        }
    }

    private func header(count: Int) -> some View {
        HStack(spacing: 16) {
            WorkspaceGlyph(systemImage: headerIcon, size: 44, color: headerColor)
            VStack(alignment: .leading, spacing: 4) {
                Text(headerTitle)
                    .font(.system(size: titleSize, weight: .semibold))
                    .tracking(-0.6)
                    .accessibilityAddTraits(.isHeader)
                Text(headerSubtitle)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(headerSubtitle)
            }
            Spacer(minLength: 10)
            headerCount(count)
                .frame(width: state.isRunning ? 140 : nil, alignment: .trailing)
        }
        .padding(20)
    }

    private func headerCount(_ count: Int) -> some View {
        VStack(alignment: .trailing, spacing: 4) {
            if state.isRunning {
                if let progress = store.batchUpdateProgress, progress.total > 0 {
                    Text("\(progress.completed) of \(progress.total)")
                        .font(.callout.weight(.semibold).monospacedDigit())
                        .contentTransition(.numericText())
                        .upkeepAnimated(for: progress.completed, animation: UpkeepMotion.quick)
                    ProgressView(value: Double(progress.completed), total: Double(progress.total))
                        .accessibilityLabel("Batch update progress")
                } else {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("Preparing updates")
                }
            } else if state.summary == nil {
                Label("\(count) of \(items.count) selected", systemImage: count > 0 ? "checkmark.circle.fill" : "circle")
                    .font(.callout.weight(.medium).monospacedDigit())
                    .foregroundStyle(count > 0 ? Color.accentColor : .secondary)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(Color.accentColor.opacity(count > 0 ? 0.1 : 0), in: Capsule())
                    .fixedSize()
                    .contentTransition(.numericText())
                    .upkeepAnimated(for: count, animation: UpkeepMotion.quick)
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func reviewView(selected: [Entry], running: [InstalledApp]) -> some View {
        if items.isEmpty {
            WorkspaceEmptyState("Nothing to review", systemImage: "checkmark.circle",
                                description: Text(emptyReviewDetail))
        } else {
            populatedReviewView(selected: selected, running: running)
        }
    }

    private var emptyReviewDetail: String {
        if store.macOSUpdates.contains(where: { !$0.isFullInstaller }) {
            return "macOS updates install through Software Update, not this review. Other updates may have finished, been skipped, or changed since the list loaded."
        }
        return "These updates finished, were skipped, or changed since the list loaded. Close this review and check the Updates list again."
    }

    private func populatedReviewView(selected: [Entry], running: [InstalledApp]) -> some View {
        VStack(spacing: 0) {
            if isCVEReview {
                Text("Available updates may not fix every advisory. Finish any external updates in their source app.")
                    .font(.callout).foregroundStyle(.secondary).padding(.horizontal, 20).padding(.top, 14)
            } else if isPostQuantumReview {
                Text("Upkeep checks post-quantum readiness again afterwards. Some tools need a newer major version than these updates offer.")
                    .font(.callout).foregroundStyle(.secondary).padding(.horizontal, 20).padding(.top, 14)
            }
            HStack(spacing: 14) {
                if !selectedOnly, !isCVEReview, !isPostQuantumReview, !recommendedIDs.isEmpty {
                    Button("Select Recommended") { state.selectedIDs = recommendedIDs }
                        .disabled(state.selectedIDs == recommendedIDs)
                }
                if !selectedOnly {
                    Button("Select All") { state.selectedIDs = Set(entries.lazy.map(\.id)) }
                        .disabled(selected.count == items.count)
                }
                Button("Deselect All") { state.selectedIDs = [] }
                    .disabled(selected.isEmpty)
                Spacer()
                Button(action: toggleFilter) {
                    Label(selectedOnly ? "Show All Updates" : "Show Selected",
                          systemImage: selectedOnly ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                }
                .disabled(selected.isEmpty && !selectedOnly)
                .accessibilityHint("Filter the list without changing which updates will run.")
            }
            // `.link` is always system blue; this keeps the sheet's green tint.
            .buttonStyle(TintedLinkButtonStyle())
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .onChange(of: selected.isEmpty) { _, empty in
                if empty && selectedOnly { toggleFilter() }
            }

            if !running.isEmpty {
                Label(runningAppsNotice(running), systemImage: "power")
                    .font(.callout)
                    .lineLimit(2)
                    .help(running.map(\.name).formatted())
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)
                    .padding(.top, 9)
            }

            if selected.contains(where: \.mayRequireAdministratorPassword) {
                Label(
                    "Selected Homebrew casks may open Terminal and request your administrator password.",
                    systemImage: "lock.shield.fill"
                )
                .font(.callout)
                .foregroundStyle(.orange)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.top, 9)
            }

            ScrollView {
                LazyVStack(spacing: 11) {
                    ForEach(UpdateRiskGroup.allCases) { group in
                        if let groupItems = groups[group] {
                            let visible = selectedOnly ? groupItems.filter { state.selectedIDs.contains($0.id) } : groupItems
                            if !visible.isEmpty {
                                reviewGroup(group, entries: visible)
                            }
                        }
                    }
                }
                .padding(20)
            }
            .id(selectedOnly)
            .upkeepAnimated(for: state.expandedGroups)
        }
    }

    private func toggleFilter() {
        if let savedExpansion {
            state.expandedGroups = savedExpansion
            self.savedExpansion = nil
        } else {
            savedExpansion = state.expandedGroups
            state.expandedGroups = Set(groups.keys)
        }
    }

    private func reviewGroup(_ group: UpdateRiskGroup, entries: [Entry]) -> some View {
        let expanded = state.expandedGroups.contains(group)
        let count = selectedOnly ? entries.count : entries.count { state.selectedIDs.contains($0.id) }
        return LazyVStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Toggle(sources: groupBindings(entries, selectedCount: count), isOn: \.self) { EmptyView() }
                    .labelsHidden()
                    .toggleStyle(.checkbox)
                    .fixedSize()
                    .accessibilityLabel("Select all \(group.title)")
                BatchGroupHeader(
                    group: group,
                    itemCount: entries.count,
                    selectedCount: count,
                    isExpanded: expanded
                ) {
                    if expanded {
                        state.expandedGroups.remove(group)
                    } else {
                        state.expandedGroups.insert(group)
                    }
                }
            }
            if expanded {
                Text(groupDetail(group))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 26)
                    .padding(.bottom, 10)
                ForEach(entries) { entry in
                    Divider()
                    BatchReviewRow(item: items[entry.index], isSelected: selectionBinding(for: entry.id))
                }
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 5)
        .upkeepSurface()
    }

    @ViewBuilder private func resultsView(_ summary: BatchUpdateSummary) -> some View {
        if summary.results.isEmpty {
            WorkspaceEmptyState(
                "No updates ran",
                systemImage: "clock.arrow.circlepath",
                description: Text("Close this review and check the current update list before trying again.")
            )
        } else {
            ScrollView {
                VStack(spacing: 12) {
                    resultGroup(.failed, title: "Couldn’t finish", in: summary)
                    resultGroup(.opened, title: "Finish in source app", in: summary)
                    resultGroup(.updated, title: "Updated", in: summary)
                    resultGroup(.notStarted, title: "Not started", in: summary)
                }
                .padding(20)
            }
        }
    }

    @ViewBuilder private func resultGroup(
        _ outcome: BatchUpdateResult.Outcome,
        title: String,
        in summary: BatchUpdateSummary
    ) -> some View {
        let indices = summary.indices(for: outcome)
        if !indices.isEmpty {
            LazyVStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: resultIcon(outcome))
                        .foregroundStyle(resultColor(outcome))
                        .accessibilityHidden(true)
                    WorkspaceSectionLabel(title: title, count: indices.count)
                }
                .padding(.vertical, 9)
                ForEach(indices, id: \.self) { index in
                    let result = summary.results[index]
                    Divider()
                    HStack(alignment: .top, spacing: 10) {
                        BatchItemIcon(item: result.item)
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(result.item.name).font(.callout.weight(.semibold))
                                if outcome == .failed {
                                    Spacer(minLength: 8)
                                    Text("Requested \(result.item.displayedVersion)")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Text(result.detail).font(.callout).foregroundStyle(.secondary)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                            if let warning = result.warning {
                                Label(warning, systemImage: "exclamationmark.triangle")
                                    .font(.caption).foregroundStyle(UpkeepColors.warning(in: colorScheme))
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 10)
                }
            }
            .padding(.horizontal, 14)
            .upkeepSurface()
        }
    }

    private func footer(selected: [Entry], running: [InstalledApp]) -> some View {
        WorkspaceDialogFooter {
            if state.summary == nil && !state.isRunning {
                let external = selected.count(where: \.opensExternalUpdater)
                if external > 0 {
                    Label(WorkspaceSummary.count(external, "update opens another app", "updates open another app"),
                          systemImage: "arrow.up.right.square")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if state.summary != nil {
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .keyboardShortcut(.cancelAction)
            } else if state.isRunning {
                // Never interrupts an install; the rest are reported as not started.
                Button(isStopRequested ? "Stopping After Current Update…" : "Stop After Current Update") {
                    store.requestBatchStop()
                }
                .disabled(isStopRequested)
                Button("Updating…", action: {})
                    .buttonStyle(.borderedProminent)
                    .disabled(true)
            } else {
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                let title = running.isEmpty ? "Update \(selected.count)" : "Quit Apps and Update \(selected.count)"
                Button(selected.isEmpty ? "Update Selected" : title, action: submit)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(selected.isEmpty || state.isRunning)
            }
        }
    }

    private func submit() {
        let selected = selectedEntries.map { items[$0.index] }
        guard !selected.isEmpty, !state.isRunning else { return }
        state.isRunning = true
        Task {
            state.summary = isCVEReview
                ? await store.performCVEBatchUpdates(selected)
                : await store.performBatchUpdates(selected)
            state.isRunning = false
        }
    }

    // A native mixed checkbox needs only one source per distinct value.
    // Only the source changing value writes the entire group in one operation.
    private func groupBindings(_ entries: [Entry], selectedCount: Int) -> [Binding<Bool>] {
        let mixed = selectedCount > 0 && selectedCount < entries.count
        let values = mixed ? [false, true] : [selectedCount > 0]
        return values.map { value in
            Binding(get: { value }, set: { [state] selected in
                guard selected != value else { return }
                let ids = entries.lazy.map(\.id)
                if selected { state.selectedIDs.formUnion(ids) }
                else { state.selectedIDs.subtract(ids) }
            })
        }
    }

    private func selectionBinding(for id: String) -> Binding<Bool> {
        return Binding(
            get: { [state] in state.selectedIDs.contains(id) },
            set: { [state] selected in
                if selected { state.selectedIDs.insert(id) }
                else { state.selectedIDs.remove(id) }
            }
        )
    }

    private var isStopRequested: Bool { store.updateExecutionState.isBatchStopRequested }

    private func groupDetail(_ group: UpdateRiskGroup) -> String {
        guard !isCVEReview, !isPostQuantumReview, settings.sidebarViewMode == .basic, group.isAdvanced else { return group.detail }
        return group.detail + " Usually reviewed in Advanced mode."
    }

    private func runningAppsNotice(_ running: [InstalledApp]) -> String {
        if running.count > 3 {
            return "Upkeep will quit \(running.count) running apps before updating and reopen them afterwards."
        }
        let names = running.map(\.name).formatted()
        let pronoun = running.count == 1 ? "it" : "them"
        return "Upkeep will quit \(names) before updating and reopen \(pronoun) afterwards."
    }

    private var selectedEntries: [Entry] { entries.filter { state.selectedIDs.contains($0.id) } }

    private var headerTitle: String {
        if state.summary != nil { return "Update Results" }
        if state.isRunning { return "Updating Software" }
        if isPostQuantumReview { return "Update for Post-Quantum" }
        return isCVEReview ? "Update Affected Software" : "Review Updates"
    }

    private var headerSubtitle: String {
        if let summary = state.summary {
            guard !summary.results.isEmpty else { return "No updates ran." }
            return [(summary.updatedCount, "updated"), (summary.failedCount, "failed"),
                    (summary.openedCount, "opened externally"), (summary.notStartedCount, "not started")]
                .compactMap { count, label in count > 0 ? "\(count) \(label)" : nil }
                .joined(separator: " · ")
        }
        if state.isRunning {
            let current = store.batchUpdateProgress?.itemName ?? "Preparing selected updates…"
            return isStopRequested ? "Stopping after \(current)" : current
        }
        if selectedOnly { return "Showing selected updates only. Uncheck an item to remove it." }
        return "Select individual updates or an entire group."
    }

    private var headerIcon: String {
        if let summary = state.summary {
            if summary.results.isEmpty { return "clock.arrow.circlepath" }
            if summary.failedCount > 0 {
                return summary.failedCount == summary.results.count ? resultIcon(.failed) : "exclamationmark.triangle.fill"
            }
            if summary.notStartedCount > 0 { return resultIcon(.notStarted) }
            return resultIcon(summary.openedCount > 0 ? .opened : .updated)
        }
        return state.isRunning ? "arrow.triangle.2.circlepath" : "checklist"
    }

    private var headerColor: Color {
        guard let summary = state.summary, !summary.results.isEmpty else { return .accentColor }
        if summary.failedCount == summary.results.count { return resultColor(.failed) }
        if summary.failedCount > 0 { return UpkeepColors.warning(in: colorScheme) }
        if summary.notStartedCount > 0 { return resultColor(.notStarted) }
        return resultColor(summary.openedCount > 0 ? .opened : .updated)
    }

    private func resultIcon(_ outcome: BatchUpdateResult.Outcome) -> String {
        switch outcome {
        case .updated: "checkmark.circle.fill"
        case .opened: "arrow.up.right.circle.fill"
        case .failed: "xmark.circle.fill"
        case .notStarted: "pause.circle.fill"
        }
    }
    private func resultColor(_ outcome: BatchUpdateResult.Outcome) -> Color {
        switch outcome { case .updated: .green; case .opened: .blue; case .failed: .red; case .notStarted: .secondary }
    }
}

private extension UpdateRiskGroup {
    /// Groups Basic mode keeps collapsed and unselected in batch review.
    var isAdvanced: Bool { [.prerelease, .dependency, .developer].contains(self) }
}

@MainActor
private final class BatchUpdateSheetState: ObservableObject {
    @Published var selectedIDs: Set<String>
    @Published var summary: BatchUpdateSummary?
    @Published var isRunning = false
    @Published var expandedGroups: Set<UpdateRiskGroup>

    init(selectedIDs: Set<String>, expandedGroups: Set<UpdateRiskGroup>) {
        self.selectedIDs = selectedIDs
        self.expandedGroups = expandedGroups
    }
}

/// A text button in the accent tint that dims when disabled or pressed.
private struct TintedLinkButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(Color.accentColor)
            .opacity(isEnabled ? (configuration.isPressed ? 0.6 : 1) : 0.4)
            .contentShape(Rectangle())
    }
}

private struct BatchGroupHeader: View {
    let group: UpdateRiskGroup
    let itemCount: Int
    let selectedCount: Int
    let isExpanded: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 10) {
                Image(systemName: group.systemImage)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(groupColor)
                    .frame(width: 22)
                Text(group.title)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.primary)
                Spacer()
                // One count: "2 of 3" while some are selected, otherwise the total.
                Text(selectedCount > 0 ? "\(selectedCount) of \(itemCount)" : "\(itemCount)")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(selectedCount > 0 ? Color.accentColor : .secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(selectedCount > 0 ? AnyShapeStyle(Color.accentColor.opacity(0.14)) : AnyShapeStyle(.quaternary),
                                in: Capsule())
                    .contentTransition(.numericText())
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
            }
            .contentShape(Rectangle())
            .padding(.vertical, 5)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(group.title), \(WorkspaceSummary.count(itemCount, "update", "updates"))"
            + (selectedCount > 0 ? ", \(selectedCount) selected" : ""))
        .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
        .accessibilityHint(group.detail)
    }

    private var groupColor: Color {
        switch group {
        case .automatic: .green
        case .manual: .orange
        case .major: .red
        case .prerelease: .purple
        case .dependency: .blue
        case .developer: .indigo
        }
    }
}

private struct BatchReviewRow: View {
    @UpkeepStoreReference private var store
    let item: BatchUpdateItem
    @Binding var isSelected: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Toggle("", isOn: $isSelected)
                .labelsHidden()
                .toggleStyle(.checkbox)
                .fixedSize()
                .accessibilityLabel(item.name)
            BatchItemIcon(item: item)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Text(item.name).fontWeight(.semibold)
                    if isAppRunning {
                        RunningBadge()
                    }
                }
                Text(item.actionDescription).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            VersionTransitionView(current: item.currentVersion, latest: item.displayedVersion)
            Color.clear.frame(width: 16, height: 16)
                .overlay {
                    if item.opensExternalUpdater {
                        Image(systemName: "arrow.up.right.square")
                            .foregroundStyle(.secondary)
                            .help("Requires completion outside Upkeep")
                    }
                }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 5)
    }

    private var isAppRunning: Bool {
        switch item {
        case let .application(update):
            store.isRunningForDisplay(update.app)
        case let .homebrew(package):
            package.kind == .cask && store.homebrewPackageApp(for: package).map { store.isRunningForDisplay($0) } == true
        case .developer, .model:
            false
        }
    }
}

private extension BatchUpdateItem {
    var displayedVersion: String {
        if case let .application(update) = self { return update.displayAvailableVersion }
        return availableVersion
    }
}

private struct BatchItemIcon: View {
    let item: BatchUpdateItem

    var body: some View {
        switch item {
        case let .application(update): AppIcon(app: update.app, size: 34)
        case .homebrew: PackageSourceIcon(name: "homebrew", size: 34)
        case let .developer(package): PackageManagerIcon(manager: package.manager, size: 34)
        case let .model(model): LocalModelRuntimeIcon(runtime: model.runtime, size: 34)
        }
    }
}

import SwiftUI

struct BatchUpdateSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.colorScheme) private var scheme
    let store: UpkeepStore
    let items: [BatchUpdateItem]
    let source: BatchReviewSource

    private let groups: [UpdateRiskGroup: [BatchUpdateItem]]
    private let recommended: Set<BatchUpdateItem>
    @UpkeepState private var customSelection: Set<BatchUpdateItem>?
    @UpkeepState private var expandedGroups: Set<UpdateRiskGroup>
    @UpkeepState private var selectedOnly = false
    @UpkeepState private var savedExpansion = Set<UpdateRiskGroup>()

    init(store: UpkeepStore, items: [BatchUpdateItem], source: BatchReviewSource = .updates) {
        self.store = store
        self.items = items
        self.source = source
        let groups = Dictionary(grouping: items) { store.reviewGroup(for: $0) }
        self.groups = groups
        recommended = Set(groups[.automatic] ?? [])
        let first = UpdateRiskGroup.allCases.first { groups[$0] != nil } ?? .automatic
        _expandedGroups = UpkeepState(initialValue: [.automatic, first])
    }

    // Follow incoming scan results until the first edit. A replacement offer
    // for the same installation must never inherit an explicit checkmark.
    private var selection: Set<BatchUpdateItem> {
        get { customSelection ?? recommended }
        nonmutating set { customSelection = newValue }
    }

    var body: some View {
        let selected = items.filter(selection.contains)
        let running = store.runningAppsForBatch(selected, matching: store.isRunningForDisplay)
        VStack(spacing: 0) {
            header(count: selected.count)
            if items.isEmpty {
                WorkspaceEmptyState("Nothing to review", systemImage: "checkmark.circle",
                                    description: Text("Check the Updates list again. macOS updates install through Software Update."))
            } else {
                selectionTools(count: selected.count)
                Divider()
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(UpdateRiskGroup.allCases) { group in
                            if let entries = groups[group] {
                                let visible = selectedOnly ? entries.filter(selection.contains) : entries
                                if !visible.isEmpty { reviewGroup(group, items: visible) }
                            }
                        }
                    }
                    .padding(16)
                }
                .id(selectedOnly)
                notices(selected: selected, running: running)
            }
            footer(selected: selected, running: running)
        }
        .frame(minWidth: 660, idealWidth: 720, minHeight: 400, idealHeight: items.count <= 2 ? 420 : 560)
        .upkeepWorkspaceAppearance()
        .onChange(of: selectedOnly) { _, filtered in
            if filtered {
                savedExpansion = expandedGroups
                expandedGroups = Set(groups.keys)
            } else {
                expandedGroups = savedExpansion
            }
        }
        .onChange(of: selected.isEmpty) { _, empty in
            if empty { selectedOnly = false }
        }
        .onChange(of: recommended) { old, new in
            customSelection?.subtract(old.subtracting(new))
        }
        .onReceive(NotificationCenter.default.publisher(for: SelfUpdateController.willRelaunch)) { _ in dismiss() }
    }

    private var selectionHint: String {
        if selectedOnly { return "Uncheck an update to remove it from this list." }
        if recommended.isEmpty { return "Choose the updates you want to run." }
        if selection == recommended { return "Only recommended updates are selected." }
        return "Select individual updates or an entire group."
    }

    private func header(count: Int) -> some View {
        HStack(spacing: 12) {
            WorkspaceGlyph(systemImage: "checklist", size: 40)
            VStack(alignment: .leading, spacing: 3) {
                Text(source.title)
                    .font(.title2.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Text(selectionHint)
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Text("\(count) of \(items.count) selected")
                .font(.callout.weight(.semibold).monospacedDigit())
                .foregroundStyle(count > 0 ? Color.accentColor : .secondary)
                .contentTransition(.numericText())
                .fixedSize()
        }
        .padding(18)
    }

    private func selectionTools(count: Int) -> some View {
        HStack(spacing: 10) {
            if !recommended.isEmpty {
                Button("Select Recommended") { selection = recommended }
                    .disabled(selection == recommended)
            }
            Button("Select All") { selection = Set(items) }.disabled(count == items.count)
            Button("Deselect All") { selection = [] }.disabled(count == 0)
            Spacer(minLength: 8)
            Picker("Show updates", selection: $selectedOnly) {
                Text("All").tag(false)
                Text("Selected (\(count))").tag(true)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .fixedSize()
            .disabled(count == 0)
            .accessibilityHint("Filter the list without changing which updates will run.")
        }
        .padding(.horizontal, 18)
        .padding(.bottom, 12)
    }

    private func reviewGroup(_ group: UpdateRiskGroup, items: [BatchUpdateItem]) -> some View {
        let expanded = expandedGroups.contains(group)
        let count = items.count(where: selection.contains)
        return LazyVStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Toggle(sources: groupBindings(items, selectedCount: count), isOn: \.self) { EmptyView() }
                    .labelsHidden().toggleStyle(.checkbox).fixedSize()
                    .accessibilityLabel("Select all \(group.title)")
                BatchGroupHeader(group: group, itemCount: items.count, selectedCount: count, isExpanded: expanded) {
                    if expanded { expandedGroups.remove(group) }
                    else { expandedGroups.insert(group) }
                }
            }
            Text(groupDetail(group))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 26)
                .padding(.bottom, 6)
            if expanded {
                ForEach(items) { item in
                    Divider()
                    BatchReviewRow(item: item, isSelected: Binding(
                        get: { selection.contains(item) },
                        set: { checked in
                            if checked { selection.insert(item) }
                            else { selection.remove(item) }
                        }
                    ))
                }
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 6)
        .upkeepSurface()
    }

    // Supply one binding per distinct value for the native mixed checkbox.
    private func groupBindings(_ items: [BatchUpdateItem], selectedCount: Int) -> [Binding<Bool>] {
        let mixed = selectedCount > 0 && selectedCount < items.count
        let values = mixed ? [false, true] : [selectedCount > 0]
        return values.map { value in
            Binding(get: { value }, set: { checked in
                guard checked != value else { return }
                if checked { selection.formUnion(items) }
                else { selection.subtract(items) }
            })
        }
    }

    private func groupDetail(_ group: UpdateRiskGroup) -> String {
        if source == .updates, settings.sidebarViewMode == .basic,
           [.prerelease, .dependency, .developer].contains(group) {
            return group.detail + " Usually reviewed in Advanced mode."
        }
        return group.detail
    }

    @ViewBuilder private func notices(selected: [BatchUpdateItem], running: [InstalledApp]) -> some View {
        let password = selected.contains(where: \.mayRequireAdministratorPassword)
        let external = selected.count(where: \.opensExternalUpdater)
        if password || !running.isEmpty || external > 0 || source != .updates {
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                if source == .cve {
                    Text("These updates may not fix every advisory.")
                } else if source == .postQuantum {
                    Text("Upkeep will check readiness again afterwards. Some tools may need a newer major version.")
                }
                if !running.isEmpty {
                    let names = running.map(\.name).formatted()
                    let apps = running.count > 3 ? "\(running.count) running apps" : names
                    Label("Upkeep will quit and reopen \(apps).", systemImage: "power").help(names)
                }
                if external > 0 {
                    Label(WorkspaceSummary.count(external, "update opens another app", "updates open another app"),
                          systemImage: "arrow.up.right.square")
                }
                if password {
                    Label("Homebrew may ask for your administrator password in Terminal.", systemImage: "lock.shield.fill")
                        .foregroundStyle(UpkeepColors.warning(in: scheme))
                }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
        }
    }

    private func footer(selected: [BatchUpdateItem], running: [InstalledApp]) -> some View {
        let busy = selected.contains { store.isWorking($0.updateOperationID) }
        return WorkspaceDialogFooter {
            Text(busy ? "Wait for the current operation or deselect the busy item." : "You can keep using Upkeep during updates.")
                .font(.callout).foregroundStyle(.secondary)
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            let title = running.isEmpty ? "Update \(selected.count)" : "Quit Apps and Update \(selected.count)"
            Button(selected.isEmpty ? "Update Selected" : title) {
                store.startReviewedUpdates(selected, source: source)
                dismiss()
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(selected.isEmpty || busy || store.isWorking(.unifiedBatch))
        }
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
        Toggle(isOn: $isSelected) {
            rowContent
        }
        .toggleStyle(.checkbox)
        .accessibilityLabel(item.name)
        .accessibilityHint(actionDetail)
    }

    private var actionDetail: String {
        if item.mayRequireAdministratorPassword { return item.actionDescription + " · May require password" }
        if case let .homebrew(package) = item, package.isVersionRollback { return "Install an older version with Homebrew" }
        return item.actionDescription
    }

    private var rowContent: some View {
        HStack(alignment: .center, spacing: 10) {
            BatchItemIcon(item: item)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Text(item.name).fontWeight(.semibold).lineLimit(1).truncationMode(.middle).help(item.name)
                    if isAppRunning {
                        RunningBadge()
                    }
                }
                Text(actionDetail).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(2).truncationMode(.middle).help(actionDetail)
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
        .padding(.vertical, 7)
        .contentShape(Rectangle())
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

extension BatchUpdateItem {
    var displayedVersion: String {
        if case let .application(update) = self { return update.displayAvailableVersion }
        return availableVersion
    }
}

struct BatchItemIcon: View {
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

import SwiftUI

private struct HistoryDay: Identifiable {
    let day: Date
    let records: ArraySlice<UpdateRecord>

    var id: Date { day }
}

private enum HistoryFilter: Hashable {
    case all, recoverable, removals, kind(UpdateRecordKind)

    var title: String {
        switch self {
        case .all: "All activity"
        case .recoverable: "Can restore"
        case .removals: "Cleanups and uninstalls"
        case .kind(let kind): kind.rawValue
        }
    }
}

/// Checking the file system is separate from rendering and selecting rows.
/// Restore and Put Back still verify the files again when invoked.
private struct HistoryAvailability: Equatable, Sendable {
    enum Action: Equatable, Sendable { case restore, putBack, backInPlace }
    let generation: UInt64
    let actions: [UUID: Action]
    let recoverableCount: Int

    @concurrent
    static func read(_ records: [UpdateRecord], generation: UInt64) async -> Self? {
        var actions: [UUID: Action] = [:]
        var count = 0
        for record in records {
            guard !Task.isCancelled else { return nil }
            if record.isUninstall || record.isCleanup {
                let entries = TrashRecovery.inspect(record)
                if entries.contains(where: \.canRestore) {
                    actions[record.id] = .putBack
                    count += 1
                } else if !entries.isEmpty && entries.allSatisfy({ $0.status == .restored }) {
                    actions[record.id] = .backInPlace
                }
            } else if record.canRevertDirectly {
                actions[record.id] = .restore
                count += 1
            }
        }
        return Self(generation: generation, actions: actions, recoverableCount: count)
    }

    func canRecover(_ id: UUID) -> Bool {
        actions[id] == .restore || actions[id] == .putBack
    }
}

private struct HistorySnapshot {
    let ids: [UUID]
    let days: [HistoryDay]
    let availableKinds: [UpdateRecordKind]

    struct Key: Equatable {
        let generation: UInt64
        let filter: HistoryFilter
        let availabilityRevision: UInt64
        let calendar: Calendar
    }

    init(records: [UpdateRecord], key: Key, availability: HistoryAvailability?) {
        let filtered: [UpdateRecord] = switch key.filter {
        case .all: records
        case .removals: records.filter { $0.isCleanup || $0.isUninstall }
        case .kind(let kind): records.filter { $0.kind == kind }
        case .recoverable: records.filter { availability?.canRecover($0.id) == true }
        }
        ids = filtered.map(\.id)
        // History is newest first. Each day can share the original array's storage.
        var groups: [HistoryDay] = []
        var start = filtered.startIndex
        while start < filtered.endIndex {
            let day = key.calendar.startOfDay(for: filtered[start].date)
            var end = start + 1
            while end < filtered.endIndex, filtered[end].date >= day { end += 1 }
            groups.append(HistoryDay(day: day, records: filtered[start..<end]))
            start = end
        }
        days = groups
        availableKinds = Set(records.lazy.map(\.kind))
            .sorted { $0.rawValue.localizedStandardCompare($1.rawValue) == .orderedAscending }
    }
}

struct UpdateHistoryView: View {
    @UpkeepStoreReference private var store
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var scheme
    @FocusState private var listFocused: Bool
    @UpkeepState private var filter = HistoryFilter.all
    @UpkeepState private var availability: HistoryAvailability?
    @UpkeepState private var refreshID: UInt64 = 0
    @UpkeepState private var availabilityRevision: UInt64 = 0
    @UpkeepState private var selectedRecordID: UUID?
    @UpkeepState private var showingStorage = false
    @UpkeepState private var reviewing: UpdateRecord?

    @UpkeepState private var projection = ProjectionCache<HistorySnapshot, HistorySnapshot.Key>()

    var body: some View {
        let generation = store.library.historyGeneration
        let key = HistorySnapshot.Key(generation: generation, filter: filter,
            availabilityRevision: filter == .recoverable ? availabilityRevision : 0, calendar: .current)
        let snapshot = projection.values(for: key) {
            HistorySnapshot(records: store.updateHistory, key: key, availability: currentAvailability)
        }
        VStack(spacing: 0) {
            if filter == .recoverable, currentAvailability == nil {
                ProgressView("Checking restore options…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if snapshot.ids.isEmpty {
                WorkspaceEmptyState(
                    emptyTitle,
                    systemImage: filter == .all ? "clock" : "line.3.horizontal.decrease.circle",
                    description: Text(emptyDescription)
                ).frame(maxWidth: .infinity, maxHeight: .infinity)
                    .upkeepStateTransition()
            } else {
                historyList(snapshot)
                    .id(filter)
            }
        }
        .task(id: generation &+ refreshID) {
            guard let latest = await HistoryAvailability.read(store.updateHistory, generation: generation),
                  !Task.isCancelled, latest != availability else { return }
            availability = latest
            availabilityRevision &+= 1
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { refreshID &+= 1 }
        }
        .onChange(of: showingStorage) { _, showing in
            if !showing { refreshID &+= 1 }
        }
        .onChange(of: store.navigation.inventoryReveal, initial: true) { _, reveal in
            if reveal == .removalHistory {
                filter = .removals
                store.navigation.inventoryReveal = nil
            }
        }
        .onChange(of: revealedRecordID) { _, id in
            if let id, !snapshot.ids.contains(id) { filter = .all }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            WorkspaceSummary(title: "History",
                detail: "\(WorkspaceSummary.count(snapshot.ids.count, "record", "records")) · \(filter.title)",
                systemImage: "clock.arrow.circlepath") {
                if filter != .all {
                    Button("Clear Filter", systemImage: "xmark.circle") { filter = .all }
                } else if let count = currentAvailability?.recoverableCount, count > 0 {
                    Button("Can Restore (\(count))", systemImage: "arrow.uturn.backward") { filter = .recoverable }
                        .help("Show available app backups and items that can be put back from the Trash")
                }
            }
        }
        .toolbar {
            ToolbarItem {
                Button("Recovery Storage", systemImage: "externaldrive") {
                    showingStorage = true
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    filterButton(.all)
                    filterButton(.recoverable)
                    filterButton(.removals)
                    Divider()
                    ForEach(snapshot.availableKinds, id: \.self) { kind in
                        filterButton(.kind(kind))
                    }
                } label: {
                    ListControlLabel(systemImage: "line.3.horizontal.decrease", isActive: filter != .all)
                }
                .menuIndicator(.hidden)
                .toolbarControlLabel("Filter update history")
            }
        }
        .sheet(isPresented: $showingStorage) {
            RecoveryStorageSheet()
        }
        .sheet(item: $reviewing, onDismiss: { refreshID &+= 1 }) { record in
            TrashRecoverySheet(record: record)
        }
        .confirmationDialog(
            "Restore \(store.pendingRevert?.name ?? "this app")?",
            isPresented: Binding(get: { store.pendingRevert != nil }, set: { if !$0 { store.pendingRevert = nil } }),
            titleVisibility: .visible
        ) {
            if let record = store.pendingRevert {
                Button("Restore version \(record.fromVersionLabel)", role: .destructive) {
                    store.pendingRevert = nil
                    Task { await store.revert(record) }
                }
            }
            Button("Cancel", role: .cancel) { store.pendingRevert = nil }
        } message: {
            Text("Upkeep verifies the backup before replacing the current app. If the app is open, Upkeep will ask you to quit it. The replaced copy moves to Trash after the restore succeeds.")
        }
    }

    private var currentAvailability: HistoryAvailability? {
        availability?.generation == store.library.historyGeneration ? availability : nil
    }

    private var emptyTitle: String {
        switch filter {
        case .all: "No history yet"
        case .recoverable: "Nothing to restore"
        case .removals: "No cleanups or uninstalls yet"
        case .kind: "No matching history"
        }
    }

    private var emptyDescription: String {
        switch filter {
        case .all: "Updates, cleanups and uninstalls appear here, with recovery options where available."
        case .recoverable: "No available app backups or items that can be put back from the Trash."
        case .removals: "Files deleted by Cleaner and uninstalled apps will appear here."
        case .kind: "Choose another type to see its history."
        }
    }

    private func filterButton(_ choice: HistoryFilter) -> some View {
        Button { filter = choice } label: {
            MenuSelectionLabel(title: choice.title, isSelected: filter == choice)
        }
    }

    private var revealedRecordID: UUID? {
        guard case let .history(id) = store.navigation.inventoryReveal else { return nil }
        return id
    }

    private func historyList(_ snapshot: HistorySnapshot) -> some View {
        ScrollViewReader { proxy in
            // AppKit's self-sizing outline can re-enter row measurement as
            // sections change. Like Updates, use explicit row selection and
            // scrolling. Keep long histories lazy and allow wrapped versions.
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(snapshot.days) { group in
                        Text(dayTitle(group.day))
                            .font(.callout.weight(.semibold)).foregroundStyle(.secondary)
                            .padding(.top, 16).padding(.bottom, 8).padding(.horizontal, 10)
                            .accessibilityAddTraits(.isHeader)
                        ForEach(group.records) { record in
                            historyRow(record)
                                .padding(.horizontal, 10).padding(.vertical, 4)
                                .background {
                                    if selectedRecordID == record.id {
                                        RoundedRectangle(cornerRadius: 8).fill(.tint.opacity(0.15))
                                    }
                                }
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    selectedRecordID = record.id
                                    listFocused = true
                                }
                                .accessibilityElement(children: .contain)
                                .accessibilityAddTraits(selectedRecordID == record.id ? [.isSelected] : [])
                                .id(record.id)
                            Divider().padding(.leading, 54)
                        }
                    }
                }
                .padding(.horizontal, 14).padding(.bottom, 20)
            }
            .background(UpkeepPalette.surface(in: scheme))
            .focusable().focused($listFocused).focusEffectDisabled()
            .onMoveCommand { direction in
                guard !snapshot.ids.isEmpty, direction == .up || direction == .down else { return }
                let current = selectedRecordID.flatMap { snapshot.ids.firstIndex(of: $0) }
                let next = direction == .up ? max(0, (current ?? snapshot.ids.count) - 1)
                    : min(snapshot.ids.count - 1, (current ?? -1) + 1)
                let id = snapshot.ids[next]
                selectedRecordID = id
                proxy.scrollTo(id)
            }
            .onKeyPress(.return) {
                guard let id = selectedRecordID, snapshot.ids.contains(id),
                      let record = store.updateHistory.first(where: { $0.id == id }),
                      record.trashedItems != nil else { return .ignored }
                reviewing = record
                return .handled
            }
            .onChange(of: revealedRecordID.flatMap { snapshot.ids.contains($0) ? $0 : nil }, initial: true) { _, id in
                guard let id else { return }
                selectedRecordID = id
                proxy.scrollTo(id, anchor: .center)
                store.navigation.inventoryReveal = nil
            }
        }
    }

    @ViewBuilder
    private func historyRow(_ record: UpdateRecord) -> some View {
        StandardItemRow(isSelected: selectedRecordID == record.id) {
            WorkspaceGlyph(systemImage: record.kind.systemImage, size: 34)
        } content: {
            ItemIdentityView(
                title: record.name,
                detail: [record.kind.rawValue, record.isUninstall ? record.removalLabel : nil,
                         record.date.formatted(date: .omitted, time: .shortened)]
                    .compactMap { $0 }.joined(separator: " · ")
            )
        } accessories: {
            HistoryVersion(record: record)
            recoveryControl(for: record)
        }
        .help(record.recoveryNote ?? (record.isUninstall ? "Uninstalled with Upkeep" : "Updated with Upkeep"))
    }

    @ViewBuilder
    private func recoveryControl(for record: UpdateRecord) -> some View {
        if currentAvailability == nil, record.backupPath != nil || record.trashedItems != nil {
            Text("Checking…").font(.caption).foregroundStyle(.secondary)
        } else if record.isUninstall || record.isCleanup {
            uninstallControl(for: record)
        } else if currentAvailability?.actions[record.id] == .restore {
            Button { store.pendingRevert = record } label: {
                WorkingActionLabel(
                    isWorking: store.isWorking(.historyRestore(record.id)),
                    idleTitle: "Restore…",
                    workingTitle: "Restoring…"
                )
            }
            .listRowPrimaryAction()
            .disabled(store.isWorking(.historyRestore(record.id)))
        } else if record.backupPath != nil {
            ItemStatusView(title: "Backup expired", systemImage: "clock.badge.exclamationmark")
        } else if record.kind == .macOS {
            Button("Recovery Options") { store.openMacOSRecoveryHelp() }
                .listRowPrimaryAction()
        } else {
            ItemStatusView(title: "Manual", systemImage: "wrench.and.screwdriver")
        }
    }

    @ViewBuilder
    private func uninstallControl(for record: UpdateRecord) -> some View {
        if record.trashedItems != nil {
            let action = currentAvailability?.actions[record.id]
            Button(action == .putBack ? "Put Back…" : action == .backInPlace ? "Restored…" : "Details…") {
                reviewing = record
            }
            .listRowPrimaryAction()
            .disabled(store.isWorking(.historyRestore(record.id)))
            .help(record.isPermanent ? "See what Cleaner deleted" : "Check each item and choose what to put back from Trash")
        } else {
            ItemStatusView(title: "Uninstalled", systemImage: "trash")
        }
    }

    private func dayTitle(_ day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return "Today" }
        if calendar.isDateInYesterday(day) { return "Yesterday" }
        return day.formatted(date: .long, time: .omitted)
    }
}

struct HistoryVersion: View {
    let record: UpdateRecord

    var body: some View {
        if record.isCleanup {
            let count = record.trashedItems?.filter { [.moved, .finder, .deleted].contains($0.outcome) }.count ?? 0
            Text("\(count) \(record.isPermanent ? "deleted" : "moved")").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
        } else if record.isUninstall {
            Text(record.fromVersionLabel)
                .font(.callout.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(maxWidth: 240, alignment: .trailing)
                .help(record.fromVersionLabel)
        } else {
            VersionTransitionView(current: record.fromVersionLabel, latest: record.toVersionLabel)
        }
    }
}

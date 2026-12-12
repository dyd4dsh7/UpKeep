import SwiftUI

private struct HistoryDay: Identifiable {
    let day: Date
    let records: ArraySlice<UpdateRecord>

    var id: Date { day }
}

private enum HistoryFilter: Equatable {
    case all, recoverable, kind(UpdateRecordKind)

    var title: String {
        switch self {
        case .all: "All update types"
        case .recoverable: "Can restore"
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
            if record.isUninstall {
                if record.isBackInPlace {
                    actions[record.id] = .backInPlace
                } else if record.canPutBack {
                    actions[record.id] = .putBack
                    count += 1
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
    @UpkeepState private var filter = HistoryFilter.all
    @UpkeepState private var availability: HistoryAvailability?
    @UpkeepState private var refreshID: UInt64 = 0
    @UpkeepState private var availabilityRevision: UInt64 = 0
    @UpkeepState private var selectedRecordID: UUID?
    @UpkeepState private var showingStorage = false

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
                    .upkeepStateTransition()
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
        .onChange(of: revealedRecordID) { _, id in
            if let id, !snapshot.ids.contains(id) { filter = .all }
        }
        .upkeepAnimated(for: snapshot.ids)
        .safeAreaInset(edge: .top, spacing: 0) {
            WorkspaceSummary(title: "Update History",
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
        case .kind: "No matching history"
        }
    }

    private var emptyDescription: String {
        switch filter {
        case .all: "Updates and uninstalls made with Upkeep appear here, with a way to restore them where possible."
        case .recoverable: "No available app backups or items that can be put back from the Trash."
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
            List(selection: $selectedRecordID) {
                ForEach(snapshot.days) { group in
                    Section(dayTitle(group.day)) {
                        ForEach(group.records) { record in
                            historyRow(record)
                                .tag(record.id)
                                .id(record.id)
                        }
                    }
                }
            }
            .upkeepContentList()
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
                detail: [record.kind.rawValue, record.isUninstall ? "Uninstalled" : nil,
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
        } else if record.isUninstall {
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
        if currentAvailability?.actions[record.id] == .putBack {
            Button { Task { await store.putBack(record) } } label: {
                WorkingActionLabel(
                    isWorking: store.isWorking(.historyRestore(record.id)),
                    idleTitle: "Put Back",
                    workingTitle: "Putting Back…"
                )
            }
            .listRowPrimaryAction()
            .disabled(store.isWorking(.historyRestore(record.id)))
            .help("Move \(record.name) back from the Trash to where it was")
        } else if currentAvailability?.actions[record.id] == .backInPlace {
            ItemStatusView(title: "Back in place", systemImage: "checkmark.circle")
        } else if record.trashedItems != nil {
            ItemStatusView(title: "Not in Trash", systemImage: "trash.slash")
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
        if record.isUninstall {
            Text(record.fromVersionLabel)
                .font(.callout.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)
        } else {
            VersionTransitionView(current: record.fromVersionLabel, latest: record.toVersionLabel)
        }
    }
}

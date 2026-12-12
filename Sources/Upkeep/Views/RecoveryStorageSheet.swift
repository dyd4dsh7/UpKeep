import AppKit
import SwiftUI

struct RecoveryStorageSheet: View {
    @UpkeepStoreReference private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @UpkeepState private var storage: RecoveryStorage?
    @UpkeepState private var loading = true
    @UpkeepState private var refreshID = 0
    @UpkeepState private var filter: Filter = .all
    @UpkeepState private var search = ""
    @UpkeepState private var refreshFailed = false
    @UpkeepState private var historyByPath: [String: UpdateRecord] = [:]

    private enum Filter: String, CaseIterable {
        case all = "All"
        case protected = "Protected"
        case regular = "Regular"
    }

    private var subtitle: String {
        guard let storage, !storage.backups.isEmpty else { return "Local backups for restoring earlier app versions." }
        return "\(WorkspaceSummary.count(storage.backups.count, "backup", "backups")) · \(storage.protectedCount) protected from automatic cleanup"
    }

    var body: some View {
        let visible = visibleBackups
        VStack(spacing: 0) {
            WorkspaceSummary(title: "Recovery Storage", detail: subtitle, systemImage: "externaldrive") {
                Button {
                    refreshID += 1
                } label: {
                    if loading, storage != nil {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .disabled(loading)
                .accessibilityLabel("Refresh backup sizes")
                .help("Read backup sizes again without changing any files")
            }
            if let storage {
                storageContents(storage, backups: visible)
            } else if loading {
                ProgressView("Reading backup storage…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                WorkspaceEmptyState("Storage information unavailable", systemImage: "externaldrive.badge.exclamationmark",
                    description: Text("Upkeep couldn’t read the local backup inventory."))
            }

            WorkspaceDialogFooter {
                if let storage, !storage.backups.isEmpty {
                    Button("Show Backup Folder", systemImage: "folder") {
                        NSWorkspace.shared.open(storage.directory)
                    }
                    .help(storage.directory.path)
                }
                Spacer()
                if let storage, !storage.backups.isEmpty, filter != .all || !query.isEmpty {
                    Text(selectionSummary(visible))
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .frame(width: 576, height: 490)
        .upkeepWorkspaceAppearance()
        .task(id: refreshID) {
            loading = true
            let latest = await store.recoveryStorage()
            guard !Task.isCancelled else { return }
            loading = false
            refreshFailed = latest == nil
            guard let latest else { return }
            storage = latest
            if latest.protectedCount == 0 || latest.protectedCount == latest.backups.count { filter = .all }
            if latest.backups.isEmpty { search = "" }
            matchHistory(to: latest)
        }
        .onChange(of: store.library.historyGeneration) { _, _ in
            if let storage { matchHistory(to: storage) }
        }
    }

    // Link only to records currently displayed by History. It can finish
    // loading while this sheet is open, independently of size measurement.
    private func matchHistory(to storage: RecoveryStorage) {
        var paths = Set(storage.backups.map(\.path))
        var matches: [String: UpdateRecord] = [:]
        for record in store.updateHistory {
            if paths.isEmpty { break }
            if let path = record.backupPath, paths.remove(path) != nil { matches[path] = record }
        }
        historyByPath = matches
    }

    private var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var visibleBackups: [RecoveryStorage.Backup] {
        guard let storage else { return [] }
        let query = self.query
        if filter == .all && query.isEmpty { return storage.backups }
        return storage.backups.filter { backup in
            if filter == .protected && !backup.protected { return false }
            if filter == .regular && backup.protected { return false }
            guard !query.isEmpty else { return true }
            let record = backup.record ?? historyByPath[backup.path]
            return record?.name.localizedCaseInsensitiveContains(query) == true
                || record?.fromVersionLabel.localizedCaseInsensitiveContains(query) == true
                || URL(fileURLWithPath: backup.path).lastPathComponent.localizedCaseInsensitiveContains(query)
        }
    }

    private func selectionSummary(_ backups: [RecoveryStorage.Backup]) -> String {
        let count = WorkspaceSummary.count(backups.count, "match", "matches")
        guard !backups.isEmpty, backups.allSatisfy({ $0.bytes != nil }),
              let total = RecoveryStorage.exactSum(backups.compactMap(\.bytes)) else { return count }
        return "\(count) · \(size(total))"
    }

    private func storageContents(_ storage: RecoveryStorage, backups: [RecoveryStorage.Backup]) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if refreshFailed {
                    Label("Refresh failed. Showing the last known sizes.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(UpkeepColors.warning(in: scheme))
                        .font(.callout)
                }
                usage(storage)
                if storage.missingRecoveryCount > 0 {
                    let count = storage.missingRecoveryCount
                    Label(count == 1 ? "One recovery record points to a missing backup."
                          : "\(count) recovery records point to missing backups.",
                          systemImage: "externaldrive.badge.exclamationmark")
                        .foregroundStyle(UpkeepColors.warning(in: scheme))
                        .font(.callout)
                }
                if storage.backups.isEmpty {
                    WorkspaceEmptyState("No backups yet", systemImage: "externaldrive",
                        description: Text("Supported app updates create a backup here before installation."))
                } else {
                    HStack {
                        SettingsSearchField(prompt: "Search backups", text: $search,
                                            searchDescription: "Search backups by name or version")
                        if storage.protectedCount > 0, storage.protectedCount < storage.backups.count {
                            Picker("Filter backups", selection: $filter) {
                                ForEach(Filter.allCases, id: \.self) { item in
                                    Text(item.rawValue).tag(item)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                            .fixedSize()
                        }
                    }
                    if backups.isEmpty {
                        HStack {
                            Label("No matching backups", systemImage: "magnifyingglass")
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("Reset Filters") {
                                search = ""
                                filter = .all
                            }
                        }
                        .padding(14)
                        .upkeepSurface()
                    } else {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(backups) { backup in
                                if backup.id != backups.first?.id { Divider() }
                                backupRow(backup)
                            }
                        }
                        .padding(.horizontal, 14)
                        .upkeepSurface()
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(UpkeepLayout.pageInset)
        }
    }

    private var protectedColor: Color { scheme == .dark ? .mint : .teal }

    private func usage(_ storage: RecoveryStorage) -> some View {
        let used = storage.measuredBytes
        let limit = storage.byteLimit
        let locked = storage.protectedBytes
        return VStack(alignment: .leading, spacing: 10) {
            if storage.unknownSizes {
                Text("Storage limit of \(size(limit))").font(.headline)
                Label("Some sizes are unavailable. Upkeep keeps unmeasured backups.", systemImage: "info.circle")
                    .foregroundStyle(.secondary)
            } else {
                HStack(alignment: .firstTextBaseline) {
                    Text("\(size(used)) of \(size(limit))").font(.title3.weight(.semibold))
                    Spacer()
                    if used > limit {
                        Text("\(size(used - limit)) over limit").foregroundStyle(UpkeepColors.warning(in: scheme))
                    } else {
                        Text("\(size(limit - used)) remaining").foregroundStyle(.secondary)
                    }
                }
                .monospacedDigit()
                // Scale to the total when protected copies push usage over the limit.
                GeometryReader { geometry in
                    let scale = geometry.size.width / CGFloat(max(1, limit, used))
                    HStack(spacing: 0) {
                        protectedColor.frame(width: CGFloat(locked) * scale)
                        UpkeepPalette.accent(in: scheme).frame(width: CGFloat(used - locked) * scale)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.primary.opacity(0.08))
                    .clipShape(Capsule())
                }
                .frame(height: 9)
                .accessibilityHidden(true)
                HStack(spacing: 20) {
                    breakdown("Protected", bytes: locked, color: protectedColor)
                    breakdown("Regular", bytes: used - locked, color: UpkeepPalette.accent(in: scheme))
                }
            }
            if storage.metadataUnavailable {
                Label("Cleanup is paused until Upkeep can read the backup records.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(UpkeepColors.warning(in: scheme))
            } else if !storage.unknownSizes, used > limit, locked > 0 {
                Label("Automatic cleanup preserves protected backups and can keep the latest restore point above the limit.",
                      systemImage: "lock.shield")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Upkeep keeps up to 3 regular backups per app and 20 overall. Protected backups can exceed the limit.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.callout)
        .padding(14)
        .upkeepSurface()
    }

    private func breakdown(_ title: String, bytes: Int64, color: Color) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(title).foregroundStyle(.secondary)
            Text(size(bytes)).monospacedDigit().fontWeight(.medium)
        }
        .accessibilityElement(children: .combine)
    }

    private func protectionDetail(_ backup: RecoveryStorage.Backup) -> String {
        if backup.pending { return "Protected while updating" }
        if backup.isRecovery { return "Protected for recovery" }
        if backup.bytes == nil { return "Protected until size is known" }
        return "Protected from automatic cleanup"
    }

    private func backupRow(_ backup: RecoveryStorage.Backup) -> some View {
        let history = historyByPath[backup.path]
        let record = backup.record ?? history
        return HStack(spacing: 10) {
            WorkspaceGlyph(systemImage: backup.protected ? "lock.shield" : "externaldrive", size: 29)
            VStack(alignment: .leading, spacing: 3) {
                Text(record?.name ?? URL(fileURLWithPath: backup.path).lastPathComponent)
                    .font(.body.weight(.medium))
                if let record {
                    Text("Version \(record.fromVersionLabel) · \(record.date, format: .dateTime.day().month().year())")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if backup.protected {
                    Text(protectionDetail(backup))
                        .font(.caption.weight(.medium)).foregroundStyle(UpkeepPalette.accent(in: scheme))
                }
            }
            .lineLimit(2)
            .help(backup.path)
            Spacer(minLength: 8)
            if let history {
                Button("Show in History", systemImage: "clock.arrow.circlepath") {
                    store.revealInventoryResult(.history(history.id))
                    dismiss()
                }
                .buttonStyle(.borderless)
                .fixedSize()
                .accessibilityLabel("Show \(history.name) version \(history.fromVersionLabel) in History")
                .help("Show the matching update in History without restoring it")
            }
            Text(backup.bytes.map(size) ?? "Size unavailable")
                .font(.callout.monospacedDigit().weight(.medium))
                .fixedSize()
        }
        .padding(.vertical, 9)
    }

    private func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

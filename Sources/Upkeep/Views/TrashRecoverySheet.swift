import AppKit
import SwiftUI

struct TrashRecoverySheet: View {
    @UpkeepStoreReference private var store
    @Environment(\.dismiss) private var dismiss
    let record: UpdateRecord
    @UpkeepState private var entries: [TrashRecovery]?
    @UpkeepState private var selection = Set<String>()
    @UpkeepState private var working = false
    @UpkeepState private var failures: [String: String] = [:]
    @UpkeepState private var summary: String?
    @UpkeepState private var refresh = 0

    var body: some View {
        VStack(spacing: 0) {
            WorkspaceSummary(title: record.isPermanent ? "Cleanup Details" : "Trash Recovery",
                             detail: "\(record.name) · \(record.date.formatted())",
                             systemImage: record.isPermanent ? "sparkles" : "arrow.uturn.backward.circle") {
                Button("Refresh", systemImage: "arrow.clockwise") { refresh += 1 }
                    .disabled(working)
            }
            if let entries {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        Label(record.isPermanent ? "Cleaner deletes files permanently. They can’t be put back."
                              : "Choose what to put back. Upkeep won’t replace existing files or recreate missing folders.",
                              systemImage: record.isPermanent ? "info.circle" : "lock.shield").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        if let summary { Text(summary).font(.headline) }
                        if let error = failures[""] { Text(error).foregroundStyle(.orange) }
                        ForEach(entries) { entry in row(entry) }
                    }.padding(UpkeepLayout.pageInset)
                }
                .disabled(working)
            } else {
                WorkspaceScanningState(title: record.isPermanent ? "Checking items…" : "Checking Trash…",
                                       detail: "Verifying each item and its original location.")
            }
            WorkspaceDialogFooter {
                if !record.isPermanent {
                    Button("Open Trash", systemImage: "trash") { NSWorkspace.shared.open(TrashRecovery.trash) }
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                if !record.isPermanent {
                    Button(working ? "Putting Back…" : "Put Back (\(selection.count))") {
                        let chosen = entries?.filter { selection.contains($0.id) && $0.canRestore } ?? []
                        guard !working, !chosen.isEmpty else { return }
                        working = true
                        Task {
                            failures = await store.putBack(record, selected: chosen)
                            entries = await TrashRecovery.review(record)
                            let restored = failures[""] == nil ? chosen.count - failures.count : 0
                            summary = "\(restored) of \(chosen.count) put back"
                            selection = []
                            working = false
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(selection.isEmpty)
                }
            }
            .disabled(working)
        }
        .frame(width: 640, height: 500)
        .upkeepWorkspaceAppearance()
        .interactiveDismissDisabled(working)
        .task(id: refresh) {
            entries = nil
            selection = []
            failures = [:]
            summary = nil
            let latest = await TrashRecovery.review(record)
            if !Task.isCancelled { entries = latest }
        }
    }

    private func row(_ entry: TrashRecovery) -> some View {
        let original = URL(fileURLWithPath: entry.item.originalPath)
        return HStack(alignment: .top, spacing: 12) {
            if entry.canRestore {
                Toggle("Put back \(original.lastPathComponent)", isOn: Binding(
                    get: { selection.contains(entry.id) },
                    set: { if $0 { selection.insert(entry.id) } else { selection.remove(entry.id) } }
                )).toggleStyle(.checkbox).labelsHidden()
            } else {
                Image(systemName: entry.status == .restored || entry.status == .deleted ? "checkmark.circle" : "lock").foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(original.lastPathComponent).font(.headline)
                Text(entry.item.originalPath).font(.callout).textSelection(.enabled)
                if let url = entry.url { Text(url.path).font(.caption).textSelection(.enabled) }
                Text(entry.status.rawValue).foregroundStyle(.secondary)
                if let detail = failures[entry.id] ?? entry.item.note {
                    Text(detail).font(.callout).foregroundStyle(.secondary)
                }
            }.fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let source = entry.url {
                RevealFileButton(url: source)
            } else if entry.status == .restored || entry.status == .kept {
                RevealFileButton(url: original)
            }
        }.padding(13).upkeepSurface()
    }
}

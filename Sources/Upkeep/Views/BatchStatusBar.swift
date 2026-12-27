import SwiftUI

/// Lives above the destination so navigation and search never hide a running batch.
struct BatchStatusBar: View {
    @UpkeepStoreReference private var store
    @Environment(\.colorScheme) private var scheme
    @UpkeepState private var showingResults = false
    let execution: UpkeepUpdateExecutionState
    let showOperations: () -> Void

    var body: some View {
        if let progress = execution.batchUpdateProgress {
            bar {
                if let current = progress.current {
                    BatchItemIcon(item: current)
                } else {
                    WorkspaceGlyph(systemImage: "arrow.triangle.2.circlepath", size: 34)
                }
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        Text(status(progress))
                            .font(.headline)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(status(progress))
                        Spacer(minLength: 0)
                        ViewThatFits(in: .horizontal) {
                            Text("\(progress.completed) of \(progress.total) finished")
                            Text("\(progress.completed)/\(progress.total)")
                        }
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                    }
                    ProgressView(value: Double(progress.completed), total: Double(progress.total))
                        .accessibilityLabel("Batch update progress")
                }
                Button("Details", action: showOperations).fixedSize()
                if progress.canStop {
                    Button(progress.current == nil ? "Stop" : "Stop After Current") { store.requestBatchStop() }
                        .fixedSize()
                        .disabled(execution.isBatchStopRequested)
                        .help("Finish the current update and skip the rest.")
                }
            }
        } else if let summary = execution.lastBatchSummary {
            bar {
                WorkspaceGlyph(systemImage: summary.failedCount > 0 ? "exclamationmark.triangle" : "checklist",
                               size: 32, color: summary.failedCount > 0 ? UpkeepColors.warning(in: scheme) : nil)
                Text(summary.detail)
                    .font(.callout.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button("View Results") { showingResults = true }
                Button("Dismiss", systemImage: "xmark.circle.fill") { execution.lastBatchSummary = nil }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Dismiss update results")
            }
            .sheet(isPresented: $showingResults) {
                BatchResultsSheet(summary: summary)
            }
        }
    }

    private func status(_ progress: BatchUpdateProgress) -> String {
        if progress.isFinishing { return "Finishing updates…" }
        if execution.isBatchStopRequested {
            return progress.current.map { "Stopping after \($0.name)" } ?? "Stopping updates…"
        }
        guard let item = progress.current else { return "Preparing updates…" }
        let phase = execution.activities[item.updateOperationID]?.phase ?? .updating
        return "\(item.name) · \(phase.title)"
    }

    private func bar<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 12, content: content)
            .padding(.horizontal, UpkeepLayout.pageInset)
            .padding(.vertical, 12)
            .background(Color.accentColor.opacity(0.07))
            .overlay(alignment: .bottom) { Divider() }
    }
}

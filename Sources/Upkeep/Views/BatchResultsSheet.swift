import SwiftUI

extension BatchUpdateSummary {
    var detail: String {
        guard !results.isEmpty else { return "No updates ran." }
        return [(updatedCount, "updated"), (failedCount, "failed"),
                (openedCount, "opened externally"), (notStartedCount, "not started")]
            .compactMap { count, label in count > 0 ? "\(count) \(label)" : nil }
            .joined(separator: " · ")
    }
}

struct BatchResultsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    let summary: BatchUpdateSummary

    var body: some View {
        VStack(spacing: 0) {
            WorkspaceSummary(title: "Update Results", detail: summary.detail, systemImage: "checklist")
            resultsView(summary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            WorkspaceDialogFooter {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .frame(minWidth: 600, idealWidth: 680, minHeight: 380, idealHeight: 500)
        .upkeepWorkspaceAppearance()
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

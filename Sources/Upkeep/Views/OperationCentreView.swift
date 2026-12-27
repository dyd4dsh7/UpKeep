import AppKit
import SwiftUI

struct OperationCentreView: View {
    let execution: UpkeepUpdateExecutionState
    @Environment(\.dismiss) private var dismiss
    @UpkeepState private var checking = Set<OperationID>()
    @UpkeepState private var selectedLog: CompletedOperation?
    @UpkeepState private var returnTo: UUID?

    var body: some View {
        VStack(spacing: 0) {
            if let selectedLog {
                CommandLogDetail(operation: selectedLog)
            } else {
                operations
            }
            WorkspaceDialogFooter {
                if selectedLog != nil {
                    Button("Operations", systemImage: "chevron.left") { selectedLog = nil }
                        .keyboardShortcut("[", modifiers: .command)
                }
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .frame(minWidth: 460, idealWidth: 580, minHeight: 340, idealHeight: 480)
        .upkeepWorkspaceAppearance()
    }

    private var operations: some View {
        let active = execution.activities.sorted {
            if ($0.value.phase == .queued) != ($1.value.phase == .queued) { return $1.value.phase == .queued }
            return $0.value.startedAt < $1.value.startedAt
        }
        let recent = execution.completedOperations
        return VStack(spacing: 0) {
            WorkspaceSummary(title: "Operations", detail: summary(recent: recent.count),
                             systemImage: "list.bullet.rectangle")
            if active.isEmpty && recent.isEmpty {
                WorkspaceEmptyState("No update activity", systemImage: "checkmark.circle",
                    description: Text("Active and recent operations appear here."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            ForEach(active, id: \.key) { _, activity in
                                activeOperation(activity)
                            }
                            if !recent.isEmpty {
                                WorkspaceSectionLabel(title: "Recent operations", count: recent.count)
                            }
                            ForEach(recent) { completed in
                                CompletedOperationCard(completed: completed, checking: $checking) {
                                    returnTo = completed.id
                                    selectedLog = completed
                                }
                            }
                        }
                        .padding(UpkeepLayout.pageInset)
                    }
                    .onAppear {
                        if let returnTo { proxy.scrollTo(returnTo) }
                    }
                }
            }
        }
    }

    private func summary(recent: Int) -> String {
        let active = execution.activitySummary
        if recent == 0 { return active }
        if recent >= UpkeepUpdateExecutionState.recentLimit {
            return active.isEmpty ? "Showing the latest \(recent.formatted())" : active
        }
        if active.isEmpty { return "\(WorkspaceSummary.count(recent, "operation", "operations")) this session" }
        return "\(active) · \(recent.formatted()) finished"
    }

    private func activeOperation(_ activity: UpdateActivity) -> some View {
        HStack(spacing: 12) {
            WorkspaceGlyph(systemImage: activity.phase == .queued ? "clock" : "arrow.clockwise", size: 32)
            VStack(alignment: .leading, spacing: 4) {
                Text(activity.label).font(.headline)
                Text(activity.phase.title).foregroundStyle(.secondary)
            }
            Spacer()
            TimelineView(.periodic(from: activity.startedAt, by: 1)) { timeline in
                elapsedTime(from: activity.startedAt, to: timeline.date)
            }
        }
        .upkeepOutlinedInspectorCard()
        .accessibilityElement(children: .combine)
    }
}

private struct CompletedOperationCard: View {
    @UpkeepStoreReference private var store
    let completed: CompletedOperation
    @Binding var checking: Set<OperationID>
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    let showLog: () -> Void

    private var outcome: (title: String, icon: String, color: Color) {
        if let verification = completed.verification {
            return verification.targetReached
                ? ("Requested version installed", "checkmark.circle.fill", .green)
                : ("Requested version not reached", "exclamationmark.triangle.fill", UpkeepColors.warning(in: scheme))
        }
        switch completed.result {
        case .verified, .registered:
            return (completed.result.rawValue, "checkmark.circle.fill", .green)
        case .unverified, .unchanged:
            return (completed.result.rawValue, "info.circle.fill", .secondary)
        }
    }

    var body: some View {
        let status = outcome
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(completed.label).font(.headline)
                Spacer(minLength: 4)
                Text(completed.finishedAt, style: .time)
                    .foregroundStyle(.secondary)
                    .help(completed.finishedAt.formatted(date: .abbreviated, time: .shortened))
                Text("·").foregroundStyle(.tertiary)
                elapsedTime(from: completed.startedAt, to: completed.finishedAt)
            }
            Label {
                Text(status.title).fontWeight(.medium)
            } icon: {
                Image(systemName: status.icon).foregroundStyle(status.color)
            }
            if let verification = completed.verification {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 18) { versions(verification) }
                    VStack(alignment: .leading, spacing: 6) { versions(verification) }
                }
                .textSelection(.enabled)
            }
            if let error = completed.commandError, !error.isEmpty {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(UpkeepColors.warning(in: scheme))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            ViewThatFits(in: .horizontal) {
                HStack {
                    logButton
                    Spacer()
                    actions
                }
                VStack(alignment: .leading, spacing: 10) {
                    logButton
                    actions
                }
            }
        }
        .upkeepOutlinedInspectorCard()
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private func versions(_ verification: OperationVerificationDetail) -> some View {
        version("Installed", verification.observed)
        version("Requested", verification.requested)
    }

    private func version(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(label).foregroundStyle(.secondary)
            Text(value).monospacedDigit().fontWeight(.medium)
        }
        .font(.callout)
    }

    @ViewBuilder
    private var logButton: some View {
        if !completed.commandLog.isEmpty {
            Button("Command log", systemImage: "terminal", action: showLog)
                .buttonStyle(.borderless)
                .help("Read and search this operation’s command output")
        }
    }

    private var actions: some View {
        let operation = completed.operation
        let isChecking = checking.contains(operation)
        return HStack {
            if store.canCheckOperation(operation) {
                Button(isChecking ? "Checking…" : "Check Again") {
                    checking.insert(operation)
                    Task {
                        defer { checking.remove(operation) }
                        await store.checkCompletedOperation(operation)
                    }
                }
                .disabled(isChecking || store.isWorking(operation))
            }
            if store.canRetryOperation(operation) {
                Button("Retry Current Update") {
                    dismiss()
                    Task { await store.retryCompletedOperation(operation) }
                }
                .disabled(isChecking)
            }
        }
    }
}

private struct CommandLogDetail: View {
    let operation: CompletedOperation
    @UpkeepState private var query = ""
    @UpkeepState private var matches: [NSRange] = []
    @UpkeepState private var position = 0
    @FocusState private var searching: Bool

    var body: some View {
        VStack(spacing: 0) {
            WorkspaceSummary(title: "Command Log", detail: operation.label, systemImage: "terminal") {
                Text(operation.commandLog.utf8.count.formatted(.byteCount(style: .file)))
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            searchBar
            Divider()
            CommandLogText(text: operation.commandLog, match: matches.indices.contains(position) ? matches[position] : nil)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.quaternary.opacity(0.35))
            HStack(spacing: 8) {
                if operation.commandLog.hasSuffix(OperationCommandLog.truncationMarker) {
                    Label("Output truncated", systemImage: "exclamationmark.triangle")
                } else {
                    elapsedTime(from: operation.startedAt, to: operation.finishedAt)
                }
                Spacer()
                Text(operation.finishedAt, format: .dateTime.day().month().hour().minute())
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, UpkeepLayout.pageInset)
            .padding(.vertical, 9)
        }
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Button { searching = true } label: { Image(systemName: "magnifyingglass") }
                .keyboardShortcut("f", modifiers: .command)
                .accessibilityLabel("Find in command log")
            TextField("Find in log", text: $query)
                .textFieldStyle(.plain)
                .focused($searching)
                .onSubmit { move(1) }
                .onChange(of: query) { _, value in find(value) }
            if !query.isEmpty {
                Text(matches.isEmpty ? "No matches" : "\(position + 1) of \(matches.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Button { query = ""; searching = true } label: { Image(systemName: "xmark.circle.fill") }
                    .accessibilityLabel("Clear search")
            }
            Divider().frame(height: 16)
            Group {
                Button { move(-1) } label: { Image(systemName: "chevron.up") }
                    .keyboardShortcut("g", modifiers: [.command, .shift])
                    .accessibilityLabel("Previous match")
                Button { move(1) } label: { Image(systemName: "chevron.down") }
                    .keyboardShortcut("g", modifiers: .command)
                    .accessibilityLabel("Next match")
            }
            .disabled(matches.count < 2)
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, UpkeepLayout.pageInset)
        .padding(.vertical, 10)
    }

    // Use the same UTF-16 offsets as NSTextView without reading or writing the
    // system Find pasteboard. Only the open, size-limited log is searched.
    private func find(_ value: String) {
        position = 0
        guard !value.isEmpty else { matches = []; return }
        let text = operation.commandLog as NSString
        var found: [NSRange] = []
        var start = 0
        while start < text.length {
            let match = text.range(of: value, options: .caseInsensitive,
                                   range: NSRange(location: start, length: text.length - start))
            guard match.location != NSNotFound, match.length > 0 else { break }
            found.append(match)
            start = NSMaxRange(match)
        }
        matches = found
    }

    private func move(_ step: Int) {
        guard !matches.isEmpty else { return }
        position = (position + step + matches.count) % matches.count
    }
}

/// Keep long lines out of SwiftUI's ideal-size calculation. AppKit wraps the
/// immutable log to the viewport and preserves selection across view updates.
private struct CommandLogText: NSViewRepresentable {
    let text: String
    let match: NSRange?

    final class Coordinator {
        var highlight: NSRange?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = false
        scroll.hasVerticalScroller = true
        guard let view = scroll.documentView as? NSTextView else { return scroll }
        view.isEditable = false
        view.isSelectable = true
        view.isRichText = false
        view.drawsBackground = false
        view.isHorizontallyResizable = false
        view.textContainer?.widthTracksTextView = true
        view.textContainerInset = NSSize(width: 18, height: 14)
        view.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        view.textColor = .labelColor
        view.setAccessibilityLabel("Command output")
        view.string = text
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard context.coordinator.highlight != match,
              let view = scroll.documentView as? NSTextView else { return }
        if let old = context.coordinator.highlight {
            view.layoutManager?.removeTemporaryAttribute(.backgroundColor, forCharacterRange: old)
            view.layoutManager?.removeTemporaryAttribute(.foregroundColor, forCharacterRange: old)
        }
        context.coordinator.highlight = match
        if let match {
            view.layoutManager?.addTemporaryAttributes([.backgroundColor: NSColor.findHighlightColor,
                                                         .foregroundColor: NSColor.black], forCharacterRange: match)
            view.scrollRangeToVisible(match)
        }
    }
}

private func elapsedTime(from start: Date, to end: Date) -> some View {
    Text(Duration.seconds(max(0, end.timeIntervalSince(start))).formatted(.time(pattern: .minuteSecond)))
        .monospacedDigit()
        .foregroundStyle(.secondary)
        .fixedSize()
        .help("Elapsed time")
}

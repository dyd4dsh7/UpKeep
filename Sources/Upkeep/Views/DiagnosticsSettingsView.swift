import SwiftUI

struct DiagnosticsSettingsView: View {
    @UpkeepStoreReference private var store
    @UpkeepState private var confirmingClear = false

    var body: some View {
        let entries = store.diagnosticEntries
        let range = store.diagnostics.lastScanOnly ? store.diagnostics.lastScan?.range : nil
        let snapshot = DiagnosticSnapshot(
            entries: range.map { entries[$0] } ?? entries[...],
            searchText: store.diagnosticsSearchText,
            levelFilter: store.diagnosticsLevelFilter,
            categoryFilter: store.diagnosticsCategoryFilter
        )
        VStack(spacing: 0) {
            summary
            filters(snapshot)
            Divider()
            if snapshot.entries.isEmpty {
                emptyState
            } else {
                List {
                    ForEach(snapshot.days, id: \.day) { group in
                        Section {
                            ForEach(group.entries) { entry in
                                DiagnosticRow(entry: entry)
                                    .listRowSeparator(.hidden)
                            }
                        } header: {
                            WorkspaceSectionLabel(title: group.title, count: group.entries.count)
                        }
                    }
                }
                .upkeepContentList()
            }

            WorkspaceDialogFooter {
                Label("Private paths and secrets are redacted", systemImage: "hand.raised")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Reload", systemImage: "arrow.clockwise") { store.refreshDiagnostics() }
                Button(hasFilters ? "Export All…" : "Export…", systemImage: "square.and.arrow.up") { store.exportDiagnostics() }
                    .disabled(store.diagnosticEntries.isEmpty)
                Button(hasFilters ? "Clear All…" : "Clear…", role: .destructive) { confirmingClear = true }
                    .disabled(store.diagnosticEntries.isEmpty)
            }
        }
        .onAppear {
            store.diagnostics.isVisible = true
            store.refreshDiagnostics()
        }
        .onDisappear {
            store.diagnostics.isVisible = false
            store.diagnostics.displayedRevision = nil
            store.diagnosticEntries = []
        }
        .confirmationDialog("Clear the diagnostics log?", isPresented: $confirmingClear, titleVisibility: .visible) {
            Button("Clear Log", role: .destructive) { store.clearDiagnostics() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes all recorded diagnostic entries from this Mac.")
        }
    }

    @ViewBuilder private var emptyState: some View {
        if store.diagnosticEntries.isEmpty {
            WorkspaceEmptyState("No diagnostics yet", systemImage: "stethoscope",
                                description: Text("Run an update check to record activity here."))
        } else if store.diagnostics.lastScanOnly, let scan = store.diagnostics.lastScan,
                  (store.diagnosticsLevelFilter == .error && scan.errors == 0)
                    || (store.diagnosticsLevelFilter == .warning && scan.warnings == 0) {
            WorkspaceEmptyState(title: store.diagnosticsLevelFilter == .error
                                ? "No errors in the last scan" : "No warnings in the last scan",
                                systemImage: "checkmark.circle", description: nil) {
                Button("Show Last Scan") { showScan(.all) }
            }
        } else {
            WorkspaceEmptyState("No matching entries", systemImage: "magnifyingglass",
                                description: Text("Change your search or filters to see more entries."))
        }
    }

    private var summary: some View {
        let scan = store.diagnostics.lastScan
        let scoped = store.diagnostics.lastScanOnly
        let level = store.diagnosticsLevelFilter
        return HStack(spacing: 10) {
            metric("All entries", store.diagnosticEntries.count.formatted(), systemImage: "list.bullet.rectangle",
                   selected: !hasFilters, help: "Show the entire log", action: resetFilters)
            metric("Last scan", diagnosticDisplayValue(scan?.duration ?? "—", key: "Duration"),
                   systemImage: "stopwatch", selected: scoped && (level == .all || level == .info),
                   help: "Show entries from the last completed scan") { showScan(.all) }
                .disabled(scan == nil)
            metric("Scan warnings", scan?.warnings.formatted() ?? "—", systemImage: "exclamationmark.triangle.fill",
                   tint: (scan?.warnings ?? 0) > 0 ? .orange : .secondary, selected: scoped && level == .warning,
                   help: "Show warnings from the last completed scan") { showScan(.warning) }
                .disabled(scan == nil)
            metric("Scan errors", scan?.errors.formatted() ?? "—", systemImage: "xmark.octagon.fill",
                   tint: (scan?.errors ?? 0) > 0 ? .red : .secondary, selected: scoped && level == .error,
                   help: "Show errors from the last completed scan") { showScan(.error) }
                .disabled(scan == nil)
        }
        .padding(.horizontal, UpkeepLayout.pageInset)
        .padding(.top, 16)
    }

    private func metric(_ title: String, _ value: String, systemImage: String, tint: Color = .secondary,
                        selected: Bool, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                Label {
                    Text(title)
                } icon: {
                    Image(systemName: systemImage).foregroundStyle(tint)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                HStack {
                    Text(value)
                        .font(.title3.weight(.semibold).monospacedDigit())
                        .foregroundStyle(tint == .secondary ? Color.primary : tint)
                    Spacer(minLength: 2)
                    Image(systemName: selected ? "checkmark.circle.fill" : "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(selected ? Color.accentColor : .secondary.opacity(0.6))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Color.accentColor.opacity(selected ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 10))
            .upkeepSurface(radius: 10)
            .overlay {
                if selected { RoundedRectangle(cornerRadius: 10).strokeBorder(Color.accentColor.opacity(0.6)) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(title)
        .accessibilityValue(value)
        .accessibilityHint(help)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func filters(_ snapshot: DiagnosticSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                SettingsSearchField(prompt: "Search log", text: $store.diagnostics.diagnosticsSearchText,
                                    searchDescription: "Search messages, categories and details")
                Picker("Level", selection: $store.diagnostics.diagnosticsLevelFilter) {
                    ForEach(DiagnosticLevelFilter.allCases) {
                        Text($0 == .all ? "All" : $0.title).tag($0)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
                Picker("Category", selection: $store.diagnostics.diagnosticsCategoryFilter) {
                    Text("All Categories").tag(nil as DiagnosticCategory?)
                    Divider()
                    ForEach(DiagnosticCategory.allCases) {
                        Label($0.shortTitle, systemImage: $0.systemImage).tag(Optional($0))
                    }
                }
                .labelsHidden()
                .fixedSize()
            }
            if hasFilters {
                HStack {
                    if store.diagnostics.lastScanOnly {
                        Button {
                            store.diagnostics.lastScanOnly = false
                        } label: {
                            HStack(spacing: 5) {
                                Text("Last scan only")
                                Image(systemName: "xmark.circle.fill")
                            }
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .foregroundStyle(Color.accentColor)
                            .background(Color.accentColor.opacity(0.1), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .help("Include entries outside the last scan")
                        .accessibilityLabel("Remove last scan filter")
                    }
                    Text(WorkspaceSummary.count(snapshot.entries.count, "match", "matches"))
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Reset Filters", action: resetFilters).buttonStyle(.link).font(.caption)
                }
            }
        }
        .padding(.horizontal, UpkeepLayout.pageInset)
        .padding(.vertical, 12)
    }

    private var hasFilters: Bool {
        store.diagnostics.lastScanOnly || !store.diagnosticsSearchText.isEmpty
            || store.diagnosticsLevelFilter != .all || store.diagnosticsCategoryFilter != nil
    }

    private func resetFilters() {
        setFilters(lastScanOnly: false, level: .all)
    }

    private func showScan(_ level: DiagnosticLevelFilter) {
        setFilters(lastScanOnly: true, level: level)
    }

    private func setFilters(lastScanOnly: Bool, level: DiagnosticLevelFilter) {
        store.diagnostics.lastScanOnly = lastScanOnly
        store.diagnosticsSearchText = ""
        store.diagnosticsLevelFilter = level
        store.diagnosticsCategoryFilter = nil
    }
}

private struct DiagnosticSnapshot {
    struct Day {
        let day: Date
        let title: String
        let entries: ArraySlice<DiagnosticEntry>
    }

    let entries: ArraySlice<DiagnosticEntry>
    /// Filtering preserves the newest-first order. Share contiguous ranges
    /// instead of copying the growing list for every entry on a busy day.
    var days: [Day] {
        let calendar = Calendar.current
        var result: [Day] = []
        var start = entries.startIndex
        while start < entries.endIndex {
            let day = calendar.startOfDay(for: entries[start].date)
            var end = start + 1
            while end < entries.endIndex && entries[end].date >= day { end += 1 }
            let title = calendar.isDateInToday(day) ? "Today"
                : calendar.isDateInYesterday(day) ? "Yesterday"
                : day.formatted(.dateTime.weekday(.wide).day().month(.wide))
            result.append(Day(day: day, title: title, entries: entries[start..<end]))
            start = end
        }
        return result
    }

    init(
        entries: ArraySlice<DiagnosticEntry>,
        searchText: String,
        levelFilter: DiagnosticLevelFilter,
        categoryFilter: DiagnosticCategory?
    ) {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let phrase = query.contains(" ")
        let level = levelFilter.level
        let unfiltered = query.isEmpty && level == nil && categoryFilter == nil
        self.entries = unfiltered ? entries : entries.filter { entry in
            let matchesLevel = level.map { entry.level == $0 } ?? true
            let matchesCategory = categoryFilter.map { entry.category == $0 } ?? true
            guard matchesLevel && matchesCategory else { return false }
            guard !query.isEmpty else { return true }
            // Avoid assembling a temporary string per row for a single search term.
            // Phrases can span fields, so retain the original joined search for them.
            if !phrase {
                return entry.message.localizedCaseInsensitiveContains(query)
                    || entry.category.rawValue.localizedCaseInsensitiveContains(query)
                    || entry.metadata.contains { key, value in
                        key.localizedCaseInsensitiveContains(query) || value.localizedCaseInsensitiveContains(query)
                    }
            }
            let searchable = ([entry.message, entry.category.rawValue]
                + entry.metadata.flatMap { [$0.key, $0.value] })
                .joined(separator: " ")
            return searchable.localizedCaseInsensitiveContains(query)
        }[...]
    }
}

private struct DiagnosticRow: View {
    let entry: DiagnosticEntry
    @UpkeepState private var expanded: Bool?

    /// Warnings and errors open with their details; routine entries show a
    /// one-line summary until opened.
    private var isExpanded: Bool { expanded ?? (entry.level != .info) }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            levelMarker
                .frame(width: 18, height: 18)
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(entry.message)
                        .fontWeight(entry.level == .info ? .medium : .semibold)
                        .foregroundStyle(entry.level == .error ? Color.red : Color.primary)
                    categoryChip
                    Spacer(minLength: 8)
                    Text(entry.date, format: .dateTime.hour().minute().second())
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.tertiary)
                    // Every row keeps the chevron's space so times line up.
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .opacity(entry.metadata.isEmpty ? 0 : 1)
                        .accessibilityHidden(true)
                }
                if !entry.metadata.isEmpty {
                    if isExpanded { details } else { summaryLine }
                }
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 10)
        .background(rowBackground, in: RoundedRectangle(cornerRadius: 10))
        .contentShape(Rectangle())
        .onTapGesture {
            guard !entry.metadata.isEmpty else { return }
            withAnimation(.snappy(duration: 0.2)) { expanded = !isExpanded }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(entry.metadata.isEmpty ? [] : .isButton)
        .accessibilityHint(entry.metadata.isEmpty ? "" : (isExpanded ? "Hides details" : "Shows details"))
    }

    @ViewBuilder private var levelMarker: some View {
        switch entry.level {
        case .info:
            Circle().fill(Color.secondary.opacity(0.45)).frame(width: 7, height: 7)
        case .warning:
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        case .error:
            Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
        }
    }

    private var categoryChip: some View {
        Label(entry.category.shortTitle, systemImage: entry.category.systemImage)
            .labelStyle(.titleAndIcon)
            .font(.caption2.weight(.medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(.quaternary.opacity(0.7), in: Capsule())
            .fixedSize()
    }

    private var rowBackground: Color {
        switch entry.level {
        case .info: .clear
        case .warning: .orange.opacity(0.08)
        case .error: .red.opacity(0.08)
        }
    }

    private var summaryLine: some View {
        Text(orderedMetadata.prefix(4)
            .map { "\($0.key) \(diagnosticDisplayValue($0.value, key: $0.key))" }
            .joined(separator: "  ·  "))
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.tail)
    }

    private var details: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 5) {
            ForEach(orderedMetadata, id: \.key) { pair in
                GridRow {
                    Text(pair.key)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .gridColumnAlignment(.leading)
                        .frame(minWidth: 96, alignment: .leading)
                    Text(diagnosticDisplayValue(pair.value, key: pair.key))
                        .font(Self.monospacedKeys.contains(pair.key) ? .caption.monospaced() : .caption)
                        .foregroundStyle(pair.key == "Error" ? Color.red : Color.primary)
                        .lineLimit(pair.key == "Output" ? 8 : nil)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
            }
        }
        .padding(10)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
    }

    private static let monospacedKeys: Set<String> = ["Command", "Output", "Path", "Executable", "URL", "Error"]

    private var orderedMetadata: [(key: String, value: String)] {
        let priority = [
            "Item", "Source", "Result", "Installed", "Available", "From", "To",
            "Duration", "Warnings", "Error", "Command", "Output"
        ]
        return entry.metadata.sorted { left, right in
            let leftIndex = priority.firstIndex(of: left.key) ?? priority.count
            let rightIndex = priority.firstIndex(of: right.key) ?? priority.count
            if leftIndex != rightIndex { return leftIndex < rightIndex }
            return left.key.localizedStandardCompare(right.key) == .orderedAscending
        }
    }
}

private func diagnosticDisplayValue(_ value: String, key: String) -> String {
    if key == "Duration",
       value.hasSuffix(" ms"),
       let milliseconds = Double(value.dropLast(3)),
       milliseconds >= 1_000 {
        return String(format: "%.1f s", milliseconds / 1_000)
    }
    if value == "true" { return "Enabled" }
    if value == "false" { return "Disabled" }
    if value == "completed" { return "Completed" }
    if value == "disabled" { return "Disabled" }
    if value == "failed" { return "Failed" }
    return value
}

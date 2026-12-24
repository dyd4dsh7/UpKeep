import SwiftUI

struct CleanerAppCoverageView: View {
    let scan: CleanupScan
    let show: (CleanerAppCoverage, CleanupScope) -> Void
    @Environment(\.dismiss) private var dismiss
    @UpkeepState private var search = ""
    @UpkeepState private var filter = Filter.all

    private enum Filter: String, CaseIterable {
        case all = "All apps"
        case matches = "Matches"
        case empty = "No matches"
        case skipped = "Skipped"
    }

    var body: some View {
        let results = Dictionary(grouping: scan.items.filter { $0.owner.appPath != nil }, by: \.owner.appPath)
        let visible = scan.appCoverage.filter { app in
            let status: Filter = app.skipped != nil ? .skipped : results[app.id] != nil ? .matches : .empty
            return (filter == .all || status == filter)
                && (search.isEmpty || app.name.localizedCaseInsensitiveContains(search)
                    || app.identifier?.localizedCaseInsensitiveContains(search) == true
                    || app.id.localizedCaseInsensitiveContains(search))
        }
        return VStack(spacing: 0) {
            WorkspaceSummary(title: "App Coverage",
                             detail: "Results for the selected caches and logs. Private app containers and shared data stay protected.",
                             systemImage: "square.grid.2x2")
            HStack(spacing: 14) {
                SettingsSearchField(prompt: "App name or bundle ID", text: $search)
                Picker("Show", selection: $filter) {
                    ForEach(Filter.allCases, id: \.self) { option in
                        Text(option.rawValue).tag(option)
                    }
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
            }
            .padding(.horizontal, UpkeepLayout.pageInset).padding(.vertical, 12)
            Divider()
            if visible.isEmpty {
                WorkspaceEmptyState(title: "No apps match", systemImage: "magnifyingglass",
                                    description: Text("Try another name or show all apps.")) {
                    Button("Reset Filters") { filter = .all; search = "" }
                }
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(visible) { app in
                            row(app, matches: results[app.id] ?? [])
                            Divider()
                        }
                    }.padding(.horizontal, UpkeepLayout.pageInset)
                }.id(filter.rawValue + search)
            }
            WorkspaceDialogFooter {
                Text(WorkspaceSummary.count(visible.count, "app", "apps")).foregroundStyle(.secondary)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .frame(width: 680, height: 510)
        .upkeepWorkspaceAppearance()
    }

    private func row(_ app: CleanerAppCoverage, matches: [AppDataLocator.Item]) -> some View {
        HStack(spacing: 10) {
            if app.identifier == nil {
                WorkspaceGlyph(systemImage: "macwindow", size: 34)
            } else {
                AppIcon(url: URL(fileURLWithPath: app.id, isDirectory: true), size: 34)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(app.name).font(.body.weight(.medium)).lineLimit(1)
                Text(app.identifier ?? (app.id as NSString).abbreviatingWithTildeInPath).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }.help(app.id)
            Spacer(minLength: 6)
            if let reason = app.skipped {
                Label(reason, systemImage: "lock").font(.callout).foregroundStyle(.secondary)
            } else if matches.isEmpty {
                Text("No matches in this scan").font(.callout).foregroundStyle(.secondary)
            } else {
                ForEach([CleanupScope.suggested, .individual, .protected], id: \.self) { tab in
                    let count = matches.count { $0.cleanupScope == tab }
                    if count > 0 {
                        Button("\(tab.rawValue) · \(count)") { show(app, tab) }
                            .controlSize(.small).fixedSize()
                            .accessibilityLabel("\(tab.rawValue) for \(app.name), \(count)")
                            .help("Show \(tab.rawValue) for \(app.name)")
                    }
                }
            }
        }
        .padding(.vertical, 9)
        .accessibilityElement(children: .contain)
    }
}

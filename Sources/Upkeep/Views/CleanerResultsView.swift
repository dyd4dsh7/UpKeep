import SwiftUI

enum CleanupScope: String, CaseIterable {
    case suggested = "Suggested"
    case individual = "Review"
    case protected = "Protected"
    case selected = "Selected"

    var symbol: String {
        switch self {
        case .suggested: "checkmark.circle"
        case .individual: "eye"
        case .protected: "lock"
        case .selected: "checklist"
        }
    }
}

extension AppDataLocator.Item {
    var cleanupScope: CleanupScope { !selectable ? .protected : bulkEligible ? .suggested : .individual }
}

extension CleanupScan {
    var firstScope: CleanupScope {
        if items.contains(where: \.bulkEligible) { return .suggested }
        if items.contains(where: \.selectable) || !comparisons.isEmpty { return .individual }
        if !items.isEmpty { return .protected }
        return fileSummary == nil ? .suggested : .individual
    }
}

private enum CleanerOrder: String, CaseIterable {
    case largest = "Largest first"
    case oldest = "Oldest first"
    case name = "Name"
}

private enum CleanerMinimum: Int64, CaseIterable {
    case all = 0, one = 1_000_000, ten = 10_000_000, hundred = 100_000_000
    case fiveHundred = 500_000_000, gigabyte = 1_000_000_000

    var label: String { self == .all ? "All sizes" : CleanupScan.size(rawValue) + "+" }
}

struct CleanerResultsView: View {
    typealias Item = AppDataLocator.Item

    let scan: CleanupScan
    let compact: Bool
    @Binding var selection: Set<String>
    @Binding var scope: CleanupScope
    let resolve: (Item) -> Void
    let configure: () -> Void
    let configureProjects: (URL) -> Void
    let keepCopy: (Item) -> Void
    let compare: (DuplicateComparison) -> Void
    let exclude: (CleanerExclusions.Rule) -> Void
    let manageExclusions: () -> Void
    let backupBytes: Int64
    let reviewBackups: () -> Void
    let largeItems: [LargeItem]
    let reviewLargeItems: () -> Void
    let review: ([Item]) -> Void
    @UpkeepState private var category: CleanupGroup?
    @UpkeepState private var search = ""
    @UpkeepState private var order = CleanerOrder.largest
    @UpkeepState private var minimum = CleanerMinimum.all
    @UpkeepState private var age: CleanupAge?
    @UpkeepState private var lock: CleanupLock?
    @UpkeepState private var showingCoverage = false
    @UpkeepState private var appFilter: CleanerAppCoverage?
    @Environment(\.colorScheme) private var scheme

    private var filtering: Bool {
        appFilter != nil || category != nil || minimum != .all || age != nil || lock != nil || !search.isEmpty
    }

    /// Count every tab in a single pass. Keep full items only for the tab
    /// being displayed and the exact selection passed on to review.
    private struct Results {
        var totals = [CleanupScope: CleanupScan.Totals]()
        var categories = [CleanupGroup: CleanupScan.Totals]()
        var reasons = [CleanupLock: CleanupScan.Totals]()
        var scoped = [Item]()
        var chosen = [Item]()

        init(_ scan: CleanupScan, selection: Set<String>, scope: CleanupScope) {
            for item in scan.items {
                let tab = item.cleanupScope
                totals[tab, default: .init()].add(item)
                let selected = tab != .protected && !selection.isEmpty && selection.contains(item.id)
                if selected {
                    totals[.selected, default: .init()].add(item)
                    chosen.append(item)
                }
                guard tab == scope || (scope == .selected && selected) else { continue }
                categories[item.group, default: .init()].add(item)
                if scope == .protected { reasons[item.lock, default: .init()].add(item) }
                if scope != .selected { scoped.append(item) }
            }
            if scope == .selected { scoped = chosen }
        }
    }

    var body: some View {
        let results = Results(scan, selection: selection, scope: scope)
        let chosen = results.chosen
        let visible = !filtering ? results.scoped : results.scoped.filter { item in
            (category == nil || item.group == category)
            && (lock == nil || item.lock == lock)
            && (item.file?.freedBytes ?? 0) >= minimum.rawValue
            && (age?.includes(item.file, at: scan.finished) ?? true)
            && (appFilter == nil || item.owner.appPath == appFilter?.id)
            && (search.isEmpty || item.owner.name.localizedCaseInsensitiveContains(search)
                || item.owner.identifier.localizedCaseInsensitiveContains(search)
                || item.url.path.localizedCaseInsensitiveContains(search)
                || item.keeper?.url.path.localizedCaseInsensitiveContains(search) == true
                || item.label.localizedCaseInsensitiveContains(search) || item.group.rawValue.localizedCaseInsensitiveContains(search))
        }
        let hidden = chosen.isEmpty ? 0 : chosen.count - visible.count { $0.selectable && selection.contains($0.id) }
        return VStack(spacing: 0) {
            VStack(spacing: 13) {
                HStack(spacing: compact ? 6 : 10) {
                    ForEach(CleanupScope.allCases, id: \.self) { tab in
                        summary(tab, totals: results.totals[tab] ?? .init())
                    }
                }
                filters(results, visible: visible)
                if scope == .protected, !results.reasons.isEmpty {
                    HStack {
                        Picker("Why protected", selection: $lock) {
                            Text("All reasons").tag(nil as CleanupLock?)
                            ForEach(CleanupLock.allCases, id: \.self) { reason in
                                let matches = results.reasons[reason] ?? .init()
                                if matches.count > 0 || lock == reason {
                                    Text("\(reason.rawValue) · \(matches.count) · \(matches.estimate)")
                                        .tag(Optional(reason))
                                }
                            }
                        }.fixedSize()
                        Spacer(minLength: 0)
                    }
                }
                if filtering {
                    HStack(spacing: 8) {
                        if let appFilter { Text(appFilter.name).lineLimit(1).truncationMode(.middle) }
                        Text("\(WorkspaceSummary.count(visible.count, "item", "items")) · \(CleanupScan.sizeEstimate(visible))")
                            .monospacedDigit().fontWeight(.medium)
                        if minimum != .all { Text("· \(minimum.label)") }
                        if let age { Text("· Unchanged for \(age.label)") }
                        Spacer(minLength: 0)
                        Button("Reset Filters", action: resetFilters).buttonStyle(.link)
                    }
                    .font(.callout).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, UpkeepLayout.pageInset).padding(.vertical, 14)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 9) {
                    if !scan.appCoverage.isEmpty, scope != .selected {
                        HStack(spacing: 8) {
                            Button("App Coverage…", systemImage: "square.grid.2x2") { showingCoverage = true }
                                .buttonStyle(.link)
                            let checked = scan.appCoverage.count { $0.skipped == nil }
                            Text("\(checked) of \(scan.appCoverage.count) apps checked")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    if backupBytes >= 100_000_000, scope != .selected {
                        HStack(spacing: 8) {
                            Button("Review Upkeep Backups…", systemImage: "clock.arrow.circlepath", action: reviewBackups)
                                .buttonStyle(.link)
                            Text("\(CleanupScan.size(backupBytes)) kept to undo app updates")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    if !largeItems.isEmpty, scope != .selected {
                        HStack(spacing: 8) {
                            Button("See Large Items…", systemImage: "externaldrive", action: reviewLargeItems)
                                .buttonStyle(.link)
                            Text("\(LargeItem.total(largeItems)) that Cleaner leaves alone")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    if scope != .selected { ScanWarnings(messages: scan.warnings) }
                    if !scan.exclusions.rules.isEmpty, scope != .selected {
                        Button("\(WorkspaceSummary.count(scan.exclusions.rules.count, "exclusion", "exclusions")) · Manage…",
                               systemImage: "eye.slash", action: manageExclusions).buttonStyle(.link)
                    }
                    if let summary = scan.fileSummary, !filtering, scope != .selected {
                        if scope == .individual {
                            fileSummary(summary)
                        } else if summary.matches == 0 {
                            Button("See personal file scan details…", systemImage: "folder") { scope = .individual }
                                .buttonStyle(.link)
                        }
                        if summary.needsFolderAccess { FolderAccessButton() }
                    }
                    if !scan.comparisons.isEmpty, !filtering, scope != .selected {
                        if scope == .individual {
                            comparisons
                        } else {
                            Button("Review large files that still need comparison…", systemImage: "square.on.square") {
                                scope = .individual
                            }.buttonStyle(.link)
                        }
                    }
                    if visible.isEmpty && !(scope == .individual && !filtering && !scan.comparisons.isEmpty) {
                        empty
                    } else {
                        if scope == .protected {
                            Label("Review individual locks or check in Finder. Sizes include only measured files.",
                                  systemImage: "lock.shield")
                                .font(.callout).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true).padding(.bottom, 3)
                        }
                        if scope == .individual, !visible.isEmpty {
                            Label(cacheGuidance(visible) ?? "Check each item and choose what to move. Upkeep never selects these for you.",
                                  systemImage: "eye")
                                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        if scope == .suggested, !visible.isEmpty {
                            Label("Caches, logs and downloads that apps and simulators can rebuild when they need them.", systemImage: "info.circle")
                                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        ForEach(CleanerResultsGroup.rows(visible, grouped: scope != .selected && search.isEmpty,
                                                         order: order)) { row in
                            if row.items.count == 1, let item = row.items.first {
                                CleanupItemRow(item: item, selection: $selection, resolve: resolve,
                                               showDate: order == .oldest || age != nil, keepCopy: keepCopy, exclude: exclude)
                            } else {
                                CleanerGroupRow(items: row.items, selection: $selection, resolve: resolve,
                                                showDate: age != nil, exclude: exclude)
                            }
                        }
                    }
                }
                .padding(.horizontal, UpkeepLayout.pageInset).padding(.vertical, 13)
                .frame(maxWidth: 1_080).frame(maxWidth: .infinity)
            }.id(scope.rawValue + (category?.rawValue ?? "") + order.rawValue + minimum.label + String(age?.rawValue ?? 0))
            WorkspaceDialogFooter {
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(chosen.count) selected · \(CleanupScan.size(results.totals[.selected]?.bytes ?? 0))")
                        .font(.headline.monospacedDigit())
                    Text(hidden > 0 ? "\(hidden) outside this view" : "Review before moving to Trash")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if !chosen.isEmpty { Button("Clear") { selection = [] } }
                Button("Review Selection…") { review(chosen) }
                    .buttonStyle(.borderedProminent).disabled(chosen.isEmpty)
            }
        }
        .sheet(isPresented: $showingCoverage) {
            CleanerAppCoverageView(scan: scan) { app, tab in
                resetFilters()
                scope = tab
                appFilter = app
                showingCoverage = false
            }
        }
        .onChange(of: scope) { _, tab in
            let app = appFilter
            resetFilters()
            if tab != .selected { appFilter = app }
        }
        .onChange(of: chosen.isEmpty) { _, empty in
            if empty, scope == .selected { scope = scan.firstScope }
        }
    }

    private var comparisons: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Compare larger files", systemImage: "square.on.square").font(.headline)
            Text("These groups exceeded the 8 GB scan limit. Their sizes stay out of the totals until you compare them.")
                .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
            ForEach(scan.comparisons) { batch in
                Divider()
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("\(batch.files.count) files · \(CleanupScan.size(batch.id)) each").fontWeight(.medium)
                        Text(batch.files.first?.url.lastPathComponent ?? "").lineLimit(1).truncationMode(.middle)
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Compare \(CleanupScan.size(batch.bytes))…") { compare(batch) }
                }
            }
        }.padding(14).upkeepSurface()
    }

    private func resetFilters() {
        appFilter = nil
        category = nil
        search = ""
        minimum = .all
        age = nil
        lock = nil
    }

    private func cacheGuidance(_ items: [Item]) -> String? {
        let games = items.contains { $0.group == .games }
        let projects = items.contains { $0.source == .project }
        if games && projects { return "Check each game and project before choosing. The next launch or build may take longer." }
        if items.allSatisfy({ $0.source == .project }) { return "Expand a project to choose individual folders. The next build may take longer." }
        if games { return "Choose game caches individually. Steam may download artwork again." }
        return nil
    }

    private func fileSummary(_ summary: FileScanSummary) -> some View {
        let folder = (summary.folder.path as NSString).abbreviatingWithTildeInPath
        let counts = [
            WorkspaceSummary.count(summary.foldersChecked, "folder", "folders"),
            WorkspaceSummary.count(summary.filesChecked, "file", "files"),
            WorkspaceSummary.count(summary.matches, "match", "matches")
        ]
        let reasons = [
            (summary.tooRecent, "changed too recently"),
            (summary.belowMinimum, "below the size limit"),
            (summary.withoutCopy, "without a matching copy"),
            (summary.otherTypes, "outside the selected file types"),
            (summary.excluded, "skipped for safety"),
            (summary.unreadable, "unreadable or changed"),
            (summary.excludedByUser, "excluded by you"),
            (summary.heldForComparison, "held for a complete comparison")
        ].compactMap { count, reason in count > 0 ? "\(count.formatted()) \(reason)" : nil }
        return VStack(alignment: .leading, spacing: 5) {
            Label("\(folder) · \(counts.joined(separator: " · "))", systemImage: "folder")
                .fontWeight(.medium).foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            if !reasons.isEmpty {
                Text(reasons.joined(separator: " · ")).fixedSize(horizontal: false, vertical: true)
            }
            if summary.foldersSkipped > 0 {
                Text("Skipped \(WorkspaceSummary.count(summary.foldersSkipped, "subfolder", "subfolders")). Projects, backups, packages and protected folders are excluded.")
                    .fixedSize(horizontal: false, vertical: true)
            }
            if summary.skippedProjects > 0, (!scan.items.isEmpty || !scan.warnings.isEmpty), scope == .individual {
                projectShortcut(summary).buttonStyle(.link).foregroundStyle(.tint)
            }
        }.font(.callout).foregroundStyle(.secondary).padding(.bottom, 3)
    }

    private func projectShortcut(_ summary: FileScanSummary) -> some View {
        Button("Review Project Caches…", systemImage: "folder.badge.gearshape") {
            configureProjects(summary.folder)
        }
        .help("Open a project-only scan for \(WorkspaceSummary.count(summary.skippedProjects, "project", "projects")).")
    }

    private func summary(_ value: CleanupScope, totals: CleanupScan.Totals) -> some View {
        let selected = value == scope
        let accent = UpkeepPalette.accent(in: scheme)
        let size = value == .individual && totals.count == 0 && !scan.comparisons.isEmpty ? "Compare" : totals.estimate
        let count = WorkspaceSummary.count(totals.count, "item", "items")
        return Button {
            scope = value
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    if !compact { Image(systemName: value.symbol) }
                    Text(value.rawValue).font(.callout.weight(.medium)).lineLimit(1).minimumScaleFactor(0.83)
                    Spacer(minLength: 0)
                    Text(totals.count.formatted()).font(.caption.weight(.semibold).monospacedDigit())
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.primary.opacity(0.07), in: Capsule())
                }.foregroundStyle(selected ? accent : .secondary)
                Text(size).font(.system(size: compact ? 18 : 21, weight: .semibold, design: .rounded)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.75)
            }
            .padding(.horizontal, compact ? 8 : 12).padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(accent.opacity(selected ? 0.07 : 0), in: RoundedRectangle(cornerRadius: 12))
            .upkeepSurface()
            .overlay { if selected { RoundedRectangle(cornerRadius: 12).strokeBorder(accent, lineWidth: 1.5) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(value.rawValue), \(count), \(size)")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityRemoveTraits(selected ? [] : .isSelected)
        .help(value == .protected ? "Measured protected files. These bytes can’t be selected." : "Show \(count)")
    }

    private func filters(_ results: Results, visible: [Item]) -> some View {
        let eligible = scope == .suggested ? Set(visible.lazy.filter(\.bulkEligible).map(\.id)) : []
        let all = !eligible.isEmpty && selection.isSuperset(of: eligible)
        return HStack(spacing: compact ? 7 : 10) {
            Menu {
                Picker("Category", selection: $category) {
                    Text("All categories (\(results.scoped.count))").tag(nil as CleanupGroup?)
                    ForEach(CleanupGroup.allCases, id: \.self) { group in
                        let matches = results.categories[group] ?? .init()
                        if matches.count > 0 || category == group {
                            Label("\(group.rawValue) (\(matches.count)) · \(matches.estimate)",
                                  systemImage: group.symbol).tag(Optional(group))
                        }
                    }
                }
            } label: {
                Label(category?.rawValue ?? "All categories", systemImage: category?.symbol ?? "line.3.horizontal.decrease")
            }
            .fixedSize()
            .accessibilityLabel("Filter by category")
            Menu {
                Picker("Order", selection: $order) {
                    ForEach(CleanerOrder.allCases, id: \.self) { option in Text(option.rawValue).tag(option) }
                }.pickerStyle(.inline)
                Divider()
                Picker("Minimum item size", selection: $minimum) {
                    ForEach(CleanerMinimum.allCases, id: \.self) { size in Text(size.label).tag(size) }
                }.pickerStyle(.inline)
                Divider()
                Picker("Time since last change", selection: $age) {
                    Text("Any age").tag(nil as CleanupAge?)
                    ForEach(CleanupAge.allCases, id: \.self) { age in
                        Text("Unchanged for \(age.label)").tag(Optional(age))
                    }
                }.pickerStyle(.inline)
            } label: {
                if compact {
                    Image(systemName: "arrow.up.arrow.down")
                } else {
                    Label(order.rawValue, systemImage: "arrow.up.arrow.down")
                }
            }
            .fixedSize()
            .accessibilityLabel("Sort and filter by size or age")
            .accessibilityValue(order.rawValue)
            .help("\(order.rawValue). Sort or filter by size and last change.")
            Spacer(minLength: 0)
            if scope == .suggested, !eligible.isEmpty {
                Button(all ? "Deselect \(eligible.count)" : "Select \(eligible.count) · \(CleanupScan.sizeEstimate(visible))") {
                    if all { selection.subtract(eligible) } else { selection.formUnion(eligible) }
                }
                .help("Select visible standard caches and logs. Excludes projects, game caches, larger downloads, personal files, workflow logs and leftovers.")
            }
            SettingsSearchField(prompt: "Find files", text: $search).frame(minWidth: 105, maxWidth: 225)
        }
    }

    @ViewBuilder
    private var empty: some View {
        if filtering {
            WorkspaceEmptyState("No matching items", systemImage: "magnifyingglass",
                                description: Text("Try another category, size, age, name or path."))
        } else if scope == .selected {
            WorkspaceEmptyState(title: "Nothing selected", systemImage: "checklist",
                                description: Text("Choose files in Suggested or Review. You’ll see the full list here.")) {
                Button("Show Results") { scope = scan.firstScope }
            }
        } else if scope == .protected {
            WorkspaceEmptyState("No protected items found", systemImage: "checkmark.shield",
                                description: Text("This scan didn’t find any items that need a closer look."))
        } else if !scan.items.isEmpty || !scan.comparisons.isEmpty {
            WorkspaceEmptyState(title: scope == .individual ? "No files to review individually" : "No standard cleanup suggested",
                                systemImage: "checkmark.circle",
                                description: Text("Check the other sections or change your scan options.")) {
                HStack {
                    Button("Scan Options", action: configure)
                    if scan.firstScope != scope {
                        Button("Show \(scan.firstScope.rawValue)") { scope = scan.firstScope }.buttonStyle(.borderedProminent)
                    }
                }
            }
        } else if scan.items.isEmpty && !scan.warnings.isEmpty {
            WorkspaceEmptyState(title: "Scan incomplete", systemImage: "exclamationmark.triangle",
                                description: Text("Upkeep couldn’t check every location. Adjust your scan options or try again.")) {
                Button("Scan Options", action: configure)
            }
        } else if scan.items.isEmpty, let summary = scan.fileSummary {
            if summary.skippedProjects > 0 {
                let projects = WorkspaceSummary.count(summary.skippedProjects, "project", "projects")
                WorkspaceEmptyState(title: "Found \(projects)", systemImage: "folder.badge.gearshape",
                                    description: Text("No personal files matched. Check generated project caches separately.")) {
                    HStack {
                        Button("Scan Options", action: configure)
                        projectShortcut(summary).buttonStyle(.borderedProminent)
                    }
                }
            } else {
                WorkspaceEmptyState(title: "No personal files matched", systemImage: "folder",
                                    description: Text("Change the folder, file types or limits in Scan Options.")) {
                    Button("Scan Options", action: configure)
                }
            }
        } else {
            WorkspaceEmptyState(title: "Nothing ready to clean", systemImage: "checkmark.circle",
                                description: Text(scan.items.isEmpty
                                    ? "No matching files in the locations you chose."
                                    : "All matches are protected. Review them to see what can be unlocked.")) {
                HStack {
                    Button("Scan Options", action: configure)
                    if !scan.items.isEmpty {
                        Button("Review Protected") { scope = .protected }.buttonStyle(.borderedProminent)
                    }
                }
            }
        }
    }
}

private struct CleanerResultsGroup: Identifiable {
    let id: String
    let items: [AppDataLocator.Item]
    let bytes: Int64

    static func rows(_ items: [AppDataLocator.Item], grouped: Bool, order: CleanerOrder) -> [Self] {
        let sections = Dictionary(grouping: items) { item in
            if grouped && order != .oldest {
                if let path = item.owner.appPath { return "app|" + path }
                if let project = item.project { return "project|" + project.root.path }
                if let report = item.report { return "report|" + report.title }
                if item.developer?.isArchive == true { return "brew-downloads" }
                if let project = item.developer?.scratchProject, !item.scratchRepository { return "scratch|" + project }
                if let device = item.developer?.device { return "simulator|" + device }
            }
            return "item|" + item.id
        }
        return sections.map { Self(id: $0.key, items: $0.value, bytes: CleanupScan.total($0.value)) }.sorted { lhs, rhs in
            switch order {
            case .largest:
                if lhs.bytes != rhs.bytes { return lhs.bytes > rhs.bytes }
            case .oldest:
                let a = lhs.items.first?.file?.lastChange ?? .distantFuture
                let b = rhs.items.first?.file?.lastChange ?? .distantFuture
                if a != b { return a < b }
            case .name:
                let name = lhs.title.localizedStandardCompare(rhs.title)
                if name != .orderedSame { return name == .orderedAscending }
            }
            return lhs.id < rhs.id
        }
    }

    var title: String {
        if let report = items.first?.report, items.count > 1 { return report.title }
        if id == "brew-downloads", items.count > 1 { return "Homebrew downloads" }
        return items.first?.owner.name ?? ""
    }
}

/// Collapse related caches while browsing. Search, Selected and the final
/// confirmation always expose the individual paths.
private struct CleanerGroupRow: View {
    let items: [AppDataLocator.Item]
    @Binding var selection: Set<String>
    let resolve: (AppDataLocator.Item) -> Void
    let showDate: Bool
    let exclude: (CleanerExclusions.Rule) -> Void
    @UpkeepState private var expanded = false

    var body: some View {
        if let first = items.first {
            // One checkbox per project or simulator is still a deliberate choice.
            // Its warnings and paths come up again before anything moves.
            let selectable = items.allSatisfy { $0.bulkEligible || ($0.selectable && ($0.project != nil || $0.developer != nil)) }
            let title = first.developer?.isArchive == true ? "Homebrew downloads" : first.report?.title ?? first.owner.name
            let selected = items.filter { selection.contains($0.id) }.count
            let quit = items.first { $0.resolution == .quit }
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 11) {
                    if selectable {
                        Toggle("Select all for \(title)", sources: checkboxes, isOn: \.self)
                        .toggleStyle(.checkbox).labelsHidden()
                        .accessibilityLabel("Select all visible items for \(title)")
                    } else if !first.selectable {
                        Image(systemName: "lock.fill").foregroundStyle(.secondary).frame(width: 16)
                            .accessibilityLabel("Protected")
                    }
                    if let path = first.owner.appPath {
                        AppIcon(url: URL(fileURLWithPath: path), size: 36, fallback: "macwindow")
                    } else {
                        WorkspaceGlyph(systemImage: first.group.symbol, size: 36, color: first.group.color)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title).font(.headline).lineLimit(1).truncationMode(.middle)
                        Text(detail(selected: selected, canQuit: quit != nil))
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    if let quit {
                        Button("Quit & Rescan…") { resolve(quit) }.controlSize(.small)
                            .accessibilityLabel("Quit \(first.owner.name) and rescan")
                    }
                    Text(CleanupScan.sizeEstimate(items))
                        .fontWeight(.semibold).monospacedDigit().fixedSize()
                    Button {
                        expanded.toggle()
                    } label: {
                        Image(systemName: expanded ? "chevron.up" : "chevron.down").frame(width: 20, height: 20)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("\(expanded ? "Hide" : "Show") files for \(title)")
                    .help(expanded ? "Hide individual paths" : "Review individual paths and sizes")
                }
                if expanded {
                    Divider()
                    LazyVStack(spacing: 9) {
                        ForEach(items) { item in
                            CleanupItemRow(item: item, selection: $selection, resolve: resolve, nested: true,
                                           showDate: showDate, exclude: exclude)
                        }
                    }
                }
            }
            .padding(13).upkeepSurface()
            .overlay {
                if selected > 0 {
                    RoundedRectangle(cornerRadius: 12).strokeBorder(.tint, lineWidth: 1.5).allowsHitTesting(false)
                }
            }
        }
    }

    private var checkboxes: [Binding<Bool>] {
        items.map { item in
            Binding(get: { selection.contains(item.id) }, set: { checked in
                if checked { selection.insert(item.id) } else { selection.remove(item.id) }
            })
        }
    }

    private func detail(selected: Int, canQuit: Bool) -> String {
        if !canQuit, let reason = items.first?.protection, items.allSatisfy({ !$0.selectable && $0.protection == reason }) {
            return reason
        }
        if let report = items.first?.report {
            let detail = selected > 0 ? "\(selected) selected" : "At least \(report.days) days old"
            return "\(items.count) files · \(detail)" + (report == .actions ? " · Logs can expire online" : "")
        }
        if items.first?.developer?.isArchive == true {
            return "\(items.count) files · At least \(DeveloperCache.archiveDays) days old · " + (selected > 0 ? "\(selected) selected" : "Select individually")
        }
        if items.first?.developer?.isScratch == true, items.contains(where: \.selectable) {
            // A chat can have both a scratch folder and saved command output.
            let chats = Set(items.compactMap { $0.developer?.scratchChat }).count
            return "\(WorkspaceSummary.count(chats, "closed chat", "closed chats")) · "
                + (selected > 0 ? "\(selected) selected" : "Unchanged for \(ClaudeScratch.hours)+ hours")
        }
        let logs = items.filter { $0.kind == .log }.count
        let caches = items.count - logs
        var details: [String] = []
        if caches > 0 { details.append(WorkspaceSummary.count(caches, "cache", "caches")) }
        if logs > 0 { details.append(WorkspaceSummary.count(logs, "log", "logs")) }
        if selected > 0 { details.append("\(selected) selected") }
        else if items.contains(where: { $0.needsApproval && $0.selectable && $0.project == nil && $0.developer == nil }) {
            details.append("Select individually")
        }
        if canQuit { details.append("Running") }
        else if items.allSatisfy({ !$0.selectable }) { details.append("Protected") }
        return details.joined(separator: " · ")
    }
}

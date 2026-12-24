import SwiftUI

struct StorageListingView: View {
    let listing: StorageListing
    let inspect: (StorageEntry) -> Void
    let reviewApp: (StorageEntry) -> Void
    let openBackups: () -> Void
    @UpkeepState private var search = ""
    @UpkeepState private var state: StorageEntry.DeviceState?
    @UpkeepState private var limit = 100
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let measured = listing.entries.filter { $0.identity != nil || $0.incomplete }
        let query = search
        let selectedState = state
        let visible = query.isEmpty && selectedState == nil ? measured : measured.filter { row in
            (selectedState == nil || (row.deviceState ?? .unknown) == selectedState)
                && (query.isEmpty || row.title.localizedCaseInsensitiveContains(query)
                    || row.detail?.localizedCaseInsensitiveContains(query) == true)
        }
        let largest = max(1, visible.first?.bytes ?? 0)
        LazyVStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(listing.request.title).font(.headline).lineLimit(1).truncationMode(.middle)
                    Text("\(WorkspaceSummary.count(visible.count, "item", "items")) · \(listing.date.formatted(date: .omitted, time: .shortened))")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                SettingsSearchField(prompt: "Find by name", text: $search)
                    .frame(minWidth: 110, maxWidth: 190)
            }.padding(.vertical, 10)
            if listing.request.area == .simulators, !measured.isEmpty { deviceFilter(measured) }
            ScanWarnings(messages: listing.notices)
            if visible.isEmpty {
                Text(measured.isEmpty ? "No measurable items found here." : "No matching items.")
                    .foregroundStyle(.secondary).padding(.vertical, 24)
            }
            ForEach(visible.prefix(limit)) { row in
                Divider()
                storageRow(row, largest: largest)
            }
            if visible.count > limit {
                Button("Show More (\(visible.count - limit) remaining)") { limit += 100 }
                    .padding(.vertical, 12)
            }
        }
        .onChange(of: search) { _, _ in limit = 100 }
        .onChange(of: state) { _, _ in limit = 100 }
    }

    private func deviceFilter(_ rows: [StorageEntry]) -> some View {
        let groups = Dictionary(grouping: rows) { $0.deviceState ?? .unknown }
        return VStack(alignment: .leading, spacing: 7) {
            Text("Last recorded state").font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                Button("All") { state = nil }
                    .buttonStyle(.bordered).tint(state == nil ? Color.accentColor : .secondary)
                ForEach(StorageEntry.DeviceState.allCases, id: \.self) { status in
                    if let entries = groups[status] {
                        let sizes = entries.compactMap(\.bytes)
                        let lowerBound = entries.contains(where: \.incomplete)
                        let bytes = sizes.isEmpty ? "Unmeasured" : CleanupScan.size(RecoveryStorage.boundedSum(sizes)) + (lowerBound ? "+" : "")
                        Button {
                            state = state == status ? nil : status
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("\(status.rawValue) · \(entries.count)").font(.caption)
                                Text(bytes).monospacedDigit().fontWeight(.medium)
                            }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 3)
                        }.buttonStyle(.bordered).tint(state == status ? Color.accentColor : .secondary)
                            .accessibilityAddTraits(state == status ? .isSelected : [])
                    }
                }
            }
        }.padding(.bottom, 12)
    }

    private func storageRow(_ row: StorageEntry, largest: Int64) -> some View {
        let canReview = row.area?.isApplications == true && row.folder && row.identity != nil && CleanerScan.allowsApp(row.url)
        let canOpen = row.canInspect || row.area == .recovery
        let title = row.title
        let icon = row.isArea ? row.area?.symbol : (row.area == .simulators ? "iphone.gen3" : nil)
        let color = row.isArea && row.area == .simulators ? Color.teal : UpkeepPalette.accent(in: scheme)
        let content = HStack(spacing: 12) {
            if row.area?.isApplications == true && row.url.pathExtension.lowercased() == "app" {
                AppIcon(url: row.url, size: 34, fallback: "app")
            } else {
                WorkspaceGlyph(systemImage: icon ?? (row.folder ? "folder" : "doc"), size: 34, color: color)
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: title).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                    Text(row.size).fontWeight(.semibold).monospacedDigit().fixedSize()
                }
                if let bytes = row.bytes {
                    GeometryReader { geometry in
                        let width = CGFloat(Double(bytes) / Double(largest)) * geometry.size.width
                        Capsule().fill(.primary.opacity(0.07))
                            .overlay(alignment: .leading) {
                                if bytes > 0 {
                                    Capsule().fill(color.opacity(0.86)).frame(width: max(2, width))
                                }
                            }
                    }.frame(height: 5)
                }
                if let detail = row.detail {
                    Text(detail).foregroundStyle(.secondary).font(.caption).lineLimit(2).truncationMode(.middle)
                }
            }
            Image(systemName: "chevron.right").font(.callout).foregroundStyle(.secondary)
                .opacity(canOpen ? 1 : 0)
        }
        .contentShape(Rectangle())
        .help(row.url.path)
        .accessibilityElement(children: .combine)
        return HStack(spacing: 10) {
            if canOpen {
                Button {
                    if row.area == .recovery { openBackups() } else { inspect(row) }
                } label: { content }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Explore \(title), \(row.size)")
            } else {
                content
            }
            if canReview {
                Button("Review…") { reviewApp(row) }
                    .controlSize(.small).fixedSize()
                    .help("Open Uninstaller to review this app without selecting any data")
                    .accessibilityLabel("Review \(title) in Uninstaller")
            }
            if row.area != .recovery && row.identity != nil {
                RevealFileButton(url: row.url)
            } else {
                Color.clear.frame(width: 20, height: 20).accessibilityHidden(true)
            }
        }
        .padding(.vertical, 12)
    }
}

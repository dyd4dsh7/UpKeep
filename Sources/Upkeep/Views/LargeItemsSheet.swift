import SwiftUI

/// Explains where the rest of the disk went. Nothing here can be selected.
struct LargeItemsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var items: [LargeItem]
    @UpkeepState private var measuring: Set<String> = []
    @UpkeepState private var failed: Set<String> = []

    var body: some View {
        VStack(spacing: 0) {
            WorkspaceSummary(title: "Large Items", detail: "\(LargeItem.total(items)) that Upkeep never deletes for you.",
                             systemImage: "externaldrive")
            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(items) { item in
                        HStack(alignment: .top, spacing: 11) {
                            WorkspaceGlyph(systemImage: item.kind.symbol, size: 36)
                            VStack(alignment: .leading, spacing: 5) {
                                HStack(alignment: .firstTextBaseline) {
                                    Text(item.title).font(.headline).lineLimit(1).truncationMode(.middle)
                                    Spacer(minLength: 8)
                                    Text(item.size).fontWeight(.semibold).monospacedDigit().fixedSize()
                                }
                                HStack(alignment: .firstTextBaseline) {
                                    // A runtime's path is only a hash. Say who uses it instead.
                                    Text(item.note ?? (item.url.path as NSString).abbreviatingWithTildeInPath)
                                        .font(item.note == nil ? .system(.caption, design: .monospaced) : .callout)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                                    Spacer(minLength: 8)
                                    RevealFileButton(url: item.url)
                                }
                                Text(item.kind.advice).font(.callout).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                if item.bytes == nil { measure(item) }
                            }
                        }
                        .padding(13).upkeepSurface()
                    }
                }.padding(UpkeepLayout.pageInset)
            }
            WorkspaceDialogFooter {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 600, height: 460)
    }

    private func measure(_ item: LargeItem) -> some View {
        HStack(spacing: 8) {
            Button("Measure…") {
                measuring.insert(item.id)
                Task {
                    defer { measuring.remove(item.id) }
                    guard let result = try? await item.measured(), result.bytes != nil,
                          let index = items.firstIndex(where: { $0.id == item.id }) else {
                        failed.insert(item.id)
                        return
                    }
                    items[index] = result
                }
            }
            .controlSize(.small).disabled(measuring.contains(item.id))
            .accessibilityLabel("Measure \(item.title)")
            if measuring.contains(item.id) { ProgressView().controlSize(.small) }
            Text(failed.contains(item.id) ? "Upkeep doesn’t have access. Check the size in Finder."
                                             : "macOS may ask you to allow access to your media library.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

import SwiftUI

/// "What's New" for a Homebrew or developer package, from its GitHub releases.
struct PackageReleaseNotesSection: View {
    let notes: PackageReleaseNotes

    var body: some View {
        InspectorSection(title: "What’s New") {
            Text("Version \(notes.version)")
        } content: {
            VStack(alignment: .leading, spacing: 10) {
                ReleaseNotesText(notes: notes.notes)
                if let url = notes.url {
                    Link("Open Release on GitHub", destination: url)
                        .font(.callout)
                }
            }
        }
    }
}

/// Scope expansion, layout measurements and rendering to the selected notes.
struct ReleaseNotesText: View {
    let notes: String

    var body: some View {
        ReleaseNotesBody(notes: notes).id(notes)
    }
}

private struct ReleaseNotesBody: View {
    let notes: String
    @UpkeepState private var preview: ReleaseNotesFormatter.Rendered?
    @UpkeepState private var fullText: AttributedString?
    @UpkeepState private var showsAll = false
    @UpkeepState private var measuredHeight: CGFloat = 0
    @UpkeepState private var visibleHeight: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let preview {
                let text = fullText ?? preview.text
                if text.characters.isEmpty && !preview.hasMore {
                    Text("No release notes available").foregroundStyle(.secondary)
                } else {
                    Text(text)
                        .lineLimit(showsAll ? nil : ReleaseNotesFormatter.previewLines)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { visibleHeight = $0 }
                        .background(alignment: .topLeading) {
                            // A single extra line is enough to detect wrapping at any pane width.
                            if !showsAll && !preview.hasMore {
                                Text(preview.text)
                                    .lineLimit(ReleaseNotesFormatter.previewLines + 1)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .hidden()
                                    .accessibilityHidden(true)
                                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { measuredHeight = $0 }
                            }
                        }
                }
                if showsAll || preview.hasMore || measuredHeight > visibleHeight + 1 {
                    Button {
                        showsAll.toggle()
                        if !showsAll { fullText = nil }
                    } label: {
                        Label(showsAll ? "Show Less" : "Read All Release Notes",
                              systemImage: showsAll ? "chevron.up" : "chevron.down")
                    }
                    .buttonStyle(.link)
                }
            } else {
                Text("Loading release notes…").foregroundStyle(.secondary)
            }
        }
        .font(.callout)
        .lineSpacing(3)
        .task {
            guard preview == nil else { return }
            let rendered = await ReleaseNotesFormatter.render(notes, preview: true)
            if !Task.isCancelled { preview = rendered }
        }
        .task(id: showsAll) {
            guard showsAll, preview?.hasMore == true, fullText == nil else { return }
            let rendered = await ReleaseNotesFormatter.render(notes, preview: false)
            if !Task.isCancelled { fullText = rendered.text }
        }
    }
}

/// Release notes loaded for one package version. Panels load them from a view
/// that is always shown, because an empty section never starts its own task.
struct LoadedReleaseNotes: Equatable {
    var key: String?
    var notes: PackageReleaseNotes?

    func notes(for key: String) -> PackageReleaseNotes? { self.key == key ? notes : nil }
}

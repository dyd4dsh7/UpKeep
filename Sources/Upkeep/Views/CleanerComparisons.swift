import QuickLookThumbnailing
import SwiftUI

struct CompareLargeFilesView: View {
    let batch: DuplicateComparison
    let complete: ([AppDataLocator.Item]) -> Void
    @Environment(\.dismiss) private var dismiss
    @UpkeepState private var running = false
    @UpkeepState private var processed: Int64 = 0
    @UpkeepState private var error: String?

    var body: some View {
        VStack(spacing: 0) {
            WorkspaceSummary(title: "Compare Files", detail: "\(batch.files.count) files · \(CleanupScan.size(batch.bytes)) to read locally",
                             systemImage: "square.on.square")
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    Text("These files have the same size. Upkeep will compare their contents, reserve one copy of each match and leave everything unselected.")
                        .fixedSize(horizontal: false, vertical: true)
                    ForEach(batch.files, id: \.url) { entry in
                        HStack {
                            Image(systemName: "doc").foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(entry.url.lastPathComponent).fontWeight(.medium)
                                Text(entry.url.deletingLastPathComponent().path)
                                    .font(.caption).textSelection(.enabled).foregroundStyle(.secondary)
                            }
                            Spacer()
                            RevealFileButton(url: entry.url)
                        }
                    }
                }
                .padding(UpkeepLayout.pageInset)
            }
            if let error {
                Label(error, systemImage: "exclamationmark.triangle").padding(16)
            }
            WorkspaceDialogFooter {
                if running {
                    VStack(alignment: .leading, spacing: 5) {
                        ProgressView(value: Double(processed), total: Double(batch.bytes))
                        Text("\(CleanupScan.size(processed)) of \(CleanupScan.size(batch.bytes))")
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button("Cancel") { running = false; dismiss() }.keyboardShortcut(.cancelAction)
                if !running {
                    Button(batch.files.count == 2 ? "Compare This Pair" : "Compare These Files") {
                        error = nil
                        processed = 0
                        running = true
                    }.buttonStyle(.borderedProminent)
                }
            }
        }
        .frame(width: 545, height: 410)
        .upkeepWorkspaceAppearance()
        .interactiveDismissDisabled(running)
        .task(id: running) {
            guard running else { return }
            do {
                let verified = try await batch.run { bytes in
                    Task { @MainActor in
                        if running { processed = max(processed, bytes) }
                    }
                }
                guard running, !Task.isCancelled else { return }
                complete(verified)
                dismiss()
            } catch is CancellationError { return }
            catch {
                self.error = error.localizedDescription + " None of these files were selected."
                running = false
            }
        }
    }
}

struct DuplicatePreview: View {
    let item: AppDataLocator.Item
    let keeper: DownloadKeeper
    let file: CleanerFile
    let keepCopy: (AppDataLocator.Item) -> Void
    @Environment(\.dismiss) private var dismiss
    @UpkeepState private var stale = false

    var body: some View {
        VStack(spacing: 0) {
            WorkspaceSummary(title: "Compare Copies", detail: "Identical contents · \(CleanupScan.size(file.logicalSize)) each",
                             systemImage: "square.on.square")
            HStack(alignment: .top, spacing: 16) {
                column(keeper, keeping: true)
                column(DownloadKeeper(url: item.url, file: file), keeping: false)
            }.padding(20)
            Text(stale ? "A file changed or became unavailable. Scan again to choose a copy." :
                    "Tags and dates can differ. Switching the copy to keep clears this group’s selection for this scan.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 20)
            Spacer(minLength: 12)
            WorkspaceDialogFooter {
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Keep Right Copy Instead") {
                    keepCopy(item)
                    dismiss()
                }.disabled(stale).buttonStyle(.borderedProminent)
            }
        }.frame(width: 612, height: 492)
            .upkeepWorkspaceAppearance()
    }

    private func column(_ copy: DownloadKeeper, keeping: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(keeping ? "Keeping" : "Other copy", systemImage: keeping ? "checkmark.shield" : "doc")
                    .font(.headline).foregroundStyle(keeping ? Color.accentColor : .primary)
                Spacer()
                RevealFileButton(url: copy.url)
            }
            LocalThumbnail(entry: copy, location: item.fileLocation, stale: $stale)
            Text(copy.url.lastPathComponent).fontWeight(.semibold).lineLimit(2).truncationMode(.middle).help(copy.url.path)
            Text((copy.url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath)
                .lineLimit(2).truncationMode(.middle).help(copy.url.path).textSelection(.enabled)
            Text("Modified \(copy.file.modified.formatted(date: .abbreviated, time: .shortened))").foregroundStyle(.secondary)
        }.font(.callout).frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct LocalThumbnail: View {
    let entry: DownloadKeeper
    let location: FileScanLocation?
    @Binding var stale: Bool
    @UpkeepState private var image: NSImage?
    @Environment(\.displayScale) private var scale

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().scaledToFit()
            } else {
                Image(systemName: "doc").font(.system(size: 42)).foregroundStyle(.secondary)
            }
        }
        .padding(8).frame(maxWidth: .infinity).frame(height: 154)
        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 9))
        .task(id: entry.url) {
            image = nil
            guard isCurrent else { stale = true; return }
            let request = QLThumbnailGenerator.Request(fileAt: entry.url, size: NSSize(width: 272, height: 154),
                                                       scale: scale, representationTypes: [.thumbnail, .icon])
            let result = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request)
            guard !Task.isCancelled else { return }
            guard isCurrent else { stale = true; return }
            image = result?.nsImage ?? NSWorkspace.shared.icon(forFile: entry.url.path)
        }
    }

    private var isCurrent: Bool {
        guard let location, location.allows(entry.url, in: AppDataLocator.defaultLibrary),
              let file = try? CleanerFile.read(entry.url, regularFileOnly: true), file == entry.file,
              let values = try? entry.url.resourceValues(forKeys: [.isAliasFileKey, .isUbiquitousItemKey]) else { return false }
        return values.isAliasFile == false && values.isUbiquitousItem != true
    }
}

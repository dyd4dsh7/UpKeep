import AppKit
import SwiftUI

struct FolderAccessButton: View {
    @UpkeepState private var instructions = false

    var body: some View {
        if instructions {
            Text("Open System Settings › Privacy & Security › Files & Folders, review Upkeep’s access, then scan again.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } else {
            Button("Review Files & Folders Access…", systemImage: "hand.raised") {
                guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders"),
                      NSWorkspace.shared.open(url) else { instructions = true; return }
            }.buttonStyle(.link)
        }
    }
}

struct ScanWarnings: View {
    let messages: [String]
    @UpkeepState private var expanded = false

    var body: some View {
        let unique = Array(Set(messages)).sorted()
        if !unique.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(unique.prefix(expanded ? unique.count : 2), id: \.self) { message in
                    Label(message, systemImage: "exclamationmark.triangle")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if unique.count > 2 {
                    Button(expanded ? "Show Less" : "Show \(unique.count - 2) More Notices") { expanded.toggle() }
                        .buttonStyle(.link)
                }
            }
        }
    }
}

struct RevealFileButton: View {
    let url: URL
    var body: some View {
        Button {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } label: {
            Image(systemName: "folder").frame(width: 20, height: 20)
        }
        .buttonStyle(.borderless)
        .help("Show in Finder\n\(url.path)")
        .accessibilityLabel("Show \(url.lastPathComponent) in Finder")
    }
}

struct CleanupItemRow: View {
    let item: AppDataLocator.Item
    @Binding var selection: Set<String>
    var confirming = false
    var resolve: ((AppDataLocator.Item) -> Void)?
    var nested = false
    var showDate = false
    var keepCopy: ((AppDataLocator.Item) -> Void)?
    var exclude: ((CleanerExclusions.Rule) -> Void)?
    @UpkeepState private var preview = false
    @UpkeepState private var expanded = false
    @Environment(\.colorScheme) private var scheme

    private var selected: Binding<Bool> {
        Binding(get: { selection.contains(item.id) }, set: { checked in
            guard item.selectable else { return }
            if checked { selection.insert(item.id) } else { selection.remove(item.id) }
        })
    }

    var body: some View {
        HStack(alignment: .top, spacing: 11) {
            if !confirming {
                if item.selectable {
                    Toggle("Select \(item.label) for \(item.owner.name)", isOn: selected)
                        .toggleStyle(.checkbox).labelsHidden()
                        .accessibilityLabel("Select \(item.label) for \(item.owner.name)")
                        .padding(.top, 1)
                } else {
                    Image(systemName: "lock.fill").foregroundStyle(.secondary).frame(width: 16)
                        .accessibilityLabel("Protected")
                }
            }
            if !confirming, !nested, resolve != nil {
                if let path = item.owner.appPath {
                    AppIcon(url: URL(fileURLWithPath: path), size: 34, fallback: item.group.symbol)
                } else {
                    WorkspaceGlyph(systemImage: item.group.symbol, size: 34, color: item.group.color)
                }
            }
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(nested && item.report == nil ? item.label : item.owner.name).font(.headline).lineLimit(confirming || expanded ? nil : 1).truncationMode(.middle)
                        .help(item.owner.name)
                        .layoutPriority(1)
                    if !nested && (item.file != nil || expanded) {
                        Text(item.label).font(.callout).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    Spacer(minLength: 0)
                    if let file = item.file {
                        Text(CleanupScan.size(file.freedBytes)).monospacedDigit().fontWeight(.semibold).fixedSize()
                            .help("\(file.freedBytes.formatted()) of \(file.bytes.formatted()) allocated bytes belong only to this item")
                    } else {
                        Text("Protected").font(.callout).foregroundStyle(.secondary)
                    }
                }
                HStack(alignment: .top, spacing: 8) {
                    Text(expanded || confirming ? item.url.path : (item.url.path as NSString).abbreviatingWithTildeInPath)
                        .font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                        .lineLimit(expanded || confirming ? nil : 1).truncationMode(.middle)
                        .help(item.url.path).textSelection(.enabled)
                    Spacer(minLength: 0)
                    // The locked folder sheet already has a full Show in Finder button.
                    if !confirming || item.selectable { RevealFileButton(url: item.url) }
                    if !confirming, let exclude { ExcludeResultMenu(item: item, exclude: exclude) }
                }
                if let file = item.file, file.sharedBytes >= 1_000_000 {
                    Label("Shares another \(CleanupScan.size(file.sharedBytes)) with other copies on this Mac. That space comes back when the last copy goes.",
                          systemImage: "square.on.square")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if let reason = item.protection, !item.unlocked {
                    Text(reason).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if !confirming, item.lock == .access { FolderAccessButton() }
                    if let resolve, let action = item.resolution {
                        Button(action == .quit ? "Quit & Rescan…" : "Review Anyway…",
                               systemImage: action == .quit ? "power" : "lock.open") { resolve(item) }
                            .controlSize(.small)
                            .accessibilityLabel(action == .quit ? "Quit \(item.owner.name) and rescan" : "Review \(item.owner.name) anyway")
                    }
                } else {
                    if expanded || confirming || (resolve == nil && !nested) || item.kind.sensitive || item.unlocked || item.source.isPersonalFile {
                        Label(item.warning, systemImage: item.kind.sensitive || item.needsApproval ? "exclamationmark.triangle" : "info.circle")
                            .font(.callout).foregroundStyle(item.kind.sensitive || item.needsApproval ? UpkeepColors.warning(in: scheme) : Color.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let keeper = item.keeper {
                        HStack(alignment: .firstTextBaseline) {
                            Label("Keeping \((keeper.url.path as NSString).abbreviatingWithTildeInPath)",
                                  systemImage: "checkmark.shield").font(.callout.weight(.medium))
                                .fixedSize(horizontal: false, vertical: true).help(keeper.url.path)
                            RevealFileButton(url: keeper.url)
                        }
                        if let keepCopy, let file = item.file, !confirming {
                            HStack {
                                Button("Compare Copies…", systemImage: "rectangle.split.2x1") { preview = true }
                                Button("Keep This File Instead") { keepCopy(item) }
                                    .help("Keep \(item.url.lastPathComponent) for this scan and clear this group’s selections.")
                                    .accessibilityLabel("Keep \(item.url.lastPathComponent) instead")
                            }
                            .controlSize(.small)
                            .sheet(isPresented: $preview) {
                                DuplicatePreview(item: item, keeper: keeper, file: file, keepCopy: keepCopy)
                            }
                        }
                    }
                    if expanded || confirming { Text(item.evidence).font(.callout).textSelection(.enabled) }
                }
                if expanded || confirming || showDate, let file = item.file {
                    // A file inside a cache can change without updating its parent’s timestamp.
                    let date = file.isDirectory || showDate ? file.lastChange : file.modified
                    let label = file.isDirectory || showDate ? "Last change" : "Modified"
                    Text("\(WorkspaceSummary.count(file.count, "file", "files")) · \(label) \(date.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if !confirming {
                Button { expanded.toggle() } label: {
                    Image(systemName: expanded ? "chevron.up" : "chevron.down").frame(width: 20, height: 20)
                }
                .buttonStyle(.borderless)
                .help(expanded ? "Hide details" : "Show details and full path")
                .accessibilityLabel("\(expanded ? "Hide" : "Show") details for \(item.owner.name)")
            }
        }
        .padding(13)
        .upkeepSurface()
        .overlay {
            if !confirming, selected.wrappedValue {
                RoundedRectangle(cornerRadius: 12).strokeBorder(.tint, lineWidth: 1.5).allowsHitTesting(false)
            }
        }
    }
}

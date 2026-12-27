import AppKit
import SwiftUI

struct StorageExplorerView: View {
    let model: StorageExplorerState
    @UpkeepStoreReference private var store
    @UpkeepState private var section = Section.usage
    @UpkeepState private var backups = false
    @UpkeepState private var showTemporary = false
    @UpkeepState private var compact = false

    private enum Section: String, CaseIterable {
        case usage = "Disk usage", changes = "What grew?", manage = "Manage storage"
    }
    private enum FolderChoice { case personal, projects }

    var body: some View {
        VStack(spacing: 0) {
            WorkspaceSummary(title: "Storage Explorer", detail: compact ? "Read-only estimates" : "Read-only estimates. No files move during a scan.",
                             systemImage: SidebarDestination.storage.headerSystemImage) {
                Menu {
                    Button("Explore Folder…") { chooseFolder(.personal) }
                    Button("Measure Project Output…") { chooseFolder(.projects) }
                    Button("Explore Temporary Folder…") { showTemporary = true }
                } label: {
                    if compact { Image(systemName: "folder") }
                    else { Label("Choose Folder", systemImage: "folder") }
                }.accessibilityLabel("Choose a folder to explore").disabled(model.scanning)
                if model.scanning {
                    Button("Stop", action: model.cancel)
                } else {
                    Button(model.overview == nil ? "Scan Storage" : "Scan Again", systemImage: "arrow.clockwise") {
                        section = .usage
                        model.scan(.overview)
                    }
                    .buttonStyle(.borderedProminent)
                    .labelStyle(.titleOnly)
                    .help("Measure common storage areas and update the local summary")
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if model.trail.isEmpty || section != .usage { StorageCapacityView(model: model) }
                    Picker("Storage section", selection: $section) {
                        ForEach(Section.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented).labelsHidden().disabled(model.scanning)
                    if let message = model.message {
                        Label(message, systemImage: "exclamationmark.triangle").fixedSize(horizontal: false, vertical: true)
                            .font(.callout)
                    }
                    if let progress = model.progress {
                        VStack(alignment: .leading, spacing: 10) {
                            Label("Measuring \(progress.name)…", systemImage: "internaldrive").lineLimit(2).font(.headline)
                            if progress.total > 0 {
                                ProgressView(value: Double(progress.index), total: Double(progress.total))
                                HStack {
                                    Text("\(progress.index.formatted()) of \(progress.total.formatted()) checked")
                                    Spacer()
                                    if progress.visited > 0 {
                                        Text("\(progress.visited.formatted()) entries scanned")
                                    }
                                }.foregroundStyle(.secondary).monospacedDigit()
                            } else { ProgressView().controlSize(.small) }
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(18).upkeepSurface()
                        MeasuredStorageAreas(model: model, compact: compact)
                    } else {
                        switch section {
                        case .usage: usage
                        case .changes: StorageHistoryView(model: model) { entry in
                            model.back(to: 0)
                            inspect(entry)
                        }
                        case .manage: StorageManagementView(model: model, showBackups: { backups = true })
                        }
                    }
                }
                .padding(.horizontal, UpkeepLayout.pageInset).padding(.vertical, 16)
                .frame(maxWidth: 1_080).frame(maxWidth: .infinity)
            }
            .id(section.rawValue + (model.current?.request.url?.path ?? "") + String(model.scanning))
        }
        .onGeometryChange(for: Bool.self) { $0.size.width < 678 } action: { compact = $0 }
        .onAppear { model.refreshCapacity() }
        .onDisappear { model.cancel() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { change in
            if (change.object as? NSWindow)?.identifier?.rawValue == MainWindow.id { model.cancel() }
        }
        .sheet(isPresented: $backups) { RecoveryStorageSheet() }
        .sheet(isPresented: $showTemporary) {
            TemporaryFolderView { folder in
                section = .usage
                model.scan(.temporary(folder))
            }
        }
    }

    @ViewBuilder private var usage: some View {
        if let listing = model.current {
            if !model.trail.isEmpty { navigation(listing.request) }
            if let area = listing.request.area {
                guide(area)
            } else if case .projects(let folder) = listing.request {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Generated files and installed dependencies can be in use. Stop development servers before reviewing supported caches in Cleaner.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Button("Review Project Caches…") { configureCleaner(.init(groups: [.projects], projectFolder: folder)) }
                }
            } else if listing.request.isTemporary {
                Label("Temporary files may belong to running builds or apps. Leave them in place while in use.",
                      systemImage: "lock.shield").font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let folder = listing.request.url, let action = listing.folderAction {
                folderActions(folder, action)
            } else if case .overview = listing.request {
                Text("Common locations, largest first. Sizes include managed data and may share disk blocks. They don’t represent space you can free.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            StorageListingView(listing: listing, inspect: inspect, reviewApp: reviewApp, openBackups: { backups = true })
                .id(listing.date)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                Text("Where is the space going?").font(.title3.weight(.semibold))
                Text("Scan installed apps, caches, logs, Xcode, simulator devices, package stores and Upkeep backups. Open a category to see what takes up the most space.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Divider()
                choice("Explore a folder", "Find the largest files and subfolders in a local folder.", "folder") {
                    chooseFolder(.personal)
                }
                Divider()
                choice("Measure project output", "See Next.js development files, dependencies and build caches by project.",
                       "chevron.left.forwardslash.chevron.right") { chooseFolder(.projects) }
                Divider()
                choice("Explore a temporary folder", "Measure one private build or scratch folder in /private/tmp.",
                       "clock") { showTemporary = true }
                Divider()
                choice("Manage with macOS", "Check iCloud downloads, photo duplicates and device backups.",
                       "externaldrive") { section = .manage }
            }.padding(18).upkeepSurface()
            Label("Storage scans run only when requested. Configure local history in What grew?",
                  systemImage: "lock.shield").font(.callout).foregroundStyle(.secondary)
        }
    }

    private func choice(_ title: String, _ detail: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                WorkspaceGlyph(systemImage: symbol, size: 34)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).fontWeight(.medium)
                    Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.callout).foregroundStyle(.secondary)
            }.contentShape(Rectangle()).padding(.vertical, 3)
        }.buttonStyle(.plain)
    }

    private func navigation(_ request: StorageRequest) -> some View {
        HStack(spacing: 10) {
            Button("Back", systemImage: "chevron.left") { model.back(to: model.trail.count - 1) }
            Menu {
                Button("Storage Home") { model.back(to: 0) }
                ForEach(model.trail.indices.dropLast(), id: \.self) { index in
                    Button(model.trail[index].request.title) { model.back(to: index + 1) }
                }
            } label: {
                Image(systemName: "ellipsis")
            }.fixedSize().accessibilityLabel("Jump to parent folder")
            if let url = request.url {
                Text((url.path as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle)
                    .textSelection(.enabled).font(.callout).foregroundStyle(.secondary).help(url.path)
                Spacer(minLength: 0)
                RevealFileButton(url: url)
            }
            Button("Refresh Folder", systemImage: "arrow.clockwise") { model.scan(request, refreshing: true) }
                .labelStyle(.iconOnly).help("Refresh this folder without updating storage history")
        }
    }

    private func guide(_ area: StorageArea) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(area.guidance).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let groups = area.cleanerGroups {
                Button("Review in Cleaner…", systemImage: "sparkles") { configureCleaner(.init(groups: groups)) }
            } else if area.isApplications {
                Button("Review in Uninstaller…", systemImage: "trash") { store.selection = .uninstaller }
            }
            if area == .simulators || area == .archives {
                Button("Open Xcode", systemImage: "arrow.up.forward.app") { model.openApplication("com.apple.dt.Xcode", name: "Xcode") }
            }
        }
    }

    @ViewBuilder private func folderActions(_ folder: URL, _ action: StorageListing.FolderAction) -> some View {
        switch action {
        case .projectOutput:
            Button("Measure Project Output…") { model.scan(.projects(folder)) }
        case .largeFiles:
            Button("Review Large Files in Cleaner…") {
                configureCleaner(.init(groups: [.downloads], downloads: .init(folder: folder)))
            }
        }
    }

    private func configureCleaner(_ options: CleanerOptions) {
        store.navigation.cleanerOptions = options
        store.selection = .cleaner
    }

    private func reviewApp(_ entry: StorageEntry) {
        guard let request = FinderAppReview([entry.url]), request.identity == entry.identity else {
            model.message = "This app changed or is protected. Refresh the folder before reviewing it."
            return
        }
        store.navigation.finderReview = request
        store.selection = .uninstaller
    }

    private func inspect(_ entry: StorageEntry) {
        guard entry.canInspect else { return }
        section = .usage
        model.scan(.directory(entry))
    }

    private func chooseFolder(_ choice: FolderChoice) {
        guard let window = NSApp.keyWindow else { return }
        let panel = NSOpenPanel()
        switch choice {
        case .personal:
            panel.title = "Explore a local folder in your home directory"
            panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser
        case .projects:
            panel.title = "Select a JavaScript project or its parent folder"
            panel.directoryURL = ProjectCache.suggestedFolder(in: AppDataLocator.defaultLibrary)
        }
        panel.prompt = "Measure"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = false
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            section = .usage
            switch choice {
            case .personal: model.scan(.folder(url))
            case .projects: model.scan(.projects(url))
            }
        }
    }
}

/// Keep completed areas in arrival order so new results don't move rows
/// under the pointer. Folder navigation stays on the completed snapshot.
private struct MeasuredStorageAreas: View {
    let model: StorageExplorerState
    let compact: Bool

    var body: some View {
        let rows = model.measuredAreas
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                WorkspaceSectionLabel(title: "Measured so far")
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 32), count: compact ? 1 : 2),
                          alignment: .leading, spacing: 12) {
                    ForEach(rows) { row in
                        HStack(spacing: 9) {
                            Image(systemName: row.area?.symbol ?? "folder").foregroundStyle(.tint)
                                .frame(width: 20).accessibilityHidden(true)
                            Text(row.title).lineLimit(1).help(row.title)
                            Spacer(minLength: 0)
                            Text(row.size).monospacedDigit().fontWeight(.medium).fixedSize()
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                if rows.contains(where: \.incomplete) {
                    Text("A + marks a partial size.").font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(18).upkeepSurface()
        }
    }
}

private struct TemporaryFolderView: View {
    let measure: (URL) -> Void
    @Environment(\.dismiss) private var dismiss
    @UpkeepState private var path = ""
    @UpkeepState private var targeted = false
    @FocusState private var focused: Bool

    var body: some View {
        let folder = StorageRequest.temporaryFolder(path)
        VStack(spacing: 0) {
            WorkspaceSummary(title: "Temporary Folder", detail: "Read-only · Excluded from Cleaner and storage history",
                             systemImage: "folder")
            VStack(alignment: .leading, spacing: 12) {
                Text("Drop one private folder you own directly inside /private/tmp, or enter its name or path.")
                    .fixedSize(horizontal: false, vertical: true)
                TextField("Folder name or path", text: $path)
                    .textFieldStyle(.roundedBorder).font(.system(.body, design: .monospaced)).focused($focused)
                if !path.isEmpty && folder == nil {
                    Label("Choose a single folder inside /private/tmp. Nested and hidden paths are excluded.",
                          systemImage: "exclamationmark.triangle")
                } else {
                    Label(folder?.path ?? "Shared folders and links are skipped.", systemImage: "lock.shield")
                        .lineLimit(2).truncationMode(.middle)
                }
            }
            .font(.callout).padding(20).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.accentColor.opacity(targeted ? 0.09 : 0))
            .dropDestination(for: URL.self) { urls, _ in
                guard urls.count == 1, let url = urls.first, url.isFileURL, url.host?.isEmpty != false else { return false }
                path = url.path
                return true
            } isTargeted: { targeted = $0 }
            WorkspaceDialogFooter {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Measure") {
                    guard let folder else { return }
                    dismiss()
                    measure(folder)
                }.disabled(folder == nil).keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 520)
        .upkeepWorkspaceAppearance()
        .onAppear { focused = true }
    }
}

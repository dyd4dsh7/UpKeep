import AppKit
import SwiftUI

extension CleanupGroup {
    var symbol: String {
        switch self {
        case .caches: "square.stack.3d.up"
        case .games: "gamecontroller"
        case .developer: "chevron.left.forwardslash.chevron.right"
        case .xcode: "hammer"
        case .simulators: "iphone"
        case .scratch: "bubble.left.and.text.bubble.right"
        case .temporary: "hourglass"
        case .projects: "folder.badge.gearshape"
        case .logs: "doc.text"
        case .leftovers: "archivebox"
        case .installers: "shippingbox"
        case .downloads: "doc.badge.ellipsis"
        case .duplicates: "square.on.square"
        case .archives: "doc.zipper"
        case .partials: "arrow.down.circle.dotted"
        case .captures: "camera.viewfinder"
        }
    }

    var color: Color {
        switch self {
        case .caches: .blue
        case .games: .indigo
        case .developer: .purple
        case .xcode: .blue
        case .simulators: .teal
        case .scratch: .orange
        case .temporary: .brown
        case .projects: .purple
        case .logs: .teal
        case .leftovers: .orange
        case .installers: .brown
        case .downloads: .teal
        case .duplicates: .pink
        case .archives: .orange
        case .partials: .indigo
        case .captures: .blue
        }
    }

    var detail: String {
        switch self {
        case .caches: "Apps, browsers and graphics"
        case .games: "Steam artwork and web files"
        case .developer: "npm, Bun, Gradle, Homebrew and more"
        case .xcode: "Build files and device support"
        case .simulators: "iOS logs, caches and Android boot files"
        case .scratch: "Temporary files from closed chats"
        case .temporary: "Forgotten folders in /tmp"
        case .logs: "App, developer and crash logs"
        case .leftovers: "Files from removed apps"
        case .projects: "Next.js, Vite, Swift, Android, Rust and more"
        case .installers: "DMG, PKG and XIP files"
        case .downloads: "Media, documents and archives"
        case .duplicates: "Compare file contents"
        case .archives: "ZIP, 7z, RAR and tar files"
        case .partials: "Inactive for at least 30 days"
        case .captures: "Screenshots and recordings"
        }
    }
}

struct CleanerStartView: View {
    @UpkeepStoreReference private var store
    @Binding var options: CleanerOptions
    let start: () -> Void
    @UpkeepState private var storage: MacReading.Storage?
    @UpkeepState private var presetID = UUID()
    @UpkeepState private var folderError: String?
    @UpkeepState private var fileError: String?
    @UpkeepState private var needsFolderAccess = false
    @Environment(\.colorScheme) private var scheme

    private var hasFiles: Bool { !options.groups.isDisjoint(with: CleanupGroup.personalFiles) }
    private var canScan: Bool { options.canScan && (!hasFiles || fileError == nil) }

    var body: some View {
        GeometryReader { geometry in
            let compact = geometry.size.width < 700
            let columns = geometry.size.width >= 888 ? 3 : geometry.size.width >= 520 ? 2 : 1
            let dockButton = columns < 3 || geometry.size.height < 555 || hasFiles
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 15) {
                            disk(compact: compact, showButton: !dockButton)
                            standard(columns: columns)
                            projects.id("projectOptions")
                            personalFiles(columns: columns).padding(.bottom, 17).id("fileOptions")
                        }
                        .padding(.horizontal, UpkeepLayout.pageInset).padding(.top, 17)
                        .frame(maxWidth: 1_000).frame(maxWidth: .infinity)
                    }
                    .onChange(of: options.groups.intersection(CleanupGroup.personalFiles), initial: true) { previous, current in
                        guard fileError == nil, !current.isEmpty, previous == current || previous.isEmpty ||
                                (!compact && current.subtracting(previous).contains(.duplicates)) else { return }
                        proxy.scrollTo("fileOptions", anchor: .bottom)
                    }
                    .onChange(of: fileError, initial: true) { _, error in
                        if error != nil { proxy.scrollTo("fileOptions", anchor: .top) }
                    }
                    .onChange(of: options.groups.contains(.projects)) { _, enabled in
                        if enabled && !hasFiles && columns < 3 { proxy.scrollTo("projectOptions", anchor: .center) }
                    }
                }.id(presetID)
                if dockButton {
                    WorkspaceDialogFooter {
                        scanSummary
                        Spacer(minLength: 0)
                        presets
                        scanButton
                    }
                }
            }
        }
        .onAppear { storage = MacSampler.storage() }
    }

    private func chooseFolder(projects: Bool) {
        guard let window = NSApp.keyWindow else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = false
        panel.directoryURL = (projects ? options.projectFolder : options.downloads.folder)
            ?? FileManager.default.homeDirectoryForCurrentUser
        panel.message = projects ? "Choose a project or a folder containing projects."
            : "Choose a local folder in your home directory. Upkeep only checks the file types you select."
        panel.prompt = "Use Folder"
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let folder = panel.url else { return }
            if !projects { setFileFolder(folder); return }
            guard ProjectCache.validFolder(folder, library: AppDataLocator.defaultLibrary) else {
                options.projectFolder = nil
                folderError = "Choose a local folder in your home directory outside Library and Applications."
                return
            }
            if folder.path != options.projectFolder?.path { options.includeDevelopmentChunks = false }
            options.projectFolder = folder
            folderError = nil
        }
    }

    private func setFileFolder(_ folder: URL) {
        needsFolderAccess = false
        do {
            _ = try FileScanLocation.pin(folder, in: AppDataLocator.defaultLibrary, includeSubfolders: false)
            options.downloads.folder = folder
            fileError = nil
        } catch let restriction as FileScanLocation.Restriction {
            fileError = restriction.guidance(for: folder)
        } catch CleanerFile.Problem.denied {
            needsFolderAccess = true
            fileError = "Upkeep couldn’t check this folder. Review its access or choose another one."
        } catch {
            fileError = "Choose a local folder in your home directory outside apps, projects, backups and cloud storage."
        }
    }

    private var disabledReason: String {
        if hasFiles, fileError != nil { return "Choose a different folder" }
        return options.groups.isEmpty ? "Choose a location to scan" : "Choose a project folder first"
    }

    @ViewBuilder
    private var scanSummary: some View {
        if canScan {
            let groups = options.groups
            let folder = hasFiles ? options.downloads.root(in: AppDataLocator.defaultLibrary)
                : groups.contains(.projects) ? options.projectFolder : nil
            VStack(alignment: .leading, spacing: 2) {
                Text(groups.count == 1 ? groups.first?.rawValue ?? "" : "\(groups.count) categories selected")
                    .font(.callout.weight(.medium))
                if let folder {
                    let path = (folder.path as NSString).abbreviatingWithTildeInPath
                    Text(groups.isSubset(of: CleanupGroup.personalFiles) || groups == [.projects]
                        ? path : (hasFiles ? "Personal files · \(path)" : "Projects · \(path)"))
                        .font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle).help(folder.path)
                }
            }
        } else {
            Text(disabledReason).font(.callout).foregroundStyle(.secondary)
        }
    }

    private var scanButton: some View {
        Button("Scan My Mac", systemImage: "magnifyingglass", action: start)
            .buttonStyle(.borderedProminent).controlSize(.large).fixedSize()
            .disabled(!canScan)
            .help(canScan ? "Scan selected locations without deleting anything" : disabledReason)
    }

    private func preset(_ groups: Set<CleanupGroup>, downloads: DownloadRules = DownloadRules(), deep: Bool = false) {
        let folder = groups.contains(.projects)
            ? options.projectFolder ?? ProjectCache.suggestedFolder(in: AppDataLocator.defaultLibrary) : nil
        options = CleanerOptions(groups: folder == nil && deep ? groups.subtracting([.projects]) : groups, projectFolder: folder,
                                 includeDevelopmentChunks: deep, includeInstalledPackages: deep, downloads: downloads)
        folderError = nil
        fileError = nil
        if let chosen = downloads.folder { setFileFolder(chosen) }
        // A preset replaces the whole form. Start at its relevant controls
        // even when the last scan was scrolled to a different section.
        presetID = UUID()
    }

    private var presets: some View {
        Menu("Scan Presets", systemImage: "slider.horizontal.3") {
            Button("Standard scan", systemImage: "checklist") {
                preset(CleanerOptions.suggested(in: AppDataLocator.defaultLibrary).groups)
            }
            Button("Find the most space", systemImage: "arrow.up.left.and.arrow.down.right") {
                preset(CleanupGroup.standard.union([.projects]), deep: true)
            }
            Button("App caches and logs", systemImage: "macwindow") { preset([.caches, .logs]) }
            Button("Developer files", systemImage: "hammer") { preset([.developer, .xcode, .simulators, .scratch, .temporary, .projects]) }
            Divider()
            Section("Downloads") {
                Button("Installers, archives and partials · 30+ days", systemImage: "shippingbox") {
                    preset([.installers, .archives, .partials], downloads: DownloadRules(age: .month))
                }
                Button("Large videos · 100 MB+", systemImage: "film") {
                    preset([.downloads], downloads: DownloadRules(largeFileType: .video))
                }
            }
            Section("Desktop") {
                Button("Screen captures · 30+ days", systemImage: "camera.viewfinder") {
                    let desktop = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop", isDirectory: true)
                    preset([.captures], downloads: DownloadRules(folder: desktop, age: .month))
                }
            }
            Divider()
            Button("Clear All Categories") { preset([]) }
        }
        .fixedSize()
        .help("Replace scan options without starting a scan or selecting any files.")
    }

    private func disk(compact: Bool, showButton: Bool) -> some View {
        HStack(spacing: compact ? 14 : 22) {
            if let storage {
                let ratio = 1 - Double(storage.available) / Double(storage.total)
                let accent = UpkeepPalette.accent(in: scheme)
                ZStack {
                    Circle().stroke(accent.opacity(0.13), lineWidth: 9)
                    Circle().trim(from: 0, to: ratio)
                        .stroke(AngularGradient(colors: [UpkeepPalette.sky, UpkeepPalette.blue], center: .center),
                                style: StrokeStyle(lineWidth: 9, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    VStack(spacing: 0) {
                        Text(ratio, format: .percent.precision(.fractionLength(0)))
                            .font(.system(size: compact ? 18 : 22, weight: .semibold, design: .rounded))
                        Text("used").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .frame(width: compact ? 66 : 74, height: compact ? 66 : 74)
                .padding(5)
                .accessibilityElement(children: .combine)
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    WorkspaceSectionLabel(title: "Startup disk")
                    Button("Explore", systemImage: "arrow.up.right") { store.selection = .storage }
                        .font(.callout).buttonStyle(.link).help("Open Storage Explorer")
                }
                if let storage {
                    Text("\(CleanupScan.size(Int64(storage.available))) available")
                        .font(.system(size: compact ? 19 : 24, weight: .semibold)).tracking(-0.5)
                        .lineLimit(2).minimumScaleFactor(0.8)
                    Text("\(CleanupScan.size(Int64(storage.total - storage.available))) of \(CleanupScan.size(Int64(storage.total))) used")
                        .foregroundStyle(.secondary).monospacedDigit()
                } else {
                    Text("Review storage on this Mac").font(.title2.weight(.semibold))
                }
            }
            Spacer(minLength: 0)
            if showButton {
                presets
                scanButton
            }
        }
        .padding(.vertical, 13).padding(.horizontal, compact ? 16 : 21)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LinearGradient(colors: [Color.accentColor.opacity(0.075), .clear],
                                   startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 14))
        .upkeepSurface(radius: 14)
    }

    private func standard(columns: Int) -> some View {
        let all = options.groups.isSuperset(of: CleanupGroup.standard)
        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 10) {
                WorkspaceSectionLabel(title: "Standard scan")
                Spacer(minLength: 0)
                Button(all ? "Deselect All" : "Select All") {
                    if all { options.groups.subtract(CleanupGroup.standard) } else { options.groups.formUnion(CleanupGroup.standard) }
                }.buttonStyle(.link).font(.callout)
                    .help("Change only standard scan locations")
            }
            grid(CleanupGroup.standard, columns: columns)
        }
    }

    private func grid(_ categories: Set<CleanupGroup>, columns: Int) -> some View {
        let layout = Array(repeating: GridItem(.flexible(), spacing: 10), count: columns)
        return LazyVGrid(columns: layout, spacing: 9) {
            ForEach(CleanupGroup.allCases.filter(categories.contains), id: \.self) { group in
                option(group).frame(minHeight: columns == 2 ? 49 : nil)
                    .padding(.horizontal, 12).padding(.vertical, 10).upkeepSurface()
            }
        }
    }

    private var projects: some View {
        VStack(alignment: .leading, spacing: 10) {
            option(.projects)
            if options.groups.contains(.projects) {
                Divider()
                HStack(spacing: 8) {
                    Image(systemName: "folder").foregroundStyle(.secondary)
                    Text(options.projectFolder.map { ($0.path as NSString).abbreviatingWithTildeInPath } ?? "No folder selected")
                        .lineLimit(1).truncationMode(.middle).help(options.projectFolder?.path ?? "Choose a folder")
                    Spacer(minLength: 6)
                    Button("Choose Folder…") { chooseFolder(projects: true) }.fixedSize()
                        .accessibilityLabel("Choose project folder")
                }
                Text(folderError ?? "Checks projects up to five folders down. Skips source files and active builds.")
                    .foregroundStyle(folderError == nil ? Color.secondary : UpkeepColors.warning(in: scheme))
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                Toggle("Include installed packages (node_modules)", isOn: $options.includeInstalledPackages)
                    .toggleStyle(.checkbox)
                    .help("Only projects with a lockfile, so the same versions can be installed again")
                if options.includeInstalledPackages {
                    Text("Often the largest folder in a project. You’ll need to install packages again before the project runs.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Toggle("Include Next.js development chunks", isOn: $options.includeDevelopmentChunks)
                    .toggleStyle(.checkbox)
                    .help("Review generated server and browser chunks under .next/dev individually")
                if options.includeDevelopmentChunks {
                    Text("Stop development servers first. Upkeep checks for build locks and recent changes. Next.js may need to rebuild these files.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }.padding(.horizontal, 12).padding(.vertical, 10).upkeepSurface()
    }

    private func personalFiles(columns: Int) -> some View {
        let folder = options.downloads.root(in: AppDataLocator.defaultLibrary)
        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 9) {
                WorkspaceSectionLabel(title: "Personal files")
                Spacer(minLength: 4)
                Label((folder.path as NSString).abbreviatingWithTildeInPath, systemImage: "folder")
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    .help(folder.path)
                Button("Choose Folder…") { chooseFolder(projects: false) }
                    .controlSize(.small).fixedSize().accessibilityLabel("Choose personal files folder")
            }
            if options.downloads.folder != nil || fileError != nil {
                if needsFolderAccess && fileError != nil { FolderAccessButton() }
                HStack(spacing: 8) {
                    if let fileError {
                        Label(fileError, systemImage: "exclamationmark.triangle").foregroundStyle(UpkeepColors.warning(in: scheme))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    Button("Use Downloads") {
                        options.downloads.folder = nil
                        fileError = nil
                    }.buttonStyle(.link).fixedSize()
                }.font(.callout)
            }
            grid(CleanupGroup.personalFiles, columns: columns)
            if hasFiles {
                VStack(alignment: .leading, spacing: 11) {
                    let layout = columns == 3 ? AnyLayout(HStackLayout(spacing: 20))
                                              : AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                    layout {
                        Picker("Unchanged for", selection: $options.downloads.age) {
                            ForEach(CleanupAge.allCases, id: \.self) { age in
                                Text(age.label).tag(age)
                            }
                        }.fixedSize()
                        if options.groups.contains(.downloads) {
                            sizePicker("Large files from", selection: $options.downloads.size)
                        }
                        if options.groups.contains(.duplicates) {
                            sizePicker("Duplicates from", selection: $options.downloads.duplicateSize)
                        }
                    }
                    layout {
                        if options.groups.contains(.downloads) {
                            Picker("Large file types", selection: $options.downloads.largeFileType) {
                                ForEach(DownloadRules.LargeFileType.allCases, id: \.self) { type in
                                    Text(type.rawValue).tag(type)
                                }
                            }
                            .fixedSize()
                            .help("Limits only the Large files category.")
                        }
                        Toggle("Include one level of subfolders", isOn: $options.downloads.includeSubfolders)
                            .toggleStyle(.checkbox)
                    }
                    if options.groups.contains(.duplicates) {
                        Text("Upkeep compares up to 8 GB locally. Choose larger groups in Review to compare them separately and decide which copy to keep.")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(12).frame(maxWidth: .infinity, alignment: .leading).upkeepSurface()
            }
            Label("Personal files are opt-in and always selected individually. macOS may ask for folder access.",
                  systemImage: "lock.shield").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func sizePicker(_ title: String, selection: Binding<DownloadRules.Size>) -> some View {
        Picker(title, selection: selection) {
            ForEach(DownloadRules.Size.allCases, id: \.self) { size in
                Text(size.label).tag(size)
            }
        }
        .fixedSize()
    }

    private func option(_ group: CleanupGroup) -> some View {
        let enabled = Binding(get: { options.groups.contains(group) }, set: { value in
            if value {
                if group == .projects, options.projectFolder == nil {
                    options.projectFolder = ProjectCache.suggestedFolder(in: AppDataLocator.defaultLibrary)
                }
                options.groups.insert(group)
            } else {
                options.groups.remove(group)
                if group == .projects {
                    options.includeDevelopmentChunks = false
                    options.includeInstalledPackages = false
                }
            }
        })
        return Toggle(isOn: enabled) {
            HStack(spacing: 10) {
                WorkspaceGlyph(systemImage: group.symbol, size: 32, color: group.color)
                VStack(alignment: .leading, spacing: 4) {
                    Text(group.rawValue).font(.headline)
                    Text(group.detail).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
        }
        .toggleStyle(.switch).controlSize(.small)
        .accessibilityLabel("Scan \(group.rawValue)")
        .accessibilityHint(group.detail)
    }
}

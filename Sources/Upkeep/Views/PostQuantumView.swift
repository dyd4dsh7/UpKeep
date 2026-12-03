import AppKit
import SwiftUI

/// Laid out like the CVE Checker: a header with filter metrics, a list of
/// components, and the selected component's details and fix.
struct PostQuantumView: View {
    @UpkeepStoreReference private var store
    @Environment(\.colorScheme) private var colorScheme
    @ScaledMetric(relativeTo: .largeTitle) private var titleSize: CGFloat = 27
    @Bindable var state: PostQuantumState
    /// Passed in so the page refreshes when inventories or update offers change.
    let apps: [InstalledApp]
    let homebrew: [HomebrewPackage]
    let developer: [DeveloperPackage]
    @UpkeepState private var showingCoverage = false
    @UpkeepState private var showingServerTest = false
    @UpkeepState private var confirmingSSHFix = false
    @UpkeepState private var review: Review?

    private struct Review: Identifiable {
        let id = UUID()
        let items: [BatchUpdateItem]
    }

    private var displayed: [PostQuantumFinding] {
        let search = state.searchText
        return state.findings.filter { finding in
            state.filter.includes(finding) && (search.isEmpty
                || "\(finding.name) \(finding.version ?? "") \(finding.kind.rawValue) \(finding.path ?? "")"
                    .localizedCaseInsensitiveContains(search))
        }
    }

    var body: some View {
        // Looked up once per redraw: rows, the detail and both header layouts share it.
        let offers = store.postQuantumOffers(for: state.findings)
        VStack(spacing: 0) {
            header(offers: offers)
            metrics
            Divider()
            if state.checkedAt == nil {
                if state.running {
                    ProgressView("Checking this Mac…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    WorkspaceEmptyState("Check post-quantum readiness", systemImage: "lock.shield",
                                        description: Text("Find software on this Mac that still uses classical key exchange."))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                // A set split rather than HSplitView, which moved the divider
                // the first time the selection changed. Dragging only ever
                // ranged over 90 points.
                GeometryReader { geometry in
                    HStack(spacing: 0) {
                        componentList(offers: offers)
                            .frame(width: min(340, max(250, geometry.size.width * 0.36)))
                        Divider()
                        selectedDetail(offers: offers)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
        }
        .onAppear { if state.checkedAt == nil && !state.running { store.checkPostQuantum() } }
        .onChange(of: displayed.map(\.id), initial: true) { _, ids in
            if state.selectedID == nil || !ids.contains(state.selectedID ?? "") {
                state.selectedID = ids.first
            }
        }
        .toolbar {
            Button("Test Server", systemImage: "network.badge.shield.half.filled") { showingServerTest = true }
                .help("Check whether a website or SSH server uses post-quantum key exchange")
            Button("Coverage & Privacy", systemImage: "info.circle") { showingCoverage = true }
        }
        .sheet(isPresented: $showingCoverage) { PostQuantumCoverageSheet { showingCoverage = false } }
        .sheet(isPresented: $showingServerTest) {
            PostQuantumServerTestSheet(state: state) { showingServerTest = false }
        }
        .sheet(item: $review, onDismiss: { store.checkPostQuantum() }) { review in
            BatchUpdateSheet(items: review.items, isPostQuantumReview: true)
                .environment(\.upkeepStoreReference, store)
        }
        .alert("Add the post-quantum SSH setting?", isPresented: $confirmingSSHFix) {
            Button("Add Setting") {
                state.applySSHFix()
                store.checkPostQuantum()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Upkeep adds a Host * block with “\(PostQuantumRules.sshConfigFix)” to the end of ~/.ssh/config and saves a backup first. SSH then offers ML-KEM before classical key exchange, servers without it still connect, and your Host blocks keep their own settings. You can undo this."
                 + (SSHConfigEditor.user.isSymlink
                    ? "\n\n~/.ssh/config is a link to another file, so every computer that shares that file gets this setting. ssh older than OpenSSH 9.9 there will refuse to run until it's updated or the setting is removed."
                    : ""))
        }
    }

    // MARK: Header

    private func header(offers: [String: [BatchUpdateItem]]) -> some View {
        let updates = store.postQuantumBatchUpdateItems(for: state.findings, from: offers)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) {
                title.fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 0)
                headerActions(updates: updates)
            }
            VStack(alignment: .leading, spacing: 12) {
                title
                headerActions(updates: updates)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, UpkeepLayout.pageInset)
        .padding(.vertical, 18)
    }

    private var title: some View {
        HStack(spacing: 14) {
            WorkspaceGlyph(systemImage: state.actionCount > 0 ? "exclamationmark.shield" : "lock.shield", size: 46,
                           color: state.actionCount > 0 ? UpkeepColors.warning(in: colorScheme) : nil)
            VStack(alignment: .leading, spacing: 5) {
                Text("Post-Quantum")
                    .font(.system(size: titleSize, weight: .semibold))
                    .tracking(-0.85)
                    .accessibilityAddTraits(.isHeader)
                Text(statusLine)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var statusLine: String {
        if state.running { return "Checking this Mac…" }
        guard let checkedAt = state.checkedAt else { return "Find software that still uses classical key exchange." }
        let date = checkedAt.formatted(date: .abbreviated, time: .shortened)
        return "\(WorkspaceSummary.count(state.findings.count, "item", "items")) checked · \(date)"
    }

    private func headerActions(updates: [BatchUpdateItem]) -> some View {
        HStack(spacing: 8) {
            Button(state.checkedAt == nil ? "Check Now" : "Check Again", systemImage: "arrow.clockwise") {
                store.checkPostQuantum()
            }
            .buttonStyle(.bordered)
            .disabled(state.running)
            Button(updates.isEmpty ? "Review Updates…" : "Review \(updates.count.formatted()) \(updates.count == 1 ? "Update" : "Updates")…",
                   systemImage: "arrow.down.circle") {
                review = Review(items: updates)
            }
            .buttonStyle(.borderedProminent)
            .disabled(state.running || updates.isEmpty || store.isWorking(.unifiedBatch))
            .help("Review updates Upkeep found for software without post-quantum key exchange.")
        }
        .fixedSize()
    }

    private var metrics: some View {
        HStack(spacing: 8) {
            metric("All", value: state.findings.count, filter: .all)
            metric("Action Needed", value: state.count(.actionNeeded), filter: .status(.actionNeeded))
            metric("Ready", value: state.count(.ready), filter: .status(.ready))
            metric("No Support", value: state.count(.limited), filter: .status(.limited))
            if state.count(.unknown) > 0 {
                metric("Unknown", value: state.count(.unknown), filter: .status(.unknown))
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, UpkeepLayout.pageInset)
        .padding(.bottom, 13)
    }

    /// Matches the CVE Checker's coverage metrics.
    private func metric(_ title: String, value: Int, filter: PostQuantumFilter) -> some View {
        let isSelected = state.filter == filter
        return Button { state.filter = filter } label: {
            HStack(spacing: 6) {
                Text(value, format: .number)
                    .monospacedDigit()
                    .fontWeight(.semibold)
                    .contentTransition(.numericText())
                    .upkeepAnimated(for: value, animation: UpkeepMotion.quick)
                Text(title)
            }
            .font(.caption)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .foregroundStyle(isSelected ? Color.accentColor : .secondary)
            .background(isSelected ? Color.accentColor.opacity(0.13) : Color.primary.opacity(0.06),
                        in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityLabel(title)
        .accessibilityValue(WorkspaceSummary.count(value, "item", "items"))
        .upkeepAnimated(for: isSelected, animation: UpkeepMotion.quick)
    }

    // MARK: List

    private func componentList(offers: [String: [BatchUpdateItem]]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Components").font(.headline)
                Text("\(displayed.count)").font(.callout).foregroundStyle(.secondary)
                Spacer()
                if state.running { ProgressView().controlSize(.small) }
            }
            .padding(.horizontal, 16).padding(.top, 16).padding(.bottom, 10)
            TextField("Filter components…", text: $state.searchText)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Filter post-quantum results")
                .padding(.horizontal, 14).padding(.bottom, 12)
            if displayed.isEmpty {
                WorkspaceEmptyState(state.searchText.isEmpty ? "Nothing in this filter" : "No matching components",
                                    systemImage: state.searchText.isEmpty ? "lock.shield" : "magnifyingglass",
                                    description: Text(state.searchText.isEmpty ? "Choose another filter." : "Try a tool, browser or path."))
            } else {
                List(displayed, selection: $state.selectedID) { finding in
                    PostQuantumRow(finding: finding, hint: hint(for: finding, hasUpdate: offers[finding.id] != nil), isSelected: state.selectedID == finding.id)
                        .tag(finding.id)
                }
                .listStyle(.sidebar)
                .accessibilityLabel("Components checked for post-quantum key exchange")
                .contentMargins(.top, 0, for: .scrollContent)
                .scrollContentBackground(.hidden)
            }
        }
        .background(UpkeepPalette.surface(in: colorScheme))
    }

    /// The short note after the status in a row.
    private func hint(for finding: PostQuantumFinding, hasUpdate: Bool) -> String? {
        switch finding.status {
        case .actionNeeded:
            if hasUpdate { return "Update available" }
            if finding.fix == .sshConfig { return state.sshChange == nil ? "Fix available" : "Fixed, check again" }
            if finding.fix == .macOSUpdate { return "Update macOS" }
            if case .openSettings? = finding.fix { return "Setting to change" }
            if !finding.files.isEmpty { return "Review files" }
            return finding.copyableFix == nil ? nil : "Command to run"
        case .limited: return "Can't be updated"
        case .ready, .unknown: return nil
        }
    }

    // MARK: Detail

    @ViewBuilder private func selectedDetail(offers: [String: [BatchUpdateItem]]) -> some View {
        if let finding = displayed.first(where: { $0.id == state.selectedID }) {
            PostQuantumDetail(finding: finding, state: state,
                              updates: offers[finding.id] ?? [],
                              hasMacOSUpdate: store.hasMacOSUpdate,
                              isBatchRunning: store.isWorking(.unifiedBatch),
                              review: { review = Review(items: $0) },
                              applySSHFix: { confirmingSSHFix = true },
                              undoSSHFix: {
                                  state.undoSSHFix()
                                  store.checkPostQuantum()
                              },
                              showMacOSUpdates: { store.navigation.selection = .macOSUpdates },
                              testServer: { showingServerTest = true })
        } else {
            WorkspaceEmptyState("Select a component", systemImage: "lock.shield",
                                description: Text("Choose an item to see how it sets up encrypted connections and how to fix it."))
        }
    }
}

// MARK: - Row

struct PostQuantumRow: View {
    let finding: PostQuantumFinding
    let hint: String?
    var isSelected = false

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            PostQuantumIcon(finding: finding, size: 30).padding(.top, 2)
            VStack(alignment: .leading, spacing: 5) {
                Text(finding.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Text(finding.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                HStack(spacing: 7) {
                    PostQuantumStatusLabel(status: finding.status, isSelected: isSelected)
                        .layoutPriority(1)
                    if let hint {
                        Text("·").foregroundStyle(.tertiary)
                        Text(hint).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .font(.caption)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(finding.name), \(finding.subtitle), \(finding.status.title)\(hint.map { ", \($0)" } ?? "")")
        .accessibilityHint("Select to see details and fixes.")
    }
}

struct PostQuantumStatusLabel: View {
    @Environment(\.colorScheme) private var colorScheme
    let status: PostQuantumStatus
    var isSelected = false
    var title: String?

    var body: some View {
        Label(title ?? status.title, systemImage: symbol)
            .font(.caption.weight(.medium))
            .foregroundStyle(isSelected ? .primary : PostQuantumColors.status(status, in: colorScheme))
            .fixedSize(horizontal: false, vertical: true)
    }

    private var symbol: String {
        switch status {
        case .actionNeeded: "exclamationmark.circle.fill"
        case .limited: "minus.circle"
        case .unknown: "questionmark.circle"
        case .ready: "checkmark.circle.fill"
        }
    }
}

enum PostQuantumColors {
    static func status(_ status: PostQuantumStatus, in scheme: ColorScheme) -> Color {
        switch status {
        case .actionNeeded: UpkeepColors.warning(in: scheme)
        case .ready: UpkeepPalette.accent(in: scheme)
        case .limited, .unknown: .secondary
        }
    }
}

/// App icons for browsers, bundled logos for runtimes and Homebrew, and
/// symbols for parts of macOS, as in the CVE Checker's list.
struct PostQuantumIcon: View {
    let finding: PostQuantumFinding
    let size: CGFloat

    var body: some View {
        Group {
            if finding.kind == .browser || finding.kind == .app, let path = finding.path,
               FileManager.default.fileExists(atPath: path) {
                AppIcon(url: URL(fileURLWithPath: path), size: size)
            } else if let logo {
                PackageSourceIcon(name: logo, size: size)
            } else {
                Image(systemName: symbol)
                    .font(.system(size: size * 0.55))
                    .foregroundStyle(.secondary)
                    .frame(width: size, height: size)
            }
        }
        .accessibilityHidden(true)
    }

    private var logo: String? {
        let id = finding.id
        if id.hasPrefix("node|") { return "node" }
        if id.hasPrefix("python|") { return "python" }
        if id.hasPrefix("ruby|") { return "rubygems" }
        if id.hasPrefix("go|") { return "go" }
        if finding.kind == .tlsTool || finding.kind == .server,
           PostQuantumRules.origin(forPath: finding.path ?? "") == "Homebrew" { return "homebrew" }
        return nil
    }

    private var symbol: String {
        switch finding.kind {
        case .system: "apple.logo"
        case .browser: "globe"
        case .ssh: finding.id.hasPrefix("ssh-host|") ? "server.rack" : "terminal"
        case .tlsTool: "lock.fill"
        case .runtime: "curlybraces"
        case .encryption: "key.fill"
        case .app: "app"
        case .server: "server.rack"
        case .storage: finding.id == "filevault" ? "lock.laptopcomputer" : "cylinder.split.1x2"
        }
    }
}

// MARK: - Detail

struct PostQuantumDetail: View {
    @Environment(\.colorScheme) private var colorScheme
    let finding: PostQuantumFinding
    let state: PostQuantumState
    let updates: [BatchUpdateItem]
    let hasMacOSUpdate: Bool
    let isBatchRunning: Bool
    var review: ([BatchUpdateItem]) -> Void
    var applySSHFix: () -> Void
    var undoSSHFix: () -> Void
    var showMacOSUpdates: () -> Void
    var testServer: () -> Void
    /// The text last copied, so only its Copy button says Copied.
    @UpkeepState private var copied: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HStack(alignment: .center, spacing: 14) {
                    PostQuantumIcon(finding: finding, size: 48)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(finding.name).font(.title2.weight(.semibold)).textSelection(.enabled)
                            .accessibilityAddTraits(.isHeader)
                        Text(finding.subtitle).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    Spacer(minLength: 0)
                }

                // In a narrow detail pane, Show in Finder moves into the More
                // menu so the fix stays on one line with it.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { actions(revealInMenu: false) }.fixedSize(horizontal: true, vertical: false)
                    HStack(spacing: 10) { actions(revealInMenu: true) }.fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 10) { actions(revealInMenu: true) }
                }
                .controlSize(.regular)

                // Shown on the SSH client even after a re-check removes the fix,
                // so Undo stays within reach.
                if finding.id.hasPrefix("ssh|"), let message = state.sshMessage { sshChangeNotice(message) }

                if let step = nextStep {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Next step", systemImage: "arrow.up.forward.circle")
                            .font(.subheadline.weight(.semibold))
                        Text(step).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        if let fix = finding.copyableFix { fixLine(fix) }
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .upkeepSurface(radius: 10)
                }

                VStack(alignment: .leading, spacing: 10) {
                    WorkspaceSectionLabel(title: "Key Exchange")
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .firstTextBaseline) {
                            PostQuantumStatusLabel(status: finding.status)
                            Spacer(minLength: 0)
                        }
                        Text(finding.summary).font(.callout).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                        if let version = finding.version { fact("Version", version) }
                        if let path = finding.path { fact("Location", path, monospaced: true) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .upkeepOutlinedInspectorCard()
                }

                if !finding.files.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        WorkspaceSectionLabel(title: "Files", count: finding.files.count)
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(finding.files.enumerated()), id: \.element) { index, file in
                                if index > 0 { Divider() }
                                fileRow(file)
                            }
                        }
                        .upkeepOutlinedInspectorCard()
                    }
                }

                Divider()
                Text(coverage).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(24)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .accessibilityLabel("Post-quantum details for \(finding.name)")
        .id(finding.id)
    }

    private var revealTitle: String { finding.kind == .browser || finding.kind == .app ? "Show App" : "Show in Finder" }

    @ViewBuilder private func actions(revealInMenu: Bool) -> some View {
        if !updates.isEmpty {
            Button(updates.count == 1 ? "Update…" : "Review \(updates.count) Updates…") { review(updates) }
                .buttonStyle(.bordered)
                .disabled(isBatchRunning)
                .help(updates.map(\.name).formatted())
        }
        if finding.fix == .sshConfig && state.sshChange == nil && finding.status == .actionNeeded {
            Button("Apply Fix…", action: applySSHFix)
                .buttonStyle(.bordered)
                .disabled(state.running)
                .help("Add a Host * block with \(PostQuantumRules.sshConfigFix) to the end of ~/.ssh/config, with a backup")
        }
        if case let .openSettings(address)? = finding.fix, let url = URL(string: address) {
            Button("Open Settings") { NSWorkspace.shared.open(url) }
                .buttonStyle(.bordered)
        }
        if finding.fix == .macOSUpdate {
            Button(hasMacOSUpdate ? "Review macOS Update" : "Open Software Update") {
                if hasMacOSUpdate {
                    showMacOSUpdates()
                } else if let url = URL(string: "x-apple.systempreferences:com.apple.Software-Update-Settings.extension") {
                    NSWorkspace.shared.open(url)
                }
            }
            .buttonStyle(.bordered)
        }
        if let path = finding.path, !revealInMenu {
            Button(revealTitle) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
                .fixedSize()
        }
        Menu {
            if let path = finding.path, revealInMenu {
                Button(revealTitle) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
            }
            if let fix = finding.copyableFix {
                Button("Copy “\(fix)”") { copy(fix) }
            }
            if let path = finding.path {
                Button("Copy Path") { copy(path) }
            }
            if finding.kind == .ssh || finding.kind == .browser {
                Button("Test a Server…", action: testServer)
            }
        } label: {
            Image(systemName: "ellipsis").frame(width: 24, height: 24).contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel("More actions for \(finding.name)")
        .help("More actions for \(finding.name)")
    }

    private var nextStep: String? {
        guard finding.status != .ready else { return nil }
        if !updates.isEmpty, let action = finding.action {
            return action + " Upkeep has \(updates.count == 1 ? "an update" : "updates") that can help; check again afterwards."
        }
        return finding.action
    }

    private func sshChangeNotice(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: state.sshChange == nil ? "info.circle" : "checkmark.circle")
                .foregroundStyle(.secondary)
            Text(message).font(.callout).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if let change = state.sshChange {
                if let backup = change.backup {
                    Button("Show Backup") { NSWorkspace.shared.activateFileViewerSelecting([backup]) }
                }
                Button("Undo", action: undoSSHFix)
                    .disabled(state.running)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .upkeepSurface(radius: 10)
    }

    private func fileRow(_ path: String) -> some View {
        let url = URL(fileURLWithPath: path)
        let home = NSHomeDirectory()
        let folder = url.deletingLastPathComponent().path
        return HStack(spacing: 10) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: path))
                .resizable().frame(width: 20, height: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(url.lastPathComponent).font(.callout).lineLimit(1).truncationMode(.middle)
                Text(folder.hasPrefix(home) ? "~" + folder.dropFirst(home.count) : folder)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
            }
            Spacer(minLength: 8)
            Button("Show in Finder", systemImage: "magnifyingglass") {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .help("Show \(url.lastPathComponent) in Finder")
        }
        .padding(.vertical, 6)
    }

    private func fact(_ label: String, _ value: String, monospaced: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(label).foregroundStyle(.secondary).frame(width: 64, alignment: .leading)
            Text(value)
                .font(monospaced ? .callout.monospaced() : .callout)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.callout)
        .accessibilityElement(children: .combine)
    }

    /// Commands and settings never wrap mid-word. Copy moves below one that
    /// doesn't fit beside it, and one too long for the pane scrolls.
    private func fixLine(_ fix: String) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { fixText(fix); copyButton(fix) }
            VStack(alignment: .leading, spacing: 6) { fixText(fix); copyButton(fix) }
            VStack(alignment: .leading, spacing: 6) {
                ScrollView(.horizontal) { fixText(fix) }
                copyButton(fix)
            }
        }
        .padding(.top, 2)
    }

    private func copyButton(_ fix: String) -> some View {
        Button(copied == fix ? "Copied" : "Copy") { copy(fix) }
            .buttonStyle(.link)
            .accessibilityLabel("Copy \(fix)")
    }

    private func fixText(_ fix: String) -> some View {
        Text(fix)
            .font(.callout.monospaced())
            .textSelection(.enabled)
            .fixedSize()
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = text
        Task {
            try? await Task.sleep(for: .seconds(2))
            if copied == text { copied = nil }
        }
    }

    private var coverage: String {
        switch finding.kind {
        case .system: "Read from the macOS version and Apple's com.apple.network.tls preference. Servers must support ML-KEM too."
        case .browser: "Read from the installed version, browser policies and Firefox's preferences. Servers must support ML-KEM too."
        case .ssh: "Read from ssh -V, ssh -Q kex and ssh -G, which apply every config file without connecting. Servers must support ML-KEM too; Test Server shows what a server chooses."
        case .tlsTool, .runtime: "Read from the tool's version output and the TLS library it reports. Nothing was sent off your Mac."
        case .encryption: "Read from gpg --version. Existing keys are not checked."
        case .app: "Read from the version of Electron Framework inside the app. Requests the app makes from its own Node.js code are not checked."
        case .server: "Read from the server's version output and the ssl_ecdh_curve lines in its Homebrew config. Test Server shows what a running site offers."
        case .storage: finding.id == "filevault"
            ? "Read from fdesetup status. AES-256 and SHA-256 are already quantum-safe; only data left unencrypted is at risk."
            : "Found with Spotlight in your home folder, outside Library. Only names and sizes are read; files under 10 MB are left out."
        }
    }
}

// MARK: - Test Server

struct PostQuantumServerTestSheet: View {
    @Environment(\.colorScheme) private var colorScheme
    @Bindable var state: PostQuantumState
    let done: () -> Void
    @UpkeepState private var host = ""
    @UpkeepState private var protocolName: PostQuantumServerTester.ServerProtocol = .https
    @UpkeepState private var sshAliases: [String] = []

    private var placeholder: String {
        switch protocolName {
        case .https: "example.com, api.example.com"
        case .ssh: "git@github.com or a Host from ~/.ssh/config"
        case .postgres: "db.example.com or db.example.com:5432"
        case .mysql: "db.example.com or db.example.com:3306"
        case .smtp: "smtp.example.com or smtp.example.com:587"
        case .imap: "imap.example.com or imap.example.com:143"
        }
    }

    private var explanation: String {
        switch protocolName {
        case .https:
            "Like Cloudflare Radar's checker, Upkeep sends a few TLS ClientHellos and reads only the server's first reply, so no request is sent: one offering ML-KEM first like a current browser, one offering only ML-KEM, and three that look for server bugs that break post-quantum connections."
        case .ssh:
            "Upkeep connects with ssh, offering ML-KEM first and then only ML-KEM, and stops after key exchange. It never logs in and doesn’t save the host key."
        default:
            "Upkeep asks the server to switch to TLS with STARTTLS, then checks key exchange the same way as HTTPS. It never logs in or sends a query."
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            WorkspaceSummary(title: "Test Server",
                             detail: "See which key exchange websites, SSH, database and mail servers choose",
                             systemImage: "network.badge.shield.half.filled")
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    Picker("Protocol", selection: $protocolName) {
                        ForEach(PostQuantumServerTester.ServerProtocol.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                    TextField(placeholder, text: $host)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(test)
                    Button("Test", action: test)
                        .keyboardShortcut(.defaultAction)
                        .disabled(host.trimmingCharacters(in: .whitespaces).isEmpty || state.testingServer)
                }
                if protocolName == .ssh, !sshAliases.isEmpty {
                    HStack(spacing: 6) {
                        Text("Your hosts").font(.caption).foregroundStyle(.secondary)
                        ForEach(sshAliases.prefix(5), id: \.self) { alias in
                            Button(alias) { host = alias; test() }
                                .buttonStyle(.link)
                                .font(.caption)
                                .disabled(state.testingServer)
                        }
                        Spacer(minLength: 0)
                        Button("Test All \(sshAliases.count)") {
                            Task { await state.testServers(sshAliases.joined(separator: " "), protocolName: .ssh) }
                        }
                        .controlSize(.small)
                        .disabled(state.testingServer)
                    }
                }
                Text(explanation + " Separate several hosts with spaces or commas.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if state.serverResults.isEmpty && !state.testingServer {
                    if state.savedServers.isEmpty { Spacer(minLength: 0) } else { savedServerList }
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .firstTextBaseline) {
                            WorkspaceSectionLabel(title: "Results", count: state.serverResults.count)
                            Spacer()
                            // Back to the saved servers and their last results.
                            Button("Clear") { state.clearServerResults() }
                                .buttonStyle(.link)
                                .font(.callout)
                                .disabled(state.testingServer)
                        }
                        ScrollView {
                            VStack(spacing: 8) {
                                if state.testingServer {
                                    HStack(spacing: 8) {
                                        ProgressView().controlSize(.small)
                                        Text("Testing…").font(.callout).foregroundStyle(.secondary)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                        .upkeepOutlinedInspectorCard()
                                }
                                ForEach(state.serverResults) { result in
                                    resultRow(result).upkeepOutlinedInspectorCard()
                                }
                            }
                        }
                    }
                }
            }
            .padding(UpkeepLayout.pageInset)
            .frame(maxHeight: .infinity, alignment: .top)
            WorkspaceDialogFooter {
                Button(state.savedServers.isEmpty ? "Test Saved" : "Test Saved (\(state.savedServers.count))") {
                    Task { await state.testSavedServers() }
                }
                .disabled(state.savedServers.isEmpty || state.testingServer)
                .help("Test every server you saved again")
                Toggle("Check daily", isOn: $state.checksSavedServersDaily)
                    .toggleStyle(.checkbox)
                    .disabled(state.savedServers.isEmpty && !state.checksSavedServersDaily)
                    .help("Test saved servers once a day and notify you when one changes, finds a bug, or has a certificate that's about to expire or no longer trusted. Notifications must be on in Settings.")
                if state.checksSavedServersDaily, let checked = state.savedServersCheckedAt {
                    Text("Last checked \(checked.formatted(.relative(presentation: .named)))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done", action: done)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .frame(width: 640, height: 560)
        .upkeepWorkspaceAppearance()
        .task {
            sshAliases = PostQuantumRules.sshHostAliases(inConfig: SSHConfigEditor.user.contentsWithIncludes)
        }
    }

    private func test() {
        let input = host
        // Return in the field still submits while a test runs; wait for it.
        guard !input.trimmingCharacters(in: .whitespaces).isEmpty, !state.testingServer else { return }
        Task { await state.testServers(input, protocolName: protocolName) }
    }

    static func status(for result: PostQuantumServerTester.Result) -> PostQuantumStatus { result.status }

    static func statusTitle(for result: PostQuantumServerTester.Result) -> String { result.statusTitle }

    private func resultRow(_ result: PostQuantumServerTester.Result) -> some View {
        let target = result.target
        let saved = state.isSaved(target)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(target.display)
                    .font(.system(.subheadline, design: .monospaced).weight(.semibold))
                    .textSelection(.enabled)
                Text(target.protocolName.rawValue).font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                if result.isValidTarget {
                    Button(saved ? "Saved" : "Save", systemImage: saved ? "bookmark.fill" : "bookmark") {
                        state.toggleSaved(target)
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help(saved ? "Remove from saved servers" : "Save to test again later")
                }
                PostQuantumStatusLabel(status: Self.status(for: result), title: Self.statusTitle(for: result))
            }
            Text(result.message).font(.callout).fixedSize(horizontal: false, vertical: true)
            if result.isPostQuantum != nil {
                factGroup("Key Exchange") {
                    row("Chosen", result.negotiated ?? "No key exchange", monospaced: true)
                    row("ML-KEM", result.supportsMLKEM == true ? "Supported" : "Not supported")
                    if let version = result.tlsVersion { row("Protocol", version, monospaced: true) }
                    if let cipher = result.cipher { row("Cipher", cipher, monospaced: true) }
                    if target.protocolName == .ssh, let key = result.signature {
                        row("Host key", key + " · classical, not yet urgent", monospaced: false)
                    }
                    if !result.checkedTLSBugs.isEmpty && result.tlsBugs.isEmpty {
                        row("TLS bugs", result.checkedTLSBugs.count == 1 ? "None found (split ClientHello)" : "None found")
                            .help(result.checkedTLSBugs.map(\.title).formatted())
                    }
                }
                if target.protocolName != .ssh, result.signature != nil || result.certificateExpires != nil {
                    factGroup("Certificate") {
                        if let key = result.signature { row("Key", key + " · classical, not yet urgent") }
                        if let issuer = result.certificateIssuer { row("Issuer", issuer) }
                        if let expires = result.certificateExpires {
                            row(expires <= result.testedAt ? "Expired" : "Expires", Self.expiryText(expires, from: result.testedAt),
                                warns: result.certificateWarning(now: result.testedAt) != nil)
                        }
                        if let problem = result.certificateProblem {
                            row("Trust", problem.title, warns: true)
                        } else if result.certificateTrusted == true {
                            row("Trust", "Trusted for this host name")
                        }
                    }
                }
            }
            if let problem = result.certificateProblem, problem != .expired {
                self.warning("Certificate: \(problem.title)", problem.explanation)
            }
            if let warning = result.certificateWarning(now: result.testedAt) {
                self.warning("Certificate", warning + " Renew it, or check that automatic renewal is working.")
            }
            ForEach(result.tlsBugs, id: \.self) { bug in
                self.warning(bug.title, bug.explanation)
            }
            Text(result.testedAt, format: .dateTime.hour().minute())
                .font(.caption).foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// "26 Jan 2027 · in 53 days", or the date alone once it has passed.
    static func expiryText(_ expires: Date, from now: Date) -> String {
        let date = expires.formatted(date: .abbreviated, time: .omitted)
        guard expires > now else { return date }
        let days = Calendar.current.dateComponents([.day], from: now, to: expires).day ?? 0
        switch days {
        case 0: return "\(date) · today"
        case 1: return "\(date) · tomorrow"
        default: return "\(date) · in \(days.formatted()) days"
        }
    }

    private func factGroup<Rows: View>(_ title: String, @ViewBuilder rows: () -> Rows) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title.uppercased())
                .font(.caption2.weight(.semibold))
                .tracking(0.6)
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) { rows() }
        }
        .padding(.top, 2)
    }

    private var savedServerList: some View {
        VStack(alignment: .leading, spacing: 8) {
            WorkspaceSectionLabel(title: "Saved Servers", count: state.savedServers.count)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(state.savedServers.enumerated()), id: \.element) { index, key in
                        if index > 0 { Divider() }
                        savedServerRow(key)
                    }
                }
                .upkeepOutlinedInspectorCard()
            }
        }
    }

    private func savedServerRow(_ key: String) -> some View {
        let target = PostQuantumServerTester.parseTarget(key, protocolName: .https)
        let snapshot = state.serverSnapshots[key]
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(target?.display ?? key)
                        .font(.system(.subheadline, design: .monospaced).weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(target?.protocolName.rawValue ?? "").font(.caption).foregroundStyle(.secondary)
                }
                Text(Self.savedServerDetail(snapshot, now: Date()))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if let snapshot {
                PostQuantumStatusLabel(status: snapshot.postQuantumStatus, title: snapshot.status)
            }
            Button("Test") { Task { await state.testServers(key, protocolName: .https) } }
                .buttonStyle(.link)
                .disabled(state.testingServer)
            if let target {
                Button("Remove", systemImage: "bookmark.slash") { state.toggleSaved(target) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Remove from saved servers")
            }
        }
        .padding(.vertical, 8)
    }

    /// When a saved server was last tested, and anything about its
    /// certificate worth knowing before testing again.
    static func savedServerDetail(_ snapshot: PostQuantumState.ServerSnapshot?, now: Date) -> String {
        guard let snapshot else { return "Not tested since it was saved" }
        var parts: [String] = []
        if let checked = snapshot.checkedAt { parts.append("Tested \(checked.formatted(.relative(presentation: .named, unitsStyle: .wide)))") }
        if let problem = snapshot.certificateProblem, !problem.hasPrefix("Expired") {
            parts.append("certificate not trusted")
        } else if let expires = snapshot.certificateExpires {
            parts.append(expires <= now ? "certificate expired" : "certificate expires \(expires.formatted(date: .abbreviated, time: .omitted))")
        }
        return parts.isEmpty ? "Tested before" : parts.joined(separator: " · ")
    }

    private func warning(_ title: String, _ explanation: String) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.callout.weight(.semibold))
                Text(explanation).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(UpkeepColors.warning(in: colorScheme))
        }
        .accessibilityElement(children: .combine)
    }

    private func row(_ label: String, _ value: String, monospaced: Bool = false, warns: Bool = false) -> some View {
        GridRow {
            // One width for every group, so their values line up.
            Text(label).foregroundStyle(.secondary).frame(minWidth: 70, alignment: .leading)
            Text(value)
                .font(monospaced ? .callout.monospaced() : .callout)
                .foregroundStyle(warns ? AnyShapeStyle(UpkeepColors.warning(in: colorScheme)) : AnyShapeStyle(.primary))
                .textSelection(.enabled)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .font(.callout)
    }
}

// MARK: - Coverage

struct PostQuantumCoverageSheet: View {
    let done: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            WorkspaceSummary(title: "Coverage & Privacy",
                             detail: "NIST ML-KEM (FIPS 203) key exchange",
                             systemImage: "checkmark.shield")
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    section("Why this matters",
                        "On 2 December 2026, CISA, NSA and ONCD, with Amazon, Anthropic, Apple, Cloudflare, Google, Microsoft, OpenAI and Oracle, urged a fast move to NIST's post-quantum standards. Traffic recorded today with classical key exchange could be decrypted later.")
                    section("What Upkeep checks",
                        "macOS networking and Safari (macOS 26 or later, without the classical fallback setting), Chrome, Edge, Brave and Chromium (131 or later), Firefox (132 or later), browser policies that turn it off, and Electron apps (Electron 34 or later). Also the SSH client, the key exchange order your SSH config and each Host block offer, OpenSSL and curl (OpenSSL 3.5 or later), Node.js, Python, Ruby and Go (1.24 or later) from Homebrew and version managers, GnuPG (2.5 or later), Caddy (2.10 or later) and nginx (OpenSSL 3.5 or later, and its ssl_ecdh_curve lines). FileVault, and large unencrypted database dumps in your home folder.")
                    section("Test Server",
                        "Checks HTTPS, SSH, and PostgreSQL, MySQL, SMTP and IMAP over STARTTLS. Each test reports what the server picks by default and whether it accepts ML-KEM at all, with the protocol and cipher, and the certificate's key, issuer, expiry and whether clients trust it for that host name. HTTPS servers are also checked for the three bugs Cloudflare Radar reports: a split ClientHello, a failed HelloRetryRequest and an unknown key share. Save servers to test them again later, or have Upkeep test them daily and notify you when one changes or its certificate is about to expire.")
                    section("Already quantum-safe",
                        "Symmetric encryption and hashes such as AES-256-GCM, ChaCha20-Poly1305, SHA-256 and SHA-512, HMAC, HKDF and Argon2 hold up against quantum computers. FileVault uses AES-256. The risk is key exchange, which is what Upkeep checks.")
                    section("Signatures",
                        "Certificates, SSH host keys and code signing still use RSA, ECDSA or Ed25519. A future quantum computer could forge these, but it can't use them to read traffic recorded today, so they're a medium-term change. Watch for ML-DSA (FIPS 204) and SLH-DSA (FIPS 205) support from your certificate authority and tools.")
                    section("Fixes",
                        "Updates go through Upkeep's usual review. The SSH fix adds a Host * block to the end of ~/.ssh/config after you confirm, saves a backup, and can be undone; your own Host blocks keep their settings. Other fixes are commands to copy.")
                    section("What leaves your Mac",
                        "The check reads version output, preferences, app version files, `ssh -G` and `fdesetup status` locally, and connects to nothing. It finds database dumps with Spotlight and reads only their names and sizes, never their contents. Test Server connects only to the servers you name and never logs in or sends a request, and saved servers stay in Upkeep's preferences. With Check daily on, Upkeep tests saved servers once a day the same way.")
                    section("Limits",
                        "Ready means the software offers post-quantum key exchange. The server must support it too. Apps with their own TLS libraries, VPNs, certificates and SSH keys are not checked.")
                    InspectorSection(title: "Sources") {
                        VStack(alignment: .leading, spacing: 6) {
                            Link("CISA joint statement", destination: URL(string: "https://www.cisa.gov/news-events/news/joint-statement-recent-advances-cryptographic-and-cybersecurity-capabilities")!)
                            Link("Industry joint statement", destination: URL(string: "https://www.anthropic.com/news/joint-statement-post-quantum-cryptography")!)
                            Link("NSA advisory", destination: URL(string: "https://www.nsa.gov/Press-Room/Press-Releases-Statements/Press-Release-View/Article/4662430/nsa-advises-immediate-transition-to-post-quantum-cryptography-to-protect-nation/")!)
                            Link("Apple: quantum-secure encryption in TLS", destination: URL(string: "https://support.apple.com/en-us/122756")!)
                            Link("Cloudflare Radar: post-quantum adoption", destination: URL(string: "https://radar.cloudflare.com/post-quantum")!)
                        }
                        .font(.callout)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(UpkeepLayout.pageInset)
            }
            WorkspaceDialogFooter {
                Spacer()
                Button("Done", action: done)
                    .keyboardShortcut(.defaultAction)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .frame(width: 560, height: 560)
        .upkeepWorkspaceAppearance()
    }

    private func section(_ title: String, _ description: String) -> some View {
        InspectorSection(title: title) {
            Text(LocalizedStringKey(description))
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

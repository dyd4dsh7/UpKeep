import AppKit
import ServiceManagement
import SwiftUI
import UserNotifications

struct SettingsView: View {
    @EnvironmentObject private var settings: AppSettings
    @UpkeepStoreReference private var store
    @Environment(\.openWindow) private var openWindow
    @UpkeepState private var notificationsDenied = false
    @UpkeepState private var confirmingRestoreAll = false
    @UpkeepState private var showingAppCatalog = false
    @UpkeepState private var showingMenuOptions = false
    @UpkeepState private var closed = false

    var body: some View {
        // macOS reuses the Settings window. Keep its size and selected section
        // while allowing the controls to go away between visits.
        ZStack {
            if !closed { contents }
        }
        .frame(width: 860, height: 640)
        .onAppear { closed = false }
        .onDisappear {
            closed = true
            MemoryRelief.scheduleRelease()
        }
    }

    private var contents: some View {
        HStack(spacing: 0) {
            settingsNavigation
                .frame(width: 186)
            Divider()
            VStack(spacing: 0) {
                SettingsHeader(
                    title: settings.selectedSection.rawValue,
                    detail: description(for: settings.selectedSection),
                    systemImage: icon(for: settings.selectedSection)
                )
                settingsContent(for: settings.selectedSection)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .id(settings.selectedSection)
            }
        }
        .upkeepWorkspaceAppearance()
        .task {
            MainWindow.openAction = openWindow
            await syncNotificationAuthorization(requestIfNeeded: false)
        }
        .onChange(of: visibleSettingsSections, initial: true) { _, sections in
            if !sections.contains(settings.selectedSection) {
                settings.selectedSection = .general
            }
        }
        .alert("Check for prerelease updates?", isPresented: $settings.confirmingPrereleaseUpdates) {
            Button("Cancel", role: .cancel) {}
            Button("Include Prereleases", role: .destructive) {
                settings.includePrereleaseUpdates = true
                Task { await store.scan() }
            }
        } message: {
            Text("Upkeep will look for beta, preview, and other prerelease builds across enabled sources. These builds can be unstable and may cause data loss.")
        }
    }

    private var settingsNavigation: some View {
        VStack(alignment: .leading, spacing: 9) {
            List(selection: settingsSelection) {
                Section {
                    ForEach(visibleSettingsSections.filter { [.general, .sources, .developer, .ignored].contains($0) }) {
                        settingsLink($0)
                    }
                } header: {
                    WorkspaceSectionLabel(title: "Preferences")
                }
                Section {
                    ForEach(visibleSettingsSections.filter { [.diagnostics, .changelog, .about].contains($0) }) {
                        settingsLink($0)
                    }
                } header: {
                    WorkspaceSectionLabel(title: "App & support")
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            .accessibilityLabel("Settings sections")
            .padding(.top, 10)
        }
        .padding(.horizontal, 8)
        .background(.regularMaterial)
    }

    private func settingsLink(_ section: SettingsSection) -> some View {
        Label(section.rawValue, systemImage: icon(for: section))
            .tag(section)
    }

    private func description(for section: SettingsSection) -> String {
        switch section {
        case .general: "Navigation, appearance, and automatic checks."
        case .sources: "Choose where Upkeep looks for releases."
        case .developer: "Choose which package managers Upkeep checks."
        case .ignored: "Manage skipped versions and ignored software."
        case .diagnostics: "Inspect update checks and export the local log."
        case .changelog: "Browse release notes by version."
        case .about: "Version, updates, and project links."
        }
    }

    private var settingsSelection: Binding<SettingsSection?> {
        Binding(get: { settings.selectedSection }, set: { section in
            if let section { settings.selectedSection = section }
        })
    }

    @ViewBuilder private func settingsContent(for section: SettingsSection) -> some View {
        switch section {
        case .general: general
        case .sources: sources
        case .developer: developer
        case .diagnostics: DiagnosticsSettingsView()
        case .changelog: changelog
        case .ignored: ignored
        case .about: about
        }
    }

    private var general: some View {
        Form {
            Section {
                LoginItemSettingsRow()
            } header: {
                Text("Startup")
            } footer: {
                SettingsFooter("Background checks run only while Upkeep is open.")
            }
            Section {
                SettingsOptionRow(title: "Navigation", detail: settings.sidebarViewMode.detail,
                                  systemImage: "sidebar.left") {
                    Picker("Navigation", selection: $settings.sidebarViewMode) {
                        ForEach(SidebarViewMode.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 190)
                }
                SettingsOptionRow(title: "List density", detail: settings.listDensity.detail,
                                  systemImage: "line.3.horizontal") {
                    Picker("List density", selection: $settings.listDensity) {
                        ForEach(ListDensity.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 190)
                }
            } header: {
                Text("Appearance")
            }
            Section {
                SettingsOptionRow(
                    title: "Check when Upkeep opens",
                    systemImage: "arrow.clockwise.circle"
                ) {
                    Toggle("Check when Upkeep opens", isOn: $settings.checkOnLaunch)
                        .labelsHidden()
                }

                SettingsOptionRow(
                    title: "Automatically check CVEs",
                    detail: "Check installed software after launch, scheduled, and manual inventory refreshes using OSV, Homebrew, and NVD.",
                    systemImage: "shield.lefthalf.filled"
                ) {
                    Toggle("Automatically check CVEs", isOn: Binding(
                        get: { settings.automaticallyCheckCVEs },
                        set: { store.setAutomaticCVEChecking($0) }
                    )).labelsHidden()
                }

                SettingsOptionRow(
                    title: "Check for Upkeep updates",
                    detail: "Ask GitHub for new Upkeep releases at most every 6 hours. Upkeep › Check for Upkeep Updates… always works.",
                    systemImage: "arrow.down.app"
                ) {
                    Toggle("Check for Upkeep updates", isOn: $settings.automaticallyCheckForUpkeepUpdates)
                        .labelsHidden()
                }

                SettingsOptionRow(
                    title: "Background checks",
                    detail: backgroundCheckDetail,
                    systemImage: "clock.arrow.circlepath"
                ) {
                    Picker("Background checks", selection: $settings.refreshInterval) {
                        ForEach(RefreshInterval.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .frame(width: 150)
                    .onChange(of: settings.refreshInterval) { _, _ in store.scheduleNextRefresh() }
                }

                SettingsOptionRow(
                    title: "Automatic updates",
                    detail: settings.refreshInterval == .never && settings.automaticUpdates != .off
                        ? "Turn on background checks for automatic updates to run."
                        : settings.automaticUpdates.detail,
                    systemImage: "wand.and.stars"
                ) {
                    Picker("Automatic updates", selection: $settings.automaticUpdates) {
                        ForEach(AutomaticUpdateScope.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .frame(width: 190)
                }

                if settings.refreshInterval == .daily {
                    SettingsOptionRow(
                        title: "Daily check time",
                        systemImage: "calendar.badge.clock"
                    ) {
                        DatePicker(
                            "Daily check time",
                            selection: dailyRefreshTime,
                            displayedComponents: .hourAndMinute
                        )
                        .labelsHidden()
                        .onChange(of: settings.dailyRefreshTimeMinutes) { _, _ in store.scheduleNextRefresh() }
                    }
                    .upkeepStateTransition()
                }

                SettingsOptionRow(
                    title: "Notify when update count changes",
                    systemImage: "bell.badge"
                ) {
                    Toggle("Update notifications", isOn: $settings.notificationsEnabled)
                        .labelsHidden()
                }
                    .onChange(of: settings.notificationsEnabled) { _, enabled in
                        if enabled { Task { await syncNotificationAuthorization(requestIfNeeded: true) } }
                    }
                if notificationsDenied {
                    HStack {
                        Label("Notifications are turned off for Upkeep in System Settings.",
                              systemImage: "bell.slash")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Open Notification Settings") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        .buttonStyle(.link)
                    }
                }
            } header: {
                Text("Automatic Checking")
            }
            Section {
                SettingsOptionRow(
                    title: "Show Upkeep in the menu bar",
                    detail: "Click a reading to inspect it. Right-click for updates and settings.",
                    systemImage: "menubar.rectangle"
                ) {
                    Toggle("Menu bar item", isOn: $settings.showMenuBarItem)
                        .labelsHidden()
                }
                SettingsOptionRow(
                    title: "Show update count in menu bar",
                    systemImage: "number.circle"
                ) {
                    Toggle("Menu bar count", isOn: $settings.showMenuBarCount)
                        .labelsHidden()
                }
                    .disabled(!settings.showMenuBarItem || settings.monitorPreferences.hideUpdateIcon)
                SettingsOptionRow(
                    title: "Menu bar monitor",
                    detail: settings.menuBarMetrics.isEmpty
                        ? "Icon only. Pin readings or change the dashboard layout."
                        : "\(settings.menuBarMetrics.count) pinned. Customize the readings and dashboard layout.",
                    systemImage: "waveform.path.ecg"
                ) {
                    Button("Customize…") { showingMenuOptions = true }
                        .popover(isPresented: $showingMenuOptions) {
                            MenuBarOptions(settings: settings) { showingMenuOptions = false }
                        }
                }
                SettingsOptionRow(
                    title: "Close to menu bar",
                    detail: "Closing the last window, pressing ⌘Q or choosing Quit in the Dock keeps Upkeep in the menu bar. Press ⌥⌘Q to quit completely.",
                    systemImage: "macwindow"
                ) {
                    Toggle("Close to menu bar", isOn: $settings.hideDockIconOnClose)
                        .labelsHidden()
                }
                .disabled(!settings.showMenuBarItem || settings.monitorPreferences.menuOnly)
                SettingsOptionRow(
                    title: "Menu bar only",
                    detail: "Hide the Dock icon and start without opening a window. Right-click Upkeep to restore the icon.",
                    systemImage: "menubar.arrow.up.rectangle"
                ) {
                    Toggle("Menu bar only", isOn: $settings.monitorPreferences.menuOnly)
                        .labelsHidden()
                }
                .disabled(!settings.showMenuBarItem)
                SettingsOptionRow(
                    title: "Show update count on Dock icon",
                    systemImage: "dock.rectangle"
                ) {
                    Toggle("Dock badge", isOn: $settings.showDockBadge)
                        .labelsHidden()
                }
            } header: {
                Text("Menu Bar and Dock")
            }
        }
        .formStyle(.grouped)
        .upkeepAnimated(for: settings.refreshInterval)
    }

    private var sources: some View {
        Form {
            Section {
                sourceToggle(
                    "Mac App Store", "Installed app updates and catalog searches from Apple.",
                    "bag", $settings.checkAppStore
                )
                sourceToggle(
                    "Sparkle", "In-app update feeds published by developers.",
                    "sparkles", $settings.checkSparkle
                )
                sourceToggle(
                    "GitHub Releases", "Releases for apps linked to GitHub.",
                    "chevron.left.forwardslash.chevron.right", $settings.checkGitHub
                )
                sourceToggle(
                    "Use GitHub CLI sign-in",
                    "Raises GitHub’s limit from 60 to 5,000 checks an hour. Upkeep reads it with gh auth token and sends it only to api.github.com.",
                    "person.badge.key", $settings.useGitHubCLISignIn
                )
                SettingsOptionRow(title: "App Catalog",
                                  detail: "Look up Mac releases, including apps you haven’t installed.",
                                  systemImage: "books.vertical") {
                    Button("Browse Catalog…") { showingAppCatalog = true }
                }
                .sheet(isPresented: $showingAppCatalog) {
                    AppCatalogView(
                        showsHomebrew: settings.checkHomebrew,
                        showsAppStore: settings.checkAppStore,
                        publisherListings: PublisherListing.listings(includingSparkle: settings.checkSparkle,
                                                                     includingGitHub: settings.checkGitHub)
                    )
                }
            } header: {
                Text("Application Sources")
            }
            Section {
                sourceToggle(
                    "Homebrew", "Installed packages and catalog checks for apps without a release feed.",
                    "shippingbox", $settings.checkHomebrew
                )
                if settings.sidebarViewMode == .advanced {
                    sourceToggle(
                        "Local AI models", "Installed model revisions from upstream registries.",
                        "brain.head.profile", $settings.checkLocalModels
                    )
                }
                sourceToggle(
                    "macOS updates",
                    settings.sidebarViewMode == .advanced
                        ? "Software updates and full installers."
                        : "Stable software updates.",
                    "apple.logo", $settings.checkMacOS
                )
            } header: {
                Text("System and Package Sources")
            }
            if settings.sidebarViewMode == .advanced {
                Section {
                    SettingsOptionRow(
                        title: "Include prereleases",
                        detail: "Alpha, beta, preview, release-candidate, and nightly builds.",
                        systemImage: "testtube.2",
                        tint: .purple
                    ) {
                        Toggle("Include prereleases", isOn: Binding(
                            get: { settings.includePrereleaseUpdates },
                            set: { enabled in
                                if enabled { settings.confirmingPrereleaseUpdates = true }
                                else {
                                    settings.includePrereleaseUpdates = false
                                    Task { await store.scan() }
                                }
                            }
                        ))
                        .labelsHidden()
                    }
                    Label(
                        "Prerelease software may be unstable, incompatible, or unsafe for important data.",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.orange)
                } header: {
                    Text("Prerelease Updates")
                }
            }
            if settings.checkHomebrew {
                Section {
                    SettingsOptionRow(
                        title: appManagementPermissionTitle,
                        detail: appManagementPermissionDetail,
                        systemImage: appManagementPermissionImage,
                        tint: appManagementPermissionColor
                    ) {
                        HStack(spacing: 8) {
                            if store.appManagementPermissionCheck?.status == .denied {
                                Button("Open Settings") {
                                    store.openAppManagementSettings()
                                }
                            }
                            Button {
                                Task { await store.checkAppManagementPermission() }
                            } label: {
                                if isCheckingAppManagementPermission {
                                    HStack(spacing: 6) {
                                        ProgressView().controlSize(.small)
                                        Text("Checking…")
                                    }
                                } else {
                                    Text(store.appManagementPermissionCheck == nil ? "Check Access" : "Check Again")
                                }
                            }
                            .disabled(
                                isCheckingAppManagementPermission
                                    || store.homebrewPermissionCheckApps.isEmpty
                            )
                        }
                    }
                } header: {
                    Text("App Management")
                } footer: {
                    SettingsFooter("macOS App Management controls whether Upkeep can update or delete other apps. The check opens one eligible app file for modification but does not write, truncate, or change it.")
                }
            }
            SourceHealthView(settings: settings)
        }
        .formStyle(.grouped)
    }

    /// Reflects the system permission; a denied request turns the toggle back off.
    private func syncNotificationAuthorization(requestIfNeeded: Bool) async {
        guard settings.notificationsEnabled, Bundle.main.bundleIdentifier != nil else {
            notificationsDenied = false
            return
        }
        var status = await NotificationAuthorization.status()
        if status == .notDetermined, requestIfNeeded {
            status = await NotificationAuthorization.request()
        }
        notificationsDenied = status == .denied
        if status == .denied { settings.notificationsEnabled = false }
    }

    private var changelog: some View {
        ChangelogView()
    }

    private var visibleSettingsSections: [SettingsSection] {
        SettingsSection.allCases.filter {
            settings.sidebarViewMode == .advanced || !$0.requiresAdvancedView
        }
    }

    private var ignored: some View {
        let ignored = settings.updateExclusions.filter { $0.mode == .ignored }
        let skipped = settings.updateExclusions.filter { $0.mode == .skipped }
        return Group {
            if ignored.isEmpty && skipped.isEmpty {
                WorkspaceEmptyState(
                    "Nothing skipped or ignored", systemImage: "eye",
                    description: Text("Use an update’s options to skip a version or ignore future releases.")
                )
            } else {
                VStack(spacing: 0) {
                    HStack {
                        Text(WorkspaceSummary.count(settings.updateExclusions.count, "exclusion", "exclusions"))
                            .font(.callout.weight(.medium))
                        Spacer()
                        Button("Restore All Updates", systemImage: "arrow.uturn.backward") {
                            confirmingRestoreAll = true
                        }
                        .confirmationDialog(
                            "Restore all skipped and ignored updates?",
                            isPresented: $confirmingRestoreAll
                        ) {
                            Button("Restore \(WorkspaceSummary.count(settings.updateExclusions.count, "Exclusion", "Exclusions"))",
                                   role: .destructive) {
                                store.restoreAllExclusions()
                            }
                        } message: {
                            Text("Every skipped version and ignored app or package will appear in Updates again.")
                        }
                    }
                    .padding(.horizontal, UpkeepLayout.pageInset)
                    .padding(.vertical, 12)
                    Divider()
                    List {
                        exclusionSection("Skipped versions", items: skipped)
                        exclusionSection("Ignored software", items: ignored)
                    }
                    .upkeepContentList()
                }
            }
        }
    }

    @ViewBuilder private func exclusionSection(_ title: String, items: [UpdateExclusion]) -> some View {
        if !items.isEmpty {
            Section {
                ForEach(items) { exclusion in
                    StandardItemRow {
                        WorkspaceGlyph(systemImage: exclusion.mode == .ignored ? "eye.slash" : "forward.end", size: 34)
                    } content: {
                        ItemIdentityView(title: exclusion.name, detail: exclusionDescription(exclusion))
                    } accessories: {
                        Button("Restore") { store.restore(exclusion) }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .accessibilityLabel("Restore updates for \(exclusion.name)")
                    }
                }
            } header: {
                WorkspaceSectionLabel(title: title, count: items.count)
            }
        }
    }

    private func exclusionDescription(_ exclusion: UpdateExclusion) -> String {
        let behavior = exclusion.mode == .ignored
            ? "All updates ignored"
            : "Version \(exclusion.version ?? "") skipped"
        guard let expiresAt = exclusion.expiresAt else {
            return exclusion.mode == .ignored
                ? "\(exclusion.category) · All future updates ignored"
                : "\(exclusion.category) · \(behavior)"
        }
        return "\(exclusion.category) · \(behavior) until \(expiresAt.formatted(date: .abbreviated, time: .shortened))"
    }

    @UpkeepState private var managerSearch = ""

    private var developer: some View {
        let query = managerSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        let managers = DeveloperPackageManager.allCases.filter { query.isEmpty || $0.rawValue.localizedCaseInsensitiveContains(query) }
        let enabled = managers.filter { settings.isManagerEnabled($0) }
        let detected = Set(store.installedDeveloperManagers)
        return Form {
            Section("Inventory") {
                SettingsOptionRow(
                    title: "Show current packages",
                    detail: "Include packages that don’t need updates.",
                    systemImage: "checkmark.circle"
                ) {
                    Toggle("Show current packages", isOn: $settings.showCurrentDeveloperPackages)
                        .labelsHidden()
                }
            }
            Section {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Find a package manager", text: $managerSearch)
                        .textFieldStyle(.plain)
                }
                if managers.isEmpty {
                    Text("No managers match your search.").foregroundStyle(.secondary)
                }
            } header: {
                Text("Package Managers")
            } footer: {
                SettingsFooter("Upkeep looks for enabled managers on the next check. Turn one off to skip it.")
            }
            managerSection("Found on This Mac", enabled.filter { detected.contains($0) }, detected: true)
            managerSection("Turned Off", managers.filter { !settings.isManagerEnabled($0) }, detected: false)
            managerSection("Not Detected", enabled.filter { !detected.contains($0) }, detected: false)
        }
        .formStyle(.grouped)
    }

    @ViewBuilder private func managerSection(_ title: String, _ managers: [DeveloperPackageManager], detected: Bool) -> some View {
        if !managers.isEmpty {
            Section {
                ForEach(managers) { manager in
                    DeveloperManagerSettingsRow(
                        manager: manager,
                        detected: detected,
                        isEnabled: Binding(
                            get: { settings.isManagerEnabled(manager) },
                            set: { settings.setManager(manager, enabled: $0) }
                        )
                    )
                }
            } header: {
                Text("\(title) (\(managers.count))")
            }
        }
    }

    private var about: some View {
        ScrollView {
            VStack(spacing: 20) {
                VStack(spacing: 10) {
                    AppBrandIcon(size: 96)
                        .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
                    Text("Upkeep")
                        .font(.largeTitle.weight(.bold))
                    Text("Keeps your apps, packages, AI models, and macOS up to date.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Text(versionText)
                        .font(.caption.weight(.medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(.quaternary.opacity(0.7), in: Capsule())
                        .textSelection(.enabled)
                }
                .padding(.top, 8)

                SelfUpdateStatusRow()

                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                    AboutLinkTile(title: "Release Notes", detail: "What’s new in each version", systemImage: "list.bullet.rectangle") {
                        settings.selectedSection = .changelog
                    }
                    AboutLinkTile(title: "Source Code", detail: "github.com/dyd4dsh7/UpKeep", systemImage: "chevron.left.forwardslash.chevron.right",
                                  url: AboutLinks.repository)
                    AboutLinkTile(title: "Report an Issue", detail: "Open a GitHub issue", systemImage: "ladybug",
                                  url: AboutLinks.issues)
                    AboutLinkTile(title: "Privacy", detail: "What Upkeep sends and stores", systemImage: "hand.raised",
                                  url: AboutLinks.privacy)
                    AboutLinkTile(title: "Third-Party Notices", detail: "Licences for included work", systemImage: "doc.text",
                                  url: AboutLinks.notices)
                    AboutLinkTile(title: "Developer", detail: "Hayden Thorn · haydenthorn.com", systemImage: "person.crop.circle",
                                  url: AboutLinks.developer)
                }

                if let copyright = Bundle.main.object(forInfoDictionaryKey: "NSHumanReadableCopyright") as? String {
                    Text(copyright)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                }
            }
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
            .padding(UpkeepLayout.pageInset)
        }
    }

    private var versionText: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
        return "Version \(version) (\(build))"
    }

    private var dailyRefreshTime: Binding<Date> {
        Binding(
            get: {
                let minutes = settings.dailyRefreshTimeMinutes
                return Calendar.current.date(
                    bySettingHour: minutes / 60,
                    minute: minutes % 60,
                    second: 0,
                    of: Date()
                ) ?? Date()
            },
            set: { date in
                let components = Calendar.current.dateComponents([.hour, .minute], from: date)
                settings.dailyRefreshTimeMinutes = (components.hour ?? 9) * 60 + (components.minute ?? 0)
            }
        )
    }

    private var backgroundCheckDetail: String {
        guard settings.refreshInterval != .never else {
            return "Automatic checks are disabled. You can still scan manually."
        }
        guard let nextCheck = store.nextScheduledCheck else {
            return "Schedule update checks while Upkeep is running."
        }
        return "Next check: \(nextCheck.formatted(.dateTime.weekday(.abbreviated).hour().minute()))."
    }

    private var appManagementPermissionTitle: String {
        if isCheckingAppManagementPermission { return "Checking App Management access" }
        return switch store.appManagementPermissionCheck?.status {
        case .allowed: "App Management is allowed"
        case .denied: "App Management access is needed"
        case .unavailable: "App Management could not be checked"
        case nil: "Check App Management access"
        }
    }

    private var appManagementPermissionDetail: String {
        if store.homebrewPermissionCheckApps.isEmpty {
            return "No eligible Homebrew-managed app is available for a safe access check."
        }
        return store.appManagementPermissionCheck?.detail
            ?? "Verify that macOS allows Upkeep to modify applications managed through Homebrew."
    }

    private var appManagementPermissionImage: String {
        if isCheckingAppManagementPermission { return "arrow.triangle.2.circlepath" }
        return switch store.appManagementPermissionCheck?.status {
        case .allowed: "checkmark.shield.fill"
        case .denied: "lock.shield.fill"
        case .unavailable: "exclamationmark.shield.fill"
        case nil: "lock.shield"
        }
    }

    private var appManagementPermissionColor: Color {
        switch store.appManagementPermissionCheck?.status {
        case .allowed: .green
        case .denied: .orange
        case .unavailable: .red
        case nil: .accentColor
        }
    }

    private var isCheckingAppManagementPermission: Bool {
        store.isWorking(.appManagementPermissionCheck)
    }

    private func icon(for section: SettingsSection) -> String {
        switch section {
        case .general: "gearshape"
        case .sources: "dot.radiowaves.left.and.right"
        case .developer: "chevron.left.forwardslash.chevron.right"
        case .diagnostics: "stethoscope"
        case .changelog: "list.bullet.rectangle"
        case .ignored: "eye.slash"
        case .about: "info.circle"
        }
    }

    private func sourceToggle(
        _ title: String,
        _ detail: String,
        _ icon: String,
        _ binding: Binding<Bool>
    ) -> some View {
        SettingsOptionRow(title: title, detail: detail, systemImage: icon) {
            Toggle(title, isOn: binding)
                .labelsHidden()
        }
    }


}

private enum AboutLinks {
    static let repository = URL(string: "https://github.com/dyd4dsh7/UpKeep")!
    static let issues = URL(string: "https://github.com/dyd4dsh7/UpKeep/issues")!
    static let privacy = URL(string: "https://github.com/dyd4dsh7/UpKeep/blob/main/PRIVACY.md")!
    static let notices = URL(string: "https://github.com/dyd4dsh7/UpKeep/blob/main/THIRD_PARTY_NOTICES.md")!
    static let developer = URL(string: "https://haydenthorn.com")!
}

/// A link or in-app destination on the About page.
private struct AboutLinkTile: View {
    @Environment(\.openURL) private var openURL
    @UpkeepState private var isHovered = false
    let title: String
    let detail: String
    let systemImage: String
    var url: URL?
    var action: (() -> Void)?

    init(title: String, detail: String, systemImage: String, url: URL) {
        self.title = title; self.detail = detail; self.systemImage = systemImage; self.url = url
    }

    init(title: String, detail: String, systemImage: String, action: @escaping () -> Void) {
        self.title = title; self.detail = detail; self.systemImage = systemImage; self.action = action
    }

    var body: some View {
        Button {
            if let url { openURL(url) } else { action?() }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: systemImage)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 30, height: 30)
                    .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).fontWeight(.medium).foregroundStyle(.primary)
                    Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                Image(systemName: url == nil ? "chevron.right" : "arrow.up.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(isHovered ? 0.05 : 0), in: RoundedRectangle(cornerRadius: 10))
            .upkeepSurface(radius: 10)
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(url?.absoluteString ?? title)
        .accessibilityHint(url == nil ? "Opens in Settings" : "Opens in your browser")
    }
}

/// A compact page header for the Settings window, which is smaller than the
/// main window and gives its space to the content.
private struct SettingsHeader: View {
    @Environment(\.colorScheme) private var scheme
    let title: String
    let detail: String
    let systemImage: String

    var body: some View {
        HStack(spacing: 12) {
            WorkspaceGlyph(systemImage: systemImage, size: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.title2.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .help(detail)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, UpkeepLayout.pageInset)
        .padding(.vertical, 14)
        .background(UpkeepPalette.canvas(in: scheme))
        .overlay(alignment: .bottom) { Divider() }
    }
}

/// Grouped-form footers trail-align on macOS; keep explanations under their card.
struct SettingsFooter: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 10) // Aligns with the grouped-form section headers.
    }
}

private struct SettingsOptionRow<Control: View>: View {
    let title: String
    let detail: String?
    let systemImage: String
    let tint: Color
    let control: Control

    init(
        title: String,
        detail: String? = nil,
        systemImage: String,
        tint: Color = .accentColor,
        @ViewBuilder control: () -> Control
    ) {
        self.title = title
        self.detail = detail
        self.systemImage = systemImage
        self.tint = tint
        self.control = control()
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 30, height: 30)
                .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .fontWeight(.medium)
                if let detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 16)
            control
        }
        .padding(.vertical, 4)
    }
}

private struct DeveloperManagerSettingsRow: View {
    let manager: DeveloperPackageManager
    let detected: Bool
    @Binding var isEnabled: Bool

    var body: some View {
        HStack(spacing: 12) {
            PackageManagerIcon(manager: manager, size: 30)
                .frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(manager.rawValue).fontWeight(.medium)
                Text(manager.packageLabel)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .opacity(detected ? 1 : 0.75)
            Spacer(minLength: 16)
            Toggle(manager.rawValue, isOn: $isEnabled)
                .labelsHidden()
        }
        .padding(.vertical, 4)
    }
}

enum NotificationAuthorization {
    static func status() async -> UNAuthorizationStatus {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    static func request() async -> UNAuthorizationStatus {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        return await status()
    }
}

/// "Open at login" through `SMAppService.mainApp`, reflecting the system state.
private struct LoginItemSettingsRow: View {
    @UpkeepState private var status = SMAppService.mainApp.status
    @UpkeepState private var failure: String?

    var body: some View {
        SettingsOptionRow(
            title: "Open at login",
            detail: detail,
            systemImage: "power",
            tint: status == .requiresApproval ? .orange : .accentColor
        ) {
            HStack(spacing: 8) {
                if status == .requiresApproval {
                    Button("Open Login Items") { SMAppService.openSystemSettingsLoginItems() }
                        .buttonStyle(.link)
                }
                Toggle("Open at login", isOn: Binding(
                    get: { status == .enabled || status == .requiresApproval },
                    set: setEnabled
                ))
                .labelsHidden()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            status = SMAppService.mainApp.status
        }
    }

    private var detail: String? {
        if let failure { return failure }
        return status == .requiresApproval
            ? "Allow Upkeep in System Settings › General › Login Items to finish turning this on."
            : nil
    }

    private func setEnabled(_ enabled: Bool) {
        failure = nil
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            failure = "Couldn’t change the login item: \(error.localizedDescription)"
        }
        status = SMAppService.mainApp.status
    }
}

import AppKit
import SwiftUI

@main
enum UpkeepLauncher {
    @MainActor
    static func main() async {
        if CommandLine.arguments.dropFirst().first == "--catalog" {
            let status = await AppCatalogExport.run(Array(CommandLine.arguments.dropFirst(2)))
            exit(status)
        }
        UpkeepApp.main()
    }
}

struct UpkeepApp: App {
    @NSApplicationDelegateAdaptor(UpkeepAppDelegate.self) private var appDelegate
    @StateObject private var settings: AppSettings
    @UpkeepState private var store: UpkeepStore
    @StateObject private var updateViewState = UpdateViewState()

    init() {
        #if DEBUG
        if UIFixture.enabled {
            let defaults = UIFixture.makeDefaults()
            let showSetup = ProcessInfo.processInfo.arguments.contains("--ui-fixture-setup")
            defaults.set(!showSetup, forKey: "hasCompletedSetup")
            let appSettings = AppSettings(defaults: defaults)
            if !showSetup, UIFixture.operationState == .workspace {
                appSettings.completeSetup(.advanced, sidebarViewMode: .advanced)
            }
            _settings = StateObject(wrappedValue: appSettings)
            let fixtureStore = UIFixture.makeStore(settings: appSettings, operationState: UIFixture.operationState)
            if let route = UIFixture.route { fixtureStore.navigation.selection = route }
            if let section = UIFixture.settingsSection { appSettings.selectedSection = section }
            if ProcessInfo.processInfo.arguments.contains("--ui-fixture-self-update") {
                SelfUpdateController.shared.showFixtureRelease()
            }
            UpkeepAppDelegate.store = fixtureStore
            _store = UpkeepState(initialValue: fixtureStore)
            return
        }
        #endif
        let appSettings = AppSettings()
        _settings = StateObject(wrappedValue: appSettings)
        let appStore = UpkeepStore(settings: appSettings)
        if appSettings.startsInMenuBar { appStore.navigation.workspace = .awaitingMenu }
        UpkeepAppDelegate.store = appStore
        _store = UpkeepState(initialValue: appStore)
    }

    var body: some Scene {
        // One main window: closing it keeps Upkeep running, and every "open"
        // path (menu bar, Dock, notification) reuses or recreates this window.
        Window("Upkeep", id: MainWindow.id) {
            ContentView()
                .environment(\.upkeepStoreReference, store)
                .environmentObject(settings)
                .environmentObject(updateViewState)
                .frame(minWidth: 760, minHeight: 500)
                .onAppear {
                    #if DEBUG
                    // Isolated visual QA; never changes the user's system appearance.
                    if UIFixture.enabled {
                        if ProcessInfo.processInfo.arguments.contains("--ui-fixture-light") {
                            NSApp.appearance = NSAppearance(named: .aqua)
                        } else if ProcessInfo.processInfo.arguments.contains("--ui-fixture-dark") {
                            NSApp.appearance = NSAppearance(named: .darkAqua)
                        }
                        if UIFixture.showsBatchReview {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { store.isShowingBatchReview = true }
                        }
                    }
                    #endif
                }
        }
        .windowToolbarStyle(.unified(showsTitle: true))
        .defaultSize(width: initialWindowSize.width, height: initialWindowSize.height)
        .commands {
            CommandGroup(replacing: .appTermination) {
                if settings.closesToMenuBar {
                    Button("Close to Menu Bar") { MenuBarController.shared.closeToMenuBar() }
                        .keyboardShortcut("q", modifiers: .command)
                    Button("Quit Upkeep Completely") { NSApp.terminate(nil) }
                        .keyboardShortcut("q", modifiers: [.command, .option])
                } else {
                    Button("Quit Upkeep") { NSApp.terminate(nil) }
                        .keyboardShortcut("q", modifiers: .command)
                }
            }
            CommandGroup(after: .appInfo) {
                Button("Check for Upkeep Updates…") {
                    Task { await SelfUpdateController.shared.check(userInitiated: true) }
                }
            }
            CommandGroup(after: .textEditing) {
                Button("Find…") { MainWindow.focusSearch() }
                    .keyboardShortcut("f", modifiers: .command)
            }
            CommandGroup(after: .sidebar) {
                Button("Show Dashboard") { store.open(.show(.dashboard)) }
                    .keyboardShortcut("d", modifiers: [.command, .shift])
                Button(settings.showMenuBarItem ? "Show Menu Bar Dashboard" : "Enable Menu Bar Dashboard") {
                    MenuBarController.shared.toggleDashboard()
                }
                .keyboardShortcut("d", modifiers: [.command, .option, .shift])
                if settings.showMenuBarItem {
                    Menu("Inspect Reading") {
                        ForEach(settings.monitorPreferences.order, id: \.self) { metric in
                            if metric.permitted(by: settings.monitorPreferences) {
                                Button(metric.title, systemImage: metric.symbol) {
                                    MenuBarController.shared.toggleDashboard(metric)
                                }
                            }
                        }
                    }
                }
                Button("Show Monitor Settings") { store.open(.show(.monitor)) }
                Button("Show Storage Explorer") { store.open(.show(.storage)) }
                Button("Show Cleaner") { store.open(.show(.cleaner)) }
                Button("Show Uninstaller") { store.open(.show(.uninstaller)) }
                Button("Hide Details") { store.clearInspectorSelection() }
                    .keyboardShortcut("i", modifiers: [.command, .control])
                    .disabled(!store.hasInspectorSelection)
            }
            CommandMenu("Updates") {
                Button("Check for Updates") {
                    Task { await store.scan() }
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(store.isScanning)

                Button("Show Updates") { store.showUpdates() }
                    .keyboardShortcut("u", modifiers: [.command, .shift])

                Menu("Filter Updates") {
                    ForEach(UpdateListFilter.allCases) { filter in
                        Button {
                            updateViewState.filter = filter
                            store.showUpdates()
                        } label: {
                            if updateViewState.filter == filter {
                                Label(filter.rawValue, systemImage: "checkmark")
                            } else {
                                Text(filter.rawValue)
                            }
                        }
                    }
                }

                Divider()

                Button("Review All Updates…") { store.showBatchReview() }
                    .keyboardShortcut("u", modifiers: [.command, .option])
                    .disabled(!store.updatePlan.hasBatchItems || store.isWorking(.unifiedBatch))
            }
        }

        Settings {
            SettingsView().environmentObject(settings)
                .environment(\.upkeepStoreReference, store)
        }
    }

    private var initialWindowSize: CGSize {
        #if DEBUG
        if UIFixture.enabled && ProcessInfo.processInfo.arguments.contains("--ui-fixture-narrow") {
            return CGSize(width: 760, height: 500)
        }
        if UIFixture.enabled, let width = ProcessInfo.processInfo.arguments
            .first(where: { $0.hasPrefix("--ui-fixture-width=") })
            .flatMap({ Double($0.dropFirst("--ui-fixture-width=".count)) }) {
            return CGSize(width: width, height: 720)
        }
        #endif
        return CGSize(width: 1180, height: 720)
    }
}

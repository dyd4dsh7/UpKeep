import AppKit
import Combine
import SwiftUI

/// Owns the menu bar item and Dock badge. Both follow store and settings
/// changes directly, so they stay current while the main window is closed.
@MainActor
final class MenuBarController: NSObject, ObservableObject, NSPopoverDelegate, NSMenuDelegate {
    enum Action {
        case open, dashboard, monitor, cleaner, storage, updates, pending(PendingUpdateTarget), review, check, settings, customize, showDock, quit
    }

    static let shared = MenuBarController()
    static let pendingUpdateLimit = 10

    struct Presentation: Equatable {
        let updateCount: Int
        let showCount: Bool
        let stackReadings: Bool
        let useSymbols: Bool
        let isVisible: Bool
        let preferences: MonitorPreferences
        let widthBudget: CGFloat
        let singleDisplay: Bool
        let state: UpdateCheckState
        let lastChecked: Date?
    }

    @Published private(set) var label: MenuBarLabel?
    private var statusItem: NSStatusItem?
    private let dashboard = NSPopover()
    private var pendingPresentation: AnyCancellable?
    private weak var store: UpkeepStore?
    private var observers = Set<AnyCancellable>()
    private var isRefreshScheduled = false
    private var windowsClosed = false
    private var appliedPresentation: Presentation?
    private var statusVisibility: AnyCancellable?
    private var widthBudget: CGFloat = 300
    private var placement: AnyCancellable?
    private weak var ink: TransferInk?
    private weak var stripView: MenuStrip?

    // Always leave room for the system controls beside the camera housing.
    // A single strip can move across displays, so use the smallest safe side.
    private static var screenBudget: CGFloat {
        NSScreen.screens.map { screen in
            if let right = screen.auxiliaryTopRightArea, right.width > 0 {
                return max(90, floor(right.width - min(265, max(154, right.width * 0.43))))
            }
            return max(90, floor(screen.frame.width * 0.38))
        }.min().map { min(420, $0) } ?? 300
    }

    func configure(store: UpkeepStore, settings: AppSettings) {
        guard self.store !== store else { return }
        pendingPresentation = nil
        dashboard.close()
        appliedPresentation = nil
        self.store = store
        windowsClosed = false
        observers.removeAll()
        // The store publishes once after each change phase; settings publish
        // before each assignment. Coalesce both into one refresh per run loop.
        store.objectWillChange
            .sink { [weak self] _ in self?.scheduleRefresh() }
            .store(in: &observers)
        settings.objectWillChange
            .sink { [weak self] _ in self?.scheduleRefresh() }
            .store(in: &observers)
        store.macMonitor.$menuValues
            .sink { [weak self] values in self?.updateLabel(values) }
            .store(in: &observers)
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.updateDockVisibility()
                self?.refreshDock(force: true)
            }
            .store(in: &observers)
        // Wait until AppKit has ordered out the closing window. A popover
        // isn't a workspace window, but Settings and minimized windows count.
        NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)
            .filter { ($0.object as? NSWindow)?.canBecomeMain == true }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.hideDockIfWindowsClosed() }
            .store(in: &observers)
        NotificationCenter.default.publisher(for: NSWindow.didBecomeMainNotification)
            .sink { [weak self] _ in self?.restoreDockForWindow() }
            .store(in: &observers)
        widthBudget = Self.screenBudget
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.recalculateWidth()
                self?.scheduleRefresh()
            }
            .store(in: &observers)
        NotificationCenter.default.publisher(for: .NSCalendarDayChanged)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.store?.macMonitor.recordHealthIfNeeded() }
            .store(in: &observers)
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.publisher(for: NSWorkspace.willSleepNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.store?.macMonitor.setSleeping(true) }
            .store(in: &observers)
        workspace.publisher(for: NSWorkspace.didWakeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.store?.macMonitor.setSleeping(false)
                self?.recalculateWidth()
            }.store(in: &observers)
        refresh()
        if store.navigation.workspace == .awaitingMenu {
            // SwiftUI needs the window to register both scene actions. An
            // explicit open during launch always wins over the menu setting.
            DispatchQueue.main.async { [weak self] in
                guard store.navigation.workspace == .awaitingMenu else { return }
                guard settings.startsInMenuBar, self?.statusItem?.isVisible == true,
                      self?.statusItem?.button != nil, let window = MainWindow.window, window.attachedSheet == nil else {
                    store.navigation.workspace = .open
                    return
                }
                window.orderOut(nil)
                store.navigation.workspace = .menuOnly
            }
        }
    }

    func restoreDockForWindow() {
        windowsClosed = false
        updateDockVisibility()
    }

    private var hasMenuBarItem: Bool {
        statusItem?.button != nil && statusItem?.isVisible == true
    }

    private var openWindows: [NSWindow] {
        NSApp.windows.filter { $0.isMiniaturized || ($0.canBecomeMain && $0.isVisible) }
    }

    private func hideDockIfWindowsClosed() {
        guard openWindows.isEmpty else { return }
        windowsClosed = true
        updateDockVisibility()
    }

    func closeToMenuBar() {
        guard store?.settings.closesToMenuBar == true else { return }
        if statusItem?.isVisible == false { statusItem?.isVisible = true }
        refresh()
        guard hasMenuBarItem else { return }
        dashboard.close()
        for window in openWindows where window.attachedSheet == nil {
            // A minimized window has no active close button for performClose.
            if window.isMiniaturized {
                if window.delegate?.windowShouldClose?(window) != false { window.close() }
            } else {
                window.performClose(nil)
            }
        }
        // Show Dock Icon can leave the app running without any windows to close.
        hideDockIfWindowsClosed()
    }

    private func scheduleRefresh() {
        guard !isRefreshScheduled else { return }
        isRefreshScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            isRefreshScheduled = false
            refresh()
        }
    }

    /// Applies the current state; unchanged state does no AppKit work.
    func refresh() {
        guard let store else { return }
        let settings = store.settings
        var preferences = settings.monitorPreferences
        if !settings.showMenuBarItem { preferences.alerts.enabled = [] }
        if !preferences.sensors { preferences.alerts.enabled.remove(.temperature) }
        let pins = settings.menuBarMetrics.filter { $0.permitted(by: preferences) }
        store.macMonitor.setMenuMetrics(settings.showMenuBarItem ? pins : [], preferences: preferences)
        let presentation = Presentation(
            updateCount: store.totalUpdateCount,
            showCount: settings.showMenuBarCount,
            stackReadings: settings.stackMenuReadings,
            useSymbols: settings.useMenuSymbols,
            isVisible: settings.showMenuBarItem,
            preferences: preferences,
            widthBudget: widthBudget,
            singleDisplay: NSScreen.screens.count == 1,
            state: store.updateCheckState,
            lastChecked: store.lastChecked
        )
        if presentation != appliedPresentation {
            appliedPresentation = presentation
            apply(presentation)
        }
        updateDockVisibility()
        refreshDock(force: false)
    }

    private func refreshDock(force: Bool) {
        guard let store else { return }
        let count = store.settings.showDockBadge ? store.totalUpdateCount : 0
        if force {
            AppBrand.applyDockPresentation(updateCount: count)
        } else {
            AppBrand.refreshDockPresentationIfNeeded(updateCount: count)
        }
    }

    private func apply(_ presentation: Presentation) {
        guard presentation.isVisible else {
            statusVisibility = nil
            placement = nil
            widthBudget = Self.screenBudget
            pendingPresentation = nil
            dashboard.close()
            if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }
            statusItem = nil
            label = nil
            return
        }

        if statusItem == nil { createStatusItem() }
        updateLabel(store?.macMonitor.menuValues ?? [])
    }

    // Finder can change the activation policy without changing the status item.
    // Never remove the Dock entry unless the menu bar offers a way back.
    private func updateDockVisibility() {
        guard let settings = store?.settings else { return }
        let canHideDock = hasMenuBarItem && (settings.startsInMenuBar || (windowsClosed && settings.closesToMenuBar))
        let policy: NSApplication.ActivationPolicy = canHideDock ? .accessory : .regular
        guard NSApp.activationPolicy() != policy, NSApp.setActivationPolicy(policy) else { return }
        if !canHideDock { refreshDock(force: true) }
    }

    private func updateLabel(_ values: [MenuBarValue]) {
        guard let button = statusItem?.button, let presentation = appliedPresentation else { return }
        let count = Self.buttonTitle(count: presentation.updateCount, showCount: presentation.showCount)
        let health = MenuBarHealth(count: presentation.updateCount, state: presentation.state,
                                   lastChecked: presentation.lastChecked)
        let label = MenuBarLabel(health: health, count: count, values: values,
                                 stack: presentation.stackReadings, symbols: presentation.useSymbols, previous: self.label,
                                 preferences: presentation.preferences, budget: presentation.widthBudget)
        // A secondary menu bar may display a snapshot with a different
        // appearance. Keep AppKit's template handling for those replicas.
        let liveStrip = presentation.singleDisplay && !label.regions.isEmpty
        let redraw = self.label?.image !== label.image || liveStrip != (stripView?.superview === button)
        let describe = self.label?.description != label.description
        guard redraw || describe else { return }
        let resized = self.label?.image.size != label.image.size
        self.label = label
        if redraw {
            if liveStrip, let bitmap = label.image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                ink?.removeFromSuperview()
                let view = stripView ?? MenuStrip()
                if view.superview !== button {
                    button.addSubview(view)
                    stripView = view
                }
                view.display(bitmap, size: label.image.size, ink: label.transferInk, on: button)
            } else {
                stripView?.removeFromSuperview()
                button.image = label.image
                displayTransferInk(label.transferInk, on: button)
            }
        }
        if resized && dashboard.isShown {
            // The status item's trailing edge stays put as the user adds
            // pins. Keep the editor anchored to that side after layout.
            DispatchQueue.main.async { [weak self, weak button] in
                guard let self, let button, dashboard.isShown else { return }
                dashboard.positioningRect = NSRect(x: max(button.bounds.midX, button.bounds.maxX - 16),
                                                   y: 0, width: 1, height: button.bounds.height)
            }
        }
        if describe {
            let hint = values.isEmpty ? "Click for Mac Dashboard." : "Click a reading for details."
            button.toolTip = "\(label.description)\n\(hint) Right-click for updates and settings."
            button.setAccessibilityLabel(label.description)
        }
    }

    private func displayTransferInk(_ overlay: NSImage?, on button: NSStatusBarButton) {
        guard let overlay else { ink?.removeFromSuperview(); return }
        let view = ink ?? TransferInk()
        if view.superview !== button {
            view.translatesAutoresizingMaskIntoConstraints = false
            view.setAccessibilityElement(false)
            button.addSubview(view)
            NSLayoutConstraint.activate([view.centerXAnchor.constraint(equalTo: button.centerXAnchor),
                                         view.centerYAnchor.constraint(equalTo: button.centerYAnchor)])
            ink = view
        }
        view.image = overlay
    }

    /// Icon only at zero, so the item never reads " 0".
    nonisolated static func buttonTitle(count: Int, showCount: Bool) -> String {
        showCount && count > 0 ? " \(count)" : ""
    }

    // Only measure our own item. Its trailing edge reflects other items
    // occupying the space to the right, without inspecting other apps.
    private func recalculateWidth() {
        var budget = Self.screenBudget
        if let window = statusItem?.button?.window, let screen = window.screen,
           !window.frame.isEmpty, screen.frame.intersects(window.frame),
           window.frame.maxY >= screen.frame.maxY - NSStatusBar.system.thickness {
            let leading = screen.auxiliaryTopRightArea?.minX ?? screen.frame.midX
            let room = window.frame.maxX - leading
            if room > 0 { budget = min(budget, max(90, floor(room - 32))) }
        }
        if budget != widthBudget { widthBudget = budget; scheduleRefresh() }
    }

    private func createStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.imagePosition = .imageOnly
        item.button?.imageScaling = .scaleNone
        item.button?.target = self
        item.button?.action = #selector(statusItemClicked)
        item.button?.setAccessibilityHelp("Show Mac Dashboard. Right-click for updates and settings.")
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        statusItem = item
        if let window = item.button?.window {
            let center = NotificationCenter.default
            placement = center.publisher(for: NSWindow.didMoveNotification, object: window)
                .merge(with: center.publisher(for: NSWindow.didChangeScreenNotification, object: window))
                .debounce(for: .milliseconds(180), scheduler: DispatchQueue.main)
                .sink { [weak self] _ in self?.recalculateWidth() }
            DispatchQueue.main.async { [weak self] in self?.recalculateWidth() }
        }
        statusVisibility = item.publisher(for: \.isVisible, options: [.new])
            .receive(on: DispatchQueue.main)
            .sink { [weak self] visible in
                guard let self else { return }
                if !visible { dashboard.close() }
                updateDockVisibility()
            }
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            showActions()
        } else {
            let metric = label?.hit(event, on: sender)
            toggleDashboard(metric)
        }
    }

    /// The View menu also offers an explicit opt-in when the icon is hidden.
    func toggleDashboard(_ detail: MenuBarMetric? = nil, customize: Bool = false) {
        guard let store else { return }
        if dashboard.isShown {
            dashboard.performClose(nil)
            return
        }
        if statusItem?.isVisible == false { statusItem?.isVisible = true }
        if !store.settings.showMenuBarItem {
            store.settings.showMenuBarItem = true
        }
        refresh()
        guard let window = statusItem?.button?.window else { return }
        if !window.frame.isEmpty, window.screen != nil {
            showDashboardPopover(detail, customize: customize)
            return
        }
        // The first resize can leave the new button below the display. Wait
        // for the window server to place it before presenting the popover.
        let center = NotificationCenter.default
        pendingPresentation = center.publisher(for: NSWindow.didResizeNotification, object: window)
            .merge(with: center.publisher(for: NSWindow.didMoveNotification, object: window),
                   center.publisher(for: NSWindow.didChangeScreenNotification, object: window))
            .receive(on: DispatchQueue.main)
            .filter { [weak window] _ in window?.frame.isEmpty == false && window?.screen != nil }
            .first()
            .timeout(.seconds(1), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in self?.showDashboardPopover(detail, customize: customize) }
    }

    private func showDashboardPopover(_ detail: MenuBarMetric?, customize: Bool) {
        pendingPresentation = nil
        guard let button = statusItem?.button, let store, !dashboard.isShown else { return }
        let screenHeight = button.window?.screen?.visibleFrame.height ?? 720
        let view = MenuBarDashboard(store: store, monitor: store.macMonitor, settings: store.settings,
                                    maxHeight: max(300, screenHeight - 48),
                                    menuDelegate: self, customizing: customize, detail: detail) { [weak self] in self?.perform($0) }
        dashboard.behavior = .transient
        dashboard.appearance = NSApp.effectiveAppearance
        dashboard.delegate = self
        dashboard.contentViewController = NSHostingController(rootView: view)
        // Anchor to the clicked value rather than following a resizing title.
        let offset = detail.flatMap { label?.center(of: $0) }.map { button.bounds.midX - (label?.image.size.width ?? 0) / 2 + $0 }
        let glyph = NSRect(x: offset ?? min(16, button.bounds.midX), y: 0, width: 1, height: button.bounds.height)
        dashboard.show(relativeTo: glyph, of: button, preferredEdge: .minY)
    }

    func popoverWillShow(_ notification: Notification) {
        statusItem?.button?.highlight(true)
        store?.macMonitor.setMenuOpen(true)
    }

    func popoverDidShow(_ notification: Notification) {
        dashboard.contentViewController?.view.window?.makeKey()
    }

    func popoverDidClose(_ notification: Notification) {
        statusItem?.button?.highlight(false)
        store?.macMonitor.setMenuOpen(false)
        dashboard.contentViewController = nil
    }

    private func showActions() {
        guard let button = statusItem?.button else { return }
        dashboard.close()
        let menu = NSMenu()
        appendActions(to: menu)
        let edge = button.isFlipped ? button.bounds.maxY : button.bounds.minY
        menu.popUp(positioning: nil, at: NSPoint(x: button.bounds.minX, y: edge), in: button)
    }

    // NSPopUpButton uses the first item as its face. Keep it while updating
    // the commands at the instant the user opens the pull-down.
    func menuNeedsUpdate(_ menu: NSMenu) {
        while menu.numberOfItems > 1 { menu.removeItem(at: menu.numberOfItems - 1) }
        appendActions(to: menu)
    }

    private func appendActions(to menu: NSMenu) {
        guard let store else { return }
        menu.autoenablesItems = false
        @discardableResult
        func add(_ title: String, _ action: Action? = nil, key: String = "") -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action == nil ? nil : #selector(runCommand(_:)), keyEquivalent: key)
            item.target = self
            item.representedObject = action
            item.isEnabled = action != nil
            menu.addItem(item)
            return item
        }

        let health = MenuBarHealth(count: store.totalUpdateCount, state: store.updateCheckState,
                                   lastChecked: store.lastChecked)
        add(health.summary)
        if let lastChecked = store.lastChecked {
            add("Last checked \(lastChecked.formatted(date: .abbreviated, time: .shortened))")
        }

        let pending = store.pendingUpdateSummaries(limit: Self.pendingUpdateLimit)
        if !pending.isEmpty {
            menu.addItem(.separator())
            menu.addItem(.sectionHeader(title: "Pending Updates"))
            for update in pending {
                let entry = add(update.name, .pending(update.target))
                entry.toolTip = "Show \(update.name) in Upkeep"
                if #available(macOS 14.4, *) {
                    entry.subtitle = update.versionText
                } else {
                    entry.title = "\(update.name)  \(update.versionText)"
                }
            }
            let more = store.totalUpdateCount - pending.count
            if more > 0 { add("\(more.formatted()) More…", .updates) }
        }
        if store.updatePlan.hasBatchItems {
            menu.addItem(.separator())
            add("Update All Recommended…", .review).isEnabled = !store.isWorking(.unifiedBatch)
        }
        menu.addItem(.separator())
        add("Open Upkeep", .open)
        add("Show Dashboard", .dashboard)
        add("Customize Menu Bar…", .customize)
        add("Monitor Settings…", .monitor)
        add("Show Storage Explorer", .storage)
        let checking = store.updateCheckState == .checking
        add(checking ? "Checking for Updates…" : "Check for Updates", .check).isEnabled = !checking
        menu.addItem(.separator())
        if NSApp.activationPolicy() == .accessory { add("Show Dock Icon", .showDock) }
        add("Settings…", .settings, key: ",")
        menu.addItem(.separator())
        if store.settings.closesToMenuBar {
            add("Quit Upkeep Completely", .quit, key: "q").keyEquivalentModifierMask = [.command, .option]
        } else {
            add("Quit Upkeep", .quit, key: "q")
        }
    }

    @objc private func runCommand(_ sender: NSMenuItem) {
        if let action = sender.representedObject as? Action { perform(action) }
    }

    private func perform(_ action: Action) {
        guard let store else { return }
        dashboard.close()
        switch action {
        case .open: store.openMainWindow()
        case .dashboard: store.open(.show(.dashboard))
        case .monitor: store.open(.show(.monitor))
        case .cleaner: store.open(.show(.cleaner))
        case .storage: store.open(.show(.storage))
        case .updates: store.showUpdates()
        case .pending(let target): store.revealPendingUpdate(target)
        case .review: store.showBatchReview()
        case .check: Task { await store.scan() }
        case .customize:
            DispatchQueue.main.async { [weak self] in self?.toggleDashboard(customize: true) }
        case .showDock:
            if store.settings.monitorPreferences.menuOnly { store.settings.monitorPreferences.menuOnly = false }
            restoreDockForWindow()
        case .settings:
            restoreDockForWindow()
            NSApp.activate()
            MainWindow.settingsAction?()
        case .quit: NSApp.terminate(nil)
        }
    }
}

private final class TransferInk: NSImageView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Keep the status button responsible for sizing, clicks and accessibility.
/// Only the mask changes when a reading changes within its reserved width.
private final class MenuStrip: NSView {
    private let glyphs = CALayer()

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateTint()
    }

    private func updateTint() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.labelColor.cgColor
        }
    }

    func display(_ bitmap: CGImage, size: NSSize, ink: NSImage?, on button: NSStatusBarButton) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if frame.size != size {
            button.image = NSImage(size: size)
            setAccessibilityElement(false)
            wantsLayer = true
            frame = NSRect(x: button.bounds.midX - size.width / 2, y: button.bounds.midY - size.height / 2,
                           width: size.width, height: size.height)
            autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin, .maxYMargin]
            glyphs.frame = bounds
            glyphs.contentsScale = CGFloat(bitmap.width) / size.width
            layer?.mask = glyphs
            updateTint()
        }
        glyphs.contents = bitmap
        layer?.contents = ink?.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }
}

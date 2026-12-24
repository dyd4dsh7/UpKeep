import SwiftUI
import UserNotifications

/// Shared by Settings, the window and the menu. The preview uses the same
/// template image (including overflow) that AppKit puts on the screen.
struct MenuBarOptions: View {
    private enum Section: String, CaseIterable { case readings = "Readings", layout = "Layout", sources = "Sources", alerts = "Alerts" }

    @ObservedObject var settings: AppSettings
    var workspace = false
    var suspended = false
    var history: BatteryHealthHistory? = nil
    var inspect: ((MenuBarMetric) -> Void)? = nil
    let done: () -> Void
    @Environment(\.colorScheme) private var scheme
    @UpkeepState private var section = Section.readings
    @UpkeepState private var choices: ([MacReading.Connection], [MacReading.Drive]) = ([], [])
    @UpkeepState private var notificationStatus: UNAuthorizationStatus?
    @UpkeepState private var requesting = false
    @GestureState private var drag: (metric: MenuBarMetric, position: CGFloat)?
    @UpkeepState private var formatting: MenuBarMetric?
    @UpkeepState private var wide = false
    @UpkeepState private var display = MonitorPreviewState()
    private var rowHeight: CGFloat { workspace ? 39 : 31 }
    @Environment(\.scenePhase) private var scenePhase

    private var options: MonitorPreferences { settings.monitorPreferences }
    private var showIcon: Binding<Bool> {
        Binding(get: { !options.hideUpdateIcon }, set: { settings.monitorPreferences.hideUpdateIcon = !$0 })
    }

    var body: some View {
        // Keep the selected tab, without the controls or live subscription.
        if !suspended {
            editor.onReceive(MenuBarController.shared.$label) { display.update($0) }
        }
    }

    @ViewBuilder private var editor: some View {
        if workspace {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label("Menu bar", systemImage: "menubar.rectangle").font(.headline)
                        Spacer()
                        if let previous = settings.previousMonitorLayout {
                            Button("Restore Previous") { settings.useMonitorLayout(previous) }
                                .buttonStyle(.link).help("Swap the current and previous layouts")
                        }
                        Button("Dashboard", action: done).controlSize(.small)
                    }
                    if settings.showMenuBarItem { preview }
                    else { note("The menu bar is off. Edit your layout here, then turn it on to see live readings.") }
                }
                .padding(16).upkeepSurface()
                tabs
                VStack(alignment: .leading, spacing: 16) {
                    switch section {
                    case .readings: readings
                    case .layout: layout
                    case .sources: sources
                    case .alerts: alerts
                    }
                }
                .padding(16).upkeepSurface()
                if section == .sources, let history {
                    BatteryHistoryView(history: history, settings: settings)
                        .padding(16).upkeepSurface()
                }
                if section == .layout {
                    MonitorLayoutsView(settings: settings).padding(16).upkeepSurface()
                }
            }
            .onGeometryChange(for: Bool.self) { $0.size.width > 768 } action: { wide = $0 }
            .onAppear { updateVisibility(MainWindow.window) }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)
                .merge(with: NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification),
                       NotificationCenter.default.publisher(for: NSWindow.willCloseNotification))) { change in
                guard let window = change.object as? NSWindow, window.identifier?.rawValue == MainWindow.id else { return }
                if change.name == NSWindow.willCloseNotification { display.visible = false }
                else { updateVisibility(window) }
            }
        } else { compactOptions }
    }

    private func updateVisibility(_ window: NSWindow?) {
        guard let window else { return }
        display.visible = window.occlusionState.contains(.visible)
        if display.visible { display.update(MenuBarController.shared.label) }
    }

    private var tabs: some View {
        Picker("Customize", selection: $section) {
            ForEach(Section.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }.labelsHidden().pickerStyle(.segmented).frame(maxWidth: .infinity)
    }

    private var compactOptions: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Menu bar monitor").font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Done", action: done)
                    .buttonStyle(.borderedProminent)
                    .tint(UpkeepPalette.blue)
                    .keyboardShortcut(.defaultAction)
            }
            if !settings.showMenuBarItem {
                option("Show Upkeep in the menu bar", isOn: $settings.showMenuBarItem)
                note("Pins and monitor alerts are paused. Source settings still apply to the Dashboard.")
            } else { preview }
            tabs
            Group {
                switch section {
                case .readings: readings
                case .layout: layout
                case .sources: sources
                case .alerts: alerts
                }
            }
            .controlSize(.small)
            .font(.callout)
        }
        .padding(14)
        .frame(width: 368)
        .labelStyle(.titleAndIcon)
        .fixedSize(horizontal: false, vertical: true)
        .upkeepWorkspaceAppearance()
    }

    private var preview: some View {
        MonitorPreview(display: display, workspace: workspace, order: options.order, inspect: inspect)
    }

    private var readings: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Button(settings.showMenuBarItem ? "Essentials" : "Enable Essentials", action: essentials)
                    .buttonStyle(.borderedProminent).tint(UpkeepPalette.blue)
                    .help("Pin six essentials without changing your reading styles")
                if workspace && wide {
                    Button("Mini Columns") { settings.applyMonitorPreset(MonitorPreferences.essentials, mini: true) }
                        .help("Compact CPU, GPU, memory, disk, network and battery")
                }
                Menu("More presets") {
                    Button("Mini Columns") { settings.applyMonitorPreset(MonitorPreferences.essentials, mini: true) }
                    if let previous = settings.previousMonitorLayout {
                        Button("Restore Previous") { settings.useMonitorLayout(previous) }
                    }
                    ForEach(MonitorSlot.allCases, id: \.self) { slot in
                        if let saved = settings.monitorLayouts[slot] {
                            Button("Use saved " + slot.rawValue) { settings.useMonitorLayout(saved) }
                        }
                    }
                    Divider()
                    preset("Basics", [.cpu, .memory])
                    preset("Laptop", [.cpu, .memory, .battery, .storage])
                    preset("Activity", [.cpu, .memory, .network, .disk])
                    Divider()
                    preset("All readings", Set(options.order.filter { $0.permitted(by: options) }))
                    preset("Icon only", [])
                    Divider()
                    Button("Reset Order") { settings.monitorPreferences.order = MenuBarMetric.allCases }
                }.fixedSize()
                Spacer()
                Text("\(settings.menuBarMetrics.count) pinned").monospacedDigit().foregroundStyle(.secondary)
            }
            if workspace {
                HStack {
                    Text("Reading")
                    Spacer()
                    if wide {
                        Text("Live value").frame(width: 120, alignment: .trailing).padding(.trailing, 14)
                        Text("Label").frame(width: 92)
                        Text("Text size").frame(width: 96)
                    }
                    Text("Style").frame(width: 94)
                    Text("Edit").frame(width: 32)
                }.padding(.horizontal, 8).foregroundStyle(.secondary).font(.caption.weight(.medium))
                readingRows
            } else {
                ScrollView { readingRows.padding(.trailing, 8) }
                    .frame(height: rowHeight * 8).scrollIndicators(.visible)
            }
            note("Drag a handle or right-click a reading to move it. Click a menu reading for details. K means KB/s and M means MB/s.")
        }
    }

    private var readingRows: some View {
        let order = options.order
        let index = formatting.flatMap { order.firstIndex(of: $0) } ?? 0
        let anchor = UnitPoint(x: workspace ? 0.98 : 0.95, y: (CGFloat(index) + 0.5) / CGFloat(max(1, order.count)))
        return LazyVStack(spacing: 0) {
            ForEach(order, id: \.self) { metric in row(metric) }
        }
        .coordinateSpace(name: "readingRows")
        // The rows have equal heights. Share one editor anchored to the
        // selected row instead of retaining a popover for every reading.
        .popover(isPresented: Binding(get: { formatting != nil }, set: { if !$0 { formatting = nil } }),
                 attachmentAnchor: .point(anchor)) {
            if let formatting { MonitorFormatEditor(settings: settings, metric: formatting) }
        }
    }

    private func essentials() {
        var layout = MonitorLayout(settings)
        let pins = MonitorPreferences.essentials
        layout.pins = Set(pins)
        layout.order = pins + layout.order.filter { !pins.contains($0) }
        layout.usedPercent = true
        layout.hideIcon = true
        settings.useMonitorLayout(layout)
        if !settings.showMenuBarItem { settings.showMenuBarItem = true }
    }

    private func preset(_ name: String, _ metrics: Set<MenuBarMetric>) -> some View {
        Button(name) { settings.applyMonitorPreset(Array(metrics)) }
    }

    private func move(_ metric: MenuBarMetric, to target: MenuBarMetric) {
        guard metric != target, let origin = options.order.firstIndex(of: metric),
              let destination = options.order.firstIndex(of: target) else { return }
        var order = options.order
        order.remove(at: origin)
        order.insert(metric, at: destination)
        settings.monitorPreferences.order = order
    }

    private func shift(_ metric: MenuBarMetric, by offset: Int) {
        guard let i = options.order.firstIndex(of: metric), options.order.indices.contains(i + offset) else { return }
        move(metric, to: options.order[i + offset])
    }

    private func target(at y: CGFloat) -> MenuBarMetric {
        options.order[min(options.order.count - 1, max(0, Int(y / rowHeight)))]
    }

    // Use a local drag so reordering inside a transient status popover
    // never starts an inter-app pasteboard session or dismisses the menu.
    private func reorder(_ metric: MenuBarMetric) -> some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .named("readingRows"))
            .updating($drag) { value, drag, _ in drag = (metric, value.location.y) }
            .onEnded { value in move(metric, to: target(at: value.location.y)) }
    }

    private func row(_ metric: MenuBarMetric) -> some View {
        let pinned = settings.menuBarMetrics.contains(metric)
        let locked = !metric.permitted(by: options)
        let dropTarget = drag.map { target(at: $0.position) == metric } ?? false
        return HStack(spacing: 9) {
            Image(systemName: "line.3.horizontal").foregroundStyle(.secondary)
                .frame(width: 19, height: 26).contentShape(Rectangle())
                .highPriorityGesture(reorder(metric))
                .help("Drag to reorder \(metric.title)")
            if workspace {
                Image(systemName: metric.symbol).frame(width: 20)
                    .foregroundStyle(pinned ? UpkeepPalette.accent(in: scheme) : Color.secondary).accessibilityHidden(true)
            }
            Toggle(metric.title, isOn: Binding(get: { pinned }, set: { on in
                if on { settings.menuBarMetrics.insert(metric) } else { settings.menuBarMetrics.remove(metric) }
            })).toggleStyle(.checkbox).disabled(locked)
            Spacer(minLength: 2)
            if locked {
                Button("Enable in Sources") { section = .sources }.buttonStyle(.link)
            } else {
                if wide {
                    if pinned { MonitorLiveValue(display: display, metric: metric) }
                    else { Color.clear.frame(width: 134, height: 1) }
                    formatFields(metric)
                }
                MonitorStylePicker(settings: settings, metric: metric)
                    .frame(width: workspace ? 94 : 79).disabled(!pinned)
                Button { formatting = metric } label: {
                    Image(systemName: "slider.horizontal.3").frame(width: workspace ? 25 : 16)
                }
                .buttonStyle(.borderless).help("Format \(metric.title)").accessibilityLabel("Format \(metric.title)")
            }
        }
        .padding(.horizontal, 6)
        .frame(height: rowHeight - 2)
        .background(pinned ? UpkeepPalette.blue.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .overlay {
            if dropTarget { RoundedRectangle(cornerRadius: 6).strokeBorder(UpkeepPalette.blue, lineWidth: 1.5) }
        }
        .opacity(drag?.metric == metric ? 0.55 : 1)
        .padding(.vertical, 1)
        .contentShape(Rectangle())
        .contextMenu {
            Button("Move Up") { shift(metric, by: -1) }.disabled(metric == options.order.first)
            Button("Move Down") { shift(metric, by: 1) }.disabled(metric == options.order.last)
            Divider()
            Button("Move to Top") { if let first = options.order.first { move(metric, to: first) } }
            Button("Move to Bottom") { if let last = options.order.last { move(metric, to: last) } }
        }
        .accessibilityAction(named: "Move Up") { shift(metric, by: -1) }
        .accessibilityAction(named: "Move Down") { shift(metric, by: 1) }
    }

    @ViewBuilder private func formatFields(_ metric: MenuBarMetric) -> some View {
        let format = $settings.monitorPreferences.design[metric]
        MonitorLabelField(label: "\(metric.title) label",
                          placeholder: metric == .storage && !options.sources.usedPercent ? "Free" : metric.shortName,
                          title: format.title)
            .padding(.horizontal, 6)
            .frame(width: 92, height: 22)
            .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 6))
        MonitorReadingPicker(label: "\(metric.title) text size", choices: .textSize, selection: Binding(
            get: { format.wrappedValue.size.rawValue },
            set: { value in
                if let size = MenuAppearance.FontSize(rawValue: value) { format.wrappedValue.size = size }
            }
        )).frame(width: 96)
    }

    private var layout: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Text("Spacing")
                Spacer(minLength: 5)
                Picker("Spacing", selection: $settings.monitorPreferences.spacing) {
                    ForEach(MonitorPreferences.Spacing.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).labelsHidden().frame(width: 204)
            }
            HStack {
                Text("Maximum width")
                Spacer(minLength: 5)
                Picker("Maximum width", selection: $settings.monitorPreferences.limit) {
                    ForEach(MonitorPreferences.widths, id: \.self) { Text($0 == 0 ? "Automatic" : "\($0) pt").tag($0) }
                }.labelsHidden().frame(width: 120)
            }
            option("Compact before hiding readings", isOn: $settings.monitorPreferences.design.compress)
            option("Colour download and upload arrows", isOn: $settings.monitorPreferences.design.colorTransfers)
            option("Stack readings in two rows", isOn: $settings.stackMenuReadings)
            option("Use symbols for shorter labels", isOn: $settings.useMenuSymbols)
            Divider()
            option("Show Upkeep icon", isOn: showIcon)
            option("Show update count", isOn: $settings.showMenuBarCount).disabled(options.hideUpdateIcon)
            option("Compact dashboard", isOn: $settings.compactMenuDashboard)
            option("Menu bar only · hide Dock icon", isOn: $settings.monitorPreferences.menuOnly)
                .disabled(!settings.showMenuBarItem)
            note("Right-click the menu bar for updates, Settings or Show Dock Icon. If no readings fit, Upkeep keeps a menu button.")
        }
    }

    private var sources: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Text("Network")
                Spacer(minLength: 5)
                Picker("Network", selection: $settings.monitorPreferences.sources.network) {
                    Text("Primary connection").tag("primary")
                    Text("All Wi-Fi & Ethernet").tag("all")
                    ForEach(choices.0) { Text($0.title).tag($0.id) }
                    let id = options.sources.network
                    if id != "all" && id != "primary" && !choices.0.contains(where: { $0.id == id }) {
                        Text("\(id) · unavailable").tag(id)
                    }
                }.labelsHidden().frame(width: 195, alignment: .trailing)
            }
            HStack {
                Text("Disk space")
                Spacer(minLength: 5)
                Picker("Disk space", selection: $settings.monitorPreferences.sources.volumeID) {
                    Text("Startup disk").tag(nil as String?)
                    ForEach(choices.1) { Text($0.name).tag(Optional($0.id)) }
                    if let id = options.sources.volumeID, !choices.1.contains(where: { $0.id == id }) {
                        Text("Disconnected drive").tag(Optional(id))
                    }
                }.labelsHidden().frame(width: 195, alignment: .trailing)
            }
            HStack {
                Text("Disk reading")
                Spacer(minLength: 5)
                Picker("Disk reading", selection: $settings.monitorPreferences.sources.usedPercent) {
                    Text("Free space").tag(false)
                    Text("Used %").tag(true)
                }.pickerStyle(.segmented).labelsHidden().frame(width: 195, alignment: .trailing)
            }
            Divider()
            option("Adaptive refresh", isOn: $settings.monitorPreferences.adaptive)
            if !options.adaptive {
                HStack {
                    Text("Background")
                    Spacer(minLength: 5)
                    Picker("Background refresh", selection: $settings.monitorPreferences.seconds) {
                        ForEach(MonitorPreferences.intervals, id: \.self) { Text("\($0)s").tag($0) }
                    }.pickerStyle(.segmented).labelsHidden().frame(width: 195, alignment: .trailing)
                }
                option("Save energy on battery", isOn: $settings.monitorPreferences.saveEnergy)
            }
            note(options.adaptive ? "Background readings refresh every second on power and every 5 seconds on battery or in Low Power Mode." : "Energy saving waits at least 5 seconds on battery or in Low Power Mode.")
            option("Keep 24 hours of trends in memory", isOn: Binding(
                get: { options.keepsHistory }, set: { settings.monitorPreferences.longHistory = $0 }
            ))
            Divider()
            option("Read temperature and fan sensors", isOn: Binding(get: { options.sensors }, set: { enabled in
                var next = options
                next.sensors = enabled
                if !enabled {
                    next.alerts.enabled.remove(.temperature)
                    settings.menuBarMetrics = settings.menuBarMetrics.filter { !$0.sensor }
                }
                settings.monitorPreferences = next
            }))
            option("Bluetooth accessory batteries", isOn: Binding(
                get: { options.readsAccessories }, set: { on in
                    if !on { settings.menuBarMetrics.remove(.accessories) }
                    settings.monitorPreferences.accessoryBatteries = on
                }
            ))
            option("Save daily battery health", isOn: Binding(
                get: { options.recordsHealth }, set: { settings.monitorPreferences.trackBatteryHealth = $0 }
            ))
            note("Sensors and accessory batteries depend on hardware. Daily history saves up to 365 battery readings on this Mac, even with the menu bar off. Turning off recording keeps past entries.")
        }
        .task { choices = await MacSources.choices() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)
            .merge(with: NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification))) { _ in
            Task { choices = await MacSources.choices() }
        }
    }

    private var alerts: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text("Monitor alerts").font(.headline)
            note("Send a local notification after 20 seconds above the limit, or below the free-space limit on the selected disk. Alerts wait for recovery and at least 15 minutes before repeating.")
            ForEach(MonitorAlerts.Rule.allCases, id: \.self) { rule in
                let locked = rule == .temperature && !options.sensors
                let enabled = options.alerts.enabled.contains(rule)
                HStack {
                    Toggle(rule.rawValue, isOn: Binding(get: { enabled }, set: { on in
                        if on { settings.monitorPreferences.alerts.enabled.insert(rule) }
                        else { settings.monitorPreferences.alerts.enabled.remove(rule) }
                    }))
                    .toggleStyle(.checkbox)
                    .disabled(locked || (!enabled && notificationStatus != .authorized && notificationStatus != .provisional))
                    Spacer()
                    if locked {
                        Button("Enable in Sources") { section = .sources }.buttonStyle(.link)
                    } else {
                        Stepper("\(options.alerts[rule])\(rule.unit)", value: Binding(
                            get: { options.alerts[rule] }, set: { settings.monitorPreferences.alerts[rule] = $0 }
                        ), in: rule.range)
                        .monospacedDigit().accessibilityLabel("\(rule.rawValue) threshold")
                    }
                }
            }
            Divider()
            if notificationStatus == .denied {
                note("Notifications are off for Upkeep. Allow them in System Settings to receive monitor alerts.")
                Button("Open Notifications Settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.notifications") {
                        NSWorkspace.shared.open(url)
                    }
                }
            } else if notificationStatus == .notDetermined {
                Button("Allow Notifications…") {
                    requesting = true
                    Task {
                        notificationStatus = await NotificationAuthorization.request()
                        requesting = false
                    }
                }.disabled(requesting)
            } else if notificationStatus != nil {
                note("Alerts are independent of app update notifications. Hiding the menu bar item pauses all monitor alerts.")
            }
        }
        .task(id: scenePhase) {
            if Bundle.main.bundleIdentifier != nil { notificationStatus = await NotificationAuthorization.status() }
        }
    }

    private func option(_ title: String, isOn: Binding<Bool>) -> some View {
        HStack {
            Text(title)
            Spacer(minLength: 6)
            Toggle(title, isOn: isOn).labelsHidden().toggleStyle(.switch)
        }
    }

    private func note(_ value: String) -> some View {
        Text(value).font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// The inline label shares the format editor's length and character limits.
/// Keep marked text intact while an input method is composing a character.
private struct MonitorLabelField: NSViewRepresentable {
    let label: String
    let placeholder: String
    @Binding var title: String

    final class Field: NSTextField, NSTextFieldDelegate {
        var title: Binding<String>?

        func controlTextDidChange(_ notification: Notification) {
            guard (currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
            commitTitle()
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            commitTitle()
        }

        private func commitTitle() {
            let value = MenuAppearance.Format.shortTitle(stringValue)
            if value != stringValue { stringValue = value }
            if value != title?.wrappedValue { title?.wrappedValue = value }
        }
    }

    func makeNSView(context: Context) -> Field {
        let field = Field()
        field.delegate = field
        field.controlSize = .small
        field.font = .systemFont(ofSize: NSFont.systemFontSize(for: .small))
        // An AppKit bezel creates a separate hosting view on newer systems.
        field.isBezeled = false
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .exterior
        field.usesSingleLineMode = true
        field.lineBreakMode = .byTruncatingTail
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateNSView(_ field: Field, context: Context) {
        field.title = $title
        field.setAccessibilityLabel(label)
        field.placeholderString = placeholder
        field.isEnabled = context.environment.isEnabled
        if field.stringValue != title, (field.currentEditor() as? NSTextView)?.hasMarkedText() != true {
            field.stringValue = title
        }
    }
}

/// Reuse a single native menu for each field instead of building SwiftUI
/// option views across every row of the readings editor.
private struct MonitorReadingPicker: NSViewRepresentable {
    enum Choices: Equatable { case textSize, style(charts: Bool) }

    let label: String
    let choices: Choices
    @Binding var selection: String

    @MainActor
    final class Coordinator: NSObject {
        var choices: Choices?
        var selection: Binding<String>

        init(_ selection: Binding<String>) { self.selection = selection }

        @objc func choose(_ button: NSPopUpButton) {
            guard let title = button.titleOfSelectedItem, title != selection.wrappedValue else { return }
            selection.wrappedValue = title
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator($selection) }

    func makeNSView(context: Context) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: false)
        // Keep native menus, keyboard navigation and accessibility without
        // a separate hosted bezel for every size and style control.
        button.isBordered = false
        button.target = context.coordinator
        button.action = #selector(Coordinator.choose(_:))
        button.setContentHuggingPriority(.defaultLow, for: .horizontal)
        button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return button
    }

    func updateNSView(_ button: NSPopUpButton, context: Context) {
        context.coordinator.selection = $selection
        if context.coordinator.choices != choices {
            context.coordinator.choices = choices
            button.removeAllItems()
            switch choices {
            case .textSize:
                button.addItems(withTitles: MenuAppearance.FontSize.allCases.map(\.rawValue))
            case .style(let charts):
                button.addItems(withTitles: [MonitorPreferences.Style.standard.rawValue, MonitorPreferences.Style.mini.rawValue])
                if charts {
                    button.menu?.addItem(.separator())
                    button.addItems(withTitles: MenuAppearance.Graph.allCases.map(\.rawValue))
                }
            }
        }
        button.controlSize = context.environment.controlSize == .small ? .small : .regular
        button.isEnabled = context.environment.isEnabled
        button.setAccessibilityLabel(label)
        if button.titleOfSelectedItem != selection { button.selectItem(withTitle: selection) }
    }
}

struct MonitorStylePicker: View {
    @ObservedObject var settings: AppSettings
    let metric: MenuBarMetric

    var body: some View {
        MonitorReadingPicker(label: "\(metric.title) style", choices: .style(charts: metric.supportsChart),
                             selection: styleBinding(metric))
    }

    private func styleBinding(_ metric: MenuBarMetric) -> Binding<String> {
        Binding(get: {
            let options = settings.monitorPreferences
            let style = options.styles[metric] ?? .standard
            return style == .chart ? options.design[metric].graph.rawValue : style.rawValue
        }, set: { choice in
            var next = settings.monitorPreferences
            if let graph = MenuAppearance.Graph(rawValue: choice) {
                next.styles[metric] = .chart
                next.design[metric].graph = graph
            } else {
                next.styles[metric] = MonitorPreferences.Style(rawValue: choice)
            }
            settings.monitorPreferences = next
        })
    }
}

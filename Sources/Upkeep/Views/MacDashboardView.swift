import AppKit
import SwiftUI

struct MacDashboardView: View {
    @UpkeepStoreReference private var store
    let monitor: MacMonitor
    @EnvironmentObject private var settings: AppSettings
    @AppStorage("dashboardSeconds") private var seconds = 2
    @UpkeepState private var duration: TimeInterval = 60
    @UpkeepState private var inspection: Date?
    @UpkeepState private var paused = false
    @UpkeepState private var visible = false
    @UpkeepState private var compactHeader = false
    @UpkeepState private var showingBackups = false
    @UpkeepState private var showingMenuOptions = false
    @UpkeepState private var showingApps = false
    @UpkeepState private var detail: MenuBarMetric?
    @UpkeepState private var appOrder = AppActivity.Order.cpu

    private var interval: Int? {
        paused || !visible ? nil : ([1, 2, 5].contains(seconds) ? seconds : 2)
    }

    private var readings: [MacReading] { monitor.samples(duration: duration) }

    var body: some View {
        // Preserve the time range and pause choice while dropping the charts.
        if store.navigation.workspace == .open { dashboard }
    }

    private var dashboard: some View {
        let samples = readings
        return VStack(spacing: 0) {
            WorkspaceSummary(title: "Mac Dashboard", detail: Self.macDescription,
                             systemImage: SidebarDestination.dashboard.headerSystemImage) {
                if compactHeader { controls.labelStyle(.iconOnly) } else { controls }
            }
            .onGeometryChange(for: Bool.self) { $0.size.width < 640 } action: { compactHeader = $0 }
            GeometryReader { geometry in
                let row = geometry.size.width >= 680
                    ? AnyLayout(HStackLayout(alignment: .top, spacing: 14))
                    : AnyLayout(VStackLayout(spacing: 14))
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            VStack(alignment: .leading, spacing: 4) {
                                timeline
                                if duration > 300, let first = samples.first {
                                    HistoryCaption(duration: duration, first: first.date)
                                }
                            }
                            HardwareReadings(monitor: monitor, interval: interval, sensors: settings.monitorPreferences.sensors,
                                             accessories: settings.monitorPreferences.readsAccessories, selection: $detail)
                            if !monitor.readings.isEmpty {
                                ActivityInsightsView(readings: monitor.readings, limits: settings.monitorPreferences.alerts) { action in
                                    switch action {
                                    case .cleaner: store.selection = .cleaner
                                    case .storage: store.selection = .storage
                                    case .graphics: detail = .gpu
                                    case .cpu, .memory, .energy:
                                        showApps(action == .energy ? .energy : action == .memory ? .memory : .cpu, proxy)
                                    }
                                }
                                .padding(.horizontal, UpkeepLayout.cardPadding).padding(.vertical, 10)
                                .frame(maxWidth: .infinity, alignment: .leading).upkeepSurface()
                            }
                            row {
                                card(.cpu, samples, proxy)
                                card(.memory, samples, proxy)
                            }
                            row {
                                card(.network, samples, proxy)
                                card(.disk, samples, proxy)
                            }
                            row {
                                storage(samples.last?.storage)
                                power(samples.last)
                            }
                            appActivity.id("runningApps")
                            if settings.monitorPreferences.recordsHealth || !monitor.healthHistory.points.isEmpty {
                                BatteryHistoryView(history: monitor.healthHistory, settings: settings)
                                    .padding(UpkeepLayout.cardPadding).upkeepSurface()
                            }
                            if settings.monitorPreferences.readsAccessories {
                                AccessoryBatteries(items: monitor.readings.last?.accessories ?? [])
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(UpkeepLayout.cardPadding).upkeepSurface()
                            }
                        }
                        .padding(.horizontal, UpkeepLayout.pageInset)
                        .padding(.vertical, 16)
                        .frame(maxWidth: 1_200)
                        .frame(maxWidth: .infinity)
                    }
                    .onChange(of: showingApps) { _, expanded in
                        if expanded { proxy.scrollTo("runningApps", anchor: .top) }
                    }
                }
            }
        }
        .onChange(of: interval, initial: true) { _, value in
            monitor.setDashboardInterval(value, paused: paused)
        }
        .onChange(of: paused) { _, requested in
            if requested && !visible { monitor.setDashboardInterval(nil, paused: true) }
        }
        .onChange(of: duration) { _, _ in inspection = nil }
        .onChange(of: monitor.keepsHistory) { _, enabled in if !enabled && duration > 300 { duration = 300 } }
        .onChange(of: samples.first?.date) { _, _ in
            // A selected point can roll off the chart or fall outside a shorter range.
            if let inspection, !samples.contains(where: { $0.date == inspection }) {
                self.inspection = nil
            }
        }
        // Navigation can install the dashboard after the window was covered.
        // A retained window can also reopen without a new SwiftUI appearance.
        .onAppear { visible = MainWindow.window?.occlusionState.contains(.visible) == true }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)
            .merge(with: NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification))) { change in
            guard let window = change.object as? NSWindow, window.identifier?.rawValue == MainWindow.id else { return }
            visible = window.occlusionState.contains(.visible)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { change in
            guard let window = change.object as? NSWindow, window.identifier?.rawValue == MainWindow.id else { return }
            // A SwiftUI Window can retain its content while closed.
            visible = false
            showingApps = false
            monitor.closeDashboard()
        }
        .onDisappear { monitor.closeDashboard() }
        .sheet(isPresented: $showingBackups) { RecoveryStorageSheet() }
    }

    private func card(_ activity: MacActivity, _ samples: [MacReading], _ proxy: ScrollViewProxy) -> some View {
        MacActivityCard(series: MacActivityChart(activity: activity, readings: samples, duration: duration),
                        sampling: interval != nil, inspection: $inspection) {
            showApps(activity == .memory ? .memory : .cpu, proxy)
        }
    }

    private func showApps(_ order: AppActivity.Order, _ proxy: ScrollViewProxy) {
        appOrder = order
        if showingApps { proxy.scrollTo("runningApps", anchor: .top) }
        else { showingApps = true }
    }

    private static let macDescription: String = {
        let process = ProcessInfo.processInfo
        let version = process.operatingSystemVersion
        var brand = [CChar](repeating: 0, count: 128)
        var size = brand.count
        let chip = sysctlbyname("machdep.cpu.brand_string", &brand, &size, nil, 0) == 0
            ? String(decoding: brand.prefix(while: { $0 != 0 }).map(UInt8.init(bitPattern:)), as: UTF8.self) : nil
        return [chip, "\(process.processorCount) logical cores", "macOS \(version.majorVersion).\(version.minorVersion)"]
            .compactMap { $0 }.joined(separator: " · ")
    }()

    private var controls: some View {
        HStack(spacing: 8) {
            Button {
                MenuBarController.shared.toggleDashboard()
            } label: {
                Label(settings.showMenuBarItem ? "Menu Bar" : "Enable Menu Bar", systemImage: "menubar.rectangle")
            }
            .help(settings.showMenuBarItem ? "Show the menu bar dashboard" : "Add Upkeep to the menu bar and show the dashboard")
            Button {
                paused.toggle()
            } label: {
                Label(paused ? "Resume" : visible ? "Pause" : "Keep Paused",
                      systemImage: paused ? "play.fill" : "pause.fill")
            }
            .help(paused ? "Resume live readings" : visible ? "Pause this dashboard. The menu bar stays live."
                : "Keep the dashboard paused when the window is visible again.")
            Menu {
                Picker("Refresh interval", selection: $seconds) {
                    Text("Every second").tag(1)
                    Text("Every 2 seconds").tag(2)
                    Text("Every 5 seconds").tag(5)
                }
                .pickerStyle(.inline)
                Divider()
                Button("Monitor Settings…") { store.selection = .monitor }
                Button("Quick Customize…") { showingMenuOptions = true }
            } label: {
                Label("Monitor options", systemImage: "slider.horizontal.3")
                    .labelStyle(.iconOnly)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Refresh interval and menu bar monitor")
            .sheet(isPresented: $showingMenuOptions) {
                MenuBarOptions(settings: settings) { showingMenuOptions = false }
            }
            .accessibilityLabel("Monitor options")
        }
    }

    private var samplingStatus: String {
        if paused { return "Paused" }
        if !visible { return "Auto-paused" }
        if monitor.readings.isEmpty { return "Starting…" }
        return monitor.awaitingDashboardSample ? "Resuming…" : "Live"
    }

    private var timeline: some View {
        HStack(spacing: 7) {
            if inspection != nil {
                Text("Comparing charts").fontWeight(.semibold)
                Button(interval == nil ? "Latest" : "Back to live", systemImage: "xmark.circle") {
                    inspection = nil
                }
                .buttonStyle(.link)
                .help("Return all four charts to the latest readings")
            } else {
                Circle()
                    .fill(interval == nil || monitor.awaitingDashboardSample ? Color.secondary : Color.green)
                    .frame(width: 7, height: 7)
                    .accessibilityHidden(true)
                Text(samplingStatus).fontWeight(.semibold)
                    .help(!visible && !paused ? "Readings resume when the dashboard becomes visible." : samplingStatus)
                if !monitor.awaitingDashboardSample, let sample = monitor.readings.last {
                    Text(sample.date, format: .dateTime.hour().minute().second())
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                if let interval {
                    Text("·  \(interval)s refresh")
                        .foregroundStyle(.secondary)
                        .font(.callout)
                }
            }
            if interval == nil, settings.showMenuBarItem, !settings.menuBarMetrics.isEmpty {
                Text("· Menu bar live")
                    .foregroundStyle(.secondary)
                    .font(.callout)
                    .help("To unpin readings, choose Customize Menu Bar, then More presets and Icon only.")
            }
            Spacer()
            Picker("Chart history", selection: $duration) {
                Text("1 min").tag(60.0)
                Text("5 min").tag(300.0)
                if monitor.keepsHistory {
                    Text("1 hr").tag(3_600.0)
                    Text("24 hr").tag(86_400.0)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(width: monitor.keepsHistory ? 216 : 136)
        }
    }

    private func storage(_ storage: MacReading.Storage?) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    Label("Startup disk", systemImage: "internaldrive").font(.headline).fixedSize()
                    Spacer(minLength: 8)
                    storageActions
                }
                VStack(alignment: .leading, spacing: 6) {
                    Label("Startup disk", systemImage: "internaldrive").font(.headline)
                    storageActions
                }
            }
            if let storage {
                ProgressView(value: 1 - Double(storage.available) / Double(storage.total))
                    .accessibilityLabel("Space in use")
                let available = ByteCountFormatter.string(fromByteCount: Int64(storage.available), countStyle: .file)
                let total = ByteCountFormatter.string(fromByteCount: Int64(storage.total), countStyle: .file)
                Text("\(available) available of \(total)").monospacedDigit()
                if let estimate = storage.reclaimable {
                    Text("\(MacReading.percent(storage.used)) used · \(CleanupScan.size(Int64(estimate))) potentially reclaimable")
                        .font(.callout).foregroundStyle(.secondary)
                        .help("Estimated extra space macOS may make available. Some may overlap Cleaner results.")
                }
                if store.storageExplorer.tracksChanges, store.storageExplorer.history.count > 1 {
                    StorageTrend(samples: store.storageExplorer.history, height: 32)
                    if let growth = store.storageExplorer.growth.first {
                        Text("\(growth.area.title) grew by \(CleanupScan.size(growth.bytes)) between scans.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text("Available space at recent storage scans").font(.caption).foregroundStyle(.secondary)
                    }
                }
            } else {
                Text("Storage unavailable").foregroundStyle(.secondary)
            }
        }
        .padding(UpkeepLayout.cardPadding)
        .frame(maxWidth: .infinity, minHeight: 99, alignment: .leading)
        .upkeepSurface()
        .accessibilityElement(children: .contain)
    }

    private var storageActions: some View {
        HStack(spacing: 10) {
            Button("Explore") { store.selection = .storage }
                .help("See disk usage and compare storage scans")
            Button("Cleaner") { store.selection = .cleaner }
                .help("Review app caches, logs and leftovers")
            Button("Upkeep backups") { showingBackups = true }
                .help("Review space used by Upkeep’s recovery copies")
        }.buttonStyle(.link).controlSize(.small).fixedSize()
    }

    private func power(_ reading: MacReading?) -> some View {
        let power = reading?.power
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Power & thermals", systemImage: "bolt").font(.headline)
                Spacer()
                if let power, let charge = power.charge {
                    Label(MacReading.percent(charge), systemImage: power.symbol)
                        .monospacedDigit()
                        .accessibilityLabel("Battery charge \(MacReading.percent(charge))")
                }
            }
            if let power {
                Text(power.detail).fixedSize(horizontal: false, vertical: true)
                let rates = [power.batteryFlow, power.adapterWatts.map { "Input \(MenuBarMetric.power.formatted($0))" }].compactMap { $0 }
                if !rates.isEmpty {
                    Text(rates.joined(separator: " · ")).font(.callout).foregroundStyle(.secondary).monospacedDigit()
                }
                let health = [power.health, power.capacityFraction.map { "\(power.capacityIsEstimate ? "≈" : "")\(MacReading.percent($0)) capacity" },
                              power.cycles.map { "\($0) cycles" }].compactMap { $0 }
                if !health.isEmpty {
                    Text(health.joined(separator: " · ")).font(.callout).foregroundStyle(.secondary)
                }
                HStack {
                    Text("Thermal state  \(power.thermalLabel)")
                    Spacer()
                    Text("Uptime  \(MacReading.duration(minutes: reading?.uptimeMinutes))")
                        .monospacedDigit()
                }
                .foregroundStyle(.secondary)
            } else {
                Text("Power information unavailable").foregroundStyle(.secondary)
            }
        }
        .padding(UpkeepLayout.cardPadding)
        .frame(maxWidth: .infinity, minHeight: 99, alignment: .leading)
        .upkeepSurface()
        .accessibilityElement(children: .combine)
    }

    private var appActivity: some View {
        DisclosureGroup(isExpanded: $showingApps) {
            if showingApps {
                RunningAppActivityView(interval: interval, order: $appOrder)
                    .padding(.top, 12)
            }
        } label: {
            Label("Running apps", systemImage: "app.dashed")
                .font(.headline)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(UpkeepLayout.cardPadding)
        .upkeepSurface()
    }
}

private struct HardwareReadings: View {
    let monitor: MacMonitor
    let interval: Int?
    let sensors: Bool
    let accessories: Bool
    @Environment(\.colorScheme) private var scheme
    @Binding var selection: MenuBarMetric?

    var body: some View {
        let sample = monitor.readings.last
        let items: [MenuBarMetric] = [.gpu, .gpuMemory, .temperature, .fan, .power, .network, .storage, .accessories]
        let visible = items.filter { metric in
            if metric == .network { return sample?.networkLabel != nil }
            if metric == .storage { return sample?.volumeID != nil }
            return sample.flatMap(metric.level) != nil
        }
        return HStack(spacing: 10) {
            if !visible.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 108), spacing: 10)],
                          alignment: .leading, spacing: 11) {
                    ForEach(visible, id: \.self) { metric in
                        Button { selection = metric } label: {
                            HStack(spacing: 8) {
                                Image(systemName: metric.symbol)
                                    .font(.system(size: 15, weight: .medium))
                                    .foregroundStyle(metric.tint(scheme))
                                    .frame(width: 24)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(metric == .storage ? sample?.driveName ?? metric.title : metric.title)
                                        .font(.caption).foregroundStyle(.secondary)
                                    Text(metric == .network ? sample?.networkLabel ?? "—" : metric.formatted(sample.flatMap(metric.level)))
                                        .font(.callout.weight(.semibold)).monospacedDigit()
                                }.lineLimit(1).minimumScaleFactor(0.86).truncationMode(.middle)
                                Spacer(minLength: 0)
                            }.contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("Inspect \(metric.title)")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else { Spacer(minLength: 0) }
            MonitorMetricMenu(sensors: sensors, accessories: accessories) { selection = $0 }
                .font(.callout.weight(.medium))
                .foregroundStyle(UpkeepPalette.accent(in: scheme))
        }
        .padding(.horizontal, UpkeepLayout.cardPadding)
        .padding(.vertical, 10)
        .upkeepSurface()
        .popover(isPresented: Binding(get: { selection != nil }, set: { if !$0 { selection = nil } })) {
            if let metric = selection {
                VStack(spacing: 12) {
                    HStack {
                        MonitorMetricMenu(sensors: sensors, accessories: accessories, current: metric) { selection = $0 }.font(.headline)
                        Spacer()
                        Button("Done") { selection = nil }.keyboardShortcut(.defaultAction)
                    }
                    let height = max(280, min(585, (MainWindow.window?.screen?.visibleFrame.height ?? 720) - 140))
                    let page = MenuMetricDetail(metric: metric, monitor: monitor, interval: interval, sensors: sensors)
                    ViewThatFits(in: .vertical) {
                        page.fixedSize(horizontal: false, vertical: true)
                        ScrollView { page }.frame(height: height).id(metric)
                    }
                    .frame(maxHeight: height)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(15)
                .frame(width: 388)
                .upkeepWorkspaceAppearance()
            }
        }
    }
}

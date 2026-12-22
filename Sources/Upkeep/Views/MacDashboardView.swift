import AppKit
import SwiftUI

struct MacDashboardView: View {
    @UpkeepStoreReference private var store
    @ObservedObject var monitor: MacMonitor
    @EnvironmentObject private var settings: AppSettings
    @AppStorage("dashboardSeconds") private var seconds = 2
    @UpkeepState private var duration: TimeInterval = 60
    @UpkeepState private var inspection: Date?
    @UpkeepState private var paused = false
    @UpkeepState private var visible = true
    @UpkeepState private var showingBackups = false
    @UpkeepState private var showingApps = false
    @UpkeepState private var sortByMemory = false

    private var interval: Int? {
        paused || !visible ? nil : ([1, 2, 5].contains(seconds) ? seconds : 2)
    }

    private var readings: [MacReading] {
        guard let last = monitor.readings.last else { return [] }
        let cutoff = last.date.addingTimeInterval(-duration)
        return Array(monitor.readings.drop(while: { $0.date < cutoff }))
    }

    var body: some View {
        let samples = readings
        VStack(spacing: 0) {
            WorkspaceSummary(title: "Mac Dashboard", detail: Self.macDescription,
                             systemImage: SidebarDestination.dashboard.headerSystemImage) {
                controls
            }
            GeometryReader { geometry in
                let row = geometry.size.width >= 680
                    ? AnyLayout(HStackLayout(alignment: .top, spacing: 14))
                    : AnyLayout(VStackLayout(spacing: 14))
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            timeline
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
                                power(samples.last?.power)
                            }
                            appActivity.id("runningApps")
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
            monitor.setDashboardInterval(value)
        }
        .onChange(of: samples.first?.date) { _, _ in
            // A selected point can roll off the chart or fall outside a shorter range.
            if let inspection, !samples.contains(where: { $0.date == inspection }) {
                self.inspection = nil
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)) { change in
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
        MacActivityCard(activity: activity, readings: samples, duration: duration,
                        sampling: interval != nil, inspection: $inspection) {
            sortByMemory = activity == .memory
            if showingApps {
                proxy.scrollTo("runningApps", anchor: .top)
            } else {
                showingApps = true
            }
        }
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
                paused.toggle()
            } label: {
                Label(paused ? "Resume" : "Pause", systemImage: paused ? "play.fill" : "pause.fill")
            }
            .help(paused ? "Resume live readings" : "Pause the dashboard. A pinned menu bar reading stays live.")
            Menu {
                Picker("Refresh interval", selection: $seconds) {
                    Text("Every second").tag(1)
                    Text("Every 2 seconds").tag(2)
                    Text("Every 5 seconds").tag(5)
                }
                .pickerStyle(.inline)
                Divider()
                if settings.showMenuBarItem {
                    Picker("Menu bar monitor", selection: $settings.menuBarMetric) {
                        ForEach(MenuBarMetric.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.inline)
                } else {
                    Button("Show Upkeep in Menu Bar") { settings.showMenuBarItem = true }
                }
            } label: {
                Label("Monitor options", systemImage: "slider.horizontal.3")
                    .labelStyle(.iconOnly)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Refresh interval and menu bar monitor")
        }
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
                    .fill(interval == nil ? Color.secondary : Color.green)
                    .frame(width: 7, height: 7)
                    .accessibilityHidden(true)
                Text(interval == nil ? "Paused" : "Live").fontWeight(.semibold)
                if let sample = monitor.readings.last {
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
            if interval == nil, settings.showMenuBarItem, settings.menuBarMetric != .off {
                Text("· Menu bar live")
                    .foregroundStyle(.secondary)
                    .font(.callout)
                    .help("\(settings.menuBarMetric.rawValue) still refreshes every five seconds. Choose Off in Monitor options to stop.")
            }
            Spacer()
            Picker("Chart history", selection: $duration) {
                Text("1 min").tag(60.0)
                Text("5 min").tag(300.0)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(width: 136)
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

    private func power(_ power: MacReading.Power?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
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
                HStack(spacing: 5) {
                    Text(power.source ?? "Power source unavailable")
                    if power.charging { Text("· Charging") }
                    if power.lowPower { Text("· Low Power Mode") }
                }
                Text("Thermal state  \(thermalLabel(power.thermalState))")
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

    private func thermalLabel(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: "Normal"
        case .fair: "Fair"
        case .serious: "Serious"
        case .critical: "Critical"
        @unknown default: "Unavailable"
        }
    }

    private var appActivity: some View {
        DisclosureGroup(isExpanded: $showingApps) {
            if showingApps {
                RunningAppActivityView(interval: interval, sortByMemory: $sortByMemory)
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

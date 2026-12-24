import SwiftUI

/// A glance at the Mac without opening the main window or starting an update check.
struct MenuBarDashboard: View {
    @ObservedObject var store: UpkeepStore
    let monitor: MacMonitor
    @ObservedObject var settings: AppSettings
    let maxHeight: CGFloat
    let menuDelegate: any NSMenuDelegate
    @UpkeepState var customizing = false
    @UpkeepState var detail: MenuBarMetric? = nil
    let perform: (MenuBarController.Action) -> Void
    @Environment(\.colorScheme) private var scheme
    @AppStorage("menuShowsProcessors") private var showsProcessors = false
    @AppStorage("menuShowsMemoryDetails") private var showsMemoryDetails = false

    private var compact: Bool { settings.compactMenuDashboard }
    private var warning: Color { scheme == .dark ? .orange : Color(red: 0.66, green: 0.29, blue: 0.02) }

    var body: some View {
        ViewThatFits(in: .vertical) {
            content
            ScrollView { content }.frame(height: maxHeight)
        }
        .frame(width: customizing || compact ? 368 : 384)
        .frame(maxHeight: maxHeight)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var content: some View {
        if customizing {
            MenuBarOptions(settings: settings, inspect: { metric in
                detail = metric
                customizing = false
            }) {
                if detail?.permitted(by: settings.monitorPreferences) == false { detail = nil }
                customizing = false
            }
        } else if let detail {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 9) {
                    Button {
                        self.detail = nil
                    } label: {
                        Image(systemName: "chevron.backward").frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain).help("Back to Mac Dashboard").accessibilityLabel("Back to Mac Dashboard")
                    MonitorMetricMenu(sensors: settings.monitorPreferences.sensors, accessories: settings.monitorPreferences.readsAccessories, current: detail) { self.detail = $0 }
                        .font(.headline)
                    Spacer()
                    Button { customizing = true } label: {
                        Image(systemName: "slider.horizontal.3").frame(width: 24, height: 24)
                    }.buttonStyle(.plain).accessibilityLabel("Customize menu bar").help("Customize menu bar")
                    MenuBarActionsButton(delegate: menuDelegate).frame(width: 24, height: 24)
                }
                MenuMetricDetail(metric: detail, monitor: monitor, inMenu: true, interval: 2,
                                 sensors: settings.monitorPreferences.sensors)
                if detail == .storage {
                    HStack(spacing: 16) {
                        Button("Open Storage Explorer") { perform(.storage) }
                        if settings.monitorPreferences.sources.volumeID == nil {
                            Button("Review in Cleaner") { perform(.cleaner) }
                        }
                    }.buttonStyle(.link)
                }
                Divider()
                actions
            }
            .padding(14)
            .upkeepWorkspaceAppearance()
        } else {
            dashboard
        }
    }

    private var dashboard: some View {
        let readings = monitor.menuReadings ?? []
        let latest = readings.last
        return VStack(alignment: .leading, spacing: compact ? 9 : 14) {
            header(latest)
            ActivityInsightsView(readings: readings, limits: settings.monitorPreferences.alerts, compact: true) { action in
                switch action {
                case .cleaner: perform(.cleaner)
                case .storage: perform(.storage)
                case .graphics: detail = .gpu
                case .cpu, .energy: detail = .cpu
                case .memory: detail = .memory
                }
            }
            HStack(spacing: 10) {
                gauge(.cpu, reading: latest, expanded: $showsProcessors)
                gauge(.memory, reading: latest, expanded: $showsMemoryDetails)
            }
            if showsProcessors {
                VStack(alignment: .leading, spacing: 5) {
                    let count = latest?.cpu?.cores.count ?? ProcessInfo.processInfo.processorCount
                    Text("Logical processors (\(count))").font(.callout.weight(.medium))
                    if let cpu = latest?.cpu { CoreGroupReadings(cpu: cpu) }
                    MacProcessorGrid(cores: latest?.cpu?.cores ?? Array(repeating: nil, count: count), compact: true)
                }
            }
            if showsMemoryDetails, let latest, let memory = latest.memory {
                if compact {
                    HStack(spacing: 8) {
                        status("Wired", icon: "lock", value: MacReading.ram(memory.wired))
                        Spacer(minLength: 0)
                        status("Compressed", icon: "arrow.right.and.line.vertical.and.arrow.left",
                               value: MacReading.ram(memory.compressed))
                        Spacer(minLength: 0)
                        status("Cached files", icon: "doc.on.doc", value: MacReading.ram(memory.cached))
                    }
                } else {
                    VStack(spacing: 5) {
                        MacMemoryBreakdown(reading: latest, showsPressureAndSwap: false)
                    }
                    .font(.callout)
                }
            }
            if let latest { hardwareSummary(latest) }
            Button { detail = .network } label: { transfer(.network, readings: readings).contentShape(Rectangle()) }
                .buttonStyle(.plain)
            Button { detail = .disk } label: { transfer(.disk, readings: readings).contentShape(Rectangle()) }
                .buttonStyle(.plain)
            Divider()
            Button { detail = .battery } label: { power(latest?.power).contentShape(Rectangle()) }
                .buttonStyle(.plain)
            storage(latest?.capacity, name: latest?.driveName ?? "Startup disk")
            systemStatus(latest)
            Divider()
            actions
        }
        .padding(compact ? 12 : 16)
        .frame(width: compact ? 368 : 384)
        .fixedSize(horizontal: false, vertical: true)
        .monospacedDigit()
        .upkeepWorkspaceAppearance()
    }

    @ViewBuilder private func hardwareSummary(_ reading: MacReading) -> some View {
        let metrics = [MenuBarMetric.gpu, .gpuMemory, .power, .batteryFlow, .temperature, .fan]
            .filter { $0.level(reading) != nil }
        if !metrics.isEmpty {
            let columns = metrics.count > 4 ? 3 : metrics.count
            Grid(horizontalSpacing: 9, verticalSpacing: 8) {
                ForEach(0..<((metrics.count + columns - 1) / columns), id: \.self) { row in
                    GridRow {
                        ForEach(metrics.dropFirst(row * columns).prefix(columns), id: \.self) { metric in
                            let flow = metric == .batteryFlow
                            let value = metric.formatted(metric.level(reading))
                            Button { detail = metric } label: {
                                status(flow ? "Batt. rate" : metric.shortName, icon: metric.symbol, value: value)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help(flow ? reading.power?.batteryFlow ?? metric.title : "Inspect \(metric.title)")
                        }
                    }
                }
            }
        }
    }

    private func header(_ reading: MacReading?) -> some View {
        HStack(spacing: 10) {
            WorkspaceGlyph(systemImage: SidebarDestination.dashboard.headerSystemImage, size: compact ? 30 : 34)
            VStack(alignment: .leading, spacing: 2) {
                Text("Mac Dashboard").font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                HStack(spacing: 5) {
                    Circle().fill(reading == nil ? Color.secondary : .green)
                        .frame(width: 6, height: 6).accessibilityHidden(true)
                    if let reading {
                        Text("Live")
                        Text(reading.date, format: .dateTime.hour().minute().second())
                    } else {
                        Text("Sampling…")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            MonitorMetricMenu(sensors: settings.monitorPreferences.sensors,
                              accessories: settings.monitorPreferences.readsAccessories) { detail = $0 }
                .labelStyle(.iconOnly).menuIndicator(.hidden)
            Button {
                settings.compactMenuDashboard.toggle()
            } label: {
                Image(systemName: compact ? "arrow.up.left.and.arrow.down.right" : "arrow.down.right.and.arrow.up.left")
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(compact ? "Expand dashboard" : "Compact dashboard")
            .help(compact ? "Expand dashboard" : "Compact dashboard")
            Button {
                customizing = true
            } label: {
                Image(systemName: settings.menuBarMetrics.isEmpty ? "pin" : "pin.fill")
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Customize menu bar")
            .accessibilityValue("\(settings.menuBarMetrics.count) pinned")
            .help("Choose readings and customize the menu bar")
            MenuBarActionsButton(delegate: menuDelegate)
                .frame(width: 24, height: 24)
        }
        .font(.system(size: 16))
    }

    private func gauge(_ activity: MacActivity, reading: MacReading?, expanded: Binding<Bool>) -> some View {
        let isExpanded = expanded.wrappedValue
        let detail = activity == .cpu ? "logical processors" : "memory details"
        return Button {
            expanded.wrappedValue.toggle()
        } label: {
            gaugeLabel(activity, reading: reading, expanded: isExpanded)
        }
        .buttonStyle(.plain)
        .disabled(!isExpanded && reading.flatMap(activity.primary) == nil)
        .help("\(isExpanded ? "Hide" : "Show") \(detail). \(activity.explanation)")
    }

    private func gaugeLabel(_ activity: MacActivity, reading: MacReading?, expanded: Bool) -> some View {
        let fraction = reading.flatMap(activity.primary)
        let tint = activity.tint(in: scheme)
        let memory = reading?.memory
        return VStack(alignment: .leading, spacing: compact ? 3 : 7) {
            HStack {
                VStack(alignment: .leading, spacing: compact ? 0 : 3) {
                    HStack(spacing: 4) {
                        Text(activity.rawValue)
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .accessibilityHidden(true)
                    }
                    .font(.callout.weight(.medium))
                    .foregroundStyle(expanded ? (scheme == .dark ? tint : .primary) : .secondary)
                    Text(MacReading.percent(fraction)).font(.system(size: compact ? 20 : 24, weight: .semibold))
                }
                Spacer(minLength: 6)
                ZStack {
                    Circle().stroke(tint.opacity(0.15), lineWidth: 5)
                    if let fraction {
                        Circle().trim(from: 0, to: fraction)
                            .stroke(tint, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                    }
                    Image(systemName: activity.symbol).foregroundStyle(tint)
                }
                .frame(width: compact ? 30 : 37, height: compact ? 30 : 37)
                .padding(.trailing, 3)
                .accessibilityHidden(true)
            }
            Group {
                if activity == .cpu, let cpu = reading?.cpu {
                    Text("User \(MacReading.percent(cpu.user)) · System \(MacReading.percent(cpu.system))")
                } else if activity == .memory, let memory {
                    Text("\(MacReading.ram(memory.used)) of \(MacReading.ram(memory.total))")
                } else {
                    Text(reading?.sampling != false ? "Sampling…" : "Unavailable")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.85)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, compact ? 10 : 12)
        .padding(.vertical, compact ? 7 : 12)
        .background(tint.opacity(scheme == .dark ? 0.11 : 0.07), in: RoundedRectangle(cornerRadius: 12))
        .contentShape(RoundedRectangle(cornerRadius: 12))
    }

    private func transfer(_ activity: MacActivity, readings: [MacReading]) -> some View {
        let latest = readings.last
        let tint = activity.tint(in: scheme)
        return HStack(spacing: compact ? 6 : 12) {
            if compact {
                let network = activity == .network
                Label(network ? "Network" : "Disk I/O", systemImage: activity.symbol)
                    .font(.callout.weight(.medium)).foregroundStyle(tint)
                    .frame(width: 79, alignment: .leading)
                rate(network ? "↓" : "R", label: network ? "Download" : "Read",
                     value: latest.flatMap(activity.primary), color: tint)
                rate(network ? "↑" : "W", label: network ? "Upload" : "Write",
                     value: latest.flatMap(activity.secondary), color: .secondary)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Label(activity.rawValue, systemImage: activity.symbol)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(tint)
                    MacTransferRates(activity: activity, reading: latest).font(.body.weight(.medium))
                }
            }
            MacActivityChart(activity: activity, readings: readings, duration: 60)
                .frame(width: compact ? 68 : 110, height: compact ? 21 : 36)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
        .help((activity == .network ? "Download ↓ and upload ↑. " : "Read (R) and write (W). ") + activity.explanation)
    }

    private func rate(_ marker: String, label: String, value: Double?, color: Color) -> some View {
        HStack(spacing: 4) {
            Text(marker).fontWeight(.bold).foregroundStyle(color)
            Text(MacReading.rate(value))
        }
        .font(.callout)
        .lineLimit(1)
        .minimumScaleFactor(0.85)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(MacReading.rate(value))
    }

    private func power(_ power: MacReading.Power?) -> some View {
        let charge = power?.charge
        let lowPower = power?.lowPower == true
        let tint: Color = lowPower ? warning : (charge ?? 1) <= 0.2 ? .red : .green
        return HStack(spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: power?.symbol ?? "bolt")
                    .foregroundStyle(charge == nil ? Color.secondary : tint)
                    .frame(width: 17)
                Text(charge == nil ? "Power" : "Battery").fontWeight(.medium)
                if let charge { Text(MacReading.percent(charge)).fontWeight(.semibold) }
            }
            .frame(width: compact ? 108 : nil, alignment: .leading)
            .lineLimit(1)
            .minimumScaleFactor(0.88)
            if let charge {
                ProgressView(value: charge)
                    .tint(tint)
                    .controlSize(.small)
                    .accessibilityHidden(true)
            } else {
                Spacer()
            }
            VStack(alignment: .trailing, spacing: 1) {
                Text(power?.batteryStatus ?? "—")
                if lowPower {
                    Label("Low Power", systemImage: "leaf.fill").font(.caption).foregroundStyle(warning)
                }
                if let estimate = power?.estimate { Text(estimate).font(.caption).foregroundStyle(.secondary) }
            }
            .frame(width: compact ? 108 : nil, alignment: .trailing)
            .fixedSize(horizontal: false, vertical: true)
        }
        .font(compact ? .callout : .body)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(power?.summary ?? "Power unavailable")
        .help(power?.summary ?? "Power unavailable")
    }

    private func storage(_ storage: MacReading.Storage?, name: String) -> some View {
        Button {
            detail = .storage
        } label: {
            VStack(spacing: 5) {
                HStack(spacing: 6) {
                    HStack(spacing: 6) {
                        Image(systemName: "internaldrive").frame(width: 17).foregroundStyle(.secondary)
                        Text(name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                    }
                    .frame(width: compact ? 108 : nil, alignment: .leading)
                    if compact { storageBar(storage) } else { Spacer() }
                    HStack(spacing: 5) {
                        if let storage {
                            Text("\(CleanupScan.size(Int64(storage.available))) free")
                        } else {
                            Text("Unavailable")
                        }
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(width: compact ? 108 : nil, alignment: .trailing)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                }
                if !compact { storageBar(storage) }
            }
            .font(compact ? .callout : .body)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("The bar shows used space. Inspect disk usage and open Storage Explorer.")
    }

    private func storageBar(_ storage: MacReading.Storage?) -> some View {
        ProgressView(value: storage.map { 1 - Double($0.available) / Double($0.total) } ?? 0)
            .controlSize(compact ? .small : .regular)
            .opacity(storage == nil ? 0 : 1)
            .accessibilityHidden(true)
    }

    private func systemStatus(_ reading: MacReading?) -> some View {
        let power = reading?.power
        let pressure = reading?.pressure
        return HStack(spacing: 8) {
            status("Pressure", icon: "memorychip", value: pressure ?? "—",
                   attention: pressure == "Elevated" || pressure == "Critical")
                .help("Memory pressure reported by macOS")
            Spacer(minLength: 0)
            status("Swap", icon: "arrow.left.arrow.right", value: MacReading.ram(reading?.swap))
                .help("Disk space used for swap memory")
            Spacer(minLength: 0)
            status("Thermals", icon: "thermometer.medium", value: power?.thermalLabel ?? "—",
                   attention: power?.thermalState == .serious || power?.thermalState == .critical)
            Spacer(minLength: 0)
            status("Uptime", icon: "clock", value: MacReading.duration(minutes: reading?.uptimeMinutes))
                .help("Time since your Mac last started")
        }
    }

    private func status(_ label: String, icon: String, value: String, attention: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Label(label, systemImage: icon).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.callout.weight(.medium)).foregroundStyle(attention ? warning : .primary)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.85)
        .accessibilityElement(children: .combine)
    }

    private var actions: some View {
        let health = MenuBarHealth(count: store.totalUpdateCount, state: store.updateCheckState,
                                   lastChecked: store.lastChecked)
        return HStack {
            Button {
                perform(.updates)
            } label: {
                Label(store.totalUpdateCount > 0 ? "Updates (\(store.totalUpdateCount))" : "Updates",
                      systemImage: health.symbol)
            }
            .help(health.tooltip)
            .accessibilityValue(health.summary)
            Spacer()
            Button("Full Dashboard", systemImage: "arrow.up.forward.square") {
                perform(.dashboard)
            }
            .buttonStyle(.borderedProminent)
            .tint(UpkeepPalette.blue)
            .help("Open the full Mac Dashboard")
        }
    }
}

/// Attach the same native commands as right-click directly to the ellipsis.
/// AppKit positions the pull-down, tracks the keyboard and handles Escape.
private struct MenuBarActionsButton: NSViewRepresentable {
    let delegate: any NSMenuDelegate

    func makeNSView(context: Context) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: true)
        button.isBordered = false
        button.imagePosition = .imageOnly
        (button.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
        let title = "More Upkeep actions"
        button.addItem(withTitle: title)
        button.item(at: 0)?.image = NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: title)?
            .withSymbolConfiguration(.init(pointSize: 16, weight: .regular))
        button.setAccessibilityLabel(title)
        button.toolTip = "Pending updates, settings and app commands"
        button.menu?.delegate = delegate
        return button
    }

    func updateNSView(_ button: NSPopUpButton, context: Context) {
        button.contentTintColor = NSColor(UpkeepPalette.accent(in: context.environment.colorScheme))
    }
}

import SwiftUI

extension MenuBarMetric {
    var symbol: String {
        switch self {
        case .cpu: "cpu"
        case .gpu: "display"
        case .gpuMemory: "memorychip"
        case .batteryTime: "clock"
        case .batteryFlow: "bolt.batteryblock"
        case .accessories: "headphones"
        case .memory, .pressure: "memorychip"
        case .battery: "battery.75percent"
        case .storage: "internaldrive"
        case .swap: "arrow.left.arrow.right"
        case .thermals, .temperature: "thermometer.medium"
        case .uptime: "clock"
        case .network: "network"
        case .disk: "externaldrive"
        case .fan: "fan"
        case .power: "bolt"
        }
    }

    func tint(_ scheme: ColorScheme) -> Color {
        switch self {
        case .cpu, .uptime: MacActivity.cpu.tint(in: scheme)
        case .gpu, .gpuMemory: .indigo
        case .memory, .pressure, .swap: MacActivity.memory.tint(in: scheme)
        case .network, .fan: MacActivity.network.tint(in: scheme)
        case .storage, .disk, .temperature, .thermals: MacActivity.disk.tint(in: scheme)
        case .battery, .power, .batteryTime, .batteryFlow, .accessories: scheme == .dark ? .green : Color(red: 0.06, green: 0.46, blue: 0.24)
        }
    }
}

struct MonitorMetricMenu: View {
    let sensors: Bool
    var accessories = false
    var current: MenuBarMetric?
    let select: (MenuBarMetric) -> Void

    var body: some View {
        Menu {
            ForEach(MenuBarMetric.allCases.filter { (sensors || !$0.sensor) && (accessories || $0 != .accessories) }, id: \.self) { metric in
                Button(metric.title, systemImage: metric.symbol) { select(metric) }
            }
        } label: {
            Label(current?.title ?? "Reading details", systemImage: current?.symbol ?? "chart.xyaxis.line")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Inspect any reading, including readings that don’t fit in the menu bar")
    }
}

/// Visible only while inspecting one reading. Process samples stay inside the
/// CPU or memory page and disappear as soon as that page closes.
struct MenuMetricDetail: View {
    let metric: MenuBarMetric
    let monitor: MacMonitor
    var inMenu = false
    private var readings: [MacReading] { monitor.samples(duration: duration, inMenu: inMenu) }
    let interval: Int?
    let sensors: Bool
    @UpkeepState private var duration: TimeInterval = 60
    @UpkeepState private var appOrder = AppActivity.Order.cpu
    @UpkeepState private var hover: Date?
    @Environment(\.colorScheme) private var scheme

    private var tint: Color { metric.tint(scheme) }
    private var rates: Bool { metric == .network || metric == .disk }

    var body: some View {
        let samples = readings
        VStack(alignment: .leading, spacing: 11) {
            if let latest = samples.last {
                if metric.supportsChart, !(metric == .battery && latest.power?.charge == nil) {
                    graph(latest, samples: samples)
                }
                details(latest)
                if metric == .cpu || metric == .memory {
                    Divider()
                    RunningAppActivityView(interval: interval, order: $appOrder, compact: true)
                        .controlSize(.small)
                }
            } else {
                Text(interval == nil ? "Sampling paused" : "Measuring \(metric.title)…")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 100)
            }
        }
        .onChange(of: duration) { _, _ in hover = nil }
        .onChange(of: monitor.keepsHistory) { _, enabled in
            if !enabled && duration > 300 { duration = 300 }
        }
        .onChange(of: metric, initial: true) { _, value in
            appOrder = value == .memory ? .memory : .cpu
            hover = nil
        }
        .font(.callout)
        .monospacedDigit()
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func graph(_ latest: MacReading, samples: [MacReading]) -> some View {
        var first = latest.date
        var high: Double?, otherHigh: Double?
        var sum = 0.0, count = 0
        for sample in samples {
            guard let value = metric.level(sample) else { continue }
            if count == 0 { first = sample.date }
            count += 1
            sum += value
            high = max(high ?? value, value)
            if let other = metric.otherLevel(sample) {
                otherHigh = max(otherHigh ?? other, other)
            }
        }
        let span = min(duration, max(10, latest.date.timeIntervalSince(first)))
        let cutoff = latest.date.addingTimeInterval(-span)
        let scale = max(1, metric.scale ?? 0, high ?? 0, otherHigh ?? 0)
        func observed(at date: Date) -> MacReading? {
            guard let sample = MonitorHistory.nearest(to: date, in: samples, duration: duration),
                  metric.level(sample) != nil else { return nil }
            return sample
        }
        let selected = hover.flatMap(observed)
        let point = selected ?? latest
        let value = metric.formatted(metric.level(point))
        let other = metric.formatted(metric.otherLevel(point))
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    if rates {
                        Text("\(metric == .network ? "↓" : "Read") \(value)").foregroundStyle(tint).font(.headline)
                        Text("\(metric == .network ? "↑" : "Write") \(other)").foregroundStyle(.secondary)
                    } else {
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text(value).font(.system(size: 26, weight: .semibold, design: .rounded)).foregroundStyle(tint)
                            if metric == .storage { Text("used").foregroundStyle(.secondary) }
                        }
                    }
                }.lineLimit(1).minimumScaleFactor(0.8)
                Spacer()
                Picker("History", selection: $duration) {
                    Text("1 min").tag(60.0)
                    Text("5 min").tag(300.0)
                    if monitor.keepsHistory {
                        Text("1 hour").tag(3600.0)
                        Text("24 hours").tag(86400.0)
                    }
                }.pickerStyle(.menu).labelsHidden().controlSize(.small).frame(width: 91)
            }
            if let high {
                GeometryReader { geo in
                    ActivityPlot(readings: samples, start: cutoff, span: span, maxValue: scale,
                                 color: tint, selected: selected ?? latest, primary: metric.level, other: metric.otherLevel)
                        .contentShape(Rectangle())
                        .onContinuousHover { phase in
                            if case .active(let point) = phase, geo.size.width > 0 {
                                let date = cutoff.addingTimeInterval(span * point.x / geo.size.width)
                                let snapped = observed(at: date)?.date
                                if hover != snapped { hover = snapped }
                            } else { hover = nil }
                        }
                }
                .frame(height: 67)
                .accessibilityHidden(true)
                if duration > 300 { HistoryCaption(duration: duration, first: first) }
                HStack {
                    if rates {
                        Text("Peak \(metric == .network ? "↓" : "R") \(metric.formatted(high))   \(metric == .network ? "↑" : "W") \(metric.formatted(otherHigh))")
                    } else {
                        Text("Avg \(metric.formatted(sum / Double(count)))   Peak \(metric.formatted(high))")
                    }
                    Spacer(minLength: 4)
                    if interval == nil && selected == nil {
                        Text("Paused")
                    } else {
                        Text(point.date, format: .dateTime.hour().minute().second())
                    }
                }.foregroundStyle(.secondary).font(.caption).lineLimit(1).minimumScaleFactor(0.8)
            } else {
                note(latest.sampling && metric.needsInterval ? "Measuring activity…" : "No readings available.")
            }
        }
        .padding(11)
        .background(tint.opacity(scheme == .dark ? 0.1 : 0.055), in: RoundedRectangle(cornerRadius: 11))
    }

    @ViewBuilder
    private func details(_ sample: MacReading) -> some View {
        switch metric {
        case .cpu:
            if let cpu = sample.cpu {
                pair("User", MacReading.percent(cpu.user), "System", MacReading.percent(cpu.system))
                CoreGroupReadings(cpu: cpu)
                MacProcessorGrid(cores: cpu.cores, compact: true)
            }
        case .memory, .swap, .pressure:
            if let memory = sample.memory {
                pair("Used", MacReading.ram(memory.used), "Total", MacReading.ram(memory.total))
                pair("Wired", MacReading.ram(memory.wired), "Cached", MacReading.ram(memory.cached))
                row("Compressed", MacReading.ram(memory.compressed))
            }
            pair("Pressure", sample.pressure ?? "—", "Swap", MacReading.ram(sample.swap))
        case .network:
            row("Connection", sample.networkLabel ?? "—")
            DeviceRateList(devices: sample.networkDevices, network: true, selected: sample.networkLabel)
            if let session = sample.session {
                row("Downloaded", MacReading.byteValue(session.download, compact: false))
                row("Uploaded", MacReading.byteValue(session.upload, compact: false))
                note("Session started \(session.started.formatted(date: .abbreviated, time: .standard)). Totals include local traffic while monitoring.")
            }
        case .disk:
            note(MacActivity.disk.explanation)
            DeviceRateList(devices: sample.diskDevices, network: false)
            if let storage = sample.capacity {
                row(sample.driveName, "\(CleanupScan.size(Int64(storage.available))) free")
            }
        case .storage:
            row("Monitoring", sample.driveName)
            if let disk = sample.capacity {
                row("Free now", CleanupScan.size(Int64(disk.available)))
                row("Capacity", CleanupScan.size(Int64(disk.total)))
                if let estimate = disk.reclaimable {
                    row("Potentially reclaimable", CleanupScan.size(Int64(estimate)))
                    note("macOS estimates how much more space it can make available for important files. Some may overlap Cleaner results.")
                }
            }
            if !sample.drives.isEmpty {
                Divider()
                if let disk = sample.storage, sample.volumeID != nil { row("Startup disk", "\(MacReading.percent(disk.used)) used") }
                ForEach(sample.drives.filter { $0.id != sample.volumeID }) { drive in
                    row(drive.name, "\(MacReading.percent(drive.capacity.used)) used")
                }
            }
        case .gpu, .gpuMemory:
            if let gpu = sample.gpu {
                row("Graphics", gpu.name)
                if let renderer = gpu.renderer { row("Renderer", MacReading.percent(renderer)) }
                if let tiler = gpu.tiler { row("Tiler", MacReading.percent(tiler)) }
                if let size = gpu.sharedBytes { row("GPU memory", MacReading.ram(size)) }
                if let temp = sample.sensors?.gpu { row("GPU temperature", MenuBarMetric.temperature.formatted(temp)) }
                ForEach(sample.graphics.filter { $0.id != gpu.id }) { row($0.name, MacReading.percent($0.load)) }
                if sample.graphics.count > 1 { note("The graph follows the busiest reporting GPU.") }
            } else { note("This Mac isn’t reporting GPU activity.") }
        case .accessories:
            AccessoryBatteries(items: sample.accessories)
        case .battery, .power, .batteryFlow, .batteryTime:
            if let power = sample.power {
                row("Power source", power.detail)
                if let flow = power.batteryFlow { row("Battery flow", flow) }
                if let health = power.health { row("Battery condition", health) }
                if let capacity = power.capacityFraction { row(power.capacityIsEstimate ? "Estimated max capacity" : "Maximum capacity", MacReading.percent(capacity)) }
                if let cycles = power.cycles { row("Charge cycles", cycles.formatted()) }
                if let temp = sample.sensors?.battery { row("Battery temperature", MenuBarMetric.temperature.formatted(temp)) }
                if let watts = sample.watts { row("System draw", MenuBarMetric.power.formatted(watts)) }
                if let adapter = power.adapterWatts { row("Charger input", MenuBarMetric.power.formatted(adapter)) }
                if power.charge == nil { note("No internal battery reported. This Mac can still report its thermal state.") }
                row("Thermal state", power.thermalLabel)
                if !sample.accessories.isEmpty { AccessoryBatteries(items: sample.accessories) }
            }
        case .fan, .temperature, .thermals:
            row("Thermal state", sample.power?.thermalLabel ?? "—")
            if let sensor = sample.sensors {
                if let cpu = sensor.cpu { row("CPU", MenuBarMetric.temperature.formatted(cpu)) }
                if let gpu = sensor.gpu { row("GPU", MenuBarMetric.temperature.formatted(gpu)) }
                if let battery = sensor.battery { row("Battery", MenuBarMetric.temperature.formatted(battery)) }
                ForEach(sensor.fans.keys.sorted(), id: \.self) { index in
                    row("Fan \(index + 1)", MenuBarMetric.fan.formatted(sensor.fans[index].map(Double.init)))
                }
                note("Pins show the hottest available CPU or GPU reading and the fastest reported fan.")
            } else {
                note(sensors ? "No additional sensors are reporting." : "Enable read-only sensors in Sources for temperatures and fans.")
            }
        case .uptime:
            row("Since startup", MacReading.duration(minutes: sample.uptimeMinutes))
            row("Logical processors", ProcessInfo.processInfo.processorCount.formatted())
            if let memory = sample.memory { row("Physical RAM", MacReading.ram(memory.total)) }
            row("Thermal state", sample.power?.thermalLabel ?? "—")
        }
    }

    private func row(_ name: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(name).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 2)
            Text(value).fontWeight(.medium).multilineTextAlignment(.trailing).lineLimit(2).minimumScaleFactor(0.8)
        }.accessibilityElement(children: .combine)
    }

    private func pair(_ a: String, _ x: String, _ b: String, _ y: String) -> some View {
        HStack(spacing: 14) { row(a, x); row(b, y) }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

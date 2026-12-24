import SwiftUI

enum MacActivity: String {
    case cpu = "CPU"
    case memory = "Memory"
    case network = "Network"
    case disk = "Disk activity"

    var symbol: String {
        switch self {
        case .cpu: "cpu"
        case .memory: "memorychip"
        case .network: "network"
        case .disk: "internaldrive"
        }
    }

    var explanation: String {
        switch self {
        case .cpu: "Share of time spent working across all logical processors. User includes low-priority work."
        case .memory: "Estimated RAM in use, excluding reusable file caches. Memory pressure is reported separately by macOS."
        case .network: "Traffic on the selected connection, including local transfers. All Wi-Fi & Ethernet excludes loopback and VPN tunnels."
        case .disk: "Read and write traffic across all reporting block storage devices, including external disks."
        }
    }

    var isTransfer: Bool { self == .network || self == .disk }

    func tint(in scheme: ColorScheme) -> Color {
        switch self {
        case .cpu: UpkeepPalette.accent(in: scheme)
        case .memory: .purple
        case .network: scheme == .dark ? .teal : Color(red: 0, green: 0.48, blue: 0.52)
        case .disk: scheme == .dark ? .orange : Color(red: 0.78, green: 0.35, blue: 0.04)
        }
    }

    func primary(_ reading: MacReading) -> Double? {
        switch self {
        case .cpu: reading.cpu?.usage
        case .memory: reading.memory?.fraction
        case .network: reading.network?.incoming
        case .disk: reading.disk?.incoming
        }
    }

    func secondary(_ reading: MacReading) -> Double? {
        switch self {
        case .network: reading.network?.outgoing
        case .disk: reading.disk?.outgoing
        default: nil
        }
    }
}

struct MacActivityCard: View {
    let series: MacActivityChart
    private var activity: MacActivity { series.activity }
    private var readings: [MacReading] { series.readings }
    let sampling: Bool
    @Binding var inspection: Date?
    let showApps: () -> Void
    @Environment(\.colorScheme) private var scheme
    @UpkeepState private var hover: Date?
    @UpkeepState private var showingDetails = false
    @FocusState private var graphFocused: Bool

    private var tint: Color { activity.tint(in: scheme) }

    private func nearest(to selection: Date?) -> MacReading? {
        guard let selection, let first = readings.first, selection >= first.date else { return nil }
        return MonitorHistory.nearest(to: selection, in: readings, duration: series.duration)
    }

    private func step(forward: Bool) {
        guard let date = inspection ?? readings.last?.date else { return }
        hover = nil
        if forward {
            inspection = readings.first { $0.date > date && activity.primary($0) != nil }?.date
        } else if let previous = readings.last(where: { $0.date < date && activity.primary($0) != nil }) {
            inspection = previous.date
        }
    }

    var body: some View {
        let point = nearest(to: inspection ?? hover)
        let reading = point ?? readings.last
        var chart = series
        chart.selected = point
        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 7) {
                Image(systemName: activity.symbol)
                    .foregroundStyle(tint)
                    .font(.system(size: 15, weight: .semibold))
                    .accessibilityHidden(true)
                Text(activity.rawValue).font(.headline).accessibilityAddTraits(.isHeader)
                    .help(activity.explanation)
                Spacer(minLength: 4)
                if let point {
                    Text(point.date, format: .dateTime.hour().minute().second())
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                } else if activity == .cpu {
                    Button {
                        showingDetails = true
                    } label: {
                        Label("Cores", systemImage: "chart.bar.fill")
                    }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    .disabled(reading?.cpu == nil)
                    .help("See activity for each logical processor")
                    .popover(isPresented: $showingDetails, arrowEdge: .leading) {
                        coreUsage(readings.last?.cpu?.cores ?? [])
                    }
                } else if activity == .memory, let reading, reading.memory != nil {
                    Button {
                        showingDetails = true
                    } label: {
                        Label(reading.pressure.map { "\($0) pressure" } ?? "Details", systemImage: "info.circle")
                    }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    .help("Show memory pressure, wired memory, compression and swap")
                    .popover(isPresented: $showingDetails, arrowEdge: .leading) {
                        memoryDetails(reading)
                    }
                } else if activity.isTransfer, chart.peak > 0 {
                    Text("Peak \(MacReading.rate(chart.peak))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .help("Highest rate in either direction during the visible history")
                }
            }
            .frame(height: 19)

            values(reading)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(height: 34, alignment: .leading)
                .accessibilityElement(children: .combine)
            graph(chart)
                .frame(height: 48)
        }
        .padding(UpkeepLayout.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .upkeepSurface()
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private func values(_ reading: MacReading?) -> some View {
        switch activity {
        case .cpu:
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                mainValue(MacReading.percent(reading?.cpu?.usage))
                Spacer(minLength: 0)
                detail("User", MacReading.percent(reading?.cpu?.user))
                detail("System", MacReading.percent(reading?.cpu?.system))
            }
        case .memory:
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                mainValue(MacReading.ram(reading?.memory?.used))
                Text("of \(MacReading.ram(reading?.memory?.total))").foregroundStyle(.secondary)
                Spacer(minLength: 0)
                detail("Swap", MacReading.ram(reading?.swap))
            }
        case .network, .disk:
            MacTransferRates(activity: activity, reading: reading)
                .font(.system(size: 17, weight: .semibold))
        }
    }

    private func mainValue(_ value: String) -> some View {
        Text(value)
            .font(.system(size: 26, weight: .semibold))
            .tracking(-0.65)
            .layoutPriority(1)
    }

    private func detail(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(label).foregroundStyle(.secondary)
            Text(value).fontWeight(.medium)
        }
        .font(.callout)
        .accessibilityElement(children: .combine)
    }

    private func graph(_ chart: MacActivityChart) -> some View {
        let selected = chart.selected
        let available = (selected ?? readings.last).flatMap(activity.primary) != nil
        let missing: String
        if selected != nil { missing = "No reading at this time" }
        else if !sampling { missing = "Paused" }
        else if readings.last?.sampling != false { missing = "Sampling…" }
        else { missing = "Reading unavailable" }
        return GeometryReader { geometry in
            chart
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case let .active(location):
                    if inspection == nil {
                        let date = chart.start.addingTimeInterval(chart.span * location.x / max(1, geometry.size.width))
                        let sample = nearest(to: date)?.date
                        if hover != sample { hover = sample }
                    }
                case .ended: hover = nil
                }
            }
            .onTapGesture { location in
                let date = chart.start.addingTimeInterval(chart.span * location.x / max(1, geometry.size.width))
                let point = nearest(to: date)?.date
                graphFocused = true
                hover = nil
                inspection = point == inspection ? nil : point
            }
            .help("Click to compare all four charts. Use ← and → to step through readings and Esc to return to the latest.")
        }
        .focusable()
        .focused($graphFocused)
        .onKeyPress(.leftArrow) { step(forward: false); return .handled }
        .onKeyPress(.rightArrow) { step(forward: true); return .handled }
        .onKeyPress(.escape) {
            guard inspection != nil else { return .ignored }
            inspection = nil
            hover = nil
            return .handled
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(activity.rawValue) history")
        .accessibilityValue(available ? historyValue(selected: selected, peak: chart.peak) : missing)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: step(forward: true)
            case .decrement: step(forward: false)
            @unknown default: break
            }
        }
        .overlay {
            if !available {
                Text(missing).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func historyValue(selected: MacReading?, peak: Double) -> String {
        guard let selected else {
            return "Peak \(activity.isTransfer ? MacReading.rate(peak) : MacReading.percent(peak))"
        }
        let time = selected.date.formatted(.dateTime.hour().minute().second())
        let primary = activity.primary(selected)
        switch activity {
        case .cpu: return "\(time), \(MacReading.percent(primary))"
        case .memory: return "\(time), \(MacReading.ram(selected.memory?.used))"
        case .network: return "\(time), download \(MacReading.rate(primary)), upload \(MacReading.rate(activity.secondary(selected)))"
        case .disk: return "\(time), read \(MacReading.rate(primary)), write \(MacReading.rate(activity.secondary(selected)))"
        }
    }

    private func coreUsage(_ cores: [Double?]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Logical processors").font(.headline)
            if let cpu = readings.last?.cpu { CoreGroupReadings(cpu: cpu) }
            MacProcessorGrid(cores: cores)
            appButton
        }
        .padding(16)
        .frame(width: 360)
    }

    private func memoryDetails(_ reading: MacReading) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Memory").font(.headline)
            MacMemoryBreakdown(reading: reading)
            Divider()
            Text("macOS uses spare RAM to cache files. Pressure shows how well it’s meeting demand. If pressure stays elevated, check which apps are using memory.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            appButton
        }
        .monospacedDigit()
        .padding(16)
        .frame(width: 300)
    }

    private var appButton: some View {
        Button(activity == .cpu ? "Show apps by CPU" : "Show apps by memory", systemImage: "arrow.down") {
            showingDetails = false
            showApps()
        }
        .buttonStyle(.link)
        .disabled(!sampling)
    }
}

struct MacProcessorGrid: View {
    let cores: [Double?]
    var compact = false

    var body: some View {
        let count = compact ? 3 : 2
        let rows = min(compact ? 5 : 12, (cores.count + count - 1) / count)
        let rowHeight: CGFloat = 18
        let spacing: CGFloat = compact ? 4 : 8
        ScrollView {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: count), spacing: spacing) {
                ForEach(cores.indices, id: \.self) { index in
                    HStack(spacing: compact ? 4 : 6) {
                        Text("\(index + 1)").foregroundStyle(.secondary).frame(width: compact ? 16 : 20, alignment: .trailing)
                        ProgressView(value: cores[index] ?? 0)
                        Text(MacReading.percent(cores[index])).frame(width: compact ? 34 : 40, alignment: .trailing)
                    }
                    .font((compact ? Font.caption : .callout).monospacedDigit())
                    .frame(height: rowHeight)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Processor \(index + 1)")
                    .accessibilityValue(MacReading.percent(cores[index]))
                }
            }
        }
        .frame(height: CGFloat(rows) * rowHeight + CGFloat(max(0, rows - 1)) * spacing)
    }
}

struct MacMemoryBreakdown: View {
    let reading: MacReading
    var showsPressureAndSwap = true

    var body: some View {
        if let memory = reading.memory {
            if showsPressureAndSwap { memoryRow("Pressure", reading.pressure ?? "Unavailable") }
            memoryRow("Wired", MacReading.ram(memory.wired))
            memoryRow("Compressed", MacReading.ram(memory.compressed))
            memoryRow("Cached files", MacReading.ram(memory.cached))
            if showsPressureAndSwap { memoryRow("Swap on disk", MacReading.ram(reading.swap)) }
        }
    }

    private func memoryRow(_ name: String, _ value: String) -> some View {
        HStack {
            Text(name).foregroundStyle(.secondary)
            Spacer()
            Text(value)
        }
        .accessibilityElement(children: .combine)
    }
}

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
        case .network: "Wi-Fi and Ethernet traffic, including local transfers. Loopback and VPN tunnels are excluded."
        case .disk: "Read and write traffic across all reporting block storage devices, including external disks."
        }
    }

    var isTransfer: Bool { self == .network || self == .disk }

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
    let activity: MacActivity
    let readings: [MacReading]
    let duration: TimeInterval
    let sampling: Bool
    @Binding var inspection: Date?
    let showApps: () -> Void
    @Environment(\.colorScheme) private var scheme
    @UpkeepState private var hover: Date?
    @UpkeepState private var showingDetails = false
    @FocusState private var graphFocused: Bool

    private var tint: Color {
        switch activity {
        case .cpu: UpkeepPalette.accent(in: scheme)
        case .memory: .purple
        case .network: scheme == .dark ? .teal : Color(red: 0, green: 0.48, blue: 0.52)
        case .disk: scheme == .dark ? .orange : Color(red: 0.78, green: 0.35, blue: 0.04)
        }
    }

    private func nearest(to selection: Date?) -> MacReading? {
        guard let selection, let first = readings.first, selection >= first.date else { return nil }
        let nearest = readings.min { abs($0.date.timeIntervalSince(selection)) < abs($1.date.timeIntervalSince(selection)) }
        guard let nearest, abs(nearest.date.timeIntervalSince(selection)) <= 3 else { return nil }
        return nearest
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
        let peak = readings.reduce(0.0) {
            max($0, activity.primary($1) ?? 0, activity.secondary($1) ?? 0)
        }
        VStack(alignment: .leading, spacing: 9) {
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
                } else if activity == .memory, let memory = reading?.memory {
                    Button {
                        showingDetails = true
                    } label: {
                        Label(memory.pressure.map { "\($0) pressure" } ?? "Details", systemImage: "info.circle")
                    }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    .help("Show memory pressure, wired memory, compression and swap")
                    .popover(isPresented: $showingDetails, arrowEdge: .leading) {
                        memoryDetails(memory)
                    }
                } else if activity.isTransfer, peak > 0 {
                    Text("Peak \(MacReading.rate(peak))")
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
            graph(selected: point, peak: peak)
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
                detail("Swap", MacReading.ram(reading?.memory?.swap))
            }
        case .network, .disk:
            let network = activity == .network
            HStack(spacing: 12) {
                transfer(network ? "Download" : "Read", value: reading.flatMap(activity.primary), secondary: false)
                transfer(network ? "Upload" : "Write", value: reading.flatMap(activity.secondary), secondary: true)
            }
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

    private func transfer(_ label: String, value: Double?, secondary: Bool) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 5) {
                Path { line in
                    line.move(to: CGPoint(x: 0, y: 1))
                    line.addLine(to: CGPoint(x: 15, y: 1))
                }
                .stroke(secondary ? Color.secondary : tint,
                        style: StrokeStyle(lineWidth: 2, dash: secondary ? [3, 2] : []))
                .frame(width: 15, height: 2)
                Text(label).font(.caption).foregroundStyle(.secondary)
            }
            Text(MacReading.rate(value)).font(.system(size: 17, weight: .semibold))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func graph(selected: MacReading?, peak: Double) -> some View {
        let end = readings.last?.date ?? Date()
        let span = min(duration, max(10, end.timeIntervalSince(readings.first?.date ?? end)))
        let start = end.addingTimeInterval(-span)
        let maxValue = activity.isTransfer ? max(1, peak) : 1
        let available = (selected ?? readings.last).flatMap(activity.primary) != nil
        let missing: String
        if selected != nil { missing = "No reading at this time" }
        else if !sampling { missing = "Paused" }
        else if readings.last?.startsInterval != false { missing = "Sampling…" }
        else { missing = "Reading unavailable" }
        return GeometryReader { geometry in
            // Draw a bounded path per series instead of creating a view and
            // accessibility node for every sample on every refresh.
            Canvas { context, size in
                func x(_ date: Date) -> CGFloat { size.width * date.timeIntervalSince(start) / span }
                func y(_ value: Double) -> CGFloat { size.height * (1 - value / maxValue) }
                var guides = Path()
                for height in [0.0, size.height / 2, size.height] {
                    guides.move(to: CGPoint(x: 0, y: height))
                    guides.addLine(to: CGPoint(x: size.width, y: height))
                }
                context.stroke(guides, with: .color(.primary.opacity(0.09)), lineWidth: 0.7)
                var line = Path(), fill = Path(), secondary = Path()
                var lastX: CGFloat?
                for reading in readings {
                    let currentX = x(reading.date)
                    let value = activity.primary(reading)
                    // Missing readings and restarts leave a gap, never a
                    // fabricated line through a paused period.
                    if reading.startsInterval || value == nil {
                        if let lastX { fill.addLine(to: CGPoint(x: lastX, y: size.height)) }
                        lastX = nil
                    }
                    guard let value else { continue }
                    let point = CGPoint(x: currentX, y: y(value))
                    if lastX == nil {
                        line.move(to: point)
                        fill.move(to: CGPoint(x: currentX, y: size.height))
                    } else {
                        line.addLine(to: point)
                    }
                    fill.addLine(to: point)
                    if let other = activity.secondary(reading) {
                        let point = CGPoint(x: currentX, y: y(other))
                        if lastX == nil { secondary.move(to: point) } else { secondary.addLine(to: point) }
                    }
                    lastX = currentX
                }
                if let lastX { fill.addLine(to: CGPoint(x: lastX, y: size.height)) }
                let color = tint
                let gradient = Gradient(colors: [color.opacity(0.24), color.opacity(0.03)])
                context.fill(fill, with: .linearGradient(gradient, startPoint: .zero,
                                                         endPoint: CGPoint(x: 0, y: size.height)))
                context.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 1.7, lineJoin: .round))
                context.stroke(secondary, with: .color(.secondary),
                               style: StrokeStyle(lineWidth: 1.5, lineJoin: .round, dash: [4, 3]))
                if let selected {
                    let position = x(selected.date)
                    context.fill(Path(CGRect(x: position, y: 0, width: 1, height: size.height)),
                                 with: .color(.secondary.opacity(0.65)))
                    if let value = activity.primary(selected) {
                        context.fill(Path(ellipseIn: CGRect(x: position - 3, y: y(value) - 3, width: 6, height: 6)),
                                     with: .color(color))
                    }
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case let .active(location):
                    if inspection == nil {
                        hover = start.addingTimeInterval(span * location.x / max(1, geometry.size.width))
                    }
                case .ended: hover = nil
                }
            }
            .onTapGesture { location in
                let date = start.addingTimeInterval(span * location.x / max(1, geometry.size.width))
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
        .accessibilityValue(available ? historyValue(selected: selected, peak: peak) : missing)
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
            ScrollView {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                    ForEach(cores.indices, id: \.self) { index in
                        HStack(spacing: 6) {
                            Text("\(index + 1)").foregroundStyle(.secondary).frame(width: 20, alignment: .trailing)
                            ProgressView(value: cores[index] ?? 0)
                            Text(MacReading.percent(cores[index])).frame(width: 40, alignment: .trailing)
                        }
                        .font(.callout.monospacedDigit())
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Processor \(index + 1)")
                        .accessibilityValue(MacReading.percent(cores[index]))
                    }
                }
            }
            .frame(height: min(300, 25 * CGFloat((cores.count + 1) / 2)))
            appButton
        }
        .padding(16)
        .frame(width: 360)
    }

    private func memoryDetails(_ memory: MacReading.Memory) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Memory").font(.headline)
            memoryRow("Pressure", memory.pressure ?? "Unavailable")
            memoryRow("Wired", MacReading.ram(memory.wired))
            memoryRow("Compressed", MacReading.ram(memory.compressed))
            memoryRow("Cached files", MacReading.ram(memory.cached))
            memoryRow("Swap on disk", MacReading.ram(memory.swap))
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

    private func memoryRow(_ name: String, _ value: String) -> some View {
        HStack {
            Text(name).foregroundStyle(.secondary)
            Spacer()
            Text(value)
        }
        .accessibilityElement(children: .combine)
    }
}

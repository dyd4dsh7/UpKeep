import AppKit
import SwiftUI

/// Only while Running Apps is visible. Names and process counters are
/// discarded on close. A collapsed list never starts the process sampler.
struct RunningAppActivityView: View {
    let interval: Int?
    @Binding var order: AppActivity.Order
    var compact = false
    @UpkeepState private var apps: [AppActivity]?
    @UpkeepState private var measuring = true
    @UpkeepState private var openFailed = false

    private var hasEnergy: Bool { apps?.contains { $0.watts != nil } ?? false }
    private var rows: [AppActivity] {
        (apps ?? []).filter { app in
            switch order {
            case .memory: true
            case .cpu: app.cpu != nil
            case .energy: app.watts != nil
            }
        }.sorted { lhs, rhs in
            switch order {
            case .memory where lhs.memory != rhs.memory: return lhs.memory > rhs.memory
            case .energy where lhs.watts != rhs.watts: return (lhs.watts ?? 0) > (rhs.watts ?? 0)
            case .cpu where lhs.cpu != rhs.cpu: return (lhs.cpu ?? 0) > (rhs.cpu ?? 0)
            default: return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Picker("Sort apps by", selection: $order) {
                    ForEach(AppActivity.Order.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden()
                .frame(width: compact ? 194 : 234)
                Spacer()
                Button("Activity Monitor", systemImage: "arrow.up.forward.app") {
                    let url = URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app")
                    openFailed = !NSWorkspace.shared.open(url)
                }.controlSize(.small).labelStyle(.iconOnly)
                    .help("Open Activity Monitor")
            }
            if openFailed { Text("Couldn’t open Activity Monitor.").foregroundStyle(.secondary) }
            if let apps, !apps.isEmpty, !rows.isEmpty {
                let showPower = order == .energy || (!compact && hasEnergy)
                Grid(alignment: .leading, horizontalSpacing: compact ? 10 : 18, verticalSpacing: compact ? 6 : 9) {
                    GridRow {
                        Text("App").frame(maxWidth: .infinity, alignment: .leading)
                        if !compact { Text("Processes").gridColumnAlignment(.trailing) }
                        Text("CPU").gridColumnAlignment(.trailing)
                        if !compact || order != .energy { Text("Memory").gridColumnAlignment(.trailing) }
                        if showPower { Text("CPU power").gridColumnAlignment(.trailing) }
                    }.font(.caption).foregroundStyle(.secondary)
                    ForEach(rows.prefix(5)) { app in
                        GridRow {
                            Text(app.name).lineLimit(1).truncationMode(.middle)
                                .help("\(app.name) · \(app.processes) processes")
                            if !compact { Text(app.processes.formatted()) }
                            Text(app.cpu?.formatted(.percent.precision(.fractionLength(1))) ?? "—")
                            if !compact || order != .energy { Text(MacReading.ram(app.memory)) }
                            if showPower {
                                Text(app.watts.map { $0 < 1 ? "\(Int(($0 * 1000).rounded())) mW" :
                                    MenuBarMetric.power.formatted($0) } ?? "—")
                            }
                        }.accessibilityElement(children: .combine)
                    }
                }
                .monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.8)
                Text(showPower ? "Includes matching app helpers. CPU power is an interval average, excluding graphics and display. 100% CPU is one core." :
                       "Includes matching app helpers. Memory is the combined physical footprint. 100% CPU is one core.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text(status).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(minHeight: interval == nil && apps == nil ? 0 : (compact ? 190 : 216), alignment: .top)
        .task(id: interval) {
            guard let interval else { return }
            let sampler = AppActivitySampler()
            measuring = true
            var first = true
            while !Task.isCancelled {
                let start = ContinuousClock.now
                let next = await sampler.read(AppActivitySampler.Root.running())
                guard !Task.isCancelled else { return }
                apps = next
                measuring = first
                let delay = first ? 1 : interval
                first = false
                do { try await Task.sleep(until: start + .seconds(delay), tolerance: .milliseconds(80), clock: .continuous) }
                catch { return }
            }
        }
    }

    private var status: String {
        if interval == nil { return "Sampling paused" }
        if apps == nil || measuring { return "Measuring apps…" }
        if order == .energy { return "This Mac isn’t reporting CPU energy for these apps. Use CPU to compare processor activity." }
        return "No app readings available"
    }
}

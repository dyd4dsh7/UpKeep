import Foundation

/// Local observations, not a diagnosis. Only compare readings from the same
/// uninterrupted sampling period. History can contain pin-only samples.
struct ActivityInsight: Identifiable {
    enum Action {
        case cpu, memory, energy, cleaner, storage, graphics
    }
    let id: String
    let title: String
    let message: String
    let symbol: String
    let action: Action

    static func current(_ readings: [MacReading], limits: MonitorAlerts) -> [ActivityInsight] {
        guard let now = readings.last else { return [] }
        // Keep a view into the current interval. Copying five minutes of
        // device and processor data on every refresh is unnecessary.
        var start = readings.endIndex
        for index in readings.indices.reversed() {
            if now.date.timeIntervalSince(readings[index].date) > 300 { break }
            start = index
            if readings[index].startsInterval { break }
        }
        let recent = readings[start...].reversed()
        var findings = [ActivityInsight]()
        if let power = now.power, power.thermalState == .serious || power.thermalState == .critical {
            findings.append(.init(id: "thermal", title: "High thermal load",
                                  message: "macOS reports a \(power.thermalLabel.lowercased()) thermal state. Check which apps are drawing CPU power.",
                                  symbol: "thermometer.high", action: .energy))
        }
        if let pressure = now.pressure, pressure == "Critical" || pressure == "Elevated" {
            findings.append(.init(id: "pressure", title: "\(pressure) memory pressure",
                                  message: "macOS is working harder to make memory available. Review the largest apps.",
                                  symbol: "memorychip", action: .memory))
        }

        func load(_ metric: MenuBarMetric, limit: Double, action: Action) {
            guard let latest = metric.level(now), latest >= min(limit, 0.7) else { return }
            for sample in recent {
                guard let value = metric.level(sample), value >= limit else { break }
                guard now.date.timeIntervalSince(sample.date) >= 20 else { continue }
                findings.append(.init(id: metric.rawValue, title: "Sustained \(metric.title) use",
                                      message: "\(metric.title) has stayed at or above \(MacReading.percent(limit)) for at least 20 seconds.",
                                      symbol: metric == .cpu ? "cpu" : "display", action: action))
                return
            }
            guard latest >= 0.7 else { return }
            let baseline = recent.dropFirst().prefix { now.date.timeIntervalSince($0.date) <= 60 && metric.level($0) != nil }
            guard baseline.count >= 5, let oldest = baseline.last, now.date.timeIntervalSince(oldest.date) >= 15 else { return }
            let values = baseline.compactMap(metric.level).sorted()
            let median = values[values.count / 2]
            guard latest - median >= 0.45 else { return }
            findings.append(.init(id: metric.rawValue, title: "\(metric.title) spike",
                                  message: "\(MacReading.percent(latest)) now, compared with a recent median of \(MacReading.percent(median)).",
                                  symbol: "waveform.path.ecg", action: action))
        }
        load(.cpu, limit: limits.enabled.contains(.cpu) ? Double(limits[.cpu]) / 100 : 0.85, action: .cpu)
        load(.gpu, limit: 0.9, action: .graphics)

        if let current = now.swap,
           let first = recent.prefix(while: { $0.swap != nil }).last, let previous = first.swap,
           current > previous, current - previous >= 256 * 1_024 * 1_024 {
            let amount = MacReading.ram(current - previous)
            let seconds = Int(now.date.timeIntervalSince(first.date))
            findings.append(.init(id: "swap", title: "Swap is growing",
                                  message: "Swap use increased by \(amount) in \(seconds) seconds.",
                                  symbol: "arrow.left.arrow.right", action: .memory))
        }

        func disk(_ capacity: MacReading.Storage, startup: Bool) {
            let drive = startup ? "Startup disk" : now.driveName
            let threshold = limits.enabled.contains(.storage) && (!startup || now.volumeID == nil)
                ? limits[.storage] * 1_000_000_000 : min(20_000_000_000, capacity.total / 10)
            let low = capacity.available < threshold
            var most = capacity.available
            for sample in recent {
                guard let size = startup ? sample.storage : sample.capacity, size.total == capacity.total,
                      startup || sample.volumeID == now.volumeID else { break }
                most = max(most, size.available)
            }
            let loss = most - capacity.available
            guard low || loss >= 2_000_000_000 else { return }
            let text = low ? "\(CleanupScan.size(Int64(capacity.available))) free on \(drive)." :
                "\(drive) has \(CleanupScan.size(Int64(loss))) less free space than earlier in the last five minutes."
            findings.append(.init(id: startup ? "startup" : "drive", title: low ? "Low free space" : "Free space fell quickly",
                                  message: text, symbol: "internaldrive", action: startup ? .cleaner : .storage))
        }
        if let startup = now.storage { disk(startup, startup: true) }
        if now.volumeID != nil, let other = now.capacity { disk(other, startup: false) }
        return findings
    }
}

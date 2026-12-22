import Foundation

/// Only the dashboard keeps a time series. A pinned menu bar item needs
/// just its latest value and the counters for the next interval.
enum MenuBarMetric: String, CaseIterable, Sendable {
    case off = "Off"
    case cpu = "CPU"
    case memory = "Memory"
    case network = "Network"
    case disk = "Disk activity"

    func title(for reading: MacReading?) -> String {
        switch self {
        case .off: ""
        case .cpu: "CPU \(MacReading.percent(reading?.cpu?.usage))"
        case .memory: "RAM \(MacReading.percent(reading?.memory?.fraction))"
        case .network: "↓ \(MacReading.rate(reading?.network?.incoming))  ↑ \(MacReading.rate(reading?.network?.outgoing))"
        case .disk: "R \(MacReading.rate(reading?.disk?.incoming))  W \(MacReading.rate(reading?.disk?.outgoing))"
        }
    }
}

struct MacReading: Sendable {
    struct CPU: Sendable {
        let user: Double
        let system: Double
        let cores: [Double?]
        var usage: Double { user + system }
    }

    struct Memory: Sendable {
        let used: UInt64
        let total: UInt64
        let cached: UInt64
        let wired: UInt64
        let compressed: UInt64
        let swap: UInt64?
        let pressure: String?
        var fraction: Double { Double(used) / Double(total) }
    }

    struct Rates: Sendable {
        let incoming: Double
        let outgoing: Double
    }

    struct Storage: Sendable {
        let available: Int
        let total: Int
    }

    struct Power: Sendable {
        let source: String?
        let charge: Double?
        let charging: Bool
        let lowPower: Bool
        let thermalState: ProcessInfo.ThermalState

        var symbol: String {
            if charging { return "battery.100percent.bolt" }
            let level = Int(((charge ?? 0) * 4).rounded()) * 25
            return "battery.\(level)percent"
        }
    }

    let date: Date
    let startsInterval: Bool
    var cpu: CPU?
    var memory: Memory?
    var network: Rates?
    var disk: Rates?
    var storage: Storage?
    var power: Power?

    static func percent(_ fraction: Double?) -> String {
        fraction?.formatted(.percent.precision(.fractionLength(0))) ?? "—"
    }

    static func ram(_ bytes: UInt64?) -> String {
        guard let bytes else { return "—" }
        return ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .memory)
    }

    static func rate(_ bytesPerSecond: Double?) -> String {
        guard let bytesPerSecond else { return "—" }
        let units = ["B/s", "KB/s", "MB/s", "GB/s", "TB/s"]
        var value = bytesPerSecond
        var unit = 0
        while value >= 1_000, unit < units.count - 1 {
            value /= 1_000
            unit += 1
        }
        let digits = unit > 0 && value < 100 ? 1 : 0
        return value.formatted(.number.precision(.fractionLength(0...digits))) + " " + units[unit]
    }
}

import Foundation

struct MacReading: Sendable {
    struct CPU: Sendable {
        let user: Double
        let system: Double
        let cores: [Double?]
        var usage: Double { user + system }
        var groups: [CoreGroup] = []
    }

    struct CoreGroup: Sendable, Identifiable {
        var id: String { name }
        let name: String
        let indices: [Int]
        func load(_ cpu: CPU) -> Double? {
            let values = indices.compactMap { cpu.cores.indices.contains($0) ? cpu.cores[$0] : nil }
            return values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
        }
    }

    struct DeviceRate: Identifiable, Sendable {
        let id: UInt64
        let name: String
        let rates: Rates?
    }

    struct Accessory: Identifiable, Sendable {
        let id: UInt64
        let name: String
        let fraction: Double
    }

    struct Memory: Sendable {
        let used: UInt64
        let total: UInt64
        let cached: UInt64
        let wired: UInt64
        let compressed: UInt64
        var fraction: Double { Double(used) / Double(total) }
    }

    struct Rates: Sendable {
        let incoming: Double
        let outgoing: Double
    }

    struct Storage: Sendable {
        let available: Int
        let total: Int
        var reclaimable: Int?
        var used: Double { total > 0 ? 1 - Double(available) / Double(total) : 0 }
    }

    struct Drive: Sendable, Identifiable {
        let id: String
        let name: String
        let capacity: Storage
    }

    struct Graphics: Sendable, Identifiable {
        let id: UInt64
        let name: String
        let load: Double
        let renderer: Double?
        let tiler: Double?
        let sharedBytes: UInt64?
    }

    struct Sensors: Sendable {
        var cpu: Double?
        var gpu: Double?
        var battery: Double?
        var fans: [Int: Int] = [:]
        var watts: Double?
        var temperature: Double? { [cpu, gpu].compactMap { $0 }.max() }
        var rpm: Int? { fans.values.max() }
    }

    struct Connection: Identifiable, Equatable, Sendable {
        let id: String
        let name: String
        var title: String {
            name == id || name.hasSuffix("(\(id))") ? name : "\(name) (\(id))"
        }
    }

    struct Session: Sendable {
        var download = 0.0
        var upload = 0.0
        var started = Date()
    }

    struct Power: Sendable {
        let source: String?
        let charge: Double?
        let charging: Bool
        let lowPower: Bool
        let thermalState: ProcessInfo.ThermalState
        var onBattery = false
        var estimatedMinutes: Int?
        var health: String?
        var capacityFraction: Double?
        var capacityIsEstimate = true
        var cycles: Int?
        var systemWatts: Double?
        var adapterWatts: Double?
        /// Positive means charging. A connected adapter can be powering the Mac with no battery flow.
        var batteryWatts: Double?
        var batteryFlow: String? {
            guard let batteryWatts else { return nil }
            if abs(batteryWatts) < 0.05 { return "Idle" }
            return (batteryWatts < 0 ? "Discharging at " : "Charging at ") + MenuBarMetric.power.formatted(abs(batteryWatts))
        }

        var batteryStatus: String {
            guard let charge else { return source ?? "Unavailable" }
            if charging { return "Charging" }
            if onBattery { return "On battery" }
            guard source != nil else { return "Battery" }
            return charge == 1 ? "Fully charged" : "Plugged in"
        }

        var estimate: String? {
            guard let estimatedMinutes, estimatedMinutes > 0 else { return nil }
            return "\(MacReading.duration(minutes: estimatedMinutes)) \(charging ? "to full" : "left")"
        }

        var detail: String {
            var parts = [batteryStatus]
            if let charge, charge < 1, source != nil, !onBattery, !charging {
                parts.append("Not charging")
            }
            if let estimate { parts.append(estimate) }
            if lowPower { parts.append("Low Power Mode") }
            return parts.joined(separator: " · ")
        }

        var summary: String {
            guard let charge else { return detail }
            return "Battery \(MacReading.percent(charge)) · \(detail)"
        }

        var thermalLabel: String {
            switch thermalState {
            case .nominal: "Normal"
            case .fair: "Fair"
            case .serious: "Serious"
            case .critical: "Critical"
            @unknown default: "Unavailable"
            }
        }

        var symbol: String {
            guard let charge else { return "bolt" }
            if charging { return "battery.100percent.bolt" }
            let level = Int((charge * 4).rounded()) * 25
            return "battery.\(level)percent"
        }
    }

    let date: Date
    var startsInterval: Bool
    /// New counters may need a baseline even during a continuous chart.
    var measuringRates = false
    var networkChanged = false
    var sampling: Bool { startsInterval || measuringRates }
    var savingEnergy = false
    var graphics: [Graphics] = []
    var gpu: Graphics? { graphics.max { $0.load < $1.load } }
    var sensors: Sensors?
    var watts: Double? { power?.systemWatts ?? sensors?.watts }
    var drives: [Drive] = []
    var volumeID: String?
    var selectedDrive: Drive? { drives.first { $0.id == volumeID } }
    var capacity: Storage? { volumeID == nil ? storage : selectedDrive?.capacity }
    var driveName: String { volumeID == nil ? "Startup disk" : selectedDrive?.name ?? "Drive offline" }
    var networkLabel: String?
    var networkDevices: [DeviceRate] = []
    var diskDevices: [DeviceRate] = []
    var accessories: [Accessory] = []
    var lowestAccessory: Accessory? { accessories.min { $0.fraction < $1.fraction } }
    var session: Session?
    var cpu: CPU?
    var memory: Memory?
    var swap: UInt64?
    var pressure: String?
    var network: Rates?
    var disk: Rates?
    var storage: Storage?
    var power: Power?
    var uptimeMinutes: Int?

    static func duration(minutes: Int?) -> String {
        guard let minutes else { return "—" }
        if minutes >= 1_440 { return "\(minutes / 1_440)d \(minutes / 60 % 24)h" }
        if minutes >= 60 { return "\(minutes / 60)h \(minutes % 60)m" }
        return minutes == 0 ? "<1m" : "\(minutes)m"
    }

    static func percent(_ fraction: Double?) -> String {
        fraction?.formatted(.percent.precision(.fractionLength(0))) ?? "—"
    }

    static func ram(_ bytes: UInt64?) -> String {
        guard let bytes else { return "—" }
        return ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .memory)
    }

    static func rate(_ bytesPerSecond: Double?, compact: Bool = false) -> String {
        guard let bytesPerSecond else { return "—" }
        return byteValue(bytesPerSecond, compact: compact) + (compact ? "" : "/s")
    }

    static func byteValue(_ bytes: Double, base: Double = 1_000, compact: Bool = true) -> String {
        let units = compact ? ["B", "K", "M", "G", "T", "P"] : [" B", " KB", " MB", " GB", " TB", " PB"]
        var value = bytes
        var unit = 0
        while value >= base, unit < units.count - 1 {
            value /= base
            unit += 1
        }
        let digits = unit > 0 && value < (compact ? 10 : 100) ? 1 : 0
        return value.formatted(.number.precision(.fractionLength(0...digits))) + units[unit]
    }
}

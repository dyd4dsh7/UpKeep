import Foundation

/// Raw values are stored in preferences. Keep legacy names stable.
enum MenuBarMetric: String, CaseIterable, Codable, Sendable {
    case cpu = "CPU"
    case gpu = "GPU"
    case memory = "Memory"
    case battery = "Battery & power"
    case storage = "Free space"
    case pressure = "RAM pressure"
    case swap = "Swap used"
    case thermals = "Thermals"
    case uptime = "Uptime"
    case network = "Network"
    case disk = "Disk activity"

    case temperature = "Temperature"
    case fan = "Fans"
    case power = "Power draw"
    case gpuMemory = "GPU memory"
    case batteryTime = "Battery time"
    case batteryFlow = "Battery rate"
    case accessories = "Bluetooth batteries"

    var title: String { self == .storage ? "Disk space" : rawValue }
    var shortName: String {
        switch self {
        case .cpu, .gpu: rawValue
        case .memory: "RAM"
        case .storage: "Disk"
        case .pressure: "Pressure"
        case .battery: "Battery"
        case .swap: "Swap"
        case .thermals: "Thermal"
        case .uptime: "Up"
        case .network: "Net"
        case .disk: "I/O"
        case .temperature: "Temp"
        case .fan: "Fan"
        case .power: "Power"
        case .gpuMemory: "GPU RAM"
        case .batteryTime: "Time"
        case .batteryFlow: "Battery"
        case .accessories: "BT"
        }
    }

    var sensor: Bool { self == .temperature || self == .fan }
    var supportsChart: Bool { ![.thermals, .pressure, .uptime, .accessories, .batteryTime, .batteryFlow].contains(self) }

    func permitted(by options: MonitorPreferences) -> Bool {
        (!sensor || options.sensors) && (self != .accessories || options.readsAccessories)
    }

    func level(_ sample: MacReading) -> Double? {
        switch self {
        case .cpu: sample.cpu?.usage
        case .gpu: sample.gpu?.load
        case .gpuMemory: sample.gpu?.sharedBytes.map { Double($0) }
        case .accessories: sample.lowestAccessory?.fraction
        case .batteryTime: sample.power?.estimatedMinutes.flatMap { $0 > 0 ? Double($0) : nil }
        case .batteryFlow: sample.power?.batteryWatts
        case .memory: sample.memory?.fraction
        case .battery: sample.power?.charge
        case .storage: sample.capacity?.used
        case .swap: sample.swap.map { Double($0) }
        case .network: sample.network?.incoming
        case .disk: sample.disk?.incoming
        case .temperature: sample.sensors?.temperature
        case .fan: sample.sensors?.rpm.map(Double.init)
        case .power: sample.watts
        case .thermals, .pressure, .uptime: nil
        }
    }

    func otherLevel(_ sample: MacReading) -> Double? {
        switch self {
        case .network: sample.network?.outgoing
        case .disk: sample.disk?.outgoing
        default: nil
        }
    }

    var scale: Double? {
        switch self {
        case .cpu, .gpu, .memory, .battery, .storage: 1
        case .temperature: 110
        default: nil
        }
    }

    func formatted(_ number: Double?) -> String {
        guard let number, number.isFinite, number >= 0 || self == .batteryFlow else { return "—" }
        switch self {
        case .cpu, .gpu, .memory, .storage, .battery, .accessories: return MacReading.percent(number)
        case .batteryTime: return MacReading.duration(minutes: Int(number))
        case .batteryFlow:
            let sign = abs(number) < 0.05 ? "" : number < 0 ? "−" : "+"
            return sign + MenuBarMetric.power.formatted(abs(number))
        case .network, .disk: return MacReading.rate(number)
        case .temperature: return "\(Int(number.rounded()))°C"
        case .fan: return "\(Int(number.rounded())) rpm"
        case .power: return number.formatted(.number.precision(.fractionLength(0...1))) + " W"
        case .swap, .gpuMemory: return MacReading.ram(UInt64(min(number, Double(Int64.max))))
        case .thermals, .pressure, .uptime: return "—"
        }
    }

    var needsInterval: Bool { self == .cpu || self == .network || self == .disk }

    static func saved(in defaults: UserDefaults) -> Set<Self> {
        // An explicit empty selection must win over an older single pin.
        if let choices = defaults.stringArray(forKey: "menuBarMetrics") {
            return Set(choices.compactMap(Self.init(rawValue:)))
        }
        guard let old = defaults.string(forKey: "menuBarMetric") else { return [] }
        if old == "CPU & Memory" { return [.cpu, .memory] }
        return Self(rawValue: old).map { [$0] } ?? []
    }
}

/// Keep redraws independent of the dashboard and of raw process data.
struct MenuBarValue: Equatable, Sendable {
    let metric: MenuBarMetric
    let text: String
    var secondLine: String?
    var symbol: String?
    let description: String

    var trend: [UInt8?] = []
    var unavailable = false

    init(_ metric: MenuBarMetric, reading: MacReading?, usedPercent: Bool = false) {
        self.metric = metric
        switch metric {
        case .cpu:
            text = MacReading.percent(reading?.cpu?.usage)
            description = "CPU \(text)"
        case .gpu:
            text = MacReading.percent(reading?.gpu?.load)
            description = "GPU \(text)"
            unavailable = reading != nil && reading?.gpu == nil
        case .gpuMemory:
            let size = reading?.gpu?.sharedBytes
            text = size.map { MacReading.byteValue(Double($0), base: 1024) } ?? "—"
            description = "GPU memory \(MacReading.ram(size))"
            unavailable = reading != nil && size == nil
        case .batteryTime:
            let power = reading?.power
            if let minutes = power?.estimatedMinutes, minutes > 0 {
                text = (power?.charging == true ? "+" : "") + MacReading.duration(minutes: minutes)
            } else {
                text = power?.charge == nil ? "—" : power?.charging == true || power?.onBattery == true ? "…" : "AC"
            }
            description = power?.estimate ?? power?.detail ?? "Time unavailable"
            unavailable = reading != nil && power?.charge == nil
        case .batteryFlow:
            let watts = reading?.power?.batteryWatts
            text = metric.formatted(watts).replacingOccurrences(of: " ", with: "")
            description = reading?.power?.batteryFlow ?? "Battery rate unavailable"
            unavailable = reading != nil && watts == nil
        case .accessories:
            let item = reading?.lowestAccessory
            text = MacReading.percent(item?.fraction)
            description = item.map { "\($0.name) \(MacReading.percent($0.fraction))" } ?? "No Bluetooth battery reported"
            unavailable = reading != nil && item == nil
        case .temperature, .power, .fan:
            let value = reading.flatMap(metric.level)
            let amount = metric.formatted(value)
            description = "\(metric.title) \(amount)"
            text = amount.replacingOccurrences(of: " rpm", with: "").replacingOccurrences(of: " W", with: "W")
            unavailable = reading != nil && value == nil
        case .memory:
            text = MacReading.percent(reading?.memory?.fraction)
            description = "RAM \(text)"
        case .battery:
            let power = reading?.power
            if let charge = power?.charge {
                symbol = power?.symbol
                text = MacReading.percent(charge)
            } else {
                symbol = "bolt"
                text = power?.source ?? "—"
            }
            description = power?.summary ?? "Power unavailable"
        case .storage:
            let capacity = reading?.capacity
            let free = capacity.map { CleanupScan.size(Int64($0.available)) } ?? "—"
            let used = MacReading.percent(capacity?.used)
            text = usedPercent ? used : capacity.map { MacReading.byteValue(Double($0.available)) } ?? "—"
            description = "\(reading?.driveName ?? "Disk") · \(used) used · \(free) available"
        case .pressure:
            let pressure = reading?.pressure ?? "—"
            text = switch pressure {
            case "Normal": "OK"
            case "Elevated": "High"
            default: pressure
            }
            description = "RAM pressure \(pressure)"
        case .swap:
            text = reading?.swap.map { MacReading.byteValue(Double($0), base: 1_024) } ?? "—"
            description = "Swap \(MacReading.ram(reading?.swap))"
        case .thermals:
            symbol = "thermometer.medium"
            text = reading?.power?.thermalLabel ?? "—"
            description = "Thermals \(text)"
        case .uptime:
            text = MacReading.duration(minutes: reading?.uptimeMinutes)
            description = "Uptime \(text)"
        case .network, .disk:
            let network = metric == .network
            let rates = network ? reading?.network : reading?.disk
            let first = MacReading.rate(rates?.incoming)
            let second = MacReading.rate(rates?.outgoing)
            text = "\(network ? "↓" : "R") \(MacReading.rate(rates?.incoming, compact: true))"
            secondLine = "\(network ? "↑" : "W") \(MacReading.rate(rates?.outgoing, compact: true))"
            description = network ? "Download \(first) · Upload \(second)" : "Read \(first) · Write \(second)"
        }
    }
}

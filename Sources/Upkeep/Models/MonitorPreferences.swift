import Foundation

/// The existing enabled set stays independent of display order, so turning a
/// reading off and back on doesn't lose the user's position or style.
struct MonitorPreferences: Codable, Equatable, Sendable {
    enum Style: String, Codable, CaseIterable, Sendable {
        case standard = "Value"
        case mini = "Mini"
        case chart = "Graph"
    }

    enum Spacing: String, Codable, CaseIterable, Sendable {
        case tight = "Tight"
        case regular = "Regular"
        case wide = "Wide"

        var points: CGFloat {
            switch self {
            case .tight: 3
            case .regular: 5
            case .wide: 9
            }
        }
    }

    var order = MenuBarMetric.allCases
    var styles: [MenuBarMetric: Style] = [:]
    var spacing = Spacing.regular
    var limit = 0
    var hideUpdateIcon = false
    var menuOnly = false
    var seconds = 5
    var saveEnergy = true
    var sensors = false
    var sources = MonitorSources()
    var alerts = MonitorAlerts()

    // Optional additions keep existing v1 preferences readable, including custom pin order.
    private var appearance: MenuAppearance?
    var design: MenuAppearance {
        get { appearance ?? .init() }
        set { appearance = newValue }
    }
    private var automaticRefresh: Bool?
    var adaptive: Bool {
        get { automaticRefresh ?? true }
        set { automaticRefresh = newValue }
    }
    var longHistory: Bool?
    var accessoryBatteries: Bool?
    var trackBatteryHealth: Bool?
    var keepsHistory: Bool { longHistory ?? true }
    var readsAccessories: Bool { accessoryBatteries == true }
    var recordsHealth: Bool { trackBatteryHealth == true }
    var backgroundSeconds: Int { adaptive ? 1 : seconds }

    static let essentials: [MenuBarMetric] = [.cpu, .gpu, .memory, .storage, .network, .battery]
    static let intervals = [1, 2, 5, 10]
    static let widths = [0, 160, 220, 300, 400]

    static func saved(in defaults: UserDefaults) -> Self {
        guard let data = defaults.data(forKey: "monitorPreferences.v1"),
              var value = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        var seen = Set<MenuBarMetric>()
        value.order = (value.order + MenuBarMetric.allCases).filter { seen.insert($0).inserted }
        if !intervals.contains(value.seconds) { value.seconds = 5 }
        // Resolve the legacy default once. A manual interval change must never
        // toggle Adaptive refresh, even when it returns to five seconds.
        if value.automaticRefresh == nil {
            value.automaticRefresh = value.seconds == 5 && value.saveEnergy
        }
        if !widths.contains(value.limit) { value.limit = 0 }
        var design = value.design
        design.sanitize()
        value.design = design
        value.alerts.sanitize()
        return value
    }
}

struct MonitorSources: Equatable, Codable, Sendable {
    /// "all", "primary", or a specific BSD interface. No IP addresses,
    /// network names or mount paths are needed to remember a selection.
    var network = "all"
    var volumeID: String?
    var usedPercent = false
}

struct MonitorAlerts: Codable, Equatable, Sendable {
    enum Rule: String, CaseIterable, Sendable, Codable {
        case cpu = "CPU usage"
        case memory = "Memory use"
        case temperature = "Temperature"
        case storage = "Low free space"

        var metric: MenuBarMetric {
            switch self {
            case .cpu: .cpu
            case .memory: .memory
            case .temperature: .temperature
            case .storage: .storage
            }
        }

        var unit: String {
            switch self {
            case .cpu, .memory: "%"
            case .temperature: "°C"
            case .storage: " GB"
            }
        }

        var range: ClosedRange<Int> {
            switch self {
            case .cpu, .memory: 50...100
            case .temperature: 50...110
            case .storage: 1...500
            }
        }
    }

    var enabled: Set<Rule> = []
    var thresholds: [Rule: Int] = [:]

    subscript(_ rule: Rule) -> Int {
        get { thresholds[rule] ?? (rule == .storage ? 20 : 90) }
        set { thresholds[rule] = min(rule.range.upperBound, max(rule.range.lowerBound, newValue)) }
    }

    mutating func sanitize() {
        for rule in Rule.allCases { self[rule] = self[rule] }
    }
}

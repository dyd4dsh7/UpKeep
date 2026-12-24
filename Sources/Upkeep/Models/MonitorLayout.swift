import Foundation

struct MenuAppearance: Codable, Equatable, Sendable {
    enum FontSize: String, Codable, CaseIterable, Sendable {
        case small = "Small", normal = "Default", large = "Large"
        var adjustment: CGFloat {
            switch self { case .small: -1; case .normal: 0; case .large: 1 }
        }
    }
    enum Graph: String, Codable, CaseIterable, Sendable {
        case bars = "Bars", line = "Line", area = "Area"
    }
    struct Format: Codable, Equatable, Sendable {
        var title = ""
        var size: FontSize = .normal
        var gap: MonitorPreferences.Spacing?
        var graph: Graph = .bars

        static func shortTitle(_ input: String) -> String {
            String(input.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) &&
                !CharacterSet.newlines.contains($0) }.prefix(10))
        }
    }

    var formats: [MenuBarMetric: Format] = [:]
    var colorTransfers = false
    var compress = true

    subscript(_ metric: MenuBarMetric) -> Format {
        get { formats[metric] ?? .init() }
        set { formats[metric] = newValue == .init() ? nil : newValue }
    }

    mutating func sanitize() {
        for (metric, format) in formats { self[metric].title = Format.shortTitle(format.title) }
    }
}

enum MonitorSlot: String, CaseIterable, Codable, Sendable {
    case laptop = "Laptop", desktop = "Desktop", external = "External Display"

    var symbol: String {
        switch self {
        case .laptop: "laptopcomputer"
        case .desktop: "desktopcomputer"
        case .external: "display.2"
        }
    }
}

/// A layout only changes presentation. Selecting one cannot enable sensors,
/// notifications, login items, or another drive or network connection.
struct MonitorLayout: Codable, Equatable, Sendable {
    var pins: Set<MenuBarMetric>
    var order: [MenuBarMetric]
    var styles: [MenuBarMetric: MonitorPreferences.Style]
    var design: MenuAppearance
    var gap: MonitorPreferences.Spacing
    var limit: Int
    var hideIcon: Bool
    var showCount: Bool
    var stacked: Bool
    var symbols: Bool
    var compact: Bool
    var usedPercent: Bool

    @MainActor init(_ settings: AppSettings) {
        let prefs = settings.monitorPreferences
        pins = settings.menuBarMetrics
        order = prefs.order
        styles = prefs.styles
        design = prefs.design
        gap = prefs.spacing
        limit = prefs.limit
        hideIcon = prefs.hideUpdateIcon
        showCount = settings.showMenuBarCount
        stacked = settings.stackMenuReadings
        symbols = settings.useMenuSymbols
        compact = settings.compactMenuDashboard
        usedPercent = prefs.sources.usedPercent
    }
}

extension AppSettings {
    func useMonitorLayout(_ layout: MonitorLayout) {
        let current = MonitorLayout(self)
        guard current != layout else { return }
        previousMonitorLayout = current
        var prefs = monitorPreferences
        var seen = Set<MenuBarMetric>()
        prefs.order = (layout.order + MenuBarMetric.allCases).filter { seen.insert($0).inserted }
        prefs.styles = layout.styles
        prefs.design = layout.design
        prefs.design.sanitize()
        prefs.spacing = layout.gap
        prefs.limit = MonitorPreferences.widths.contains(layout.limit) ? layout.limit : 0
        prefs.hideUpdateIcon = layout.hideIcon
        prefs.sources.usedPercent = layout.usedPercent
        monitorPreferences = prefs
        menuBarMetrics = layout.pins.filter { $0.permitted(by: prefs) }
        showMenuBarCount = layout.showCount
        stackMenuReadings = layout.stacked
        useMenuSymbols = layout.symbols
        compactMenuDashboard = layout.compact
    }

    func applyMonitorPreset(_ pins: [MenuBarMetric], mini: Bool = false) {
        var layout = MonitorLayout(self)
        layout.pins = Set(pins)
        if mini {
            layout.order = pins + layout.order.filter { !pins.contains($0) }
            for pin in pins { layout.styles[pin] = pin == .battery ? .standard : .mini }
            layout.gap = .tight
            layout.limit = 0
            layout.usedPercent = true
            layout.stacked = false
            layout.symbols = false
            layout.hideIcon = true
        }
        useMonitorLayout(layout)
        if !showMenuBarItem { showMenuBarItem = true }
    }
}

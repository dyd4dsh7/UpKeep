import Combine
import Foundation
import Observation

/// The window and the open popover share one sampler. A closed menu bar
/// item only asks for the counters the user chose to pin.
@MainActor
@Observable
final class MacMonitor {
    private(set) var readings: [MacReading] = []
    private(set) var menuReadings: [MacReading]?
    // AppKit listens to the pins separately. A changing pin must not
    // invalidate either chart, particularly when the window is paused.
    @ObservationIgnored @Published private(set) var menuValues: [MenuBarValue] = []
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var sampler: MacSampler?
    @ObservationIgnored private var warmingUp = false
    @ObservationIgnored private var dashboardInterval: Int?
    @ObservationIgnored private var resumingWindow = false
    @ObservationIgnored private var userPaused = false
    private(set) var awaitingDashboardSample = false
    @ObservationIgnored private var menuMetrics: Set<MenuBarMetric> = []
    @ObservationIgnored private var preferences = MonitorPreferences()
    @ObservationIgnored private var recent: [MacReading] = []
    @ObservationIgnored private var alertDelivery = MonitorAlertDelivery()
    @ObservationIgnored private var batteryHealth: MacBatteryHealth?
    @ObservationIgnored private var nextHealthRead: ContinuousClock.Instant?
    @ObservationIgnored private var healthTask: Task<Void, Never>?

    @ObservationIgnored private var history = MonitorHistory()
    @ObservationIgnored private var frozenHistory: MonitorHistory?
    @ObservationIgnored private var sleeping = false
    let healthHistory: BatteryHealthHistory
    private(set) var keepsHistory = true

    init(defaults: UserDefaults = .standard) {
        healthHistory = BatteryHealthHistory(defaults: defaults)
    }

    private var requested: Set<MenuBarMetric> {
        var metrics = menuMetrics.union(preferences.alerts.enabled.map(\.metric))
        if metrics.contains(.memory) { metrics.formUnion([.pressure, .swap]) }
        return metrics
    }

    func samples(duration: TimeInterval, inMenu: Bool = false) -> [MacReading] {
        let raw = inMenu ? (menuReadings ?? []) : readings
        guard let latest = raw.last else { return [] }
        if duration > 300, keepsHistory {
            return (inMenu ? history : frozenHistory ?? history).samples(for: duration, endingAt: latest)
        }
        let start = latest.date.addingTimeInterval(-duration)
        if let first = raw.first, first.date >= start { return raw }
        return Array(raw.drop(while: { $0.date < start }))
    }

    func setSleeping(_ sleep: Bool) {
        guard sleep != sleeping else { return }
        sleeping = sleep
        task?.cancel()
        healthTask?.cancel()
        healthTask = nil
        nextHealthRead = nil
        sampler = nil
        warmingUp = false
        alertDelivery.reset()
        if !sleep {
            recordHealthIfNeeded()
            if dashboardInterval != nil { awaitingDashboardSample = true }
            restart(refreshNow: true)
        }
    }

    deinit {
        task?.cancel()
        healthTask?.cancel()
    }

    func setDashboardInterval(_ seconds: Int?, paused: Bool = false) {
        if paused && !userPaused { userPaused = true; frozenHistory = history }
        guard seconds != dashboardInterval else { return }
        let previous = dashboardInterval
        dashboardInterval = seconds
        // The menu can keep the sampler alive during a window pause. Leave a
        // gap only in the paused chart, without resetting the menu's rates.
        if previous == nil {
            resumingWindow = userPaused && !readings.isEmpty
            userPaused = false
            frozenHistory = nil
            awaitingDashboardSample = true
            if readings.isEmpty {
                readings = menuReadings ?? freshHistory
            } else if !resumingWindow {
                // Opening a covered window restores any pins that kept
                // recording. A deliberate pause leaves a gap in this chart.
                let since = readings.last?.date ?? .distantPast
                let extra = freshHistory.filter { $0.date > since }
                resumingWindow = extra.isEmpty && since.timeIntervalSinceNow < -12
                if !extra.isEmpty { readings = mergedHistory(readings, extra) }
            }
        }
        if seconds == nil { awaitingDashboardSample = false }
        if menuReadings != nil, (previous ?? 2) == (seconds ?? 2) { return }
        restart(refreshNow: previous == nil && seconds != nil)
    }

    func closeDashboard() {
        setDashboardInterval(nil)
        userPaused = false
        frozenHistory = nil
        if !readings.isEmpty { readings.removeAll() }
    }

    func setMenuOpen(_ open: Bool) {
        guard open != (menuReadings != nil) else { return }
        // Keep paused window charts frozen, even while the menu is live.
        // When both are live, opening the menu doesn't reset the rate counters.
        if open {
            if dashboardInterval != nil, !awaitingDashboardSample, let last = readings.last,
               (0...12).contains(-last.date.timeIntervalSinceNow) {
                menuReadings = mergedHistory(readings, freshHistory)
            } else {
                menuReadings = freshHistory
            }
        } else { menuReadings = nil }
        if dashboardInterval == nil { restart(refreshNow: open) }
    }

    // Reconcile two already sorted, bounded histories on presentation only.
    // In a tie the full reading contains all the data in its pinned copy.
    private func mergedHistory(_ full: [MacReading], _ pins: [MacReading]) -> [MacReading] {
        guard !pins.isEmpty else { return full }
        guard !full.isEmpty else { return pins }
        var result = [MacReading]()
        var next = pins.startIndex
        for sample in full {
            while next < pins.endIndex, pins[next].date < sample.date {
                result.append(pins[next])
                next += 1
            }
            if next < pins.endIndex && pins[next].date == sample.date { next += 1 }
            result.append(sample)
        }
        result.append(contentsOf: pins[next...])
        guard let end = result.last?.date else { return [] }
        let cutoff = end.addingTimeInterval(-300)
        return Array(result.suffix(301).drop(while: { $0.date < cutoff }))
    }

    private var freshHistory: [MacReading] {
        guard let last = recent.last, (0...12).contains(-last.date.timeIntervalSinceNow) else { return [] }
        return recent
    }

    func setMenuMetrics(_ metrics: Set<MenuBarMetric>, preferences next: MonitorPreferences = .init()) {
        guard metrics != menuMetrics || next != preferences else { return }
        let previous = preferences
        let previousRequests = requested
        let changedNetwork = previous.sources.network != next.sources.network
        let changedVolume = previous.sources.volumeID != next.sources.volumeID
        let changedSource = changedNetwork || changedVolume
        let changedSensors = previous.sensors != next.sensors
        let changedAccessories = previous.readsAccessories != next.readsAccessories
        if keepsHistory != next.keepsHistory {
            keepsHistory = next.keepsHistory
            history = MonitorHistory()
            frozenHistory = nil
        }
        if changedVolume || changedSensors || previous.alerts != next.alerts { alertDelivery.reset() }
        if changedSource || changedSensors || changedAccessories {
            discardHistory(network: changedNetwork, storage: changedVolume, sensors: changedSensors, accessories: changedAccessories)
        }
        if !menuMetrics.isSubset(of: metrics) {
            recent = metrics.isEmpty ? [] : recent.map { $0.retaining(metrics) }
        }
        menuMetrics = metrics
        preferences = next
        if !previous.recordsHealth && next.recordsHealth { recordHealthIfNeeded() }
        let active = dashboardInterval != nil && !awaitingDashboardSample
        updateMenu(with: menuReadings?.last ?? (active ? readings.last : recent.last), reuse: !changedSource && !changedSensors && !changedAccessories)
        let idle = dashboardInterval == nil && menuReadings == nil
        if changedSource || changedSensors || changedAccessories || previous.saveEnergy != next.saveEnergy
            || previous.adaptive != next.adaptive || previous.recordsHealth != next.recordsHealth
            || (idle && (requested != previousRequests || previous.seconds != next.seconds)) {
            restart(refreshNow: changedSource || changedSensors || changedAccessories || !requested.isSubset(of: previousRequests))
        }
    }

    /// A different source invalidates only its own series. Preserve unrelated
    /// spikes, including those that predate a pause.
    private func discardHistory(network: Bool, storage: Bool = false, sensors: Bool = false, accessories: Bool = false) {
        func clear(_ samples: inout [MacReading]) {
            for i in samples.indices {
                if network {
                    samples[i].network = nil
                    samples[i].networkDevices = []
                    samples[i].networkLabel = nil
                    samples[i].session = nil
                }
                if storage {
                    samples[i].storage = nil
                    samples[i].volumeID = nil
                    samples[i].drives = []
                }
                if sensors { samples[i].sensors = nil }
                if accessories { samples[i].accessories = [] }
            }
        }
        history.clear(clear)
        frozenHistory?.clear(clear)
        clear(&recent)
        if menuReadings != nil { clear(&menuReadings!) }
        if !readings.isEmpty { clear(&readings) }
    }

    private func restart(refreshNow: Bool) {
        task?.cancel()
        task = nil
        guard !sleeping else { return }
        let full = dashboardInterval != nil || menuReadings != nil
        guard full || !requested.isEmpty else {
            sampler = nil
            recent.removeAll()
            warmingUp = false
            return
        }
        let only = full ? nil : requested
        let needsBaseline = full || requested.contains(where: \.needsInterval)
        let interval = dashboardInterval ?? (full ? 2 : preferences.backgroundSeconds)
        let options = preferences
        let source = sampler ?? MacSampler()
        sampler = source
        // Opening a surface can request more counters right away. Closing
        // one or changing cadence should not trigger an extra full read.
        let firstDelay: Duration = refreshNow ? .milliseconds(250) : .seconds(warmingUp && needsBaseline ? 1 : interval)
        task = Task(priority: .utility) { [weak self] in
            var delay = firstDelay
            while !Task.isCancelled {
                guard let reading = try? await source.read(only: only, after: delay, sources: options.sources,
                                                           sensors: options.sensors, accessoriesEnabled: options.readsAccessories,
                                                           saveEnergy: !full && (options.adaptive || options.saveEnergy)),
                      !Task.isCancelled, let self else { return }
                warmingUp = reading.sampling && needsBaseline
                publish(reading)
                delay = .seconds(warmingUp ? 1 : reading.savingEnergy ? max(5, interval) : interval)
            }
        }
    }

    /// Daily history is independent of the menu. A single opt-in read at
    /// launch, wake or day change also works with the menu switched off.
    func recordHealthIfNeeded() {
        guard preferences.recordsHealth, !sleeping,
              healthHistory.points.last.map({ Calendar.current.isDateInToday($0.date) }) != true else { return }
        requestHealth()
    }

    private func requestHealth(live: MacReading.Power? = nil) {
        guard healthTask == nil else { return }
        let date = Date()
        healthTask = Task(priority: .utility) { [weak self] in
            var sample = live
            if sample == nil { sample = await MacSampler.batterySnapshot() }
            guard !Task.isCancelled else { return }
            let health = sample == nil ? nil : await MacBatteryHealth.load()
            guard let self, !Task.isCancelled else { return }
            healthTask = nil
            nextHealthRead = .now + .seconds(health == nil ? 300 : 1800)
            guard var sample else { return }
            batteryHealth = health
            if preferences.recordsHealth {
                addHealth(to: &sample)
                healthHistory.record(sample, at: date)
            }
        }
    }

    private func addHealth(to power: inout MacReading.Power) {
        guard let health = batteryHealth else { return }
        power.health = power.health ?? health.condition
        power.cycles = power.cycles ?? health.cycles
        if let capacity = health.maximumCapacity {
            power.capacityFraction = capacity
            power.capacityIsEstimate = false
        }
    }

    private func publish(_ input: MacReading) {
        var reading = input
        if input.networkChanged { discardHistory(network: true) }
        let full = dashboardInterval != nil || menuReadings != nil
        if full, var power = input.power, power.charge != nil {
            if nextHealthRead.map({ $0 <= .now }) != false { requestHealth(live: power) }
            addHealth(to: &power)
            reading.power = power
        }
        let pinned = menuMetrics.isEmpty ? nil : reading.retaining(menuMetrics)
        if keepsHistory, let sample = full ? reading : pinned { history.append(sample) }
        func append(_ reading: MacReading, to history: inout [MacReading], seconds: Int) {
            guard let previous = history.last?.date, previous < reading.date else { history = [reading]; return }
            let cutoff = reading.date.addingTimeInterval(-Double(seconds))
            let expired = history.prefix(while: { $0.date < cutoff }).count
            let remove = max(expired, history.count - seconds)
            if remove > 0 { history.removeFirst(remove) }
            history.append(reading)
        }
        if dashboardInterval != nil {
            var sample = reading
            if awaitingDashboardSample {
                if resumingWindow { sample.startsInterval = true }
                awaitingDashboardSample = false
            }
            append(sample, to: &readings, seconds: 300)
        }
        if menuReadings != nil {
            append(reading, to: &menuReadings!, seconds: 300)
        }
        alertDelivery.consider(reading, alerts: preferences.alerts)
        if let pinned {
            append(pinned, to: &recent, seconds: 300)
            updateMenu(with: reading)
        }
    }

    private func updateMenu(with reading: MacReading?, reuse: Bool = true) {
        let values = preferences.order.filter(menuMetrics.contains).map { metric -> MenuBarValue in
            if reading == nil, reuse, let previous = menuValues.first(where: { $0.metric == metric }) {
                return previous
            }
            var value = MenuBarValue(metric, reading: reading, usedPercent: preferences.sources.usedPercent)
            if preferences.styles[metric] == .chart, metric.supportsChart, let end = reading?.date {
                value.trend = metric.sparkline(recent, end: end, usedPercent: preferences.sources.usedPercent)
            }
            return value
        }
        if values != menuValues { menuValues = values }
    }
}

private extension MacReading {
    /// Retain only the requested metrics between surface visits. In particular,
    /// never copy process details, mounted-drive inventories or interface lists.
    func retaining(_ metrics: Set<MenuBarMetric>) -> Self {
        var copy = self
        if !metrics.contains(.cpu) { copy.cpu = nil }
        if metrics.isDisjoint(with: [.gpu, .gpuMemory]) { copy.graphics = [] }
        copy.diskDevices = []
        copy.networkDevices = []
        if !metrics.contains(.accessories) { copy.accessories = [] }
        if !metrics.contains(.memory) { copy.memory = nil }
        if !metrics.contains(.storage) { copy.storage = nil; copy.volumeID = nil }
        copy.drives = drives.filter { $0.id == copy.volumeID }
        if !metrics.contains(.network) { copy.network = nil; copy.networkLabel = nil; copy.session = nil }
        if !metrics.contains(.disk) { copy.disk = nil }
        if !metrics.contains(.uptime) { copy.uptimeMinutes = nil }
        if metrics.isDisjoint(with: [.memory, .swap]) { copy.swap = nil }
        if metrics.isDisjoint(with: [.memory, .pressure]) { copy.pressure = nil }
        if metrics.isDisjoint(with: [.thermals, .power, .battery, .batteryTime, .batteryFlow]) { copy.power = nil }
        if metrics.isDisjoint(with: [.temperature, .fan, .power]) { copy.sensors = nil }
        return copy
    }
}

private extension MenuBarMetric {
    /// Keep the highest reading in each two-second column. Blank columns
    /// represent time without a sample rather than an invented zero.
    func sparkline(_ samples: [MacReading], end: Date, usedPercent: Bool) -> [UInt8?] {
        var points = [Double?](repeating: nil, count: 30)
        for sample in samples.reversed() {
            let age = end.timeIntervalSince(sample.date)
            guard age < 60 else { break }
            guard age >= 0, let value = level(sample), value.isFinite else { continue }
            let i = 29 - Int(age / 2)
            // Match the storage pin's label before taking the bucket peak.
            let primary = self == .storage && !usedPercent ? 1 - value : value
            points[i] = max(points[i] ?? 0, max(primary, otherLevel(sample) ?? 0))
        }
        let maximum = scale ?? max(1, points.compactMap { $0 }.max() ?? 0)
        return points.map { $0.map { UInt8((min(1, $0 / maximum) * 100).rounded()) } }
    }
}

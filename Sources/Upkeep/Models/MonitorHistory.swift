import Foundation
import Observation

/// A short, full-resolution window is kept by MacMonitor. These additional
/// samples are real points, never interpolated values. They are memory-only.
struct MonitorHistory {
    private var hour = [MacReading]()
    private var day = [MacReading]()
    private var lastDate: Date?

    static func selectionTolerance(_ duration: TimeInterval) -> TimeInterval {
        duration > 3_600 ? 72 : duration > 300 ? 12 : 6
    }

    /// Samples are chronological. Only the two around the cursor can win.
    static func nearest(to date: Date, in samples: [MacReading], duration: TimeInterval) -> MacReading? {
        guard !samples.isEmpty else { return nil }
        var low = 0, high = samples.count
        while low < high {
            let mid = (low + high) / 2
            if samples[mid].date < date { low = mid + 1 } else { high = mid }
        }
        let before = samples[max(low - 1, 0)]
        let after = samples[min(low, samples.count - 1)]
        let nearest = date.timeIntervalSince(before.date) <= after.date.timeIntervalSince(date) ? before : after
        guard abs(nearest.date.timeIntervalSince(date)) <= selectionTolerance(duration) else { return nil }
        return nearest
    }

    mutating func append(_ reading: MacReading) {
        let date = reading.date
        if let lastDate, date <= lastDate { self = .init() }
        lastDate = date
        guard reading.startsInterval || Self.due(hour, date, 10) || Self.due(day, date, 120) else { return }
        var snapshot = reading
        snapshot.networkDevices = []
        snapshot.diskDevices = []
        snapshot.accessories = []
        snapshot.drives = reading.selectedDrive.map { [$0] } ?? []
        if let gpu = reading.gpu { snapshot.graphics = [gpu] }
        if let cpu = reading.cpu {
            snapshot.cpu = .init(user: cpu.user, system: cpu.system, cores: [])
        }
        Self.store(snapshot, in: &hour, step: 10, span: 3_600)
        Self.store(snapshot, in: &day, step: 120, span: 86_400)
    }

    private static func due(_ samples: [MacReading], _ date: Date, _ step: Double) -> Bool {
        guard let last = samples.last else { return true }
        return floor(last.date.timeIntervalSinceReferenceDate / step) != floor(date.timeIntervalSinceReferenceDate / step)
    }

    private static func store(_ sample: MacReading, in series: inout [MacReading], step: Double, span: Double) {
        guard sample.startsInterval || due(series, sample.date, step) else { return }
        var point = sample
        if let last = series.last, point.date.timeIntervalSince(last.date) > step + 12 { point.startsInterval = true }
        let limit = Int(span / step) + 1
        let cutoff = point.date.addingTimeInterval(-span)
        let expired = series.prefix { $0.date < cutoff }.count
        let extra = max(expired, series.count + 1 - limit)
        if extra > 0 { series.removeFirst(extra) }
        series.append(point)
    }

    func samples(for duration: TimeInterval, endingAt latest: MacReading) -> [MacReading] {
        let source = duration <= 3_600 ? hour : day
        let start = latest.date.addingTimeInterval(-duration)
        var result = source.filter { $0.date >= start && $0.date < latest.date }
        result.append(latest)
        return result
    }

    mutating func clear(_ action: (inout [MacReading]) -> Void) {
        action(&hour)
        action(&day)
    }
}

struct BatteryHealthPoint: Codable, Identifiable, Sendable {
    let date: Date
    let capacity: Double
    let estimated: Bool
    let cycles: Int?
    var id: Date { date }
}

@MainActor
@Observable
final class BatteryHealthHistory {
    private static let key = "monitor.batteryHealth.v1"
    private let defaults: UserDefaults
    private(set) var points: [BatteryHealthPoint]

    init(defaults: UserDefaults) {
        self.defaults = defaults
        let data = defaults.data(forKey: Self.key)
        let saved = data.flatMap { try? JSONDecoder().decode([BatteryHealthPoint].self, from: $0) } ?? []
        points = Array(saved.filter { $0.capacity.isFinite && $0.capacity > 0 && $0.capacity <= 1 }.suffix(365))
    }

    func record(_ power: MacReading.Power, at date: Date) {
        guard let value = power.capacityFraction, value.isFinite,
              value > 0, value <= 1 else { return }
        let day = Calendar.current.startOfDay(for: date)
        if let previous = points.last, previous.date >= day {
            guard previous.date == day, previous.estimated && !power.capacityIsEstimate else { return }
            points.removeLast()
        }
        points.append(BatteryHealthPoint(date: day, capacity: value, estimated: power.capacityIsEstimate, cycles: power.cycles))
        if points.count > 365 { points.removeFirst(points.count - 365) }
        if let data = try? JSONEncoder().encode(points) { defaults.set(data, forKey: Self.key) }
    }

    func clear() {
        points.removeAll()
        defaults.removeObject(forKey: Self.key)
    }
}

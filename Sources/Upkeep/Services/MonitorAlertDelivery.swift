import Foundation
import UserNotifications

/// A single notification per sustained episode. Missing data never means
/// "healthy" and a gap in sampling doesn't count towards an alert.
struct MonitorAlertDelivery {
    static let prefix = "upkeep.monitor."
    private var since = [MonitorAlerts.Rule: Date]()
    private var reported = Set<MonitorAlerts.Rule>()
    private var lastSent = [MonitorAlerts.Rule: Date]()
    private var lastSample: Date?

    mutating func reset() {
        lastSample = nil
        since.removeAll()
        reported.removeAll()
    }

    mutating func consider(_ sample: MacReading, alerts: MonitorAlerts) {
        guard !alerts.enabled.isEmpty, Bundle.main.bundleIdentifier != nil else { return }
        let now = sample.date
        if let previous = lastSample, previous >= now || now.timeIntervalSince(previous) > 12 { since.removeAll() }
        lastSample = now
        for rule in alerts.enabled {
            let value: Double?
            switch rule {
            case .cpu: value = sample.cpu.map { $0.usage * 100 }
            case .memory: value = sample.memory.map { $0.fraction * 100 }
            case .temperature: value = sample.sensors?.temperature
            case .storage: value = sample.capacity.map { Double($0.available) / 1_000_000_000 }
            }
            guard let value else { since[rule] = nil; continue }
            let limit = Double(alerts[rule])
            let low = rule == .storage
            guard low ? value < limit : value >= limit else {
                since[rule] = nil
                if low ? value >= limit + 1 : value <= limit - 3 { reported.remove(rule) }
                continue
            }
            if since[rule] == nil { since[rule] = now }
            guard let start = since[rule], now.timeIntervalSince(start) >= 20, !reported.contains(rule),
                  lastSent[rule].map({ now.timeIntervalSince($0) >= 900 }) != false else { continue }
            reported.insert(rule)
            lastSent[rule] = now
            let content = UNMutableNotificationContent()
            content.title = low ? "Low free space" : "\(rule.rawValue) is high"
            content.body = low
                ? "The monitored drive has had less than \(alerts[rule]) GB free for 20 seconds."
                : "\(rule.rawValue) has been at or above \(alerts[rule])\(rule.unit) for 20 seconds."
            let request = UNNotificationRequest(identifier: Self.prefix + rule.metric.rawValue, content: content, trigger: nil)
            UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
        }
    }
}

import Combine
import Foundation

/// One sampling loop serves both surfaces without notifying the update store
/// on every tick. The menu bar alone never starts full dashboard sampling.
@MainActor
final class MacMonitor: ObservableObject {
    @Published private(set) var readings: [MacReading] = []
    @Published private(set) var menuText = ""
    private var task: Task<Void, Never>?
    private var dashboardInterval: Int?
    private var menuMetric: MenuBarMetric = .off

    deinit { task?.cancel() }

    func setDashboardInterval(_ seconds: Int?) {
        guard seconds != dashboardInterval else { return }
        dashboardInterval = seconds
        restart()
    }

    func closeDashboard() {
        setDashboardInterval(nil)
        readings.removeAll()
    }

    func setMenuMetric(_ metric: MenuBarMetric) {
        guard metric != menuMetric else { return }
        menuMetric = metric
        menuText = metric.title(for: dashboardInterval == nil ? nil : readings.last)
        if dashboardInterval == nil { restart() }
    }

    private func restart() {
        task?.cancel()
        task = nil
        guard dashboardInterval != nil || menuMetric != .off else { return }
        let only = dashboardInterval == nil ? menuMetric : nil
        let seconds = dashboardInterval ?? 5
        task = Task(priority: .utility) { [weak self] in
            let sampler = MacSampler()
            var first = true
            while !Task.isCancelled {
                let reading = await sampler.read(only: only)
                guard !Task.isCancelled, self != nil else { return }
                self?.publish(reading, dashboard: only == nil)
                // Rate counters need two observations. Don't leave the UI
                // waiting for the full interval before showing real rates.
                let delay = first ? 1 : seconds
                first = false
                do { try await Task.sleep(for: .seconds(delay), tolerance: .milliseconds(100)) }
                catch { return }
            }
        }
    }

    private func publish(_ reading: MacReading, dashboard: Bool) {
        if dashboard {
            let previous = readings.last?.date
            let cutoff = reading.date.addingTimeInterval(-300)
            if let previous, previous < reading.date {
                readings = readings.suffix(300).drop(while: { $0.date < cutoff }) + [reading]
            } else {
                readings = [reading]
            }
        }
        let title = menuMetric.title(for: reading)
        if title != menuText { menuText = title }
    }
}

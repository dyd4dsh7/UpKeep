import Charts
import SwiftUI

struct BatteryHistoryView: View {
    let history: BatteryHealthHistory
    @ObservedObject var settings: AppSettings
    @UpkeepState private var confirmClear = false

    var body: some View {
        let points = history.points
        let enabled = settings.monitorPreferences.recordsHealth
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Label("Battery health history", systemImage: "battery.75percent").font(.headline)
                Spacer()
                if !points.isEmpty {
                    Button("Clear History…") { confirmClear = true }.controlSize(.small)
                }
            }
            if let latest = points.last {
                HStack(alignment: .firstTextBaseline) {
                    Text(MacReading.percent(latest.capacity))
                        .font(.system(size: 23, weight: .semibold, design: .rounded))
                    Text(latest.estimated ? "estimated capacity" : "maximum capacity").foregroundStyle(.secondary)
                    if let cycles = latest.cycles {
                        Text("·  \(cycles.formatted()) cycles").foregroundStyle(.secondary).monospacedDigit()
                    }
                    Spacer()
                    Text(latest.date, format: .dateTime.day().month().year()).font(.caption)
                }
                if points.count >= 2 {
                    Chart(points) { point in
                        PointMark(x: .value("Day", point.date), y: .value("Capacity", point.capacity * 100))
                            .foregroundStyle(point.estimated ? Color.orange : Color.accentColor)
                            .symbolSize(points.count < 60 ? 32 : 12)
                    }
                    .chartYScale(domain: 0...100)
                    .chartXAxis { AxisMarks(values: .automatic(desiredCount: 4)) }
                    .frame(height: 108)
                    if let first = points.first(where: { $0.estimated == latest.estimated }), first.date < latest.date {
                        let delta = Int((100 * latest.capacity).rounded()) - Int((100 * first.capacity).rounded())
                        let change = delta == 0 ? "No change" : "\(delta > 0 ? "+" : "")\(delta) percentage point\(abs(delta) == 1 ? "" : "s")"
                        Text("\(change) since \(first.date.formatted(date: .abbreviated, time: .omitted)) · \(points.count) daily readings")
                            .font(.callout)
                    }
                    Text("Orange points are estimates. Changes compare readings of the same kind.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("The trend will appear after another day of readings.").foregroundStyle(.secondary)
                }
            } else {
                Text(enabled ? "Waiting for a supported internal battery to report capacity." :
                    "Enable daily recording in Sources to see how maximum capacity changes.")
                    .foregroundStyle(.secondary)
            }
            if !enabled && !points.isEmpty { Text("Recording is off. Previous readings stay on this Mac.").font(.caption) }
        }
        .alert("Clear battery health history?", isPresented: $confirmClear) {
            Button("Cancel", role: .cancel) {}
            Button("Clear History", role: .destructive) {
                settings.monitorPreferences.trackBatteryHealth = false
                history.clear()
            }
        } message: {
            Text("This removes the daily capacity and cycle readings saved by Upkeep on this Mac and turns off recording.")
        }
    }
}

import Charts
import SwiftUI

struct StorageTrend: View {
    let samples: [StorageSample]
    var height: CGFloat = 54

    var body: some View {
        let points = samples.filter { $0.available != nil }
        if points.count > 1, let low = points.compactMap(\.available).min(), let high = points.compactMap(\.available).max() {
            let padding = max(500_000_000, Double(high - low) * 0.16)
            Chart(points) { sample in
                if let bytes = sample.available {
                    LineMark(x: .value("Scan", sample.date), y: .value("Available bytes", bytes))
                        .foregroundStyle(Color.accentColor)
                        .symbol(.circle).symbolSize(18)
                }
            }
            .chartYScale(domain: max(0, Double(low) - padding)...(Double(high) + padding))
            .chartXAxis(.hidden).chartYAxis(.hidden)
            .frame(height: height)
            .accessibilityLabel("Available space across \(points.count) storage scans")
        }
    }
}

struct StorageCapacityView: View {
    let model: StorageExplorerState
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 26) {
            VStack(alignment: .leading, spacing: 9) {
                if let disk = model.volume {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(CleanupScan.size(Int64(disk.available)))
                                .font(.system(size: 25, weight: .semibold, design: .rounded))
                            Text("available").foregroundStyle(.secondary)
                            Spacer()
                            Text("\(CleanupScan.size(Int64(disk.total))) total").font(.callout).foregroundStyle(.secondary)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(CleanupScan.size(Int64(disk.available))) available").font(.title3.weight(.semibold))
                            Text("\(CleanupScan.size(Int64(disk.total))) total").font(.callout).foregroundStyle(.secondary)
                        }
                    }.monospacedDigit()
                    ProgressView(value: Double(disk.total - disk.available), total: Double(disk.total))
                        .tint(UpkeepPalette.accent(in: scheme))
                        .accessibilityLabel("Startup disk space in use")
                    Text("Startup disk · \(CleanupScan.size(Int64(disk.total - disk.available))) used")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    Label("Startup disk size unavailable", systemImage: "internaldrive")
                }
            }
            if model.tracksChanges, model.history.compactMap(\.available).count > 1 {
                VStack(alignment: .leading, spacing: 6) {
                    StorageTrend(samples: model.history, height: 39)
                    Text("Available · \(model.history.count) scans").font(.caption).foregroundStyle(.secondary)
                }.frame(width: 132)
            }
        }.padding(16).upkeepSurface()
    }
}

struct StorageHistoryView: View {
    let model: StorageExplorerState
    let inspect: (StorageEntry) -> Void
    @UpkeepState private var confirmClear = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Toggle("Remember storage scans", isOn: Binding(get: { model.tracksChanges }, set: model.setTracking))
                    .toggleStyle(.switch).controlSize(.small)
                Spacer()
                if !model.history.isEmpty {
                    Button("Clear History…") { confirmClear = true }
                }
            }
            Text("Upkeep keeps the last 12 storage summaries on this Mac. Only scan times, available space and category sizes are saved. Custom folders stay out of history.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if model.tracksChanges, model.history.count >= 2, let latest = model.history.last {
                let previous = model.history[model.history.count - 2]
                let growth = model.growth
                let compared = StorageArea.allCases.count {
                    previous.totals[$0.rawValue] != nil && latest.totals[$0.rawValue] != nil
                }
                VStack(alignment: .leading, spacing: 12) {
                    Text("Largest increases").font(.headline)
                    Text("\(previous.date.formatted(date: .abbreviated, time: .standard))  →  \(latest.date.formatted(date: .abbreviated, time: .standard))")
                        .font(.callout).foregroundStyle(.secondary)
                    if compared < StorageArea.allCases.count {
                        Text("Compared \(compared) of \(StorageArea.allCases.count) categories. Partial measurements are left out.")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    if growth.isEmpty, compared > 0 {
                        Text("No measured category grew between these scans.").foregroundStyle(.secondary)
                    }
                    ForEach(growth) { change in
                        HStack(spacing: 10) {
                            Image(systemName: change.area.symbol).frame(width: 22).foregroundStyle(.tint)
                            Text(change.area.title).fontWeight(.medium)
                            Spacer()
                            Text("+\(CleanupScan.size(change.bytes))").monospacedDigit()
                            if let row = model.overview?.entries.first(where: { $0.area == change.area }), row.canInspect {
                                Button("Explore") { inspect(row) }
                            }
                        }
                    }
                }.padding(16).upkeepSurface()
            } else if model.tracksChanges {
                Label("Run two storage scans to see which areas have grown.", systemImage: "chart.line.uptrend.xyaxis")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                Label("New scans won’t be saved.", systemImage: "pause.circle").foregroundStyle(.secondary)
            }
            if !model.history.isEmpty {
                Text("Available space at each scan").font(.headline)
                ForEach(model.history.reversed()) { sample in
                    HStack {
                        Text(sample.date.formatted(date: .abbreviated, time: .standard))
                        Spacer()
                        Text(CleanupScan.size(sample.available)).monospacedDigit()
                    }.font(.callout)
                }
            }
        }
        .alert("Clear storage history?", isPresented: $confirmClear) {
            Button("Clear History", role: .destructive) { model.clearHistory() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes the saved disk summaries. Cleaner receipts and Upkeep backups stay in place.")
        }
    }
}

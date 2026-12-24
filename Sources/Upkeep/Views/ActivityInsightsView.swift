import SwiftUI

struct ActivityInsightsView: View {
    let readings: [MacReading]
    let limits: MonitorAlerts
    var compact = false
    let open: (ActivityInsight.Action) -> Void
    @UpkeepState private var expanded = false

    var body: some View {
        let findings = ActivityInsight.current(readings, limits: limits)
        VStack(alignment: .leading, spacing: 9) {
            if findings.isEmpty {
                if !compact, let sample = readings.last {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 14) {
                            activityTitle
                            memory(sample)
                            Spacer()
                            review
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                activityTitle
                                Spacer()
                                review
                            }
                            HStack(spacing: 12) { memory(sample) }.font(.callout)
                        }
                    }
                }
            } else {
                ForEach(findings.prefix(expanded ? findings.count : 1)) { insight in
                    HStack(spacing: 10) {
                        Image(systemName: insight.symbol).foregroundStyle(.orange)
                            .frame(width: 22).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(insight.title).font(.callout.weight(.semibold))
                            Text(insight.message).font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 1)
                        Button(label(insight.action)) { open(insight.action) }
                            .controlSize(.small).fixedSize()
                    }
                }
                if findings.count > 1 {
                    Button(expanded ? "Show less" : "Show \(findings.count - 1) more") { expanded.toggle() }
                        .font(.caption).buttonStyle(.link)
                }
            }
        }
    }

    private var activityTitle: some View {
        Label("Activity", systemImage: "waveform.path.ecg").font(.callout.weight(.semibold))
    }

    @ViewBuilder private func memory(_ sample: MacReading) -> some View {
        if let pressure = sample.pressure {
            Text("Memory pressure  \(pressure)").foregroundStyle(.secondary)
        }
        if let swap = sample.swap {
            Text("Swap  \(MacReading.ram(swap))").foregroundStyle(.secondary).monospacedDigit()
        }
    }

    private var review: some View {
        Button("Review Apps") { open(.cpu) }.controlSize(.small)
            .help("Compare CPU use, memory and CPU energy for apps and helpers")
    }

    private func label(_ action: ActivityInsight.Action) -> String {
        switch action {
        case .cpu, .memory, .energy: "Review Apps"
        case .graphics: "View GPU"
        case .cleaner: "Review Cleaner"
        case .storage: "Explore"
        }
    }
}

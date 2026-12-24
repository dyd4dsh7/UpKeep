import SwiftUI

/// Pair each value with the line style used for its direction on the chart.
struct MacTransferRates: View {
    let activity: MacActivity
    let reading: MacReading?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 8) {
            rate(activity == .network ? "Download" : "Read", value: reading.flatMap(activity.primary), secondary: false)
            rate(activity == .network ? "Upload" : "Write", value: reading.flatMap(activity.secondary), secondary: true)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }

    private func rate(_ label: String, value: Double?, secondary: Bool) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 5) {
                Path { line in
                    line.move(to: CGPoint(x: 0, y: 1))
                    line.addLine(to: CGPoint(x: 15, y: 1))
                }
                .stroke(secondary ? Color.secondary : activity.tint(in: scheme),
                        style: StrokeStyle(lineWidth: 2, dash: secondary ? [3, 2] : []))
                .frame(width: 15, height: 2)
                Text(label).font(.caption).foregroundStyle(.secondary)
            }
            Text(MacReading.rate(value))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// The menu and the full dashboard use the same time scale, gaps and rate units.
struct MacActivityChart: View {
    let activity: MacActivity
    let readings: [MacReading]
    var selected: MacReading?
    let start: Date
    let span: TimeInterval
    let duration: TimeInterval
    let peak: Double
    @Environment(\.colorScheme) private var scheme

    init(activity: MacActivity, readings: [MacReading], duration: TimeInterval, selected: MacReading? = nil) {
        self.activity = activity
        self.duration = duration
        if let last = readings.last, let first = readings.first, last.date.timeIntervalSince(first.date) > duration {
            let cutoff = last.date.addingTimeInterval(-duration)
            self.readings = Array(readings.drop(while: { $0.date < cutoff }))
        } else { self.readings = readings }
        self.selected = selected
        let end = readings.last?.date ?? Date()
        span = min(duration, max(10, end.timeIntervalSince(self.readings.first?.date ?? end)))
        start = end.addingTimeInterval(-span)
        peak = self.readings.reduce(0.0) {
            max($0, activity.primary($1) ?? 0, activity.secondary($1) ?? 0)
        }
    }

    var body: some View {
        ActivityPlot(readings: readings, start: start, span: span, maxValue: activity.isTransfer ? max(1, peak) : 1,
                     color: activity.tint(in: scheme), selected: selected, primary: activity.primary, other: activity.secondary)
    }
}

struct HistoryCaption: View {
    let duration: TimeInterval
    let first: Date
    var body: some View {
        let cadence = duration > 3_600 ? "2 min" : "10 sec"
        let start = first.formatted(date: Calendar.current.isDateInToday(first) ? .omitted : .abbreviated, time: .shortened)
        Text("\(cadence) snapshots since \(start)")
            .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            .help("The chart shows available samples and the latest reading. Gaps show periods without readings.")
    }
}

struct ActivityPlot: View {
    let readings: [MacReading]
    let start: Date
    let span: TimeInterval
    let maxValue: Double
    let color: Color
    var selected: MacReading?
    let primary: (MacReading) -> Double?
    let other: (MacReading) -> Double?

    var body: some View {
        // A few vector layers suffice for these small plots. Avoid allocating
        // a separate drawing surface for every live chart.
        GeometryReader { proxy in
            plot(in: proxy.size)
        }
        .clipped()
    }

    private func plot(in size: CGSize) -> some View {
        func x(_ date: Date) -> CGFloat { size.width * date.timeIntervalSince(start) / span }
        func y(_ value: Double) -> CGFloat { size.height * (1 - value / maxValue) }
        var guides = Path()
        for height in [0.0, size.height / 2, size.height] {
            guides.move(to: CGPoint(x: 0, y: height))
            guides.addLine(to: CGPoint(x: size.width, y: height))
        }
        var line = Path(), fill = Path(), secondary = Path()
        var lastX: CGFloat?
        for reading in readings {
            let currentX = x(reading.date)
            let value = primary(reading)
            // Missing readings and restarts leave a gap, never a
            // fabricated line through a paused period.
            if reading.startsInterval || value == nil {
                if let lastX { fill.addLine(to: CGPoint(x: lastX, y: size.height)) }
                lastX = nil
            }
            guard let value else { continue }
            let point = CGPoint(x: currentX, y: y(value))
            if lastX == nil {
                line.move(to: point)
                fill.move(to: CGPoint(x: currentX, y: size.height))
            } else {
                line.addLine(to: point)
            }
            fill.addLine(to: point)
            if let other = other(reading) {
                let point = CGPoint(x: currentX, y: y(other))
                if lastX == nil { secondary.move(to: point) } else { secondary.addLine(to: point) }
            }
            lastX = currentX
        }
        if let lastX { fill.addLine(to: CGPoint(x: lastX, y: size.height)) }
        return ZStack(alignment: .topLeading) {
            guides.stroke(.primary.opacity(0.09), lineWidth: 0.7)
            fill.fill(LinearGradient(colors: [color.opacity(0.24), color.opacity(0.03)],
                                     startPoint: .top, endPoint: .bottom))
            line.stroke(color, style: StrokeStyle(lineWidth: 1.7, lineJoin: .round))
            if !secondary.isEmpty {
                secondary.stroke(.secondary, style: StrokeStyle(lineWidth: 1.5, lineJoin: .round, dash: [4, 3]))
            }
            if let selected {
                let position = x(selected.date)
                Path(CGRect(x: position, y: 0, width: 1, height: size.height))
                    .fill(.secondary.opacity(0.65))
                if let value = primary(selected) {
                    Path(ellipseIn: CGRect(x: position - 3, y: y(value) - 3, width: 6, height: 6))
                        .fill(color)
                }
            }
        }
    }
}

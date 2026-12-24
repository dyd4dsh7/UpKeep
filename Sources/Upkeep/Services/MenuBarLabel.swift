import AppKit

/// One template image keeps the whole strip movable as a single menu item.
/// The drawing and hit regions come from the exact same layout.
struct MenuBarLabel {
    let image: NSImage
    let values: [MenuBarValue]
    let transferInk: NSImage?
    let description: String
    let compressed: Bool
    let automaticallyStacked: Bool
    let hidden: [MenuBarMetric]
    let unavailable: [MenuBarMetric]
    let regions: [Region]
    private let appearance: Appearance

    struct Region: Equatable {
        let rect: NSRect
        let metric: MenuBarMetric
    }

    /// Tooltips include finer precision than the image. Don't redraw unless
    /// something visible changed.
    private struct Appearance: Equatable {
        struct Reading: Equatable {
            let metric: MenuBarMetric
            let text: String
            let second: String?
            let icon: String?
            let style: MonitorPreferences.Style
            let trend: [UInt8?]
        }
        let icon: String
        let count: String
        let stack: Bool
        let symbols: Bool
        let usedPercent: Bool
        let width: CGFloat
        let gap: CGFloat
        let design: MenuAppearance
        let rows: [Reading]
    }

    @MainActor
    init(health: MenuBarHealth, count: String, values: [MenuBarValue], stack: Bool, symbols: Bool,
         previous: MenuBarLabel? = nil, preferences: MonitorPreferences = .init(), budget: CGFloat = 400) {
        self.values = values
        description = ([health.tooltip] + values.map(\.description)).joined(separator: "\n")
        unavailable = values.filter(\.unavailable).map(\.metric)
        let readings = values.filter { !$0.unavailable }
        let showIcon = readings.isEmpty || !preferences.hideUpdateIcon
        let design = preferences.design
        let gap = preferences.spacing.points
        let width = min(budget, preferences.limit == 0 ? budget : CGFloat(preferences.limit))
        appearance = Appearance(icon: showIcon ? health.symbol : "", count: showIcon ? count : "",
                                stack: stack, symbols: symbols, usedPercent: preferences.sources.usedPercent,
                                width: width, gap: gap, design: design,
                                rows: readings.map {
            .init(metric: $0.metric, text: $0.text, second: $0.secondLine, icon: $0.symbol,
                  style: preferences.styles[$0.metric] ?? .standard, trend: $0.trend)
        })
        if let previous, previous.appearance == appearance {
            image = previous.image
            compressed = previous.compressed
            transferInk = previous.transferInk
            automaticallyStacked = previous.automaticallyStacked
            regions = previous.regions
            hidden = previous.hidden
            return
        }
        let height: CGFloat = 22
        let initial = showIcon ? [[Row(count, symbol: health.symbol, size: 13)]] : []
        func layout(stacked: Bool, condensed: Bool = false) -> [[Row]] {
            var columns = initial
            for value in readings {
                let metric = value.metric
                let format = design[metric]
                let style = condensed ? .standard : preferences.styles[metric] ?? .standard
                let adjust = condensed ? -0.5 : format.size.adjustment
                let title = condensed || format.title.isEmpty ? "" : format.title.trimmingCharacters(in: .whitespaces)
                let custom = title.isEmpty ? nil : title
                let used = metric == .storage && preferences.sources.usedPercent
                let (prefix, icon, reserve) = metric.style(used: used)
                let name = custom ?? (used ? "Disk" : metric == .storage ? "Free" : metric.shortName)
                if condensed, metric == .battery, let symbol = value.symbol {
                    columns.append([Row("", symbol: symbol, size: 9, metric: metric, centered: true),
                                    Row(value.text, size: 9, reserve: reserve, metric: metric, centered: true)])
                } else if style == .chart, metric.supportsChart {
                    let legend = value.secondLine.map { (custom.map { $0 + " " } ?? "") + "\(value.text) \($0)" } ?? "\(name) \(value.text)"
                    let minimum = value.secondLine == nil ? "\(name) \(reserve)" : "\(reserve) \(reserve)"
                    columns.append([Row(legend, size: 9 + adjust, reserve: minimum, metric: metric, centered: true),
                                    Row("", size: 9, metric: metric, graph: value.trend, graphStyle: format.graph, centered: true)])
                } else if style == .mini, let other = value.secondLine {
                    columns.append([Row((custom.map { $0 + " " } ?? "") + value.text, size: 9 + adjust, reserve: reserve, metric: metric),
                                    Row(other, size: 9 + adjust, reserve: reserve, metric: metric)])
                } else if style == .mini {
                    columns.append([Row(name, size: 8.5 + adjust, metric: metric, centered: true),
                                    Row(value.text, size: min(11, 10.5 + adjust), reserve: reserve, metric: metric, centered: true)])
                } else {
                    let useIcon = (symbols || condensed) && custom == nil
                    let text = custom.map { $0 + " " } ?? (useIcon ? "" : prefix)
                    let size = (stacked ? 9.5 : 12) + adjust
                    let row = Row(text + value.text, symbol: value.symbol ?? (useIcon ? icon : nil),
                                  size: size, reserve: text + reserve, metric: metric)
                    if let second = value.secondLine {
                        let other = Row(second, size: size, reserve: reserve, metric: metric)
                        columns += stacked ? [[row, other]] : [[row], [other]]
                    } else if stacked, let last = columns.last, last.count == 1, last.first?.metric != nil {
                        columns[columns.count - 1].append(row)
                    } else {
                        columns.append([row])
                    }
                }
            }
            return columns
        }

        // Measure each candidate layout once. Its widths also drive hit
        // testing and truncation, even when the user overrides every gap.
        struct Column {
            let rows: [Row]
            let width: CGFloat
            let gap: CGFloat
        }
        func measure(stacked: Bool, condensed: Bool = false) -> [Column] {
            layout(stacked: stacked, condensed: condensed).map { rows in
                let override = rows.lazy.compactMap { $0.metric.flatMap { design[$0].gap?.points } }.max()
                let space = condensed ? 2 : (override ?? gap) + (stacked ? 0 : 2)
                return Column(rows: rows, width: rows.lazy.map(\.width).max() ?? 0, gap: space)
            }
        }
        func span(_ columns: [Column]) -> CGFloat {
            columns.reduce(0) { $0 + $1.width + $1.gap } - (columns.last?.gap ?? 0)
        }

        let canStack = readings.count > 1 || readings.first?.secondLine != nil
        var columns = measure(stacked: stack && canStack)
        var length = span(columns)
        automaticallyStacked = !stack && canStack && length > width
        if automaticallyStacked {
            columns = measure(stacked: true)
            length = span(columns)
        }
        var condensed = false
        if design.compress, length > width {
            let smaller = measure(stacked: true, condensed: true)
            let shorter = span(smaller)
            if shorter < length {
                columns = smaller
                length = shorter
                condensed = true
            }
        }
        compressed = condensed
        if length > width {
            let overflow = Row("", symbol: "ellipsis", size: 12)
            // Remove both columns of a split network/disk reading together.
            var occupied = length + (columns.last?.gap ?? 0)
            while let last = columns.last, occupied + overflow.width > width {
                occupied -= last.width + last.gap
                columns.removeLast()
                if let metric = last.rows.first?.metric, let previous = columns.last, previous.rows.last?.metric == metric {
                    occupied -= previous.width + previous.gap
                    columns.removeLast()
                }
            }
            columns.append(Column(rows: [overflow], width: overflow.width, gap: 0))
        }
        var placements = [(Row, NSRect)]()
        var hits = [Region]()
        var x: CGFloat = 0
        var before: CGFloat = 0
        for (index, column) in columns.enumerated() {
            let w = column.width
            let after = index == columns.count - 1 ? 0 : column.gap
            let h = height / CGFloat(column.rows.count)
            for (index, row) in column.rows.enumerated() {
                let rect = NSRect(x: x, y: height - CGFloat(index + 1) * h, width: w, height: h)
                placements.append((row, rect))
                if let metric = row.metric {
                    let hit = NSRect(x: rect.minX - before / 2, y: rect.minY,
                                     width: w + (before + after) / 2, height: h)
                    hits.append(Region(rect: hit, metric: metric))
                }
            }
            x += w + after
            before = after
        }
        let visible = Set(hits.map(\.metric))
        hidden = readings.map(\.metric).filter { !visible.contains($0) }
        regions = hits
        image = Self.strip(size: NSSize(width: max(1, x), height: height), placements: placements)
        image.isTemplate = true
        // Keep the optional transfer colors separate from the template.
        if design.colorTransfers, visible.contains(.network) {
            transferInk = Self.strip(size: image.size, placements: placements, transferColors: true)
        } else { transferInk = nil }
    }

    // Give Core Animation a tagged source for the glyph mask. Untagged
    // device RGB images can require an extra conversion on every commit.
    private static let stripColorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    /// AppKit draws the status item again for menu bar replicas. The editor
    /// also displays the same image. Rasterize the monochrome strip once at
    /// Retina resolution, leaving the tint and highlight to the system.
    @MainActor
    private static func strip(size: NSSize, placements: [(Row, NSRect)], transferColors: Bool = false) -> NSImage {
        let scale: CGFloat = 2
        func draw() {
            if transferColors {
                for (row, rect) in placements where row.metric == .network { row.drawInk(in: rect) }
            } else {
                for (row, rect) in placements { row.draw(in: rect) }
            }
        }
        // Native BGRA lets Core Animation use this bitmap without a second
        // pass converting the pixels for each update.
        let format = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        if let context = CGContext(data: nil, width: Int(ceil(size.width * scale)),
                                   height: Int(ceil(size.height * scale)), bitsPerComponent: 8,
                                   bytesPerRow: 0, space: stripColorSpace, bitmapInfo: format) {
            context.scaleBy(x: scale, y: scale)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            draw()
            NSGraphicsContext.restoreGraphicsState()
            if let image = context.makeImage() { return NSImage(cgImage: image, size: size) }
        }
        return NSImage(size: size, flipped: false) { _ in
            draw()
            return true
        }
    }

    /// Accessibility and keyboard activation always open the overview.
    @MainActor
    func hit(_ event: NSEvent?, on button: NSStatusBarButton) -> MenuBarMetric? {
        guard let event, event.type == .leftMouseUp,
              let window = button.window, event.window === window else { return nil }
        var point = button.convert(event.locationInWindow, from: nil)
        // AppKit can deliver status item clicks at the center of the whole
        // button. Resolve just those events against the actual pointer.
        if abs(point.x - button.bounds.midX) <= 1 && abs(point.y - button.bounds.midY) <= 1 {
            let pointer = button.convert(window.mouseLocationOutsideOfEventStream, from: nil)
            if button.bounds.contains(pointer) { point = pointer }
        }
        let imageRect = button.cell?.imageRect(forBounds: button.bounds) ?? .zero
        let bounds = imageRect.isEmpty ? button.bounds : imageRect
        let x = point.x - bounds.midX + image.size.width / 2
        let dy = point.y - bounds.midY
        let y = image.size.height / 2 + (button.isFlipped ? -dy : dy)
        return regions.first { x >= $0.rect.minX && x < $0.rect.maxX && (y >= image.size.height / 2
            ? $0.rect.maxY == image.size.height : $0.rect.minY == 0) }?.metric
    }

    func center(of metric: MenuBarMetric) -> CGFloat? { regions.first { $0.metric == metric }?.rect.midX }

    private struct Row {
        private struct TextKey: Hashable {
            let title: String
            let size: CGFloat
        }

        // The same labels, percentages and minimum widths recur across
        // columns and refreshes. Bound the cache even for changing rates.
        @MainActor private static var measured: [TextKey: (NSAttributedString, NSSize)] = [:]
        @MainActor private static var symbols: [TextKey: NSImage] = [:]

        @MainActor
        private static func symbol(_ name: String, size: CGFloat) -> NSImage? {
            let key = TextKey(title: name, size: size)
            if let hit = symbols[key] { return hit }
            guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: size, weight: .medium)) else { return nil }
            if symbols.count >= 64 { symbols.removeAll(keepingCapacity: true) }
            symbols[key] = image
            return image
        }

        @MainActor
        private static func measure(_ title: String, size: CGFloat) -> (NSAttributedString, NSSize) {
            let key = TextKey(title: title, size: size)
            if let hit = measured[key] { return hit }
            let font = NSFont.monospacedDigitSystemFont(ofSize: size, weight: .medium)
            let text = NSAttributedString(string: title, attributes: [.font: font, .foregroundColor: NSColor.black])
            let result = (text, text.size())
            if measured.count >= 128 { measured.removeAll(keepingCapacity: true) }
            measured[key] = result
            return result
        }

        let text: NSAttributedString
        let textSize: NSSize
        let icon: NSImage?
        let width: CGFloat
        let metric: MenuBarMetric?
        let graph: [UInt8?]?
        let graphStyle: MenuAppearance.Graph
        let centered: Bool

        @MainActor
        init(_ title: String, symbol: String? = nil, size: CGFloat, reserve: String = "",
             metric: MenuBarMetric? = nil, graph: [UInt8?]? = nil, graphStyle: MenuAppearance.Graph = .bars, centered: Bool = false) {
            self.metric = metric
            self.graph = graph
            self.graphStyle = graphStyle
            self.centered = centered
            (text, textSize) = Self.measure(title, size: size)
            icon = symbol.flatMap { Self.symbol($0, size: size) }
            let reserved = reserve.isEmpty ? 0 : Self.measure(reserve, size: size).1.width
            let iconWidth = icon.map { $0.size.width + (title.isEmpty ? 0 : 2) } ?? 0
            width = graph == nil ? ceil(iconWidth + max(textSize.width, reserved)) : 34
        }

        func drawInk(in rect: NSRect) {
            let ink = NSMutableAttributedString(attributedString: text)
            let all = NSRange(location: 0, length: ink.length)
            ink.addAttribute(.foregroundColor, value: NSColor.clear, range: all)
            for (symbol, color) in [("↓", NSColor.systemBlue), ("↑", NSColor.systemOrange)] {
                let range = (ink.string as NSString).range(of: symbol, options: .backwards)
                if range.location != NSNotFound { ink.addAttribute(.foregroundColor, value: color, range: range) }
            }
            ink.draw(at: origin(in: rect))
        }

        func origin(in rect: NSRect) -> NSPoint {
            let x = centered ? rect.midX - textSize.width / 2 : rect.minX + (icon.map { $0.size.width + 2 } ?? 0)
            return NSPoint(x: round(x), y: round(rect.midY - textSize.height / 2))
        }

        func draw(in rect: NSRect) {
            if let graph {
                let step = rect.width / CGFloat(max(1, graph.count))
                NSColor.black.set()
                var last: NSPoint?
                for (i, value) in graph.enumerated() {
                    guard let value else { last = nil; continue }
                    let h = max(1, CGFloat(value) * (rect.height - 2) / 100)
                    let x = rect.minX + CGFloat(i) * step
                    let bottom = rect.minY + 1
                    let point = NSPoint(x: x + step / 2, y: bottom + h)
                    if graphStyle == .bars || (last == nil && graphStyle == .area) {
                        NSRect(x: x, y: bottom, width: max(1, step - 0.35), height: h).fill()
                    } else if let last {
                        let path = NSBezierPath()
                        path.move(to: last)
                        path.line(to: point)
                        if graphStyle == .area {
                            path.line(to: .init(x: point.x, y: bottom))
                            path.line(to: .init(x: last.x, y: bottom))
                            path.close()
                            path.fill()
                        } else { path.lineWidth = 1.2; path.stroke() }
                    } else {
                        NSBezierPath(ovalIn: .init(x: point.x - 0.75, y: point.y - 0.75, width: 1.5, height: 1.5)).fill()
                    }
                    last = point
                }
                return
            }
            if let icon {
                let x = centered ? round(rect.midX - icon.size.width / 2) : rect.minX
                icon.draw(at: NSPoint(x: x, y: round(rect.midY - icon.size.height / 2)),
                          from: .zero, operation: .sourceOver, fraction: 1)
            }
            text.draw(at: origin(in: rect))
        }
    }
}

private extension MenuBarMetric {
    func style(used: Bool) -> (prefix: String, symbol: String?, reserve: String) {
        switch self {
        case .cpu: ("CPU ", "cpu", "100%")
        case .gpu: ("GPU ", "display", "100%")
        case .temperature: ("", "thermometer.medium", "100°C")
        case .fan: ("Fan ", "fan", "9999")
        case .power: ("", "bolt", "99W")
        case .memory: ("RAM ", "memorychip", "100%")
        case .battery: ("", nil, "100%")
        case .gpuMemory: ("GPU ", "memorychip", "9.9G")
        case .batteryTime: ("", "clock", "9h 59m")
        case .batteryFlow: ("", "battery.75percent", "+99W")
        case .accessories: ("BT ", "headphones", "100%")
        case .storage: (used ? "Disk " : "Free ", "internaldrive", used ? "100%" : "999G")
        case .swap: ("Swap ", "arrow.left.arrow.right", "9.9G")
        case .pressure: ("RAM ", "gauge.with.dots.needle.50percent", "")
        case .thermals: ("", nil, "")
        case .uptime: ("Up ", "clock", "")
        case .network: ("", nil, "↓ 999M")
        case .disk: ("", nil, "W 999M")
        }
    }
}

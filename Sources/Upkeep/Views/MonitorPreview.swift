import Combine
import SwiftUI

/// SwiftUI only needs to lay out the editor when the strip changes shape.
/// Send new pixels and values directly to the fixed-size AppKit controls.
@MainActor @Observable
final class MonitorPreviewState {
    struct Layout: Equatable {
        let size: NSSize
        let compressed: Bool
        let automaticallyStacked: Bool
        let hidden: [MenuBarMetric]
        let unavailable: [MenuBarMetric]
        let regions: [MenuBarLabel.Region]

        init(_ label: MenuBarLabel) {
            size = label.image.size
            compressed = label.compressed
            automaticallyStacked = label.automaticallyStacked
            hidden = label.hidden
            unavailable = label.unavailable
            regions = label.regions
        }
    }

    private(set) var layout: Layout?
    let updates = CurrentValueSubject<MenuBarLabel?, Never>(nil)
    @ObservationIgnored var visible = true

    func update(_ next: MenuBarLabel?) {
        guard visible else { return }
        let geometry = next.map(Layout.init)
        if layout != geometry { layout = geometry }
        updates.send(next)
    }
}

/// Isolate live updates from text fields, focus, drag gestures and the toolbar.
struct MonitorPreview: View {
    let display: MonitorPreviewState
    let workspace: Bool
    let order: [MenuBarMetric]
    let inspect: ((MenuBarMetric) -> Void)?

    @ViewBuilder
    var body: some View {
        if let label = display.layout {
            VStack(spacing: 5) {
                HStack {
                    Text(label.compressed ? "Compact to fit" : label.automaticallyStacked ? "Stacked to fit" : "Live preview")
                    Spacer()
                    if !label.hidden.isEmpty {
                        Text("\(label.hidden.count) in overflow")
                            .help(label.hidden.map(\.title).joined(separator: ", "))
                    }
                    Text("\(Int(label.size.width)) pt").monospacedDigit()
                        .help("Width of the icon and readings, excluding macOS spacing")
                }.font(.caption).foregroundStyle(.secondary)
                PreviewContent(display: display)
                    .allowsHitTesting(false)
                    .frame(maxWidth: label.size.width)
                    .frame(height: label.size.height)
                    .frame(maxWidth: .infinity, minHeight: workspace ? 54 : 38)
                    .background(.primary.opacity(0.065), in: RoundedRectangle(cornerRadius: 9))
                    .overlay {
                        if let inspect { previewLinks(label, inspect: inspect) }
                    }
                if !label.unavailable.isEmpty {
                    Text("Unavailable here · " + label.unavailable.map(\.title).joined(separator: ", ")).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func previewLinks(_ label: MonitorPreviewState.Layout, inspect: @escaping (MenuBarMetric) -> Void) -> some View {
        GeometryReader { proxy in
            let size = label.size
            let scale = min(1, proxy.size.width / size.width)
            let byMetric = Dictionary(grouping: label.regions, by: \.metric)
            ForEach(order, id: \.self) { metric in
                if let regions = byMetric[metric] {
                    let rect = regions.reduce(CGRect.null) { $0.union($1.rect) }
                    Button {
                        inspect(metric)
                    } label: {
                        Color.clear.contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Inspect \(metric.title)")
                    .help("Inspect \(metric.title)")
                    .frame(width: rect.width * scale, height: rect.height * scale)
                    .position(x: proxy.size.width / 2 + (rect.midX - size.width / 2) * scale,
                              y: proxy.size.height / 2 - (rect.midY - size.height / 2) * scale)
                }
            }
        }
    }
}

/// A reading has an assigned rectangle. Drawing in it avoids invalidating
/// the window's intrinsic sizes when the number of digits changes.
private struct PreviewContent: NSViewRepresentable {
    let display: MonitorPreviewState
    var metric: MenuBarMetric?

    func makeNSView(context: Context) -> Canvas {
        let view = Canvas()
        view.setAccessibilityElement(true)
        return view
    }

    func updateNSView(_ view: Canvas, context: Context) {
        guard view.source !== display || view.metric != metric else { return }
        view.source = display
        view.metric = metric
        view.setAccessibilityRole(metric == nil ? .image : .staticText)
        view.subscription = display.updates.sink { [weak view] label in
            view?.show(label)
        }
    }

    final class Canvas: NSView {
        weak var source: MonitorPreviewState?
        var metric: MenuBarMetric?
        var subscription: AnyCancellable?
        private var text: NSAttributedString?
        private var image: NSImage?
        private var ink: NSImage?

        func show(_ label: MenuBarLabel?) {
            if let metric {
                let value = label?.values.first { $0.metric == metric }
                let description = value?.description ?? "Pin this reading to monitor it"
                if toolTip != description {
                    toolTip = description
                    setAccessibilityValue(description)
                }
                let missing = value?.unavailable == true
                let reading = value.map { $0.text + ($0.secondLine.map { "  " + $0 } ?? "") } ?? "—"
                let string = missing ? "Unavailable" : reading
                guard text?.string != string else { return }
                let font = NSFont.preferredFont(forTextStyle: .callout)
                text = NSAttributedString(string: string, attributes: [
                    .font: missing ? font : NSFont.monospacedDigitSystemFont(ofSize: font.pointSize, weight: .medium),
                    .foregroundColor: missing ? NSColor.secondaryLabelColor : NSColor.labelColor
                ])
            } else {
                setAccessibilityLabel(label?.description)
                guard image !== label?.image || ink !== label?.transferInk else { return }
                image = label?.image
                ink = label?.transferInk
            }
            needsDisplay = true
        }

        override func draw(_ dirtyRect: NSRect) {
            guard let context = NSGraphicsContext.current?.cgContext, !bounds.isEmpty else { return }
            if let text, metric != nil {
                let size = text.size()
                let scale = min(1, bounds.width / max(size.width, 1))
                context.saveGState()
                context.translateBy(x: bounds.maxX - size.width * scale, y: round(bounds.midY - size.height * scale / 2))
                context.scaleBy(x: scale, y: scale)
                text.draw(at: .zero)
                context.restoreGState()
            } else if let image, let mask = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                let size = image.size
                let scale = min(1, bounds.width / size.width, bounds.height / size.height)
                let rect = CGRect(x: bounds.midX - size.width * scale / 2, y: bounds.midY - size.height * scale / 2,
                                  width: size.width * scale, height: size.height * scale)
                context.saveGState()
                context.clip(to: rect, mask: mask)
                NSColor.labelColor.setFill()
                rect.fill()
                context.restoreGState()
                ink?.draw(in: rect)
            }
        }
    }
}

struct MonitorLiveValue: View {
    let display: MonitorPreviewState
    let metric: MenuBarMetric

    var body: some View {
        HStack(spacing: 4) {
            if display.layout?.hidden.contains(metric) == true {
                Image(systemName: "ellipsis.circle").foregroundStyle(.secondary).help("In overflow")
            }
            PreviewContent(display: display, metric: metric)
        }
        .font(.callout)
        .frame(width: 120, height: 22, alignment: .trailing).padding(.trailing, 14)
    }
}

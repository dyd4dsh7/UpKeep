import AppKit
import Combine
import ImageIO
import SwiftUI

@MainActor
enum AppBrand {
    @MainActor private static var appliedUpdateCount: Int?
    private(set) static var appliedDarkAppearance: Bool?
    private static var appearanceObserver: AnyCancellable?
    private static let lightImage = packagedIcon() ?? loadImage(named: "AppIcon")
    private static let darkImage = loadImage(named: "AppIconDark")
    private static let lightDockImage = makeDockImage(from: lightImage)
    private static let darkDockImage = makeDockImage(from: darkImage)

    static func dockImage(for colorScheme: ColorScheme) -> NSImage {
        colorScheme == .dark ? darkDockImage : lightDockImage
    }

    private static func makeDockImage(from artwork: NSImage) -> NSImage {
        // Match the packaged 512px art at 2x. AppKit can retain multiple
        // full-resolution backing images for a single Dock icon. Keep the
        // same transparent margin when the Dock scales the tile.
        NSImage(size: NSSize(width: 256, height: 256), flipped: false) { _ in
            artwork.draw(in: NSRect(x: 20, y: 20, width: 216, height: 216),
                         from: .zero, operation: .sourceOver, fraction: 1)
            return true
        }
    }

    // The Finder icon includes the same 512px artwork as the light Dock tile.
    // Decode just that representation and leave the larger one on disk.
    private static func packagedIcon() -> NSImage? {
        guard let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        for index in 0..<CGImageSourceGetCount(source) {
            let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
            guard properties?[kCGImagePropertyPixelWidth] as? Int == 512,
                  let image = CGImageSourceCreateImageAtIndex(source, index, nil) else { continue }
            return NSImage(cgImage: image, size: .zero)
        }
        return NSImage(contentsOf: url)
    }

    private static func loadImage(named name: String) -> NSImage {
        // Native SwiftPM's generated Bundle.module accessor checks beside the
        // executable and in its build directory, not Contents/Resources. Resolve
        // the packaged bundle first so distribution works after build cleanup.
        let packagedResources = Bundle.main.url(forResource: "Upkeep_Upkeep", withExtension: "bundle")
            .flatMap(Bundle.init(url:))
        let resources = packagedResources ?? Bundle.module
        if let url = resources.url(forResource: name, withExtension: "png"),
           let image = NSImage(contentsOf: url) { return image }
        return NSImage(systemSymbolName: "arrow.triangle.2.circlepath", accessibilityDescription: "Upkeep") ?? NSImage()
    }

    static func image(for colorScheme: ColorScheme) -> NSImage {
        colorScheme == .dark ? darkImage : lightImage
    }

    @MainActor static func applyDockPresentation(updateCount: Int) {
        applyDockPresentation(updateCount: updateCount, force: true)
    }

    @MainActor static func refreshDockPresentationIfNeeded(updateCount: Int) {
        applyDockPresentation(updateCount: updateCount, force: false)
    }

    @MainActor private static func applyDockPresentation(updateCount: Int, force: Bool) {
        let application = NSApplication.shared
        // MenuBarController owns Dock visibility. Refreshing artwork after a
        // launch, activation or appearance change must never reveal the icon.
        guard application.activationPolicy() == .regular else { return }
        if appearanceObserver == nil {
            appearanceObserver = application.publisher(for: \.effectiveAppearance).sink { _ in
                Task { @MainActor in
                    refreshDockPresentationIfNeeded(updateCount: appliedUpdateCount ?? 0)
                }
            }
        }
        let isDark = application.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        guard force || appliedUpdateCount != updateCount || appliedDarkAppearance != isDark else { return }

        // AppKit sizes the image and draws the badge. Only choose the artwork;
        // never replace the Dock tile with a custom drawing view.
        if force || appliedDarkAppearance != isDark {
            application.dockTile.contentView = nil
            application.applicationIconImage = dockImage(for: isDark ? .dark : .light)
        }
        application.dockTile.badgeLabel = updateCount > 0
            ? (updateCount > 999 ? "999+" : String(updateCount))
            : nil
        application.dockTile.display()
        appliedUpdateCount = updateCount
        appliedDarkAppearance = isDark
    }
}

struct AppBrandIcon: View {
    @Environment(\.colorScheme) private var colorScheme
    let size: CGFloat

    var body: some View {
        Image(nsImage: AppBrand.image(for: colorScheme))
            .resizable().scaledToFit().frame(width: size, height: size)
            .accessibilityLabel("Upkeep")
    }
}

import AppKit
import Foundation

struct AppIconIdentity: Hashable {
    let path: String
    let modifiedAt: Date?

    init(path: String, modifiedAt: Date) {
        self.path = path
        self.modifiedAt = modifiedAt
    }

    init(url: URL) {
        path = url.standardizedFileURL.path
        // URL resource values can retain a previously read modification date.
        modifiedAt = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
    }
}

final class AppIconCache {
    private let cache = NSCache<NSString, NSImage>()
    private let loader: (String) -> NSImage

    init(limit: Int = 256, loader: @escaping (String) -> NSImage = AppIconCache.thumbnail) {
        cache.countLimit = max(1, limit)
        self.loader = loader
    }

    // One representation covers the largest inspector icon at Retina scale.
    // Do not retain Finder's complete collection of icon sizes for each row.
    private static func thumbnail(_ path: String) -> NSImage {
        let source = NSWorkspace.shared.icon(forFile: path)
        let pixels = 112
        var rect = CGRect(x: 0, y: 0, width: pixels, height: pixels)
        guard let image = source.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return source }
        if image.width <= pixels, image.height <= pixels { return NSImage(cgImage: image, size: .zero) }
        guard let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return source }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
        guard let thumbnail = context.makeImage() else { return source }
        return NSImage(cgImage: thumbnail, size: .zero)
    }

    func image(for identity: AppIconIdentity) -> NSImage {
        let key = "\(identity.path)|\(identity.modifiedAt?.timeIntervalSince1970.description ?? "missing")" as NSString
        if let image = cache.object(forKey: key) { return image }
        let image = loader(identity.path)
        cache.setObject(image, forKey: key)
        return image
    }
}

/// Memoizes `AppIconIdentity(url:)` (a file stat) so list rows do not stat
/// their bundle on every body evaluation. A path is re-stat'ed after
/// `maximumAge`, so a replaced bundle still gets its new icon.
final class AppIconIdentityCache {
    private final class Entry {
        let identity: AppIconIdentity
        let checkedAt: ContinuousClock.Instant
        init(_ identity: AppIconIdentity, at instant: ContinuousClock.Instant) {
            self.identity = identity
            checkedAt = instant
        }
    }
    private let entries = NSCache<NSString, Entry>()
    private let maximumAge: Duration
    private let resolve: (URL) -> AppIconIdentity

    init(maximumAge: Duration = .seconds(5), limit: Int = 2_048,
         resolve: @escaping (URL) -> AppIconIdentity = AppIconIdentity.init(url:)) {
        self.maximumAge = maximumAge
        entries.countLimit = max(1, limit)
        self.resolve = resolve
    }

    func identity(for url: URL, now: ContinuousClock.Instant = .now) -> AppIconIdentity {
        let key = url.path as NSString
        if let entry = entries.object(forKey: key), entry.checkedAt.duration(to: now) < maximumAge { return entry.identity }
        let identity = resolve(url)
        entries.setObject(Entry(identity, at: now), forKey: key)
        return identity
    }
}

/// Serialize misses off the main actor. Only immutable pixels cross to SwiftUI.
actor AppIconLoader {
    static let shared = AppIconLoader()
    private let identities = AppIconIdentityCache()
    private let icons = AppIconCache()

    enum Request: Equatable, Sendable {
        case file(URL, modifiedAt: Date?)
        case source(paths: [String], generation: UInt64)
    }

    func image(for request: Request) -> CGImage? {
        guard !Task.isCancelled else { return nil }
        return autoreleasepool {
            let image: NSImage?
            switch request {
            case let .file(url, modifiedAt):
                let identity = modifiedAt.map { AppIconIdentity(path: url.path, modifiedAt: $0) }
                    ?? identities.identity(for: url)
                guard identity.modifiedAt != nil, !Task.isCancelled else { return nil }
                image = icons.image(for: identity)
            case let .source(paths, _):
                image = ThirdPartyLogo.installedAppIcon(atAnyOf: paths, identities: identities, icons: icons)
            }
            return image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        }
    }
}

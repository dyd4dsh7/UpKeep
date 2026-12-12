import AppKit
import SwiftUI

/// Loads third-party product logos bundled from `Resources/ThirdPartyLogos`.
/// They identify the tool that manages an item. They are trademarks of their
/// owners, are not covered by Upkeep's MIT licence, and are listed with their
/// sources and terms in THIRD_PARTY_NOTICES.md. A name without a bundled logo
/// falls back to a system symbol at the call site. A `<name>-dark` file, when present, is the
/// official or permitted variant for dark appearance.
@MainActor
enum ThirdPartyLogo {
    private static var cache: [String: NSImage] = [:]
    private static var missing = Set<String>()

    static func image(named name: String, in scheme: ColorScheme) -> NSImage? {
        if scheme == .dark, let dark = image(resource: "\(name)-dark") { return dark }
        return image(resource: name)
    }

    private static func image(resource: String) -> NSImage? {
        if let image = cache[resource] { return image }
        guard !missing.contains(resource), let url = url(named: resource),
              let image = NSImage(contentsOf: url) else {
            missing.insert(resource)
            return nil
        }
        cache[resource] = image
        return image
    }

    nonisolated static func installedAppIcon(atAnyOf paths: [String],
                                            identities: AppIconIdentityCache = AppIconIdentityCache(),
                                            icons: AppIconCache = AppIconCache()) -> NSImage? {
        for path in paths {
            let identity = identities.identity(for: URL(fileURLWithPath: path, isDirectory: true))
            if identity.modifiedAt != nil { return icons.image(for: identity) }
        }
        return nil
    }

    nonisolated static func url(named name: String) -> URL? {
        Bundle.module.url(forResource: name, withExtension: "png")
            ?? Bundle.module.url(forResource: name, withExtension: "svg")
    }

    /// Every bundled logo name. Lookups use `url(named:)`; tests use this list to
    /// check that each logo loads and that every manager with a logo has one.
    nonisolated static let bundledNames: Set<String> = [
        "bun", "cargo", "composer", "deno", "dotnet", "github", "go", "homebrew",
        "lmstudio", "macports", "mise", "nix", "node", "npm", "ollama", "pipx",
        "pnpm", "python", "rubygems", "rustup", "sparkle", "uv", "volta",
        "vscode", "yarn"
    ]
}

import SwiftUI

struct AppIcon: View {
    @Environment(\.upkeepItemRowSelected) private var isSelected
    private let request: AppIconLoader.Request
    private let size: CGFloat
    private let fallback: String?
    @UpkeepState private var loaded: (request: AppIconLoader.Request, image: CGImage)?

    init(app: InstalledApp, size: CGFloat) {
        request = .file(app.url, modifiedAt: app.modifiedAt)
        self.size = size
        fallback = nil
    }

    init(url: URL, size: CGFloat, fallback: String? = nil) {
        request = .file(url, modifiedAt: nil)
        self.size = size
        self.fallback = fallback
    }

    init(source: SidebarDestination, generation: UInt64) {
        request = .source(paths: source.installedAppPaths, generation: generation)
        size = 16
        fallback = source.systemImage
    }

    var body: some View {
        Group {
            if let loaded, loaded.request == request {
                Image(decorative: loaded.image, scale: 2)
                    .resizable().scaledToFit()
            } else if let fallback {
                Image(systemName: fallback).symbolRenderingMode(.monochrome)
            } else {
                WorkspaceGlyph(systemImage: "macwindow", size: size, color: isSelected ? .primary : nil)
            }
        }
        .frame(width: size, height: size)
        .task(id: request) {
            let image = await AppIconLoader.shared.image(for: request)
            guard !Task.isCancelled else { return }
            loaded = image.map { (request, $0) }
        }
    }
}

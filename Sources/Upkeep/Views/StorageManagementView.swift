import AppKit
import SwiftUI

struct StorageManagementView: View {
    let model: StorageExplorerState
    let showBackups: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Use the app that manages each library. Upkeep won’t move these items.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            row("Mac storage", "Review large documents, unused apps and downloads in System Settings.",
                "internaldrive", "Open Storage") {
                guard let url = URL(string: "x-apple.systempreferences:com.apple.settings.Storage"),
                      NSWorkspace.shared.open(url) else {
                    model.message = "Open System Settings, then General and Storage."
                    return
                }
            }
            row("iCloud Drive", "In Finder, open iCloud Drive. Control-click a synced item and choose Remove Download to keep it in iCloud.",
                "icloud", "Open Finder") {
                NSWorkspace.shared.open(FileManager.default.homeDirectoryForCurrentUser)
            }
            row("Photos", "Open Duplicates under Utilities in Photos. Check the originals before merging copies.",
                "photo.on.rectangle", "Open Photos") {
                model.openApplication("com.apple.Photos", name: "Photos")
            }
            row("iPhone and iPad backups", "Connect the device, select it in Finder and choose General, then Manage Backups.",
                "iphone.gen3", "Open Finder") {
                NSWorkspace.shared.open(FileManager.default.homeDirectoryForCurrentUser)
            }
            row("Simulator devices and runtimes", "Use Window › Devices and Simulators for devices. Use Settings › Components for shared runtimes.",
                "hammer", "Open Xcode") {
                model.openApplication("com.apple.dt.Xcode", name: "Xcode")
            }
            row("Upkeep backups", "Review protected recovery copies and manage update backups separately from Cleaner.",
                "clock.arrow.circlepath", "Review Backups", action: showBackups)
        }
    }

    private func row(_ title: String, _ detail: String, _ symbol: String, _ label: String,
                     action: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 13) {
            WorkspaceGlyph(systemImage: symbol, size: 36)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.headline)
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Button(label, action: action).fixedSize().accessibilityLabel("\(label) for \(title)")
        }
        .padding(14).upkeepSurface()
    }
}

extension StorageExplorerState {
    func openApplication(_ identifier: String, name: String) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier) else {
            message = "\(name) is unavailable on this Mac."
            return
        }
        message = nil
        Task {
            do { _ = try await NSWorkspace.shared.openApplication(at: url, configuration: .init()) }
            catch { message = "Couldn’t open \(name). \(error.localizedDescription)" }
        }
    }
}

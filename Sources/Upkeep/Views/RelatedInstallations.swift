import SwiftUI
import AppKit

/// Compare known installations without treating separate environments as redundant.
struct RelatedInstallations: View {
    @UpkeepStoreReference private var store
    var app: InstalledApp? = nil
    var package: DeveloperPackage? = nil

    private typealias Copy = (id: String, version: String, location: String, context: String)
    private enum Source: Equatable {
        case app(UInt64, String)
        case package(UInt64, DeveloperPackageManager, String)
    }
    @UpkeepState private var projection = ListProjectionCache<Copy, Source>()

    private var copies: [Copy] {
        if let bundleID = app?.bundleIdentifier, !bundleID.isEmpty {
            return projection.values(for: .app(store.library.appGeneration, bundleID)) {
                store.apps.lazy.filter { $0.bundleIdentifier == bundleID }
                    .map { (id: $0.id, version: $0.installedVersion, location: $0.url.path, context: $0.name) }
                    .sorted { $0.location < $1.location }
            }
        }
        if let package {
            return projection.values(for: .package(store.library.developerGeneration, package.manager, package.name)) {
                store.developerPackages.lazy.filter { $0.manager == package.manager && $0.name == package.name }
                    .map { (id: $0.id, version: $0.currentVersion, location: $0.executablePath, context: $0.installationContext ?? $0.manager.rawValue) }
                    .sorted { $0.location < $1.location }
            }
        }
        return []
    }

    var body: some View {
        let installations = copies
        if installations.count > 1 {
            DisclosureGroup("Installations (\(installations.count))") {
                VStack(alignment: .leading, spacing: 12) {
                    Text("These installations may belong to separate environments. Review each location before making changes.")
                        .font(.callout).foregroundStyle(.secondary)
                    if installations.dropFirst().contains(where: { $0.version != installations[0].version }) {
                        Label("Different versions installed", systemImage: "arrow.triangle.branch")
                            .font(.callout.weight(.medium))
                    }
                    ForEach(installations, id: \.id) { copy in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(copy.context).fontWeight(.medium)
                                Spacer()
                                Text(copy.version).monospacedDigit()
                            }
                            Text(copy.location)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                            HStack {
                                Button("Show in Finder") {
                                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: copy.location)])
                                }
                                Spacer()
                                if copy.id == (app?.id ?? package?.id) {
                                    Label("Selected", systemImage: "checkmark")
                                        .foregroundStyle(.secondary)
                                } else {
                                    Button("Inspect") { select(copy.id) }
                                }
                            }
                            .font(.caption)
                        }
                        .upkeepOutlinedInspectorCard()
                    }
                }
                .padding(.top, 10)
            }
        }
    }

    private func select(_ id: String) {
        if app != nil {
            store.selectedApp = store.app(forID: id)
        } else if store.selection == .updates {
            store.updateInspectorSelection = .developer(id)
        } else {
            store.selectedDeveloperPackageID = id
        }
    }
}

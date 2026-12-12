import AppKit
import SwiftUI

struct AdoptableView: View {
    @UpkeepStoreReference private var store
    @UpkeepState private var compactHeader = false

    var body: some View {
        let snapshot = store.adoptionSnapshot
        VStack(spacing: 0) {
            if snapshot.items.isEmpty, store.isScanning {
                WorkspaceScanningState(title: "Matching apps with Homebrew…",
                                       detail: "Adoptable apps appear here when the check finishes.")
                    .upkeepStateTransition()
            } else if snapshot.items.isEmpty {
                WorkspaceEmptyState(
                    "No adoptable apps",
                    systemImage: "shippingbox",
                    description: Text("Upkeep matches installed apps with Homebrew’s official cask catalog.")
                ).frame(maxWidth: .infinity, maxHeight: .infinity)
                    .upkeepStateTransition()
            } else {
                List(selection: selectedAppID) {
                    ForEach(snapshot.items) { item in
                        adoptionRow(item)
                    }
                }
                .upkeepContentList()
                .upkeepStateTransition()
            }
        }
        .upkeepAnimated(for: snapshot.ids)
        .onChange(of: snapshot.ids) { _, ids in
            if let app = store.selectedApp, !ids.contains(app.id) { store.selectedApp = nil }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                WorkspaceSummary(
                    title: compactHeader ? "Adoptable" : "Homebrew Adoption",
                    detail: WorkspaceSummary.count(snapshot.items.count, "matching app", "matching apps"),
                    systemImage: "shippingbox"
                )
                if !snapshot.items.isEmpty {
                    Label {
                        Text("Adopt an app to manage it with Homebrew. You may need an administrator password.")
                            .fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "lock.shield").foregroundStyle(Color.accentColor)
                    }
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, UpkeepLayout.pageInset)
                    .padding(.vertical, 12)
                    .background(Color.accentColor.opacity(0.045))
                    Divider()
                }
            }
        }
        .onGeometryChange(for: Bool.self) { $0.size.width < 375 } action: { compactHeader = $0 }
        .toolbar {
            ToolbarItem(placement: .primaryAction) { ScanToolbarButton() }
        }
    }

    private func adoptionRow(_ item: AdoptableApp) -> some View {
        let operation = OperationID.homebrewAdoption(item.id)
        let busy = store.isWorking(operation)
        let ignored = store.isHomebrewAdoptionIgnored(item.app)
        return StandardItemRow(isSelected: store.selectedApp?.id == item.id) {
            AppIcon(app: item.app, size: 36)
        } content: {
            ItemIdentityView(
                title: item.app.name, detail: item.caskToken,
                isRunning: store.isRunningForDisplay(item.app),
                tag: ignored ? "Ignored" : nil,
                prereleaseChannel: item.prereleaseChannel,
                showsIntelWarning: item.app.needsAppleSiliconMigration
            )
        } accessories: {
            AdoptionVersions(item: item)
            if ignored {
                Button("Restore") { store.restoreHomebrewAdoption(item.app) }
                    .help("Allow Homebrew adoption for \(item.app.name) again")
                    .listRowPrimaryAction()
                    .disabled(busy)
            } else {
                Button {
                    Task { await store.adopt(item) }
                } label: {
                    WorkingActionLabel(isWorking: busy, idleTitle: "Adopt…", workingTitle: "Adopting…",
                                       phase: store.updatePhase(for: operation))
                }
                .listRowPrimaryAction()
                .help("Review adoption of \(item.app.name) with the \(item.caskToken) cask")
                .disabled(busy)
            }
        }
        .tag(item.id)
        .contentShape(Rectangle())
        .contextMenu {
            Button("View Details") { store.selectedApp = item.app }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.app.url]) }
            Divider()
            if ignored {
                Button("Restore Homebrew Adoption") { store.restoreHomebrewAdoption(item.app) }.disabled(busy)
            } else {
                Button("Ignore Homebrew Adoption") { store.ignoreHomebrewAdoption(item.app) }.disabled(busy)
            }
        }
    }

    private var selectedAppID: Binding<String?> {
        Binding(
            get: {
                guard let app = store.selectedApp else { return nil }
                return store.adoptableApp(for: app)?.id
            },
            set: { identifier in
                store.selectedApp = identifier.flatMap { store.adoptableApp(forID: $0)?.app }
            }
        )
    }
}

/// Adoption registers an existing installation. It does not promise a version upgrade.
struct AdoptionVersions: View {
    @Environment(\.listColumns) private var columns
    let item: AdoptableApp

    var body: some View {
        HStack(spacing: 12) {
            version("Installed", item.app.installedVersion, width: columns.currentVersion)
            version("Homebrew", item.caskVersion, width: columns.latestVersion)
        }
        .accessibilityElement(children: .combine)
        .help("Installed \(item.app.installedVersion) · Homebrew \(item.caskVersion)")
    }

    private func version(_ label: String, _ value: String, width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.callout.monospacedDigit()).truncationMode(.middle)
        }
        .lineLimit(1)
        .frame(width: width, alignment: .leading)
    }
}

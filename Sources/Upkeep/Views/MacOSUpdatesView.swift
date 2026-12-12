import SwiftUI

private struct MacOSUpdateGroups {
    var updates: [MacOSUpdate] = []
    var installers: [MacOSUpdate] = []
    var identity: [String] = []

    init(_ items: [MacOSUpdate], includeInstallers: Bool, revealedID: String?) {
        for item in items {
            if item.isFullInstaller {
                guard includeInstallers || item.id == revealedID else { continue }
                installers.append(item)
            } else {
                updates.append(item)
            }
            identity.append(item.id)
        }
    }

    var isEmpty: Bool { identity.isEmpty }

    @MainActor func summary(_ state: UpdateCheckState) -> String {
        if state == .checking { return "Checking Apple for updates…" }
        if state == .failed || state == .partial {
            return isEmpty ? "Check incomplete" : "Check incomplete · Showing last known results"
        }
        guard !isEmpty else { return state == .complete ? "No updates available" : state.title }
        var counts: [String] = []
        if !updates.isEmpty { counts.append(WorkspaceSummary.count(updates.count, "update", "updates")) }
        if !installers.isEmpty { counts.append(WorkspaceSummary.count(installers.count, "full installer", "full installers")) }
        return counts.joined(separator: " · ") + " available from Apple"
    }
}

struct MacOSUpdatesView: View {
    @UpkeepStoreReference private var store
    @EnvironmentObject private var settings: AppSettings
    @UpkeepState private var selectedUpdateID: String?

    private static let installedVersion: String = {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let patch = os.patchVersion == 0 ? "" : ".\(os.patchVersion)"
        return "macOS \(os.majorVersion).\(os.minorVersion)\(patch)"
    }()

    var body: some View {
        let state = store.macOSCheckState
        let groups = MacOSUpdateGroups(store.macOSUpdates, includeInstallers: settings.sidebarViewMode == .advanced,
                                       revealedID: revealedUpdateID)
        VStack(spacing: 0) {
            if groups.isEmpty {
                WorkspaceEmptyState(
                    state == .complete ? "Your Mac is up to date" : state.title,
                    systemImage: state.symbol,
                    description: Text(state == .complete
                        ? "Upkeep will show new macOS updates here when Apple makes them available."
                        : state.detail)
                ).frame(maxWidth: .infinity, maxHeight: .infinity)
                    .upkeepStateTransition()
            } else {
                systemList(groups)
                    .upkeepStateTransition()
            }
        }
        .upkeepAnimated(for: groups.identity)
        .safeAreaInset(edge: .top, spacing: 0) {
            WorkspaceSummary(title: "Software Update", detail: groups.summary(state), systemImage: "desktopcomputer") {
                VStack(alignment: .trailing, spacing: 3) {
                    Text("Installed").font(.caption).foregroundStyle(.secondary)
                    Text(Self.installedVersion).font(.callout.weight(.medium).monospacedDigit())
                }
                .accessibilityElement(children: .combine)
            }
        }
        .toolbar {
            if settings.sidebarViewMode == .advanced {
                ToolbarItem(placement: .primaryAction) {
                    Button("Beta Updates…") { store.openBetaSettings() }
                        .toolbarControlLabel("Choose macOS beta updates")
                }
                upkeepToolbarSpacer()
            }
            ToolbarItem(placement: .primaryAction) {
                AsyncToolbarButton(
                    title: "Check for macOS updates",
                    systemImage: "arrow.clockwise",
                    isWorking: state == .checking,
                    action: store.refreshMacOS
                )
            }
        }
    }

    private var revealedUpdateID: String? {
        guard case let .macOS(id) = store.navigation.inventoryReveal else { return nil }
        return id
    }

    private func systemList(_ groups: MacOSUpdateGroups) -> some View {
        ScrollViewReader { proxy in
            List(selection: $selectedUpdateID) {
                if !groups.updates.isEmpty {
                    Section {
                        ForEach(groups.updates) { update in systemRow(update) }
                    } header: {
                        WorkspaceSectionLabel(title: "Available Updates")
                    } footer: {
                        SettingsFooter("Upkeep saves the plan in History. Install when ready in System Settings.")
                            .lineLimit(nil)
                    }
                }
                if !groups.installers.isEmpty {
                    Section {
                        ForEach(groups.installers) { update in systemRow(update) }
                    } header: {
                        WorkspaceSectionLabel(title: "Full macOS Installers")
                    } footer: {
                        SettingsFooter("Installers offered by Apple for clean installs, upgrades, and recovery media.")
                            .lineLimit(nil)
                    }
                }
            }
            .upkeepContentList()
            .onChange(of: groups.identity) { _, ids in
                if let selectedUpdateID, !ids.contains(selectedUpdateID) { self.selectedUpdateID = nil }
            }
            .onChange(of: revealedUpdateID, initial: true) { _, id in
                guard let id, groups.identity.contains(id) else { return }
                selectedUpdateID = id
                proxy.scrollTo(id, anchor: .center)
            }
        }
    }

    private func systemRow(_ update: MacOSUpdate) -> some View {
        MacOSUpdateRow(update: update, isSelected: selectedUpdateID == update.id)
            .tag(update.id)
            .id(update.id)
    }
}

/// Keep restart notices, version numbers and the Settings handoff consistent
/// across Updates, Software Update and global search.
struct MacOSUpdateRow: View {
    @UpkeepStoreReference private var store
    let update: MacOSUpdate
    var isSelected = false
    var isSearchResult = false

    var body: some View {
        let opening = store.isWorking(.macOSUpdate(update.id))
        StandardItemRow(isSelected: isSelected) {
            WorkspaceGlyph(systemImage: update.isFullInstaller ? "internaldrive" : "apple.logo",
                           size: 36, color: update.isBeta ? .purple : nil)
        } content: {
            ItemIdentityView(title: update.title, detail: detail, prereleaseChannel: update.prereleaseChannel)
        } accessories: {
            InstalledVersionView(version: update.version, alignsWithTransitions: false)
            if isSearchResult {
                Button("Show Update") { store.revealInventoryResult(.macOS(update.id)) }
                    .listRowPrimaryAction()
                    .help("Show this item in the macOS workspace")
            } else {
                Button { Task { await store.prepareMacOSUpdate(update) } } label: {
                    WorkingActionLabel(isWorking: opening, idleTitle: "Open in Settings", workingTitle: "Opening…")
                }
                .listRowPrimaryAction()
                .disabled(opening)
                .help("Record this plan in History and open Software Update in System Settings")
            }
        }
    }

    private var detail: String {
        var parts = [update.isFullInstaller ? "Full macOS installer" : "System update"]
        if update.requiresRestart { parts.append("Restart required") }
        if let size = formattedSize(update.size) { parts.append(size) }
        return parts.joined(separator: " · ")
    }

    private func formattedSize(_ value: String?) -> String? {
        guard let value else { return nil }

        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lowercased = trimmed.lowercased()
        let units: [(suffix: String, multiplier: Double)] = [
            ("kib", 1_024),
            ("mib", 1_048_576),
            ("gib", 1_073_741_824),
            ("kb", 1_000),
            ("mb", 1_000_000),
            ("gb", 1_000_000_000)
        ]

        for unit in units where lowercased.hasSuffix(unit.suffix) {
            let numberText = trimmed.dropLast(unit.suffix.count).trimmingCharacters(in: .whitespaces)
            guard let number = Double(numberText), number >= 0,
                  let bytes = Int64(exactly: (number * unit.multiplier).rounded()) else { continue }
            return ByteCountFormatter.string(
                fromByteCount: bytes,
                countStyle: .file
            )
        }

        return trimmed
    }
}

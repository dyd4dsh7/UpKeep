import SwiftUI

struct LocalModelsView: View {
    @UpkeepStoreReference private var store
    @UpkeepState private var modelPendingUninstall: LocalLLMModel?
    @UpkeepState private var largestFirst = false
    @UpkeepState private var projection = ProjectionCache<InventorySnapshot<LocalLLMModel>, ListProjectionKey<Bool>>()

    var body: some View {
        let snapshot = modelSnapshot
        let models = snapshot.items
        VStack(spacing: 0) {
            if models.isEmpty, store.isScanning || store.isWorking(.localModelScan) {
                WorkspaceScanningState(title: "Checking local models…",
                                       detail: "Models appear here when the check finishes.")
                    .upkeepStateTransition()
            } else if models.isEmpty {
                WorkspaceEmptyState(
                    "No local models found", systemImage: "brain.head.profile",
                    description: Text("Models appear here when Ollama, LM Studio, or the Hugging Face cache has models installed.")
                )
                .upkeepStateTransition()
            } else {
                modelList(snapshot)
                    .upkeepStateTransition()
            }
        }
        .upkeepAnimated(for: snapshot.ids)
        .onChange(of: snapshot.ids, initial: true) { _, ids in
            if store.needsReselection(store.selectedLocalModelID, in: ids), store.selectedLocalModelID != ids.first {
                store.selectedLocalModelID = ids.first
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            WorkspaceSummary(title: "AI Models",
                detail: "\(WorkspaceSummary.count(models.count, "model", "models")) · \(WorkspaceSummary.count(snapshot.updateCount, "update", "updates"))",
                systemImage: "brain.head.profile") {
                if models.count > 1 {
                    Toggle("Largest First", isOn: $largestFirst)
                        .toggleStyle(.button)
                        .help("Sort by reported size, with unknown sizes last. Turn off to show updates first.")
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                AsyncToolbarButton(
                    title: "Check local models",
                    systemImage: "arrow.clockwise",
                    isWorking: store.isWorking(.localModelScan),
                    action: { _ = await store.scanLocalModels() }
                )
            }
        }
        .localModelUninstallConfirmation($modelPendingUninstall)
    }

    private func modelList(_ snapshot: InventorySnapshot<LocalLLMModel>) -> some View {
        List(snapshot.items, selection: $store.navigation.selectedLocalModelID) { model in
            LocalModelRow(
                store: store,
                model: model,
                description: store.itemDescription(for: model),
                isSelected: model.id == store.selectedLocalModelID,
                exclusion: store.exclusion(for: model),
                isWorking: store.isWorking(.localModel(model.id)),
                requestUninstall: { modelPendingUninstall = model }
            )
            .equatable()
            .tag(model.id)
        }
        .upkeepContentList()
        .task(id: store.library.localModelGeneration) { await store.loadDescriptions(for: snapshot.items) }
    }

    private var modelSnapshot: InventorySnapshot<LocalLLMModel> {
        let key = ListProjectionKey(generation: store.library.localModelGeneration,
            exclusions: store.settings.exclusionCacheRevision, query: "", filter: largestFirst)
        return projection.values(for: key, expiresAt: store.settings.nextExclusionExpiration) {
            let models = store.localModels.sorted { left, right in
                if key.filter, left.sizeBytes != right.sizeBytes {
                    return (left.sizeBytes ?? -1) > (right.sizeBytes ?? -1)
                }
                if left.isOutdated != right.isOutdated { return left.isOutdated }
                return left.name.localizedStandardCompare(right.name) == .orderedAscending
            }
            return InventorySnapshot(models) { $0.isOutdated && !store.isExcluded($0) }
        }
    }
}

private struct LocalModelRow: View, Equatable {
    let store: UpkeepStore
    let model: LocalLLMModel
    let description: String?
    let isSelected: Bool
    let exclusion: UpdateExclusion?
    let isWorking: Bool
    let requestUninstall: () -> Void

    nonisolated static func == (left: Self, right: Self) -> Bool {
        left.model == right.model
            && left.description == right.description
            && left.isSelected == right.isSelected
            && left.exclusion == right.exclusion
            && left.isWorking == right.isWorking
    }

    var body: some View {
        StandardItemRow(isSelected: isSelected) {
            LocalModelRuntimeIcon(runtime: model.runtime, size: 36)
        } content: {
            LocalModelIdentityView(model: model, description: description)
        } accessories: {
            UpdateVersionAccessory(
                currentVersion: model.installedRevision,
                availableVersion: model.latestRevision,
                showsUpdate: model.isOutdated,
                exclusion: exclusion
            )
            if model.isOutdated && exclusion == nil {
                Button { Task { await store.updateLocalModel(model) } } label: {
                    WorkingActionLabel(
                        isWorking: isWorking,
                        idleTitle: model.updateActionTitle,
                        phase: store.updatePhase(for: .localModel(model.id))
                    )
                }
                    .listRowPrimaryAction()
                    .disabled(isWorking)
            } else {
                ListActionPlaceholder()
            }
        }
        .contextMenu {
            Group {
                if let exclusion {
                    Button("Restore Updates") { store.restore(exclusion) }
                } else {
                    if model.isOutdated {
                        Button(model.updateActionTitle) { Task { await store.updateLocalModel(model) } }
                            .disabled(isWorking)
                        Divider()
                    }
                    UpdateExclusionOptions(
                        skipTitle: "Skip This Revision",
                        ignoreTitle: "Ignore \(model.name) Indefinitely",
                        skip: { store.skip(model) }, ignore: { store.ignore(model) },
                        skipFor: { store.skip(model, duration: $0) },
                        ignoreFor: { store.ignore(model, duration: $0) }
                    )
                }
                Divider()
                Button("Uninstall…", role: .destructive, action: requestUninstall)
                    .disabled(isWorking)
            }
        }
    }
}

struct LocalModelDetail: View {
    @UpkeepStoreReference private var store
    @UpkeepState private var modelPendingUninstall: LocalLLMModel?
    let model: LocalLLMModel?

    var body: some View {
        if let model {
            InfoPanel {
                    InfoPanelHeader(title: model.name, subtitle: store.itemDescription(for: model)) {
                        LocalModelRuntimeIcon(runtime: model.runtime, size: InfoPanelHeader<EmptyView, EmptyView>.iconSize)
                    } facts: {
                        InspectorVersionChip(current: model.installedRevision,
                                             latest: model.isOutdated ? model.latestRevision : nil)
                        InfoChip(text: model.runtime.rawValue)
                        if let variant = model.variant { InfoChip(text: variant) }
                        if let size = model.formattedSize { InfoChip(text: size) }
                        if let channel = model.prereleaseChannel { PrereleaseBadge(channel: channel, isChip: true) }
                    }
                } content: {
                    if model.isOutdated {
                        updateCard(model)
                    } else {
                        Label("Model is current", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
                    }
                    InspectorSection(title: "Model information") {
                        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 12) {
                            GridRow { label("Runtime"); Text(model.runtime.rawValue) }
                            GridRow { label("Installed"); Text(model.installedRevision).monospacedDigit() }
                            GridRow { label("Latest"); Text(model.latestRevision).monospacedDigit() }
                            GridRow { label("Reported size"); Text(model.formattedSize ?? "Unknown") }
                            if let modified = model.modifiedAt { GridRow { label("Downloaded"); Text(modified.formatted(date: .abbreviated, time: .shortened)) } }
                            if let homepage = model.homepage { GridRow { label("Source"); Link(homepage.host() ?? "Open model page", destination: homepage) } }
                        }
                    }
                    uninstallButton(model)
                    DisclosureGroup("How updates work") {
                    Text(howUpdatesWork(model.runtime))
                        .font(.callout).foregroundStyle(.secondary)
                        .padding(.top, 8)
                    }
                }
                .localModelUninstallConfirmation($modelPendingUninstall)
                .task(id: model.id) { await store.loadDescriptions(for: [model]) }
        } else {
            WorkspaceEmptyState("Select a model", systemImage: "brain.head.profile")
        }
    }

    private func howUpdatesWork(_ runtime: LocalModelRuntime) -> String {
        switch runtime {
        case .ollama:
            "Upkeep compares the installed manifest digest with Ollama’s registry, then uses ollama pull to update."
        case .lmStudio:
            "Upkeep compares the local model file with its Hugging Face repository, then uses LM Studio’s lms get command to refresh it."
        case .huggingFace:
            "Upkeep compares the cached revision with the repository’s main branch on Hugging Face, then uses hf download to refresh the files already in the cache. Install the Hugging Face CLI (hf) to update from Upkeep."
        }
    }

    private func updateCard(_ model: LocalLLMModel) -> some View {
        let isUpdating = store.isWorking(.localModel(model.id))
        return InspectorUpdateStatusCard(
            title: isUpdating ? "Updating…" : "Update available",
            subtitle: isUpdating ? "Running \(model.runtime.rawValue)"
                : model.requiresHuggingFaceCLI ? "Hugging Face CLI required" : "Available through \(model.runtime.rawValue)",
            systemImage: isUpdating ? "arrow.triangle.2.circlepath.circle.fill" : "arrow.down.circle.fill"
        ) {
            if let exclusion = store.exclusion(for: model) {
                Label(exclusion.mode.rawValue, systemImage: exclusion.mode == .ignored ? "eye.slash" : "forward.end")
                    .foregroundStyle(.orange)
                Button("Restore Updates") { store.restore(exclusion) }.buttonStyle(.borderedProminent)
            } else {
                Button { Task { await store.updateLocalModel(model) } } label: {
                    WorkingActionLabel(
                        isWorking: isUpdating,
                        idleTitle: model.requiresHuggingFaceCLI ? model.updateActionTitle : "Update with \(model.runtime.rawValue)",
                        phase: store.updatePhase(for: .localModel(model.id))
                    )
                }
                    .buttonStyle(.borderedProminent)
                    .disabled(isUpdating)
            }
        } options: {
            if let exclusion = store.exclusion(for: model) {
                Button("Restore Updates") { store.restore(exclusion) }
            } else {
                UpdateExclusionOptions(
                    skipTitle: "Skip This Revision",
                    ignoreTitle: "Ignore \(model.name) Indefinitely",
                    skip: { store.skip(model) }, ignore: { store.ignore(model) },
                    skipFor: { store.skip(model, duration: $0) },
                    ignoreFor: { store.ignore(model, duration: $0) }
                )
            }
            Divider()
            Button("Uninstall…", role: .destructive) { modelPendingUninstall = model }
                .disabled(isUpdating)
        }
    }

    private func uninstallButton(_ model: LocalLLMModel) -> some View {
        let isWorking = store.isWorking(.localModel(model.id))
        return HStack {
            Spacer(minLength: 0)
            Button(role: .destructive) { modelPendingUninstall = model } label: {
                Label {
                    WorkingActionLabel(isWorking: isWorking, idleTitle: "Uninstall", workingTitle: "Uninstalling…")
                } icon: {
                    Image(systemName: "trash")
                }
            }
            .buttonStyle(.bordered)
            .tint(.red)
            .disabled(isWorking)
        }
    }

    private func label(_ text: String) -> some View { Text(text).foregroundStyle(.secondary) }
}

struct LocalModelRuntimeIcon: View {
    @Environment(\.colorScheme) private var colorScheme
    let runtime: LocalModelRuntime
    let size: CGFloat

    var body: some View {
        Group {
            if let logo = ThirdPartyLogo.image(named: runtime.assetName, in: colorScheme) {
                Image(nsImage: logo).resizable().scaledToFit()
            } else {
                Image(systemName: runtime.systemImage)
                    .resizable().scaledToFit().padding(size * 0.2).foregroundStyle(.blue)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.22))
        .accessibilityLabel(runtime.rawValue)
    }
}

private struct LocalModelUninstallConfirmation: ViewModifier {
    @UpkeepStoreReference private var store
    @Binding var model: LocalLLMModel?

    func body(content: Content) -> some View {
        content.confirmationDialog(
            model.map { "Uninstall \($0.name)?" } ?? "Uninstall Model?",
            isPresented: Binding(get: { model != nil }, set: { if !$0 { model = nil } }),
            titleVisibility: .visible,
            presenting: model
        ) { model in
            Button("Uninstall", role: .destructive) {
                Task { await store.uninstallLocalModel(model) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { model in
            Text(message(for: model))
        }
    }

    private func message(for model: LocalLLMModel) -> String {
        let size = model.formattedSize.map { " (\($0))" } ?? ""
        switch model.runtime {
        case .ollama:
            return "Ollama will remove \(model.name)\(size). Shared layers stay on disk. Ollama must be running."
        case .lmStudio:
            return "The \(model.variant ?? model.name) model file\(size) will move to the Trash. It uses space until the Trash is emptied."
        case .huggingFace:
            return "The cached copy of \(model.name)\(size) will move to the Trash. It uses space until the Trash is emptied."
        }
    }
}

extension View {
    func localModelUninstallConfirmation(_ model: Binding<LocalLLMModel?>) -> some View {
        modifier(LocalModelUninstallConfirmation(model: model))
    }
}

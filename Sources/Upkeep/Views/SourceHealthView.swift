import SwiftUI

struct SourceHealthView: View {
    @ObservedObject var settings: AppSettings
    @UpkeepState private var showingSuccessfulChecks = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let records = settings.sourceCheckFreshness
        let failures = records.compactMap { $0.value.failure == nil ? nil : $0.key }.sorted()
        let successes = records.count - failures.count
        Section("Check Health") {
            if records.isEmpty {
                Label("Run an update check to see source health.", systemImage: "clock")
                    .foregroundStyle(.secondary)
            } else {
                HStack(spacing: 12) {
                    Label(failures.isEmpty ? "No recorded check failures"
                          : WorkspaceSummary.count(failures.count, "source needs attention", "sources need attention"),
                          systemImage: failures.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .fontWeight(.medium)
                        .foregroundStyle(failures.isEmpty ? UpkeepPalette.accent(in: scheme) : UpkeepColors.warning(in: scheme))
                    Spacer(minLength: 0)
                    if successes > 0 {
                        Toggle("Show successful checks (\(successes.formatted()))", isOn: $showingSuccessfulChecks)
                            .toggleStyle(.switch)
                            .controlSize(.small)
                    }
                }
                ForEach(failures, id: \.self) { key in
                    if let health = records[key] { SourceHealthRow(key: key, health: health) }
                }
                if showingSuccessfulChecks {
                    ForEach(records.compactMap { $0.value.failure == nil ? $0.key : nil }.sorted(), id: \.self) { key in
                        if let health = records[key] { SourceHealthRow(key: key, health: health) }
                    }
                }
            }
        }
    }
}

/// Resolve only visible checks through the library's existing ID indexes.
private struct SourceHealthRow: View {
    @UpkeepStoreReference private var store
    let key: String
    let health: CheckFreshness

    var body: some View {
        switch CheckedSource(key) {
        case let .app(id, source):
            if let app = store.app(forID: id) {
                row("\(app.name) · \(source.rawValue)", .applicationRefresh(id)) {
                    await store.refresh(app, sources: [source])
                }
            } else { row("Previously checked app · \(source.rawValue)") }
        case let .developerVersions(id):
            if let package = store.developerPackage(forID: id) {
                row("\(package.name) · Available versions", .developerRefresh(id)) { await store.refresh(package) }
            } else { row("Previously checked package versions") }
        case let .developer(manager):
            row(manager.rawValue, .developerScan(manager)) { await store.scanDeveloperPackages(manager: manager) }
        case let .homebrew(id, token):
            if let package = store.homebrewPackage(forID: id) {
                row("Homebrew · \(token)", .homebrewRefresh(id)) { await store.refresh(package) }
            } else { row("Homebrew · \(token)") }
        case let .model(id):
            if let model = store.localModel(forID: id) {
                runtimeRow("\(model.name) · \(model.runtime.rawValue)", model.runtime)
            } else { row("Previously checked model") }
        case let .runtime(runtime):
            runtimeRow("AI models · \(runtime.rawValue)", runtime)
        case .other:
            switch key {
            case "homebrew.inventory":
                row("Homebrew installed packages", .homebrewInventoryScan) { await store.scanHomebrewInventory() }
            case "homebrew.catalog":
                row("Homebrew app catalogue", .homebrewCatalogScan) { await store.scanHomebrewCatalog() }
            case "macos.updates":
                row("macOS updates", .macOSSourceScan) { await store.scanMacOSSource(.updates) }
            case "macos.installers":
                row("macOS installers", .macOSSourceScan) { await store.scanMacOSSource(.installers) }
            default: row("Previously checked source")
            }
        }
    }

    private func runtimeRow(_ title: String, _ runtime: LocalModelRuntime) -> some View {
        row(title, .localModelRuntimeScan(runtime)) { _ = await store.scanLocalModels(runtime: runtime) }
    }

    @ViewBuilder private func row(_ title: String, _ operation: OperationID? = nil,
                                  retry: @escaping @MainActor () async -> Void = {}) -> some View {
        if let failure = health.failure {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text(title).fontWeight(.semibold)
                    Spacer()
                    if let operation {
                        let busy = store.isWorking(operation)
                        Button(busy ? "Retrying…" : "Retry") { Task { await retry() } }
                            .disabled(busy || store.isScanning)
                            .accessibilityLabel("Retry \(title)")
                    }
                }
                Text(failure).font(.callout).textSelection(.enabled)
                Text("Attempted \(health.lastAttempt.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption).foregroundStyle(.secondary)
                if let success = health.lastSuccess {
                    Label("Showing results from \(success.formatted(date: .abbreviated, time: .shortened))",
                          systemImage: "clock.arrow.circlepath")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("No successful check recorded").font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)
        } else {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle").foregroundStyle(.green).accessibilityHidden(true)
                Text(title)
                Spacer()
                Text(health.lastAttempt.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(title), successful check")
            .accessibilityValue(health.lastAttempt.formatted(date: .abbreviated, time: .shortened))
        }
    }
}

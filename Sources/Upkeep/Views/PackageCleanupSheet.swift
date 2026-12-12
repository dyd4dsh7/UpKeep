import SwiftUI

struct PackageCleanupSheet: View {
    @UpkeepStoreReference private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    let targets: [PackageCleanupTarget]
    @Binding var result: PackageCleanupResult?
    @UpkeepState private var selectedID: String
    @UpkeepState private var estimate: PackageCleanupEstimate?
    @UpkeepState private var completed: PackageCleanupResult?
    @UpkeepState private var failure: String?
    @UpkeepState private var checkTask: Task<Void, Never>?
    @UpkeepState private var isCleaning = false
    @UpkeepState private var showsConfirmation = false

    init(targets: [PackageCleanupTarget], result: Binding<PackageCleanupResult?>) {
        self.targets = targets
        _result = result
        _selectedID = UpkeepState(initialValue: targets.first?.id ?? "")
    }

    private var target: PackageCleanupTarget? { targets.first { $0.id == selectedID } }
    private var isBusy: Bool { checkTask != nil || isCleaning }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            WorkspaceSummary(title: "Package Cleanup", detail: "Review disk usage before removing files.", systemImage: "internaldrive")
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if targets.count > 1 {
                        Picker("Package manager", selection: $selectedID) {
                            ForEach(targets) { target in
                                Text(target.kind.cleanupSubject).tag(target.id)
                            }
                        }
                        .disabled(isBusy)
                    }
                    if let target {
                        HStack(alignment: .top, spacing: 14) {
                            PackageSourceIcon(name: target.title.lowercased(), size: 36)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 5) {
                                Text(target.kind.cleanupSubject).font(.headline)
                                Text(target.kind.confirmationMessage)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }

                        VStack(alignment: .leading, spacing: 7) { status(for: target) }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .upkeepOutlinedInspectorCard()

                        DisclosureGroup("Command details") {
                            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                                commandRow("Check", target.kind.checkDescription)
                                commandRow("Clean up", target.commandDescription)
                                commandRow("Executable", target.executablePath)
                            }
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 8)
                        }
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 16)
            }
            WorkspaceDialogFooter {
                if !isBusy, completed == nil, estimate != nil {
                    Button("Check Again", action: check)
                }
                Spacer()
                Button(completed == nil ? "Cancel" : "Done") {
                    checkTask?.cancel()
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                .disabled(isCleaning)
                if !isBusy, completed == nil {
                    if failure != nil || estimate == nil {
                        Button(failure == nil ? "Check for Cleanup" : "Try Again", action: check)
                            .buttonStyle(.borderedProminent)
                            .keyboardShortcut(.defaultAction)
                    } else if estimate?.shouldOfferCleanup == true {
                        Button("Clean Up…") { showsConfirmation = true }
                            .buttonStyle(.borderedProminent)
                    }
                }
            }
        }
        .frame(width: 530, height: 440)
        .upkeepWorkspaceAppearance()
        .interactiveDismissDisabled(isCleaning)
        .onDisappear { checkTask?.cancel() }
        .onChange(of: selectedID) { _, _ in
            estimate = nil
            completed = nil
            failure = nil
        }
        .confirmationDialog("Clean up \(target?.kind.cleanupSubject ?? "package files")?",
                            isPresented: $showsConfirmation, titleVisibility: .visible) {
            Button("Clean Up", role: .destructive) { Task { await clean() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(estimate?.cleanupConfirmationMessage
                 ?? "The files identified by the package manager will be removed. This cannot be undone in Upkeep.")
        }
    }

    private func commandRow(_ title: String, _ value: String) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary)
            Text(value).font(.callout.monospaced()).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private func status(for target: PackageCleanupTarget) -> some View {
        if isBusy {
            HStack(spacing: 12) {
                ProgressView().controlSize(.small)
                VStack(alignment: .leading, spacing: 4) {
                    Text(isCleaning ? "Cleaning up…" : target.kind == .homebrew ? "Checking for unused files…" : "Measuring disk usage…").font(.headline)
                    Text(isCleaning ? "Keep this window open until cleanup finishes." : "No files are removed during this check.")
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
        } else if let completed {
            Label(completed.title, systemImage: "checkmark.circle.fill")
                .font(.headline).foregroundStyle(.green)
            Text(completed.message).foregroundStyle(.secondary)
        } else if let failure {
            Label("\(target.title) cleanup needs attention", systemImage: "exclamationmark.triangle")
                .font(.headline).foregroundStyle(UpkeepColors.warning(in: colorScheme))
            Text(failure).foregroundStyle(.secondary).textSelection(.enabled)
        } else if let estimate {
            if estimate.basis == .unavailable {
                Label("Cleanup estimate unavailable", systemImage: "info.circle")
                    .font(.headline)
                Text("\(target.title) didn’t report how much space it could free. You can still run cleanup after confirming.")
                    .foregroundStyle(.secondary)
            } else {
                Text(estimate.measurementTitle).font(.headline)
                Text(estimate.formattedSize).font(.title.weight(.semibold).monospacedDigit())
                Text(estimate.basis == .cacheFootprintOnly
                     ? "This is the full size on disk. Cleanup may recover some or none of this space."
                     : estimate.shouldOfferCleanup
                     ? "The final amount may differ from this estimate."
                     : "Homebrew found no unused files to remove.")
                    .foregroundStyle(.secondary)
            }
        } else {
            let dryRun = target.kind == .homebrew
            Label(dryRun ? "Estimate recoverable space" : "Measure disk usage", systemImage: "magnifyingglass")
                .font(.headline)
            Text(dryRun
                 ? "Homebrew will run a preview. No files will be removed during the check."
                 : "This check measures the entire \(target.kind == .pnpm ? "store" : "cache"). No files will be removed during the check.")
                .foregroundStyle(.secondary)
        }
    }

    private func check() {
        guard !isBusy, let target else { return }
        failure = nil
        estimate = nil
        checkTask = Task { @MainActor in
            defer { checkTask = nil }
            let checked = await store.scanCleanup(target, onError: { failure = $0 })
            guard !Task.isCancelled else { return }
            estimate = checked
            if checked == nil, failure == nil {
                failure = "The check could not start. Try again when other operations finish."
            }
        }
    }

    private func clean() async {
        guard !isBusy, let target, estimate?.target == target,
              estimate?.shouldOfferCleanup == true else { return }
        isCleaning = true
        failure = nil
        defer { isCleaning = false }
        completed = await store.cleanUp(target, onError: { failure = $0 })
        if let completed {
            result = completed
        } else {
            estimate = nil
            failure = failure ?? "Cleanup could not start. Check again when other operations finish."
        }
    }
}

import AppKit
import SwiftUI

struct IntelAppBadge: View {
    @Environment(\.upkeepItemRowSelected) private var isSelected
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ViewThatFits(in: .horizontal) {
            Label("Intel", systemImage: "exclamationmark.triangle.fill")
            Image(systemName: "exclamationmark.triangle.fill")
        }
        .font(.caption2.weight(.semibold))
        .lineLimit(1)
        .foregroundStyle(isSelected ? Color.primary : UpkeepColors.warning(in: scheme))
        .accessibilityLabel("Intel-only app")
        .help("This app is Intel-only. Open its details to review migration options.")
    }
}

struct AppleSiliconMigrationWarning: View {
    @Environment(\.colorScheme) private var scheme
    let showGuide: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Intel-only app", systemImage: "exclamationmark.triangle.fill")
                .font(.headline)
                .foregroundStyle(UpkeepColors.warning(in: scheme))
            Text("Check for an Apple Silicon or Universal edition that runs natively on this Mac.")
                .font(.callout)
                .foregroundStyle(.secondary)
            Button("Move to Apple Silicon…", action: showGuide)
                .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .upkeepOutlinedInspectorCard()
    }
}

struct AppleSiliconMigrationView: View {
    @UpkeepStoreReference private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @UpkeepState private var isChecking = false
    @UpkeepState private var verification: AppleSiliconVerification?
    @UpkeepState private var openingFailed = false
    let app: InstalledApp

    var body: some View {
        let source = AppleSiliconMigrationSource.resolve(app: app, homebrewToken: store.homebrewPackage(for: app)?.token)
        VStack(spacing: 0) {
            WorkspaceSummary(title: "Move to Apple Silicon", detail: app.name, systemImage: "cpu") {
                AppIcon(app: app, size: 38)
                    .accessibilityHidden(true)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    step(1, "Find a native edition", text: sourceInstructions(source)) {
                        sourceButton(source)
                        if openingFailed {
                            Label("The source could not be opened. Try the developer’s website.", systemImage: "exclamationmark.triangle")
                                .font(.callout)
                                .foregroundStyle(UpkeepColors.warning(in: scheme))
                        }
                    }
                    step(2, "Replace the Intel copy", text: installInstructions(source)) {
                        Text(app.url.path)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Show Installed App in Finder", systemImage: "folder") {
                            NSWorkspace.shared.activateFileViewerSelecting([app.url])
                        }
                    }
                }
                .padding(UpkeepLayout.pageInset)
            }
            .scrollBounceBehavior(.basedOnSize)

            // Keep the result next to Verify even when the installation path wraps.
            if let verification, !isChecking {
                let tint = verification == .native ? Color.green : UpkeepColors.warning(in: scheme)
                Label {
                    Text(verification.message)
                        .font(.callout.weight(.medium))
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: verification == .native ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(tint)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
                .padding([.horizontal, .bottom], UpkeepLayout.pageInset)
                .accessibilityIdentifier("appleSiliconVerification")
            } else {
                step(3, "Verify Apple Silicon support", text: "After installing, check the app here even if the version number hasn’t changed.") {
                    EmptyView()
                }
                .padding([.horizontal, .bottom], UpkeepLayout.pageInset)
            }

            WorkspaceDialogFooter {
                Button(verification == .native ? "Done" : "Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button { isChecking = true } label: {
                    WorkingActionLabel(isWorking: isChecking, idleTitle: "Verify Installed App", workingTitle: "Checking…")
                }
                .buttonStyle(.borderedProminent)
                .disabled(isChecking)
            }
        }
        .frame(width: 540, height: 500)
        .task(id: isChecking) {
            guard isChecking else { return }
            let result = await store.verifyAppleSiliconMigration(app)
            guard !Task.isCancelled else { return }
            verification = result
            isChecking = false
        }
        .upkeepWorkspaceAppearance()
    }

    private func step<Actions: View>(_ number: Int, _ title: String, text: String, @ViewBuilder actions: () -> Actions) -> some View {
        HStack(alignment: .top, spacing: 12) {
            let accent = UpkeepPalette.accent(in: scheme)
            Text(String(number))
                .font(.callout.weight(.bold))
                .foregroundStyle(accent)
                .frame(width: 24, height: 24)
                .background(accent.opacity(0.12), in: Circle())
            VStack(alignment: .leading, spacing: 7) {
                Text(title).font(.headline).accessibilityAddTraits(.isHeader)
                Text(text).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                actions()
            }
            .padding(.top, 3)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func sourceInstructions(_ source: AppleSiliconMigrationSource) -> String {
        switch source {
        case .updateManager:
            "Look for an Apple Silicon or Universal edition in \(app.updateManagement.rawValue). An update may still be Intel-only."
        case .homebrew:
            "Check the Homebrew cask for Apple Silicon support. A newer version may still be Intel-only."
        case .releases:
            "Check the developer’s macOS releases for Apple Silicon, ARM64, AArch64 or Universal downloads."
        case .builtInUpdater:
            "Check the app’s update menu or the developer’s website for an Apple Silicon or Universal edition."
        case .developerWebsite:
            "Visit the developer’s official website. Only continue if an Apple Silicon or Universal edition is available."
        }
    }

    private func installInstructions(_ source: AppleSiliconMigrationSource) -> String {
        switch source {
        case .updateManager:
            "Save your work and quit the app. Use \(app.updateManagement.rawValue) to install the native edition at the same location."
        case .homebrew:
            "Save your work and quit the app. Use Apple Silicon Homebrew to reinstall the cask at the same location."
        default:
            "Save your work and quit the app. Follow the developer’s instructions to install the native edition at this location."
        }
    }

    @ViewBuilder private func sourceButton(_ source: AppleSiliconMigrationSource) -> some View {
        switch source {
        case .updateManager:
            Button(app.updateManagement.actionTitle) { store.openUpdateManager(for: app) }
        case let .homebrew(url):
            Button("Review Homebrew Cask") { openingFailed = !NSWorkspace.shared.open(url) }
        case let .releases(url):
            Button("Open Developer Releases") { openingFailed = !NSWorkspace.shared.open(url) }
        case .builtInUpdater:
            Button("Open App") { openingFailed = !NSWorkspace.shared.open(app.url) }
        case .developerWebsite:
            EmptyView()
        }
    }
}

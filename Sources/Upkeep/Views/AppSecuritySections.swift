import SwiftUI

struct ItemCheckStatus: View {
    let isRefreshing: Bool
    let lastChecked: Date?

    var body: some View {
        HStack(spacing: 6) {
            if isRefreshing {
                ProgressView().controlSize(.mini)
                Text("Refreshing…")
            } else if let lastChecked {
                Image(systemName: "clock")
                Text("Last checked")
                Text(lastChecked, style: .relative)
            } else {
                Image(systemName: "clock.badge.questionmark")
                Text("Not checked yet")
            }
        }
        .font(.caption)
        .foregroundStyle(.tertiary)
        .accessibilityElement(children: .combine)
    }
}

struct AppInspectionSections<Details: View>: View {
    let app: InstalledApp
    let includeSize: Bool
    @ViewBuilder let details: (AppSecurityReport?) -> Details
    @UpkeepState private var report: AppSecurityReport?
    @UpkeepState private var unavailable = false

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            details(report)
            if unavailable {
                Label {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("App inspection unavailable").font(.headline)
                        Text("Upkeep can’t access this app at its saved location. Check for updates to refresh the app list.")
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } icon: {
                    Image(systemName: "info.circle").foregroundStyle(.secondary)
                }
                .upkeepOutlinedInspectorCard()
            } else if let report {
                AppPermissionsSection(report: report)
                AppSecuritySection(report: report)
            } else {
                ProgressView("Inspecting app…").controlSize(.small)
            }
        }
        .task {
            // Let keyboard navigation settle before launching several external tools.
            guard report == nil else { return }
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            let result = await AppSecurityInspector.inspect(app, includeSize: includeSize)
            guard !Task.isCancelled else { return }
            unavailable = result == nil
            report = result
        }
    }
}

private struct AppPermissionsSection: View {
    let report: AppSecurityReport

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Permissions").font(.headline)
            if report.permissions.isEmpty {
                Text("No macOS privacy usage descriptions or sandbox privacy capabilities were declared by this app.")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 145), spacing: 8)], alignment: .leading, spacing: 8) {
                    ForEach(report.permissions) { permission in
                        Label(permission.title, systemImage: permission.systemImage)
                            .font(.callout.weight(.medium))
                            .padding(.horizontal, 11).padding(.vertical, 8)
                            .background(.quaternary.opacity(0.5), in: Capsule())
                    }
                }
                Text("These are capabilities declared by the app. Actual access is controlled in System Settings → Privacy & Security.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

private struct AppSecuritySection: View {
    let report: AppSecurityReport

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Security").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 28, verticalSpacing: 13) {
                GridRow { value("App Sandbox", boolean: report.sandboxed); value("Hardened Runtime", boolean: report.hardenedRuntime) }
                GridRow { value("Signature", text: signatureText); value("Gatekeeper", text: report.gatekeeper) }
                GridRow { value("Notarization", text: report.notarization); value("Quarantine", text: report.quarantine ? "Present" : "Not present") }
                if let identity = report.signingIdentity { GridRow { value("Signed By", text: identity); value("Team", text: report.teamIdentifier ?? "Not declared") } }
                if !report.architectures.isEmpty { GridRow { value("Architectures", text: report.architectures.joined(separator: ", ")); Color.clear } }
            }
            .padding(16)
            .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 14))
        }
    }

    private var signatureText: String {
        switch report.signatureValid {
        case .some(true): "Valid"
        case .some(false): "Invalid"
        case .none: "Unavailable"
        }
    }

    private func value(_ title: String, boolean: Bool?) -> some View {
        value(title, text: boolean.map { $0 ? "Enabled" : "Disabled" } ?? "Not declared")
    }

    private func value(_ title: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(text).font(.callout.weight(.medium)).lineLimit(2).textSelection(.enabled)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct PackageSecurityExplanation: View {
    let manager: String

    var body: some View {
        DisclosureGroup("Permissions and security") {
            VStack(alignment: .leading, spacing: 12) {
                Label("Managed by \(manager)", systemImage: "shippingbox")
                    .font(.callout.weight(.medium))
                Text("Command-line packages run with the access of their host application. They do not declare macOS app privacy permissions.")
                Text("Package-manager provenance does not establish macOS code signing or notarization. Review the registry and publisher before installing updates.")
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 10)
        }
    }
}

import SwiftUI

struct HomebrewImpactView: View {
    let library: UpkeepLibraryState
    let package: HomebrewPackage

    var body: some View {
        DisclosureGroup("Update impact") {
            HomebrewImpactDetails(library: library, package: package)
                .id(library.homebrewGeneration)
        }
    }
}

/// InspectorDisclosureStyle mounts this view only while expanded. Building a
/// dependency graph should never block the main actor or run for hidden rows.
private struct HomebrewImpactDetails: View {
    @UpkeepStoreReference private var store
    @Environment(\.colorScheme) private var scheme
    @UpkeepState private var result: (services: [HomebrewService], impact: HomebrewImpact)?
    let library: UpkeepLibraryState
    let package: HomebrewPackage

    var body: some View {
        let services = library.homebrewServices
        VStack(alignment: .leading, spacing: 12) {
            if let result, result.services == services {
                dependencies(result.impact)
                Divider()
                serviceSection(result.impact)
            } else {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Checking installed packages…").foregroundStyle(.secondary)
                }
            }
        }
        .font(.callout)
        .task(id: services) {
            guard !Task.isCancelled else { return }
            let impact = await HomebrewImpact.load(package: package, inventory: library.homebrewPackages, services: services)
            if !Task.isCancelled { result = (services, impact) }
        }
    }

    private var warning: Color { UpkeepColors.warning(in: scheme) }

    private func dependencies(_ impact: HomebrewImpact) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            if impact.dependencies.isEmpty && impact.unresolvedDependencies.isEmpty {
                Label("No installed dependencies found", systemImage: "shippingbox")
                    .foregroundStyle(.secondary)
            }
            if !impact.outdatedDependencies.isEmpty {
                packageList("Dependencies with updates", packages: impact.outdatedDependencies)
            }
            if !impact.dependencies.isEmpty {
                packageList("Installed dependencies", packages: impact.dependencies)
            }
            if !impact.dependents.isEmpty {
                packageList("Packages that depend on this", packages: impact.dependents)
            }
            if !impact.unresolvedDependencies.isEmpty {
                Label("Not found in inventory", systemImage: "questionmark.circle")
                    .foregroundStyle(warning)
                Text(impact.unresolvedDependencies.joined(separator: ", ")).textSelection(.enabled)
            }
            Text("Homebrew confirms which packages will change when you update.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func packageList(_ title: String, packages: [HomebrewPackage]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(title).fontWeight(.medium)
                Spacer()
                Text(packages.count, format: .number).monospacedDigit().foregroundStyle(.secondary)
            }
            Text(packages.map(\.displayName).joined(separator: ", ")).textSelection(.enabled)
                .foregroundStyle(.secondary)
        }
    }

    private func serviceSection(_ impact: HomebrewImpact) -> some View {
        let checking = library.isCheckingHomebrewServices
        let failure = library.homebrewServicesFailure
        let checked = library.homebrewServicesSucceededAt
        let action: String
        if checking { action = "Checking…" }
        else if failure != nil { action = "Retry" }
        else { action = checked == nil ? "Check" : "Refresh" }
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Homebrew services").font(.headline)
                Spacer(minLength: 5)
                Button(action) {
                    Task { await store.scanHomebrewServices() }
                }
                .disabled(checking)
                .accessibilityLabel("\(action) Homebrew services")
                .help("List Homebrew services for the current user")
            }
            if let failure {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Service check failed", systemImage: "exclamationmark.triangle.fill")
                        .fontWeight(.medium).foregroundStyle(warning)
                    Text(failure).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(warning.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
            }
            if let checked {
                let time = checked.formatted(date: .abbreviated, time: .shortened)
                Label(failure == nil ? "Checked \(time)" : "Last successful check \(time)",
                      systemImage: failure == nil ? "clock" : "clock.arrow.circlepath")
                    .font(.caption).foregroundStyle(.secondary)
                if impact.relatedServices.isEmpty {
                    Text("No related services found for this user.").foregroundStyle(.secondary)
                }
                ForEach(impact.relatedServices.indices, id: \.self) { serviceRow(impact.relatedServices[$0]) }
                if !impact.unresolvedServiceNames.isEmpty {
                    Text("Unmatched services").fontWeight(.medium)
                    Text(impact.unresolvedServiceNames.joined(separator: ", "))
                        .foregroundStyle(.secondary).textSelection(.enabled)
                }
            } else if !checking {
                Text(failure == nil ? "Check for services that may need restarting after this update."
                                    : "No previous service results available.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func serviceRow(_ service: HomebrewService) -> some View {
        let isStale = library.homebrewServicesFailure != nil
        let hasError = (service.exitCode ?? 0) != 0
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(service.name).fontWeight(.medium).textSelection(.enabled)
                Spacer(minLength: 0)
                InfoChip(text: service.status, systemImage: isStale ? "clock" : "circle.fill",
                         tint: hasError ? warning : service.isStarted && !isStale ? .green : nil)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Service status, \(service.status)")
                    .help(service.status)
            }
            if service.isStarted {
                Text("May need restarting after the update.").font(.caption).foregroundStyle(.secondary)
            }
            if let code = service.exitCode, code != 0 {
                Text("Exit code \(code)").font(.caption).foregroundStyle(warning)
            }
        }
    }
}

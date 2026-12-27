import Foundation

enum BatchReviewSource {
    case updates, cve, postQuantum

    var title: String {
        switch self {
        case .updates: "Review Updates"
        case .cve: "Update Affected Software"
        case .postQuantum: "Update for Post-Quantum"
        }
    }
}

enum UpdateRiskGroup: Int, CaseIterable, Hashable, Identifiable, Sendable {
    case automatic
    case manual
    case major
    case prerelease
    case dependency
    case developer

    var id: Self { self }

    var title: String {
        switch self {
        case .automatic: "Recommended"
        case .manual: "Needs Your Attention"
        case .major: "Major Version Changes"
        case .prerelease: "Prereleases"
        case .dependency: "Dependencies"
        case .developer: "Developer Environment"
        }
    }

    var detail: String {
        switch self {
        case .automatic: "Stable updates that can install without closing apps or requesting a password."
        case .manual: "Check the install method and version before you select these updates."
        case .major: "May contain breaking or incompatible changes."
        case .prerelease: "Alpha, beta, preview, or other non-stable software."
        case .dependency: "Usually updated automatically with the packages that require them."
        case .developer: "Changes global tools and may affect existing projects."
        }
    }

    var systemImage: String {
        switch self {
        case .automatic: "checkmark.shield.fill"
        case .manual: "hand.raised.fill"
        case .major: "arrow.up.forward.circle.fill"
        case .prerelease: "testtube.2"
        case .dependency: "shippingbox.fill"
        case .developer: "terminal.fill"
        }
    }
}

extension BatchUpdateItem {
    var riskGroup: UpdateRiskGroup {
        if case let .application(update) = self, update.availablePrereleaseChannel != nil {
            return .prerelease
        }
        if case let .application(update) = self, update.app.updateManagement == .steam {
            // Steam publishes a build timestamp, not a major version.
            return .manual
        }
        // Model revisions are opaque identifiers, not version numbers.
        if case let .model(model) = self { return model.prereleaseChannel == nil ? .manual : .prerelease }
        if VersionComparator.isPrerelease(availableVersion) { return .prerelease }
        if case .developer = self { return .developer }
        if case let .homebrew(package) = self {
            if package.isDependency { return .dependency }
            if package.isCommandLineCask { return .developer }
            if package.isVersionRollback { return .manual }
        }
        if UpdatePlan.isMajorVersionChange(from: currentVersion, to: availableVersion) { return .major }
        if mayRequireAdministratorPassword { return .manual }

        switch self {
        case let .application(update):
            if update.opensExternalUpdater || update.primaryCandidate.requiresHomebrewAdoption {
                return .manual
            }
            return .automatic
        case .homebrew:
            return .automatic
        case .developer:
            return .developer
        case .model:
            return .manual
        }
    }

    var isRecommendedByDefault: Bool { riskGroup == .automatic }
}

struct UpdatePlan: Sendable {
    let applicationUpdates: [AvailableUpdate]
    let homebrewUpdates: [HomebrewPackage]
    let macOSUpdates: [MacOSUpdate]
    let developerUpdates: [DeveloperPackage]
    let modelUpdates: [LocalLLMModel]

    let unrepresentedHomebrewUpdates: [HomebrewPackage]

    init(applicationUpdates: [AvailableUpdate], homebrewUpdates: [HomebrewPackage], macOSUpdates: [MacOSUpdate],
         developerUpdates: [DeveloperPackage], modelUpdates: [LocalLLMModel]) {
        self.applicationUpdates = applicationUpdates
        self.homebrewUpdates = homebrewUpdates
        self.macOSUpdates = macOSUpdates
        self.developerUpdates = developerUpdates
        self.modelUpdates = modelUpdates
        // Deduplicate once for the badges, menu, list and batch review.
        let tokens = Set(applicationUpdates.lazy.flatMap { $0.candidates.lazy.compactMap(\.homebrewToken) })
        unrepresentedHomebrewUpdates = homebrewUpdates.filter { $0.kind != .cask || !tokens.contains($0.token) }
    }

    var hasBatchItems: Bool {
        !applicationUpdates.isEmpty || !unrepresentedHomebrewUpdates.isEmpty || !developerUpdates.isEmpty
            || modelUpdates.contains { !$0.requiresHuggingFaceCLI }
    }

    var batchItems: [BatchUpdateItem] {
        var items: [BatchUpdateItem] = []
        items.reserveCapacity(applicationUpdates.count + unrepresentedHomebrewUpdates.count
                              + developerUpdates.count + modelUpdates.count)
        for app in applicationUpdates { items.append(.application(app)) }
        for package in unrepresentedHomebrewUpdates { items.append(.homebrew(package)) }
        for package in developerUpdates { items.append(.developer(package)) }
        for model in modelUpdates where !model.requiresHuggingFaceCLI { items.append(.model(model)) }
        return items
    }

    var recommendedBatchItems: [BatchUpdateItem] {
        batchItems.filter(\.isRecommendedByDefault)
    }

    var primaryUpdateCount: Int {
        applicationUpdates.count + unrepresentedHomebrewUpdates.count
            + macOSUpdates.count(where: { !$0.isFullInstaller })
            + developerUpdates.count + modelUpdates.count
    }

    static func primaryUpdateCount(
        applicationUpdates: [AvailableUpdate],
        homebrewUpdates: [HomebrewPackage],
        macOSUpdates: [MacOSUpdate],
        developerUpdates: [DeveloperPackage] = [],
        modelUpdates: [LocalLLMModel] = []
    ) -> Int {
        UpdatePlan(applicationUpdates: applicationUpdates, homebrewUpdates: homebrewUpdates,
                   macOSUpdates: macOSUpdates, developerUpdates: developerUpdates,
                   modelUpdates: modelUpdates).primaryUpdateCount
    }

    static func isMajorVersionChange(from current: String, to available: String) -> Bool {
        guard let currentMajor = firstNumericComponent(in: current),
              let availableMajor = firstNumericComponent(in: available) else { return false }
        return availableMajor > currentMajor
    }

    private static func firstNumericComponent(in version: String) -> UInt64? {
        let digits = version.drop(while: { !$0.isNumber }).prefix(while: \.isNumber)
        return UInt64(digits)
    }
}

private extension AvailableUpdate {
    var opensExternalUpdater: Bool { homebrewToken == nil && !canInstallDirectly }
}

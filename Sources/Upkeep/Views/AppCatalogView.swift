import SwiftUI

struct AppCatalogView: View {
    private enum Source { case homebrew, formulae, publishers, appStore }
    let showsHomebrew: Bool
    let showsAppStore: Bool
    let publisherListings: [PublisherListing]
    @Environment(\.dismiss) private var dismiss
    @UpkeepState private var source: Source
    @UpkeepState private var search = ""
    @UpkeepState private var listings: [CatalogRelease]?
    @UpkeepState private var formulae: [FormulaListing]?
    @UpkeepState private var formulaFailure: String?
    @UpkeepState private var failure: String?
    @UpkeepState private var attempt = 0
    @UpkeepState private var versions: [PublisherListing: String] = [:]
    @UpkeepState private var errors: [PublisherListing: String] = [:]
    @UpkeepState private var checking = Set<PublisherListing>()
    @UpkeepState private var onlyFailures = false
    @UpkeepState private var includeCatalogOnly = false

    init(showsHomebrew: Bool, showsAppStore: Bool, publisherListings: [PublisherListing]) {
        self.showsHomebrew = showsHomebrew
        self.showsAppStore = showsAppStore
        self.publisherListings = publisherListings
        _source = UpkeepState(initialValue: showsHomebrew ? .homebrew : .publishers)
    }

    private var explanation: String {
        switch source {
        case .homebrew:
            includeCatalogOnly
                ? "Catalog-only listings include release channels, installers and tools. They can’t trigger a standalone update notice."
                : "For apps without another update source, Upkeep matches the filename and bundle ID. Catalog checks never install software."
        case .formulae:
            "Browse Homebrew tools and libraries with a prebuilt package for this Mac. Installed versions and pins stay in Homebrew."
        case .publishers:
            "Check public versions without installing apps. Installed apps follow their own update channels."
        case .appStore:
            "Browse free and paid Mac charts by category. Press Return or click Search to send your query to Apple."
        }
    }

    private var matchingPublishers: [PublisherListing] {
        let listings = onlyFailures ? publisherListings.filter { errors[$0] != nil } : publisherListings
        return PublisherListing.matching(listings, search: search)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Label("App Catalog", systemImage: "books.vertical")
                        .font(.title2.weight(.semibold))
                    Spacer()
                    if showsHomebrew || showsAppStore {
                        Picker("Catalog source", selection: $source) {
                            if showsHomebrew {
                                Text("Homebrew").tag(Source.homebrew)
                                Text("Formulae").tag(Source.formulae)
                            }
                            Text("Publishers").tag(Source.publishers)
                            if showsAppStore { Text("App Store").tag(Source.appStore) }
                        }
                        .pickerStyle(.segmented).labelsHidden().fixedSize()
                    }
                }
                Text(explanation)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(20)
            if source == .appStore {
                AppStoreCatalogView()
            } else if source == .publishers {
                publisherResults
            } else if source == .formulae {
                formulaResults
            } else if let listings {
                let visible = includeCatalogOnly ? listings : listings.filter { $0.bundleID != nil }
                results(CatalogRelease.matching(visible, search: search), prompt: "Search apps, casks or bundle IDs") { item in
                    listingRow(name: item.name, detail: item.detail,
                               version: item.version ?? "No version listed", token: item.token, page: item.page)
                }
            } else if let failure {
                unavailable(failure) { attempt += 1 }
            } else {
                ProgressView("Loading Mac releases…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            HStack {
                if source == .appStore {
                    Label("Mac App Store · \(AppStoreClient.storefrontName)", systemImage: "bag")
                        .foregroundStyle(.secondary)
                } else if source == .formulae {
                    Label("Homebrew Core · Catalog only", systemImage: "shippingbox")
                        .foregroundStyle(.secondary)
                } else if source == .publishers {
                    Text(publisherStatus).foregroundStyle(.secondary)
                    if checking.isEmpty && (onlyFailures || matchingPublishers.contains { errors[$0] != nil }) {
                        Button(onlyFailures ? "Show All" : "Show Unavailable") { onlyFailures.toggle() }
                            .buttonStyle(.link)
                    }
                } else {
                    Toggle("Include catalog-only listings", isOn: $includeCatalogOnly)
                        .toggleStyle(.checkbox)
                        .help("Show alternate releases, suites, installers and tools without creating update notices.")
                }
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(source == .appStore ? .cancelAction : .defaultAction)
            }
            .padding(.horizontal, 20).padding(.vertical, 14)
        }
        .frame(width: 600, height: 520)
        .onChange(of: source) { search = ""; onlyFailures = false }
        .onExitCommand { dismiss() }
        .task(id: attempt) {
            guard showsHomebrew else { return }
            failure = nil
            do { listings = try await Self.load() }
            catch { failure = error.localizedDescription }
        }
    }

    private var publisherStatus: String {
        if !checking.isEmpty { return "Checking releases… \(checking.count) left" }
        let matches = matchingPublishers
        let found = matches.count { versions[$0] != nil }
        let failed = matches.count { errors[$0] != nil }
        guard found + failed > 0 else { return "Checks run on request" }
        let count = WorkspaceSummary.count(found, "version", "versions")
        return failed == 0 ? "\(count) found" : "\(count) found · \(failed) unavailable"
    }

    private var publisherResults: some View {
        let matches = matchingPublishers
        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                SettingsSearchField(prompt: "Search apps, channels or bundle IDs", text: $search)
                if checking.isEmpty {
                    Button(matches.count > 1 ? "Check \(matches.count) Channels" : "Check Release") {
                        checking = Set(matches)
                        onlyFailures = false
                    }
                    .disabled(matches.isEmpty)
                } else {
                    Button("Stop Checking") { checking.removeAll() }
                }
            }
            .padding(.horizontal, 20).padding(.bottom, 12)
            Divider()
            if matches.isEmpty {
                WorkspaceEmptyState("No matching publishers", systemImage: "magnifyingglass",
                    description: Text("Try a different app or release channel."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(matches, id: \.self) { product in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(product.name).fontWeight(.medium)
                                    if !product.bundleIdentifiers.isEmpty {
                                        Text(product.bundleIdentifiers.joined(separator: ", "))
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                .lineLimit(1).truncationMode(.middle)
                                .help(product.bundleIdentifiers.joined(separator: ", "))
                                Spacer()
                                if product.isCatalogOnly {
                                    Text("Catalog only")
                                        .font(.caption).foregroundStyle(.secondary)
                                        .help("This release can’t trigger a standalone update notice.")
                                }
                                if checking.contains(product) {
                                    ProgressView().controlSize(.small)
                                } else if let error = errors[product] {
                                    VStack(alignment: .trailing, spacing: 2) {
                                        Label("Unavailable", systemImage: "exclamationmark.triangle")
                                            .foregroundStyle(.secondary).help(error)
                                        if let listing = homebrewListing(for: product),
                                           let version = listing.version, let page = listing.page {
                                            let suffix = listing.requiresRosetta ? " · Requires Rosetta" : ""
                                            Link("Homebrew lists \(version)\(suffix)", destination: page)
                                                .font(.caption)
                                                .help("View the separate Homebrew listing for \(product.name)")
                                        }
                                    }
                                } else if let version = versions[product] {
                                    Text(version).monospacedDigit().textSelection(.enabled)
                                } else {
                                    Text("Not checked").foregroundStyle(.secondary)
                                }
                            }
                            .padding(.vertical, 8)
                            .accessibilityElement(children: .contain)
                            Divider()
                        }
                    }
                    .padding(.horizontal, 20)
                }
                .id(search)
            }
        }
        .task(id: checking.isEmpty) {
            guard !checking.isEmpty else { return }
            await checkPublishers()
        }
        .onDisappear { checking.removeAll() }
    }

    // Keep the publisher failure visible. Only offer a separate reference
    // when the exact Mac filename and a known bundle ID both match.
    private func homebrewListing(for product: PublisherListing) -> CatalogRelease? {
        guard showsHomebrew, let listings else { return nil }
        let filename = product.name + ".app"
        let identifiers = Set(product.bundleIdentifiers.map { $0.lowercased() })
        return listings.first {
            guard $0.filename == filename, let id = $0.bundleID else { return false }
            return identifiers.contains(id.lowercased())
        }
    }

    private func checkPublishers() async {
        let requested = publisherListings.filter { checking.contains($0) }
        await PublisherListing.check(requested) { product, result in
            guard !Task.isCancelled else { return }
            checking.remove(product)
            switch result {
            case let .success(version): versions[product] = version; errors[product] = nil
            case let .failure(error): errors[product] = error.localizedDescription; versions[product] = nil
            }
        }
    }

    private static func load() async throws -> [CatalogRelease] {
        let catalog = try await HomebrewClient().caskCatalog()
        return AppReleaseCatalog(catalog, includeCatalogOnly: true).releases
    }

    @ViewBuilder
    private var formulaResults: some View {
        if let formulae {
            results(FormulaListing.matching(formulae, search: search), prompt: "Search formula names or aliases") { item in
                let summary = item.summary ?? "Homebrew formula"
                listingRow(name: item.name, detail: item.isPreview ? "Preview · \(summary)" : summary,
                           version: item.version, token: item.name, page: item.page)
            }
        } else if let formulaFailure {
            unavailable(formulaFailure) { self.formulaFailure = nil }
        } else {
            ProgressView("Loading Homebrew formulae…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .task {
                    do { formulae = try await FormulaListing.load() }
                    catch { if !Task.isCancelled { formulaFailure = error.localizedDescription } }
                }
        }
    }

    private func unavailable(_ reason: String, retry: @escaping () -> Void) -> some View {
        VStack(spacing: 10) {
            WorkspaceEmptyState("Catalog unavailable", systemImage: "exclamationmark.triangle",
                                description: Text(reason))
            Button("Try Again", action: retry)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func results<Item: Identifiable, Row: View>(
        _ matches: [Item], prompt: String, @ViewBuilder row: @escaping (Item) -> Row
    ) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                SettingsSearchField(prompt: prompt, text: $search)
                Text(matches.count == 1 ? "1 listing" : "\(matches.count.formatted()) listings")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 20).padding(.bottom, 12)
            Divider()
            if matches.isEmpty {
                WorkspaceEmptyState("No matching listings", systemImage: "magnifyingglass",
                    description: Text(source == .formulae
                        ? "Try another name or alias. Some tools are listed as casks under Homebrew."
                        : "Apps can also get updates from the App Store, Sparkle or their developer."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(matches) { listing in
                            row(listing)
                            Divider()
                        }
                    }
                    .padding(.horizontal, 20)
                }
                .id(search)
            }
        }
    }

    private func listingRow(name: String, detail: String, version: String, token: String, page: URL?) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(name).fontWeight(.medium)
                Text(detail).font(.caption).foregroundStyle(.secondary).help(detail)
            }
            .textSelection(.enabled)
            .lineLimit(1).truncationMode(.middle)
            Spacer()
            Text(version).monospacedDigit().textSelection(.enabled)
                .lineLimit(1).truncationMode(.middle).layoutPriority(1).help(version)
            if let page {
                Link(destination: page) { Image(systemName: "arrow.up.right.square") }
                    .accessibilityLabel("View \(name) on Homebrew")
                    .help("View \(token) on Homebrew")
            }
        }
        .padding(.vertical, 9)
    }
}

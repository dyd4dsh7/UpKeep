import SwiftUI

struct AppStoreCatalogView: View {
    private struct Request: Hashable {
        let term: String
        let chart: StoreChart
        let id = UUID()
    }

    // Keep the submitted term separate from local filters and text being edited.
    @UpkeepState private var search = ""
    @UpkeepState private var chart = StoreChart()
    @UpkeepState private var request: Request? = Request(term: "", chart: StoreChart())
    @UpkeepState private var listings: [StoreListing]?
    @UpkeepState private var failure: String?
    private var term: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var loading: Bool { request != nil && listings == nil && failure == nil }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                SettingsSearchField(prompt: "Search by name, bundle ID, app ID or App Store link", text: $search)
                    .onSubmit { submit() }
                if !term.isEmpty {
                    Button("Search") { submit() }.disabled(loading)
                }
            }
            .padding(.horizontal, 20).padding(.bottom, 12)
            if term.isEmpty {
                HStack(spacing: 12) {
                    Picker("Chart", selection: $chart.paid) {
                        Text("Top Free").tag(false)
                        Text("Top Paid").tag(true)
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                    Spacer()
                    Picker("Category", selection: $chart.category) {
                        ForEach(StoreChart.categories, id: \.id) { category in
                            Text(category.name).tag(category)
                        }
                    }
                    .labelsHidden().frame(width: 184)
                }
                .padding(.horizontal, 20).padding(.bottom, 12)
            }
            Divider()
            Group {
                if request == nil {
                    WorkspaceEmptyState("Search the Mac App Store", systemImage: "magnifyingglass",
                        description: Text("Press Return to look up a Mac release. Clear the search to return to the chart."))
                } else if let failure {
                    VStack(spacing: 10) {
                        WorkspaceEmptyState("App Store unavailable", systemImage: "exclamationmark.triangle",
                                            description: Text(failure))
                        Button("Try Again") { submit() }
                    }
                } else if let listings {
                    if listings.isEmpty {
                        WorkspaceEmptyState(term.isEmpty ? "No chart available" : "No matching Mac apps",
                            systemImage: "magnifyingglass",
                            description: Text("Try another name or check the app’s availability in \(AppStoreClient.storefrontName)."))
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(listings) { app in
                                    row(app)
                                    Divider()
                                }
                            }.padding(.horizontal, 20)
                        }
                        .id(request)
                    }
                } else {
                    ProgressView(term.isEmpty ? "Loading Mac chart…" : "Searching the Mac App Store…")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onChange(of: term) {
            guard term != request?.term else { return }
            listings = nil
            failure = nil
            request = term.isEmpty ? Request(term: "", chart: chart) : nil
        }
        .onChange(of: chart) {
            guard term.isEmpty else { return }
            listings = nil
            failure = nil
            request = Request(term: "", chart: chart)
        }
        .task(id: request) {
            guard let submitted = request else { return }
            do {
                let result = try await AppStoreClient().catalog(search: submitted.term, chart: submitted.chart)
                guard !Task.isCancelled, request == submitted else { return }
                listings = result
            } catch {
                guard !Task.isCancelled, request == submitted else { return }
                failure = error.localizedDescription
            }
        }
    }

    private func submit() {
        guard !loading else { return }
        listings = nil
        failure = nil
        request = Request(term: term, chart: chart)
    }

    private func row(_ app: StoreListing) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(app.name).fontWeight(.medium)
                Text([app.developer, app.bundleID].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
            }
            .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
            .help("\(app.name)\n\(app.bundleID)\nApp ID \(app.id)")
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(app.version).monospacedDigit().textSelection(.enabled)
                if app.requiresNewerSystem, let minimum = app.minimumOS {
                    Text("Requires macOS \(minimum)").font(.caption).foregroundStyle(.secondary)
                }
            }
            Link(destination: app.page) { Image(systemName: "arrow.up.right.square") }
                .accessibilityLabel("View \(app.name) on the Mac App Store")
                .help("View on the Mac App Store")
        }
        .padding(.vertical, 9)
    }
}

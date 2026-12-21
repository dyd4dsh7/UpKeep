import Foundation

/// Read public versions without constructing the app store, scanning local
/// software, starting scheduled work or performing any installation.
@MainActor
enum AppCatalogExport {
    static func run(_ arguments: [String]) async -> Int32 {
        let storeCharts = ["app-store-free", "app-store-paid"]
        let catalogs = ["publishers", "homebrew", "homebrew-all", "formulae", "app-store"]
        guard let source = arguments.first, (catalogs + storeCharts).contains(source),
              arguments.count <= 2 else {
            return fail("Usage: Upkeep --catalog \(catalogs.joined(separator: "|")) [search]\n       Upkeep --catalog app-store-free|app-store-paid [category]")
        }
        let search = arguments.dropFirst().first ?? ""
        let defaults = UserDefaults.standard
        func enabled(_ key: String) -> Bool { defaults.object(forKey: key) == nil || defaults.bool(forKey: key) }
        var rows = [["App or channel", "Source", "Bundle IDs", "Version", "Status", "Cask", "Public link"]]
        if source == "app-store" || storeCharts.contains(source) {
            guard enabled("checkAppStore") else { return fail("Mac App Store is disabled in Settings.") }
            var chart = StoreChart(paid: source == "app-store-paid")
            if storeCharts.contains(source), !search.isEmpty {
                guard let category = StoreChart.categories.first(where: {
                    $0.name.localizedCaseInsensitiveCompare(search) == .orderedSame || String($0.id) == search
                }) else {
                    return fail("Choose a Mac App Store category from " + StoreChart.categories.map(\.name).joined(separator: ", "))
                }
                chart.category = category
            }
            do {
                let term = source == "app-store" ? search : ""
                for app in try await AppStoreClient().catalog(search: term, chart: chart) {
                    let status = app.requiresNewerSystem ? "Requires macOS \(app.minimumOS ?? "")" : "Listed"
                    rows.append([app.name, "Mac App Store", app.bundleID, app.version, status, "", app.page.absoluteString])
                }
            } catch { return fail(error.localizedDescription) }
        } else if source == "formulae" {
            guard enabled("checkHomebrew") else { return fail("Homebrew is disabled in Settings.") }
            do {
                let formulae = try await FormulaListing.load()
                for item in FormulaListing.matching(formulae, search: search) {
                    let status = item.isPreview ? "Catalog only · Preview" : "Catalog only"
                    rows.append([item.name, "Homebrew Formula", "", item.version, status, "",
                                 item.page?.absoluteString ?? ""])
                }
            } catch { return fail(error.localizedDescription) }
        } else if source == "homebrew" || source == "homebrew-all" {
            guard enabled("checkHomebrew") else { return fail("Homebrew is disabled in Settings.") }
            do {
                let catalog = try await HomebrewClient().caskCatalog()
                let index = AppReleaseCatalog(catalog, includeCatalogOnly: source == "homebrew-all")
                for release in CatalogRelease.matching(index.releases, search: search) {
                    let status = release.version == nil ? release.status + " · No version listed" : release.status
                    rows.append([release.name, "Homebrew", release.bundleID ?? "", release.version ?? "",
                                 status, release.token, release.page?.absoluteString ?? ""])
                }
            } catch { return fail(error.localizedDescription) }
        } else {
            let publishers = PublisherListing.listings(includingSparkle: enabled("checkSparkle"),
                                                        includingGitHub: enabled("checkGitHub"))
            let matches = PublisherListing.matching(publishers, search: search)
            // Only use the GitHub CLI if the user has saved that preference.
            await GitHubAPIAccess.shared.setUsesGitHubCLI(defaults.bool(forKey: "useGitHubCLISignIn"))
            var results: [PublisherListing: Result<String, Error>] = [:]
            // Record the original public feed even on a cache hit. A second
            // request may only be an architecture-specific directory listing.
            var sources: [PublisherListing: URL] = [:]
            await PublisherListing.check(matches, source: { item, url in
                if sources[item] == nil { sources[item] = url }
            }) { results[$0] = $1 }
            for item in matches {
                guard let result = results[item] else { continue }
                let version: String
                let status: String
                switch result {
                case let .success(value):
                    version = value
                    status = item.isCatalogOnly ? "Catalog only" : "Found"
                case let .failure(error): version = ""; status = "Unavailable. " + error.localizedDescription
                }
                let (label, link) = item.publicSource
                rows.append([item.name, label, item.bundleIdentifiers.sorted().joined(separator: ", "),
                             version, status, "", sources[item]?.absoluteString ?? link])
            }
        }
        let csv = rows.map { $0.map(field).joined(separator: ",") }.joined(separator: "\r\n") + "\r\n"
        do { try FileHandle.standardOutput.write(contentsOf: Data(csv.utf8)) }
        catch { return fail(error.localizedDescription) }
        return 0
    }

    private static func fail(_ message: String) -> Int32 {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        return 1
    }

    /// Treat names, versions and remote messages as text in spreadsheet apps.
    private static func field(_ value: String) -> String {
        let text = value.components(separatedBy: .controlCharacters).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = text.first.map { "=+-@".contains($0) } == true ? "'" : ""
        return "\"" + prefix + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}

private extension PublisherListing {
    var publicSource: (String, String) {
        let intel = !AppArchitectureInspector.isAppleSilicon
        switch self {
        case let .github(product):
            let releases = "https://github.com/\(product.source.repository)/releases"
            return ("GitHub", product.source.tagPrefix == "nightly" ? releases + "/tag/nightly" : releases)
        case let .appcast(feed): return ("Sparkle", feed.url(intel: intel).absoluteString)
        case let .vendor(.electron(channel)): return ("Electron", channel.address(intel: intel))
        case let .vendor(.tauri(channel)): return ("Tauri", channel.address(intel: intel))
        case let .vendor(.download(channel)): return ("Download headers", channel.website)
        case let .vendor(.microsoftAutoUpdate(registration)):
            return ("Microsoft AutoUpdate", registration.manifestURL?.absoluteString ?? "")
        case let .vendor(product): return ("Publisher", product.downloadPage?.absoluteString ?? "")
        case .mozilla: return ("Mozilla", "https://www.mozilla.org/")
        case .chrome: return ("Google", "https://chromereleases.googleblog.com/")
        }
    }
}

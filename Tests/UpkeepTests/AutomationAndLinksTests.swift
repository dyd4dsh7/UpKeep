import Foundation
import Testing
@testable import Upkeep

// MARK: - GitHub API access

private final class TokenReads: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func read() { lock.withLock { count += 1 } }
}

private func request(_ url: String, authorization: String? = nil) -> URLRequest {
    var request = URLRequest(url: URL(string: url)!)
    if let authorization { request.setValue(authorization, forHTTPHeaderField: "Authorization") }
    return request
}

private func response(_ url: String, status: Int, headers: [String: String] = [:]) -> HTTPURLResponse {
    HTTPURLResponse(url: URL(string: url)!, statusCode: status, httpVersion: nil, headerFields: headers)!
}

private let token = "gho_" + String(repeating: "a", count: 36)

@Test func gitHubSignInIsSentOnlyToTheGitHubAPI() async throws {
    let reads = TokenReads()
    let access = GitHubAPIAccess(readToken: { reads.read(); return token + "\n" })
    let api = try await access.prepare(request("https://api.github.com/repos/cli/cli/releases"))
    #expect(api.value(forHTTPHeaderField: "Authorization") == "Bearer \(token)")
    let web = try await access.prepare(request("https://github.com/nvm-sh/nvm/releases/latest"))
    #expect(web.value(forHTTPHeaderField: "Authorization") == nil)
    let other = try await access.prepare(request("https://registry.npmjs.org/npm"))
    #expect(other.value(forHTTPHeaderField: "Authorization") == nil)
    let plain = try await access.prepare(request("http://api.github.com/repos/cli/cli"))
    #expect(plain.value(forHTTPHeaderField: "Authorization") == nil)
    _ = try await access.prepare(request("https://api.github.com/repos/cli/cli"))
    #expect(reads.value == 1)

    await access.setUsesGitHubCLI(false)
    let signedOut = try await access.prepare(request("https://api.github.com/repos/cli/cli"))
    #expect(signedOut.value(forHTTPHeaderField: "Authorization") == nil)
}

@Test func anExhaustedGitHubLimitPausesRequestsUntilItResets() async throws {
    nonisolated(unsafe) var now = Date(timeIntervalSince1970: 1_000)
    let access = GitHubAPIAccess(readToken: { nil }, now: { now })
    let sent = try await access.prepare(request("https://api.github.com/repos/a/b"))
    await access.record(response("https://api.github.com/repos/a/b", status: 403,
                                 headers: ["x-ratelimit-remaining": "0", "x-ratelimit-reset": "2000"]), for: sent)
    await #expect(throws: GitHubAPIAccess.RateLimited(resetsAt: Date(timeIntervalSince1970: 2_000), isSignedIn: false)) {
        try await access.prepare(request("https://api.github.com/repos/c/d"))
    }
    // Other hosts are unaffected.
    _ = try await access.prepare(request("https://github.com/a/b/releases/latest"))
    now = Date(timeIntervalSince1970: 2_001)
    _ = try await access.prepare(request("https://api.github.com/repos/c/d"))
    #expect(await access.isRateLimited == false)
}

@Test func aRejectedGitHubTokenIsDroppedAndAForbiddenPageIsNotALimit() async throws {
    let access = GitHubAPIAccess(readToken: { token })
    let signed = try await access.prepare(request("https://api.github.com/repos/a/b"))
    await access.record(response("https://api.github.com/repos/a/b", status: 401), for: signed)
    let next = try await access.prepare(request("https://api.github.com/repos/a/b"))
    #expect(next.value(forHTTPHeaderField: "Authorization") == nil)

    await access.record(response("https://api.github.com/repos/a/b", status: 403), for: next)
    #expect(await access.isRateLimited == false)
}

@Test func gitHubTokensAndReleaseTagsAreValidated() {
    #expect(GitHubAPIAccess.validToken("  \(token)\n") == token)
    #expect(GitHubAPIAccess.validToken("not a token") == nil)
    #expect(GitHubAPIAccess.validToken("short") == nil)
    #expect(githubReleaseTag(fromPath: "/nvm-sh/nvm/releases/tag/v0.41.0") == "v0.41.0")
    #expect(githubReleaseTag(fromPath: "/oven-sh/bun/releases/tag/bun-v1.4.5/") == "bun-v1.4.5")
    #expect(githubReleaseTag(fromPath: "/nvm-sh/nvm/releases") == nil)
}

// MARK: - Automatic updates

@MainActor
@Test func automaticUpdatesOnlyIncludeWhatTheSettingAllows() {
    let suite = "Upkeep.AutomaticUpdateTests.\(UUID().uuidString)"
    defer { UserDefaults.standard.removeTestDomain(forName: suite) }
    let settings = AppSettings(defaults: UserDefaults(testSuiteName: suite)!)
    let store = CVEStoreFixture.makeStore(settings: settings)
    func package(_ token: String, _ kind: HomebrewPackageKind, dependency: Bool = false, to latest: String = "1.0.1") -> HomebrewPackage {
        HomebrewPackage(token: token, displayName: token, description: nil, homepage: nil, license: nil,
                        installedVersion: "1.0.0", currentVersion: latest, kind: kind, isOutdated: true,
                        isDependency: dependency, dependencies: [])
    }
    store.updates = []
    store.homebrewPackages = [package("jq", .formula), package("libpng", .formula, dependency: true),
                              package("node", .formula, to: "2.0.0"), package("raycast", .cask)]

    #expect(settings.automaticUpdates == .off)
    #expect(store.automaticUpdateItems.isEmpty)

    settings.automaticUpdates = .homebrewFormulae
    #expect(store.automaticUpdateItems.map(\.name) == ["jq"])

    // Casks may ask for a password in Terminal, so they wait even here.
    settings.automaticUpdates = .recommended
    #expect(store.automaticUpdateItems.map(\.name) == ["jq"])
}

// MARK: - Links

@Test func upkeepLinksOpenViewsAndStartChecksOnly() {
    #expect(UpkeepLink(URL(string: "upkeep://updates")!) == .show(.updates))
    #expect(UpkeepLink(URL(string: "upkeep://")!) == .show(.updates))
    #expect(UpkeepLink(URL(string: "upkeep://Homebrew")!) == .show(.homebrewPackages))
    #expect(UpkeepLink(URL(string: "upkeep://ai-models")!) == .show(.localModels))
    #expect(UpkeepLink(URL(string: "upkeep:check")!) == .check)
    #expect(UpkeepLink(URL(string: "upkeep://review")!) == .review)
    #expect(UpkeepLink(URL(string: "upkeep://search?q=fire%20fox")!) == .search("fire fox"))
    #expect(UpkeepLink(URL(string: "upkeep://search")!) == nil)
    #expect(UpkeepLink(URL(string: "upkeep://install-everything")!) == nil)
    #expect(UpkeepLink(URL(string: "https://updates")!) == nil)
}

// MARK: - More descriptions

@Test func steamGamesAndDotNetToolsHaveDescriptions() async {
    let client = ItemDescriptionClient(caskCatalog: { [] }, appStoreLookup: { _ in [:] }, fetch: { request in
        let url = request.url?.absoluteString ?? ""
        if url.hasPrefix("https://store.steampowered.com/api/appdetails?appids=3419430") {
            return .data(Data(#"{"3419430":{"success":true,"data":{"short_description":"Bongo cat needs your help."}}}"#.utf8))
        }
        if url.hasPrefix("https://azuresearch-usnc.nuget.org/query"), url.contains("dotnet-ef") {
            return .data(Data(#"{"data":[{"id":"dotnet-ef","description":"Entity Framework Core Tools for the .NET Command-Line Interface.\n\n  More."}]}"#.utf8))
        }
        return .notFound
    })
    let game = AppDescriptionInput(bundleIdentifier: "com.steam.3419430", name: "Bongo Cat",
                                   url: URL(fileURLWithPath: "/fixture/Bongo Cat.app"), isAppStore: false, steamAppID: "3419430")
    let tool = ItemDescriptionRequest.developerPackage(manager: .dotnet, identifier: "dotnet-ef")
    let results = await client.describe([.app(game), tool])
    #expect(results[game.key] == .found("Bongo cat needs your help."))
    #expect(results[tool.key] == .found("Entity Framework Core Tools for the .NET Command-Line Interface."))
}

@MainActor
@Test func automaticUpdatesWaitForPowerAndAnUnmeteredNetwork() async {
    let suite = "Upkeep.AutomaticUpdateTests.\(UUID().uuidString)"
    defer { UserDefaults.standard.removeTestDomain(forName: suite) }
    let settings = AppSettings(defaults: UserDefaults(testSuiteName: suite)!)
    settings.automaticUpdates = .homebrewFormulae
    let formula = HomebrewPackage(token: "jq", displayName: "jq", description: nil, homepage: nil, license: nil,
                                  installedVersion: "1.0.0", currentVersion: "1.0.1", kind: .formula, isOutdated: true,
                                  isDependency: false, dependencies: [])

    let waiting = CVEStoreFixture.makeStore(settings: settings,
        unattendedConditions: ReadyForUnattendedUpdates(reason: "the Mac is on battery power"))
    waiting.updates = []; waiting.homebrewPackages = [formula]
    #expect(await waiting.installAutomaticUpdates() == nil)

    let ready = CVEStoreFixture.makeStore(settings: settings)
    ready.updates = []; ready.homebrewPackages = [formula]
    // The fixture refuses real upgrades, so the attempt is reported as failed.
    let summary = await ready.installAutomaticUpdates()
    #expect(summary?.results.count == 1)
}

@Test func meteredAndOfflineNetworksDelayAutomaticUpdates() {
    #expect(LiveUnattendedConditions.reasonToWait(status: .satisfied, isExpensive: false, isConstrained: false) == nil)
    #expect(LiveUnattendedConditions.reasonToWait(status: .satisfied, isExpensive: true, isConstrained: false)?.contains("metered") == true)
    #expect(LiveUnattendedConditions.reasonToWait(status: .satisfied, isExpensive: false, isConstrained: true)?.contains("Low Data Mode") == true)
    #expect(LiveUnattendedConditions.reasonToWait(status: .unsatisfied, isExpensive: false, isConstrained: false) != nil)
}

@Test func olderHistoryRecordsReadAsUpdates() throws {
    let json = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","date":0,"name":"Editor","fromVersion":"1","toVersion":"2","kind":"App"}"#
    let record = try JSONDecoder().decode(UpdateRecord.self, from: Data(json.utf8))
    #expect(!record.isUninstall && record.trashedItems == nil && TrashRecovery.inspect(record).isEmpty)
}

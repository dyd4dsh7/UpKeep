import Foundation
import Testing
@testable import Upkeep

/// Read-only benchmark of the real Post-Quantum check on this Mac. It runs
/// the same version and configuration queries as the page, connects to
/// nothing, and changes nothing. Prints each run's total and the slowest
/// commands, so a regression shows which probe caused it.
///
/// Run: scripts/benchmark-performance.sh outputs/performance/post-quantum.log post-quantum
@Test func postQuantumBenchmark() async throws {
    guard ProcessInfo.processInfo.environment["UPKEEP_POST_QUANTUM_BENCHMARK"] == "1" else { return }
    let runs = Int(ProcessInfo.processInfo.environment["UPKEEP_POST_QUANTUM_RUNS"] ?? "5") ?? 5
    let apps = await UpdateScannerDependencies.live.applicationDiscovery.discover()
    let browsers = apps.map {
        PostQuantumInspector.Browser(bundleIdentifier: $0.bundleIdentifier, name: $0.name,
                                     version: $0.installedVersion, path: $0.url.path)
    }
    let log = CommandTimings()
    var inspector = PostQuantumInspector.live
    let run = inspector.run
    inspector.run = { executable, arguments in
        let clock = ContinuousClock()
        let start = clock.now
        let output = await run(executable, arguments)
        await log.add(([executable] + arguments).joined(separator: " "), start.duration(to: clock.now))
        return output
    }

    print("Post-Quantum check, \(apps.count) apps (\(runs) runs after one warm-up)")
    _ = await inspector.inspect(browsers: browsers)
    var totals: [Int] = []
    for index in 1...runs {
        await log.reset()
        let clock = ContinuousClock()
        let start = clock.now
        let findings = await inspector.inspect(browsers: browsers)
        let total = milliseconds(start.duration(to: clock.now))
        totals.append(total)
        let commands = await log.entries
        let busy = commands.reduce(0) { $0 + milliseconds($1.1) }
        print("run \(index): \(total) ms · \(findings.count) findings · \(commands.count) commands, \(busy) ms of command time")
    }
    if ProcessInfo.processInfo.environment["UPKEEP_POST_QUANTUM_VERBOSE"] == "1" {
        for finding in await inspector.inspect(browsers: browsers) {
            print("  \(finding.status) \(finding.id) fix=\(finding.fix.map { "\($0)" } ?? "-") · \(finding.summary.prefix(140))")
        }
    }
    let sorted = totals.sorted()
    print("median \(sorted[sorted.count / 2]) ms · min \(sorted.first!) ms · max \(sorted.last!) ms")
    print("Slowest commands in the last run")
    for (command, duration) in await log.entries.sorted(by: { $0.1 > $1.1 }).prefix(12) {
        print("  \(String(milliseconds(duration)).leftPadded(6)) ms  \(command.prefix(110))")
    }
}

/// Opt-in, because it connects to the servers named in
/// UPKEEP_POST_QUANTUM_SERVERS (comma-separated, HTTPS unless a protocol is
/// given, or as UPKEEP_POST_QUANTUM_PROTOCOL says, such as ssh). Compares testing them one after another with the page's test.
@MainActor @Test func postQuantumServerBenchmark() async throws {
    guard let list = ProcessInfo.processInfo.environment["UPKEEP_POST_QUANTUM_SERVERS"], !list.isEmpty else { return }
    let targets = PostQuantumServerTester.splitTargets(list)
    let protocolName = PostQuantumServerTester.ServerProtocol(
        key: ProcessInfo.processInfo.environment["UPKEEP_POST_QUANTUM_PROTOCOL"] ?? "https") ?? .https
    let tester = PostQuantumServerTester.live
    let clock = ContinuousClock()
    var start = clock.now
    for target in targets { _ = await tester.test(target, protocolName: protocolName) }
    let serial = milliseconds(start.duration(to: clock.now))
    let suite = "upkeep-pq-benchmark-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let state = PostQuantumState(defaults: defaults)
    start = clock.now
    await state.testServers(list, protocolName: protocolName, tester: tester)
    let concurrent = milliseconds(start.duration(to: clock.now))
    print("Server test, \(targets.count) servers: one at a time \(serial) ms · Upkeep \(concurrent) ms")
    for result in state.serverResults {
        print("  \(result.target.display): \(result.negotiated ?? "-") \(result.isPostQuantum == true ? "post-quantum" : "")"
              + " · ML-KEM \(result.supportsMLKEM.map(String.init) ?? "-") · \(result.tlsVersion ?? "-") \(result.cipher ?? "-")"
              + " · \(result.signature ?? "-") · expires \(result.certificateExpires.map { $0.formatted(date: .abbreviated, time: .omitted) } ?? "-") · issuer \(result.certificateIssuer ?? "-") · problem \(result.certificateProblem.map(\.title) ?? "none") · bugs \(result.tlsBugs.map(\.rawValue)) of \(result.checkedTLSBugs.count) · \(result.message)")
    }
}

private actor CommandTimings {
    private(set) var entries: [(String, Duration)] = []
    func add(_ command: String, _ duration: Duration) { entries.append((command, duration)) }
    func reset() { entries = [] }
}

private func milliseconds(_ duration: Duration) -> Int {
    let parts = duration.components
    return Int(parts.seconds * 1_000 + parts.attoseconds / 1_000_000_000_000_000)
}

private extension String {
    func leftPadded(_ width: Int) -> String { String(repeating: " ", count: Swift.max(0, width - count)) + self }
}

/// What one redraw of the Post-Quantum page asks the store: each row's hint,
/// the selected detail, and the header's Review Updates count. Run with
/// UPKEEP_POST_QUANTUM_RENDER_BENCHMARK=1.
@MainActor @Test func postQuantumRenderBenchmark() throws {
    guard ProcessInfo.processInfo.environment["UPKEEP_POST_QUANTUM_RENDER_BENCHMARK"] == "1" else { return }
    let suite = "upkeep-pq-render-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = CVEStoreFixture.makeStore(settings: AppSettings(defaults: defaults))
    // A large Mac: 600 apps, 400 developer packages (40 outdated), 300 formulae.
    store.apps = (0..<600).map { index in
        InstalledApp(name: "App \(index)", bundleIdentifier: "com.example.app\(index)", installedVersion: "1.0", buildVersion: nil,
                     url: URL(fileURLWithPath: "/Applications/App \(index).app"), sparkleFeedURL: nil, githubRepository: nil,
                     hasAppStoreReceipt: false)
    }
    store.developerPackages = (0..<400).map { index in
        DeveloperPackage(name: "tool\(index)", currentVersion: "1.2.\(index % 10)",
                         latestVersion: index % 10 == 0 ? "2.0.0" : "1.2.\(index % 10)", manager: .npm,
                         executablePath: "/Users/a/.nvm/versions/node/v22.1.0/bin/tool\(index)")
    }
    store.homebrewPackages = (0..<300).map { index in
        HomebrewPackage(token: "formula\(index)", displayName: "formula\(index)", description: nil, homepage: nil, license: nil,
                        installedVersion: "1.0", currentVersion: index % 15 == 0 ? "1.1" : "1.0", kind: .formula,
                        isOutdated: index % 15 == 0, isDependency: false, dependencies: [], tap: "homebrew/core")
    }
    let findings: [PostQuantumFinding] = (0..<21).map { index in
        PostQuantumFinding(id: "f\(index)", name: "Finding \(index)", kind: index < 8 ? .app : .runtime, version: "1",
                           path: index < 8 ? "/Applications/App \(index * 70).app" : "/opt/homebrew/bin/tool\(index)",
                           status: .actionNeeded, summary: "", homebrewFormulae: index % 3 == 0 ? ["formula\(index)"] : [])
    }
    let clock = ContinuousClock()
    let renders = 200
    let start = clock.now
    var count = 0
    for _ in 0..<renders {
        // What one redraw does: offers once, then rows, the detail and the header read them.
        let offers = store.postQuantumOffers(for: findings)
        for finding in findings { count += offers[finding.id]?.count ?? 0 }
        count += store.postQuantumBatchUpdateItems(for: findings, from: offers).count
    }
    let perRender = Double(milliseconds(start.duration(to: clock.now))) / Double(renders)
    print("Post-Quantum redraw lookups: \(String(format: "%.2f", perRender)) ms per redraw (\(count / renders) offers)")
}

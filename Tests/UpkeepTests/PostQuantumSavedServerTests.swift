import Foundation
import Testing
@testable import Upkeep

private final class ReportBox: @unchecked Sendable {
    private let lock = NSLock()
    private var report = TLSHelloProbe.Report()
    private(set) var probes = 0

    func set(_ change: (inout TLSHelloProbe.Report) -> Void) {
        lock.withLock { change(&report) }
    }

    func next() -> TLSHelloProbe.Report {
        lock.withLock {
            probes += 1
            return report
        }
    }
}

private let now = Date(timeIntervalSince1970: 1_800_000_000)
private let day: TimeInterval = 24 * 60 * 60

private func tester(_ box: ReportBox) -> PostQuantumServerTester {
    PostQuantumServerTester(run: { _, _ in nil }, isExecutable: { _ in false }, openSSLVersion: { _ in nil },
                            probeTLS: { _, _, _ in box.next() })
}

private func report(mlkem: Bool, bugs: [TLSHelloProbe.Bug] = [], expires: Date? = nil) -> TLSHelloProbe.Report {
    var report = TLSHelloProbe.Report(group: mlkem ? TLSHello.x25519MLKEM768 : TLSHello.x25519, version: 0x0304,
                                      cipher: 0x1301, supportsMLKEM: mlkem)
    report.checked = TLSHelloProbe.Bug.allCases
    report.bugs = bugs
    report.certificateExpires = expires
    return report
}

@MainActor
private func makeState(_ suite: String) throws -> (PostQuantumState, UserDefaults) {
    let defaults = try #require(UserDefaults(testSuiteName: suite))
    // Wake-ups never fire in tests; each check is started by the test.
    let state = PostQuantumState(defaults: defaults, scheduler: RefreshScheduler(sleep: { _ in throw CancellationError() }))
    return (state, defaults)
}

@Test func certificateWarningsStartTwoWeeksBeforeExpiry() {
    func result(expires: Date?) -> PostQuantumServerTester.Result {
        var result = PostQuantumServerTester.helloResult(
            target: PostQuantumServerTester.parseTarget("example.com", protocolName: .https)!,
            report: report(mlkem: true), now: now)
        result.certificateExpires = expires
        return result
    }
    #expect(result(expires: nil).certificateWarning(now: now) == nil)
    #expect(result(expires: now + 30 * day).certificateWarning(now: now) == nil)
    #expect(result(expires: now + 14 * day).certificateWarning(now: now) == nil)
    #expect(result(expires: now + 13 * day).certificateWarning(now: now)?.hasPrefix("The certificate expires in 13 days") == true)
    #expect(result(expires: now + day).certificateWarning(now: now)?.hasPrefix("The certificate expires tomorrow") == true)
    #expect(result(expires: now + 3_600).certificateWarning(now: now) == "The certificate expires today.")
    #expect(result(expires: now - day).certificateWarning(now: now)?.hasPrefix("The certificate expired on") == true)
}

@Test func httpsResultsCarryTheCertificateExpiry() async {
    let box = ReportBox()
    box.set { $0 = report(mlkem: true, expires: now + 90 * day) }
    let result = await tester(box).test("example.com", protocolName: .https)
    #expect(result.certificateExpires == now + 90 * day)
}

@MainActor @Test func dailyCheckReportsChangesOnceAndOnlyWhenTurnedOn() async throws {
    let suite = "PostQuantumSaved.\(UUID())"
    let (state, defaults) = try makeState(suite)
    defer { defaults.removeTestDomain(forName: suite) }
    let box = ReportBox()
    state.automaticTester = tester(box)
    var notified: [[String]] = []
    state.notifyServerChanges = { notified.append($0) }

    // Saving a server keeps the result on screen as the starting point.
    box.set { $0 = report(mlkem: true, expires: now + 90 * day) }
    await state.testServers("example.com", protocolName: .https, tester: tester(box))
    let target = try #require(state.serverResults.first?.target)
    state.toggleSaved(target, now: now)
    #expect(state.serverSnapshots[target.key]?.status == "Post-quantum")

    // Off by default: nothing is tested.
    await state.checkSavedServersAutomatically(now: now)
    #expect(box.probes == 1)

    state.checksSavedServersDaily = true
    #expect(defaults.bool(forKey: PostQuantumState.dailyCheckKey))
    await state.checkSavedServersAutomatically(now: now + day)
    #expect(box.probes == 2)
    #expect(notified.isEmpty)
    #expect(state.savedServersCheckedAt == now + day)

    // The server drops ML-KEM, gains a bug and its certificate nears expiry.
    box.set { $0 = report(mlkem: false, bugs: [.splitClientHello], expires: now + 10 * day) }
    await state.checkSavedServersAutomatically(now: now + 2 * day)
    let changes = try #require(notified.last)
    #expect(changes.count == 3)
    #expect(changes[0] == "example.com:443 changed from Post-quantum to Classical only.")
    #expect(changes[1] == "example.com:443 now has the Split ClientHello bug.")
    #expect(changes[2].hasPrefix("The certificate for example.com:443 expires in 8 days"))

    // Nothing new: no second notification, even for the same certificate.
    await state.checkSavedServersAutomatically(now: now + 3 * day)
    #expect(notified.count == 1)

    // Expiry is a new warning for the same certificate.
    await state.checkSavedServersAutomatically(now: now + 11 * day)
    #expect(notified.count == 2)
    #expect(notified.last?.first?.hasPrefix("The certificate for example.com:443 expired") == true)

    // An unreachable server keeps its last record instead of reporting a change.
    box.set { $0 = TLSHelloProbe.Report(failure: "Connection refused.") }
    await state.checkSavedServersAutomatically(now: now + 12 * day)
    #expect(notified.count == 2)
    #expect(state.serverSnapshots[target.key]?.status == "Classical only")

    // Records survive a relaunch, and unsaving forgets them.
    let (reloaded, _) = try makeState(suite)
    #expect(reloaded.checksSavedServersDaily)
    #expect(reloaded.serverSnapshots[target.key]?.bugs == ["splitClientHello"])
    #expect(reloaded.savedServersCheckedAt == now + 12 * day)
    state.toggleSaved(target, now: now)
    #expect(state.serverSnapshots[target.key] == nil)
}

@MainActor @Test func dailyCheckReportsAnUntrustedCertificateOnce() async throws {
    let suite = "PostQuantumSaved.\(UUID())"
    let (state, defaults) = try makeState(suite)
    defer { defaults.removeTestDomain(forName: suite) }
    let box = ReportBox()
    state.automaticTester = tester(box)
    var notified: [[String]] = []
    state.notifyServerChanges = { notified.append($0) }
    state.checksSavedServersDaily = true

    box.set { $0 = report(mlkem: true, expires: now + 90 * day) }
    await state.testServers("example.com", protocolName: .https, tester: tester(box))
    state.toggleSaved(try #require(state.serverResults.first?.target), now: now)

    box.set {
        $0 = report(mlkem: true, expires: now + 90 * day)
        $0.certificateProblem = .wrongHost
        $0.certificateTrusted = false
    }
    await state.checkSavedServersAutomatically(now: now + day)
    #expect(notified == [["Clients don't trust the certificate for example.com:443: wrong host name."]])
    await state.checkSavedServersAutomatically(now: now + 2 * day)
    #expect(notified.count == 1)
    #expect(state.serverSnapshots.values.first?.checkedAt == now + 2 * day)
}

@MainActor @Test func manualTestsUpdateTheRecordSoTheDailyCheckDoesNotRepeatThem() async throws {
    let suite = "PostQuantumSaved.\(UUID())"
    let (state, defaults) = try makeState(suite)
    defer { defaults.removeTestDomain(forName: suite) }
    let box = ReportBox()
    state.automaticTester = tester(box)
    var notified: [[String]] = []
    state.notifyServerChanges = { notified.append($0) }
    state.checksSavedServersDaily = true

    box.set { $0 = report(mlkem: true) }
    await state.testServers("example.com", protocolName: .https, tester: tester(box))
    state.toggleSaved(try #require(state.serverResults.first?.target), now: now)

    box.set { $0 = report(mlkem: false) }
    await state.testSavedServers(tester: tester(box), now: now + day)
    await state.checkSavedServersAutomatically(now: now + 2 * day)
    #expect(notified.isEmpty)
}

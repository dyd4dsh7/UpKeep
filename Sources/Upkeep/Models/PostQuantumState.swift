import Foundation
import Observation

enum PostQuantumFilter: Hashable, Sendable {
    case all
    case status(PostQuantumStatus)

    func includes(_ finding: PostQuantumFinding) -> Bool {
        switch self {
        case .all: true
        case let .status(status): finding.status == status
        }
    }
}

/// App-owned results for the Post-Quantum page, so they survive navigation.
@MainActor @Observable
final class PostQuantumState {
    private(set) var findings: [PostQuantumFinding] = []
    private(set) var checkedAt: Date?
    private(set) var running = false
    var filter: PostQuantumFilter = .all
    var searchText = ""
    var selectedID: String?

    /// Server tests from this session, newest first.
    private(set) var serverResults: [PostQuantumServerTester.Result] = []
    private(set) var testingServer = false

    /// The last ~/.ssh/config change, kept so it can be undone.
    private(set) var sshChange: SSHConfigEditor.Change?
    var sshMessage: String?

    @ObservationIgnored private var task: Task<Void, Never>?

    var actionCount: Int { count(.actionNeeded) }

    func count(_ status: PostQuantumStatus) -> Int { findings.count { $0.status == status } }

    @discardableResult
    func start(apps: [InstalledApp], inspector: PostQuantumInspector = .live, now: Date = Date()) -> Bool {
        guard !running else { return false }
        running = true
        let browsers = apps.map {
            PostQuantumInspector.Browser(bundleIdentifier: $0.bundleIdentifier, name: $0.name,
                                         version: $0.installedVersion, path: $0.url.path)
        }
        task = Task {
            let results = await inspector.inspect(browsers: browsers)
            findings = Self.sorted(results)
            checkedAt = now
            running = false
            if case let .status(status) = filter, count(status) == 0 { filter = .all }
        }
        return true
    }

    func waitForCompletion() async { await task?.value }

    /// Servers kept to test again later, as "host:port:protocol".
    private(set) var savedServers: [String]
    @ObservationIgnored private let defaults: UserDefaults
    static let savedServersKey = "postQuantumSavedServers"
    static let snapshotsKey = "postQuantumSavedServerSnapshots"
    static let dailyCheckKey = "postQuantumChecksSavedServersDaily"
    static let checkedAtKey = "postQuantumSavedServersCheckedAt"

    /// What a saved server last looked like, to notice when it changes.
    struct ServerSnapshot: Codable, Equatable, Sendable {
        var status: String
        var bugs: [String] = []
        var certificateExpires: Date?
        /// The certificate warning already sent, so each is sent once.
        var certificateNotice: String?
        /// Why clients don't trust the certificate, as TLSCertificateProblem.key.
        var certificateProblem: String?
        var checkedAt: Date?
        /// PostQuantumStatus, for showing saved servers before a test.
        var statusLevel: Int?

        var postQuantumStatus: PostQuantumStatus { statusLevel.flatMap(PostQuantumStatus.init(rawValue:)) ?? .unknown }
    }

    private(set) var serverSnapshots: [String: ServerSnapshot]

    /// Tests saved servers once a day and reports what changed. Off until
    /// turned on, since it connects without being asked each time.
    var checksSavedServersDaily: Bool {
        didSet {
            defaults.set(checksSavedServersDaily, forKey: Self.dailyCheckKey)
            scheduleSavedServerCheck()
        }
    }

    private(set) var savedServersCheckedAt: Date?
    /// Receives what changed after an automatic check, to notify the user.
    @ObservationIgnored var notifyServerChanges: (@MainActor ([String]) async -> Void)?
    @ObservationIgnored var automaticTester: PostQuantumServerTester = .live
    @ObservationIgnored private let scheduler: RefreshScheduler
    static let savedServerCheckInterval: TimeInterval = 24 * 60 * 60
    /// Leaves room for launch work, and for a test already running, first.
    static let savedServerCheckDelay: TimeInterval = 60

    init(defaults: UserDefaults = .standard, scheduler: RefreshScheduler = RefreshScheduler()) {
        self.defaults = defaults
        self.scheduler = scheduler
        checksSavedServersDaily = defaults.bool(forKey: Self.dailyCheckKey)
        savedServersCheckedAt = defaults.object(forKey: Self.checkedAtKey) as? Date
        serverSnapshots = defaults.data(forKey: Self.snapshotsKey)
            .flatMap { try? JSONDecoder().decode([String: ServerSnapshot].self, from: $0) } ?? [:]
        // Earlier versions saved "github.com:443:https"; it now reads "github.com:https".
        var seen: Set<String> = []
        savedServers = (defaults.stringArray(forKey: Self.savedServersKey) ?? []).map { saved in
            PostQuantumServerTester.parseTarget(saved, protocolName: .https)?.key ?? saved
        }.filter { seen.insert($0).inserted }
    }

    /// Tests every server in `input` at once. Each result shows as it arrives.
    func testServers(_ input: String, protocolName: PostQuantumServerTester.ServerProtocol,
                     tester: PostQuantumServerTester = .live) async {
        await test(PostQuantumServerTester.splitTargets(input), protocolName: protocolName, tester: tester)
    }

    func testSavedServers(tester: PostQuantumServerTester = .live, now: Date = Date()) async {
        guard await test(savedServers, protocolName: .https, tester: tester, now: now) != nil else { return }
        recordSavedServerCheck(at: now)
    }

    /// Tests saved servers in the background and passes on what changed.
    /// Manual tests update the same record, so a change already seen there
    /// isn't reported again.
    func checkSavedServersAutomatically(now: Date = Date()) async {
        guard checksSavedServersDaily, !savedServers.isEmpty else { return }
        guard let changes = await test(savedServers, protocolName: .https, tester: automaticTester, now: now) else {
            // A test was already running; try again shortly.
            scheduler.schedule(at: Date().addingTimeInterval(15 * 60)) { [weak self] in await self?.checkSavedServersAutomatically() }
            return
        }
        recordSavedServerCheck(at: now)
        if !changes.isEmpty { await notifyServerChanges?(changes) }
    }

    func scheduleSavedServerCheck(now: Date = Date()) {
        guard checksSavedServersDaily, !savedServers.isEmpty else {
            scheduler.schedule(at: nil) {}
            return
        }
        let due = (savedServersCheckedAt ?? .distantPast).addingTimeInterval(Self.savedServerCheckInterval)
        scheduler.schedule(at: max(due, now.addingTimeInterval(Self.savedServerCheckDelay))) { [weak self] in
            await self?.checkSavedServersAutomatically()
        }
    }

    private func recordSavedServerCheck(at date: Date) {
        savedServersCheckedAt = date
        defaults.set(date, forKey: Self.checkedAtKey)
        scheduleSavedServerCheck()
    }

    /// Returns what changed on saved servers, or nil when another test was
    /// already running.
    @discardableResult
    private func test(_ targets: [String], protocolName: PostQuantumServerTester.ServerProtocol,
                      tester: PostQuantumServerTester, now: Date = Date()) async -> [String]? {
        // "github.com" and "github.com:443" are the same server, tested once.
        var seen: Set<String> = []
        let targets = targets.filter {
            seen.insert(PostQuantumServerTester.parseTarget($0, protocolName: protocolName)?.key.lowercased() ?? $0.lowercased()).inserted
        }
        guard !testingServer else { return nil }
        guard !targets.isEmpty else { return [] }
        testingServer = true
        var changes: [String] = []
        // CommandRunner limits how many probes run at once, so a long list
        // can't open too many connections, and one slow server no longer
        // holds up the rest.
        // Results go to the top in the order they were entered, each placed
        // as it arrives. Rows above a new result stay put; rows below it
        // move down one.
        await withTaskGroup(of: (Int, PostQuantumServerTester.Result).self) { group in
            for (index, target) in targets.enumerated() {
                group.addTask { (index, await tester.test(target, protocolName: protocolName)) }
            }
            var shown: [Int] = []
            for await (index, result) in group {
                // Earlier results for the same server sit below this batch.
                serverResults.removeAll { $0.target == result.target }
                let position = min(shown.filter { $0 < index }.count, serverResults.count)
                shown.append(index)
                serverResults.insert(result, at: position)
                if savedServers.contains(result.target.key) { changes += record(result, now: now) }
            }
        }
        testingServer = false
        return changes
    }

    /// Keeps a saved server's result and says how it differs from the last
    /// one. A server that couldn't be reached keeps its last record, since
    /// that is often a passing network problem.
    @discardableResult
    private func record(_ result: PostQuantumServerTester.Result, now: Date) -> [String] {
        let (snapshot, changes) = Self.compare(result, with: serverSnapshots[result.target.key], now: now)
        guard let snapshot else { return [] }
        serverSnapshots[result.target.key] = snapshot
        saveSnapshots()
        return changes
    }

    private func saveSnapshots() {
        defaults.set(try? JSONEncoder().encode(serverSnapshots), forKey: Self.snapshotsKey)
    }

    nonisolated static func compare(_ result: PostQuantumServerTester.Result, with old: ServerSnapshot?,
                                    now: Date) -> (ServerSnapshot?, [String]) {
        guard result.isPostQuantum != nil else { return (nil, []) }
        let name = result.target.display
        var new = ServerSnapshot(status: result.statusTitle, bugs: result.tlsBugs.map(\.rawValue),
                                 certificateExpires: result.certificateExpires, certificateNotice: old?.certificateNotice,
                                 certificateProblem: result.certificateProblem?.key, checkedAt: now,
                                 statusLevel: result.status.rawValue)
        var changes: [String] = []
        if let old {
            if old.status != new.status { changes.append("\(name) changed from \(old.status) to \(new.status).") }
            for bug in result.tlsBugs where !old.bugs.contains(bug.rawValue) {
                changes.append("\(name) now has the \(bug.title) bug.")
            }
        }
        // Expiry has its own warning below, with the date.
        if let problem = result.certificateProblem, problem != .expired, problem.key != old?.certificateProblem {
            changes.append("Clients don't trust the certificate for \(name): \(problem.title.lowercased()).")
        }
        if let warning = result.certificateWarning(now: now, subject: "The certificate for \(name)"),
           let expires = result.certificateExpires {
            let notice = "\(Int(expires.timeIntervalSince1970))|\(expires <= now ? "expired" : "soon")"
            if notice != old?.certificateNotice { changes.append(warning) }
            new.certificateNotice = notice
        }
        return (new, changes)
    }

    func clearServerResults() {
        guard !testingServer else { return }
        serverResults = []
    }

    func isSaved(_ target: PostQuantumServerTester.Target) -> Bool { savedServers.contains(target.key) }

    func toggleSaved(_ target: PostQuantumServerTester.Target, now: Date = Date()) {
        if let index = savedServers.firstIndex(of: target.key) {
            savedServers.remove(at: index)
            serverSnapshots[target.key] = nil
            saveSnapshots()
        } else {
            savedServers.append(target.key)
            // The result on screen is the starting point for later changes.
            if let result = serverResults.first(where: { $0.target == target }) { record(result, now: now) }
        }
        defaults.set(savedServers, forKey: Self.savedServersKey)
        scheduleSavedServerCheck()
    }

    /// Adds the setting. The caller checks again afterwards, so fixture
    /// builds re-check their sample Mac rather than this one.
    func applySSHFix(editor: SSHConfigEditor = .user) {
        do {
            let change = try editor.apply()
            sshChange = change
            sshMessage = change.backup.map {
                "Added the post-quantum setting to the end of ~/.ssh/config. The previous file is saved as \($0.lastPathComponent)."
            } ?? "Created ~/.ssh/config with the post-quantum setting."
        } catch {
            sshMessage = error.localizedDescription
        }
    }

    /// Removes only Upkeep's lines, and says what actually happened.
    func undoSSHFix(editor: SSHConfigEditor = .user) {
        guard let change = sshChange else { return }
        do {
            switch try editor.undo(change) {
            case .removed:
                sshMessage = "Removed the post-quantum setting from ~/.ssh/config. Anything else in the file was kept."
            case .deletedFile:
                sshMessage = "Removed ~/.ssh/config, which Upkeep had created."
            case .notFound:
                sshMessage = "The post-quantum setting is no longer in ~/.ssh/config, so nothing was changed."
            }
            sshChange = nil
        } catch {
            sshMessage = "Upkeep couldn’t undo the change: \(error.localizedDescription)"
        }
    }

    /// Things to act on first, then by component kind and name.
    nonisolated static func sorted(_ findings: [PostQuantumFinding]) -> [PostQuantumFinding] {
        let kindOrder = PostQuantumComponentKind.allCases
        return findings.sorted {
            if $0.status != $1.status { return $0.status < $1.status }
            let left = kindOrder.firstIndex(of: $0.kind) ?? 0
            let right = kindOrder.firstIndex(of: $1.kind) ?? 0
            if left != right { return left < right }
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }
}

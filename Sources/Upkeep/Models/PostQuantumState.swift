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

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        savedServers = defaults.stringArray(forKey: Self.savedServersKey) ?? []
    }

    /// Tests each server in `input`, one after another.
    func testServers(_ input: String, protocolName: PostQuantumServerTester.ServerProtocol,
                     tester: PostQuantumServerTester = .live) async {
        await test(PostQuantumServerTester.splitTargets(input), protocolName: protocolName, tester: tester)
    }

    func testSavedServers(tester: PostQuantumServerTester = .live) async {
        await test(savedServers, protocolName: .https, tester: tester)
    }

    private func test(_ targets: [String], protocolName: PostQuantumServerTester.ServerProtocol,
                      tester: PostQuantumServerTester) async {
        var seen: Set<String> = []
        let targets = targets.filter { seen.insert($0.lowercased()).inserted }
        guard !testingServer, !targets.isEmpty else { return }
        testingServer = true
        for target in targets {
            let result = await tester.test(target, protocolName: protocolName)
            serverResults.removeAll { $0.target == result.target }
            serverResults.insert(result, at: 0)
        }
        testingServer = false
    }

    func isSaved(_ target: PostQuantumServerTester.Target) -> Bool { savedServers.contains(target.key) }

    func toggleSaved(_ target: PostQuantumServerTester.Target) {
        if let index = savedServers.firstIndex(of: target.key) {
            savedServers.remove(at: index)
        } else {
            savedServers.append(target.key)
        }
        defaults.set(savedServers, forKey: Self.savedServersKey)
    }

    func applySSHFix(editor: SSHConfigEditor = .user, apps: [InstalledApp]) {
        do {
            let change = try editor.apply()
            sshChange = change
            sshMessage = change.backup == nil
                ? "Created ~/.ssh/config with the post-quantum setting."
                : "Added the post-quantum setting to the top of ~/.ssh/config. The previous file is saved as \(change.backup!.lastPathComponent)."
        } catch {
            sshMessage = error.localizedDescription
        }
        start(apps: apps)
    }

    func undoSSHFix(editor: SSHConfigEditor = .user, apps: [InstalledApp]) {
        guard let change = sshChange else { return }
        do {
            try editor.undo(change)
            sshChange = nil
            sshMessage = "Restored ~/.ssh/config to how it was."
        } catch {
            sshMessage = "Upkeep couldn’t undo the change: \(error.localizedDescription)"
        }
        start(apps: apps)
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

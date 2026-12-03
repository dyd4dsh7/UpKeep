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

    func testSavedServers(tester: PostQuantumServerTester = .live) async {
        await test(savedServers, protocolName: .https, tester: tester)
    }

    private func test(_ targets: [String], protocolName: PostQuantumServerTester.ServerProtocol,
                      tester: PostQuantumServerTester) async {
        // "github.com" and "github.com:443" are the same server, tested once.
        var seen: Set<String> = []
        let targets = targets.filter {
            seen.insert(PostQuantumServerTester.parseTarget($0, protocolName: protocolName)?.key.lowercased() ?? $0.lowercased()).inserted
        }
        guard !testingServer, !targets.isEmpty else { return }
        testingServer = true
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
            }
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

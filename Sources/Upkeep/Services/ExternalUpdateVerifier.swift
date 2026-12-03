import Foundation

/// Owns per-app polling lifetimes. Replacing one app's verification does not
/// cancel another app's verification, and superseded discovery cannot publish.
@MainActor
final class ExternalUpdateVerifier {
    enum Result: Sendable {
        case installed(InstalledApp)
        /// Not installed yet. While `stillWatching`, polling continues more
        /// slowly, because many apps install an update only when they restart.
        case attention(lastObserved: InstalledApp?, stillWatching: Bool)
    }

    private struct Request {
        let id: UUID
        let task: Task<Void, Never>
    }
    private let discovery: any ApplicationDiscovering
    private let interval: Duration
    private let attempts: Int
    private let followUpAttempts: Int
    private var requests: [String: Request] = [:]

    /// Checks every `interval` for `attempts` tries, then every ten intervals
    /// for `followUpAttempts` more: about a minute, then 30 more at 3 seconds.
    init(discovery: any ApplicationDiscovering, interval: Duration, attempts: Int = 20, followUpAttempts: Int = 60) {
        self.discovery = discovery
        self.interval = interval
        self.attempts = max(1, attempts)
        self.followUpAttempts = max(0, followUpAttempts)
    }

    deinit { for request in requests.values { request.task.cancel() } }

    func start(_ update: AvailableUpdate, result: @escaping @MainActor (Result) async -> Void) {
        requests[update.id]?.task.cancel()
        let requestID = UUID()
        let discovery = discovery
        let interval = interval
        let attempts = attempts
        let followUpAttempts = followUpAttempts
        let task = Task { [weak self] in
            var lastObserved: InstalledApp?
            for attempt in 0..<(attempts + followUpAttempts) {
                if attempt == attempts {
                    guard !Task.isCancelled, self?.requests[update.id]?.id == requestID else { return }
                    await result(.attention(lastObserved: lastObserved, stillWatching: true))
                }
                do { try await Task.sleep(for: attempt < attempts ? interval : interval * 10) }
                catch { return }
                guard !Task.isCancelled, self?.requests[update.id]?.id == requestID else { return }
                let refreshed = await discovery.discover(at: update.app.url)
                guard !Task.isCancelled, self?.requests[update.id]?.id == requestID else { return }
                guard let refreshed else { continue }
                lastObserved = refreshed
                if update.primaryCandidate.isInstalled(in: refreshed) {
                    await result(.installed(refreshed))
                    if self?.requests[update.id]?.id == requestID { self?.requests[update.id] = nil }
                    return
                }
            }
            guard !Task.isCancelled, self?.requests[update.id]?.id == requestID else { return }
            await result(.attention(lastObserved: lastObserved, stillWatching: false))
            if self?.requests[update.id]?.id == requestID { self?.requests[update.id] = nil }
        }
        requests[update.id] = Request(id: requestID, task: task)
    }
}

import Foundation

enum SourceRequestPriority: Sendable {
    case foreground, background
    @TaskLocal static var current: Self = .foreground
}

/// Shared across scans and direct downloads. Limits apply to each redirect host.
actor SourceRequestGate {
    enum AdmissionFailure: Error { case timedOut }
    static let shared = SourceRequestGate(globalLimit: 8, perHostLimit: 2)
    private let globalLimit: Int
    private let perHostLimit: Int
    private let agingDelay: Duration
    private let caseInsensitiveKeys: Bool
    private var active: [UUID: String] = [:]
    private var activeByHost: [String: Int] = [:]
    private var queue: [Waiter] = []
    private struct Waiter {
        let id: UUID
        let host: String
        let priority: SourceRequestPriority
        let enqueued: ContinuousClock.Instant
        let continuation: CheckedContinuation<Void, any Error>
        let deadlineTask: Task<Void, Never>?
    }

    init(globalLimit: Int, perHostLimit: Int, agingDelay: Duration = .seconds(15), caseInsensitiveKeys: Bool = true) {
        self.globalLimit = max(1, globalLimit)
        self.perHostLimit = max(1, perHostLimit)
        self.agingDelay = agingDelay
        self.caseInsensitiveKeys = caseInsensitiveKeys
    }

    var pendingCount: Int { queue.count }
    var activeCount: Int { active.count }

    func withPermit<T: Sendable>(host: String, priority: SourceRequestPriority = SourceRequestPriority.current,
                                queueTimeout: Duration? = nil,
                                operation: @Sendable () async throws -> T) async throws -> T {
        let id = UUID()
        try await acquire(id: id, host: caseInsensitiveKeys ? host.lowercased() : host,
                          priority: priority, queueTimeout: queueTimeout)
        do {
            try Task.checkCancellation()
            let value = try await operation()
            release(id: id)
            return value
        } catch {
            release(id: id)
            throw error
        }
    }

    private func acquire(id: UUID, host: String, priority: SourceRequestPriority, queueTimeout: Duration?) async throws {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled { continuation.resume(throwing: CancellationError()); return }
                // release() exhausts all eligible waiters before returning. Any
                // remaining queue entries are blocked, so a free slot is ours.
                if active.count < globalLimit, activeByHost[host, default: 0] < perHostLimit {
                    reserve(id, host: host)
                    continuation.resume()
                    return
                }
                let deadlineTask = queueTimeout.map { duration in
                    Task {
                        do { try await Task.sleep(for: duration) } catch { return }
                        expire(id: id)
                    }
                }
                queue.append(Waiter(id: id, host: host, priority: priority, enqueued: .now,
                                    continuation: continuation, deadlineTask: deadlineTask))
            }
        } onCancel: {
            Task { await self.cancel(id: id) }
        }
    }

    private func cancel(id: UUID) {
        guard let index = queue.firstIndex(where: { $0.id == id }) else { return }
        let waiter = queue.remove(at: index)
        waiter.deadlineTask?.cancel()
        waiter.continuation.resume(throwing: CancellationError())
    }

    private func expire(id: UUID) {
        guard let index = queue.firstIndex(where: { $0.id == id }) else { return }
        queue.remove(at: index).continuation.resume(throwing: AdmissionFailure.timedOut)
    }

    private func reserve(_ id: UUID, host: String) {
        active[id] = host
        activeByHost[host, default: 0] += 1
    }

    private func release(id: UUID) {
        guard let host = active.removeValue(forKey: id) else { return }
        if activeByHost[host] == 1 {
            activeByHost[host] = nil
        } else {
            activeByHost[host, default: 0] -= 1
        }
        admit()
    }

    private func admit() {
        while active.count < globalLimit, let index = nextEligibleIndex() {
            let next = queue.remove(at: index)
            next.deadlineTask?.cancel()
            reserve(next.id, host: next.host)
            next.continuation.resume()
        }
    }

    private func nextEligibleIndex() -> Int? {
        let now = ContinuousClock.now
        var first: Int?
        for index in queue.indices {
            let waiter = queue[index]
            guard activeByHost[waiter.host, default: 0] < perHostLimit else { continue }
            // FIFO enqueue times mean no later entry can be older. An eligible
            // aged request therefore wins before any younger foreground work.
            if waiter.enqueued.duration(to: now) >= agingDelay || waiter.priority == .foreground {
                return index
            }
            if first == nil { first = index }
        }
        return first
    }
}

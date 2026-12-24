import AppKit
import Darwin

struct AppActivity: Identifiable, Sendable {
    let id: pid_t
    let name: String
    var processes = 0
    var memory: UInt64 = 0
    var cpu: Double?
    var watts: Double?

    enum Order: String, CaseIterable {
        case cpu = "CPU", memory = "Memory", energy = "Energy"
    }
}

/// Lives for one open list. No command lines, arguments, documents or window
/// titles are read. Use executable containment instead of matching names or
/// blindly attributing everything launched from a terminal to that terminal.
actor AppActivitySampler {
    struct Root: Sendable, Equatable {
        let pid: pid_t
        let name: String
        let prefix: String?

        @MainActor static func running() -> [Self] {
            NSWorkspace.shared.runningApplications.compactMap { app in
                guard app.activationPolicy == .regular, !app.isTerminated,
                      app.processIdentifier > 0, let name = app.localizedName else { return nil }
                let url = app.bundleURL
                let prefix = url?.pathExtension == "app" ? url.map { $0.path + "/Contents/" } : nil
                return Self(pid: app.processIdentifier, name: name, prefix: prefix)
            }.sorted { $0.pid < $1.pid }
        }
    }

    private struct Counter {
        let owner: pid_t
        let started: UInt64
        let ticks: UInt64
        let energy: UInt64
        let time: UInt64
    }

    private var previous: [pid_t: Counter] = [:]
    private var roots: [Root] = []
    private var owners: [pid_t: pid_t] = [:]
    private var nextScan = ContinuousClock.now
    private var sampledAt: ContinuousClock.Instant?
    private var resourceVersion = RUSAGE_INFO_V6

    func read(_ apps: [Root]) -> [AppActivity] {
        let now = ContinuousClock.now
        if let sampledAt, now - sampledAt >= .seconds(12) { previous = [:]; nextScan = now }
        if now >= nextScan || apps != roots {
            roots = apps
            owners = Self.group(apps)
            nextScan = now + .seconds(5)
        }
        var current = [pid_t: Counter]()
        var groups = Dictionary(uniqueKeysWithValues: apps.map { ($0.pid, AppActivity(id: $0.pid, name: $0.name)) })
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        let nanoseconds = Double(info.numer) / Double(max(1, info.denom))
        for (pid, owner) in owners {
            if Task.isCancelled { return [] }
            var usage = rusage_info_v6()
            let status = withUnsafeMutablePointer(to: &usage) { ptr in
                ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    let result = proc_pid_rusage(pid, resourceVersion, $0)
                    guard result != 0, resourceVersion == RUSAGE_INFO_V6,
                          errno == EINVAL || errno == ENOTSUP else { return result }
                    // Older kernels can still fill the common V4 prefix.
                    // No energy estimate is produced without the V6 fields.
                    resourceVersion = RUSAGE_INFO_V4
                    return proc_pid_rusage(pid, resourceVersion, $0)
                }
            }
            guard status == 0, var group = groups[owner] else { continue }
            let sample = Counter(owner: owner, started: usage.ri_proc_start_abstime,
                                 ticks: usage.ri_user_time &+ usage.ri_system_time,
                                 energy: resourceVersion == RUSAGE_INFO_V6 ? usage.ri_energy_nj : 0, time: mach_absolute_time())
            let old = previous[pid]
            if let old, old.started != sample.started {
                nextScan = now
                continue
            }
            current[pid] = sample
            group.processes += 1
            group.memory += usage.ri_phys_footprint
            if let old, old.owner == owner, old.time < sample.time, old.ticks <= sample.ticks {
                let elapsed = Double(sample.time - old.time)
                group.cpu = (group.cpu ?? 0) + Double(sample.ticks - old.ticks) / elapsed
                // A permanently zero counter is common on unsupported hardware.
                // This is CPU energy only, not a share of system or GPU power.
                if sample.energy > 0, old.energy > 0, sample.energy >= old.energy, nanoseconds > 0 {
                    group.watts = (group.watts ?? 0) + Double(sample.energy - old.energy) / (elapsed * nanoseconds)
                }
            }
            groups[owner] = group
        }
        sampledAt = now
        previous = current
        return groups.values.filter { $0.processes > 0 }
    }

    private static func group(_ apps: [Root]) -> [pid_t: pid_t] {
        var result = Dictionary(uniqueKeysWithValues: apps.map { ($0.pid, $0.pid) })
        let bundles = apps.compactMap { app in app.prefix.map { ($0, app.pid) } }
            .sorted { $0.0.count > $1.0.count }
        guard !bundles.isEmpty else { return result }
        let bytes = proc_listpids(UInt32(PROC_UID_ONLY), getuid(), nil, 0)
        guard (1...4_194_304).contains(bytes) else { return result }
        let stride = MemoryLayout<pid_t>.stride
        var pids = [pid_t](repeating: 0, count: Int(bytes) / stride + 32)
        let size = pids.withUnsafeMutableBytes {
            proc_listpids(UInt32(PROC_UID_ONLY), getuid(), $0.baseAddress, Int32($0.count))
        }
        guard size > 0 else { return result }
        var buffer = [UInt8](repeating: 0, count: Int(MAXPATHLEN) * 4)
        for pid in pids.prefix(Int(size) / stride) where pid > 0 && result[pid] == nil {
            guard !Task.isCancelled else { break }
            let length = buffer.withUnsafeMutableBytes { proc_pidpath(pid, $0.baseAddress, UInt32($0.count)) }
            guard length > 0 else { continue }
            let path = String(decoding: buffer.prefix(Int(length)), as: UTF8.self)
            if let root = bundles.first(where: { path.hasPrefix($0.0) }) { result[pid] = root.1 }
        }
        return result
    }
}

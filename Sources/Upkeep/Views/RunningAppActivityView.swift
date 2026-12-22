import AppKit
import SwiftUI

/// Only created while the user has expanded Running apps. Read the main
/// process of regular apps, never arguments, open files or window titles.
struct RunningAppActivityView: View {
    let interval: Int?
    @Binding var sortByMemory: Bool
    @UpkeepState private var apps: [AppActivity]?
    @UpkeepState private var openFailed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Picker("Sort apps by", selection: $sortByMemory) {
                    Text("CPU").tag(false)
                    Text("Memory").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 150)
                Spacer()
                Button("Activity Monitor", systemImage: "arrow.up.forward.app") {
                    let url = URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app")
                    openFailed = !NSWorkspace.shared.open(url)
                }
            }
            if openFailed { Text("Couldn’t open Activity Monitor.").foregroundStyle(.secondary) }
            if let apps, !sortByMemory, !apps.isEmpty, apps.allSatisfy({ $0.cpu == nil }) {
                Text(interval == nil ? "Sampling paused" : "Measuring CPU use…").foregroundStyle(.secondary)
            } else if let apps, !apps.isEmpty {
                Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 8) {
                    GridRow {
                        Text("App").frame(maxWidth: .infinity, alignment: .leading)
                        Text("CPU").gridColumnAlignment(.trailing)
                        Text("Resident memory").gridColumnAlignment(.trailing)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    ForEach(topApps(apps)) { app in
                        GridRow {
                            Text(app.name).lineLimit(1).truncationMode(.middle).help(app.name)
                            Text(app.cpu?.formatted(.percent.precision(.fractionLength(1))) ?? "—")
                            Text(MacReading.ram(app.memory))
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .monospacedDigit()
                Text("Up to five apps, using each app’s main process only. 100% CPU means one full core.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text(interval == nil ? "Sampling paused" : apps == nil ? "Reading apps…" : "No app readings available")
                    .foregroundStyle(.secondary)
            }
        }
        // Keep the disclosure in place while waiting for the second CPU sample.
        .frame(minHeight: interval == nil && apps == nil ? 0 : 190, alignment: .top)
        .task(id: interval) {
            guard let interval else { return }
            var previous: [pid_t: AppActivity] = [:]
            while !Task.isCancelled {
                let running = NSWorkspace.shared.runningApplications.compactMap { app -> (pid_t, String)? in
                    guard app.activationPolicy == .regular, !app.isTerminated,
                          app.processIdentifier > 0, let name = app.localizedName else { return nil }
                    return (app.processIdentifier, name)
                }
                let next = await AppActivity.read(running, previous: previous)
                guard !Task.isCancelled else { return }
                let delay = previous.isEmpty ? 1 : interval
                previous = next
                apps = Array(next.values)
                do { try await Task.sleep(for: .seconds(delay), tolerance: .milliseconds(100)) }
                catch { return }
            }
        }
    }

    private func topApps(_ apps: [AppActivity]) -> ArraySlice<AppActivity> {
        apps.filter { sortByMemory || $0.cpu != nil }.sorted { lhs, rhs in
            if sortByMemory, lhs.memory != rhs.memory { return lhs.memory > rhs.memory }
            if !sortByMemory, lhs.cpu != rhs.cpu { return (lhs.cpu ?? -1) > (rhs.cpu ?? -1) }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }.prefix(5)
    }
}

private struct AppActivity: Identifiable, Sendable {
    let id: pid_t
    let name: String
    let memory: UInt64
    let cpu: Double?
    let started: UInt64
    let ticks: UInt64
    let time: UInt64
    let date: Date

    @concurrent
    static func read(_ running: [(pid_t, String)], previous: [pid_t: Self]) async -> [pid_t: Self] {
        var result: [pid_t: Self] = [:]
        let date = Date()
        let size = Int32(MemoryLayout<proc_taskallinfo>.size)
        for (pid, name) in running {
            var info = proc_taskallinfo()
            guard proc_pidinfo(pid, PROC_PIDTASKALLINFO, 0, &info, size) == size else { continue }
            let started = info.pbsd.pbi_start_tvsec * 1_000_000 + info.pbsd.pbi_start_tvusec
            // Both task counters and mach_absolute_time use Mach time units.
            let ticks = info.ptinfo.pti_total_user + info.ptinfo.pti_total_system
            let time = mach_absolute_time()
            var cpu: Double?
            if let old = previous[pid], old.started == started, old.ticks <= ticks, old.time < time,
               date.timeIntervalSince(old.date) < 12 {
                cpu = Double(ticks - old.ticks) / Double(time - old.time)
            }
            result[pid] = Self(id: pid, name: name, memory: info.ptinfo.pti_resident_size, cpu: cpu,
                               started: started, ticks: ticks, time: time, date: date)
        }
        return result
    }
}

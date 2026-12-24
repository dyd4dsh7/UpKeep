import Foundation
import Observation

/// Owned by one discovery pass. Refresh replaces the whole snapshot so a
/// returning size measurement can never populate another app inventory.
@MainActor
@Observable
final class UninstallerInventory {
    let apps: [InstalledApp]
    let newest: [InstalledApp]
    let protectedIDs: Set<String>
    private(set) var largest: [InstalledApp]?
    private(set) var sizes = [String: Measurement]()

    /// An estimate belongs to one bundle in one parent. It is never part of
    /// the immutable removal request or evidence that removal is safe.
    enum Measurement: Sendable {
        case unavailable
        case measured(Int64, FileIdentity, FileIdentity)

        var bytes: Int64? {
            guard case let .measured(value, _, _) = self else { return nil }
            return value
        }

        func bytes(for review: UninstallReview) -> Int64? {
            guard case let .measured(value, app, parent) = self,
                  app == review.identity, parent == review.parent else { return nil }
            return value
        }

        /// Measure just the bundle, never its link destinations or mounted volumes.
        @concurrent
        static func read(_ url: URL, matching review: UninstallReview? = nil) async -> Self {
            guard !Task.isCancelled, let original = try? CleanerScan.appIdentity(at: url),
                  review.map({ ($0.identity, $0.parent) == original }) ?? true,
                  let result = try? await CommandRunner.run(URL(fileURLWithPath: "/usr/bin/du"),
                      ["-skPx", url.path], environment: ["LC_ALL": "C"], timeout: 60, maximumOutputBytes: 32_768),
                  result.status == 0, !Task.isCancelled, let current = try? CleanerScan.appIdentity(at: url),
                  original == current, let tab = result.stdout.firstIndex(of: 9),
                  let kibibytes = Int64(String(decoding: result.stdout[..<tab], as: UTF8.self)),
                  kibibytes >= 0, kibibytes <= Int64.max / 1_024 else { return .unavailable }
            return .measured(kibibytes * 1_024, original.0, original.1)
        }
    }

    private init(_ apps: [InstalledApp], newest: [InstalledApp], protectedIDs: Set<String>) {
        self.apps = apps
        self.newest = newest
        self.protectedIDs = protectedIDs
    }

    @concurrent
    static func load(_ discovery: any ApplicationDiscovering) async -> UninstallerInventory? {
        let discovered = await discovery.discover()
        guard !Task.isCancelled else { return nil }
        let apps = discovered.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.url.path < $1.url.path : order == .orderedAscending
        }
        var protectedIDs = Set<String>()
        for app in apps {
            guard !Task.isCancelled else { return nil }
            if !CleanerScan.canUninstall(app.url) { protectedIDs.insert(app.id) }
        }
        let newest = apps.sorted { ($0.installedAt ?? .distantPast) > ($1.installedAt ?? .distantPast) }
        return await UninstallerInventory(apps, newest: newest, protectedIDs: protectedIDs)
    }

    /// A completed review can save a later size walk in this same list.
    /// Leave failed or cancelled reads eligible for another attempt.
    func remember(_ size: Measurement, for review: UninstallReview) {
        guard size.bytes(for: review) != nil, sizes[review.app.id] == nil else { return }
        sizes[review.app.id] = size
    }

    /// Keep the current order while measuring. Limit redraws for small apps
    /// and leave completed measurements available when the user presses Stop.
    func measure() async {
        guard largest == nil, !Task.isCancelled else { return }
        let remaining = apps.filter { sizes[$0.id] == nil }
        await withTaskGroup(of: (String, Measurement).self) { group in
            var pending = remaining.makeIterator()
            var batch = [String: Measurement]()
            // Stop can arrive between UI updates. Keep the completed entries
            // without letting an old task overwrite a newer measurement.
            defer {
                if !batch.isEmpty { sizes.merge(batch) { current, _ in current } }
            }
            var nextUpdate = ContinuousClock.now
            let workers = ProcessInfo.processInfo.isLowPowerModeEnabled ? 1 : 2
            for _ in 0..<workers {
                guard let app = pending.next() else { break }
                group.addTask { (app.id, await Measurement.read(app.url)) }
            }
            for await (id, size) in group {
                guard !Task.isCancelled else { return }
                batch[id] = size
                if ContinuousClock.now >= nextUpdate {
                    sizes.merge(batch) { _, new in new }
                    batch.removeAll(keepingCapacity: true)
                    nextUpdate = .now + .milliseconds(120)
                }
                if let app = pending.next() {
                    group.addTask { (app.id, await Measurement.read(app.url)) }
                }
            }
        }
        guard !Task.isCancelled, sizes.count == apps.count else { return }
        let measured = sizes
        largest = apps.sorted { (measured[$0.id]?.bytes ?? -1) > (measured[$1.id]?.bytes ?? -1) }
    }
}

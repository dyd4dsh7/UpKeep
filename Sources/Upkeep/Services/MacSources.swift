import Darwin
import Foundation
import SystemConfiguration

/// Reads only interface metadata and mounted volume capacities. It never
/// enumerates the files on a drive or contacts an external service.
enum MacSources {
    static func primaryInterface() -> String? {
        for family in ["IPv4", "IPv6"] {
            if let details = SCDynamicStoreCopyValue(nil, "State:/Network/Global/\(family)" as CFString) as? [String: Any],
               let name = details["PrimaryInterface"] as? String, !name.isEmpty { return name }
        }
        return nil
    }

    static func interfaces() -> [MacReading.Connection] {
        guard let interfaces = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] else { return [] }
        var names = Set<String>()
        return interfaces.compactMap { interface -> MacReading.Connection? in
            guard let id = SCNetworkInterfaceGetBSDName(interface) as String?, id.hasPrefix("en"),
                  UInt(id.dropFirst(2)) != nil, names.insert(id).inserted else { return nil }
            let name = SCNetworkInterfaceGetLocalizedDisplayName(interface) as String? ?? id
            return .init(id: id, name: name)
        }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    static func capacity(_ url: URL, includeEstimate: Bool) -> MacReading.Storage? {
        var keys: Set<URLResourceKey> = [.volumeAvailableCapacityKey, .volumeTotalCapacityKey]
        if includeEstimate { keys.insert(.volumeAvailableCapacityForImportantUsageKey) }
        guard let values = try? url.resourceValues(forKeys: keys), let total = values.volumeTotalCapacity, total > 0,
              let free = values.volumeAvailableCapacity, (0...total).contains(free) else { return nil }
        var result = MacReading.Storage(available: free, total: total)
        if let estimate = values.volumeAvailableCapacityForImportantUsage, estimate >= free, estimate <= total {
            result.reclaimable = Int(estimate) - free
        }
        return result
    }

    static func drives(only selected: String? = nil, estimates: Bool = true) -> [MacReading.Drive] {
        var entries: UnsafeMutablePointer<statfs>?
        let count = getmntinfo_r_np(&entries, MNT_NOWAIT)
        guard count > 0, let entries else { return [] }
        defer { free(entries) }
        var seen = Set<String>()
        var drives: [MacReading.Drive] = []
        for var mount in UnsafeBufferPointer(start: entries, count: Int(count)) {
            // APFS maintenance volumes (including Recovery) can be
            // mounted in /Volumes but are explicitly marked non-browsable.
            guard mount.f_flags & UInt32(MNT_LOCAL) != 0,
                  mount.f_flags & UInt32(MNT_DONTBROWSE | MNT_AUTOMOUNTED) == 0 else { continue }
            let path = withUnsafeBytes(of: &mount.f_mntonname) { bytes in
                String(decoding: bytes.prefix(while: { $0 != 0 }), as: UTF8.self)
            }
            guard path.hasPrefix("/Volumes/"), !path.dropFirst(9).contains("/") else { continue }
            let url = URL(fileURLWithPath: path, isDirectory: true)
            guard let metadata = try? url.resourceValues(forKeys: [.volumeUUIDStringKey, .volumeNameKey, .volumeIsLocalKey, .isHiddenKey]),
                  metadata.volumeIsLocal == true, metadata.isHidden != true,
                  let id = metadata.volumeUUIDString, !id.isEmpty, selected == nil || id == selected,
                  seen.insert(id).inserted, let capacity = capacity(url, includeEstimate: estimates) else { continue }
            drives.append(.init(id: id, name: metadata.volumeName ?? url.lastPathComponent, capacity: capacity))
            if selected != nil { break }
        }
        return drives.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    @concurrent
    static func choices() async -> ([MacReading.Connection], [MacReading.Drive]) {
        (interfaces(), drives(estimates: false))
    }
}

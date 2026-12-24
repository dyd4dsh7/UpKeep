import Darwin
import Foundation
import IOKit

/// Tick arrays use logical processor IDs. Physical IDs can have holes, and
/// core order varies by chip. Trust a mapping only if every ID is accounted for.
enum MacTopology {
    static let groups = coreGroups()

    private static func coreGroups() -> [MacReading.CoreGroup] {
        func count(_ key: String) -> Int {
            var n: Int32 = 0
            var length = MemoryLayout.size(ofValue: n)
            return sysctlbyname(key, &n, &length, nil, 0) == 0 ? Int(n) : 0
        }
        let levels = count("hw.nperflevels")
        guard (2...8).contains(levels) else { return [] }
        let cpus = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/cpus")
        guard cpus != 0 else { return [] }
        defer { IOObjectRelease(cpus) }
        var children: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(cpus, "IODeviceTree", &children) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(children) }
        var ids = Set<Int>()
        var clusters: [String: [Int]] = [:]
        while case let child = IOIteratorNext(children), child != 0 {
            defer { IOObjectRelease(child) }
            guard let index = MacHardware.property("logical-cpu-id", of: child) as? Int,
                  let data = MacHardware.property("cluster-type", of: child) as? Data,
                  let first = data.first, (65...90).contains(first), ids.insert(index).inserted else { continue }
            clusters[String(UnicodeScalar(first)), default: []].append(index)
        }
        let logical = count("hw.logicalcpu")
        guard (1...4096).contains(logical), clusters.count == levels, ids == Set(0..<logical) else { return [] }
        var result: [MacReading.CoreGroup] = []
        for index in 0..<levels {
            let prefix = "hw.perflevel\(index)"
            let cores = count(prefix + ".logicalcpu")
            var buffer = [UInt8](repeating: 0, count: 64)
            var length = buffer.count
            guard sysctlbyname(prefix + ".name", &buffer, &length, nil, 0) == 0 else { return [] }
            let name = String(decoding: buffer.prefix(while: { $0 != 0 }), as: UTF8.self)
            guard !name.isEmpty, !result.contains(where: { $0.name == name }) else { return [] }
            let candidates = clusters.filter { $0.value.count == cores }
            let key: String
            if candidates.count == 1, let only = candidates.keys.first { key = only }
            else if name == "Efficiency" { key = "E" }
            else if name == "Super" { key = "P" }
            else if name == "Performance" { key = candidates["M"] != nil ? "M" : "P" }
            else { return [] }
            guard let indices = candidates[key] else { return [] }
            result.append(.init(name: name, indices: indices.sorted()))
            clusters[key] = nil
        }
        return result
    }

    /// Read published HID properties only. No device discovery, pairing,
    /// address lookup or System Information Bluetooth report is involved.
    static func accessories() -> [MacReading.Accessory] {
        var entries: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOHIDEventService"),
                                           &entries) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(entries) }
        var batteries = [MacReading.Accessory]()
        while case let item = IOIteratorNext(entries), item != 0 {
            defer { IOObjectRelease(item) }
            guard let value = MacHardware.property("BatteryPercent", of: item) as? Int, (0...100).contains(value),
                  let transport = MacHardware.property("Transport", of: item) as? String,
                  transport.lowercased().contains("bluetooth") else { continue }
            var id: UInt64 = 0
            guard IORegistryEntryGetRegistryEntryID(item, &id) == KERN_SUCCESS else { continue }
            let product = MacHardware.property("Product", of: item) as? String
            let title = product?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            batteries.append(.init(id: id, name: title.isEmpty ? "Bluetooth accessory" : String(title.prefix(60)),
                                   fraction: Double(value) / 100))
        }
        return batteries.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

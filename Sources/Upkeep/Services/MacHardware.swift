import Foundation
import IOKit

/// Read the relevant counters without capturing device identifiers, app names
/// or the (much larger) registry trees. Driver support varies by Mac and OS.
enum MacHardware {
    static func property(_ key: String, of service: io_service_t) -> AnyObject? {
        IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    static func graphics() -> [MacReading.Graphics] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS
        else { return [] }
        defer { IOObjectRelease(iterator) }
        var devices: [MacReading.Graphics] = []
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            var id: UInt64 = 0
            guard IORegistryEntryGetRegistryEntryID(service, &id) == KERN_SUCCESS,
                  let stats = property("PerformanceStatistics", of: service) as? [String: Any] else { continue }
            func fraction(_ key: String) -> Double? {
                guard let value = (stats[key] as? NSNumber)?.doubleValue, (0...100).contains(value) else { return nil }
                return value / 100
            }
            guard let load = fraction("Device Utilization %") ?? fraction("GPU Activity(%)") else { continue }
            let driver = (property("IOClass", of: service) as? String ?? "").lowercased()
            let vendor = driver.hasPrefix("agx") ? "Apple GPU" : driver.contains("intel") ? "Intel GPU"
                : driver.contains("amd") ? "AMD GPU" : "GPU \(devices.count + 1)"
            let model = stats["model"] as? String
            let name = model.flatMap { $0.isEmpty || $0.count > 60 ? nil : $0 } ?? vendor
            devices.append(.init(id: id, name: name, load: load, renderer: fraction("Renderer Utilization %"),
                                 tiler: fraction("Tiler Utilization %"), sharedBytes: stats["In use system memory"] as? UInt64))
        }
        return devices
    }

    /// Adapter input, battery charging and whole-system load are different
    /// quantities. Never label an adapter's rated wattage as consumption.
    static func enrich(_ power: inout MacReading.Power, battery: Bool) {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return }
        defer { IOObjectRelease(service) }
        func number(_ key: String) -> Double? { (property(key, of: service) as? NSNumber)?.doubleValue }
        if battery {
            if let count = number("CycleCount"), (0..<100_000).contains(count) { power.cycles = Int(count) }
            // Recent notebooks group raw capacities in BatteryData. The
            // top-level MaxCapacity can instead be the percentage scale (100).
            let data = property("BatteryData", of: service) as? [String: Any]
            func capacity(_ key: String) -> Double? { (data?[key] as? NSNumber)?.doubleValue ?? number(key) }
            if let design = capacity("DesignCapacity"),
               let full = capacity("AppleRawMaxCapacity") ?? capacity("NominalChargeCapacity"),
               design > 0, (0.1...1.2).contains(full / design) {
                power.capacityFraction = min(1, full / design)
            }
        }
        if let data = property("PowerTelemetryData", of: service) as? [String: Any] {
            func watts(_ key: String) -> Double? {
                guard let value = (data[key] as? NSNumber)?.doubleValue, value > 0, value < 2_000_000 else { return nil }
                return value / 1_000
            }
            power.systemWatts = watts("SystemLoad")
            if property("ExternalConnected", of: service) as? Bool == true { power.adapterWatts = watts("SystemPowerIn") }
        }
        if let voltage = number("Voltage"), (1_000...40_000).contains(voltage),
           let current = (property("Amperage", of: service) ?? property("InstantAmperage", of: service)) as? NSNumber {
            // The registry may expose negative mA as an unsigned bit pattern.
            let amps = Double(current.int64Value) / 1_000
            let flow = amps * voltage / 1_000
            if power.charge != nil, abs(amps) < 50, abs(flow) < 500 {
                power.batteryWatts = flow
                if power.systemWatts == nil, power.onBattery, flow < 0 { power.systemWatts = -flow }
            }
        }
    }
}

/// Some Macs omit the condition from IOPowerSources and normalize their
/// capacities. Ask System Information for its own health summary infrequently,
/// outside the sampling loop. Discard everything but these three fields.
struct MacBatteryHealth: Sendable {
    let condition: String?
    let maximumCapacity: Double?
    let cycles: Int?

    @concurrent
    static func load() async -> Self? {
        let response = try? await OperationCommandLogContext.$current.withValue(nil) {
            let profiler = URL(fileURLWithPath: "/usr/sbin/system_profiler")
            var executable = profiler
            var arguments = ["SPPowerDataType", "-json", "-detailLevel", "mini"]
            #if arch(x86_64)
            // The translated power report can omit condition and maximum
            // capacity even when this Mac's native report includes both.
            if AppArchitectureInspector.isAppleSilicon {
                executable = URL(fileURLWithPath: "/usr/bin/arch")
                arguments.insert(contentsOf: ["-arm64", profiler.path], at: 0)
            }
            #endif
            return try await CommandRunner.run(executable, arguments, timeout: 5, maximumOutputBytes: 256 * 1024,
                                               admissionKey: CommandRunner.executableAdmissionKey(profiler), admissionTimeout: 1)
        }
        guard let response, response.status == 0,
              let data = try? JSONSerialization.jsonObject(with: response.stdout) as? [String: Any],
              let sections = data["SPPowerDataType"] as? [[String: Any]],
              let info = sections.compactMap({ $0["sppower_battery_health_info"] as? [String: Any] }).first
        else { return nil }
        let condition = info["sppower_battery_health"] as? String
        let maximum = info["sppower_battery_health_maximum_capacity"] as? String
        let percent = maximum.flatMap { Double($0.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "%")))) }
        let cycles = info["sppower_battery_cycle_count"] as? Int
        return Self(condition: condition == "Good" ? "Normal" : condition,
                    maximumCapacity: percent.flatMap { (1...100).contains($0) ? $0 / 100 : nil },
                    cycles: cycles.flatMap { (0..<100_000).contains($0) ? $0 : nil })
    }
}

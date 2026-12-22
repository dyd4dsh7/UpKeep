import Darwin
import Foundation
import IOKit
import IOKit.ps

/// The sampler is owned by one monitoring session. Never compare counters
/// across a pause, a long sleep, or a change of devices.
actor MacSampler {
    private var lastTime: ContinuousClock.Instant?
    private var cpuTicks: [UInt32]?
    private var networkCounters: [UInt64: Transfer]?
    private var diskCounters: [UInt64: Transfer]?

    func read(only metric: MenuBarMetric? = nil) -> MacReading {
        let now = ContinuousClock.now
        let interval = lastTime.map { $0.duration(to: now) / .seconds(1) }
        lastTime = now
        let startsInterval = interval.map { $0 > 12 } ?? true
        if startsInterval {
            cpuTicks = nil
            networkCounters = nil
            diskCounters = nil
        }

        var reading = MacReading(date: Date(), startsInterval: startsInterval)
        if metric == nil || metric == .cpu {
            let ticks = Self.processorTicks()
            reading.cpu = Self.cpuUsage(from: cpuTicks, to: ticks)
            cpuTicks = ticks
        }
        if metric == nil || metric == .memory {
            reading.memory = Self.memory()
        }
        if metric == nil || metric == .network {
            let counters = Self.network()
            reading.network = Self.rates(from: networkCounters, to: counters, interval: interval)
            networkCounters = counters
        }
        if metric == nil || metric == .disk {
            let counters = Self.disks()
            reading.disk = Self.rates(from: diskCounters, to: counters, interval: interval)
            diskCounters = counters
        }
        if metric == nil {
            reading.storage = Self.storage()
            reading.power = Self.power()
        }
        return reading
    }

    private static func processorTicks() -> [UInt32]? {
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        var cores: natural_t = 0
        var buffer: processor_info_array_t?
        var count: mach_msg_type_number_t = 0
        guard host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &cores, &buffer, &count) == KERN_SUCCESS,
              let buffer else { return nil }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: buffer),
                          vm_size_t(count) * vm_size_t(MemoryLayout<integer_t>.stride))
        }
        guard cores > 0, Int(count) == Int(cores) * Int(CPU_STATE_MAX) else { return nil }
        return UnsafeBufferPointer(start: buffer, count: Int(count)).map(UInt32.init(bitPattern:))
    }

    private static func cpuUsage(from before: [UInt32]?, to after: [UInt32]?) -> MacReading.CPU? {
        guard let before, let after, before.count == after.count else { return nil }
        var user = 0.0, system = 0.0, total = 0.0
        var cores: [Double?] = []
        for offset in stride(from: 0, to: after.count, by: Int(CPU_STATE_MAX)) {
            // Mach reports wrapping 32-bit tick counters for each CPU state.
            func ticks(_ state: Int32) -> Double {
                let index = offset + Int(state)
                return Double(after[index] &- before[index])
            }
            let u = ticks(CPU_STATE_USER) + ticks(CPU_STATE_NICE)
            let s = ticks(CPU_STATE_SYSTEM)
            let all = u + s + ticks(CPU_STATE_IDLE)
            cores.append(all > 0 ? (u + s) / all : nil)
            user += u
            system += s
            total += all
        }
        guard total > 0 else { return nil }
        return MacReading.CPU(user: user / total, system: system / total, cores: cores)
    }

    private static func memory() -> MacReading.Memory? {
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        var stats = vm_statistics64_data_t()
        let words = MemoryLayout.size(ofValue: stats) / MemoryLayout<integer_t>.size
        var count = mach_msg_type_number_t(words)
        let status = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: words) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        let total = ProcessInfo.processInfo.physicalMemory
        guard status == KERN_SUCCESS, total > 0 else { return nil }
        let page = UInt64(getpagesize())
        // Count all physical memory except free pages and reusable caches.
        // The kernel includes speculative file pages in both free and
        // file-backed counts. Subtract them from the free count only once.
        let free = UInt64(stats.free_count - min(stats.free_count, stats.speculative_count)) * page
        let cached = (UInt64(stats.external_page_count) + UInt64(stats.purgeable_count)) * page
        guard free + cached <= total else { return nil }
        let compressed = UInt64(stats.compressor_page_count) * page
        let wired = UInt64(stats.wire_count) * page
        let used = total - free - cached
        var swap = xsw_usage()
        var size = MemoryLayout.size(ofValue: swap)
        let swapRead = sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0
        return MacReading.Memory(used: used, total: total, cached: cached, wired: wired,
                                 compressed: compressed, swap: swapRead ? swap.xsu_used : nil,
                                 pressure: memoryPressure())
    }

    private static func memoryPressure() -> String? {
        var value: UInt32 = 0
        var size = MemoryLayout.size(ofValue: value)
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &value, &size, nil, 0) == 0 else { return nil }
        // The sysctl returns Dispatch pressure flags, not the kernel's internal levels.
        switch DispatchSource.MemoryPressureEvent(rawValue: UInt(value)) {
        case .normal: return "Normal"
        case .warning: return "Elevated"
        case .critical: return "Critical"
        default: return nil
        }
    }

    private struct Transfer {
        let incoming: UInt64
        let outgoing: UInt64
    }

    private static func rates(from before: [UInt64: Transfer]?, to after: [UInt64: Transfer]?,
                              interval: TimeInterval?) -> MacReading.Rates? {
        guard let before, let after, let interval, interval > 0 else { return nil }
        var incoming = 0.0, outgoing = 0.0
        var matched = false
        for (id, new) in after {
            guard let old = before[id], new.incoming >= old.incoming, new.outgoing >= old.outgoing else { continue }
            matched = true
            incoming += Double(new.incoming - old.incoming)
            outgoing += Double(new.outgoing - old.outgoing)
        }
        guard matched else { return nil }
        return MacReading.Rates(incoming: incoming / interval, outgoing: outgoing / interval)
    }

    /// NET_RT_IFLIST2 has 64-bit byte counters. Only en interfaces are
    /// counted so loopback, VPN tunnels and bridges don't count traffic twice.
    private static func network() -> [UInt64: Transfer]? {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        let count = u_int(mib.count)
        var size = 0
        guard sysctl(&mib, count, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var data = Data(count: size)
        guard data.withUnsafeMutableBytes({ sysctl(&mib, count, $0.baseAddress, &size, nil, 0) }) == 0,
              size <= data.count else { return nil }
        return data.withUnsafeBytes { bytes in
            var result: [UInt64: Transfer] = [:]
            var offset = 0
            while offset + 4 <= size {
                let length = Int(bytes.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
                guard length >= 4, length <= size - offset else { return nil }
                defer { offset += length }
                guard bytes[offset + 3] == RTM_IFINFO2, length >= MemoryLayout<if_msghdr2>.size else { continue }
                let header = bytes.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                guard header.ifm_flags & IFF_UP != 0 else { continue }
                var name = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
                let interface = name.withUnsafeMutableBufferPointer { buffer in
                    if_indextoname(UInt32(header.ifm_index), buffer.baseAddress).map { String(cString: $0) }
                }
                guard let interface, interface.hasPrefix("en"), UInt(interface.dropFirst(2)) != nil else { continue }
                result[UInt64(header.ifm_index)] = Transfer(incoming: header.ifm_data.ifi_ibytes,
                                                            outgoing: header.ifm_data.ifi_obytes)
            }
            return result
        }
    }

    private static func disks() -> [UInt64: Transfer]? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"),
                                           &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var result: [UInt64: Transfer] = [:]
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            var id: UInt64 = 0
            guard IORegistryEntryGetRegistryEntryID(service, &id) == KERN_SUCCESS,
                  let stats = IORegistryEntryCreateCFProperty(service, "Statistics" as CFString, nil, 0)?
                    .takeRetainedValue() as? [String: Any],
                  let read = stats["Bytes (Read)"] as? UInt64,
                  let written = stats["Bytes (Write)"] as? UInt64 else { continue }
            result[id] = Transfer(incoming: read, outgoing: written)
        }
        return result.isEmpty ? nil : result
    }

    static func storage() -> MacReading.Storage? {
        let url = URL(fileURLWithPath: "/")
        guard let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityKey, .volumeTotalCapacityKey]),
              let total = values.volumeTotalCapacity, total > 0,
              let available = values.volumeAvailableCapacity, (0...total).contains(available) else { return nil }
        return MacReading.Storage(available: available, total: total)
    }

    private static func power() -> MacReading.Power {
        var charge: Double?
        var charging = false
        var source: String?
        if let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() {
            source = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String?
            if let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] {
                for device in sources {
                    guard let details = IOPSGetPowerSourceDescription(info, device)?.takeUnretainedValue() as? [String: Any],
                          details[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                          details[kIOPSIsPresentKey] as? Bool != false,
                          let current = details[kIOPSCurrentCapacityKey] as? Double,
                          let maximum = details[kIOPSMaxCapacityKey] as? Double,
                          maximum > 0, (0...maximum).contains(current) else { continue }
                    charge = current / maximum
                    charging = details[kIOPSIsChargingKey] as? Bool == true
                    break
                }
            }
        }
        let process = ProcessInfo.processInfo
        return MacReading.Power(source: source, charge: charge, charging: charging,
                                lowPower: process.isLowPowerModeEnabled, thermalState: process.thermalState)
    }
}

import Darwin
import Foundation
import IOKit
import IOKit.ps
import notify

/// The sampler is owned by one monitoring session. Never compare counters
/// across a pause, a long sleep, or a change of devices.
actor MacSampler {
    private var lastTime: ContinuousClock.Instant?
    private static let rates = Set(MenuBarMetric.allCases.filter(\.needsInterval))
    private var observedRates = Set<MenuBarMetric>()
    private var cpuTicks: [UInt32]?
    private var networkBuffer = Data()
    private var networkCounters: [UInt64: Transfer]?
    private var diskCounters: [UInt64: Transfer]?
    private var deviceCounters: [UInt64: Transfer]?
    private var diskNames: [UInt64: String] = [:]
    private var accessoryDate: ContinuousClock.Instant?
    private var accessories: [MacReading.Accessory] = []
    private var netSession = MacReading.Session()
    private var lastInterface: String?
    private var lastSource: String?
    private lazy var networkChange = ChangeToken(kNotifySCNetworkChange)
    private var primaryDate: ContinuousClock.Instant?
    private var availableInterfaces: [MacReading.Connection] = []
    private var interfaceDate: ContinuousClock.Instant?
    private var includedDetails = false
    private var lastVolumeID: String?
    private var storageDate: ContinuousClock.Instant?
    private var capacity: MacReading.Storage?
    private var drives: [MacReading.Drive] = []
    private var sensorReader: MacSensors?
    private var sensorDate: ContinuousClock.Instant?
    private var energyDate: ContinuousClock.Instant?
    private lazy var powerChange = ChangeToken(kIOPSNotifyAnyPowerSource)
    private var batterySample: (time: ContinuousClock.Instant, power: MacReading.Power)?
    private var onBattery = false
    private var sensorAttempt: ContinuousClock.Instant?
    private var lastSensors: MacReading.Sensors?
    private var sensorMetrics = Set<MenuBarMetric>()

    /// Changing surfaces does not end the monitoring session for counters
    /// that are still in use. Drop every other baseline before going idle.
    func read(only pins: Set<MenuBarMetric>? = nil, after spacing: Duration,
              sources: MonitorSources = .init(), sensors: Bool = false, accessoriesEnabled: Bool = false, saveEnergy: Bool = false) async throws -> MacReading {
        try Task.checkCancellation()
        func wants(_ metric: MenuBarMetric) -> Bool { pins?.contains(metric) ?? true }
        let requested = pins.map { Self.rates.intersection($0) } ?? Self.rates
        observedRates.formIntersection(requested)
        if !wants(.cpu) { cpuTicks = nil }
        if !wants(.network) {
            networkCounters = nil
            if !networkBuffer.isEmpty { networkBuffer = Data() }
            lastInterface = nil
            interfaceDate = nil
        }
        if !wants(.disk) { diskCounters = nil }
        if pins != nil { deviceCounters = nil }

        // Anchor each deadline to the start of the preceding read. Sampling
        // time and main-thread scheduling don't accumulate as clock drift.
        if let lastTime {
            try await Task.sleep(until: lastTime + spacing, tolerance: .milliseconds(70), clock: .continuous)
            try Task.checkCancellation()
        }
        let now = ContinuousClock.now
        let interval = lastTime.map { $0.duration(to: now) / .seconds(1) }
        lastTime = now
        let reset = interval.map { $0 > 12 } ?? true
        if reset {
            cpuTicks = nil
            networkCounters = nil
            diskCounters = nil
            deviceCounters = nil
            diskNames.removeAll()
        }

        var reading = MacReading(date: Date(), startsInterval: reset)
        reading.measuringRates = requested != observedRates
        observedRates = requested
        if wants(.cpu) {
            let ticks = Self.processorTicks()
            reading.cpu = Self.cpuUsage(from: cpuTicks, to: ticks)
            cpuTicks = ticks
        }
        if wants(.gpu) || wants(.gpuMemory) { reading.graphics = MacHardware.graphics() }
        if wants(.memory) { reading.memory = Self.memory() }
        if wants(.swap) { reading.swap = Self.swapUsed() }
        if wants(.pressure) { reading.pressure = Self.memoryPressure() }
        if wants(.network) {
            let name = sources.network == "primary" ? primaryInterface(at: now, reset: reset) : sources.network
            let reconnected = lastInterface != name || lastSource != sources.network
            if reset || reconnected || (pins == nil && interfaceDate.map({ now - $0 > .seconds(30) }) != false) {
                availableInterfaces = MacSources.interfaces()
                interfaceDate = now
            }
            if reconnected {
                deviceCounters = nil
                reading.networkChanged = lastInterface != nil
                lastInterface = name
                lastSource = sources.network
                networkCounters = nil
                netSession = .init(started: reading.date)
                reading.measuringRates = true
            }
            reading.networkLabel = name == "all" ? "Wi-Fi & Ethernet" : name.isEmpty ? "No primary connection"
                : availableInterfaces.first { $0.id == name }?.title ?? name
            let snapshot = Self.network(interface: name, includePhysical: pins == nil, buffer: &networkBuffer)
            // A pin-only read already excludes unrelated interfaces.
            let counters = pins != nil ? snapshot : snapshot?.filter { name == "all" ? $0.value.physical : $0.value.name == name }
            if pins == nil {
                reading.networkDevices = Self.devices(from: deviceCounters, to: snapshot, interval: interval) { _, sample in
                    availableInterfaces.first { $0.id == sample.name }?.title ?? sample.name
                }
                deviceCounters = snapshot
            }
            reading.network = Self.rates(from: networkCounters, to: counters, interval: interval)
            if let rates = reading.network, let interval {
                netSession.download += rates.incoming * interval
                netSession.upload += rates.outgoing * interval
            }
            if counters?.isEmpty == false { reading.session = netSession }
            networkCounters = counters
        }
        if wants(.disk) {
            let counters = Self.disks(names: &diskNames, includeNames: pins == nil)
            if pins == nil {
                // Empty card readers also expose a driver. Keep their zero counters
                // out of the list until IOMedia appears or there is actual I/O.
                let media = counters?.filter { id, value in
                    diskNames[id] != nil || value.incoming > 0 || value.outgoing > 0
                }
                reading.diskDevices = Self.devices(from: diskCounters, to: media, interval: interval) { id, _ in
                    diskNames[id] ?? "Storage device"
                }
            }
            reading.disk = Self.rates(from: diskCounters, to: counters, interval: interval)
            diskCounters = counters
        }
        if wants(.storage) {
            let details = pins == nil
            let needsDrives = details || sources.volumeID != nil
            if reset || storageDate.map({ now - $0 >= .seconds(5) }) != false
                || (details && !includedDetails) || lastVolumeID != sources.volumeID {
                capacity = details || sources.volumeID == nil
                    ? MacSources.capacity(URL(fileURLWithPath: "/"), includeEstimate: details) : nil
                drives = needsDrives ? MacSources.drives(only: details ? nil : sources.volumeID, estimates: details) : []
                storageDate = now
                includedDetails = details
                lastVolumeID = sources.volumeID
            }
            reading.storage = capacity
            reading.drives = drives
            reading.volumeID = sources.volumeID
        }
        if accessoriesEnabled && wants(.accessories) {
            if reset || accessoryDate.map({ now - $0 >= .seconds(30) }) != false {
                accessories = MacTopology.accessories()
                accessoryDate = now
            }
            reading.accessories = accessories
        } else {
            accessories = []
            accessoryDate = nil
        }
        let powerDetails = wants(.power) || wants(.batteryFlow)
        let battery = wants(.battery) || wants(.batteryTime) || powerDetails
        if battery || wants(.thermals) {
            var power: MacReading.Power
            if battery && !powerDetails && !wants(.thermals) {
                power = menuBattery(at: now, reset: reset)
            } else {
                batterySample = nil
                power = Self.power(includeBattery: battery)
            }
            if powerDetails { MacHardware.enrich(&power, battery: pins == nil) }
            reading.power = power
        }
        var sensorRequests = Set<MenuBarMetric>()
        if sensors {
            if wants(.temperature) { sensorRequests.insert(.temperature) }
            if wants(.fan) { sensorRequests.insert(.fan) }
            if wants(.power), reading.power?.systemWatts == nil { sensorRequests.insert(.power) }
        }
        if !sensorRequests.isEmpty {
            if reset || sensorMetrics != sensorRequests || sensorDate.map({ now - $0 >= .seconds(2) }) != false {
                if reset { sensorReader = nil; sensorAttempt = nil }
                if sensorReader == nil && sensorAttempt.map({ now - $0 < .seconds(60) }) != true {
                    sensorReader = MacSensors()
                    sensorAttempt = now
                }
                lastSensors = sensorReader?.readings(temperatures: sensorRequests.contains(.temperature),
                                                     fans: sensorRequests.contains(.fan),
                                                     power: sensorRequests.contains(.power))
                sensorDate = now
            }
            reading.sensors = lastSensors
        } else {
            lastSensors = nil
            sensorReader = nil
            sensorAttempt = nil
        }
        sensorMetrics = sensorRequests
        if saveEnergy {
            if let power = reading.power, power.source != nil {
                onBattery = power.onBattery
                energyDate = now
            } else if energyDate.map({ now - $0 >= .seconds(15) }) != false {
                onBattery = LiveUnattendedConditions.isOnBattery()
                energyDate = now
            }
            reading.savingEnergy = onBattery || ProcessInfo.processInfo.isLowPowerModeEnabled
        }
        if wants(.uptime), let bootDate = Self.bootDate {
            reading.uptimeMinutes = max(0, Int(reading.date.timeIntervalSince(bootDate) / 60))
        }
        return reading
    }

    /// Read traffic on every tick. Only the route lookup can be reused.
    /// Recheck periodically and immediately after a source or link change.
    private func primaryInterface(at now: ContinuousClock.Instant, reset: Bool) -> String {
        let changed = networkChange?.changed() ?? true
        if !changed, !reset, lastSource == "primary", let lastInterface,
           networkCounters?.isEmpty == false, let primaryDate, now - primaryDate < .seconds(5) {
            return lastInterface
        }
        primaryDate = now
        return MacSources.primaryInterface() ?? ""
    }

    private func menuBattery(at now: ContinuousClock.Instant, reset: Bool) -> MacReading.Power {
        let changed = powerChange?.changed() ?? true
        if !changed, !reset, let batterySample, now - batterySample.time < .seconds(10),
           batterySample.power.source != nil,
           batterySample.power.lowPower == ProcessInfo.processInfo.isLowPowerModeEnabled,
           batterySample.power.thermalState == ProcessInfo.processInfo.thermalState {
            return batterySample.power
        }
        let power = Self.power(includeBattery: true)
        batterySample = (now, power)
        return power
    }

    /// Check for changes on the existing sampling tick without adding a
    /// timer or waking the app. A failed registration or check forces a read.
    private final class ChangeToken {
        private let token: Int32

        init?(_ key: String) {
            var token: Int32 = 0
            guard notify_register_check(key, &token) == NOTIFY_STATUS_OK else { return nil }
            self.token = token
        }

        func changed() -> Bool {
            var flag: Int32 = 0
            return notify_check(token, &flag) != NOTIFY_STATUS_OK || flag != 0
        }

        deinit { notify_cancel(token) }
    }

    /// Elapsed time since boot includes sleep, unlike process awake time.
    private static let bootDate: Date? = {
        var boot = timeval()
        var size = MemoryLayout.size(ofValue: boot)
        guard sysctlbyname("kern.boottime", &boot, &size, nil, 0) == 0, boot.tv_sec > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(boot.tv_sec))
    }()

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
        cores.reserveCapacity(after.count / Int(CPU_STATE_MAX))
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
        let map = MacTopology.groups
        let groups = map.reduce(0) { $0 + $1.indices.count } == cores.count ? map : []
        return MacReading.CPU(user: user / total, system: system / total, cores: cores, groups: groups)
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
        // HOST_VM_INFO64 reports kernel pages. Under Rosetta the process
        // page size can be 4 KiB while the kernel accounts in 16 KiB pages.
        var hostPageSize: vm_size_t = 0
        guard host_page_size(host, &hostPageSize) == KERN_SUCCESS, hostPageSize > 0 else { return nil }
        let page = UInt64(hostPageSize)
        // Count all physical memory except free pages and reusable caches.
        // The kernel includes speculative file pages in both free and
        // file-backed counts. Subtract them from the free count only once.
        let free = UInt64(stats.free_count - min(stats.free_count, stats.speculative_count)) * page
        let cached = (UInt64(stats.external_page_count) + UInt64(stats.purgeable_count)) * page
        guard free + cached <= total else { return nil }
        let compressed = UInt64(stats.compressor_page_count) * page
        let wired = UInt64(stats.wire_count) * page
        let used = total - free - cached
        return MacReading.Memory(used: used, total: total, cached: cached, wired: wired, compressed: compressed)
    }

    private static func swapUsed() -> UInt64? {
        var swap = xsw_usage()
        var size = MemoryLayout.size(ofValue: swap)
        guard sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0, size == MemoryLayout.size(ofValue: swap)
        else { return nil }
        return swap.xsu_used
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
        var name = ""
        var physical: Bool { name.hasPrefix("en") && UInt(name.dropFirst(2)) != nil }

        func rate(since old: Transfer?, interval: TimeInterval?) -> MacReading.Rates? {
            guard let old, let interval, interval > 0, old.name == name,
                  incoming >= old.incoming, outgoing >= old.outgoing else { return nil }
            return .init(incoming: Double(incoming - old.incoming) / interval,
                         outgoing: Double(outgoing - old.outgoing) / interval)
        }
    }

    private static func devices(from before: [UInt64: Transfer]?, to after: [UInt64: Transfer]?,
                                interval: TimeInterval?, title: (UInt64, Transfer) -> String) -> [MacReading.DeviceRate] {
        guard let after else { return [] }
        return after.map { id, sample in
            MacReading.DeviceRate(id: id, name: title(id, sample), rates: sample.rate(since: before?[id], interval: interval))
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private static func rates(from before: [UInt64: Transfer]?, to after: [UInt64: Transfer]?,
                              interval: TimeInterval?) -> MacReading.Rates? {
        guard let before, let after, let interval, interval > 0 else { return nil }
        var incoming = 0.0, outgoing = 0.0
        var matched = false
        for (id, new) in after {
            guard let rate = new.rate(since: before[id], interval: interval) else { continue }
            matched = true
            incoming += rate.incoming
            outgoing += rate.outgoing
        }
        guard matched else { return nil }
        return MacReading.Rates(incoming: incoming, outgoing: outgoing)
    }

    /// RTM_IFINFO2 normally includes the interface name right after its header.
    /// Use the same snapshot as the counters instead of asking the kernel for
    /// the interface list again for every active device.
    private static func interfaceName(_ header: if_msghdr2, message: UnsafeRawBufferPointer) -> String? {
        let offset = MemoryLayout<if_msghdr2>.size
        if header.ifm_addrs == RTA_IFP, message.count - offset >= MemoryLayout<sockaddr_dl>.size {
            let link = message.loadUnaligned(fromByteOffset: offset, as: sockaddr_dl.self)
            if link.sdl_family == AF_LINK, link.sdl_index == header.ifm_index,
               let data = MemoryLayout<sockaddr_dl>.offset(of: \.sdl_data),
               link.sdl_nlen > 0, data + Int(link.sdl_nlen) <= Int(link.sdl_len),
               Int(link.sdl_len) <= message.count - offset {
                let start = offset + data
                return String(bytes: message[start..<(start + Int(link.sdl_nlen))], encoding: .utf8)
            }
        }
        var name = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
        return name.withUnsafeMutableBufferPointer { buffer in
            if_indextoname(UInt32(header.ifm_index), buffer.baseAddress).map { String(cString: $0) }
        }
    }

    /// Combine physical interfaces, or follow just one connection (including
    /// a primary tunnel). Never add a tunnel and its transport together.
    private static func network(interface selected: String, includePhysical: Bool, buffer: inout Data) -> [UInt64: Transfer]? {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        let count = u_int(mib.count)
        // Asking for the length alone also walks the routing table. Try the
        // previous allocation first, and remeasure if new interfaces need room.
        var size = buffer.count
        func read() -> Bool {
            size = buffer.count
            return buffer.withUnsafeMutableBytes { sysctl(&mib, count, $0.baseAddress, &size, nil, 0) == 0 }
        }
        // Do not retain an unusually large routing snapshot for the session.
        defer { if buffer.count > 65_536 { buffer = Data() } }
        if buffer.isEmpty || !read() {
            guard sysctl(&mib, count, nil, &size, nil, 0) == 0, (1...8_388_608).contains(size) else { return nil }
            buffer = Data(count: size + 4096)
            guard read() else { return nil }
        }
        guard size <= buffer.count else { return nil }
        return buffer.withUnsafeBytes { bytes in
            var result: [UInt64: Transfer] = [:]
            var offset = 0
            while offset + 4 <= size {
                let length = Int(bytes.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
                guard length >= 4, length <= size - offset else { return nil }
                defer { offset += length }
                guard bytes[offset + 3] == RTM_IFINFO2, length >= MemoryLayout<if_msghdr2>.size else { continue }
                let header = bytes.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                guard header.ifm_flags & IFF_UP != 0 else { continue }
                let message = UnsafeRawBufferPointer(rebasing: bytes[offset..<(offset + length)])
                guard let interface = interfaceName(header, message: message) else { continue }
                if selected == "all" || selected != interface {
                    guard (selected == "all" || includePhysical), interface.hasPrefix("en"),
                          UInt(interface.dropFirst(2)) != nil else { continue }
                }
                result[UInt64(header.ifm_index)] = Transfer(incoming: header.ifm_data.ifi_ibytes,
                                                            outgoing: header.ifm_data.ifi_obytes, name: interface)
            }
            return offset == size ? result : nil
        }
    }

    private static func disks(names: inout [UInt64: String], includeNames: Bool) -> [UInt64: Transfer]? {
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
            if includeNames, names[id] == nil {
                var child: io_registry_entry_t = 0
                if IORegistryEntryGetChildEntry(service, kIOServicePlane, &child) == KERN_SUCCESS {
                    defer { IOObjectRelease(child) }
                    if let bsd = MacHardware.property("BSD Name", of: child) as? String {
                        var name = [CChar](repeating: 0, count: 128)
                        let label = IORegistryEntryGetName(child, &name) == KERN_SUCCESS
                            ? String(decoding: name.prefix(while: { $0 != 0 }).map(UInt8.init(bitPattern:)), as: UTF8.self) : ""
                        names[id] = label.isEmpty ? bsd : "\(bsd) · \(label)"
                    }
                }
            }
            result[id] = Transfer(incoming: read, outgoing: written)
        }
        if includeNames { names = names.filter { result[$0.key] != nil } }
        return result.isEmpty ? nil : result
    }

    static func storage() -> MacReading.Storage? {
        MacSources.capacity(URL(fileURLWithPath: "/"), includeEstimate: false)
    }

    /// A single off-main read for opt-in daily recording, even with no pins.
    @concurrent
    static func batterySnapshot() async -> MacReading.Power? {
        var snapshot = power(includeBattery: true)
        guard snapshot.charge != nil else { return nil }
        MacHardware.enrich(&snapshot, battery: true)
        return snapshot
    }

    private static func power(includeBattery: Bool) -> MacReading.Power {
        var health: String?
        var charge: Double?
        var charging = false
        var source: String?
        var minutes: Int?
        if includeBattery, let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() {
            // The battery's own report normally includes the active source.
            // Resolve it through IOKit only for incomplete reports or a UPS.
            var providedSource: String? { IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? }
            if let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] {
                for device in sources {
                    guard let details = IOPSGetPowerSourceDescription(info, device)?.takeUnretainedValue() as? [String: Any],
                          details[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                          details[kIOPSIsPresentKey] as? Bool != false,
                          let current = details[kIOPSCurrentCapacityKey] as? Double,
                          let maximum = details[kIOPSMaxCapacityKey] as? Double,
                          maximum > 0, (0...maximum).contains(current) else { continue }
                    charge = current / maximum
                    health = details[kIOPSBatteryHealthKey] as? String
                    source = details[kIOPSPowerSourceStateKey] as? String ?? providedSource
                    charging = details[kIOPSIsChargingKey] as? Bool == true
                    // macOS may be plugged in and holding the battery at a
                    // charge limit. Neither estimate applies in that state.
                    if charging {
                        minutes = details[kIOPSTimeToFullChargeKey] as? Int
                    } else if source == kIOPSBatteryPowerValue {
                        minutes = details[kIOPSTimeToEmptyKey] as? Int
                    }
                    break
                }
            }
            if charge == nil { source = providedSource }
        }
        let process = ProcessInfo.processInfo
        return MacReading.Power(source: source, charge: charge, charging: charging,
                                lowPower: process.isLowPowerModeEnabled, thermalState: process.thermalState,
                                onBattery: source == kIOPSBatteryPowerValue, estimatedMinutes: minutes, health: health)
    }
}

import Foundation
import IOKit

/// Best-effort, read-only SMC samples. The sampler actor owns this connection.
/// Only known sensor keys are requested. Unknown formats stay unavailable.
final class MacSensors {
    private let port: io_connect_t
    private struct Key {
        let id: UInt32
        let size: UInt32
        let type: UInt32
    }

    private var known = [String: Key]()
    private var missing = Set<String>()
    private var cpuKeys: [String]
    private var gpuKeys: [String]

    init?() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        var connection: io_connect_t = 0
        guard IOServiceOpen(service, mach_task_self_, 0, &connection) == KERN_SUCCESS else { return nil }
        port = connection
        if AppArchitectureInspector.isAppleSilicon {
            // Thermal zones vary by chip. These are sensor readings, not
            // a count of cores or a claim about per-core temperature.
            cpuKeys = ["Tp00", "Tp01", "Tp04", "Tp05", "Tp08", "Tp09", "Tp0C", "Tp0D", "Tp0G",
                       "Tp0K", "Tp0O", "Tp0U", "Tp0a", "Tp0j", "Te05", "Te09", "Te0S", "Tf04"]
            gpuKeys = ["Tg00", "Tg04", "Tg05", "Tg0D", "Tg0G", "Tg0K", "Tg0L", "Tg0d", "Tg0f", "Tg0j", "Tg1U"]
        } else {
            cpuKeys = ["TC0P", "TC0E", "TC0D", "TC0F", "TC0H", "TC0C"]
            gpuKeys = ["TG0P", "TG0D", "TG1P", "TG1D"]
        }
    }

    deinit { IOServiceClose(port) }

    func readings(temperatures: Bool, fans: Bool, power: Bool) -> MacReading.Sensors {
        var result = MacReading.Sensors()
        if temperatures {
            func hottest(_ keys: [String]) -> Double? {
                keys.compactMap(value).filter { (10...125).contains($0) }.max()
            }
            result.cpu = hottest(cpuKeys)
            result.gpu = hottest(gpuKeys)
            result.battery = hottest(["TB0T", "TB1T", "TB2T"])
        }
        if fans, let count = value("FNum"), (1...8).contains(count) {
            for index in 0..<Int(count) {
                guard let speed = value("F\(index)Ac"), (0...20_000).contains(speed) else { continue }
                result.fans[index] = Int(speed.rounded())
            }
        }
        if power, let watts = value("PSTR"), watts > 0 && watts < 2_000 { result.watts = watts }
        return result
    }

    private func value(_ name: String) -> Double? {
        guard !missing.contains(name), name.utf8.count == 4 else { return nil }
        let key: Key
        if let cached = known[name] {
            key = cached
        } else {
            let id = name.utf8.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            guard let reply = fetch(id), [1, 2, 4].contains(reply.word(28)) else {
                missing.insert(name)
                return nil
            }
            key = Key(id: id, size: reply.word(28), type: reply.word(32))
            known[name] = key
        }
        guard let reply = fetch(key.id, size: key.size) else { return nil }
        let pair = UInt16(reply[48]) << 8 | UInt16(reply[49])
        switch (key.type, key.size) {
        case (0x666C7420, 4): // flt, little endian
            let value = Float(bitPattern: reply.word(48))
            return value.isFinite ? Double(value) : nil
        case (0x73703738, 2): return Double(Int16(bitPattern: pair)) / 256 // sp78
        case (0x66706532, 2): return Double(pair) / 4 // fpe2
        case (0x73703936, 2): return Double(Int16(bitPattern: pair)) / 64 // sp96
        case (0x75693820, 1): return Double(reply[48]) // ui8
        case (0x75693136, 2): return Double(pair) // ui16
        default: return nil
        }
    }

    /// AppleSMC's 80-byte request has a 4-byte key, a size at offset 28
    /// and a command at 42. Only get-key-info and read-bytes are allowed.
    private func fetch(_ id: UInt32, size: UInt32? = nil) -> [UInt8]? {
        var input = [UInt8](repeating: 0, count: 80)
        var output = input
        input.withUnsafeMutableBytes { buffer in
            buffer.storeBytes(of: id, as: UInt32.self)
            buffer.storeBytes(of: size ?? 0, toByteOffset: 28, as: UInt32.self)
        }
        input[42] = size == nil ? 9 : 5
        var length = output.count
        let status = input.withUnsafeBytes { request in
            output.withUnsafeMutableBytes { response in
                IOConnectCallStructMethod(port, 2, request.baseAddress, request.count, response.baseAddress, &length)
            }
        }
        guard status == KERN_SUCCESS, length == 80, output[40] == 0 else { return nil }
        return output
    }
}

private extension Array where Element == UInt8 {
    func word(_ offset: Int) -> UInt32 {
        withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self) }
    }
}

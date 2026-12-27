import Foundation

/// CoreSimulator's own description of a device. Never read its apps or settings.
struct SimulatorDevice: Decodable, Sendable {
    let name: String
    let runtime: String?
    let state: Int?
    let UDID: String?

    static let root = "Library/Developer/CoreSimulator/Devices"

    var isShutDown: Bool { state == 1 }
    var isBooted: Bool { state == 3 }

    /// `com.apple.CoreSimulator.SimRuntime.iOS-27-2` reads as `iOS 27.2`.
    var runtimeName: String? { runtime.flatMap(Self.runtimeName) }

    static func runtimeName(_ identifier: String) -> String? {
        identifier.split(separator: ".").last.map { value in
            let parts = value.split(separator: "-")
            let version = parts.dropFirst().prefix { $0.allSatisfy(\.isNumber) }.joined(separator: ".")
            return [parts.first.map(String.init), version.isEmpty ? nil : version].compactMap { $0 }.joined(separator: " ")
        }
    }

    static func read(_ folder: URL) -> Self? {
        let plist = folder.appendingPathComponent("device.plist")
        guard let data = try? CleanerFile.readReceipt(plist, limit: 256 * 1_024),
              let device = try? PropertyListDecoder().decode(Self.self, from: data),
              device.UDID?.lowercased() == folder.lastPathComponent.lowercased(), !device.name.isEmpty else { return nil }
        return device
    }
}

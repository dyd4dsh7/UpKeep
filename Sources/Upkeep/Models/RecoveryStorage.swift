import Foundation

struct RecoveryStorage: Sendable {
    let directory: URL
    let byteLimit: Int64
    let backups: [Backup]
    let metadataUnavailable: Bool
    let missingRecoveryCount: Int
    let measuredBytes: Int64
    let protectedBytes: Int64
    let unknownSizes: Bool
    let protectedCount: Int

    struct Backup: Identifiable, Sendable {
        let path: String
        var bytes: Int64?
        var protected: Bool
        var record: UpdateRecord? = nil
        var pending = false
        var isRecovery = false
        var id: String { path }
    }

    init(directory: URL, byteLimit: Int64, backups: [Backup], metadataUnavailable: Bool = false,
         missingRecoveryCount: Int = 0) {
        self.directory = directory
        self.byteLimit = max(0, byteLimit)
        self.metadataUnavailable = metadataUnavailable
        self.missingRecoveryCount = missingRecoveryCount
        self.backups = backups.sorted {
            if $0.bytes != $1.bytes { return ($0.bytes ?? -1) > ($1.bytes ?? -1) }
            return $0.path < $1.path
        }
        let measurements = backups.compactMap(\.bytes)
        let total = Self.exactSum(measurements)
        measuredBytes = total ?? Int64.max
        unknownSizes = measurements.count != backups.count || total == nil
        protectedBytes = Self.boundedSum(backups.lazy.filter(\.protected).compactMap(\.bytes))
        protectedCount = backups.count(where: \.protected)
    }

    static func exactSum(_ sizes: [Int64]) -> Int64? {
        var total: Int64 = 0
        for size in sizes {
            guard size >= 0 else { return nil }
            let addition = total.addingReportingOverflow(size)
            guard !addition.overflow else { return nil }
            total = addition.partialValue
        }
        return total
    }

    static func boundedSum(_ sizes: [Int64]) -> Int64 {
        exactSum(sizes) ?? Int64.max
    }
}

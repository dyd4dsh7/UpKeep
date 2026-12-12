import Foundation

/// One issue may be published as both an OSV/CVE record and a GHSA record.
/// Merge connected aliases per installed item, retaining every source link.
struct CVEAdvisoryGroup: Identifiable, Sendable {
    let records: [CVEAdvisory]
    var identifiers: [String] {
        Set(records.flatMap { [$0.id] + ($0.aliases ?? []) + ($0.upstream ?? []) }).sorted()
    }
    var cveIDs: [String] { identifiers.filter { $0.hasPrefix("CVE-") } }
    var id: String { cveIDs.first ?? identifiers.first ?? "" }
    let severity: CVESeverityRating?

    init(records: [CVEAdvisory]) {
        self.records = records
        severity = CVESeverityRating.highest(records.flatMap(\.ratings))
    }

    var fixedVersions: [String] {
        Set(records.flatMap(\.fixedVersions)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
    var summary: String? {
        records.compactMap(\.summary).filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .max { $0.count < $1.count }
    }

    static func grouped(_ advisories: [CVEAdvisory]) -> [Self] {
        guard !advisories.isEmpty else { return [] }
        if advisories.count == 1 { return [Self(records: advisories)] }

        // Walk each connected set once, including aliases that bridge two publishers.
        // A duplicate record can contribute identifiers without adding another row.
        var positions: [String: [Int]] = [:]
        func identifiers(_ record: CVEAdvisory) -> [String] {
            [record.id] + (record.aliases ?? []) + (record.upstream ?? [])
        }
        for (index, record) in advisories.enumerated() {
            for key in identifiers(record) { positions[key, default: []].append(index) }
        }
        var groups: [Self] = []
        var visited = Set<Int>()
        for start in advisories.indices where visited.insert(start).inserted {
            var pending = [start]
            var unique: [String: Int] = [:]
            while let index = pending.popLast() {
                let record = advisories[index]
                unique[record.id] = max(index, unique[record.id] ?? index)
                for key in identifiers(record) {
                    guard let matches = positions.removeValue(forKey: key) else { continue }
                    for match in matches where visited.insert(match).inserted { pending.append(match) }
                }
            }
            let records = unique.values.map { advisories[$0] }.sorted { $0.id < $1.id }
            groups.append(Self(records: records))
        }
        return groups.sorted {
            let left = $0.severity?.level.rank ?? 0, right = $1.severity?.level.rank ?? 0
            return left == right ? $0.id < $1.id : left > right
        }
    }
}

enum CVEResultFilter: String, CaseIterable, Identifiable {
    case findings = "Findings"
    case all = "All software"
    case incomplete = "Incomplete"
    case notCovered = "Not covered"
    var id: Self { self }

    func includes(_ item: CVEInventoryItem, result: CVEInventoryResult?) -> Bool {
        switch self {
        case .all: true
        case .findings: result?.advisories.isEmpty == false
        case .incomplete: item.target != nil && result?.failure != nil
        case .notCovered: item.target == nil
        }
    }
}

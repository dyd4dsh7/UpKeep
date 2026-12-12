import Foundation

/// A preview of the loaded dependency graph, not a prediction of brew's transaction.
struct HomebrewImpact: Sendable {
    let relatedServices: [HomebrewService]
    let unresolvedServiceNames: [String]
    let dependencies: [HomebrewPackage]
    let outdatedDependencies: [HomebrewPackage]
    let dependents: [HomebrewPackage]
    let unresolvedDependencies: [String]

    @concurrent
    static func load(package: HomebrewPackage, inventory: [HomebrewPackage], services: [HomebrewService]) async -> Self {
        Self(package: package, inventory: inventory, services: services)
    }

    init(package: HomebrewPackage, inventory: [HomebrewPackage], services: [HomebrewService] = []) {
        let index = HomebrewFormulaIndex(inventory)
        let root = inventory.firstIndex { $0.kind == package.kind && $0.token == package.token }
        var visited = Set<Int>()
        if let root { visited.insert(root) }
        var missing = Set<String>()
        var found: [Int] = []
        func visit(_ tokens: [String]) {
            for token in tokens {
                guard let dependency = index.resolve(token) else { missing.insert(token); continue }
                if visited.insert(dependency).inserted { found.append(dependency) }
            }
        }
        visit(package.dependencies)
        var cursor = 0
        while cursor < found.count {
            visit(inventory[found[cursor]].dependencies)
            cursor += 1
        }
        func order(_ left: HomebrewPackage, _ right: HomebrewPackage) -> Bool {
            if left.displayName != right.displayName { return left.displayName.localizedStandardCompare(right.displayName) == .orderedAscending }
            return left.id < right.id
        }
        dependencies = found.map { inventory[$0] }.sorted(by: order)
        outdatedDependencies = dependencies.filter(\.isOutdated)
        unresolvedDependencies = missing.sorted()

        // Edges and traversal queues hold only integer positions. A cask cannot
        // be a formula dependency, so it needs no reverse lookup without services.
        var reverse: [Int: [Int]] = [:]
        if package.kind == .formula || !services.isEmpty {
            for (position, candidate) in inventory.enumerated() {
                for token in candidate.dependencies {
                    if let dependency = index.resolve(token) { reverse[dependency, default: []].append(position) }
                }
            }
        }
        func reachable(from seeds: [Int], formulaeOnly: Bool) -> [Int] {
            var queue = seeds
            var seen = Set(seeds)
            var cursor = 0
            while cursor < queue.count {
                for position in reverse[queue[cursor]] ?? [] {
                    if formulaeOnly && inventory[position].kind != .formula { continue }
                    if seen.insert(position).inserted { queue.append(position) }
                }
                cursor += 1
            }
            return queue
        }
        let selected = root.map { [$0] } ?? []
        dependents = reachable(from: selected, formulaeOnly: false).dropFirst(selected.count)
            .map { inventory[$0] }.sorted(by: order)

        guard !services.isEmpty else {
            relatedServices = []
            unresolvedServiceNames = []
            return
        }
        var seeds = found.filter { inventory[$0].isOutdated }
        if package.kind == .formula { seeds += selected }
        let relevant = Set(reachable(from: seeds, formulaeOnly: true))
        var unknown = Set<String>()
        relatedServices = services.filter { service in
            guard let position = index.resolve(service.name) else { unknown.insert(service.name); return false }
            return relevant.contains(position)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        unresolvedServiceNames = unknown.sorted()
    }
}

/// A short formula name is safe only when it identifies a single tap.
/// A literal token takes precedence over a shortened alias.
struct HomebrewFormulaIndex {
    private var exact: [String: Int] = [:]
    private var short: [String: Int] = [:]

    init(_ inventory: [HomebrewPackage]) {
        for (position, package) in inventory.enumerated() where package.kind == .formula {
            let token = package.token
            if exact[token] == nil { exact[token] = position }
            if let separator = token.lastIndex(of: "/") {
                let name = String(token[token.index(after: separator)...])
                // A negative position represents an ambiguous short name.
                short[name] = short[name] == nil ? position : -1
            } else if let tap = package.tap, !tap.isEmpty {
                let qualified = "\(tap)/\(token)"
                if exact[qualified] == nil { exact[qualified] = position }
            }
        }
    }

    func resolve(_ token: String) -> Int? {
        if let position = exact[token] { return position }
        guard let position = short[token], position >= 0 else { return nil }
        return position
    }
}

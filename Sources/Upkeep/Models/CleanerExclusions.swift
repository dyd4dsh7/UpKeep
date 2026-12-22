import Foundation

/// Local preferences only. These rules can only narrow a Cleaner scan.
/// An uninstall review has its own explicit, independent scope.
struct CleanerExclusions: Equatable, Codable, Sendable {
    static let key = "cleanerExclusions.v1"

    struct Rule: Codable, Hashable, Identifiable, Sendable {
        enum Kind: String, Codable { case app = "App", project = "Project", path = "Location" }
        let kind: Kind
        let value: String
        var id: String { kind.rawValue + "|" + value }
        var label: String { kind == .app ? value : (value as NSString).abbreviatingWithTildeInPath }
    }

    var rules: [Rule] = []

    static var saved: Self {
        guard let data = UserDefaults.standard.data(forKey: key) else { return Self() }
        return (try? JSONDecoder().decode(Self.self, from: data)) ?? Self()
    }

    func save() {
        guard let data = try? JSONEncoder().encode(self) else { return }
        UserDefaults.standard.set(data, forKey: Self.key)
    }

    func excludes(app id: String) -> Bool {
        rules.contains { $0.kind == .app && $0.value.caseInsensitiveCompare(id) == .orderedSame }
    }

    func excludes(_ url: URL, protectContents: Bool = false) -> Bool {
        guard !rules.isEmpty else { return false }
        let path = url.path.lowercased()
        return rules.contains { rule in
            guard rule.kind != .app else { return false }
            let target = rule.value.lowercased()
            return path == target || path.hasPrefix(target + "/") || (protectContents && target.hasPrefix(path + "/"))
        }
    }

    func excludes(_ item: AppDataLocator.Item) -> Bool {
        excludes(item.url, protectContents: true)
            || (item.source.hasAppOwner && excludes(app: item.owner.identifier))
            || item.keeper.map { excludes($0.url) } == true
    }
}

extension AppDataLocator.Item {
    var exclusionRules: [CleanerExclusions.Rule] {
        var rules = [CleanerExclusions.Rule(kind: .path, value: id)]
        if let project {
            rules.append(.init(kind: .project, value: project.root.path))
        } else if source.hasAppOwner, !owner.identifier.isEmpty {
            rules.append(.init(kind: .app, value: owner.identifier))
        } else if source.isPersonalFile {
            rules.append(.init(kind: .path, value: url.deletingLastPathComponent().path))
        }
        return rules
    }
}

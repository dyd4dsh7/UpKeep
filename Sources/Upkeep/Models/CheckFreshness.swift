import Foundation

struct CheckFreshness: Codable, Equatable, Sendable {
    var lastAttempt: Date
    var lastSuccess: Date?
    var failure: String?

    var isRetained: Bool { failure != nil && lastSuccess != nil }
}

/// Source records use a different key from the installed item they describe.
/// Only split known separators. App paths and package IDs can contain pipes.
enum CheckedSource {
    case app(String, UpdateSource)
    case homebrew(String, token: String)
    case developerVersions(String)
    case developer(DeveloperPackageManager)
    case model(String)
    case runtime(LocalModelRuntime)
    case other

    init(_ key: String) {
        guard let separator = key.firstIndex(of: "|") else { self = .other; return }
        let value = key[key.index(after: separator)...]
        switch key[..<separator] {
        case "app":
            guard let end = value.lastIndex(of: "|"),
                  let source = UpdateSource(rawValue: String(value[value.index(after: end)...])) else {
                self = .other
                return
            }
            self = .app(String(value[..<end]), source)
        case "homebrew":
            guard let end = value.firstIndex(of: "|") else { self = .other; return }
            let token = String(value[value.index(after: end)...])
            self = .homebrew("\(value[..<end]):\(token)", token: token)
        case "developer.versions": self = .developerVersions(String(value))
        case "developer": self = DeveloperPackageManager(rawValue: String(value)).map(Self.developer) ?? .other
        case "model": self = .model(String(value))
        case "model.runtime": self = LocalModelRuntime(rawValue: String(value)).map(Self.runtime) ?? .other
        default: self = .other
        }
    }
}

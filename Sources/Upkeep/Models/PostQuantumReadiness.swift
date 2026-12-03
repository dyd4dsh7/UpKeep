import Foundation

/// Whether a component on this Mac uses NIST post-quantum key exchange
/// (ML-KEM, FIPS 203) by default. Key exchange is checked because traffic
/// recorded today can be decrypted once a large quantum computer exists.
enum PostQuantumStatus: Int, Comparable, Sendable, CaseIterable {
    /// An update or a setting change would turn it on.
    case actionNeeded
    /// No post-quantum support, and no update of this copy adds it (macOS's
    /// own LibreSSL tools). Another copy may.
    case limited
    /// Upkeep could not read the version.
    case unknown
    case ready

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    var title: String {
        switch self {
        case .actionNeeded: "Action needed"
        case .limited: "No support"
        case .unknown: "Unknown"
        case .ready: "Ready"
        }
    }

    var systemImage: String {
        switch self {
        case .actionNeeded: "exclamationmark.triangle.fill"
        case .limited: "minus.circle.fill"
        case .unknown: "questionmark.circle.fill"
        case .ready: "checkmark.seal.fill"
        }
    }
}

enum PostQuantumComponentKind: String, Sendable, CaseIterable {
    case system = "macOS"
    case browser = "Browser"
    case ssh = "SSH"
    case tlsTool = "TLS tool"
    case runtime = "Runtime"
    case encryption = "Encryption"
    case app = "App"
    case server = "Web server"
    case storage = "Storage"

    var systemImage: String {
        switch self {
        case .system: "network"
        case .browser: "globe"
        case .ssh: "terminal"
        case .tlsTool: "lock"
        case .runtime: "curlybraces"
        case .encryption: "envelope.badge.shield.half.filled"
        case .app: "app"
        case .server: "server.rack"
        case .storage: "externaldrive"
        }
    }
}

/// A fix Upkeep can carry out or open, beyond updates found in its inventory.
enum PostQuantumFix: Hashable, Sendable {
    /// Add `PostQuantumRules.sshConfigBlock` to the end of ~/.ssh/config.
    case sshConfig
    /// Open a System Settings pane, such as FileVault.
    case openSettings(String)
    /// Open the macOS page, where Software Update installs macOS.
    case macOSUpdate
}

struct PostQuantumFinding: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let kind: PostQuantumComponentKind
    let version: String?
    let path: String?
    let status: PostQuantumStatus
    let summary: String
    var action: String?
    /// Text the person can copy, such as a config line or a command.
    var copyableFix: String?
    var fix: PostQuantumFix?
    /// Homebrew formulae whose update can fix this, such as the formula that
    /// installed the tool and the openssl@3 it links to.
    var homebrewFormulae: [String] = []
    /// Files the finding is about, such as database dumps.
    var files: [String] = []

    /// Where it comes from, like the CVE Checker's "Installed app".
    var origin: String {
        switch kind {
        case .browser, .app: "Installed app"
        case .system: "Part of macOS"
        case .storage: id == "filevault" ? "Part of macOS" : "Home folder"
        default: id.hasPrefix("ssh-host|") ? "Host in ~/.ssh/config" : PostQuantumRules.origin(forPath: path ?? "")
        }
    }

    /// The origin and the tool's own version, without the TLS library.
    var subtitle: String {
        // Storage versions are counts and sizes, shown whole.
        let shown = kind == .storage ? version : version?.components(separatedBy: " · ").first
        return [origin, shown].compactMap { $0 }.joined(separator: " · ")
    }
}

/// A TLS library named in a tool's version output.
struct TLSLibrary: Equatable, Sendable {
    enum Family: String, Sendable { case openSSL = "OpenSSL", libreSSL = "LibreSSL", boringSSL = "BoringSSL" }
    let family: Family
    let version: String

    var display: String { "\(family.rawValue) \(version)" }

    /// OpenSSL 3.5 added ML-KEM and offers X25519MLKEM768 by default.
    /// LibreSSL 4.3 added the X25519MLKEM768 key share. BoringSSL builds
    /// differ, so they are not judged.
    var supportsMLKEM: Bool? {
        switch family {
        case .openSSL: VersionComparator.compare(version, "3.5.0") != .orderedAscending
        case .libreSSL: VersionComparator.compare(version, "4.3.0") != .orderedAscending
        case .boringSSL: nil
        }
    }

    /// Finds the first "OpenSSL 3.5.0", "OpenSSL/3.5.0", "LibreSSL 3.3.6" or
    /// "LibreSSL/3.3.6" in `text`.
    static func parse(_ text: String) -> TLSLibrary? {
        let pattern = #"(OpenSSL|LibreSSL|BoringSSL)[ /]v?(\d+(?:\.\d+){1,2}[a-z]?)"#
        guard let match = firstMatch(pattern, in: text, groups: 2),
              let family = Family(rawValue: match[0]) else { return nil }
        return TLSLibrary(family: family, version: match[1])
    }
}

/// Capture groups of the first match of `pattern`.
func firstMatch(_ pattern: String, in text: String, groups: Int = 1) -> [String]? {
    guard let regex = try? NSRegularExpression(pattern: pattern),
          let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
    var values: [String] = []
    for index in 1...groups {
        guard let range = Range(match.range(at: index), in: text) else { return nil }
        values.append(String(text[range]))
    }
    return values
}

enum PostQuantumRules {
    /// Earliest stable releases that offer ML-KEM hybrid key exchange
    /// (X25519MLKEM768) by default.
    static let macOSMajor = 26
    static let chromiumMajor = 131
    static let firefoxMajor = 132
    static let goVersion = "1.24"
    /// GnuPG 2.5 added Kyber (ML-KEM) composite encryption keys.
    static let gnuPGVersion = "2.5"
    /// OpenSSH 9.9 added mlkem768x25519-sha256; 10.0 made it the default.
    static let openSSHVersion = "9.9"
    /// The setting that offers ML-KEM first, kept in the client's other order.
    static let sshConfigFix = "KexAlgorithms ^mlkem768x25519-sha256"
    /// What goes at the end of ~/.ssh/config. ssh keeps the first value it
    /// reads, so Host blocks above keep their own settings, and this still
    /// comes before the system file.
    static let sshConfigBlock = "Host *\n    \(sshConfigFix)"

    static func isSystemPath(_ path: String) -> Bool {
        path.hasPrefix("/usr/bin/") || path.hasPrefix("/bin/") || path.hasPrefix("/System/")
    }

    static func majorVersion(_ version: String) -> Int? {
        let digits = version.drop { !$0.isNumber }.prefix { $0.isNumber }
        return Int(digits)
    }

    /// The formula that owns a resolved path such as
    /// `/opt/homebrew/Cellar/openssl@3/3.6.0/bin/openssl`.
    static func homebrewFormula(resolvedPath: String) -> String? {
        firstMatch(#"/Cellar/([^/]+)/"#, in: resolvedPath)?.first
    }

    /// Who installed a tool, from where it lives.
    static func origin(forPath path: String) -> String {
        if isSystemPath(path) { return "Part of macOS" }
        let sources: [(String, String)] = [
            ("/.nvm/", "nvm"), ("/.volta/", "Volta"), ("/fnm/", "fnm"), ("/uv/python/", "uv"), ("/.pyenv/", "pyenv"),
            ("/.rbenv/", "rbenv"), ("Python.framework", "python.org"), ("conda3/", "Conda"), ("miniforge3/", "Conda"),
            ("/MacGPG2/", "GPG Suite"), ("/usr/local/go/", "Go installer"), ("/opt/homebrew/", "Homebrew"), ("/usr/local/", "Homebrew")
        ]
        return sources.first { path.contains($0.0) }?.1 ?? "Installed tool"
    }

    // MARK: macOS and browsers

    /// `allowsClassicalFallback` is Apple's temporary
    /// `com.apple.network.tls AllowPQTLSFallback` workaround.
    static func macOS(version: OperatingSystemVersion, allowsClassicalFallback: Bool = false) -> PostQuantumFinding {
        let display = "\(version.majorVersion).\(version.minorVersion)" + (version.patchVersion > 0 ? ".\(version.patchVersion)" : "")
        guard version.majorVersion >= macOSMajor else {
            return PostQuantumFinding(
                id: "macos", name: "macOS networking", kind: .system, version: display, path: nil, status: .actionNeeded,
                summary: "macOS \(display) uses classical key exchange in system TLS, which Safari, Mail and most apps use.",
                action: "Update to macOS 26 or later. Apps that use Apple's networking gain post-quantum TLS with it.",
                fix: .macOSUpdate
            )
        }
        if allowsClassicalFallback {
            return PostQuantumFinding(
                id: "macos", name: "macOS networking", kind: .system, version: display, path: nil, status: .actionNeeded,
                summary: "Post-quantum TLS is on, but AllowPQTLSFallback lets connections retry with classical key exchange, which an attacker on the network can force.",
                action: "Remove the setting once the servers you use work without it.",
                copyableFix: "defaults delete com.apple.network.tls AllowPQTLSFallback"
            )
        }
        return PostQuantumFinding(
            id: "macos", name: "macOS networking", kind: .system, version: display, path: nil, status: .ready,
            summary: "URLSession and the Network framework offer X25519MLKEM768 in TLS 1.3, so Safari, Mail and most apps use post-quantum key exchange with servers that support it."
        )
    }

    enum BrowserEngine: Sendable { case chromium, gecko, webKit }

    static func browserEngine(bundleIdentifier: String) -> BrowserEngine? {
        let identifier = bundleIdentifier.lowercased()
        // The browser or one of its channels, such as com.google.Chrome.beta.
        // Web-app shims (com.google.Chrome.app.<id>) are apps, not browsers.
        func matches(_ base: String) -> Bool {
            identifier == base || (identifier.hasPrefix(base + ".")
                && ["beta", "dev", "canary", "nightly"].contains(identifier.dropFirst(base.count + 1)))
        }
        // Brave's version starts with its Chromium major, as in 158.1.100.62.
        if ["com.google.chrome", "com.microsoft.edgemac", "com.brave.browser", "org.chromium.chromium"]
            .contains(where: matches) { return .chromium }
        if identifier.hasPrefix("org.mozilla.firefox") || identifier == "org.mozilla.nightly" { return .gecko }
        if identifier == "com.apple.safari" || identifier == "com.apple.safaritechnologypreview" { return .webKit }
        return nil
    }

    /// `policyDisabled` is true when a PostQuantumKeyAgreementEnabled policy
    /// or Firefox's security.tls.enable_kyber preference turns it off.
    /// Safari uses macOS networking, and Apple ships Safari 26 to macOS 14 and
    /// 15 too, so WebKit browsers are judged by `macOSMajor`, not their own version.
    static func browser(bundleIdentifier: String?, name: String, version: String, path: String,
                        policyDisabled: Bool = false, macOSMajor operatingSystemMajor: Int? = nil) -> PostQuantumFinding? {
        guard let identifier = bundleIdentifier, let engine = browserEngine(bundleIdentifier: identifier) else { return nil }
        let minimum: Int
        let updateHint: String
        switch engine {
        case .chromium:
            minimum = chromiumMajor
            updateHint = "Update \(name) to a release based on Chromium \(chromiumMajor) or later."
        case .gecko:
            minimum = firefoxMajor
            updateHint = "Update \(name) to version \(firefoxMajor) or later."
        case .webKit:
            minimum = macOSMajor
            updateHint = "Safari updates with macOS. Update to macOS 26 or later."
        }
        let id = "app|" + path
        let judged = engine == .webKit ? operatingSystemMajor : majorVersion(version)
        guard let major = judged else {
            return PostQuantumFinding(id: id, name: name, kind: .browser, version: version, path: path,
                                      status: .unknown, summary: "Upkeep could not read this browser's version.")
        }
        guard major >= minimum else {
            return PostQuantumFinding(id: id, name: name, kind: .browser, version: version, path: path, status: .actionNeeded,
                                      summary: engine == .webKit
                                        ? "Safari uses macOS networking, which uses classical key exchange before macOS \(macOSMajor)."
                                        : "This version uses classical key exchange for HTTPS.",
                                      action: updateHint,
                                      fix: engine == .webKit ? .macOSUpdate : nil)
        }
        if policyDisabled {
            return PostQuantumFinding(
                id: id, name: name, kind: .browser, version: version, path: path, status: .actionNeeded,
                summary: "Post-quantum key exchange is turned off by a policy or preference.",
                action: engine == .gecko
                    ? "In about:config, reset security.tls.enable_kyber, or ask your administrator to remove the PostQuantumKeyAgreementEnabled policy."
                    : "Ask your administrator to remove the PostQuantumKeyAgreementEnabled policy, or remove it from this Mac's managed preferences."
            )
        }
        return PostQuantumFinding(id: id, name: name, kind: .browser, version: version, path: path, status: .ready,
                                  summary: "Offers X25519MLKEM768 for TLS 1.3 by default.")
    }

    // MARK: SSH

    /// `versionOutput` is `ssh -V`, `supportedKex` is `ssh -Q kex`, and
    /// `effectiveConfig` is `ssh -G <host>`, which shows the order this
    /// client offers key exchange in after every config file is applied.
    /// `legacyFixWithHostOverrides` is true when Upkeep 0.26.0 or 0.26.1 put
    /// the setting at the top of ~/.ssh/config and a Host block sets its own
    /// KexAlgorithms, which that line silently overrides. `fixApplied` is
    /// true when Upkeep's block is already at the end of ~/.ssh/config.
    /// Whether an ssh knows ML-KEM, from `ssh -Q kex` or else its version.
    static func sshSupportsMLKEM(versionOutput: String, supportedKex: String?) -> Bool? {
        let supported = Set((supportedKex ?? "").split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) })
        guard supported.isEmpty else { return supported.contains { $0.hasPrefix("mlkem") } }
        return openSSHVersion(in: versionOutput).map { VersionComparator.compare($0, openSSHVersion) != .orderedAscending }
    }

    /// `fixWouldWork` is whether ~/.ssh/config with Upkeep's block added
    /// offers ML-KEM first, or nil when that couldn't be read.
    /// `clientsWithoutMLKEM` lists other ssh copies on this Mac that read the
    /// same file and would refuse to run with the setting.
    static func ssh(path: String, versionOutput: String, supportedKex: String?, effectiveConfig: String?,
                    homebrewFormula: String? = nil, legacyFixWithHostOverrides: Bool = false,
                    fixApplied: Bool = false, fixWouldWork: Bool? = nil,
                    clientsWithoutMLKEM: [String] = []) -> PostQuantumFinding {
        let version = openSSHVersion(in: versionOutput)
        let supportsMLKEM = sshSupportsMLKEM(versionOutput: versionOutput, supportedKex: supportedKex)
        let id = "ssh|" + path
        let system = isSystemPath(path)
        let name = "SSH"

        guard let supportsMLKEM else {
            return PostQuantumFinding(id: id, name: name, kind: .ssh, version: nil, path: path, status: .unknown,
                                      summary: "Upkeep could not read this SSH client's version.")
        }
        guard supportsMLKEM else {
            return PostQuantumFinding(
                id: id, name: name, kind: .ssh, version: version, path: path, status: .actionNeeded,
                summary: "This OpenSSH has no ML-KEM key exchange." + (fixApplied
                    ? " It refuses to run while ~/.ssh/config has Upkeep's post-quantum setting, because it doesn't know the algorithm. Update it, or undo the setting."
                    : ""),
                action: system ? "Update macOS, or install OpenSSH 10 or later with Homebrew."
                    : "Update OpenSSH to 10.0 or later.",
                copyableFix: system ? "brew install openssh" : nil,
                fix: system ? .macOSUpdate : nil,
                homebrewFormulae: homebrewFormula.map { [$0] } ?? []
            )
        }

        let offered = kexAlgorithms(inEffectiveConfig: effectiveConfig ?? "")
        guard let first = offered.first else {
            return PostQuantumFinding(id: id, name: name, kind: .ssh, version: version, path: path, status: .unknown,
                                      summary: "Supports ML-KEM key exchange, but Upkeep could not read the order it is offered in.")
        }
        if first.hasPrefix("mlkem"), legacyFixWithHostOverrides {
            return PostQuantumFinding(
                id: id, name: name, kind: .ssh, version: version, path: path, status: .actionNeeded,
                summary: "An earlier Upkeep fix sits at the top of ~/.ssh/config, so your Host blocks' own KexAlgorithms settings are ignored. Older servers that need them may not connect.",
                action: "Apply Fix moves the setting to the end of ~/.ssh/config, where your Host blocks keep their own settings.",
                copyableFix: sshConfigBlock, fix: .sshConfig
            )
        }
        if first.hasPrefix("mlkem") {
            return PostQuantumFinding(id: id, name: name, kind: .ssh, version: version, path: path, status: .ready,
                                      summary: "Offers \(first) first, so servers that support it use post-quantum key exchange.")
        }
        var reason = orderProblem(offered, subject: "Your SSH config")
        if system && first == "ecdh-sha2-nistp256" && offered.contains(where: { $0.hasPrefix("mlkem") }) {
            reason += " macOS sets this order in /etc/ssh/crypto.conf."
        }
        if fixApplied || fixWouldWork == false {
            // ssh keeps the first KexAlgorithms it reads, so an earlier line
            // in ~/.ssh/config (or a file it includes) wins over Upkeep's block.
            return PostQuantumFinding(
                id: id, name: name, kind: .ssh, version: version, path: path, status: .actionNeeded,
                summary: orderProblem(offered, subject: "Your SSH config") + (fixApplied
                    ? " Upkeep's block at the end of ~/.ssh/config has no effect, because an earlier KexAlgorithms line comes first."
                    : " An earlier KexAlgorithms line in ~/.ssh/config, or a file it includes, sets this, so a block at the end of the file would have no effect."),
                action: "Remove the earlier KexAlgorithms line from ~/.ssh/config or a file it includes, or add ^mlkem768x25519-sha256 to the start of its list."
            )
        }
        let others = clientsWithoutMLKEM.filter { $0 != path }
        if !others.isEmpty {
            return PostQuantumFinding(
                id: id, name: name, kind: .ssh, version: version, path: path, status: .actionNeeded,
                summary: reason,
                action: "Upkeep doesn't add the setting to ~/.ssh/config, because \(others.formatted()) on this Mac \(others.count == 1 ? "reads" : "read") that file too and \(others.count == 1 ? "doesn't" : "don't") know ML-KEM, so \(others.count == 1 ? "it" : "they") would refuse to run. Update or remove \(others.count == 1 ? "it" : "them"), then check again."
            )
        }
        return PostQuantumFinding(
            id: id, name: name, kind: .ssh, version: version, path: path, status: .actionNeeded,
            summary: reason,
            action: "Add these lines to the end of ~/.ssh/config. Host blocks above keep their own settings, and this takes priority over the system file.",
            copyableFix: sshConfigBlock, fix: .sshConfig
        )
    }

    /// The config with each Include followed, as ssh reads it: relative paths
    /// are in ~/.ssh, globs match in sorted order, and nesting stops at 16.
    static func expandingIncludes(_ config: String, sshDirectory: String, home: String,
                                  glob: (String) -> [String], read: (String) -> String?, depth: Int = 0) -> String {
        guard depth < 16, config.range(of: "include", options: .caseInsensitive) != nil else { return config }
        var lines: [String] = []
        for line in config.split(separator: "\n", omittingEmptySubsequences: false) {
            lines.append(String(line))
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard let keyword = trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "=" }).first,
                  keyword.lowercased() == "include" else { continue }
            let values = trimmed.dropFirst(keyword.count)
                .drop { $0 == " " || $0 == "\t" || $0 == "=" }
                .split(whereSeparator: { $0 == " " || $0 == "\t" })
                .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"")) }
                .prefix { !$0.hasPrefix("#") }
            for value in values where !value.isEmpty {
                let expanded = value.hasPrefix("~/") ? home + value.dropFirst() : value
                let pattern = expanded.hasPrefix("/") ? expanded : sshDirectory + "/" + expanded
                for file in glob(pattern).sorted() {
                    guard let text = read(file) else { continue }
                    lines.append(expandingIncludes(text, sshDirectory: sshDirectory, home: home,
                                                   glob: glob, read: read, depth: depth + 1))
                }
            }
        }
        return lines.joined(separator: "\n")
    }

    /// Whether the config sets KexAlgorithms anywhere besides Upkeep's own lines.
    static func hasOtherKexAlgorithms(inConfig config: String) -> Bool {
        config.split(whereSeparator: \.isNewline).contains { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            return !trimmed.hasPrefix("#") && trimmed.lowercased().hasPrefix("kexalgorithms")
                && trimmed != sshConfigFix
        }
    }

    /// A Host block in ~/.ssh/config whose key exchange differs from the
    /// global order. Returns nil when the host follows the global order or
    /// offers ML-KEM first.
    static func sshHost(alias: String, effectiveConfig: String, globalKex: [String]) -> PostQuantumFinding? {
        let offered = kexAlgorithms(inEffectiveConfig: effectiveConfig)
        guard let first = offered.first, offered != globalKex, !first.hasPrefix("mlkem") else { return nil }
        return PostQuantumFinding(
            id: "ssh-host|" + alias, name: "SSH host “\(alias)”", kind: .ssh, version: nil, path: nil, status: .actionNeeded,
            summary: orderProblem(offered, subject: "This host's settings"),
            action: "Edit the KexAlgorithms line in this host's block in ~/.ssh/config. If the server is old, check it supports ML-KEM first with Test Server.",
            copyableFix: sshConfigFix
        )
    }

    private static func orderProblem(_ offered: [String], subject: String) -> String {
        guard let first = offered.first else { return "" }
        if first.hasPrefix("sntrup") {
            return "\(subject) offers \(first) first. It resists quantum attacks but is not a NIST standard."
        }
        if !offered.contains(where: { $0.hasPrefix("mlkem") }) {
            return "\(subject) leaves out ML-KEM, so every connection uses classical key exchange (\(first))."
        }
        return "\(subject) offers classical \(first) before ML-KEM, so most servers will choose it and skip post-quantum key exchange."
    }

    static func openSSHVersion(in output: String) -> String? {
        firstMatch(#"OpenSSH_(\d+\.\d+)(?:p\d+)?"#, in: output)?.first
    }

    static func kexAlgorithms(inEffectiveConfig config: String) -> [String] {
        for line in config.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: " ", maxSplits: 1)
            guard parts.count == 2, parts[0].lowercased() == "kexalgorithms" else { continue }
            return parts[1].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        return []
    }

    /// Concrete aliases from `Host` lines in an SSH config. Patterns with
    /// wildcards or negation can't be named, so they are left out.
    static func sshHostAliases(inConfig config: String, limit: Int = 25) -> [String] {
        var aliases: [String] = []
        for line in config.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard let keyword = trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "=" }).first,
                  keyword.lowercased() == "host" else { continue }
            // ssh treats a word starting with # as the start of a comment.
            let values = trimmed.dropFirst(keyword.count)
                .drop { $0 == " " || $0 == "\t" || $0 == "=" }
                .split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
                .prefix { !$0.hasPrefix("#") }
            for value in values where !value.contains(where: { "*?!\"".contains($0) }) && isSafeHostName(value)
                && !aliases.contains(value) {
                aliases.append(value)
            }
        }
        return Array(aliases.prefix(limit))
    }

    /// Host names passed to ssh or openssl: no option-like or shell-like text.
    static func isSafeHostName(_ host: String) -> Bool {
        guard !host.isEmpty, host.count <= 253, !host.hasPrefix("-") else { return false }
        return host.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || ".-_:@[]".contains($0)) }
    }

    // MARK: TLS tools and runtimes

    /// `openssl version` and `curl -V`.
    static func tlsTool(name: String, path: String, output: String, homebrewFormula: String? = nil) -> PostQuantumFinding {
        let system = isSystemPath(path)
        let displayName = name
        let id = "tool|\(name.lowercased())|" + path
        guard let library = TLSLibrary.parse(output) else {
            return PostQuantumFinding(id: id, name: displayName, kind: .tlsTool, version: nil, path: path, status: .unknown,
                                      summary: "Upkeep could not tell which TLS library this \(name) uses.")
        }
        let version = name == "curl" ? curlVersion(in: output).map { "\($0) · \(library.display)" } ?? library.display : library.display
        var finding = libraryFinding(id: id, name: displayName, kind: .tlsTool, version: version, path: path, library: library,
                                     upgrade: system
                                         ? "This copy updates only with macOS. Homebrew's \(name) uses OpenSSL 3.5 or later."
                                         : "Update \(name) so it uses OpenSSL 3.5 or later.",
                                     systemOwned: system, homebrewFormula: homebrewFormula)
        if system, finding.status == .limited {
            finding.copyableFix = name == "curl" ? "brew install curl" : "brew install openssl@3"
        }
        return finding
    }

    /// `node -p "process.version + ' ' + process.versions.openssl"`.
    static func node(path: String, output: String, homebrewFormula: String? = nil) -> PostQuantumFinding {
        let parts = output.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ")
        let nodeVersion = parts.first.map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: "v")) }
        let library = parts.count > 1 ? TLSLibrary.parse("OpenSSL " + parts[1]) : nil
        return runtimeFinding(id: "node|" + path, name: "Node.js", path: path,
                              version: nodeVersion, library: library,
                              upgrade: "Install a Node.js release built with OpenSSL 3.5 or later. Newer patches of an older major release may keep an older OpenSSL.",
                              homebrewFormula: homebrewFormula)
    }

    /// Two lines: the Python version, then `ssl.OPENSSL_VERSION`.
    static func python(path: String, output: String, homebrewFormula: String? = nil) -> PostQuantumFinding {
        let lines = output.split(whereSeparator: \.isNewline).map(String.init)
        return runtimeFinding(id: "python|" + path, name: "Python", path: path,
                              version: lines.first, library: lines.dropFirst().first.flatMap(TLSLibrary.parse),
                              upgrade: "Install a Python build linked to OpenSSL 3.5 or later.",
                              homebrewFormula: homebrewFormula)
    }

    /// Two lines: `RUBY_VERSION`, then `OpenSSL::OPENSSL_LIBRARY_VERSION`.
    static func ruby(path: String, output: String, homebrewFormula: String? = nil) -> PostQuantumFinding {
        let lines = output.split(whereSeparator: \.isNewline).map(String.init)
        return runtimeFinding(id: "ruby|" + path, name: "Ruby", path: path,
                              version: lines.first, library: lines.dropFirst().first.flatMap(TLSLibrary.parse),
                              upgrade: "Reinstall this Ruby against OpenSSL 3.5 or later.",
                              homebrewFormula: homebrewFormula)
    }

    /// `go version`: Go's own crypto/tls offers X25519MLKEM768 by default from 1.24.
    static func go(path: String, output: String, homebrewFormula: String? = nil) -> PostQuantumFinding {
        guard let version = firstMatch(#"go(\d+\.\d+(?:\.\d+)?)"#, in: output)?.first else {
            return PostQuantumFinding(id: "go|" + path, name: "Go", kind: .runtime, version: nil, path: path, status: .unknown,
                                      summary: "Upkeep could not read this Go version.")
        }
        let ready = VersionComparator.compare(version, goVersion) != .orderedAscending
        return PostQuantumFinding(
            id: "go|" + path, name: "Go", kind: .runtime, version: version, path: path,
            status: ready ? .ready : .actionNeeded,
            summary: ready
                ? "crypto/tls offers X25519MLKEM768 by default to programs whose go.mod says go \(goVersion) or later. Older go lines keep classical key exchange."
                : "crypto/tls in this Go uses classical key exchange by default.",
            action: ready ? nil : "Update Go to \(goVersion) or later, set go \(goVersion) or later in each program's go.mod, then rebuild it.",
            homebrewFormulae: homebrewFormula.map { [$0] } ?? []
        )
    }

    /// `gpg --version`.
    static func gnuPG(path: String, output: String, homebrewFormula: String? = nil) -> PostQuantumFinding {
        let id = "gpg|" + path
        guard let version = firstMatch(#"\(GnuPG[^)]*\)\s+(\d+\.\d+(?:\.\d+)?)"#, in: output)?.first else {
            return PostQuantumFinding(id: id, name: "GnuPG", kind: .encryption, version: nil, path: path, status: .unknown,
                                      summary: "Upkeep could not read this GnuPG version.")
        }
        let ready = VersionComparator.compare(version, gnuPGVersion) != .orderedAscending
        return PostQuantumFinding(
            id: id, name: "GnuPG", kind: .encryption, version: version, path: path,
            status: ready ? .ready : .actionNeeded,
            summary: ready
                ? "Supports Kyber (ML-KEM) encryption keys. Existing keys stay classical until you add a Kyber subkey."
                : "This GnuPG can't create or use Kyber (ML-KEM) encryption keys.",
            action: ready ? nil : "Update GnuPG to \(gnuPGVersion) or later, then add a Kyber subkey with gpg --edit-key.",
            homebrewFormulae: homebrewFormula.map { [$0] } ?? []
        )
    }

    private static func runtimeFinding(id: String, name: String, path: String, version: String?,
                                       library: TLSLibrary?, upgrade: String, homebrewFormula: String?) -> PostQuantumFinding {
        guard let library else {
            return PostQuantumFinding(id: id, name: name, kind: .runtime, version: version, path: path, status: .unknown,
                                      summary: "Upkeep could not tell which TLS library this \(name) uses.")
        }
        let display = [version, library.display].compactMap { $0 }.joined(separator: " · ")
        return libraryFinding(id: id, name: name, kind: .runtime, version: display, path: path, library: library,
                              upgrade: upgrade, systemOwned: false, homebrewFormula: homebrewFormula)
    }

    private static func libraryFinding(id: String, name: String, kind: PostQuantumComponentKind, version: String,
                                       path: String, library: TLSLibrary, upgrade: String,
                                       systemOwned: Bool, homebrewFormula: String?) -> PostQuantumFinding {
        switch library.supportsMLKEM {
        case true?:
            return PostQuantumFinding(id: id, name: name, kind: kind, version: version, path: path, status: .ready,
                                      summary: "\(library.display) supports ML-KEM key exchange in TLS 1.3.")
        case false?:
            // Homebrew tools link Homebrew's openssl@3, so updating it can fix them too.
            var formulae = homebrewFormula.map { [$0] } ?? []
            if homebrewFormula != nil, library.family == .openSSL, !formulae.contains("openssl@3") { formulae.append("openssl@3") }
            return PostQuantumFinding(id: id, name: name, kind: kind, version: version, path: path,
                                      status: systemOwned ? .limited : .actionNeeded,
                                      summary: "\(library.display) has no ML-KEM key exchange.", action: upgrade,
                                      homebrewFormulae: formulae)
        case nil:
            return PostQuantumFinding(id: id, name: name, kind: kind, version: version, path: path, status: .unknown,
                                      summary: "Upkeep can't tell whether this \(library.family.rawValue) build supports ML-KEM.")
        }
    }

    private static func curlVersion(in output: String) -> String? {
        let first = output.split(whereSeparator: \.isNewline).first ?? ""
        let parts = first.split(separator: " ")
        return parts.count > 1 && parts[0] == "curl" ? String(parts[1]) : nil
    }

    // MARK: Apps and web servers

    /// Electron 34 (Chromium 132) is the first Electron whose Chromium
    /// offers X25519MLKEM768 by default; Chromium 131 switched to it.
    static let electronMajor = 34
    /// Caddy 2.10 is built with Go 1.24, which offers X25519MLKEM768.
    static let caddyVersion = "2.10"
    static let nginxCurveFix = "ssl_ecdh_curve X25519MLKEM768:X25519:prime256v1;"

    /// An app built on Electron, from the version of its bundled Electron Framework.
    static func electronApp(name: String, path: String, electronVersion: String) -> PostQuantumFinding {
        let id = "electron|" + path
        guard let major = majorVersion(electronVersion) else {
            return PostQuantumFinding(id: id, name: name, kind: .app, version: nil, path: path, status: .unknown,
                                      summary: "Upkeep could not read the Electron version this app is built on.")
        }
        let display = "Electron \(electronVersion)"
        guard major >= electronMajor else {
            return PostQuantumFinding(
                id: id, name: name, kind: .app, version: display, path: path, status: .actionNeeded,
                summary: "Built on \(display), which is no longer supported and uses classical key exchange for its web requests.",
                action: "Update \(name). Releases built on Electron \(electronMajor) or later offer ML-KEM. If no update exists, ask the developer to move to a supported Electron."
            )
        }
        return PostQuantumFinding(
            id: id, name: name, kind: .app, version: display, path: path, status: .ready,
            summary: "Built on \(display), whose Chromium networking offers X25519MLKEM768. Requests the app makes from its Node.js side can still be classical."
        )
    }

    /// `caddy version`, such as "v2.10.0 h1:…".
    static func caddy(path: String, output: String, homebrewFormula: String? = nil) -> PostQuantumFinding {
        let id = "caddy|" + path
        guard let version = firstMatch(#"v?(\d+\.\d+(?:\.\d+)?)"#, in: output)?.first else {
            return PostQuantumFinding(id: id, name: "Caddy", kind: .server, version: nil, path: path, status: .unknown,
                                      summary: "Upkeep could not read this Caddy version.")
        }
        let ready = VersionComparator.compare(version, caddyVersion) != .orderedAscending
        return PostQuantumFinding(
            id: id, name: "Caddy", kind: .server, version: version, path: path, status: ready ? .ready : .actionNeeded,
            summary: ready ? "Built with Go 1.24 or later, so sites it serves offer X25519MLKEM768."
                : "Built with an older Go, so sites it serves use classical key exchange.",
            action: ready ? nil : "Update Caddy to \(caddyVersion) or later.",
            homebrewFormulae: homebrewFormula.map { [$0] } ?? []
        )
    }

    /// `nginx -V`, plus the `ssl_ecdh_curve` values found in its config.
    static func nginx(path: String, output: String, configuredCurves: [String], homebrewFormula: String? = nil) -> PostQuantumFinding {
        let id = "nginx|" + path
        let version = firstMatch(#"nginx/(\d+\.\d+(?:\.\d+)?)"#, in: output)?.first
        // After a library update, nginx runs with a newer OpenSSL than it was
        // built with: "(running with OpenSSL 3.5.0 …)". The running one counts.
        let running = output.components(separatedBy: "running with").dropFirst().first
        let built = output.components(separatedBy: "built with").dropFirst().first
        guard let library = running.flatMap(TLSLibrary.parse) ?? TLSLibrary.parse(built ?? output) else {
            return PostQuantumFinding(id: id, name: "nginx", kind: .server, version: version, path: path, status: .unknown,
                                      summary: "Upkeep could not tell which TLS library this nginx uses.")
        }
        let display = [version, library.display].compactMap { $0 }.joined(separator: " · ")
        guard library.supportsMLKEM == true else {
            var formulae = homebrewFormula.map { [$0] } ?? []
            if homebrewFormula != nil, !formulae.contains("openssl@3") { formulae.append("openssl@3") }
            return PostQuantumFinding(id: id, name: "nginx", kind: .server, version: display, path: path, status: .actionNeeded,
                                      summary: "Built with \(library.display), which has no ML-KEM, so sites it serves use classical key exchange.",
                                      action: "Update nginx to a build linked to OpenSSL 3.5 or later.", homebrewFormulae: formulae)
        }
        if let limited = configuredCurves.first(where: { !$0.lowercased().contains("mlkem") }) {
            return PostQuantumFinding(
                id: id, name: "nginx", kind: .server, version: display, path: path, status: .actionNeeded,
                summary: "Your config sets ssl_ecdh_curve \(limited), which leaves out ML-KEM.",
                action: "Change ssl_ecdh_curve in your nginx config, then reload nginx.",
                copyableFix: nginxCurveFix
            )
        }
        return PostQuantumFinding(id: id, name: "nginx", kind: .server, version: display, path: path, status: .ready,
                                  summary: "Built with \(library.display), which offers X25519MLKEM768 to clients that support it.")
    }

    /// `ssl_ecdh_curve` values in an nginx config file.
    static func nginxCurves(inConfig config: String) -> [String] {
        config.split(whereSeparator: \.isNewline).compactMap { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.hasPrefix("#"), trimmed.hasPrefix("ssl_ecdh_curve") else { return nil }
            // The value ends at ";"; anything after it, such as a comment, is ignored.
            let statement = trimmed.dropFirst("ssl_ecdh_curve".count)
                .split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
            let value = (statement.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
                .trimmingCharacters(in: .whitespaces)
            return value.isEmpty || value == "auto" ? nil : value
        }
    }

    // MARK: Storage

    /// `fdesetup status`. FileVault uses AES-XTS with 256-bit keys, which is
    /// already quantum-safe, so only turning it on matters.
    static func fileVault(output: String) -> PostQuantumFinding {
        let on = output.contains("FileVault is On")
        let off = output.contains("FileVault is Off")
        guard on || off else {
            return PostQuantumFinding(id: "filevault", name: "FileVault", kind: .storage, version: nil, path: nil, status: .unknown,
                                      summary: "Upkeep could not read FileVault's status.")
        }
        return PostQuantumFinding(
            id: "filevault", name: "FileVault", kind: .storage, version: on ? "On" : "Off", path: nil,
            status: on ? .ready : .actionNeeded,
            summary: on ? "Your disk is encrypted with AES-256, which is already quantum-safe."
                : "Your disk is not encrypted, so anyone with the Mac can read its files.",
            action: on ? nil : "Turn on FileVault in System Settings › Privacy & Security.",
            fix: on ? nil : .openSettings("x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?FileVault")
        )
    }

    /// Spotlight hides files from apps that may not read their folder, so
    /// the search can't promise to have seen everything.
    static let databaseDumpScopeNote = "Spotlight shows Upkeep only folders it may read, so dumps in Documents, Desktop or Downloads are included only when Upkeep has access to them in System Settings › Privacy & Security › Files & Folders."

    /// Smallest dump worth reporting; schema files and fixtures are smaller.
    static let databaseDumpMinimumBytes: Int64 = 10 * 1_024 * 1_024

    /// Paths and sizes from `mdfind -attr kMDItemFSSize`, whose lines read
    /// "path   kMDItemFSSize = 123". Lines without a size are left out.
    static func spotlightSizes(_ output: String) -> [(path: String, bytes: Int64)] {
        output.split(whereSeparator: \.isNewline).compactMap { line in
            guard let marker = line.range(of: "kMDItemFSSize = ", options: .backwards),
                  let bytes = Int64(line[marker.upperBound...].trimmingCharacters(in: .whitespaces)) else { return nil }
            let path = line[..<marker.lowerBound].trimmingCharacters(in: .whitespaces)
            return path.isEmpty ? nil : (path: path, bytes: bytes)
        }
    }

    /// Database dumps found by Spotlight in the home folder, with their sizes.
    /// nil when Spotlight could not be searched.
    static func databaseDumps(_ dumps: [(path: String, bytes: Int64)]?) -> PostQuantumFinding {
        guard let dumps else {
            return PostQuantumFinding(id: "dumps", name: "Database dumps", kind: .storage, version: nil, path: nil, status: .unknown,
                                      summary: "Spotlight could not be searched for database dumps.")
        }
        let large = dumps.filter { $0.bytes >= databaseDumpMinimumBytes }.sorted { $0.bytes > $1.bytes }
        guard !large.isEmpty else {
            return PostQuantumFinding(id: "dumps", name: "Database dumps", kind: .storage, version: nil, path: nil, status: .ready,
                                      summary: "Spotlight found no large .sql, .sql.gz or .dump files in your home folder. " + databaseDumpScopeNote)
        }
        let total = ByteCountFormatter.string(fromByteCount: large.reduce(0) { $0 + $1.bytes }, countStyle: .file)
        return PostQuantumFinding(
            id: "dumps", name: "Database dumps", kind: .storage,
            version: "\(large.count) \(large.count == 1 ? "file" : "files") · \(total)", path: nil, status: .actionNeeded,
            summary: "Unencrypted database dumps sit in your home folder. Backups, sync and anyone with the file can read them, now or later. " + databaseDumpScopeNote,
            action: "Delete dumps you no longer need. Encrypt the rest, for example with gpg or age, or keep them on an encrypted volume.",
            files: large.prefix(20).map(\.path)
        )
    }

    // MARK: Firefox preferences

    /// True when a Firefox profile's prefs.js turns off ML-KEM key exchange.
    static func firefoxPrefsDisablePostQuantum(_ prefs: String) -> Bool {
        prefs.split(whereSeparator: \.isNewline).contains { line in
            let compact = line.replacingOccurrences(of: " ", with: "")
            return compact.hasPrefix("user_pref(\"security.tls.enable_kyber\",false)")
        }
    }
}

import Foundation

/// Tests servers the person names. Unlike the readiness check, this connects
/// to them, so it only runs from the Test Server sheet.
///
/// Each server gets two probes, as a TLS audit would: one offering ML-KEM
/// first with classical fallbacks, to see what the server picks, and one
/// offering only ML-KEM, to see whether it supports it at all. Direct TLS
/// servers also get TLSHelloProbe's checks for bugs that break
/// post-quantum clients.
struct PostQuantumServerTester: Sendable {
    enum ServerProtocol: String, CaseIterable, Identifiable, Sendable {
        case https = "HTTPS"
        case ssh = "SSH"
        case postgres = "PostgreSQL"
        case mysql = "MySQL"
        case smtp = "SMTP"
        case imap = "IMAP"

        var id: Self { self }

        var defaultPort: Int {
            switch self {
            case .https: 443
            case .ssh: 22
            case .postgres: 5432
            case .mysql: 3306
            case .smtp: 587
            case .imap: 143
            }
        }

        /// `openssl s_client -starttls` name, and the suffix in saved targets.
        var key: String {
            switch self {
            case .https: "https"
            case .ssh: "ssh"
            case .postgres: "postgres"
            case .mysql: "mysql"
            case .smtp: "smtp"
            case .imap: "imap"
            }
        }

        var startTLS: String? { self == .https || self == .ssh ? nil : key }

        /// The port a mail protocol uses with TLS from the start, not STARTTLS.
        var implicitTLSPort: Int? {
            switch self {
            case .smtp: 465
            case .imap: 993
            default: nil
            }
        }

        init?(key: String) {
            guard let match = Self.allCases.first(where: { $0.key == key.lowercased() }) else { return nil }
            self = match
        }
    }

    struct Target: Hashable, Sendable {
        let host: String
        /// nil when none was typed. SSH then uses the Port in ~/.ssh/config.
        let explicitPort: Int?
        let protocolName: ServerProtocol

        init(host: String, port: Int?, protocolName: ServerProtocol) {
            self.host = host
            // "github.com:443" is the same server as "github.com". SSH keeps a
            // typed 22, because without one ssh uses the Port in ~/.ssh/config.
            self.explicitPort = protocolName != .ssh && port == protocolName.defaultPort ? nil : port
            self.protocolName = protocolName
        }

        var port: Int { explicitPort ?? protocolName.defaultPort }

        /// IPv6 addresses go in brackets wherever a port follows.
        var bracketedHost: String { host.contains(":") ? "[\(host)]" : host }

        /// "host:port:protocol", or "host:protocol" without a typed port: the
        /// form saved servers are stored in.
        var key: String {
            explicitPort.map { "\(bracketedHost):\($0):\(protocolName.key)" } ?? "\(bracketedHost):\(protocolName.key)"
        }

        /// TLS from the first byte: HTTPS, and mail on its implicit-TLS ports
        /// (SMTP 465, IMAP 993, POP3 995), which don't answer STARTTLS.
        var usesDirectTLS: Bool {
            protocolName == .https || (protocolName.startTLS != nil && [465, 993, 995].contains(port))
        }

        /// "host:port", or just the host for SSH without a typed port.
        var display: String {
            if explicitPort == nil && protocolName == .ssh { return host }
            return "\(bracketedHost):\(port.formatted(.number.grouping(.never)))"
        }
    }

    struct Result: Identifiable, Hashable, Sendable {
        let id = UUID()
        let target: Target
        /// The key exchange the server chose when ML-KEM was offered first.
        let negotiated: String?
        let isPostQuantum: Bool?
        /// Whether the server completes a handshake offering only ML-KEM.
        let supportsMLKEM: Bool?
        var tlsVersion: String?
        var cipher: String?
        /// The certificate or host key signature, which stays classical for now.
        var signature: String?
        /// When the server's certificate expires. Read for HTTPS and other
        /// direct TLS servers.
        var certificateExpires: Date?
        var certificateIssuer: String?
        /// Why clients won't trust the certificate, if they won't.
        var certificateProblem: TLSCertificateProblem?
        var certificateTrusted: Bool?
        let message: String
        let testedAt: Date
        /// false when the input wasn't a host name, so there is nothing to save.
        var isValidTarget = true
        /// Server bugs that break post-quantum clients, as Cloudflare Radar
        /// reports them. Checked only for TLS 1.3 servers tested directly.
        var tlsBugs: [TLSHelloProbe.Bug] = []
        var checkedTLSBugs: [TLSHelloProbe.Bug] = []

        var status: PostQuantumStatus {
            if isPostQuantum == true { return .ready }
            if supportsMLKEM == true || negotiated?.hasPrefix("sntrup") == true { return .limited }
            if isPostQuantum == false { return .actionNeeded }
            return .unknown
        }

        var statusTitle: String {
            switch status {
            case .ready: "Post-quantum"
            case .limited: supportsMLKEM == true ? "Not preferred" : "Not NIST standard"
            case .actionNeeded: "Classical only"
            case .unknown: "Couldn’t test"
            }
        }

        /// Certificates this close to expiry get a warning.
        static let certificateWarningDays = 14

        /// Says when the certificate has expired or expires within two weeks.
        func certificateWarning(now: Date = Date(), subject: String = "The certificate") -> String? {
            guard let expires = certificateExpires else { return nil }
            let date = expires.formatted(date: .abbreviated, time: .omitted)
            if expires <= now { return "\(subject) expired on \(date), so clients refuse to connect." }
            let days = Calendar.current.dateComponents([.day], from: now, to: expires).day ?? 0
            guard days < Self.certificateWarningDays else { return nil }
            switch days {
            case 0: return "\(subject) expires today."
            case 1: return "\(subject) expires tomorrow, on \(date)."
            default: return "\(subject) expires in \(days) days, on \(date)."
            }
        }
    }

    /// Runs a command and returns its combined output even when it exits
    /// with an error, as `ssh` does after key exchange when login is refused.
    var run: @Sendable (_ executable: String, _ arguments: [String]) async -> String?
    var isExecutable: @Sendable (_ path: String) -> Bool
    var openSSLVersion: @Sendable (_ path: String) async -> String?
    /// Direct TLS servers are tested with Upkeep's own ClientHellos, so they
    /// need no OpenSSL.
    var probeTLS: @Sendable (_ host: String, _ serverName: String?, _ port: Int) async -> TLSHelloProbe.Report

    static let live = PostQuantumServerTester(
        run: { executable, arguments in
            guard let result = try? await CommandRunner.run(
                URL(fileURLWithPath: executable), arguments,
                environment: CommandRunner.commandEnvironment(ProcessInfo.processInfo.environment),
                timeout: 25, maximumOutputBytes: 512 * 1_024,
                admissionKey: admissionKey(for: arguments)
            ) else { return nil }
            return String(decoding: result.output, as: UTF8.self)
        },
        isExecutable: { FileManager.default.isExecutableFile(atPath: $0) },
        openSSLVersion: { path in
            guard let result = try? await CommandRunner.run(URL(fileURLWithPath: path), ["version"], timeout: 10),
                  result.status == 0 else { return nil }
            return String(decoding: result.output, as: UTF8.self)
        },
        probeTLS: { host, serverName, port in
            await CommandRunner.withNetworkPermit("\(host):\(port)") {
                await TLSHelloProbe.live.run(host: host, serverName: serverName, port: port)
            } ?? TLSHelloProbe.Report(failure: "Upkeep had too many connections open to test this server. Try again.")
        }
    )

    /// Probes are network connections, so they share the network pool, at
    /// most two per server, rather than waiting behind a scan's local tools.
    static func admissionKey(for arguments: [String]) -> String {
        let server: String?
        if let index = arguments.firstIndex(of: "-connect"), index + 1 < arguments.count {
            server = arguments[index + 1]
        } else if let index = arguments.firstIndex(of: "--"), index + 1 < arguments.count {
            server = arguments[index + 1].split(separator: "@").last.map(String.init)
        } else {
            server = nil
        }
        return CommandRunner.networkAdmissionPrefix + (server?.lowercased() ?? "post-quantum-server-test")
    }

    /// Client offers: ML-KEM first, then what browsers and OpenSSH fall back
    /// to, so the first probe matches a normal connection.
    static let tlsGroups = "X25519MLKEM768:X25519:P-256:P-384"
    /// OpenSSH 8.5 to 9.8 know sntrup761 only by its @openssh.com name.
    static let sshKex = "mlkem768x25519-sha256,sntrup761x25519-sha512,sntrup761x25519-sha512@openssh.com,curve25519-sha256,ecdh-sha2-nistp256,ecdh-sha2-nistp384,ecdh-sha2-nistp521,diffie-hellman-group16-sha512,diffie-hellman-group14-sha256"

    /// Splits "host", "host:port", "host:port:postgres", "host:ssh",
    /// "[::1]:443", "https://host/path" or "user@host". A port that belongs to
    /// another protocol, such as 22 or 5432, implies that protocol.
    static func parseTarget(_ input: String, protocolName: ServerProtocol) -> Target? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URL(string: text), let host = url.host(), let scheme = url.scheme {
            let implicit: [String: ServerProtocol] = ["smtps": .smtp, "imaps": .imap, "postgresql": .postgres]
            let named = implicit[scheme.lowercased()] ?? ServerProtocol(key: scheme) ?? protocolName
            let port = url.port ?? (implicit[scheme.lowercased()]?.implicitTLSPort)
            let bare = host.hasPrefix("[") && host.hasSuffix("]") ? String(host.dropFirst().dropLast()) : host
            return PostQuantumRules.isSafeHostName(bare) ? Target(host: bare, port: port, protocolName: named) : nil
        }
        if let slash = text.firstIndex(of: "/") { text = String(text[..<slash]) }

        let host: String
        var rest: [String] = []
        if text.hasPrefix("["), let close = text.firstIndex(of: "]") {
            host = String(text[text.index(after: text.startIndex)..<close])
            let remainder = text[text.index(after: close)...]
            if !remainder.isEmpty {
                guard remainder.hasPrefix(":") else { return nil }
                rest = remainder.dropFirst().split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            }
        } else {
            let parts = text.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            if parts.count > 3 || text.contains("::") {
                // A bare IPv6 address: no port can follow without brackets.
                host = text
            } else {
                host = parts[0]
                rest = Array(parts.dropFirst())
            }
        }

        var protocolName = protocolName
        var port: Int?
        switch rest.count {
        case 0:
            break
        case 1:
            if let value = Int(rest[0]) {
                guard (1...65_535).contains(value) else { return nil }
                port = value
                if protocolName == .https, let implied = ServerProtocol.allCases.first(where: {
                    $0 != .https && $0.defaultPort == value
                }) {
                    protocolName = implied
                }
            } else {
                guard let named = ServerProtocol(key: rest[0]) else { return nil }
                protocolName = named
            }
        case 2:
            guard let named = ServerProtocol(key: rest[1]) else { return nil }
            protocolName = named
            if !rest[0].isEmpty {
                guard let value = Int(rest[0]), (1...65_535).contains(value) else { return nil }
                port = value
            }
        default:
            return nil
        }
        guard PostQuantumRules.isSafeHostName(host) else { return nil }
        return Target(host: host, port: port, protocolName: protocolName)
    }

    /// Several targets separated by spaces, commas or new lines.
    static func splitTargets(_ input: String) -> [String] {
        input.split(whereSeparator: { $0 == "," || $0 == ";" || $0.isWhitespace }).map(String.init)
    }

    func test(_ input: String, protocolName: ServerProtocol, now: Date = Date()) async -> Result {
        guard let target = Self.parseTarget(input, protocolName: protocolName) else {
            return Result(target: Target(host: input, port: nil, protocolName: protocolName),
                          negotiated: nil, isPostQuantum: nil, supportsMLKEM: nil,
                          message: "Enter a host name, such as example.com, git@github.com or db.example.com:5432.", testedAt: now,
                          isValidTarget: false)
        }
        return target.protocolName == .ssh ? await testSSH(target, now: now) : await testTLS(target, now: now)
    }

    // MARK: TLS

    private func modernOpenSSL() async -> String? {
        for path in ["/opt/homebrew/bin/openssl", "/usr/local/bin/openssl", "/opt/homebrew/opt/openssl@3/bin/openssl",
                     "/usr/local/opt/openssl@3/bin/openssl"] where isExecutable(path) {
            if let output = await openSSLVersion(path), TLSLibrary.parse(output)?.supportsMLKEM == true { return path }
        }
        return nil
    }

    private func testTLS(_ target: Target, now: Date) async -> Result {
        let serverName = target.host.split(separator: "@").last.map(String.init) ?? target.host
        if target.usesDirectTLS {
            // Server names are for DNS names; IP addresses are sent without one.
            let report = await probeTLS(serverName, Self.isIPAddress(serverName) ? nil : serverName, target.port)
            return Self.helloResult(target: target, report: report, now: now)
        }
        guard let openSSL = await modernOpenSSL() else {
            return Result(target: target, negotiated: nil, isPostQuantum: nil, supportsMLKEM: nil,
                          message: "Testing STARTTLS needs OpenSSL 3.5 or later. Install it with: brew install openssl@3", testedAt: now)
        }
        // The first probe prints everything, including the server's
        // certificate, for its key and expiry; the second needs only the group.
        func probe(_ groups: String, brief: Bool) async -> String {
            let connectHost = serverName.contains(":") ? "[\(serverName)]" : serverName
            var arguments = ["s_client", "-connect", "\(connectHost):\(target.port)"]
            // Server names are for DNS names; IP addresses are sent without one.
            if !Self.isIPAddress(serverName) { arguments += ["-servername", serverName] }
            arguments += ["-groups", groups]
            if brief {
                arguments.append("-brief")
            } else {
                // Checks the name too, as a mail or database client would.
                arguments += Self.isIPAddress(serverName) ? ["-verify_ip", serverName] : ["-verify_hostname", serverName]
            }
            if let startTLS = target.protocolName.startTLS { arguments += ["-starttls", startTLS] }
            return await run(openSSL, arguments) ?? ""
        }
        let preferred = await probe(Self.tlsGroups, brief: false)
        let preferredGroup = Self.tlsGroup(in: preferred)
        // A server that picks ML-KEM supports it; otherwise ask for it alone.
        // A server that never finished a handshake isn't asked twice.
        let handshake = preferredGroup != nil || Self.tlsVersion(in: preferred) != nil
        let forced = !handshake || preferredGroup.map(Self.isMLKEM) == true ? preferred : await probe("X25519MLKEM768", brief: true)
        return Self.tlsResult(target: target, preferred: preferred, forced: forced, now: now)
    }

    static func helloResult(target: Target, report: TLSHelloProbe.Report, now: Date) -> Result {
        if let failure = report.failure {
            return Result(target: target, negotiated: nil, isPostQuantum: nil, supportsMLKEM: nil, message: failure, testedAt: now)
        }
        let pq = !report.postQuantumHelloFails && report.group.map(TLSHelloProbe.isMLKEM) == true
        let supports = report.supportsMLKEM ?? false
        let message: String
        if report.postQuantumHelloFails {
            message = "Connections that offer ML-KEM, as current browsers do, fail. Classical connections work, so the server or something in front of it mishandles post-quantum ClientHellos."
        } else if pq {
            message = "The server chose post-quantum key exchange."
        } else if report.version != 0x0304 {
            message = "The server uses TLS 1.2, which has no post-quantum key exchange. It needs TLS 1.3 and ML-KEM."
        } else if supports {
            message = "The server supports ML-KEM but picks classical key exchange when a client also offers it. Its operator can change that preference."
        } else {
            message = "The server doesn't support ML-KEM, so every connection uses classical key exchange."
        }
        var result = Result(target: target, negotiated: report.group.map(TLSHello.groupName), isPostQuantum: pq, supportsMLKEM: supports,
                            tlsVersion: report.version.map(TLSHello.versionName), cipher: report.cipher.map(TLSHello.cipherName),
                            signature: report.certificateKey, message: message, testedAt: now)
        result.tlsBugs = report.bugs
        result.certificateExpires = report.certificateExpires
        result.certificateIssuer = report.certificateIssuer
        result.certificateProblem = report.certificateProblem
        result.certificateTrusted = report.certificateTrusted
        result.checkedTLSBugs = report.checked
        return result
    }

    static func isIPAddress(_ host: String) -> Bool {
        host.contains(":") || (!host.isEmpty && host.allSatisfy { $0.isNumber || $0 == "." })
    }

    static func tlsGroup(in output: String) -> String? {
        if let group = firstMatch(#"Negotiated TLS1\.3 group:\s*(\S+)"#, in: output)?.first { return group }
        // "Peer Temp Key: X25519, 253 bits", or "ECDH, secp384r1, 384 bits"
        // for a NIST curve, where the curve is the group.
        guard let fields = firstMatch(#"(?:Server|Peer) Temp Key:\s*([^\n]+)"#, in: output)?.first?
            .split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) }), let first = fields.first else { return nil }
        guard first == "ECDH", fields.count > 1 else { return first }
        switch fields[1] {
        case "prime256v1", "secp256r1": return "P-256"
        case "secp384r1": return "P-384"
        case "secp521r1": return "P-521"
        default: return fields[1]
        }
    }

    static func isMLKEM(_ group: String) -> Bool { group.uppercased().contains("MLKEM") }

    static func tlsResult(target: Target, preferred: String, forced: String, now: Date) -> Result {
        let group = tlsGroup(in: preferred)
        let handshake = tlsVersion(in: preferred) != nil || group != nil
        guard handshake else {
            return Result(target: target, negotiated: nil, isPostQuantum: nil, supportsMLKEM: nil,
                          message: connectionFailure(preferred, fallback: "The TLS handshake did not finish."), testedAt: now)
        }
        let forcedGroup = tlsGroup(in: forced)
        let supports = forcedGroup.map(isMLKEM) ?? false
        let pq = group.map(isMLKEM) ?? false
        let message = pq ? "The server chose post-quantum key exchange."
            : supports ? "The server supports ML-KEM but picks classical key exchange when a client also offers it. Its operator can change that preference."
            : "The server doesn't support ML-KEM, so every connection uses classical key exchange."
        let certificate = TLSCertificateKey.read(pem: preferred)
        return Result(target: target, negotiated: group, isPostQuantum: pq, supportsMLKEM: supports,
                      tlsVersion: tlsVersion(in: preferred),
                      cipher: (firstMatch(#"Ciphersuite:\s*(\S+)"#, in: preferred)
                               ?? firstMatch(#"New, TLSv[\d.]+, Cipher is (\S+)"#, in: preferred))?.first,
                      signature: certificate?.key
                        ?? firstMatch(#"(?m)^(?:Peer )?[Ss]ignature type:\s*(\S+)"#, in: preferred)?.first,
                      certificateExpires: certificate?.expires,
                      certificateIssuer: certificate?.issuer,
                      certificateProblem: certificate?.problem,
                      certificateTrusted: certificate?.trusted,
                      message: message, testedAt: now)
    }

    /// The protocol, from `-brief` output ("Protocol version: TLSv1.3") or
    /// full output ("New, TLSv1.3, Cipher is …"). A failed handshake prints
    /// "New, (NONE)", which isn't a version.
    static func tlsVersion(in output: String) -> String? {
        (firstMatch(#"Protocol version:\s*(\S+)"#, in: output) ?? firstMatch(#"New, (TLSv[\d.]+), Cipher is"#, in: output))?.first
    }

    // MARK: SSH

    private func testSSH(_ target: Target, now: Date) async -> Result {
        // The first ssh that knows ML-KEM, so an old copy earlier in the
        // list doesn't stop the test when a newer one is installed.
        var ssh = "/usr/bin/ssh"
        var kexList: String?
        for path in ["/opt/homebrew/bin/ssh", "/usr/local/bin/ssh", "/opt/local/bin/ssh", "/usr/bin/ssh"] where isExecutable(path) {
            let list = await run(path, ["-Q", "kex"])
            if kexList == nil || list?.contains("mlkem") == true { ssh = path; kexList = list }
            if list?.contains("mlkem") == true { break }
        }
        // ssh refuses to start when asked for an algorithm it doesn't know,
        // so offer only what this ssh supports.
        let offers = Self.supportedOffers(Self.sshKex, kexList: kexList)
        guard offers.contains(where: { $0.hasPrefix("mlkem") }) else {
            return Result(target: target, negotiated: nil, isPostQuantum: nil, supportsMLKEM: nil,
                          message: "This Mac's ssh can't offer ML-KEM, so it can't test for it. Install a newer OpenSSH with: brew install openssh",
                          testedAt: now)
        }
        // Key exchange happens before login, so every login method is off and
        // the host key is neither checked nor saved. A shared connection
        // would skip key exchange, so multiplexing is off too.
        func probe(_ kex: String) async -> String {
            // Without a typed port, ssh uses the Port from ~/.ssh/config.
            // LogLevel, unlike -v, isn't passed on to a ProxyJump connection,
            // so the log shows only the key exchange with this server.
            await run(ssh, ["-o", "LogLevel=DEBUG1"] + (target.explicitPort.map { ["-p", String($0)] } ?? []) + [
                "-o", "BatchMode=yes", "-o", "ConnectTimeout=10",
                "-o", "ControlMaster=no", "-o", "ControlPath=none",
                "-o", "StrictHostKeyChecking=no", "-o", "UserKnownHostsFile=/dev/null", "-o", "GlobalKnownHostsFile=/dev/null",
                "-o", "PubkeyAuthentication=no", "-o", "PasswordAuthentication=no", "-o", "KbdInteractiveAuthentication=no",
                "-o", "GSSAPIAuthentication=no", "-o", "HostbasedAuthentication=no",
                // A RemoteCommand in the config would stop ssh before it
                // connects, and forwardings and local commands aren't needed.
                "-o", "RemoteCommand=none", "-o", "ClearAllForwardings=yes", "-o", "PermitLocalCommand=no",
                "-o", "KexAlgorithms=\(kex)",
                "--", target.host, "true"
            ]) ?? ""
        }
        let preferred = await probe(offers.joined(separator: ","))
        let chosen = Self.sshKex(in: preferred)
        let forced = chosen == nil || chosen?.hasPrefix("mlkem") == true ? preferred : await probe("mlkem768x25519-sha256")
        return Self.sshResult(target: target, preferred: preferred, forced: forced, now: now)
    }

    /// `offer` (comma-separated) without the algorithms missing from
    /// `ssh -Q kex`. An unreadable list leaves the offer as it is.
    static func supportedOffers(_ offer: String, kexList: String?) -> [String] {
        let offered = offer.split(separator: ",").map(String.init)
        let known = Set((kexList ?? "").split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) })
        guard offered.contains(where: known.contains) else { return offered }
        return offered.filter(known.contains)
    }

    static func sshKex(in output: String) -> String? {
        firstMatch(#"kex: algorithm:\s*(\S+)"#, in: output)?.first
    }

    static func sshResult(target: Target, preferred: String, forced: String, now: Date) -> Result {
        guard let algorithm = sshKex(in: preferred) else {
            let reason = preferred.contains("no matching key exchange method")
                ? "The server supports none of the key exchange methods offered."
                : connectionFailure(preferred, fallback: "Key exchange did not finish.")
            return Result(target: target, negotiated: nil, isPostQuantum: nil, supportsMLKEM: nil, message: reason, testedAt: now)
        }
        let supports = sshKex(in: forced)?.hasPrefix("mlkem") == true
        let pq = algorithm.hasPrefix("mlkem")
        let message = pq ? "The server chose post-quantum key exchange."
            : algorithm.hasPrefix("sntrup") ? "The server chose sntrup761, which resists quantum attacks but is not a NIST standard."
            : supports ? "The server supports ML-KEM but picked classical key exchange."
            : "The server doesn't support ML-KEM, so it uses classical key exchange. Updating it to OpenSSH 9.9 or later adds ML-KEM."
        return Result(target: target, negotiated: algorithm, isPostQuantum: pq, supportsMLKEM: supports,
                      cipher: firstMatch(#"kex: server->client cipher:\s*(\S+)"#, in: preferred)?.first,
                      signature: firstMatch(#"Server host key:\s*(\S+)"#, in: preferred)?.first,
                      message: message, testedAt: now)
    }

    private static func connectionFailure(_ output: String, fallback: String) -> String {
        // OpenSSL printed nothing before Upkeep gave up on it.
        if output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "The server didn't answer. Check the host and port, and that the server accepts connections from this network."
        }
        // Full s_client output lists the session's "Timeout   : 7200 (sec)".
        let lowered = output.lowercased().replacingOccurrences(of: "timeout   :", with: "")
        if lowered.contains("connection refused") { return "The server refused the connection." }
        if lowered.contains("timed out") || lowered.contains("timeout") { return "The connection timed out." }
        if lowered.contains("nodename nor servname") || lowered.contains("could not resolve") || lowered.contains("getaddrinfo") {
            return "Upkeep could not find that host."
        }
        if lowered.contains("starttls") || lowered.contains("didn't find starttls") { return "The server didn't offer STARTTLS." }
        return fallback
    }
}

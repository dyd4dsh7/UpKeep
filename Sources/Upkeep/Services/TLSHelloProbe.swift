import CryptoKit
import Foundation
import Network
import Security

/// TLS ClientHellos built by hand, and the server's first reply read back.
/// Upkeep tests servers the way Cloudflare Radar's post-quantum checker does,
/// but from this Mac: each probe sends one ClientHello, reads the ServerHello
/// (or HelloRetryRequest, or alert) and closes, so no handshake finishes and
/// no request is sent.
enum TLSHello {
    static let x25519MLKEM768: UInt16 = 0x11EC
    static let x25519: UInt16 = 0x001D
    static let p256: UInt16 = 0x0017
    static let p384: UInt16 = 0x0018
    /// A GREASE group (RFC 8701): reserved so servers learn to skip groups
    /// they don't know, which is how new ones such as ML-KEM get deployed.
    static let grease: UInt16 = 0x3A3A

    static func groupName(_ group: UInt16) -> String {
        switch group {
        case 0x11EC: "X25519MLKEM768"
        case 0x11EB: "SecP256r1MLKEM768"
        case 0x11ED: "SecP384r1MLKEM1024"
        case 0x0200: "MLKEM512"
        case 0x0201: "MLKEM768"
        case 0x0202: "MLKEM1024"
        case 0x6399: "X25519Kyber768Draft00"
        case 0x001D: "X25519"
        case 0x001E: "X448"
        case 0x0017: "P-256"
        case 0x0018: "P-384"
        case 0x0019: "P-521"
        case 0x0100: "ffdhe2048"
        case 0x0101: "ffdhe3072"
        case 0x0102: "ffdhe4096"
        default: String(format: "Group 0x%04X", group)
        }
    }

    static func cipherName(_ suite: UInt16) -> String {
        switch suite {
        case 0x1301: "TLS_AES_128_GCM_SHA256"
        case 0x1302: "TLS_AES_256_GCM_SHA384"
        case 0x1303: "TLS_CHACHA20_POLY1305_SHA256"
        case 0xC02B: "ECDHE-ECDSA-AES128-GCM-SHA256"
        case 0xC02C: "ECDHE-ECDSA-AES256-GCM-SHA384"
        case 0xC02F: "ECDHE-RSA-AES128-GCM-SHA256"
        case 0xC030: "ECDHE-RSA-AES256-GCM-SHA384"
        case 0xCCA8: "ECDHE-RSA-CHACHA20-POLY1305"
        case 0xCCA9: "ECDHE-ECDSA-CHACHA20-POLY1305"
        default: String(format: "Cipher 0x%04X", suite)
        }
    }

    static func versionName(_ version: UInt16) -> String {
        switch version {
        case 0x0304: "TLSv1.3"
        case 0x0303: "TLSv1.2"
        case 0x0302: "TLSv1.1"
        case 0x0301: "TLSv1"
        default: String(format: "0x%04X", version)
        }
    }

    // MARK: ClientHello

    /// TLS 1.3 suites first, then the TLS 1.2 ones browsers still offer, so
    /// a TLS 1.2 server answers too.
    private static let cipherSuites: [UInt16] = [0x1301, 0x1302, 0x1303, 0xC02B, 0xC02F, 0xC02C, 0xC030, 0xCCA9, 0xCCA8]
    private static let signatureAlgorithms: [UInt16] = [0x0403, 0x0804, 0x0401, 0x0503, 0x0805, 0x0501, 0x0806, 0x0601, 0x0807]

    /// A ClientHello record offering `groups`, with key shares for `shares`.
    /// `padTo` adds a padding extension (RFC 7685) to reach that many bytes.
    static func clientHello(serverName: String?, groups: [UInt16], shares: [(group: UInt16, key: [UInt8])],
                            cookie: [UInt8]? = nil, padTo: Int? = nil,
                            random: [UInt8], sessionID: [UInt8]) -> [UInt8] {
        var extensions: [UInt8] = []
        if let serverName { extensions += field(0x0000, vector16([0] + vector16(Array(serverName.utf8)))) }
        extensions += field(0x0017, [])                                    // extended_master_secret
        extensions += field(0xFF01, [0])                                   // renegotiation_info
        extensions += field(0x000A, vector16(groups.flatMap(bytes)))       // supported_groups
        extensions += field(0x000B, vector8([0]))                          // ec_point_formats
        extensions += field(0x000D, vector16(signatureAlgorithms.flatMap(bytes)))
        extensions += field(0x0010, vector16(vector8(Array("h2".utf8)) + vector8(Array("http/1.1".utf8))))
        extensions += field(0x002B, vector8(bytes(0x0304) + bytes(0x0303))) // supported_versions
        extensions += field(0x002D, vector8([1]))                          // psk_key_exchange_modes
        if let cookie { extensions += field(0x002C, vector16(cookie)) }
        extensions += field(0x0033, vector16(shares.flatMap { bytes($0.group) + vector16($0.key) }))

        func record(_ extensions: [UInt8]) -> [UInt8] {
            let body = bytes(0x0303) + random + vector8(sessionID) + vector16(cipherSuites.flatMap(bytes))
                + vector8([0]) + vector16(extensions)
            let handshake = [1] + bytes24(body.count) + body
            return [0x16, 0x03, 0x01] + vector16(handshake)
        }
        let plain = record(extensions)
        guard let padTo, plain.count + 4 <= padTo else { return plain }
        return record(extensions + field(0x0015, [UInt8](repeating: 0, count: padTo - plain.count - 4)))
    }

    /// A key share of the right size and form for `group`. Only its shape
    /// matters, because the probe never finishes the handshake.
    static func keyShare(for group: UInt16) -> [UInt8] {
        switch group {
        case x25519MLKEM768: mlkem768EncapsulationKey() + x25519Key()
        case x25519: x25519Key()
        case p256: [UInt8](P256.KeyAgreement.PrivateKey().publicKey.x963Representation)
        case p384: [UInt8](P384.KeyAgreement.PrivateKey().publicKey.x963Representation)
        case 0x0019: [UInt8](P521.KeyAgreement.PrivateKey().publicKey.x963Representation)
        default: [0]
        }
    }

    private static func x25519Key() -> [UInt8] { [UInt8](Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation) }

    /// FIPS 203 encapsulation key: 768 coefficients below q = 3329, packed
    /// 12 bits each, then a 32-byte seed. Servers check the coefficients.
    static func mlkem768EncapsulationKey() -> [UInt8] {
        var key: [UInt8] = []
        key.reserveCapacity(1_184)
        for _ in 0..<384 {
            let first = Int.random(in: 0..<3_329), second = Int.random(in: 0..<3_329)
            key += [UInt8(first & 0xFF), UInt8((first >> 8) | ((second & 0x0F) << 4)), UInt8(second >> 4)]
        }
        return key + randomBytes(32)
    }

    static func randomBytes(_ count: Int) -> [UInt8] { (0..<count).map { _ in UInt8.random(in: .min ... .max) } }

    private static func bytes(_ value: UInt16) -> [UInt8] { [UInt8(value >> 8), UInt8(value & 0xFF)] }
    private static func bytes24(_ value: Int) -> [UInt8] { [UInt8(value >> 16 & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)] }
    private static func vector8(_ body: [UInt8]) -> [UInt8] { [UInt8(body.count)] + body }
    private static func vector16(_ body: [UInt8]) -> [UInt8] { bytes(UInt16(body.count)) + body }
    private static func field(_ type: UInt16, _ body: [UInt8]) -> [UInt8] { bytes(type) + vector16(body) }

    // MARK: Server reply

    enum Reply: Equatable, Sendable {
        /// `group` is nil for TLS 1.2 RSA key exchange, which has none.
        case hello(version: UInt16, cipher: UInt16, group: UInt16?)
        case retry(group: UInt16?, cookie: [UInt8]?)
        case alert(UInt8)
    }

    enum Parse: Equatable {
        case needMore
        case reply(Reply)
        case malformed
    }

    /// SHA-256 of "HelloRetryRequest": the random a HelloRetryRequest carries.
    static let retryRandom: [UInt8] = [
        0xCF, 0x21, 0xAD, 0x74, 0xE5, 0x9A, 0x61, 0x11, 0xBE, 0x1D, 0x8C, 0x02, 0x1E, 0x65, 0xB8, 0x91,
        0xC2, 0xA2, 0x11, 0x16, 0x7A, 0xBB, 0x8C, 0x5E, 0x07, 0x9E, 0x09, 0xE2, 0xC8, 0xA8, 0x33, 0x9C
    ]

    /// Reads the server's first flight. TLS 1.3 stops at the ServerHello;
    /// TLS 1.2 reads on to the ServerKeyExchange, which names the curve.
    static func parse(_ data: [UInt8]) -> Parse {
        var handshake: [UInt8] = []
        var offset = 0
        while offset + 5 <= data.count {
            let type = data[offset]
            let length = Int(data[offset + 3]) << 8 | Int(data[offset + 4])
            guard length <= 18_432 else { return .malformed }
            guard offset + 5 + length <= data.count else { break }
            let fragment = Array(data[(offset + 5)..<(offset + 5 + length)])
            offset += 5 + length
            switch type {
            case 20: continue                                  // change_cipher_spec
            case 21: return .reply(.alert(fragment.count >= 2 ? fragment[1] : 0))
            case 22: handshake += fragment
            default: return .malformed
            }
            if let result = parseHandshake(handshake) { return result }
        }
        if offset < data.count, data[offset] != 20, data[offset] != 21, data[offset] != 22 { return .malformed }
        return .needMore
    }

    private static func parseHandshake(_ data: [UInt8]) -> Parse? {
        var reader = Reader(data)
        guard let type = reader.byte(), let length = reader.uint24() else { return nil }
        guard type == 2 else { return .malformed }
        guard var hello = reader.take(length).map(Reader.init) else { return nil }
        guard let legacyVersion = hello.uint16(), let random = hello.take(32), let sessionLength = hello.byte(),
              hello.take(Int(sessionLength)) != nil, let cipher = hello.uint16(), hello.byte() != nil else { return .malformed }
        var version = legacyVersion
        var group: UInt16?
        var cookie: [UInt8]?
        if let extensionsLength = hello.uint16(), var extensions = hello.take(Int(extensionsLength)).map(Reader.init) {
            while !extensions.isAtEnd {
                guard let type = extensions.uint16(), let size = extensions.uint16(),
                      let body = extensions.take(Int(size)) else { return .malformed }
                var field = Reader(body)
                switch type {
                case 0x002B: version = field.uint16() ?? version
                case 0x0033: group = field.uint16()
                case 0x002C: cookie = field.uint16().flatMap { field.take(Int($0)) }
                default: break
                }
            }
        }
        if random == retryRandom { return .reply(.retry(group: group, cookie: cookie)) }
        if version == 0x0304 { return .reply(.hello(version: version, cipher: cipher, group: group)) }

        // TLS 1.2: the curve is in the ServerKeyExchange after the certificate.
        let ecdhe = cipher >> 8 == 0xC0 || cipher >> 8 == 0xCC
        while !reader.isAtEnd {
            guard let type = reader.byte(), let length = reader.uint24() else { return nil }
            guard let body = reader.take(length) else { return nil }
            if type == 12 {
                var exchange = Reader(body)
                guard ecdhe, exchange.byte() == 3, let curve = exchange.uint16() else {
                    return .reply(.hello(version: version, cipher: cipher, group: nil))
                }
                return .reply(.hello(version: version, cipher: cipher, group: curve))
            }
            if type == 14 { return .reply(.hello(version: version, cipher: cipher, group: nil)) }
        }
        return nil
    }

    private struct Reader {
        private let data: [UInt8]
        private var index = 0
        init(_ data: [UInt8]) { self.data = data }
        var isAtEnd: Bool { index >= data.count }
        mutating func byte() -> UInt8? { take(1)?.first }
        mutating func uint16() -> UInt16? { take(2).map { UInt16($0[0]) << 8 | UInt16($0[1]) } }
        mutating func uint24() -> Int? { take(3).map { Int($0[0]) << 16 | Int($0[1]) << 8 | Int($0[2]) } }
        mutating func take(_ count: Int) -> [UInt8]? {
            guard count >= 0, index + count <= data.count else { return nil }
            defer { index += count }
            return Array(data[index..<(index + count)])
        }
    }
}

// MARK: - Connection

/// One TCP connection to the server under test.
protocol TLSHelloConnection: Sendable {
    /// Each call is its own TCP segment.
    func send(_ bytes: [UInt8]) async throws
    func receive() async -> TLSHelloReceive
    func close()
}

enum TLSHelloReceive: Equatable, Sendable {
    case data([UInt8])
    case closed
    case timedOut
}

enum TLSHelloConnectError: Error, Equatable {
    case refused, notFound, timedOut, other(String)

    var message: String {
        switch self {
        case .refused: "The server refused the connection."
        case .notFound: "Upkeep could not find that host."
        case .timedOut: "The connection timed out."
        case let .other(reason): "Upkeep couldn't connect: \(reason)"
        }
    }
}

/// Network.framework TCP with Nagle off, so each send leaves as its own
/// segment and a ClientHello can be split on purpose.
final class NetworkTLSHelloConnection: TLSHelloConnection, @unchecked Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "Upkeep.TLSHello")
    private let replyTimeout: TimeInterval

    private init(connection: NWConnection, replyTimeout: TimeInterval) {
        self.connection = connection
        self.replyTimeout = replyTimeout
    }

    static func open(host: String, port: Int, timeout: TimeInterval = 8) async throws -> NetworkTLSHelloConnection {
        guard let endpointPort = NWEndpoint.Port(rawValue: UInt16(clamping: port)) else { throw TLSHelloConnectError.other("bad port") }
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = Int(timeout)
        let connection = NWConnection(host: NWEndpoint.Host(host), port: endpointPort, using: NWParameters(tls: nil, tcp: tcp))
        let probe = NetworkTLSHelloConnection(connection: connection, replyTimeout: timeout)
        try await probe.start(timeout: timeout)
        return probe
    }

    private func start(timeout: TimeInterval) async throws {
        let once = Once<Result<Void, TLSHelloConnectError>>()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            once.set { continuation.resume(with: $0) }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: once.fire(.success(()))
                case let .failed(error), let .waiting(error): once.fire(.failure(Self.connectError(error)))
                default: break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) { once.fire(.failure(.timedOut)) }
        }
    }

    private static func connectError(_ error: NWError) -> TLSHelloConnectError {
        switch error {
        case let .posix(code) where code == .ECONNREFUSED: .refused
        case let .posix(code) where code == .ETIMEDOUT: .timedOut
        case .dns: .notFound
        default: .other(error.localizedDescription)
        }
    }

    func send(_ bytes: [UInt8]) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            connection.send(content: Data(bytes), completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            })
        }
    }

    func receive() async -> TLSHelloReceive {
        let once = Once<TLSHelloReceive>()
        return await withCheckedContinuation { continuation in
            once.set { continuation.resume(returning: $0) }
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, isComplete, error in
                if let data, !data.isEmpty { once.fire(.data([UInt8](data))) }
                else if isComplete || error != nil { once.fire(.closed) }
                else { once.fire(.closed) }
            }
            queue.asyncAfter(deadline: .now() + replyTimeout) { once.fire(.timedOut) }
        }
    }

    func close() { connection.cancel() }
}

/// Resumes a continuation once, whichever callback comes first.
private final class Once<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var action: (@Sendable (Value) -> Void)?
    func set(_ action: @escaping @Sendable (Value) -> Void) { lock.withLock { self.action = action } }
    func fire(_ value: Value) {
        let action = lock.withLock { () -> (@Sendable (Value) -> Void)? in
            defer { self.action = nil }
            return self.action
        }
        action?(value)
    }
}

// MARK: - Probe

/// The Radar-style check: which key exchange a browser-like client gets,
/// whether ML-KEM works at all, and three server bugs that break
/// post-quantum clients.
struct TLSHelloProbe: Sendable {
    var connect: @Sendable (_ host: String, _ port: Int) async throws -> any TLSHelloConnection
    /// How long the first half of a split ClientHello waits for the second.
    var splitPause: Duration = .milliseconds(60)
    /// The leaf certificate's key, such as "ECDSA P-256", and expiry, from a
    /// normal handshake with the system's TLS.
    var certificate: @Sendable (_ host: String, _ serverName: String?, _ port: Int) async -> TLSCertificateInfo?

    static let live = TLSHelloProbe(
        connect: { host, port in try await NetworkTLSHelloConnection.open(host: host, port: port) },
        certificate: { host, serverName, port in await TLSCertificateKey.read(host: host, serverName: serverName, port: port) }
    )

    enum Bug: String, CaseIterable, Hashable, Sendable {
        case splitClientHello, helloRetryFailure, unknownKeyShare

        var title: String {
            switch self {
            case .splitClientHello: "Split ClientHello"
            case .helloRetryFailure: "HelloRetryRequest failure"
            case .unknownKeyShare: "Unknown key share"
            }
        }

        var explanation: String {
            switch self {
            case .splitClientHello:
                "The server drops a ClientHello that arrives in more than one packet. An ML-KEM key share makes a browser's ClientHello that large, so post-quantum connections fail. Update the server, load balancer or firewall so it reads the whole ClientHello."
            case .helloRetryFailure:
                "The server asks the client to retry with another key share, then fails on the retry. Clients that start with a classical key share can't move to ML-KEM, or can't connect. Update the server's TLS library; rustls, for example, fixed this in 0.21.7."
            case .unknownKeyShare:
                "The server fails when the ClientHello carries a key share it doesn't know, instead of asking for one it does. Clients that offer new algorithms such as ML-KEM can't connect. Update the server's TLS library."
            }
        }
    }

    struct Report: Equatable, Sendable {
        /// Why no test could run, such as a refused connection.
        var failure: String?
        /// What a client offering ML-KEM first, as browsers do, gets.
        var group: UInt16?
        var version: UInt16?
        var cipher: UInt16?
        var supportsMLKEM: Bool?
        /// A browser-like ClientHello fails while a classical one works.
        var postQuantumHelloFails = false
        var bugs: [Bug] = []
        /// The bugs tested for. Key share bugs need TLS 1.3, and none can be
        /// told apart when a classical ClientHello fails too.
        var checked: [Bug] = []
        var certificateKey: String?
        var certificateExpires: Date?
        var certificateIssuer: String?
        var certificateProblem: TLSCertificateProblem?
        var certificateTrusted: Bool?
    }

    /// What one connection saw: the reply to the first ClientHello, and,
    /// after a HelloRetryRequest, the reply to the second.
    struct Exchange: Equatable, Sendable {
        var first: Outcome
        var second: Outcome?

        /// The ServerHello the connection ended with, if any.
        var hello: (version: UInt16, cipher: UInt16, group: UInt16?)? {
            if case let .reply(.hello(version, cipher, group)) = second ?? first { return (version, cipher, group) }
            return nil
        }
    }

    enum Outcome: Equatable, Sendable {
        case reply(TLSHello.Reply)
        case closed, timedOut, malformed
        case unreachable(TLSHelloConnectError)
    }

    private static let browserGroups = [TLSHello.x25519MLKEM768, TLSHello.x25519, TLSHello.p256, TLSHello.p384]
    private static let classicalGroups = [TLSHello.x25519, TLSHello.p256, TLSHello.p384]

    func run(host: String, serverName: String?, port: Int) async -> Report {
        // Every probe that doesn't depend on another goes out at once, as a
        // browser opens several connections, so a server takes about one
        // round trip of probes rather than four. Results that turn out not
        // to apply, such as key share bugs on a TLS 1.2 server, are ignored.
        func browserHello() async -> Exchange {
            await exchange(host, serverName, port, groups: Self.browserGroups, shares: [TLSHello.x25519MLKEM768, TLSHello.x25519])
        }
        // Padded like a ClientHello with an ML-KEM key share, but classical,
        // and sent in two segments, so only the split itself can fail.
        func splitHello() async -> Exchange {
            await exchange(host, serverName, port, groups: Self.classicalGroups, shares: [TLSHello.x25519],
                           padTo: 1_600, split: true)
        }
        // Only a key share the server can't know: a compliant server asks
        // for another with a HelloRetryRequest.
        func unknownShareHello() async -> Exchange {
            await exchange(host, serverName, port,
                           groups: [TLSHello.grease, TLSHello.x25519MLKEM768, TLSHello.x25519, TLSHello.p256],
                           shares: [TLSHello.grease])
        }
        async let browserProbe = browserHello()
        async let classicalProbe = exchange(host, serverName, port, groups: Self.classicalGroups, shares: [TLSHello.x25519])
        async let mlkemProbe = exchange(host, serverName, port, groups: [TLSHello.x25519MLKEM768], shares: [TLSHello.x25519MLKEM768])
        async let splitProbe = splitHello()
        async let unknownProbe = unknownShareHello()
        async let leaf = certificate(host, serverName, port)
        let (classical, mlkem) = await (classicalProbe, mlkemProbe)
        var (browser, split, unknown, info) = await (browserProbe, splitProbe, unknownProbe, leaf)

        // A connection can fail by chance, as when a busy server or a network
        // drops one, and the large ClientHellos are the likeliest to go. So a
        // failure beside a working classical ClientHello is tried once more on
        // its own before it counts as a server bug or a missing certificate.
        if classical.hello != nil {
            if browser.hello == nil { browser = await browserHello() }
            if split.hello == nil { split = await splitHello() }
            if case .reply(.retry) = unknown.first {} else { unknown = await unknownShareHello() }
            if info == nil { info = await certificate(host, serverName, port) }
        }

        guard let baseline = classical.hello ?? browser.hello else {
            return Report(failure: Self.failureMessage(classical))
        }
        var report = Report(version: baseline.version, cipher: baseline.cipher)
        if let hello = browser.hello {
            report.group = hello.group
            report.version = hello.version
            report.cipher = hello.cipher
        } else {
            report.group = baseline.group
            report.postQuantumHelloFails = true
        }
        let tls13 = baseline.version == 0x0304
        report.supportsMLKEM = report.group.map(Self.isMLKEM) == true
            || (tls13 && mlkem.hello?.group.map(Self.isMLKEM) == true)

        // Bugs show only as a failure where a classical ClientHello works.
        if classical.hello != nil {
            report.checked.append(.splitClientHello)
            if split.hello == nil { report.bugs.append(.splitClientHello) }
            if tls13 {
                report.checked += [.helloRetryFailure, .unknownKeyShare]
                var retried = unknown
                if case .reply(.retry) = unknown.first {} else {
                    report.bugs.append(.unknownKeyShare)
                    // No key share at all asks for a HelloRetryRequest directly.
                    retried = await exchange(host, serverName, port, groups: Self.browserGroups, shares: [])
                }
                if case .reply(.retry) = retried.first, retried.hello == nil {
                    retried = await exchange(host, serverName, port, groups: Self.browserGroups, shares: [])
                    if case .reply(.retry) = retried.first, retried.hello == nil { report.bugs.append(.helloRetryFailure) }
                }
                report.bugs.sort { Bug.allCases.firstIndex(of: $0)! < Bug.allCases.firstIndex(of: $1)! }
            }
        }
        report.certificateKey = info?.key
        report.certificateExpires = info?.expires
        report.certificateIssuer = info?.issuer
        report.certificateProblem = info?.problem
        report.certificateTrusted = info?.trusted
        return report
    }

    static func isMLKEM(_ group: UInt16) -> Bool { TLSHello.groupName(group).uppercased().contains("MLKEM") }

    private static func failureMessage(_ exchange: Exchange) -> String {
        switch exchange.first {
        case let .unreachable(error): error.message
        case .timedOut: "The server didn't answer the TLS ClientHello."
        case .closed: "The server closed the connection without answering. It may not use TLS on this port."
        case .malformed: "The server's answer wasn't TLS. It may use another protocol on this port."
        case let .reply(.alert(code)): "The server refused every TLS handshake Upkeep offered (alert \(code))."
        case .reply: "The TLS handshake did not finish."
        }
    }

    /// One connection: a ClientHello, its reply, and after a
    /// HelloRetryRequest a second ClientHello with the share asked for.
    func exchange(_ host: String, _ serverName: String?, _ port: Int, groups: [UInt16], shares: [UInt16],
                  padTo: Int? = nil, split: Bool = false) async -> Exchange {
        let connection: any TLSHelloConnection
        do {
            connection = try await connect(host, port)
        } catch let error as TLSHelloConnectError {
            return Exchange(first: .unreachable(error))
        } catch {
            return Exchange(first: .unreachable(.other(error.localizedDescription)))
        }
        defer { connection.close() }
        let random = TLSHello.randomBytes(32), sessionID = TLSHello.randomBytes(32)
        let hello = TLSHello.clientHello(serverName: serverName, groups: groups,
                                         shares: shares.map { ($0, TLSHello.keyShare(for: $0)) },
                                         padTo: padTo, random: random, sessionID: sessionID)
        do {
            if split {
                // The record header and part of the hello, then the rest.
                let cut = min(hello.count - 1, 300)
                try await connection.send(Array(hello[..<cut]))
                try await Task.sleep(for: splitPause)
                try await connection.send(Array(hello[cut...]))
            } else {
                try await connection.send(hello)
            }
        } catch {
            return Exchange(first: .closed)
        }
        var buffer: [UInt8] = []
        let first = await read(connection, into: &buffer)
        guard case let .reply(.retry(group?, cookie)) = first, group != TLSHello.grease else {
            return Exchange(first: first)
        }
        let retry = TLSHello.clientHello(serverName: serverName, groups: groups,
                                         shares: [(group, TLSHello.keyShare(for: group))], cookie: cookie,
                                         random: random, sessionID: sessionID)
        // The change_cipher_spec a middlebox-compatible client sends first.
        do { try await connection.send([0x14, 0x03, 0x03, 0x00, 0x01, 0x01] + retry) } catch {
            return Exchange(first: first, second: .closed)
        }
        return Exchange(first: first, second: await read(connection, into: &buffer))
    }

    /// Reads until a full reply. `buffer` keeps what follows a
    /// HelloRetryRequest for the next read.
    private func read(_ connection: any TLSHelloConnection, into buffer: inout [UInt8]) async -> Outcome {
        while true {
            switch TLSHello.parse(buffer) {
            case let .reply(reply):
                buffer = Self.dropFirstHandshake(buffer)
                return .reply(reply)
            case .malformed: return .malformed
            case .needMore: break
            }
            guard buffer.count < 262_144 else { return .malformed }
            switch await connection.receive() {
            case let .data(bytes): buffer += bytes
            case .closed: return .closed
            case .timedOut: return .timedOut
            }
        }
    }

    /// The bytes after the first handshake record, so a second ServerHello
    /// is read from the start.
    private static func dropFirstHandshake(_ buffer: [UInt8]) -> [UInt8] {
        var offset = 0
        while offset + 5 <= buffer.count {
            let type = buffer[offset]
            let length = Int(buffer[offset + 3]) << 8 | Int(buffer[offset + 4])
            offset = min(buffer.count, offset + 5 + length)
            if type == 22 { break }
        }
        return Array(buffer[offset...])
    }
}

// MARK: - Certificate key

/// Reads the leaf certificate's key with a normal TLS handshake. The
/// certificate isn't trusted or rejected, only read, and nothing is sent.
struct TLSCertificateInfo: Equatable, Sendable {
    var key: String?
    var expires: Date?
    /// The issuing organisation, such as "Let's Encrypt".
    var issuer: String?
    /// Whether clients trust the certificate for this host name; nil when
    /// that couldn't be checked.
    var trusted: Bool?
    var problem: TLSCertificateProblem?
}

/// Why a client refuses a server's certificate.
enum TLSCertificateProblem: Equatable, Hashable, Sendable {
    case expired, notYetValid, wrongHost, untrusted, revoked
    case other(String)

    var title: String {
        switch self {
        case .expired: "Expired"
        case .notYetValid: "Not valid yet"
        case .wrongHost: "Wrong host name"
        case .untrusted: "Not trusted"
        case .revoked: "Revoked"
        case .other: "Not trusted"
        }
    }

    var explanation: String {
        switch self {
        case .expired: "The certificate has expired, so clients refuse to connect."
        case .notYetValid: "The certificate isn't valid yet. Check the server's clock and the certificate's start date."
        case .wrongHost: "The certificate is for a different host name, so clients refuse to connect. Add this name to the certificate, or connect with a name it covers."
        case .untrusted: "The certificate isn't from an authority clients trust, such as a self-signed certificate or one missing its intermediate certificate."
        case .revoked: "The certificate's authority has revoked it. Replace it."
        case let .other(reason): "Clients won't trust the certificate: \(reason)."
        }
    }

    /// A key that survives a relaunch, for noticing a new problem.
    var key: String {
        if case let .other(reason) = self { return "other:\(reason)" }
        return title
    }

    /// From macOS's trust evaluation.
    init(trustError error: Error) {
        switch OSStatus((error as NSError).code) {
        case errSecCertificateExpired: self = .expired
        case errSecCertificateNotValidYet: self = .notYetValid
        case errSecHostNameMismatch: self = .wrongHost
        case errSecCertificateRevoked: self = .revoked
        case errSecNotTrusted, errSecCreateChainFailed, errSecInvalidCertAuthority: self = .untrusted
        default: self = .other(error.localizedDescription)
        }
    }

    /// From OpenSSL's "Verification error: …" line.
    init?(openSSL output: String) {
        guard let range = output.range(of: #"Verification error:\s*([^\n]+)"#, options: .regularExpression) else { return nil }
        let reason = output[range].replacingOccurrences(of: #"Verification error:\s*"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        let lowered = reason.lowercased()
        if lowered.contains("expired") { self = .expired }
        else if lowered.contains("not yet valid") { self = .notYetValid }
        else if lowered.contains("hostname mismatch") || lowered.contains("ip address mismatch") { self = .wrongHost }
        else if lowered.contains("revoked") { self = .revoked }
        else if lowered.contains("self-signed") || lowered.contains("self signed") || lowered.contains("issuer certificate")
                    || lowered.contains("unable to verify") { self = .untrusted }
        else { self = .other(reason) }
    }
}

enum TLSCertificateKey {
    static func read(host: String, serverName: String?, port: Int, timeout: TimeInterval = 8) async -> TLSCertificateInfo? {
        guard let endpointPort = NWEndpoint.Port(rawValue: UInt16(clamping: port)) else { return nil }
        let tls = NWProtocolTLS.Options()
        let found = Once<TLSCertificateInfo?>()
        let queue = DispatchQueue(label: "Upkeep.TLSCertificateKey")
        if let serverName { sec_protocol_options_set_tls_server_name(tls.securityProtocolOptions, serverName) }
        sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, trust, complete in
            let secTrust = sec_trust_copy_ref(trust).takeRetainedValue()
            guard let leaf = (SecTrustCopyCertificateChain(secTrust) as? [SecCertificate])?.first else {
                found.fire(nil)
                complete(false)
                return
            }
            // The trust already checks the server name. The certificate is
            // read whether or not it's trusted, so the test can say why not.
            SecTrustEvaluateAsyncWithError(secTrust, queue) { _, trusted, error in
                var certificate = info(for: leaf)
                certificate.trusted = trusted
                if !trusted { certificate.problem = error.map(TLSCertificateProblem.init(trustError:)) ?? .untrusted }
                found.fire(certificate)
                complete(false)
            }
        }, queue)
        let connection = NWConnection(host: NWEndpoint.Host(host), port: endpointPort,
                                      using: NWParameters(tls: tls, tcp: NWProtocolTCP.Options()))
        defer { connection.cancel() }
        return await withCheckedContinuation { continuation in
            found.set { continuation.resume(returning: $0) }
            connection.stateUpdateHandler = { state in
                switch state {
                // A dropped handshake leaves it waiting to retry, not failed.
                case .ready, .failed, .waiting, .cancelled: found.fire(nil)
                default: break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) { found.fire(nil) }
        }
    }

    /// The first certificate in OpenSSL output, which `s_client` prints as
    /// the server's own.
    static func read(pem output: String) -> TLSCertificateInfo? {
        guard let start = output.range(of: "-----BEGIN CERTIFICATE-----"),
              let end = output.range(of: "-----END CERTIFICATE-----", range: start.upperBound..<output.endIndex),
              let der = Data(base64Encoded: String(output[start.upperBound..<end.lowerBound]), options: .ignoreUnknownCharacters),
              let certificate = SecCertificateCreateWithData(nil, der as CFData) else { return nil }
        var found = info(for: certificate)
        found.problem = TLSCertificateProblem(openSSL: output)
        found.trusted = found.problem != nil ? false : output.contains("Verification: OK") ? true : nil
        return found
    }

    static func info(for certificate: SecCertificate) -> TLSCertificateInfo {
        TLSCertificateInfo(key: describe(certificate), expires: notValidAfter(certificate), issuer: issuer(of: certificate))
    }

    /// The issuer's organisation, or its common name when it has none.
    static func issuer(of certificate: SecCertificate) -> String? {
        let oid = kSecOIDX509V1IssuerName
        guard let values = SecCertificateCopyValues(certificate, [oid] as CFArray, nil) as? [CFString: Any],
              let entry = values[oid] as? [CFString: Any],
              let fields = entry[kSecPropertyKeyValue] as? [[CFString: Any]] else { return nil }
        func field(_ id: String) -> String? {
            fields.first { ($0[kSecPropertyKeyLabel] as? String) == id }?[kSecPropertyKeyValue] as? String
        }
        return field("2.5.4.10") ?? field("2.5.4.3")
    }

    static func notValidAfter(_ certificate: SecCertificate) -> Date? {
        if #available(macOS 15, *) { return SecCertificateCopyNotValidAfterDate(certificate) as Date? }
        let oid = kSecOIDX509V1ValidityNotAfter
        guard let values = SecCertificateCopyValues(certificate, [oid] as CFArray, nil) as? [CFString: Any],
              let entry = values[oid] as? [CFString: Any],
              let seconds = (entry[kSecPropertyKeyValue] as? NSNumber)?.doubleValue else { return nil }
        return Date(timeIntervalSinceReferenceDate: seconds)
    }

    static func describe(_ certificate: SecCertificate) -> String? {
        guard let key = SecCertificateCopyKey(certificate),
              let attributes = SecKeyCopyAttributes(key) as? [CFString: Any],
              let type = attributes[kSecAttrKeyType] as? String else { return nil }
        let bits = attributes[kSecAttrKeySizeInBits] as? Int
        if type == kSecAttrKeyTypeRSA as String { return bits.map { "RSA \($0)" } ?? "RSA" }
        if type == kSecAttrKeyTypeECSECPrimeRandom as String {
            switch bits {
            case 256: return "ECDSA P-256"
            case 384: return "ECDSA P-384"
            case 521: return "ECDSA P-521"
            default: return "ECDSA"
            }
        }
        return nil
    }
}

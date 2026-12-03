import Foundation
import Testing
@testable import Upkeep

// MARK: ClientHello and reply parsing

@Test func clientHelloCarriesTheOfferAndPadsToSize() throws {
    let hello = TLSHello.clientHello(serverName: "example.com",
                                     groups: [TLSHello.x25519MLKEM768, TLSHello.x25519],
                                     shares: [(TLSHello.x25519MLKEM768, TLSHello.keyShare(for: TLSHello.x25519MLKEM768)),
                                              (TLSHello.x25519, TLSHello.keyShare(for: TLSHello.x25519))],
                                     random: TLSHello.randomBytes(32), sessionID: TLSHello.randomBytes(32))
    #expect(hello[0] == 0x16)
    #expect(Int(hello[3]) << 8 | Int(hello[4]) == hello.count - 5)
    let offer = try #require(FakeTLSServer.offer(in: hello))
    #expect(offer.groups == [TLSHello.x25519MLKEM768, TLSHello.x25519])
    #expect(offer.shares == [TLSHello.x25519MLKEM768, TLSHello.x25519])
    #expect(offer.serverName == "example.com")
    // ML-KEM-768 encapsulation key (1184) and an X25519 key (32): the size
    // that makes a browser's ClientHello span two packets.
    #expect(offer.shareSizes.first == 1_216)
    #expect(hello.count > 1_400)

    let padded = TLSHello.clientHello(serverName: nil, groups: [TLSHello.x25519],
                                      shares: [(TLSHello.x25519, TLSHello.keyShare(for: TLSHello.x25519))],
                                      padTo: 1_600, random: TLSHello.randomBytes(32), sessionID: TLSHello.randomBytes(32))
    #expect(padded.count == 1_600)
    #expect(FakeTLSServer.offer(in: padded)?.serverName == nil)
}

@Test func mlkemKeysHaveCoefficientsBelowQ() {
    let key = TLSHello.mlkem768EncapsulationKey()
    #expect(key.count == 1_184)
    for index in stride(from: 0, to: 1_152, by: 3) {
        let first = Int(key[index]) | (Int(key[index + 1]) & 0x0F) << 8
        let second = Int(key[index + 1]) >> 4 | Int(key[index + 2]) << 4
        #expect(first < 3_329 && second < 3_329)
    }
}

@Test func serverRepliesAreParsed() {
    let hello = FakeTLSServer.serverHello(group: TLSHello.x25519MLKEM768)
    #expect(TLSHello.parse(hello) == .reply(.hello(version: 0x0304, cipher: 0x1301, group: TLSHello.x25519MLKEM768)))
    // Bytes arrive in pieces; a partial record asks for more.
    #expect(TLSHello.parse(Array(hello.prefix(40))) == .needMore)
    #expect(TLSHello.parse([]) == .needMore)

    let retry = FakeTLSServer.serverHello(group: TLSHello.x25519, retry: true, cookie: [1, 2, 3])
    #expect(TLSHello.parse(retry) == .reply(.retry(group: TLSHello.x25519, cookie: [1, 2, 3])))
    #expect(TLSHello.parse([0x15, 0x03, 0x03, 0x00, 0x02, 0x02, 0x28]) == .reply(.alert(40)))
    // A change_cipher_spec before the hello is skipped.
    #expect(TLSHello.parse([0x14, 0x03, 0x03, 0x00, 0x01, 0x01] + hello)
        == .reply(.hello(version: 0x0304, cipher: 0x1301, group: TLSHello.x25519MLKEM768)))

    // TLS 1.2 names its curve in the ServerKeyExchange after the certificate.
    let legacy = FakeTLSServer.legacyHello(curve: TLSHello.p256)
    #expect(TLSHello.parse(legacy) == .reply(.hello(version: 0x0303, cipher: 0xC02F, group: TLSHello.p256)))
    #expect(TLSHello.parse(Array(legacy.dropLast(10))) == .needMore)

    // Not TLS, such as an SSH or HTTP banner.
    #expect(TLSHello.parse(Array("SSH-2.0-OpenSSH_9.9\r\n".utf8)) == .malformed)
    #expect(TLSHello.parse(Array("HTTP/1.1 400 Bad Request\r\n".utf8)) == .malformed)
    #expect(TLSHello.groupName(0x11EC) == "X25519MLKEM768")
    #expect(TLSHello.groupName(0xABCD) == "Group 0xABCD")
}

// MARK: The Radar-style checks

@Test func aDroppedConnectionIsTriedAgainBeforeItCountsAsABug() async {
    // The browser-like and split ClientHellos and the certificate read all
    // fail once, then work: no bugs, and the certificate is still read.
    let flaky = await FakeTLSServer(mlkem: true, drops: DropCounter(3)).probe()
    #expect(flaky.bugs.isEmpty)
    #expect(flaky.postQuantumHelloFails == false)
    #expect(flaky.group == TLSHello.x25519MLKEM768)
    #expect(flaky.certificateKey == "ECDSA P-256")

    // A real bug fails the retry too.
    let buggy = await FakeTLSServer(mlkem: true, splitBug: true).probe()
    #expect(buggy.bugs == [.splitClientHello])
}

@Test func probeReportsWhatABrowserGetsAndWhetherMLKEMWorks() async {
    let modern = await FakeTLSServer(mlkem: true).probe()
    #expect(modern.group == TLSHello.x25519MLKEM768)
    #expect(modern.supportsMLKEM == true)
    #expect(modern.bugs.isEmpty)
    #expect(modern.checked == TLSHelloProbe.Bug.allCases)
    #expect(modern.certificateKey == "ECDSA P-256")
    #expect(modern.certificateExpires == Date(timeIntervalSince1970: 1_800_000_000))
    #expect(modern.cipher == 0x1301 && modern.version == 0x0304)

    let classical = await FakeTLSServer(mlkem: false).probe()
    #expect(classical.group == TLSHello.x25519)
    #expect(classical.supportsMLKEM == false)
    #expect(classical.bugs.isEmpty)
    #expect(classical.postQuantumHelloFails == false)

    // Supports ML-KEM but prefers X25519 when both are offered.
    let notPreferred = await FakeTLSServer(mlkem: true, prefersClassical: true).probe()
    #expect(notPreferred.group == TLSHello.x25519)
    #expect(notPreferred.supportsMLKEM == true)
}

@Test func probeFindsEachBugOnItsOwn() async {
    let split = await FakeTLSServer(mlkem: true, splitBug: true).probe()
    #expect(split.bugs == [.splitClientHello])

    let retry = await FakeTLSServer(mlkem: true, retryBug: true).probe()
    #expect(retry.bugs == [.helloRetryFailure])

    // A classical server that chokes on the ML-KEM key share a browser
    // sends: browsers can't connect, and the retry path is still checked.
    let unknown = await FakeTLSServer(mlkem: false, unknownShareBug: true).probe()
    #expect(unknown.bugs == [.unknownKeyShare])
    #expect(unknown.postQuantumHelloFails)
    #expect(unknown.group == TLSHello.x25519)

    let both = await FakeTLSServer(mlkem: false, unknownShareBug: true, retryBug: true).probe()
    #expect(both.bugs == [.helloRetryFailure, .unknownKeyShare])
}

@Test func probeHandlesTLS12AndUnreachableServers() async {
    let legacy = await FakeTLSServer(mlkem: false, tls13: false).probe()
    #expect(legacy.version == 0x0303)
    #expect(legacy.group == TLSHello.x25519)
    #expect(legacy.supportsMLKEM == false)
    // Key share bugs need TLS 1.3; only the split is checked.
    #expect(legacy.checked == [.splitClientHello])

    let refused = await FakeTLSServer(mlkem: true, refuse: true).probe()
    #expect(refused.failure == "The server refused the connection.")
    #expect(refused.checked.isEmpty)

    let silent = await FakeTLSServer(mlkem: true, silent: true).probe()
    #expect(silent.failure == "The server didn't answer the TLS ClientHello.")
}

// MARK: Test Server

@Test func httpsServersAreTestedWithUpkeepsOwnClientHellos() async {
    let calls = CallLog()
    let tester = PostQuantumServerTester(
        run: { executable, arguments in calls.append("run " + ([executable] + arguments).joined(separator: " ")); return nil },
        isExecutable: { _ in false },
        openSSLVersion: { _ in nil },
        probeTLS: { host, serverName, port in
            calls.append("probe \(host) \(serverName ?? "-") \(port)")
            var report = TLSHelloProbe.Report(group: TLSHello.x25519MLKEM768, version: 0x0304, cipher: 0x1301, supportsMLKEM: true)
            report.checked = TLSHelloProbe.Bug.allCases
            report.bugs = host == "buggy.example" ? [.splitClientHello] : []
            report.certificateKey = "RSA 2048"
            return report
        }
    )
    let result = await tester.test("example.com", protocolName: .https)
    #expect(result.isPostQuantum == true)
    #expect(result.negotiated == "X25519MLKEM768")
    #expect(result.tlsVersion == "TLSv1.3")
    #expect(result.cipher == "TLS_AES_128_GCM_SHA256")
    #expect(result.signature == "RSA 2048")
    #expect(result.checkedTLSBugs.count == 3)
    #expect(await tester.test("buggy.example", protocolName: .https).tlsBugs == [.splitClientHello])

    // No server name for an IP address; mail on its implicit-TLS port is
    // direct TLS too. Nothing needs OpenSSL.
    _ = await tester.test("[::1]:8443", protocolName: .https)
    _ = await tester.test("imaps://mail.example.com", protocolName: .https)
    _ = await tester.test("mail.example.com:465", protocolName: .smtp)
    #expect(calls.all == ["probe example.com example.com 443", "probe buggy.example buggy.example 443",
                          "probe ::1 - 8443", "probe mail.example.com mail.example.com 993",
                          "probe mail.example.com mail.example.com 465"])

    // STARTTLS still uses OpenSSL, and says so when it's missing.
    let startTLS = await tester.test("mail.example.com", protocolName: .smtp)
    #expect(startTLS.message.contains("brew install openssl@3"))
    #expect(calls.all.count == 5)
}

@MainActor @Test func helloResultsExplainWhatHappened() {
    let target = PostQuantumServerTester.Target(host: "example.com", port: nil, protocolName: .https)
    let now = Date()
    func result(_ report: TLSHelloProbe.Report) -> PostQuantumServerTester.Result {
        PostQuantumServerTester.helloResult(target: target, report: report, now: now)
    }
    let failing = result(.init(group: TLSHello.x25519, version: 0x0304, cipher: 0x1301, supportsMLKEM: false,
                               postQuantumHelloFails: true, bugs: [.unknownKeyShare], checked: TLSHelloProbe.Bug.allCases))
    #expect(failing.isPostQuantum == false)
    #expect(failing.message.contains("as current browsers do, fail"))
    #expect(PostQuantumServerTestSheet.status(for: failing) == .actionNeeded)

    let legacy = result(.init(group: TLSHello.p256, version: 0x0303, cipher: 0xC02F, supportsMLKEM: false))
    #expect(legacy.message.contains("TLS 1.2"))
    #expect(legacy.negotiated == "P-256")

    let preferred = result(.init(group: TLSHello.x25519, version: 0x0304, cipher: 0x1301, supportsMLKEM: true))
    #expect(PostQuantumServerTestSheet.status(for: preferred) == .limited)

    let refused = result(.init(failure: "The server refused the connection."))
    #expect(refused.isPostQuantum == nil)
    #expect(refused.message == "The server refused the connection.")
}

// MARK: Fake server

private final class CallLog: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String] = []
    func append(_ entry: String) { lock.withLock { entries.append(entry) } }
    var all: [String] { lock.withLock { entries } }
}

/// A TLS server that answers ClientHellos the way real servers do, with
/// optional bugs.
private struct FakeTLSServer: Sendable {
    var mlkem: Bool
    var prefersClassical = false
    var tls13 = true
    var splitBug = false
    var unknownShareBug = false
    var retryBug = false
    var refuse = false
    var silent = false
    /// Drops this many large ClientHellos, and certificate reads, before
    /// answering normally, as a busy server or network can.
    var drops: DropCounter?

    func probe() async -> TLSHelloProbe.Report {
        let server = self
        let probe = TLSHelloProbe(connect: { _, _ in
            if server.refuse { throw TLSHelloConnectError.refused }
            return FakeConnection(server: server)
        }, splitPause: .zero, certificate: { _, _, _ in
            if server.drops?.take() == true { return nil }
            return TLSCertificateInfo(key: "ECDSA P-256", expires: Date(timeIntervalSince1970: 1_800_000_000))
        })
        return await probe.run(host: "example.com", serverName: "example.com", port: 443)
    }

    var known: [UInt16] {
        let classical = [TLSHello.x25519, TLSHello.p256, TLSHello.p384]
        guard mlkem else { return classical }
        return prefersClassical ? classical + [TLSHello.x25519MLKEM768] : [TLSHello.x25519MLKEM768] + classical
    }

    /// The reply to a complete ClientHello; nil closes the connection.
    func answer(_ hello: [UInt8], writes: Int, isRetry: Bool) -> [UInt8]? {
        if splitBug && writes > 1 { return nil }
        if retryBug && isRetry { return nil }
        guard let offer = Self.offer(in: hello) else { return nil }
        guard tls13 else {
            guard let curve = known.first(where: offer.groups.contains) else { return Self.alert(40) }
            return Self.legacyHello(curve: curve)
        }
        if unknownShareBug && offer.shares.contains(where: { !known.contains($0) }) { return nil }
        if let shared = known.first(where: offer.shares.contains) { return Self.serverHello(group: shared) }
        guard let wanted = known.first(where: offer.groups.contains), !isRetry else { return Self.alert(40) }
        return Self.serverHello(group: wanted, retry: true)
    }

    struct Offer { var groups: [UInt16]; var shares: [UInt16]; var shareSizes: [Int]; var serverName: String? }

    /// Reads a ClientHello record built by TLSHello.clientHello.
    static func offer(in record: [UInt8]) -> Offer? {
        func u16(_ i: Int) -> Int { Int(record[i]) << 8 | Int(record[i + 1]) }
        guard record.count > 50, record[0] == 0x16, record[5] == 1 else { return nil }
        var i = 9 + 2 + 32
        i += 1 + Int(record[i])
        i += 2 + u16(i)
        i += 1 + Int(record[i])
        let end = i + 2 + u16(i)
        i += 2
        var offer = Offer(groups: [], shares: [], shareSizes: [], serverName: nil)
        while i + 4 <= end {
            let type = u16(i), size = u16(i + 2)
            let body = Array(record[(i + 4)..<(i + 4 + size)])
            i += 4 + size
            switch type {
            case 0x0000: offer.serverName = String(decoding: body[5...], as: UTF8.self)
            case 0x000A: offer.groups = stride(from: 2, to: body.count, by: 2).map { UInt16(body[$0]) << 8 | UInt16(body[$0 + 1]) }
            case 0x0033:
                var j = 2
                while j + 4 <= body.count {
                    offer.shares.append(UInt16(body[j]) << 8 | UInt16(body[j + 1]))
                    let length = Int(body[j + 2]) << 8 | Int(body[j + 3])
                    offer.shareSizes.append(length)
                    j += 4 + length
                }
            default: break
            }
        }
        return offer
    }

    static func serverHello(group: UInt16, retry: Bool = false, cookie: [UInt8]? = nil) -> [UInt8] {
        var extensions: [UInt8] = [0x00, 0x2B, 0x00, 0x02, 0x03, 0x04]
        let share = retry ? [UInt8(group >> 8), UInt8(group & 0xFF)]
            : [UInt8(group >> 8), UInt8(group & 0xFF), 0x00, 0x20] + [UInt8](repeating: 7, count: 32)
        extensions += [0x00, 0x33, UInt8(share.count >> 8), UInt8(share.count & 0xFF)] + share
        if let cookie {
            let body = [UInt8(cookie.count >> 8), UInt8(cookie.count & 0xFF)] + cookie
            extensions += [0x00, 0x2C, UInt8(body.count >> 8), UInt8(body.count & 0xFF)] + body
        }
        let random = retry ? TLSHello.retryRandom : [UInt8](repeating: 1, count: 32)
        let body: [UInt8] = [0x03, 0x03] + random + [32] + [UInt8](repeating: 2, count: 32) + [0x13, 0x01, 0x00]
            + [UInt8(extensions.count >> 8), UInt8(extensions.count & 0xFF)] + extensions
        return record(handshake(2, body))
    }

    static func legacyHello(curve: UInt16) -> [UInt8] {
        let hello: [UInt8] = [0x03, 0x03] + [UInt8](repeating: 1, count: 32) + [0] + [0xC0, 0x2F, 0x00]
        let certificate = handshake(11, [0x00, 0x00, 0x03, 0x00, 0x00, 0x00])
        let exchange = handshake(12, [3, UInt8(curve >> 8), UInt8(curve & 0xFF), 32] + [UInt8](repeating: 9, count: 32))
        return record(handshake(2, hello) + certificate + exchange + handshake(14, []))
    }

    static func alert(_ code: UInt8) -> [UInt8] { [0x15, 0x03, 0x03, 0x00, 0x02, 0x02, code] }

    private static func handshake(_ type: UInt8, _ body: [UInt8]) -> [UInt8] {
        [type, UInt8(body.count >> 16 & 0xFF), UInt8(body.count >> 8 & 0xFF), UInt8(body.count & 0xFF)] + body
    }

    private static func record(_ payload: [UInt8]) -> [UInt8] {
        [0x16, 0x03, 0x03, UInt8(payload.count >> 8), UInt8(payload.count & 0xFF)] + payload
    }
}

private final class DropCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var remaining: Int

    init(_ count: Int) { remaining = count }

    func take() -> Bool {
        lock.withLock {
            guard remaining > 0 else { return false }
            remaining -= 1
            return true
        }
    }
}

private final class FakeConnection: TLSHelloConnection, @unchecked Sendable {
    private let server: FakeTLSServer
    private let lock = NSLock()
    private var received: [UInt8] = []
    private var writes = 0
    private var hellosAnswered = 0
    private var pending: [UInt8] = []
    private var closed = false

    init(server: FakeTLSServer) { self.server = server }

    func send(_ bytes: [UInt8]) async throws {
        lock.withLock {
            received += bytes
            writes += 1
        }
    }

    func receive() async -> TLSHelloReceive {
        lock.withLock {
            if server.silent { return .timedOut }
            if !pending.isEmpty { defer { pending = [] }; return .data(pending) }
            if closed { return .closed }
            // Skip a change_cipher_spec before a retried ClientHello.
            while received.count >= 6, received[0] == 0x14 { received.removeFirst(6) }
            guard received.count >= 5 else { return .closed }
            let length = Int(received[3]) << 8 | Int(received[4])
            guard received.count >= 5 + length else { return .closed }
            let hello = Array(received[..<(5 + length)])
            received.removeFirst(5 + length)
            let isRetry = hellosAnswered > 0
            hellosAnswered += 1
            // Writes that made up this ClientHello only.
            defer { writes = 0 }
            if hello.count > 1_000, server.drops?.take() == true {
                closed = true
                return .closed
            }
            guard let reply = server.answer(hello, writes: writes, isRetry: isRetry) else {
                closed = true
                return .closed
            }
            return .data(reply)
        }
    }

    func close() { lock.withLock { closed = true } }
}

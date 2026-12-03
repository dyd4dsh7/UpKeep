import Foundation
import Testing
@testable import Upkeep

// Outputs below were copied from real tools on macOS 27.3.

private let appleSSHConfig = """
user hayden
kexalgorithms ecdh-sha2-nistp256,mlkem768x25519-sha256,sntrup761x25519-sha512,sntrup761x25519-sha512@openssh.com,curve25519-sha256,curve25519-sha256@libssh.org,ecdh-sha2-nistp384
"""
private let preferredSSHConfig = "kexalgorithms mlkem768x25519-sha256,sntrup761x25519-sha512,curve25519-sha256,ecdh-sha2-nistp256\n"
private let modernKex = "curve25519-sha256\nsntrup761x25519-sha512\nmlkem768x25519-sha256\necdh-sha2-nistp256\n"

@Test func sshFlagsMacOSPolicyThatOffersClassicalKeyExchangeFirst() {
    let finding = PostQuantumRules.ssh(path: "/usr/bin/ssh", versionOutput: "OpenSSH_10.6p1, LibreSSL 3.3.6",
                                       supportedKex: modernKex, effectiveConfig: appleSSHConfig)
    #expect(finding.status == .actionNeeded)
    #expect(finding.version == "10.6")
    #expect(finding.summary.contains("ecdh-sha2-nistp256"))
    #expect(finding.summary.contains("/etc/ssh/crypto.conf"))
    #expect(finding.copyableFix == "Host *\n    KexAlgorithms ^mlkem768x25519-sha256")
}

@Test func sshIsReadyWhenMLKEMIsOfferedFirst() {
    let finding = PostQuantumRules.ssh(path: "/opt/homebrew/bin/ssh", versionOutput: "OpenSSH_10.2p1, OpenSSL 3.6.0",
                                       supportedKex: modernKex, effectiveConfig: preferredSSHConfig)
    #expect(finding.status == .ready)
    #expect(finding.copyableFix == nil)
}

@Test func sshWithoutMLKEMNeedsAnUpdateNotAConfigLine() {
    let finding = PostQuantumRules.ssh(path: "/usr/bin/ssh", versionOutput: "OpenSSH_9.8p1, LibreSSL 3.3.6",
                                       supportedKex: "curve25519-sha256\nsntrup761x25519-sha512\n",
                                       effectiveConfig: "kexalgorithms sntrup761x25519-sha512,curve25519-sha256")
    #expect(finding.status == .actionNeeded)
    #expect(finding.copyableFix == "brew install openssh")
    #expect(finding.fix == .macOSUpdate)
    #expect(finding.action?.contains("Update macOS") == true)
}

@Test func sshConfigThatRemovesMLKEMIsReported() {
    let finding = PostQuantumRules.ssh(path: "/usr/bin/ssh", versionOutput: "OpenSSH_10.6p1",
                                       supportedKex: modernKex, effectiveConfig: "kexalgorithms curve25519-sha256")
    #expect(finding.status == .actionNeeded)
    #expect(finding.summary.contains("leaves out ML-KEM"))
}

@Test func sshFallsBackToVersionWhenKexListIsUnavailable() {
    let finding = PostQuantumRules.ssh(path: "/usr/bin/ssh", versionOutput: "OpenSSH_9.9p2", supportedKex: nil,
                                       effectiveConfig: preferredSSHConfig)
    #expect(finding.status == .ready)
}

@Test func tlsLibraryParsingCoversToolFormats() {
    #expect(TLSLibrary.parse("OpenSSL 4.1.0 23 Oct 2026 (Library: OpenSSL 4.1.0 23 Oct 2026)") == TLSLibrary(family: .openSSL, version: "4.1.0"))
    #expect(TLSLibrary.parse("curl 8.14.1 (x86_64-apple-darwin26.0) libcurl/8.14.1 LibreSSL/3.3.6 (SecureTransport)") == TLSLibrary(family: .libreSSL, version: "3.3.6"))
    #expect(TLSLibrary.parse("OpenSSL 3.0.13 30 Jan 2024")?.supportsMLKEM == false)
    #expect(TLSLibrary.parse("OpenSSL 3.5.0 8 Apr 2025")?.supportsMLKEM == true)
    #expect(TLSLibrary.parse("LibreSSL 4.3.1")?.supportsMLKEM == true)
    #expect(TLSLibrary.parse("libcurl/8.1 BoringSSL")?.supportsMLKEM == nil)
}

@Test func macOSToolsWithoutSupportAreLimitedNotActionable() {
    let curl = PostQuantumRules.tlsTool(name: "curl", path: "/usr/bin/curl",
        output: "curl 8.14.1 (x86_64-apple-darwin26.0) libcurl/8.14.1 LibreSSL/3.3.6 (SecureTransport) zlib/1.2.12\n")
    #expect(curl.status == .limited)
    #expect(curl.name == "curl")
    #expect(curl.version == "8.14.1 · LibreSSL 3.3.6")
    #expect(curl.action?.contains("Homebrew") == true)

    let homebrew = PostQuantumRules.tlsTool(name: "OpenSSL", path: "/opt/homebrew/bin/openssl", output: "OpenSSL 3.4.1 11 Feb 2025")
    #expect(homebrew.status == .actionNeeded)
}

@Test func runtimesAreJudgedByTheirTLSLibrary() {
    #expect(PostQuantumRules.node(path: "/opt/homebrew/bin/node", output: "v26.14.0 3.5.9\n").status == .ready)
    let oldNode = PostQuantumRules.node(path: "/Users/me/.nvm/versions/node/v20.11.0/bin/node", output: "v20.11.0 3.0.13+quic\n")
    #expect(oldNode.status == .actionNeeded)
    #expect(oldNode.version == "20.11.0 · OpenSSL 3.0.13")
    #expect(PostQuantumRules.python(path: "/opt/homebrew/bin/python3", output: "3.14.2\nOpenSSL 4.1.0 23 Oct 2026\n").status == .ready)
    #expect(PostQuantumRules.python(path: "/opt/homebrew/bin/python3", output: "3.14.2\n").status == .unknown)
    #expect(PostQuantumRules.go(path: "/opt/homebrew/bin/go", output: "go version go1.24.1 darwin/arm64").status == .ready)
    #expect(PostQuantumRules.go(path: "/usr/local/go/bin/go", output: "go version go1.23.8 darwin/arm64").status == .actionNeeded)
}

@Test func browsersUseTheirFirstDefaultMLKEMRelease() {
    func status(_ id: String, _ version: String) -> PostQuantumStatus? {
        PostQuantumRules.browser(bundleIdentifier: id, name: "Browser", version: version, path: "/Applications/B.app")?.status
    }
    #expect(status("com.google.Chrome", "131.0.6778.86") == .ready)
    #expect(status("com.google.Chrome.canary", "130.0.1") == .actionNeeded)
    #expect(status("com.microsoft.edgemac", "143.0.3650.66") == .ready)
    #expect(status("org.mozilla.firefox", "131.0.3") == .actionNeeded)
    #expect(status("org.mozilla.firefox", "132.0") == .ready)
    // Safari follows macOS networking: Apple ships Safari 26 to macOS 15 too.
    func safari(_ version: String, macOS: Int?) -> PostQuantumStatus? {
        PostQuantumRules.browser(bundleIdentifier: "com.apple.Safari", name: "Safari", version: version,
                                 path: "/Applications/Safari.app", macOSMajor: macOS)?.status
    }
    #expect(safari("26.2", macOS: 26) == .ready)
    #expect(safari("26.1", macOS: 15) == .actionNeeded)
    #expect(safari("18.6", macOS: 27) == .ready)
    #expect(safari("26.2", macOS: nil) == .unknown)
    #expect(status("com.example.Other", "1.0") == nil)
}

@Test func macOSNetworkingNeedsTahoeOrLater() {
    #expect(PostQuantumRules.macOS(version: OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 0)).status == .ready)
    let sequoia = PostQuantumRules.macOS(version: OperatingSystemVersion(majorVersion: 15, minorVersion: 7, patchVersion: 1))
    #expect(sequoia.status == .actionNeeded)
    #expect(sequoia.version == "15.7.1")
}

@Test func inspectorProbesOnlyLocalToolsAndListsActionsFirst() async {
    let outputs: [String: String] = [
        "/usr/bin/ssh -V": "OpenSSH_10.6p1, LibreSSL 3.3.6",
        "/usr/bin/ssh -Q kex": modernKex,
        "/usr/bin/ssh -G \(PostQuantumInspector.sshProbeHost)": appleSSHConfig,
        "/usr/bin/curl -V": "curl 8.14.1 (x86_64-apple-darwin26.0) libcurl/8.14.1 LibreSSL/3.3.6",
        "/opt/homebrew/bin/openssl version": "OpenSSL 4.1.0 23 Oct 2026"
    ]
    let commands = CommandLog()
    let inspector = PostQuantumInspector(
        run: { executable, arguments in
            let key = ([executable] + arguments).joined(separator: " ")
            commands.append(key)
            return outputs[key]
        },
        isExecutable: { ["/usr/bin/ssh", "/usr/bin/curl", "/opt/homebrew/bin/openssl"].contains($0) },
        operatingSystemVersion: OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 0)
    )
    let findings = PostQuantumState.sorted(await inspector.inspect(browsers: [
        .init(bundleIdentifier: "org.mozilla.firefox", name: "Firefox", version: "128.0", path: "/Applications/Firefox.app"),
        .init(bundleIdentifier: "com.example.Notes", name: "Notes", version: "1.0", path: "/Applications/Notes.app")
    ]))

    #expect(findings.map(\.name) == ["Firefox", "SSH", "curl", "Database dumps", "macOS networking", "OpenSSL"])
    #expect(findings.map(\.status) == [.actionNeeded, .actionNeeded, .limited, .unknown, .ready, .ready])
    // Only version and configuration queries run; nothing connects anywhere.
    #expect(commands.all.allSatisfy { $0.hasSuffix(" -V") || $0.hasSuffix(" version") || $0.contains(" -Q kex") || $0.contains(" -G ") })
    #expect(findings.first { $0.name == "SSH" }?.fix == .sshConfig)
}

@Test func postQuantumLinksOpenThePage() {
    #expect(UpkeepLink(URL(string: "upkeep://post-quantum")!) == .show(.postQuantum))
    #expect(UpkeepLink(URL(string: "upkeep://pqc")!) == .show(.postQuantum))
}

private final class CommandLog: @unchecked Sendable {
    private let lock = NSLock()
    private var commands: [String] = []
    var all: [String] { lock.withLock { commands } }
    func append(_ command: String) { lock.withLock { commands.append(command) } }
}

// MARK: - More checks

@Test func sshHostBlocksThatChangeKeyExchangeAreReported() {
    let config = """
    Host roofcloud legacy-box
      HostName 10.0.0.2
    Host *.internal !bastion
      User admin
    Host -oProxyCommand=evil
    """
    #expect(PostQuantumRules.sshHostAliases(inConfig: config) == ["roofcloud", "legacy-box"])

    let global = ["mlkem768x25519-sha256", "curve25519-sha256"]
    #expect(PostQuantumRules.sshHost(alias: "roofcloud", effectiveConfig: "kexalgorithms mlkem768x25519-sha256,curve25519-sha256",
                                     globalKex: global) == nil)
    let legacy = PostQuantumRules.sshHost(alias: "legacy-box", effectiveConfig: "kexalgorithms diffie-hellman-group14-sha1",
                                          globalKex: global)
    #expect(legacy?.status == .actionNeeded)
    #expect(legacy?.summary.contains("leaves out ML-KEM") == true)
}

@Test func gnuPGRubyAndHomebrewOwnershipAreRead() {
    #expect(PostQuantumRules.gnuPG(path: "/opt/homebrew/bin/gpg", output: "gpg (GnuPG) 2.5.16\nlibgcrypt 1.11.2").status == .ready)
    let old = PostQuantumRules.gnuPG(path: "/opt/homebrew/bin/gpg", output: "gpg (GnuPG) 2.4.7\n", homebrewFormula: "gnupg")
    #expect(old.status == .actionNeeded)
    #expect(old.homebrewFormulae == ["gnupg"])
    #expect(PostQuantumRules.gnuPG(path: "/usr/local/MacGPG2/bin/gpg", output: "gpg (GnuPG/MacGPG2) 2.2.41").version == "2.2.41")

    let ruby = PostQuantumRules.ruby(path: "/opt/homebrew/opt/ruby/bin/ruby", output: "3.4.1\nOpenSSL 3.4.0 22 Oct 2024\n",
                                     homebrewFormula: "ruby")
    #expect(ruby.status == .actionNeeded)
    // Homebrew tools link Homebrew's OpenSSL, so its update is offered too.
    #expect(ruby.homebrewFormulae == ["ruby", "openssl@3"])

    #expect(PostQuantumRules.homebrewFormula(resolvedPath: "/opt/homebrew/Cellar/openssl@3/3.6.0/bin/openssl") == "openssl@3")
    #expect(PostQuantumRules.homebrewFormula(resolvedPath: "/usr/bin/openssl") == nil)
}

@Test func browserPoliciesAndMacOSFallbackAreActionable() {
    let brave = PostQuantumRules.browser(bundleIdentifier: "com.brave.Browser", name: "Brave", version: "158.1.100.62",
                                         path: "/Applications/Brave Browser.app")
    #expect(brave?.status == .ready)
    let blocked = PostQuantumRules.browser(bundleIdentifier: "com.google.Chrome", name: "Chrome", version: "143.0",
                                           path: "/Applications/Google Chrome.app", policyDisabled: true)
    #expect(blocked?.status == .actionNeeded)
    #expect(blocked?.summary.contains("turned off") == true)

    #expect(PostQuantumRules.firefoxPrefsDisablePostQuantum("user_pref(\"security.tls.enable_kyber\", false);\n"))
    #expect(!PostQuantumRules.firefoxPrefsDisablePostQuantum("user_pref(\"security.tls.enable_kyber\", true);\n"))

    let fallback = PostQuantumRules.macOS(version: OperatingSystemVersion(majorVersion: 26, minorVersion: 2, patchVersion: 0),
                                          allowsClassicalFallback: true)
    #expect(fallback.status == .actionNeeded)
    #expect(fallback.copyableFix == "defaults delete com.apple.network.tls AllowPQTLSFallback")
    #expect(PostQuantumRules.macOS(version: OperatingSystemVersion(majorVersion: 15, minorVersion: 0, patchVersion: 0)).fix == .macOSUpdate)
}

@Test func inspectorFindsVersionManagersPoliciesAndHostOverrides() async {
    let home = "/Users/test"
    let nvm = "\(home)/.nvm/versions/node"
    let uv = "\(home)/.local/share/uv/python"
    let outputs: [String: String] = [
        "\(nvm)/v26.14.0/bin/node -p process.version + ' ' + process.versions.openssl": "v26.14.0 3.5.9",
        "\(nvm)/v20.11.0/bin/node -p process.version + ' ' + process.versions.openssl": "v20.11.0 3.0.13+quic",
        "\(uv)/cpython-3.12.8-macos-aarch64-none/bin/python3 -I -c import ssl, sys; print(sys.version.split()[0]); print(ssl.OPENSSL_VERSION)": "3.12.8\nOpenSSL 3.0.15 3 Sep 2024",
        "/usr/bin/ssh -V": "OpenSSH_10.6p1",
        "/usr/bin/ssh -Q kex": modernKex,
        "/usr/bin/ssh -G \(PostQuantumInspector.sshProbeHost)": preferredSSHConfig,
        "/usr/bin/ssh -G old-server": "kexalgorithms diffie-hellman-group14-sha1\n",
        "/usr/bin/ssh -G github": preferredSSHConfig
    ]
    let executables: Set<String> = ["\(nvm)/v26.14.0/bin/node", "\(nvm)/v20.11.0/bin/node",
                                    "\(uv)/cpython-3.12.8-macos-aarch64-none/bin/python3", "/usr/bin/ssh"]
    let inspector = PostQuantumInspector(
        run: { executable, arguments in outputs[([executable] + arguments).joined(separator: " ")] },
        isExecutable: { executables.contains($0) },
        listDirectory: { path in
            switch path {
            case nvm: ["v20.11.0", "v26.14.0", ".DS_Store"]
            case uv: ["cpython-3.12.8-macos-aarch64-none"]
            case "\(home)/Library/Application Support/Firefox/Profiles": ["abc.default-release"]
            default: []
            }
        },
        readText: { path in
            switch path {
            case "\(home)/.ssh/config": "Host old-server\n  KexAlgorithms diffie-hellman-group14-sha1\nHost github\n  HostName github.com\n"
            case "\(home)/Library/Application Support/Firefox/Profiles/abc.default-release/prefs.js":
                "user_pref(\"security.tls.enable_kyber\", false);"
            default: nil
            }
        },
        preference: { key, domain in key == "AllowPQTLSFallback" && domain == "com.apple.network.tls" ? true : nil },
        home: home,
        operatingSystemVersion: OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 0)
    )
    let findings = await inspector.inspect(browsers: [
        .init(bundleIdentifier: "org.mozilla.firefox", name: "Firefox", version: "146.0", path: "/Applications/Firefox.app")
    ])
    let byName = Dictionary(findings.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })

    #expect(byName["Firefox"]?.status == .actionNeeded)
    #expect(byName["macOS networking"]?.status == .actionNeeded)
    #expect(findings.filter { $0.name == "Node.js" }.map(\.status).sorted() == [.actionNeeded, .ready])
    #expect(byName["Python"]?.status == .actionNeeded)
    #expect(byName["SSH"]?.status == .ready)
    #expect(byName["SSH host “old-server”"]?.status == .actionNeeded)
    #expect(byName["SSH host “github”"] == nil)
}

// MARK: - Apps, servers and storage

@Test func electronAppsNeedElectron35() {
    let old = PostQuantumRules.electronApp(name: "Chat", path: "/Applications/Chat.app", electronVersion: "28.3.3")
    #expect(old.status == .actionNeeded)
    #expect(old.kind == .app)
    #expect(old.version == "Electron 28.3.3")
    #expect(old.origin == "Installed app")
    #expect(PostQuantumRules.electronApp(name: "Code", path: "/Applications/Code.app", electronVersion: "37.2.0").status == .ready)
    #expect(PostQuantumRules.electronApp(name: "Odd", path: "/Applications/Odd.app", electronVersion: "").status == .unknown)
}

@Test func webServersNeedModernTLS() {
    #expect(PostQuantumRules.caddy(path: "/opt/homebrew/bin/caddy", output: "v2.10.0 h1:abc=").status == .ready)
    let oldCaddy = PostQuantumRules.caddy(path: "/opt/homebrew/bin/caddy", output: "v2.8.4 h1:abc=", homebrewFormula: "caddy")
    #expect(oldCaddy.status == .actionNeeded)
    #expect(oldCaddy.homebrewFormulae == ["caddy"])

    let modern = "nginx version: nginx/1.29.1\nbuilt with OpenSSL 3.5.2 5 Aug 2025\nTLS SNI support enabled"
    #expect(PostQuantumRules.nginx(path: "/opt/homebrew/bin/nginx", output: modern, configuredCurves: []).status == .ready)
    let pinned = PostQuantumRules.nginx(path: "/opt/homebrew/bin/nginx", output: modern, configuredCurves: ["X25519:prime256v1"])
    #expect(pinned.status == .actionNeeded)
    #expect(pinned.copyableFix == PostQuantumRules.nginxCurveFix)
    #expect(PostQuantumRules.nginx(path: "/opt/homebrew/bin/nginx", output: modern,
                                   configuredCurves: ["X25519MLKEM768:X25519"]).status == .ready)
    let old = PostQuantumRules.nginx(path: "/opt/homebrew/bin/nginx",
                                     output: "nginx version: nginx/1.27.0\nbuilt with OpenSSL 3.3.1 4 Jun 2024",
                                     configuredCurves: [], homebrewFormula: "nginx")
    #expect(old.status == .actionNeeded)
    #expect(old.homebrewFormulae == ["nginx", "openssl@3"])

    let config = """
    # ssl_ecdh_curve X25519;
    server {
        ssl_ecdh_curve   X25519:prime256v1 ;
        ssl_ecdh_curve auto;
    }
    """
    #expect(PostQuantumRules.nginxCurves(inConfig: config) == ["X25519:prime256v1"])
}

@Test func storageChecksFileVaultAndLargeDumps() {
    #expect(PostQuantumRules.fileVault(output: "FileVault is On.").status == .ready)
    let off = PostQuantumRules.fileVault(output: "FileVault is Off.")
    #expect(off.status == .actionNeeded)
    guard case .openSettings(let address)? = off.fix else { Issue.record("Expected a settings fix"); return }
    #expect(address.contains("FileVault"))
    #expect(PostQuantumRules.fileVault(output: "").status == .unknown)

    #expect(PostQuantumRules.databaseDumps(nil).status == .unknown)
    #expect(PostQuantumRules.databaseDumps([(path: "/Users/me/small.sql", bytes: 2_000)]).status == .ready)
    let megabyte: Int64 = 1_024 * 1_024
    let dumps = PostQuantumRules.databaseDumps([
        (path: "/Users/me/small.sql", bytes: 2_000),
        (path: "/Users/me/prod.sql.gz", bytes: 40 * megabyte),
        (path: "/Users/me/big.dump", bytes: 900 * megabyte)
    ])
    #expect(dumps.status == .actionNeeded)
    #expect(dumps.files == ["/Users/me/big.dump", "/Users/me/prod.sql.gz"])
    #expect(dumps.version?.hasPrefix("2 files") == true)
}

@Test func inspectorReadsElectronServersAndStorageLocally() async {
    let home = "/Users/tester"
    let outputs: [String: String] = [
        "/usr/bin/fdesetup status": "FileVault is Off.",
        "/opt/homebrew/bin/nginx -V": "nginx version: nginx/1.29.1\nbuilt with OpenSSL 3.5.2 5 Aug 2025",
        "/opt/homebrew/bin/caddy version": "v2.10.2 h1:abc="
    ]
    let commands = CommandLog()
    let inspector = PostQuantumInspector(
        run: { executable, arguments in
            let key = ([executable] + arguments).joined(separator: " ")
            commands.append(key)
            if executable == "/usr/bin/mdfind" {
                let size = "   kMDItemFSSize = \(50 * 1_024 * 1_024)"
                return "\(home)/Documents/prod.sql\(size)\n\(home)/Library/Caches/x.sql\(size)\n\(home)/app/node_modules/y.sql\(size)\n"
            }
            return outputs[key]
        },
        isExecutable: { ["/usr/bin/fdesetup", "/usr/bin/mdfind", "/opt/homebrew/bin/nginx", "/opt/homebrew/bin/caddy"].contains($0) },
        listDirectory: { $0 == "/opt/homebrew/etc/nginx/servers" ? ["site.conf", "notes.txt"] : [] },
        readText: { $0 == "/opt/homebrew/etc/nginx/servers/site.conf" ? "ssl_ecdh_curve X25519;" : nil },
        plistValue: { path, key in
            path == "/Applications/Chat.app/Contents/Frameworks/Electron Framework.framework/Resources/Info.plist"
                && key == "CFBundleVersion" ? "30.0.1" : nil
        },
        home: home,
        operatingSystemVersion: OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 0)
    )
    let findings = await inspector.inspect(browsers: [
        .init(bundleIdentifier: "com.example.chat", name: "Chat", version: "5.0", path: "/Applications/Chat.app"),
        .init(bundleIdentifier: "com.example.notes", name: "Notes", version: "1.0", path: "/Applications/Notes.app")
    ])
    let byName = Dictionary(findings.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })

    #expect(byName["Chat"]?.status == .actionNeeded)
    #expect(byName["Notes"] == nil)
    #expect(byName["Caddy"]?.status == .ready)
    #expect(byName["nginx"]?.status == .actionNeeded)
    #expect(byName["FileVault"]?.status == .actionNeeded)
    // Dumps inside Library and node_modules are left out.
    #expect(byName["Database dumps"]?.files == ["\(home)/Documents/prod.sql"])
    // Spotlight is searched only inside the home folder.
    #expect(commands.all.contains { $0.hasPrefix("/usr/bin/mdfind -onlyin \(home) ") })
}

// MARK: - Test Server

@Test func serverTargetsAreParsedAndUnsafeHostsRejected() {
    typealias Tester = PostQuantumServerTester
    func target(_ input: String, _ protocolName: Tester.ServerProtocol = .https) -> Tester.Target? {
        Tester.parseTarget(input, protocolName: protocolName)
    }
    #expect(target("https://example.com/path") == .init(host: "example.com", port: nil, protocolName: .https))
    #expect(target("example.com:8443") == .init(host: "example.com", port: 8443, protocolName: .https))
    // Without a typed port, SSH uses the Port in ~/.ssh/config.
    #expect(target("git@github.com", .ssh) == .init(host: "git@github.com", port: nil, protocolName: .ssh))
    #expect(target("box", .ssh)?.display == "box")
    #expect(target("git.example.com:22") == .init(host: "git.example.com", port: 22, protocolName: .ssh))
    #expect(target("[::1]:8443") == .init(host: "::1", port: 8443, protocolName: .https))
    #expect(target("fe80::1") == .init(host: "fe80::1", port: nil, protocolName: .https))
    let ipv6 = PostQuantumServerTester.Target(host: "::1", port: 8443, protocolName: .https)
    #expect(ipv6.key == "[::1]:8443:https")
    #expect(target(ipv6.key) == ipv6)
    // A typed default port is the same server, except for SSH.
    #expect(target("github.com:443") == target("github.com"))
    #expect(target("github.com:443")?.key == "github.com:https")
    #expect(target("[::1]:443")?.key == "[::1]:https")
    #expect(target("db.example.com:5432", .postgres)?.key == "db.example.com:postgres")
    #expect(target("git.example.com:22", .ssh)?.key == "git.example.com:22:ssh")
    let alias = PostQuantumServerTester.Target(host: "box", port: nil, protocolName: .ssh)
    #expect(alias.key == "box:ssh")
    #expect(target(alias.key) == alias)
    // A database port implies STARTTLS for that database.
    #expect(target("db.example.com:5432") == .init(host: "db.example.com", port: 5432, protocolName: .postgres))
    #expect(target("postgresql://db.example.com") == .init(host: "db.example.com", port: nil, protocolName: .postgres))
    #expect(target("mail.example.com", .smtp)?.port == 587)
    // Saved servers round-trip through their key.
    let saved = Tester.Target(host: "db.example.com", port: 6543, protocolName: .mysql)
    #expect(target(saved.key) == saved)
    #expect(target("example.com:22:telnet") == nil)
    #expect(target("-oProxyCommand=sh", .ssh) == nil)
    #expect(target("example.com; rm -rf /") == nil)
    #expect(Tester.splitTargets("a.com, b.com\nc.com;d.com  e.com") == ["a.com", "b.com", "c.com", "d.com", "e.com"])
}

@Test func starttlsResultsReadTheCertificateFromFullOpenSSLOutput() {
    // What `openssl s_client -starttls smtp` prints without -brief, trimmed.
    let output = """
    CONNECTED(00000005)
    ---
    Server certificate
    -----BEGIN CERTIFICATE-----
    MIIBajCCARCgAwIBAgIUdwGq74Lo/FFcJAybNTF3ouLsFp8wCgYIKoZIzj0EAwIw
    GzEZMBcGA1UEAwwQbWFpbC5leGFtcGxlLmNvbTAeFw0yNjAxMDEwMDAwMDBaFw0y
    NzAzMDExMjAwMDBaMBsxGTAXBgNVBAMMEG1haWwuZXhhbXBsZS5jb20wWTATBgcq
    hkjOPQIBBggqhkjOPQMBBwNCAATcF+yHd/TwP5EaZeICWLdUifq/vsO+QaORwPVJ
    4yL4u2LH61NH+T7nTCUvRPYIHZN5+XYUz5brkxod22WL7JJjozIwMDAdBgNVHQ4E
    FgQUy4CKcD6SEewgBL+JSb1UaWqD3CMwDwYDVR0TAQH/BAUwAwEB/zAKBggqhkjO
    PQQDAgNIADBFAiBo8lVCanUP9y+XIOh3MrPt8Xoi2EB+ML1YtROHBdwwQAIhAPmj
    ibRRE9X8+N8GVdQsoQJPnF86cbmX6i4Gpj4fQ9uZ
    -----END CERTIFICATE-----
    subject=CN=mail.example.com
    ---
    Peer signature type: ecdsa_secp256r1_sha256
    Peer Temp Key: X25519, 253 bits
    ---
    New, TLSv1.2, Cipher is ECDHE-ECDSA-AES128-GCM-SHA256
    SSL-Session:
        Protocol  : TLSv1.2
        Timeout   : 7200 (sec)
    """
    let target = PostQuantumServerTester.Target(host: "mail.example.com", port: 587, protocolName: .smtp)
    let result = PostQuantumServerTester.tlsResult(target: target, preferred: output, forced: output, now: Date())
    #expect(result.tlsVersion == "TLSv1.2")
    #expect(result.cipher == "ECDHE-ECDSA-AES128-GCM-SHA256")
    #expect(result.negotiated == "X25519")
    #expect(result.signature == "ECDSA P-256")
    #expect(PostQuantumServerTester.tlsResult(target: target, preferred: "", forced: "", now: Date()).message
        .hasPrefix("The server didn't answer."))
    #expect(PostQuantumServerTester.tlsGroup(in: "Peer Temp Key: ECDH, secp384r1, 384 bits") == "P-384")
    #expect(PostQuantumServerTester.tlsGroup(in: "Server Temp Key: ECDH, prime256v1, 256 bits") == "P-256")
    #expect(PostQuantumServerTester.tlsGroup(in: "Negotiated TLS1.3 group: X25519MLKEM768\nPeer Temp Key: X25519, 253 bits") == "X25519MLKEM768")
    // notAfter=Mar  1 12:00:00 2027 GMT
    #expect(result.certificateExpires == Date(timeIntervalSince1970: 1_803_902_400))
    // Self-signed, so it names itself as the issuer.
    #expect(result.certificateIssuer == "mail.example.com")
    // No verification line: trust is unknown, not assumed.
    #expect(result.certificateTrusted == nil && result.certificateProblem == nil)

    let verified = PostQuantumServerTester.tlsResult(target: target, preferred: output + "\nVerification: OK\n", forced: output, now: Date())
    #expect(verified.certificateTrusted == true)
    let mismatch = PostQuantumServerTester.tlsResult(target: target, preferred: output + "\nVerification error: hostname mismatch\n",
                                                     forced: output, now: Date())
    #expect(mismatch.certificateTrusted == false)
    #expect(mismatch.certificateProblem == .wrongHost)
}

@Test func openSSLVerificationErrorsBecomePlainReasons() {
    func problem(_ line: String) -> TLSCertificateProblem? { TLSCertificateProblem(openSSL: "Verification error: \(line)\n") }
    #expect(problem("certificate has expired") == .expired)
    #expect(problem("certificate is not yet valid") == .notYetValid)
    #expect(problem("hostname mismatch") == .wrongHost)
    #expect(problem("self-signed certificate") == .untrusted)
    #expect(problem("unable to get local issuer certificate") == .untrusted)
    #expect(problem("certificate revoked") == .revoked)
    #expect(problem("something new") == .other("something new"))
    #expect(TLSCertificateProblem(openSSL: "Verification: OK") == nil)
    #expect(TLSCertificateProblem(trustError: NSError(domain: NSOSStatusErrorDomain, code: Int(errSecHostNameMismatch))) == .wrongHost)
    #expect(TLSCertificateProblem(trustError: NSError(domain: NSOSStatusErrorDomain, code: Int(errSecCertificateRevoked))) == .revoked)
}

@MainActor @Test func savedServerRowsAndExpiryReadPlainly() {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let day: TimeInterval = 24 * 60 * 60
    #expect(PostQuantumServerTestSheet.expiryText(now + 53 * day, from: now).hasSuffix(" · in 53 days"))
    #expect(PostQuantumServerTestSheet.expiryText(now + day, from: now).hasSuffix(" · tomorrow"))
    #expect(!PostQuantumServerTestSheet.expiryText(now - day, from: now).contains("·"))

    #expect(PostQuantumServerTestSheet.savedServerDetail(nil, now: now) == "Not tested since it was saved")
    var snapshot = PostQuantumState.ServerSnapshot(status: "Post-quantum", certificateExpires: now + 30 * day, checkedAt: now - 3_600,
                                                   statusLevel: PostQuantumStatus.ready.rawValue)
    #expect(snapshot.postQuantumStatus == .ready)
    let detail = PostQuantumServerTestSheet.savedServerDetail(snapshot, now: now)
    #expect(detail.hasPrefix("Tested ") && detail.contains("certificate expires"))
    snapshot.certificateProblem = TLSCertificateProblem.wrongHost.key
    #expect(PostQuantumServerTestSheet.savedServerDetail(snapshot, now: now).hasSuffix("certificate not trusted"))
    // Records from 0.27.2 have no level yet.
    #expect(PostQuantumState.ServerSnapshot(status: "Classical only").postQuantumStatus == .unknown)
}

@Test func serverResultsReportTheDefaultAndForcedKeyExchange() {
    let now = Date()
    let target = PostQuantumServerTester.Target(host: "cloudflare.com", port: 443, protocolName: .https)
    let modern = """
    Protocol version: TLSv1.3
    Ciphersuite: TLS_AES_256_GCM_SHA384
    Signature type: ecdsa_secp256r1_sha256
    Negotiated TLS1.3 group: X25519MLKEM768
    """
    let tls = PostQuantumServerTester.tlsResult(target: target, preferred: modern, forced: modern, now: now)
    #expect(tls.isPostQuantum == true)
    #expect(tls.supportsMLKEM == true)
    #expect(tls.negotiated == "X25519MLKEM768")
    #expect(tls.tlsVersion == "TLSv1.3")
    #expect(tls.cipher == "TLS_AES_256_GCM_SHA384")
    #expect(tls.signature == "ecdsa_secp256r1_sha256")

    let classical = "Protocol version: TLSv1.3\nNegotiated TLS1.3 group: x25519\n"
    let notPreferred = PostQuantumServerTester.tlsResult(target: target, preferred: classical, forced: modern, now: now)
    #expect(notPreferred.isPostQuantum == false)
    #expect(notPreferred.supportsMLKEM == true)
    let unsupported = PostQuantumServerTester.tlsResult(target: target, preferred: classical,
                                                        forced: "handshake failure", now: now)
    #expect(unsupported.supportsMLKEM == false)
    #expect(PostQuantumServerTester.tlsResult(target: target, preferred: "connect:errno=61\nConnection refused",
                                              forced: "", now: now).isPostQuantum == nil)
    #expect(PostQuantumServerTester.tlsResult(target: target, preferred: "Didn't find STARTTLS in server response\nNew, (NONE), Cipher is (NONE)\n    Timeout   : 7200 (sec)",
                                              forced: "", now: now).message == "The server didn't offer STARTTLS.")

    let host = PostQuantumServerTester.Target(host: "github.com", port: 22, protocolName: .ssh)
    let sshOutput = """
    debug1: kex: algorithm: mlkem768x25519-sha256
    debug1: kex: server->client cipher: chacha20-poly1305@openssh.com MAC: <implicit> compression: none
    debug1: Server host key: ssh-ed25519 SHA256:abc
    git@github.com: Permission denied (publickey).
    """
    let ssh = PostQuantumServerTester.sshResult(target: host, preferred: sshOutput, forced: sshOutput, now: now)
    #expect(ssh.isPostQuantum == true)
    #expect(ssh.cipher == "chacha20-poly1305@openssh.com")
    #expect(ssh.signature == "ssh-ed25519")
    let old = PostQuantumServerTester.sshResult(target: host, preferred: "debug1: kex: algorithm: curve25519-sha256\n",
                                                forced: "no matching key exchange method found", now: now)
    #expect(old.isPostQuantum == false)
    #expect(old.supportsMLKEM == false)
}

@Test func sshTestNeverLogsInOrSavesHostKeys() async {
    let recorded = CommandLog()
    let tester = PostQuantumServerTester(
        run: { executable, arguments in
            recorded.append(([executable] + arguments).joined(separator: " "))
            return arguments.contains("KexAlgorithms=mlkem768x25519-sha256")
                ? "debug1: kex: algorithm: mlkem768x25519-sha256\n"
                : "debug1: kex: algorithm: curve25519-sha256\n"
        },
        isExecutable: { $0 == "/usr/bin/ssh" },
        openSSLVersion: { _ in nil },
        probeTLS: { _, _, _ in TLSHelloProbe.Report(failure: "offline") }
    )
    let result = await tester.test("github.com", protocolName: .ssh)
    #expect(result.isPostQuantum == false)
    #expect(result.supportsMLKEM == true)
    // One probe offering ML-KEM first, one offering only ML-KEM, after
    // asking ssh which algorithms it knows.
    let probes = recorded.all.filter { $0.contains(" -- ") }
    #expect(probes.count == 2)
    #expect(recorded.all.first == "/usr/bin/ssh -Q kex")
    for command in probes {
        for option in ["BatchMode=yes", "UserKnownHostsFile=/dev/null", "PubkeyAuthentication=no", "PasswordAuthentication=no",
                       "ControlPath=none", "-- github.com true", "LogLevel=DEBUG1"] {
            #expect(command.contains(option))
        }
        // -v would be passed on to a ProxyJump connection and log its key exchange.
        #expect(!command.contains(" -v "))
    }

    let https = await tester.test("example.com", protocolName: .https)
    #expect(https.isPostQuantum == nil)
    // HTTPS uses Upkeep's own ClientHellos, not OpenSSL.
    #expect(https.message == "offline")

    // No typed port: ssh uses the Port in ~/.ssh/config. A typed one is passed.
    #expect(recorded.all.allSatisfy { !$0.contains(" -p ") })
    _ = await tester.test("box:2222", protocolName: .ssh)
    #expect(recorded.all.last?.contains(" -p 2222 ") == true)

    // Input that isn't a host gives a result that can't be saved.
    #expect(await tester.test("bad host!", protocolName: .https).isValidTarget == false)
    #expect(https.isValidTarget)
}

@Test func startTLSProbesUseTheDatabaseProtocol() async {
    let recorded = CommandLog()
    let tester = PostQuantumServerTester(
        run: { executable, arguments in
            recorded.append(([executable] + arguments).joined(separator: " "))
            return "Protocol version: TLSv1.3\nNegotiated TLS1.3 group: X25519MLKEM768\n"
        },
        isExecutable: { $0 == "/opt/homebrew/bin/openssl" },
        openSSLVersion: { _ in "OpenSSL 3.5.1 1 Jul 2025" },
        probeTLS: { _, _, _ in TLSHelloProbe.Report(failure: "offline") }
    )
    let result = await tester.test("db.example.com:5432", protocolName: .https)
    #expect(result.isPostQuantum == true)
    #expect(result.target.protocolName == .postgres)
    // ML-KEM chosen by default, so no second probe.
    #expect(recorded.all == ["/opt/homebrew/bin/openssl s_client -connect db.example.com:5432 -servername db.example.com -groups "
        + PostQuantumServerTester.tlsGroups + " -verify_hostname db.example.com -starttls postgres"])
}

@MainActor @Test func savedServersPersistAndRetest() async throws {
    let suite = "upkeep-pq-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let tester = PostQuantumServerTester(
        run: { _, _ in "debug1: kex: algorithm: mlkem768x25519-sha256\n" },
        isExecutable: { $0 == "/usr/bin/ssh" },
        openSSLVersion: { _ in nil },
        probeTLS: { _, _, _ in TLSHelloProbe.Report(failure: "offline") }
    )
    let state = PostQuantumState(defaults: defaults)
    await state.testServers("github.com, gitlab.com github.com", protocolName: .ssh, tester: tester)
    // Repeats are tested once; results keep the order they were entered.
    #expect(state.serverResults.map(\.target.host) == ["github.com", "gitlab.com"])
    let github = try #require(state.serverResults.first?.target)
    state.toggleSaved(github)
    #expect(state.isSaved(github))

    let reopened = PostQuantumState(defaults: defaults)
    #expect(reopened.savedServers == ["github.com:ssh"])
    await reopened.testSavedServers(tester: tester)
    #expect(reopened.serverResults.map(\.target) == [github])
    reopened.toggleSaved(github)
    #expect(PostQuantumState(defaults: defaults).savedServers.isEmpty)
}

// MARK: - SSH config fix

@Test func sshConfigFixAppendsAHostBlockAndUndoKeepsLaterEdits() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("upkeep-ssh-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let config = directory.appendingPathComponent(".ssh/config")
    try FileManager.default.createDirectory(at: config.deletingLastPathComponent(), withIntermediateDirectories: true)
    // An old server that needs its own key exchange must keep it: ssh uses
    // the first value it reads, so Upkeep's block goes after every Host block.
    let original = "Host oldnas\n  KexAlgorithms +diffie-hellman-group14-sha1\n"
    try original.write(to: config, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: config.path)

    let editor = SSHConfigEditor(configURL: config)
    let change = try editor.apply(now: Date(timeIntervalSince1970: 0))
    let updated = try String(contentsOf: config, encoding: .utf8)
    #expect(updated == original + "\n" + SSHConfigEditor.block + "\n")
    #expect(SSHConfigEditor.block.hasSuffix("Host *\n    " + PostQuantumRules.sshConfigFix))
    #expect(SSHConfigEditor.isApplied(updated))
    #expect(try String(contentsOf: #require(change.backup), encoding: .utf8) == original)
    let mode = try FileManager.default.attributesOfItem(atPath: config.path)[.posixPermissions] as? NSNumber
    #expect(mode?.intValue == 0o600)
    #expect(throws: SSHConfigEditor.Failure.self) { try editor.apply() }

    // Undo removes only Upkeep's lines, so a Host added since Apply stays.
    try (updated + "Host work\n  HostName 10.0.0.9\n").write(to: config, atomically: true, encoding: .utf8)
    #expect(try editor.undo(change) == .removed)
    #expect(try String(contentsOf: config, encoding: .utf8) == original + "Host work\n  HostName 10.0.0.9\n")
    #expect(!FileManager.default.fileExists(atPath: change.backup!.path))
    // Nothing left to remove: say so rather than claim a restore.
    #expect(try editor.undo(change) == .notFound)
}

@Test func sshConfigFixCreatesAMissingConfigAndRemovesItOnUndo() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("upkeep-ssh-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let config = directory.appendingPathComponent(".ssh/config")
    let editor = SSHConfigEditor(configURL: config)
    let change = try editor.apply()
    #expect(change.backup == nil)
    let folderMode = try FileManager.default.attributesOfItem(atPath: config.deletingLastPathComponent().path)[.posixPermissions] as? NSNumber
    #expect(folderMode?.intValue == 0o700)
    #expect(try editor.undo(change) == .deletedFile)
    #expect(!FileManager.default.fileExists(atPath: config.path))

    // A file Upkeep created but you've added to since is kept, minus Upkeep's lines.
    let again = try editor.apply()
    try (SSHConfigEditor.block + "\nHost work\n").write(to: config, atomically: true, encoding: .utf8)
    #expect(try editor.undo(again) == .removed)
    #expect(try String(contentsOf: config, encoding: .utf8) == "Host work\n")
}

@Test func sshFixFromEarlierVersionsMovesToTheEnd() throws {
    // 0.26.0 and 0.26.1 put the bare line at the top, overriding Host blocks.
    let legacy = SSHConfigEditor.legacyBlock + "\nHost oldnas\n  KexAlgorithms +diffie-hellman-group14-sha1\n"
    #expect(SSHConfigEditor.hasLegacyFix(legacy))
    #expect(!SSHConfigEditor.isApplied(legacy))
    #expect(SSHConfigEditor.updatedContents(legacy)
        == "Host oldnas\n  KexAlgorithms +diffie-hellman-group14-sha1\n\n" + SSHConfigEditor.block + "\n")
    #expect(PostQuantumRules.hasOtherKexAlgorithms(inConfig: legacy))
    #expect(!PostQuantumRules.hasOtherKexAlgorithms(inConfig: SSHConfigEditor.legacyBlock + "Host a\n  User me\n"))

    let flagged = PostQuantumRules.ssh(path: "/usr/bin/ssh", versionOutput: "OpenSSH_10.2p1", supportedKex: modernKex,
                                       effectiveConfig: preferredSSHConfig, legacyFixWithHostOverrides: true)
    #expect(flagged.status == .actionNeeded)
    #expect(flagged.fix == .sshConfig)
    #expect(PostQuantumRules.ssh(path: "/usr/bin/ssh", versionOutput: "OpenSSH_10.2p1", supportedKex: modernKex,
                                 effectiveConfig: preferredSSHConfig).status == .ready)
}

// MARK: - Updates

@MainActor @Test func findingsOfferOnlyCurrentUpdatesFromUpkeepsInventory() throws {
    let suite = "PostQuantum.\(UUID())"
    let defaults = try #require(UserDefaults(testSuiteName: suite))
    defer { defaults.removeTestDomain(forName: suite) }
    let settings = AppSettings(defaults: defaults)
    settings.refreshInterval = .never
    settings.checkOnLaunch = false
    let store = CVEStoreFixture.makeStore(settings: settings)
    let openSSL = HomebrewPackage(token: "openssl@3", displayName: "openssl@3", description: nil, homepage: nil, license: nil,
                                  installedVersion: "3.4.1", currentVersion: "3.6.0", kind: .formula, isOutdated: true,
                                  isDependency: true, dependencies: [], tap: "homebrew/core")
    let python = HomebrewPackage(token: "python@3.13", displayName: "python@3.13", description: nil, homepage: nil, license: nil,
                                 installedVersion: "3.13.1", currentVersion: "3.13.1", kind: .formula, isOutdated: false,
                                 isDependency: false, dependencies: [], tap: "homebrew/core")
    store.apps = [CVEStoreFixture.cveApp]
    store.updates = [CVEStoreFixture.cveUpdate]
    store.homebrewPackages = [openSSL, python]

    let firefox = try #require(PostQuantumRules.browser(bundleIdentifier: "org.mozilla.firefox", name: "Fixture Firefox",
                                                        version: "100.0", path: CVEStoreFixture.cveApp.url.path))
    #expect(store.postQuantumUpdates(for: firefox).map(\.id) == ["app|\(CVEStoreFixture.cveUpdate.id)"])

    // Python itself is current, but the openssl@3 it links to has an update.
    let pythonFinding = PostQuantumRules.python(path: "/opt/homebrew/bin/python3", output: "3.13.1\nOpenSSL 3.4.1 11 Feb 2025",
                                                homebrewFormula: "python@3.13")
    #expect(store.postQuantumUpdates(for: pythonFinding).map(\.id) == ["homebrew|Formula:openssl@3"])

    let ready = PostQuantumRules.python(path: "/opt/homebrew/bin/python3", output: "3.13.1\nOpenSSL 3.6.0 1 Oct 2025",
                                        homebrewFormula: "python@3.13")
    #expect(store.postQuantumUpdates(for: ready).isEmpty)

    // A redraw looks offers up once for every finding, and the batch keeps one per installation.
    let offers = store.postQuantumOffers(for: [firefox, pythonFinding, ready])
    #expect(offers[firefox.id]?.map(\.id) == ["app|\(CVEStoreFixture.cveUpdate.id)"])
    #expect(offers[pythonFinding.id]?.map(\.id) == ["homebrew|Formula:openssl@3"])
    #expect(store.postQuantumBatchUpdateItems(for: [firefox, pythonFinding, pythonFinding, ready], from: offers).count == 2)
}

@Test func macOSToolsPointToAnInstalledReadyCopy() {
    let system = PostQuantumRules.tlsTool(name: "OpenSSL", path: "/usr/bin/openssl", output: "LibreSSL 3.3.6")
    let homebrew = PostQuantumRules.tlsTool(name: "OpenSSL", path: "/opt/homebrew/bin/openssl", output: "OpenSSL 4.1.0 23 Oct 2026")
    let curl = PostQuantumRules.tlsTool(name: "curl", path: "/usr/bin/curl", output: "curl 8.14.1 libcurl/8.14.1 LibreSSL/3.3.6")
    let adjusted = PostQuantumInspector.pointingToReadyCopies([system, homebrew, curl])
    #expect(adjusted[0].copyableFix == nil)
    #expect(adjusted[0].action?.contains("/opt/homebrew/bin/openssl is ready") == true)
    // No ready curl is installed, so the install command stays.
    #expect(adjusted[2].copyableFix == "brew install curl")
}

@Test func rowsShowWhereEachCopyCameFrom() {
    #expect(PostQuantumRules.origin(forPath: "/usr/bin/ssh") == "Part of macOS")
    #expect(PostQuantumRules.origin(forPath: "/opt/homebrew/bin/node") == "Homebrew")
    #expect(PostQuantumRules.origin(forPath: "/Users/me/.nvm/versions/node/v24.1.0/bin/node") == "nvm")
    #expect(PostQuantumRules.origin(forPath: "/Users/me/.local/share/uv/python/cpython-3.12/bin/python3") == "uv")
    #expect(PostQuantumRules.origin(forPath: "/usr/local/MacGPG2/bin/gpg") == "GPG Suite")
    let node = PostQuantumRules.node(path: "/Users/me/.nvm/versions/node/v24.1.0/bin/node", output: "v24.1.0 3.5.9")
    #expect(node.subtitle == "nvm · 24.1.0")
    #expect(PostQuantumRules.macOS(version: OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 0)).subtitle == "Part of macOS · 27.3")
}

@MainActor @Test func serversAreTestedAtOnceAndKeepTheirOrder() async throws {
    let suite = "upkeep-pq-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let running = ConcurrentProbeCounter()
    // The first server answers last, so results arrive out of order.
    let tester = PostQuantumServerTester(
        run: { _, arguments in
            await running.enter()
            if arguments.contains("slow.example") { try? await Task.sleep(for: .milliseconds(150)) }
            else { try? await Task.sleep(for: .milliseconds(30)) }
            await running.leave()
            return "debug1: kex: algorithm: mlkem768x25519-sha256\n"
        },
        isExecutable: { $0 == "/usr/bin/ssh" },
        openSSLVersion: { _ in nil },
        probeTLS: { _, _, _ in TLSHelloProbe.Report(failure: "offline") }
    )
    let state = PostQuantumState(defaults: defaults)
    await state.testServers("slow.example, a.example, b.example, SLOW.example", protocolName: .ssh, tester: tester)
    #expect(state.serverResults.map(\.target.host) == ["slow.example", "a.example", "b.example"])
    #expect(await running.peak > 1)

    // A later test goes above the earlier results and replaces its own.
    await state.testServers("b.example", protocolName: .ssh, tester: tester)
    #expect(state.serverResults.map(\.target.host) == ["b.example", "slow.example", "a.example"])
}

@Test func serverProbesShareTheNetworkPoolPerServer() {
    #expect(PostQuantumServerTester.admissionKey(for: ["s_client", "-connect", "Example.com:443", "-brief"]) == "network:example.com:443")
    #expect(PostQuantumServerTester.admissionKey(for: ["-v", "-o", "BatchMode=yes", "--", "git@github.com", "true"]) == "network:github.com")
    #expect(PostQuantumServerTester.admissionKey(for: ["version"]) == "network:post-quantum-server-test")
}

private actor ConcurrentProbeCounter {
    private var current = 0
    private(set) var peak = 0
    func enter() { current += 1; peak = max(peak, current) }
    func leave() { current -= 1 }
}

// MARK: - Review fixes (0.26.3)

@Test func sshFixThatAnEarlierLineOverridesIsNotOfferedAgain() {
    let config = "kexalgorithms curve25519-sha256,mlkem768x25519-sha256,ecdh-sha2-nistp256\n"
    let overridden = PostQuantumRules.ssh(path: "/usr/bin/ssh", versionOutput: "OpenSSH_10.2p1",
                                          supportedKex: "mlkem768x25519-sha256\ncurve25519-sha256",
                                          effectiveConfig: config, fixApplied: true)
    #expect(overridden.status == .actionNeeded)
    #expect(overridden.fix == nil)
    #expect(overridden.copyableFix == nil)
    #expect(overridden.summary.contains("no effect"))
    let notYet = PostQuantumRules.ssh(path: "/usr/bin/ssh", versionOutput: "OpenSSH_10.2p1",
                                      supportedKex: "mlkem768x25519-sha256\ncurve25519-sha256", effectiveConfig: config)
    #expect(notYet.fix == .sshConfig)
}

@Test func nginxIsJudgedByTheOpenSSLItRunsWith() {
    let output = "nginx version: nginx/1.29.1\nbuilt with OpenSSL 3.4.1 11 Feb 2025 (running with OpenSSL 3.5.0 8 Apr 2025)"
    #expect(PostQuantumRules.nginx(path: "/opt/homebrew/bin/nginx", output: output, configuredCurves: []).status == .ready)
    let old = "nginx version: nginx/1.29.1\nbuilt with OpenSSL 3.5.0 8 Apr 2025 (running with OpenSSL 3.4.1 11 Feb 2025)"
    #expect(PostQuantumRules.nginx(path: "/opt/homebrew/bin/nginx", output: old, configuredCurves: []).status == .actionNeeded)
}

@Test func nginxCurveCommentsAreIgnored() {
    #expect(PostQuantumRules.nginxCurves(inConfig: "ssl_ecdh_curve X25519:prime256v1; # TODO X25519MLKEM768") == ["X25519:prime256v1"])
    #expect(PostQuantumRules.nginxCurves(inConfig: "  ssl_ecdh_curve X25519MLKEM768:X25519;") == ["X25519MLKEM768:X25519"])
    #expect(PostQuantumRules.nginxCurves(inConfig: "# ssl_ecdh_curve X25519MLKEM768;").isEmpty)
}

@Test func electron34OffersMLKEM() {
    #expect(PostQuantumRules.electronApp(name: "Chat", path: "/Applications/Chat.app", electronVersion: "34.0.0").status == .ready)
    #expect(PostQuantumRules.electronApp(name: "Chat", path: "/Applications/Chat.app", electronVersion: "33.4.11").status == .actionNeeded)
}

@Test func hostLineCommentsAreNotHostNames() {
    let config = "Host work # my laptop\n  HostName 10.0.0.1\nHost build ci #nightly\n"
    #expect(PostQuantumRules.sshHostAliases(inConfig: config) == ["work", "build", "ci"])
}

@Test func spotlightSizesAreReadFromItsOutput() {
    let output = "/Users/a/Documents/My Backups/prod.sql   kMDItemFSSize = 52428800\n/Users/a/x.dump   kMDItemFSSize = (null)\n\n"
    let sizes = PostQuantumRules.spotlightSizes(output)
    #expect(sizes.map(\.path) == ["/Users/a/Documents/My Backups/prod.sql"])
    #expect(sizes.map(\.bytes) == [52_428_800])
}

@Test func spotlightIsAskedOnlyForLargeDumps() async {
    let commands = CommandLog()
    let inspector = PostQuantumInspector(
        run: { executable, arguments in
            commands.append(([executable] + arguments).joined(separator: " "))
            return executable == "/usr/bin/mdfind" ? "" : nil
        },
        isExecutable: { $0 == "/usr/bin/mdfind" },
        home: "/Users/a",
        operatingSystemVersion: OperatingSystemVersion(majorVersion: 27, minorVersion: 0, patchVersion: 0)
    )
    _ = await inspector.inspect(browsers: [])
    let spotlight = commands.all.first { $0.hasPrefix("/usr/bin/mdfind") } ?? ""
    #expect(spotlight.contains("-attr kMDItemFSSize"))
    #expect(spotlight.contains("kMDItemFSSize >= \(PostQuantumRules.databaseDumpMinimumBytes)"))
}

@Test func sshTestNeedsAnSSHThatKnowsMLKEM() async {
    let recorded = CommandLog()
    let tester = PostQuantumServerTester(
        run: { executable, arguments in
            recorded.append(([executable] + arguments).joined(separator: " "))
            return arguments == ["-Q", "kex"] ? "curve25519-sha256\necdh-sha2-nistp256\ndiffie-hellman-group14-sha256\n" : nil
        },
        isExecutable: { $0 == "/usr/bin/ssh" },
        openSSLVersion: { _ in nil },
        probeTLS: { _, _, _ in TLSHelloProbe.Report(failure: "offline") }
    )
    let result = await tester.test("github.com", protocolName: .ssh)
    #expect(result.isPostQuantum == nil)
    #expect(result.message.contains("brew install openssh"))
    // Nothing connects when the test can't tell anything.
    #expect(recorded.all == ["/usr/bin/ssh -Q kex"])

    let partial = PostQuantumServerTester.supportedOffers("mlkem768x25519-sha256,sntrup761x25519-sha512,curve25519-sha256",
                                                          kexList: "mlkem768x25519-sha256\ncurve25519-sha256")
    #expect(partial == ["mlkem768x25519-sha256", "curve25519-sha256"])
    #expect(PostQuantumServerTester.supportedOffers("a,b", kexList: nil) == ["a", "b"])
}

@MainActor @Test func savedServersFromEarlierVersionsUseTheNewKey() throws {
    let suite = "upkeep-pq-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(["github.com:443:https", "github.com:https", "box:ssh"], forKey: PostQuantumState.savedServersKey)
    let state = PostQuantumState(defaults: defaults)
    #expect(state.savedServers == ["github.com:https", "box:ssh"])
    let typed = try #require(PostQuantumServerTester.parseTarget("github.com:443", protocolName: .https))
    #expect(state.isSaved(typed))
}

@Test func undoAfterMovingAnEarlierFixPutsItBack() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("upkeep-ssh-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let file = directory.appendingPathComponent("config")
    let original = SSHConfigEditor.legacyBlock + "\nHost old\n    KexAlgorithms diffie-hellman-group14-sha1\n"
    try original.write(to: file, atomically: true, encoding: .utf8)
    let editor = SSHConfigEditor(configURL: file)

    let change = try editor.apply()
    #expect(change.restoresLegacyFix)
    #expect(!SSHConfigEditor.hasLegacyFix(try String(contentsOf: file, encoding: .utf8)))
    #expect(try editor.undo(change) == .removed)
    #expect(try String(contentsOf: file, encoding: .utf8) == original)
}

// MARK: Review round 3

@Test func sshTestOffersSntrupByBothNames() {
    // OpenSSH 8.5 to 9.8 know only the @openssh.com name.
    let offers = PostQuantumServerTester.supportedOffers(PostQuantumServerTester.sshKex, kexList: modernKex + "sntrup761x25519-sha512@openssh.com\n")
    #expect(offers.contains("sntrup761x25519-sha512@openssh.com"))
    let target = PostQuantumServerTester.Target(host: "box", port: nil, protocolName: .ssh)
    let result = PostQuantumServerTester.sshResult(target: target, preferred: "debug1: kex: algorithm: sntrup761x25519-sha512@openssh.com\n",
                                                   forced: "", now: Date())
    #expect(result.message.contains("sntrup761"))
    #expect(result.isPostQuantum == false)
}

@Test func sshFixIsNotOfferedWhenAnotherSSHWouldBreak() {
    let finding = PostQuantumRules.ssh(path: "/usr/bin/ssh", versionOutput: "OpenSSH_10.6p1, LibreSSL 3.3.6",
                                       supportedKex: modernKex, effectiveConfig: appleSSHConfig,
                                       clientsWithoutMLKEM: ["/usr/local/bin/ssh"])
    #expect(finding.status == .actionNeeded)
    #expect(finding.fix == nil && finding.copyableFix == nil)
    #expect(finding.action?.contains("/usr/local/bin/ssh") == true)

    // The old client itself says why it stopped working after the fix.
    let old = PostQuantumRules.ssh(path: "/usr/local/bin/ssh", versionOutput: "OpenSSH_9.6p1, OpenSSL 3.0.2",
                                   supportedKex: "curve25519-sha256\n", effectiveConfig: nil, fixApplied: true)
    #expect(old.summary.contains("refuses to run"))
}

@Test func sshFixIsNotOfferedWhenAnEarlierLineWouldWin() async {
    let finding = PostQuantumRules.ssh(path: "/usr/bin/ssh", versionOutput: "OpenSSH_10.6p1, LibreSSL 3.3.6",
                                       supportedKex: modernKex, effectiveConfig: appleSSHConfig, fixWouldWork: false)
    #expect(finding.fix == nil && finding.copyableFix == nil)
    #expect(finding.summary.contains("would have no effect"))
    // The earlier line is the cause, not macOS's crypto.conf.
    #expect(!finding.summary.contains("crypto.conf"))

    // The inspector tries the fix on a copy of the config first.
    let simulated = CommandLog()
    let inspector = PostQuantumInspector(
        run: { executable, arguments in
            guard executable == "/usr/bin/ssh" else { return nil }
            switch arguments.first {
            case "-V": return "OpenSSH_10.6p1, LibreSSL 3.3.6"
            case "-Q": return modernKex
            default: return appleSSHConfig
            }
        },
        isExecutable: { $0 == "/usr/bin/ssh" },
        readText: { $0 == "/Users/a/.ssh/config" ? "KexAlgorithms curve25519-sha256\n" : nil },
        home: "/Users/a",
        operatingSystemVersion: OperatingSystemVersion(majorVersion: 27, minorVersion: 0, patchVersion: 0),
        simulateSSHConfig: { ssh, contents in
            simulated.append(ssh + "\n" + contents)
            return "kexalgorithms curve25519-sha256\n"
        }
    )
    let ssh = await inspector.inspect(browsers: []).first { $0.id == "ssh|/usr/bin/ssh" }
    #expect(ssh?.fix == nil)
    #expect(simulated.all.count == 1)
    #expect(simulated.all.first?.hasSuffix(SSHConfigEditor.block + "\n") == true)
}

@Test func sshTestIgnoresRemoteCommandAndUsesAnSSHThatKnowsMLKEM() async {
    let recorded = CommandLog()
    let tester = PostQuantumServerTester(
        run: { executable, arguments in
            recorded.append(([executable] + arguments).joined(separator: " "))
            if arguments == ["-Q", "kex"] {
                return executable == "/opt/homebrew/bin/ssh" ? "curve25519-sha256\n" : modernKex
            }
            return "debug1: kex: algorithm: mlkem768x25519-sha256\n"
        },
        isExecutable: { $0 == "/opt/homebrew/bin/ssh" || $0 == "/usr/bin/ssh" },
        openSSLVersion: { _ in nil },
        probeTLS: { _, _, _ in TLSHelloProbe.Report(failure: "offline") }
    )
    let result = await tester.test("github.com", protocolName: .ssh)
    #expect(result.isPostQuantum == true)
    let probes = recorded.all.filter { $0.contains(" -- ") }
    #expect(probes.allSatisfy { $0.hasPrefix("/usr/bin/ssh ") && $0.contains("RemoteCommand=none") })
    #expect(!probes.isEmpty)
}

@Test func undoKeepsHostStarWhenSettingsWereAddedBelowIt() throws {
    let below = "Host work\n  User me\n\n" + SSHConfigEditor.block + "\n    ServerAliveInterval 60\n"
    let removed = try #require(SSHConfigEditor.removingBlock(from: below))
    // ServerAliveInterval still applies to every host, not to "work".
    #expect(removed == "Host work\n  User me\n\nHost *\n    ServerAliveInterval 60\n")
    #expect(!removed.contains("KexAlgorithms"))

    let nothingBelow = "Host work\n  User me\n\n" + SSHConfigEditor.block + "\n# note\n\nHost next\n  User x\n"
    #expect(SSHConfigEditor.removingBlock(from: nothingBelow) == "Host work\n  User me\n# note\n\nHost next\n  User x\n")
}

@Test func browserChannelsCountButWebAppShimsDoNot() {
    #expect(PostQuantumRules.browserEngine(bundleIdentifier: "com.google.Chrome") == .chromium)
    #expect(PostQuantumRules.browserEngine(bundleIdentifier: "com.google.Chrome.beta") == .chromium)
    #expect(PostQuantumRules.browserEngine(bundleIdentifier: "com.google.Chrome.canary") == .chromium)
    #expect(PostQuantumRules.browserEngine(bundleIdentifier: "com.brave.Browser.nightly") == .chromium)
    #expect(PostQuantumRules.browserEngine(bundleIdentifier: "com.google.Chrome.app.kjgfgldnnfoeklkmfkjfagphfepbbdan") == nil)
    #expect(PostQuantumRules.browserEngine(bundleIdentifier: "com.microsoft.edgemac.app.abc") == nil)
    #expect(PostQuantumRules.browserEngine(bundleIdentifier: "com.google.Chrome.RemoteDesktopHost") == nil)
}

@Test func goAdviceMentionsGoMod() {
    let old = PostQuantumRules.go(path: "/opt/homebrew/bin/go", output: "go version go1.23.4 darwin/arm64")
    #expect(old.action?.contains("go.mod") == true)
    let ready = PostQuantumRules.go(path: "/opt/homebrew/bin/go", output: "go version go1.25.1 darwin/arm64")
    #expect(ready.status == .ready)
    #expect(ready.summary.contains("go.mod"))
}

@Test func includedSSHConfigFilesAreFollowed() {
    let files = [
        "/Users/a/.ssh/config.d/work": "Host build\n  HostName 10.0.0.2\nInclude nested\n",
        "/Users/a/.ssh/nested": "Host deep\n  KexAlgorithms curve25519-sha256\n",
        "/Users/a/.orbstack/ssh/config": "Host orb\n  HostName 127.0.0.1\n"
    ]
    let config = "Include config.d/*\nInclude ~/.orbstack/ssh/config\n\nHost laptop\n  User me\n"
    let expanded = PostQuantumRules.expandingIncludes(
        config, sshDirectory: "/Users/a/.ssh", home: "/Users/a",
        glob: { pattern in pattern.hasSuffix("*") ? files.keys.filter { $0.hasPrefix(String(pattern.dropLast())) } : [pattern] },
        read: { files[$0] })
    #expect(PostQuantumRules.sshHostAliases(inConfig: expanded) == ["build", "deep", "orb", "laptop"])
    #expect(PostQuantumRules.hasOtherKexAlgorithms(inConfig: expanded))
    // A loop of includes stops instead of hanging.
    let loop = PostQuantumRules.expandingIncludes("Include self\n", sshDirectory: "/s", home: "/h",
                                                  glob: { [$0] }, read: { _ in "Include self\n" })
    #expect(loop.components(separatedBy: "Include self").count == 18)
}

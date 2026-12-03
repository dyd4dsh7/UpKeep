import Foundation

/// Reads post-quantum key exchange support from this Mac. Every probe is a
/// local version or configuration query: nothing connects to a server, and
/// no file is changed.
struct PostQuantumInspector: Sendable {
    /// Runs a command and returns stdout and stderr together, or nil when it
    /// could not run or exited with an error.
    var run: @Sendable (_ executable: String, _ arguments: [String]) async -> String?
    var isExecutable: @Sendable (_ path: String) -> Bool
    var listDirectory: @Sendable (_ path: String) -> [String] = { _ in [] }
    var readText: @Sendable (_ path: String) -> String? = { _ in nil }
    /// A preference another app or macOS reads, including managed policies.
    var preference: @Sendable (_ key: String, _ domain: String) -> Bool? = { _, _ in nil }
    var resolvePath: @Sendable (_ path: String) -> String = { $0 }
    var plistValue: @Sendable (_ path: String, _ key: String) -> String? = { _, _ in nil }
    var fileSize: @Sendable (_ path: String) -> Int64? = { _ in nil }
    var home: String = NSHomeDirectory()
    var operatingSystemVersion: OperatingSystemVersion

    /// `ssh -G` needs a host name. `.invalid` never resolves, so the result
    /// is the configuration every host gets.
    static let sshProbeHost = "upkeep-pq-check.invalid"
    /// Versions per version manager, newest first, so a long nvm list stays quick.
    static let versionsPerManager = 12

    static let live = PostQuantumInspector(
        run: { executable, arguments in
            guard let result = try? await CommandRunner.run(
                URL(fileURLWithPath: executable), arguments,
                environment: CommandRunner.commandEnvironment(ProcessInfo.processInfo.environment),
                timeout: 15, maximumOutputBytes: 256 * 1_024
            ), result.status == 0 else { return nil }
            return String(decoding: result.output, as: UTF8.self)
        },
        isExecutable: { FileManager.default.isExecutableFile(atPath: $0) },
        listDirectory: { (try? FileManager.default.contentsOfDirectory(atPath: $0)) ?? [] },
        readText: { path in
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
                  (attributes[.size] as? NSNumber)?.intValue ?? 0 < 4 * 1_024 * 1_024 else { return nil }
            return try? String(contentsOfFile: path, encoding: .utf8)
        },
        preference: { key, domain in
            CFPreferencesCopyAppValue(key as CFString, domain as CFString) as? Bool
        },
        resolvePath: { URL(fileURLWithPath: $0).resolvingSymlinksInPath().standardizedFileURL.path },
        plistValue: { path, key in
            (NSDictionary(contentsOfFile: path)?[key] as? String)
        },
        fileSize: { path in
            ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.int64Value
        },
        operatingSystemVersion: ProcessInfo.processInfo.operatingSystemVersion
    )

    struct Browser: Sendable {
        let bundleIdentifier: String?
        let name: String
        let version: String
        let path: String
    }

    /// A copy of a tool. Its origin, such as nvm, is read from its path.
    struct Candidate: Sendable, Equatable {
        let path: String
    }

    func inspect(browsers: [Browser]) async -> [PostQuantumFinding] {
        let fallback = preference("AllowPQTLSFallback", "com.apple.network.tls") == true
        var findings = [PostQuantumRules.macOS(version: operatingSystemVersion, allowsClassicalFallback: fallback)]
        findings += browsers.compactMap { browser in
            PostQuantumRules.browser(bundleIdentifier: browser.bundleIdentifier, name: browser.name, version: browser.version,
                                     path: browser.path, policyDisabled: browserPolicyDisabled(browser))
        }
        findings += browsers.compactMap(electronFinding)
        let probes: [@Sendable () async -> [PostQuantumFinding]] = [
            inspectSSH, inspectOpenSSL, inspectCurl, inspectNode, inspectPython, inspectRuby, inspectGo, inspectGnuPG,
            inspectCaddy, inspectNginx, inspectStorage
        ]
        let results = await withTaskGroup(of: (Int, [PostQuantumFinding]).self) { group in
            for (index, probe) in probes.enumerated() { group.addTask { (index, await probe()) } }
            var collected: [(Int, [PostQuantumFinding])] = []
            for await result in group { collected.append(result) }
            return collected.sorted { $0.0 < $1.0 }.flatMap(\.1)
        }
        return Self.pointingToReadyCopies(findings + results)
    }

    /// macOS's own curl and OpenSSL can't be updated. When a ready copy is
    /// already installed, say to use it rather than to install one.
    static func pointingToReadyCopies(_ findings: [PostQuantumFinding]) -> [PostQuantumFinding] {
        findings.map { finding in
            guard finding.status == .limited, finding.kind == .tlsTool,
                  let tool = finding.id.split(separator: "|").dropFirst().first,
                  let ready = findings.first(where: {
                      $0.status == .ready && $0.kind == .tlsTool && $0.id.hasPrefix("tool|\(tool)|")
                  }), let readyPath = ready.path else { return finding }
            var updated = finding
            let name = ready.name
            updated.action = "\(name) at \(readyPath) is ready. Use it instead, for example by putting \((readyPath as NSString).deletingLastPathComponent) before /usr/bin in your PATH."
            updated.copyableFix = nil
            return updated
        }
    }

    // MARK: Browsers

    private func browserPolicyDisabled(_ browser: Browser) -> Bool {
        guard let identifier = browser.bundleIdentifier,
              let engine = PostQuantumRules.browserEngine(bundleIdentifier: identifier) else { return false }
        let lowered = identifier.lowercased()
        switch engine {
        case .chromium:
            // Edge reads its policies from com.microsoft.Edge, not its bundle ID.
            let domain = lowered.hasPrefix("com.microsoft.edgemac") ? "com.microsoft.Edge" : identifier
            return preference("PostQuantumKeyAgreementEnabled", domain) == false
        case .gecko:
            if preference("PostQuantumKeyAgreementEnabled", "org.mozilla.firefox") == false { return true }
            if let policies = readText(browser.path + "/Contents/Resources/distribution/policies.json"),
               policies.replacingOccurrences(of: " ", with: "").contains("\"PostQuantumKeyAgreementEnabled\":false") {
                return true
            }
            let profiles = home + "/Library/Application Support/Firefox/Profiles"
            return listDirectory(profiles).contains { profile in
                readText("\(profiles)/\(profile)/prefs.js").map(PostQuantumRules.firefoxPrefsDisablePostQuantum) == true
            }
        case .webKit:
            return false
        }
    }

    /// Apps that bundle Electron Framework, judged by its version.
    private func electronFinding(_ app: Browser) -> PostQuantumFinding? {
        let plist = app.path + "/Contents/Frameworks/Electron Framework.framework/Resources/Info.plist"
        guard let version = plistValue(plist, "CFBundleVersion") else { return nil }
        return PostQuantumRules.electronApp(name: app.name, path: app.path, electronVersion: version)
    }

    // MARK: SSH

    private func inspectSSH() async -> [PostQuantumFinding] {
        var findings: [PostQuantumFinding] = []
        var hostsChecked = false
        for candidate in candidates(["/usr/bin/ssh", "/opt/homebrew/bin/ssh", "/usr/local/bin/ssh"].map { Candidate(path: $0) }) {
            let path = candidate.path
            // `ssh -V` prints to stderr; `run` returns both streams.
            guard let version = await run(path, ["-V"]) else { continue }
            async let kex = run(path, ["-Q", "kex"])
            async let config = run(path, ["-G", Self.sshProbeHost])
            let effective = await config
            let supported = await kex
            findings.append(PostQuantumRules.ssh(path: path, versionOutput: version, supportedKex: supported,
                                                 effectiveConfig: effective, homebrewFormula: formula(for: path)))
            // Host blocks are read once, with the first client that supports ML-KEM.
            if !hostsChecked, supported?.contains("mlkem") == true {
                hostsChecked = true
                findings += await inspectSSHHosts(ssh: path, globalKex: PostQuantumRules.kexAlgorithms(inEffectiveConfig: effective ?? ""))
            }
        }
        return findings
    }

    private func inspectSSHHosts(ssh: String, globalKex: [String]) async -> [PostQuantumFinding] {
        guard !globalKex.isEmpty, let config = readText(home + "/.ssh/config") else { return [] }
        var findings: [PostQuantumFinding] = []
        for alias in PostQuantumRules.sshHostAliases(inConfig: config) {
            guard let effective = await run(ssh, ["-G", alias]),
                  let finding = PostQuantumRules.sshHost(alias: alias, effectiveConfig: effective, globalKex: globalKex) else { continue }
            findings.append(finding)
        }
        return findings
    }

    // MARK: TLS tools

    private func inspectOpenSSL() async -> [PostQuantumFinding] {
        var findings: [PostQuantumFinding] = []
        for candidate in candidates(["/opt/homebrew/bin/openssl", "/usr/local/bin/openssl", "/usr/bin/openssl"].map { Candidate(path: $0) }) {
            if let output = await run(candidate.path, ["version"]) {
                findings.append(PostQuantumRules.tlsTool(name: "OpenSSL", path: candidate.path, output: output,
                                                         homebrewFormula: formula(for: candidate.path)))
            }
        }
        return findings
    }

    private func inspectCurl() async -> [PostQuantumFinding] {
        var findings: [PostQuantumFinding] = []
        // Homebrew's curl is keg-only, so it lives under opt rather than bin.
        let paths = ["/opt/homebrew/opt/curl/bin/curl", "/usr/local/opt/curl/bin/curl", "/usr/bin/curl"]
        for candidate in candidates(paths.map { Candidate(path: $0) }) {
            if let output = await run(candidate.path, ["-V"]) {
                findings.append(PostQuantumRules.tlsTool(name: "curl", path: candidate.path, output: output,
                                                         homebrewFormula: formula(for: candidate.path)))
            }
        }
        return findings
    }

    // MARK: Runtimes

    private func inspectNode() async -> [PostQuantumFinding] {
        let managed = versions(in: home + "/.nvm/versions/node", binary: "bin/node")
            + versions(in: home + "/.volta/tools/image/node", binary: "bin/node")
            + versions(in: home + "/.local/share/fnm/node-versions", binary: "installation/bin/node")
            + versions(in: home + "/Library/Application Support/fnm/node-versions", binary: "installation/bin/node")
        var findings: [PostQuantumFinding] = []
        for candidate in candidates(homebrew("node") + managed) {
            if let output = await run(candidate.path, ["-p", "process.version + ' ' + process.versions.openssl"]) {
                findings.append(PostQuantumRules.node(path: candidate.path, output: output,
                                                      homebrewFormula: formula(for: candidate.path)))
            }
        }
        return findings
    }

    private func inspectPython() async -> [PostQuantumFinding] {
        // macOS's /usr/bin/python3 is left out: it may offer to install the
        // Command Line Tools, and it updates only with them.
        let managed = versions(in: home + "/.local/share/uv/python", binary: "bin/python3")
            + versions(in: home + "/.pyenv/versions", binary: "bin/python3")
            + versions(in: "/Library/Frameworks/Python.framework/Versions", binary: "bin/python3")
            + ["miniconda3", "miniforge3", "anaconda3"].map { Candidate(path: "\(home)/\($0)/bin/python3") }
        var findings: [PostQuantumFinding] = []
        for candidate in candidates(homebrew("python3") + managed) {
            if let output = await run(candidate.path, ["-I", "-c", "import ssl, sys; print(sys.version.split()[0]); print(ssl.OPENSSL_VERSION)"]) {
                findings.append(PostQuantumRules.python(path: candidate.path, output: output,
                                                        homebrewFormula: formula(for: candidate.path)))
            }
        }
        return findings
    }

    private func inspectRuby() async -> [PostQuantumFinding] {
        // Homebrew's ruby is keg-only. macOS's own Ruby is left out.
        let paths = ["/opt/homebrew/opt/ruby/bin/ruby", "/usr/local/opt/ruby/bin/ruby"].map { Candidate(path: $0) }
            + versions(in: home + "/.rbenv/versions", binary: "bin/ruby")
        var findings: [PostQuantumFinding] = []
        for candidate in candidates(paths) {
            if let output = await run(candidate.path, ["-ropenssl", "-e", "puts RUBY_VERSION; puts OpenSSL::OPENSSL_LIBRARY_VERSION"]) {
                findings.append(PostQuantumRules.ruby(path: candidate.path, output: output,
                                                      homebrewFormula: formula(for: candidate.path)))
            }
        }
        return findings
    }

    private func inspectGo() async -> [PostQuantumFinding] {
        var findings: [PostQuantumFinding] = []
        for candidate in candidates(homebrew("go") + [Candidate(path: "/usr/local/go/bin/go")]) {
            if let output = await run(candidate.path, ["version"]) {
                findings.append(PostQuantumRules.go(path: candidate.path, output: output, homebrewFormula: formula(for: candidate.path)))
            }
        }
        return findings
    }

    private func inspectGnuPG() async -> [PostQuantumFinding] {
        var findings: [PostQuantumFinding] = []
        for candidate in candidates(homebrew("gpg") + [Candidate(path: "/usr/local/MacGPG2/bin/gpg")]) {
            if let output = await run(candidate.path, ["--version"]) {
                findings.append(PostQuantumRules.gnuPG(path: candidate.path, output: output, homebrewFormula: formula(for: candidate.path)))
            }
        }
        return findings
    }

    // MARK: Web servers

    private func inspectCaddy() async -> [PostQuantumFinding] {
        var findings: [PostQuantumFinding] = []
        for candidate in candidates(homebrew("caddy")) {
            if let output = await run(candidate.path, ["version"]) {
                findings.append(PostQuantumRules.caddy(path: candidate.path, output: output, homebrewFormula: formula(for: candidate.path)))
            }
        }
        return findings
    }

    private func inspectNginx() async -> [PostQuantumFinding] {
        var findings: [PostQuantumFinding] = []
        for candidate in candidates(homebrew("nginx")) {
            // `nginx -V` prints to stderr; `run` returns both streams.
            guard let output = await run(candidate.path, ["-V"]) else { continue }
            let prefix = candidate.path.hasPrefix("/usr/local/") ? "/usr/local/etc/nginx" : "/opt/homebrew/etc/nginx"
            let configs = [prefix + "/nginx.conf"] + listDirectory(prefix + "/servers")
                .filter { $0.hasSuffix(".conf") }.map { "\(prefix)/servers/\($0)" }
            let curves = configs.compactMap(readText).flatMap(PostQuantumRules.nginxCurves(inConfig:))
            findings.append(PostQuantumRules.nginx(path: candidate.path, output: output, configuredCurves: curves,
                                                   homebrewFormula: formula(for: candidate.path)))
        }
        return findings
    }

    // MARK: Storage

    private func inspectStorage() async -> [PostQuantumFinding] {
        var findings: [PostQuantumFinding] = []
        if isExecutable("/usr/bin/fdesetup"), let status = await run("/usr/bin/fdesetup", ["status"]) {
            findings.append(PostQuantumRules.fileVault(output: status))
        }
        // Spotlight finds dumps without walking the disk. Only names and
        // sizes are read; the files are never opened.
        let query = ["sql", "sql.gz", "dump", "pgdump"].map { "kMDItemFSName == '*.\($0)'c" }.joined(separator: " || ")
        let output = isExecutable("/usr/bin/mdfind") ? await run("/usr/bin/mdfind", ["-onlyin", home, query]) : nil
        let dumps = output.map { text in
            text.split(whereSeparator: \.isNewline).map(String.init)
                .filter { !$0.hasPrefix(home + "/Library/") && !$0.contains("/.Trash/") && !$0.contains("/node_modules/") }
                .compactMap { path in fileSize(path).map { (path: path, bytes: $0) } }
        }
        findings.append(PostQuantumRules.databaseDumps(dumps))
        return findings
    }

    // MARK: Paths

    private func homebrew(_ name: String) -> [Candidate] {
        ["/opt/homebrew/bin/\(name)", "/usr/local/bin/\(name)"].map { Candidate(path: $0) }
    }

    /// `binary` inside each version folder of a version manager, newest first.
    private func versions(in directory: String, binary: String) -> [Candidate] {
        listDirectory(directory)
            .filter { !$0.hasPrefix(".") }
            .sorted { $0.localizedStandardCompare($1) == .orderedDescending }
            .prefix(Self.versionsPerManager)
            .map { Candidate(path: "\(directory)/\($0)/\(binary)") }
    }

    private func formula(for path: String) -> String? {
        PostQuantumRules.homebrewFormula(resolvedPath: resolvePath(path))
    }

    /// Existing executables, with symlinks to the same file listed once.
    private func candidates(_ paths: [Candidate]) -> [Candidate] {
        var seen = Set<String>()
        return paths.filter { candidate in
            isExecutable(candidate.path) && seen.insert(resolvePath(candidate.path)).inserted
        }
    }
}

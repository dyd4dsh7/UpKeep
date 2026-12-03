import Foundation

/// Reads post-quantum key exchange support from this Mac. Every probe is a
/// local version or configuration query: nothing connects to a server, and
/// no file is changed. (Checking whether the SSH fix would work reads a
/// temporary copy of ~/.ssh/config, deleted straight after.)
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
    var home: String = NSHomeDirectory()
    var operatingSystemVersion: OperatingSystemVersion
    /// Files matching an Include pattern in ~/.ssh/config.
    var expandGlob: @Sendable (_ pattern: String) -> [String] = { _ in [] }
    /// `ssh -F <copy> -G` output for a copy of ~/.ssh/config with `contents`.
    var simulateSSHConfig: @Sendable (_ ssh: String, _ contents: String) async -> String? = { _, _ in nil }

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
        operatingSystemVersion: ProcessInfo.processInfo.operatingSystemVersion,
        expandGlob: { SSHConfigEditor.globPaths($0) },
        simulateSSHConfig: { ssh, contents in
            let fileManager = FileManager.default
            let copy = fileManager.temporaryDirectory.appendingPathComponent("upkeep-ssh-config-\(UUID().uuidString)")
            guard fileManager.createFile(atPath: copy.path, contents: Data(contents.utf8),
                                         attributes: [.posixPermissions: 0o600]) else { return nil }
            defer { try? fileManager.removeItem(at: copy) }
            guard let result = try? await CommandRunner.run(
                URL(fileURLWithPath: ssh), ["-F", copy.path, "-G", PostQuantumInspector.sshProbeHost],
                environment: CommandRunner.commandEnvironment(ProcessInfo.processInfo.environment),
                timeout: 15, maximumOutputBytes: 256 * 1_024
            ), result.status == 0 else { return nil }
            return String(decoding: result.output, as: UTF8.self)
        }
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
                                     path: browser.path, policyDisabled: browserPolicyDisabled(browser),
                                     macOSMajor: operatingSystemVersion.majorVersion)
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
        let rawConfig = readText(home + "/.ssh/config") ?? ""
        // Host blocks and KexAlgorithms lines in included files count too.
        let userConfig = PostQuantumRules.expandingIncludes(rawConfig, sshDirectory: home + "/.ssh", home: home,
                                                            glob: expandGlob, read: readText)
        let legacyFixWithHostOverrides = SSHConfigEditor.hasLegacyFix(rawConfig)
            && PostQuantumRules.hasOtherKexAlgorithms(inConfig: userConfig)
        let fixApplied = SSHConfigEditor.isApplied(rawConfig)
        let clients = candidates(["/usr/bin/ssh", "/opt/homebrew/bin/ssh", "/usr/local/bin/ssh", "/opt/local/bin/ssh"]
            .map { Candidate(path: $0) })
        let probed = await concurrently(clients) { candidate -> SSHProbe? in
            // `ssh -V` prints to stderr; `run` returns both streams.
            async let version = run(candidate.path, ["-V"])
            async let kex = run(candidate.path, ["-Q", "kex"])
            async let config = run(candidate.path, ["-G", Self.sshProbeHost])
            guard let version = await version else { return nil }
            return SSHProbe(path: candidate.path, version: version, supportedKex: await kex, effectiveConfig: await config)
        }
        let probes = probed.compactMap { $0 }
        // Every ssh reads ~/.ssh/config, and one that doesn't know ML-KEM
        // refuses to run with the fix, so it isn't offered then.
        let withoutMLKEM = probes.filter {
            PostQuantumRules.sshSupportsMLKEM(versionOutput: $0.version, supportedKex: $0.supportedKex) == false
        }.map(\.path)
        let modern = probes.first { $0.supportedKex?.contains("mlkem") == true }
        // Before offering the fix, check it would win over an earlier
        // KexAlgorithms line in the person's own file, on a copy with it added.
        // Running it beside the probes measured no faster: they share ssh's slots.
        var fixWouldWork: Bool?
        if !fixApplied, let modern, probes.contains(where: {
            PostQuantumRules.kexAlgorithms(inEffectiveConfig: $0.effectiveConfig ?? "").first?.hasPrefix("mlkem") != true
        }), let simulated = await simulateSSHConfig(modern.path, SSHConfigEditor.updatedContents(rawConfig)) {
            fixWouldWork = PostQuantumRules.kexAlgorithms(inEffectiveConfig: simulated).first?.hasPrefix("mlkem") == true
        }
        for probe in probes {
            findings.append(PostQuantumRules.ssh(path: probe.path, versionOutput: probe.version, supportedKex: probe.supportedKex,
                                                 effectiveConfig: probe.effectiveConfig, homebrewFormula: formula(for: probe.path),
                                                 legacyFixWithHostOverrides: legacyFixWithHostOverrides, fixApplied: fixApplied,
                                                 fixWouldWork: fixWouldWork, clientsWithoutMLKEM: withoutMLKEM))
        }
        // Host blocks are read once, with the first client that supports ML-KEM.
        if let probe = modern {
            findings += await inspectSSHHosts(ssh: probe.path, config: userConfig,
                                              globalKex: PostQuantumRules.kexAlgorithms(inEffectiveConfig: probe.effectiveConfig ?? ""))
        }
        return findings
    }

    private struct SSHProbe: Sendable {
        let path: String
        let version: String
        let supportedKex: String?
        let effectiveConfig: String?
    }

    private func inspectSSHHosts(ssh: String, config: String, globalKex: [String]) async -> [PostQuantumFinding] {
        guard !globalKex.isEmpty, !config.isEmpty else { return [] }
        return await concurrently(PostQuantumRules.sshHostAliases(inConfig: config)) { alias in
            guard let effective = await run(ssh, ["-G", alias]) else { return nil }
            return PostQuantumRules.sshHost(alias: alias, effectiveConfig: effective, globalKex: globalKex)
        }.compactMap { $0 }
    }

    // MARK: TLS tools

    private func inspectOpenSSL() async -> [PostQuantumFinding] {
        await outputs(of: candidates(["/opt/homebrew/bin/openssl", "/usr/local/bin/openssl", "/usr/bin/openssl"].map { Candidate(path: $0) }), ["version"]) { candidate, output in
            PostQuantumRules.tlsTool(name: "OpenSSL", path: candidate.path, output: output, homebrewFormula: formula(for: candidate.path))
        }
    }

    private func inspectCurl() async -> [PostQuantumFinding] {
        // Homebrew's curl is keg-only, so it lives under opt rather than bin.
        let paths = ["/opt/homebrew/opt/curl/bin/curl", "/usr/local/opt/curl/bin/curl", "/usr/bin/curl"]
        return await outputs(of: candidates(paths.map { Candidate(path: $0) }), ["-V"]) { candidate, output in
            PostQuantumRules.tlsTool(name: "curl", path: candidate.path, output: output, homebrewFormula: formula(for: candidate.path))
        }
    }

    // MARK: Runtimes

    private func inspectNode() async -> [PostQuantumFinding] {
        let managed = versions(in: home + "/.nvm/versions/node", binary: "bin/node")
            + versions(in: home + "/.volta/tools/image/node", binary: "bin/node")
            + versions(in: home + "/.local/share/fnm/node-versions", binary: "installation/bin/node")
            + versions(in: home + "/Library/Application Support/fnm/node-versions", binary: "installation/bin/node")
        return await outputs(of: candidates(homebrew("node") + managed), ["-p", "process.version + ' ' + process.versions.openssl"]) { candidate, output in
            PostQuantumRules.node(path: candidate.path, output: output, homebrewFormula: formula(for: candidate.path))
        }
    }

    private func inspectPython() async -> [PostQuantumFinding] {
        // macOS's /usr/bin/python3 is left out: it may offer to install the
        // Command Line Tools, and it updates only with them.
        let managed = versions(in: home + "/.local/share/uv/python", binary: "bin/python3")
            + versions(in: home + "/.pyenv/versions", binary: "bin/python3")
            + versions(in: "/Library/Frameworks/Python.framework/Versions", binary: "bin/python3")
            + ["miniconda3", "miniforge3", "anaconda3"].map { Candidate(path: "\(home)/\($0)/bin/python3") }
        return await outputs(of: candidates(homebrew("python3") + managed), ["-I", "-c", "import ssl, sys; print(sys.version.split()[0]); print(ssl.OPENSSL_VERSION)"]) { candidate, output in
            PostQuantumRules.python(path: candidate.path, output: output, homebrewFormula: formula(for: candidate.path))
        }
    }

    private func inspectRuby() async -> [PostQuantumFinding] {
        // Homebrew's ruby is keg-only. macOS's own Ruby is left out.
        let paths = ["/opt/homebrew/opt/ruby/bin/ruby", "/usr/local/opt/ruby/bin/ruby"].map { Candidate(path: $0) }
            + versions(in: home + "/.rbenv/versions", binary: "bin/ruby")
        return await outputs(of: candidates(paths), ["-ropenssl", "-e", "puts RUBY_VERSION; puts OpenSSL::OPENSSL_LIBRARY_VERSION"]) { candidate, output in
            PostQuantumRules.ruby(path: candidate.path, output: output, homebrewFormula: formula(for: candidate.path))
        }
    }

    private func inspectGo() async -> [PostQuantumFinding] {
        await outputs(of: candidates(homebrew("go") + [Candidate(path: "/usr/local/go/bin/go")]), ["version"]) { candidate, output in
            PostQuantumRules.go(path: candidate.path, output: output, homebrewFormula: formula(for: candidate.path))
        }
    }

    private func inspectGnuPG() async -> [PostQuantumFinding] {
        await outputs(of: candidates(homebrew("gpg") + [Candidate(path: "/usr/local/MacGPG2/bin/gpg")]), ["--version"]) { candidate, output in
            PostQuantumRules.gnuPG(path: candidate.path, output: output, homebrewFormula: formula(for: candidate.path))
        }
    }

    // MARK: Web servers

    private func inspectCaddy() async -> [PostQuantumFinding] {
        await outputs(of: candidates(homebrew("caddy")), ["version"]) { candidate, output in
            PostQuantumRules.caddy(path: candidate.path, output: output, homebrewFormula: formula(for: candidate.path))
        }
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
        // Spotlight finds dumps without walking the disk, and reports their
        // sizes itself: macOS privacy protection can stop Upkeep reading files
        // in Documents or Desktop, and the files are never opened. Only large
        // files are asked for, so thousands of small .sql files can't fill the
        // output. It is the slowest probe, so FileVault is read while it runs.
        let names = ["sql", "sql.gz", "dump", "pgdump"].map { "kMDItemFSName == '*.\($0)'c" }.joined(separator: " || ")
        let query = "(\(names)) && kMDItemFSSize >= \(PostQuantumRules.databaseDumpMinimumBytes)"
        async let spotlight = isExecutable("/usr/bin/mdfind")
            ? run("/usr/bin/mdfind", ["-onlyin", home, "-attr", "kMDItemFSSize", query]) : nil
        async let fileVault = isExecutable("/usr/bin/fdesetup") ? run("/usr/bin/fdesetup", ["status"]) : nil
        var findings: [PostQuantumFinding] = []
        if let status = await fileVault { findings.append(PostQuantumRules.fileVault(output: status)) }
        let output = await spotlight
        let dumps = output.map { text in
            PostQuantumRules.spotlightSizes(text)
                .filter { !$0.path.hasPrefix(home + "/Library/") && !$0.path.contains("/.Trash/") && !$0.path.contains("/node_modules/") }
        }
        findings.append(PostQuantumRules.databaseDumps(dumps))
        return findings
    }

    // MARK: Running

    /// Runs `arguments` with every candidate at once and keeps their order.
    private func outputs(of candidates: [Candidate], _ arguments: [String],
                         _ finding: @escaping @Sendable (Candidate, String) -> PostQuantumFinding?) async -> [PostQuantumFinding] {
        await concurrently(candidates) { candidate in
            await run(candidate.path, arguments).flatMap { finding(candidate, $0) }
        }.compactMap { $0 }
    }

    /// `transform` applied to every item at once, in the items' order.
    private func concurrently<Item: Sendable, Result: Sendable>(
        _ items: [Item], _ transform: @escaping @Sendable (Item) async -> Result
    ) async -> [Result] {
        await withTaskGroup(of: (Int, Result).self) { group in
            for (index, item) in items.enumerated() { group.addTask { (index, await transform(item)) } }
            var results: [(Int, Result)] = []
            for await result in group { results.append(result) }
            return results.sorted { $0.0 < $1.0 }.map(\.1)
        }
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

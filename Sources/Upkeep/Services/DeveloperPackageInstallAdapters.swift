import Foundation

enum DeveloperPackageInstallPlan: Sendable {
    case node
    case command(executable: URL, arguments: [String], failureMessage: String)
}

struct DeveloperPackageInstallAdapter: Sendable {
    let makePlan: @Sendable (DeveloperPackage, String) throws -> DeveloperPackageInstallPlan
}

enum DeveloperPackageInstallAdapters {
    static func plan(
        for package: DeveloperPackage,
        version: String
    ) throws -> DeveloperPackageInstallPlan {
        guard let adapter = adapters[package.manager] else {
            throw AdapterError.unsupported(package.manager)
        }
        return try adapter.makePlan(package, version)
    }

    private static let adapters: [DeveloperPackageManager: DeveloperPackageInstallAdapter] = [
        .node: adapter { _, _ in .node },
        .bun: adapter { package, version in
            if package.name == "Bun" {
                guard version == package.latestVersion else {
                    throw AdapterError.latestVersionOnly("Bun")
                }
                return command(package, ["upgrade"], "Bun update failed")
            }
            return command(package, ["add", "--global", "\(package.name)@\(version)"])
        },
        .deno: adapter { command($0, ["upgrade", "--version", $1]) },
        .npm: adapter { command($0, ["install", "-g", "\($0.name)@\($1)"]) },
        .pnpm: adapter { package, version in
            if package.name == "pnpm" {
                // Run outside the user's projects so self-update only changes the global installation.
                return command(package, ["self-update", version, "--dir", FileManager.default.temporaryDirectory.path])
            }
            return command(package, ["add", "-g", "\(package.name)@\(version)"])
        },
        .yarn: adapter { package, version in
            if package.name == "Yarn" {
                let executable = URL(fileURLWithPath: package.executablePath)
                    .deletingLastPathComponent()
                    .appendingPathComponent("corepack")
                return .command(
                    executable: executable,
                    arguments: ["install", "--global", "yarn@\(version)"],
                    failureMessage: "Yarn update failed"
                )
            }
            return command(package, ["global", "add", "\(package.name)@\(version)"])
        },
        .vsCode: adapter {
            command($0, ["--install-extension", "\($0.registryIdentifier ?? $0.name)@\($1)", "--force"])
        },
        .uv: adapter { package, version in
            if let identifier = package.registryIdentifier, identifier.hasPrefix("python:") {
                let minor = String(identifier.dropFirst("python:".count))
                return command(
                    package,
                    version == package.latestVersion
                        ? ["--preview", "python", "upgrade", minor]
                        : ["python", "install", version]
                )
            }
            return command(package, ["tool", "install", "\(package.registryIdentifier ?? package.name)==\(version)", "--force"])
        },
        .pipx: adapter { command($0, ["install", "\($0.registryIdentifier ?? $0.name)==\($1)", "--force"]) },
        .python: adapter { command($0, ["-m", "pip", "install", "--user", "\($0.name)==\($1)"]) },
        .rubyGems: adapter { command($0, rubyGemInstallArguments(for: $0, version: $1)) },
        .rustup: adapter { package, version in
            command(
                package,
                version == package.latestVersion
                    ? ["update", package.registryIdentifier ?? package.name]
                    : ["toolchain", "install", version]
            )
        },
        .cargo: adapter { command($0, ["install", $0.name, "--version", $1, "--force"]) },
        .githubCLI: adapter { command($0, ["extension", "install", $0.registryIdentifier ?? $0.name, "--pin", $1, "--force"]) },
        .go: adapter { command($0, ["install", "\($0.name)@\($1)"]) },
        .composer: adapter { command($0, ["global", "require", "\($0.registryIdentifier ?? $0.name):\($1)", "--no-interaction"]) },
        .dotnet: adapter { command($0, ["tool", "update", "--global", $0.registryIdentifier ?? $0.name, "--version", $1]) },
        .macPorts: adapter { package, _ in command(package, ["upgrade", package.registryIdentifier ?? package.name]) },
        .nix: adapter { package, _ in command(package, ["profile", "upgrade", package.registryIdentifier ?? package.name]) },
        .mise: adapter { command($0, ["use", "--global", "\($0.registryIdentifier ?? $0.name)@\($1)"]) },
        .asdf: adapter { package, version in
            let commandText = #""$1" install "$2" "$3" && "$1" set --home "$2" "$3""#
            return .command(
                executable: URL(fileURLWithPath: "/bin/zsh"),
                arguments: [
                    "-c", commandText, "upkeep-asdf", package.executablePath,
                    package.registryIdentifier ?? package.name, version
                ],
                failureMessage: "asdf update failed"
            )
        },
        .volta: adapter { command($0, ["install", "\($0.registryIdentifier ?? $0.name)@\($1)"]) },
        .fnm: adapter { command($0, ["install", $1]) },
        .dockerImages: adapter { package, _ in command(package, ["pull", package.registryIdentifier ?? package.name]) },
        // registryIdentifier is "environment/dependency"; pixi updates whole environments.
        .pixi: adapter { package, _ in
            command(package, ["global", "update", String((package.registryIdentifier ?? package.name).split(separator: "/").first ?? "")])
        },
        .krew: adapter { package, _ in command(package, ["upgrade", package.registryIdentifier ?? package.name]) },
        .juliaup: adapter { package, _ in command(package, ["update", package.registryIdentifier ?? package.name]) },
        .opam: adapter { command($0, ["install", "-y", "\($0.registryIdentifier ?? $0.name).\($1)"]) },
        .dart: adapter { command($0, ["pub", "global", "activate", $0.registryIdentifier ?? $0.name, $1]) },
        .poetry: adapter { command($0, ["self", "update", $1]) },
        .flutter: adapter { package, _ in command(package, ["upgrade"]) },
        // `claude install <version>` installs that native build and repoints the launcher.
        .claudeCode: adapter { command($0, ["install", $1]) },
        // nvm's documented manual upgrade: fetch tags, then check out the release.
        .nvm: adapter { package, version in
            guard let git = realGitExecutable() else { throw AdapterError.unsupported(.nvm) }
            let directory = URL(fileURLWithPath: package.executablePath).deletingLastPathComponent().path
            return .command(
                executable: URL(fileURLWithPath: "/bin/bash"),
                arguments: ["-c", #""$1" -C "$2" fetch --tags --quiet origin && "$1" -C "$2" -c advice.detachedHead=false checkout --quiet "v$3""#,
                    "upkeep-nvm", git, directory, version],
                failureMessage: "nvm update failed"
            )
        },
        .ghcup: adapter { command($0, ["install", $0.registryIdentifier ?? $0.name, $1, "--set"]) },
        .swiftly: adapter { package, _ in command(package, ["update", package.registryIdentifier ?? package.currentVersion, "--assume-yes"]) },
        .conda: adapter { command($0, ["install", "-n", "base", "-y", "\($0.registryIdentifier ?? $0.name)=\($1)"]) },
        .sdkman: adapter { package, version in
            // `sdk` is a bash function. stdin from /dev/null answers its only
            // prompt ("set as default?") with the default, Yes.
            .command(
                executable: URL(fileURLWithPath: "/bin/bash"),
                arguments: ["-c", #"source "$1" && sdk install "$2" "$3" < /dev/null"#, "upkeep-sdkman",
                    package.executablePath, package.registryIdentifier ?? package.name, version],
                failureMessage: "SDKMAN! update failed"
            )
        },
        // A new patch installs beside the old one; `--skip-existing` makes a retry harmless.
        .pyenv: adapter { command($0, ["install", "--skip-existing", $1], "Python install failed") },
        .rbenv: adapter { command($0, ["install", "--skip-existing", $1], "Ruby install failed") },
        .googleCloud: adapter { command($0, ["components", "update", "--version=\($1)", "--quiet"], "Google Cloud CLI update failed") },
        .azureCLI: adapter { command($0, ["extension", "add", "--name", $0.registryIdentifier ?? $0.name, "--version", $1,
                                          "--upgrade", "--yes"], "Azure CLI extension update failed") },
        .androidSDK: adapter { package, version in
            guard version == package.latestVersion, package.isOutdated else {
                throw AdapterError.latestVersionOnly(package.name)
            }
            return command(package, try AndroidSDK.updateArguments(for: package), "Android update failed")
        },
        // Downloads the runtime that matches the selected Xcode's SDK, which is
        // the build Upkeep offers.
        .xcodeSimulators: adapter { package, _ in
            .command(
                executable: URL(fileURLWithPath: package.executablePath),
                arguments: ["xcodebuild", "-downloadPlatform", package.registryIdentifier ?? package.name],
                failureMessage: "Simulator runtime download failed"
            )
        }
    ]

    private static func adapter(
        _ makePlan: @escaping @Sendable (DeveloperPackage, String) throws -> DeveloperPackageInstallPlan
    ) -> DeveloperPackageInstallAdapter {
        DeveloperPackageInstallAdapter(makePlan: makePlan)
    }

    private static func command(
        _ package: DeveloperPackage,
        _ arguments: [String],
        _ failureMessage: String = "Package update failed"
    ) -> DeveloperPackageInstallPlan {
        .command(
            executable: URL(fileURLWithPath: package.executablePath),
            arguments: arguments,
            failureMessage: failureMessage
        )
    }

    enum AdapterError: LocalizedError {
        case unsupported(DeveloperPackageManager)
        case latestVersionOnly(String)

        var errorDescription: String? {
            switch self {
            case let .unsupported(manager): "No install adapter is registered for \(manager.rawValue)."
            case let .latestVersionOnly(name): "\(name) can only upgrade directly to its latest stable release."
            }
        }
    }
}

/// macOS's system Ruby keeps its gems in a folder only root can write, so its
/// updates go to the user's gem folder. Other Rubies (Homebrew, rbenv) own a
/// writable gem folder, and installing there keeps their gem commands current.
func rubyGemInstallArguments(for package: DeveloperPackage, version: String) -> [String] {
    var arguments = ["install", package.name, "--version", version]
    if package.executablePath == "/usr/bin/gem" { arguments.append("--user-install") }
    if package.name == "psych" {
        let prefixes = ["/opt/homebrew/opt/libyaml", "/usr/local/opt/libyaml"]
        if let prefix = prefixes.first(where: { FileManager.default.isReadableFile(atPath: $0 + "/include/yaml.h") }) {
            arguments += ["--", "--with-libyaml-dir=\(prefix)"]
        }
    }
    return arguments
}

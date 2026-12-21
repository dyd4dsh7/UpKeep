import Foundation

enum AndroidSDK {
    // Both cmdline-tools and ~/.local/bin/android can be bootstrap launchers.
    // Only use the CLI they have already installed.
    static var executable: String? {
        let cli = NSHomeDirectory() + "/.android/bin/android-cli"
        return FileManager.default.isExecutableFile(atPath: cli) ? cli : nil
    }

    private static var root: String? {
        let environment = ProcessInfo.processInfo.environment
        let path = [environment["ANDROID_HOME"], environment["ANDROID_SDK_ROOT"]]
            .compactMap { $0 }.first { !$0.isEmpty } ?? NSHomeDirectory() + "/Library/Android/sdk"
        guard path.hasPrefix("/") else { return nil }
        let directory = URL(fileURLWithPath: path).standardizedFileURL
        guard directory.path != "/", (try? directory.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
        else { return nil }
        return directory.path
    }

    static func scan(_ path: String) async -> ManagerScanResult {
        let cli = URL(fileURLWithPath: path)
        let version = await captureDeveloperStandardOutput(cli, ["--version"])
        let current = String(decoding: version.data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard version.status == 0, current.wholeMatch(of: /[0-9]+(?:\.[0-9]+)+/) != nil else {
            return ManagerScanResult(manager: .androidSDK, packages: [], warning: "Could not identify the installed Android CLI.")
        }
        let latest = await latestCLIVersion()
        var packages = [DeveloperPackage(name: "Android CLI", currentVersion: current, latestVersion: latest ?? current,
            manager: .androidSDK, executablePath: path)]
        var warnings: [String] = []
        if latest == nil { warnings.append("Could not check the Android CLI release.") }

        if let root {
            let result = await captureDeveloperStandardOutput(cli, ["--sdk=\(root)", "sdk", "list"])
            let lines = String(decoding: result.data, as: UTF8.self).split(whereSeparator: \.isNewline)
            if result.status == 0, let start = lines.firstIndex(of: "Installed packages:") {
                for line in lines[(start + 1)...] where !line.allSatisfy(\.isWhitespace) {
                    // The installed table has an optional "-> available" column.
                    let fields = line.split(maxSplits: 4, whereSeparator: \.isWhitespace)
                    guard fields.count >= 3, validID(String(fields[0])),
                          fields[1].wholeMatch(of: /[0-9][0-9A-Za-z._-]*/) != nil,
                          fields[2] != "->" || (fields.count == 5 && fields[3].wholeMatch(of: /[0-9][0-9A-Za-z._-]*/) != nil)
                    else {
                        warnings.append("Could not read the entire Android SDK package list.")
                        break
                    }
                    let id = String(fields[0])
                    let installed = String(fields[1])
                    let hasUpdate = fields[2] == "->"
                    let name = fields[(hasUpdate ? 4 : 2)...].joined(separator: " ").trimmingCharacters(in: .whitespaces)
                    packages.append(DeveloperPackage(name: name, currentVersion: installed,
                        latestVersion: hasUpdate ? String(fields[3]) : installed, manager: .androidSDK,
                        executablePath: path, registryIdentifier: id, installationContext: id))
                }
            } else {
                warnings.append("Could not read installed packages with android sdk list.")
            }
        }
        return ManagerScanResult(manager: .androidSDK, packages: packages,
                                 warning: warnings.isEmpty ? nil : warnings.joined(separator: " "))
    }

    private static func latestCLIVersion() async -> String? {
        #if arch(arm64)
        let platform = "darwin_arm64"
        #else
        let platform = "darwin_x86_64"
        #endif
        guard let url = URL(string: "https://dl.google.com/android/cli/latest/\(platform)/METADATA"),
              let data = await registryData(from: url),
              let line = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline)
                .first(where: { $0.hasPrefix("version=") }),
              let match = line.wholeMatch(of: /version=([0-9]+(?:\.[0-9]+)+)/) else { return nil }
        return String(match.1)
    }

    private static func validID(_ id: String) -> Bool {
        id.wholeMatch(of: #/[a-zA-Z0-9][a-zA-Z0-9_.-]*(?:/[a-zA-Z0-9][a-zA-Z0-9_.-]*)*/#) != nil
    }

    static func updateArguments(for package: DeveloperPackage) throws -> [String] {
        if package.name == "Android CLI", package.registryIdentifier == nil { return ["update"] }
        // Omitting the argument updates the entire SDK. Require one installed
        // component, without patterns, options or downgrades.
        guard let root, let id = package.registryIdentifier, validID(id),
              FileManager.default.fileExists(atPath: root + "/" + id + "/package.xml") else {
            throw DeveloperPackageClient.ClientError.failed("Refresh Android SDK to locate the installed package.")
        }
        return ["--sdk=\(root)", "sdk", "update", "--no-downgrade", id]
    }
}

import Foundation

/// Steam.app is the launcher. Valve updates the actual client in the user's
/// Application Support folder and leaves manifests for previously used tracks.
struct SteamClientRelease: Sendable {
    let beta: Bool
    let build: String

    static func installed() -> Self? {
        let files = FileManager.default
        guard let support = files.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        let client = support.appendingPathComponent("Steam/Steam.AppBundle/Steam/Contents/MacOS")
        let package = client.appendingPathComponent("package")
        let preference = package.appendingPathComponent("beta")
        let beta: Bool
        if files.fileExists(atPath: preference.path) {
            guard let channel = read(preference, limit: 128)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  channel.isEmpty || channel == "publicbeta" else { return nil }
            beta = channel == "publicbeta"
        } else {
            beta = false
        }
        let manifest = beta ? "steam_client_publicbeta_signed-2_osx" : "steam_client_osx"
        let receipt = beta ? manifest : "steam_client_signed_osx"
        guard let metadata = read(package.appendingPathComponent(manifest + ".manifest"), limit: 1_048_576),
              let version = buildNumber(in: metadata),
              let inventory = read(package.appendingPathComponent(receipt + ".installed"), limit: 4_194_304),
              let record = inventory.firstMatch(of: /(?m)^steam_osx,([0-9]+);([0-9]+);[0-9]+\r?$/),
              let executable = try? client.appendingPathComponent("steam_osx")
                .resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]),
              executable.isRegularFile == true, let size = executable.fileSize, let date = executable.contentModificationDate,
              size == Int(record.1), Int(date.timeIntervalSince1970) == Int(record.2)
        else { return nil }
        return Self(beta: beta, build: version)
    }

    static func buildNumber(in manifest: String) -> String? {
        guard let match = manifest.prefix(256).firstMatch(of: /^\s*"osx"\s*\{\s*"version"\s+"([0-9]{10})"\s+"ostype"\s+"macos[0-9]+"/) else {
            return nil
        }
        return String(match.1)
    }

    private static func read(_ url: URL, limit: Int) -> String? {
        guard let properties = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              properties.isRegularFile == true, let size = properties.fileSize, size <= limit else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }
}

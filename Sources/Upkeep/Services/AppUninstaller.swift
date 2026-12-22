import AppKit

protocol AppUninstalling: Sendable {
    /// Moves an application bundle to the Trash so the user can still restore
    /// it. Returns where it went, or nil when Finder moved it.
    @discardableResult
    func moveToTrash(_ url: URL) async throws -> URL?
}

struct AppUninstaller: AppUninstalling {
    /// Moves an item to the Trash directly and says where it went.
    var trashItem: @Sendable (URL) throws -> URL? = { url in
        var trashed: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &trashed)
        return trashed as URL?
    }
    /// Asks Finder to move an item to the Trash; returns its exit status and output.
    var runFinder: @Sendable (URL) async throws -> (status: Int32, output: String) = AppUninstaller.finderDelete
    var fileExists: @Sendable (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }

    /// System Integrity Protection marks bundles such as Safari as restricted;
    /// nothing, including Finder with an administrator password, can remove them.
    static func isSystemProtected(_ url: URL) -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return false }
        return info.st_flags & UInt32(SF_RESTRICTED) != 0
    }

    func moveToTrash(_ url: URL) async throws -> URL? {
        let original = try CleanerScan.appIdentity(at: url)
        do {
            return try trashItem(url)
        } catch {
            switch error {
            case CocoaError.fileWriteNoPermission, CocoaError.fileReadNoPermission, POSIXError.EACCES, POSIXError.EPERM: break
            default: throw error
            }
            guard try CleanerScan.appIdentity(at: url) == original else { throw CleanerFile.Problem.changed }
            // App Store and installer-package apps are owned by root. Finder can
            // still trash them after asking for an administrator password.
            DiagnosticsStore.shared.record(.info, category: .command, "Moving app to Trash through Finder", metadata: [
                "App path": url.path,
                "Direct move error": error.localizedDescription
            ])
            try await trashWithFinder(url)
            // Finder does not say where in the Trash it put the app.
            return nil
        }
    }

    private func trashWithFinder(_ url: URL) async throws {
        let result: (status: Int32, output: String)
        do {
            result = try await runFinder(url)
        } catch {
            throw UninstallError.finderFailed(error.localizedDescription)
        }
        guard result.status == 0 else {
            let message = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
            // -128 is "User canceled", from the password prompt.
            if message.contains("-128") { throw UninstallError.cancelled }
            throw UninstallError.finderFailed(message)
        }
        guard !fileExists(url.path) else {
            throw UninstallError.stillInstalled
        }
    }

    @Sendable static func finderDelete(_ url: URL) async throws -> (status: Int32, output: String) {
        let script = """
        on run argv
            tell application "Finder" to delete (POSIX file (item 1 of argv) as alias)
        end run
        """
        // Leave time for the administrator password prompt.
        let result = try await CommandRunner.run(URL(fileURLWithPath: "/usr/bin/osascript"),
                                                 ["-e", script, url.path], timeout: 300)
        return (result.status, String(decoding: result.output, as: UTF8.self))
    }

    enum UninstallError: LocalizedError {
        case cancelled
        case finderFailed(String)
        case stillInstalled

        var errorDescription: String? {
            switch self {
            case .cancelled:
                "Uninstall was cancelled."
            case let .finderFailed(message):
                "Finder could not move the app to the Trash: \(message). Allow Upkeep to control Finder in Privacy & Security → Automation, or drag the app to the Trash yourself."
            case .stillInstalled:
                "The app is still installed at its original location."
            }
        }
    }
}

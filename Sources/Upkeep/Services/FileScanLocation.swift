import Darwin
import Foundation

struct FileScanSummary: Sendable {
    let folder: URL
    var foldersChecked = 0
    var foldersSkipped = 0
    var skippedProjects = 0
    var filesChecked = 0
    var matches = 0
    var otherTypes = 0
    var tooRecent = 0
    var belowMinimum = 0
    var withoutCopy = 0
    var excluded = 0
    var unreadable = 0
    var incomplete = false
    var excludedByUser = 0
    var heldForComparison = 0
    var needsFolderAccess = false
}

/// A folder chosen for a single file scan. A receipt can recover its own
/// item only while this exact root and the item's original parent still exist.
struct FileScanLocation: Codable, Hashable, Sendable {
    let path: String
    let identity: FileIdentity
    let includeSubfolders: Bool

    enum Restriction: Error {
        case cloud, project

        func guidance(for folder: URL) -> String {
            switch self {
            case .cloud:
                "Changes to \(folder.lastPathComponent) may sync to other devices. Choose a local folder. For synced iCloud files, use Remove Download in Finder."
            case .project:
                "Upkeep keeps project files out of personal scans. Choose Project caches to review generated files."
            }
        }
    }

    private static let projectMarkers = [".git", ".svn", ".hg", "package.json", "Package.swift", "Cargo.toml",
                                         "pyproject.toml", "go.mod", "pom.xml", "Gemfile"]

    static func isBackupName(_ name: String) -> Bool {
        name.lowercased().contains(/back[ _.-]?up|time[ _.-]?machine/)
    }

    static func pin(_ folder: URL, in library: URL, includeSubfolders: Bool) throws -> Self {
        let identity = try localFolder(folder, in: library, excludingProjects: true)
        return Self(path: folder.path, identity: identity, includeSubfolders: includeSubfolders)
    }

    /// Check every component before looking for project markers or listing a folder.
    static func localFolder(_ folder: URL, in library: URL, excludingProjects: Bool) throws -> FileIdentity {
        let home = library.deletingLastPathComponent()
        guard folder.isFileURL, folder.path == folder.standardizedFileURL.path, folder.path.hasPrefix(home.path + "/"),
              !folder.path.utf8.contains(0), let device = try CleanerFile.identity(at: library)?.device
        else { throw CleanerFile.Problem.unsafe }

        var current = home
        var identity: FileIdentity?
        for component in folder.pathComponents.dropFirst(home.pathComponents.count) {
            let name = component.lowercased()
            if name == "cloudstorage" || ["dropbox", "onedrive", "google drive", "icloud drive"].contains(where: name.hasPrefix) {
                throw Restriction.cloud
            }
            guard !name.hasPrefix("."), !name.contains(where: \.isNewline), !isBackupName(name),
                  !["library", "applications", "node_modules", "vendor", "pods"].contains(name),
                  ![".app", ".bundle", ".photoslibrary", ".imovielibrary", ".fcpbundle", ".sparsebundle",
                    ".framework", ".download", ".xcodeproj", ".xcworkspace"].contains(where: name.hasSuffix)
            else { throw CleanerFile.Problem.unsafe }
            current.appendPathComponent(component, isDirectory: true)
            identity = try CleanerFile.withDirectory(current, listing: true) { fd, info in
                guard info.st_dev == device, info.st_uid == geteuid(),
                      info.st_flags & UInt32(SF_DATALESS | SF_RESTRICTED | SF_FIRMLINK | UF_HIDDEN) == 0
                else { throw CleanerFile.Problem.unsafe }
                let values = try current.resourceValues(forKeys: [.isPackageKey, .isUbiquitousItemKey, .volumeIsLocalKey])
                // A provider can manage an ordinary-looking Desktop or Documents directory.
                if values.isUbiquitousItem == true || fgetxattr(fd, "com.apple.file-provider-domain-id", nil, 0, 0, 0) >= 0 {
                    throw Restriction.cloud
                }
                guard errno == ENOATTR || errno == ENOTSUP else { throw CleanerFile.Problem.readFailure }
                guard values.isPackage == false, values.volumeIsLocal == true
                else { throw CleanerFile.Problem.unsafe }
                if excludingProjects {
                    for marker in projectMarkers where try CleanerFile.attributes(in: fd, name: marker) != nil {
                        throw Restriction.project
                    }
                }
                return FileIdentity(info)
            }
        }
        guard let identity else { throw CleanerFile.Problem.unsafe }
        return identity
    }

    func allows(_ url: URL, in library: URL) -> Bool {
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        let parent = url.deletingLastPathComponent()
        let direct = parent.path == path
        guard direct || (includeSubfolders && parent.deletingLastPathComponent().path == path),
              (try? Self.pin(folder, in: library, includeSubfolders: includeSubfolders)) == self else { return false }
        return direct || (try? Self.pin(parent, in: library, includeSubfolders: false)) != nil
    }
}

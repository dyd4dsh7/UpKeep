import CoreServices
import Foundation

/// Data that can outweigh every cache on the Mac. Upkeep measures these and
/// never offers to delete them. The app or tool that made them has to.
struct LargeItem: Identifiable, Sendable {
    enum Kind: CaseIterable, Sendable {
        case iMovie, finalCut, parallels, vmware, virtualBox, docker, android, androidSDK, simulatorRuntime, pnpm, archives, deviceBackups

        /// The folder to look in, relative to home. The others have their
        /// own search.
        fileprivate var folder: String? {
            switch self {
            case .iMovie, .finalCut, .docker, .simulatorRuntime: nil
            case .parallels: "Parallels"
            case .vmware: "Virtual Machines.localized"
            case .virtualBox: "VirtualBox VMs"
            case .android: ".android/avd"
            case .androidSDK: "Library/Android"
            case .pnpm: "Library/pnpm"
            case .archives: "Library/Developer/Xcode"
            case .deviceBackups: "Library/Application Support/MobileSync"
            }
        }

        fileprivate func permits(_ name: String) -> Bool {
            switch self {
            case .iMovie: name.hasSuffix(".imovielibrary")
            case .finalCut: name.hasSuffix(".fcpbundle")
            case .parallels: name.hasSuffix(".pvm")
            case .vmware: name.hasSuffix(".vmwarevm")
            case .virtualBox: !name.hasPrefix(".")
            case .android: name.hasSuffix(".avd")
            case .androidSDK: name == "sdk"
            case .pnpm: name == "store"
            case .docker, .simulatorRuntime: false
            case .archives: name == "Archives"
            case .deviceBackups: name == "Backup"
            }
        }

        fileprivate func title(_ name: String) -> String {
            switch self {
            case .docker: "Docker disk image"
            case .androidSDK: "Android SDK"
            case .pnpm: "pnpm store"
            case .archives: "Xcode archives"
            case .deviceBackups: "iPhone and iPad backups"
            case .virtualBox: name
            case .android: (name as NSString).deletingPathExtension.replacingOccurrences(of: "_", with: " ") + " · Android"
            default: (name as NSString).deletingPathExtension
            }
        }

        var symbol: String {
            switch self {
            case .iMovie, .finalCut: "film"
            case .parallels, .vmware, .virtualBox: "desktopcomputer"
            case .docker, .pnpm: "shippingbox"
            case .androidSDK: "hammer"
            case .android, .simulatorRuntime: "candybarphone"
            case .archives: "archivebox"
            case .deviceBackups: "iphone"
            }
        }

        var advice: String {
            switch self {
            case .iMovie: "Holds your original clips. Delete events you’ve finished with in iMovie, or quit iMovie and move the library to another disk."
            case .finalCut: "Holds your projects and may hold original clips. In Final Cut Pro, choose File › Delete Generated Library Files, or move the library to another disk."
            case .parallels: "Holds a whole virtual machine. Free up its disk space in Parallels Desktop, or delete the machine there."
            case .vmware: "Holds a whole virtual machine. Clean it up or delete it in VMware Fusion."
            case .virtualBox: "Holds a whole virtual machine. Delete it in VirtualBox if you no longer need it."
            case .android: "Holds an emulator with its apps and files. Wipe or delete it in Android Studio’s Device Manager."
            case .docker: "Holds your images, containers and volumes. Delete the ones you no longer need in Docker Desktop."
            case .androidSDK: "Holds system images, the NDK and build tools. Remove versions you no longer need in Android Studio’s SDK Manager."
            case .simulatorRuntime: "If you no longer test on this version, delete it in Xcode › Settings › Components. You can download it again there."
            case .pnpm: "Holds packages your projects share. Run “pnpm store prune” to delete the ones no project uses."
            case .archives: "Holds released builds and crash symbols. Delete old ones in Xcode’s Organizer."
            case .deviceBackups: "Connect the device, then choose Manage Backups in Finder to delete old ones."
            }
        }
    }

    static let minimum: Int64 = 1_000_000_000

    let kind: Kind
    let title: String
    let url: URL
    /// Nil until someone asks to measure an item Upkeep can’t read.
    var bytes: Int64?
    var incomplete = false
    /// Who uses it and when, if something on the Mac records that.
    var note: String?
    var id: String { url.path }
    var size: String { bytes == nil ? "Not measured" : CleanupScan.size(bytes) + (incomplete ? "+" : "") }

    @MainActor static func total(_ items: [Self]) -> String {
        let bytes = items.reduce(0) { $0 + ($1.bytes ?? 0) }
        guard bytes > 0 else { return WorkspaceSummary.count(items.count, "item", "items") }
        return CleanupScan.size(bytes) + (items.contains { $0.bytes == nil || $0.incomplete } ? "+" : "")
    }

    /// Opening a video library makes macOS ask for access to Apple Music, even
    /// for a Spotlight lookup of that one path. A search never asks. It leaves
    /// out libraries this app can't read, so list those by name alone.
    private static func videoLibraries(in home: URL) -> [Self] {
        let movies = home.appendingPathComponent("Movies", isDirectory: true)
        let sizes = spotlightSizes(in: home)
        let paths = Set(sizes.keys).union(names(in: movies).map { movies.appendingPathComponent($0).path })
        return paths.compactMap { path in
            let name = (path as NSString).lastPathComponent
            guard let kind = [Kind.iMovie, .finalCut].first(where: { $0.permits(name) }),
                  sizes[path].map({ $0 >= minimum }) ?? true else { return nil }
            return Self(kind: kind, title: kind.title(name), url: URL(fileURLWithPath: path, isDirectory: true), bytes: sizes[path])
        }
    }

    private static func spotlightSizes(in home: URL) -> [String: Int64] {
        guard let query = MDQueryCreate(nil, "kMDItemFSName == '*.imovielibrary' || kMDItemFSName == '*.fcpbundle'" as CFString,
                                        nil, nil) else { return [:] }
        MDQuerySetSearchScope(query, [home.path] as CFArray, 0)
        MDQuerySetMaxCount(query, 100)
        guard MDQueryExecute(query, CFOptionFlags(kMDQuerySynchronous.rawValue)) else { return [:] }
        return (0..<MDQueryGetResultCount(query)).reduce(into: [:]) { result, index in
            guard let pointer = MDQueryGetResultAtIndex(query, index) else { return }
            let item = Unmanaged<MDItem>.fromOpaque(pointer).takeUnretainedValue()
            if let path = MDItemCopyAttribute(item, "kMDItemPath" as CFString) as? String,
               let bytes = MDItemCopyAttribute(item, "kMDItemPhysicalSize" as CFString) as? NSNumber {
                result[path] = bytes.int64Value
            }
        }
    }

    private static func names(in folder: URL) -> [String] {
        (try? CleanerFile.withDirectory(folder, listing: true) { fd, info in
            guard info.st_uid == geteuid() else { throw CleanerFile.Problem.unsafe }
            return try CleanerFile.boundedNames(in: fd, limit: 5_000).names
        }) ?? []
    }

    /// Everything Docker Desktop keeps is in one sparse file. Ask for its size
    /// without opening Docker's folder, which macOS guards.
    private static func dockerImage(in home: URL) -> Self? {
        let url = home.appendingPathComponent("Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw")
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid() else { return nil }
        let bytes = Int64(info.st_blocks) * 512
        guard bytes >= minimum else { return nil }
        return Self(kind: .docker, title: Kind.docker.title(""), url: url, bytes: bytes)
    }

    /// Only after someone asks, because macOS may ask them for access.
    @concurrent
    func measured() async throws -> Self {
        let entry = try StorageInventory.size(of: url, title: title)
        var result = self
        result.bytes = entry.bytes
        result.incomplete = entry.incomplete
        return result
    }

    /// A missing or private folder is normal and adds nothing to the list.
    @concurrent
    static func find(in home: URL) async -> [Self] {
        var result = videoLibraries(in: home) + InstalledRuntime.installed(home: home)
        if let image = dockerImage(in: home) { result.append(image) }
        for kind in Kind.allCases {
            guard let path = kind.folder else { continue }
            let folder = home.appendingPathComponent(path, isDirectory: true)
            for name in names(in: folder) where kind.permits(name) {
                guard !Task.isCancelled else { return [] }
                let url = folder.appendingPathComponent(name, isDirectory: true)
                guard let entry = try? StorageInventory.size(of: url, title: name),
                      let bytes = entry.bytes, bytes >= minimum else { continue }
                result.append(Self(kind: kind, title: kind.title(name), url: url, bytes: bytes, incomplete: entry.incomplete))
            }
        }
        // Unmeasured items go first. They are often the largest.
        return result.sorted { ($0.bytes ?? .max, $1.title) > ($1.bytes ?? .max, $0.title) }
    }
}

/// Xcode's simulator systems, about 8 GB each. They sit outside home in a
/// folder macOS protects, so read CoreSimulator's own list of them.
private struct InstalledRuntime: Decodable {
    struct File: Decodable { let relative: String }
    struct Info: Decodable { let build: String, bundleIdentifier: String }

    let path: File
    let runtimeInfo: Info
    let lastUsedAt: Date?

    private struct List: Decodable { let images: [InstalledRuntime] }
    private static let list = URL(fileURLWithPath: "/Library/Developer/CoreSimulator/Images/images.plist")
    private static let assets = "/System/Library/AssetsV2/com_apple_MobileAsset_"

    /// The whole download when macOS manages it, or a disk image on its own.
    private var folder: URL? {
        guard let url = URL(string: path.relative), url.isFileURL, !url.pathComponents.contains("..") else { return nil }
        if url.path.hasPrefix(Self.assets), let end = url.path.range(of: ".asset/") {
            return URL(fileURLWithPath: String(url.path[..<end.lowerBound]) + ".asset", isDirectory: true)
        }
        return url.path.hasPrefix(Self.list.deletingLastPathComponent().path + "/") ? url : nil
    }

    private static func size(of url: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey]
        func bytes(_ url: URL) -> Int64 { Int64((try? url.resourceValues(forKeys: keys))?.totalFileAllocatedSize ?? 0) }
        guard url.hasDirectoryPath else { return bytes(url) }
        // A runtime is a handful of files around one or two disk images.
        let files = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys))
        var total: Int64 = 0, checked = 0
        while checked < 5_000, let file = files?.nextObject() as? URL {
            total += bytes(file)
            checked += 1
        }
        return total
    }

    private func note(devices: [String]) -> String {
        let users = switch devices.count {
        case 0: "No simulators use this version."
        case 1: "Used by the \(devices[0]) simulator."
        default: "Used by \(devices.count) simulators."
        }
        guard let lastUsedAt else { return users }
        return users + " Last used \(lastUsedAt.formatted(date: .abbreviated, time: .omitted))."
    }

    static func installed(home: URL) -> [LargeItem] {
        guard let data = try? CleanerFile.readReceipt(list),
              let runtimes = try? PropertyListDecoder().decode(List.self, from: data).images else { return [] }
        let root = home.appendingPathComponent(SimulatorDevice.root, isDirectory: true)
        let names = (try? CleanerFile.withDirectory(root, listing: true) { fd, _ in
            try CleanerFile.boundedNames(in: fd, limit: 5_000).names
        }) ?? []
        let devices = names.filter { UUID(uuidString: $0) != nil }
            .compactMap { SimulatorDevice.read(root.appendingPathComponent($0, isDirectory: true)) }
        // CoreSimulator can list one download twice after a failed mount.
        var seen = Set<String>()
        return runtimes.compactMap { runtime in
            guard let url = runtime.folder, seen.insert(url.path).inserted else { return nil }
            let bytes = size(of: url)
            guard bytes >= LargeItem.minimum else { return nil }
            let id = runtime.runtimeInfo.bundleIdentifier
            let name = SimulatorDevice.runtimeName(id) ?? "Simulator"
            return LargeItem(kind: .simulatorRuntime, title: "\(name) simulator system (\(runtime.runtimeInfo.build))", url: url,
                             bytes: bytes, note: runtime.note(devices: devices.filter { $0.runtime == id }.map(\.name)))
        }
    }
}

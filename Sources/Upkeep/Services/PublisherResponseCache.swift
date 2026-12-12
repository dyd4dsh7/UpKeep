import Compression
import CryptoKit
import Foundation

/// Shared by the Homebrew catalogue and publisher feeds. Limit the expanded
/// payload as it streams out, even if a cache file is corrupt.
enum MetadataCompression {
    static func transform(_ bytes: Data, operation: FilterOperation) throws -> Data {
        var result = Data()
        let filter = try OutputFilter(operation, using: .lzfse) { chunk in
            guard let chunk else { return }
            guard result.count + chunk.count <= PublisherHTTPClient.metadataLimit else {
                throw PublisherHTTPClient.HTTPError.responseTooLarge
            }
            result.append(chunk)
        }
        try filter.write(bytes)
        try filter.finalize()
        return result
    }
}

actor PublisherResponseCache {
    static let shared = PublisherResponseCache()

    private var inFlight: [String: Task<Data, Error>] = [:]
    private let directory: URL?
    private static let diskLimit = PublisherHTTPClient.metadataLimit
    private var bytesUntilSweep = 0
    private var nextSweep = Date.distantPast
    private var pendingSweep: URL?

    init(directory: URL? = nil) {
        self.directory = directory ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Upkeep/PublisherResponses", isDirectory: true)
    }

    func data(
        for key: String,
        maximumAge: TimeInterval,
        fetch: @escaping @Sendable () async throws -> Data
    ) async throws -> Data {
        try await revalidatedData(for: key, maximumAge: maximumAge, readsExpired: false) { _ in
            .updated(try await fetch())
        }
    }

    enum Refresh: Sendable {
        case updated(Data)
        case notModified
    }

    /// Expired data can supply a validator. It is never a fallback for a failed request.
    func revalidatedData(
        for key: String,
        maximumAge: TimeInterval,
        readsExpired: Bool = true,
        refresh: @escaping @Sendable (Data?) async throws -> Refresh
    ) async throws -> Data {
        let filename = Self.filename(for: key)
        if let task = inFlight[filename] {
            return try await task.value
        }
        let url = directory?.appendingPathComponent(filename)
        // Requests for the same feed share the disk read and decompression too.
        let task = Task<Data, Error> {
            let cached = await Self.cachedData(at: url, maximumAge: maximumAge, readsExpired: readsExpired)
            if let cached, cached.fresh { return cached.data }
            switch try await refresh(cached?.data) {
            case .updated(let data):
                if let url { await self.store(data, at: url) }
                return data
            case .notModified:
                guard let cached else { throw PublisherHTTPClient.HTTPError.invalidResponse }
                // Keep the validated body without rewriting the entire file.
                try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: cached.url.path)
                if Date() >= nextSweep { trimCache(keeping: cached.url) }
                return cached.data
            }
        }
        inFlight[filename] = task
        defer {
            inFlight[filename] = nil
            if inFlight.isEmpty, let pendingSweep { trimCache(keeping: pendingSweep) }
        }
        return try await task.value
    }

    @concurrent
    private static func cachedData(at url: URL?, maximumAge: TimeInterval, readsExpired: Bool) async
        -> (url: URL, data: Data, fresh: Bool)? {
        guard let url else { return nil }
        // Keep small responses and existing plain cache files on the fast path.
        let manager = FileManager.default
        let plain = try? manager.attributesOfItem(atPath: url.path)
        let file = plain == nil ? url.appendingPathExtension("lzfse") : url
        guard let attributes = plain ?? (try? manager.attributesOfItem(atPath: file.path)),
              let modifiedAt = attributes[.modificationDate] as? Date,
              let size = attributes[.size] as? NSNumber,
              attributes[.type] as? FileAttributeType == .typeRegular,
              size.intValue <= PublisherHTTPClient.metadataLimit else { return nil }
        let age = Date().timeIntervalSince(modifiedAt)
        let fresh = age >= 0 && age <= maximumAge
        guard fresh || readsExpired, let bytes = try? Data(contentsOf: file, options: .mappedIfSafe) else { return nil }
        if plain != nil { return (file, bytes, fresh) }
        guard let data = try? MetadataCompression.transform(bytes, operation: .decompress) else { return nil }
        return (file, data, fresh)
    }

    // Do not hold up unrelated cache hits while encoding large publisher feeds.
    @concurrent
    private static func compressed(_ data: Data) async -> Data? {
        guard let encoded = try? MetadataCompression.transform(data, operation: .compress),
              encoded.count <= data.count - data.count / 10 else { return nil }
        return encoded
    }

    private func store(_ data: Data, at url: URL) async {
        guard data.count <= PublisherHTTPClient.metadataLimit else { return }
        let encoded = data.count >= 64 * 1_024 ? await Self.compressed(data) : nil
        let compressedURL = url.appendingPathExtension("lzfse")
        let file = encoded == nil ? url : compressedURL
        let bytes = encoded ?? data
        do {
            let folder = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            guard try folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else { return }
            // Most publishers return the same feed even after its freshness window.
            if !(await Self.touchIfUnchanged(file, bytes: bytes)) {
                try bytes.write(to: file, options: .atomic)
                bytesUntilSweep -= max(1, (bytes.count + 4_095) / 4_096) * 4_096
            }
            // Only retire the other representation once the new write succeeded.
            _ = unlink((encoded == nil ? compressedURL : url).path)
            if bytesUntilSweep <= 0 || Date() >= nextSweep {
                trimCache(keeping: file)
            }
        } catch {
            // Cache writes are an optimization. Request failures still reach the scanner.
        }
    }

    @concurrent
    private static func touchIfUnchanged(_ file: URL, bytes: Data) async -> Bool {
        let descriptor = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return false }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_nlink == 1, info.st_size == bytes.count else { return false }
        // Bound the comparison buffer even for large, incompressible responses.
        var offset = bytes.startIndex
        while offset < bytes.endIndex {
            guard let chunk = try? handle.read(upToCount: min(65_536, bytes.endIndex - offset)),
                  !chunk.isEmpty, bytes[offset..<(offset + chunk.count)] == chunk else { return false }
            offset += chunk.count
        }
        return futimes(descriptor, nil) == 0
    }

    /// Check on the first write, then daily or when writes could exhaust the budget.
    /// Keep expired validators for a week, longer than the longest freshness window.
    private func trimCache(keeping current: URL) {
        let now = Date()
        let day: TimeInterval = 86_400
        pendingSweep = nil
        nextSweep = now.addingTimeInterval(day)
        bytesUntilSweep = Self.diskLimit / 4
        let folder = current.deletingLastPathComponent()
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey, .fileSizeKey, .fileAllocatedSizeKey]
        guard (try? folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
              let files = try? FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles
              ) else { return }

        var total = 0
        var candidates: [(url: URL, date: Date, size: Int)] = []
        for file in files {
            let name = file.lastPathComponent
            guard name.wholeMatch(of: /[0-9a-f]{64}\.json(?:\.lzfse)?/) != nil,
                  let values = try? file.resourceValues(forKeys: keys),
                  values.isRegularFile == true, values.isSymbolicLink == false,
                  let date = values.contentModificationDate, let length = values.fileSize else { continue }
            let size = max(length, values.fileAllocatedSize ?? 0)
            total += size
            let key = name.hasSuffix(".lzfse") ? String(name.dropLast(6)) : name
            if name != current.lastPathComponent, inFlight[key] == nil {
                candidates.append((file, date, size))
            }
        }

        // Leave room after an overflow so a burst of small writes won't rescan every time.
        let target = total > Self.diskLimit ? Self.diskLimit * 3 / 4 : Self.diskLimit
        if total > target { candidates.sort { $0.date < $1.date } }
        for file in candidates {
            guard total > target || now.timeIntervalSince(file.date) > 7 * day else { continue }
            if unlink(file.url.path) == 0 { total -= file.size }
        }
        if total > Self.diskLimit, inFlight.count > 1 {
            // Retry once when other responses no longer need their validators.
            pendingSweep = current
        }
        bytesUntilSweep = max(0, Self.diskLimit - total)
    }

    private static func filename(for key: String) -> String {
        let digits = Array("0123456789abcdef".utf8)
        var hex: [UInt8] = []
        hex.reserveCapacity(64)
        for byte in SHA256.hash(data: Data(key.utf8)) {
            hex.append(digits[Int(byte >> 4)])
            hex.append(digits[Int(byte & 15)])
        }
        return String(decoding: hex, as: UTF8.self) + ".json"
    }
}

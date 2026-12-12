import CryptoKit
import Foundation

struct LocalModelClient: Sendable {
    static let huggingFaceCLIInstallURL = URL(string: "https://huggingface.co/docs/huggingface_hub/en/guides/cli#getting-started")!

    struct Report: Sendable {
        let models: [LocalLLMModel]
        let warnings: [String]
        let failedModelIDs: Set<String>
        let failedRuntimes: Set<LocalModelRuntime>
        var warningRuntimes: [String: Set<LocalModelRuntime>] = [:]

        var scanWarnings: [ScanWarning] {
            warnings.map { ScanWarning(source: .localModels,
                itemNames: warningRuntimes[$0]?.map(\.rawValue) ?? [], message: $0) }
        }

        static let empty = Report(models: [], warnings: [], failedModelIDs: [], failedRuntimes: [])
    }

    func scan() async -> Report {
        await scan(progress: nil)
    }

    func scan(progress: LocalModelScanProgressReporter?) async -> Report {
        await withTaskGroup(of: ModelRuntimeScanResult.self) { group in
            group.addTask { await scanOllama() }
            group.addTask { await scanLMStudio() }
            group.addTask { await scanHuggingFaceCache() }
            var results: [ModelRuntimeScanResult] = []
            for await result in group {
                if let progress { await progress(report(from: [result]), [result.runtime]) }
                results.append(result)
            }
            return report(from: results)
        }
    }

    func scan(runtime: LocalModelRuntime) async -> Report {
        let result: ModelRuntimeScanResult
        switch runtime {
        case .ollama: result = await scanOllama()
        case .lmStudio: result = await scanLMStudio()
        case .huggingFace: result = await scanHuggingFaceCache()
        }
        return report(from: [result])
    }

    private func report(from results: [ModelRuntimeScanResult]) -> Report {
        let models = results.flatMap(\.models).sorted {
            if $0.runtime != $1.runtime { return $0.runtime.rawValue < $1.runtime.rawValue }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        var warningRuntimes: [String: Set<LocalModelRuntime>] = [:]
        for result in results {
            if let warning = result.warning { warningRuntimes[warning, default: []].insert(result.runtime) }
        }
        return Report(
            models: models,
            warnings: results.compactMap(\.warning),
            failedModelIDs: Set(results.flatMap(\.failedModelIDs)),
            failedRuntimes: Set(results.filter(\.runtimeFailed).map(\.runtime)),
            warningRuntimes: warningRuntimes
        )
    }

    func update(_ model: LocalLLMModel) async throws {
        switch model.runtime {
        case .ollama:
            guard let path = model.executablePath else { throw ModelError.runtimeUnavailable("Ollama") }
            try await run(URL(fileURLWithPath: path), ["pull", model.updateReference])
        case .lmStudio:
            guard let path = model.executablePath else { throw ModelError.runtimeUnavailable("LM Studio") }
            try await run(URL(fileURLWithPath: path), ["get", model.updateReference, "--yes"])
        case .huggingFace:
            guard let path = model.executablePath else { throw ModelError.runtimeUnavailable("The Hugging Face CLI (hf)") }
            // Refresh only the files already cached, at the repository's main revision.
            let files = huggingFaceCachedFiles(repository: model.updateReference)
            // With no file arguments, hf downloads the entire repository.
            guard !files.isEmpty, !files.contains(where: { $0.hasPrefix("-") }) else {
                throw ModelError.failed("Could not identify cached files for \(model.name). Upkeep stopped to avoid downloading the entire repository.")
            }
            try await run(URL(fileURLWithPath: path), ["download", model.updateReference] + files)
        }
    }

    /// Ollama removes its own models; LM Studio files and Hugging Face cache
    /// folders go to the Trash so they can be restored.
    func uninstall(_ model: LocalLLMModel) async throws {
        switch model.runtime {
        case .ollama:
            guard let path = model.executablePath else { throw ModelError.runtimeUnavailable("Ollama") }
            try await run(URL(fileURLWithPath: path), ["rm", model.updateReference])
        case .lmStudio:
            let relative = String(model.id.dropFirst("lmstudio:".count))
            guard let file = Self.modelLocation(relative: relative, roots: lmStudioModelRoots()) else {
                throw ModelError.failed("The model file for \(model.name) could not be found.")
            }
            try FileManager.default.trashItem(at: file, resultingItemURL: nil)
            Self.trashEmptyFolders(from: file.deletingLastPathComponent(), stoppingAtDepth: 2, below: relative)
        case .huggingFace:
            let folder = "models--" + model.updateReference.replacingOccurrences(of: "/", with: "--")
            guard let location = Self.modelLocation(relative: folder, roots: huggingFaceCacheRoots()) else {
                throw ModelError.failed("The cache folder for \(model.name) could not be found.")
            }
            try FileManager.default.trashItem(at: location, resultingItemURL: nil)
        }
    }

    /// The existing item at `relative` inside one of `roots`, refusing paths that escape the root.
    static func modelLocation(relative: String, roots: [URL]) -> URL? {
        guard !relative.isEmpty, !relative.split(separator: "/").contains("..") else { return nil }
        for root in roots {
            let candidate = root.appendingPathComponent(relative).standardizedFileURL
            guard candidate.path.hasPrefix(root.standardizedFileURL.path + "/"),
                  FileManager.default.fileExists(atPath: candidate.path) else { continue }
            return candidate
        }
        return nil
    }

    /// Removes the publisher/repository folders a deleted LM Studio file leaves empty.
    private static func trashEmptyFolders(from folder: URL, stoppingAtDepth depth: Int, below relative: String) {
        var current = folder
        for _ in 0..<min(depth, relative.split(separator: "/").count - 1) {
            let contents = (try? FileManager.default.contentsOfDirectory(atPath: current.path)) ?? ["?"]
            guard contents.allSatisfy({ $0 == ".DS_Store" }) else { return }
            try? FileManager.default.trashItem(at: current, resultingItemURL: nil)
            current = current.deletingLastPathComponent()
        }
    }

    private func scanHuggingFaceCache() async -> ModelRuntimeScanResult {
        let executable = executable(named: "hf", extra: [
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/hf").path
        ]) ?? executable(named: "huggingface-cli", extra: [
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/huggingface-cli").path
        ])
        let entries = huggingFaceCacheEntries(roots: huggingFaceCacheRoots())
        let results = await scanConcurrently(entries) { entry in
            let latest = await huggingFaceMainRevision(entry.repository)
            return (LocalLLMModel(
                id: "huggingface:\(entry.repository)", name: entry.repository, variant: nil,
                runtime: .huggingFace, installedRevision: String(entry.revision.prefix(7)),
                latestRevision: String((latest ?? entry.revision).prefix(7)),
                sizeBytes: entry.sizeBytes, modifiedAt: entry.modifiedAt,
                homepage: URL(string: "https://huggingface.co/\(entry.repository)"),
                executablePath: executable, updateReference: entry.repository,
                isOutdated: latest.map { $0 != entry.revision } ?? false
            ), latest == nil)
        }
        let failedIDs = results.compactMap { $0.1 ? $0.0.id : nil }
        return ModelRuntimeScanResult(
            runtime: .huggingFace,
            models: results.map { $0.0 },
            failedModelIDs: failedIDs,
            runtimeFailed: false,
            warning: failedIDs.isEmpty ? nil : "Hugging Face checks failed for \(failedIDs.count) cached model\(failedIDs.count == 1 ? "" : "s")."
        )
    }

    private func scanOllama() async -> ModelRuntimeScanResult {
        let executable = executable(named: "ollama", extra: [
            "/Applications/Ollama.app/Contents/Resources/ollama",
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/ollama").path
        ])
        var rows = ollamaRowsFromDisk(modelRoots: ollamaModelRoots())
        if rows.isEmpty, let executable {
            let output = await capture(URL(fileURLWithPath: executable), ["list"])
            if output.status == 0 {
                rows = parseOllamaList(String(decoding: output.data, as: UTF8.self))
            } else {
                return ModelRuntimeScanResult(
                    runtime: .ollama, models: [], failedModelIDs: [], runtimeFailed: true,
                    warning: "Ollama inventory failed: \(commandMessage(output))"
                )
            }
        }
        let results = await scanConcurrently(rows) { row in
            let remote = await ollamaManifest(for: row.name)
            let latest = remote?.digest ?? row.digest
            let outdated = remote.map { !digest($0.digest, matches: row.digest) } ?? false
            return (LocalLLMModel(
                id: "ollama:\(row.name)", name: row.name, variant: ollamaTag(row.name),
                runtime: .ollama, installedRevision: shortDigest(row.digest),
                latestRevision: shortDigest(latest), sizeBytes: row.sizeBytes,
                modifiedAt: row.modifiedAt, homepage: ollamaHomepage(row.name),
                executablePath: executable, updateReference: row.name, isOutdated: outdated
            ), remote == nil)
        }
        let failedIDs = results.compactMap { $0.1 ? $0.0.id : nil }
        return ModelRuntimeScanResult(
            runtime: .ollama,
            models: results.map { $0.0 },
            failedModelIDs: failedIDs,
            runtimeFailed: false,
            warning: failedIDs.isEmpty ? nil : "Ollama registry checks failed for \(failedIDs.count) model\(failedIDs.count == 1 ? "" : "s")."
        )
    }

    private struct ModelFile: Sendable {
        let path: String
        let size: Int64?
        let modified: Date?
    }

    private func lmStudioFiles() -> [String: [ModelFile]] {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
        var repositories: [String: [ModelFile]] = [:]
        var seenRelativePaths = Set<String>()
        for root in lmStudioModelRoots() {
            guard let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys)) else { continue }
            let prefixLength = root.path.count + 1
            for case let file as URL in files {
                guard ["gguf", "safetensors", "bin"].contains(file.pathExtension.lowercased()),
                      !file.lastPathComponent.hasPrefix(".") else { continue }
                let relative = String(file.path.dropFirst(prefixLength))
                let parts = relative.split(separator: "/", maxSplits: 2)
                guard parts.count == 3 else { continue }
                let values = try? file.resourceValues(forKeys: keys)
                // Configured storage takes precedence over duplicate files in legacy folders.
                guard values?.isDirectory != true, seenRelativePaths.insert(relative).inserted else { continue }
                let repository = "\(parts[0])/\(parts[1])"
                repositories[repository, default: []].append(ModelFile(path: String(parts[2]),
                    size: values?.fileSize.map(Int64.init), modified: values?.contentModificationDate))
            }
        }
        return repositories
    }

    private func scanLMStudio() async -> ModelRuntimeScanResult {
        let executable = executable(named: "lms", extra: [
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".lmstudio/bin/lms").path
        ])
        let repositories = lmStudioFiles()
        // The remote tree covers every variant, including files in subfolders.
        let batches = await scanConcurrently(repositories) { repository, files in
            let dates = await huggingFaceFileDates(repository, paths: files.map(\.path))
            return files.map { file in
                let remote = dates[file.path]
                let outdated = remote.flatMap { date in file.modified.map { date.timeIntervalSince($0) > 300 } } ?? false
                let filename = (file.path as NSString).lastPathComponent
                let variant = (filename as NSString).deletingPathExtension
                let quantization = lmStudioQuantization(variant)
                return (LocalLLMModel(
                    id: "lmstudio:\(repository)/\(file.path)", name: repository, variant: variant,
                    runtime: .lmStudio, installedRevision: revisionDate(file.modified),
                    latestRevision: revisionDate(remote ?? file.modified),
                    sizeBytes: file.size, modifiedAt: file.modified,
                    homepage: URL(string: "https://huggingface.co/\(repository)"),
                    executablePath: executable,
                    updateReference: quantization.map { "\(repository)@\($0)" } ?? repository,
                    isOutdated: outdated
                ), remote == nil)
            }
        }
        let results = batches.joined()
        let failedIDs = results.compactMap { $0.1 ? $0.0.id : nil }
        return ModelRuntimeScanResult(
            runtime: .lmStudio,
            models: results.map { $0.0 },
            failedModelIDs: failedIDs,
            runtimeFailed: false,
            warning: failedIDs.isEmpty ? nil : "Hugging Face checks failed for \(failedIDs.count) model file\(failedIDs.count == 1 ? "" : "s")."
        )
    }
}

private struct ModelRuntimeScanResult: Sendable {
    let runtime: LocalModelRuntime
    let models: [LocalLLMModel]
    let failedModelIDs: [String]
    let runtimeFailed: Bool
    let warning: String?
}

private func commandMessage(_ result: (data: Data, status: Int32)) -> String {
    let output = String(data: result.data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
    return output?.isEmpty == false ? output! : "command exited with status \(result.status)"
}

private func ollamaModelRoots() -> [URL] {
    var roots: [URL] = []
    if let custom = ProcessInfo.processInfo.environment["OLLAMA_MODELS"], !custom.isEmpty {
        roots.append(URL(fileURLWithPath: (custom as NSString).expandingTildeInPath, isDirectory: true))
    }
    roots.append(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ollama/models", isDirectory: true))
    return uniqueExistingDirectories(roots)
}

private func lmStudioModelRoots() -> [URL] {
    let home = FileManager.default.homeDirectoryForCurrentUser
    var roots: [URL] = []
    let settings = home.appendingPathComponent(".lmstudio/settings.json")
    if let data = try? Data(contentsOf: settings),
       let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
       let configured = object["downloadsFolder"] as? String, !configured.isEmpty {
        roots.append(URL(fileURLWithPath: (configured as NSString).expandingTildeInPath, isDirectory: true))
    }
    roots += [
        home.appendingPathComponent(".lmstudio/models", isDirectory: true),
        home.appendingPathComponent(".cache/lm-studio/models", isDirectory: true),
        home.appendingPathComponent("Library/Application Support/LM Studio/models", isDirectory: true)
    ]
    return uniqueExistingDirectories(roots)
}

/// huggingface_hub's cache: HF_HUB_CACHE, then HF_HOME/hub, then
/// ~/.cache/huggingface/hub. GUI apps rarely inherit these variables.
func huggingFaceCacheRoots(environment: [String: String] = ProcessInfo.processInfo.environment) -> [URL] {
    func path(_ value: String) -> URL { URL(fileURLWithPath: (value as NSString).expandingTildeInPath, isDirectory: true) }
    var roots: [URL] = []
    if let cache = environment["HF_HUB_CACHE"] ?? environment["HUGGINGFACE_HUB_CACHE"], !cache.isEmpty {
        roots.append(path(cache))
    }
    if let home = environment["HF_HOME"], !home.isEmpty { roots.append(path(home).appendingPathComponent("hub", isDirectory: true)) }
    if let xdg = environment["XDG_CACHE_HOME"], !xdg.isEmpty {
        roots.append(path(xdg).appendingPathComponent("huggingface/hub", isDirectory: true))
    }
    roots.append(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cache/huggingface/hub", isDirectory: true))
    return uniqueExistingDirectories(roots)
}

struct HuggingFaceCacheEntry: Equatable, Sendable {
    let repository: String
    let revision: String
    let sizeBytes: Int64?
    let modifiedAt: Date?
}

/// Model repositories that track `main`. Datasets, spaces, and models
/// downloaded at a pinned revision (no refs/main) are not checked.
func huggingFaceCacheEntries(roots: [URL]) -> [HuggingFaceCacheEntry] {
    let fileManager = FileManager.default
    var seen = Set<String>()
    return roots.flatMap { root -> [HuggingFaceCacheEntry] in
        let folders = (try? fileManager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return folders.compactMap { folder in
            let name = folder.lastPathComponent
            guard name.hasPrefix("models--") else { return nil }
            let parts = name.dropFirst("models--".count).components(separatedBy: "--")
            guard parts.count == 2, parts.allSatisfy({ !$0.isEmpty }) else { return nil }
            let repository = parts.joined(separator: "/")
            let ref = folder.appendingPathComponent("refs/main")
            guard seen.insert(repository).inserted,
                  let revision = (try? String(contentsOf: ref, encoding: .utf8))?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                  revision.count == 40, revision.allSatisfy(\.isHexDigit),
                  fileManager.fileExists(atPath: folder.appendingPathComponent("snapshots/\(revision)").path)
            else { return nil }
            let modified = (try? ref.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            return HuggingFaceCacheEntry(
                repository: repository, revision: revision,
                sizeBytes: directorySize(folder.appendingPathComponent("blobs", isDirectory: true)),
                modifiedAt: modified
            )
        }
    }
}

/// Relative paths in the cached main snapshot, so an update refreshes the same files.
func huggingFaceCachedFiles(repository: String, roots: [URL] = huggingFaceCacheRoots()) -> [String] {
    let folderName = "models--" + repository.replacingOccurrences(of: "/", with: "--")
    for root in roots {
        let folder = root.appendingPathComponent(folderName, isDirectory: true)
        guard let revision = (try? String(contentsOf: folder.appendingPathComponent("refs/main"), encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines) else { continue }
        let snapshot = folder.appendingPathComponent("snapshots/\(revision)", isDirectory: true).standardizedFileURL
        let keys: Set<URLResourceKey> = [.isSymbolicLinkKey, .isRegularFileKey]
        guard let files = FileManager.default.enumerator(at: snapshot, includingPropertiesForKeys: Array(keys)) else { continue }
        var paths: [String] = []
        let prefixLength = snapshot.path.count + 1
        for case let file as URL in files {
            guard let values = try? file.resourceValues(forKeys: keys),
                  values.isSymbolicLink == true || values.isRegularFile == true else { continue }
            paths.append(String(file.path.dropFirst(prefixLength)))
        }
        return paths.sorted()
    }
    return []
}

private func directorySize(_ url: URL) -> Int64? {
    let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey]
    var complete = true
    guard let files = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys),
        errorHandler: { _, _ in complete = false; return false }) else { return nil }
    var total: Int64 = 0
    for case let file as URL in files {
        guard let values = try? file.resourceValues(forKeys: keys) else { return nil }
        guard values.isRegularFile == true else { continue }
        guard let size = values.fileSize, size >= 0, total <= Int64.max - Int64(size) else { return nil }
        total += Int64(size)
    }
    return complete ? total : nil
}

private func huggingFaceMainRevision(_ repository: String) async -> String? {
    guard let encoded = repository.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
          let url = URL(string: "https://huggingface.co/api/models/\(encoded)/revision/main") else { return nil }
    var request = URLRequest(url: url)
    request.timeoutInterval = 20
    request.setValue("Upkeep/1.0", forHTTPHeaderField: "User-Agent")
    struct Revision: Decodable { let sha: String }
    guard let (data, response) = try? await PublisherHTTPClient.data(for: request),
          200..<300 ~= response.statusCode,
          let revision = try? JSONDecoder().decode(Revision.self, from: data),
          revision.sha.count == 40
    else { return nil }
    return revision.sha
}

private func uniqueExistingDirectories(_ urls: [URL]) -> [URL] {
    var seen = Set<String>()
    return urls.filter {
        let path = $0.standardizedFileURL.path
        return seen.insert(path).inserted && FileManager.default.fileExists(atPath: path)
    }
}

struct OllamaRow: Sendable {
    let name: String
    let digest: String
    let sizeBytes: Int64?
    let modifiedAt: Date?
}

private struct OllamaManifest: Sendable { let digest: String }

private struct OllamaDiskManifest: Decodable {
    let layers: [Layer]
    struct Layer: Decodable { let size: Int64? }

    var sizeBytes: Int64? {
        var total: Int64 = 0
        for layer in layers {
            guard let size = layer.size, size >= 0, total <= Int64.max - size else { return nil }
            total += size
        }
        return total
    }
}

func ollamaRowsFromDisk(modelRoots: [URL]) -> [OllamaRow] {
    let keys: [URLResourceKey] = [.isRegularFileKey, .contentModificationDateKey]
    var rowsByName: [String: OllamaRow] = [:]
    for modelRoot in modelRoots {
        let manifests = modelRoot.appendingPathComponent("manifests", isDirectory: true)
        guard let enumerator = FileManager.default.enumerator(at: manifests, includingPropertiesForKeys: keys) else { continue }
        for case let file as URL in enumerator {
            guard let values = try? file.resourceValues(forKeys: Set(keys)), values.isRegularFile == true,
                  let data = try? Data(contentsOf: file) else { continue }
            let relative = file.path.replacingOccurrences(of: manifests.path + "/", with: "")
            let components = relative.split(separator: "/").map(String.init)
            guard components.count >= 4 else { continue }
            let repositoryParts = Array(components.dropFirst().dropLast())
            let repository = repositoryParts.first == "library"
                ? repositoryParts.dropFirst().joined(separator: "/")
                : repositoryParts.joined(separator: "/")
            guard !repository.isEmpty, let tag = components.last else { continue }
            let name = "\(repository):\(tag)"
            let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            let manifest = try? JSONDecoder().decode(OllamaDiskManifest.self, from: data)
            let size = manifest?.sizeBytes
            let row = OllamaRow(
                name: name,
                digest: "sha256:\(hash)",
                sizeBytes: size,
                modifiedAt: values.contentModificationDate
            )
            if (rowsByName[name]?.modifiedAt ?? .distantPast) < (row.modifiedAt ?? .distantPast) {
                rowsByName[name] = row
            }
        }
    }
    return rowsByName.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
}

private func parseOllamaList(_ output: String) -> [OllamaRow] {
    output.split(separator: "\n").dropFirst().compactMap { line in
        let fields = line.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard fields.count >= 2 else { return nil }
        let size = fields.count >= 4 ? byteCount(fields[2], unit: fields[3]) : nil
        return OllamaRow(name: fields[0], digest: fields[1], sizeBytes: size, modifiedAt: nil)
    }
}

private func ollamaManifest(for model: String) async -> OllamaManifest? {
    let parsed = ollamaReference(model)
    guard let url = URL(string: "https://registry.ollama.ai/v2/\(parsed.repository)/manifests/\(parsed.tag)") else { return nil }
    var request = URLRequest(url: url)
    request.timeoutInterval = 20
    request.setValue("application/vnd.docker.distribution.manifest.v2+json, application/vnd.oci.image.manifest.v1+json", forHTTPHeaderField: "Accept")
    guard var (data, response) = try? await PublisherHTTPClient.data(for: request) else { return nil }
    var http = response

    if http.statusCode == 401,
       let challenge = http.value(forHTTPHeaderField: "WWW-Authenticate"),
       let tokenURL = ollamaTokenURL(from: challenge, repository: parsed.repository),
       let (tokenData, tokenResponse) = try? await PublisherHTTPClient.data(for: URLRequest(url: tokenURL)),
       tokenResponse.statusCode == 200,
       let token = (try? JSONDecoder().decode(OllamaToken.self, from: tokenData))?.token {
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        guard let authenticated = try? await PublisherHTTPClient.data(for: request) else { return nil }
        let authenticatedHTTP = authenticated.1
        (data, response) = authenticated
        http = authenticatedHTTP
    }

    guard 200..<300 ~= http.statusCode else { return nil }
    let digest = http.value(forHTTPHeaderField: "Docker-Content-Digest") ?? "sha256:" + SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    return OllamaManifest(digest: digest)
}

private struct OllamaToken: Decodable { let token: String }

func ollamaTokenURL(from challenge: String, repository: String) -> URL? {
    guard challenge.lowercased().hasPrefix("bearer ") else { return nil }
    let parameters = challenge.dropFirst("Bearer ".count).split(separator: ",").reduce(into: [String: String]()) { result, field in
        let pair = field.split(separator: "=", maxSplits: 1).map(String.init)
        guard pair.count == 2 else { return }
        result[pair[0].trimmingCharacters(in: .whitespaces).lowercased()] = pair[1]
            .trimmingCharacters(in: CharacterSet(charactersIn: " \""))
    }
    guard let realm = parameters["realm"], var components = URLComponents(string: realm) else { return nil }
    var queryItems = components.queryItems ?? []
    if let service = parameters["service"] {
        queryItems.append(URLQueryItem(name: "service", value: service))
    }
    queryItems.append(URLQueryItem(
        name: "scope",
        value: parameters["scope"] ?? "repository:\(repository):pull"
    ))
    components.queryItems = queryItems
    return components.url
}

private func ollamaReference(_ value: String) -> (repository: String, tag: String) {
    var reference = value
    if reference.hasPrefix("registry.ollama.ai/") { reference.removeFirst("registry.ollama.ai/".count) }
    let slash = reference.lastIndex(of: "/")
    let colon = reference.lastIndex(of: ":")
    let hasTag = colon.map { slash == nil || $0 > slash! } ?? false
    let tag = hasTag ? String(reference[reference.index(after: colon!)...]) : "latest"
    let name = hasTag ? String(reference[..<colon!]) : reference
    return (name.contains("/") ? name : "library/\(name)", tag)
}

private func ollamaTag(_ value: String) -> String? {
    let parsed = ollamaReference(value)
    return parsed.tag
}

private func ollamaHomepage(_ value: String) -> URL? {
    let parsed = ollamaReference(value)
    let name = parsed.repository.replacingOccurrences(of: "library/", with: "")
    return URL(string: "https://ollama.com/library/\(name)")
}

private func digest(_ remote: String, matches local: String) -> Bool {
    let remoteValue = remote.replacingOccurrences(of: "sha256:", with: "")
    let localValue = local.replacingOccurrences(of: "sha256:", with: "")
    return remoteValue.hasPrefix(localValue) || localValue.hasPrefix(remoteValue)
}

private func shortDigest(_ value: String) -> String {
    String(value.replacingOccurrences(of: "sha256:", with: "").prefix(12))
}

func byteCount(_ value: String, unit: String) -> Int64? {
    guard let number = Double(value) else { return nil }
    let multiplier: Double = switch unit.uppercased() {
    case "KB": 1_000
    case "MB": 1_000_000
    case "GB": 1_000_000_000
    case "TB": 1_000_000_000_000
    default: 1
    }
    let bytes = number * multiplier
    guard bytes.isFinite, bytes >= 0, bytes < Double(Int64.max) else { return nil }
    return Int64(bytes)
}

private func huggingFaceFileDates(_ repository: String, paths: [String]) async -> [String: Date] {
    guard let encoded = repository.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
          var components = URLComponents(string: "https://huggingface.co/api/models/\(encoded)/tree/main") else { return [:] }
    components.queryItems = [
        URLQueryItem(name: "recursive", value: "true"),
        URLQueryItem(name: "expand", value: "true"),
        URLQueryItem(name: "limit", value: "1000")
    ]
    guard let url = components.url else { return [:] }
    var request = URLRequest(url: url)
    request.timeoutInterval = 20
    request.setValue("Upkeep/0.9", forHTTPHeaderField: "User-Agent")
    guard let (data, response) = try? await PublisherHTTPClient.data(for: request),
          200..<300 ~= response.statusCode,
          let entries = try? JSONDecoder().decode([HuggingFaceTreeEntry].self, from: data)
    else { return [:] }
    let fractional = ISO8601DateFormatter()
    fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    let standard = ISO8601DateFormatter()
    var dates: [String: String] = [:]
    let wanted = Set(paths.map { ($0 as NSString).lastPathComponent })
    var byName: [String: String] = [:]
    var ambiguous = Set<String>()
    for entry in entries {
        let name = (entry.path as NSString).lastPathComponent
        guard wanted.contains(name) else { continue }
        if byName.updateValue(entry.path, forKey: name) != nil { ambiguous.insert(name) }
        dates[entry.path] = entry.lastCommit?.date
    }
    var result: [String: Date] = [:]
    for path in paths {
        // LM Studio can flatten nested paths. Only fall back to an unambiguous filename.
        let name = (path as NSString).lastPathComponent
        let fallback = ambiguous.contains(name) ? nil : byName[name]
        guard let value = dates[path] ?? fallback.flatMap({ dates[$0] }) else { continue }
        result[path] = fractional.date(from: value) ?? standard.date(from: value)
    }
    return result
}

private struct HuggingFaceTreeEntry: Decodable {
    let path: String
    let lastCommit: Commit?
    struct Commit: Decodable { let date: String }
}

private func revisionDate(_ value: Date?) -> String {
    guard let value else { return "Unknown" }
    return value.formatted(date: .abbreviated, time: .omitted)
}

private let quantizationPatterns = [#"(?i)(Q\d(?:_[A-Z0-9]+)+)"#, #"(?i)(BF16|F16|F32|FP16|FP32|INT8)"#]
    .compactMap { try? NSRegularExpression(pattern: $0) }

private func lmStudioQuantization(_ filename: String) -> String? {
    let searchRange = NSRange(filename.startIndex..., in: filename)
    for regex in quantizationPatterns {
        guard let match = regex.firstMatch(in: filename, range: searchRange),
              let range = Range(match.range(at: 1), in: filename) else { continue }
        return String(filename[range]).uppercased()
    }
    return nil
}

private func executable(named name: String, extra: [String]) -> String? {
    (extra + ["/opt/homebrew/bin/\(name)", "/usr/local/bin/\(name)", "/usr/bin/\(name)"])
        .first { FileManager.default.isExecutableFile(atPath: $0) }
}

private func capture(_ executable: URL, _ arguments: [String]) async -> (data: Data, status: Int32) {
    do {
        let result = try await CommandRunner.run(executable, arguments, timeout: CommandRunner.deadline(for: arguments), mergeStandardError: true)
        return (result.output, result.status)
    } catch { return (Data(error.localizedDescription.utf8), -1) }
}

private func run(_ executable: URL, _ arguments: [String]) async throws {
    let result = try await CommandRunner.run(executable, arguments, timeout: CommandRunner.deadline(for: arguments), mergeStandardError: true)
    guard result.status == 0 else { throw LocalModelClient.ModelError.failed(String(decoding: result.output, as: UTF8.self)) }
}

extension LocalModelClient {
    enum ModelError: LocalizedError {
        case runtimeUnavailable(String)
        case failed(String)
        var errorDescription: String? {
            switch self {
            case let .runtimeUnavailable(runtime): "\(runtime) is not available."
            case let .failed(message): message.isEmpty ? "The model update failed." : message
            }
        }
    }
}

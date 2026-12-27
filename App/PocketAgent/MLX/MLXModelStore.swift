import CryptoKit
import Foundation
import Observation
import PocketAgentCore
#if !targetEnvironment(simulator)
import HuggingFace
#endif

/// Thrown by the real MLX/Hub implementations on the simulator, where MLX cannot run.
struct MLXUnsupportedOnSimulator: Error {}

/// The model id is not a Hugging Face repo id ("owner/name"), so nothing can be downloaded.
struct MLXModelIDInvalid: Error {}

private struct IncompleteGemmaDownload: Error {}

private struct MLXDownloadInsufficientSpace: Error {
    let requiredBytes: Int64
}

protocol ModelDownloading: Sendable {
    func download(
        _ model: MLXModelInfo, to base: URL, freeBytes: Int64, progress: @escaping @Sendable (Double) -> Void
    ) async throws
    func isDownloaded(_ model: MLXModelInfo, at base: URL) -> Bool
    func delete(_ model: MLXModelInfo, at base: URL) throws
}

enum ModelDownloadResume {
    enum Digest: Equatable, Sendable {
        case sha256(String)
        case gitBlob(String)
    }

    static func diskSpaceShortfall(
        freeBytes: Int64, modelBytes: Int64, reusedBytes: Int64, pendingBytes: Int64
    ) -> Int64? {
        let bytes = reusedBytes == 0 ? modelBytes : pendingBytes
        let required = DiskSpaceRule.requiredBytes(modelBytes: bytes)
        return freeBytes < required ? required : nil
    }

    static func canReuse(at url: URL, expectedSize: Int64, digest: Digest?) -> Bool {
        guard expectedSize > 0, let digest,
              let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              info.isRegularFile == true, info.isSymbolicLink == false,
              let size = info.fileSize, Int64(size) == expectedSize
        else { return false }

        switch digest {
        case let .sha256(expected):
            return (try? hash(at: url, with: SHA256())) == expected.lowercased()
        case let .gitBlob(expected):
            // Git hashes the object header before the file bytes.
            var hasher = Insecure.SHA1()
            hasher.update(data: Data("blob \(expectedSize)\0".utf8))
            return (try? hash(at: url, with: hasher)) == expected.lowercased()
        }
    }

    private static func hash<H: HashFunction>(at url: URL, with initialHasher: H) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = initialHasher
        while try autoreleasepool(invoking: {
            try Task.checkCancellation()
            guard let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty else { return false }
            hasher.update(data: chunk)
            return true
        }) {}
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// Files live where swift-transformers' `HubApi` put them in earlier builds: `base/models/<repo id>`,
/// so models downloaded before the move to swift-huggingface keep loading without a new download.
struct HubModelDownloader: ModelDownloading {
    static let globs = ["*.safetensors", "*.json", "*.txt", "*.model", "*.tiktoken"]
    /// Extra files of a streaming-MoE set (spike S2, ADR-054). Not part of `globs`:
    /// the existing MLX download must not start fetching 20GB-class expert files.
    static let streamingGlobs = ["*.qpack", "*.bin"]

    // Allow long gaps between incoming data on unstable mobile connections.
    private static let requestTimeout: TimeInterval = 3_600
    // Give multi-GB files up to a day to finish on slow mobile connections.
    private static let resourceTimeout: TimeInterval = 86_400

    static func makeSessionConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = requestTimeout
        configuration.timeoutIntervalForResource = resourceTimeout
        return configuration
    }

    static func directory(of model: MLXModelInfo, at base: URL) -> URL {
        directory(ofRepo: model.id, at: base)
    }

    static func directory(ofRepo id: String, at base: URL) -> URL {
        base.appending(path: "models", directoryHint: .isDirectory)
            .appending(path: id, directoryHint: .isDirectory)
    }

    /// One file of a repo listing, as needed for selection and progress weights.
    struct SnapshotFile: Equatable, Sendable {
        let path: String
        let size: Int64
        let digest: ModelDownloadResume.Digest?

        init(path: String, size: Int64, digest: ModelDownloadResume.Digest? = nil) {
            self.path = path
            self.size = size
            self.digest = digest
        }
    }

    /// The files the snapshot download would have fetched: glob-filtered with
    /// the same fnmatch semantics (flags 0, so "*" also crosses directories).
    static func selectFiles(_ entries: [SnapshotFile], model: MLXModelInfo = MLXModelRegistry.default) -> [SnapshotFile] {
        let modelGlobs = model.id == MLXModelRegistry.gemma4E2B.id ? globs + ["chat_template.jinja"] : globs
        return selectFiles(entries, globs: modelGlobs)
    }

    static func selectFiles(_ entries: [SnapshotFile], globs: [String]) -> [SnapshotFile] {
        entries.filter { entry in
            globs.contains { fnmatch($0, entry.path, 0) == 0 }
        }
    }

    func download(
        _ model: MLXModelInfo, to base: URL, freeBytes: Int64, progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        #if targetEnvironment(simulator)
        throw MLXUnsupportedOnSimulator()
        #else
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        // Models are re-downloadable: keep them out of device backups.
        var excluded = URLResourceValues()
        excluded.isExcludedFromBackup = true
        var baseURL = base
        try? baseURL.setResourceValues(excluded)

        guard let repo = Repo.ID(rawValue: model.id) else { throw MLXModelIDInvalid() }
        // No cache, and no snapshot: the snapshot API of swift-huggingface 0.13.0
        // throws after a successful download when the client has no cache
        // (ADR-052). Fetch the same file set file by file instead.
        let session = URLSession(configuration: Self.makeSessionConfiguration())
        defer { session.finishTasksAndInvalidate() }
        let hub = HubClient(session: session, cache: nil)
        let directory = Self.directory(of: model, at: base)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let entries = try await hub.listFiles(in: repo, kind: .model, revision: model.revision, recursive: true)
        let isGemma = model.id == MLXModelRegistry.gemma4E2B.id
        let files = Self.selectFiles(entries.filter { $0.type == .file }.map { entry in
            let digest: ModelDownloadResume.Digest?
            if let lfs = entry.lfs {
                let oid: String? = lfs.oid
                digest = oid.map(ModelDownloadResume.Digest.sha256)
            } else {
                let oid: String? = entry.oid
                digest = oid.map(ModelDownloadResume.Digest.gitBlob)
            }
            return SnapshotFile(path: entry.path, size: Int64(entry.effectiveSize ?? 0), digest: digest)
        }, model: model)
        let totalWeight = files.reduce(Int64(0)) { $0 + max($1.size, 1) }
        let aggregate = Progress(totalUnitCount: max(totalWeight, 1))
        var pendingFiles: [SnapshotFile] = []
        var reusedPaths: [String] = []
        for file in files {
            try Task.checkCancellation()
            if isGemma && ModelDownloadResume.canReuse(
                at: directory.appending(path: file.path), expectedSize: file.size, digest: file.digest
            ) {
                reusedPaths.append(file.path)
                aggregate.completedUnitCount += file.size
            } else {
                pendingFiles.append(file)
            }
        }
        try Task.checkCancellation()
        if isGemma {
            let knownPendingBytes = pendingFiles.reduce(Int64(0)) { $0 + max(0, $1.size) }
            let reusedBytes = aggregate.completedUnitCount
            let pendingBytes = pendingFiles.allSatisfy { $0.size > 0 }
                ? knownPendingBytes : max(knownPendingBytes, model.approxBytes - reusedBytes)
            if let required = ModelDownloadResume.diskSpaceShortfall(
                freeBytes: freeBytes, modelBytes: model.approxBytes,
                reusedBytes: reusedBytes, pendingBytes: pendingBytes
            ) {
                throw MLXDownloadInsufficientSpace(requiredBytes: required)
            }
        }
        progress(aggregate.fractionCompleted)
        // Sampled like the snapshot download did: Progress is thread-safe to read.
        let sampler = Task {
            while !Task.isCancelled {
                progress(aggregate.fractionCompleted)
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        defer { sampler.cancel() }
        for file in pendingFiles {
            try Task.checkCancellation()
            let destination = directory.appending(path: file.path)
            try FileManager.default.createDirectory(
                at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            let child = Progress(
                totalUnitCount: max(file.size, 1), parent: aggregate, pendingUnitCount: max(file.size, 1))
            _ = try await hub.downloadFile(
                at: file.path, from: repo, to: destination,
                kind: .model, revision: model.revision, progress: child)
        }
        if isGemma {
            try Task.checkCancellation()
            guard try Self.validateGemmaDownload(at: directory, reusedPaths: reusedPaths) else {
                throw IncompleteGemmaDownload()
            }
        }
        progress(1)
        #endif
    }

    static func validateGemmaDownload(at directory: URL, reusedPaths: [String]) throws -> Bool {
        guard !isGemmaComplete(at: directory) else { return true }
        for path in reusedPaths {
            let file = directory.appending(path: path)
            let valid = path == "chat_template.jinja"
                ? ModelFileValidator.hasChatTemplate(at: file)
                : ModelFileValidator.isStructurallyValid(at: file, in: directory)
            if !valid {
                do {
                    try FileManager.default.removeItem(at: file)
                } catch CocoaError.fileNoSuchFile {
                    // Already gone.
                }
            }
        }
        return false
    }

    private static func isGemmaComplete(at directory: URL) -> Bool {
        ModelFileValidator.hasChatTemplate(at: directory.appending(path: "chat_template.jinja"))
            && ModelFileValidator.hasLoadableGemmaKeyLayout(at: directory)
            && ModelFileValidator.isComplete(at: directory)
    }

    func isDownloaded(_ model: MLXModelInfo, at base: URL) -> Bool {
        let directory = Self.directory(of: model, at: base)
        return model.id == MLXModelRegistry.gemma4E2B.id
            ? Self.isGemmaComplete(at: directory) : ModelFileValidator.isComplete(at: directory)
    }

    func delete(_ model: MLXModelInfo, at base: URL) throws {
        do {
            try FileManager.default.removeItem(at: Self.directory(of: model, at: base))
        } catch CocoaError.fileNoSuchFile {
            // Already gone.
        }
    }
}

/// Download / delete state of the MLX models (FR: user-initiated download only).
@MainActor
@Observable
final class MLXModelStore {
    enum Status: Equatable {
        case notDownloaded
        case downloading(Double)
        case downloaded
        case interrupted(String)
        case failed(String)
    }

    enum StartResult: Equatable {
        case started
        case refusedDiskSpace(requiredBytes: Int64)
        /// Expensive (cellular) network: the caller confirms, then calls again with `confirmed: true`.
        case needsConfirmation
        /// Only one download at a time.
        case busy
    }

    static let selectedModelKey = "pocketagent.mlxModel"
    static let downloadFailedText = "モデルをダウンロードできませんでした。通信状態を確認して、もう一度お試しください。"
    static let gemmaDownloadFailedText = "モデルをダウンロードできませんでした。再試行時に取得済みのファイルがあれば、再利用して続きから進みます。Wi-Fi の利用をおすすめします。"
    static let deleteFailedText = "モデルを削除できませんでした。"

    /// Pure derivation from `URL.applicationSupportDirectory`; touches no actor state, so
    /// nonisolated code (LlamaCppPlamoEngine.defaultModelURL, ADR-051) may read it directly.
    nonisolated static var baseDirectory: URL {
        URL.applicationSupportDirectory.appending(path: "Models", directoryHint: .isDirectory)
    }

    let baseDirectory: URL

    var selected: MLXModelInfo {
        didSet { defaults.set(selected.id, forKey: Self.selectedModelKey) }
    }

    private var statuses: [String: Status] = [:]
    @ObservationIgnored private let downloader: any ModelDownloading
    @ObservationIgnored private let defaults: UserDefaults
    /// Kept until the task really ends, even after cancel (Hub may still be writing).
    @ObservationIgnored private var activeTask: Task<Void, Never>?
    /// Model whose status the running download owns; nil once cancelled.
    @ObservationIgnored private var activeModelID: String?
    /// Unlike activeModelID, remains set while a cancelled download can still write.
    @ObservationIgnored private var writingModelID: String?
    @ObservationIgnored private var deleteAfterDownload = false
    @ObservationIgnored private var activeToken: UUID?
    /// Shared with the PLaMo and big-mode stores: one download at a time across them (ADR-055).
    @ObservationIgnored private let gate: ModelDownloadGate
    @ObservationIgnored private let keepAwake: DownloadKeepAwake

    init(
        downloader: any ModelDownloading = HubModelDownloader(),
        baseDirectory: URL = MLXModelStore.baseDirectory,
        defaults: UserDefaults = .standard,
        gate: ModelDownloadGate = .shared,
        keepAwake: DownloadKeepAwake = .shared
    ) {
        self.downloader = downloader
        self.baseDirectory = baseDirectory
        self.defaults = defaults
        self.gate = gate
        self.keepAwake = keepAwake
        let selectedID = defaults.string(forKey: Self.selectedModelKey)
        selected = MLXModelRegistry.selectable.first { $0.id == selectedID } ?? MLXModelRegistry.default
        refresh()
    }

    func status(of model: MLXModelInfo) -> Status {
        statuses[model.id] ?? .notDownloaded
    }

    /// Re-reads the files on disk for models offered in the main app.
    func refresh() {
        for model in MLXModelRegistry.selectable { refresh(model) }
    }

    func refresh(_ model: MLXModelInfo) {
        guard model.id != writingModelID else { return }
        if model.id == MLXModelRegistry.gemma4E2B.id { removeSupersededGemma() }
        if downloader.isDownloaded(model, at: baseDirectory) {
            statuses[model.id] = .downloaded
        } else if case .interrupted = status(of: model) {
            return
        } else {
            statuses[model.id] = .notDownloaded
        }
    }

    /// Frees about 2.6 GB left by builds that used the former Gemma source (ADR-062).
    /// Best effort: a missing directory is the normal case, and a failure is retried on the next refresh.
    private func removeSupersededGemma() {
        try? FileManager.default.removeItem(
            at: HubModelDownloader.directory(ofRepo: MLXModelRegistry.supersededGemmaID, at: baseDirectory))
    }

    func startDownload(
        _ model: MLXModelInfo, freeBytes: Int64, isExpensiveNetwork: Bool, confirmed: Bool = false
    ) -> StartResult {
        guard activeTask == nil else { return .busy }
        guard !gate.isActive(.big) else { return .busy }
        let directory = HubModelDownloader.directory(of: model, at: baseDirectory)
        let mayResume = model.id == MLXModelRegistry.gemma4E2B.id
            && FileManager.default.fileExists(atPath: directory.path)
        let required = DiskSpaceRule.requiredBytes(modelBytes: model.approxBytes)
        if !mayResume && freeBytes < required {
            return .refusedDiskSpace(requiredBytes: required)
        }
        if isExpensiveNetwork && !confirmed { return .needsConfirmation }

        let token = UUID()
        activeToken = token
        gate.begin(.mlx)
        keepAwake.acquire()
        activeModelID = model.id
        writingModelID = model.id
        statuses[model.id] = .downloading(0)
        let downloader = downloader
        let base = baseDirectory
        // The store lives as long as the app; strong captures keep the code simple.
        activeTask = Task {
            let outcome: Result<Void, any Error>
            do {
                try await downloader.download(model, to: base, freeBytes: freeBytes) { value in
                    Task { @MainActor in self.applyProgress(value, token: token, modelID: model.id) }
                }
                outcome = .success(())
            } catch {
                outcome = .failure(error)
            }
            self.finishDownload(outcome, token: token, model: model)
        }
        return .started
    }

    /// Stops the download. The store stays `.busy` until the cancelled task has ended.
    func cancelDownload() {
        guard activeTask != nil, let modelID = activeModelID else { return }
        activeTask?.cancel()
        activeModelID = nil
        activeToken = nil
        // A cancelled writer may still be changing the files. Do not offer them
        // for inference until finishDownload has revalidated the final directory.
        statuses[modelID] = .notDownloaded
    }

    func delete(_ model: MLXModelInfo) {
        if writingModelID == model.id {
            deleteAfterDownload = true
            cancelDownload()
            statuses[model.id] = .notDownloaded
            // The writer may ignore cancellation. Keep its files until finishDownload runs.
            return
        }
        do {
            try downloader.delete(model, at: baseDirectory)
            statuses[model.id] = .notDownloaded
        } catch {
            statuses[model.id] = .failed(Self.deleteFailedText)
        }
    }

    func isDeletionPending(_ model: MLXModelInfo) -> Bool {
        writingModelID == model.id && deleteAfterDownload
    }

    /// Waits until the current (or cancelled) download task has ended.
    func waitForDownload() async {
        await activeTask?.value
    }

    private func applyProgress(_ value: Double, token: UUID, modelID: String) {
        // Callbacks may arrive out of order: never move backwards.
        guard activeToken == token, case let .downloading(current) = statuses[modelID] else { return }
        statuses[modelID] = .downloading(max(current, min(max(value, 0), 1)))
    }

    private func finishDownload(_ outcome: Result<Void, any Error>, token: UUID, model: MLXModelInfo) {
        // Runs exactly once per started task, on every path (success, failure, cancel, delete).
        defer { keepAwake.release() }
        gate.end(.mlx)
        activeTask = nil
        writingModelID = nil
        if deleteAfterDownload {
            deleteAfterDownload = false
            activeModelID = nil
            activeToken = nil
            delete(model)
            return
        }
        // Cancelled: re-read the disk, the task may have finished some files.
        guard activeToken == token else {
            statuses[model.id] = diskStatus(of: model.id)
            return
        }
        activeModelID = nil
        activeToken = nil
        switch outcome {
        case .success where downloader.isDownloaded(model, at: baseDirectory):
            statuses[model.id] = .downloaded
        case .failure(let error as MLXDownloadInsufficientSpace):
            statuses[model.id] = .failed(
                ModelUnavailableReason.insufficientDiskSpace(requiredBytes: error.requiredBytes).userMessage)
        case .failure(let error) where ModelDownloadInterruption.isResumable(error):
            let message = model.id == MLXModelRegistry.gemma4E2B.id
                ? ModelDownloadInterruption.resumeWithReuseText : ModelDownloadInterruption.resumeText
            statuses[model.id] = .interrupted(message)
        case .success, .failure:
            let message = model.id == MLXModelRegistry.gemma4E2B.id
                ? Self.gemmaDownloadFailedText : Self.downloadFailedText
            statuses[model.id] = .failed(message)
        }
    }

    private func diskStatus(of modelID: String) -> Status {
        guard let model = MLXModelRegistry.model(id: modelID) else { return .notDownloaded }
        return downloader.isDownloaded(model, at: baseDirectory) ? .downloaded : .notDownloaded
    }
}

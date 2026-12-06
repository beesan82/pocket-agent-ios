import Foundation
import Observation
import PocketAgentCore
#if !targetEnvironment(simulator)
import HuggingFace
#endif

/// Fetches the big-mode manifest and its parts into the model directory; the store
/// decides which parts are needed and verifies them.
protocol BigModelDownloading: Sendable {
    /// Writes `moved-store.json` into `directory` and returns its bytes.
    func fetchManifest(for model: BigModel, to directory: URL) async throws -> Data
    /// Writes one part to `directory/entry.path`. `progress` is the part's own fraction.
    func download(
        _ entry: ManifestFileEntry, for model: BigModel, to directory: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws
    func delete(at directory: URL) throws
}

/// Same layout as the MLX and PLaMo models: `base/models/<repo id>`.
struct HubBigModelDownloader: BigModelDownloading {
    init() {}

    static func directory(of model: BigModel, at base: URL) -> URL {
        base.appending(path: "models", directoryHint: .isDirectory)
            .appending(path: model.repoID, directoryHint: .isDirectory)
    }

    func fetchManifest(for model: BigModel, to directory: URL) async throws -> Data {
        #if targetEnvironment(simulator)
        throw MLXUnsupportedOnSimulator()
        #else
        guard let repo = Repo.ID(rawValue: model.repoID) else { throw MLXModelIDInvalid() }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appending(path: BigModelStore.manifestFileName)
        // A file left by an earlier attempt would block the move into place (ADR-052).
        try? FileManager.default.removeItem(at: destination)
        // No cache, and no snapshot: the snapshot API of swift-huggingface 0.13.0
        // throws after a successful download when the client has no cache (ADR-052).
        let hub = HubClient(cache: nil)
        _ = try await hub.downloadFile(
            at: BigModelStore.manifestFileName, from: repo, to: destination,
            kind: .model, revision: model.revision, progress: Progress(totalUnitCount: 1))
        return try Data(contentsOf: destination)
        #endif
    }

    func download(
        _ entry: ManifestFileEntry, for model: BigModel, to directory: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        #if targetEnvironment(simulator)
        throw MLXUnsupportedOnSimulator()
        #else
        guard let repo = Repo.ID(rawValue: model.repoID) else { throw MLXModelIDInvalid() }
        let destination = directory.appending(path: entry.path)
        try FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        let hub = HubClient(cache: nil)
        let fileProgress = Progress(totalUnitCount: max(entry.size, 1))
        // Sampled like the MLX download: Progress is thread-safe to read.
        let sampler = Task {
            while !Task.isCancelled {
                progress(fileProgress.fractionCompleted)
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        defer { sampler.cancel() }
        _ = try await hub.downloadFile(
            at: entry.path, from: repo, to: destination,
            kind: .model, revision: model.revision, progress: fileProgress)
        progress(1)
        #endif
    }

    func delete(at directory: URL) throws {
        do {
            try FileManager.default.removeItem(at: directory)
        } catch CocoaError.fileNoSuchFile {
            // Already gone.
        }
    }
}

/// The downloaded parts did not match the manifest (size or SHA-256).
struct BigModelVerificationFailed: Error {}

/// A manifest path that points outside the model directory.
struct BigModelPathOutsideDirectory: Error {}

/// Download / delete state of the big-mode model set (ADR-055), with the same rules
/// as `PlamoModelStore` (user-initiated download only, 1.5x free space, cellular
/// confirmation, one download at a time — across MLX, PLaMo and big mode via the gate).
/// Every part is checked against the manifest's size and SHA-256 before the set is
/// marked usable; later launches trust the marker and the file sizes only.
@MainActor
@Observable
final class BigModelStore {
    enum Status: Equatable {
        case notDownloaded
        case downloading(Double)
        /// All parts are on disk; their SHA-256 is being checked.
        case verifying
        case downloaded
        case failed(String)
    }

    enum StartResult: Equatable {
        case started
        case refusedDiskSpace(requiredBytes: Int64)
        /// Expensive (cellular) network: the caller confirms, then calls again with `confirmed: true`.
        case needsConfirmation
        /// Only one download at a time (this store, or the MLX / PLaMo store).
        case busy
    }

    static let downloadFailedText = "モデルをダウンロードできませんでした。通信状態を確認して、もう一度お試しください。"
    static let deleteFailedText = "モデルを削除できませんでした。"
    /// Plain constants: the Hub downloader (nonisolated) reads the manifest name too.
    nonisolated static let manifestFileName = "moved-store.json"
    /// Written only after every part has passed the SHA-256 check. Holds the
    /// manifest's SHA-256, so a different manifest on disk is not trusted.
    nonisolated static let verifiedMarkerFileName = ".bigmode-verified"

    let model: BigModel
    let baseDirectory: URL

    private(set) var status: Status = .notDownloaded

    @ObservationIgnored private let downloader: any BigModelDownloading
    @ObservationIgnored private let gate: ModelDownloadGate
    /// Kept until the task really ends, even after cancel (Hub may still be writing).
    @ObservationIgnored private var activeTask: Task<Void, Never>?
    /// Remains true while a cancelled download can still write.
    @ObservationIgnored private var isWriting = false
    @ObservationIgnored private var deleteAfterDownload = false
    /// Owner of `status` for the running download; nil once cancelled.
    @ObservationIgnored private var activeToken: UUID?

    init(
        model: BigModel = .phoneSmall,
        downloader: any BigModelDownloading = HubBigModelDownloader(),
        baseDirectory: URL = MLXModelStore.baseDirectory,
        gate: ModelDownloadGate = .shared
    ) {
        self.model = model
        self.downloader = downloader
        self.baseDirectory = baseDirectory
        self.gate = gate
        refresh()
    }

    var directory: URL {
        HubBigModelDownloader.directory(of: model, at: baseDirectory)
    }

    /// Re-reads the files on disk unless a download (or a cancelled writer) is still running.
    func refresh() {
        guard !isWriting else { return }
        status = diskStatus()
    }

    func startDownload(freeBytes: Int64, isExpensiveNetwork: Bool, confirmed: Bool = false) -> StartResult {
        guard activeTask == nil else { return .busy }
        guard !gate.isActive(.mlx), !gate.isActive(.plamo) else { return .busy }
        guard DiskSpaceRule.canDownload(modelBytes: model.totalBytes, freeBytes: freeBytes) else {
            return .refusedDiskSpace(requiredBytes: DiskSpaceRule.requiredBytes(modelBytes: model.totalBytes))
        }
        if isExpensiveNetwork && !confirmed { return .needsConfirmation }

        let token = UUID()
        activeToken = token
        isWriting = true
        gate.begin(.big)
        status = .downloading(0)
        // The store lives as long as the app; strong captures keep the code simple.
        activeTask = Task {
            let outcome: Result<Void, any Error>
            do {
                try await self.performDownload(token: token)
                outcome = .success(())
            } catch {
                outcome = .failure(error)
            }
            self.finishDownload(outcome, token: token)
        }
        return .started
    }

    /// Stops the download. The store stays `.busy` until the cancelled task has ended.
    func cancelDownload() {
        guard activeTask != nil, activeToken != nil else { return }
        activeTask?.cancel()
        activeToken = nil
        // A cancelled writer may still be changing the files. Do not offer them
        // until finishDownload has revalidated the final directory.
        status = .notDownloaded
    }

    /// Removes the whole model directory, including the engine's derived files (.dmeng/).
    func delete() {
        if isWriting {
            deleteAfterDownload = true
            cancelDownload()
            status = .notDownloaded
            // The writer may ignore cancellation. Keep its files until finishDownload runs.
            return
        }
        do {
            try downloader.delete(at: directory)
            status = .notDownloaded
        } catch {
            status = .failed(Self.deleteFailedText)
        }
    }

    var isDeletionPending: Bool {
        isWriting && deleteAfterDownload
    }

    /// Waits until the current (or cancelled) download task has ended.
    func waitForDownload() async {
        await activeTask?.value
    }

    // MARK: - Download

    private func performDownload(token: UUID) async throws {
        let downloader = downloader
        let model = model
        let directory = directory
        let fileManager = FileManager.default

        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        // Models are re-downloadable: keep them out of device backups.
        var excluded = URLResourceValues()
        excluded.isExcludedFromBackup = true
        var directoryURL = directory
        try? directoryURL.setResourceValues(excluded)
        try Task.checkCancellation()

        let manifestData = try await downloader.fetchManifest(for: model, to: directory)
        let entries = try MovedStoreManifest.entries(from: manifestData, profile: model.profileName)
        // Checked before anything is fetched or removed at these paths.
        guard entries.allSatisfy({ Self.isContained($0.path) }) else { throw BigModelPathOutsideDirectory() }

        let weights = entries.map { max($0.size, 1) }
        let total = Double(max(weights.reduce(0, +), 1))
        var done: Int64 = 0
        for (entry, weight) in zip(entries, weights) {
            try Task.checkCancellation()
            let url = directory.appending(path: entry.path)
            // Retry resumes per file: a part with the published size is kept (its
            // hash is checked below); any other file at that path is fetched again.
            if let size = Self.regularFileSize(at: url) {
                if size == entry.size {
                    done += weight
                    applyProgress(Double(done) / total, token: token)
                    continue
                }
                try fileManager.removeItem(at: url)
            } else {
                // Not a regular file (a link or directory left behind), or nothing at all.
                try? fileManager.removeItem(at: url)
            }
            let before = Double(done)
            try await downloader.download(entry, for: model, to: directory) { value in
                let overall = (before + min(max(value, 0), 1) * Double(weight)) / total
                Task { @MainActor in self.applyProgress(overall, token: token) }
            }
            done += weight
        }

        try Task.checkCancellation()
        if activeToken == token { status = .verifying }
        // Hashing 20 GB must stay off the main actor; one part at a time keeps it cancellable.
        for entry in entries {
            try Task.checkCancellation()
            if await Self.verify(entry, in: directory) != nil { throw BigModelVerificationFailed() }
        }
        try Task.checkCancellation()
        let marker = directory.appending(path: Self.verifiedMarkerFileName)
        try Data(MovedStoreManifest.sha256Hex(of: manifestData).utf8).write(to: marker, options: .atomic)
    }

    /// Runs on the generic executor (nonisolated async), not on the main actor.
    private nonisolated static func verify(
        _ entry: ManifestFileEntry, in directory: URL
    ) async -> ManifestModelVerifier.Problem? {
        ManifestModelVerifier.verify(directory: directory, entries: [entry]).first
    }

    private func applyProgress(_ value: Double, token: UUID) {
        // Callbacks may arrive out of order: never move backwards.
        guard activeToken == token, case let .downloading(current) = status else { return }
        status = .downloading(max(current, min(max(value, 0), 1)))
    }

    private func finishDownload(_ outcome: Result<Void, any Error>, token: UUID) {
        gate.end(.big)
        activeTask = nil
        isWriting = false
        if deleteAfterDownload {
            deleteAfterDownload = false
            activeToken = nil
            delete()
            return
        }
        // Cancelled: re-read the disk, the task may have finished the set.
        guard activeToken == token else {
            status = diskStatus()
            return
        }
        activeToken = nil
        switch outcome {
        case .success where diskStatus() == .downloaded:
            status = .downloaded
        case .success, .failure:
            status = .failed(Self.downloadFailedText)
        }
    }

    // MARK: - Disk check

    /// Usable only with a marker that matches the manifest on disk and every part
    /// of the profile present with its published size. File contents are not hashed.
    private func diskStatus() -> Status {
        let directory = directory
        guard let markerData = try? Data(contentsOf: directory.appending(path: Self.verifiedMarkerFileName)),
              let manifestData = try? Data(contentsOf: directory.appending(path: Self.manifestFileName))
        else { return .notDownloaded }
        let marker = String(decoding: markerData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard marker == MovedStoreManifest.sha256Hex(of: manifestData),
              let entries = try? MovedStoreManifest.entries(from: manifestData, profile: model.profileName),
              entries.allSatisfy({
                  Self.isContained($0.path)
                      && Self.regularFileSize(at: directory.appending(path: $0.path)) == $0.size
              })
        else { return .notDownloaded }
        return .downloaded
    }

    /// Size of a regular file; nil when missing or not a regular file (links are not followed).
    private nonisolated static func regularFileSize(at url: URL) -> Int64? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false)),
              (attributes[.type] as? FileAttributeType) == .typeRegular,
              let size = attributes[.size] as? NSNumber
        else { return nil }
        return size.int64Value
    }

    /// Same rule as ManifestModelVerifier: a manifest must not reach outside the model directory.
    private nonisolated static func isContained(_ path: String) -> Bool {
        !path.hasPrefix("/") && !path.contains("\\")
            && !path.split(separator: "/", omittingEmptySubsequences: false).contains("..")
    }
}

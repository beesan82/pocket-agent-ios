import Foundation
import Observation
#if !targetEnvironment(simulator)
import HuggingFace
#endif

/// One pinned file of the chibi models (upstream js/catalog.mjs at chibi-runtime 2f92f5b, ADR-058).
struct ChibiModelFile: Sendable, Equatable {
    let repoID: String
    let revision: String
    /// Path in the Hugging Face repository.
    let remotePath: String
    /// File name in the local model directory.
    let localName: String
    let size: Int64
    let sha256: String

    var manifestEntry: ManifestFileEntry {
        ManifestFileEntry(path: localName, size: size, sha256: sha256)
    }
}

/// The int4 models and the dictionary, about 10 MB in all. Downloaded, never bundled (ADR-058).
enum ChibiModelPins {
    static let tts = ChibiModelFile(
        repoID: "simulacra-inc/chibi-tts",
        revision: "f1d97065f3bd87586e2af41aef24e9acc8569c95",
        remotePath: "chibi-runtime/chibi-tts-int4.gguf",
        localName: "chibi-tts-int4.gguf",
        size: 3_100_096,
        sha256: "1679d028b8a70e3fe5838b1b96be94ec3f97dd375dfd7122b038b9cdd1004fe2")

    static let yomi = ChibiModelFile(
        repoID: "simulacra-inc/chibi-yomi",
        revision: "d76d99c3c193db5bdd3086cb1723e80fb70749fd",
        remotePath: "chibi-runtime/chibi-yomi-int4.gguf",
        localName: "chibi-yomi-int4.gguf",
        size: 6_764_960,
        sha256: "a3257c28c7c8666c9918bcd59e9865098d94382af58bb515198816bade85a873")

    static let words = ChibiModelFile(
        repoID: "simulacra-inc/chibi-yomi",
        revision: "d76d99c3c193db5bdd3086cb1723e80fb70749fd",
        remotePath: "words.tsv",
        localName: "words.tsv",
        size: 193_974,
        sha256: "81fe65501b38d1428b8b23b721163d4cd80a2add9789f30fa1b66f799c0e5c3e")

    static let files = [tts, yomi, words]

    static var manifest: [ManifestFileEntry] { files.map(\.manifestEntry) }

    static var totalBytes: Int64 { files.reduce(0) { $0 + $1.size } }
}

/// Fetches one pinned file to `destination`.
protocol ChibiFileFetching: Sendable {
    func fetch(_ file: ChibiModelFile, to destination: URL) async throws
}

/// One file at a time from the Hub at its pinned revision, without the Hub cache (ADR-052).
struct HubChibiFetcher: ChibiFileFetching {
    func fetch(_ file: ChibiModelFile, to destination: URL) async throws {
        #if targetEnvironment(simulator)
        throw MLXUnsupportedOnSimulator()
        #else
        guard let repo = Repo.ID(rawValue: file.repoID) else { throw MLXModelIDInvalid() }
        let session = URLSession(configuration: HubModelDownloader.makeSessionConfiguration())
        defer { session.finishTasksAndInvalidate() }
        let hub = HubClient(session: session, cache: nil)
        _ = try await hub.downloadFile(
            at: file.remotePath, from: repo, to: destination,
            kind: .model, revision: file.revision, progress: Progress(totalUnitCount: file.size))
        #endif
    }
}

/// Download / delete state of the chibi models, for the validation screen (ADR-057, ADR-058) and
/// the read-aloud of chat and journal (ADR-067).
/// User-initiated only. A file counts only after its size and SHA-256 match the pins.
@MainActor
@Observable
final class ChibiModelStore {
    static let shared = ChibiModelStore()
    static let downloadFailedText = "chibi のモデルをダウンロードできませんでした。通信状態を確認して、もう一度お試しください。"
    static let deleteFailedText = "chibi のモデルファイルを削除できませんでした。"

    nonisolated static var defaultDirectory: URL {
        MLXModelStore.baseDirectory.appending(path: ModelStorage.chibiPath, directoryHint: .isDirectory)
    }

    let directory: URL
    /// Set when every pinned file is present with its pinned size. The hashes are checked
    /// after each download and again before loading (ChibiSpeaker.load).
    private(set) var installedDirectory: URL?
    private(set) var busy = false
    private(set) var message: String?

    /// The model directory when it can be loaded now: complete, and not being downloaded or deleted.
    var readyDirectory: URL? { busy ? nil : installedDirectory }

    @ObservationIgnored private let fetcher: any ChibiFileFetching
    @ObservationIgnored private var operation: Task<Void, Never>?

    init(directory: URL = ChibiModelStore.defaultDirectory, fetcher: any ChibiFileFetching = HubChibiFetcher()) {
        self.directory = directory
        self.fetcher = fetcher
        refresh()
    }

    func refresh() {
        guard !busy else { return }
        installedDirectory = Self.hasPinnedSizes(in: directory) ? directory : nil
    }

    func startDownload() {
        guard !busy else { return }
        refresh()
        guard installedDirectory == nil else { return }
        guard (DeviceProbes.freeDiskBytes() ?? 0) >= ChibiModelPins.totalBytes else {
            message = "chibi のモデルの保存に必要な空き容量がありません。"
            return
        }
        busy = true
        message = nil
        let directory = directory
        let fetcher = fetcher
        operation = Task {
            do {
                try await Self.install(into: directory, fetcher: fetcher)
            } catch {
                if !Task.isCancelled { message = Self.downloadFailedText }
            }
            finishOperation()
        }
    }

    func cancelDownload() {
        operation?.cancel()
    }

    /// Waits until the running download (or a cancelled one) has ended.
    func waitForDownload() async {
        await operation?.value
    }

    func delete(after releaseModels: @MainActor () async -> Void) async {
        guard !busy else { return }
        busy = true
        message = nil
        defer { finishOperation() }
        await releaseModels()
        do {
            try FileManager.default.removeItem(at: directory)
        } catch CocoaError.fileNoSuchFile {
            // Already gone.
        } catch {
            message = Self.deleteFailedText
        }
    }

    private func finishOperation() {
        operation = nil
        busy = false
        refresh()
    }

    /// Fetches the files that do not verify yet, then verifies the whole set. Files that fail are
    /// removed, so the next attempt fetches them again.
    nonisolated static func install(into directory: URL, fetcher: any ChibiFileFetching) async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // Models are re-downloadable: keep them out of device backups.
        var excluded = URLResourceValues()
        excluded.isExcludedFromBackup = true
        var folder = directory
        try? folder.setResourceValues(excluded)

        for file in ChibiModelPins.files {
            try Task.checkCancellation()
            if ManifestModelVerifier.verify(directory: directory, entries: [file.manifestEntry]).isEmpty { continue }
            let destination = directory.appending(path: file.localName)
            try? FileManager.default.removeItem(at: destination)
            try await fetcher.fetch(file, to: destination)
        }
        try Task.checkCancellation()
        let problems = ManifestModelVerifier.verify(directory: directory, entries: ChibiModelPins.manifest)
        guard problems.isEmpty else {
            for problem in problems {
                try? FileManager.default.removeItem(at: directory.appending(path: path(of: problem)))
            }
            throw ChibiError.modelFilesInvalid
        }
    }

    nonisolated static func hasPinnedSizes(in directory: URL) -> Bool {
        ChibiModelPins.files.allSatisfy { file in
            let path = directory.appending(path: file.localName).path(percentEncoded: false)
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
                  let size = attributes[.size] as? NSNumber
            else { return false }
            return size.int64Value == file.size
        }
    }

    private nonisolated static func path(of problem: ManifestModelVerifier.Problem) -> String {
        switch problem {
        case let .missing(path), let .sizeMismatch(path, _, _), let .hashMismatch(path): path
        }
    }
}

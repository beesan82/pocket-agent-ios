import Foundation
import PocketAgentCore
import Testing
@testable import PocketAgent

/// One-shot gate that ignores task cancellation (imitates a Hub/MLX call that keeps running).
final class TestGate: @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let resumeNow = lock.withLock { () -> Bool in
                if isOpen { return true }
                waiters.append(continuation)
                return false
            }
            if resumeNow { continuation.resume() }
        }
    }

    func open() {
        let pending = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            isOpen = true
            defer { waiters = [] }
            return waiters
        }
        for waiter in pending { waiter.resume() }
    }
}

/// Scripted downloader: reports `steps`, then waits for `release()` (or cancellation).
final class FakeDownloader: ModelDownloading, @unchecked Sendable {
    enum FakeError: Error { case failed }

    private let lock = NSLock()
    private var downloaded: Set<String>
    private let steps: [Double]
    private let failure: (any Error)?
    private let firstAttemptFailure: (any Error)?
    private let ignoresCancellation: Bool
    private let hold = TestGate()
    private let gate: AsyncStream<Void>
    private let gateContinuation: AsyncStream<Void>.Continuation
    private var _downloadCalls = 0

    init(
        downloaded: Set<String> = [], steps: [Double] = [0.5],
        ignoresCancellation: Bool = false, failure: (any Error)? = nil,
        firstAttemptFailure: (any Error)? = nil
    ) {
        self.downloaded = downloaded
        self.steps = steps
        self.failure = failure
        self.firstAttemptFailure = firstAttemptFailure
        self.ignoresCancellation = ignoresCancellation
        (gate, gateContinuation) = AsyncStream<Void>.makeStream()
    }

    var downloadCalls: Int { lock.withLock { _downloadCalls } }

    func release() {
        gateContinuation.yield()
        hold.open()
    }

    func download(
        _ model: MLXModelInfo, to _: URL, freeBytes _: Int64, progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        let attempt = lock.withLock {
            _downloadCalls += 1
            return _downloadCalls
        }
        for step in steps { progress(step) }
        if ignoresCancellation {
            await hold.wait()
        } else {
            for await _ in gate { break }
        }
        try Task.checkCancellation()
        if attempt == 1, let firstAttemptFailure { throw firstAttemptFailure }
        if let failure { throw failure }
        _ = lock.withLock { downloaded.insert(model.id) }
    }

    func isDownloaded(_ model: MLXModelInfo, at _: URL) -> Bool {
        lock.withLock { downloaded.contains(model.id) }
    }

    func delete(_ model: MLXModelInfo, at _: URL) throws {
        _ = lock.withLock { downloaded.remove(model.id) }
    }
}

/// Real local writes continue after cancellation, as a snapshot writer can do.
private final class DelayedFileDownloader: ModelDownloading, @unchecked Sendable {
    let started = TestGate()
    let release = TestGate()
    private let hub = HubModelDownloader()

    func download(
        _ model: MLXModelInfo, to base: URL, freeBytes _: Int64, progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        let directory = HubModelDownloader.directory(of: model, at: base)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("in progress".utf8).write(to: directory.appending(path: "writer.tmp"))
        started.open()
        await release.wait()
        // Intentionally ignores cancellation, and can recreate a prematurely deleted directory.
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("late write".utf8).write(to: directory.appending(path: "writer.tmp"))
    }

    func isDownloaded(_ model: MLXModelInfo, at base: URL) -> Bool {
        hub.isDownloaded(model, at: base)
    }

    func delete(_ model: MLXModelInfo, at base: URL) throws {
        try hub.delete(model, at: base)
    }
}

@MainActor
struct MLXModelStoreTests {
    private let model = MLXModelRegistry.default
    private let plenty: Int64 = 10_000_000_000

    private func makeDefaults() -> UserDefaults {
        let name = "MLXModelStoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    private func makeStore(
        _ downloader: FakeDownloader, defaults: UserDefaults? = nil, keepAwake: DownloadKeepAwake? = nil
    ) -> MLXModelStore {
        MLXModelStore(
            downloader: downloader,
            baseDirectory: FileManager.default.temporaryDirectory.appending(path: "MLXModelStoreTests"),
            defaults: defaults ?? makeDefaults(),
            keepAwake: keepAwake ?? DownloadKeepAwake(
                setIdleTimerDisabled: { _ in }, beginBackgroundTask: { _ in .invalid }, endBackgroundTask: { _ in }))
    }

    @Test func registryDefaultIsQwen25() {
        #expect(MLXModelRegistry.default.id == "mlx-community/Qwen2.5-1.5B-Instruct-4bit")
        #expect(MLXModelRegistry.default.revision == "main")
        #expect(MLXModelRegistry.all.map(\.id).contains("mlx-community/Qwen3-1.7B-4bit"))
        #expect(MLXModelRegistry.qwen3_1_7B.notes.contains("候補のみ"))
    }

    @Test func registryOffersQwen3_4BInstruct() {
        let model = MLXModelRegistry.qwen3_4B
        #expect(model.id == "mlx-community/Qwen3-4B-Instruct-2507-4bit")
        #expect(model.revision == "main")
        // Hugging Face siblings total (checked 2026-10-28); DiskSpaceRule needs 1.5x of this.
        #expect(model.approxBytes == 2_278_972_236)
        #expect(model.license == "Apache-2.0")
        #expect(MLXModelRegistry.selectable.last == model)
        #expect(MLXModelRegistry.model(id: model.id) == model)
        #expect(MLXModelRegistry.default == MLXModelRegistry.qwen25_1_5B)
    }

    @Test func registryKeepsGemmaInValidationOnly() {
        let model = MLXModelRegistry.gemma4E2B
        #expect(MLXModelRegistry.model(id: model.id) == model)
        // Pinned commit of a personal repository, and the total of the files selected from it (ADR-062).
        #expect(model.id == "jedisct1/gemma-4-E2B-it-txt-mlx-4bit")
        #expect(model.revision == "43f47c8d55a31895bbadb6fe90cd9fa2f1873e4f")
        #expect(model.approxBytes == 2_636_412_921)
        #expect(model.notes.contains("ADR-062"))
        #expect(MLXModelRegistry.model(id: MLXModelRegistry.supersededGemmaID) == nil)
        #expect(!MLXModelRegistry.selectable.contains(model))
    }

    @Test func downloadRefusedWhenDiskTooSmall() {
        let downloader = FakeDownloader()
        let store = makeStore(downloader)

        let result = store.startDownload(model, freeBytes: model.approxBytes, isExpensiveNetwork: false)

        #expect(result == .refusedDiskSpace(requiredBytes: model.approxBytes + model.approxBytes / 2))
        #expect(store.status(of: model) == .notDownloaded)
        #expect(downloader.downloadCalls == 0)
    }

    @Test func expensiveNetworkNeedsConfirmation() async {
        let downloader = FakeDownloader()
        let store = makeStore(downloader)

        let first = store.startDownload(model, freeBytes: plenty, isExpensiveNetwork: true)
        #expect(first == .needsConfirmation)
        #expect(store.status(of: model) == .notDownloaded)

        let second = store.startDownload(model, freeBytes: plenty, isExpensiveNetwork: true, confirmed: true)
        #expect(second == .started)
        store.cancelDownload()
        await store.waitForDownload()
    }

    @Test func downloadProgressAndCompletion() async throws {
        let downloader = FakeDownloader()
        let probe = DownloadKeepAwakeProbe()
        let store = makeStore(downloader, keepAwake: probe.helper)

        #expect(store.startDownload(model, freeBytes: plenty, isExpensiveNetwork: false) == .started)
        #expect(probe.starts == 1)
        #expect(probe.idleTimerChanges == [true])
        #expect(try await waitUntil { store.status(of: model) == .downloading(0.5) })
        // Only one download at a time.
        #expect(store.startDownload(MLXModelRegistry.qwen3_1_7B, freeBytes: plenty, isExpensiveNetwork: false) == .busy)

        downloader.release()
        await store.waitForDownload()

        #expect(store.status(of: model) == .downloaded)
        #expect(downloader.downloadCalls == 1)
        #expect(probe.idleTimerChanges == [true, false])
        #expect(probe.ended.count == 1)
    }

    @Test func downloadFailureShowsFixedText() async {
        let downloader = FakeDownloader(failure: FakeDownloader.FakeError.failed)
        let probe = DownloadKeepAwakeProbe()
        let store = makeStore(downloader, keepAwake: probe.helper)

        _ = store.startDownload(model, freeBytes: plenty, isExpensiveNetwork: false)
        downloader.release()
        await store.waitForDownload()

        #expect(store.status(of: model) == .failed(MLXModelStore.downloadFailedText))
        #expect(probe.starts == 1)
        #expect(probe.idleTimerChanges == [true, false])
        #expect(probe.ended.count == 1)
    }

    @Test func interruptedGemmaDownloadSurvivesRefreshAndCanResume() async {
        let gemma = MLXModelRegistry.gemma4E2B
        let downloader = FakeDownloader(firstAttemptFailure: URLError(.networkConnectionLost))
        let store = makeStore(downloader)

        #expect(store.startDownload(gemma, freeBytes: plenty, isExpensiveNetwork: false) == .started)
        downloader.release()
        await store.waitForDownload()

        let interrupted = MLXModelStore.Status.interrupted(ModelDownloadInterruption.resumeWithReuseText)
        #expect(store.status(of: gemma) == interrupted)
        store.refresh(gemma)
        #expect(store.status(of: gemma) == interrupted)
        #expect(store.startDownload(gemma, freeBytes: plenty, isExpensiveNetwork: false) == .started)
        #expect(store.status(of: gemma) == .downloading(0))
        downloader.release()
        await store.waitForDownload()

        #expect(store.status(of: gemma) == .downloaded)
        #expect(downloader.downloadCalls == 2)
    }

    @Test func gemmaDownloadFailureShowsResumeText() async {
        let gemma = MLXModelRegistry.gemma4E2B
        let downloader = FakeDownloader(failure: FakeDownloader.FakeError.failed)
        let store = makeStore(downloader)

        _ = store.startDownload(gemma, freeBytes: plenty, isExpensiveNetwork: false)
        downloader.release()
        await store.waitForDownload()

        #expect(store.status(of: gemma) == .failed(MLXModelStore.gemmaDownloadFailedText))
    }

    @Test func cancelLeavesNotDownloaded() async throws {
        let downloader = FakeDownloader()
        let store = makeStore(downloader)

        _ = store.startDownload(model, freeBytes: plenty, isExpensiveNetwork: false)
        #expect(try await waitUntil { store.status(of: model) == .downloading(0.5) })
        store.cancelDownload()
        await store.waitForDownload()

        #expect(store.status(of: model) == .notDownloaded)
        #expect(!downloader.isDownloaded(model, at: store.baseDirectory))
        // A new download can start afterwards.
        #expect(store.startDownload(model, freeBytes: plenty, isExpensiveNetwork: false) == .started)
        store.cancelDownload()
    }

    @Test func cancelStaysBusyUntilTaskEnds() async throws {
        let downloader = FakeDownloader(ignoresCancellation: true)
        let probe = DownloadKeepAwakeProbe()
        let store = makeStore(downloader, keepAwake: probe.helper)

        _ = store.startDownload(model, freeBytes: plenty, isExpensiveNetwork: false)
        #expect(try await waitUntil { store.status(of: model) == .downloading(0.5) })
        store.cancelDownload()

        #expect(store.status(of: model) == .notDownloaded)
        // The cancelled task may still write files: no new download until it ends.
        #expect(store.startDownload(model, freeBytes: plenty, isExpensiveNetwork: false) == .busy)

        #expect(probe.starts == 1)
        #expect(probe.idleTimerChanges == [true])
        #expect(probe.ended.isEmpty)
        downloader.release()
        await store.waitForDownload()
        #expect(probe.idleTimerChanges == [true, false])
        #expect(probe.ended.count == 1)
        #expect(store.status(of: model) == .notDownloaded)
        #expect(store.startDownload(model, freeBytes: plenty, isExpensiveNetwork: false) == .started)
        store.cancelDownload()
        await store.waitForDownload()
    }

    @Test func progressNeverGoesBackwards() async throws {
        let downloader = FakeDownloader(steps: [0.6, 0.3])
        let store = makeStore(downloader)

        _ = store.startDownload(model, freeBytes: plenty, isExpensiveNetwork: false)
        #expect(try await waitUntil { store.status(of: model) != .downloading(0) })
        try await Task.sleep(for: .milliseconds(100))

        #expect(store.status(of: model) == .downloading(0.6))
        store.cancelDownload()
        await store.waitForDownload()
    }

    @Test func deleteResetsStatus() {
        let downloader = FakeDownloader(downloaded: [model.id])
        let store = makeStore(downloader)
        #expect(store.status(of: model) == .downloaded)

        store.delete(model)

        #expect(store.status(of: model) == .notDownloaded)
        #expect(!downloader.isDownloaded(model, at: store.baseDirectory))
    }

    @Test(arguments: [false, true])
    func deleteWaitsForWriterAndRemovesLateWrites(cancelFirst: Bool) async {
        let base = FileManager.default.temporaryDirectory.appending(path: "HubRace-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: base) }
        let downloader = DelayedFileDownloader()
        let store = MLXModelStore(downloader: downloader, baseDirectory: base, defaults: makeDefaults())
        let directory = HubModelDownloader.directory(of: model, at: base)

        #expect(store.startDownload(model, freeBytes: plenty, isExpensiveNetwork: false) == .started)
        await downloader.started.wait()
        if cancelFirst { store.cancelDownload() }
        store.delete(model)

        #expect(FileManager.default.fileExists(atPath: directory.appending(path: "writer.tmp").path))
        #expect(store.startDownload(model, freeBytes: plenty, isExpensiveNetwork: false) == .busy)
        downloader.release.open()
        await store.waitForDownload()

        #expect(!FileManager.default.fileExists(atPath: directory.path))
        #expect(store.status(of: model) == .notDownloaded)
    }

    @Test func selectedModelPersistsAndFallsBack() {
        let defaults = makeDefaults()
        let store = makeStore(FakeDownloader(), defaults: defaults)
        #expect(store.selected == MLXModelRegistry.default)

        store.selected = MLXModelRegistry.qwen3_1_7B
        #expect(defaults.string(forKey: "pocketagent.mlxModel") == MLXModelRegistry.qwen3_1_7B.id)
        #expect(makeStore(FakeDownloader(), defaults: defaults).selected == MLXModelRegistry.qwen3_1_7B)

        defaults.set("someone/unknown-model", forKey: "pocketagent.mlxModel")
        #expect(makeStore(FakeDownloader(), defaults: defaults).selected == MLXModelRegistry.default)
    }

    /// Models downloaded by earlier builds (swift-transformers `HubApi`) must load without re-downloading.
    @Test func downloaderDirectoryLayoutUnchanged() {
        let directory = HubModelDownloader.directory(
            of: MLXModelRegistry.default, at: URL(fileURLWithPath: "/b", isDirectory: true))
        #expect(directory.path(percentEncoded: false) == "/b/models/\(MLXModelRegistry.default.id)/")
        #expect(MLXModelRegistry.default.id == "mlx-community/Qwen2.5-1.5B-Instruct-4bit")
    }

    @Test func hubDownloaderChecksConfigTokenizerAndWeights() throws {
        let base = FileManager.default.temporaryDirectory.appending(path: "HubCheck-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: base) }
        let downloader = HubModelDownloader()
        let directory = base.appending(path: "models").appending(path: model.id)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        try Data("{}".utf8).write(to: directory.appending(path: "config.json"))
        #expect(!downloader.isDownloaded(model, at: base))
        try Data().write(to: directory.appending(path: "model.safetensors"))
        #expect(!downloader.isDownloaded(model, at: base))
        try tinyWeights().write(to: directory.appending(path: "model.safetensors"))
        #expect(!downloader.isDownloaded(model, at: base))
        try Data(validTokenizer.utf8).write(to: directory.appending(path: "tokenizer.json"))
        try Data(validTokenizerConfig.utf8).write(to: directory.appending(path: "tokenizer_config.json"))
        #expect(downloader.isDownloaded(model, at: base))

        try downloader.delete(model, at: base)
        #expect(!downloader.isDownloaded(model, at: base))
        // Deleting again is not an error.
        try downloader.delete(model, at: base)
    }

    @Test(arguments: ["", "{", "[]", "null"])
    func hubDownloaderRejectsInvalidConfig(json: String) throws {
        try withValidModel { base, directory in
            try Data(json.utf8).write(to: directory.appending(path: "config.json"))
            #expect(!HubModelDownloader().isDownloaded(model, at: base))
        }
    }

    @Test(arguments: [
        "", "{", "[]", "{}", #"{"model":{}}"#,
        #"{"model":{"type":"BPE","vocab":{},"merges":[]}}"#,
        #"{"model":{"type":"BPE","vocab":{"a":0}}}"#,
        #"{"model":{"type":"BPE","vocab":{"a":"invalid"},"merges":[]}}"#
    ])
    func hubDownloaderRejectsInvalidTokenizer(json: String) throws {
        try withValidModel { base, directory in
            try Data(json.utf8).write(to: directory.appending(path: "tokenizer.json"))
            #expect(!HubModelDownloader().isDownloaded(model, at: base))
        }
    }

    @Test func hubDownloaderRequiresTokenizerConfiguration() throws {
        try withValidModel { base, directory in
            try FileManager.default.removeItem(at: directory.appending(path: "tokenizer_config.json"))
            #expect(!HubModelDownloader().isDownloaded(model, at: base))
        }
    }

    @Test(arguments: ["", "{", "[]", "null"])
    func hubDownloaderRejectsInvalidTokenizerConfiguration(json: String) throws {
        try withValidModel { base, directory in
            try Data(json.utf8).write(to: directory.appending(path: "tokenizer_config.json"))
            #expect(!HubModelDownloader().isDownloaded(model, at: base))
        }
    }

    @Test func hubDownloaderRejectsTruncatedWeights() throws {
        try withValidModel { base, directory in
            let weights = tinyWeights()
            // Empty, partial length prefix, partial JSON header, and missing final tensor byte.
            for count in [0, 4, 12, weights.count - 1] {
                try Data(weights.prefix(count)).write(to: directory.appending(path: "model.safetensors"))
                #expect(!HubModelDownloader().isDownloaded(model, at: base))
            }
        }
    }

    @Test(arguments: [
        "{}",
        "not json",
        #"{"weight":{"dtype":"U8","shape":[18446744073709551615,2],"data_offsets":[0,4]}}"#,
        #"{"weight":{"dtype":"U8","shape":[4],"data_offsets":[0,5]}}"#,
        #"{"weight":{"dtype":"U8","shape":[4],"data_offsets":[3,2]}}"#,
        #"{"weight":{"dtype":"F32","shape":[4],"data_offsets":[0,4]}}"#
    ])
    func hubDownloaderRejectsInvalidWeightHeaders(header: String) throws {
        try withValidModel { base, directory in
            try tinyWeights(header: header).write(to: directory.appending(path: "model.safetensors"))
            #expect(!HubModelDownloader().isDownloaded(model, at: base))
        }
    }

    @Test func hubDownloaderRejectsUnboundedHeaderLength() throws {
        try withValidModel { base, directory in
            try Data(repeating: 0xff, count: 8).write(to: directory.appending(path: "model.safetensors"))
            #expect(!HubModelDownloader().isDownloaded(model, at: base))
        }
    }

    @Test func hubDownloaderRejectsIndexPointingToWrongTensor() throws {
        try withValidModel { base, directory in
            let index = #"{"weight_map":{"missing_tensor":"model.safetensors"}}"#
            try Data(index.utf8).write(to: directory.appending(path: "model.safetensors.index.json"))
            #expect(!HubModelDownloader().isDownloaded(model, at: base))
        }
    }

    @Test func hubDownloaderRequiresEveryIndexedShard() throws {
        try withValidModel { base, directory in
            try FileManager.default.removeItem(at: directory.appending(path: "model.safetensors"))
            let index = #"{"weight_map":{"weight":"model-00001-of-00002.safetensors","other":"model-00002-of-00002.safetensors"}}"#
            try Data(index.utf8).write(to: directory.appending(path: "model.safetensors.index.json"))
            try tinyWeights().write(to: directory.appending(path: "model-00001-of-00002.safetensors"))
            #expect(!HubModelDownloader().isDownloaded(model, at: base))
            let second = directory.appending(path: "model-00002-of-00002.safetensors")
            try Data().write(to: second)
            #expect(!HubModelDownloader().isDownloaded(model, at: base))
            try tinyWeights(header: #"{"other":{"dtype":"U8","shape":[4],"data_offsets":[0,4]}}"#).write(to: second)
            #expect(HubModelDownloader().isDownloaded(model, at: base))
        }
    }

    @Test func numberedShardsNeedCompleteSetAndIndex() throws {
        try withValidModel { base, directory in
            try FileManager.default.removeItem(at: directory.appending(path: "model.safetensors"))
            try tinyWeights().write(to: directory.appending(path: "model-00001-of-00002.safetensors"))
            #expect(!HubModelDownloader().isDownloaded(model, at: base))
            let index = #"{"weight_map":{"weight":"model-00001-of-00002.safetensors"}}"#
            try Data(index.utf8).write(to: directory.appending(path: "model.safetensors.index.json"))
            #expect(!HubModelDownloader().isDownloaded(model, at: base))
            try tinyWeights(header: #"{"other":{"dtype":"U8","shape":[4],"data_offsets":[0,4]}}"#)
                .write(to: directory.appending(path: "model-00002-of-00002.safetensors"))
            #expect(!HubModelDownloader().isDownloaded(model, at: base))
            let complete = #"{"weight_map":{"weight":"model-00001-of-00002.safetensors","other":"model-00002-of-00002.safetensors"}}"#
            try Data(complete.utf8).write(to: directory.appending(path: "model.safetensors.index.json"))
            #expect(HubModelDownloader().isDownloaded(model, at: base))
        }
    }

    @Test(arguments: ["{", "{}", #"{"weight_map":{}}"#, #"{"weight_map":{"weight":"../outside.safetensors"}}"#])
    func hubDownloaderRejectsInvalidWeightIndex(json: String) throws {
        try withValidModel { base, directory in
            try Data(json.utf8).write(to: directory.appending(path: "model.safetensors.index.json"))
            #expect(!HubModelDownloader().isDownloaded(model, at: base))
        }
    }

    private var validTokenizer: String {
        #"{"version":"1.0","model":{"type":"BPE","vocab":{"a":0},"merges":[]}}"#
    }

    private var validTokenizerConfig: String {
        #"{"tokenizer_class":"Qwen2Tokenizer","eos_token":"a"}"#
    }

    /// Four real U8 tensor bytes, with a little-endian length and an 8-byte-padded JSON header.
    private func tinyWeights(
        header: String = #"{"weight":{"dtype":"U8","shape":[4],"data_offsets":[0,4]}}"#
    ) -> Data {
        var json = Data(header.utf8)
        while json.count % 8 != 0 { json.append(0x20) }
        var length = UInt64(json.count).littleEndian
        var data = withUnsafeBytes(of: &length) { Data($0) }
        data.append(json)
        data.append(contentsOf: [1, 2, 3, 4])
        return data
    }

    private func withValidModel(_ body: (URL, URL) throws -> Void) throws {
        let base = FileManager.default.temporaryDirectory.appending(path: "HubFiles-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: base) }
        let directory = HubModelDownloader.directory(of: model, at: base)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: directory.appending(path: "config.json"))
        try Data(validTokenizer.utf8).write(to: directory.appending(path: "tokenizer.json"))
        try Data(validTokenizerConfig.utf8).write(to: directory.appending(path: "tokenizer_config.json"))
        try tinyWeights().write(to: directory.appending(path: "model.safetensors"))
        try body(base, directory)
    }

    @Test func hubDownloaderThrowsOnSimulator() async {
        #if targetEnvironment(simulator)
        let model = model
        await #expect(throws: MLXUnsupportedOnSimulator.self) {
            try await HubModelDownloader().download(
                model, to: FileManager.default.temporaryDirectory, freeBytes: plenty, progress: { _ in })
        }
        #endif
    }

    // MARK: - Snapshot file selection (ADR-052)

    @Test func resumeRejectsSameSizeCorruptionAndReusesTheReplacement() throws {
        try withValidModel { _, directory in
            let file = directory.appending(path: "config.json")
            let digest = ModelDownloadResume.Digest.sha256(
                "44136fa355b3678a1146ad16f7e8649e94fb4fc21fe77e8310c060f61caaff8a")
            try Data("[]".utf8).write(to: file)
            #expect(!ModelDownloadResume.canReuse(at: file, expectedSize: 2, digest: digest))
            try Data("{}".utf8).write(to: file)
            #expect(ModelDownloadResume.canReuse(at: file, expectedSize: 2, digest: digest))
            #expect(!ModelDownloadResume.canReuse(at: file, expectedSize: 3, digest: digest))
            #expect(!ModelDownloadResume.canReuse(at: file, expectedSize: 2, digest: nil))
        }
    }

    @Test func resumeChecksGitBlobOIDForNonLFSFiles() throws {
        try withValidModel { _, directory in
            let file = directory.appending(path: "config.json")
            let digest = ModelDownloadResume.Digest.gitBlob("9e26dfeeb6e641a33dae4961196235bdb965b21b")
            #expect(ModelDownloadResume.canReuse(at: file, expectedSize: 2, digest: digest))
            try Data("[]".utf8).write(to: file)
            #expect(!ModelDownloadResume.canReuse(at: file, expectedSize: 2, digest: digest))
        }
    }

    @Test func gemmaRecoversFromSameSizeStructuralCorruption() throws {
        try withValidModel { _, directory in
            let config = directory.appending(path: "config.json")
            let template = directory.appending(path: "chat_template.jinja")
            let weights = directory.appending(path: "model.safetensors")
            let tokenizer = directory.appending(path: "tokenizer.json")
            let originalConfig = try Data(contentsOf: config)
            let invalidConfig = Data("[]".utf8)
            #expect(invalidConfig.count == originalConfig.count)
            try invalidConfig.write(to: config)
            try Data().write(to: template)
            try Data("[]".utf8).write(to: tokenizer)

            #expect(try !HubModelDownloader.validateGemmaDownload(
                at: directory, reusedPaths: ["config.json", "chat_template.jinja", "model.safetensors"]))
            #expect(!FileManager.default.fileExists(atPath: config.path))
            #expect(!FileManager.default.fileExists(atPath: template.path))
            #expect(FileManager.default.fileExists(atPath: weights.path))
            #expect(FileManager.default.fileExists(atPath: tokenizer.path))

            try originalConfig.write(to: config)
            try Data("{{ messages }}".utf8).write(to: template)
            try Data(validTokenizer.utf8).write(to: tokenizer)
            #expect(try HubModelDownloader.validateGemmaDownload(at: directory, reusedPaths: ["model.safetensors"]))
        }
    }

    @Test func resumeCapacityUsesRemainingBytesAndAcceptsTheExactBoundary() {
        #expect(ModelDownloadResume.diskSpaceShortfall(
            freeBytes: 149, modelBytes: 100, reusedBytes: 0, pendingBytes: 100) == 150)
        #expect(ModelDownloadResume.diskSpaceShortfall(
            freeBytes: 150, modelBytes: 100, reusedBytes: 0, pendingBytes: 100) == nil)
        #expect(ModelDownloadResume.diskSpaceShortfall(
            freeBytes: 14, modelBytes: 100, reusedBytes: 90, pendingBytes: 10) == 15)
        #expect(ModelDownloadResume.diskSpaceShortfall(
            freeBytes: 15, modelBytes: 100, reusedBytes: 90, pendingBytes: 10) == nil)
        #expect(ModelDownloadResume.diskSpaceShortfall(
            freeBytes: 0, modelBytes: 100, reusedBytes: 100, pendingBytes: 0) == nil)
    }

    @Test func hubDownloadSessionConfigurationAllowsSlowTransfers() {
        let configuration = HubModelDownloader.makeSessionConfiguration()

        #expect(configuration.timeoutIntervalForRequest == 3_600)
        #expect(configuration.timeoutIntervalForResource == 86_400)
    }

    @Test func selectFilesKeepsModelFilesOnly() {
        let entries = [
            HubModelDownloader.SnapshotFile(path: "model.safetensors", size: 100),
            HubModelDownloader.SnapshotFile(path: "config.json", size: 10),
            HubModelDownloader.SnapshotFile(path: "tokenizer.model", size: 20),
            HubModelDownloader.SnapshotFile(path: "special_tokens_map.json", size: 5),
            HubModelDownloader.SnapshotFile(path: "chat_template.jinja", size: 12),
            HubModelDownloader.SnapshotFile(path: "README.md", size: 7),
            HubModelDownloader.SnapshotFile(path: "weights.gguf", size: 999),
            HubModelDownloader.SnapshotFile(path: ".gitattributes", size: 3),
        ]

        let selected = HubModelDownloader.selectFiles(entries)

        #expect(selected.map(\.path) == [
            "model.safetensors", "config.json", "tokenizer.model", "special_tokens_map.json",
        ])
        #expect(selected.reduce(0) { $0 + $1.size } == 135)
    }

    @Test func selectFilesIncludesOnlyTheRootChatTemplateForGemma() {
        let template = HubModelDownloader.SnapshotFile(path: "chat_template.jinja", size: 12)
        let entries = [
            template,
            HubModelDownloader.SnapshotFile(path: "other.jinja", size: 8),
            HubModelDownloader.SnapshotFile(path: "subdir/chat_template.jinja", size: 9),
        ]

        #expect(HubModelDownloader.selectFiles(entries, model: MLXModelRegistry.gemma4E2B) == [template])
        #expect(HubModelDownloader.selectFiles(entries, model: model).isEmpty)
    }

    @Test func refreshChecksGemmaOnlyWhenRequested() {
        let gemma = MLXModelRegistry.gemma4E2B
        let store = makeStore(FakeDownloader(downloaded: [model.id, gemma.id]))

        #expect(store.status(of: model) == .downloaded)
        #expect(store.status(of: gemma) == .notDownloaded)
        store.refresh(gemma)
        #expect(store.status(of: gemma) == .downloaded)
    }

    @Test func selectFilesMatchesNestedPathsLikeTheSnapshotDid() {
        // The snapshot download matched globs with fnmatch flags 0, where "*"
        // also crosses directories; keep the same reach so no file is lost.
        let entries = [
            HubModelDownloader.SnapshotFile(path: "subdir/config.json", size: 1),
            HubModelDownloader.SnapshotFile(path: "subdir/notes.md", size: 1),
        ]

        #expect(HubModelDownloader.selectFiles(entries).map(\.path) == ["subdir/config.json"])
    }

    // MARK: - Gemma weight layout and former source (ADR-062)

    @Test(arguments: [
        ["language_model.model.embed_tokens.weight"],
        ["language_model.model.embed_tokens.weight", "language_model.model.norm.weight"],
    ])
    func gemmaWithLoadableKeyLayoutIsDownloaded(keys: [String]) throws {
        try expectGemma(keys: keys, downloaded: true)
    }

    @Test(arguments: [
        ["language_model.embed_tokens.weight"],
        ["language_model.model.embed_tokens.weight", "language_model.embed_tokens.weight"],
        ["language_model.model.norm.weight"],
    ])
    func gemmaWithOtherKeyLayoutNeedsDownload(keys: [String]) throws {
        try expectGemma(keys: keys, downloaded: false)
    }

    @Test func gemmaWithoutIndexKeepsTheExistingCheck() throws {
        try withGemma(keys: ["weight"]) { base, directory in
            let gemma = MLXModelRegistry.gemma4E2B
            #expect(!HubModelDownloader().isDownloaded(gemma, at: base))
            try FileManager.default.removeItem(at: directory.appending(path: "model.safetensors.index.json"))
            #expect(HubModelDownloader().isDownloaded(gemma, at: base))
        }
    }

    @Test func keyLayoutCheckAppliesToGemmaOnly() throws {
        try withValidModel { base, directory in
            try Data(#"{"weight_map":{"weight":"model.safetensors"}}"#.utf8)
                .write(to: directory.appending(path: "model.safetensors.index.json"))
            #expect(HubModelDownloader().isDownloaded(model, at: base))
        }
    }

    @Test func refreshingGemmaRemovesOnlyTheFormerSource() throws {
        try withGemma(keys: ["language_model.model.embed_tokens.weight"]) { base, directory in
            let gemma = MLXModelRegistry.gemma4E2B
            let former = base.appending(path: "models/jorch/gemma-4-e2b-it-lm-4bit")
            let sibling = base.appending(path: "models/jorch/other-model")
            var kept = MLXModelRegistry.selectable.map { HubModelDownloader.directory(of: $0, at: base) }
            kept.append(sibling)
            for url in kept + [former] {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                try Data("x".utf8).write(to: url.appending(path: "model.safetensors"))
            }
            kept.append(directory)

            let store = MLXModelStore(baseDirectory: base, defaults: makeDefaults())
            // The main app's refresh does not touch the validation-only model.
            #expect(FileManager.default.fileExists(atPath: former.path))

            store.refresh(gemma)

            #expect(!FileManager.default.fileExists(atPath: former.path))
            for url in kept {
                #expect(FileManager.default.fileExists(atPath: url.appending(path: "model.safetensors").path))
            }
            #expect(store.status(of: gemma) == .downloaded)

            // Nothing left to remove is not an error.
            store.refresh(gemma)
            #expect(store.status(of: gemma) == .downloaded)
        }
    }

    private func expectGemma(keys: [String], downloaded: Bool) throws {
        try withGemma(keys: keys) { base, directory in
            let gemma = MLXModelRegistry.gemma4E2B
            // The files are complete either way: only the key layout decides.
            #expect(ModelFileValidator.isComplete(at: directory))
            #expect(HubModelDownloader().isDownloaded(gemma, at: base) == downloaded)
            let validated = try HubModelDownloader.validateGemmaDownload(at: directory, reusedPaths: [])
            #expect(validated == downloaded)

            let store = MLXModelStore(baseDirectory: base, defaults: makeDefaults())
            store.refresh(gemma)
            let expected: MLXModelStore.Status = downloaded ? .downloaded : .notDownloaded
            #expect(store.status(of: gemma) == expected)
        }
    }

    /// A complete Gemma directory whose weights file and index both list `keys`.
    private func withGemma(keys: [String], _ body: (URL, URL) throws -> Void) throws {
        let base = FileManager.default.temporaryDirectory.appending(path: "GemmaFiles-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: base) }
        let directory = HubModelDownloader.directory(of: MLXModelRegistry.gemma4E2B, at: base)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        var header: [String: Any] = [:]
        var weightMap: [String: String] = [:]
        for (index, key) in keys.enumerated() {
            // tinyWeights carries four payload bytes: the last tensor takes what the others leave.
            let end = index == keys.count - 1 ? 4 : index + 1
            header[key] = ["dtype": "U8", "shape": [end - index], "data_offsets": [index, end]] as [String: Any]
            weightMap[key] = "model.safetensors"
        }
        let headerData = try JSONSerialization.data(withJSONObject: header)
        let indexData = try JSONSerialization.data(withJSONObject: ["weight_map": weightMap])

        try Data("{}".utf8).write(to: directory.appending(path: "config.json"))
        try Data(validTokenizer.utf8).write(to: directory.appending(path: "tokenizer.json"))
        try Data(validTokenizerConfig.utf8).write(to: directory.appending(path: "tokenizer_config.json"))
        try Data("{{ messages }}".utf8).write(to: directory.appending(path: "chat_template.jinja"))
        try tinyWeights(header: String(decoding: headerData, as: UTF8.self))
            .write(to: directory.appending(path: "model.safetensors"))
        try indexData.write(to: directory.appending(path: "model.safetensors.index.json"))
        try body(base, directory)
    }

    /// Polls on the main actor; returns false on timeout instead of hanging the suite.
    private func waitUntil(timeout: Duration = .seconds(5), _ condition: () -> Bool) async throws -> Bool {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while !condition() {
            if ContinuousClock.now >= deadline { return false }
            try await Task.sleep(for: .milliseconds(10))
        }
        return true
    }
}

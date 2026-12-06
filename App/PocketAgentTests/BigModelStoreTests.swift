import CryptoKit
import Foundation
import Testing
@testable import PocketAgent

/// Scripted big-mode downloader: writes the fixture manifest, then the requested
/// parts (optionally corrupted). The first part can be held until `release()`.
final class FakeBigModelDownloader: BigModelDownloading, @unchecked Sendable {
    enum FakeError: Error { case manifestFailed }

    /// How one part is damaged on download.
    enum Corruption: Sendable {
        /// Same byte count, different bytes (only the hash can tell).
        case sameSizeWrongContent
        /// One byte short.
        case truncated
        /// Nothing is written.
        case skipWrite
    }

    private let lock = NSLock()
    private let manifestData: Data
    private let contents: [String: Data]
    private let failsManifest: Bool
    private let corruptions: [String: Corruption]
    private let ignoresCancellation: Bool
    private var pendingHold: Bool
    private let hold = TestGate()
    private let gate: AsyncStream<Void>
    private let gateContinuation: AsyncStream<Void>.Continuation
    private var _manifestCalls = 0
    private var _requestedPaths: [String] = []
    private var _existingAtRequest: Set<String> = []

    init(
        manifestData: Data,
        contents: [String: Data],
        failsManifest: Bool = false,
        corruptions: [String: Corruption] = [:],
        holdsFirstDownload: Bool = false,
        ignoresCancellation: Bool = false
    ) {
        self.manifestData = manifestData
        self.contents = contents
        self.failsManifest = failsManifest
        self.corruptions = corruptions
        self.ignoresCancellation = ignoresCancellation
        pendingHold = holdsFirstDownload
        (gate, gateContinuation) = AsyncStream<Void>.makeStream()
    }

    var manifestCalls: Int { lock.withLock { _manifestCalls } }
    var requestedPaths: [String] { lock.withLock { _requestedPaths } }
    /// Paths that already had a file on disk when `download` was called for them.
    var existingAtRequest: Set<String> { lock.withLock { _existingAtRequest } }

    func release() {
        gateContinuation.yield()
        hold.open()
    }

    func fetchManifest(for _: BigModel, to directory: URL) async throws -> Data {
        lock.withLock { _manifestCalls += 1 }
        if failsManifest { throw FakeError.manifestFailed }
        // Literal on purpose: BigModelStore's static constants are main-actor isolated.
        try manifestData.write(to: directory.appending(path: "moved-store.json"))
        return manifestData
    }

    func download(
        _ entry: ManifestFileEntry, for _: BigModel, to directory: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        let url = directory.appending(path: entry.path)
        let existed = FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
        let shouldHold = lock.withLock { () -> Bool in
            _requestedPaths.append(entry.path)
            if existed { _existingAtRequest.insert(entry.path) }
            defer { pendingHold = false }
            return pendingHold
        }
        progress(0.5)
        if shouldHold {
            if ignoresCancellation {
                await hold.wait()
            } else {
                for await _ in gate { break }
            }
        }
        try Task.checkCancellation()

        let content = contents[entry.path] ?? Data()
        let written: Data?
        switch corruptions[entry.path] {
        case .none: written = content
        case .sameSizeWrongContent: written = Data(content.map { $0 ^ 0xff })
        case .truncated: written = Data(content.dropLast())
        case .skipWrite: written = nil
        }
        if let written {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try written.write(to: url)
        }
        progress(1)
    }

    func delete(at directory: URL) throws {
        do {
            try FileManager.default.removeItem(at: directory)
        } catch CocoaError.fileNoSuchFile {
            // Already gone.
        }
    }
}

/// PLaMo downloader that stays in `download` until `release()` (or cancellation).
private final class GatedPlamoDownloader: PlamoFileDownloading, @unchecked Sendable {
    private let lock = NSLock()
    private let gate: AsyncStream<Void>
    private let gateContinuation: AsyncStream<Void>.Continuation
    private var _downloadCalls = 0

    init() {
        (gate, gateContinuation) = AsyncStream<Void>.makeStream()
    }

    var downloadCalls: Int { lock.withLock { _downloadCalls } }

    func release() {
        gateContinuation.yield()
    }

    func download(to _: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        lock.withLock { _downloadCalls += 1 }
        progress(0.5)
        for await _ in gate { break }
        try Task.checkCancellation()
    }

    func isDownloaded(at _: URL) -> Bool { false }

    func delete(at _: URL) throws {}
}

@MainActor
struct BigModelStoreTests {
    private let model = BigModel.phoneSmall
    private let plenty: Int64 = 40_000_000_000
    private let required: Int64 = 30_528_670_530
    /// Unique per test instance so parallel tests never share files.
    private let base = FileManager.default.temporaryDirectory
        .appending(path: "BigModelStoreTests-\(UUID().uuidString)", directoryHint: .isDirectory)

    // MARK: - Fixtures (a few bytes each; the real set is 20 GB)

    private static let configPath = "config.json"
    private static let layerPath = "store/layer_00.bin"
    private static let routerPath = "derived/router.linear_k2.q8.dmr1.efd45c78a56b.bin"

    private static let contents: [String: Data] = [
        configPath: Data("abc".utf8),
        layerPath: Data([0, 1, 2, 3, 4, 5, 6, 7]),
        routerPath: Data("router bytes".utf8),
    ]

    private static let phoneSmallPaths = [configPath, layerPath, routerPath]

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func part(_ path: String, _ content: Data) -> String {
        #"{"path":"\#(path)","bytes":\#(content.count),"sha256":"\#(sha256Hex(content))"}"#
    }

    /// Upstream shape: `profiles.<name>.parts[] = {path, bytes, sha256}`. A second
    /// profile lists a file that phone-small must never fetch.
    private static let manifestData: Data = {
        let phoneSmall = phoneSmallPaths.map { part($0, contents[$0]!) }.joined(separator: ",")
        let mac = part("resident.safetensors", Data("mac only".utf8))
        let json = """
        {"format":"moved-store","format_version":"1.0",\
        "profiles":{"phone-small":{"parts":[\(phoneSmall)]},"mac":{"parts":[\(mac)]}}}
        """
        return Data(json.utf8)
    }()

    private func makeDownloader(
        failsManifest: Bool = false,
        corruptions: [String: FakeBigModelDownloader.Corruption] = [:],
        holdsFirstDownload: Bool = false,
        ignoresCancellation: Bool = false
    ) -> FakeBigModelDownloader {
        FakeBigModelDownloader(
            manifestData: Self.manifestData, contents: Self.contents, failsManifest: failsManifest,
            corruptions: corruptions, holdsFirstDownload: holdsFirstDownload,
            ignoresCancellation: ignoresCancellation)
    }

    private func makeStore(
        _ downloader: any BigModelDownloading, gate: ModelDownloadGate = ModelDownloadGate()
    ) -> BigModelStore {
        BigModelStore(model: model, downloader: downloader, baseDirectory: base, gate: gate)
    }

    private func makeDefaults() -> UserDefaults {
        let name = "BigModelStoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    private func makeMLXStore(_ downloader: FakeDownloader, gate: ModelDownloadGate) -> MLXModelStore {
        MLXModelStore(
            downloader: downloader, baseDirectory: base.appending(path: "mlx"), defaults: makeDefaults(), gate: gate)
    }

    private func makePlamoStore(_ downloader: GatedPlamoDownloader, gate: ModelDownloadGate) -> PlamoModelStore {
        PlamoModelStore(downloader: downloader, baseDirectory: base.appending(path: "plamo"), gate: gate)
    }

    private func removeBase() {
        try? FileManager.default.removeItem(at: base)
    }

    private func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
    }

    private func normalizedPath(_ url: URL) -> String {
        var path = url.standardizedFileURL.path(percentEncoded: false)
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        return path
    }

    private var markerURLName: String { BigModelStore.verifiedMarkerFileName }

    private func write(_ content: Data, to path: String, in directory: URL) throws {
        let url = directory.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try content.write(to: url)
    }

    /// Runs a full successful download with a fresh fake and returns the store.
    private func downloadCompletely(gate: ModelDownloadGate = ModelDownloadGate()) async -> BigModelStore {
        let store = makeStore(makeDownloader(), gate: gate)
        #expect(store.startDownload(freeBytes: plenty, isExpensiveNetwork: false) == .started)
        await store.waitForDownload()
        #expect(store.status == .downloaded)
        return store
    }

    // MARK: - Model definition

    @Test func modelIsPinned() {
        #expect(model.repoID == "jalenluorion/Qwen3.6-35B-A3B-prefetchable-store")
        #expect(model.revision == "acfd3ab70092e5479842714a9c74934f4c0919bd")
        #expect(model.profileName == "phone-small")
        #expect(model.totalBytes == 20_352_447_020)
        #expect(model.license == "Apache-2.0")
    }

    @Test func fixedTextsMatchOtherStoresAndFileNames() {
        #expect(BigModelStore.downloadFailedText == MLXModelStore.downloadFailedText)
        #expect(BigModelStore.downloadFailedText == PlamoModelStore.downloadFailedText)
        #expect(BigModelStore.deleteFailedText == MLXModelStore.deleteFailedText)
        #expect(BigModelStore.deleteFailedText == PlamoModelStore.deleteFailedText)
        #expect(BigModelStore.manifestFileName == "moved-store.json")
        #expect(BigModelStore.verifiedMarkerFileName == ".bigmode-verified")
    }

    @Test func gateTracksEachKindSeparately() {
        let gate = ModelDownloadGate()
        #expect(!gate.isActive(.mlx) && !gate.isActive(.plamo) && !gate.isActive(.big))

        gate.begin(.big)
        #expect(gate.isActive(.big))
        #expect(!gate.isActive(.mlx) && !gate.isActive(.plamo))

        gate.end(.big)
        #expect(!gate.isActive(.big))
    }

    // MARK: - Start conditions

    @Test func downloadRefusedWhenDiskTooSmall() {
        defer { removeBase() }
        let downloader = makeDownloader()
        let store = makeStore(downloader)

        let result = store.startDownload(freeBytes: required - 1, isExpensiveNetwork: false)

        #expect(result == .refusedDiskSpace(requiredBytes: required))
        #expect(store.status == .notDownloaded)
        #expect(downloader.manifestCalls == 0)
        #expect(downloader.requestedPaths.isEmpty)
    }

    @Test func downloadStartsWithExactlyRequiredSpace() async {
        defer { removeBase() }
        let gate = ModelDownloadGate()
        let store = makeStore(makeDownloader(holdsFirstDownload: true), gate: gate)

        #expect(store.startDownload(freeBytes: required, isExpensiveNetwork: false) == .started)
        #expect(store.status == .downloading(0))
        #expect(gate.isActive(.big))

        store.cancelDownload()
        await store.waitForDownload()
        #expect(!gate.isActive(.big))
    }

    @Test func expensiveNetworkNeedsConfirmation() async {
        defer { removeBase() }
        let downloader = makeDownloader(holdsFirstDownload: true)
        let store = makeStore(downloader)

        let first = store.startDownload(freeBytes: plenty, isExpensiveNetwork: true)
        #expect(first == .needsConfirmation)
        #expect(store.status == .notDownloaded)
        #expect(downloader.manifestCalls == 0)

        let second = store.startDownload(freeBytes: plenty, isExpensiveNetwork: true, confirmed: true)
        #expect(second == .started)
        store.cancelDownload()
        await store.waitForDownload()
    }

    @Test func busyWhileOwnDownloadRuns() async throws {
        defer { removeBase() }
        let downloader = makeDownloader(holdsFirstDownload: true)
        let store = makeStore(downloader)

        #expect(store.startDownload(freeBytes: plenty, isExpensiveNetwork: false) == .started)
        #expect(try await waitUntil { !downloader.requestedPaths.isEmpty })

        #expect(store.startDownload(freeBytes: plenty, isExpensiveNetwork: false) == .busy)
        #expect(downloader.manifestCalls == 1)

        downloader.release()
        await store.waitForDownload()
        #expect(store.status == .downloaded)
    }

    @Test func busyWhileMLXDownloadRuns() async throws {
        defer { removeBase() }
        let gate = ModelDownloadGate()
        let mlxDownloader = FakeDownloader()
        let mlxStore = makeMLXStore(mlxDownloader, gate: gate)
        let bigDownloader = makeDownloader()
        let store = makeStore(bigDownloader, gate: gate)

        #expect(mlxStore.startDownload(MLXModelRegistry.default, freeBytes: plenty, isExpensiveNetwork: false) == .started)
        #expect(try await waitUntil { mlxDownloader.downloadCalls == 1 })
        #expect(gate.isActive(.mlx))

        #expect(store.startDownload(freeBytes: plenty, isExpensiveNetwork: false) == .busy)
        #expect(store.status == .notDownloaded)
        #expect(bigDownloader.manifestCalls == 0)

        mlxDownloader.release()
        await mlxStore.waitForDownload()
        #expect(!gate.isActive(.mlx))

        // Once the MLX download has ended, big mode can start.
        #expect(store.startDownload(freeBytes: plenty, isExpensiveNetwork: false) == .started)
        store.cancelDownload()
        await store.waitForDownload()
    }

    @Test func busyWhilePlamoDownloadRuns() async throws {
        defer { removeBase() }
        let gate = ModelDownloadGate()
        let plamoDownloader = GatedPlamoDownloader()
        let plamoStore = makePlamoStore(plamoDownloader, gate: gate)
        let bigDownloader = makeDownloader()
        let store = makeStore(bigDownloader, gate: gate)

        #expect(plamoStore.startDownload(freeBytes: plenty, isExpensiveNetwork: false) == .started)
        #expect(try await waitUntil { plamoDownloader.downloadCalls == 1 })
        #expect(gate.isActive(.plamo))

        #expect(store.startDownload(freeBytes: plenty, isExpensiveNetwork: false) == .busy)
        #expect(store.status == .notDownloaded)
        #expect(bigDownloader.manifestCalls == 0)

        plamoDownloader.release()
        await plamoStore.waitForDownload()
        #expect(!gate.isActive(.plamo))

        #expect(store.startDownload(freeBytes: plenty, isExpensiveNetwork: false) == .started)
        store.cancelDownload()
        await store.waitForDownload()
    }

    @Test func mlxAndPlamoAreBusyWhileBigDownloadRuns() async throws {
        defer { removeBase() }
        let gate = ModelDownloadGate()
        let bigDownloader = makeDownloader(holdsFirstDownload: true)
        let store = makeStore(bigDownloader, gate: gate)
        let mlxDownloader = FakeDownloader()
        let mlxStore = makeMLXStore(mlxDownloader, gate: gate)
        let plamoDownloader = GatedPlamoDownloader()
        let plamoStore = makePlamoStore(plamoDownloader, gate: gate)

        #expect(store.startDownload(freeBytes: plenty, isExpensiveNetwork: false) == .started)
        #expect(try await waitUntil { !bigDownloader.requestedPaths.isEmpty })
        #expect(gate.isActive(.big))

        #expect(mlxStore.startDownload(MLXModelRegistry.default, freeBytes: plenty, isExpensiveNetwork: false) == .busy)
        #expect(plamoStore.startDownload(freeBytes: plenty, isExpensiveNetwork: false) == .busy)
        #expect(mlxDownloader.downloadCalls == 0)
        #expect(plamoDownloader.downloadCalls == 0)
        #expect(!gate.isActive(.mlx) && !gate.isActive(.plamo))

        bigDownloader.release()
        await store.waitForDownload()
        #expect(!gate.isActive(.big))
    }

    // MARK: - Download and verification

    @Test func successfulDownloadVerifiesAndWritesMarker() async throws {
        defer { removeBase() }
        let gate = ModelDownloadGate()
        let downloader = makeDownloader(holdsFirstDownload: true)
        let store = makeStore(downloader, gate: gate)

        #expect(store.startDownload(freeBytes: plenty, isExpensiveNetwork: false) == .started)
        // Progress is a byte-weighted fraction of the whole set, strictly between 0 and 1 here.
        #expect(try await waitUntil {
            if case .downloading(let value) = store.status { return value > 0 && value < 1 }
            return false
        })

        downloader.release()
        await store.waitForDownload()

        #expect(store.status == .downloaded)
        #expect(!gate.isActive(.big))
        #expect(downloader.manifestCalls == 1)
        // Exactly the phone-small parts: nothing from other profiles, nothing twice.
        #expect(downloader.requestedPaths.sorted() == Self.phoneSmallPaths.sorted())
        #expect(exists(store.directory.appending(path: BigModelStore.manifestFileName)))

        let marker = store.directory.appending(path: markerURLName)
        let markerText = try String(contentsOf: marker, encoding: .utf8)
        #expect(markerText.trimmingCharacters(in: .whitespacesAndNewlines) == Self.sha256Hex(Self.manifestData))
    }

    @Test(arguments: [
        FakeBigModelDownloader.Corruption.sameSizeWrongContent,
        FakeBigModelDownloader.Corruption.truncated,
        FakeBigModelDownloader.Corruption.skipWrite,
    ])
    func verificationFailureLeavesNoMarker(corruption: FakeBigModelDownloader.Corruption) async {
        defer { removeBase() }
        let gate = ModelDownloadGate()
        let downloader = makeDownloader(corruptions: [Self.layerPath: corruption])
        let store = makeStore(downloader, gate: gate)

        #expect(store.startDownload(freeBytes: plenty, isExpensiveNetwork: false) == .started)
        await store.waitForDownload()

        #expect(store.status == .failed(BigModelStore.downloadFailedText))
        #expect(!exists(store.directory.appending(path: markerURLName)))
        #expect(!gate.isActive(.big))
    }

    @Test func manifestFetchFailureShowsFixedText() async {
        defer { removeBase() }
        let gate = ModelDownloadGate()
        let downloader = makeDownloader(failsManifest: true)
        let store = makeStore(downloader, gate: gate)

        #expect(store.startDownload(freeBytes: plenty, isExpensiveNetwork: false) == .started)
        await store.waitForDownload()

        #expect(store.status == .failed(BigModelStore.downloadFailedText))
        #expect(downloader.requestedPaths.isEmpty)
        #expect(!exists(store.directory.appending(path: markerURLName)))
        #expect(!gate.isActive(.big))
    }

    // MARK: - Cancel and delete

    @Test func cancelStaysBusyUntilWriterEnds() async throws {
        defer { removeBase() }
        let gate = ModelDownloadGate()
        let downloader = makeDownloader(holdsFirstDownload: true, ignoresCancellation: true)
        let store = makeStore(downloader, gate: gate)

        #expect(store.startDownload(freeBytes: plenty, isExpensiveNetwork: false) == .started)
        #expect(try await waitUntil { !downloader.requestedPaths.isEmpty })
        store.cancelDownload()

        #expect(store.status == .notDownloaded)
        // The cancelled task may still write files: no new download until it ends.
        #expect(store.startDownload(freeBytes: plenty, isExpensiveNetwork: false) == .busy)

        downloader.release()
        await store.waitForDownload()

        #expect(store.status == .notDownloaded)
        #expect(!exists(store.directory.appending(path: markerURLName)))
        #expect(!gate.isActive(.big))
        // A new download can start afterwards.
        #expect(store.startDownload(freeBytes: plenty, isExpensiveNetwork: false) == .started)
        store.cancelDownload()
        await store.waitForDownload()
    }

    @Test func deleteRemovesWholeDirectoryIncludingDerivedRouter() async throws {
        defer { removeBase() }
        let store = await downloadCompletely()
        // The engine writes its derived router cache inside the model directory (S3).
        try write(Data("cache".utf8), to: ".dmeng/router.cache", in: store.directory)

        store.delete()

        #expect(store.status == .notDownloaded)
        #expect(!exists(store.directory))
        #expect(!exists(store.directory.appending(path: ".dmeng")))
    }

    @Test func deleteDuringDownloadRunsAfterWriterEnds() async throws {
        defer { removeBase() }
        let gate = ModelDownloadGate()
        let downloader = makeDownloader(holdsFirstDownload: true, ignoresCancellation: true)
        let store = makeStore(downloader, gate: gate)

        #expect(store.startDownload(freeBytes: plenty, isExpensiveNetwork: false) == .started)
        #expect(try await waitUntil { !downloader.requestedPaths.isEmpty })

        store.delete()
        #expect(store.isDeletionPending)
        #expect(store.status == .notDownloaded)
        #expect(store.startDownload(freeBytes: plenty, isExpensiveNetwork: false) == .busy)

        downloader.release()
        await store.waitForDownload()

        #expect(!store.isDeletionPending)
        #expect(!exists(store.directory))
        #expect(store.status == .notDownloaded)
        #expect(!gate.isActive(.big))
    }

    // MARK: - Retry and launch-time check

    @Test func retryKeepsCompleteFilesAndRefetchesWrongSizes() async throws {
        defer { removeBase() }
        let directory = HubBigModelDownloader.directory(of: model, at: base)
        // A: complete from an earlier attempt. B: an interrupted, too-short file.
        try write(Self.contents[Self.configPath]!, to: Self.configPath, in: directory)
        try write(Data(Self.contents[Self.layerPath]!.prefix(3)), to: Self.layerPath, in: directory)
        let downloader = makeDownloader()
        let store = makeStore(downloader)

        #expect(store.startDownload(freeBytes: plenty, isExpensiveNetwork: false) == .started)
        await store.waitForDownload()

        #expect(store.status == .downloaded)
        #expect(downloader.requestedPaths.sorted() == [Self.layerPath, Self.routerPath].sorted())
        // The wrong-size file was removed before it was fetched again.
        #expect(!downloader.existingAtRequest.contains(Self.layerPath))
    }

    @Test func refreshTrustsMarkerAndSizesOnly() async throws {
        defer { removeBase() }
        let store = await downloadCompletely()
        let marker = store.directory.appending(path: markerURLName)
        let markerData = try Data(contentsOf: marker)

        #expect(makeStore(makeDownloader()).status == .downloaded)

        try FileManager.default.removeItem(at: marker)
        #expect(makeStore(makeDownloader()).status == .notDownloaded)

        try markerData.write(to: marker)
        #expect(makeStore(makeDownloader()).status == .downloaded)

        // A marker that does not match the manifest on disk is not trusted.
        try Data(String(repeating: "0", count: 64).utf8).write(to: marker)
        #expect(makeStore(makeDownloader()).status == .notDownloaded)

        try markerData.write(to: marker)
        try Data(Self.contents[Self.layerPath]!.dropLast()).write(to: store.directory.appending(path: Self.layerPath))
        #expect(makeStore(makeDownloader()).status == .notDownloaded)
    }

    // MARK: - Location

    @Test func directoryIsUnderModelsAndExcludedFromBackup() async throws {
        defer { removeBase() }
        let store = await downloadCompletely()

        let expected = base.appending(path: "models").appending(path: model.repoID)
        #expect(normalizedPath(store.directory) == normalizedPath(expected))
        #expect(normalizedPath(HubBigModelDownloader.directory(of: model, at: base)) == normalizedPath(expected))
        #expect(store.baseDirectory == base)

        let values = try store.directory.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(values.isExcludedFromBackup == true)
    }

    @Test func hubDownloaderIsRefusedOnSimulator() async {
        #if targetEnvironment(simulator)
        defer { removeBase() }
        let gate = ModelDownloadGate()
        let store = makeStore(HubBigModelDownloader(), gate: gate)

        #expect(store.startDownload(freeBytes: plenty, isExpensiveNetwork: false) == .started)
        await store.waitForDownload()

        #expect(store.status == .failed(BigModelStore.downloadFailedText))
        #expect(!gate.isActive(.big))
        #endif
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

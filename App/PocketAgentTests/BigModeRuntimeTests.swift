import AgentRunKit
import Foundation
import PocketAgentCore
import Testing
import UIKit
@testable import PocketAgent

/// Scripted big-mode loader. `gated`: each load waits for `release()` (like a long engine load).
/// `onLoad` runs first inside `load`, so a test can look at the app's state at that moment.
final class FakeBigModeLoader: BigModeLoading, @unchecked Sendable {
    enum FakeError: Error { case failed }

    private let lock = NSLock()
    private let fails: Bool
    private let gated: Bool
    private let gate = TestGate()
    private let onLoad: (@Sendable () async -> Void)?
    private var _loads: [String] = []
    private var _directories: [URL] = []
    private var _engines: [FakeBigModeEngine] = []

    init(fails: Bool = false, gated: Bool = false, onLoad: (@Sendable () async -> Void)? = nil) {
        self.fails = fails
        self.gated = gated
        self.onLoad = onLoad
    }

    var loads: [String] { lock.withLock { _loads } }
    var directories: [URL] { lock.withLock { _directories } }
    /// Engines handed out, in load order.
    var engines: [FakeBigModeEngine] { lock.withLock { _engines } }

    func release() { gate.open() }

    func load(_ model: BigModel, directory: URL) async throws -> LoadedBigModel {
        await onLoad?()
        lock.withLock {
            _loads.append(model.repoID)
            _directories.append(directory)
        }
        if gated {
            await gate.wait()
        } else {
            try await Task.sleep(for: .milliseconds(20))
        }
        if fails { throw FakeError.failed }
        let engine = FakeBigModeEngine(script: [1], filler: 1)
        lock.withLock { _engines.append(engine) }
        return LoadedBigModel(engine: engine, prompt: FakeBigModePromptBuilder(table: [1: "あ"]))
    }
}

/// Thread-safe holder for a value seen inside a loader.
private final class Box<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: Value?
    var value: Value? { lock.withLock { _value } }
    func set(_ value: Value) { lock.withLock { _value = value } }
}

@MainActor
struct BigModeRuntimeTests {
    private let model = BigModel.phoneSmall
    private let mlxModel = MLXModelRegistry.default
    private let base = FileManager.default.temporaryDirectory.appending(path: "BigModeRuntimeTests-\(UUID().uuidString)")

    private func makeMLX(_ loader: FakeLoader) -> MLXRuntime {
        let name = "BigModeRuntimeTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        let store = MLXModelStore(
            downloader: FakeDownloader(downloaded: [mlxModel.id]),
            baseDirectory: base,
            defaults: defaults)
        return MLXRuntime(store: store, loader: loader, notificationCenter: NotificationCenter())
    }

    private func makeRuntime(
        _ loader: FakeBigModeLoader,
        mlx: MLXRuntime,
        center: NotificationCenter = NotificationCenter()
    ) -> BigModeRuntime {
        let store = BigModelStore(
            downloader: FakeBigModelDownloader(manifestData: Data(), contents: [:]),
            baseDirectory: base,
            gate: ModelDownloadGate())
        return BigModeRuntime(store: store, loader: loader, mlxRuntime: mlx, notificationCenter: center)
    }

    @Test func loadUsesTheStoreDirectoryAndSetsClient() async {
        let loader = FakeBigModeLoader()
        let runtime = makeRuntime(loader, mlx: makeMLX(FakeLoader()))
        #expect(runtime.state == .idle)

        await runtime.load(model)

        #expect(runtime.state == .loaded)
        #expect(runtime.client != nil)
        #expect(loader.directories == [HubBigModelDownloader.directory(of: model, at: base)])
    }

    @Test func secondRequestForTheSameModelWaitsForTheRunningLoad() async throws {
        let loader = FakeBigModeLoader(gated: true)
        let runtime = makeRuntime(loader, mlx: makeMLX(FakeLoader()))

        async let first: Void = runtime.load(model)
        async let second: Void = runtime.load(model)
        #expect(try await waitUntil { !loader.loads.isEmpty && runtime.state == .loading })
        try await Task.sleep(for: .milliseconds(50))
        // Still one load, and nobody has finished early.
        #expect(loader.loads.count == 1)
        #expect(runtime.client == nil)
        loader.release()
        _ = await (first, second)

        #expect(loader.loads.count == 1)
        #expect(runtime.state == .loaded)
        #expect(runtime.client != nil)
    }

    @Test func mlxRuntimeIsIdleBeforeTheEngineLoads() async throws {
        let mlxLoader = FakeLoader()
        let mlx = makeMLX(mlxLoader)
        await mlx.load(mlxModel)
        #expect(mlx.state == .loaded)
        let seenAtLoad = Box<MLXRuntime.State>()
        let loader = FakeBigModeLoader(onLoad: { [mlx] in
            await MainActor.run { seenAtLoad.set(mlx.state) }
        })
        let runtime = makeRuntime(loader, mlx: mlx)

        await runtime.load(model)

        #expect(seenAtLoad.value == .idle)
        #expect(mlxLoader.releases == 1)
        #expect(mlx.state == .idle)
        #expect(runtime.state == .loaded)
    }

    @Test func loadFailureShowsFixedTextAndLeavesMLXAlone() async {
        let mlxLoader = FakeLoader()
        let mlx = makeMLX(mlxLoader)
        await mlx.load(mlxModel)
        let runtime = makeRuntime(FakeBigModeLoader(fails: true), mlx: mlx)

        await runtime.load(model)

        #expect(runtime.state == .failed(BigModeRuntime.loadFailedText))
        #expect(runtime.client == nil)
        // Unloaded before the attempt, and not touched again after the failure (not reloaded).
        #expect(mlx.state == .idle)
        #expect(mlxLoader.loads == [mlxModel.id])
        #expect(mlxLoader.releases == 1)
    }

    @Test func firstMemoryWarningShrinksTheCacheAndKeepsTheModel() async throws {
        let center = NotificationCenter()
        let loader = FakeBigModeLoader()
        let runtime = makeRuntime(loader, mlx: makeMLX(FakeLoader()), center: center)
        await runtime.load(model)
        let engine = try #require(loader.engines.first)

        center.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)

        #expect(engine.cacheModes == [.reduced])
        #expect(engine.releases == 0)
        #expect(runtime.state == .loaded)
        #expect(runtime.client != nil)
    }

    @Test func secondMemoryWarningUnloadsAndReleasesTheEngine() async throws {
        let center = NotificationCenter()
        let loader = FakeBigModeLoader()
        let runtime = makeRuntime(loader, mlx: makeMLX(FakeLoader()), center: center)
        await runtime.load(model)
        let engine = try #require(loader.engines.first)

        center.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        center.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)

        #expect(runtime.state == .unloadedForMemory)
        #expect(runtime.client == nil)
        #expect(engine.releases == 1)
    }

    @Test func simulatorReasonWinsOnSimulator() {
        #if targetEnvironment(simulator)
        #expect(BigModeAvailability.reason(state: .loaded, status: .downloaded) == .simulatorUnsupported)
        #expect(BigModeAvailability.reason(state: .idle, status: .downloaded) == .simulatorUnsupported)
        #expect(BigModeAvailability.reason(state: .idle, status: .notDownloaded) == .simulatorUnsupported)
        #expect(BigModeAvailability.reason(state: .unloadedForMemory, status: .downloaded) == .simulatorUnsupported)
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

import AgentRunKit
import Foundation
import Observation
import PocketAgentCore
import UIKit

/// A loaded big-mode model: the token-level engine and its prompt builder.
struct LoadedBigModel: Sendable {
    let engine: any BigModeEngine
    let prompt: any BigModePromptBuilding
}

protocol BigModeLoading: Sendable {
    /// Loads from the local model directory only (never downloads).
    func load(_ model: BigModel, directory: URL) async throws -> LoadedBigModel
}

/// Holds at most one loaded big-mode engine (ADR-055). Screens call `load` before use.
/// The store's download status is not checked here: `BigModeAvailability` decides whether
/// big mode may be used (and on the simulator it never may), so tests can run fake engines.
@MainActor
@Observable
final class BigModeRuntime {
    enum State: Equatable {
        case idle
        case loading
        case loaded
        case unloadedForMemory
        case failed(String)
    }

    static let loadFailedText = "大物モードのモデルを読み込めませんでした。端末を再起動するか、モデルを削除して再ダウンロードしてください。"

    private(set) var state: State = .idle
    private(set) var client: (any LLMClient)?

    @ObservationIgnored private let store: BigModelStore
    @ObservationIgnored private let loader: any BigModeLoading
    @ObservationIgnored private let mlxRuntime: MLXRuntime
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var loadTask: Task<Result<LoadedBigModel, any Error>, Never>?
    @ObservationIgnored private var loadingRepoID: String?
    @ObservationIgnored private var loadedRepoID: String?
    @ObservationIgnored private var engine: (any BigModeEngine)?
    /// Set by the first memory warning after a load; the next one unloads.
    @ObservationIgnored private var cacheReduced = false
    @ObservationIgnored private var memoryObserver: BigModeObserverToken?

    init(
        store: BigModelStore,
        loader: any BigModeLoading,
        mlxRuntime: MLXRuntime,
        notificationCenter: NotificationCenter = .default
    ) {
        self.store = store
        self.loader = loader
        self.mlxRuntime = mlxRuntime
        let token = notificationCenter.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: nil
        ) { [weak self] _ in
            // UIKit posts this on the main thread; hop if someone posts elsewhere.
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.handleMemoryWarning() }
            } else {
                Task { @MainActor in self?.handleMemoryWarning() }
            }
        }
        memoryObserver = BigModeObserverToken(center: notificationCenter, token: token)
    }

    /// Loads `model` from its local directory. The MLX model is unloaded first (only one
    /// model fits in memory). A second call for the same model waits for the running load.
    func load(_ model: BigModel) async {
        if state == .loaded, loadedRepoID == model.repoID { return }
        if let running = loadTask, loadingRepoID == model.repoID {
            _ = await running.value
            return
        }
        cancelLoad()
        dropEngine()
        mlxRuntime.unload()
        generation += 1
        let current = generation
        state = .loading
        loadingRepoID = model.repoID
        let loader = loader
        let directory = HubBigModelDownloader.directory(of: model, at: store.baseDirectory)
        let task = Task<Result<LoadedBigModel, any Error>, Never> {
            do {
                return .success(try await loader.load(model, directory: directory))
            } catch {
                return .failure(error)
            }
        }
        loadTask = task
        let result = await task.value

        guard current == generation else {
            // Cancelled or superseded: an engine that loaded anyway is freed here.
            if case let .success(late) = result { late.engine.release() }
            return
        }
        loadTask = nil
        loadingRepoID = nil
        switch result {
        case let .success(loaded):
            engine = loaded.engine
            client = BigModeTextClient(engine: loaded.engine, prompt: loaded.prompt)
            loadedRepoID = model.repoID
            cacheReduced = false
            state = .loaded
        case .failure:
            // Fixed text only: the error may name files (design 7). MLX is not reloaded.
            state = .failed(Self.loadFailedText)
        }
    }

    func unload() {
        cancelLoad()
        dropEngine()
        state = .idle
    }

    /// First warning: shrink the cache and keep the model. Second: unload it.
    /// A warning during a load stops the load.
    func handleMemoryWarning() {
        switch state {
        case .loaded where !cacheReduced:
            cacheReduced = true
            engine?.setCacheMode(.reduced)
        case .loaded, .loading:
            unload()
            state = .unloadedForMemory
        case .idle, .unloadedForMemory, .failed:
            break
        }
    }

    /// Invalidates the running load; its result is discarded when it ends.
    private func cancelLoad() {
        generation += 1
        loadTask?.cancel()
        loadTask = nil
        loadingRepoID = nil
    }

    private func dropEngine() {
        let dropped = engine
        engine = nil
        client = nil
        loadedRepoID = nil
        cacheReduced = false
        dropped?.release()
    }
}

/// Why big mode cannot answer right now (nil = usable). Same shape as `MLXAvailability`:
/// the simulator is answered here, not by the runtime.
enum BigModeAvailability {
    static func reason(state: BigModeRuntime.State, status: BigModelStore.Status) -> ModelUnavailableReason? {
        #if targetEnvironment(simulator)
        return .simulatorUnsupported
        #else
        return deviceReason(state: state, status: status)
        #endif
    }

    /// Device mapping, separate so the simulator tests can cover it.
    /// `.idle`/`.failed` with the set downloaded returns nil: callers must `load()` first.
    static func deviceReason(state: BigModeRuntime.State, status: BigModelStore.Status) -> ModelUnavailableReason? {
        switch state {
        case .loaded:
            nil
        case .loading:
            .modelLoading
        case .unloadedForMemory:
            .unloadedForMemory
        case .idle, .failed:
            status == .downloaded ? nil : .modelNotDownloaded
        }
    }
}

/// Removes a block-based observer when the owner goes away.
private final class BigModeObserverToken: @unchecked Sendable {
    private let center: NotificationCenter
    private let token: any NSObjectProtocol

    init(center: NotificationCenter, token: any NSObjectProtocol) {
        self.center = center
        self.token = token
    }

    deinit { center.removeObserver(token) }
}

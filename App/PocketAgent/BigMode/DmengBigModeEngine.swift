import Foundation
import PocketAgentCore

/// The token-level adapter for the locally downloaded dmeng model (ADR-055).
final class DmengBigModeEngine: BigModeEngine, @unchecked Sendable {
    enum OpenError: Error, Equatable {
        case modelNotDownloaded
        case loadFailed
    }

    enum GenerationError: Error, Equatable {
        case released
        case invalidPrompt
        case notPrefilled
        case inferenceFailed
    }

    static var unavailableReason: ModelUnavailableReason? {
        #if targetEnvironment(simulator)
        return .simulatorUnsupported
        #else
        // CI links dmeng on both targets. Builds without it fail in open.
        return nil
        #endif
    }

    nonisolated static func defaultDirectory() -> URL {
        HubBigModelDownloader.directory(of: .phoneSmall, at: MLXModelStore.baseDirectory)
    }

    static func open(directory: URL) async throws -> DmengBigModeEngine {
        try await Task.detached { () throws -> DmengBigModeEngine in
            let path = directory.path(percentEncoded: false)
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory),
                  isDirectory.boolValue else {
                throw OpenError.modelNotDownloaded
            }
            #if canImport(dmeng)
            // Also attempt the open on the simulator so it reports corrupt files.
            // Default options let dmeng choose the profile and cache budget.
            guard let model = try? DmengModel(modelDir: path), model.vocab > 0 else {
                throw OpenError.loadFailed
            }
            return DmengBigModeEngine(model: model)
            #else
            throw OpenError.loadFailed
            #endif
        }.value
    }

    #if canImport(dmeng)
    private final class SequenceState {
        let model: DmengModel
        let initialCacheBytes: Int64
        // These fields are accessed only on model.queue.
        var logits: [Float]
        var history: [Int32] = []
        var pendingToken: Int32?
        var isPrefilled = false

        init(model: DmengModel) {
            self.model = model
            initialCacheBytes = model.info.cache_bytes
            logits = [Float](repeating: 0, count: model.vocab)
        }
    }

    // The lock protects ownership and orders cache changes with release. An in-flight
    // generation call retains its state until it leaves model.queue.
    private let stateLock = NSLock()
    private var state: SequenceState?

    private init(model: DmengModel) {
        state = SequenceState(model: model)
    }

    // BigModeTextClient calls prefill and nextToken from its detached generation task,
    // outside model.queue. Calling either from inside that queue would deadlock.
    func prefill(_ tokens: [Int]) throws {
        guard let state = stateLock.withLock({ self.state }) else { throw GenerationError.released }
        let model = state.model
        try model.queue.sync {
            state.isPrefilled = false
            state.history.removeAll(keepingCapacity: true)
            state.pendingToken = nil
            guard !tokens.isEmpty, tokens.count <= Int(Int32.max),
                  tokens.allSatisfy({ $0 >= 0 && $0 < model.vocab }) else {
                throw GenerationError.invalidPrompt
            }
            let ids = tokens.map { Int32($0) }
            guard let result = try? model.sync(ids, logits: &state.logits) else {
                throw GenerationError.inferenceFailed
            }
            guard !result.cancelled else { throw CancellationError() }
            state.isPrefilled = true
        }
    }

    func nextToken(sampling: BigModeSampling) throws -> Int {
        guard let state = stateLock.withLock({ self.state }) else { throw GenerationError.released }
        let model = state.model
        return try model.queue.sync {
            guard state.isPrefilled else { throw GenerationError.notPrefilled }
            if let token = state.pendingToken {
                guard let stepped = try? model.step(token, logits: &state.logits) else {
                    state.isPrefilled = false
                    throw GenerationError.inferenceFailed
                }
                guard stepped else { throw CancellationError() }
            }

            // dm_sampler accepts all three request settings. Keep its defaults for nil fields.
            var sampler = DmengSampler()
            sampler.temp = sampling.temperature ?? sampler.temp
            sampler.topP = sampling.topP ?? sampler.topP
            sampler.repetitionPenalty = sampling.repetitionPenalty ?? sampler.repetitionPenalty
            sampler.seed = 42 // Fixed seed so the same logits and history give a repeatable draw.
            let token = DmengModel.sample(state.logits, vocab: model.vocab, sampler, history: state.history)
            guard token >= 0, Int(token) < model.vocab else {
                state.isPrefilled = false
                throw GenerationError.inferenceFailed
            }
            state.history.append(token)
            // Feed this token only if the client asks for another one. A stop token
            // or the final token at the length limit needs no further step.
            state.pendingToken = token
            return Int(token)
        }
    }

    func setCacheMode(_ mode: BigModeCacheMode) {
        stateLock.withLock {
            guard let state else { return }
            // These C calls can run during inference. The upstream app trims by the
            // shortfall with a 0.9 GB floor. Our first warning uses a single half-budget
            // cut with half that floor, so it needs no shortfall estimate.
            switch mode {
            case .reduced:
                state.model.pauseSpareMemory()
                state.model.setCacheBytes(max(state.initialCacheBytes / 2, 450_000_000))
            case .normal:
                state.model.setCacheBytes(state.initialCacheBytes)
            }
        }
    }

    func release() {
        // Drop ownership under the lock, then let dm_close run outside it.
        let released = stateLock.withLock {
            let previous = state
            state = nil
            return previous
        }
        withExtendedLifetime(released) {}
    }
    #else
    // Keep the protocol type available even when open cannot construct an engine.
    private init() {}

    func prefill(_ tokens: [Int]) throws { throw GenerationError.released }
    func nextToken(sampling: BigModeSampling) throws -> Int { throw GenerationError.released }
    func setCacheMode(_ mode: BigModeCacheMode) {}
    func release() {}
    #endif
}

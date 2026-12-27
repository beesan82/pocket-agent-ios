enum GemmaIrodoriValidationMode: String, CaseIterable, Identifiable, Sendable {
    case staged
    case concurrent

    /// Staged execution exists for the memory Irodori needs. chibi-tts is small enough to stay loaded
    /// beside Gemma, so it speaks while the text is still being generated (ADR-066).
    static func `default`(speech: GemmaSpeechEngine) -> Self {
        switch speech {
        case .irodori: .staged
        case .chibi: .concurrent
        }
    }

    static let irodoriEstimateBytes: Int64 = 1_567_663_063 // Approx. 1.46 GiB
    private static let safetyMarginBytes: Int64 = 512 * 1_048_576

    var id: Self { self }

    var label: String {
        switch self {
        case .staged: "段階実行"
        case .concurrent: "同時常駐"
        }
    }

    func requiredBytes(speech: GemmaSpeechEngine) -> Int64 {
        let gemma = MLXModelRegistry.gemma4E2B.approxBytes
        let voice = speech.estimateBytes
        let modelBytes = self == .staged ? max(gemma, voice) : gemma + voice
        return modelBytes + Self.safetyMarginBytes
    }

    enum Step: Equatable {
        case loadGemma, generate, releaseGemma, speak, generateAndSpeak
    }

    var steps: [Step] {
        switch self {
        case .staged: [.loadGemma, .generate, .releaseGemma, .speak]
        case .concurrent: [.loadGemma, .generateAndSpeak]
        }
    }
}

/// The speech engine of the validation run. chibi-tts is the default since its device check;
/// Irodori stays selectable (ADR-066).
enum GemmaSpeechEngine: String, CaseIterable, Identifiable, Sendable {
    case irodori
    case chibi

    static let `default`: Self = .chibi
    /// What chibi-tts adds on top of Gemma while both stay loaded (ADR-066). Models of about 10 MB and
    /// about 21 MB in use in the spike (docs/chibi-tts-spike-2026-12-20.md), rounded up.
    /// 仮値：同時常駐での増分は実機で未測定。測ったら、その結果に合わせて見直す。
    static let chibiEstimateBytes: Int64 = 64 * 1_048_576

    var id: Self { self }

    var label: String {
        switch self {
        case .irodori: "Irodori TTS v5"
        case .chibi: "chibi-tts"
        }
    }

    /// For the phase names and advice after a failure.
    var shortName: String {
        switch self {
        case .irodori: "Irodori"
        case .chibi: "chibi"
        }
    }

    var estimateBytes: Int64 {
        switch self {
        case .irodori: GemmaIrodoriValidationMode.irodoriEstimateBytes
        case .chibi: Self.chibiEstimateBytes
        }
    }
}

enum GemmaIrodoriStopReason: String, Equatable {
    case preflightInsufficient = "preflight_insufficient"
    case repeatedWarning = "repeated_memory_warning"
    case belowMemoryFloor = "below_memory_floor"
    case cancelled
    case executionFailed = "execution_failed"
}

struct GemmaIrodoriMemoryPolicy {
    static let minimumRunningBytes: Int64 = 128 * 1_048_576

    enum Action: Equatable {
        case proceed
        case clearCache
        case stop(GemmaIrodoriStopReason)
    }

    private enum State {
        case preparing
        case running
        case stopped(GemmaIrodoriStopReason)
    }

    private var state = State.preparing
    private(set) var warningCount = 0
    private(set) var cacheClearCount = 0
    private(set) var minimumAvailableBytes: Int64?

    mutating func preflight(
        mode: GemmaIrodoriValidationMode, speech: GemmaSpeechEngine, availableBytes: Int64
    ) -> Action {
        if case .stopped(let reason) = state { return .stop(reason) }
        record(availableBytes)
        guard availableBytes >= mode.requiredBytes(speech: speech) else { return stop(.preflightInsufficient) }
        state = .running
        return .proceed
    }

    mutating func observe(availableBytes: Int64, warning: Bool) -> Action {
        if case .stopped(let reason) = state { return .stop(reason) }
        record(availableBytes)
        if warning { warningCount += 1 }

        if case .running = state, availableBytes < Self.minimumRunningBytes {
            return stop(.belowMemoryFloor)
        }
        if warningCount >= 2 { return stop(.repeatedWarning) }
        if warning {
            cacheClearCount += 1
            return .clearCache
        }
        return .proceed
    }

    private mutating func record(_ bytes: Int64) {
        minimumAvailableBytes = min(minimumAvailableBytes ?? bytes, bytes)
    }

    private mutating func stop(_ reason: GemmaIrodoriStopReason) -> Action {
        state = .stopped(reason)
        return .stop(reason)
    }
}

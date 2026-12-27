enum GemmaIrodoriValidationMode: String, CaseIterable, Identifiable, Sendable {
    case staged
    case concurrent

    static let `default`: Self = .staged
    static let irodoriEstimateBytes: Int64 = 1_567_663_063 // Approx. 1.46 GiB
    private static let safetyMarginBytes: Int64 = 512 * 1_048_576

    var id: Self { self }

    var label: String {
        switch self {
        case .staged: "段階実行"
        case .concurrent: "同時常駐"
        }
    }

    var requiredBytes: Int64 {
        let gemma = MLXModelRegistry.gemma4E2B.approxBytes
        let irodori = Self.irodoriEstimateBytes
        let modelBytes = self == .staged ? max(gemma, irodori) : gemma + irodori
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

    mutating func preflight(mode: GemmaIrodoriValidationMode, availableBytes: Int64) -> Action {
        if case .stopped(let reason) = state { return .stop(reason) }
        record(availableBytes)
        guard availableBytes >= mode.requiredBytes else { return stop(.preflightInsufficient) }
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

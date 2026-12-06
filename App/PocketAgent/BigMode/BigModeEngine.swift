import Foundation

/// Sampling settings handed to the engine for each token (ADR-055, design 3a).
/// They come from the request's `extraFields` (the `LocalGeneration` keys) and are passed
/// through unchanged: the upstream defaults have not been read yet, so nothing is tuned here.
/// A field is nil when the request did not set it. The concrete dmeng engine (stage 3b) drops
/// whatever `stepSample` does not accept, and says so in a comment there.
struct BigModeSampling: Sendable, Equatable {
    var temperature: Double?
    var topP: Double?
    var repetitionPenalty: Double?
}

/// How much KV cache the engine may keep. `reduced` is set on the first memory warning.
enum BigModeCacheMode: Sendable, Equatable {
    case normal
    case reduced
}

/// One loaded big-mode model at the token level, shaped after DmengKit: prefill a prompt,
/// then make one token at a time. The concrete dmeng engine is written in stage 3b.
protocol BigModeEngine: Sendable {
    /// Starts a new sequence with `tokens` (any earlier sequence state is dropped).
    func prefill(_ tokens: [Int]) throws
    /// Makes the next token. Synchronous and not interruptible (one C call in dmeng):
    /// callers stop between tokens, never inside one.
    func nextToken(sampling: BigModeSampling) throws -> Int
    func setCacheMode(_ mode: BigModeCacheMode)
    /// Frees the model. Called once, when the runtime drops it.
    func release()
}

/// Order, look-ahead and cancellation of the read-aloud run (ADR-064, ADR-066). Free of the speech
/// engines and the audio session, so the simulator tests cover it.
@MainActor
enum SpeechPipeline {
    /// Speaks the segments in stream order and starts with the first one, without waiting for the
    /// stream to end. When playback catches up with the stream, it waits for the next segment.
    ///
    /// The group holds at most one child, the current playback, so synthesis stays serial and runs
    /// one segment ahead. Playback errors surface only after a synthesis or at the end, never inside
    /// `synthesize`. Cancelling the caller or a failed synthesis cancels the playback too.
    ///
    /// `synthesize` returns nil for a segment that has nothing to play.
    static func run<Audio: Sendable>(
        _ ids: AsyncStream<Int>,
        synthesize: @MainActor (Int) async throws -> Audio?,
        play: @escaping @MainActor (Int, Audio) async throws -> Void
    ) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            for await id in ids {
                try Task.checkCancellation()
                guard let audio = try await synthesize(id) else { continue }
                _ = try await group.next()
                try Task.checkCancellation()
                group.addTask { try await play(id, audio) }
            }
            try await group.waitForAll()
        }
        // A cancelled stream just ends: do not report that as a finished run.
        try Task.checkCancellation()
    }

    /// Runs generation and speech side by side. The first error cancels the other side, and the call
    /// returns only after both have ended.
    static func together(
        generate: @escaping @MainActor () async throws -> Void,
        speak: @escaping @MainActor () async throws -> Void
    ) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await generate() }
            group.addTask { try await speak() }
            for try await _ in group {}
        }
    }
}

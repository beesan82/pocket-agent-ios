import Testing
@testable import PocketAgent

/// ADR-066: speech starts from the first finished segment while the text is still being generated.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct SpeechPipelineTests {
    private struct SynthesisFailed: Error {}
    private struct GenerationFailed: Error {}

    /// Records the calls in order. Playback of an id lasts until the test releases it.
    @MainActor
    private final class Recorder {
        var events: [String] = []
        var released: Set<Int> = []

        func synthesize(_ id: Int) async throws -> Int? {
            events.append("synthesize \(id)")
            await Task.yield()
            try Task.checkCancellation()
            return id * 10
        }

        func play(_ id: Int, _ audio: Int) async throws {
            events.append("play \(id):\(audio)")
            while !released.contains(id) { try await Task.sleep(for: .milliseconds(1)) }
            events.append("end \(id)")
        }

        func wait(for event: String) async throws {
            while !events.contains(event) { try await Task.sleep(for: .milliseconds(1)) }
        }
    }

    /// Long enough for a wrong implementation to take its next step.
    private func settle() async throws {
        try await Task.sleep(for: .milliseconds(30))
    }

    @Test func playsTheFirstSegmentWhileTheStreamIsStillOpen() async throws {
        let recorder = Recorder()
        let (ids, queue) = AsyncStream<Int>.makeStream()
        let run = Task { try await SpeechPipeline.run(ids, synthesize: recorder.synthesize, play: recorder.play) }

        queue.yield(0)
        try await recorder.wait(for: "play 0:0")

        recorder.released = [0]
        queue.finish()
        try await run.value
        #expect(recorder.events == ["synthesize 0", "play 0:0", "end 0"])
    }

    @Test func waitsForTheNextSegmentWhenPlaybackCatchesUpWithGeneration() async throws {
        let recorder = Recorder()
        recorder.released = [0, 1]
        let (ids, queue) = AsyncStream<Int>.makeStream()
        let run = Task { try await SpeechPipeline.run(ids, synthesize: recorder.synthesize, play: recorder.play) }

        queue.yield(0)
        try await recorder.wait(for: "end 0")
        try await settle()
        #expect(recorder.events == ["synthesize 0", "play 0:0", "end 0"])

        queue.yield(1)
        queue.finish()
        try await run.value
        #expect(recorder.events == ["synthesize 0", "play 0:0", "end 0", "synthesize 1", "play 1:10", "end 1"])
    }

    @Test func keepsTheOrderAndSynthesizesOnlyOneSegmentAhead() async throws {
        let recorder = Recorder()
        let (ids, queue) = AsyncStream<Int>.makeStream()
        for id in 0..<3 { queue.yield(id) }
        queue.finish()
        let run = Task { try await SpeechPipeline.run(ids, synthesize: recorder.synthesize, play: recorder.play) }

        try await recorder.wait(for: "synthesize 1")
        try await settle()
        #expect(!recorder.events.contains("synthesize 2"))
        #expect(!recorder.events.contains("play 1:10"))

        recorder.released = [0, 1, 2]
        try await run.value
        let synthesis = recorder.events.filter { $0.hasPrefix("synthesize") }
        #expect(synthesis == ["synthesize 0", "synthesize 1", "synthesize 2"])
        // One playback at a time.
        let playback = recorder.events.filter { !$0.hasPrefix("synthesize") }
        #expect(playback == ["play 0:0", "end 0", "play 1:10", "end 1", "play 2:20", "end 2"])
    }

    @Test func skipsASegmentWithoutAudio() async throws {
        let recorder = Recorder()
        recorder.released = [0, 1, 2]
        let (ids, queue) = AsyncStream<Int>.makeStream()
        for id in 0..<3 { queue.yield(id) }
        queue.finish()

        try await SpeechPipeline.run(
            ids, synthesize: { id in try await id == 1 ? nil : recorder.synthesize(id) }, play: recorder.play)

        #expect(recorder.events.filter { $0.hasPrefix("play") } == ["play 0:0", "play 2:20"])
    }

    @Test func cancellingStopsPlaybackAndEverythingQueued() async throws {
        let recorder = Recorder()
        let (ids, queue) = AsyncStream<Int>.makeStream()
        for id in 0..<4 { queue.yield(id) }
        let run = Task { try await SpeechPipeline.run(ids, synthesize: recorder.synthesize, play: recorder.play) }
        // Playing 0, with 1 synthesized ahead.
        try await recorder.wait(for: "synthesize 1")

        run.cancel()

        await #expect(throws: CancellationError.self) { try await run.value }
        let atStop = recorder.events
        recorder.released = [0, 1, 2, 3]
        try await settle()
        #expect(recorder.events == atStop)
        #expect(!atStop.contains("end 0"))
        #expect(!atStop.contains("synthesize 2"))
    }

    @Test func cancellingWhileWaitingForGenerationEndsTheRun() async throws {
        let recorder = Recorder()
        let (ids, queue) = AsyncStream<Int>.makeStream()
        let run = Task { try await SpeechPipeline.run(ids, synthesize: recorder.synthesize, play: recorder.play) }
        try await settle()

        run.cancel()

        await #expect(throws: CancellationError.self) { try await run.value }
        #expect(recorder.events.isEmpty)
        queue.finish()
    }

    @Test func aFailedSynthesisStopsThePlayingSegment() async throws {
        let recorder = Recorder()
        let (ids, queue) = AsyncStream<Int>.makeStream()
        queue.yield(0)
        queue.yield(1)
        queue.finish()

        await #expect(throws: SynthesisFailed.self) {
            try await SpeechPipeline.run(ids, synthesize: { id in
                if id == 1 {
                    try await recorder.wait(for: "play 0:0")
                    throw SynthesisFailed()
                }
                return try await recorder.synthesize(id)
            }, play: recorder.play)
        }
        // Playback was never released, so returning at all means it was cancelled.
        #expect(!recorder.events.contains("end 0"))
    }

    // MARK: Generation and speech together

    @Test func generationAndSpeechOverlap() async throws {
        let recorder = Recorder()
        recorder.released = [0, 1]
        let (ids, queue) = AsyncStream<Int>.makeStream()

        try await SpeechPipeline.together(generate: {
            queue.yield(0)
            // Would never return if speech waited for the end of the generation.
            try await recorder.wait(for: "play 0:0")
            recorder.events.append("generated")
            queue.yield(1)
            queue.finish()
        }, speak: {
            try await SpeechPipeline.run(ids, synthesize: recorder.synthesize, play: recorder.play)
        })

        let generated = try #require(recorder.events.firstIndex(of: "generated"))
        let first = try #require(recorder.events.firstIndex(of: "play 0:0"))
        let second = try #require(recorder.events.firstIndex(of: "play 1:10"))
        #expect(first < generated)
        #expect(generated < second)
    }

    @Test func aFailureOnEitherSideCancelsTheOther() async {
        await #expect(throws: GenerationFailed.self) {
            try await SpeechPipeline.together(
                generate: { throw GenerationFailed() },
                speak: { try await Task.sleep(for: .seconds(3_600)) })
        }
        await #expect(throws: SynthesisFailed.self) {
            try await SpeechPipeline.together(
                generate: { try await Task.sleep(for: .seconds(3_600)) },
                speak: { throw SynthesisFailed() })
        }
    }

    @Test func cancellingStopsGenerationAndSpeech() async throws {
        let recorder = Recorder()
        let run = Task {
            try await SpeechPipeline.together(generate: {
                recorder.events.append("generate")
                do {
                    try await Task.sleep(for: .seconds(3_600))
                } catch {
                    recorder.events.append("generation stopped")
                    throw error
                }
            }, speak: {
                recorder.events.append("speak")
                do {
                    try await Task.sleep(for: .seconds(3_600))
                } catch {
                    recorder.events.append("speech stopped")
                    throw error
                }
            })
        }
        try await recorder.wait(for: "generate")
        try await recorder.wait(for: "speak")

        run.cancel()

        await #expect(throws: CancellationError.self) { try await run.value }
        #expect(recorder.events.contains("generation stopped"))
        #expect(recorder.events.contains("speech stopped"))
    }
}

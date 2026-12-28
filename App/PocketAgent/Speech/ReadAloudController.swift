import Foundation
import Observation

/// Turns one segment into 24 kHz mono samples; empty when nothing in it can be read.
protocol SpeechSynthesizing: Sendable {
    func samples(for text: String, voice: ChibiVoice) async throws -> [Float]
}

extension ChibiSpeaker: SpeechSynthesizing {
    func samples(for text: String, voice: ChibiVoice) async throws -> [Float] {
        try speak(text, voice: voice).samples
    }
}

/// Plays one segment at a time. `stop()` ends the sound before it returns.
@MainActor
protocol SpeechAudioPlaying: AnyObject, Sendable {
    var onInterrupted: (@MainActor () -> Void)? { get set }
    func play(_ samples: [Float], started: () -> Void) async throws
    func stop()
}

/// Reads chat replies and journal summaries aloud with chibi-tts, on the device only (ADR-067).
/// One reading at a time: a new one stops the one before. Nothing that is read is logged.
@MainActor
@Observable
final class ReadAloudController {
    enum Unavailable: Equatable {
        case modelNotDownloaded
        /// The microphone is in use (a meeting or voice input): playback would cut the recording off.
        case recording
        case failed

        var userMessage: String {
            switch self {
            case .modelNotDownloaded: "読み上げには声のモデルが必要です"
            case .recording: "録音中は読み上げません"
            case .failed: "読み上げできませんでした"
            }
        }
    }

    enum State: Equatable {
        case idle
        case speaking
        case unavailable(Unavailable)
    }

    static let shared = ReadAloudController()

    private(set) var state = State.idle

    @ObservationIgnored private let modelDirectory: @MainActor () -> URL?
    @ObservationIgnored private let isRecording: @MainActor () -> Bool
    @ObservationIgnored private let load: @MainActor (URL) async throws -> any SpeechSynthesizing
    @ObservationIgnored private let makePlayer: @MainActor (SpeechPlaybackKind) -> any SpeechAudioPlaying

    /// Kept after the first load and reused by every later reading.
    @ObservationIgnored private var engine: (any SpeechSynthesizing)?
    @ObservationIgnored private var loading: Task<any SpeechSynthesizing, any Error>?
    @ObservationIgnored private var player: (any SpeechAudioPlaying)?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var queue: AsyncStream<Int>.Continuation?
    /// Identifies the current reading, so a stopped one that ends late cannot touch the next.
    @ObservationIgnored private var runID = 0

    /// A reply is being generated and `feed` is accepted.
    @ObservationIgnored private var followsReply = false
    @ObservationIgnored private var received = ""
    @ObservationIgnored private var segmenter = SpeechSegmenter()
    /// The cleaned segments by id; nil once the reply was rewritten without that segment.
    @ObservationIgnored private var segments: [String?] = []
    /// The ids of the current text's segments, in reading order.
    @ObservationIgnored private var currentIDs: [Int] = []

    init(
        modelDirectory: @escaping @MainActor () -> URL? = { ChibiModelStore.shared.readyDirectory },
        isRecording: @escaping @MainActor () -> Bool = { SpeechCapture.holdsAudioSession },
        load: @escaping @MainActor (URL) async throws -> any SpeechSynthesizing = {
            try await ChibiSpeaker.load(directory: $0)
        },
        makePlayer: @escaping @MainActor (SpeechPlaybackKind) -> any SpeechAudioPlaying = {
            SpeechAudioPlayer(sampleRate: Double(ChibiSpeaker.sampleRate), kind: $0)
        }
    ) {
        self.modelDirectory = modelDirectory
        self.isRecording = isRecording
        self.load = load
        self.makePlayer = makePlayer
    }

    // MARK: A reply that is still being generated

    /// Starts following a new reply. Without this call `feed` does nothing, so a reading the user
    /// stopped does not start again with the next piece of the same reply.
    func beginReply(voice: ChibiVoice) {
        guard start(voice: voice, kind: .automatic) else { return }
        followsReply = true
    }

    /// `cumulativeText` is the reply so far. Only what is new since the last call is read. When the
    /// model rewrote its reply, reading goes on from the first segment that differs.
    func feed(cumulativeText: String) {
        guard followsReply, cumulativeText != received else { return }
        if cumulativeText.hasPrefix(received) {
            enqueue(segmenter.append(String(cumulativeText.dropFirst(received.count))))
        } else {
            replaceText(with: cumulativeText)
        }
        received = cumulativeText
    }

    /// The reply is complete: reads the rest of it and then ends.
    func finish() {
        guard followsReply else { return }
        followsReply = false
        enqueue(segmenter.flush())
        queue?.finish()
    }

    // MARK: A finished text

    func speak(text: String, voice: ChibiVoice) {
        guard start(voice: voice, kind: .explicit) else { return }
        enqueue(segmenter.append(text))
        enqueue(segmenter.flush())
        queue?.finish()
    }

    /// Ends everything at once: waiting for text, synthesis, look-ahead and sound. The model stays loaded.
    func stop() {
        runID += 1
        task?.cancel()
        end(.idle)
    }

    // MARK: - Private

    /// Stops the previous reading and prepares a new one. False when nothing can be read now.
    private func start(voice: ChibiVoice, kind: SpeechPlaybackKind) -> Bool {
        stop()
        guard !isRecording() else {
            state = .unavailable(.recording)
            return false
        }
        guard let directory = modelDirectory() else {
            engine = nil
            state = .unavailable(.modelNotDownloaded)
            return false
        }
        received = ""
        segmenter = SpeechSegmenter()
        segments = []
        currentIDs = []
        let (ids, queue) = AsyncStream<Int>.makeStream()
        self.queue = queue
        let id = runID
        // Loads right away, in parallel with the generation, so the first sentence need not wait for it.
        task = Task { await run(id, ids: ids, voice: voice, directory: directory, kind: kind) }
        return true
    }

    private func run(_ id: Int, ids: AsyncStream<Int>, voice: ChibiVoice, directory: URL, kind: SpeechPlaybackKind) async {
        var result = State.idle
        do {
            let engine = try await loadedEngine(from: directory)
            try Task.checkCancellation()
            let player = makePlayer(kind)
            player.onInterrupted = { [weak self] in self?.stop() }
            self.player = player
            try await SpeechPipeline.run(ids, synthesize: { (index: Int) async throws -> [Float]? in
                try await self.synthesize(index, voice: voice, engine: engine)
            }, play: { _, samples in
                try await player.play(samples) {}
            })
        } catch is CancellationError {
            // Stopped.
        } catch {
            // The error itself is neither shown nor logged. The next reading tries once more.
            result = .unavailable(.failed)
        }
        guard id == runID else { return }
        end(result)
    }

    /// The loaded model, or the load already under way. A stopped reading does not cancel the load.
    private func loadedEngine(from directory: URL) async throws -> any SpeechSynthesizing {
        if let engine { return engine }
        let current: Task<any SpeechSynthesizing, any Error>
        if let loading {
            current = loading
        } else {
            let load = load
            current = Task { try await load(directory) }
            loading = current
        }
        defer { loading = nil }
        let loaded = try await current.value
        engine = loaded
        return loaded
    }

    /// nil for a segment that is no longer part of the reply or has nothing to read.
    private func synthesize(
        _ index: Int, voice: ChibiVoice, engine: any SpeechSynthesizing
    ) async throws -> [Float]? {
        guard segments.indices.contains(index), let text = segments[index] else { return nil }
        let samples = try await engine.samples(for: text, voice: voice)
        return samples.isEmpty ? nil : samples
    }

    private func enqueue(_ parts: [String]) {
        for part in parts {
            let id = segments.count
            segments.append(SpeechText.clean(part))
            currentIDs.append(id)
            state = .speaking
            queue?.yield(id)
        }
    }

    /// Keeps the leading segments both texts share, drops the others that were not read yet.
    private func replaceText(with text: String) {
        var fresh = SpeechSegmenter()
        let parts = fresh.append(text)
        let kept = zip(currentIDs, parts)
            .prefix(while: { segments[$0.0] == SpeechText.clean($0.1) }).count
        for id in currentIDs.dropFirst(kept) { segments[id] = nil }
        currentIDs.removeSubrange(kept...)
        segmenter = fresh
        enqueue(Array(parts.dropFirst(kept)))
    }

    private func end(_ newState: State) {
        followsReply = false
        queue?.finish()
        queue = nil
        task = nil
        player?.stop()
        player = nil
        state = newState
    }
}

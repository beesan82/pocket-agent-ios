#if !targetEnvironment(simulator)
import Foundation
import IrodoriTTSV5
import MLX
import MLXFoundationModels
import MLXHuggingFace
import MLXLLM
import MLXLMCommon
import Observation
import Tokenizers

@MainActor
@Observable
final class GemmaIrodoriValidationRun {
    static let shared = GemmaIrodoriValidationRun()

    private init() {}

    enum Voice: String, CaseIterable, Identifiable, Sendable {
        case normal = "通常"
        case calm = "落ち着いた"
        case whisper = "ささやき"

        var id: Self { self }
    }

    /// The engine and voice that read the generated sentences. Irodori is the default (ADR-058).
    enum SpeechSource: Sendable {
        case irodori(directory: URL, voice: Voice)
        case chibi(directory: URL, voice: ChibiVoice)

        var engine: GemmaSpeechEngine {
            switch self {
            case .irodori: .irodori
            case .chibi: .chibi
            }
        }
    }

    enum SentenceState: String {
        case queued = "合成待ち"
        case synthesizing = "合成中"
        /// Synthesized ahead while the previous sentence is still playing.
        case ready = "再生待ち"
        case playing = "再生中"
        case finished = "完了"
        case interrupted = "中断"
        /// chibi-yomi could not read the sentence; nothing was played.
        case skipped = "読めないためスキップ"
    }

    struct Sentence: Identifiable {
        let id: Int
        let text: String
        var state = SentenceState.queued
        var rtf: Double?
        var audioSeconds: Double?
    }

    struct Measurements {
        var load: Double?
        var firstToken: Double?
        /// Seconds from the same origin as `firstToken` and `firstPlayback`.
        var generationDone: Double?
        var speakStart: Double?
        /// SDK metrics of the first synthesized segment, in seconds.
        var firstLoad: Double?
        var firstSynthesis: Double?
        var firstPlayback: Double?
        var tokensPerSecond: Double?
        var tokens: Int?
        var processPeak: UInt64?
        var mlxMax: Int64?
        var receivedChunkAfterSynthesisStarted = false
        // chibi-tts only: model load time, available memory around the load, unreadable sentences.
        var speechLoad: Double?
        var availableBeforeSpeechLoad: Int64?
        var availableAfterSpeechLoad: Int64?
        var skippedSentences: Int?
    }

    typealias Phase = GemmaIrodoriPhase

    struct Stop {
        let phase: Phase
        let reason: GemmaIrodoriStopReason
        /// Set only for `.executionFailed`.
        var failure: GemmaIrodoriErrorSummary?
    }

    private(set) var active = false
    private(set) var stopping = false
    private(set) var status = "待機中"
    private(set) var output = ""
    private(set) var sentences: [Sentence] = []
    private(set) var measurements = Measurements()

    private(set) var mode: GemmaIrodoriValidationMode?
    private(set) var speechEngine: GemmaSpeechEngine?
    private(set) var preflightAvailableBytes: Int64?
    private(set) var memory = GemmaIrodoriMemoryPolicy()
    private(set) var stopResult: Stop?

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var container: ModelContainer?
    @ObservationIgnored private var synthesisEngine: IrodoriV5Engine?
    @ObservationIgnored private var chibiSpeaker: ChibiSpeaker?
    @ObservationIgnored private var synthesisStarted = false
    @ObservationIgnored private var player: ValidationAudioPlayer?
    @ObservationIgnored private var phase = Phase.preparing

    func start(
        prompt: String, speech: SpeechSource, mode: GemmaIrodoriValidationMode,
        gemma: URL, runtime: MLXRuntime, log: MeasurementLog
    ) {
        guard !active else { return }
        active = true
        stopping = false
        self.mode = mode
        speechEngine = speech.engine
        stopResult = nil
        preflightAvailableBytes = nil
        output = ""
        sentences = []
        measurements = Measurements()
        memory = GemmaIrodoriMemoryPolicy()
        synthesisStarted = false
        phase = .preparing
        status = "準備中"
        task = Task {
            await perform(prompt: prompt, speech: speech, mode: mode, gemma: gemma, runtime: runtime)
            for index in sentences.indices
            where sentences[index].state != .finished && sentences[index].state != .skipped {
                sentences[index].state = .interrupted
            }
            log.append(logLine())
            stopping = false
            active = false
            task = nil
        }
    }

    func stop() {
        requestStop(.cancelled)
    }

    func leave() {
        stop()
    }

    func memoryWarning() {
        guard active, !stopping else { return }
        sampleMemory(warning: true)
    }

    func releaseModelsAndWait() async {
        leave()
        await task?.value
    }

    private func requestStop(_ reason: GemmaIrodoriStopReason) {
        guard active, !stopping else { return }
        stopResult = Stop(phase: phase, reason: reason)
        stopping = true
        status = "停止処理中"
        task?.cancel()
        player?.stop()
    }

    private func perform(
        prompt: String, speech: SpeechSource, mode: GemmaIrodoriValidationMode,
        gemma: URL, runtime: MLXRuntime
    ) async {
        let previousCacheLimit = Memory.cacheLimit
        Memory.cacheLimit = min(previousCacheLimit, 64 * 1_048_576)
        defer { Memory.cacheLimit = previousCacheLimit }

        do {
            try Task.checkCancellation()
            await runtime.unloadAndWait()
            await MLXLanguageModel.evictAll()
            try Task.checkCancellation()
            Memory.clearCache()

            phase = .preflight
            let available = DeviceProbes.availableMemoryBytes()
            preflightAvailableBytes = available
            if case .stop(let reason) = memory.preflight(
                mode: mode, speech: speech.engine, availableBytes: available) {
                requestStop(reason)
            }
            try Task.checkCancellation()
            try await execute(prompt: prompt, speech: speech, mode: mode, gemma: gemma)
            try Task.checkCancellation()
        } catch {
            if stopResult == nil {
                // Record the phase before cleanup, with a sanitized summary of the error (ADR-061).
                stopResult = Stop(phase: phase, reason: .executionFailed,
                                  failure: GemmaIrodoriErrorSummary(error, phase: phase))
            }
        }

        stopping = true
        player?.stop()
        player = nil
        container = nil
        if let engine = synthesisEngine {
            synthesisEngine = nil
            await engine.unload()
        }
        // The handles are released with the last reference to the actor.
        chibiSpeaker = nil
        Memory.clearCache()

        switch stopResult?.reason {
        case nil: status = "完了"
        case .preflightInsufficient: status = "可用メモリが必要見積もりを下回っています"
        case .repeatedWarning: status = "2 回目のメモリ警告で停止"
        case .belowMemoryFloor: status = "可用メモリが実行中の下限を下回ったため停止"
        case .cancelled: status = "停止"
        case .executionFailed:
            if let stop = stopResult, let failure = stop.failure {
                status = stop.phase.failureStatus(failure, speech: speech.engine)
            } else {
                status = "実行に失敗しました"
            }
        }
    }

    private func execute(
        prompt: String, speech: SpeechSource, mode: GemmaIrodoriValidationMode, gemma: URL
    ) async throws {
        let sampler = Task {
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .milliseconds(200))
                    try Task.checkCancellation()
                    sampleMemory()
                } catch { break }
            }
        }
        let (stream, queue) = AsyncStream<Int>.makeStream()
        defer {
            queue.finish()
            sampler.cancel()
        }

        var startedAt = ContinuousClock.now
        for step in mode.steps {
            try Task.checkCancellation()
            switch step {
            case .loadGemma:
                phase = .gemmaLoad
                status = "Gemma を読み込み中"
                let start = ContinuousClock.now
                container = try await loadModelContainer(from: gemma, using: #huggingFaceTokenizerLoader())
                measurements.load = Self.seconds(since: start)
                startedAt = .now
            case .generate:
                phase = .generation
                status = "Gemma で生成中"
                try await generate(loadedGemma(), prompt: prompt, queue: queue, startedAt: startedAt)
            case .releaseGemma:
                phase = .gemmaRelease
                status = "Gemma を解放中"
                container = nil
                Memory.clearCache()
            case .speak:
                phase = .synthesis
                status = "読み上げ中"
                try await speak(stream, speech: speech, startedAt: startedAt)
            case .generateAndSpeak:
                phase = .concurrent
                status = "生成と読み上げ"
                try await generateAndSpeak(loadedGemma(), prompt: prompt, queue: queue, stream: stream,
                                           speech: speech, startedAt: startedAt)
            }
            sampleMemory()
        }
    }

    private struct MissingGemma: Error {}

    private func loadedGemma() throws -> ModelContainer {
        guard let container else { throw MissingGemma() }
        return container
    }

    private func generateAndSpeak(
        _ model: ModelContainer, prompt: String, queue: AsyncStream<Int>.Continuation,
        stream: AsyncStream<Int>, speech: SpeechSource, startedAt: ContinuousClock.Instant
    ) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                try await self.generate(model, prompt: prompt, queue: queue, startedAt: startedAt)
            }
            group.addTask {
                try await self.speak(stream, speech: speech, startedAt: startedAt)
            }
            // Drain both children and surface the first error so the other child is cancelled.
            for try await _ in group {}
        }
    }

    private func generate(
        _ model: ModelContainer, prompt: String,
        queue: AsyncStream<Int>.Continuation, startedAt: ContinuousClock.Instant
    ) async throws {
        defer { queue.finish() }
        try Task.checkCancellation()
        let input = try await model.prepare(input: UserInput(chat: [
            .system("読み上げ用に、日本語の短い文で答えてください。最初の一文は短くしてください。文末には句点を付け、Markdown は使わないでください。"),
            .user(prompt),
        ]))
        try Task.checkCancellation()
        let parameters = GenerateParameters(maxTokens: 256, temperature: 0.7, topP: 0.9)
        let (stream, generationTask) = try await model.perform(nonSendable: input) { context, input in
            let iterator = try TokenIterator(input: input, model: context.model, parameters: parameters)
            return generateTask(
                promptTokenCount: input.text.tokens.size, modelConfiguration: context.configuration,
                tokenizer: context.tokenizer, iterator: iterator, toolCallPolicy: parameters.toolCallPolicy)
        }
        var splitter = SentenceStreamSplitter()
        await withTaskCancellationHandler {
            for await event in stream {
                if Task.isCancelled { break }
                switch event {
                case let .chunk(chunk):
                    guard !chunk.isEmpty else { continue }
                    if measurements.firstToken == nil { measurements.firstToken = Self.seconds(since: startedAt) }
                    if synthesisStarted { measurements.receivedChunkAfterSynthesisStarted = true }
                    output += chunk
                    for sentence in splitter.append(chunk) { enqueue(sentence, in: queue) }
                case let .info(info):
                    measurements.tokensPerSecond = Self.finite(info.tokensPerSecond)
                    measurements.tokens = info.generationTokenCount
                    sampleMemory()
                case .toolCall, .rejectedToolCall:
                    break
                }
            }
            generationTask.cancel()
            await generationTask.value
        } onCancel: {
            generationTask.cancel()
        }
        try Task.checkCancellation()
        measurements.generationDone = Self.seconds(since: startedAt)
        if let sentence = splitter.flush() { enqueue(sentence, in: queue) }
    }

    private func enqueue(_ text: String, in queue: AsyncStream<Int>.Continuation) {
        guard !SpeechText.clean(text).isEmpty else { return }
        // Only the first sentence is split: it decides how long the user waits for the first sound.
        let segments = sentences.isEmpty ? SentenceStreamSplitter.splitLead(text) : [text]
        for segment in segments {
            let id = sentences.count
            sentences.append(Sentence(id: id, text: segment))
            queue.yield(id)
        }
    }

    private func speak(
        _ queue: AsyncStream<Int>, speech: SpeechSource, startedAt: ContinuousClock.Instant
    ) async throws {
        switch speech {
        case let .irodori(directory, voice):
            try await speakIrodori(queue, voice: voice, directory: directory, startedAt: startedAt)
        case let .chibi(directory, voice):
            try await speakChibi(queue, voice: voice, directory: directory, startedAt: startedAt)
        }
    }

    private func speakIrodori(
        _ queue: AsyncStream<Int>, voice: Voice, directory: URL, startedAt: ContinuousClock.Instant
    ) async throws {
        try Task.checkCancellation()
        measurements.speakStart = Self.seconds(since: startedAt)
        let engine = IrodoriV5Engine(modelDirectory: directory)
        synthesisEngine = engine
        let player = ValidationAudioPlayer()
        self.player = player

        // The group holds at most one child, the current playback, so synthesis stays serial and runs
        // one segment ahead. Playback errors surface only at `next()` or `waitForAll()`, where `phase`
        // is already `.playback`. Stopping or a failed synthesis cancels the child and its audio.
        try await withThrowingTaskGroup(of: Void.self) { group in
            for await id in queue {
                try Task.checkCancellation()
                let samples = try await synthesize(id, voice: voice, engine: engine)
                if mode == .staged { phase = .playback }
                sentences[id].state = .ready
                _ = try await group.next()
                try Task.checkCancellation()
                group.addTask {
                    try await self.play(samples, id: id, player: player, startedAt: startedAt)
                }
            }
            try await group.waitForAll()
        }
        try Task.checkCancellation()
    }

    private func synthesize(_ id: Int, voice: Voice, engine: IrodoriV5Engine) async throws -> [Float] {
        let text = SpeechText.clean(sentences[id].text)
        let request = IrodoriV5Request(
            text: voice == .whisper ? "<whisper>\(text)</whisper>" : text,
            style: voice == .calm ? "落ち着いた穏やかな話し方" : "",
            seed: 42, referenceURL: nil)
        if mode == .staged { phase = .synthesis }
        synthesisStarted = true
        sentences[id].state = .synthesizing
        sampleMemory()
        try Task.checkCancellation()
        let result = try await engine.synthesize(request)
        try Task.checkCancellation()

        if id == 0 {
            measurements.firstLoad = Self.finite(result.metrics.loadMS).map { $0 / 1000 }
            measurements.firstSynthesis = Self.finite(result.metrics.synthesisMS).map { $0 / 1000 }
        }
        sentences[id].rtf = Self.finite(result.metrics.rtf)
        sentences[id].audioSeconds = Self.finite(result.metrics.audioSeconds)
        if let peak = result.metrics.memory.peakBytes {
            measurements.processPeak = max(measurements.processPeak ?? peak, peak)
        }
        sampleMemory()
        try Task.checkCancellation()
        return result.samples
    }

    private func play(
        _ samples: [Float], id: Int, player: ValidationAudioPlayer, startedAt: ContinuousClock.Instant
    ) async throws {
        try await player.play(samples) {
            sentences[id].state = .playing
            if measurements.firstPlayback == nil {
                measurements.firstPlayback = Self.seconds(since: startedAt)
            }
        }
        try Task.checkCancellation()
        sentences[id].state = .finished
    }

    /// chibi-tts (ADR-058): RTF is synthesis time over audio length, measured here around the call.
    /// Memory is the existing sampling (available memory, MLX), plus the available memory around the load.
    private func speakChibi(
        _ queue: AsyncStream<Int>, voice: ChibiVoice, directory: URL, startedAt: ContinuousClock.Instant
    ) async throws {
        try Task.checkCancellation()
        measurements.availableBeforeSpeechLoad = DeviceProbes.availableMemoryBytes()
        let loadStart = ContinuousClock.now
        let speaker = try await ChibiSpeaker.load(directory: directory)
        chibiSpeaker = speaker
        measurements.speechLoad = Self.seconds(since: loadStart)
        measurements.availableAfterSpeechLoad = DeviceProbes.availableMemoryBytes()
        measurements.skippedSentences = 0
        let player = ValidationAudioPlayer(sampleRate: Double(ChibiSpeaker.sampleRate))
        self.player = player

        for await id in queue {
            try Task.checkCancellation()
            let text = SpeechText.clean(sentences[id].text)
            if mode == .staged { phase = .synthesis }
            synthesisStarted = true
            sentences[id].state = .synthesizing
            sampleMemory()
            try Task.checkCancellation()
            let start = ContinuousClock.now
            let result = try await speaker.speak(text, voice: voice)
            let synthesisSeconds = Self.seconds(since: start)
            try Task.checkCancellation()

            measurements.skippedSentences = (measurements.skippedSentences ?? 0) + result.skippedSentences
            sampleMemory()
            guard !result.samples.isEmpty else {
                sentences[id].state = .skipped
                continue
            }
            let audioSeconds = Double(result.samples.count) / Double(ChibiSpeaker.sampleRate)
            sentences[id].audioSeconds = audioSeconds
            sentences[id].rtf = Self.finite(synthesisSeconds / audioSeconds)
            try Task.checkCancellation()
            if mode == .staged { phase = .playback }
            try await player.play(result.samples) {
                sentences[id].state = .playing
                if measurements.firstPlayback == nil {
                    measurements.firstPlayback = Self.seconds(since: startedAt)
                }
            }
            try Task.checkCancellation()
            sentences[id].state = .finished
        }
    }

    private func sampleMemory(warning: Bool = false) {
        guard !stopping else { return }
        if let bytes = DeviceProbes.mlxActiveMemoryBytes() {
            measurements.mlxMax = max(measurements.mlxMax ?? bytes, bytes)
        }
        switch memory.observe(availableBytes: DeviceProbes.availableMemoryBytes(), warning: warning) {
        case .proceed: break
        case .clearCache: Memory.clearCache()
        case .stop(let reason): requestStop(reason)
        }
    }

    private func logLine() -> String {
        // Numbers and codes only (ADR-026). The Irodori line keeps its earlier tag and fields.
        var fields = [speechEngine == .chibi ? "gemma.chibi" : "gemma.irodori"]
        func add<T>(_ name: String, _ value: T?) {
            if let value { fields.append("\(name)=\(value)") }
        }
        add("load_s", measurements.load)
        add("first_chunk_s", measurements.firstToken)
        add("generation_done_s", measurements.generationDone)
        add("speak_start_s", measurements.speakStart)
        add("first_load_s", measurements.firstLoad)
        add("first_synthesis_s", measurements.firstSynthesis)
        add("first_playback_s", measurements.firstPlayback)
        add("tok_s", measurements.tokensPerSecond)
        add("generation_tokens", measurements.tokens)
        add("process_peak_bytes", measurements.processPeak)
        add("mlx_max_bytes", measurements.mlxMax)
        add("mode", mode?.rawValue)
        add("preflight_available_bytes", preflightAvailableBytes)
        add("required_estimate_bytes", mode?.requiredBytes(speech: speechEngine ?? .irodori))
        add("speech_load_s", measurements.speechLoad)
        add("available_before_speech_load_bytes", measurements.availableBeforeSpeechLoad)
        add("available_after_speech_load_bytes", measurements.availableAfterSpeechLoad)
        add("skipped_sentences", measurements.skippedSentences)
        add("stop_phase", stopResult?.phase.rawValue)
        add("stop_reason", stopResult?.reason.rawValue)
        fields += stopResult?.failure?.logFields ?? []
        add("available_min_bytes", memory.minimumAvailableBytes)
        add("memory_warnings", memory.warningCount)
        add("warning_cache_clears", memory.cacheClearCount)
        if measurements.receivedChunkAfterSynthesisStarted || measurements.tokens != nil {
            add("chunk_after_synthesis", measurements.receivedChunkAfterSynthesisStarted ? 1 : 0)
        }
        for sentence in sentences {
            add("s\(sentence.id + 1)_rtf", sentence.rtf)
            add("s\(sentence.id + 1)_audio_s", sentence.audioSeconds)
        }
        return fields.joined(separator: " ")
    }

    private static func finite(_ value: Double?) -> Double? {
        guard let value, value.isFinite else { return nil }
        return value
    }

    private static func seconds(since instant: ContinuousClock.Instant) -> Double {
        let parts = (ContinuousClock.now - instant).components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }
}
#endif

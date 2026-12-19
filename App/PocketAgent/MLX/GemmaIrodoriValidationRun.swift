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

    enum SentenceState: String {
        case queued = "合成待ち"
        case synthesizing = "合成中"
        case playing = "再生中"
        case finished = "完了"
        case interrupted = "中断"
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
        var firstPlayback: Double?
        var tokensPerSecond: Double?
        var tokens: Int?
        var processPeak: UInt64?
        var mlxMax: Int64?
        var availableMin: Int64?
        var memoryWarningPolicy = GemmaIrodoriMemoryWarningPolicy()
        var memoryWarnings: Int { memoryWarningPolicy.count }
        var receivedChunkAfterSynthesisStarted = false
    }

    private(set) var active = false
    private(set) var stopping = false
    private(set) var status = "待機中"
    private(set) var output = ""
    private(set) var sentences: [Sentence] = []
    private(set) var measurements = Measurements()

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var synthesisEngine: IrodoriV5Engine?
    @ObservationIgnored private var releasingEngine: Task<Void, Never>?
    @ObservationIgnored private var synthesisStarted = false
    @ObservationIgnored private var player: ValidationAudioPlayer?

    func start(prompt: String, voice: Voice, gemma: URL, irodori: URL, runtime: MLXRuntime, log: MeasurementLog) {
        guard !active else { return }
        active = true
        stopping = false
        output = ""
        sentences = []
        measurements = Measurements()
        synthesisStarted = false
        status = "準備中"
        task = Task {
            await releasingEngine?.value
            var previousCacheLimit: Int?
            do {
                try Task.checkCancellation()
                runtime.unload()
                await MLXLanguageModel.evictAll()
                try Task.checkCancellation()
                previousCacheLimit = Memory.cacheLimit
                Memory.cacheLimit = 64 * 1024 * 1024
                Memory.clearCache()
                try await execute(prompt: prompt, voice: voice, gemma: gemma, irodori: irodori)
                try Task.checkCancellation()
                status = "完了"
            } catch {
                if !Task.isCancelled {
                    status = "実行に失敗しました。モデルとオーディオの状態を確認してください。"
                }
            }
            if Task.isCancelled {
                status = measurements.memoryWarningPolicy.didStop ? "メモリ警告で停止" : "停止"
            }
            stopping = true

            player?.stop()
            player = nil
            for index in sentences.indices where sentences[index].state != .finished {
                sentences[index].state = .interrupted
            }
            releaseModels()
            await releasingEngine?.value
            releasingEngine = nil
            if let previousCacheLimit {
                Memory.clearCache()
                Memory.cacheLimit = previousCacheLimit
            }
            log.append(logLine())
            stopping = false
            active = false
            task = nil
        }
    }

    func stop() {
        guard active, !stopping else { return }
        stopping = true
        status = "停止処理中"
        task?.cancel()
        player?.stop()
    }

    func leave() {
        if active {
            stop()
        } else {
            releaseModels()
        }
    }

    func memoryWarning() {
        guard active else {
            releaseModels()
            return
        }
        guard !stopping else { return }
        switch measurements.memoryWarningPolicy.record(at: ContinuousClock.now) {
        case .clearCacheAndContinue:
            Memory.clearCache()
        case .countOnly:
            break
        case .stop:
            stop()
        }
    }

    func releaseModelsAndWait() async {
        leave()
        await task?.value
        await releasingEngine?.value
    }

    private func releaseModels() {
        if let engine = synthesisEngine {
            synthesisEngine = nil
            releasingEngine = Task { await engine.unload() }
        }
    }

    private func execute(prompt: String, voice: Voice, gemma: URL, irodori: URL) async throws {
        sampleMemory()
        let sampler = Task {
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .milliseconds(200))
                    sampleMemory()
                } catch { break }
            }
        }
        defer {
            sampler.cancel()
            sampleMemory()
        }

        status = "Gemma を読み込み中"
        let start = ContinuousClock.now
        let model = try await loadModelContainer(from: gemma, using: #huggingFaceTokenizerLoader())
        try Task.checkCancellation()
        measurements.load = Self.seconds(since: start)
        sampleMemory()

        let engine = IrodoriV5Engine(modelDirectory: irodori)
        synthesisEngine = engine
        try Task.checkCancellation()
        let player = ValidationAudioPlayer()
        self.player = player

        let (stream, queue) = AsyncStream<Int>.makeStream()
        let startedAt = ContinuousClock.now
        status = "生成と読み上げ"
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                try await self.generate(model, prompt: prompt, queue: queue, startedAt: startedAt)
            }
            group.addTask {
                try await self.speak(stream, voice: voice, engine: engine, player: player, startedAt: startedAt)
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
            .system("読み上げ用に、日本語の短い文で答えてください。文末には句点を付け、Markdown は使わないでください。"),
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
                    status = "生成完了・読み上げ待ち"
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
        if let sentence = splitter.flush() { enqueue(sentence, in: queue) }
    }

    private func enqueue(_ text: String, in queue: AsyncStream<Int>.Continuation) {
        guard !SpeechText.clean(text).isEmpty else { return }
        let id = sentences.count
        sentences.append(Sentence(id: id, text: text))
        queue.yield(id)
    }

    private func speak(
        _ queue: AsyncStream<Int>, voice: Voice, engine: IrodoriV5Engine,
        player: ValidationAudioPlayer, startedAt: ContinuousClock.Instant
    ) async throws {
        for await id in queue {
            try Task.checkCancellation()
            let text = SpeechText.clean(sentences[id].text)
            let request = IrodoriV5Request(
                text: voice == .whisper ? "<whisper>\(text)</whisper>" : text,
                style: voice == .calm ? "落ち着いた穏やかな話し方" : "",
                seed: 42, referenceURL: nil)
            synthesisStarted = true
            sentences[id].state = .synthesizing
            sampleMemory()
            let result = try await engine.synthesize(request)
            try Task.checkCancellation()

            sentences[id].rtf = Self.finite(result.metrics.rtf)
            sentences[id].audioSeconds = Self.finite(result.metrics.audioSeconds)
            if let peak = result.metrics.memory.peakBytes {
                measurements.processPeak = max(measurements.processPeak ?? peak, peak)
            }
            sampleMemory()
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

    private func sampleMemory() {
        if let bytes = DeviceProbes.mlxActiveMemoryBytes() {
            measurements.mlxMax = max(measurements.mlxMax ?? bytes, bytes)
        }
        let bytes = DeviceProbes.availableMemoryBytes()
        measurements.availableMin = min(measurements.availableMin ?? bytes, bytes)
    }

    private func logLine() -> String {
        var fields = ["gemma.irodori"]
        func add<T>(_ name: String, _ value: T?) {
            if let value { fields.append("\(name)=\(value)") }
        }
        add("load_s", measurements.load)
        add("first_chunk_s", measurements.firstToken)
        add("first_playback_s", measurements.firstPlayback)
        add("tok_s", measurements.tokensPerSecond)
        add("generation_tokens", measurements.tokens)
        add("process_peak_bytes", measurements.processPeak)
        add("mlx_max_bytes", measurements.mlxMax)
        add("available_min_bytes", measurements.availableMin)
        add("memory_warnings", measurements.memoryWarnings)
        // 0 = no warning, 1 = continued after clearing the cache, 2 = stopped on a warning.
        add("memory_warning_outcome",
            measurements.memoryWarningPolicy.didStop ? 2 : (measurements.memoryWarnings > 0 ? 1 : 0))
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

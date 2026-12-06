import AgentRunKit
import Foundation
import PocketAgentCore
import PocketAgentRuntime
import Testing
@testable import PocketAgent

/// Scripted big-mode engine (stage 3a, ADR-055). Hands out `script` one token per
/// `nextToken`; once it runs out, either fails (`endless: false`) or repeats `filler` forever.
/// `nextToken` is synchronous like dmeng's one-token C call, and can be slowed with `stepDelay`.
final class FakeBigModeEngine: BigModeEngine, @unchecked Sendable {
    enum FakeError: Error { case scriptExhausted }

    private let lock = NSLock()
    private let script: [Int]
    private let filler: Int?
    private let stepDelay: TimeInterval
    private var cursor = 0
    private var _prefills: [[Int]] = []
    private var _nextTokenCalls = 0
    private var _samplings: [BigModeSampling] = []
    private var _cacheModes: [BigModeCacheMode] = []
    private var _releases = 0

    init(script: [Int] = [], filler: Int? = nil, stepDelay: TimeInterval = 0) {
        self.script = script
        self.filler = filler
        self.stepDelay = stepDelay
    }

    var prefills: [[Int]] { lock.withLock { _prefills } }
    var nextTokenCalls: Int { lock.withLock { _nextTokenCalls } }
    var samplings: [BigModeSampling] { lock.withLock { _samplings } }
    var cacheModes: [BigModeCacheMode] { lock.withLock { _cacheModes } }
    var releases: Int { lock.withLock { _releases } }

    func prefill(_ tokens: [Int]) throws {
        lock.withLock {
            _prefills.append(tokens)
            cursor = 0
        }
    }

    func nextToken(sampling: BigModeSampling) throws -> Int {
        if stepDelay > 0 { Thread.sleep(forTimeInterval: stepDelay) }
        return try lock.withLock {
            _nextTokenCalls += 1
            _samplings.append(sampling)
            if cursor < script.count {
                defer { cursor += 1 }
                return script[cursor]
            }
            guard let filler else { throw FakeError.scriptExhausted }
            return filler
        }
    }

    func setCacheMode(_ mode: BigModeCacheMode) {
        lock.withLock { _cacheModes.append(mode) }
    }

    func release() {
        lock.withLock { _releases += 1 }
    }
}

/// Stand-in for the chat template + tokenizer: a fixed prompt, a token → text table and
/// a set of stop token IDs. The real IDs are never written in tests (design 3a).
final class FakeBigModePromptBuilder: BigModePromptBuilding, @unchecked Sendable {
    static let promptTokens = [101, 102, 103]

    private let lock = NSLock()
    private let table: [Int: String]
    let stopTokenIDs: Set<Int>
    private var _promptCalls: [[ChatMessage]] = []

    init(table: [Int: String], stopTokenIDs: Set<Int> = []) {
        self.table = table
        self.stopTokenIDs = stopTokenIDs
    }

    var promptCallCount: Int { lock.withLock { _promptCalls.count } }

    func promptTokens(for messages: [ChatMessage]) throws -> [Int] {
        lock.withLock { _promptCalls.append(messages) }
        return Self.promptTokens
    }

    func decode(_ tokens: [Int]) -> String {
        tokens.map { table[$0] ?? "" }.joined()
    }
}

/// Captures the tools AgentRunKit's `Agent` sends to a client, then stops the run.
/// Used to get real `ToolDefinition` values without guessing their initializer.
private final class ToolCapturingClient: LLMClient, @unchecked Sendable {
    enum Stop: Error { case captured }

    private let lock = NSLock()
    private var _tools: [ToolDefinition] = []

    var tools: [ToolDefinition] { lock.withLock { _tools } }

    var providerIdentifier: ProviderIdentifier { .custom("tool-capture") }

    func generate(
        messages _: [ChatMessage],
        tools: [ToolDefinition],
        responseFormat _: ResponseFormat?,
        requestContext _: RequestContext?
    ) async throws -> AssistantMessage {
        lock.withLock { _tools = tools }
        throw Stop.captured
    }

    func stream(
        messages _: [ChatMessage],
        tools: [ToolDefinition],
        requestContext _: RequestContext?
    ) -> AsyncThrowingStream<StreamDelta, Error> {
        lock.withLock { _tools = tools }
        return AsyncThrowingStream { $0.finish(throwing: Stop.captured) }
    }
}

@MainActor
struct BigModeTextClientTests {
    private static let stop = 900
    private static let otherStop = 901

    private let messages: [ChatMessage] = [.system("要約してください"), .user("今日は会議でした")]

    private func context(maxTokens: Int) -> RequestContext {
        RequestContext(extraFields: [
            "temperature": .double(0.7),
            "top_p": .double(0.8),
            "max_tokens": .int(maxTokens),
            "repetition_penalty": .double(1.1),
        ])
    }

    /// Reads the whole stream: the `.content` deltas in order, and whether `.finished` came last.
    private func collect(
        _ stream: AsyncThrowingStream<StreamDelta, Error>
    ) async throws -> (contents: [String], finishedLast: Bool) {
        var contents: [String] = []
        var finishedLast = false
        for try await delta in stream {
            // Other StreamDelta cases are not known from our sources (design 3a): ignore them.
            finishedLast = false
            if case let .content(text) = delta { contents.append(text) }
            if case .finished = delta { finishedLast = true }
        }
        return (contents, finishedLast)
    }

    private func realToolDefinitions() async throws -> [ToolDefinition] {
        let capture = ToolCapturingClient()
        let runner = AgentRunner<EmptyContext>(
            client: capture, tools: NoteTools.make(store: InMemoryNoteStore(), limit: .appleLocal))
        _ = try? await runner.run("メモして", context: EmptyContext()) { _ in .deny(reason: nil) }
        let tools = capture.tools
        try #require(!tools.isEmpty)
        return tools
    }

    // MARK: - Tools

    @Test func toolsAreRejectedWithoutTouchingTheEngine() async throws {
        let engine = FakeBigModeEngine(script: [1, Self.stop])
        let prompt = FakeBigModePromptBuilder(table: [1: "あ"], stopTokenIDs: [Self.stop])
        let client = BigModeTextClient(engine: engine, prompt: prompt)
        let tools = try await realToolDefinitions()
        let messages = messages
        let limits = context(maxTokens: 16)

        await #expect(throws: BigModeTextClientError.toolsUnsupported) {
            for try await _ in client.stream(messages: messages, tools: tools, requestContext: limits) {}
        }
        await #expect(throws: BigModeTextClientError.toolsUnsupported) {
            _ = try await client.generate(messages: messages, tools: tools, responseFormat: nil, requestContext: limits)
        }

        #expect(engine.prefills.isEmpty)
        #expect(engine.nextTokenCalls == 0)
        #expect(prompt.promptCallCount == 0)
    }

    // MARK: - Streaming

    @Test func tokensStreamAsTextDeltasInOrder() async throws {
        let engine = FakeBigModeEngine(script: [1, 2, 3, Self.stop])
        let prompt = FakeBigModePromptBuilder(
            table: [1: "今日は", 2: "会議", 3: "でした"], stopTokenIDs: [Self.stop])
        let client = BigModeTextClient(engine: engine, prompt: prompt)

        let result = try await collect(client.stream(messages: messages, tools: [], requestContext: context(maxTokens: 64)))

        #expect(result.contents == ["今日は", "会議", "でした"])
        #expect(result.finishedLast)
        // The prompt builder's tokens are what the engine is prefilled with, once.
        #expect(prompt.promptCallCount == 1)
        #expect(engine.prefills == [FakeBigModePromptBuilder.promptTokens])
    }

    @Test func stopTokenEndsGenerationAndIsNotEmitted() async throws {
        // Two stop IDs: generation ends on either; the one used here is the second.
        let engine = FakeBigModeEngine(script: [1, 2, Self.otherStop, 3], filler: 3)
        let prompt = FakeBigModePromptBuilder(
            table: [1: "A", 2: "B", 3: "C", Self.stop: "<|end|>", Self.otherStop: "<|im_end|>"],
            stopTokenIDs: [Self.stop, Self.otherStop])
        let client = BigModeTextClient(engine: engine, prompt: prompt)

        let result = try await collect(client.stream(messages: messages, tools: [], requestContext: context(maxTokens: 64)))

        #expect(result.contents.joined() == "AB")
        #expect(result.finishedLast)
        #expect(engine.nextTokenCalls == 3)
    }

    @Test func maxTokensEndsGeneration() async throws {
        let engine = FakeBigModeEngine(script: [1, 2, 3, 4, 5], filler: 5)
        let prompt = FakeBigModePromptBuilder(
            table: [1: "一", 2: "二", 3: "三", 4: "四", 5: "五"], stopTokenIDs: [Self.stop])
        let client = BigModeTextClient(engine: engine, prompt: prompt)

        let result = try await collect(client.stream(messages: messages, tools: [], requestContext: context(maxTokens: 3)))

        #expect(result.contents.joined() == "一二三")
        #expect(result.finishedLast)
        #expect(engine.nextTokenCalls == 3)
    }

    @Test func cancellingTheStreamStopsTheGenerationLoop() async throws {
        // Never stops on its own: only cancellation (or the huge limit) can end it.
        let engine = FakeBigModeEngine(filler: 1, stepDelay: 0.002)
        let prompt = FakeBigModePromptBuilder(table: [1: "あ"], stopTokenIDs: [Self.stop])
        let client = BigModeTextClient(engine: engine, prompt: prompt)
        let stream = client.stream(messages: messages, tools: [], requestContext: context(maxTokens: 1_000_000))

        let consumer = Task {
            var received = 0
            do {
                for try await delta in stream {
                    if case .content = delta { received += 1 }
                }
            } catch {}
            return received
        }
        #expect(try await waitUntil { engine.nextTokenCalls >= 3 })
        consumer.cancel()
        _ = await consumer.value

        // One step may already be inside the (uninterruptible) engine call: let it finish.
        try await Task.sleep(for: .milliseconds(100))
        let afterCancel = engine.nextTokenCalls
        try await Task.sleep(for: .milliseconds(300))

        #expect(engine.nextTokenCalls == afterCancel)
        #expect(afterCancel < 1_000)
    }

    // MARK: - Thinking

    @Test func thinkingBlocksAreRemovedFromTheOutput() async throws {
        let engine = FakeBigModeEngine(script: [1, 2, 3, 4, 5, Self.stop])
        let prompt = FakeBigModePromptBuilder(
            table: [1: "<think>", 2: "\n考えている途中", 3: "</think>", 4: "見出し: 会議", 5: "\n本文"],
            stopTokenIDs: [Self.stop])
        let client = BigModeTextClient(engine: engine, prompt: prompt)

        let result = try await collect(client.stream(messages: messages, tools: [], requestContext: context(maxTokens: 64)))
        let text = result.contents.joined()

        #expect(text == "見出し: 会議\n本文")
        #expect(!text.contains("考えている途中"))
        #expect(result.contents.allSatisfy { !$0.contains("<think>") && !$0.contains("</think>") })
    }

    @Test func thinkingTagsSplitAcrossTokensAreRemoved() async throws {
        let engine = FakeBigModeEngine(script: [1, 2, 3, 4, 5, 6, Self.stop])
        let prompt = FakeBigModePromptBuilder(
            table: [1: "<thi", 2: "nk>", 3: "途中の考え", 4: "</th", 5: "ink>", 6: "答え"],
            stopTokenIDs: [Self.stop])
        let client = BigModeTextClient(engine: engine, prompt: prompt)

        let result = try await collect(client.stream(messages: messages, tools: [], requestContext: context(maxTokens: 64)))

        #expect(result.contents.joined() == "答え")
        // No delta ever showed part of a tag or of the thinking.
        #expect(result.contents.allSatisfy { !$0.contains("<") && !$0.contains(">") && !$0.contains("考え") })
    }

    // MARK: - Privacy (ADR-026, ADR-053)

    @Test func promptAndOutputAreNeverWrittenToTheLogOrFiles() async throws {
        let marker = "BIGMODE-PRIVATE-\(UUID().uuidString)"
        let start = Date()
        let engine = FakeBigModeEngine(script: [1, 2, Self.stop])
        let prompt = FakeBigModePromptBuilder(table: [1: "要約: ", 2: marker], stopTokenIDs: [Self.stop])
        let client = BigModeTextClient(engine: engine, prompt: prompt)

        let reply = try await client.generate(
            messages: [.system("指示 \(marker)"), .user("本文 \(marker)")],
            tools: [], responseFormat: nil, requestContext: context(maxTokens: 64))

        // The body really went through the client (so the checks below are not vacuous).
        #expect(reply.content == "要約: \(marker)")
        // The app's measurement log, read back from its file.
        let log = MeasurementLog()
        #expect(log.entries.allSatisfy { !$0.line.contains(marker) })
        // No file the app can write to holds the body.
        #expect(filesWritten(since: start, containing: marker).isEmpty)
    }

    /// Regular files under the app's writable directories, modified at or after `since`,
    /// whose bytes contain `text`. Large files (models) are skipped.
    private func filesWritten(since: Date, containing text: String) -> [URL] {
        let needle = Data(text.utf8)
        // Library holds Application Support and Caches.
        let roots = [URL.libraryDirectory, URL.documentsDirectory, FileManager.default.temporaryDirectory]
        let keys: [URLResourceKey] = [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]
        var hits: [URL] = []
        for root in roots {
            guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys) else {
                continue
            }
            for case let url as URL in walker {
                let values = try? url.resourceValues(forKeys: Set(keys))
                guard values?.isRegularFile == true,
                      let modified = values?.contentModificationDate, modified >= since.addingTimeInterval(-1),
                      (values?.fileSize ?? 0) < 64 * 1024 * 1024,
                      let data = try? Data(contentsOf: url)
                else { continue }
                if data.range(of: needle) != nil { hits.append(url) }
            }
        }
        return hits
    }

    /// Polls on the main actor; returns false on timeout instead of hanging the suite.
    private func waitUntil(timeout: Duration = .seconds(5), _ condition: () -> Bool) async throws -> Bool {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while !condition() {
            if ContinuousClock.now >= deadline { return false }
            try await Task.sleep(for: .milliseconds(10))
        }
        return true
    }
}

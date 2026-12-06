import AgentRunKit
import Foundation
import Tokenizers

/// Builds the prompt tokens and reads the output tokens for one big-mode model:
/// the chat template + tokenizer, kept behind a protocol so tests can use a fake.
protocol BigModePromptBuilding: Sendable {
    func promptTokens(for messages: [ChatMessage]) throws -> [Int]
    /// Generation ends on any of these; they are never shown.
    var stopTokenIDs: Set<Int> { get }
    /// Decodes the whole output so far. The client decodes cumulatively and streams the
    /// difference, so a character split across tokens comes out whole.
    func decode(_ tokens: [Int]) -> String
}

enum BigModeTextClientError: Error, Equatable {
    /// Big mode never handles tools (only the journal summary uses it, without tools).
    case toolsUnsupported
}

/// Text generation on the big-mode engine behind AgentRunKit's `LLMClient`, so
/// `JournalAssistant` is unchanged (ADR-055, design 3a). Same streaming shape as
/// `FoundationModelsTextClient`: a pump task streams the new suffix of the output.
/// Nothing here logs or writes the prompt or the output (ADR-026, ADR-053), and the
/// errors carry no text or paths.
struct BigModeTextClient: LLMClient {
    let engine: any BigModeEngine
    let prompt: any BigModePromptBuilding

    /// Used when a request sets no `max_tokens`: the journal summary's own limit
    /// (`LocalGeneration.requestContext(maxTokens: 512)`), not an upstream default.
    static let fallbackMaxTokens = 512

    var providerIdentifier: ProviderIdentifier { .custom("big-mode") }

    func generate(
        messages: [ChatMessage],
        tools: [ToolDefinition],
        responseFormat _: ResponseFormat?,
        requestContext: RequestContext?
    ) async throws -> AssistantMessage {
        guard tools.isEmpty else { throw BigModeTextClientError.toolsUnsupported }
        var text = ""
        for try await delta in stream(messages: messages, tools: [], requestContext: requestContext) {
            if case let .content(piece) = delta { text += piece }
        }
        return AssistantMessage(content: text)
    }

    func stream(
        messages: [ChatMessage],
        tools: [ToolDefinition],
        requestContext: RequestContext?
    ) -> AsyncThrowingStream<StreamDelta, Error> {
        guard tools.isEmpty else {
            return AsyncThrowingStream { $0.finish(throwing: BigModeTextClientError.toolsUnsupported) }
        }
        let promptTokens: [Int]
        do {
            promptTokens = try prompt.promptTokens(for: messages)
        } catch {
            return AsyncThrowingStream { $0.finish(throwing: error) }
        }
        let settings = Self.settings(from: requestContext)
        let engine = engine
        let prompt = prompt
        return AsyncThrowingStream { continuation in
            // Detached: each engine step blocks its thread, so it must not run on the caller's actor.
            let pump = Task.detached {
                do {
                    try Self.run(
                        engine: engine, prompt: prompt, promptTokens: promptTokens,
                        settings: settings, continuation: continuation)
                    continuation.yield(.finished(usage: nil))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in pump.cancel() }
        }
    }

    /// The generation loop. Ends on a stop token or after `maxTokens` generated tokens
    /// (thinking tokens count too). The engine step cannot be interrupted, so cancellation
    /// is checked between tokens: after a cancel, at most the step already running finishes.
    private static func run(
        engine: any BigModeEngine,
        prompt: any BigModePromptBuilding,
        promptTokens: [Int],
        settings: (sampling: BigModeSampling, maxTokens: Int),
        continuation: AsyncThrowingStream<StreamDelta, Error>.Continuation
    ) throws {
        try Task.checkCancellation()
        try engine.prefill(promptTokens)
        let stops = prompt.stopTokenIDs
        var output: [Int] = []
        var sent = ""
        var made = 0
        while made < settings.maxTokens {
            try Task.checkCancellation()
            let token = try engine.nextToken(sampling: settings.sampling)
            made += 1
            if stops.contains(token) { break }
            output.append(token)
            let visible = ThinkingFilter.visible(prompt.decode(output), final: false)
            emit(visible, after: &sent, to: continuation)
        }
        try Task.checkCancellation()
        // Anything held back because it might have been the start of a tag is plain text now.
        emit(ThinkingFilter.visible(prompt.decode(output), final: true), after: &sent, to: continuation)
    }

    private static func emit(
        _ visible: String, after sent: inout String,
        to continuation: AsyncThrowingStream<StreamDelta, Error>.Continuation
    ) {
        // The visible text only grows; anything else would repeat text already sent, so it is skipped.
        guard visible.hasPrefix(sent) else { return }
        let delta = String(visible.dropFirst(sent.count))
        guard !delta.isEmpty else { return }
        continuation.yield(.content(delta))
        sent = visible
    }

    /// Reads the `LocalGeneration` keys. `top_k` and any other key are not read: nothing sets
    /// them today. Whether dmeng's `stepSample` takes each setting is not known yet (design 3a);
    /// the stage 3b engine drops the ones it cannot use, as `OnDeviceGeneration` does.
    static func settings(from context: RequestContext?) -> (sampling: BigModeSampling, maxTokens: Int) {
        var sampling = BigModeSampling(temperature: nil, topP: nil, repetitionPenalty: nil)
        var maxTokens = fallbackMaxTokens
        guard let fields = context?.extraFields else { return (sampling, maxTokens) }
        if case let .double(value)? = fields["temperature"] { sampling.temperature = value }
        if case let .double(value)? = fields["top_p"] { sampling.topP = value }
        if case let .double(value)? = fields["repetition_penalty"] { sampling.repetitionPenalty = value }
        if case let .int(value)? = fields["max_tokens"] { maxTokens = value }
        return (sampling, maxTokens)
    }
}

/// Removes `<think>…</think>` from the output. The chat template is asked not to think
/// (`enable_thinking: false`), but whether Qwen3.6's template reads that variable is not
/// confirmed (design 3a), so the output is always filtered.
enum ThinkingFilter {
    static let open = "<think>"
    static let close = "</think>"

    /// The part of the cumulative output `text` that may be shown. While not `final`, text that
    /// could still turn into a tag (`<`, `<thi`, `</th`…) and a trailing replacement character
    /// (a character split across tokens) are held back, so the result only ever grows.
    /// Inside an unclosed `<think>` everything is hidden. A `</think>` without an opening tag
    /// is dropped (the template may open the block itself), and whitespace right after a
    /// closing tag is dropped too.
    static func visible(_ text: String, final: Bool) -> String {
        var out = ""
        var index = text.startIndex
        var inThinking = false
        var afterClose = false
        while index < text.endIndex {
            let rest = text[index...]
            if inThinking {
                if rest.hasPrefix(close) {
                    inThinking = false
                    afterClose = true
                    index = text.index(index, offsetBy: close.count)
                } else {
                    index = text.index(after: index)
                }
                continue
            }
            if rest.hasPrefix(open) {
                inThinking = true
                index = text.index(index, offsetBy: open.count)
                continue
            }
            if rest.hasPrefix(close) {
                afterClose = true
                index = text.index(index, offsetBy: close.count)
                continue
            }
            if !final, open.hasPrefix(rest) || close.hasPrefix(rest) { break }
            let character = text[index]
            index = text.index(after: index)
            if afterClose, character.isWhitespace { continue }
            afterClose = false
            out.append(character)
        }
        if !final {
            while out.last == "\u{FFFD}" { out.removeLast() }
        }
        return out
    }
}

/// The real prompt builder on swift-transformers 1.3.5 Tokenizers (API checked in design 3a):
/// reads the tokenizer from the model directory only (no Hub request), applies the chat template
/// the tokenizer config names (no literal template here) with `enable_thinking: false`, and
/// stops on the EOS token. Whether the template reads `enable_thinking` is checked on the device.
struct TokenizerBigModePrompt: BigModePromptBuilding {
    enum LoadError: Error, Equatable {
        /// The tokenizer has no EOS token: generation could only end on `max_tokens`.
        case missingStopToken
    }

    let tokenizer: any Tokenizer
    let stopTokenIDs: Set<Int>

    static func load(directory: URL) async throws -> TokenizerBigModePrompt {
        let tokenizer = try await AutoTokenizer.from(modelFolder: directory)
        guard let eos = tokenizer.eosTokenId else { throw LoadError.missingStopToken }
        return TokenizerBigModePrompt(tokenizer: tokenizer, stopTokenIDs: [eos])
    }

    func promptTokens(for messages: [ChatMessage]) throws -> [Int] {
        try tokenizer.applyChatTemplate(
            messages: Self.templateMessages(messages),
            tools: nil,
            additionalContext: ["enable_thinking": false])
    }

    func decode(_ tokens: [Int]) -> String {
        tokenizer.decode(tokens: tokens)
    }

    /// Role / content pairs for the template. Multimodal and tool messages are skipped,
    /// as in `FoundationModelsTextClient.split` (the journal never sends them).
    static func templateMessages(_ messages: [ChatMessage]) -> [[String: any Sendable]] {
        messages.compactMap { message -> [String: any Sendable]? in
            switch message {
            case let .system(text): ["role": "system", "content": text]
            case let .user(text): ["role": "user", "content": text]
            case let .assistant(reply): ["role": "assistant", "content": reply.content]
            case .userMultimodal, .tool: nil
            }
        }
    }
}

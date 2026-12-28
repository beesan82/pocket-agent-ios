import AVFoundation
import Foundation
import PocketAgentCore
import SwiftData
import Testing
@testable import PocketAgent

/// Records what was synthesized and played. A segment plays until the test releases it, unless
/// `playsAtOnce` is set. The samples carry the segment's number, so the order can be checked.
@MainActor
private final class ReadAloudRecorder {
    struct Failure: Error {}

    var directory: URL? = URL(filePath: "/voice")
    var recording = false
    var playsAtOnce = true
    var loadFails = false
    private(set) var loads = 0
    private(set) var synthesized: [String] = []
    private(set) var voices: [ChibiVoice] = []
    private(set) var played: [String] = []
    private(set) var playbackKinds: [SpeechPlaybackKind] = []
    private(set) var players: [Player] = []

    func makeController() -> ReadAloudController {
        ReadAloudController(
            modelDirectory: { self.directory },
            isRecording: { self.recording },
            load: { _ in
                self.loads += 1
                if self.loadFails { throw Failure() }
                return Engine(recorder: self)
            },
            makePlayer: { kind in
                self.playbackKinds.append(kind)
                let player = Player(recorder: self)
                self.players.append(player)
                return player
            })
    }

    fileprivate func synthesize(_ text: String, voice: ChibiVoice) -> [Float] {
        synthesized.append(text)
        voices.append(voice)
        return [Float(synthesized.count - 1)]
    }

    fileprivate func play(_ samples: [Float]) {
        played.append(synthesized[Int(samples[0])])
    }

    struct Engine: SpeechSynthesizing {
        let recorder: ReadAloudRecorder

        func samples(for text: String, voice: ChibiVoice) async throws -> [Float] {
            try Task.checkCancellation()
            return await recorder.synthesize(text, voice: voice)
        }
    }

    @MainActor
    final class Player: SpeechAudioPlaying {
        var onInterrupted: (@MainActor () -> Void)?
        private(set) var stops = 0
        private(set) var isPlaying = false
        private let recorder: ReadAloudRecorder

        init(recorder: ReadAloudRecorder) { self.recorder = recorder }

        func play(_ samples: [Float], started: () -> Void) async throws {
            try Task.checkCancellation()
            isPlaying = true
            defer { isPlaying = false }
            recorder.play(samples)
            started()
            while !recorder.playsAtOnce { try await Task.sleep(for: .milliseconds(1)) }
        }

        func stop() { stops += 1 }
    }
}

@MainActor
private func waitUntil(_ condition: () -> Bool) async throws -> Bool {
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while !condition() {
        if ContinuousClock.now >= deadline { return false }
        try await Task.sleep(for: .milliseconds(5))
    }
    return true
}

/// ADR-067: order, stopping and the states of the read-aloud, without a model or audio.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ReadAloudControllerTests {
    private let recorder = ReadAloudRecorder()

    @Test func playbackCategoryFollowsUserIntent() {
        #expect(SpeechPlaybackKind.automatic.category == AVAudioSession.Category.ambient)
        #expect(SpeechPlaybackKind.explicit.category == AVAudioSession.Category.playback)
    }

    @Test func readsTheNewPartOfTheReplyInOrder() async throws {
        let controller = recorder.makeController()
        defer { controller.stop() }
        controller.beginReply(voice: .mio)
        #expect(controller.state == .idle)

        controller.feed(cumulativeText: "一つ目です。")
        controller.feed(cumulativeText: "一つ目です。二つ")
        #expect(controller.state == .speaking)
        // The first sentence is read while the reply is still being generated.
        try #require(try await waitUntil { recorder.played == ["一つ目です。"] })

        controller.feed(cumulativeText: "一つ目です。二つ目です。三つ目")
        controller.finish()

        try #require(try await waitUntil { controller.state == .idle })
        #expect(recorder.played == ["一つ目です。", "二つ目です。", "三つ目"])
        #expect(recorder.playbackKinds == [.automatic])
        #expect(recorder.voices == [.mio, .mio, .mio])
    }

    @Test func aRewrittenReplyIsNotReadTwice() async throws {
        let controller = recorder.makeController()
        defer { controller.stop() }
        controller.beginReply(voice: .yamato)
        controller.feed(cumulativeText: "保存します。\n```json\n{\"text\": \"牛乳。卵\"}\n```")
        try #require(try await waitUntil { recorder.played == ["保存します。"] })

        controller.feed(cumulativeText: "保存します。\n\nメモを保存しました")
        controller.finish()

        try #require(try await waitUntil { controller.state == .idle })
        #expect(recorder.played == ["保存します。", "メモを保存しました"])
    }

    @Test func aSegmentThatLeftTheReplyIsNotRead() async throws {
        recorder.playsAtOnce = false
        let controller = recorder.makeController()
        defer { controller.stop() }
        controller.beginReply(voice: .yamato)
        // Playing 一, with 二 synthesized ahead and 三 waiting.
        controller.feed(cumulativeText: "一です。二です。三です。四")
        // The synthesis task can get ahead of the playback task on the main actor.
        try #require(try await waitUntil { recorder.played.count == 1 && recorder.synthesized.count >= 2 })
        #expect(recorder.synthesized.count == 2)

        controller.feed(cumulativeText: "一です。二です。五です。")
        controller.finish()
        recorder.playsAtOnce = true

        try #require(try await waitUntil { controller.state == .idle })
        #expect(recorder.played == ["一です。", "二です。", "五です。"])
    }

    @Test func readsAFinishedTextSentenceBySentence() async throws {
        let controller = recorder.makeController()
        defer { controller.stop() }

        controller.speak(text: "## 要点\n- **散歩**した。\n- 牛乳を買った", voice: .yamato)

        #expect(controller.state == .speaking)
        try #require(try await waitUntil { controller.state == .idle })
        #expect(recorder.played == ["要点", "散歩した。", "牛乳を買った"])
        #expect(recorder.playbackKinds == [.explicit])
        // Ending releases the audio session.
        #expect(recorder.players.map(\.stops) == [1])
    }

    @Test func aTextWithNothingToReadEndsIdle() async throws {
        let controller = recorder.makeController()
        defer { controller.stop() }
        controller.speak(text: " \n", voice: .yamato)
        try #require(try await waitUntil { recorder.players.first?.stops == 1 })
        #expect(controller.state == .idle)
        #expect(recorder.synthesized.isEmpty)
    }

    @Test func stopEndsPlaybackLookAheadAndLaterText() async throws {
        recorder.playsAtOnce = false
        let controller = recorder.makeController()
        defer { controller.stop() }
        controller.beginReply(voice: .yamato)
        controller.feed(cumulativeText: "一です。二です。三です。四")
        // The synthesis task can get ahead of the playback task on the main actor.
        try #require(try await waitUntil { recorder.played.count == 1 && recorder.synthesized.count >= 2 })
        #expect(recorder.synthesized.count == 2)

        controller.stop()
        #expect(controller.state == .idle)
        #expect(recorder.players.map(\.stops) == [1])

        recorder.playsAtOnce = true
        // The generation goes on, but this reply stays silent.
        controller.feed(cumulativeText: "一です。二です。三です。四です。五です。")
        controller.finish()
        try #require(try await waitUntil { recorder.players.first?.isPlaying == false })
        #expect(controller.state == .idle)
        #expect(recorder.synthesized == ["一です。", "二です。"])
        #expect(recorder.played == ["一です。"])
    }

    @Test func aNewReadingStopsThePreviousOneAndReusesTheModel() async throws {
        recorder.playsAtOnce = false
        let controller = recorder.makeController()
        defer { controller.stop() }
        controller.speak(text: "古い一です。古い二です。古い三です。", voice: .yamato)
        // The synthesis task can get ahead of the playback task on the main actor.
        try #require(try await waitUntil { recorder.played.count == 1 && recorder.synthesized.count >= 2 })
        #expect(recorder.synthesized.count == 2)

        controller.speak(text: "新しい文です。", voice: .yamato)
        #expect(recorder.players.first?.stops == 1)
        recorder.playsAtOnce = true

        try #require(try await waitUntil { controller.state == .idle })
        #expect(recorder.played == ["古い一です。", "新しい文です。"])
        #expect(recorder.loads == 1)
    }

    @Test func anInterruptionStopsTheReading() async throws {
        recorder.playsAtOnce = false
        let controller = recorder.makeController()
        defer { controller.stop() }
        controller.speak(text: "一です。二です。", voice: .yamato)
        try #require(try await waitUntil { recorder.played.count == 1 })

        recorder.players.first?.onInterrupted?()

        #expect(controller.state == .idle)
        recorder.playsAtOnce = true
        try #require(try await waitUntil { recorder.players.first?.isPlaying == false })
        #expect(recorder.played == ["一です。"])
    }

    @Test func withoutTheModelNothingIsLoadedOrSynthesized() {
        recorder.directory = nil
        let controller = recorder.makeController()
        defer { controller.stop() }

        controller.beginReply(voice: .yamato)
        controller.feed(cumulativeText: "一です。二です。")
        controller.finish()
        #expect(controller.state == .unavailable(.modelNotDownloaded))

        controller.speak(text: "一です。", voice: .yamato)
        #expect(controller.state == .unavailable(.modelNotDownloaded))
        #expect(recorder.loads == 0)
        #expect(recorder.synthesized.isEmpty)
    }

    @Test func neverReadsWhileRecording() {
        recorder.recording = true
        let controller = recorder.makeController()
        defer { controller.stop() }

        controller.speak(text: "一です。", voice: .yamato)

        #expect(controller.state == .unavailable(.recording))
        #expect(recorder.players.isEmpty)
    }

    @Test func aFailedLoadIsShownAndTriedAgainOnlyByTheNextReading() async throws {
        recorder.loadFails = true
        let controller = recorder.makeController()
        defer { controller.stop() }
        controller.speak(text: "一です。二です。", voice: .yamato)
        try #require(try await waitUntil { controller.state == .unavailable(.failed) })
        #expect(recorder.loads == 1)

        recorder.loadFails = false
        controller.speak(text: "三です。", voice: .yamato)
        try #require(try await waitUntil { controller.state == .idle })
        #expect(recorder.loads == 2)
        #expect(recorder.played == ["三です。"])
    }
}

/// The chat's side: streamed and one-piece replies, stopping and the setting.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ChatReadAloudTests {
    // Kept as a property: a ModelContext crashes if its container is released.
    private let container: ModelContainer
    private let repository: ConversationRepository
    private let settings: ModelSettings
    private let recorder = ReadAloudRecorder()
    private let controller: ReadAloudController

    init() throws {
        container = try AppModelContainer.make(inMemory: true)
        repository = ConversationRepository(context: container.mainContext)
        let name = "ChatReadAloudTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        settings = ModelSettings(defaults: defaults)
        controller = recorder.makeController()
    }

    private func makeSession(
        _ choice: ModelChoice, onDevice: FakeOnDeviceModel = FakeOnDeviceModel(),
        claude: FakeLLMClient = FakeLLMClient([])
    ) throws -> ChatSession {
        settings.choice = choice
        return ChatSession(
            conversation: try repository.create(choice: choice), repository: repository,
            notes: InMemoryNoteStore(), journal: InMemoryJournalStore(), settings: settings,
            broker: ApprovalBroker(), resolve: { _ in .success(claude) }, onDevice: onDevice,
            readAloud: controller)
    }

    @Test func aStreamedReplyIsReadFromTheFirstSentence() async throws {
        let runner = GatedTurnRunner()
        let session = try makeSession(.mlxLocal, onDevice: FakeOnDeviceModel(runner: runner))

        defer { session.stop() }
        session.send("やあ")
        try #require(try await waitUntil { runner.calls.count == 1 })
        runner.yield("こんにちは。元気")
        try #require(try await waitUntil { recorder.played == ["こんにちは。"] })
        #expect(session.status == .running)
        runner.yield("です。")
        runner.finish()

        try #require(try await waitUntil { session.status == .idle && controller.state == .idle })
        #expect(recorder.played == ["こんにちは。", "元気です。"])
    }

    @Test func aClaudeReplyIsReadWhenItArrives() async throws {
        let session = try makeSession(.claude, claude: FakeLLMClient([.finish("こんにちは。元気です。")]))

        defer { session.stop() }
        session.send("やあ")

        try #require(try await waitUntil { session.status == .idle && controller.state == .idle })
        #expect(recorder.played == ["こんにちは。", "元気です。"])
    }

    @Test func stoppingTheReplyStopsTheReading() async throws {
        recorder.playsAtOnce = false
        let runner = GatedTurnRunner()
        let session = try makeSession(.mlxLocal, onDevice: FakeOnDeviceModel(runner: runner))
        defer { session.stop() }
        session.send("やあ")
        try #require(try await waitUntil { runner.calls.count == 1 })
        runner.yield("一です。二です。三")
        try #require(try await waitUntil { controller.state == .speaking && recorder.played.count == 1 })

        session.stop()

        #expect(controller.state == .idle)
        #expect(recorder.players.first?.stops == 1)
    }

    @Test func aFailedReplyStopsTheReading() async throws {
        recorder.playsAtOnce = false
        let runner = GatedTurnRunner()
        let local = FakeOnDeviceModel(runner: runner)
        let session = try makeSession(.mlxLocal, onDevice: local)
        defer { session.stop() }
        session.send("やあ")
        try #require(try await waitUntil { runner.calls.count == 1 })
        runner.yield("一です。二です。三")
        try #require(try await waitUntil { recorder.played.count == 1 })

        local.reasons[.mlxLocal] = .unloadedForMemory
        runner.finish()

        try #require(try await waitUntil { !session.isBusy })
        #expect(controller.state == .idle)
        #expect(recorder.players.first?.stops == 1)
    }

    @Test func aNewMessageStopsThePreviousReading() async throws {
        recorder.playsAtOnce = false
        let session = try makeSession(
            .mlxLocal, onDevice: FakeOnDeviceModel(runner: ScriptedTurnRunner([[.text("古い返答です。")], []])))
        defer { session.stop() }
        session.send("一回目")
        try #require(try await waitUntil { session.status == .idle && recorder.played.count == 1 })

        session.send("二回目")

        #expect(controller.state == .idle)
        #expect(recorder.players.first?.stops == 1)
    }

    @Test func nothingIsReadWhenTheSettingIsOff() async throws {
        settings.readsReplies = false
        let session = try makeSession(.claude, claude: FakeLLMClient([.finish("こんにちは。")]))

        defer { session.stop() }
        session.send("やあ")

        try #require(try await waitUntil { session.status == .idle && session.turns.count == 2 })
        #expect(controller.state == .idle)
        #expect(recorder.loads == 0)
        #expect(recorder.synthesized.isEmpty)
    }
}

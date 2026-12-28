import Foundation
import PocketAgentCore
import Testing
@testable import PocketAgent

/// The meeting's progress saves (ADR-068): nothing recognized may depend on 「終了」 working.
@MainActor
struct MeetingCheckpointTests {
    private func make(store: any JournalStore) -> (MeetingSession, FakeTranscriptSource) {
        let source = FakeTranscriptSource()
        let clock = TestClock()
        let session = MeetingSession(
            source: source, store: store, assistant: nil, now: { clock.now }, userTerms: { [] })
        return (session, source)
    }

    private func say(_ text: String, at offset: TimeInterval, _ source: FakeTranscriptSource, _ session: MeetingSession) async {
        source.yield(.final(TranscriptSegment(offset: offset, text: text)))
        for _ in 0..<5 { await Task.yield() }
        try? await Task.sleep(for: .milliseconds(30))
        await session.checkpointTask?.value
    }

    @Test func everyUtteranceIsSavedInOneEntry() async throws {
        let store = InMemoryJournalStore()
        let (session, source) = make(store: store)
        await session.start()
        #expect(try await store.all().isEmpty)

        await say("最初", at: 1, source, session)
        let first = try #require(try await store.all().first)
        #expect(first.body == "[00:01] 最初")
        #expect(first.title?.hasPrefix("会議 ") == true)
        #expect(first.title?.hasSuffix(MeetingSession.unfinishedTitleSuffix) == true)
        #expect(session.unfinishedEntryID == first.id)
        #expect(try await JournalNoteStore(journal: store).allMemory().isEmpty)  // not for the chat yet (ADR-069)

        await say("次", at: 5, source, session)
        #expect(try await store.all().map(\.body) == ["[00:01] 最初\n[00:05] 次"])

        await session.finish()
        #expect(session.state == .saved)
        #expect(session.unfinishedEntryID == nil)
        let saved = try await store.all()
        #expect(saved.map(\.id) == [first.id])
        #expect(saved.first?.title?.contains(MeetingSession.unfinishedTitleSuffix) == false)
        #expect(try await JournalNoteStore(journal: store).allMemory().map(\.id) == [first.id])
    }

    /// The app goes down in the middle of a meeting: a new launch finds what was said until then.
    @Test func relaunchFindsTheMeetingSoFar() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "checkpoint-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "store.sqlite")
        let container = try AppModelContainer.make(url: url)
        let (session, source) = make(store: SwiftDataJournalStore(modelContainer: container))
        await session.start()
        await say("落ちる前の発言", at: 1, source, session)
        #expect(session.state == .recording)  // never finished

        let relaunched = SwiftDataJournalStore(modelContainer: try AppModelContainer.make(url: url))
        #expect(try await relaunched.all().map(\.body) == ["[00:01] 落ちる前の発言"])
    }

    @Test func aFailedProgressSaveIsShownAndMadeUpForLater() async throws {
        let store = FlakyJournalStore()
        let (session, source) = make(store: store)
        await session.start()
        await store.setFails(true)
        await say("最初", at: 1, source, session)
        #expect(session.checkpointFailed)
        #expect(session.state == .recording)
        #expect(session.segments.count == 1)

        await store.setFails(false)
        await say("次", at: 5, source, session)
        #expect(!session.checkpointFailed)
        #expect(try await store.all().map(\.body) == ["[00:01] 最初\n[00:05] 次"])
    }

    @Test func returningToTheFrontRetriesAFailedProgressSave() async throws {
        let store = FlakyJournalStore()
        let (session, source) = make(store: store)
        await session.start()
        await store.setFails(true)
        await say("最初", at: 1, source, session)
        await store.setFails(false)

        session.setForeground(true)
        await session.checkpointTask?.value
        #expect(!session.checkpointFailed)
        #expect(try await store.all().count == 1)
    }

    @Test func anUnsavedMeetingSurvivesStartAndReset() async throws {
        let store = FlakyJournalStore()
        let (session, source) = make(store: store)
        await session.start()
        await say("最初", at: 1, source, session)
        await store.setFails(true)
        await say("次", at: 5, source, session)
        await session.finish()
        #expect(session.state == .failed(MeetingSession.saveFailedText))
        #expect(session.hasUnsavedMeeting)
        #expect(session.unfinishedEntryID != nil)

        await session.start()
        session.reset()
        #expect(source.startCount == 1)
        #expect(session.segments.map(\.text) == ["最初", "次"])

        await store.setFails(false)
        await session.retrySave()
        #expect(session.state == .saved)
        #expect(try await store.all().map(\.body) == ["[00:01] 最初\n[00:05] 次"])
    }

    @Test func startingAnywayKeepsWhatWasSavedSoFar() async throws {
        let store = FlakyJournalStore()
        let (session, source) = make(store: store)
        await session.start()
        await say("最初", at: 1, source, session)
        await store.setFails(true)
        await say("次", at: 5, source, session)
        await session.finish()
        await store.setFails(false)

        await session.start(discardingUnsaved: true)
        #expect(session.state == .recording)
        #expect(session.segments.isEmpty)
        await say("新しい会議", at: 1, source, session)
        await session.finish()

        // Newest first: the new meeting, then the old one as far as it had been saved.
        #expect(try await store.all().map(\.body) == ["[00:01] 新しい会議", "[00:01] 最初"])
    }
}
